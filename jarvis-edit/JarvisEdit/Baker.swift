import Foundation
import AVFoundation
import CoreImage
import UIKit

/// Bake-based time effects: reverse and speed ramps. The custom compositor
/// can only receive the source frame at composition time, so variable-rate
/// playback is rendered to a new clip file (frame sampling), like a
/// pre-render. Audio is not carried into the baked clip.
enum ClipBaker {
    enum Mode {
        case reverse
        case rampIn    // slow -> fast (velocity ramp up)
        case rampOut   // fast -> slow
        case freeze    // freeze frame at trim start for the clip duration
    }

    /// Render `layer`'s source range through the time mapping into `dest`.
    /// Returns true on success. Runs synchronously; call off the main thread.
    static func bake(layer: JELayer, sourceURL: URL, destURL: URL,
                     fps: Int, mode: Mode) -> Bool {
        let asset = AVURLAsset(url: sourceURL)
        guard let track = asset.tracks(withMediaType: .video).first else { return false }
        let natural = track.naturalSize.applying(track.preferredTransform)
        var width = Int(abs(natural.width))
        var height = Int(abs(natural.height))
        // Cap at 1080 on the long side for memory/thermal sanity on iPhone 12.
        let longSide = max(width, height)
        if longSide > 1080 {
            let s = 1080.0 / Double(longSide)
            width = Int(Double(width) * s)
            height = Int(Double(height) * s)
        }
        width = max(2, width - width % 2)
        height = max(2, height - height % 2)

        let frameCount = min(900, max(2, Int(layer.duration * Double(fps))))
        let sourceLen = layer.duration * layer.speed

        func sourceTime(forOutputFrame i: Int) -> Double {
            let p = Double(i) / Double(max(1, frameCount - 1))  // 0...1
            let mapped: Double
            switch mode {
            case .reverse:
                mapped = 1 - p
            case .rampIn:
                mapped = p * p * (3 - 2 * p) * 0.35 + pow(p, 2.4) * 0.65
            case .rampOut:
                mapped = 1 - (pow(1 - p, 2.4) * 0.65 + (1 - p) * (1 - p) * (2 * (1 - p) + 1) * 0.35)
            case .freeze:
                mapped = 0
            }
            return layer.trimStart + min(max(mapped, 0), 1) * sourceLen
        }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.5 / Double(fps),
                                                        preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.5 / Double(fps),
                                                       preferredTimescale: 600)
        generator.maximumSize = CGSize(width: width, height: height)

        try? FileManager.default.removeItem(at: destURL)
        guard let writer = try? AVAssetWriter(outputURL: destURL, fileType: .mp4)
        else { return false }
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 12_000_000,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
            ]
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height
            ])
        guard writer.canAdd(input) else { return false }
        writer.add(input)
        guard writer.startWriting() else { return false }
        writer.startSession(atSourceTime: .zero)

        let ciContext = CIContext()
        var lastImage: CGImage?
        for i in 0..<frameCount {
            while !input.isReadyForMoreMediaData {
                Thread.sleep(forTimeInterval: 0.005)
            }
            let t = CMTime(seconds: sourceTime(forOutputFrame: i),
                           preferredTimescale: 600)
            var actual = CMTime.zero
            let cg = try? generator.copyCGImage(at: t, actualTime: &actual)
            if let cg { lastImage = cg }
            guard let image = lastImage else { continue }
            var buffer: CVPixelBuffer?
            let attrs: [String: Any] = [
                kCVPixelBufferCGImageCompatibilityKey as String: true,
                kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
            ]
            CVPixelBufferCreate(kCFAllocatorDefault, width, height,
                                kCVPixelFormatType_32BGRA, attrs as CFDictionary,
                                &buffer)
            guard let buffer else { continue }
            let ci = CIImage(cgImage: image)
            let scaled = ci.transformed(by: CGAffineTransform(
                scaleX: CGFloat(width) / max(1, ci.extent.width),
                y: CGFloat(height) / max(1, ci.extent.height)))
            ciContext.render(scaled, to: buffer,
                             bounds: CGRect(x: 0, y: 0, width: width, height: height),
                             colorSpace: CGColorSpaceCreateDeviceRGB())
            let pts = CMTime(value: CMTimeValue(i), timescale: CMTimeScale(fps))
            adaptor.append(buffer, withPresentationTime: pts)
        }
        input.markAsFinished()
        let semaphore = DispatchSemaphore(value: 0)
        writer.finishWriting { semaphore.signal() }
        semaphore.wait()
        return writer.status == .completed
    }
}

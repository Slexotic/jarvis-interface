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
        case custom    // freeform time-remap keyframes on the layer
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
        // Cap by pixel count (1080x1920 area), not long side: a portrait
        // clip must not be downscaled to 606x1080 and upscaled back soft.
        let maxPixels = 1080.0 * 1920.0
        let pixels = Double(width * height)
        if pixels > maxPixels {
            let s = sqrt(maxPixels / pixels)
            width = Int(Double(width) * s)
            height = Int(Double(height) * s)
        }
        width = max(2, width - width % 2)
        height = max(2, height - height % 2)

        // Long clips bake at a reduced frame rate instead of truncating:
        // the baked file must cover the layer's full duration.
        let outFPS = max(8, min(fps, Int(900.0 / max(layer.duration, 0.1))))
        let frameCount = max(2, Int((layer.duration * Double(outFPS)).rounded()))
        let sourceLen = layer.duration * layer.speed

        func sourceTime(forOutputFrame i: Int) -> Double {
            let p = Double(i) / Double(max(1, frameCount - 1))  // 0...1
            if mode == .custom {
                // Freeform velocity editing: keyframes map local -> source.
                let local = p * layer.duration
                let src = TimeRemapMapping.sourceTime(
                    keyframes: layer.timeRemapKeyframes, local: local,
                    fallback: layer.trimStart + local * layer.speed)
                let maxSrc = max(layer.trimStart, layer.sourceDuration - 0.02)
                return min(max(src, 0), max(0.01, maxSrc))
            }
            let modeName: String
            switch mode {
            case .reverse: modeName = "reverse"
            case .rampIn: modeName = "rampIn"
            case .rampOut: modeName = "rampOut"
            case .freeze: modeName = "freeze"
            case .custom: modeName = "freeze"
            }
            let mapped = TimeRemapCurve.mapped(mode: modeName, p: p)
            // Stay a hair inside the source: requesting the exact end time
            // can fail and leave a black first frame on Reverse.
            return layer.trimStart + min(max(mapped, 0), 0.999) * sourceLen
        }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.5 / Double(outFPS),
                                                        preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.5 / Double(outFPS),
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
        let rgbSpace = CGColorSpaceCreateDeviceRGB()
        var lastImage: CGImage?
        var appended = 0
        for i in 0..<frameCount {
            // Never spin forever: bail if the writer failed or stalls.
            var waited = 0.0
            while !input.isReadyForMoreMediaData {
                if writer.status == .failed || writer.status == .cancelled {
                    return false
                }
                if waited > 15 { writer.cancelWriting(); return false }
                Thread.sleep(forTimeInterval: 0.005)
                waited += 0.005
            }
            let t = CMTime(seconds: sourceTime(forOutputFrame: i),
                           preferredTimescale: 600)
            var actual = CMTime.zero
            let cg = try? generator.copyCGImage(at: t, actualTime: &actual)
            if let cg { lastImage = cg }
            var buffer: CVPixelBuffer?
            if let pool = adaptor.pixelBufferPool {
                CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer)
            }
            if buffer == nil {
                let attrs: [String: Any] = [
                    kCVPixelBufferCGImageCompatibilityKey as String: true,
                    kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
                ]
                CVPixelBufferCreate(kCFAllocatorDefault, width, height,
                                    kCVPixelFormatType_32BGRA, attrs as CFDictionary,
                                    &buffer)
            }
            guard let buffer else { continue }
            autoreleasepool {
                if let image = lastImage {
                    let ci = CIImage(cgImage: image)
                    // Uniform scale + centre: never stretch aspect ratio.
                    let scale = max(CGFloat(width) / max(1, ci.extent.width),
                                    CGFloat(height) / max(1, ci.extent.height))
                    let scaled = ci.transformed(by: CGAffineTransform(
                        scaleX: scale, y: scale))
                    let dx = (CGFloat(width) - scaled.extent.width) / 2 - scaled.extent.origin.x
                    let dy = (CGFloat(height) - scaled.extent.height) / 2 - scaled.extent.origin.y
                    let centred = scaled.transformed(by: CGAffineTransform(
                        translationX: dx, y: dy))
                    ciContext.render(centred, to: buffer,
                                     bounds: CGRect(x: 0, y: 0, width: width, height: height),
                                     colorSpace: rgbSpace)
                } else {
                    // No frame yet: black frame keeps PTS continuous.
                    ciContext.render(CIImage(color: .black)
                                        .cropped(to: CGRect(x: 0, y: 0,
                                                            width: width, height: height)),
                                     to: buffer,
                                     bounds: CGRect(x: 0, y: 0, width: width, height: height),
                                     colorSpace: rgbSpace)
                }
            }
            let pts = CMTime(value: CMTimeValue(i), timescale: CMTimeScale(outFPS))
            if adaptor.append(buffer, withPresentationTime: pts) {
                appended += 1
            } else if writer.status == .failed {
                return false
            }
        }
        guard appended > 0 else { writer.cancelWriting(); return false }
        input.markAsFinished()
        let semaphore = DispatchSemaphore(value: 0)
        writer.finishWriting { semaphore.signal() }
        if semaphore.wait(timeout: .now() + 60) == .timedOut {
            writer.cancelWriting()
            return false
        }
        return writer.status == .completed
    }
}

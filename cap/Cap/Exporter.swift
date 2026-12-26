import Foundation
import AVFoundation
import UIKit
import Photos

@MainActor
final class CapExporter: ObservableObject {
    @Published var isExporting = false
    @Published var progress = 0.0
    @Published var status = ""
    @Published var exportedURL: URL? = nil

    /// Audio-only composition: clip audio (speed applied) + music + voice.
    static func audioComposition(project: CapProject,
                                 mediaURL: (String) -> URL) -> AVMutableComposition {
        let composition = AVMutableComposition()
        guard let track = composition.addMutableTrack(
            withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { return composition }
        var cursor = CMTime.zero
        for clip in project.clips {
            let clipDuration = CMTime(seconds: clip.duration, preferredTimescale: 600)
            if !clip.isImage, !clip.muted, clip.volume > 0 {
                let asset = AVURLAsset(url: mediaURL(clip.fileName))
                if let source = asset.tracks(withMediaType: .audio).first {
                    let range = CMTimeRange(
                        start: CMTime(seconds: clip.trimStart, preferredTimescale: 600),
                        duration: CMTime(seconds: clip.sourceSpan, preferredTimescale: 600))
                    try? track.insertTimeRange(range, of: source, at: cursor)
                    if clip.speed != 1 {
                        track.scaleTimeRange(
                            CMTimeRange(start: cursor,
                                        duration: CMTime(seconds: clip.sourceSpan,
                                                         preferredTimescale: 600)),
                            toDuration: clipDuration)
                    }
                }
            }
            cursor = CMTimeAdd(cursor, clipDuration)
        }
        func addTrack(_ audio: AudioTrack?) {
            guard let audio,
                  let t = composition.addMutableTrack(
                    withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { return }
            let asset = AVURLAsset(url: mediaURL(audio.fileName))
            guard let source = asset.tracks(withMediaType: .audio).first else { return }
            let available = max(0, audio.sourceDuration - audio.trimStart)
            let wanted = max(0, project.duration - audio.start)
            let span = min(available, wanted * max(0.1, audio.speed))
            guard span > 0.05 else { return }
            let range = CMTimeRange(
                start: CMTime(seconds: audio.trimStart, preferredTimescale: 600),
                duration: CMTime(seconds: span, preferredTimescale: 600))
            let at = CMTime(seconds: audio.start, preferredTimescale: 600)
            try? t.insertTimeRange(range, of: source, at: at)
            if audio.speed != 1 {
                t.scaleTimeRange(CMTimeRange(start: at, duration: range.duration),
                                 toDuration: CMTime(seconds: span / audio.speed,
                                                    preferredTimescale: 600))
            }
        }
        addTrack(project.music)
        addTrack(project.voice)
        return composition
    }

    func export(project: CapProject, resolution: Int,
                mediaURL: @escaping (String) -> URL) async {
        guard !project.clips.isEmpty else { status = "Add a clip first"; return }
        isExporting = true; progress = 0; exportedURL = nil
        status = "Rendering…"
        let size = project.ratio.size
        let scale = Double(resolution) / Double(min(size.w, size.h))
        let width = Int(Double(size.w) * scale) / 2 * 2
        let height = Int(Double(size.h) * scale) / 2 * 2
        let fps = max(1, project.fps)
        let totalFrames = max(1, Int(project.duration * Double(fps)))
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("cap-video-\(UUID().uuidString).mp4")
        let final = FileManager.default.temporaryDirectory
            .appendingPathComponent("Cap-\(UUID().uuidString).mp4")

        do {
            let writer = try AVAssetWriter(outputURL: tmp, fileType: .mp4)
            let settings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: width * height * 8,
                    AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                ],
            ]
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
            input.expectsMediaDataInRealTime = false
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(
                assetWriterInput: input,
                sourcePixelBufferAttributes: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                    kCVPixelBufferWidthKey as String: width,
                    kCVPixelBufferHeightKey as String: height,
                ])
            writer.add(input)
            writer.startWriting()
            writer.startSession(atSourceTime: .zero)

            for frame in 0..<totalFrames {
                while !input.isReadyForMoreMediaData {
                    try await Task.sleep(nanoseconds: 5_000_000)
                }
                let t = Double(frame) / Double(fps)
                let image = await Task.detached(priority: .userInitiated) {
                    CapRenderer.shared.frame(project: project, at: t,
                                             scale: scale, mediaURL: mediaURL)
                }.value
                guard let image, let cg = image.cgImage,
                      let pool = adaptor.pixelBufferPool else { continue }
                var buffer: CVPixelBuffer? = nil
                CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
                guard let buffer else { continue }
                CVPixelBufferLockBaseAddress(buffer, [])
                if let ctx = CGContext(
                    data: CVPixelBufferGetBaseAddress(buffer),
                    width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                        | CGBitmapInfo.byteOrder32Little.rawValue) {
                    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
                }
                CVPixelBufferUnlockBaseAddress(buffer, [])
                adaptor.append(buffer, withPresentationTime:
                    CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps)))
                progress = Double(frame) / Double(totalFrames) * 0.85
            }
            input.markAsFinished()
            await writer.finishWriting()
            guard writer.status == .completed else {
                throw writer.error ?? NSError(domain: "Cap", code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "Render failed"])
            }

            // Mux audio.
            status = "Adding audio…"
            let videoAsset = AVURLAsset(url: tmp)
            let audio = Self.audioComposition(project: project, mediaURL: mediaURL)
            let mix = AVMutableComposition()
            if let vTrack = mix.addMutableTrack(withMediaType: .video,
                                                preferredTrackID: kCMPersistentTrackID_Invalid),
               let source = videoAsset.tracks(withMediaType: .video).first {
                try vTrack.insertTimeRange(
                    CMTimeRange(start: .zero, duration: videoAsset.duration),
                    of: source, at: .zero)
            }
            for source in audio.tracks(withMediaType: .audio) {
                if let aTrack = mix.addMutableTrack(withMediaType: .audio,
                                                    preferredTrackID: kCMPersistentTrackID_Invalid) {
                    try? aTrack.insertTimeRange(
                        CMTimeRange(start: .zero, duration: videoAsset.duration),
                        of: source, at: .zero)
                }
            }
            // Volume / fade mix parameters.
            let audioMix = AVMutableAudioMix()
            var params: [AVMutableAudioMixInputParameters] = []
            let audioTracks = mix.tracks(withMediaType: .audio)
            for (i, t) in audioTracks.enumerated() {
                let p = AVMutableAudioMixInputParameters(track: t)
                if i == 0 {
                    // Clip-audio track: per-clip volume approximated by first clip.
                    p.setVolume(Float(project.clips.first?.volume ?? 1), at: .zero)
                } else if i == 1, let music = project.music {
                    p.setVolume(Float(music.volume), at: .zero)
                    if music.fadeIn > 0 {
                        p.setVolumeRamp(fromStartVolume: 0, toEndVolume: Float(music.volume),
                                        timeRange: CMTimeRange(
                                            start: CMTime(seconds: music.start, preferredTimescale: 600),
                                            duration: CMTime(seconds: music.fadeIn, preferredTimescale: 600)))
                    }
                    if music.fadeOut > 0 {
                        let end = project.duration
                        p.setVolumeRamp(fromStartVolume: Float(music.volume), toEndVolume: 0,
                                        timeRange: CMTimeRange(
                                            start: CMTime(seconds: max(0, end - music.fadeOut),
                                                          preferredTimescale: 600),
                                            duration: CMTime(seconds: music.fadeOut,
                                                             preferredTimescale: 600)))
                    }
                } else if let voice = project.voice {
                    p.setVolume(Float(voice.volume), at: .zero)
                }
                params.append(p)
            }
            audioMix.inputParameters = params

            guard let session = AVAssetExportSession(
                asset: mix, presetName: AVAssetExportPresetHighestQuality) else {
                throw NSError(domain: "Cap", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: "Export unavailable"])
            }
            session.outputURL = final
            session.outputFileType = .mp4
            session.audioMix = audioMix
            await session.export()
            guard session.status == .completed else {
                throw session.error ?? NSError(domain: "Cap", code: 3,
                    userInfo: [NSLocalizedDescriptionKey: "Export failed"])
            }
            progress = 1
            exportedURL = final
            status = "Exported — no watermark"
        } catch {
            status = "Export failed: \(error.localizedDescription)"
        }
        isExporting = false
    }

    func saveToPhotos() {
        guard let url = exportedURL else { return }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { [weak self] auth in
            guard auth == .authorized || auth == .limited else {
                Task { @MainActor in self?.status = "Photos access denied" }
                return
            }
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
            }) { success, _ in
                Task { @MainActor in
                    self?.status = success ? "Saved to Photos" : "Save failed"
                }
            }
        }
    }
}

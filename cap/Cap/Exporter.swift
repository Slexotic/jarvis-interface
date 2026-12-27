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

    /// One audible source in the audio build, aligned with a composition
    /// audio track (same order). Volume/fades are applied via an audio mix
    /// built from these segments, never by guessing track indices.
    struct AudioSegment {
        var volume: Double
        var fadeIn: Double
        var fadeOut: Double
        var start: Double   // project seconds
        var end: Double     // project seconds
    }
    struct AudioBuild {
        var composition: AVMutableComposition
        var segments: [AudioSegment]
    }

    /// Audio-only composition: main-clip audio at each clip's real timeline
    /// start (transition overlap included), overlay-clip audio, music and
    /// voice. One track per source so overlapping transition audio sums
    /// instead of shifting later clips. Reversed/frozen clips are silent:
    /// forward audio under reversed/frozen video would be wrong, and
    /// AVFoundation cannot reverse audio in a composition.
    static func audioBuild(project: CapProject,
                           mediaURL: (String) -> URL) -> AudioBuild {
        let composition = AVMutableComposition()
        var segments: [AudioSegment] = []

        func addSource(fileName: String, trimStart: Double, sourceSpan: Double,
                       start: Double, speed: Double, volume: Double,
                       fadeIn: Double, fadeOut: Double) {
            guard volume > 0, sourceSpan > 0.05, start < project.duration else { return }
            let asset = AVURLAsset(url: mediaURL(fileName))
            guard let source = asset.tracks(withMediaType: .audio).first else { return }
            // Clamp to the asset's real duration: a stale sourceDuration or
            // trim past the end makes insertTimeRange throw and lose audio.
            let assetDuration = asset.duration.seconds
            var span = sourceSpan
            if assetDuration.isFinite, assetDuration > 0 {
                span = min(span, assetDuration - trimStart)
            }
            // Do not run past the end of the project timeline.
            span = min(span, (project.duration - start) * max(0.1, speed))
            guard span > 0.05,
                  let track = composition.addMutableTrack(
                    withMediaType: .audio,
                    preferredTrackID: kCMPersistentTrackID_Invalid)
            else { return }
            let range = CMTimeRange(
                start: CMTime(seconds: max(0, trimStart), preferredTimescale: 600),
                duration: CMTime(seconds: span, preferredTimescale: 600))
            let at = CMTime(seconds: max(0, start), preferredTimescale: 600)
            do {
                try track.insertTimeRange(range, of: source, at: at)
            } catch {
                composition.removeTrack(track)
                return
            }
            let outDuration = span / max(0.1, speed)
            if speed != 1 {
                track.scaleTimeRange(
                    CMTimeRange(start: at, duration: range.duration),
                    toDuration: CMTime(seconds: outDuration, preferredTimescale: 600))
            }
            segments.append(AudioSegment(
                volume: min(max(volume, 0), 1.5),
                fadeIn: max(0, fadeIn), fadeOut: max(0, fadeOut),
                start: max(0, start), end: max(0, start) + outDuration))
        }

        for (i, clip) in project.clips.enumerated() {
            guard !clip.isImage, !clip.muted, !clip.reverse, !clip.freeze else { continue }
            addSource(fileName: clip.fileName, trimStart: clip.trimStart,
                      sourceSpan: clip.sourceSpan, start: project.clipStart(i),
                      speed: clip.speed, volume: clip.volume,
                      fadeIn: clip.audioFadeIn, fadeOut: clip.audioFadeOut)
        }
        for clip in project.overlayClips {
            guard !clip.isImage, !clip.muted, !clip.reverse, !clip.freeze else { continue }
            addSource(fileName: clip.fileName, trimStart: clip.trimStart,
                      sourceSpan: clip.sourceSpan, start: clip.startTime,
                      speed: clip.speed, volume: clip.volume,
                      fadeIn: clip.audioFadeIn, fadeOut: clip.audioFadeOut)
        }
        for audio in [project.music, project.voice] {
            guard let audio else { continue }
            addSource(fileName: audio.fileName, trimStart: audio.trimStart,
                      sourceSpan: max(0, audio.sourceDuration - audio.trimStart),
                      start: audio.start, speed: audio.speed,
                      volume: audio.volume,
                      fadeIn: audio.fadeIn, fadeOut: audio.fadeOut)
        }
        return AudioBuild(composition: composition, segments: segments)
    }

    static func audioComposition(project: CapProject,
                                 mediaURL: (String) -> URL) -> AVMutableComposition {
        audioBuild(project: project, mediaURL: mediaURL).composition
    }

    /// Volume/fade mix for tracks paired 1:1 with segments. Fade-out ends
    /// at the segment's real end (a short music track fades at its own end,
    /// not at the project end).
    static func audioMix(tracks: [AVAssetTrack],
                         segments: [AudioSegment]) -> AVMutableAudioMix {
        let mix = AVMutableAudioMix()
        var params: [AVMutableAudioMixInputParameters] = []
        for (track, seg) in zip(tracks, segments) {
            let p = AVMutableAudioMixInputParameters(track: track)
            let length = max(0.01, seg.end - seg.start)
            let fadeIn = min(seg.fadeIn, length)
            let fadeOut = min(seg.fadeOut, length - fadeIn)
            if fadeIn > 0 {
                p.setVolume(0, at: CMTime(seconds: seg.start, preferredTimescale: 600))
                p.setVolumeRamp(
                    fromStartVolume: 0, toEndVolume: Float(seg.volume),
                    timeRange: CMTimeRange(
                        start: CMTime(seconds: seg.start, preferredTimescale: 600),
                        duration: CMTime(seconds: fadeIn, preferredTimescale: 600)))
            } else {
                p.setVolume(Float(seg.volume),
                            at: CMTime(seconds: seg.start, preferredTimescale: 600))
            }
            if fadeOut > 0 {
                p.setVolumeRamp(
                    fromStartVolume: Float(seg.volume), toEndVolume: 0,
                    timeRange: CMTimeRange(
                        start: CMTime(seconds: seg.end - fadeOut, preferredTimescale: 600),
                        duration: CMTime(seconds: fadeOut, preferredTimescale: 600)))
            }
            params.append(p)
        }
        mix.inputParameters = params
        return mix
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
                    if writer.status == .failed || writer.status == .cancelled {
                        throw writer.error ?? NSError(domain: "Cap", code: 4,
                            userInfo: [NSLocalizedDescriptionKey: "Render failed"])
                    }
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
                if !adaptor.append(buffer, withPresentationTime:
                    CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps))),
                   writer.status == .failed {
                    throw writer.error ?? NSError(domain: "Cap", code: 5,
                        userInfo: [NSLocalizedDescriptionKey: "Render failed"])
                }
                progress = Double(frame) / Double(totalFrames) * 0.85
            }
            input.markAsFinished()
            await writer.finishWriting()
            guard writer.status == .completed else {
                throw writer.error ?? NSError(domain: "Cap", code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "Render failed"])
            }

            // Mux audio, pairing each built segment with its mux track so
            // volume/fades land on the right source even when a source
            // (e.g. music) is absent.
            status = "Adding audio…"
            let videoAsset = AVURLAsset(url: tmp)
            let built = Self.audioBuild(project: project, mediaURL: mediaURL)
            let mix = AVMutableComposition()
            if let vTrack = mix.addMutableTrack(withMediaType: .video,
                                                preferredTrackID: kCMPersistentTrackID_Invalid),
               let source = videoAsset.tracks(withMediaType: .video).first {
                try vTrack.insertTimeRange(
                    CMTimeRange(start: .zero, duration: videoAsset.duration),
                    of: source, at: .zero)
            }
            var muxTracks: [AVAssetTrack] = []
            var muxSegments: [AudioSegment] = []
            let builtTracks = built.composition.tracks(withMediaType: .audio)
            for (source, segment) in zip(builtTracks, built.segments) {
                guard let aTrack = mix.addMutableTrack(
                    withMediaType: .audio,
                    preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
                do {
                    try aTrack.insertTimeRange(
                        CMTimeRange(start: .zero, duration: videoAsset.duration),
                        of: source, at: .zero)
                    muxTracks.append(aTrack)
                    muxSegments.append(segment)
                } catch {
                    mix.removeTrack(aTrack)
                }
            }
            let audioMix = Self.audioMix(tracks: muxTracks, segments: muxSegments)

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

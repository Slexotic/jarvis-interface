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
    /// Snapshot of what exportedURL actually contains, so the
    /// sheet can label it stale after edits / project switches /
    /// settings changes instead of presenting an old (or another
    /// project's) video as the current export.
    @Published var exportedProject: CapProject? = nil
    @Published var exportedResolution = 0
    @Published var exportedFPS = 0
    @Published var savingToPhotos = false
    @Published var savedToPhotos = false
    private var cancelRequested = false
    func cancelExport() { cancelRequested = true }

    /// One audible source in the audio build, aligned with a composition
    /// audio track (same order). Volume/fades are applied via an audio mix
    /// built from these segments, never by guessing track indices.
    struct AudioSegment {
        var volume: Double
        var fadeIn: Double
        var fadeOut: Double
        var start: Double   // project seconds
        var end: Double     // project seconds
        // Ramp endpoints as fractions of volume, for a fade that
        // spans several speed-curve segments (each segment ramps
        // only its slice instead of restarting from silence).
        var fadeInFrom = 0.0
        var fadeInTo = 1.0
        var fadeOutFrom = 1.0
        var fadeOutTo = 0.0
        // Auto-ducking spans (project seconds) + level for music /
        // stacked non-voice segments; empty = no ducking.
        var duckIntervals: [(start: Double, end: Double)] = []
        var duckLevel = 1.0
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
                       fadeIn: Double, fadeOut: Double,
                       fadeInFrom: Double = 0, fadeInTo: Double = 1,
                       fadeOutFrom: Double = 1, fadeOutTo: Double = 0,
                       duckIntervals: [(start: Double, end: Double)] = [],
                       duckLevel: Double = 1) {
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
                start: max(0, start), end: max(0, start) + outDuration,
                fadeInFrom: min(max(fadeInFrom, 0), 1),
                fadeInTo: min(max(fadeInTo, 0), 1),
                fadeOutFrom: min(max(fadeOutFrom, 0), 1),
                fadeOutTo: min(max(fadeOutTo, 0), 1),
                duckIntervals: duckIntervals,
                duckLevel: min(max(duckLevel, 0), 1)))
        }

        // Speed-curve clips: slice audio into segments that follow the
        // curve mapping, so sound stays in sync with the picture
        // instead of drifting at constant speed.
        func addClipAudio(_ clip: Clip, start: Double,
                          fadeIn: Double? = nil, fadeOut: Double? = nil) {
            let totalFadeIn = fadeIn ?? clip.audioFadeIn
            let totalFadeOut = fadeOut ?? clip.audioFadeOut
            guard clip.speedCurve != .normal else {
                addSource(fileName: clip.fileName, trimStart: clip.trimStart,
                          sourceSpan: clip.sourceSpan, start: start,
                          speed: clip.speed, volume: clip.volume,
                          fadeIn: totalFadeIn, fadeOut: totalFadeOut)
                return
            }
            let steps = 24
            for step in 0..<steps {
                let p0 = Double(step) / Double(steps)
                let p1 = Double(step + 1) / Double(steps)
                let srcStart = clip.trimStart
                    + clip.speedCurve.map(p0) * clip.sourceSpan
                let srcSpan = (clip.speedCurve.map(p1)
                    - clip.speedCurve.map(p0)) * clip.sourceSpan
                let outSpan = clip.duration / Double(steps)
                guard srcSpan > 0.02, outSpan > 0 else { continue }
                // Slice a fade longer than one segment across the
                // segments it spans; capping it to the first/last
                // segment truncated transition crossfades.
                let segStart = p0 * clip.duration
                let segEnd = segStart + outSpan
                var segFadeIn = 0.0, segFadeInFrom = 0.0, segFadeInTo = 1.0
                if totalFadeIn > 0, segStart < totalFadeIn {
                    segFadeIn = min(outSpan, totalFadeIn - segStart)
                    segFadeInFrom = segStart / totalFadeIn
                    segFadeInTo = min(1, segEnd / totalFadeIn)
                }
                var segFadeOut = 0.0, segFadeOutFrom = 1.0, segFadeOutTo = 0.0
                let fadeOutStart = clip.duration - totalFadeOut
                if totalFadeOut > 0, segEnd > fadeOutStart {
                    segFadeOut = min(outSpan, segEnd - fadeOutStart)
                    segFadeOutFrom = min(1, max(0, (clip.duration
                        - max(segStart, fadeOutStart)) / totalFadeOut))
                    segFadeOutTo = max(0, (clip.duration - segEnd)
                                       / totalFadeOut)
                }
                addSource(fileName: clip.fileName, trimStart: srcStart,
                          sourceSpan: srcSpan, start: start + segStart,
                          speed: srcSpan / outSpan, volume: clip.volume,
                          fadeIn: segFadeIn, fadeOut: segFadeOut,
                          fadeInFrom: segFadeInFrom, fadeInTo: segFadeInTo,
                          fadeOutFrom: segFadeOutFrom,
                          fadeOutTo: segFadeOutTo)
            }
        }
        for (i, clip) in project.clips.enumerated() {
            guard !clip.isImage, !clip.muted, !clip.reverse, !clip.freeze else { continue }
            let fades = transitionAudioFades(project: project, index: i)
            addClipAudio(clip, start: project.clipStart(i),
                         fadeIn: fades.fadeIn, fadeOut: fades.fadeOut)
        }
        for clip in project.overlayClips {
            guard !clip.isImage, !clip.muted, !clip.reverse, !clip.freeze else { continue }
            addClipAudio(clip, start: clip.startTime)
        }
        // Music, voice and every stacked extra audio clip. Music and
        // stacked non-voice audio duck under voice when enabled;
        // the voice slot and stacked voice takes never duck.
        let duckSpans = project.duckIntervals
        if let music = project.music {
            addSource(fileName: music.fileName, trimStart: music.trimStart,
                      sourceSpan: music.sourceSpan,
                      start: music.start, speed: music.speed,
                      volume: music.volume,
                      fadeIn: music.fadeIn, fadeOut: music.fadeOut,
                      duckIntervals: duckSpans,
                      duckLevel: project.duckLevel)
        }
        if let voice = project.voice {
            addSource(fileName: voice.fileName, trimStart: voice.trimStart,
                      sourceSpan: voice.sourceSpan,
                      start: voice.start, speed: voice.speed,
                      volume: voice.volume,
                      fadeIn: voice.fadeIn, fadeOut: voice.fadeOut)
        }
        for audio in project.audioClips {
            addSource(fileName: audio.fileName, trimStart: audio.trimStart,
                      sourceSpan: audio.sourceSpan,
                      start: audio.start, speed: audio.speed,
                      volume: audio.volume,
                      fadeIn: audio.fadeIn, fadeOut: audio.fadeOut,
                      duckIntervals: audio.isVoice ? [] : duckSpans,
                      duckLevel: project.duckLevel)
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
            // One envelope (fades x ducking) as sequential ramps:
            // separate fade and duck ramps would overlap and fight.
            let points = audioEnvelopePoints(
                start: seg.start, end: seg.end,
                fadeIn: seg.fadeIn, fadeOut: seg.fadeOut,
                fadeInFrom: seg.fadeInFrom, fadeInTo: seg.fadeInTo,
                fadeOutFrom: seg.fadeOutFrom, fadeOutTo: seg.fadeOutTo,
                duckIntervals: seg.duckIntervals,
                duckLevel: seg.duckLevel)
            if let first = points.first {
                p.setVolume(Float(seg.volume * first.fraction),
                            at: CMTime(seconds: first.time,
                                       preferredTimescale: 600))
            }
            for i in points.indices.dropFirst() {
                let a = points[i - 1], b = points[i]
                guard b.time - a.time > 0.001 else { continue }
                p.setVolumeRamp(
                    fromStartVolume: Float(seg.volume * a.fraction),
                    toEndVolume: Float(seg.volume * b.fraction),
                    timeRange: CMTimeRange(
                        start: CMTime(seconds: a.time,
                                      preferredTimescale: 600),
                        duration: CMTime(seconds: b.time - a.time,
                                         preferredTimescale: 600)))
            }
            params.append(p)
        }
        mix.inputParameters = params
        return mix
    }

    func export(project: CapProject, resolution: Int, fps exportFPS: Int? = nil,
                mediaURL: @escaping (String) -> URL) async {
        guard !isExporting else { return }
        guard !project.clips.isEmpty else { status = "Add a clip first"; return }
        isExporting = true; progress = 0; cancelRequested = false
        // savedToPhotos resets on success only: resetting here let
        // a failed re-export re-save the previous file as a
        // duplicate while calling it the new export.
        // Keep the previous export until the new one succeeds: a
        // failed/cancelled re-export used to delete the only copy.
        let previousExport = exportedURL
        status = "Rendering…"
        let size = project.ratio.size
        let scale = Double(resolution) / Double(min(size.w, size.h))
        let dims = exportDimensions(ratio: project.ratio,
                                    resolution: resolution)
        let width = dims.w, height = dims.h
        let fps = min(max(exportFPS ?? project.fps, 1), 60)
        let totalFrames = max(1, Int(ceil(project.duration * Double(fps))))
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("cap-video-\(UUID().uuidString).mp4")
        // Final export lives in Documents/exports (tmp can be purged
        // by iOS while the share sheet is open); old exports pruned.
        let docs = FileManager.default.urls(for: .documentDirectory,
                                            in: .userDomainMask)[0]
        let exportsDir = docs.appendingPathComponent("exports", isDirectory: true)
        try? FileManager.default.createDirectory(at: exportsDir,
                                                 withIntermediateDirectories: true)
        let final = exportsDir
            .appendingPathComponent("Cap-\(UUID().uuidString).mp4")

        do {
            let writer = try AVAssetWriter(outputURL: tmp, fileType: .mp4)
            let settings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: exportBitRate(width: width, height: height, fps: fps),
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
            guard writer.startWriting() else {
                throw writer.error ?? NSError(domain: "Cap", code: 6,
                    userInfo: [NSLocalizedDescriptionKey: "Render could not start"])
            }
            writer.startSession(atSourceTime: .zero)
            var appendedFrames = 0

            for frame in 0..<totalFrames {
                if cancelRequested { throw CancellationError() }
                while !input.isReadyForMoreMediaData {
                    if cancelRequested { throw CancellationError() }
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
                guard adaptor.append(buffer, withPresentationTime:
                    CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps)))
                else {
                    throw writer.error ?? NSError(domain: "Cap", code: 5,
                        userInfo: [NSLocalizedDescriptionKey: "Render failed"])
                }
                appendedFrames += 1
                progress = Double(frame) / Double(totalFrames) * 0.85
            }
            guard !exportFramesFailed(total: totalFrames,
                                      appended: appendedFrames) else {
                throw NSError(domain: "Cap", code: 7,
                    userInfo: [NSLocalizedDescriptionKey:
                        "Render failed — frames could not be produced"])
            }
            input.markAsFinished()
            status = "Finishing render…"
            await writer.finishWriting()
            if cancelRequested { throw CancellationError() }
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
            if cancelRequested { throw CancellationError() }
            let mix = AVMutableComposition()
            guard let vTrack = mix.addMutableTrack(withMediaType: .video,
                                                preferredTrackID: kCMPersistentTrackID_Invalid),
               let source = videoAsset.tracks(withMediaType: .video).first else {
                throw NSError(domain: "Cap", code: 8,
                    userInfo: [NSLocalizedDescriptionKey: "Render produced no video"])
            }
            try vTrack.insertTimeRange(
                CMTimeRange(start: .zero, duration: videoAsset.duration),
                of: source, at: .zero)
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
            // Poll instead of await session.export(): Cancel during
            // the audio-mux phase did nothing (the flag was only
            // checked before it) and the bar sat at 85% throughout.
            session.exportAsynchronously(completionHandler: {})
            while session.status == .waiting || session.status == .exporting {
                if cancelRequested { session.cancelExport() }
                progress = 0.85 + 0.15 * Double(session.progress)
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            if cancelRequested { throw CancellationError() }
            guard session.status == .completed else {
                throw session.error ?? NSError(domain: "Cap", code: 3,
                    userInfo: [NSLocalizedDescriptionKey: "Export failed"])
            }
            progress = 1
            if let previousExport, previousExport != final {
                try? FileManager.default.removeItem(at: previousExport)
            }
            exportedURL = final
            exportedProject = project
            exportedResolution = resolution
            exportedFPS = fps
            savedToPhotos = false
            status = "Exported — no watermark"
            pruneExports(in: exportsDir, keeping: final)
        } catch is CancellationError {
            status = "Export cancelled"
            try? FileManager.default.removeItem(at: final)
        } catch {
            status = "Export failed: \(error.localizedDescription)"
            try? FileManager.default.removeItem(at: final)
        }
        try? FileManager.default.removeItem(at: tmp)
        isExporting = false
    }

    private func pruneExports(in dir: URL, keeping current: URL) {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.contentModificationDateKey]))
            ?? []
        let sorted = files.filter { $0.pathExtension == "mp4" }.sorted {
            let a = (try? $0.resourceValues(
                forKeys: [.contentModificationDateKey]))?.contentModificationDate
                ?? .distantPast
            let b = (try? $1.resourceValues(
                forKeys: [.contentModificationDateKey]))?.contentModificationDate
                ?? .distantPast
            return a > b
        }
        for file in sorted.dropFirst(3) where file != current {
            try? FileManager.default.removeItem(at: file)
        }
    }

    func saveToPhotos() {
        guard let url = exportedURL, !savingToPhotos, !savedToPhotos else { return }
        savingToPhotos = true
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { [weak self] auth in
            guard auth == .authorized || auth == .limited else {
                Task { @MainActor in
                    self?.savingToPhotos = false
                    self?.status = "Photos access denied"
                }
                return
            }
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
            }) { success, error in
                Task { @MainActor in
                    self?.savingToPhotos = false
                    self?.savedToPhotos = success
                    self?.status = success ? "Saved to Photos"
                        : "Save failed: \(error?.localizedDescription ?? "unknown error")"
                }
            }
        }
    }
}

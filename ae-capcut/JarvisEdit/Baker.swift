import Foundation
import AVFoundation
import CoreMedia
import CoreVideo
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

    /// Same-file check that survives case-insensitive APFS and
    /// Unicode normalization variants (Clip.mp4 vs clip.mp4 would
    /// otherwise pass a path compare and the bake would delete the
    /// source clip).
    static func sameFile(_ a: URL, _ b: URL) -> Bool {
        let pa: String = a.resolvingSymlinksInPath().standardizedFileURL.path
        let pb: String = b.resolvingSymlinksInPath().standardizedFileURL.path
        if pa.lowercased() == pb.lowercased() { return true }
        let ia: (any NSCopying & NSObjectProtocol & Sendable)? = try? a.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
        let ib: (any NSCopying & NSObjectProtocol & Sendable)? = try? b.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
        if let ia, let ib { return (ia as AnyObject).isEqual(ib) }
        return false
    }

    /// Render `layer`'s source range through the time mapping into `dest`.
    /// Returns true on success. Runs synchronously; call off the main thread.
    static func bake(layer: JELayer, sourceURL: URL, destURL: URL,
                     fps: Int, mode: Mode,
                     progress: ((Double) -> Void)? = nil,
                     shouldCancel: (() -> Bool)? = nil) -> Bool {
        let durOK: Bool = layer.duration.isFinite && layer.duration > 0
        let spdOK: Bool = layer.speed.isFinite && layer.speed > 0
        let trimOK: Bool = layer.trimStart.isFinite && layer.trimStart >= 0
        let srcOK: Bool = layer.sourceDuration.isFinite
        let fpsOK: Bool = fps > 0 && fps <= 240
        guard durOK, spdOK, trimOK, srcOK, fpsOK,
              !sameFile(sourceURL, destURL) else { return false }
        let asset = AVURLAsset(url: sourceURL)
        let assetDuration = asset.duration.seconds
        guard assetDuration.isFinite, assetDuration > 0,
              layer.trimStart < assetDuration else { return false }
        guard let track = asset.tracks(withMediaType: .video).first else { return false }
        // Clamp to the VIDEO track end, not asset duration: audio
        // can run longer (screen recordings) and frames past the
        // video end fail generation.
        let trackEnd = track.timeRange.start.seconds
            + track.timeRange.duration.seconds
        let videoDuration = trackEnd.isFinite && trackEnd > 0
            ? min(assetDuration, trackEnd) : assetDuration
        // Edit-list tracks can start after 0: sampling before the
        // first frame failed the whole bake though preview (via
        // trackInsertRange) plays the clip fine.
        let trackStart = track.timeRange.start.seconds
        let effectiveTrim = max(layer.trimStart,
                                trackStart.isFinite ? max(trackStart, 0) : 0)
        guard effectiveTrim < videoDuration else { return false }
        // Reverse/ramp map the full source range: past-end would
        // silently stretch timing vs preview. Refuse here, not only
        // in the caller (sourceDuration can be 0 on old projects).
        if mode == .reverse || mode == .rampIn || mode == .rampOut {
            guard layer.duration * layer.speed
                    <= videoDuration - effectiveTrim + 0.05
            else { return false }
        }
        let natural = track.naturalSize.applying(track.preferredTransform)
        guard natural.width.isFinite, natural.height.isFinite,
              abs(natural.width) >= 2, abs(natural.height) >= 2,
              abs(natural.width) <= 16384, abs(natural.height) <= 16384
        else { return false }
        // Area + per-side caps, aspect preserved (Models, tested);
        // extreme panoramas refuse instead of distorting.
        guard let dims = bakeDimensions(width: Int(abs(natural.width)),
                                        height: Int(abs(natural.height)))
        else { return false }
        let width = dims.width
        let height = dims.height

        // Long clips bake at a reduced frame rate instead of truncating:
        // the baked file must cover the layer's full duration, with a
        // hard frame ceiling so a huge layer can't bake for hours.
        guard layer.duration <= 600 else { return false }
        let outFPS = min(max(bakeOutputFPS(duration: layer.duration,
                                           fps: fps), 1), 240)
        let frameCount = max(1, Int((layer.duration * Double(outFPS)).rounded()))  // 2 forced a PTS past endSession on sub-frame clips
        let sourceLen = min(layer.duration * layer.speed,
                            max(0.01, videoDuration - effectiveTrim))

        func sourceTime(forOutputFrame i: Int) -> Double {
            // Sample each output frame midpoint p=(i+0.5)/frameCount;
            // the old i/(n-1) sped motion by n/(n-1) on short bakes.
            let p = (Double(i) + 0.5) / Double(frameCount)
            if mode == .custom {
                // Freeform velocity editing: keyframes map local -> source.
                let local = p * layer.duration
                let src = TimeRemapMapping.sourceTime(
                    keyframes: layer.timeRemapKeyframes, local: local,
                    fallback: layer.trimStart + local * layer.speed)
                // Remap values are absolute source times: pre-trim
                // sampling is valid AE behaviour, clamp only to
                // the track's first frame.
                let minSrc = trackStart.isFinite ? max(trackStart, 0) : 0
                let maxSrc = max(minSrc, videoDuration - 0.02)
                return min(max(src, minSrc), max(0.01, maxSrc))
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
            // Clamp in seconds: 0.999 fraction ate 0.6s+ on long clips.
            let inside = min(max(mapped, 0) * sourceLen,
                             max(0, sourceLen - min(0.02, sourceLen / 2)))
            return effectiveTrim + inside
        }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        // Tolerance from SOURCE rate: reduced outFPS on long
        // bakes made tolerance a full source frame, duplicating/
        // skipping frames in reverse/ramps.
        let srcFPS = track.nominalFrameRate.isFinite
            ? Double(track.nominalFrameRate) : 0
        // Half a SOURCE frame guarantees a nearest frame exists;
        // max(outFPS,...) made tolerance tighter than frame
        // spacing for 24fps sources in 30fps comps.
        let tolFPS = srcFPS > 0 ? min(srcFPS, 240) : Double(outFPS)
        // Widen to half output interval min: VFR sources have
        // gaps far beyond nominal frame spacing; generator
        // returns closest frame, CFR accuracy unchanged.
        let tol = max(0.5 / tolFPS, 0.5 / Double(max(1, outFPS)))
        generator.requestedTimeToleranceBefore = CMTime(seconds: tol,
                                                        preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: tol,
                                                       preferredTimescale: 600)
        generator.maximumSize = CGSize(width: width, height: height)

        // Free-space precheck: a 600s bake can reach ~177MB and
        // filling the phone breaks autosave too.
        let estBytes = Int64(min(12_000_000.0,
                                 max(500_000.0, Double(width * height * outFPS) * 0.19))
                             * layer.duration / 8) + 10_000_000
        // Bind the inner optional too: `try?` alone leaves Int64??,
        // and nil < estBytes is true — every bake refused on volumes
        // that don't report capacity.
        if let values = try? destURL.deletingLastPathComponent()
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let free = values.volumeAvailableCapacityForImportantUsage,
           free < estBytes {
            return false
        }
        // Bake to a temp sibling and move over dest only on success:
        // a failed re-bake must not destroy the previous good bake,
        // and no failure path may leave a partial at destURL.
        let tempURL = destURL.deletingLastPathComponent()
            .appendingPathComponent(".bake-tmp-\(UUID().uuidString).mp4")
        var bakeSucceeded = false
        defer {
            if !bakeSucceeded {
                try? FileManager.default.removeItem(at: tempURL)
            }
        }
        guard let writer = try? AVAssetWriter(outputURL: tempURL, fileType: .mp4)
        else { return false }
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: min(12_000_000, max(500_000, Int(Double(width * height * outFPS) * 0.19))),
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoMaxKeyFrameIntervalKey: max(1, outFPS)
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

        let ciContext = CIContext(options: [.workingColorSpace: CGColorSpaceCreateDeviceRGB(), .cacheIntermediates: false])  // match compositor: no color shift on bake
        let rgbSpace = CGColorSpaceCreateDeviceRGB()
        var lastImage: CGImage?
        var appended = 0
        var generated = 0
        var failureRun = 0
        var appendFailures = 0
        var appendFailureRun = 0
        var longestAppendFailureRun = 0
        var longestFailureRun = 0
        var firstFrameGenerated = false
        for i in 0..<frameCount {
            if shouldCancel?() == true {
                writer.cancelWriting()
                try? FileManager.default.removeItem(at: tempURL)
                return false
            }
            if i % 8 == 0 { progress?(Double(i) / Double(frameCount)) }
            // Never spin forever: bail if the writer failed or stalls.
            var waited = 0.0
            while !input.isReadyForMoreMediaData {
                if shouldCancel?() == true {
                    writer.cancelWriting()
                    // tempURL, not destURL: a cancelled re-bake
                    // must not destroy the previous good bake.
                    try? FileManager.default.removeItem(at: tempURL)
                    return false
                }
                if writer.status == .failed || writer.status == .cancelled {
                    return false
                }
                if waited > 15 { writer.cancelWriting(); return false }
                Thread.sleep(forTimeInterval: 0.005)
                waited += 0.005
            }
            // Freeze needs one decoded frame; re-generating it hundreds
            // of times is pure battery/thermal waste.
            var frameGenerated = false
            if mode != .freeze || lastImage == nil {
                let t = CMTime(seconds: sourceTime(forOutputFrame: i),
                               preferredTimescale: 600)
                var actual = CMTime.zero
                // Pool per frame: decode intermediates autoreleased
                // outside a pool accumulate for the whole bake
                // (up to ~3600 frames on the GCD queue).
                let cg: CGImage? = autoreleasepool {
                    try? generator.copyCGImage(at: t, actualTime: &actual)
                }
                if let cg { lastImage = cg; generated += 1; frameGenerated = true }
            } else {
                generated += 1  // frame reused by design, not dropped
                frameGenerated = true
            }
            if i == 0 { firstFrameGenerated = frameGenerated }
            if frameGenerated {
                failureRun = 0
            } else {
                failureRun += 1
                longestFailureRun = max(longestFailureRun, failureRun)
            }
            // Early abort when the final gate is already
            // unreachable — don't burn the full bake (freeze
            // retries the identical failing time every frame).
            if !firstFrameGenerated
                || longestFailureRun > max(2, outFPS / 2) {
                writer.cancelWriting(); return false
            }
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
            guard let buffer else { writer.cancelWriting(); return false }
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
                appendFailureRun = 0
            } else if writer.status == .failed {
                return false
            } else {
                appendFailures += 1
                appendFailureRun += 1
                longestAppendFailureRun = max(longestAppendFailureRun,
                                              appendFailureRun)
                // Aggregate 10% alone passed a concentrated frozen
                // stretch; same longest-run gate as generation.
                if Double(appendFailures) > Double(frameCount) * 0.1
                    || longestAppendFailureRun > max(2, outFPS / 2) {
                    writer.cancelWriting(); return false
                }
            }
        }
        // All-black / mostly-dropped output is failure, not success:
        // caller keeps the original clip instead of a black replacement.
        // Generated too, not just appended: failed decodes reuse the
        // last frame / black and still append — a frozen-headed bake
        // must fail so the caller keeps the original clip.
        // Aggregate 90% alone permits a concentrated black head or
        // frozen mid-section; first frame + longest failure run
        // (over ~0.5s) fail the bake too.
        guard appended > 0, generated > 0, firstFrameGenerated,
              longestFailureRun <= max(2, outFPS / 2),
              Double(appended) >= Double(frameCount) * 0.98,
              Double(generated) >= Double(frameCount) * 0.98
        else { writer.cancelWriting(); return false }
        // Exact layer duration: frameCount rounding left +-half
        // frame (worse on very short clips) vs the swapped layer.
        writer.endSession(atSourceTime: CMTime(seconds: layer.duration,
                                               preferredTimescale: 600))
        input.markAsFinished()
        let semaphore = DispatchSemaphore(value: 0)
        // Capture writer: on the 10-min timeout return below, the
        // writer must not deallocate mid-finalize.
        writer.finishWriting { [writer] in _ = writer; semaphore.signal() }
        // Never cancelWriting after finishWriting: the writer may
        // still finalize destURL after we return, and the caller
        // deletes/reuses that file. Wait for real completion; a
        // cancel during finalizing is honoured by the caller
        // discarding the result.
        // No timeout return: returning while the writer still
        // finalizes lets the caller delete destURL under it (the
        // race above). Finalizing is seconds in practice; if it
        // ever wedges, the bg-task expiration path reports it.
        // 10-minute cap: a wedged finalize (disk-full) must not stick
        // isBaking forever. Returning late is safe enough here: the
        // caller discards/deletes destURL, and unlinking under the
        // writer on APFS leaves it writing an orphaned inode.
        let finishDeadline = Date().addingTimeInterval(600)
        while semaphore.wait(timeout: .now() + 0.25) == .timedOut {
            if shouldCancel?() == true { return false }
            if Date() > finishDeadline { return false }
        }
        guard writer.status == .completed else { return false }
        do {
            // Atomic replace when dest exists: delete-then-move
            // lost the previous bake if killed between the two.
            if FileManager.default.fileExists(atPath: destURL.path) {
                _ = try FileManager.default.replaceItemAt(destURL,
                                                          withItemAt: tempURL)
            } else {
                try FileManager.default.moveItem(at: tempURL, to: destURL)
            }
        } catch { return false }
        bakeSucceeded = true
        progress?(1)
        return true
    }
}

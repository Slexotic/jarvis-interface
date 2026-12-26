import Foundation
import AVFoundation
import CoreMedia
import CoreVideo
import CoreImage
import ImageIO
import UIKit

// MARK: - Composition building (preview and export share this exact path)

struct BuiltComposition {
    let composition: AVMutableComposition
    let videoComposition: AVMutableVideoComposition
    let audioMix: AVMutableAudioMix
    let duration: Double
    var warnings: [String] = []
}

enum CompositionBuilder {
    /// LUT validation cache: path|size|mtime -> parseable. Builds run
    /// ~8x/sec during slider drags; never re-parse a cube per build.
    private static var lutValidCache: [String: Bool] = [:]
    private static let lutValidLock = NSLock()
    /// Memory-warning purge (dictionary cache; NSCaches self-purge).
    static func purgeCaches() {
        lutValidLock.lock(); lutValidCache.removeAll(); lutValidLock.unlock()
    }
    static func lutParseable(url: URL) -> Bool? {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        guard let attrs else { return nil }
        let stamp = "\(url.path)|\((attrs[.size] as? NSNumber)?.int64Value ?? 0)"
            + "|\((attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
        lutValidLock.lock()
        let hit = lutValidCache[stamp]
        lutValidLock.unlock()
        if let hit { return hit }
        // 16MB cap like loadCube + negative-cache decode failures:
        // an unbounded/repeated read per rebuild spiked memory.
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        guard size <= 16_000_000,
              let raw = try? Data(contentsOf: url)
        else {
            lutValidLock.lock()
            if lutValidCache.count > 64, let k = lutValidCache.keys.first {
                lutValidCache.removeValue(forKey: k)
            }
            lutValidCache[stamp] = false
            lutValidLock.unlock()
            return false
        }
        // Same decoder as render path (UTF-16/32, lossy Latin-1):
        // strict UTF-8 here false-warned on LUTs that render fine.
        let ok = CubeLUT.parse(EffectEngine.decodeCubeText(raw)) != nil
        lutValidLock.lock()
        if lutValidCache.count > 64, let k = lutValidCache.keys.first {
            lutValidCache.removeValue(forKey: k)
        }
        lutValidCache[stamp] = ok
        lutValidLock.unlock()
        return ok
    }

    static func build(project: JEProject, renderScale: Double = 1,
                      forExport: Bool = false,
                      mediaURL: (String) -> URL) -> BuiltComposition {
        // Build-entry hardening (defensive): load-sanitize clamps
        // these, but in-memory hostile values would make invalid
        // CMTimes / trap CMTimeScale / blow raster sizes. Cheap
        // targeted clamps, not full sanitize per rebuild.
        var project = project
        project.width = min(max(project.width, 16), 4096)
        project.height = min(max(project.height, 16), 4096)
        if project.width * project.height > 3840 * 2160 {
            let s = (3840.0 * 2160.0
                     / Double(project.width * project.height)).squareRoot()
            project.width = max(16, Int(Double(project.width) * s))
            project.height = max(16, Int(Double(project.height) * s))
        }
        if ![24, 30, 60].contains(project.fps) { project.fps = 30 }
        for i in project.layers.indices {
            let l = project.layers[i]
            project.layers[i].start = l.start.isFinite
                ? min(max(l.start, 0), 3600) : 0
            project.layers[i].duration = l.duration.isFinite
                ? min(max(l.duration, 0.05), 3600) : 1
            project.layers[i].speed = l.speed.isFinite
                ? min(max(l.speed, 0.1), 4) : 1
        }
        if var audio = project.audio {
            audio.start = audio.start.isFinite
                ? min(max(audio.start, 0), 3600) : 0
            project.audio = audio
        }
        // AE Guide Layers show in preview but never render/export.
        func visible(_ l: JELayer) -> Bool { l.enabled && !(forExport && l.guideLayer) }
        let composition = AVMutableComposition()
        // Guide Layers never export — including their tail: a guide
        // past the last real layer must not add a black export tail.
        // Fixed comp duration still wins (Composition Settings).
        let totalDuration: Double = {
            // Build-entry clamp: sanitize caps on load, but in-memory
            // NaN/huge duration makes invalid CMTimes (uncatchable
            // NSException in insertEmptyTimeRange).
            let safeDuration = project.duration.isFinite
                ? min(max(project.duration, 0.1), 3600) : 0.1
            guard forExport, project.fixedDuration == nil else { return safeDuration }
            // Visible layers only: a disabled/solo-hidden long
            // layer must not add a silent black export tail.
            let soloOn = project.layers.contains {
                $0.solo && $0.enabled && !$0.guideLayer
            }
            let realEnd = project.layers.filter {
                $0.enabled && !$0.guideLayer && (!soloOn || $0.solo)
            }.map { $0.end }.filter { $0.isFinite }.max() ?? 0
            return realEnd > 0 ? min(realEnd, 3600) : safeDuration
        }()
        var snapshots: [LayerSnapshot] = []
        var warnings: [String] = []
        var warningOverflow = 0
        func warn(_ message: String) {
            // Count-only past 19: 500 layers x 50 unknown effects
            // built 25k strings per rebuild (cycle 1222).
            if warnings.count < 19 { warnings.append(message) }
            else { warningOverflow += 1 }
        }
        var canvasTrackID: CMPersistentTrackID = kCMPersistentTrackID_Invalid
        var audioParams: [AVMutableAudioMixInputParameters] = []

        // Canvas track guarantees composition duration even for text-only projects.
        if let canvas = composition.addMutableTrack(withMediaType: .video,
                                                    preferredTrackID: kCMPersistentTrackID_Invalid) {
            canvas.insertEmptyTimeRange(CMTimeRange(start: .zero,
                                                    duration: CMTime(seconds: totalDuration, preferredTimescale: 600)))
            canvasTrackID = canvas.trackID
        } else {
            warn("Could not create the composition canvas track — text-only sections may render short")
        }

        // Render order: back layer first. project.layers[0] is the front.
        let anySolo = project.layers.contains { $0.solo && visible($0) }
        if anySolo && !project.layers.contains(where: {
            $0.solo && visible($0) && $0.kind != .null && $0.kind != .adjustment
        }) {
            warn("Solo is on for a Null/Adjustment layer — video layers are hidden")
        }
        // Track mattes: the layer above a matted layer is consumed as its
        // matte (not rendered standalone), like the tutorials.
        var matteSourceID: [UUID: UUID] = [:]
        var consumedIDs: Set<UUID> = []
        for i in project.layers.indices
        where project.layers[i].matteMode != "none" {
            let layer = project.layers[i]
            // Only consume the layer above when a matte can actually be
            // applied: adjustment/null layers have no matte path, the
            // front layer has nothing above it, and a null/adjustment
            // source produces no matte image. Otherwise the layer above
            // would vanish with no matte applied.
            // A hidden or soloed-out base layer must not consume the
            // layer above it.
            if visible(layer), anySolo, !layer.solo, i > 0,
               project.layers[i - 1].solo, project.layers[i - 1].enabled {
                warn("Solo is on \(project.layers[i - 1].name) (matte source) but not \(layer.name) — both are hidden")
            }
            guard layer.enabled, !anySolo || layer.solo else { continue }
            // Guide base never exports: don't consume its matte
            // source in export (source renders standalone there).
            if forExport, layer.guideLayer { continue }
            guard layer.kind != .adjustment, layer.kind != .null, i > 0 else {
                warn("Track Matte on \(layer.name) needs a layer above it and can't be on an Adjustment/Null layer")
                continue
            }
            let source = project.layers[i - 1]
            guard source.enabled else {
                warn("Track Matte source \(source.name) is hidden — no matte applied")
                continue
            }
            if forExport, source.guideLayer {
                warn("Track Matte source above \(layer.name) is a Guide Layer — guides never export, so no matte is applied in the export")
                continue
            }
            guard source.kind != .null, source.kind != .adjustment else {
                warn("Track Matte source above \(layer.name) is a Null/Adjustment layer — no matte applied")
                continue
            }
            matteSourceID[layer.id] = source.id
            consumedIDs.insert(source.id)
        }
        for layer in project.layers.reversed()
        where (visible(layer) && (!anySolo || layer.solo))
            || consumedIDs.contains(layer.id) {
            var snapshot = LayerSnapshot(layer: layer, trackID: kCMPersistentTrackID_Invalid,
                                         preferredTransform: .identity, textImage: nil)
            // Layers entirely outside the comp never render: skip
            // their full-comp raster (matte sources exempt — they
            // render at the base layer's time regardless of span).
            // Computed before effect warnings so outside layers
            // don't bury real warnings with unknown-effect noise.
            let outsideComp = !consumedIDs.contains(layer.id)
                && (layer.end <= 0 || layer.start >= totalDuration)
            for effect in layer.effects
            where effect.enabled && layer.effectsEnabled && !outsideComp {
                if EffectCatalog.spec(effect.type) == nil {
                    warn("Unknown effect \(effect.type) on \(layer.name) — ignored")
                }
                guard effect.type == "lutFile" else { continue }
                guard let name = effect.fileName,
                      let parseable = Self.lutParseable(url: mediaURL(name)) else {
                    warn("LUT file missing on \(layer.name) — effect does nothing")
                    continue
                }
                if !parseable {
                    warn("LUT file unreadable on \(layer.name) — effect does nothing")
                }
            }
            if layer.kind == .video, !outsideComp,
               !layer.timeRemapKeyframes.isEmpty {
                warn(layer.timeRemapKeyframes.count == 1
                    ? "\(layer.name) has one time-remap keyframe — add a second and bake it, or preview/export ignores it"
                    : "\(layer.name) has unbaked time remap — bake it, or preview/export ignores it")
            }
            if outsideComp, layer.kind != .video, layer.kind != .null,
               layer.kind != .adjustment {
                warn("\(layer.name) is outside the comp — not rendered")
            }
            switch layer.kind {
            case .video:
                if outsideComp {
                    // Never active: skip asset/track loading entirely
                    // (rebuilds run ~8x/s during drags).
                    warn("\(layer.name) is outside the comp — not rendered")
                    snapshots.append(snapshot)
                    continue
                }
                guard let fileName = layer.mediaFileName,
                      FileManager.default.fileExists(atPath: mediaURL(fileName).path) else {
                    warn("Missing clip file for \(layer.name)")
                    continue
                }
                let asset = AVURLAsset(url: mediaURL(fileName))
                guard let srcVideo = asset.tracks(withMediaType: .video).first,
                      let track = composition.addMutableTrack(withMediaType: .video,
                                                              preferredTrackID: kCMPersistentTrackID_Invalid)
                else {
                    warn("Could not read clip \(layer.name)")
                    continue
                }
                // Clamp to the video track, not the asset: a longer
                // audio track must not make insertTimeRange throw.
                let trackEndV = srcVideo.timeRange.duration.seconds
                    + srcVideo.timeRange.start.seconds
                let assetDur = asset.duration.seconds.isFinite
                    ? min(asset.duration.seconds, trackEndV) : trackEndV
                // Fixed comp duration cuts layers off at the comp end.
                let timelineRoom = max(0, totalDuration - layer.start)
                let insert = trackInsertRange(
                    trimStart: layer.trimStart,
                    wantedSourceLen: layer.duration * layer.speed,
                    trackStart: srcVideo.timeRange.start.seconds,
                    trackEnd: assetDur,
                    timelineRoomSource: timelineRoom * layer.speed)
                guard let insert else {
                    warn(layer.start >= totalDuration
                        ? "\(layer.name) starts after the comp end — not rendered"
                        : "\(layer.name) is trimmed past its clip end — not rendered")
                    continue
                }
                let sourceLen = insert.sourceLen
                let effectiveDuration = sourceLen / layer.speed
                let srcStartT = CMTime(seconds: insert.srcStart, preferredTimescale: 600)
                let srcRange = CMTimeRange(
                    start: srcStartT,
                    end: min(CMTimeAdd(srcStartT,
                                       CMTime(seconds: sourceLen, preferredTimescale: 600)),
                             srcVideo.timeRange.end))
                let insertAt = CMTime(seconds: layer.start + insert.skipped / layer.speed,
                                      preferredTimescale: 600)
                do {
                    try track.insertTimeRange(srcRange, of: srcVideo, at: insertAt)
                    if layer.speed != 1.0 {
                        track.scaleTimeRange(CMTimeRange(start: insertAt,
                                                         duration: srcRange.duration),
                                             toDuration: CMTime(seconds: effectiveDuration, preferredTimescale: 600))
                    }
                } catch {
                    warn("Could not place clip \(layer.name) on the timeline")
                    continue
                }
                // Layer stretched past its clip end: black tail at
                // full comp length was silent. Warn on track-end
                // truncation (not fixed-comp room, which is by design).
                if insert.srcStart + insert.sourceLen >= assetDur - 0.05,
                   insert.sourceLen
                       < layer.duration * layer.speed - insert.skipped - 0.05,
                   timelineRoom * layer.speed
                       > layer.duration * layer.speed - insert.skipped {
                    warn("\(layer.name) is longer than its clip — the part past the clip end renders black")
                }
                snapshot.trackID = track.trackID
                snapshot.preferredTransform = srcVideo.preferredTransform
                snapshot.layer.duration = insert.skipped / layer.speed + effectiveDuration

                if !layer.muted, !consumedIDs.contains(layer.id),
                   let srcAudio = asset.tracks(withMediaType: .audio).first,
                   let aTrack = composition.addMutableTrack(withMediaType: .audio,
                                                            preferredTrackID: kCMPersistentTrackID_Invalid) {
                    // Clamp to the audio track's own length: a short audio
                    // track must not discard all clip audio.
                    // Cap at the video's actual span: a longer audio
                    // track kept playing over black after the clip
                    // visually ended (screen-recording case).
                    let audioInsert = trackInsertRange(
                        trimStart: layer.trimStart,
                        wantedSourceLen: insert.skipped + insert.sourceLen,
                        trackStart: srcAudio.timeRange.start.seconds,
                        trackEnd: srcAudio.timeRange.duration.seconds
                            + srcAudio.timeRange.start.seconds,
                        timelineRoomSource: timelineRoom * layer.speed)
                    do {
                        guard let audioInsert else { throw NSError(domain: "ae", code: 1) }
                        let audioLen = audioInsert.sourceLen
                        let aStartT = CMTime(seconds: audioInsert.srcStart,
                                             preferredTimescale: 600)
                        let audioRange = CMTimeRange(
                            start: aStartT,
                            end: min(CMTimeAdd(aStartT,
                                               CMTime(seconds: audioLen, preferredTimescale: 600)),
                                     srcAudio.timeRange.end))
                        let audioInsertAt = CMTime(
                            seconds: layer.start + audioInsert.skipped / layer.speed,
                            preferredTimescale: 600)
                        try aTrack.insertTimeRange(audioRange, of: srcAudio, at: audioInsertAt)
                        if layer.speed != 1.0 {
                            aTrack.scaleTimeRange(CMTimeRange(start: audioInsertAt,
                                                              duration: audioRange.duration),
                                                  toDuration: CMTime(seconds: audioLen / layer.speed, preferredTimescale: 600))
                        }
                        let params = AVMutableAudioMixInputParameters(track: aTrack)
                        if abs(layer.speed - 1.0) > 0.001 {
                            params.audioTimePitchAlgorithm = .spectral  // no chipmunk at 0.5x/2x
                        }
                        params.setVolume(Float(min(max(layer.volume, 0), 1)), at: audioInsertAt)
                        // Fade over the audio actually placed, which
                        // can be shorter than the video (short track).
                        Self.applyFades(params,
                                        start: layer.start + audioInsert.skipped / layer.speed,
                                        duration: audioLen / layer.speed,
                                        volume: layer.volume,
                                        fadeIn: layer.audioFadeIn,
                                        fadeOut: layer.audioFadeOut)
                        audioParams.append(params)
                    } catch { warn("Clip audio for \(layer.name) could not be added") }
                }
            case .text:
                if !outsideComp, layer.textAnim == "none" {
                    // Animated text renders per-frame; retaining the
                    // static full-comp raster too was pure waste.
                    snapshot.textImage = TextRenderer.render(layer: layer, compSize: project.compSize)
                    if snapshot.textImage == nil
                        && !layer.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        warn("Text on \(layer.name) could not be drawn — try a smaller size")
                    }
                }
            case .shape:
                if !outsideComp {
                    snapshot.textImage = ShapeRenderer.render(layer: layer, compSize: project.compSize)
                    if snapshot.textImage == nil {
                        warn("Shape on \(layer.name) could not be drawn")
                    }
                }
            case .image:
                if outsideComp {
                    // skip still load; layer never active
                } else if let fileName = layer.mediaFileName {
                    snapshot.stillImage = Self.loadStillImage(
                        url: mediaURL(fileName),
                        maxDimension: project.stillImageMaxDimension)
                    if snapshot.stillImage == nil {
                        warn("Missing image file for \(layer.name)")
                    }
                } else {
                    warn("Missing image file for \(layer.name)")
                }
            case .adjustment, .solid, .null:
                break
            }
            snapshots.append(snapshot)
        }

        // Song / audio track
        if let audio = project.audio {
            let asset = AVURLAsset(url: mediaURL(audio.fileName))
            if let srcAudio = asset.tracks(withMediaType: .audio).first,
               let aTrack = composition.addMutableTrack(withMediaType: .audio,
                                                        preferredTrackID: kCMPersistentTrackID_Invalid) {
                let trackEndA = srcAudio.timeRange.duration.seconds
                    + srcAudio.timeRange.start.seconds
                let assetDur = asset.duration.seconds.isFinite
                    ? min(asset.duration.seconds, trackEndA) : trackEndA
                let songInsert = trackInsertRange(
                    trimStart: audio.trimStart,
                    wantedSourceLen: max(0, assetDur - audio.trimStart - audio.trimEnd),
                    trackStart: srcAudio.timeRange.start.seconds,
                    trackEnd: assetDur,
                    timelineRoomSource: max(0, totalDuration - audio.start))
                if let songInsert {
                    let len = songInsert.sourceLen
                    let sStartT = CMTime(seconds: songInsert.srcStart, preferredTimescale: 600)
                    let range = CMTimeRange(
                        start: sStartT,
                        end: min(CMTimeAdd(sStartT,
                                           CMTime(seconds: len, preferredTimescale: 600)),
                                 srcAudio.timeRange.end))
                    let at = CMTime(seconds: audio.start + songInsert.skipped,
                                    preferredTimescale: 600)
                    if (try? aTrack.insertTimeRange(range, of: srcAudio, at: at)) != nil {
                        let params = AVMutableAudioMixInputParameters(track: aTrack)
                        params.setVolume(Float(min(max(audio.volume, 0), 1)), at: at)
                        Self.applyFades(params, start: audio.start + songInsert.skipped, duration: len,
                                        volume: audio.volume,
                                        fadeIn: audio.fadeIn, fadeOut: audio.fadeOut)
                        audioParams.append(params)
                    } else {
                        warn("Song could not be added — export will have no song")
                    }
                } else {
                    warn("Song is missing or unreadable — export will have no song")
                }
            } else {
                warn("Song is missing or unreadable — export will have no song")
            }
        }

        // Segment instructions at layer boundaries so AVFoundation only
        // keeps decoders open for clips active in each segment — a long
        // sequential edit must not hold every track open at once.
        var breakpoints: Set<Double> = [0, totalDuration]
        for snap in snapshots {
            breakpoints.insert(min(max(snap.layer.start, 0), totalDuration))
            breakpoints.insert(min(max(snap.layer.end, 0), totalDuration))
        }
        // Attach matte snapshots to their base layers.
        let snapshotByID = Dictionary(snapshots.map { ($0.layer.id, $0) },
                                      uniquingKeysWith: { first, _ in first })
        for i in snapshots.indices {
            if let srcID = matteSourceID[snapshots[i].layer.id],
               snapshotByID[srcID] == nil {
                snapshots[i].matteMissing = true
                warn("Track Matte source for \(snapshots[i].layer.name) could not load — base hidden by empty matte")
            }
            if let srcID = matteSourceID[snapshots[i].layer.id],
               let matte = snapshotByID[srcID] {
                snapshots[i].matteLayer = matte.layer
                snapshots[i].matteTrackID = matte.trackID
                snapshots[i].mattePreferredTransform = matte.preferredTransform
                snapshots[i].matteTextImage = matte.textImage
                snapshots[i].matteStillImage = matte.stillImage
            }
        }
        // AVFoundation requires contiguous, positive instruction
        // ranges. Work in integer 600-grid ticks end to end: mixing
        // quantized points with the unquantized totalDuration made a
        // zero-duration final segment (5.0004s comp -> 3000->3000).
        let totalTicks = max(1, Int((totalDuration * 600).rounded(.up)))
        var tickPoints: [Int] = []
        for pt in breakpoints.sorted() {
            let tick = min(max(Int((pt * 600).rounded()), 0), totalTicks)
            if let last = tickPoints.last, tick - last < 2,
               tick < totalTicks { continue }
            if tickPoints.last != tick { tickPoints.append(tick) }
        }
        if tickPoints.first != 0 { tickPoints.insert(0, at: 0) }
        if tickPoints.last != totalTicks { tickPoints.append(totalTicks) }
        var instructions: [JEInstruction] = []
        for i in 0..<(tickPoints.count - 1) {
            let startTick = tickPoints[i]
            let endTick = tickPoints[i + 1]
            guard endTick > startTick else { continue }
            let segStart = Double(startTick) / 600
            let segEnd = Double(endTick) / 600
            let active = snapshots.filter {
                $0.layer.start < segEnd && $0.layer.end > segStart
                    && !consumedIDs.contains($0.layer.id)
            }
            var ids: [NSNumber] = canvasTrackID == kCMPersistentTrackID_Invalid
                ? [] : [NSNumber(value: canvasTrackID)]
            // Chained mattes can list one track twice; dedupe.
            var seenIDs = Set(ids.map { $0.int32Value })
            for snap in active {
                for tid in [snap.trackID, snap.matteTrackID]
                where tid != kCMPersistentTrackID_Invalid {
                    if seenIDs.insert(tid).inserted {
                        ids.append(NSNumber(value: tid))
                    }
                }
            }
            instructions.append(JEInstruction(
                timeRange: CMTimeRange(
                    start: CMTime(value: CMTimeValue(startTick), timescale: 600),
                    end: CMTime(value: CMTimeValue(endTick), timescale: 600)),
                snapshots: active,
                allLayers: project.layers,
                compSize: project.compSize, fps: project.fps,
                trackIDs: ids))
        }
        if instructions.isEmpty {
            instructions = [JEInstruction(
                timeRange: CMTimeRange(start: .zero,
                                       duration: CMTime(value: CMTimeValue(totalTicks), timescale: 600)),
                snapshots: snapshots.filter { !consumedIDs.contains($0.layer.id) },
                allLayers: project.layers,
                compSize: project.compSize, fps: project.fps,
                trackIDs: canvasTrackID == kCMPersistentTrackID_Invalid
                    ? [] : [NSNumber(value: canvasTrackID)])]
        }

        let videoComposition = AVMutableVideoComposition()
        videoComposition.customVideoCompositorClass = JECompositor.self
        // Pixels are rendered sRGB; tag them so HDR/P3 sources don't
        // make players tone-map already-converted output.
        videoComposition.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        videoComposition.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        videoComposition.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        let scale = renderScale.isFinite ? min(max(renderScale, 0.1), 1) : 1
        videoComposition.renderSize = CGSize(
            width: max(2, (project.compSize.width * CGFloat(scale) / 2).rounded() * 2),
            height: max(2, (project.compSize.height * CGFloat(scale) / 2).rounded() * 2))
        videoComposition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(max(1, project.fps)))
        videoComposition.instructions = instructions

        let audioMix = AVMutableAudioMix()
        audioMix.inputParameters = audioParams

        return BuiltComposition(composition: composition,
                                videoComposition: videoComposition,
                                audioMix: audioMix,
                                duration: totalDuration,
                                warnings: warningOverflow > 0
                                    ? warnings
                                        + ["…and \(warningOverflow) more warnings"]
                                    : warnings)
    }
}

extension CompositionBuilder {
    /// Decode a still image downsampled to `maxDimension` on its longest
    /// edge, EXIF orientation baked in exactly once. Full-size decode of
    /// a 48MP photo on every composition rebuild spikes memory on
    /// iPhone 12; the comp never needs more than ~2x its longest edge.
    /// Falls back to lazy CIImage load if thumbnailing fails (odd formats).
    private static let stillCache: NSCache<NSString, CIImage> = {
        let c = NSCache<NSString, CIImage>()
        c.totalCostLimit = 64 * 1024 * 1024
        c.countLimit = 24
        return c
    }()
    // Negative cache: missing/corrupt stills re-decoded on every
    // rebuild (~8/s during drags). Keyed like successes, so a
    // replaced file (new mtime/size) retries automatically.
    private static let stillFailCache: NSCache<NSString, NSNumber> = {
        let c = NSCache<NSString, NSNumber>()
        c.countLimit = 64
        return c
    }()

    private static let stillContext = CIContext(options: [
        .workingColorSpace: CGColorSpaceCreateDeviceRGB(),
        .cacheIntermediates: false])

    static func loadStillImage(url: URL, maxDimension: Int) -> CIImage? {
        let cap = min(max(256, maxDimension), 4096)
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let mtime = (attrs?[.modificationDate] as? Date)?
            .timeIntervalSince1970 ?? 0
        let fsize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let key = "\(url.path)|\(mtime)|\(fsize)|\(cap)" as NSString
        if let hit = stillCache.object(forKey: key) { return hit }
        if stillFailCache.object(forKey: key) != nil { return nil }
        let image = decodeStillImage(url: url, cap: cap)
        if image == nil {
            stillFailCache.setObject(NSNumber(value: true), forKey: key)
        }
        if let image {
            let px = image.extent.width * image.extent.height
            let cost = px.isFinite ? Int(min(64_000_000, max(1, px * 4))) : 1
            stillCache.setObject(image, forKey: key, cost: max(1, cost))
        }
        return image
    }

    private static func decodeStillImage(url: URL, cap: Int) -> CIImage? {
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: cap,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            if let cg = CGImageSourceCreateThumbnailAtIndex(
                source, 0, options as CFDictionary) {
                return CIImage(cgImage: cg)
            }
        }
        guard let img = CIImage(contentsOf: url,
                                options: [.applyOrientationProperty: true]),
              img.extent.width.isFinite, img.extent.height.isFinite,
              img.extent.width > 0, img.extent.height > 0 else { return nil }
        // Lazy CIImage + scale does not bound decode: a small-file
        // 30000x30000 PNG would allocate huge intermediates at
        // render. Thumbnail path above is the bounded route; the
        // fallback refuses bomb-sized extents outright.
        guard img.extent.width * img.extent.height
                <= Double(max(16_000_000, cap * cap))
        else { return nil }
        let longest = max(img.extent.width, img.extent.height)
        var scaled = img
        if longest > CGFloat(cap) {
            let s = CGFloat(cap) / longest
            scaled = img.transformed(by: CGAffineTransform(scaleX: s, y: s))
        }
        // Materialize once: lazy CIImage passed probes then
        // rendered transparent / re-decoded every frame.
        let zeroed = scaled.transformed(by: CGAffineTransform(
            translationX: -scaled.extent.origin.x,
            y: -scaled.extent.origin.y))
        guard let cg = stillContext.createCGImage(zeroed, from: zeroed.extent)
        else { return nil }
        return CIImage(cgImage: cg)
    }

    static func applyFades(_ params: AVMutableAudioMixInputParameters,
                           start: Double, duration: Double, volume: Double,
                           fadeIn: Double, fadeOut: Double) {
        let vol = Float(min(max(volume, 0), 1))
        var fadeIn = fadeIn, fadeOut = fadeOut
        if fadeIn + fadeOut > duration, fadeIn + fadeOut > 0 {
            let scale = duration / (fadeIn + fadeOut)
            fadeIn *= scale; fadeOut *= scale
        }
        if fadeIn > 0.01 {
            let d = min(fadeIn, duration)
            params.setVolumeRamp(fromStartVolume: 0, toEndVolume: vol,
                                 timeRange: CMTimeRange(
                                    start: CMTime(seconds: start, preferredTimescale: 600),
                                    duration: CMTime(seconds: d, preferredTimescale: 600)))
        }
        if fadeOut > 0.01 {
            let d = min(fadeOut, duration)
            params.setVolumeRamp(fromStartVolume: vol, toEndVolume: 0,
                                 timeRange: CMTimeRange(
                                    start: CMTime(seconds: start + duration - d,
                                                  preferredTimescale: 600),
                                    duration: CMTime(seconds: d, preferredTimescale: 600)))
        }
    }
}

// MARK: - Instruction

struct LayerSnapshot {
    var layer: JELayer
    var trackID: CMPersistentTrackID
    var preferredTransform: CGAffineTransform
    var textImage: CGImage?
    var stillImage: CIImage? = nil
    // Track matte source (layer above), consumed by this layer.
    var matteLayer: JELayer? = nil
    var matteTrackID: CMPersistentTrackID = kCMPersistentTrackID_Invalid
    var mattePreferredTransform: CGAffineTransform = .identity
    var matteTextImage: CGImage? = nil
    var matteStillImage: CIImage? = nil
    var matteMissing = false  // source failed to load: empty matte, never unmatted
}

final class JEInstruction: NSObject, AVVideoCompositionInstructionProtocol {
    var timeRange: CMTimeRange
    var enablePostProcessing: Bool = false
    var containsTweening: Bool = true
    var requiredSourceTrackIDs: [NSValue]?
    var passthroughTrackID: CMPersistentTrackID = kCMPersistentTrackID_Invalid

    let snapshots: [LayerSnapshot]
    let allLayers: [JELayer]   // parenting lookup incl. hidden/soloed-out parents
    let compSize: CGSize
    let fps: Int

    init(timeRange: CMTimeRange, snapshots: [LayerSnapshot], allLayers: [JELayer],
         compSize: CGSize, fps: Int = 30, trackIDs: [NSNumber]) {
        self.timeRange = timeRange
        self.snapshots = snapshots
        self.allLayers = allLayers
        self.compSize = compSize
        self.fps = fps
        self.requiredSourceTrackIDs = trackIDs
        super.init()
    }
}

// MARK: - Text pre-render (main thread, cached in the snapshot)

enum TextRenderer {
    private static let cache: NSCache<NSString, CGImage> = {
        let c = NSCache<NSString, CGImage>()
        c.countLimit = 24
        c.totalCostLimit = 32 * 1024 * 1024
        return c
    }()
    /// Animated text gets its own cache: 26 progress steps x layers
    /// in the shared 24-entry cache evicted static text (and each
    /// other) every frame, re-rendering full-comp images per frame.
    private static let animCache: NSCache<NSString, CGImage> = {
        let c = NSCache<NSString, CGImage>()
        c.countLimit = 64
        c.totalCostLimit = 64 * 1024 * 1024
        return c
    }()
    static func render(layer: JELayer, compSize: CGSize) -> CGImage? {
        let key = ["\(layer.text.count):\(layer.text)", "\(layer.fontSize)", layer.textColorHex,
                   "\(layer.letterSpacing)", "\(layer.textStrokeWidth)",
                   "\(layer.textShadow)", layer.fontName, layer.textAlignment,
                   "\(Int(compSize.width))x\(Int(compSize.height))"]
            .joined(separator: "|") as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let rendered = renderUncached(layer: layer, compSize: compSize)
        if let rendered { cache.setObject(rendered, forKey: key, cost: rendered.bytesPerRow * rendered.height) }
        return rendered
    }

    /// Per-character text animator (range-selector style presets).
    /// progress 0...1 across the animation; characters stagger in.
    static func renderAnimated(layer: JELayer, compSize: CGSize,
                               progress: Double) -> CGImage? {
        let step = Int((min(max(progress, 0), 1) * 25).rounded())
        let key = ["anim", layer.textAnim, "\(step)", "\(layer.text.count):\(layer.text)",
                   "\(layer.fontSize)", layer.textColorHex, layer.fontName,
                   "\(layer.letterSpacing)", "\(layer.textStrokeWidth)",
                   layer.textAlignment, "\(layer.textShadow)",
                   "\(Int(compSize.width))x\(Int(compSize.height))"]
            .joined(separator: "|") as NSString
        if let hit = animCache.object(forKey: key) { return hit }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: compSize, format: format)
        let p = Double(step) / 25
        let image = renderer.image { ctx in
            let color = UIColor(hex: layer.textColorHex) ?? .white
            let font = font(for: layer)
            let chars = Array(layer.text)
            guard !chars.isEmpty else { return }
            // Negative tracking floor relative to font: advances
            // went <=0 and characters reversed order.
            let kern = max(layer.letterSpacing, -0.3 * layer.fontSize)
            let widths: [CGFloat] = chars.map { ch in
                max(1, (String(ch) as NSString).size(withAttributes: [
                    .font: font, .kern: kern]).width)
            }
            // Trailing kern after last char shifted alignment.
            let totalW = widths.reduce(0, +) - CGFloat(kern)
            var x: CGFloat
            switch layer.textAlignment {
            case "left": x = compSize.width * 0.04
            case "right": x = compSize.width * 0.96 - totalW
            default: x = (compSize.width - totalW) / 2
            }
            let baseY = compSize.height / 2 - font.lineHeight / 2
            for (i, ch) in chars.enumerated() {
                // Last char finishes at p=1 (was 1-0.7/n: "HI"
                // typewriter done at 65%).
                let start = chars.count > 1
                    ? Double(i) / Double(chars.count - 1) * 0.7 : 0
                let window = chars.count > 1 ? 0.3 : 1.0
                let local = min(max((p - start) / window, 0), 1)
                let eased = local * local * (3 - 2 * local)
                var alpha = eased
                var dy: CGFloat = 0
                var scale: CGFloat = 1
                switch layer.textAnim {
                case "typewriter":
                    alpha = local > 0 ? 1 : 0
                case "rise":
                    dy = CGFloat(1 - eased) * font.pointSize * 0.9
                case "bounce":
                    let osc = cos(local * Double.pi * 2.5) * exp(-local * 3)
                    scale = CGFloat(max(0.05, 1 + 0.55 * osc * (1 - local)))
                    dy = CGFloat(1 - eased) * font.pointSize * 0.4
                default:
                    break
                }
                if alpha > 0.003 {
                    ctx.cgContext.saveGState()
                    ctx.cgContext.setAlpha(CGFloat(alpha))
                    if layer.textShadow {
                        let shScale = CGFloat(min(max(layer.fontSize / 120, 0.25), 3))
                        ctx.cgContext.setShadow(
                            offset: CGSize(width: 0, height: 6 * shScale),
                            blur: 14 * shScale,
                            color: UIColor.black.withAlphaComponent(0.65).cgColor)
                    }
                    let cx = x + widths[i] / 2
                    let cy = baseY + dy + font.lineHeight / 2
                    ctx.cgContext.translateBy(x: cx, y: cy)
                    ctx.cgContext.scaleBy(x: scale, y: scale)
                    ctx.cgContext.translateBy(x: -cx, y: -cy)
                    (String(ch) as NSString).draw(
                        at: CGPoint(x: x, y: baseY + dy),
                        withAttributes: [
                            .font: font, .foregroundColor: color,
                            .strokeColor: UIColor.black.withAlphaComponent(0.55),
                            .strokeWidth: -min(max(0, layer.textStrokeWidth), layer.fontSize * 0.25) / max(1, layer.fontSize) * 100,  // clamp 25% font: small font+max stroke = blob
                            .kern: kern])
                    ctx.cgContext.restoreGState()
                }
                x += widths[i]
            }
        }
        if let cg = image.cgImage { animCache.setObject(cg, forKey: key, cost: cg.bytesPerRow * cg.height) }
        return image.cgImage
    }

    static func font(for layer: JELayer) -> UIFont {
        switch layer.fontName {
        case "System Bold":
            return UIFont.systemFont(ofSize: CGFloat(layer.fontSize), weight: .bold)
        case "System":
            return UIFont.systemFont(ofSize: CGFloat(layer.fontSize), weight: .regular)
        case "Rounded Bold":
            let base = UIFont.systemFont(ofSize: CGFloat(layer.fontSize), weight: .bold)
            return base.fontDescriptor.withDesign(.rounded)
                .map { UIFont(descriptor: $0, size: CGFloat(layer.fontSize)) } ?? base
        case "Serif Bold":
            let base = UIFont.systemFont(ofSize: CGFloat(layer.fontSize), weight: .bold)
            return base.fontDescriptor.withDesign(.serif)
                .map { UIFont(descriptor: $0, size: CGFloat(layer.fontSize)) } ?? base
        case "Monospaced Bold":
            return UIFont.monospacedSystemFont(ofSize: CGFloat(layer.fontSize), weight: .bold)
        default:
            return UIFont.systemFont(ofSize: CGFloat(layer.fontSize), weight: .heavy)
        }
    }

    private static func renderUncached(layer: JELayer, compSize: CGSize) -> CGImage? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: compSize, format: format)
        let image = renderer.image { _ in
            let color = UIColor(hex: layer.textColorHex) ?? .white
            let font = font(for: layer)
            let paragraph = NSMutableParagraphStyle()
            switch layer.textAlignment {
            case "left": paragraph.alignment = .left
            case "right": paragraph.alignment = .right
            default: paragraph.alignment = .center
            }
            paragraph.lineBreakMode = .byWordWrapping
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: color,
                .paragraphStyle: paragraph,
                .strokeColor: UIColor.black.withAlphaComponent(0.55),
                .strokeWidth: -min(max(0, layer.textStrokeWidth), layer.fontSize * 0.25) / max(1, layer.fontSize) * 100,
                .kern: max(layer.letterSpacing, -0.3 * layer.fontSize)
            ]
            let text = layer.text as NSString
            let maxWidth = compSize.width * 0.92
            // Unbounded height: capped measure top-truncated tall
            // text silently. Centre true height (AE-like overflow).
            let bounds = text.boundingRect(
                with: CGSize(width: maxWidth, height: 100_000),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: attrs, context: nil)
            // Pad for shadow/stroke clipping at rect edges.
            let pad: CGFloat = layer.textShadow ? 24 : 4
            let rect = CGRect(x: compSize.width * 0.04 - pad,
                              y: (compSize.height - bounds.height) / 2 - pad,
                              width: maxWidth + pad * 2,
                              height: bounds.height + pad * 2)
            if layer.textShadow, let ctx = UIGraphicsGetCurrentContext() {
                ctx.saveGState()
                let shScale = CGFloat(min(max(layer.fontSize / 120, 0.25), 3))
                ctx.setShadow(offset: CGSize(width: 0, height: 6 * shScale),
                              blur: 14 * shScale,
                              color: UIColor.black.withAlphaComponent(0.65).cgColor)
                text.draw(in: rect, withAttributes: attrs)
                ctx.restoreGState()
            } else {
                text.draw(in: rect, withAttributes: attrs)
            }
        }
        return image.cgImage
    }
}

// MARK: - Shape layer rendering (rect / ellipse / star, fill + stroke)

enum ShapeRenderer {
    private static let cache: NSCache<NSString, CGImage> = {
        let c = NSCache<NSString, CGImage>()
        c.countLimit = 24
        c.totalCostLimit = 32 * 1024 * 1024
        return c
    }()
    static func render(layer: JELayer, compSize: CGSize) -> CGImage? {
        let key = [layer.shapeType, layer.solidColorHex, layer.textColorHex,
                   "\(layer.shapeStrokeWidth)",
                   "\(Int(compSize.width))x\(Int(compSize.height))"]
            .joined(separator: "|") as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: compSize, format: format)
        let image = renderer.image { ctx in
            let w = compSize.width * 0.62
            let h = compSize.height * 0.36
            let rect = CGRect(x: (compSize.width - w) / 2,
                              y: (compSize.height - h) / 2, width: w, height: h)
            let path: UIBezierPath
            switch layer.shapeType {
            case "ellipse":
                path = UIBezierPath(ovalIn: rect)
            case "star":
                path = UIBezierPath()
                let cx = rect.midX, cy = rect.midY
                for i in 0..<10 {
                    let f: CGFloat = i % 2 == 0 ? 1 : 0.45
                    let angle = -Double.pi / 2 + Double(i) * Double.pi / 5
                    let pt = CGPoint(x: cx + CGFloat(cos(angle)) * (w / 2) * f,
                                     y: cy + CGFloat(sin(angle)) * (h / 2) * f)
                    if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
                }
                path.close()
            default:
                path = UIBezierPath(roundedRect: rect, cornerRadius: min(w, h) * 0.08)
            }
            (UIColor(hex: layer.solidColorHex) ?? .black).setFill()
            path.fill()
            if layer.shapeStrokeWidth > 0 {
                path.lineJoinStyle = .round  // star miter spikes
                path.lineWidth = CGFloat(layer.shapeStrokeWidth)
                (UIColor(hex: layer.textColorHex) ?? .white).setStroke()
                path.stroke()
            }
            _ = ctx
        }
        if let cg = image.cgImage { cache.setObject(cg, forKey: key, cost: cg.bytesPerRow * cg.height) }
        return image.cgImage
    }
}

extension UIColor {
    convenience init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt64(s, radix: 16) else { return nil }
        self.init(red: CGFloat((v >> 16) & 0xFF) / 255,
                  green: CGFloat((v >> 8) & 0xFF) / 255,
                  blue: CGFloat(v & 0xFF) / 255,
                  alpha: 1)
    }
}

// MARK: - Compositor

final class JECompositor: NSObject, AVVideoCompositing {
    // Shared: AVFoundation makes a compositor per item and
    // preview rebuilds churn items ~8x/s during drags; a fresh
    // Metal-backed CIContext each time is pure waste (thread-safe).
    private static let sharedContext = CIContext(options: [.workingColorSpace: CGColorSpaceCreateDeviceRGB(), .cacheIntermediates: false])
    private static let sharedRGBSpace = CGColorSpaceCreateDeviceRGB()
    private var ciContext: CIContext { Self.sharedContext }
    private var rgbSpace: CGColorSpace { Self.sharedRGBSpace }
    private let queue = DispatchQueue(label: "jarvisedit.compositor", qos: .userInitiated)
    private var generation = 0
    private let generationLock = NSLock()

    var sourcePixelBufferAttributes: [String: Any]? {
        [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
    }
    var requiredPixelBufferAttributesForRenderContext: [String: Any] {
        [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
    }
    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {
        // Requests carry their own renderContext; nothing to store.
    }
    func cancelAllPendingVideoCompositionRequests() {
        generationLock.lock()
        generation += 1
        generationLock.unlock()
    }

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        generationLock.lock()
        let gen = generation
        generationLock.unlock()
        queue.async { [weak self] in
            guard let self else { request.finishCancelledRequest(); return }
            self.generationLock.lock()
            let cancelled = gen != self.generation
            self.generationLock.unlock()
            if cancelled {
                // Stale scrub/seek frame: skip the full render.
                request.finishCancelledRequest()
                return
            }
            guard let instruction = request.videoCompositionInstruction as? JEInstruction,
                  let output = request.renderContext.newPixelBuffer() else {
                request.finish(with: NSError(domain: "AECompositor", code: 1,
                                              userInfo: [NSLocalizedDescriptionKey:
                                                "Could not allocate render buffer"]))
                return
            }
            let time = request.compositionTime.seconds
            let image = self.renderFrame(instruction: instruction, time: time, request: request)
            self.generationLock.lock()
            let cancelledLate = gen != self.generation
            self.generationLock.unlock()
            if cancelledLate {
                request.finishCancelledRequest(); return
            }
            let bounds = CGRect(origin: .zero, size: instruction.compSize)
            self.ciContext.render(image, to: output, bounds: bounds,
                                  colorSpace: self.rgbSpace)
            request.finish(withComposedVideoFrame: output)
        }
    }

    private func renderFrame(instruction: JEInstruction, time: Double,
                             request: AVAsynchronousVideoCompositionRequest) -> CIImage {
        let compSize = instruction.compSize
        let compRect = CGRect(origin: .zero, size: compSize)
        var composite = CIImage(color: .black).cropped(to: compRect)

        for snapshot in instruction.snapshots {
            let layer = snapshot.layer
            guard layer.isActive(at: time) else { continue }
            let local = time - layer.start

            // AE fx switch off: no effects render, settings kept.
            let effects = layer.effectsEnabled
                ? layer.effects.map { layer.evaluatedEffect($0, atLocalTime: local) }
                : []
            if layer.kind == .adjustment {
                // Fx off / no enabled known effect: true bypass.
                // Transform/blend alone must not alter the frame
                // (cycle 1232).
                guard effects.contains(where: {
                    $0.enabled && EffectCatalog.spec($0.type) != nil
                }) else { continue }
                // Opacity 0 adjustment is invisible in AE regardless of
                // blend mode/parent (parenting only multiplies down).
                if layer.evaluatedTransform(atLocalTime: local).opacity <= 0 {
                    continue
                }
                var adjusted = composite
                // Geometric effects first: Shake/Wiggle/Zoom on an adjustment
                // layer is the classic tutorial move and must move the frame.
                var geo = GeometricEffects.Contribution()
                for effect in effects where effect.enabled
                && GeometricEffects.geometricTypes.contains(effect.type) {
                    let c = GeometricEffects.contribution(
                        type: effect.type, intensity: effect.intensity,
                        secondary: effect.secondary, local: local,
                        duration: layer.duration)
                    geo.offsetX += c.offsetX; geo.offsetY += c.offsetY
                    geo.extraScale = min(max(geo.extraScale * c.extraScale, 0.01), 20); geo.rotation += c.rotation
                    geo.opacity *= c.opacity
                }
                if geo.offsetX != 0 || geo.offsetY != 0 || geo.extraScale != 1
                    || geo.rotation != 0 {
                    var gt = JETransform()
                    gt.positionX = Double(compSize.width) / 2
                    gt.positionY = Double(compSize.height) / 2
                    gt.rotation = geo.rotation
                    adjusted = Self.transformed(
                        adjusted, transform: gt, compSize: compSize,
                        extraScale: geo.extraScale,
                        offset: CGPoint(x: CGFloat(geo.offsetX), y: CGFloat(geo.offsetY)),
                        compSized: true)
                        .cropped(to: compRect)
                }
                for effect in effects where effect.enabled
                && !GeometricEffects.geometricTypes.contains(effect.type) {
                    adjusted = EffectEngine.apply(effect, to: adjusted, localTime: local,
                                                  layerDuration: layer.duration, compSize: compSize)
                }
                // Adjustment layers honour transform, mask, blend mode and
                // parenting like every other layer (UI offers all of them).
                var tr = layer.evaluatedTransform(atLocalTime: local)
                tr = Self.applyParent(tr, layer: layer, layers: instruction.allLayers,
                                      time: time, compSize: compSize)
                let isIdentity = abs(tr.positionX - Double(compSize.width) / 2) < 0.5
                    && abs(tr.positionY - Double(compSize.height) / 2) < 0.5
                    && abs(tr.scaleX - 100) < 0.01 && abs(tr.scaleY - 100) < 0.01
                    && abs(tr.rotation) < 0.01
                    && abs(tr.anchorX - 0.5) < 0.001 && abs(tr.anchorY - 0.5) < 0.001
                if !isIdentity {
                    adjusted = Self.transformed(adjusted, transform: tr,
                                                compSize: compSize,
                                                extraScale: 1, offset: .zero,
                                                compSized: true)
                }
                if layer.masksEnabled, let mask = layer.mask {
                    adjusted = EffectEngine.masked(adjusted, mask: mask, compSize: compSize)
                }
                if layer.masksEnabled {
                    for extra in layer.extraMasks {
                        adjusted = EffectEngine.masked(adjusted, mask: extra, compSize: compSize)
                    }
                }
                // Fade (geo.opacity) folds into the one final blend;
                // blending early + again double-counted it.
                let opacity = tr.opacity / 100 * geo.opacity
                // No alpha-effect trigger: blending a keyed result
                // back over the original composite restores it
                // exactly (keyed premultiplied RGB over orig = orig),
                // making Chroma/Luma/Choker on adjustment a no-op.
                if opacity < 0.999 || geo.opacity < 0.999
                    || layer.blendMode != "normal" || !isIdentity
                    || (layer.masksEnabled && (layer.mask != nil || !layer.extraMasks.isEmpty)) {
                    adjusted = EffectEngine.blend(adjusted, over: composite,
                                                  mode: layer.blendMode, opacity: opacity)
                }
                composite = adjusted.cropped(to: compRect)
                continue
            }

            var source: CIImage?
            switch layer.kind {
            case .video:
                if let buffer = request.sourceFrame(byTrackID: snapshot.trackID) {
                    var img = CIImage(cvPixelBuffer: buffer)
                    if snapshot.preferredTransform != .identity {
                        img = img.transformed(by: snapshot.preferredTransform)
                        img = img.transformed(by: CGAffineTransform(translationX: -img.extent.origin.x,
                                                                    y: -img.extent.origin.y))
                    }
                    source = img
                }
            case .text:
                if layer.textAnim != "none" {
                    let animDur = min(layer.duration, 1.2)
                    // Short layers: frame-start sampling never
                    // reached progress 1 on the last frame.
                    let denom = animDur < 1.2
                        ? max(animDur - 1.0 / Double(max(1, instruction.fps)),
                              1.0 / Double(max(1, instruction.fps)))
                        : animDur
                    let progress = denom > 0 ? min(1, local / denom) : 1
                    if let cg = TextRenderer.renderAnimated(layer: layer,
                                                            compSize: compSize,
                                                            progress: progress) {
                        source = CIImage(cgImage: cg)
                    }
                } else if let cg = snapshot.textImage {
                    source = CIImage(cgImage: cg)
                }
            case .shape:
                if let cg = snapshot.textImage { source = CIImage(cgImage: cg) }
            case .image:
                source = snapshot.stillImage
            case .solid:
                let c = CIColor(color: UIColor(hex: layer.solidColorHex) ?? .black)
                source = CIImage(color: c).cropped(to: compRect)
            case .adjustment, .null:
                source = nil
            }
            guard var img = source else { continue }

            // Transform (keyframes + shake / zoom-punch effect contributions)
            let tr = layer.evaluatedTransform(atLocalTime: local)
            var extraScale = 1.0
            var shakeOffset = CGPoint.zero
            var fadeOpacity = 1.0
            var spinExtra = 0.0
            for effect in effects where effect.enabled
            && GeometricEffects.geometricTypes.contains(effect.type) {
                let c = GeometricEffects.contribution(
                    type: effect.type, intensity: effect.intensity,
                    secondary: effect.secondary, local: local,
                    duration: layer.duration)
                shakeOffset.x += c.offsetX
                shakeOffset.y += c.offsetY
                extraScale = min(max(extraScale * c.extraScale, 0.01), 20)
                spinExtra += c.rotation
                fadeOpacity *= c.opacity
            }
            var effective = tr
            effective.rotation += spinExtra
            effective = Self.applyParent(effective, layer: layer,
                                         layers: instruction.allLayers, time: time,
                                         compSize: compSize)
            // Fully invisible (opacity/fade 0 or zero scale): skip
            // transform + effects + matte entirely, like AE culling.
            if effective.opacity * fadeOpacity <= 0
                || effective.scaleX == 0 || effective.scaleY == 0 {
                continue
            }
            img = Self.transformed(img, transform: effective, compSize: compSize,
                                   extraScale: extraScale, offset: shakeOffset,
                                   aspectFit: layer.kind == .image)
            if layer.motionBlur {
                img = Self.motionBlurred(img, layer: layer, local: local,
                                         effective: effective, time: time,
                                         fps: instruction.fps,
                                         allLayers: instruction.allLayers,
                                         compSize: compSize)
            }

            // Pixel effects (shake/zoom/fade already applied geometrically)
            for effect in effects where effect.enabled
            && !GeometricEffects.geometricTypes.contains(effect.type) {
                img = EffectEngine.apply(effect, to: img, localTime: local,
                                         layerDuration: layer.duration, compSize: compSize)
            }

            if layer.masksEnabled, let mask = layer.mask {
                img = EffectEngine.masked(img, mask: mask, compSize: compSize)
            }
            if layer.masksEnabled {
                for extra in layer.extraMasks {
                    img = EffectEngine.masked(img, mask: extra, compSize: compSize)
                }
            }

            if layer.matteMode != "none", snapshot.matteMissing {
                let empty = CIImage(color: CIColor(red: 0, green: 0, blue: 0,
                                                   alpha: 0)).cropped(to: compRect)
                img = Self.applyTrackMatte(img, matte: empty,
                                           mode: layer.matteMode,
                                           compSize: compSize)
            } else if layer.matteMode != "none", let matteLayer = snapshot.matteLayer {
                // Matte source absent in time = empty matte (AE: base
                // hidden for alpha/luma, shown for inverted), never
                // silently unmatted.
                let matteImage = Self.matteSourceImage(
                    snapshot: snapshot, matteLayer: matteLayer, time: time,
                    request: request, compSize: compSize,
                    allLayers: instruction.allLayers,
                    fps: instruction.fps)
                    ?? CIImage(color: CIColor(red: 0, green: 0, blue: 0,
                                              alpha: 0))
                        .cropped(to: compRect)
                img = Self.applyTrackMatte(img, matte: matteImage,
                                           mode: layer.matteMode,
                                           compSize: compSize)
            }

            let opacity = (effective.opacity / 100) * fadeOpacity
            composite = EffectEngine.blend(img, over: composite,
                                           mode: layer.blendMode, opacity: opacity)
                .cropped(to: compRect)
        }
        return composite
    }

    /// Aspect-fill source into the composition, then anchor/scale/rotate/position.
    /// Model position is in composition points from the top-left (tutorial style);
    /// CoreImage origin is bottom-left, so Y is flipped here.
    static func transformed(_ image: CIImage, transform tr: JETransform,
                            compSize: CGSize, extraScale: Double,
                            offset: CGPoint, aspectFit: Bool = false,
                            compSized: Bool = false) -> CIImage {
        // Adjustment path: image is already in comp coordinates,
        // but extent-expanding effects (blur/glow/choker/shadow)
        // grow/offset the extent past the comp — deriving
        // baseScale/anchor from that extent shrank/shifted the
        // frame. Use compSize for anchor math only; do NOT
        // normalize extent origin to zero, that discarded the
        // offset and shifted content by the pad amount.
        let src = compSized ? compSize : image.extent.size
        guard src.width > 0, src.height > 0 else { return image }
        // Video fills the comp; still-image overlays fit (PNGs must not crop).
        let baseScale = compSized ? 1
            : aspectFit
            ? min(compSize.width / src.width, compSize.height / src.height)
            : max(compSize.width / src.width, compSize.height / src.height)
        let sx = baseScale * CGFloat(tr.scaleX / 100 * extraScale)
        let sy = baseScale * CGFloat(tr.scaleY / 100 * extraScale)
        // Non-compSized sources can carry a non-zero extent origin
        // (oriented stills); anchor math must include it or the
        // layer is misplaced by origin x scale.
        let origin = compSized ? CGPoint.zero : image.extent.origin
        let anchorPx = CGPoint(x: origin.x + CGFloat(tr.anchorX) * src.width,
                               y: origin.y + CGFloat(1 - tr.anchorY) * src.height)
        let pos = CGPoint(x: CGFloat(tr.positionX) + offset.x,
                          y: compSize.height - CGFloat(tr.positionY) - offset.y)
        let radians = CGFloat(-tr.rotation * Double.pi / 180)
        let t = CGAffineTransform(translationX: -anchorPx.x, y: -anchorPx.y)
            .concatenating(CGAffineTransform(scaleX: sx, y: sy))
            .concatenating(CGAffineTransform(rotationAngle: radians))
            .concatenating(CGAffineTransform(translationX: pos.x, y: pos.y))
        return image.transformed(by: t)
    }

    /// Parenting: child follows parent position/scale/rotation/opacity
    /// (null objects are the usual parent, like the tutorials).
    static func applyParent(_ tr: JETransform, layer: JELayer,
                            layers: [JELayer], time: Double,
                            compSize: CGSize, depth: Int = 0,
                            byID: [UUID: JELayer]? = nil) -> JETransform {
        // Depth cap is a cycle guard only: sanitize keeps legitimate
        // chains up to the 500-layer cap, so 16 silently truncated
        // deep parenting at render time.
        guard depth < 500, let parentID = layer.parentID else { return tr }
        // Dictionary built once per chain, not a linear scan per level
        // per frame (500-layer cap made deep chains quadratic).
        let lookup = byID ?? Dictionary(layers.map { ($0.id, $0) },
                                        uniquingKeysWith: { first, _ in first })
        guard let parent = lookup[parentID] else { return tr }
        // AE evaluates parent transform at comp time regardless
        // of parent in/out; keyframedValue clamps/loopOuts.
        let parentLocal = time - parent.start
        var p = parent.evaluatedTransform(atLocalTime: parentLocal)
        p = applyParent(p, layer: parent, layers: layers, time: time,
                        compSize: compSize, depth: depth + 1, byID: lookup)
        return tr.parented(by: p, compWidth: Double(compSize.width),
                           compHeight: Double(compSize.height))
    }

    /// Motion-blur approximation: directional blur along the layer's
    /// frame-to-frame movement (shutter-style, tutorials' toggle).
    static func motionBlurred(_ image: CIImage, layer: JELayer,
                              local: Double, effective: JETransform,
                              time: Double, fps: Int,
                              allLayers: [JELayer],
                              compSize: CGSize) -> CIImage {
        // Parented effective position, one comp frame earlier:
        // a child of a fast Null blurs; 60fps radius is not 2x.
        let frameDur = 1.0 / Double(min(max(fps, 1), 240))
        var before = layer.evaluatedTransform(
            atLocalTime: max(0, local - frameDur))
        before = applyParent(before, layer: layer, layers: allLayers,
                             time: max(0, time - frameDur),
                             compSize: compSize)
        let dx = effective.positionX - before.positionX
        let dy = effective.positionY - before.positionY
        let dist = sqrt(dx * dx + dy * dy)
        guard dist > 2, let f = CIFilter(name: "CIMotionBlur") else { return image }
        // AffineClamp only when the image covers the comp: for an
        // aspect-fit photo it smears edge colour across the frame.
        let coversComp = image.extent.contains(
            CGRect(origin: .zero, size: compSize))
        let clamped = coversComp
            ? (CIFilter(name: "CIAffineClamp", parameters: [
                kCIInputImageKey: image])?.outputImage ?? image)
            : image
        f.setValue(clamped, forKey: kCIInputImageKey)
        f.setValue(min(60, dist * 0.8), forKey: "inputRadius")
        f.setValue(atan2(-dy, dx), forKey: "inputAngle")
        return (f.outputImage ?? image).cropped(to: CGRect(origin: .zero, size: compSize))
    }

    /// Render the track-matte source layer's image (consumed, not composited).
    static func matteSourceImage(snapshot: LayerSnapshot, matteLayer: JELayer,
                                 time: Double,
                                 request: AVAsynchronousVideoCompositionRequest,
                                 compSize: CGSize, allLayers: [JELayer],
                                 fps: Int) -> CIImage? {
        guard matteLayer.isActive(at: time) else { return nil }
        var source: CIImage?
        switch matteLayer.kind {
        case .video:
            if let buffer = request.sourceFrame(byTrackID: snapshot.matteTrackID) {
                var img = CIImage(cvPixelBuffer: buffer)
                if snapshot.mattePreferredTransform != .identity {
                    img = img.transformed(by: snapshot.mattePreferredTransform)
                    img = img.transformed(by: CGAffineTransform(
                        translationX: -img.extent.origin.x,
                        y: -img.extent.origin.y))
                }
                source = img
            }
        case .text:
            // Animated text matte must reveal per-character, not
            // full text from frame 0 (static snapshot).
            if matteLayer.textAnim != "none" {
                let local0 = min(max(time - matteLayer.start, 0),
                                 matteLayer.duration)
                let animDur = min(matteLayer.duration, 1.2)
                let denom = animDur < 1.2
                    ? max(animDur - 1.0 / Double(max(1, fps)),
                          1.0 / Double(max(1, fps)))
                    : animDur
                let progress = denom > 0 ? min(1, local0 / denom) : 1
                if let cg = TextRenderer.renderAnimated(
                    layer: matteLayer, compSize: compSize,
                    progress: progress) {
                    source = CIImage(cgImage: cg)
                }
            } else if let cg = snapshot.matteTextImage {
                source = CIImage(cgImage: cg)
            }
        case .shape:
            if let cg = snapshot.matteTextImage { source = CIImage(cgImage: cg) }
        case .image:
            source = snapshot.matteStillImage
        case .solid:
            let c = CIColor(color: UIColor(hex: matteLayer.solidColorHex) ?? .black)
            source = CIImage(color: c).cropped(
                to: CGRect(origin: .zero, size: compSize))
        case .adjustment, .null:
            source = nil
        }
        guard var img = source else { return nil }
        let local = min(max(time - matteLayer.start, 0), matteLayer.duration)
        // Mirror the normal path: geometric + pixel effects, masks
        // and opacity all shape the matte (a 50%-opacity or keyed
        // matte source previously applied at full strength).
        // Its own matteMode is skipped: no recursion.
        let effects = matteLayer.effectsEnabled
            ? matteLayer.effects.map {
                matteLayer.evaluatedEffect($0, atLocalTime: local) }
            : []
        var extraScale = 1.0
        var shakeOffset = CGPoint.zero
        var fadeOpacity = 1.0
        var spinExtra = 0.0
        for effect in effects where effect.enabled
        && GeometricEffects.geometricTypes.contains(effect.type) {
            let c = GeometricEffects.contribution(
                type: effect.type, intensity: effect.intensity,
                secondary: effect.secondary, local: local,
                duration: matteLayer.duration)
            shakeOffset.x += c.offsetX
            shakeOffset.y += c.offsetY
            extraScale = min(max(extraScale * c.extraScale, 0.01), 20)
            spinExtra += c.rotation
            fadeOpacity *= c.opacity
        }
        var tr = matteLayer.evaluatedTransform(atLocalTime: local)
        tr.rotation += spinExtra
        tr = applyParent(tr, layer: matteLayer, layers: allLayers,
                         time: time, compSize: compSize)
        img = transformed(img, transform: tr, compSize: compSize,
                          extraScale: extraScale, offset: shakeOffset,
                          aspectFit: matteLayer.kind == .image)
        if matteLayer.motionBlur {
            // Mirror normal path: hard-edged matte from a blurred
            // source was inconsistent.
            img = motionBlurred(img, layer: matteLayer, local: local,
                                effective: tr, time: time, fps: fps,
                                allLayers: allLayers, compSize: compSize)
        }
        for effect in effects where effect.enabled
        && !GeometricEffects.geometricTypes.contains(effect.type) {
            img = EffectEngine.apply(effect, to: img, localTime: local,
                                     layerDuration: matteLayer.duration,
                                     compSize: compSize)
        }
        if matteLayer.masksEnabled, let mask = matteLayer.mask {
            img = EffectEngine.masked(img, mask: mask, compSize: compSize)
        }
        if matteLayer.masksEnabled {
            for extra in matteLayer.extraMasks {
                img = EffectEngine.masked(img, mask: extra, compSize: compSize)
            }
        }
        let opacity = min(max(tr.opacity / 100 * fadeOpacity, 0), 1)
        if opacity < 0.999 {
            // Alpha only (CIColorMatrix is unpremultiplied; scaling
            // RGB too squares it): matte strength follows source
            // opacity/fade like AE.
            if let f = CIFilter(name: "CIColorMatrix", parameters: [
                kCIInputImageKey: img,
                "inputRVector": CIVector(x: 1, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: 1, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: 1, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: CGFloat(opacity)),
                "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 0)
            ]), let out = f.outputImage {
                img = out
            }
        }
        return img
    }

    static func applyTrackMatte(_ image: CIImage, matte: CIImage,
                                mode: String, compSize: CGSize) -> CIImage {
        let compRect = CGRect(origin: .zero, size: compSize)
        let clear = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0))
            .cropped(to: compRect)
        func filtered(_ name: String, _ img: CIImage,
                      _ params: [String: Any]) -> CIImage {
            guard let f = CIFilter(name: name) else { return img }
            if f.inputKeys.contains(kCIInputImageKey) {
                f.setValue(img, forKey: kCIInputImageKey)
            }
            for (k, v) in params where f.inputKeys.contains(k) {
                f.setValue(v, forKey: k)
            }
            return f.outputImage ?? img
        }
        switch mode {
        case "alpha", "alphaInvert":
            // Full-comp extent first: outside the matte = alpha 0,
            // so invert shows the base there (not cropped away).
            var mask = matte.composited(over: clear).cropped(to: compRect)
            if mode == "alphaInvert" {
                mask = filtered("CIColorMatrix", mask, [
                    "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                    "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                    "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                    "inputAVector": CIVector(x: 0, y: 0, z: 0, w: -1),
                    "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1)
                ])
            }
            guard let f = CIFilter(name: "CIBlendWithAlphaMask", parameters: [
                kCIInputImageKey: image,
                kCIInputBackgroundImageKey: clear,
                kCIInputMaskImageKey: mask
            ]), let out = f.outputImage else {
                // Fail closed like matteMissing: alpha hides,
                // alphaInvert shows — never silently unmatted.
                return mode == "alphaInvert" ? image : clear
            }
            return out.cropped(to: compRect)
        case "luma", "lumaInvert":
            let black = CIImage(color: .black).cropped(to: compRect)
            var mask = filtered("CIColorControls",
                                matte.composited(over: black)
                                    .cropped(to: compRect),
                                ["inputBrightness": 0, "inputContrast": 1,
                                 "inputSaturation": 0])
            if mode == "lumaInvert" {
                // Premultiplied invert RGB' = a - RGB: CIColorInvert
                // turns transparent (0,0,0,0) into (1,1,1,0), whose
                // luminance 1 would show the base everywhere.
                mask = filtered("CIColorMatrix", mask, [
                    "inputRVector": CIVector(x: -1, y: 0, z: 0, w: 1),
                    "inputGVector": CIVector(x: 0, y: -1, z: 0, w: 1),
                    "inputBVector": CIVector(x: 0, y: 0, z: -1, w: 1),
                    "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                    "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 0)
                ])
            }
            guard let f = CIFilter(name: "CIBlendWithMask", parameters: [
                kCIInputImageKey: image,
                kCIInputBackgroundImageKey: clear,
                kCIInputMaskImageKey: mask.cropped(to: compRect)
            ]), let out = f.outputImage else {
                return mode == "lumaInvert" ? image : clear
            }
            return out.cropped(to: compRect)
        default:
            return image
        }
    }

}

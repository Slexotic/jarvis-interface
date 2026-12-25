import Foundation
import AVFoundation
import CoreMedia
import Photos
import CoreImage
import Combine
import UIKit

/// End-exactly-once background task: expiration and completion
/// handlers run on different queues and raced on a captured var.
final class BGTaskBox {
    private let lock = NSLock()
    private var id: UIBackgroundTaskIdentifier = .invalid
    private var expired = false
    private var finished = false
    func begin(name: String, expiration: @escaping () -> Void) {
        lock.lock(); expired = false; finished = false; lock.unlock()
        let task = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            // Completion may have beaten expiration to end(); a late
            // expiration must not overwrite a finished result.
            guard self?.claimExpiration() == true else { return }
            expiration()
            self?.expire()
        }
        // Expiration can fire before the ID is stored (saveNow during
        // backgrounding): end immediately instead of leaking the task.
        lock.lock(); id = task; let alreadyExpired = expired; lock.unlock()
        if alreadyExpired { end() }
    }
    private func expire() {
        lock.lock(); expired = true; lock.unlock()
        end()
    }
    private func claimExpiration() -> Bool {
        lock.lock(); defer { lock.unlock() }
        // Claim atomically: marking expired here (not in expire())
        // closes the window where owner end() and a second
        // expiration could both act.
        if finished || expired { return false }
        expired = true
        return true
    }
    func end() {
        lock.lock(); finished = true
        let task = id; id = .invalid; lock.unlock()
        if task != .invalid { UIApplication.shared.endBackgroundTask(task) }
    }
}

/// Renders the project with the same composition/compositor as preview.
final class Exporter: ObservableObject {
    @Published var isExporting = false
    @Published var progress: Double = 0
    @Published var exportedURL: URL? = nil
    @Published var message: String = ""
    @Published private(set) var savedToPhotos = false
    @Published private(set) var isSavingToPhotos = false

    private var session: AVAssetExportSession?
    private var timer: Timer?
    private var lastProgress: Float = 0
    private var lastProgressAt = Date()

    /// File Photos is copying right now. invalidate()/export()
    /// must not clear this: prune deleted the file mid-copy and
    /// the save failure was swallowed by the stale-completion
    /// guard. Cleared only in the Photos completions.
    private var savingURL: URL?
    private var changedDuringExport = false
    private var stallCancelled = false
    private var backgroundCancelled = false

    deinit { timer?.invalidate() }

    /// Project changed: any previous render no longer matches it.
    func invalidate() {
        if isExporting {
            changedDuringExport = true
            // Result would be discarded anyway; don't burn the render.
            session?.cancelExport()
            return
        }
        // Say why Save/Share vanished (async project mutation
        // behind the sheet cleared them silently).
        if exportedURL != nil {
            message = "Project changed — render again"
        }
        exportedURL = nil
        progress = 0
        savedToPhotos = false
        // isSavingToPhotos/savingURL survive: Photos copy in flight.
    }

    func export(project: JEProject, preset: String = AVAssetExportPresetHighestQuality,
                mediaURL: @escaping (String) -> URL) {
        guard !isExporting else {
            message = "Already rendering — wait for it to finish or cancel it"
            return
        }
        // Mirror the compositor's visibility: solo on a Null/Adjustment
        // hides every renderable layer, so the old guard passed and the
        // export rendered silent black. Song-only black exports stay
        // allowed (audio present), everything else refuses loudly.
        // Guide Layers never export: an all-guide project would
        // otherwise pass this guard and render silent black.
        let anySolo = project.layers.contains { $0.solo && $0.enabled && !$0.guideLayer }
        // Renderable in the export range, not just present: a layer
        // with a missing file, opacity pinned at 0, or entirely
        // outside the work area otherwise "succeeds" as black.
        // Stale work area past comp end: range logic falls back
        // to full comp, guard must too or it refuses valid exports.
        let staleArea = (project.workStart ?? 0) >= project.duration
        let guardWorkStart = staleArea ? 0
            : ((project.workStart?.isFinite == true)
               ? max(0, project.workStart!) : 0)
        // Intersect fixed comp duration: all-past-end project
        // exported silent black as success.
        let guardWorkEnd = staleArea
            ? (project.fixedDuration ?? Double.greatestFiniteMagnitude)
            : min(
            (project.workEnd?.isFinite == true)
                ? project.workEnd! : Double.greatestFiniteMagnitude,
            project.fixedDuration ?? Double.greatestFiniteMagnitude)
        // Matte-consumed sources never render standalone: a matted
        // base at opacity 0 + its source was the last black-export
        // hole (source counted, base invisible).
        var consumedIDs: Set<UUID> = []
        for i in project.layers.indices
        where project.layers[i].matteMode != "none" && i > 0 {
            let base = project.layers[i]
            let source = project.layers[i - 1]
            if base.enabled, !base.guideLayer, !anySolo || base.solo,
               base.kind != .adjustment, base.kind != .null,
               source.enabled, !source.guideLayer,
               source.kind != .null, source.kind != .adjustment {
                consumedIDs.insert(source.id)
            }
        }
        let hasVisibleRenderable = project.layers.contains { layer in
            guard layer.enabled, !layer.guideLayer,
                  !anySolo || layer.solo,
                  !consumedIDs.contains(layer.id),
                  layer.kind != .null, layer.kind != .adjustment,
                  layer.start < guardWorkEnd,
                  layer.start + layer.duration > guardWorkStart
            else { return false }
            // Empty text rasterizes to nothing.
            if layer.kind == .text,
               layer.text.trimmingCharacters(
                   in: .whitespacesAndNewlines).isEmpty {
                return false
            }
            let opacityKfs = layer.keyframes[TransformProperty.opacity.rawValue] ?? []
            let opacityVisible = opacityKfs.isEmpty
                ? layer.transform.opacity > 0
                : opacityKfs.contains { $0.value > 0 }
            guard opacityVisible else { return false }
            if layer.kind == .video || layer.kind == .image {
                guard let name = layer.mediaFileName,
                      FileManager.default.fileExists(
                        atPath: mediaURL(name).path)
                else { return false }
                // Corrupt media counts as present by fileExists but
                // renders nothing; probe readability at export time.
                if layer.kind == .video {
                    let asset = AVURLAsset(url: mediaURL(name))
                    guard asset.isPlayable, !asset.hasProtectedContent,
                          !asset.tracks(withMediaType: .video).isEmpty
                    else { return false }
                } else {
                    // CIImage(contentsOf:) is lazy: header-valid
                    // truncated images passed and rendered black.
                    guard CompositionBuilder.loadStillImage(
                        url: mediaURL(name), maxDimension: 256) != nil
                    else { return false }
                }
            }
            return true
        }
        // Song must actually land in the work area with audible
        // material left after trim, else black+silent "success".
        let hasSong = project.audio.map { audio in
            guard audio.volume > 0, audio.start < guardWorkEnd,
                  FileManager.default.fileExists(
                    atPath: mediaURL(audio.fileName).path)
            else { return false }
            let asset = AVURLAsset(url: mediaURL(audio.fileName))
            guard asset.isPlayable, !asset.hasProtectedContent,
                  let track = asset.tracks(withMediaType: .audio).first
            else { return false }
            let trackEnd = track.timeRange.start.seconds
                + track.timeRange.duration.seconds
            let songEnd = audio.start + max(0, trackEnd
                - audio.trimStart - audio.trimEnd)
            return audio.trimStart < trackEnd && songEnd > guardWorkStart
        } ?? false
        guard hasVisibleRenderable || hasSong else {
            let enabled = project.layers.filter { $0.enabled }
            message = anySolo
                ? "Solo is hiding every clip — turn Solo off or solo a clip before rendering"
                : (!enabled.isEmpty && enabled.allSatisfy { $0.guideLayer }
                    ? "Every layer is a Guide Layer (preview only) — turn Guide off on a layer before rendering"
                    : project.layers.isEmpty
                    ? "Add a clip or layer before rendering"
                    : "Nothing renders in the export range — check Solo/Guide, opacity, work area and missing media")
            return
        }
        // Free-space precheck: a render that dies at 90% for storage
        // reads as a hang. Rough need: ~2MB/s of exported range +
        // headroom, floored at 50MB (a fixed 50MB let long renders
        // start on a nearly-full phone and die near the end).
        // NaN work area would trap Int64 below (min/max propagate
        // NaN in this order); finite-clamp like build() does.
        // Size from what will actually render: a disabled/guide
        // layer ending at 3600s demanded gigabytes for a 10s export.
        let visibleEnd = project.layers.filter {
            $0.enabled && !$0.guideLayer && (!anySolo || $0.solo)
        }.map { $0.end }.filter { $0.isFinite }.max() ?? 0
        let rawDuration = project.fixedDuration ?? max(visibleEnd, 0)
        let safeDuration = rawDuration.isFinite
            ? min(max(rawDuration, 0), 3600) : 0
        let safeWorkEnd = (project.workEnd?.isFinite == true)
            ? project.workEnd! : safeDuration
        let safeWorkStart = (project.workStart?.isFinite == true)
            ? project.workStart! : 0
        var exportSeconds = max(0, min(safeWorkEnd, safeDuration)
                                - max(0, safeWorkStart))
        // Fallback ranges export the FULL comp; sizing from the
        // stale area (~0s) let 4K renders start on a full phone.
        let areaEmpty = (project.workStart != nil
                         && project.workEnd != nil
                         && safeWorkEnd <= safeWorkStart)
            || (project.workStart == nil && project.workEnd != nil
                && safeWorkEnd <= 0)
            || (project.workStart != nil
                && safeWorkStart >= safeDuration - 0.01)
        if areaEmpty { exportSeconds = safeDuration }
        // HighestQuality at 4K60 far exceeds 2MB/s; scale the
        // estimate by pixels*fps vs the 1080x1920@30 baseline.
        let pixelRate = Double(max(2, project.width))
            * Double(max(2, project.height)) * Double(max(1, project.fps))
        let rateFactor = min(16, max(1, pixelRate / (1080.0 * 1920 * 30)))
        let neededBytes = max(50_000_000,
                              Int64(exportSeconds * 2_000_000 * rateFactor)
                              + 20_000_000)
        if let values = try? ProjectStore.exportsDir.resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let free = values.volumeAvailableCapacityForImportantUsage,
           free < neededBytes {
            message = "Not enough free storage to render (needs about \(neededBytes / 1_000_000)MB free) — free up space and try again"
            return
        }
        let built = CompositionBuilder.build(project: project, forExport: true, mediaURL: mediaURL)
        guard let session = AVAssetExportSession(asset: built.composition,
                                                 presetName: preset) else {
            message = "Export not available for this project"
            return
        }
        let safeName = ExportNaming.safeFileName(project.name)
        let out = ProjectStore.exportsDir
            .appendingPathComponent("\(safeName)-\(Int(Date().timeIntervalSince1970 * 1000))-\(UUID().uuidString.prefix(8)).mp4")
        session.outputURL = out
        session.outputFileType = .mp4
        session.videoComposition = built.videoComposition
        session.audioMix = built.audioMix
        session.shouldOptimizeForNetworkUse = false // Photos/share file: skip moov rewrite + double disk
        // Work area: export only the marked range when set. A stale
        // work area past the (shortened) comp end exports the full
        // comp with a warning instead of a silent 0.05s sliver.
        var workWarnings: [String] = []
        // Finite-checked once: raw NaN work area reached CMTime.
        let finiteWorkStart = (project.workStart?.isFinite == true)
            ? project.workStart : nil
        let finiteWorkEnd = (project.workEnd?.isFinite == true)
            ? project.workEnd : nil
        var rangeStart = min(max(finiteWorkStart ?? 0, 0),
                             max(0, built.duration - 0.01))
        var rangeEnd = min(max(finiteWorkEnd ?? built.duration,
                               rangeStart + 0.01), built.duration)
        // Only a truly empty/inverted area falls back to full comp;
        // a deliberate tiny area exports tiny.
        if let ws = finiteWorkStart, let we = finiteWorkEnd, we <= ws {
            workWarnings.append("Work area was empty — exported full comp")
            rangeStart = 0
            rangeEnd = built.duration
        }
        // Single-sided end at/before zero is likewise empty, not a
        // deliberate 0.01s sliver export.
        if finiteWorkStart == nil, let we = finiteWorkEnd, we <= 0 {
            workWarnings.append("Work area was empty — exported full comp")
            rangeStart = 0
            rangeEnd = built.duration
        }
        if let ws = finiteWorkStart, let we = finiteWorkEnd,
           we - ws > 0.1, rangeEnd - rangeStart < (we - ws) * 0.5,
           ws < built.duration - 0.05 {
            workWarnings.append("Work area mostly past comp end — exported only the part inside")
        }
        if let ws = finiteWorkStart, ws >= built.duration - 0.01 {
            workWarnings.append("Work area was past the comp end — exported full comp")
            rangeStart = 0
            rangeEnd = built.duration
        }
        session.timeRange = CMTimeRange(
            start: CMTime(seconds: rangeStart, preferredTimescale: 600),
            duration: CMTime(seconds: rangeEnd - rangeStart, preferredTimescale: 600))
        self.session = session
        changedDuringExport = false
        isExporting = true
        progress = 0
        exportedURL = nil
        savedToPhotos = false
        // isSavingToPhotos/savingURL survive a new render; prune
        // excludes savingURL so the Photos copy can't lose its file.
        stallCancelled = false
        backgroundCancelled = false
        message = "Rendering…"

        lastProgress = 0
        lastProgressAt = Date()
        let allWarnings = workWarnings + built.warnings
        let exportWarnings = allWarnings.count > 4
            ? Array(allWarnings.prefix(4)) + ["+\(allWarnings.count - 4) more warnings"]
            : allWarnings
        if !exportWarnings.isEmpty {
            message = "Rendering… (\(exportWarnings.joined(separator: "; ")))"
        }
        // .common mode: progress/watchdog keep ticking while scrolling
        // (scheduledTimer's default mode pauses during scroll tracking).
        var stallSignalled = false
        var lastTick = Date()
        let t = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            guard let self, let s = self.session else { return }
            // Backgrounding suspends the timer; wall-clock gap must not
            // read as a stall on return and cancel a healthy export.
            if Date().timeIntervalSince(lastTick) > 5 {
                self.lastProgressAt = Date()
                self.lastProgress = s.progress
            }
            lastTick = Date()
            // Publish only on real change: republishing the same value
            // 5x/sec churns every view observing the exporter.
            let sp = s.progress.isFinite
                ? min(max(Double(s.progress), 0), 1) : self.progress
            if Int(sp * 100) != Int(self.progress * 100) {
                self.progress = sp
            }
            if s.progress > self.lastProgress + 0.000001 {  // any progress resets: long comps move <0.001 per 120s legitimately
                self.lastProgress = s.progress
                self.lastProgressAt = Date()
            } else if !stallSignalled,
                      Date().timeIntervalSince(self.lastProgressAt)
                        > min(900, 120 * rateFactor) {
                // Heavy comps (4K60, many effects) legitimately show
                // no progress movement for minutes on the serial
                // compositor queue; scale the watchdog with them.
                // No progress for 2 minutes: fail instead of hanging
                // forever. Once only — completion may lag the cancel.
                stallSignalled = true
                self.stallCancelled = true
                s.cancelExport()
                self.message = "Export stalled and was cancelled"
            }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        let exportTimer = t
        // Background protection: leaving the app mid-render must
        // not suspend/kill a long export.
        let bgTask = BGTaskBox()
        bgTask.begin(name: "AE export") { [weak self] in
            // Expiration: cancel loudly instead of suspending mid-render
            // (watchdog tick-gap reset would mask the stall on return).
            session.cancelExport()
            DispatchQueue.main.async {
                // Completion may have beaten expiration: never
                // overwrite a finished export's success message.
                guard self?.isExporting == true else { return }
                self?.backgroundCancelled = true
                self?.message = "Export cancelled — app was backgrounded too long"
            }
        }
        session.exportAsynchronously { [weak self] in
            bgTask.end()  // synchronous: expiration can't claim after
            DispatchQueue.main.async {
                exportTimer.invalidate()
                guard let self else { return }
                if self.timer === exportTimer { self.timer = nil }
                self.isExporting = false
                self.session = nil  // release composition/track buffers
                let warningSuffix = exportWarnings.isEmpty ? ""
                    : " — warnings: "
                        + exportWarnings.joined(separator: "; ")
                switch session.status {
                case .completed:
                    let outSize = (try? FileManager.default
                        .attributesOfItem(atPath: out.path))?[.size]
                        as? Int ?? 0
                    if outSize <= 0 {
                        self.progress = min(self.progress, 0.99)
                        self.exportedURL = nil
                        self.message = "Export failed — no video was written. Render again" + warningSuffix
                        try? FileManager.default.removeItem(at: out)
                    } else if self.changedDuringExport {
                        // Project edited mid-render: this file is stale.
                        self.progress = min(self.progress, 0.99)
                        self.exportedURL = nil
                        self.message = "Project changed during render — render again for the current version" + warningSuffix
                        try? FileManager.default.removeItem(at: out)
                    } else {
                        self.progress = 1
                        self.exportedURL = out
                        self.message = exportWarnings.isEmpty
                            ? "Export complete — no watermark"
                            : "Export complete with warnings: "
                                + exportWarnings.joined(separator: "; ")
                        Self.pruneOldExports(keeping: [out, self.savingURL].compactMap { $0 })
                    }
                case .cancelled:
                    self.progress = min(self.progress, 0.99)
                    try? FileManager.default.removeItem(at: out)
                    // Flag, not message substring: other paths may
                    // rewrite message before completion lands.
                    self.message = (self.stallCancelled
                        ? "Export stalled and was cancelled"
                        : (self.backgroundCancelled
                            ? "Export cancelled — app was backgrounded too long"
                            : (self.changedDuringExport
                            ? "Render cancelled — project changed; render again"
                            : "Export cancelled")))
                        + warningSuffix
                default:
                    self.progress = min(self.progress, 0.99)
                    try? FileManager.default.removeItem(at: out)
                    self.message = (self.stallCancelled
                        ? "Export stalled and was cancelled"
                        : "Export failed: \(session.error?.localizedDescription ?? "unknown error")")
                        + warningSuffix
                }
            }
        }
    }

    func cancel() {
        if isExporting { message = "Cancelling render…" }
        session?.cancelExport()
    }

    func saveToPhotos() {
        guard let url = exportedURL, !isSavingToPhotos
        else { return }
        // File pruned/deleted since render: Photos would report success
        // for an empty change request. Fail loudly instead.
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int ?? 0
        guard size > 0 else {
            exportedURL = nil
            message = "Export file is gone — render again"
            return
        }
        // Photos duplicates the file; fail early with a clear
        // message instead of a generic late "Save failed".
        if let values = try? url.resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let free = values.volumeAvailableCapacityForImportantUsage,
           free < Int64(size) + 20_000_000 {
            message = "Not enough free storage to save to Photos (needs about \(size / 1_000_000)MB free) — free up space or use Share / Save to Files"
            return
        }
        isSavingToPhotos = true
        savingURL = url
        // Backgrounding mid-copy must not suspend the save with
        // isSavingToPhotos stuck (export/bake already hold tasks).
        let bg = BGTaskBox()
        bg.begin(name: "AE Photos save") { [weak self] in
            DispatchQueue.main.async {
                guard let self, self.savingURL == url else { return }
                // Do NOT clear in-flight: performChanges can't be
                // cancelled; clearing invites a duplicate save.
                // Completion clears state.
                if self.exportedURL == url {
                    self.message = "Save still finishing in background…"
                }
            }
        }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { [weak self] status in
            // Expiration may have cleared this save (and a retry
            // started): stale callback must not save twice.
            guard self?.savingURL == url else { bg.end(); return }
            guard status == .authorized || status == .limited else {
                bg.end()
                DispatchQueue.main.async {
                    if self?.savingURL == url {
                        self?.savingURL = nil
                        self?.isSavingToPhotos = false
                    }
                    self?.message = "Photos permission denied — allow in Settings > Privacy > Photos, or use Share / Save to Files"
                }
                return
            }
            var requestCreated = false
            PHPhotoLibrary.shared().performChanges({
                // nil request (invalid file) still reports success;
                // capture it so we never claim "Saved" falsely.
                requestCreated = PHAssetChangeRequest
                    .creationRequestForAssetFromVideo(atFileURL: url) != nil
            }) { success, error in
                bg.end()
                let success = success && requestCreated
                DispatchQueue.main.async {
                    // Always release the in-flight file; ignore the
                    // message for a superseded export.
                    if self?.savingURL == url {
                        self?.savingURL = nil
                        self?.isSavingToPhotos = false
                    }
                    if success, self?.exportedURL == url {
                        self?.savedToPhotos = true
                    }
                    self?.message = success
                        ? (self?.exportedURL == url ? "Saved to Photos"
                           : "Previous render saved to Photos")
                        : "Save failed: \(error?.localizedDescription ?? "unknown")"
                }
            }
        }
    }
}


extension Exporter {
    /// Keep only the newest few renders; exports are big and storage is not.
    static func pruneOldExports(keeping keep: [URL], maxKeep: Int = 5) {
        let dir = ProjectStore.exportsDir
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.contentModificationDateKey])
        else { return }
        // Precompute dates once: stat-ing inside the comparator is
        // O(n log n) syscalls on main and can break strict ordering.
        let dated = files.map { url in
            (url: url, date: (try? url.resourceValues(
                forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast)
        }
        let sorted = dated.sorted { $0.date > $1.date }.map { $0.url }
        let mp4s = sorted.filter {
            $0.pathExtension.lowercased() == "mp4"
                && ((try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory != true)
        }
        // Count cap AND byte cap: five multi-GB renders could
        // fill the phone. Kept files always survive.
        // Seed from kept files actually present (deduped): an
        // older kept file must count before newer ones are tested.
        let keptFiles = mp4s.filter { keep.contains($0) }
        var keptCount = keptFiles.count
        var keptBytes: Int64 = keptFiles.reduce(0) { sum, file in
            sum + Int64((try? file.resourceValues(
                forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
        for file in mp4s {
            let size = Int64((try? file.resourceValues(
                forKeys: [.fileSizeKey]))?.fileSize ?? 0)
            if keep.contains(file) { continue }
            // Test before adding: deleted files must not consume
            // count/byte budget for smaller later exports.
            if keptCount + 1 > maxKeep
                || keptBytes + size > 2_000_000_000 {
                try? FileManager.default.removeItem(at: file)
            } else {
                keptCount += 1
                keptBytes += size
            }
        }
    }
}

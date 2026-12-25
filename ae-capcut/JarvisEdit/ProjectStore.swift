import Foundation
import AVFoundation
import Combine
import SwiftUI
import CoreImage
import UIKit

/// Owns the project, persistence, media files and all editing operations.
final class ProjectStore: ObservableObject {
    @Published var project: JEProject {
        didSet {
            scheduleSave()
            recordUndo(from: oldValue)
            // Comp shrank (delete/speed/trim): never leave the playhead
            // past the end, or the next added layer lands in a gap.
            let d = project.duration
            if playhead > d { playhead = d }
            if playhead < 0 || !playhead.isFinite { playhead = 0 }
        }
    }
    @Published var canUndo = false
    @Published var canRedo = false
    private var undoStack: [JEProject] = []
    private var redoStack: [JEProject] = []
    private var applyingHistory = false
    /// Bumped on New Project / Undo / Redo: async imports captured
    /// before the bump must not land in the changed project.
    private var importGeneration = 0
    /// Batch imports capture this at start and abort if it moves
    /// (New Project/Undo mid-batch must not receive the rest).
    var currentImportGeneration: Int { importGeneration }
    private var audioImportToken = 0
    private var pendingUndoBase: JEProject?
    private var pendingRedoStash: [JEProject] = []
    private var undoWork: DispatchWorkItem?
    @Published var selectedLayerID: UUID? = nil
    /// Panels ask ContentView to switch tabs (e.g. empty selection).
    @Published var panelRequest: String? = nil
    /// Panels bump this to pause playback before an edit drag, so
    /// keyframes aren't sprayed along an advancing playhead.
    @Published var pauseRequest = 0
    func requestPause() { pauseRequest += 1 }
    @Published var playhead: Double = 0 {
        didSet {
            // Non-finite playhead would poison layer starts/beats
            // and make every JSON save throw.
            if !playhead.isFinite { playhead = 0 }
            else if playhead < 0 { playhead = 0 }
            // Direct sets (keyframe jump, import append) must not
            // land past a fixed comp end either.
            else if playhead > project.duration {
                playhead = project.duration
            }
        }
    }
    @Published var statusMessage: String = "" {
        didSet {
            // Identical re-sets (locked-slider drag ticks) must
            // not re-announce or reset the clear timer.
            guard oldValue != statusMessage else { return }
            statusSetAt = Date()
            if !statusMessage.isEmpty {
                UIAccessibility.post(notification: .announcement,
                                     argument: statusMessage)
            }
            statusClearWork?.cancel()
            // Progress messages ("Baking…") stay until replaced.
            guard !statusMessage.isEmpty,
                  !statusMessage.hasSuffix("…") else { return }
            let message = statusMessage
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.statusMessage == message else { return }
                self.statusMessage = ""
            }
            statusClearWork = work
            let lower = message.lowercased()
            let isWarning = message.hasPrefix("Warning")
                || ["couldn't", "could not", "discarded", "limit reached",
                    "failed", "locked", "not added", "missing",
                    "unreadable", "refused"].contains { lower.contains($0) }
            let clearDelay: TimeInterval = isWarning ? 20 : 8
            DispatchQueue.main.asyncAfter(deadline: .now() + clearDelay, execute: work)
        }
    }
    private(set) var statusSetAt = Date.distantPast
    private var statusClearWork: DispatchWorkItem?

    private var saveWork: DispatchWorkItem?
    private let saveQueue = DispatchQueue(label: "ae.project.save")
    private var saveGeneration = 0
    private let saveGenerationLock = NSLock()
    private func bumpSaveGeneration() -> Int {
        saveGenerationLock.lock(); defer { saveGenerationLock.unlock() }
        saveGeneration += 1; return saveGeneration
    }
    private func currentSaveGeneration() -> Int {
        saveGenerationLock.lock(); defer { saveGenerationLock.unlock() }
        return saveGeneration
    }
    @Published private(set) var savedPresetList: [EffectPreset] = []
    @Published var isBaking = false
    @Published private(set) var detectingBeats = false
    @Published private(set) var convertingAudio = false
    private var lastAutoKeyframeStatusAt = Date.distantPast
    @Published var bakeProgress: Double = 0
    /// Thread-safe cancel flag for the background baker.
    final class CancelFlag {
        private let lock = NSLock()
        private var value = false
        func cancel() { lock.lock(); value = true; lock.unlock() }
        var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return value }
    }
    private var bakeCancelFlag: CancelFlag?
    private var bakeCancelSilent = false
    func cancelBake(silent: Bool = false) {
        // Project replacement: completion must not overwrite the
        // New/Restore confirmation with "Bake cancelled".
        bakeCancelSilent = silent  // explicit cancel must report
        if !silent, isBaking { statusMessage = "Cancelling bake…" }
        bakeCancelFlag?.cancel()
    }
    // Beat/convert waveform scans: cancellable on song/project change
    // (results already discarded, this stops the CPU/thermal cost).
    private var beatScanFlag: WaveformCancelFlag?
    private var convertScanFlag: WaveformCancelFlag?
    func cancelAudioScans() {
        beatScanFlag?.cancel(); convertScanFlag?.cancel()
        // Reset running state now, not at scan completion: a
        // re-tap before the old scan drained was dropped with a
        // sticky "already running…" status. Completion identity
        // checks (flag ===) keep stale completions from clearing
        // a newer scan.
        beatScanFlag = nil; convertScanFlag = nil
        detectingBeats = false; convertingAudio = false
    }

    init() {
        var didLoad = false
        if let loaded = Self.loadProject() {
            project = loaded
            didLoad = true
        } else {
            project = JEProject()
        }
        selectedLayerID = project.layers.first?.id
        if Self.lastLoadRecovered {
            statusMessage = "Recovered your project from backup — check it looks right"
        } else if Self.lastLoadFailed {
            statusMessage = "Project file was unreadable and quarantined — starting fresh; the old file is kept in Documents"
        }
        savedPresetList = Self.loadPresetsFromDisk()
        if Self.lastPresetsLoadFailed {
            let presetMsg = "Saved presets were unreadable and quarantined — starting with none"
            statusMessage = statusMessage.isEmpty ? presetMsg
                : statusMessage + " · " + presetMsg
        }
        if !statusMessage.isEmpty {
            // didSet doesn't fire in init: schedule the clear (and
            // announcement) the setter would have. After presets
            // load, so their message clears too.
            let message = statusMessage
            DispatchQueue.main.async {
                UIAccessibility.post(notification: .announcement,
                                     argument: message)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
                guard let self, self.statusMessage == message else { return }
                self.statusMessage = ""
            }
        }
        // Only prune when a real project loaded: an empty fallback project
        // must never make every media file look orphaned.
        if didLoad { pruneOrphanedMedia() }
        // Killed mid-bake orphans .bake-tmp-*.mp4 (up to ~177MB)
        // in Media for the 14-day orphan cutoff. No bake can be
        // running at launch, so sweep unconditionally.
        // Snapshot the list NOW, synchronously: listing on the
        // utility queue could enumerate (and delete) a bake the
        // user started after launch.
        let bakeTmpOrphans = ((try? FileManager.default
            .contentsOfDirectory(at: Self.mediaDir,
                                 includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix(".bake-tmp-")
                || $0.lastPathComponent.hasPrefix(".import-tmp-") }
        DispatchQueue.global(qos: .utility).async {
            for file in bakeTmpOrphans {
                try? FileManager.default.removeItem(at: file)
            }
        }
        // Memory warning is the usual jetsam precursor: flush a
        // pending debounced save while there's still a chance,
        // instead of losing the last edit window with the process.
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil, queue: .main) { [weak self] _ in
            guard let self, self.saveWork != nil
                    || self.savePendingSince != nil else { return }
            self.saveNow()
        }
    }

    /// Delete media files no longer referenced by the project, undo/redo
    /// history, or the .bak copy — and only when older than 14 days, so a
    /// recently deleted layer can still be recovered by undo/relaunch.
    func pruneOrphanedMedia() {
        // Launch path: backup decodes (up to 3x16MB) must not block
        // first frame. Snapshot state, do the work on utility queue.
        let projectSnap = project
        let undoSnap = undoStack
        let redoSnap = redoStack
        let pendingSnap = pendingUndoBase
        let presetsSnap = savedPresetList
        DispatchQueue.global(qos: .utility).async {
        var referenced = Set<String>()
        // Normalize aliases (sub/<UUID>.mp4, padded, upper-case ext):
        // exact-match deleted media a recovery copy still needs.
        func ref(_ name: String) {
            if let safe = safeMediaFileName(name) {
                referenced.insert(safe.lowercased())
            }
        }
        func collect(_ p: JEProject) {
            for layer in p.layers {
                if let name = layer.mediaFileName { ref(name) }
                for effect in layer.effects {
                    if let name = effect.fileName { ref(name) }
                }
            }
            if let audio = p.audio { ref(audio.fileName) }
        }
        collect(projectSnap)
        undoSnap.forEach(collect)
        redoSnap.forEach(collect)
        if let pending = pendingSnap { collect(pending) }
        for preset in presetsSnap {
            for effect in preset.effects {
                if let name = effect.fileName { ref(name) }
            }
        }
        // Quarantined projects still reference media the user may
        // recover — and they were quarantined because decode failed,
        // so collecting refs from them can't work. Skip pruning
        // entirely while any quarantine file exists.
        guard let docs = try? FileManager.default.contentsOfDirectory(
            at: ProjectStore.documents, includingPropertiesForKeys: nil)
        else { return }  // listing failed: fail closed, never prune
        if docs.contains(where: {
               $0.lastPathComponent.hasPrefix("project-corrupt-")
                   || $0.lastPathComponent.hasPrefix("project-oversize-")
                   || $0.lastPathComponent.hasPrefix("presets.json.corrupt")
                   || $0.lastPathComponent.hasPrefix("presets.json.oversize")
                   || $0.lastPathComponent == "presets.json.partial"
           }) {
            return
        }
        // Both recovery copies: media referenced only by the session
        // backup must survive pruning too, or recovery loses its clips.
        for name in ["project.json.bak", "project.json.session-bak",
                     "project.json.session-bak.prev",
                     "project-before-new.json",
                     "project-before-new.json.prev"] {
            let bak = ProjectStore.documents.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: bak.path) else { continue }
            // A backup that exists but won't decode may still be
            // manually recoverable: never prune its media.
            let bakSize = (try? FileManager.default.attributesOfItem(
                atPath: bak.path)[.size] as? Int) ?? 0
            guard bakSize <= 16 * 1024 * 1024,
                  let data = try? Data(contentsOf: bak),
                  !Self.decodeExpansionRisk(data),
                  let backup = try? JSONDecoder().decode(JEProject.self, from: data)
            else { return }
            collect(backup)
        }
        let dir = Self.mediaDir
        let cutoff = Date().addingTimeInterval(-14 * 24 * 3600)
        // No extension whitelist: UUID-name gate below is the
        // safety check; aif/tif/bmp/mkv orphans leaked forever.
        DispatchQueue.global(qos: .utility).async {
            let fm = FileManager.default
            guard let files = try? fm.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: [.contentModificationDateKey])
            else { return }
            for file in files where !referenced.contains(file.lastPathComponent.lowercased())
                && UUID(uuidString: file.deletingPathExtension()
                    .lastPathComponent) != nil {
                let modified = (try? file.resourceValues(
                    forKeys: [.contentModificationDateKey]))?.contentModificationDate
                if let modified, modified < cutoff {
                    try? fm.removeItem(at: file)
                }
            }
        }
        }
    }

    // MARK: Paths
    static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    // Created once: mediaURL is called per layer per rebuild,
    // createDirectory per call was syscall churn in hot paths.
    static let mediaDir: URL = {
        let d = ProjectStore.documents.appendingPathComponent("Media", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()
    static let exportsDir: URL = {
        var d = ProjectStore.documents.appendingPathComponent("Exports", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        // Re-renderable multi-GB MP4s must not inflate iCloud backup.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? d.setResourceValues(values)
        return d
    }()
    func mediaURL(_ fileName: String) -> URL {
        // Basename only: a crafted "../project.json" must never
        // resolve (or be deleted) outside Media.
        Self.mediaDir.appendingPathComponent(
            (fileName as NSString).lastPathComponent)
    }

    // MARK: Persistence
    private static var projectFile: URL { documents.appendingPathComponent("project.json") }

    private(set) static var lastLoadRecovered = false
    private(set) static var lastLoadFailed = false
    private(set) static var lastPresetsLoadFailed = false
    private static var sessionBakWritten = false

    /// Byte cap doesn't bound element count: 16MB of [{},{},...]
    /// materializes millions of objects before sanitize caps, and
    /// a decode jetsam never quarantines (crash loop every launch).
    /// Brace count is a cheap element-count proxy; legit max-size
    /// projects stay far below this.
    static func decodeExpansionRisk(_ data: Data) -> Bool {
        // String-aware (Models): commas/braces inside text layers
        // are content, not structure — counting them quarantined
        // legit max-size projects on relaunch.
        jsonDecodeExpansionRisk(data)
    }

    private static func loadProject() -> JEProject? {
        for file in [projectFile,
                     documents.appendingPathComponent("project.json.bak"),
                     documents.appendingPathComponent("project.json.session-bak"),
                     documents.appendingPathComponent("project.json.session-bak.prev")] {
            let size = (try? FileManager.default.attributesOfItem(
                atPath: file.path)[.size] as? Int) ?? 0
            if size > 16 * 1024 * 1024 { // decode expands before sanitize caps: keep jetsam surface small
                // Quarantine oversize too: leaving it as main lets the
                // next save copy it over the good .bak.
                lastLoadFailed = true
                let q = documents.appendingPathComponent(
                    "project-oversize-\(UUID().uuidString).json")
                try? FileManager.default.moveItem(at: file, to: q)
                continue
            }
            guard let data = try? Data(contentsOf: file) else {
                // Exists but unreadable != absent: flag it so the
                // first save doesn't silently overwrite the only copy
                // without the user hearing about the failure.
                if FileManager.default.fileExists(atPath: file.path) {
                    lastLoadFailed = true
                }
                continue
            }
            if decodeExpansionRisk(data) {
                lastLoadFailed = true
                let q = documents.appendingPathComponent(
                    "project-oversize-\(UUID().uuidString).json")
                try? FileManager.default.moveItem(at: file, to: q)
                continue
            }
            if var project = try? JSONDecoder().decode(JEProject.self, from: data) {
                project.sanitize()
                // Session backup from the loaded state itself: if main
                // was quarantined and we recovered from .bak, the first
                // saves must not overwrite the recovered original.
                if !sessionBakWritten {
                    // Rotate, don't overwrite: relaunching after an
                    // accidental wipe must not destroy the pre-wipe
                    // recovery copy with the wiped state.
                    let bak = documents.appendingPathComponent(
                        "project.json.session-bak")
                    let prev = documents.appendingPathComponent(
                        "project.json.session-bak.prev")
                    try? FileManager.default.removeItem(at: prev)
                    try? FileManager.default.moveItem(at: bak, to: prev)
                    if (try? data.write(to: bak, options: .atomic)) != nil {
                        sessionBakWritten = true
                    }
                }
                if file.lastPathComponent.contains(".bak") {
                    lastLoadRecovered = true
                }
                return project
            }
            lastLoadFailed = true
            // Undecodable project: quarantine it, never let the next save
            // silently overwrite the only recoverable copy.
            // UUID suffix: main+bak corrupt in the same second must
            // not collide (second move would fail silently).
            let quarantine = documents.appendingPathComponent(
                "project-corrupt-\(UUID().uuidString).json")
            try? FileManager.default.moveItem(at: file, to: quarantine)
        }
        return nil
    }

    /// First mutation time of the current unsaved window: the 0.4s
    /// debounce resets on every mutation, so a long continuous drag
    /// could starve autosave indefinitely. Max-wait caps that at 5s.
    private var savePendingSince: Date?

    private func scheduleSave() {
        let now = Date()
        if savePendingSince == nil { savePendingSince = now }
        if let since = savePendingSince,
           now.timeIntervalSince(since) >= 5 {
            savePendingSince = nil
            saveWork?.cancel()
            saveWork = nil
            let generation = bumpSaveGeneration()
            let snapshot = project
            saveQueue.async { [weak self] in
                guard let self,
                      generation == self.currentSaveGeneration()
                else { return }
                self.writeProject(snapshot)
            }
            return
        }
        saveWork?.cancel()
        let generation = bumpSaveGeneration()
        let snapshot = project
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.savePendingSince = nil
            self.saveWork = nil  // stale non-nil forced save on
            // every memory warning (cycle 1233)
            self.saveQueue.async {
                // Serial queue + generation: an older save can never land
                // after a newer one.
                guard generation == self.currentSaveGeneration() else { return }
                self.writeProject(snapshot)
            }
        }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    private var lastOversizeWarnAt = Date.distantPast
    private func writeProject(_ snapshot: JEProject) {
        // Load quarantines >16MB: never write a file we would refuse
        // to read back (bak would be overwritten with it too). A NaN
        // anywhere makes encode throw: retry with a sanitized copy
        // instead of failing every save for the rest of the session.
        var data = try? JSONEncoder().encode(snapshot)
        if data == nil || (data?.count ?? 0) > 15_000_000 {
            var clean = snapshot
            clean.sanitize()
            data = try? JSONEncoder().encode(clean)
        }
        guard let data else {
            DispatchQueue.main.async {
                self.statusMessage = "Warning: project could not be saved"
            }
            return
        }
        // Loader also quarantines decode-expansion risk: never
        // write a file we would refuse to read back.
        if data.count > 15_000_000 || Self.decodeExpansionRisk(data) {
            if Date().timeIntervalSince(lastOversizeWarnAt) > 60 {
                lastOversizeWarnAt = Date()
                DispatchQueue.main.async {
                    self.statusMessage = "Warning: project too large to save safely — delete some layers or keyframes; last good save kept…"
                }
            }
            return
        }
        let bak = ProjectStore.documents.appendingPathComponent("project.json.bak")
        var pendingBak: Data?
        let mainSize = (try? FileManager.default.attributesOfItem(
            atPath: Self.projectFile.path)[.size] as? Int) ?? 0
        if mainSize <= 16 * 1024 * 1024,
           let old = try? Data(contentsOf: Self.projectFile),
           !Self.decodeExpansionRisk(old),
           (try? JSONDecoder().decode(JEProject.self, from: old)) != nil {
            // Only a decodable main may replace the good .bak: a
            // corrupt main (quarantine move failed) must not
            // clobber the recovery copy.
            // Held until the new main lands: overwriting .bak first
            // meant a kill between left bak == main == old and the
            // distinct recovery state was gone for nothing.
            pendingBak = old
            // Session backup: launch-start state, written once per
            // launch so an accidental wipe + one more edit can't
            // destroy every recovery copy (.bak is one save deep).
            if !Self.sessionBakWritten {
                let sessionBak = ProjectStore.documents
                    .appendingPathComponent("project.json.session-bak")
                if (try? old.write(to: sessionBak, options: .atomic)) != nil {
                    Self.sessionBakWritten = true
                }
            }
        }
        do {
            try data.write(to: Self.projectFile, options: .atomic)
            if let pendingBak { try? pendingBak.write(to: bak, options: .atomic) }
            // Oversize warning is sticky (… suffix); clear it once a
            // save lands again so it can't outlive the problem.
            DispatchQueue.main.async {
                if self.statusMessage.hasPrefix("Warning: project too large") {
                    self.statusMessage = "Project saving again"
                }
            }
        } catch {
            DispatchQueue.main.async {
                self.statusMessage = "Warning: project could not be saved (storage full?)"
            }
        }
    }

    // MARK: Undo / redo (coalesced snapshots: a slider drag is one step)
    /// Set by flushPendingUndo (discrete-op boundary): the mutation
    /// that immediately follows is its own undo step and must close
    /// at once, or the next edit within 0.8s merges into it.
    private var discreteUndoArmedAt = Date.distantPast
    /// >0 during a batch import: per-item flushes are suppressed
    /// so one import is one Undo (was N steps for N clips).
    private var importBatchDepth = 0
    func beginImportBatch() {
        flushPendingUndo()
        importBatchDepth += 1
    }
    func endImportBatch() {
        importBatchDepth = max(0, importBatchDepth - 1)
        if importBatchDepth == 0 { flushPendingUndo() }
    }
    private func recordUndo(from old: JEProject) {
        // Mid-coalesce the deep compare is unused: O(project)/tick.
        guard !applyingHistory,
              pendingUndoBase != nil || old != project else { return }
        if pendingUndoBase == nil {
            pendingUndoBase = old
            // A new edit invalidates redo NOW, not after the coalesce delay,
            // and Undo must be tappable immediately. Stash it: an
            // edit-then-revert inside the window restores redo.
            pendingRedoStash = redoStack
            redoStack.removeAll()
            canRedo = false
            canUndo = true
        }
        undoWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let base = self.pendingUndoBase else { return }
            self.pendingUndoBase = nil
            if base != self.project {
                self.undoStack.append(base)
                while self.undoStack.count > UndoLogic.cap(layers: self.project.layers.count) { self.undoStack.removeFirst() }
                self.redoStack.removeAll()
                self.canUndo = true
                self.canRedo = false
            } else {
                // Edited then reverted inside the coalesce window:
                // nothing changed, so redo survives.
                self.redoStack = self.pendingRedoStash
                self.canRedo = !self.redoStack.isEmpty
                self.canUndo = !self.undoStack.isEmpty
            }
            self.pendingRedoStash = []
        }
        undoWork = work
        // Mid-batch: endImportBatch flushes; a 0.8s timer would
        // close the step between clips of a slow import.
        guard importBatchDepth == 0 else { return }
        // Not consumed: multi-mutation discrete ops re-arm each tick.
        let discrete = Date().timeIntervalSince(discreteUndoArmedAt) < 0.05
        DispatchQueue.main.asyncAfter(deadline: .now() + (discrete ? 0 : 0.8),
                                      execute: work)
    }

    /// Discrete-step boundary for text fields (rename on submit).
    func flushUndoStep() { flushPendingUndo() }

    private func flushPendingUndo() {
        if importBatchDepth > 0 { return }
        discreteUndoArmedAt = Date()
        undoWork?.cancel()
        if let base = pendingUndoBase, base != project {
            undoStack.append(base)
            while undoStack.count > UndoLogic.cap(layers: project.layers.count) { undoStack.removeFirst() }
            redoStack.removeAll()
        } else if pendingUndoBase != nil {
            redoStack = pendingRedoStash  // reverted: redo survives
        }
        pendingUndoBase = nil
        pendingRedoStash = []
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
    }

    func undo() {
        // Mid-batch flush is suppressed; popping history now
        // corrupts undo/redo vs the partial import.
        guard importBatchDepth == 0 else {
            statusMessage = "Import in progress — wait for it to finish"
            return
        }
        flushPendingUndo()
        guard let previous = undoStack.popLast() else { return }
        importGeneration += 1
        cancelBake(silent: true); cancelAudioScans()
        redoStack.append(project)
        applyingHistory = true
        project = previous
        applyingHistory = false
        if selectedLayer == nil { selectedLayerID = project.layers.first?.id }
        playhead = min(playhead, project.duration)
        canUndo = !undoStack.isEmpty
        canRedo = true
        statusMessage = "Undo: \(HistoryNaming.describe(from: previous, to: redoStack.last ?? previous))"
    }

    func redo() {
        // Mid-batch flush is suppressed; popping history now
        // corrupts undo/redo vs the partial import.
        guard importBatchDepth == 0 else {
            statusMessage = "Import in progress — wait for it to finish"
            return
        }
        flushPendingUndo()  // a fresh edit kills redo, like every editor
        guard let next = redoStack.popLast() else { return }
        importGeneration += 1
        cancelBake(silent: true); cancelAudioScans()
        undoStack.append(project)
        let cap = UndoLogic.cap(layers: next.layers.count)
        if undoStack.count > cap { undoStack.removeFirst(undoStack.count - cap) }
        applyingHistory = true
        project = next
        applyingHistory = false
        if selectedLayer == nil { selectedLayerID = project.layers.first?.id }
        playhead = min(playhead, project.duration)
        canUndo = true
        canRedo = !redoStack.isEmpty
        statusMessage = "Redo: \(HistoryNaming.describe(from: undoStack.last ?? next, to: next))"
    }

    /// Flush any pending autosave immediately (app backgrounding).
    func saveNow() {
        savePendingSince = nil
        saveWork?.cancel()
        saveWork = nil
        _ = bumpSaveGeneration()
        let snapshot = project
        // Background task buys the sync write time to drain before
        // iOS suspends us; without it a large project could lose
        // its last edits despite the flush.
        let bg = BGTaskBox()
        bg.begin(name: "AE save") {}
        saveQueue.sync { writeProject(snapshot) }
        bg.end()
    }

    // MARK: Selection helpers
    var selectedLayer: JELayer? {
        guard let id = selectedLayerID else { return nil }
        return project.layers.first { $0.id == id }
    }
    func layerIndex(_ id: UUID) -> Int? { project.layers.firstIndex { $0.id == id } }

    func updateLayer(_ id: UUID, bypassLock: Bool = false,
                     _ mutate: (inout JELayer) -> Void) {
        guard let i = layerIndex(id) else { return }
        if project.layers[i].locked && !bypassLock {
            statusMessage = "Layer is locked — unlock it to edit"
            return
        }
        mutate(&project.layers[i])
        // End cap centrally: load-sanitize truncates end > 3600,
        // so no writer may leave it there in-session.
        if project.layers[i].start.isFinite,
           project.layers[i].duration.isFinite,
           project.layers[i].start + project.layers[i].duration > 3600 {
            project.layers[i].duration =
                max(0.05, 3600 - max(0, project.layers[i].start))
        }
    }

    func toggleEnabled(_ id: UUID) {
        flushPendingUndo()  // discrete op: own undo step
        updateLayer(id) { $0.enabled.toggle() }  // lock covers render switches
    }
    func toggleSolo(_ id: UUID) {
        flushPendingUndo()  // discrete op: own undo step
        let wasSolo = project.layers.first(where: { $0.id == id })?.solo
        updateLayer(id) { $0.solo.toggle() }  // lock covers render switches
        if let l = project.layers.first(where: { $0.id == id }),
           l.solo != wasSolo, l.solo, !l.enabled {
            statusMessage = "Solo on — layer is hidden, unhide it to see it soloed"
        }
    }
    func toggleGuideLayer(_ id: UUID) {
        flushPendingUndo()  // discrete op: own undo step
        updateLayer(id) { $0.guideLayer.toggle() }  // lock covers render switches
    }
    func toggleShy(_ id: UUID) {
        flushPendingUndo()  // discrete op: own undo step
        let wasShy = project.layers.first(where: { $0.id == id })?.shy
        updateLayer(id) { $0.shy.toggle() }  // lock covers render switches
        if let l = project.layers.first(where: { $0.id == id }),
           l.shy != wasShy, l.shy,
           UserDefaults.standard.bool(forKey: "hideShy"),
           selectedLayerID == id {
            statusMessage = "Shy on — selected layer stays visible until you select another"
        }
    }
    func toggleLocked(_ id: UUID) {
        flushPendingUndo()  // discrete op: own undo step
        updateLayer(id, bypassLock: true) { $0.locked.toggle() }
    }

    /// Delete one layer, repairing selection and dangling parents.
    func deleteLayer(_ id: UUID) {
        flushPendingUndo()  // discrete op: own undo step
        guard let layer = project.layers.first(where: { $0.id == id }) else { return }
        if layer.locked {
            statusMessage = "Layer is locked"
            return
        }
        if let idx = project.layers.firstIndex(where: { $0.id == id }),
           idx + 1 < project.layers.count,
           project.layers[idx + 1].matteMode != "none",
           project.layers[idx + 1].locked {
            statusMessage = "Layer below is locked — unlock it before deleting its matte source"
            return
        }
        if project.layers.contains(where: { $0.parentID == id && $0.locked }) {
            statusMessage = "A locked layer is parented to this — unlock it before deleting its parent"
            return
        }
        let orphaned = project.layers.filter { $0.parentID == id }.count
        // Deleting a matte source: clear the matte below instead of
        // silently matting against whatever moves above it.
        var matteCleared = false
        if let idx = project.layers.firstIndex(where: { $0.id == id }),
           idx + 1 < project.layers.count,
           project.layers[idx + 1].matteMode != "none" {
            project.layers[idx + 1].matteMode = "none"
            matteCleared = true
        }
        let deletedIndex = project.layers.firstIndex { $0.id == id } ?? 0
        project.layers.removeAll { $0.id == id }
        for i in project.layers.indices where project.layers[i].parentID == id {
            project.layers[i].parentID = nil
        }
        if selectedLayerID == id {
            // Neighbor, not front: deleting layer 20 silently
            // retargeted panels to layer 1.
            selectedLayerID = project.layers.isEmpty ? nil
                : project.layers[min(deletedIndex,
                                     project.layers.count - 1)].id
        }
        statusMessage = orphaned > 0
            ? "Deleted \(layer.name) — \(orphaned) child layer(s) unparented; Undo restores"
            : matteCleared
                ? "Deleted \(layer.name) — track matte below cleared; Undo restores"
                : "Deleted \(layer.name) — Undo restores"
    }

    /// Change composition size, scaling layer geometry with it.
    func resizeComposition(width: Int, height: Int) {
        flushPendingUndo()  // discrete op: own undo step
        let width = min(max(width, 16), 4096)
        let height = min(max(height, 16), 4096)
        guard width > 0, height > 0,
              width != project.width || height != project.height else { return }
        // Mutate a local copy: per-field project mutation fired
        // didSet (save+undo compare) thousands of times.
        var p = project
        let sx = Double(width) / Double(project.width)
        let sy = Double(height) / Double(project.height)
        for i in p.layers.indices {  // lock = no manual edit; resize scales all or parenting breaks
            p.layers[i].transform.positionX *= sx
            p.layers[i].transform.positionY *= sy
            p.layers[i].fontSize = min(max(p.layers[i].fontSize * sy, 8), 1000)
            p.layers[i].letterSpacing = min(max(p.layers[i].letterSpacing * sy, -100), 500)
            p.layers[i].textStrokeWidth = min(max(p.layers[i].textStrokeWidth * sy, 0), 100)
            p.layers[i].shapeStrokeWidth = min(max(p.layers[i].shapeStrokeWidth * sqrt(sx * sy), 0), 200)
            if p.layers[i].mask != nil {
                if let f = p.layers[i].mask?.feather {
                    p.layers[i].mask?.feather = min(max(f * sqrt(sx * sy), 0), 500)
                }
                if let e = p.layers[i].mask?.expansion {
                    p.layers[i].mask?.expansion = min(max(e * sqrt(sx * sy), -500), 500)
                }
            }
            for m in p.layers[i].extraMasks.indices {
                p.layers[i].extraMasks[m].feather =
                    min(max(p.layers[i].extraMasks[m].feather * sqrt(sx * sy), 0), 500)
                p.layers[i].extraMasks[m].expansion =
                    min(max(p.layers[i].extraMasks[m].expansion * sqrt(sx * sy), -500), 500)
            }
            for key in ["positionX", "positionY"] {
                let factor = key == "positionX" ? sx : sy
                p.layers[i].keyframes[key] =
                    p.layers[i].keyframes[key]?.map { kf in
                        var k = kf; k.value *= factor; return k
                    }
            }
        }
        p.width = width
        p.height = height
        project = p
        statusMessage = "Composition \(width)×\(height) — layers scaled to fit"
    }
    func updateSelected(_ mutate: (inout JELayer) -> Void) {
        guard let id = selectedLayerID else { return }
        updateLayer(id, mutate)
    }

    /// Picker/toggle edit: flush any coalesced slider edit first so this
    /// discrete change is its own undo step, not merged into the drag.
    func updateSelectedDiscrete(_ mutate: (inout JELayer) -> Void) {
        flushPendingUndo()
        updateSelected(mutate)
    }

    /// Speed (Time Stretch) change: same source range, keyframe times
    /// rescaled with duration, no source-range drift at the floor.
    func setSpeedSelected(_ newSpeed: Double, discrete: Bool = false) {
        if discrete { flushPendingUndo() }  // slider ticks coalesce
        updateSelected { l in
            let oldDuration = l.duration
            let r = rescaledSpeed(duration: l.duration, speed: l.speed,
                                  newSpeed: newSpeed)
            l.duration = r.duration
            l.speed = r.speed
            // Cap at comp end BEFORE rescaling keyframes: updateLayer
            // would truncate duration after, leaving keyframes scaled
            // by the untruncated factor past the clip end.
            let maxDur = max(0.05, 3600 - l.start)
            if l.duration > maxDur {
                l.duration = maxDur
                l.speed = min(4, max(0.1, r.duration * r.speed / maxDur))  // same source range
            }
            let factor = l.duration / max(oldDuration, 0.01)
            if abs(factor - 1) > 0.0001 {
                for key in l.keyframes.keys {
                    l.keyframes[key] = l.keyframes[key]?.map { kf in
                        var k = kf; k.time *= factor; return k
                    }
                }
                l.timeRemapKeyframes = l.timeRemapKeyframes.map { kf in
                    var k = kf; k.time *= factor; return k
                }
            }
        }
    }

    // MARK: Import
    /// Copy an external file into Media, return stored file name.
    func copyIntoMedia(_ source: URL) throws -> String {
        let rawExt = source.pathExtension.lowercased()
            .filter { $0.isLetter || $0.isNumber }
        let ext = rawExt.isEmpty ? "mov" : String(rawExt.prefix(10))
        let name = UUID().uuidString + "." + ext
        let dest = Self.mediaDir.appendingPathComponent(name)
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        // Refuse absurd imports before they fill the phone.
        guard let size = (try? FileManager.default.attributesOfItem(
            atPath: source.path))?[.size] as? Int else {
            throw NSError(domain: "AEImport", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Could not read that file"])
        }
        guard size <= 4 * 1024 * 1024 * 1024 else {
            throw NSError(domain: "AEImport", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "File over 4 GB"])
        }
        // A directory passes the size check (entry size) and would
        // copy recursively; a nearly-full phone fills mid-copy and
        // breaks autosave before partial cleanup runs.
        let isRegular = (try? source.resourceValues(
            forKeys: [.isRegularFileKey]))?.isRegularFile == true
        guard isRegular else {
            throw NSError(domain: "AEImport", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "That is not a regular file"])
        }
        if let free = try? Self.mediaDir.resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage,
           free < Int64(size) + 50_000_000 {
            throw NSError(domain: "AEImport", code: 4, userInfo: [
                NSLocalizedDescriptionKey: "Not enough free storage for that file"])
        }
        // Copy to temp then rename: kill mid-copy left a multi-GB
        // partial under a final UUID name for 14 days.
        let tmp = Self.mediaDir.appendingPathComponent(
            ".import-tmp-" + UUID().uuidString)
        do {
            try FileManager.default.copyItem(at: source, to: tmp)
            try FileManager.default.moveItem(at: tmp, to: dest)
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            try? FileManager.default.removeItem(at: dest)
            throw error
        }
        // Stamp import time: pruning's 14-day gate must measure from
        // import, not the source file's original modification date.
        try? FileManager.default.setAttributes(
            [.modificationDate: Date()], ofItemAtPath: dest.path)
        return name
    }

    /// Track-matte source is the layer above: inserting on top would
    /// silently become the current top layer's matte source.
    func topMatteBlocksInsert() -> Bool {
        guard let top = project.layers.first else { return false }
        return top.matteMode != "none" && top.locked
    }
    /// Clear a matted top layer's matte before insert; returns a
    /// status suffix ("" when nothing was cleared). Undo restores.
    func clearTopMatteForInsert() -> String {
        guard let top = project.layers.first, top.matteMode != "none",
              !top.locked else { return "" }
        project.layers[0].matteMode = "none"
        return " — top layer's track matte cleared (Undo restores)"
    }

    @discardableResult
    func addVideoLayer(fileName: String, displayName: String,
                       expectedGeneration: Int? = nil) async -> Bool {
        // Caller batch generation: probing awaits before this call
        // must not let the clip land in a newer project.
        let generation = expectedGeneration ?? importGeneration
        let url = mediaURL(fileName)
        let asset = AVURLAsset(url: url)
        let assetDur = (try? await asset.load(.duration).seconds) ?? 0
        let videoTracks = (try? await asset.loadTracks(withMediaType: .video)) ?? []
        let hasVideo = videoTracks.isEmpty == false
        // Video-track end, not asset duration: audio can run longer
        // (screen recordings) and would import a black/frozen tail.
        var dur = assetDur
        if let track = videoTracks.first,
           let range = try? await track.load(.timeRange) {
            let trackEnd = range.start.seconds + range.duration.seconds
            if trackEnd.isFinite, trackEnd > 0 { dur = min(assetDur, trackEnd) }
        }
        let hasAudio = ((try? await asset.loadTracks(withMediaType: .audio)) ?? []).isEmpty == false
        // Unsupported codec (AV1/VP9 on this phone) or DRM imported
        // "successfully" then previewed/exported black.
        let playable = (try? await asset.load(.isPlayable)) ?? false
        let protectedContent = (try? await asset.load(.hasProtectedContent)) ?? false
        // Embedded subtitles/captions are not carried into the
        // edit; say so instead of dropping them silently.
        var hasSubtitles = false
        for type in [AVMediaType.subtitle, .text, .closedCaption] {
            if !((try? await asset.loadTracks(withMediaType: type)) ?? []).isEmpty {
                hasSubtitles = true
            }
        }
        // Dimension/fps cap: 8K/240fps imports autosaved then
        // jetsammed preview on every launch before user could delete.
        var tooBigNote: String? = nil
        var sourceFPS: Float = 0
        if let track = videoTracks.first {
            let size = (try? await track.load(.naturalSize)) ?? .zero
            let fps = (try? await track.load(.nominalFrameRate)) ?? 0
            sourceFPS = fps
            let px = abs(size.width) * abs(size.height)
            if px > 3840 * 2160 * 1.1 || Double(px) * Double(fps) > 3840 * 2160 * 120 {
                tooBigNote = "\(Int(abs(size.width)))x\(Int(abs(size.height))) at \(Int(fps))fps is too large for this phone — export it at 4K/60 or lower first"
            }
        }
        return await MainActor.run {
            guard generation == importGeneration else {
                try? FileManager.default.removeItem(at: url)
                statusMessage = "Import discarded — project changed"
                return false
            }
            guard dur.isFinite, dur > 0.01, hasVideo else {
                try? FileManager.default.removeItem(at: url)
                statusMessage = "Couldn't read \(displayName) as video — not added"
                return false
            }
            guard playable, !protectedContent else {
                try? FileManager.default.removeItem(at: url)
                statusMessage = protectedContent
                    ? "\(displayName) is DRM-protected — it can't be used in an edit"
                    : "\(displayName) uses a codec this phone can't play — convert it to H.264/HEVC first"
                return false
            }
            if let tooBigNote {
                try? FileManager.default.removeItem(at: url)
                statusMessage = tooBigNote
                return false
            }
            var layer = JELayer(name: displayName, kind: .video)
            layer.mediaFileName = fileName
            layer.hasAudio = hasAudio
            layer.sourceDuration = min(dur, 86400)
            // Append after the last video clip on the timeline (fan-edit flow),
            // or at the playhead if the timeline is empty.
            let lastEnd = project.layers.filter { $0.kind == .video && $0.enabled && !$0.guideLayer }.map { $0.end }.max()
            if let lastEnd, lastEnd >= 3599.95 {
                try? FileManager.default.removeItem(at: url)
                statusMessage = "Timeline already fills the first hour — clip not added"
                return false
            }
            layer.start = min(lastEnd ?? playhead, 3599.95)
            // End must stay <=3600 or load-sanitize truncates the
            // clip to ~0 on relaunch (append past the cap). No 0.2s
            // floor past source end: bake would refuse the clip.
            layer.duration = min(max(dur, 0.05), max(0.05, 3600 - layer.start))
            layer.transform.positionX = Double(project.width) / 2
            layer.transform.positionY = Double(project.height) / 2
            // Song present: clip audio under it is double audio.
            if project.audio != nil, hasAudio { layer.muted = true }
            guard project.layers.count < 500 else {
                try? FileManager.default.removeItem(at: url)
                statusMessage = "Layer limit reached (500) — clip not added"
                return false
            }
            guard !topMatteBlocksInsert() else {
                try? FileManager.default.removeItem(at: url)
                statusMessage = "Top layer is locked with a track matte — unlock it or clear its matte first"
                return false
            }
            flushPendingUndo()  // async result: own undo step
            let matteNote = clearTopMatteForInsert()
            project.layers.insert(layer, at: 0)
            selectedLayerID = layer.id
            playhead = layer.start  // imported clip in view, not off-screen
            statusMessage = (layer.start + dur > 3600 ? "Added \(displayName) at \(String(format: "%.1f", layer.start))s (first hour; trim to use more)" : "Added \(displayName) at \(String(format: "%.1f", layer.start))s")
                + (layer.muted ? " — clip audio muted, song is playing" : "")
                + (hasSubtitles ? " — embedded subtitles aren't carried into the edit" : "")
                + (sourceFPS >= 50 && project.fps < 60
                   ? " — \(Int(sourceFPS))fps clip in a \(project.fps)fps comp; Project → Frame rate → 60 keeps every frame"
                   : "")
                + matteNote
            return true
        }
    }

    func deleteAudio() {
        guard project.audio != nil else {
            statusMessage = "No song to delete"; return
        }
        flushUndoStep()
        cancelAudioScans()
        audioImportToken += 1  // in-flight import must not resurrect
        project.audio = nil
        let muted = project.layers.filter {
            $0.kind == .video && $0.hasAudio == true && $0.muted }.count
        statusMessage = "Song removed — Undo restores"
            + (muted > 0 ? "; \(muted) clip(s) remain muted — unmute in Transform" : "")
            + (project.beats.isEmpty ? "" : "; beat markers kept")
    }

    @discardableResult
    func setAudio(fileName: String, displayName: String,
                  expectedGeneration: Int? = nil) async -> Bool {
        audioImportToken += 1
        let token = audioImportToken
        let generation = expectedGeneration ?? importGeneration
        let url = mediaURL(fileName)
        let asset = AVURLAsset(url: url)
        let dur = (try? await asset.load(.duration).seconds) ?? 0
        let hasAudio = ((try? await asset.loadTracks(withMediaType: .audio)) ?? []).isEmpty == false
        let hasVideoTrack = ((try? await asset.loadTracks(withMediaType: .video)) ?? []).isEmpty == false
        let playable = (try? await asset.load(.isPlayable)) ?? false
        let protectedContent = (try? await asset.load(.hasProtectedContent)) ?? false
        return await MainActor.run {
            guard token == audioImportToken, generation == importGeneration else {
                try? FileManager.default.removeItem(at: url)
                statusMessage = "Song import discarded — project/song changed"
                return false
            }
            guard dur.isFinite, dur > 0.01, hasAudio else {
                try? FileManager.default.removeItem(at: url)
                statusMessage = "Couldn't read \(displayName) as audio — song unchanged"
                return false
            }
            // A video file with an audio extension became the song
            // and its picture was silently discarded.
            guard !hasVideoTrack else {
                try? FileManager.default.removeItem(at: url)
                statusMessage = "\(displayName) is actually a video file — import it as a clip, or extract its audio first"
                return false
            }
            guard playable, !protectedContent else {
                try? FileManager.default.removeItem(at: url)
                statusMessage = protectedContent
                    ? "\(displayName) is DRM-protected — it can't be used as the song"
                    : "\(displayName) uses a codec this phone can't play — convert it to AAC/MP3 first"
                return false
            }
            cancelAudioScans()  // old song's scans are moot now
            flushPendingUndo()  // async result: own undo step
            var song = JEAudio(fileName: fileName, name: displayName, sourceDuration: min(dur, 86400))
            // Replacing the song file keeps alignment work (start/
            // trim/fades/volume), clamped to the new file.
            if let old = project.audio {
                song.start = old.start
                song.trimStart = min(old.trimStart, max(0, song.sourceDuration - 0.5))
                song.trimEnd = min(old.trimEnd, max(0, song.sourceDuration - song.trimStart - 0.5))
                song.fadeIn = old.fadeIn
                song.fadeOut = old.fadeOut
                song.volume = old.volume
            }
            let firstSong = project.audio == nil
            project.audio = song
            // Clips-first flow: mute existing clip audio under song.
            var mutedCount = 0
            if firstSong {
                for i in project.layers.indices
                where project.layers[i].kind == .video
                    && project.layers[i].hasAudio == true
                    && !project.layers[i].muted
                    && !project.layers[i].locked {
                    project.layers[i].muted = true
                    mutedCount += 1
                }
            }
            statusMessage = "Song set: \(displayName) — Auto-Detect Beats is in the Project tab; Undo restores previous"
                + (mutedCount > 0 ? "; muted \(mutedCount) clip(s) under the song" : "")
                + (self.project.beats.isEmpty ? "" : "; existing beat markers kept — re-detect if they no longer line up")
                + (dur > 3600 ? "; only the first hour can export — trim the song file to use a later section" : "")
            return true
        }
    }

    @discardableResult
    func addImageLayer(fileName: String, displayName: String) -> Bool {
        flushPendingUndo()  // discrete op: own undo step
        // Bounded decode, not lazy CIImage: header-valid truncated
        // images imported and rendered transparent.
        guard CompositionBuilder.loadStillImage(
            url: mediaURL(fileName), maxDimension: 256) != nil else {
            try? FileManager.default.removeItem(at: mediaURL(fileName))
            statusMessage = "Couldn't read \(displayName) as an image — not added"
            return false
        }
        let oldDuration = project.duration
        var layer = JELayer(name: displayName, kind: .image)
        layer.mediaFileName = fileName
        layer.start = min(playhead, max(0, project.duration - 0.5))
        let hasClips = project.layers.contains {
            $0.kind == .video || $0.kind == .image }
        layer.duration = hasClips
            ? min(3, max(0.5, project.duration - layer.start))
            : min(3, max(0.5, 3600 - layer.start))
        layer.transform.positionX = Double(project.width) / 2
        layer.transform.positionY = Double(project.height) / 2
        guard project.layers.count < 500 else {
            try? FileManager.default.removeItem(at: mediaURL(fileName))
            statusMessage = "Layer limit reached (500) — layer not added"
            return false
        }
        guard !topMatteBlocksInsert() else {
            try? FileManager.default.removeItem(at: mediaURL(fileName))
            statusMessage = "Top layer is locked with a track matte — unlock it or clear its matte first"
            return false
        }
        let matteNote = clearTopMatteForInsert()
        project.layers.insert(layer, at: 0)
        selectedLayerID = layer.id
        statusMessage = "Added \(displayName)"
            + compExtensionNote(oldDuration: oldDuration, layer: layer) + matteNote
        return true
    }

    /// Note when a new layer silently stretches an auto-duration comp.
    private func compExtensionNote(oldDuration: Double, layer: JELayer) -> String {
        guard project.fixedDuration == nil, layer.end > oldDuration + 0.001
        else { return "" }
        return " — comp extended to \(String(format: "%.1f", layer.end))s"
    }

    // MARK: Layer creation
    func addTextLayer() {
        flushPendingUndo()  // discrete op: own undo step
        let oldDuration = project.duration
        var layer = JELayer(name: "Text", kind: .text)
        layer.start = min(playhead, max(0, project.duration - 0.5))
        // Clamp to comp end when clips exist: fixed 2s at the final
        // beat extended export with black/song tail (cycle 1220).
        let hasClips = project.layers.contains {
            $0.kind == .video || $0.kind == .image }
        layer.duration = hasClips
            ? min(2, max(0.5, project.duration - layer.start))
            : min(2, max(0.5, 3600 - layer.start))
        layer.transform.positionX = Double(project.width) / 2
        layer.transform.positionY = Double(project.height) / 2
        guard project.layers.count < 500 else {
            statusMessage = "Layer limit reached (500) — layer not added"
            return
        }
        guard !topMatteBlocksInsert() else {
            statusMessage = "Top layer is locked with a track matte — unlock it or clear its matte first"
            return
        }
        let matteNote = clearTopMatteForInsert()
        project.layers.insert(layer, at: 0)
        selectedLayerID = layer.id
        panelRequest = "Transform"
        statusMessage = "Text layer added (\(String(format: "%.1f", layer.duration))s — drag its edges in Timeline to extend) — type your text below" + compExtensionNote(oldDuration: oldDuration, layer: layer) + matteNote
    }

    func addAdjustmentLayer() {
        flushPendingUndo()  // discrete op: own undo step
        var layer = JELayer(name: "Adjustment Layer", kind: .adjustment)
        layer.transform.positionX = Double(project.width) / 2
        layer.transform.positionY = Double(project.height) / 2
        // Grade-the-whole-edit intent: cover the full comp when
        // clips exist, not just from the playhead.
        let hasClips = project.layers.contains {
            $0.kind == .video || $0.kind == .image }
        layer.start = hasClips ? 0
            : min(playhead, max(0, project.duration - 0.5))
        layer.duration = min(3600, max(0.5, project.duration - layer.start))
        guard project.layers.count < 500 else {
            statusMessage = "Layer limit reached (500) — layer not added"
            return
        }
        guard !topMatteBlocksInsert() else {
            statusMessage = "Top layer is locked with a track matte — unlock it or clear its matte first"
            return
        }
        let matteNote = clearTopMatteForInsert()
        project.layers.insert(layer, at: 0)
        selectedLayerID = layer.id
        panelRequest = "Effect Controls"
        statusMessage = (project.layers.count <= 1
            ? "Adjustment layer added — import a clip below it for it to affect"
            : "Adjustment layer added — add effects below") + matteNote
    }

    func addSolidLayer() {
        flushPendingUndo()  // discrete op: own undo step
        let oldDuration = project.duration
        var layer = JELayer(name: "Solid", kind: .solid)
        layer.start = min(playhead, max(0, project.duration - 0.5))
        let hasClips = project.layers.contains {
            $0.kind == .video || $0.kind == .image }
        layer.duration = hasClips
            ? min(2, max(0.5, project.duration - layer.start))
            : min(2, max(0.5, 3600 - layer.start))
        layer.transform.positionX = Double(project.width) / 2
        layer.transform.positionY = Double(project.height) / 2
        guard project.layers.count < 500 else {
            statusMessage = "Layer limit reached (500) — layer not added"
            return
        }
        guard !topMatteBlocksInsert() else {
            statusMessage = "Top layer is locked with a track matte — unlock it or clear its matte first"
            return
        }
        let matteNote = clearTopMatteForInsert()
        project.layers.insert(layer, at: 0)
        selectedLayerID = layer.id
        panelRequest = "Transform"
        statusMessage = "Solid added — set its color below" + compExtensionNote(oldDuration: oldDuration, layer: layer) + matteNote
    }

    func addNullLayer() {
        flushPendingUndo()  // discrete op: own undo step
        var layer = JELayer(name: "Null Object", kind: .null)
        layer.start = min(playhead, max(0, project.duration - 0.5))
        layer.duration = min(3600, max(0.5, project.duration - layer.start))
        layer.transform.positionX = Double(project.width) / 2
        layer.transform.positionY = Double(project.height) / 2
        guard project.layers.count < 500 else {
            statusMessage = "Layer limit reached (500) — layer not added"
            return
        }
        // Null can never be a matte source: inserting one must not
        // clear/block the top layer's track matte.
        project.layers.insert(layer, at: 0)
        selectedLayerID = layer.id
        panelRequest = "Transform"
        statusMessage = "Null Object added — select a clip, set its Parent to this Null"
    }

    // MARK: Layer operations
    func deleteSelected() {
        guard let id = selectedLayerID else {
            statusMessage = "Select a layer first"; return
        }
        deleteLayer(id)
    }

    func duplicateSelected() {
        flushPendingUndo()  // discrete op: own undo step
        guard let layer = selectedLayer,
              let i = layerIndex(layer.id) else { return }
        guard !layer.locked else { statusMessage = "Layer is locked"; return }
        var copy = layer
        copy.id = UUID()
        copy.name = String(layer.name.prefix(195)) + " copy"  // suffix survives the 200 cap
        copy.start = layer.start
        for key in copy.keyframes.keys {
            copy.keyframes[key] = copy.keyframes[key]?.map { kf in
                var k = kf; k.id = UUID(); return k
            }
        }
        var fxIDMap: [UUID: UUID] = [:]
        copy.effects = copy.effects.map { e in
            var c = e; c.id = UUID(); fxIDMap[e.id] = c.id; return c
        }
        // Remap effect-keyframe keys to the copied effects' new IDs.
        var remapped: [String: [JEKeyframe]] = [:]
        for (key, kfs) in copy.keyframes {
            var newKey = key
            for (oldID, newID) in fxIDMap where key.contains(oldID.uuidString) {
                newKey = key.replacingOccurrences(of: oldID.uuidString,
                                                  with: newID.uuidString)
            }
            remapped[newKey] = kfs
        }
        copy.keyframes = remapped
        copy.timeRemapKeyframes = copy.timeRemapKeyframes.map { kf in
            var k = kf; k.id = UUID(); return k
        }
        copy.matteMode = "none"  // inserted above original: don't rewire mattes
        copy.mask?.id = UUID()
        for m in copy.extraMasks.indices { copy.extraMasks[m].id = UUID() }
        guard project.layers.count < 500 else {
            statusMessage = "Layer limit reached (500) — layer not added"
            return
        }
        let wasMatteSource = i + 1 < project.layers.count
            && project.layers[i + 1].matteMode != "none"
        project.layers.insert(copy, at: i)
        // Original now sits below the copy: its matte source would
        // become the copy itself. Clear it (Undo restores).
        let clearedMatte = project.layers[i + 1].matteMode != "none"
        project.layers[i + 1].matteMode = "none"
        selectedLayerID = copy.id
        statusMessage = clearedMatte
            ? "Duplicated \(layer.name) — its track matte was cleared (source changed); Undo restores"
            : wasMatteSource
            ? "Duplicated \(layer.name) — copy shows on top (original was a matte source); Undo removes it"
            : "Duplicated \(layer.name) — copy sits on top; Undo removes it"
    }

    /// Split selected layer at the playhead, keyframes divided correctly.
    func splitSelectedAtPlayhead() {
        let t = playhead
        var layer = selectedLayer
        // Beat-jump moves only the playhead: fall back to the
        // topmost clip under it instead of refusing on stale selection.
        if layer == nil || !(t > layer!.start + 0.05 && t < layer!.end - 0.05) {
            let anySolo = project.layers.contains {
                $0.solo && $0.enabled && !$0.guideLayer }
            if let under = project.layers.first(where: {
                $0.kind == .video && $0.enabled && !$0.locked
                    && !$0.guideLayer && (!anySolo || $0.solo)
                    && t > $0.start + 0.05 && t < $0.end - 0.05 }) {
                layer = under
                selectedLayerID = under.id
            }
        }
        guard let layer else {
            statusMessage = "Move the playhead inside a clip to split"
            return
        }
        _ = performSplit(layerID: layer.id, at: t)
    }

    /// One split of the layer with `layerID` at time `t`.
    /// Returns the status text on success, nil when refused
    /// (statusMessage says why). Callers flush undo once first:
    /// Split at Beats runs this repeatedly as ONE undo step.
    @discardableResult
    private func performSplit(layerID: UUID, at t: Double,
                              flushUndo: Bool = true) -> String? {
        guard let layer = project.layers.first(where: { $0.id == layerID }),
              let i = layerIndex(layer.id) else {
            statusMessage = "Move the playhead inside a clip to split"
            return nil
        }
        guard !layer.locked else { statusMessage = "Layer is locked"; return nil }
        guard t > layer.start + 0.05, t < layer.end - 0.05 else {
            statusMessage = "Move the playhead inside the clip to split"
            return nil
        }
        guard project.layers.count < 500 else {
            statusMessage = "Layer limit reached (500) — can't split"
            return nil
        }
        requestPause()  // cut where parked, not where playback reached
        if flushUndo { flushPendingUndo() }  // discrete op: own undo step
        let local = t - layer.start
        var first = layer
        var second = layer
        second.id = UUID()
        first.duration = local
        second.start = t
        second.duration = layer.duration - local
        second.trimStart = layer.trimStart + local * layer.speed

        let divided = layer.splitKeyframes(atLocal: local)
        first.keyframes = divided.first
        second.keyframes = divided.second
        var splitFxMap: [UUID: UUID] = [:]
        second.effects = second.effects.map { e in
            var c = e; c.id = UUID(); splitFxMap[e.id] = c.id; return c
        }
        var secondRemapped: [String: [JEKeyframe]] = [:]
        for (key, kfs) in second.keyframes {
            var newKey = key
            for (oldID, newID) in splitFxMap where key.contains(oldID.uuidString) {
                newKey = key.replacingOccurrences(of: oldID.uuidString,
                                                  with: newID.uuidString)
            }
            secondRemapped[newKey] = kfs
        }
        second.keyframes = secondRemapped
        second.matteMode = "none"  // inserted above first half: don't rewire mattes
        second.mask?.id = UUID()
        for m in second.extraMasks.indices { second.extraMasks[m].id = UUID() }
        // Divide time-remap keyframes too: first keeps its span, second
        // rebases local times (values stay absolute source seconds).
        if layer.timeRemapKeyframes.isEmpty {
            first.timeRemapKeyframes = []
            second.timeRemapKeyframes = []
        } else {
            let pinned = TimeRemapMapping.sourceTime(
                keyframes: layer.timeRemapKeyframes, local: local,
                fallback: layer.trimStart + local * layer.speed)
            first.timeRemapKeyframes = layer.timeRemapKeyframes
                .filter { $0.time < local }
                + [JEKeyframe(time: local, value: pinned, easing: .linear)]
            let sortedRemap = layer.timeRemapKeyframes.sorted { $0.time < $1.time }
            let pinnedEasing = sortedRemap.last(where: { $0.time <= local })?.easing
                ?? .linear
            second.timeRemapKeyframes =
                [JEKeyframe(time: 0, value: pinned, easing: pinnedEasing)]
                + layer.timeRemapKeyframes
                    .filter { $0.time > local }
                    .map { kf in var k = kf; k.id = UUID()
                           k.time -= local; return k }
        }
        first.audioFadeOut = 0
        second.audioFadeIn = 0
        // First half now sits below second: its matte source would
        // become its own second half (inactive -> hidden). Clear.
        let firstMatteCleared = first.matteMode != "none"
        first.matteMode = "none"
        project.layers[i] = first
        project.layers.insert(second, at: i)
        let lockedChildren = project.layers.contains {
            $0.parentID == layer.id && $0.locked && $0.start >= t
        }
        // Children starting after the split follow the second half.
        for j in project.layers.indices
        where project.layers[j].parentID == layer.id
            && !project.layers[j].locked
            && project.layers[j].start >= t {
            project.layers[j].parentID = second.id
        }
        selectedLayerID = second.id
        // Splitting a matte source leaves the layer below matted only
        // against the first half (hidden in second half): clear + tell.
        if let below = project.layers.firstIndex(where: { $0.id == first.id }),
           project.layers.indices.contains(below + 1),
           project.layers[below + 1].matteMode != "none",
           !project.layers[below + 1].locked {
            let mattedName = project.layers[below + 1].name
            project.layers[below + 1].matteMode = "none"
            statusMessage = "Split at \(String(format: "%.2f", t))s — \(mattedName)'s track matte was cleared (its source split); Undo restores"
        } else if let below = project.layers.firstIndex(where: { $0.id == first.id }),
                  project.layers.indices.contains(below + 1),
                  project.layers[below + 1].matteMode != "none",
                  project.layers[below + 1].locked {
            statusMessage = "Split at \(String(format: "%.2f", t))s — locked layer below keeps its matte against the first half only; Undo restores"
        } else if firstMatteCleared {
            statusMessage = "Split at \(String(format: "%.2f", t))s — track matte cleared (its source split); Undo restores"
        } else {
            statusMessage = "Split at \(String(format: "%.2f", t))s"
        }
        if lockedChildren {
            statusMessage += " — locked child layer(s) still follow the first half"
        }
        // Child spanning the cut stays with the first half and
        // freezes at its end while the second half animates on.
        if project.layers.contains(where: {
            $0.parentID == layer.id && !$0.locked
                && $0.start < t && $0.end > t }) {
            statusMessage += " — a child layer spanning the cut still follows the first half"
        }
        return statusMessage
    }

    /// Split the selected layer at every beat marker inside it
    /// (one undo step). Right-to-left so each cut's first half
    /// keeps the original ID and the next cut still targets it.
    func splitSelectedAtBeats() {
        guard let layer = selectedLayer else {
            statusMessage = "Select a layer first"; return
        }
        guard !layer.locked else { statusMessage = "Layer is locked"; return }
        guard !project.beats.isEmpty else {
            statusMessage = "No beat markers — add beats in the Project tab first"
            return
        }
        let cuts = TimelineEditMath.beatSplitTimes(
            start: layer.start, end: layer.end, beats: project.beats)
        guard !cuts.isEmpty else {
            statusMessage = "No beat markers inside \(layer.name) to split at"
            return
        }
        guard project.layers.count + cuts.count <= 500 else {
            statusMessage = "Layer limit reached (500) — splitting at \(cuts.count) beats needs \(cuts.count) more layers"
            return
        }
        flushPendingUndo()  // whole beat-split is one undo step
        var notes: [String] = []
        var done = 0
        for t in cuts.reversed() {
            guard let note = performSplit(layerID: layer.id, at: t,
                                          flushUndo: false) else { break }
            done += 1
            if note.contains("matte") { notes.append("a track matte was cleared") }
            if note.contains("locked child") {
                notes.append("locked child layer(s) still follow the first piece")
            }
            if note.contains("spanning the cut") {
                notes.append("a child layer spanning a cut still follows the first piece")
            }
        }
        selectedLayerID = layer.id  // first piece keeps the original ID
        statusMessage = done == cuts.count
            ? "Split \(layer.name) at \(done) beat\(done == 1 ? "" : "s") into \(done + 1) pieces — Undo restores"
            : "Split \(layer.name) at \(done) of \(cuts.count) beats — Undo restores"
        for note in Set(notes).sorted() { statusMessage += " — \(note)" }
    }

    /// Ripple delete: remove the selected layer and shift every
    /// layer starting at/after its end left by its duration, so
    /// a clip sequence closes up with no gap. Song and beat
    /// markers stay where they are (they belong to the music).
    func rippleDeleteSelected() {
        guard let layer = selectedLayer, let idx = layerIndex(layer.id) else {
            statusMessage = "Select a layer first"; return
        }
        guard !layer.locked else { statusMessage = "Layer is locked"; return }
        if idx + 1 < project.layers.count,
           project.layers[idx + 1].matteMode != "none",
           project.layers[idx + 1].locked {
            statusMessage = "Layer below is locked — unlock it before deleting its matte source"
            return
        }
        if project.layers.contains(where: { $0.parentID == layer.id && $0.locked }) {
            statusMessage = "A locked layer is parented to this — unlock it before deleting its parent"
            return
        }
        for l in project.layers
        where l.id != layer.id && l.locked && l.start >= layer.end {
            statusMessage = "\(l.name) is locked and would have to shift — unlock it to ripple delete"
            return
        }
        // A matte pair must shift together or not at all.
        for i in project.layers.indices
        where i != idx && i > 0 && project.layers[i].matteMode != "none" {
            let source = project.layers[i - 1]
            if source.id == layer.id { continue }  // matte cleared below
            let mattedShifts = project.layers[i].start >= layer.end
            let sourceShifts = source.start >= layer.end
            if mattedShifts != sourceShifts {
                statusMessage = "\(project.layers[i].name)'s track matte would drift out of sync — ripple delete refused"
                return
            }
        }
        let orphaned = project.layers.filter { $0.parentID == layer.id }.count
        let shifted = project.layers.filter {
            $0.id != layer.id && $0.start >= layer.end }.count
        let newPlayhead = TimelineEditMath.ripplePlayhead(
            playhead, deletedStart: layer.start, deletedEnd: layer.end)
        flushPendingUndo()  // discrete op: own undo step
        var p = project
        var matteCleared = false
        if idx + 1 < p.layers.count, p.layers[idx + 1].matteMode != "none" {
            p.layers[idx + 1].matteMode = "none"
            matteCleared = true
        }
        p.layers.removeAll { $0.id == layer.id }
        for i in p.layers.indices {
            if p.layers[i].parentID == layer.id { p.layers[i].parentID = nil }
            p.layers[i].start = TimelineEditMath.rippleStart(
                p.layers[i].start, deletedStart: layer.start,
                deletedEnd: layer.end)
        }
        project = p
        selectedLayerID = project.layers.isEmpty ? nil
            : project.layers[min(idx, project.layers.count - 1)].id
        playhead = newPlayhead
        statusMessage = "Ripple deleted \(layer.name) — \(shifted) layer\(shifted == 1 ? "" : "s") shifted left \(String(format: "%.2f", layer.duration))s; Undo restores"
            + (orphaned > 0 ? " — \(orphaned) child layer(s) unparented" : "")
            + (matteCleared ? " — track matte below cleared" : "")
            + (project.audio != nil || !project.beats.isEmpty
               ? " — song/beat markers unchanged" : "")
    }

    func trimSelectedHeadToPlayhead() { trimSelectedToPlayhead(head: true) }
    func trimSelectedTailToPlayhead() { trimSelectedToPlayhead(head: false) }

    /// AE Alt+[ / Alt+]: trim the selected layer's head or tail
    /// to the playhead. Head trims keep content glued (source
    /// in-point and keyframes shift with the cut, like the edge
    /// drag); extending past the current edge stays an edge drag.
    private func trimSelectedToPlayhead(head: Bool) {
        guard let layer = selectedLayer, let i = layerIndex(layer.id) else {
            statusMessage = "Select a layer first"; return
        }
        guard !layer.locked else { statusMessage = "Layer is locked"; return }
        if i + 1 < project.layers.count,
           project.layers[i + 1].matteMode != "none",
           project.layers[i + 1].locked {
            statusMessage = "Layer below is locked and matted to this — unlock it before trimming its matte source"
            return
        }
        let t = playhead
        var p = project
        var l = p.layers[i]
        if head {
            guard let delta = TimelineEditMath.trimHeadDelta(
                start: layer.start, end: layer.end, playhead: t) else {
                statusMessage = t <= layer.start
                    ? "Playhead is before the clip — drag its left edge to extend it"
                    : "Move the playhead inside the clip to trim its head"
                return
            }
            l.start += delta
            l.duration -= delta
            if l.kind == .video { l.trimStart += delta * l.speed }
            for key in Array(l.keyframes.keys) {
                l.keyframes[key] = l.keyframes[key]?.map { kf in
                    var k = kf; k.time -= delta; return k
                }
            }
            l.timeRemapKeyframes = l.timeRemapKeyframes.map { kf in
                var k = kf; k.time -= delta; return k
            }
        } else {
            guard let newDuration = TimelineEditMath.trimTailDuration(
                start: layer.start, end: layer.end, playhead: t) else {
                statusMessage = t >= layer.end
                    ? "Playhead is past the clip — drag its right edge to extend it"
                    : "Move the playhead inside the clip to trim its tail"
                return
            }
            l.duration = newDuration
        }
        l.audioFadeIn = min(l.audioFadeIn, l.duration)
        l.audioFadeOut = min(l.audioFadeOut, l.duration)
        requestPause()  // trim where parked, not where playback reached
        flushPendingUndo()  // discrete op: own undo step
        p.layers[i] = l
        project = p
        statusMessage = "Trimmed \(head ? "head" : "tail") of \(layer.name) to playhead — starts \(String(format: "%.2f", l.start))s, \(String(format: "%.2f", l.duration))s long; Undo restores"
    }

    /// AE Sequence Layers: lay the enabled video/image clips
    /// end-to-end in current time order, first clip anchored
    /// where it is. Text/overlays/nulls keep their timing.
    /// `overlap` > 0 overlaps each join (transition handles).
    func sequenceLayers(overlap: Double = 0) {
        var cand: [(index: Int, layer: JELayer)] = []
        for (i, l) in project.layers.enumerated()
        where (l.kind == .video || l.kind == .image)
            && l.enabled && !l.guideLayer {
            cand.append((index: i, layer: l))
        }
        guard cand.count >= 2 else {
            statusMessage = "Need at least 2 enabled video/image clips to sequence"
            return
        }
        cand.sort {
            $0.layer.start != $1.layer.start
                ? $0.layer.start < $1.layer.start : $0.index < $1.index
        }
        for c in cand where c.layer.locked {
            statusMessage = "\(c.layer.name) is locked — unlock it to sequence"
            return
        }
        for c in cand where c.layer.matteMode != "none" {
            statusMessage = "\(c.layer.name) has a track matte — sequencing would break its matte timing"
            return
        }
        for c in cand where c.index + 1 < project.layers.count
            && project.layers[c.index + 1].matteMode != "none" {
            statusMessage = "\(c.layer.name) is a track matte source — sequencing would break its matte timing"
            return
        }
        for c in cand where c.layer.parentID != nil {
            statusMessage = "\(c.layer.name) is parented — unparent it to sequence"
            return
        }
        let candIDs = Set(cand.map { $0.layer.id })
        for l in project.layers {
            if let pid = l.parentID, candIDs.contains(pid) {
                statusMessage = "\(l.name) is parented to a clip — unparent it to sequence"
                return
            }
        }
        let starts = TimelineEditMath.sequenceStarts(
            durations: cand.map { $0.layer.duration },
            firstStart: cand[0].layer.start, overlap: overlap)
        guard let lastStart = starts.last,
              lastStart + cand[cand.count - 1].layer.duration <= 3600 else {
            statusMessage = "Sequencing would run past the 3600s comp limit"
            return
        }
        if zip(cand, starts).allSatisfy({ abs($0.layer.start - $1) < 0.001 }) {
            statusMessage = overlap > 0
                ? "Clips already sequenced with that overlap"
                : "Clips already end to end"
            return
        }
        flushPendingUndo()  // discrete op: own undo step
        var p = project
        for (c, s) in zip(cand, starts) { p.layers[c.index].start = s }
        project = p
        statusMessage = "Sequenced \(cand.count) clips end to end"
            + (overlap > 0
               ? " with \(String(format: "%.2f", overlap))s overlap" : "")
            + " — text/overlays untouched; Undo restores"
    }


    /// Matte source = layer above (index-1). Snapshot each matted
    /// layer's source ID so a reorder can warn instead of silently
    /// rewiring mattes to a different layer.
    private func matteSources() -> [UUID: String] {
        var map: [UUID: String] = [:]
        for (i, l) in project.layers.enumerated() where l.matteMode != "none" {
            map[l.id] = i > 0 ? project.layers[i - 1].id.uuidString : ""
        }
        return map
    }
    private func warnIfMatteRewired(before: [UUID: String]) {
        let after = matteSources()
        for (id, src) in before where after[id] != src {
            if let name = project.layers.first(where: { $0.id == id })?.name {
                statusMessage = "Reordered — \(name)'s track matte now uses a different layer above it; Undo restores"
                return
            }
        }
    }

    func moveSelected(front: Bool) {
        flushPendingUndo()  // discrete op: own undo step
        guard let id = selectedLayerID, let i = layerIndex(id) else { return }
        if project.layers[i].locked {
            statusMessage = "Layer is locked"; return
        }
        let j = front ? i - 1 : i + 1
        guard project.layers.indices.contains(j) else {
            statusMessage = front ? "Already at the front" : "Already at the back"
            return
        }
        if project.layers[j].locked {
            statusMessage = "Locked layers can't be reordered"; return
        }
        // Moving a matte source rewires the matted layer below it:
        // if that layer is locked, its render must not change.
        if i + 1 < project.layers.count,
           project.layers[i + 1].matteMode != "none",
           project.layers[i + 1].locked {
            statusMessage = "Layer below is locked and matted to this — unlock it before reordering"
            return
        }
        let before = matteSources()
        // Simulate: swap can rewire a locked matted layer two
        // rows down (only direct-below was checked before).
        var simulated = project.layers
        simulated.swapAt(i, j)
        for (k, l) in simulated.enumerated()
        where l.locked && l.matteMode != "none" {
            let src = k > 0 ? simulated[k - 1].id.uuidString : ""
            if before[l.id] != src {
                statusMessage = "\(l.name) is locked — unlock it to reorder around its track matte"
                return
            }
        }
        project.layers.swapAt(i, j)
        statusMessage = front
            ? "\(project.layers[j].name) brought forward"
            : "\(project.layers[j].name) sent backward"
        warnIfMatteRewired(before: before)
    }

    func moveLayers(from: IndexSet, to: Int) {
        guard !from.isEmpty,
              from.allSatisfy({ project.layers.indices.contains($0) }),
              to >= 0, to <= project.layers.count else {
            statusMessage = "Nothing to move"
            return
        }
        var simulated = project.layers
        simulated.move(fromOffsets: from, toOffset: to)
        guard simulated != project.layers else {
            statusMessage = "Layer already there"; return
        }
        flushPendingUndo()  // discrete op: own undo step
        let lo = min(from.min() ?? 0, to)
        let hi = max(from.max() ?? 0, to)
        if project.layers.indices.contains(where: {
            $0 >= lo && $0 <= hi && project.layers[$0].locked
        }) {
            statusMessage = "Locked layers can't be reordered"
            return
        }
        let before = matteSources()
        // Locked matted layers: refuse a reorder that rewires
        // their source, same as moveSelected/deleteLayer (the
        // range check above misses moves around the locked layer).
        for (i, l) in simulated.enumerated()
        where l.locked && l.matteMode != "none" {
            let src = i > 0 ? simulated[i - 1].id.uuidString : ""
            if before[l.id] != src {
                statusMessage = "\(l.name) is locked — unlock it to reorder around its track matte"
                return
            }
        }
        project.layers.move(fromOffsets: from, toOffset: to)
        statusMessage = "Layer moved — Undo restores"
        warnIfMatteRewired(before: before)
    }

    // MARK: Keyframes
    func toggleStopwatch(_ p: TransformProperty) {
        flushPendingUndo()  // discrete op: own undo step
        // Linked Scale is one property in AE: stopwatch toggles both
        // axes or animation ends up asymmetric.
        if selectedLayer?.linkScale == true, p == .scaleX || p == .scaleY {
            // Unify, don't invert: if either axis is keyframed the
            // tap removes keyframing from both; else adds to both.
            let anyKeyframed = [TransformProperty.scaleX, .scaleY].contains {
                selectedLayer?.keyframes[$0.rawValue]?.isEmpty == false
            }
            for axis in [TransformProperty.scaleX, .scaleY] {
                let has = selectedLayer?.keyframes[axis.rawValue]?.isEmpty == false
                if has == anyKeyframed { toggleStopwatchOne(axis) }
            }
            return
        }
        toggleStopwatchOne(p)
    }

    private func toggleStopwatchOne(_ p: TransformProperty) {
        guard let layer = selectedLayer else { return }
        let local = min(max(playhead - layer.start, 0), layer.duration)
        // Read compSize before mutate: updateSelected holds
        // project.layers[i] inout (overlapping access risk).
        let r = p.range(compSize: project.compSize)
        updateSelected { l in
            if l.keyframes[p.rawValue]?.isEmpty == false {
                statusMessage = "\(p.label) keyframing removed — Undo restores it"
                // Bake clamped: overshoot handles baked opacity
                // 123 / scale 492, outside slider range.
                l.transform.set(min(max(l.value(p, atLocalTime: local),
                                        r.lowerBound), r.upperBound),
                                for: p)
                l.keyframes[p.rawValue] = nil
            } else {
                l.keyframes[p.rawValue] = [JEKeyframe(time: local,
                                                       value: l.transform.value(for: p),
                                                       easing: .easyEase)]
                statusMessage = "\(p.label) keyframing on — move the playhead, change the value"
            }
        }
    }

    /// Nearest keyframe within 20ms (not first: two keyframes 10ms
    /// apart are legal, playhead on the later must edit the later).
    static func nearestKeyframeIndex(_ kfs: [JEKeyframe], local: Double) -> Int? {
        guard let idx = kfs.indices.min(by: {
            abs(kfs[$0].time - local) < abs(kfs[$1].time - local)
        }), abs(kfs[idx].time - local) < 0.02 else { return nil }
        return idx
    }

    /// Insert preserving motion: subdivide segment easing (or
    /// inherit linear/hold) instead of resetting to Easy Ease.
    static func insertedKeyframe(_ kfs: [JEKeyframe], local: Double,
                                 value: Double) -> [JEKeyframe] {
        var out = kfs.sorted { $0.time < $1.time }
        var easing = JEEasing.easyEase
        if let ai = out.lastIndex(where: { $0.time < local }),
           let b = out.first(where: { $0.time > local }),
           b.time > out[ai].time {
            let a = out[ai]
            if a.easing.kind == "linear" || a.easing.kind == "hold" {
                easing = a.easing
            } else if let sub = a.easing.subdivided(
                atProgress: (local - a.time) / (b.time - a.time)) {
                out[ai].easing = sub.left
                easing = sub.right
            }
        }
        out.append(JEKeyframe(time: local, value: value, easing: easing))
        out.sort { $0.time < $1.time }
        return out
    }

    func setPropertyValue(_ p: TransformProperty, _ v: Double) {
        applyPropertyValue(p, v)
        // AE chain-link: linked Scale X/Y mirror each other.
        if selectedLayer?.linkScale == true {
            if p == .scaleX { applyPropertyValue(.scaleY, v) }
            if p == .scaleY { applyPropertyValue(.scaleX, v) }
        }
    }

    private func applyPropertyValue(_ p: TransformProperty, _ v: Double) {
        guard let layer = selectedLayer, v.isFinite else { return }
        // Signpost silent auto-keyframe inserts (throttled: slider
        // drags fire continuously and status announces to VoiceOver).
        if let kfs = layer.keyframes[p.rawValue], !kfs.isEmpty {
            let local0 = min(max(playhead - layer.start, 0), layer.duration)
            if Self.nearestKeyframeIndex(kfs, local: local0) == nil,
               kfs.count >= 2000 {
                if Date().timeIntervalSince(lastAutoKeyframeStatusAt) > 2 {
                    lastAutoKeyframeStatusAt = Date()
                    statusMessage = "\(p.label) keyframe limit reached (2000) — delete some keyframes to add more"
                }
                return
            }
            if Self.nearestKeyframeIndex(kfs, local: local0) == nil,
               Date().timeIntervalSince(lastAutoKeyframeStatusAt) > 2 {
                lastAutoKeyframeStatusAt = Date()
                statusMessage = String(
                    format: "%@ keyframe added at %.2fs — Undo removes",
                    p.label, layer.start + local0)
            }
        }
        let r = p.range(compSize: project.compSize)
        let v = min(max(v, r.lowerBound), r.upperBound)
        let local = min(max(playhead - layer.start, 0), layer.duration)
        updateSelected { l in
            if var kfs = l.keyframes[p.rawValue], !kfs.isEmpty {
                if let idx = Self.nearestKeyframeIndex(kfs, local: local) {
                    kfs[idx].value = v
                } else if kfs.count < 2000 {
                    kfs = Self.insertedKeyframe(kfs, local: local, value: v)
                }
                l.keyframes[p.rawValue] = kfs
            } else {
                l.transform.set(v, for: p)
            }
        }
    }

    func addKeyframe(_ p: TransformProperty) {
        flushPendingUndo()  // discrete op: own undo step
        guard let layer = selectedLayer else { return }
        guard !layer.locked else {
            statusMessage = "Layer is locked — unlock it to edit"; return
        }
        let local = min(max(playhead - layer.start, 0), layer.duration)
        // Linked Scale is one property in AE: a diamond on X without
        // one on Y makes the layer squash between keyframes.
        let axes: [TransformProperty] =
            (layer.linkScale && (p == .scaleX || p == .scaleY))
            ? [.scaleX, .scaleY] : [p]
        updateSelected { l in
            for axis in axes {
                let current = l.value(axis, atLocalTime: local)
                var kfs = l.keyframes[axis.rawValue] ?? []
                if Self.nearestKeyframeIndex(kfs, local: local) != nil {
                    // Already a keyframe here: diamond must not
                    // overwrite its value with interpolated current.
                } else if kfs.count < 2000 {
                    kfs = Self.insertedKeyframe(kfs, local: local,
                                                value: current)
                }
                l.keyframes[axis.rawValue] = kfs
            }
        }
        let capped = axes.contains {
            (selectedLayer?.keyframes[$0.rawValue]?.count ?? 0) >= 2000
                && Self.nearestKeyframeIndex(
                    selectedLayer?.keyframes[$0.rawValue] ?? [],
                    local: local) == nil
        }
        let existing = axes.compactMap { axis -> Double? in
            let track = layer.keyframes[axis.rawValue] ?? []
            return Self.nearestKeyframeIndex(track, local: local)
                .map { track[$0].time }
        }.first
        statusMessage = capped
            ? "Keyframe limit reached (2000) for this track"
            : existing.map {
                String(format: "%@ keyframe already at %.2fs",
                       p.label, layer.start + $0)
              } ?? String(format: "%@ keyframe set at %.2fs",
                          p.label, layer.start + local)
    }

    /// Retime a keyframe to the playhead (beat-sync move): value and
    /// easing ride along. Refuses to land on an existing keyframe.
    func moveKeyframeToPlayhead(key: String, id: UUID) {
        guard let layer = selectedLayer else { return }
        if layer.locked { statusMessage = "Layer is locked"; return }
        let local = min(max(playhead - layer.start, 0), layer.duration)
        let track = layer.keyframes[key] ?? []
        guard let existing = track.first(where: { $0.id == id }) else { return }
        guard abs(existing.time - local) >= 0.001 else {
            statusMessage = "Keyframe is already at the playhead"; return
        }
        flushPendingUndo()  // discrete op: own undo step
        if track.contains(where: { $0.id != id && abs($0.time - local) < 0.001 }) {
            statusMessage = "A keyframe is already at the playhead — move the playhead first"
            return
        }
        // Linked Scale: the other axis' keyframe at the old time
        // moves too, or the axes drift apart.
        let oldTime = track.first(where: { $0.id == id })?.time
        let mirrorKey: String? = (layer.linkScale && oldTime != nil)
            ? (key == TransformProperty.scaleX.rawValue
               ? TransformProperty.scaleY.rawValue
               : key == TransformProperty.scaleY.rawValue
               ? TransformProperty.scaleX.rawValue : nil)
            : nil
        if let mirrorKey, let oldTime,
           (layer.keyframes[mirrorKey] ?? []).contains(where: {
               abs($0.time - oldTime) >= 0.001 && abs($0.time - local) < 0.001
           }) {
            statusMessage = "A keyframe is already at the playhead — move the playhead first"
            return
        }
        updateSelected { l in
            guard var kfs = l.keyframes[key],
                  let i = kfs.firstIndex(where: { $0.id == id }) else { return }
            kfs[i].time = local
            l.keyframes[key] = kfs.sorted { $0.time < $1.time }
            if let mirrorKey, let oldTime,
               var mkfs = l.keyframes[mirrorKey],
               let mi = mkfs.firstIndex(where: { abs($0.time - oldTime) < 0.001 }) {
                mkfs[mi].time = local
                l.keyframes[mirrorKey] = mkfs.sorted { $0.time < $1.time }
            }
        }
        statusMessage = "Keyframe moved to \(String(format: "%.2f", layer.start + local))s"  // comp time, like addKeyframe
    }

    func deleteKeyframe(_ p: TransformProperty, id: UUID) {
        flushPendingUndo()  // discrete op: own undo step
        guard let layer = selectedLayer else { return }
        let local = min(max(playhead - layer.start, 0), layer.duration)
        // Linked Scale: deleting the X diamond deletes the Y diamond
        // at the same time, or the axes animate asymmetrically.
        let deletedTime = layer.keyframes[p.rawValue]?
            .first(where: { $0.id == id })?.time
        let axes: [TransformProperty] =
            (layer.linkScale && (p == .scaleX || p == .scaleY)
             && deletedTime != nil)
            ? [.scaleX, .scaleY] : [p]
        // Ranges before mutate (compSize read vs inout layer).
        let ranges = axes.map { $0.range(compSize: project.compSize) }
        updateSelected { l in
            for (axis, r) in zip(axes, ranges) {
                let current = l.value(axis, atLocalTime: local)
                let wasLast = (l.keyframes[axis.rawValue]?.count ?? 0) <= 1
                if axis == p {
                    l.keyframes[axis.rawValue]?.removeAll { $0.id == id }
                } else if let t = deletedTime {
                    l.keyframes[axis.rawValue]?.removeAll {
                        abs($0.time - t) < 0.001
                    }
                }
                if l.keyframes[axis.rawValue]?.isEmpty == true {
                    l.keyframes[axis.rawValue] = nil
                    // Bake animated value so deleting the last keyframe
                    // doesn't snap back to the stale base value.
                    if wasLast {
                        l.transform.set(min(max(current, r.lowerBound),
                                            r.upperBound), for: axis)
                    }
                }
            }
        }
        if !layer.locked, deletedTime != nil {
            statusMessage = "\(p.label) keyframe deleted — Undo restores"
        }
    }

    func setEasing(_ p: TransformProperty, keyframeID: UUID, easing: JEEasing,
                   discrete: Bool = false) {
        if discrete { flushPendingUndo() }  // handle drags coalesce
        // Linked Scale: easing mirrors to the other axis' keyframe at
        // the same time, or X eases while Y stays linear (squash).
        let kfTime = selectedLayer?.keyframes[p.rawValue]?
            .first(where: { $0.id == keyframeID })?.time
        let mirror: TransformProperty? =
            (selectedLayer?.linkScale == true && kfTime != nil)
            ? (p == .scaleX ? .scaleY : p == .scaleY ? .scaleX : nil)
            : nil
        updateSelected { l in
            guard var kfs = l.keyframes[p.rawValue],
                  let idx = kfs.firstIndex(where: { $0.id == keyframeID }) else { return }
            kfs[idx].easing = easing
            l.keyframes[p.rawValue] = kfs
            if let mirror, let t = kfTime,
               var mkfs = l.keyframes[mirror.rawValue],
               let midx = mkfs.firstIndex(where: { abs($0.time - t) < 0.001 }) {
                mkfs[midx].easing = easing
                l.keyframes[mirror.rawValue] = mkfs
            }
        }
        if discrete, selectedLayer?.locked != true, kfTime != nil {
            statusMessage = "\(p.label) easing set to \(easing.displayName)"
        }
    }

    func jumpToKeyframe(_ p: TransformProperty, next: Bool) {
        guard let layer = selectedLayer,
              let kfs = layer.keyframes[p.rawValue], !kfs.isEmpty else { return }
        let local = playhead - layer.start
        let times = kfs.map { $0.time }.sorted()
        let target = next ? times.first(where: { $0 > local + 0.0005 })
                          : times.last(where: { $0 < local - 0.0005 })
        if let target {
            requestPause()
            playhead = layer.start + target
        } else {
            statusMessage = next ? "No keyframe after the playhead"
                                 : "No keyframe before the playhead"
        }
    }

    // MARK: Effects
    func addEffect(type: String) {
        flushPendingUndo()  // discrete op: own undo step
        guard let spec = EffectCatalog.spec(type) else { return }
        if let layer = selectedLayer, layer.effects.count >= 50 {
            statusMessage = "Effect limit reached (50 per layer)"
            return
        }
        guard let selected = selectedLayer else {
            statusMessage = "Select a layer first"
            return
        }
        if selected.locked {
            statusMessage = "Layer is locked"
            return
        }
        updateSelected { l in
            l.effects.append(JEEffect(type: type,
                                      intensity: spec.paramDefault,
                                      secondary: spec.secondaryDefault))
        }
        let anySoloFx = project.layers.contains {
            $0.solo && $0.enabled && !$0.guideLayer }
        statusMessage = "\(spec.name) added to \(selectedLayer?.name ?? "layer")"
            + (selected.effectsEnabled ? ""
               : " — fx is off, turn Effects (fx) on to see it")
            + (!selected.enabled ? " — layer is hidden (eye off)"
               : selected.guideLayer ? " — Guide Layer, preview only"
               : anySoloFx && !selected.solo
                   ? " — another layer is soloed" : "")
        if spec.name.contains("on layer start") || type == "dip"
            || type == "fadeInOut", let layer = selectedLayer,
           playhead - layer.start > 0.5 || playhead < layer.start {
            requestPause()
            playhead = layer.start
            statusMessage += " — it plays at the layer start, playhead moved there"
        }
    }

    @discardableResult
    func setEffectFile(effectID: UUID, fileName: String?) -> Bool {
        guard let layer = selectedLayer else {
            statusMessage = "Select a layer first"; return false
        }
        guard layer.effects.contains(where: { $0.id == effectID }) else {
            statusMessage = "That effect is gone — reopen Effect Controls"
            return false
        }
        guard !layer.locked else {
            statusMessage = "Layer is locked — unlock it to edit"
            return false
        }
        flushPendingUndo()  // discrete op: own undo step
        updateSelected { l in
            if let i = l.effects.firstIndex(where: { $0.id == effectID }) {
                l.effects[i].fileName = fileName
            }
        }
        return true
    }

    func toggleEffectStopwatch(effectID: UUID, param: String) {
        flushPendingUndo()  // discrete op: own undo step
        guard let layer = selectedLayer,
              let effect = layer.effects.first(where: { $0.id == effectID }) else { return }
        guard !layer.locked else {
            statusMessage = "Layer is locked — unlock it to edit"; return
        }
        let local = min(max(playhead - layer.start, 0), layer.duration)
        let key = JELayer.effectKey(effectID, param)
        // No cap guard here: toggling on creates 1 keyframe,
        // toggling off deletes the track — neither exceeds the
        // cap, and the guard made the stopwatch a dead control
        // at exactly 2000 keyframes (removal blocked).
        let current = param == "intensity" ? effect.intensity : effect.secondary
        let animated = layer.keyframedValue(key: key, fallback: current,
                                            atLocalTime: local)
        if (layer.keyframes[key]?.count ?? 0) >= 1 {
            statusMessage = "Effect keyframes deleted — Undo restores them"
        } else {
            statusMessage = "Effect keyframing on — move the playhead, change the value"
        }
        updateSelected { l in
            if l.keyframes[key]?.isEmpty == false {
                // Bake current animated value so the effect doesn't jump.
                if let i = l.effects.firstIndex(where: { $0.id == effectID }) {
                    if param == "intensity" { l.effects[i].intensity = animated }
                    else { l.effects[i].secondary = animated }
                }
                l.keyframes[key] = nil
            } else {
                l.keyframes[key] = [JEKeyframe(time: local, value: current, easing: .easyEase)]
            }
        }
    }

    func addEffectKeyframe(effectID: UUID, param: String) {
        flushPendingUndo()  // discrete op: own undo step
        guard let layer = selectedLayer,
              let effect = layer.effects.first(where: { $0.id == effectID }) else { return }
        guard !layer.locked else {
            statusMessage = "Layer is locked — unlock it to edit"; return
        }
        let local = min(max(playhead - layer.start, 0), layer.duration)
        let key = JELayer.effectKey(effectID, param)
        let current = layer.keyframedValue(
            key: key,
            fallback: param == "intensity" ? effect.intensity : effect.secondary,
            atLocalTime: local)
        updateSelected { l in
            var kfs = l.keyframes[key] ?? []
            if Self.nearestKeyframeIndex(kfs, local: local) != nil {
                // Already a keyframe here: leave its value alone.
            } else if kfs.count < 2000 {
                kfs = Self.insertedKeyframe(kfs, local: local, value: current)
            }
            l.keyframes[key] = kfs
        }
        let capped = (selectedLayer?.keyframes[key]?.count ?? 0) >= 2000
            && Self.nearestKeyframeIndex(
                selectedLayer?.keyframes[key] ?? [], local: local) == nil
        let existingFx = Self.nearestKeyframeIndex(layer.keyframes[key] ?? [],
                                                   local: local)
            .map { (layer.keyframes[key] ?? [])[$0].time }
        statusMessage = capped
            ? "Keyframe limit reached (2000) for this track"
            : existingFx.map {
                String(format: "Effect keyframe already at %.2fs",
                       layer.start + $0)
              } ?? String(format: "Effect keyframe set at %.2fs",
                          layer.start + local)
    }

    func deleteEffectKeyframe(effectID: UUID, param: String, id: UUID) {
        flushPendingUndo()  // discrete op: own undo step
        let key = JELayer.effectKey(effectID, param)
        guard let layer = selectedLayer,
              let effect = layer.effects.first(where: { $0.id == effectID })
        else { return }
        let local = min(max(playhead - layer.start, 0), layer.duration)
        let current = layer.keyframedValue(
            key: key,
            fallback: param == "intensity" ? effect.intensity : effect.secondary,
            atLocalTime: local)
        let existed = layer.keyframes[key]?.contains { $0.id == id } == true
        updateSelected { l in
            let wasLast = (l.keyframes[key]?.count ?? 0) <= 1
            l.keyframes[key]?.removeAll { $0.id == id }
            if l.keyframes[key]?.isEmpty == true {
                l.keyframes[key] = nil
                if wasLast,
                   let i = l.effects.firstIndex(where: { $0.id == effectID }) {
                    if param == "intensity" { l.effects[i].intensity = current }
                    else { l.effects[i].secondary = current }
                }
            }
        }
        if existed, !layer.locked {
            statusMessage = "Effect keyframe deleted — Undo restores"
        }
    }

    func setEffectKeyframeEasing(effectID: UUID, param: String, id: UUID,
                                 easing: JEEasing) {
        flushPendingUndo()  // discrete op: own undo step
        let key = JELayer.effectKey(effectID, param)
        let existed = selectedLayer?.keyframes[key]?
            .contains { $0.id == id } == true
        updateSelected { l in
            if let i = l.keyframes[key]?.firstIndex(where: { $0.id == id }) {
                l.keyframes[key]?[i].easing = easing
            }
        }
        if existed, selectedLayer?.locked != true {
            statusMessage = "Effect easing set to \(easing.displayName)"
        }
    }

    func deleteEffect(effectID: UUID) {
        flushPendingUndo()  // discrete op: own undo step
        guard selectedLayer?.effects.contains(where: { $0.id == effectID }) == true
        else { return }
        let name = selectedLayer?.effects.first(where: { $0.id == effectID })
            .flatMap { EffectCatalog.spec($0.type)?.name } ?? "Effect"
        let wasLocked = selectedLayer?.locked == true
        updateSelected { l in
            l.effects.removeAll { $0.id == effectID }
            // Drop orphaned effect keyframes with the effect.
            for param in ["intensity", "secondary"] {
                l.keyframes[JELayer.effectKey(effectID, param)] = nil
            }
        }
        if !wasLocked { statusMessage = "\(name) deleted — Undo restores" }
    }

    func setEffectValue(effectID: UUID, param: String, _ v: Double) {
        guard v.isFinite, let layer = selectedLayer else { return }
        let v: Double = {
            guard let effect = layer.effects.first(where: { $0.id == effectID }),
                  let spec = EffectCatalog.spec(effect.type) else { return v }
            let range = param == "intensity" ? spec.paramRange : spec.secondaryRange
            return min(max(v, range.lowerBound), range.upperBound)
        }()
        let local = min(max(playhead - layer.start, 0), layer.duration)
        let key = JELayer.effectKey(effectID, param)
        // Mirror transform signposts: cap refusal and auto-keyframe
        // inserts were silent here (slider looked dead / value
        // quietly became animation).
        if let kfs = layer.keyframes[key], !kfs.isEmpty,
           Self.nearestKeyframeIndex(kfs, local: local) == nil {
            if kfs.count >= 2000 {
                if Date().timeIntervalSince(lastAutoKeyframeStatusAt) > 2 {
                    lastAutoKeyframeStatusAt = Date()
                    statusMessage = "Effect keyframe limit reached (2000) — delete some keyframes to add more"
                }
                return
            }
            if Date().timeIntervalSince(lastAutoKeyframeStatusAt) > 2 {
                lastAutoKeyframeStatusAt = Date()
                statusMessage = String(
                    format: "Effect keyframe added at %.2fs — Undo removes",
                    layer.start + local)
            }
        }
        updateSelected { l in
            if var kfs = l.keyframes[key], !kfs.isEmpty {
                if let idx = Self.nearestKeyframeIndex(kfs, local: local) {
                    kfs[idx].value = v
                } else if kfs.count < 2000 {
                    kfs = Self.insertedKeyframe(kfs, local: local, value: v)
                }
                l.keyframes[key] = kfs
            } else if let i = l.effects.firstIndex(where: { $0.id == effectID }) {
                if param == "intensity" { l.effects[i].intensity = v }
                else { l.effects[i].secondary = v }
            }
        }
    }

    /// Bake reverse / speed-ramp / freeze into a new clip file and swap it in.
    func bakeSelected(mode: ClipBaker.Mode, label: String) {
        guard !isBaking else {
            statusMessage = "Already baking — wait for it to finish"; return
        }
        guard let layer = selectedLayer, layer.kind == .video else {
            statusMessage = "Select a video clip to bake"; return
        }
        guard let fileName = layer.mediaFileName,
              FileManager.default.fileExists(atPath: mediaURL(fileName).path)
        else {
            statusMessage = "Clip file is missing — re-import it before baking"
            return
        }
        if layer.locked {
            statusMessage = "Layer is locked"; return
        }
        if layer.duration > 600 {
            statusMessage = "Clip is over 10 minutes — split it before baking"
            return
        }
        // Reverse/Ramp map the available source across the full layer
        // duration: if the layer runs past the clip end, baking would
        // silently stretch timing vs the preview. Refuse instead.
        if mode != .custom, !layer.timeRemapKeyframes.isEmpty {
            statusMessage = "Bake or clear the time remap first — \(label) would discard it"
            return
        }
        if mode == .reverse || mode == .rampIn || mode == .rampOut,
           layer.sourceDuration > 0,
           layer.duration * layer.speed
               > layer.sourceDuration - layer.trimStart + 0.05 {
            statusMessage = "Clip runs past its source end — trim it shorter before baking"
            return
        }
        requestPause()  // two compositors = thermal/jetsam
        isBaking = true
        bakeProgress = 0
        let cancelFlag = CancelFlag()
        bakeCancelFlag = cancelFlag
        bakeCancelSilent = false
        let bakeBgTask = BGTaskBox()
        bakeBgTask.begin(name: "AE bake") { cancelFlag.cancel() }
        statusMessage = "Baking \(label) at \(bakeOutputFPS(duration: layer.duration, fps: project.fps))fps…"
        let source = mediaURL(fileName)
        let destName = UUID().uuidString + ".mp4"
        let dest = Self.mediaDir.appendingPathComponent(destName)
        let fps = project.fps
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let ok = ClipBaker.bake(layer: layer, sourceURL: source, destURL: dest,
                                    fps: fps, mode: mode,
                                    progress: { p in
                                        DispatchQueue.main.async {
                                            // Percent-gate: every publish
                                            // invalidates the whole UI.
                                            let v = p.isFinite ? min(max(p, 0), 1) : 0
                                            if let self,
                                               Int(v * 100) != Int(self.bakeProgress * 100) {
                                                self.bakeProgress = v
                                            }
                                        }
                                    },
                                    shouldCancel: { cancelFlag.isCancelled })
            DispatchQueue.main.async {
                bakeBgTask.end()
                guard let self else { return }
                self.isBaking = false
                self.bakeProgress = 0
                if cancelFlag.isCancelled {
                    try? FileManager.default.removeItem(at: dest)
                    if !self.bakeCancelSilent {
                        self.statusMessage = "Bake cancelled"
                    }
                    self.bakeCancelSilent = false
                    return
                }
                // Discard the result if the layer changed while baking.
                guard let current = self.project.layers.first(where: { $0.id == layer.id }),
                      current.mediaFileName == layer.mediaFileName,
                      current.trimStart == layer.trimStart,
                      current.speed == layer.speed,
                      current.start == layer.start,
                      current.timeRemapKeyframes == layer.timeRemapKeyframes,
                      self.project.fps == fps,
                      current.duration == layer.duration else {
                    try? FileManager.default.removeItem(at: dest)
                    self.statusMessage = "Bake discarded — clip changed while baking"
                    return
                }
                if ok && current.locked {
                    try? FileManager.default.removeItem(at: dest)
                    self.statusMessage = "Bake discarded — layer was locked while baking"
                } else if ok {
                    self.flushPendingUndo()  // async result: own undo step
                    self.updateLayer(layer.id) { l in
                        l.mediaFileName = destName
                        l.trimStart = 0
                        l.speed = 1
                        l.sourceDuration = l.duration
                        l.muted = true
                        l.hasAudio = false  // baked clips carry no audio
                        l.timeRemapKeyframes = []
                        l.name = String((l.name + " (\(label))").prefix(200))
                    }
                    self.statusMessage = "\(label) baked — clip audio not carried over"
                } else {
                    try? FileManager.default.removeItem(at: dest)
                    self.statusMessage = "Bake failed for \(label)"
                }
            }
        }
    }

    // MARK: Beats
    @discardableResult
    func addBeatAtPlayhead() -> Bool {
        guard !project.layers.isEmpty || project.audio != nil else {
            statusMessage = "Import a clip or song first, then add beat markers"
            return false
        }
        flushPendingUndo()  // discrete op: own undo step
        guard project.beats.count < 10000 else {
            statusMessage = "Beat marker limit reached (10000)"
            return false
        }
        if !project.beats.contains(where: { abs($0 - playhead) < 0.03 }) {
            project.beats.append(playhead)
            project.beats.sort()
            statusMessage = "Beat marker added"
            return true
        }
        statusMessage = "Beat marker already there"
        return false
    }
    func generateBeats(bpm: Double) {
        guard !project.layers.isEmpty || project.audio != nil else {
            statusMessage = "Import a clip or song first, then generate beat markers"
            return
        }
        flushPendingUndo()  // discrete op: own undo step
        guard bpm.isFinite else {
            statusMessage = "Enter a BPM number (20–400)"
            return
        }
        let requested = bpm
        let bpm = min(max(bpm, 20), 400)
        func bpmText(_ v: Double) -> String {
            var t = String(format: "%.2f", v)
            while t.hasSuffix("0") { t.removeLast() }
            if t.hasSuffix(".") { t.removeLast() }
            return t
        }
        let interval = 60.0 / bpm
        let start = min(project.beats.first ?? 0, project.duration)
        var beats: [Double] = []
        var t = start
        while t <= project.duration, beats.count < 10000 {
            beats.append(t)
            t += interval
        }
        project.beats = beats
        let truncated = t <= project.duration
        statusMessage = "Generated \(beats.count) beats at \(bpmText(bpm)) BPM"
            + (bpm != requested ? " (clamped from \(String(format: "%.0f", min(requested, 1_000_000))))" : "")
            + (start > 0.01 ? " from \(String(format: "%.1f", start))s" : "")
            + (truncated ? " (limit reached — later beats not generated)" : "")
            + " — Undo restores previous"
    }
    func thinBeats(phase: Int = 0) {
        flushPendingUndo()
        guard project.beats.count > 1 else {
            statusMessage = "Not enough beat markers to thin"
            return
        }
        project.beats = project.beats.enumerated()
            .filter { $0.offset % 2 == phase }.map(\.element)
        statusMessage = "Kept every 2nd beat — \(project.beats.count) markers, Undo restores"
    }
    func nudgeBeats(frames: Double) {
        flushPendingUndo()
        guard !project.beats.isEmpty else {
            statusMessage = "No beat markers to nudge"
            return
        }
        var dt = frames / Double(max(1, project.fps))
        // Rigid shift: per-beat clamping piled beats at the edges.
        if let first = project.beats.min() { dt = max(dt, -first) }
        if let last = project.beats.max() { dt = min(dt, 3600 - last) }
        guard abs(dt) > 0.0001 else {
            statusMessage = "Beats already at the edge — can't nudge further"
            return
        }
        project.beats = project.beats.map { $0 + dt }
        statusMessage = "Beats nudged \(frames > 0 ? "+" : "")\(Int(frames)) frame — first beat now \(String(format: "%.2f", project.beats.first ?? 0))s — Undo restores"
    }
    func clearBeats() {
        flushPendingUndo()  // discrete op: own undo step
        let n = project.beats.count
        project.beats = []
        statusMessage = n > 0 ? "Cleared \(n) beat markers — Undo restores them"
                              : "No beat markers to clear"
    }
    func deleteBeatNearestPlayhead() {
        flushPendingUndo()  // discrete op: own undo step
        guard let idx = project.beats.indices.min(by: {
            abs(project.beats[$0] - playhead)
                < abs(project.beats[$1] - playhead)
        }) else { statusMessage = "No beat markers to delete"; return }
        guard abs(project.beats[idx] - playhead) <= 1 else {
            statusMessage = "No beat marker within 1s of the playhead"
            return
        }
        let nearest = project.beats.remove(at: idx)
        statusMessage = String(
            format: "Beat marker at %.2fs deleted — Undo restores it", nearest)
    }

    /// Snap a time to nearby beat / playhead / clip edge.
    func snapped(_ t: Double, excluding layerID: UUID? = nil,
                 threshold: Double = 0.09,
                 includePlayhead: Bool = true) -> Double {
        // No beats+markers copy per drag tick (17k doubles):
        // binary-search the sorted arrays, scan layer edges.
        var candidates = includePlayhead ? [playhead, 0] : [0]
        for sorted in [project.beats, project.markers] {
            var lo = 0, hi = sorted.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if sorted[mid] < t { lo = mid + 1 } else { hi = mid }
            }
            if lo < sorted.count { candidates.append(sorted[lo]) }
            if lo > 0 { candidates.append(sorted[lo - 1]) }
        }
        for l in project.layers where l.id != layerID {
            candidates.append(l.start)
            candidates.append(l.end)
        }
        return SnapLogic.snapped(t, candidates: candidates, threshold: threshold)
    }

    // MARK: Shape layers
    func addShapeLayer() {
        flushPendingUndo()  // discrete op: own undo step
        let oldDuration = project.duration
        var layer = JELayer(name: "Shape Layer", kind: .shape)
        layer.start = min(playhead, max(0, project.duration - 0.5))
        // Clamp to comp end like text (cycle 1246).
        let hasClips = project.layers.contains {
            $0.kind == .video || $0.kind == .image }
        layer.duration = hasClips
            ? min(2, max(0.5, project.duration - layer.start))
            : min(2, max(0.5, 3600 - layer.start))
        layer.solidColorHex = "#3D7BFF"
        layer.textColorHex = "#FFFFFF"
        layer.transform.positionX = Double(project.width) / 2
        layer.transform.positionY = Double(project.height) / 2
        guard project.layers.count < 500 else {
            statusMessage = "Layer limit reached (500) — layer not added"
            return
        }
        guard !topMatteBlocksInsert() else {
            statusMessage = "Top layer is locked with a track matte — unlock it or clear its matte first"
            return
        }
        let matteNote = clearTopMatteForInsert()
        project.layers.insert(layer, at: 0)
        selectedLayerID = layer.id
        panelRequest = "Transform"
        statusMessage = "Shape layer added — style it below" + compExtensionNote(oldDuration: oldDuration, layer: layer) + matteNote
    }

    // MARK: Transition presets (12-frame adjustment layer at the playhead,
    // effects keyframed to peak at the cut — the tutorial recipe)
    func addTransitionPreset(_ kind: String) {
        requestPause()  // stamp on the parked cut, not drifted playhead
        flushPendingUndo()  // discrete op: own undo step
        guard !project.layers.isEmpty else {
            statusMessage = "Import a clip first, then add a transition preset"
            return
        }
        let frames = 12.0
        let dur = frames / Double(max(1, project.fps))
        var layer = JELayer(name: "Transition — \(kind)", kind: .adjustment)
        layer.transform.positionX = Double(project.width) / 2
        layer.transform.positionY = Double(project.height) / 2
        // Flash peaks at local 0: start ON the cut, not centred.
        layer.start = kind == "Flash"
            ? min(max(0, playhead), max(0, 3600 - dur))
            : min(max(0, playhead - dur / 2), max(0, 3600 - dur))
        layer.duration = dur
        func peaked(_ type: String, _ peak: Double, _ secondary: Double) -> JEEffect {
            let effect = JEEffect(type: type, intensity: 0, secondary: secondary)
            let key = JELayer.effectKey(effect.id, "intensity")
            layer.keyframes[key] = [
                JEKeyframe(time: 0, value: 0, easing: .easyEase),
                JEKeyframe(time: dur / 2, value: peak, easing: .easyEase),
                JEKeyframe(time: dur, value: 0, easing: .easyEase)
            ]
            return effect
        }
        switch kind {
        case "Whip Blur":  // was "Wipe": no wipe edge, blur whip
            layer.effects = [peaked("directionalBlur", 90, 0),
                             peaked("zoomBlur", 55, 0),
                             peaked("ccLens", 55, 520 * Double(project.width) / 1080),
                             peaked("mirrorTile", 420, 0)]
            // Mirror tile width keyframes would jump; keep it constant-on.
            layer.effects[3].intensity = 420
            layer.keyframes[JELayer.effectKey(layer.effects[3].id, "intensity")] = nil
        case "Distort":
            layer.effects = [peaked("turbulentDisplace", 90, 10),
                             peaked("rgbSplit", 34, 0),
                             peaked("fisheye", 70, 560 * Double(project.width) / 1080)]
        case "Zoom":
            layer.effects = [peaked("zoomBlur", 85, 0),
                             peaked("zoomPunch", 55, dur)]
        case "Spin":
            layer.effects = [peaked("twirl", 260, 520 * Double(project.width) / 1080),
                             peaked("directionalBlur", 55, 90)]
        case "Flash":
            layer.effects = [JEEffect(type: "flash", intensity: 95, secondary: dur)]
        case "Flicker":
            layer.effects = [JEEffect(type: "strobe", intensity: 18, secondary: 90)]
        default:
            layer.effects = [peaked("zoomBlur", 60, 0)]
        }
        guard project.layers.count < 500 else {
            statusMessage = "Layer limit reached (500) — layer not added"
            return
        }
        guard !topMatteBlocksInsert() else {
            statusMessage = "Top layer is locked with a track matte — unlock it or clear its matte first"
            return
        }
        let matteNote = clearTopMatteForInsert()
        // Solo active: join it or the transition never renders.
        layer.solo = project.layers.contains {
            $0.solo && $0.enabled && !$0.guideLayer }
        project.layers.insert(layer, at: 0)
        selectedLayerID = layer.id
        // Stay in Timeline: stamping transitions on many cuts must
        // not eject to Effect Controls after every one.
        // Over a gap/black the preset transforms nothing visible.
        let anySolo = project.layers.contains {
            $0.solo && $0.enabled && !$0.guideLayer }
        let clipUnder = project.layers.dropFirst().contains {
            $0.enabled && !$0.guideLayer && (!anySolo || $0.solo)
                && $0.kind != .adjustment && $0.kind != .null
                && playhead >= $0.start && playhead < $0.end }
        statusMessage = "\(kind) transition added at playhead — tweak it in the Effects tab, or park on the next cut and add another"
            + (clipUnder || kind == "Flash" ? ""
               : " — no clip under the playhead, park it on a cut to see it")
            + matteNote
    }

    // MARK: Markers + work area
    func addMarkerAtPlayhead() {
        guard !project.layers.isEmpty || project.audio != nil else {
            statusMessage = "Import a clip or song first, then add markers"
            return
        }
        flushPendingUndo()  // discrete op: own undo step
        guard project.markers.count < 1000 else {
            statusMessage = "Marker limit reached (1000)"
            return
        }
        if !project.markers.contains(where: { abs($0 - playhead) < 0.03 }) {
            project.markers.append(playhead)
            project.markers.sort()
            statusMessage = "Marker added (note only — Add Beat marks song beats for Beat-jump/snap)"
        } else {
            statusMessage = "Marker already there"
        }
    }
    func clearMarkers() {
        flushPendingUndo()  // discrete op: own undo step
        let n = project.markers.count
        project.markers = []
        statusMessage = n > 0 ? "Cleared \(n) markers — Undo restores them"
                              : "No markers to clear"
    }
    func deleteMarkerNearestPlayhead() {
        flushPendingUndo()  // discrete op: own undo step
        guard let idx = project.markers.indices.min(by: {
            abs(project.markers[$0] - playhead)
                < abs(project.markers[$1] - playhead)
        }) else { statusMessage = "No markers to delete"; return }
        guard abs(project.markers[idx] - playhead) <= 1 else {
            statusMessage = "No marker within 1s of the playhead"
            return
        }
        let nearest = project.markers.remove(at: idx)
        statusMessage = String(
            format: "Marker at %.2fs deleted — Undo restores it", nearest)
    }
    func setWorkAreaStart() {
        flushPendingUndo()  // discrete op: own undo step
        let start = min(max(playhead, 0), project.duration)
        guard start < project.duration - 0.04 else {
            statusMessage = "Move the playhead earlier to set work area start"
            return
        }
        let resetEnd = project.workEnd != nil
            && (project.workEnd ?? 0) <= start
        project.workStart = start
        if project.workEnd == nil || (project.workEnd ?? 0) <= start {
            project.workEnd = project.duration
        }
        statusMessage = "Work area start set"
            + (resetEnd ? " — end reset to comp end" : "")
    }
    func setWorkAreaEnd() {
        flushPendingUndo()  // discrete op: own undo step
        let end = min(max(playhead, 0), project.duration)
        guard end > 0.04 else {
            statusMessage = "Move the playhead later to set work area end"
            return
        }
        let resetStart = project.workStart != nil
            && (project.workStart ?? 0) >= end
        project.workEnd = end
        if project.workStart == nil || (project.workStart ?? 0) >= end {
            project.workStart = 0
        }
        statusMessage = "Work area end set"
            + (resetStart ? " — start reset to 0" : "")
    }
    func clearWorkArea() {
        flushPendingUndo()  // discrete op: own undo step
        guard project.workStart != nil || project.workEnd != nil else {
            statusMessage = "No work area set — export already uses the full comp"
            return
        }
        project.workStart = nil
        project.workEnd = nil
        statusMessage = "Work area cleared (full export)"
    }

    // MARK: Auto beat detection
    func detectBeatsFromSong() {
        guard !detectingBeats else {
            statusMessage = "Beat detection already running…"
            return
        }
        guard let audio = project.audio else {
            statusMessage = "Import a song first"
            return
        }
        guard FileManager.default.fileExists(
            atPath: mediaURL(audio.fileName).path) else {
            statusMessage = "Song file is missing — re-import the song"
            return
        }
        detectingBeats = true
        let scanFlag = WaveformCancelFlag()
        beatScanFlag = scanFlag
        let beatsAtStart = project.beats
        let url = mediaURL(audio.fileName)
        let duration = audio.sourceDuration
        let songFile = audio.fileName
        statusMessage = "Detecting beats…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let cappedDur: Double = min(duration.isFinite ? max(duration, 0) : 0, 400)
            let buckets = min(20000, max(400, Int(cappedDur * 50)))
            let peaks: [Float] = Waveform.peaks(url: url, buckets: buckets, cancelFlag: scanFlag)
            let found = BeatDetection.beats(fromPeaks: peaks, duration: duration)
            DispatchQueue.main.async {
                guard let self else { return }
                if self.beatScanFlag === scanFlag {
                    self.detectingBeats = false
                    self.beatScanFlag = nil
                }
                // Cancelled by song replace/New Project: stay silent,
                // don't overwrite that action's status message.
                if scanFlag.isCancelled { return }
                guard self.project.audio?.fileName == songFile,
                      self.project.audio?.trimStart == audio.trimStart,
                      self.project.audio?.trimEnd == audio.trimEnd,
                      self.project.audio?.start == audio.start,
                      self.project.beats == beatsAtStart else {
                    self.statusMessage = "Song/beats changed — beat detection discarded"
                    return
                }
                // Cap like addBeat/sanitize (10,000): uncapped beats
                // bloat every snap candidate list and lose tail on reload.
                // Only where the song actually plays: trimEnd cuts
                // the tail, so beats past it would mark silence.
                let audibleEnd = audio.start + max(0, audio.sourceDuration
                                                   - audio.trimStart
                                                   - audio.trimEnd)
                let mapped = Array(found
                    .map { $0 - audio.trimStart + audio.start }
                    .filter { $0 >= audio.start && $0 <= audibleEnd
                              && $0 <= self.project.duration }
                    .prefix(10000))
                if mapped.isEmpty {
                    self.statusMessage = "No beats detected — tap them or use BPM"
                } else {
                    self.flushPendingUndo()  // async result: own undo step
                    self.project.beats = mapped
                    self.statusMessage = "Detected \(mapped.count) beats — Undo restores previous"
                }
            }
        }
    }

    /// AE "Convert Audio to Keyframes": song amplitude -> Scale
    /// keyframes on the selected layer (beat-shake tutorial staple).
    func convertAudioToKeyframes() {
        guard !convertingAudio else {
            statusMessage = "Audio conversion already running…"; return
        }
        guard let audio = project.audio else {
            statusMessage = "Import a song first"; return
        }
        guard let layer = selectedLayer else {
            statusMessage = "Select a layer first"; return
        }
        guard !layer.locked else {
            statusMessage = "Layer is locked"; return
        }
        // Adjustment render ignores transform scale: converting
        // there was a silent visual no-op claimed as success.
        guard layer.kind != .adjustment else {
            statusMessage = "Select a clip (or a Null with children) to convert audio to Scale keyframes"
            return
        }
        guard FileManager.default.fileExists(
            atPath: mediaURL(audio.fileName).path) else {
            statusMessage = "Song file is missing — re-import the song"
            return
        }
        convertingAudio = true
        let scanFlag = WaveformCancelFlag()
        convertScanFlag = scanFlag
        let layerID = layer.id
        let scaleXAtStart = layer.keyframes["scaleX"]
        let scaleYAtStart = layer.keyframes["scaleY"]
        let url = mediaURL(audio.fileName)
        let duration = audio.sourceDuration
        statusMessage = "Converting audio to keyframes…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let cappedDur: Double = min(duration.isFinite ? max(duration, 0) : 0, 400)
            let buckets = min(20000, max(400, Int(cappedDur * 50)))
            let peaks: [Float] = Waveform.peaks(url: url, buckets: buckets, cancelFlag: scanFlag)
            DispatchQueue.main.async { [weak self] in
                self?.applyConvertedAudio(peaks: peaks, scanFlag: scanFlag,
                                          layerID: layerID, audio: audio,
                                          scaleXAtStart: scaleXAtStart,
                                          scaleYAtStart: scaleYAtStart,
                                          duration: duration)
            }
        }
    }

    private func applyConvertedAudio(peaks: [Float],
                                     scanFlag: WaveformCancelFlag,
                                     layerID: UUID, audio: JEAudio,
                                     scaleXAtStart: [JEKeyframe]?,
                                     scaleYAtStart: [JEKeyframe]?,
                                     duration: Double) {

            if self.convertScanFlag === scanFlag {
                self.convertingAudio = false
                self.convertScanFlag = nil
            }
            if scanFlag.isCancelled { return }
            guard let idx = self.project.layers.firstIndex(
                    where: { $0.id == layerID }) else {
                self.statusMessage = "Audio keyframes discarded — layer/song changed"
                return
            }
            let curAudio = self.project.audio
            let audioSame: Bool = curAudio?.fileName == audio.fileName
                && curAudio?.start == audio.start
                && curAudio?.trimStart == audio.trimStart
                && curAudio?.trimEnd == audio.trimEnd
            let audioSame2: Bool = curAudio?.sourceDuration == audio.sourceDuration
                && curAudio?.volume == audio.volume
                && curAudio?.fadeIn == audio.fadeIn
                && curAudio?.fadeOut == audio.fadeOut
            let keysSame: Bool =
                self.project.layers[idx].keyframes["scaleX"] == scaleXAtStart
                && self.project.layers[idx].keyframes["scaleY"] == scaleYAtStart
            guard !self.project.layers[idx].locked,
                  audioSame, audioSame2, keysSame else {
                self.statusMessage = "Audio keyframes discarded — layer/song changed"
                return
            }
            let lay: JELayer = self.project.layers[idx]
            // Base from unkeyframed transform: playhead parked
            // on a scale peak inflated the whole conversion.
            let baseTr = lay.transform
            let baseX: Double = baseTr.scaleX.isFinite ? baseTr.scaleX : 100
            let baseY: Double = baseTr.scaleY.isFinite ? baseTr.scaleY : 100
            let steps: Int = min(499, max(1, Int((lay.duration * 12).rounded(.up))))
            let step: Double = lay.duration / Double(steps)
            var kfs: [JEKeyframe] = []
            var kfPeaks: [Double] = []
            var kfEnvs: [Double] = []
            var maxPeak: Double = 0.0
            for stepIndex in 0...steps {
                let t = Double(stepIndex) * step
                let songTime = lay.start + t - audio.start
                    + audio.trimStart
                let peak: Double
                // Only the audible window: trimmed head/tail is
                // silence, not amplitude.
                if songTime >= audio.trimStart,
                   songTime <= duration - audio.trimEnd,
                   duration > 0, !peaks.isEmpty {
                    // Max over the step window: single-bucket
                    // sampling aliased transients away.
                    // Centred window: future-window max made
                    // the pulse lead the audio by up to a step.
                    let b0 = Int(min(max((songTime - step / 2) / duration
                        * Double(peaks.count), 0),
                        Double(peaks.count - 1)))
                    let b1 = Int(min(max((songTime + step / 2) / duration
                        * Double(peaks.count), 0),
                        Double(peaks.count - 1)))
                    peak = Double(peaks[b0...max(b0, b1)].max() ?? 0)
                    // Audible level: volume + fade envelope.
                    let songLocal = songTime - audio.trimStart
                    let songLen = max(0.01, duration
                        - audio.trimStart - audio.trimEnd)
                    var env = audio.volume
                    if audio.fadeIn > 0 {
                        env *= min(1, songLocal / audio.fadeIn)
                    }
                    if audio.fadeOut > 0 {
                        env *= min(1, max(0, songLen - songLocal)
                                   / audio.fadeOut)
                    }
                    kfEnvs.append(min(max(env, 0), 1))
                } else { peak = 0; kfEnvs.append(0) }
                maxPeak = max(maxPeak, peak)
                kfs.append(JEKeyframe(time: t,
                                      value: baseX * (1 + peak * 0.35),
                                      easing: .linear))
                kfPeaks.append(peak)
            }
            guard kfs.count >= 2 else {
                self.statusMessage = "Layer too short for audio keyframes"
                return
            }
            // Unreadable/silent/out-of-window song: never replace
            // real Scale animation with flat keyframes.
            guard !peaks.isEmpty, maxPeak > 0.001 else {  // inaudible floor, matches BeatDetection
                self.statusMessage = "No audio level found over this layer — Scale keyframes unchanged"
                return
            }
            // Volume 0 / fade envelope 0 across the window would
            // zero every normalized peak: flat keyframes replacing
            // real animation, claimed as success (cycle 1212).
            guard (kfEnvs.max() ?? 0) > 0.001 else {
                self.statusMessage = "Song volume/fades are 0 over this layer — Scale keyframes unchanged"
                return
            }
            guard abs(baseX) > 0.01 || abs(baseY) > 0.01 else {
                self.statusMessage = "Layer scale is 0 — set a scale before converting audio"
                return
            }
            // Normalize raw peaks by p95 (one click must not
            // suppress the pulse), THEN apply volume/fade
            // envelope (normalizing after cancelled it).
            let sortedPeaks: [Double] = kfPeaks.sorted()
            let p95: Double = sortedPeaks[min(sortedPeaks.count - 1,
                Int(Double(sortedPeaks.count) * 0.95))]
            let normBase: Double = p95 > 0 ? p95 : maxPeak
            for i in kfs.indices {
                let n = min(1, kfPeaks[i] / normBase)
                    * (kfEnvs.indices.contains(i) ? kfEnvs[i] : 1)
                kfPeaks[i] = n
                kfs[i].value = min(max(baseX * (1 + n * 0.35), -400), 400)
            }
            self.flushPendingUndo()  // async result: own undo step
            self.project.layers[idx].keyframes["scaleX"] = kfs
            self.project.layers[idx].keyframes["scaleY"] =
                kfs.enumerated().map { i, kf in
                var k = kf; k.id = UUID()
                // baseX==0 zeroes every X value; derive Y from the
                // peak directly instead of from the X value.
                k.value = min(max(baseY * (1 + (kfPeaks.indices.contains(i)
                                        ? kfPeaks[i] : 0) * 0.35), -400), 400)
                return k
            }
            self.statusMessage = "Audio converted to Scale keyframes — Undo restores"
    }

    // MARK: Animation presets (save/apply effect stacks)
    struct EffectPreset: Codable, Identifiable {
        var id: UUID = UUID()
        var name: String
        var effects: [JEEffect]
        private enum CodingKeys: String, CodingKey { case id, name, effects }
        init(id: UUID = UUID(), name: String, effects: [JEEffect]) {
            self.id = id; self.name = name; self.effects = effects
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = ((try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? nil)
                ?? UUID()
            name = ((try? c.decodeIfPresent(String.self, forKey: .name))
                ?? nil) ?? "Preset"
            effects = [JEEffect].lossy(
                (try? c.decodeIfPresent([Lossy<JEEffect>].self,
                                        forKey: .effects)) ?? nil)
        }
    }
    private static var presetsFile: URL {
        documents.appendingPathComponent("presets.json")
    }
    func savedPresets() -> [EffectPreset] { savedPresetList }
    private static func loadPresetsFromDisk() -> [EffectPreset] {
        let size = (try? FileManager.default.attributesOfItem(
            atPath: presetsFile.path)[.size] as? Int) ?? 0
        guard size <= 16 * 1024 * 1024,
              let data = try? Data(contentsOf: presetsFile) else {
            if size > 16 * 1024 * 1024 {
                lastPresetsLoadFailed = true
                let q = presetsFile.appendingPathExtension(
                    "oversize-\(UUID().uuidString)")
                try? FileManager.default.moveItem(at: presetsFile, to: q)
            } else if FileManager.default.fileExists(atPath: presetsFile.path) {
                // Exists but unreadable: quarantine, or the next
                // persist silently overwrites the only copy.
                lastPresetsLoadFailed = true
                let q = presetsFile.appendingPathExtension(
                    "corrupt-\(UUID().uuidString)")
                try? FileManager.default.moveItem(at: presetsFile, to: q)
            }
            return []
        }
        guard !decodeExpansionRisk(data),
              let wrapped = try? JSONDecoder().decode(
            [Lossy<EffectPreset>].self, from: data) else {
            // Quarantine corrupt presets instead of overwriting them.
            lastPresetsLoadFailed = true
            let backup = presetsFile.appendingPathExtension(
                "corrupt-\(UUID().uuidString)")
            try? FileManager.default.moveItem(at: presetsFile, to: backup)
            return []
        }
        let presets = [EffectPreset].lossy(wrapped)
        if presets.count < wrapped.count {
            // One bad element must not lose every preset; keep
            // original bytes aside before any persist overwrites.
            let partial = presetsFile.appendingPathExtension("partial")
            try? data.write(to: partial, options: .atomic)
        }
        // Cap hand-edited/corrupt preset files: count, name, effects,
        // duplicate IDs (ForEach identity).
        var seen = Set<UUID>()
        return presets.prefix(100).map { preset in
            var p = preset
            if seen.contains(p.id) { p.id = UUID() }
            seen.insert(p.id)
            p.name = String(p.name.prefix(60))
            p.effects = Array(p.effects.prefix(50))
            return p
        }
    }
    @discardableResult
    private func persistPresets(_ presets: [EffectPreset]) -> Bool {
        guard let data = try? JSONEncoder().encode(presets) else { return false }
        do {
            try data.write(to: Self.presetsFile, options: .atomic)
            savedPresetList = presets
            return true
        } catch { return false }
    }
    func deletePreset(_ preset: EffectPreset) {
        guard savedPresetList.contains(where: { $0.id == preset.id }) else {
            statusMessage = "Preset already deleted"
            return
        }
        let remaining = savedPresetList.filter { $0.id != preset.id }
        statusMessage = persistPresets(remaining)
            ? "Preset deleted: \(preset.name)"
            : "Could not delete preset — storage write failed"
    }
    func savePreset(name: String) {
        guard let layer = selectedLayer, !layer.effects.isEmpty else {
            statusMessage = "Add effects first, then save the preset"
            return
        }
        let taken = Set(savedPresets().map { $0.name }
                        + Self.builtinPresets.map { $0.name })
        let uniqueName = uniquePresetName(name, taken: taken)
        var presets = savedPresets()
        guard presets.count < 100 else {
            statusMessage = "Preset limit reached (100) — delete one first"
            return
        }
        // Snapshot evaluated values: transition/keyframed bases
        // are stale (peaked effects base 0 = no-op preset).
        let local = min(max(playhead - layer.start, 0), layer.duration)
        presets.append(EffectPreset(name: uniqueName,
            effects: layer.effects.map {
                layer.evaluatedEffect($0, atLocalTime: local) }))
        // Presets store effects only; say so when animation exists.
        let animated = layer.keyframes.keys.contains { $0.hasPrefix("fx.") }
        statusMessage = persistPresets(presets)
            ? "Preset saved: \(uniqueName)"
              + (animated ? " (effect animation not included)" : "")
            : "Could not save preset — storage write failed"
    }
    func applyPreset(_ preset: EffectPreset) {
        flushPendingUndo()  // discrete op: own undo step
        guard let layer = selectedLayer else {
            statusMessage = "Select a layer first"; return
        }
        guard !layer.locked else {
            statusMessage = "Layer is locked"; return
        }
        guard !preset.effects.isEmpty else {
            statusMessage = "Preset \(preset.name) has no effects — nothing applied"
            return
        }
        // Sanitize preset effects (clamp params, basename file names)
        // so a hand-edited preset file can't smuggle paths/values in.
        var probe = JELayer(name: "preset", kind: .solid)
        probe.effects = preset.effects
        probe.sanitize()
        let cleanEffects = probe.effects
        updateSelected { l in
            // Drop orphaned effect-keyframe tracks of replaced effects.
            for key in Array(l.keyframes.keys) where key.hasPrefix("fx.") {
                l.keyframes[key] = nil
            }
            l.effects = cleanEffects.map { e in
                var c = e; c.id = UUID(); return c
            }
        }
        let droppedAnim = layer.keyframes.keys.contains { $0.hasPrefix("fx.") }
        let startAnchored = layer.effectsEnabled && cleanEffects.contains {
            $0.enabled && ["zoomPunch", "flash", "slideIn", "spinIn",
             "bounce", "whipPan", "dip", "fadeInOut"].contains($0.type) }
        var movedPlayhead = false
        if startAnchored, playhead < layer.start || playhead > layer.start + 0.5 {
            requestPause()
            playhead = layer.start
            movedPlayhead = true
        }
        let allOff = !cleanEffects.contains {
            $0.enabled && EffectCatalog.spec($0.type) != nil }
        statusMessage = "Preset applied (effects replaced"
            + (droppedAnim ? ", effect animation removed" : "")
            + "): \(preset.name) — Undo restores"
            + (movedPlayhead ? " — playhead moved to layer start" : "")
            + (allOff ? " — all effects in this preset are off" : "")
            + (layer.effectsEnabled ? ""
               : " — fx is off, turn Effects (fx) on to see it")
    }
    static let builtinPresets: [EffectPreset] = {
        func fx(_ type: String, _ i: Double, _ s: Double) -> JEEffect {
            JEEffect(type: type, intensity: i, secondary: s)
        }
        return [
            EffectPreset(name: "Zoom Punch Beat", effects: [
                fx("zoomPunch", 55, 0.3), fx("directionalBlur", 28, 0),
                fx("shake", 22, 24)]),
            EffectPreset(name: "Glow Edit", effects: [
                fx("deepGlow", 1.0, 40), fx("sharpen", 0.7, 0),
                fx("vibrance", 0.45, 0)]),
            EffectPreset(name: "Shake Beat", effects: [
                fx("shake", 42, 28), fx("rgbSplit", 14, 0),
                fx("flash", 55, 0.18)]),
            EffectPreset(name: "Clean Grade", effects: [
                fx("curves", 32, 0), fx("vibrance", 0.35, 0),
                fx("sharpen", 0.5, 0), fx("vignette", 0.55, 1.0)]),
        ]
    }()

    func newProject() {
        guard importBatchDepth == 0 else {
            statusMessage = "Import in progress — wait for it to finish"
            return
        }
        cancelAudioScans()
        cancelBake(silent: true)  // bake belongs to the discarded project
        flushPendingUndo()  // discrete op: own undo step
        // Even if already empty (recordUndo no-ops), Redo must not
        // resurrect the discarded project.
        redoStack.removeAll(); canRedo = false
        // Recovery copy that survives relaunch (Undo is in-memory
        // only; load prefers the new empty main file).
        var recoveryWarning = false
        let worthKeeping = !project.layers.isEmpty || project.audio != nil
            || !project.beats.isEmpty || !project.markers.isEmpty
            || project.workStart != nil || project.workEnd != nil
            || project.fixedDuration != nil
            || project.name != "Untitled Edit" || project.width != 1080
            || project.height != 1920 || project.fps != 30
        if worthKeeping {
            guard let data = try? JSONEncoder().encode(project) else {
                recoveryWarning = true
                importGeneration += 1
                audioImportToken += 1
                requestPause()
                var freshFail = JEProject()
                freshFail.width = project.width; freshFail.height = project.height
                freshFail.fps = project.fps; freshFail.fixedDuration = project.fixedDuration
                project = freshFail
                selectedLayerID = nil
                playhead = 0
                saveNow()
                statusMessage = "Warning: recovery copy could not be saved — Undo still restores"
                return
            }
            if data.count > 15_000_000
                || Self.decodeExpansionRisk(data) {
                // Same caps as writeProject: never write a recovery
                // copy the loader would refuse or choke on.
                recoveryWarning = true
            } else {
                // Hoisted above do: catch rollback references both
                // (do-block lets are not visible in catch — that was
                // a verified compile error, cycle 1210).
                let recovery = ProjectStore.documents
                    .appendingPathComponent("project-before-new.json")
                let recoveryPrev = ProjectStore.documents
                    .appendingPathComponent("project-before-new.json.prev")
                do {
                    // Rotate: a second New Project must not destroy
                    // the first recovery copy without a trace.
                    try? FileManager.default.removeItem(at: recoveryPrev)
                    try? FileManager.default.moveItem(at: recovery,
                                                      to: recoveryPrev)
                    try data.write(to: recovery, options: .atomic)
                } catch {
                    recoveryWarning = true
                    // Rollback: stranded .prev has no restore UI.
                    if !FileManager.default.fileExists(
                        atPath: recovery.path) {
                        try? FileManager.default.moveItem(
                            at: recoveryPrev, to: recovery)
                    }
                }
            }
        }
        importGeneration += 1
        audioImportToken += 1
        var fresh = JEProject()
        fresh.width = project.width; fresh.height = project.height
        fresh.fps = project.fps; fresh.fixedDuration = project.fixedDuration
        // keep comp settings across New
        requestPause()
        project = fresh
        selectedLayerID = nil
        playhead = 0
        saveNow()
        statusMessage = recoveryWarning
            ? "Warning: recovery copy could not be saved — Undo still restores"
            : "New project — Undo brings the old one back"
    }

    /// Recovery copy from the last New Project (survives relaunch,
    /// unlike Undo). Exposed so the Project panel can offer restore.
    var hasRecoveryProject: Bool {
        FileManager.default.fileExists(atPath: ProjectStore.documents
            .appendingPathComponent("project-before-new.json").path)
    }

    /// Swap current project with the recovery copy: restoring never
    /// destroys the current project — it becomes the new recovery
    /// copy, so Restore again toggles back. Undo also works.
    func restoreRecoveryProject() {
        guard importBatchDepth == 0 else {
            statusMessage = "Import in progress — wait for it to finish"
            return
        }
        cancelAudioScans()
        cancelBake(silent: true)
        flushPendingUndo()
        let recovery = ProjectStore.documents
            .appendingPathComponent("project-before-new.json")
        let recoveryPrev = ProjectStore.documents
            .appendingPathComponent("project-before-new.json.prev")
        let recoverySize = (try? FileManager.default.attributesOfItem(
            atPath: recovery.path)[.size] as? Int) ?? 0
        guard recoverySize <= 15_000_000,
              let data = try? Data(contentsOf: recovery),
              !Self.decodeExpansionRisk(data),
              var restored = try? JSONDecoder().decode(JEProject.self,
                                                       from: data)
        else {
            statusMessage = "Previous project copy is unreadable — nothing changed"
            return
        }
        restored.sanitize()
        // Preserve current as the new recovery copy first; refuse
        // rather than lose it if it can't be encoded/stored.
        guard let currentData = try? JSONEncoder().encode(project),
              currentData.count <= 15_000_000,
              !Self.decodeExpansionRisk(currentData) else {
            statusMessage = "Current project is too large to set aside — restore refused, nothing changed"
            return
        }
        do {
            try? FileManager.default.removeItem(at: recoveryPrev)
            try? FileManager.default.moveItem(at: recovery,
                                              to: recoveryPrev)
            try currentData.write(to: recovery, options: .atomic)
        } catch {
            // Roll the recovery copy back: .prev is never offered
            // in the UI, so leaving it there strands it while the
            // message claims nothing changed.
            if !FileManager.default.fileExists(atPath: recovery.path) {
                try? FileManager.default.moveItem(at: recoveryPrev,
                                                  to: recovery)
            }
            statusMessage = "Could not set the current project aside — restore refused, nothing changed"
            return
        }
        importGeneration += 1
        audioImportToken += 1
        requestPause()
        project = restored
        selectedLayerID = project.layers.first?.id
        playhead = 0
        saveNow()
        statusMessage = "Previous project restored — Restore again swaps back, Undo also works"
    }
}

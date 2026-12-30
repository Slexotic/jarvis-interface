import Foundation
import AVFoundation
import SwiftUI
import UIKit

struct SavedProjectInfo: Identifiable, Equatable {
    var fileName: String
    var name: String
    var modified: Date
    var detail = "Saved project"
    var id: String { fileName }
}

@MainActor
final class CapStore: ObservableObject {
    @Published var project = CapProject()
    @Published var playhead = 0.0
    @Published var selectedClipID: UUID? = nil
    @Published var selectedOverlayID: UUID? = nil
    @Published var status = ""
    @Published var savedProjects: [SavedProjectInfo] = []
    /// TTS render in flight. Lives on the store, not the Text
    /// sheet: switching tools recreates the sheet, which reset
    /// its @State guard and let a second Generate stack a
    /// duplicate voiceover while the first was still rendering.
    @Published var isGeneratingTTS = false
    /// Same sheet-recreation trap for the other async sheet jobs:
    /// auto captions and script-to-video kept their busy flag in
    /// @State, so dismissing and reopening the tool reset it and
    /// a second run raced the first (duplicate scenes/voice, two
    /// recognizers replacing each other's captions). The script
    /// draft lives here too, so switching tools mid-build does
    /// not wipe the text being built from.
    @Published var isGeneratingCaptions = false
    @Published var isBuildingScript = false
    @Published var scriptDraft = ""
    private var projectGeneration = 0
    /// Token async sheet work captures so it can bail if the project
    /// changed while it was rendering/recognizing.
    var generationToken: Int { projectGeneration }
    private var lastSavedData: Data? = nil
    private var saveFailed = false
    /// Project whose saved file the user deleted while it was open:
    /// auto-archive must not resurrect it on the next switch.
    private var deletedSavedID: UUID? = nil

    private var undoStack: [CapProject] = []
    private var redoStack: [CapProject] = []
    /// Snapshot taken when a slider drag starts. Sliders wrote
    /// straight into the project with no undo entry at all: undo
    /// jumped past the drag reverting the previous edit too, and
    /// redo after a drag silently overwrote it.
    private var continuousEditSnapshot: CapProject? = nil
    func beginContinuousEdit() {
        if continuousEditSnapshot == nil {
            continuousEditSnapshot = project
        }
    }
    func endContinuousEdit() {
        guard let snapshot = continuousEditSnapshot else { return }
        continuousEditSnapshot = nil
        guard snapshot != project else { return }
        undoStack.append(snapshot)
        if undoStack.count > 60 { undoStack.removeFirst() }
        redoStack.removeAll()
        save()
    }
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    let docs: URL
    let mediaDir: URL
    init() {
        docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        mediaDir = docs.appendingPathComponent("media", isDirectory: true)
        try? FileManager.default.createDirectory(at: mediaDir, withIntermediateDirectories: true)
        load()
        refreshSaved()
    }

    func mediaURL(_ fileName: String) -> URL { mediaDir.appendingPathComponent(fileName) }

    // MARK: Persistence
    // Saved projects live in saved-<project id>.json so two edits with
    // the same name never overwrite each other, and autosave writes
    // through to the project's own saved file so the home list never
    // shows a stale copy. Legacy saved-<name>.json files still open
    // and migrate to the id filename on first open.
    private var projectURL: URL { docs.appendingPathComponent("project.json") }
    private func savedURL(for project: CapProject) -> URL {
        docs.appendingPathComponent("saved-\(project.id.uuidString).json")
    }
    func save() {
        guard let data = try? JSONEncoder().encode(project) else {
            if !saveFailed { status = "Autosave failed — keep the app open" }
            saveFailed = true
            return
        }
        if data == lastSavedData { return }
        do {
            try data.write(to: projectURL, options: .atomic)
            let saved = savedURL(for: project)
            if FileManager.default.fileExists(atPath: saved.path) {
                try data.write(to: saved, options: .atomic)
            }
            lastSavedData = data
            saveFailed = false
        } catch {
            if !saveFailed {
                status = "Autosave failed: \(error.localizedDescription)"
            }
            saveFailed = true
        }
    }
    func load() {
        guard FileManager.default.fileExists(atPath: projectURL.path) else { return }
        if let data = try? Data(contentsOf: projectURL),
           var p = try? JSONDecoder().decode(CapProject.self, from: data) {
            p.sanitize()
            project = p
            // Marking the sanitized bytes as saved left the broken
            // on-disk form in place forever (next save() early-
            // returned); persist the cleaned project instead.
            lastSavedData = (try? JSONEncoder().encode(p)) == data
                ? data : nil
            if lastSavedData == nil { save() }
        } else {
            // Never silently overwrite an unreadable project: keep it
            // aside so the edit is recoverable.
            let backup = docs.appendingPathComponent(
                "project-corrupt-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: projectURL, to: backup)
            status = "Saved project could not be read — kept a backup copy"
        }
    }
    /// Write the current project to its own saved file (explicit save,
    /// or auto-archive before switching away so work is never lost).
    @discardableResult
    func saveNamed() -> Bool {
        do {
            let data = try JSONEncoder().encode(project)
            try data.write(to: savedURL(for: project), options: .atomic)
            try data.write(to: projectURL, options: .atomic)
            lastSavedData = data
            deletedSavedID = nil
            refreshSaved()
            status = "Project saved"
            return true
        } catch {
            status = "Save failed: \(error.localizedDescription)"
            return false
        }
    }
    /// False when archiving failed: callers must NOT switch away,
    /// or the current edit is overwritten with no copy left.
    private func archiveCurrent() -> Bool {
        guard project.hasContent, project.id != deletedSavedID else {
            return true
        }
        do {
            let data = try JSONEncoder().encode(project)
            try data.write(to: savedURL(for: project), options: .atomic)
            return true
        } catch {
            status = "Could not save current project: \(error.localizedDescription)"
            return false
        }
    }
    func refreshSaved() {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: docs.path)) ?? []
        savedProjects = files
            .filter { $0.hasPrefix("saved-") && $0.hasSuffix(".json") }
            .map { file -> SavedProjectInfo in
                let url = docs.appendingPathComponent(file)
                let modified = (try? FileManager.default
                    .attributesOfItem(atPath: url.path))?[.modificationDate]
                    as? Date ?? .distantPast
                var name = String(file.dropFirst(6).dropLast(5))
                var detail = "Saved project"
                if let data = try? Data(contentsOf: url),
                   let p = try? JSONDecoder().decode(CapProject.self, from: data) {
                    if !p.name.isEmpty { name = p.name }
                    let secs = Int(min(max(p.duration, 0), 359999))
                    detail = "\(p.clips.count) clips · \(secs / 60):"
                        + String(format: "%02d", secs % 60)
                        + " · \(p.ratio.rawValue)"
                } else {
                    detail = "Unreadable saved project"
                }
                return SavedProjectInfo(fileName: file, name: name,
                                        modified: modified, detail: detail)
            }
            .sorted { $0.modified > $1.modified }
    }
    @discardableResult
    func openSaved(_ info: SavedProjectInfo) -> Bool {
        let url = docs.appendingPathComponent(info.fileName)
        guard let data = try? Data(contentsOf: url),
              var p = try? JSONDecoder().decode(CapProject.self, from: data)
        else {
            status = "Could not open \(info.name) — file unreadable"
            return false
        }
        p.sanitize()
        if p.id == project.id {
            status = "Already editing \(p.name)"
            return true
        }
        guard archiveCurrent() else { return false }
        // Undo must not cross project boundaries: undoing past a
        // switch then editing cleared redo and destroyed the new
        // project. The outgoing edit is archived above instead.
        undoStack.removeAll(); redoStack.removeAll()
        project = p
        projectGeneration += 1
        playhead = 0; selectedClipID = nil; selectedOverlayID = nil
        lastSavedData = nil
        // Migrate legacy name-based file to the id filename.
        let target = savedURL(for: p)
        if url != target {
            // Write the replacement BEFORE deleting the legacy file:
            // delete-then-failed-write lost the saved copy for good.
            if (try? data.write(to: target, options: .atomic)) != nil {
                try? FileManager.default.removeItem(at: url)
            }
            refreshSaved()
        }
        save()
        status = "Opened \(p.name)"
        return true
    }
    func deleteSaved(_ info: SavedProjectInfo) {
        let url = docs.appendingPathComponent(info.fileName)
        // A legacy saved-<name>.json can still belong to the open
        // project; checking only the id filename let auto-archive
        // resurrect a copy the user just deleted.
        let deletedID = (try? Data(contentsOf: url)).flatMap {
            try? JSONDecoder().decode(CapProject.self, from: $0)
        }?.id
        try? FileManager.default.removeItem(at: url)
        guard !FileManager.default.fileExists(atPath: url.path) else {
            status = "Could not delete \(info.name)"; return
        }
        if deletedID == project.id
            || info.fileName == "saved-\(project.id.uuidString).json" {
            deletedSavedID = project.id
        }
        refreshSaved()
        status = "Deleted \(info.name)"
    }
    /// Rename the open project (home ellipsis menu). Blank names
    /// are rejected instead of saving an unnamed row.
    func renameCurrent(_ rawName: String) {
        guard let name = normalizedProjectName(rawName) else {
            status = "Name can't be empty"; return
        }
        guard name != project.name else { return }
        pushUndo()
        project.name = name
        save(); refreshSaved(); status = "Renamed to \(name)"
    }
    func renameSaved(_ info: SavedProjectInfo, to rawName: String) {
        guard let name = normalizedProjectName(rawName) else {
            status = "Name can't be empty"; return
        }
        let url = docs.appendingPathComponent(info.fileName)
        guard let data = try? Data(contentsOf: url),
              var p = try? JSONDecoder().decode(CapProject.self, from: data)
        else { status = "Could not rename \(info.name)"; return }
        p.sanitize()
        // Same name: rewriting the file only bumped its modified
        // date and reordered the home list for a no-op rename.
        guard name != p.name else {
            status = "Already named \(name)"; return
        }
        p.name = name
        do {
            try JSONEncoder().encode(p).write(to: url, options: .atomic)
            if p.id == project.id { project.name = name; save() }
            refreshSaved(); status = "Renamed to \(name)"
        } catch {
            status = "Rename failed: \(error.localizedDescription)"
        }
    }
    func duplicateSaved(_ info: SavedProjectInfo) {
        let url = docs.appendingPathComponent(info.fileName)
        guard let data = try? Data(contentsOf: url),
              var p = try? JSONDecoder().decode(CapProject.self, from: data)
        else { status = "Could not duplicate \(info.name)"; return }
        p.sanitize()
        p.id = UUID()
        p.name = duplicatedProjectName(p.name)
        do {
            let encoded = try JSONEncoder().encode(p)
            try encoded.write(to: savedURL(for: p), options: .atomic)
            refreshSaved()
            status = "Duplicated \(info.name)"
        } catch {
            status = "Duplicate failed: \(error.localizedDescription)"
        }
    }
    /// Duplicate the open project from the home row. This used to
    /// saveNamed() first, which resurrected a saved file the user
    /// had deliberately deleted (and cleared that protection) as a
    /// side effect of making a copy.
    func duplicateCurrent() {
        guard project.hasContent else {
            status = "Nothing to duplicate yet"; return
        }
        var p = project
        p.sanitize()
        p.id = UUID()
        p.name = duplicatedProjectName(p.name)
        do {
            try JSONEncoder().encode(p)
                .write(to: savedURL(for: p), options: .atomic)
            refreshSaved()
            status = "Duplicated \(project.name)"
        } catch {
            status = "Duplicate failed: \(error.localizedDescription)"
        }
    }
    @discardableResult
    func newProject() -> Bool {
        guard archiveCurrent() else { return false }
        undoStack.removeAll(); redoStack.removeAll()
        project = CapProject()
        projectGeneration += 1
        playhead = 0; selectedClipID = nil; selectedOverlayID = nil
        lastSavedData = nil
        save(); refreshSaved(); status = "New project"
        return true
    }

    // MARK: Undo
    func pushUndo() {
        undoStack.append(project)
        if undoStack.count > 60 { undoStack.removeFirst() }
        redoStack.removeAll()
    }
    func undo() {
        guard let p = undoStack.popLast() else { return }
        redoStack.append(project); project = p
        projectGeneration += 1
        clampAfterProjectChange(); save()
    }
    func redo() {
        guard let p = redoStack.popLast() else { return }
        undoStack.append(project); project = p
        projectGeneration += 1
        clampAfterProjectChange(); save()
    }
    private func clampAfterProjectChange() {
        playhead = min(max(playhead, 0), project.duration)
        if let id = selectedClipID,
           !project.clips.contains(where: { $0.id == id }),
           !project.overlayClips.contains(where: { $0.id == id }) {
            selectedClipID = nil
        }
        if let id = selectedOverlayID,
           !project.overlays.contains(where: { $0.id == id }) {
            selectedOverlayID = nil
        }
    }
    func mutate(_ change: (inout CapProject) -> Void) {
        // No-op taps (same ratio/fps/color) must not push an undo
        // snapshot and clear redo for a change that never happens.
        var copy = project
        change(&copy)
        guard copy != project else { return }
        pushUndo(); project = copy; save()
    }
    /// Continuous controls (color picker drag): apply + autosave
    /// without an undo snapshot per intermediate value, like the
    /// sliders.
    func mutateContinuous(_ change: (inout CapProject) -> Void) {
        let before = project
        change(&project)
        if project != before { redoStack.removeAll() }
        save()
    }

    var selectedClip: Clip? { project.clips.first { $0.id == selectedClipID } ?? project.overlayClips.first { $0.id == selectedClipID } }
    var selectedOverlay: Overlay? { project.overlays.first { $0.id == selectedOverlayID } }
    func updateClip(_ change: (inout Clip) -> Void) {
        guard let id = selectedClipID else { return }
        let before = project
        if let i = project.clips.firstIndex(where: { $0.id == id }) {
            change(&project.clips[i])
        } else if let i = project.overlayClips.firstIndex(where: { $0.id == id }) {
            change(&project.overlayClips[i])
        } else { return }
        if project != before { redoStack.removeAll() }
        // Trim/speed sliders can shrink the project under the
        // playhead, leaving it past the end.
        playhead = min(max(playhead, 0), project.duration)
        save()
    }
    func updateClipDiscrete(_ change: (inout Clip) -> Void) {
        // A discrete tap with nothing selected — or one that sets
        // the value already set (re-tapping an effect chip) — must
        // not push an undo snapshot and clear redo for a change
        // that never happens.
        guard let before = selectedClip else { return }
        var after = before; change(&after)
        guard after != before else { return }
        pushUndo(); updateClip(change)
    }
    func updateOverlay(_ change: (inout Overlay) -> Void) {
        guard let id = selectedOverlayID,
              let i = project.overlays.firstIndex(where: { $0.id == id }) else { return }
        let beforeOverlayProject = project
        change(&project.overlays[i])
        // Keep the overlay inside the project: Start/Duration sliders
        // are independent and could schedule text past the end.
        project.overlays[i].start = max(0, project.overlays[i].start)
        project.overlays[i].duration = max(0.1, project.overlays[i].duration)
        if project.duration > 0 {
            project.overlays[i].start = min(project.overlays[i].start,
                                            max(0, project.duration - 0.1))
            project.overlays[i].duration = min(
                project.overlays[i].duration,
                max(0.1, project.duration - project.overlays[i].start))
        }
        if project != beforeOverlayProject { redoStack.removeAll() }
        save()
    }
    func updateOverlayDiscrete(_ change: (inout Overlay) -> Void) {
        guard let before = selectedOverlay else { return }
        var after = before; change(&after)
        guard after != before else { return }
        pushUndo(); updateOverlay(change)
    }

    // MARK: Import
    func copyIntoMedia(_ url: URL) throws -> String {
        let ext = url.pathExtension.isEmpty ? "mov" : url.pathExtension
        let name = UUID().uuidString + "." + ext
        let dest = mediaURL(name)
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        try FileManager.default.copyItem(at: url, to: dest)
        return name
    }
    /// A failed import's copied file belongs to nothing: delete
    /// it instead of orphaning it in media/ forever (every
    /// rejected pick used to leak a full copy). Never touches a
    /// file the current project still references.
    func discardUnreferencedMedia(_ fileName: String) {
        let referenced = project.clips.contains { $0.fileName == fileName }
            || project.overlayClips.contains { $0.fileName == fileName }
            || project.music?.fileName == fileName
            || project.voice?.fileName == fileName
            || project.audioClips.contains { $0.fileName == fileName }
        if !referenced {
            try? FileManager.default.removeItem(at: mediaURL(fileName))
        }
    }
    @discardableResult
    func addClip(fileName: String, name: String, isImage: Bool,
                 pushUndoSnapshot: Bool = true) async -> Bool {
        let generation = projectGeneration
        var dur = isImage ? 30.0 : 3.0
        if isImage {
            guard UIImage(contentsOfFile: mediaURL(fileName).path) != nil else {
                discardUnreferencedMedia(fileName)
                status = "Could not read that image"; return false
            }
        } else {
            // Reject corrupt/unsupported/audio-only files instead of
            // adding a fake 3s black clip reported as success.
            let asset = AVURLAsset(url: mediaURL(fileName))
            guard !asset.tracks(withMediaType: .video).isEmpty,
                  let d = try? await asset.load(.duration),
                  d.seconds.isFinite, d.seconds > 0 else {
                discardUnreferencedMedia(fileName)
                status = "Could not read that video"; return false
            }
            dur = d.seconds
        }
        guard generation == projectGeneration else {
            discardUnreferencedMedia(fileName)
            status = "Import cancelled — project changed"; return false
        }
        if pushUndoSnapshot { pushUndo() }
        var clip = Clip(fileName: fileName, name: name, isImage: isImage, sourceDuration: dur)
        if isImage { clip.trimEnd = 3 }
        project.clips.append(clip)
        selectedClipID = clip.id; selectedOverlayID = nil
        save(); status = "Added \(name)"
        return true
    }
    @discardableResult
    /// Add audio to the music/voice slot. With `stack` it always
    /// lands as an extra stacked clip; with `stackIfOccupied` it
    /// stacks instead of replacing an existing track (second
    /// import / voiceover / TTS no longer destroys the first).
    func setMusic(fileName: String, name: String, voice: Bool = false,
                  start: Double? = nil, stack: Bool = false,
                  stackIfOccupied: Bool = false,
                  pushUndoSnapshot: Bool = true) async -> Bool {
        let generation = projectGeneration
        let asset = AVURLAsset(url: mediaURL(fileName))
        guard !asset.tracks(withMediaType: .audio).isEmpty,
              let d = try? await asset.load(.duration),
              d.seconds.isFinite, d.seconds > 0 else {
            // Do not replace existing music with an unreadable file.
            discardUnreferencedMedia(fileName)
            status = "Could not read that audio"; return false
        }
        let dur = d.seconds
        guard generation == projectGeneration else {
            discardUnreferencedMedia(fileName)
            status = "Import cancelled — project changed"; return false
        }
        if pushUndoSnapshot { pushUndo() }
        var track = AudioTrack(fileName: fileName, name: name, sourceDuration: dur)
        track.isVoice = voice
        if let start {
            // Clamp inside the project: at/past the end the exporter
            // drops the track, so "added" would be inaudible.
            track.start = project.duration > 0
                ? min(max(0, start), max(0, project.duration - 0.1))
                : max(0, start)
        }
        let replaced = voice ? project.voice : project.music
        // A track running past the project end is cut there in
        // preview/export; say so instead of a plain "added" for
        // a voiceover whose ending will never be heard.
        let pastEnd = project.duration > 0
            && track.start + dur > project.duration + 0.05
            ? " — runs past the project end, the rest is cut" : ""
        if stack || (stackIfOccupied && replaced != nil) {
            project.audioClips.append(track)
            save()
            status = "\(name) added as extra audio\(pastEnd)"
            return true
        }
        if voice { project.voice = track } else { project.music = track }
        save()
        status = (replaced.map { "\(name) replaced \($0.name) (undo to restore)" }
            ?? (voice ? "\(name) added" : "Music added: \(name)")) + pastEnd
        return true
    }

    // MARK: Clip ops
    func splitSelected() {
        guard let clip = selectedClip,
              let idx = project.clips.firstIndex(where: { $0.id == clip.id }) else {
            status = "Select a main clip to split"; return
        }
        let start = project.clipStart(idx)
        let local = playhead - start
        guard local > 0.15, local < clip.duration - 0.15 else {
            status = "Move playhead inside the clip to split"; return
        }
        // splitClipPieces keeps each half's exact timeline span
        // (curve-speed average speed, fades/animation/transition
        // ownership, keyframe boundary continuity).
        let pieces = splitClipPieces(clip, atLocalPoints: [local])
        guard pieces.count == 2 else { return }
        pushUndo()
        project.clips[idx] = pieces[0]
        project.clips.insert(pieces[1], at: idx + 1)
        selectedClipID = pieces[1].id
        save(); status = "Split"
    }
    /// Merge the selected main clip with the next one when they are
    /// two halves of the same source with matching settings (the
    /// inverse of Split). Says why when they cannot merge.
    func mergeSelectedWithNext() {
        guard let clip = selectedClip,
              let idx = project.clips.firstIndex(where: { $0.id == clip.id }) else {
            status = "Select a main clip to merge"; return
        }
        guard idx + 1 < project.clips.count else {
            status = "No clip after this one to merge"; return
        }
        let next = project.clips[idx + 1]
        guard let merged = mergedClip(clip, next) else {
            if clip.transition != .none {
                status = "Remove the transition between them to merge"
            } else if clip.fileName != next.fileName {
                status = "Merge needs two clips from the same source"
            } else {
                status = "Clips must touch in the source with matching speed and look to merge"
            }
            return
        }
        pushUndo()
        project.clips[idx] = merged
        project.clips.remove(at: idx + 1)
        selectedClipID = merged.id
        playhead = min(max(playhead, 0), project.duration)
        save(); status = "Merged"
    }
    func duplicateSelected() {
        // Overlays (text/sticker/shape/caption) duplicate too; the
        // Edit sheet's Duplicate button silently did nothing on them.
        if let overlay = selectedOverlay {
            pushUndo()
            let copy = duplicatedOverlay(overlay,
                                         projectDuration: project.duration)
            project.overlays.append(copy)
            selectedOverlayID = copy.id; selectedClipID = nil
            save(); status = "Duplicated"
            return
        }
        guard let clip = selectedClip,
              project.clips.contains(where: { $0.id == clip.id })
                || project.overlayClips.contains(where: { $0.id == clip.id })
        else { status = "Select something to duplicate"; return }
        pushUndo()
        var copy = clip; copy.id = UUID(); copy.name += " copy"
        if let idx = project.clips.firstIndex(where: { $0.id == clip.id }) {
            project.clips.insert(copy, at: idx + 1)
        } else if project.overlayClips.contains(where: { $0.id == clip.id }) {
            copy.startTime = min(clip.startTime + clip.duration,
                                 max(0, project.duration - 0.5))
            project.overlayClips.append(copy)
        }
        selectedClipID = copy.id; save(); status = "Duplicated"
    }
    func deleteSelected() {
        // A stale selection (caption replaced/deleted under it)
        // used to push undo, clear redo, remove nothing and still
        // report "Deleted".
        let clipExists = selectedClipID.map { id in
            project.clips.contains { $0.id == id }
                || project.overlayClips.contains { $0.id == id }
        } ?? false
        let overlayExists = selectedOverlayID.map { id in
            project.overlays.contains { $0.id == id }
        } ?? false
        guard clipExists || overlayExists else {
            selectedClipID = nil; selectedOverlayID = nil
            status = "Select something to delete"; return
        }
        pushUndo()
        if clipExists, let id = selectedClipID {
            project.clips.removeAll { $0.id == id }
            project.overlayClips.removeAll { $0.id == id }
        }
        if overlayExists, let id = selectedOverlayID {
            project.overlays.removeAll { $0.id == id }
        }
        selectedClipID = nil; selectedOverlayID = nil
        clampAfterProjectChange()
        save(); status = "Deleted"
    }
    func moveSelectedClip(by offset: Int) {
        guard let id = selectedClipID,
              let idx = project.clips.firstIndex(where: { $0.id == id }) else {
            status = "Move works on main-track clips"; return
        }
        let target = idx + offset
        guard project.clips.indices.contains(target) else {
            status = offset < 0 ? "Already at the start"
                                : "Already at the end"
            return
        }
        pushUndo()
        project.clips.swapAt(idx, target); save()
    }
    // MARK: Timeline drags (caller pushes undo once at drag start;
    // these apply per-frame without flooding the undo stack)
    func replaceClip(_ clip: Clip) {
        if let i = project.clips.firstIndex(where: { $0.id == clip.id }) {
            project.clips[i] = clip
        } else if let i = project.overlayClips.firstIndex(where: { $0.id == clip.id }) {
            project.overlayClips[i] = clip
        } else { return }
        playhead = min(max(playhead, 0), project.duration)
        // No save per drag frame (disk write each); caller saves on end.
    }
    func replaceOverlay(_ overlay: Overlay) {
        guard let i = project.overlays.firstIndex(where: { $0.id == overlay.id })
        else { return }
        project.overlays[i] = overlay
        playhead = min(max(playhead, 0), project.duration)
    }
    func replaceAudio(voice: Bool, _ track: AudioTrack) {
        if voice { project.voice = track } else { project.music = track }
    }
    func replaceAudioClip(_ track: AudioTrack) {
        guard let i = project.audioClips.firstIndex(
            where: { $0.id == track.id }) else { return }
        project.audioClips[i] = track
    }
    /// Live reorder during a drag: move without pushing undo.
    func moveClip(id: UUID, toIndex target: Int) {
        guard let from = project.clips.firstIndex(where: { $0.id == id })
        else { return }
        let clamped = min(max(target, 0), project.clips.count - 1)
        guard clamped != from else { return }
        let clip = project.clips.remove(at: from)
        project.clips.insert(clip, at: clamped)
    }
    func applyToAllClips(_ change: (inout Clip) -> Void) {
        guard !project.clips.isEmpty || !project.overlayClips.isEmpty
        else { status = "Add a clip first"; return }
        var copy = project
        for i in copy.clips.indices { change(&copy.clips[i]) }
        // "All clips" includes PiP overlay clips; previously applying
        // from a selected overlay changed only the main track.
        for i in copy.overlayClips.indices {
            change(&copy.overlayClips[i])
        }
        guard copy != project else {
            status = "Already applied to all clips"; return
        }
        pushUndo(); project = copy
        save(); status = "Applied to all clips"
    }

    /// Transition on every main-track cut. The last clip has no next
    /// clip and PiP overlay clips have no cuts, so neither gets one
    /// (apply-to-all previously stamped both, where it did nothing).
    func applyTransitionToAllCuts(kind: TransitionKind, duration: Double) {
        guard project.clips.count > 1 else {
            status = "Add another clip for a transition"; return
        }
        guard project.clips.dropLast().contains(where: {
            $0.transition != kind || $0.transitionDuration != duration
        }) else { status = "Already on all cuts"; return }
        pushUndo()
        for i in project.clips.indices.dropLast() {
            project.clips[i].transition = kind
            project.clips[i].transitionDuration = duration
        }
        save()
        status = "Transition applied to all cuts"
    }

    @discardableResult
    func addOverlayClip(fileName: String, name: String, isImage: Bool,
                        pushUndoSnapshot: Bool = true) async -> Bool {
        let generation = projectGeneration
        var dur = isImage ? 30.0 : 3.0
        if isImage {
            guard UIImage(contentsOfFile: mediaURL(fileName).path) != nil else {
                discardUnreferencedMedia(fileName)
                status = "Could not read that image"; return false
            }
        } else {
            let asset = AVURLAsset(url: mediaURL(fileName))
            guard !asset.tracks(withMediaType: .video).isEmpty,
                  let d = try? await asset.load(.duration),
                  d.seconds.isFinite, d.seconds > 0 else {
                discardUnreferencedMedia(fileName)
                status = "Could not read that video"; return false
            }
            dur = d.seconds
        }
        guard generation == projectGeneration else {
            discardUnreferencedMedia(fileName)
            status = "Import cancelled — project changed"; return false
        }
        if pushUndoSnapshot { pushUndo() }
        var clip = Clip(fileName: fileName, name: name, isImage: isImage, sourceDuration: dur)
        if isImage { clip.trimEnd = 3 }
        clip.startTime = min(playhead, max(0, project.duration - 0.5))
        clip.scale = 0.45; clip.posX = 0.72; clip.posY = 0.28
        project.overlayClips.append(clip)
        selectedClipID = clip.id; selectedOverlayID = nil
        save(); status = "Overlay added — drag sliders in Edit"
        return true
    }

    // MARK: Overlays
    @discardableResult
    func addOverlay(_ overlay: Overlay) -> Overlay {
        pushUndo()
        var o = overlay
        o.start = min(playhead, max(0, project.duration - 0.5))
        if project.duration > 0 {
            o.duration = min(o.duration, max(0.5, project.duration - o.start))
        }
        project.overlays.append(o)
        selectedOverlayID = o.id; selectedClipID = nil
        save()
        return o
    }
    func addText(style: TextStylePreset? = nil) {
        var o = Overlay(kind: .text, text: "Text", start: playhead, duration: 2, y: 0.5)
        if let s = style {
            o.fontName = s.fontName; o.colorHex = s.colorHex
            o.strokeHex = s.strokeHex; o.strokeWidth = s.strokeWidth
            o.backgroundHex = s.backgroundHex; o.animationIn = s.animationIn
            o.text = s.name == "Caption" ? "Your caption" : "Text"
            if s.name == "Caption" { o.y = 0.82; o.fontSize = 52 }
        }
        addOverlay(o); status = "Text added — edit it below"
    }
    func addCaptions(_ lines: [(start: Double, end: Double, text: String)]) {
        guard !lines.isEmpty else { status = "No speech found"; return }
        // Clamp to the project, cap each line at the next line's start
        // (min-duration used to stack two captions), drop out-of-range.
        let sorted = lines.sorted { $0.start < $1.start }
        var kept: [(start: Double, end: Double, text: String)] = []
        for (i, line) in sorted.enumerated() {
            let start = max(0, line.start)
            var end = max(line.end, start + 0.4)
            if i + 1 < sorted.count { end = min(end, sorted[i + 1].start) }
            if project.duration > 0 { end = min(end, project.duration) }
            guard start < end,
                  project.duration <= 0 || start < project.duration,
                  !line.text.trimmingCharacters(in: .whitespaces).isEmpty
            else { continue }
            kept.append((start, end, line.text))
        }
        guard !kept.isEmpty else {
            status = "Speech was outside the project range"; return
        }
        pushUndo()
        // Replace previous captions instead of stacking a second set.
        project.overlays.removeAll { $0.kind == .caption }
        for line in kept {
            var o = Overlay(kind: .caption, text: line.text,
                            start: line.start,
                            duration: max(0.1, line.end - line.start), y: 0.82)
            o.fontName = "Bold"; o.fontSize = 52
            o.backgroundHex = "#000000"; o.strokeWidth = 0
            project.overlays.append(o)
        }
        clampAfterProjectChange()
        save(); status = "\(kept.count) captions added"
    }
    /// Import an SRT/WebVTT file's text, replacing existing captions
    /// (same path as auto captions, so clamping/undo behave alike).
    /// Karaoke carries over if the replaced captions had it on.
    func importCaptions(fromText text: String) {
        let lines = parseCaptions(text)
        guard !lines.isEmpty else {
            status = "No captions found in that file"; return
        }
        if project.duration > 0, lines[0].start >= project.duration {
            status = "Those captions start past the end of this project"
            return
        }
        let wasKaraoke = project.overlays.contains {
            $0.kind == .caption && $0.karaoke
        }
        addCaptions(lines)
        let count = project.overlays.filter { $0.kind == .caption }.count
        guard count > 0 else { return }  // addCaptions set the status
        if wasKaraoke {
            for i in project.overlays.indices
            where project.overlays[i].kind == .caption {
                project.overlays[i].karaoke = true
            }
            save()
        }
        status = "Imported \(count) captions"
    }
    /// Current captions as export lines, sorted by start.
    var captionLines: [CaptionLine] {
        normalizedCaptionLines(project.overlays
            .filter { $0.kind == .caption }
            .map { (start: $0.start, end: $0.end, text: $0.text) })
    }
    /// SRT export text, or nil when there are no captions.
    func exportSRT() -> String? {
        let lines = captionLines
        return lines.isEmpty ? nil : formatSRT(lines)
    }
    /// WebVTT export text, or nil when there are no captions.
    func exportVTT() -> String? {
        let lines = captionLines
        return lines.isEmpty ? nil : formatVTT(lines)
    }
    /// Karaoke word-highlight on/off for every caption.
    func setKaraokeForAllCaptions(_ on: Bool) {
        guard project.overlays.contains(where: { $0.kind == .caption })
        else { status = "No captions yet"; return }
        guard project.overlays.contains(where: {
            $0.kind == .caption && $0.karaoke != on
        }) else {
            status = on ? "Karaoke already on" : "Karaoke already off"
            return
        }
        pushUndo()
        for i in project.overlays.indices
        where project.overlays[i].kind == .caption {
            project.overlays[i].karaoke = on
        }
        save(); status = on ? "Karaoke captions on" : "Karaoke captions off"
    }
    /// Highlight-restyle every caption. With none (or all already
    /// styled) this used to push an undo snapshot, clear redo and
    /// still report "Captions restyled".
    func restyleAllCaptions() {
        let captions = project.overlays.filter { $0.kind == .caption }
        guard !captions.isEmpty else {
            status = "No captions to restyle"; return
        }
        guard captions.contains(where: {
            $0.backgroundHex != "#FFEB3B" || $0.colorHex != "#000000"
                || $0.fontName != "Heavy"
        }) else { status = "Captions already highlighted"; return }
        pushUndo()
        for i in project.overlays.indices
        where project.overlays[i].kind == .caption {
            project.overlays[i].backgroundHex = "#FFEB3B"
            project.overlays[i].colorHex = "#000000"
            project.overlays[i].fontName = "Heavy"
        }
        save(); status = "Captions restyled"
    }
    func deleteAllCaptions() {
        guard project.overlays.contains(where: { $0.kind == .caption }) else {
            status = "No captions to delete"; return
        }
        pushUndo()
        project.overlays.removeAll { $0.kind == .caption }
        clampAfterProjectChange()
        save(); status = "Captions deleted"
    }
    /// Style chip: restyle the selected text/caption if there is one,
    /// otherwise add new text in that style.
    func applyTextStyle(_ style: TextStylePreset) {
        if let o = selectedOverlay, o.kind == .text || o.kind == .caption {
            updateOverlayDiscrete {
                $0.fontName = style.fontName; $0.colorHex = style.colorHex
                $0.strokeHex = style.strokeHex; $0.strokeWidth = style.strokeWidth
                $0.backgroundHex = style.backgroundHex
                $0.animationIn = style.animationIn
            }
            status = "Style applied: \(style.name)"
        } else {
            addText(style: style)
        }
    }
    // MARK: Keyframes
    /// Playhead position inside the selected clip (main or PiP),
    /// clamped to the clip, for keyframe-aware transform sliders.
    private func selectedClipLocalTime() -> Double? {
        guard let clip = selectedClip else { return nil }
        if let idx = project.clips.firstIndex(where: { $0.id == clip.id }) {
            return min(max(playhead - project.clipStart(idx), 0), clip.duration)
        }
        return min(max(playhead - clip.startTime, 0), clip.duration)
    }
    /// Slider read: the value actually on screen at the playhead
    /// (keyframe-interpolated), not the ignored base value.
    func clipTransformValue(_ field: TransformField) -> Double {
        guard let clip = selectedClip,
              let local = selectedClipLocalTime() else {
            switch field {
            case .x, .y: return 0.5
            case .scale, .opacity: return 1
            case .rotation: return 0
            }
        }
        return clip.transformValue(field, atLocal: local)
    }
    func setClipTransformValue(_ field: TransformField, _ value: Double) {
        guard let local = selectedClipLocalTime() else { return }
        updateClip { $0.setTransformValue(field, value, atLocal: local) }
    }
    func overlayTransformValue(_ field: TransformField) -> Double {
        guard let o = selectedOverlay else {
            switch field {
            case .x, .y: return 0.5
            case .scale, .opacity: return 1
            case .rotation: return 0
            }
        }
        let local = min(max(playhead - o.start, 0), o.duration)
        return o.transformValue(field, atLocal: local)
    }
    func setOverlayTransformValue(_ field: TransformField, _ value: Double) {
        guard let o = selectedOverlay else { return }
        let local = min(max(playhead - o.start, 0), o.duration)
        updateOverlay { $0.setTransformValue(field, value, atLocal: local) }
    }
    /// Timeline span of the selected clip/overlay for keyframing.
    /// lead/trail are the transition overlaps: the clip is on
    /// screen (local time clamped to its edge) during them.
    private func selectedKeyframeItem()
        -> (start: Double, duration: Double, lead: Double, trail: Double)? {
        if let clip = selectedClip,
           let idx = project.clips.firstIndex(where: { $0.id == clip.id }) {
            return (project.clipStart(idx), clip.duration,
                    idx > 0 ? project.overlap(after: idx - 1) : 0,
                    project.overlap(after: idx))
        }
        if let clip = selectedClip {
            return (clip.startTime, clip.duration, 0, 0)
        }
        if let o = selectedOverlay {
            return (o.start, o.duration, 0, 0)
        }
        return nil
    }
    var keyframeItemRange: (start: Double, end: Double)? {
        selectedKeyframeItem().map { ($0.start, $0.start + $0.duration) }
    }
    /// False when the playhead is outside the selected item:
    /// keyframe writes clamp to the item's edge there, so Add and
    /// the sliders silently edited the first/last keyframe while
    /// the item was not even on screen.
    var playheadInsideKeyframeItem: Bool {
        guard let item = selectedKeyframeItem() else { return false }
        return playhead >= item.start - item.lead - 0.001
            && playhead <= item.start + item.duration + item.trail + 0.001
    }
    func addKeyframe() {
        guard let item = selectedKeyframeItem() else {
            status = "Select a clip or overlay first"; return
        }
        guard playheadInsideKeyframeItem else {
            status = "Move the playhead inside it to add a keyframe"
            return
        }
        let local = min(max(playhead - item.start, 0), item.duration)
        // Interpolated, not base: adding a 2nd keyframe used to
        // snap the item back to its base transform. Upsert on a
        // copy first: an identical keyframe already there is a
        // no-op and must not push undo / clear redo.
        func upserted(_ kfs: [Keyframe],
                      _ cur: (x: Double, y: Double, scale: Double,
                              rotation: Double, opacity: Double))
            -> [Keyframe]? {
            var copy = kfs
            return upsertKeyframe(&copy, at: local, x: cur.x, y: cur.y,
                                  scale: cur.scale, rotation: cur.rotation,
                                  opacity: cur.opacity) ? copy : nil
        }
        if let clip = selectedClip,
           let idx = project.clips.firstIndex(where: { $0.id == clip.id }) {
            guard let kfs = upserted(clip.keyframes,
                                     clip.transform(atLocal: local)) else {
                status = "Keyframe already there"; return
            }
            pushUndo(); project.clips[idx].keyframes = kfs
        } else if let clip = selectedClip,
                  let idx = project.overlayClips.firstIndex(
                    where: { $0.id == clip.id }) {
            guard let kfs = upserted(clip.keyframes,
                                     clip.transform(atLocal: local)) else {
                status = "Keyframe already there"; return
            }
            pushUndo(); project.overlayClips[idx].keyframes = kfs
        } else if let o = selectedOverlay,
                  let idx = project.overlays.firstIndex(
                    where: { $0.id == o.id }) {
            guard let kfs = upserted(o.keyframes,
                                     o.transform(atLocal: local)) else {
                status = "Keyframe already there"; return
            }
            pushUndo(); project.overlays[idx].keyframes = kfs
        } else {
            status = "Select a clip or overlay first"; return
        }
        save()
        status = "Keyframe added — move playhead, adjust values, add another"
    }
    /// Remove the keyframe at (within 0.15s of) the playhead: the
    /// sheet only had Clear-all, so one mistaken diamond meant
    /// undo or losing every keyframe.
    func deleteKeyframeAtPlayhead() {
        guard let item = selectedKeyframeItem() else {
            status = "Select a clip or overlay first"; return
        }
        guard playheadInsideKeyframeItem else {
            status = "Move the playhead onto a keyframe to delete it"
            return
        }
        let local = min(max(playhead - item.start, 0), item.duration)
        func nearestIndex(_ kfs: [Keyframe]) -> Int? {
            let nearest = kfs.indices.min {
                abs(kfs[$0].time - local) < abs(kfs[$1].time - local)
            }
            guard let nearest, abs(kfs[nearest].time - local) <= 0.15
            else { return nil }
            return nearest
        }
        if let clip = selectedClip,
           let idx = project.clips.firstIndex(where: { $0.id == clip.id }) {
            guard let kf = nearestIndex(clip.keyframes) else {
                status = "No keyframe at the playhead"; return
            }
            pushUndo(); project.clips[idx].keyframes.remove(at: kf)
        } else if let clip = selectedClip,
                  let idx = project.overlayClips.firstIndex(
                    where: { $0.id == clip.id }) {
            guard let kf = nearestIndex(clip.keyframes) else {
                status = "No keyframe at the playhead"; return
            }
            pushUndo(); project.overlayClips[idx].keyframes.remove(at: kf)
        } else if let o = selectedOverlay,
                  let idx = project.overlays.firstIndex(
                    where: { $0.id == o.id }) {
            guard let kf = nearestIndex(o.keyframes) else {
                status = "No keyframe at the playhead"; return
            }
            pushUndo(); project.overlays[idx].keyframes.remove(at: kf)
        } else {
            status = "Select a clip or overlay first"; return
        }
        save(); status = "Keyframe deleted"
    }
    /// Seek to the previous/next keyframe on the selected item.
    func jumpToAdjacentKeyframe(forward: Bool) {
        guard let item = selectedKeyframeItem() else {
            status = "Select a clip or overlay first"; return
        }
        let kfs = selectedClip?.keyframes ?? selectedOverlay?.keyframes ?? []
        let local = min(max(playhead - item.start, 0), item.duration)
        guard let time = keyframeTimeToJump(kfs, fromLocal: local,
                                            forward: forward) else {
            status = forward ? "No keyframe after the playhead"
                             : "No keyframe before the playhead"
            return
        }
        playhead = min(max(item.start + time, 0), project.duration)
    }
    func clearKeyframes() {
        guard selectedClipID != nil || selectedOverlayID != nil else {
            status = "Select a clip or overlay first"; return
        }
        let hasKeyframes = !(selectedClip?.keyframes.isEmpty ?? true)
            || !(selectedOverlay?.keyframes.isEmpty ?? true)
        guard hasKeyframes else {
            status = "No keyframes to clear"; return
        }
        pushUndo()
        // Bake the on-screen transform into the base values:
        // clearing alone snapped back to the stale pre-keyframe
        // position/scale/rotation/opacity.
        if let clip = selectedClip,
           let idx = project.clips.firstIndex(where: { $0.id == clip.id }) {
            let local = min(max(playhead - project.clipStart(idx), 0),
                            clip.duration)
            project.clips[idx].clearKeyframesBakingTransform(atLocal: local)
        } else if let clip = selectedClip,
                  let idx = project.overlayClips.firstIndex(
                    where: { $0.id == clip.id }) {
            let local = min(max(playhead - clip.startTime, 0), clip.duration)
            project.overlayClips[idx]
                .clearKeyframesBakingTransform(atLocal: local)
        }
        if let o = selectedOverlay,
           let idx = project.overlays.firstIndex(where: { $0.id == o.id }) {
            let local = min(max(playhead - o.start, 0), o.duration)
            project.overlays[idx].clearKeyframesBakingTransform(atLocal: local)
        }
        save(); status = "Keyframes cleared"
    }

    // MARK: Beats
    /// Tap toggles: a mis-tapped beat used to be removable only by
    /// undoing everything done since.
    func addBeat() {
        if let i = project.beats.firstIndex(where: {
            abs($0 - playhead) < 0.03
        }) {
            pushUndo()
            project.beats.remove(at: i)
            save(); status = "Beat marker removed"
            return
        }
        pushUndo()
        project.beats.append(playhead); project.beats.sort()
        save(); status = "Beat marker added"
    }
    func clearBeats() {
        guard !project.beats.isEmpty else {
            status = "No beats to clear"; return
        }
        pushUndo()
        project.beats = []
        save(); status = "Beats cleared"
    }
    func generateBeats(bpm: Double) {
        guard bpm > 0, project.duration > 0 else { return }
        let step = 60 / bpm
        let beats = stride(from: 0.0, through: project.duration,
                           by: step).map { $0 }
        guard beats != project.beats else {
            status = "Beats already at \(Int(bpm)) BPM"; return
        }
        pushUndo()
        project.beats = beats
        save(); status = "Beats generated at \(Int(bpm)) BPM"
    }
    /// Split every main clip at the beat markers inside it.
    /// Shared by Audio, the AI sheet and the Beat Cut template —
    /// the AI button and template used to promise a split they
    /// never performed. False when there is nothing to split
    /// (status says why; no undo snapshot is pushed).
    @discardableResult
    func splitClipsAtBeats(pushUndoSnapshot: Bool = true) -> Bool {
        guard !project.beats.isEmpty else {
            status = "Add beats first"; return false
        }
        guard !project.clips.isEmpty else {
            status = "Add a clip first"; return false
        }
        let anyCut = project.clips.enumerated().contains { index, clip in
            let acc = project.clipStart(index)
            return project.beats.contains {
                $0 > acc + 0.2 && $0 < acc + clip.duration - 0.2
            }
        }
        guard anyCut else {
            status = "No beats inside a clip to split at"; return false
        }
        if pushUndoSnapshot { pushUndo() }
        var result: [Clip] = []
        var reselected: UUID? = nil
        for (index, clip) in project.clips.enumerated() {
            // Beats are timeline times; clipStart includes
            // transition overlap (summing durations drifted).
            let acc = project.clipStart(index)
            let cuts = project.beats
                .filter { $0 > acc + 0.2 && $0 < acc + clip.duration - 0.2 }
                .map { $0 - acc }.sorted()
            let pieces = splitClipPieces(clip, atLocalPoints: cuts)
            if clip.id == selectedClipID {
                let local = min(max(playhead - acc, 0), clip.duration)
                var pieceStart = 0.0
                reselected = pieces.last?.id
                for piece in pieces {
                    if local < pieceStart + piece.duration {
                        reselected = piece.id
                        break
                    }
                    pieceStart += piece.duration
                }
            }
            result += pieces
        }
        project.clips = result
        if let reselected { selectedClipID = reselected }
        save()
        status = "Split into \(result.count) beat clips"
        return true
    }
    private var isDetectingBeats = false
    func autoBeats(pushUndoSnapshot: Bool = true,
                   completion: ((Int) -> Void)? = nil) {
        // Onset estimate from music waveform peaks (simple energy threshold).
        guard !isDetectingBeats else {
            status = "Already detecting beats…"; completion?(0); return
        }
        guard let music = project.music else {
            status = "Add music first"; completion?(0); return
        }
        isDetectingBeats = true
        let generation = projectGeneration
        let url = mediaURL(music.fileName)
        Task.detached(priority: .userInitiated) {
            let sourceBeats = BeatDetector.detect(url: url, maxTime: 600)
            await MainActor.run {
                self.isDetectingBeats = false
                guard generation == self.projectGeneration else {
                    self.status = "Beat detection cancelled — project changed"
                    completion?(0)
                    return
                }
                // Detector times are music-source seconds; map them onto
                // the project timeline (music start/trim/speed applied).
                let speed = max(0.1, music.speed)
                // Only beats inside the audible trim range: outside
                // it they marked silence where music is not playing.
                let trimEnd = music.trimEnd ?? music.sourceDuration
                let beats = sourceBeats
                    .filter { $0 >= music.trimStart && $0 <= trimEnd }
                    .map { music.start + ($0 - music.trimStart) / speed }
                    .filter { $0 >= 0 && $0 <= self.project.duration }
                if beats.isEmpty {
                    self.status = "No beats detected"; completion?(0)
                } else {
                    if pushUndoSnapshot { self.pushUndo() }
                    self.project.beats = beats; self.save()
                    self.status = "\(beats.count) beats detected"
                    completion?(beats.count)
                }
            }
        }
        status = "Detecting beats…"
    }
}

enum BeatDetector {
    static func detect(url: URL, maxTime: Double) -> [Double] {
        let asset = AVURLAsset(url: url)
        guard let track = asset.tracks(withMediaType: .audio).first,
              let reader = try? AVAssetReader(asset: asset) else { return [] }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVSampleRateKey: 22050,
            AVNumberOfChannelsKey: 1,
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        reader.add(output)
        guard reader.startReading() else { return [] }
        var energies: [Double] = []   // per 50ms
        var bucket: [Double] = []
        let bucketSize = 1102
        while let sample = output.copyNextSampleBuffer(),
              let block = CMSampleBufferGetDataBuffer(sample) {
            var length = 0
            var pointer: UnsafeMutablePointer<Int8>? = nil
            CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil,
                                        totalLengthOut: &length, dataPointerOut: &pointer)
            guard let pointer, length >= 2 else { continue }
            let count = length / 2
            pointer.withMemoryRebound(to: Int16.self, capacity: count) { samples in
                for i in 0..<count {
                    bucket.append(abs(Double(samples[i]) / 32768))
                    if bucket.count >= bucketSize {
                        energies.append(bucket.reduce(0, +) / Double(bucket.count))
                        bucket.removeAll(keepingCapacity: true)
                    }
                }
            }
            if Double(energies.count) * 0.05 > maxTime { break }
        }
        reader.cancelReading()
        guard energies.count > 20 else { return [] }
        var beats: [Double] = []
        var lastBeat = -1.0
        for i in 2..<(energies.count - 2) {
            let avg = (energies[i-2] + energies[i-1] + energies[i+1] + energies[i+2]) / 4
            let t = Double(i) * 0.05
            if energies[i] > avg * 1.6, energies[i] > 0.08, t - lastBeat > 0.28 {
                beats.append(t); lastBeat = t
            }
        }
        return beats
    }
}

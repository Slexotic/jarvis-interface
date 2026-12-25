import Foundation
import AVFoundation
import Combine
import SwiftUI

/// Owns the project, persistence, media files and all editing operations.
final class ProjectStore: ObservableObject {
    @Published var project: JEProject {
        didSet {
            scheduleSave()
            recordUndo(from: oldValue)
        }
    }
    @Published var canUndo = false
    @Published var canRedo = false
    private var undoStack: [JEProject] = []
    private var redoStack: [JEProject] = []
    private var applyingHistory = false
    private var pendingUndoBase: JEProject?
    private var undoWork: DispatchWorkItem?
    @Published var selectedLayerID: UUID? = nil
    @Published var playhead: Double = 0
    @Published var statusMessage: String = ""

    private var saveWork: DispatchWorkItem?
    private let saveQueue = DispatchQueue(label: "ae.project.save")
    private var saveGeneration = 0
    @Published var isBaking = false

    init() {
        if let loaded = Self.loadProject() {
            project = loaded
        } else {
            project = JEProject()
        }
        selectedLayerID = project.layers.first?.id
    }

    // MARK: Paths
    static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    static var mediaDir: URL {
        let d = documents.appendingPathComponent("Media", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    static var exportsDir: URL {
        let d = documents.appendingPathComponent("Exports", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    func mediaURL(_ fileName: String) -> URL {
        Self.mediaDir.appendingPathComponent(fileName)
    }

    // MARK: Persistence
    private static var projectFile: URL { documents.appendingPathComponent("project.json") }

    private static func loadProject() -> JEProject? {
        for file in [projectFile,
                     documents.appendingPathComponent("project.json.bak")] {
            guard let data = try? Data(contentsOf: file) else { continue }
            if var project = try? JSONDecoder().decode(JEProject.self, from: data) {
                project.sanitize()
                return project
            }
            // Undecodable project: quarantine it, never let the next save
            // silently overwrite the only recoverable copy.
            let stamp = Int(Date().timeIntervalSince1970)
            let quarantine = documents.appendingPathComponent(
                "project-corrupt-\(stamp).json")
            try? FileManager.default.moveItem(at: file, to: quarantine)
        }
        return nil
    }

    private func scheduleSave() {
        saveWork?.cancel()
        saveGeneration += 1
        let generation = saveGeneration
        let snapshot = project
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.saveQueue.async {
                // Serial queue + generation: an older save can never land
                // after a newer one.
                guard generation == self.saveGeneration else { return }
                self.writeProject(snapshot)
            }
        }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    private func writeProject(_ snapshot: JEProject) {
        guard let data = try? JSONEncoder().encode(snapshot) else {
            DispatchQueue.main.async {
                self.statusMessage = "Warning: project could not be saved"
            }
            return
        }
        let bak = Self.documents.appendingPathComponent("project.json.bak")
        if let old = try? Data(contentsOf: Self.projectFile) {
            try? old.write(to: bak, options: .atomic)
        }
        try? data.write(to: Self.projectFile, options: .atomic)
    }

    // MARK: Undo / redo (coalesced snapshots: a slider drag is one step)
    private func recordUndo(from old: JEProject) {
        guard !applyingHistory, old != project else { return }
        if pendingUndoBase == nil {
            pendingUndoBase = old
            // A new edit invalidates redo NOW, not after the coalesce delay,
            // and Undo must be tappable immediately.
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
                if self.undoStack.count > 60 { self.undoStack.removeFirst() }
                self.redoStack.removeAll()
                self.canUndo = true
                self.canRedo = false
            }
        }
        undoWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: work)
    }

    private func flushPendingUndo() {
        undoWork?.cancel()
        if let base = pendingUndoBase, base != project {
            undoStack.append(base)
            if undoStack.count > 60 { undoStack.removeFirst() }
            redoStack.removeAll()
        }
        pendingUndoBase = nil
        canUndo = !undoStack.isEmpty
        canRedo = !redoStack.isEmpty
    }

    func undo() {
        flushPendingUndo()
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(project)
        applyingHistory = true
        project = previous
        applyingHistory = false
        if selectedLayer == nil { selectedLayerID = project.layers.first?.id }
        playhead = min(playhead, project.duration)
        canUndo = !undoStack.isEmpty
        canRedo = true
        statusMessage = "Undo"
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(project)
        applyingHistory = true
        project = next
        applyingHistory = false
        if selectedLayer == nil { selectedLayerID = project.layers.first?.id }
        canUndo = true
        canRedo = !redoStack.isEmpty
        statusMessage = "Redo"
    }

    /// Flush any pending autosave immediately (app backgrounding).
    func saveNow() {
        saveWork?.cancel()
        saveGeneration += 1
        let snapshot = project
        saveQueue.sync { writeProject(snapshot) }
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
    }

    func toggleEnabled(_ id: UUID) {
        updateLayer(id, bypassLock: true) { $0.enabled.toggle() }
    }
    func toggleSolo(_ id: UUID) {
        updateLayer(id, bypassLock: true) { $0.solo.toggle() }
    }
    func toggleLocked(_ id: UUID) {
        updateLayer(id, bypassLock: true) { $0.locked.toggle() }
    }

    /// Delete one layer, repairing selection and dangling parents.
    func deleteLayer(_ id: UUID) {
        guard let layer = project.layers.first(where: { $0.id == id }) else { return }
        if layer.locked {
            statusMessage = "Layer is locked"
            return
        }
        project.layers.removeAll { $0.id == id }
        for i in project.layers.indices where project.layers[i].parentID == id {
            project.layers[i].parentID = nil
        }
        if selectedLayerID == id {
            selectedLayerID = project.layers.first?.id
        }
        statusMessage = "Deleted \(layer.name)"
    }

    /// Change composition size, scaling layer geometry with it.
    func resizeComposition(width: Int, height: Int) {
        guard width > 0, height > 0,
              width != project.width || height != project.height else { return }
        let sx = Double(width) / Double(project.width)
        let sy = Double(height) / Double(project.height)
        for i in project.layers.indices {
            project.layers[i].transform.positionX *= sx
            project.layers[i].transform.positionY *= sy
            project.layers[i].fontSize *= sy
            if project.layers[i].mask != nil {
                project.layers[i].mask?.feather *= sy
                project.layers[i].mask?.expansion *= sy
            }
            for key in ["positionX", "positionY"] {
                let factor = key == "positionX" ? sx : sy
                project.layers[i].keyframes[key] =
                    project.layers[i].keyframes[key]?.map { kf in
                        var k = kf; k.value *= factor; return k
                    }
            }
        }
        project.width = width
        project.height = height
    }
    func updateSelected(_ mutate: (inout JELayer) -> Void) {
        guard let id = selectedLayerID else { return }
        updateLayer(id, mutate)
    }

    // MARK: Import
    /// Copy an external file into Media, return stored file name.
    func copyIntoMedia(_ source: URL) throws -> String {
        let ext = source.pathExtension.isEmpty ? "mov" : source.pathExtension
        let name = UUID().uuidString + "." + ext
        let dest = Self.mediaDir.appendingPathComponent(name)
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        try FileManager.default.copyItem(at: source, to: dest)
        return name
    }

    func addVideoLayer(fileName: String, displayName: String) async {
        let url = mediaURL(fileName)
        let asset = AVURLAsset(url: url)
        let dur = (try? await asset.load(.duration).seconds) ?? 0
        await MainActor.run {
            var layer = JELayer(name: displayName, kind: .video)
            layer.mediaFileName = fileName
            layer.sourceDuration = dur
            // Append after the last video clip on the timeline (fan-edit flow),
            // or at the playhead if the timeline is empty.
            let lastEnd = project.layers.filter { $0.kind == .video }.map { $0.end }.max()
            layer.start = lastEnd ?? 0
            layer.duration = max(0.2, dur)
            layer.transform.positionX = Double(project.width) / 2
            layer.transform.positionY = Double(project.height) / 2
            project.layers.insert(layer, at: 0)
            selectedLayerID = layer.id
            statusMessage = "Added \(displayName)"
        }
    }

    func setAudio(fileName: String, displayName: String) async {
        let url = mediaURL(fileName)
        let asset = AVURLAsset(url: url)
        let dur = (try? await asset.load(.duration).seconds) ?? 0
        await MainActor.run {
            project.audio = JEAudio(fileName: fileName, name: displayName, sourceDuration: dur)
            statusMessage = "Song set: \(displayName)"
        }
    }

    func addImageLayer(fileName: String, displayName: String) {
        var layer = JELayer(name: displayName, kind: .image)
        layer.mediaFileName = fileName
        layer.start = playhead
        layer.duration = 3
        layer.transform.positionX = Double(project.width) / 2
        layer.transform.positionY = Double(project.height) / 2
        project.layers.insert(layer, at: 0)
        selectedLayerID = layer.id
        statusMessage = "Added \(displayName)"
    }

    // MARK: Layer creation
    func addTextLayer() {
        var layer = JELayer(name: "Text", kind: .text)
        layer.start = playhead
        layer.duration = 2
        layer.transform.positionX = Double(project.width) / 2
        layer.transform.positionY = Double(project.height) / 2
        project.layers.insert(layer, at: 0)
        selectedLayerID = layer.id
    }

    func addAdjustmentLayer() {
        var layer = JELayer(name: "Adjustment Layer", kind: .adjustment)
        layer.start = min(playhead, max(0, project.duration - 0.5))
        layer.duration = max(0.5, project.duration - layer.start)
        project.layers.insert(layer, at: 0)
        selectedLayerID = layer.id
    }

    func addSolidLayer() {
        var layer = JELayer(name: "Solid", kind: .solid)
        layer.start = playhead
        layer.duration = 2
        layer.transform.positionX = Double(project.width) / 2
        layer.transform.positionY = Double(project.height) / 2
        project.layers.insert(layer, at: 0)
        selectedLayerID = layer.id
    }

    func addNullLayer() {
        var layer = JELayer(name: "Null Object", kind: .null)
        layer.start = min(playhead, max(0, project.duration - 0.5))
        layer.duration = max(0.5, project.duration - layer.start)
        layer.transform.positionX = Double(project.width) / 2
        layer.transform.positionY = Double(project.height) / 2
        project.layers.insert(layer, at: 0)
        selectedLayerID = layer.id
    }

    // MARK: Layer operations
    func deleteSelected() {
        guard let id = selectedLayerID else {
            statusMessage = "Select a layer first"; return
        }
        deleteLayer(id)
    }

    func duplicateSelected() {
        guard let layer = selectedLayer, !layer.locked,
              let i = layerIndex(layer.id) else { return }
        var copy = layer
        copy.id = UUID()
        copy.name = layer.name + " copy"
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
        project.layers.insert(copy, at: i)
        selectedLayerID = copy.id
    }

    /// Split selected layer at the playhead, keyframes divided correctly.
    func splitSelectedAtPlayhead() {
        guard let layer = selectedLayer, !layer.locked,
              let i = layerIndex(layer.id) else { return }
        let t = playhead
        guard t > layer.start + 0.05, t < layer.end - 0.05 else {
            statusMessage = "Move the playhead inside the clip to split"
            return
        }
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
        project.layers[i] = first
        project.layers.insert(second, at: i)
        // Children starting after the split follow the second half.
        for j in project.layers.indices
        where project.layers[j].parentID == layer.id
            && project.layers[j].start >= t {
            project.layers[j].parentID = second.id
        }
        selectedLayerID = second.id
        statusMessage = "Split at \(String(format: "%.2f", t))s"
    }

    func moveSelected(front: Bool) {
        guard let id = selectedLayerID, let i = layerIndex(id) else { return }
        if project.layers[i].locked {
            statusMessage = "Layer is locked"; return
        }
        let j = front ? i - 1 : i + 1
        guard project.layers.indices.contains(j) else { return }
        project.layers.swapAt(i, j)
    }

    func moveLayers(from: IndexSet, to: Int) {
        project.layers.move(fromOffsets: from, toOffset: to)
    }

    // MARK: Keyframes
    func toggleStopwatch(_ p: TransformProperty) {
        guard let layer = selectedLayer else { return }
        let local = min(max(playhead - layer.start, 0), layer.duration)
        updateSelected { l in
            if l.keyframes[p.rawValue]?.isEmpty == false {
                // Bake current animated value so the layer doesn't jump.
                l.transform.set(l.value(p, atLocalTime: local), for: p)
                l.keyframes[p.rawValue] = nil
            } else {
                l.keyframes[p.rawValue] = [JEKeyframe(time: local,
                                                       value: l.transform.value(for: p),
                                                       easing: .easyEase)]
            }
        }
    }

    func setPropertyValue(_ p: TransformProperty, _ v: Double) {
        guard let layer = selectedLayer else { return }
        let local = min(max(playhead - layer.start, 0), layer.duration)
        updateSelected { l in
            if var kfs = l.keyframes[p.rawValue], !kfs.isEmpty {
                if let idx = kfs.firstIndex(where: { abs($0.time - local) < 0.02 }) {
                    kfs[idx].value = v
                } else {
                    kfs.append(JEKeyframe(time: local, value: v, easing: .easyEase))
                    kfs.sort { $0.time < $1.time }
                }
                l.keyframes[p.rawValue] = kfs
            } else {
                l.transform.set(v, for: p)
            }
        }
    }

    func addKeyframe(_ p: TransformProperty) {
        guard let layer = selectedLayer else { return }
        let local = min(max(playhead - layer.start, 0), layer.duration)
        let current = layer.value(p, atLocalTime: local)
        updateSelected { l in
            var kfs = l.keyframes[p.rawValue] ?? []
            if let idx = kfs.firstIndex(where: { abs($0.time - local) < 0.02 }) {
                kfs[idx].value = current
            } else {
                kfs.append(JEKeyframe(time: local, value: current, easing: .easyEase))
                kfs.sort { $0.time < $1.time }
            }
            l.keyframes[p.rawValue] = kfs
        }
    }

    func deleteKeyframe(_ p: TransformProperty, id: UUID) {
        updateSelected { l in
            l.keyframes[p.rawValue]?.removeAll { $0.id == id }
            if l.keyframes[p.rawValue]?.isEmpty == true { l.keyframes[p.rawValue] = nil }
        }
    }

    func setEasing(_ p: TransformProperty, keyframeID: UUID, easing: JEEasing) {
        updateSelected { l in
            guard var kfs = l.keyframes[p.rawValue],
                  let idx = kfs.firstIndex(where: { $0.id == keyframeID }) else { return }
            kfs[idx].easing = easing
            l.keyframes[p.rawValue] = kfs
        }
    }

    func jumpToKeyframe(_ p: TransformProperty, next: Bool) {
        guard let layer = selectedLayer,
              let kfs = layer.keyframes[p.rawValue], !kfs.isEmpty else { return }
        let local = playhead - layer.start
        let times = kfs.map { $0.time }.sorted()
        let target = next ? times.first(where: { $0 > local + 0.01 })
                          : times.last(where: { $0 < local - 0.01 })
        if let target { playhead = layer.start + target }
    }

    // MARK: Effects
    func addEffect(type: String) {
        guard let spec = EffectCatalog.spec(type) else { return }
        updateSelected { l in
            l.effects.append(JEEffect(type: type,
                                      intensity: spec.paramDefault,
                                      secondary: spec.secondaryDefault))
        }
    }

    func toggleEffectStopwatch(effectID: UUID, param: String) {
        guard let layer = selectedLayer,
              let effect = layer.effects.first(where: { $0.id == effectID }) else { return }
        let local = min(max(playhead - layer.start, 0), layer.duration)
        let key = JELayer.effectKey(effectID, param)
        let current = param == "intensity" ? effect.intensity : effect.secondary
        let animated = layer.keyframedValue(key: key, fallback: current,
                                            atLocalTime: local)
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
        guard let layer = selectedLayer,
              let effect = layer.effects.first(where: { $0.id == effectID }) else { return }
        let local = min(max(playhead - layer.start, 0), layer.duration)
        let key = JELayer.effectKey(effectID, param)
        let current = layer.keyframedValue(
            key: key,
            fallback: param == "intensity" ? effect.intensity : effect.secondary,
            atLocalTime: local)
        updateSelected { l in
            var kfs = l.keyframes[key] ?? []
            if let idx = kfs.firstIndex(where: { abs($0.time - local) < 0.02 }) {
                kfs[idx].value = current
            } else {
                kfs.append(JEKeyframe(time: local, value: current, easing: .easyEase))
                kfs.sort { $0.time < $1.time }
            }
            l.keyframes[key] = kfs
        }
    }

    func deleteEffect(effectID: UUID) {
        updateSelected { l in
            l.effects.removeAll { $0.id == effectID }
            // Drop orphaned effect keyframes with the effect.
            for param in ["intensity", "secondary"] {
                l.keyframes[JELayer.effectKey(effectID, param)] = nil
            }
        }
    }

    func setEffectValue(effectID: UUID, param: String, _ v: Double) {
        guard let layer = selectedLayer else { return }
        let local = min(max(playhead - layer.start, 0), layer.duration)
        let key = JELayer.effectKey(effectID, param)
        updateSelected { l in
            if var kfs = l.keyframes[key], !kfs.isEmpty {
                if let idx = kfs.firstIndex(where: { abs($0.time - local) < 0.02 }) {
                    kfs[idx].value = v
                } else {
                    kfs.append(JEKeyframe(time: local, value: v, easing: .easyEase))
                    kfs.sort { $0.time < $1.time }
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
        guard let layer = selectedLayer, layer.kind == .video,
              let fileName = layer.mediaFileName else { return }
        if layer.locked {
            statusMessage = "Layer is locked"; return
        }
        isBaking = true
        statusMessage = "Baking \(label)…"
        let source = mediaURL(fileName)
        let destName = UUID().uuidString + ".mp4"
        let dest = Self.mediaDir.appendingPathComponent(destName)
        let fps = project.fps
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let ok = ClipBaker.bake(layer: layer, sourceURL: source, destURL: dest,
                                    fps: fps, mode: mode)
            DispatchQueue.main.async {
                guard let self else { return }
                self.isBaking = false
                // Discard the result if the layer changed while baking.
                guard let current = self.project.layers.first(where: { $0.id == layer.id }),
                      current.mediaFileName == layer.mediaFileName,
                      current.trimStart == layer.trimStart,
                      current.speed == layer.speed,
                      current.duration == layer.duration else {
                    try? FileManager.default.removeItem(at: dest)
                    self.statusMessage = "Bake discarded — clip changed while baking"
                    return
                }
                if ok {
                    self.updateLayer(layer.id) { l in
                        l.mediaFileName = destName
                        l.trimStart = 0
                        l.speed = 1
                        l.sourceDuration = l.duration
                        l.muted = true
                        l.name = l.name + " (\(label))"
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
        if !project.beats.contains(where: { abs($0 - playhead) < 0.03 }) {
            project.beats.append(playhead)
            project.beats.sort()
            return true
        }
        return false
    }
    func generateBeats(bpm: Double) {
        let bpm = min(max(bpm, 20), 400)
        let interval = 60.0 / bpm
        let start = min(project.beats.first ?? 0, project.duration)
        var beats: [Double] = []
        var t = start
        while t <= project.duration, beats.count < 2000 {
            beats.append(t)
            t += interval
        }
        project.beats = beats
    }
    func clearBeats() { project.beats = [] }

    /// Snap a time to nearby beat / playhead / clip edge.
    func snapped(_ t: Double, excluding layerID: UUID? = nil,
                 threshold: Double = 0.09) -> Double {
        var candidates = project.beats + [playhead, 0]
        for l in project.layers where l.id != layerID {
            candidates.append(l.start)
            candidates.append(l.end)
        }
        if let best = candidates.min(by: { abs($0 - t) < abs($1 - t) }),
           abs(best - t) < threshold {
            return best
        }
        return t
    }

    func newProject() {
        project = JEProject()
        selectedLayerID = nil
        playhead = 0
        saveNow()
    }
}

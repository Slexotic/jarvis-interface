import Foundation
import AVFoundation
import SwiftUI

@MainActor
final class CapStore: ObservableObject {
    @Published var project = CapProject()
    @Published var playhead = 0.0
    @Published var selectedClipID: UUID? = nil
    @Published var selectedOverlayID: UUID? = nil
    @Published var status = ""
    @Published var savedProjects: [String] = []

    private var undoStack: [CapProject] = []
    private var redoStack: [CapProject] = []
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
    private var projectURL: URL { docs.appendingPathComponent("project.json") }
    func save() {
        if let data = try? JSONEncoder().encode(project) {
            try? data.write(to: projectURL, options: .atomic)
        }
    }
    func load() {
        if let data = try? Data(contentsOf: projectURL),
           let p = try? JSONDecoder().decode(CapProject.self, from: data) {
            project = p
        }
    }
    func saveNamed() {
        let raw = project.name.isEmpty ? "Untitled Edit" : project.name
        let name = raw.replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        let url = docs.appendingPathComponent("saved-\(name).json")
        do {
            let data = try JSONEncoder().encode(project)
            try data.write(to: url, options: .atomic)
            refreshSaved()
            status = "Project saved"
        } catch {
            status = "Save failed: \(error.localizedDescription)"
        }
    }
    func refreshSaved() {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: docs.path)) ?? []
        savedProjects = files.filter { $0.hasPrefix("saved-") && $0.hasSuffix(".json") }
            .map { String($0.dropFirst(6).dropLast(5)) }.sorted()
    }
    func openSaved(_ name: String) {
        let url = docs.appendingPathComponent("saved-\(name).json")
        if let data = try? Data(contentsOf: url),
           let p = try? JSONDecoder().decode(CapProject.self, from: data) {
            pushUndo(); project = p; playhead = 0; save()
            status = "Opened \(name)"
        }
    }
    func newProject() {
        pushUndo()
        project = CapProject()
        playhead = 0; selectedClipID = nil; selectedOverlayID = nil
        save(); status = "New project"
    }

    // MARK: Undo
    func pushUndo() {
        undoStack.append(project)
        if undoStack.count > 60 { undoStack.removeFirst() }
        redoStack.removeAll()
    }
    func undo() {
        guard let p = undoStack.popLast() else { return }
        redoStack.append(project); project = p; save()
    }
    func redo() {
        guard let p = redoStack.popLast() else { return }
        undoStack.append(project); project = p; save()
    }
    func mutate(_ change: (inout CapProject) -> Void) {
        pushUndo(); change(&project); save()
    }

    var selectedClip: Clip? { project.clips.first { $0.id == selectedClipID } ?? project.overlayClips.first { $0.id == selectedClipID } }
    var selectedOverlay: Overlay? { project.overlays.first { $0.id == selectedOverlayID } }
    func updateClip(_ change: (inout Clip) -> Void) {
        guard let id = selectedClipID else { return }
        if let i = project.clips.firstIndex(where: { $0.id == id }) {
            change(&project.clips[i])
        } else if let i = project.overlayClips.firstIndex(where: { $0.id == id }) {
            change(&project.overlayClips[i])
        } else { return }
        save()
    }
    func updateClipDiscrete(_ change: (inout Clip) -> Void) { pushUndo(); updateClip(change) }
    func updateOverlay(_ change: (inout Overlay) -> Void) {
        guard let id = selectedOverlayID,
              let i = project.overlays.firstIndex(where: { $0.id == id }) else { return }
        change(&project.overlays[i]); save()
    }
    func updateOverlayDiscrete(_ change: (inout Overlay) -> Void) { pushUndo(); updateOverlay(change) }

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
    func addClip(fileName: String, name: String, isImage: Bool) async {
        var dur = isImage ? 30.0 : 3.0
        if !isImage {
            let asset = AVURLAsset(url: mediaURL(fileName))
            if let d = try? await asset.load(.duration), d.seconds.isFinite, d.seconds > 0 {
                dur = d.seconds
            }
        }
        pushUndo()
        var clip = Clip(fileName: fileName, name: name, isImage: isImage, sourceDuration: dur)
        if isImage { clip.trimEnd = 3 }
        project.clips.append(clip)
        selectedClipID = clip.id; selectedOverlayID = nil
        save(); status = "Added \(name)"
    }
    func setMusic(fileName: String, name: String, voice: Bool = false) async {
        let asset = AVURLAsset(url: mediaURL(fileName))
        var dur = 0.0
        if let d = try? await asset.load(.duration), d.seconds.isFinite { dur = d.seconds }
        pushUndo()
        let track = AudioTrack(fileName: fileName, name: name, sourceDuration: dur)
        if voice { project.voice = track } else { project.music = track }
        save(); status = voice ? "Voiceover added" : "Music added: \(name)"
    }

    // MARK: Clip ops
    func splitSelected() {
        guard let clip = selectedClip,
              let idx = project.clips.firstIndex(where: { $0.id == clip.id }) else {
            status = "Select a clip first"; return
        }
        let start = project.clipStart(idx)
        let local = playhead - start
        guard local > 0.15, local < clip.duration - 0.15 else {
            status = "Move playhead inside the clip to split"; return
        }
        pushUndo()
        let cutSource = clip.sourceTime(atLocal: local)
        var a = clip; var b = clip; b.id = UUID()
        if clip.freeze {
            // Freeze duration is its source span; split the span so the
            // two frozen halves keep the original total duration.
            a.trimEnd = a.trimStart + local
            b.trimEnd = b.trimStart + (clip.duration - local)
            a.keyframes = clip.keyframes.filter { $0.time <= local }
            b.keyframes = clip.keyframes.filter { $0.time > local }.map {
                var k = $0; k.time -= local; return k
            }
            a.animationOut = .none; b.animationIn = .none
            a.transition = .none
            project.clips[idx] = a
            project.clips.insert(b, at: idx + 1)
            selectedClipID = b.id
            save(); status = "Split"
            return
        }
        if clip.reverse {
            a.trimStart = cutSource; a.trimEnd = clip.trimEnd ?? clip.sourceDuration
            b.trimStart = clip.trimStart; b.trimEnd = cutSource
        } else {
            a.trimEnd = cutSource; b.trimStart = cutSource
        }
        a.speedCurve = .normal; b.speedCurve = .normal
        a.freeze = false; b.freeze = false
        a.keyframes = clip.keyframes.filter { $0.time <= local }
        b.keyframes = clip.keyframes.filter { $0.time > local }.map {
            var k = $0; k.time -= local; return k
        }
        a.animationOut = .none; b.animationIn = .none
        a.transition = .none
        project.clips[idx] = a
        project.clips.insert(b, at: idx + 1)
        selectedClipID = b.id
        save(); status = "Split"
    }
    func duplicateSelected() {
        guard let clip = selectedClip else { return }
        pushUndo()
        var copy = clip; copy.id = UUID(); copy.name += " copy"
        if let idx = project.clips.firstIndex(where: { $0.id == clip.id }) {
            project.clips.insert(copy, at: idx + 1)
        } else if project.overlayClips.contains(where: { $0.id == clip.id }) {
            copy.startTime = min(clip.startTime + clip.duration,
                                 max(0, project.duration - 0.5))
            project.overlayClips.append(copy)
        } else { return }
        selectedClipID = copy.id; save(); status = "Duplicated"
    }
    func deleteSelected() {
        pushUndo()
        if let id = selectedClipID {
            project.clips.removeAll { $0.id == id }
            project.overlayClips.removeAll { $0.id == id }
            selectedClipID = nil
        } else if let id = selectedOverlayID {
            project.overlays.removeAll { $0.id == id }; selectedOverlayID = nil
        }
        save(); status = "Deleted"
    }
    func moveSelectedClip(by offset: Int) {
        guard let id = selectedClipID,
              let idx = project.clips.firstIndex(where: { $0.id == id }) else { return }
        let target = idx + offset
        guard project.clips.indices.contains(target) else { return }
        pushUndo()
        project.clips.swapAt(idx, target); save()
    }
    func applyToAllClips(_ change: (inout Clip) -> Void) {
        pushUndo()
        for i in project.clips.indices { change(&project.clips[i]) }
        save(); status = "Applied to all clips"
    }

    func addOverlayClip(fileName: String, name: String, isImage: Bool) async {
        var dur = isImage ? 30.0 : 3.0
        if !isImage {
            let asset = AVURLAsset(url: mediaURL(fileName))
            if let d = try? await asset.load(.duration), d.seconds.isFinite, d.seconds > 0 {
                dur = d.seconds
            }
        }
        pushUndo()
        var clip = Clip(fileName: fileName, name: name, isImage: isImage, sourceDuration: dur)
        if isImage { clip.trimEnd = 3 }
        clip.startTime = min(playhead, max(0, project.duration - 0.5))
        clip.scale = 0.45; clip.posX = 0.72; clip.posY = 0.28
        project.overlayClips.append(clip)
        selectedClipID = clip.id; selectedOverlayID = nil
        save(); status = "Overlay added — drag sliders in Edit"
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
        pushUndo()
        for line in lines {
            var o = Overlay(kind: .caption, text: line.text,
                            start: line.start, duration: max(0.4, line.end - line.start), y: 0.82)
            o.fontName = "Bold"; o.fontSize = 52
            o.backgroundHex = "#000000"; o.strokeWidth = 0
            project.overlays.append(o)
        }
        save(); status = "\(lines.count) captions added"
    }

    // MARK: Keyframes
    func addKeyframe() {
        pushUndo()
        if let clip = selectedClip, let idx = project.clips.firstIndex(where: { $0.id == clip.id }) {
            let local = min(max(playhead - project.clipStart(idx), 0), clip.duration)
            let cur = interpolateKeyframes(clip.keyframes, at: local,
                fallback: (clip.posX, clip.posY, clip.scale, clip.rotation, clip.opacity))
            project.clips[idx].keyframes.append(
                Keyframe(time: local, x: cur.x, y: cur.y, scale: cur.scale,
                         rotation: cur.rotation, opacity: cur.opacity))
            status = "Keyframe added — move playhead, add another, adjust values"
        } else if let clip = selectedClip,
                  let idx = project.overlayClips.firstIndex(where: { $0.id == clip.id }) {
            let local = min(max(playhead - clip.startTime, 0), clip.duration)
            let cur = interpolateKeyframes(clip.keyframes, at: local,
                fallback: (clip.posX, clip.posY, clip.scale, clip.rotation, clip.opacity))
            project.overlayClips[idx].keyframes.append(
                Keyframe(time: local, x: cur.x, y: cur.y, scale: cur.scale,
                         rotation: cur.rotation, opacity: cur.opacity))
            status = "Keyframe added — move playhead, add another, adjust values"
        } else if let o = selectedOverlay,
                  let idx = project.overlays.firstIndex(where: { $0.id == o.id }) {
            let local = min(max(playhead - o.start, 0), o.duration)
            project.overlays[idx].keyframes.append(
                Keyframe(time: local, x: o.x, y: o.y, scale: o.scale,
                         rotation: o.rotation, opacity: o.opacity))
            status = "Keyframe added"
        } else {
            status = "Select a clip or overlay first"
        }
        save()
    }
    func clearKeyframes() {
        pushUndo()
        updateClip { $0.keyframes = [] }
        updateOverlay { $0.keyframes = [] }
        save(); status = "Keyframes cleared"
    }

    // MARK: Beats
    func addBeat() {
        pushUndo()
        if !project.beats.contains(where: { abs($0 - playhead) < 0.03 }) {
            project.beats.append(playhead); project.beats.sort()
        }
        save(); status = "Beat marker added"
    }
    func generateBeats(bpm: Double) {
        guard bpm > 0, project.duration > 0 else { return }
        pushUndo()
        let step = 60 / bpm
        project.beats = stride(from: 0.0, through: project.duration, by: step).map { $0 }
        save(); status = "Beats generated at \(Int(bpm)) BPM"
    }
    func autoBeats() {
        // Onset estimate from music waveform peaks (simple energy threshold).
        guard let music = project.music else { status = "Add music first"; return }
        let url = mediaURL(music.fileName)
        Task.detached(priority: .userInitiated) {
            let sourceBeats = BeatDetector.detect(url: url, maxTime: 600)
            await MainActor.run {
                // Detector times are music-source seconds; map them onto
                // the project timeline (music start/trim/speed applied).
                let speed = max(0.1, music.speed)
                let beats = sourceBeats
                    .map { music.start + ($0 - music.trimStart) / speed }
                    .filter { $0 >= 0 && $0 <= self.project.duration }
                if beats.isEmpty { self.status = "No beats detected" }
                else {
                    self.pushUndo(); self.project.beats = beats; self.save()
                    self.status = "\(beats.count) beats detected"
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

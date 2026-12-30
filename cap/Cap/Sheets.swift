import SwiftUI
import AVFoundation
import Speech
import UniformTypeIdentifiers

struct ToolSheet: View {
    @EnvironmentObject var store: CapStore
    var tool: CapTool
    var onImportPhotos: () -> Void
    var onImportFiles: () -> Void
    var onImportOverlay: () -> Void = {}
    var onImportOverlayFiles: () -> Void = {}
    var onOpenTool: (CapTool) -> Void = { _ in }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(tool.rawValue).font(.headline)
                    if let target = targetLabel {
                        Text(target).font(.caption)
                            .foregroundColor(CapTheme.textDim)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                }
                if !store.status.isEmpty {
                    // Full width and wrapping: squeezed beside the
                    // title at lineLimit(1), long statuses (split
                    // parts, voiceover past the end) truncated to
                    // uselessness.
                    Text(store.status).font(.caption2)
                        .foregroundColor(CapTheme.accent)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            Divider().background(Color.white.opacity(0.12))
            ScrollView {
                Group {
                    switch tool {
                    case .edit: EditSheet()
                    case .audio: AudioSheet(onImportFiles: onImportFiles)
                    case .text: TextSheet()
                    case .overlay: OverlaySheet(onImportPhotos: onImportOverlay,
                                                onImportFiles: onImportOverlayFiles)
                    case .effects: EffectsSheet()
                    case .filters: FiltersSheet()
                    case .adjust: AdjustSheet()
                    case .animation: AnimationSheet()
                    case .speed: SpeedSheet()
                    case .keyframe: KeyframeSheet()
                    case .captions: CaptionsSheet()
                    case .stickers: StickersSheet()
                    case .canvas: CanvasSheet()
                    case .ai: AISheet(onOpenTool: onOpenTool)
                    case .project: ProjectSheet()
                    }
                }
                .padding(16)
            }
        }
        .background(CapTheme.sheet.ignoresSafeArea())
        .foregroundColor(.white)
    }

    /// Which clip/overlay this sheet edits, for the tools that act
    /// on the selection — the sheet covers the timeline, so the
    /// header is the only place the target is visible.
    private var targetLabel: String? {
        switch tool {
        case .edit, .text, .effects, .filters, .adjust, .animation,
             .speed, .keyframe, .stickers:
            break
        default:
            return nil
        }
        if let clip = store.selectedClip { return "· \(clip.name)" }
        if let overlay = store.selectedOverlay {
            return "· \(overlayTimelineLabel(overlay))"
        }
        return nil
    }
}

// MARK: Shared bits
struct ChipGrid<T: Identifiable>: View where T: Hashable {
    var items: [T]
    var title: (T) -> String
    var icon: ((T) -> String)? = nil
    var selected: (T) -> Bool
    var action: (T) -> Void
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 76), spacing: 10)], spacing: 10) {
            ForEach(items) { item in
                Button { action(item) } label: {
                    VStack(spacing: 6) {
                        if let icon {
                            Image(systemName: icon(item)).font(.system(size: 20))
                        }
                        Text(title(item)).font(.caption2)
                            .multilineTextAlignment(.center).lineLimit(2)
                        Text("FREE").font(.system(size: 8, weight: .bold))
                            .foregroundColor(CapTheme.accent)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 12)
                    .background(selected(item) ? Color(white: 0.24)
                                : CapTheme.panelLight)
                    .overlay {
                        if selected(item) {
                            RoundedRectangle(cornerRadius: 12)
                                .stroke(CapTheme.accent, lineWidth: 2)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .foregroundColor(.white)
                }
            }
        }
    }
}

struct CapSlider: View {
    @EnvironmentObject var store: CapStore
    var title: String
    @Binding var value: Double
    var range: ClosedRange<Double>
    var format = "%.2f"
    var body: some View {
        HStack {
            Text(title).font(.subheadline).frame(width: 108, alignment: .leading)
            // One undo entry per drag: sliders previously bypassed
            // undo entirely and redo overwrote them silently.
            Slider(value: $value, in: range) { editing in
                if editing { store.beginContinuousEdit() }
                else { store.endContinuousEdit() }
            }.tint(CapTheme.accent)
            Text(String(format: format, value))
                .font(.caption.monospacedDigit()).frame(width: 52, alignment: .trailing)
        }
    }
}

struct SelectClipNote: View {
    @EnvironmentObject var store: CapStore
    /// "clip" for clip-only tools, "clip or overlay" for Keyframe.
    var itemNoun = "clip"
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "hand.tap").font(.title2)
            // An overlay selection is not "nothing selected": say
            // what is selected and that this tool needs a clip.
            Text(store.selectedOverlay != nil && itemNoun == "clip"
                 ? "Overlay selected — this tool edits clips. Tap a clip in the timeline."
                 : "Tap a \(itemNoun) in the timeline first")
                .foregroundColor(CapTheme.textDim)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 30)
    }
}

// MARK: Edit
struct EditSheet: View {
    @EnvironmentObject var store: CapStore
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                editButton("Split", "scissors") { store.splitSelected() }
                editButton("Merge", "link") { store.mergeSelectedWithNext() }
                editButton("Duplicate", "plus.square.on.square") { store.duplicateSelected() }
                editButton("Delete", "trash") { store.deleteSelected() }
                editButton("Move ◀", "arrow.left") { store.moveSelectedClip(by: -1) }
                editButton("Move ▶", "arrow.right") { store.moveSelectedClip(by: 1) }
            }
            if store.selectedClip == nil, store.selectedOverlay != nil {
                // Duplicate/Delete above work on overlays; Split/Merge/
                // Move are clip-only and styling lives in its own tab.
                Text("Overlay selected — style it in Text / Stickers / Animation / Keyframe. Duplicate and Delete above apply to it.")
                    .font(.caption).foregroundColor(CapTheme.textDim)
            }
            if let clip = store.selectedClip {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Trim").font(.headline)
                    CapSlider(title: "Trim start", value: Binding(
                        get: { clip.trimStart },
                        set: { v in store.updateClip { $0.trimStart = min(v, $0.sourceDuration - 0.2) } }),
                        range: 0...max(0.1, clip.sourceDuration - 0.2), format: "%.1fs")
                    CapSlider(title: "Trim end", value: Binding(
                        get: { clip.trimEnd ?? clip.sourceDuration },
                        set: { v in store.updateClip { $0.trimEnd = max(v, $0.trimStart + 0.2) } }),
                        range: 0.2...max(0.3, clip.sourceDuration), format: "%.1fs")
                    CapSlider(title: "Volume", value: Binding(
                        get: { clip.volume },
                        set: { v in store.updateClip { $0.volume = v; $0.muted = v == 0 } }),
                        range: 0...1.5)
                    CapSlider(title: "Audio fade in", value: Binding(
                        get: { clip.audioFadeIn },
                        set: { v in store.updateClip { $0.audioFadeIn = v } }),
                        range: 0...3, format: "%.1fs")
                    CapSlider(title: "Audio fade out", value: Binding(
                        get: { clip.audioFadeOut },
                        set: { v in store.updateClip { $0.audioFadeOut = v } }),
                        range: 0...3, format: "%.1fs")
                    // Transform sliders are keyframe-aware: they read
                    // and write the value at the playhead, since the
                    // renderer ignores base values once keyframes exist.
                    CapSlider(title: "Position X", value: Binding(
                        get: { store.clipTransformValue(.x) },
                        set: { store.setClipTransformValue(.x, $0) }),
                        range: -0.1...1.1)
                    CapSlider(title: "Position Y", value: Binding(
                        get: { store.clipTransformValue(.y) },
                        set: { store.setClipTransformValue(.y, $0) }),
                        range: -0.1...1.1)
                    CapSlider(title: "Scale", value: Binding(
                        get: { store.clipTransformValue(.scale) },
                        set: { store.setClipTransformValue(.scale, $0) }),
                        range: 0.3...3)
                    CapSlider(title: "Rotation", value: Binding(
                        get: { store.clipTransformValue(.rotation) },
                        set: { store.setClipTransformValue(.rotation, $0) }),
                        range: -180...180, format: "%.0f°")
                    CapSlider(title: "Opacity", value: Binding(
                        get: { store.clipTransformValue(.opacity) },
                        set: { store.setClipTransformValue(.opacity, $0) }),
                        range: 0...1)
                    HStack(spacing: 10) {
                        toggleChip("Reverse", clip.reverse) {
                            store.updateClipDiscrete { $0.reverse.toggle() }
                        }
                        toggleChip("Freeze", clip.freeze) {
                            store.updateClipDiscrete { $0.freeze.toggle() }
                        }
                        toggleChip("Mute", clip.muted) {
                            store.updateClipDiscrete { $0.muted.toggle() }
                        }
                    }
                    Text("Mask").font(.headline)
                    HStack(spacing: 8) {
                        ForEach(["none", "rect", "ellipse", "split"], id: \.self) { shape in
                            toggleChip(shape.capitalized, clip.maskShape == shape) {
                                store.updateClipDiscrete { $0.maskShape = shape }
                            }
                        }
                    }
                    CapSlider(title: "Mask feather", value: Binding(
                        get: { clip.maskFeather },
                        set: { v in store.updateClip { $0.maskFeather = v } }), range: 0...1)
                }
                Divider().background(Color.white.opacity(0.12))
                Text("Transition to next clip").font(.headline)
                ChipGrid(items: TransitionKind.allCases, title: { $0.rawValue },
                         icon: { $0.icon },
                         selected: { clip.transition == $0 }) { kind in
                    store.updateClipDiscrete { $0.transition = kind }
                    store.status = "Transition: \(kind.rawValue)"
                    // Preview at the cut so the pick is visible.
                    if let idx = store.project.clips.firstIndex(
                        where: { $0.id == clip.id }) {
                        let cut = store.project.clipStart(idx)
                            + clip.duration
                            - store.project.overlap(after: idx)
                        store.playhead = min(max(cut, 0),
                                             store.project.duration)
                    }
                }
                Text(transitionNote(for: clip))
                    .font(.caption).foregroundColor(CapTheme.textDim)
                CapSlider(title: "Duration", value: Binding(
                    get: { clip.transitionDuration },
                    set: { v in store.updateClip { $0.transitionDuration = v } }),
                    range: 0.1...2, format: "%.1fs")
                Button("Apply transition to all cuts") {
                    store.applyTransitionToAllCuts(
                        kind: clip.transition,
                        duration: clip.transitionDuration)
                }
                .buttonStyle(.bordered).tint(CapTheme.accent)
            } else {
                SelectClipNote()
            }
        }
    }
    /// Why a transition may not render, or its effective length
    /// (capped at half the shorter clip, whatever the slider says).
    private func transitionNote(for clip: Clip) -> String {
        guard let idx = store.project.clips.firstIndex(
            where: { $0.id == clip.id }) else {
            return "PiP overlay clips don't transition — pick a main clip."
        }
        guard idx + 1 < store.project.clips.count else {
            return "Last clip — add another clip after it for a transition."
        }
        guard clip.transition != .none else {
            return "Pick a transition for the cut to the next clip."
        }
        let effective = store.project.overlap(after: idx)
        return String(format: "Plays for %.1fs at the cut "
                      + "(capped at half the shorter clip).", effective)
    }
    private func editButton(_ title: String, _ icon: String,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 19))
                Text(title).font(.caption2)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 12)
            .background(CapTheme.panelLight)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .foregroundColor(.white)
        }
    }
    private func toggleChip(_ title: String, _ on: Bool,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.caption.bold())
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(on ? CapTheme.accent : CapTheme.panelLight)
                .foregroundColor(on ? .black : .white)
                .clipShape(Capsule())
        }
    }
}

// MARK: Audio
struct AudioSheet: View {
    @EnvironmentObject var store: CapStore
    var onImportFiles: () -> Void
    @StateObject private var recorder = VoiceRecorder()
    /// Playhead when recording STARTED. Capturing it at stop put
    /// the take wherever the playhead had wandered to meanwhile.
    @State private var recordingStartAt = 0.0
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Button { onImportFiles() } label: {
                Label("Add music / sound from Files", systemImage: "music.note")
                    .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 13)
                    .background(CapTheme.accent).foregroundColor(.black)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
            }
            if store.project.music != nil {
                trackControls(
                    title: "Music: \(store.project.music?.name ?? "")",
                    current: { store.project.music },
                    update: { store.project.music = $0 },
                    delete: { store.mutate { $0.music = nil } })
            }
            if store.project.voice != nil {
                trackControls(
                    title: "Voice: \(store.project.voice?.name ?? "")",
                    current: { store.project.voice },
                    update: { store.project.voice = $0 },
                    delete: { store.mutate { $0.voice = nil } })
            }
            ForEach(store.project.audioClips) { clip in
                trackControls(
                    title: clip.isVoice ? "Extra voice: \(clip.name)"
                                        : "Extra audio: \(clip.name)",
                    current: {
                        store.project.audioClips.first { $0.id == clip.id }
                    },
                    update: { store.replaceAudioClip($0) },
                    delete: {
                        store.mutate {
                            $0.audioClips.removeAll { $0.id == clip.id }
                        }
                    },
                    showVoiceToggle: true)
            }
            Divider().background(Color.white.opacity(0.12))
            Text("Auto-ducking").font(.headline)
            Toggle("Lower music under voice", isOn: Binding(
                get: { store.project.duckMusic },
                set: { v in store.mutate { $0.duckMusic = v } }))
                .tint(CapTheme.accent)
            if store.project.duckMusic {
                CapSlider(title: "Music level", value: Binding(
                    get: { store.project.duckLevel },
                    set: { v in
                        store.project.duckLevel = v
                        store.save()
                    }), range: 0...1)
                Text("Music and stacked sounds drop to this level while voiceover/TTS plays, in preview and export.")
                    .font(.caption).foregroundColor(CapTheme.textDim)
            }
            Divider().background(Color.white.opacity(0.12))
            Text("Sound effects (built in, free)").font(.headline)
            Text("Effects stack on their own audio lane at the playhead — they never replace voiceover/TTS, and you can add as many as you like.")
                .font(.caption).foregroundColor(CapTheme.textDim)
            HStack(spacing: 10) {
                ForEach(SFXKind.allCases) { sfx in
                    Button {
                        Task {
                            if let name = SFXSynth.make(sfx, in: store.mediaDir) {
                                await store.setMusic(fileName: name,
                                                     name: sfx.rawValue,
                                                     start: store.playhead,
                                                     stack: true)
                            } else {
                                store.status = "Sound effect failed"
                            }
                        }
                    } label: {
                        VStack(spacing: 6) {
                            Image(systemName: sfx.icon).font(.system(size: 19))
                            Text(sfx.rawValue).font(.caption2)
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 12)
                        .background(CapTheme.panelLight)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .foregroundColor(.white)
                    }
                }
            }
            Divider().background(Color.white.opacity(0.12))
            Text("Voiceover").font(.headline)
            Button {
                if recorder.isRecording {
                    let startAt = recordingStartAt
                    let elapsed = recorder.elapsed
                    recorder.stop { url in
                        saveTake(url, startAt: startAt, elapsed: elapsed)
                    }
                } else {
                    recordingStartAt = store.playhead
                    recorder.start()
                }
            } label: {
                Label(recorder.isRecording
                      ? "Stop recording \(recordingElapsedText(recorder.elapsed))"
                      : "Record voiceover",
                      systemImage: recorder.isRecording ? "stop.circle.fill" : "mic.fill")
                    .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 13)
                    .background(recorder.isRecording ? Color.red : CapTheme.panelLight)
                    .foregroundColor(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
            }
            Divider().background(Color.white.opacity(0.12))
            Text("Beat markers").font(.headline)
            HStack(spacing: 10) {
                Button("Beat here") { store.addBeat() }
                    .buttonStyle(.bordered).tint(CapTheme.accent)
                Button("Auto-detect beats") { store.autoBeats() }
                    .buttonStyle(.bordered).tint(CapTheme.accent)
                Button("Split clips at beats") { store.splitClipsAtBeats() }
                    .buttonStyle(.bordered).tint(CapTheme.accent)
                if !store.project.beats.isEmpty {
                    Button("Clear beats") { store.clearBeats() }
                        .buttonStyle(.bordered).tint(CapTheme.accent)
                }
            }
            Text("\(store.project.beats.count) beats · tap Beat here on a beat to remove it · trims and scrubbing snap to beats")
                .font(.caption).foregroundColor(CapTheme.textDim)
        }
        .onAppear { recorder.onError = { store.status = $0 } }
        .onDisappear {
            // Swiping the sheet away mid-take used to lose it.
            if recorder.isRecording {
                let startAt = recordingStartAt
                let elapsed = recorder.elapsed
                recorder.stop { url in
                    saveTake(url, startAt: startAt, elapsed: elapsed)
                }
            } else {
                // Permission prompt still up / start in flight: do
                // not begin recording into a dismissed sheet with
                // no stop button on screen.
                recorder.cancelPendingStart()
            }
        }
    }
    /// Shared stop/dismiss take handling: too-short taps became
    /// inaudible ghost tracks, rejected copies orphaned in media/,
    /// dismiss-path failures were silent, and a take running past
    /// the project end truncated with no word.
    private func saveTake(_ url: URL?, startAt: Double, elapsed: Double) {
        guard let url else {
            store.status = "Recording could not be saved"; return
        }
        defer { try? FileManager.default.removeItem(at: url) }
        guard elapsed >= 0.3 else {
            store.status = "Recording too short — not saved"; return
        }
        guard let stored = try? store.copyIntoMedia(url) else {
            store.status = "Recording could not be saved"; return
        }
        Task {
            let ok = await store.setMusic(fileName: stored,
                                          name: "Voiceover", voice: true,
                                          start: startAt,
                                          stackIfOccupied: true)
            if !ok {
                try? FileManager.default.removeItem(
                    at: store.mediaURL(stored))
            } else if store.project.duration > 0,
                      startAt + elapsed > store.project.duration + 0.5 {
                store.status = "Voiceover added — only the part inside the project plays"
            }
        }
    }
    private func trackControls(title: String,
                               current: @escaping () -> AudioTrack?,
                               update: @escaping (AudioTrack) -> Void,
                               delete: @escaping () -> Void,
                               showVoiceToggle: Bool = false) -> some View {
        // Sliders read/write through `current`/`update` so music,
        // voice and every stacked extra clip share one control set
        // (and never edit a stale captured copy mid-drag).
        func slider(_ title: String,
                    get: @escaping (AudioTrack) -> Double,
                    set: @escaping (inout AudioTrack, Double) -> Void,
                    range: ClosedRange<Double>,
                    format: String = "%.2f") -> some View {
            CapSlider(title: title, value: Binding(
                get: { current().map(get) ?? range.lowerBound },
                set: { v in
                    guard var t = current() else { return }
                    set(&t, v)
                    update(t)
                    store.save()
                }), range: range, format: format)
        }
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title).font(.subheadline.bold()).lineLimit(1)
                Spacer()
                Button(role: .destructive) { delete() } label: {
                    Image(systemName: "trash")
                }
            }
            if showVoiceToggle {
                Toggle("Voice (ducks music, caption source)",
                       isOn: Binding(
                        get: { current()?.isVoice ?? false },
                        set: { v in
                            guard var t = current() else { return }
                            t.isVoice = v
                            update(t)
                            store.save()
                        }))
                    .tint(CapTheme.accent)
            }
            slider("Volume", get: { $0.volume },
                   set: { $0.volume = $1 }, range: 0...1.5)
            slider("Fade in", get: { $0.fadeIn },
                   set: { $0.fadeIn = $1 }, range: 0...5, format: "%.1fs")
            slider("Fade out", get: { $0.fadeOut },
                   set: { $0.fadeOut = $1 }, range: 0...5, format: "%.1fs")
            slider("Start at", get: { $0.start },
                   set: { $0.start = $1 },
                   range: 0...max(1, store.project.duration),
                   format: "%.1fs")
            slider("Speed", get: { $0.speed },
                   set: { $0.speed = $1 }, range: 0.5...2, format: "%.2fx")
            if let track = current(), track.sourceDuration > 0.4 {
                slider("Trim start", get: { $0.trimStart },
                       set: { t, v in
                           t.trimStart = min(
                               v, (t.trimEnd ?? t.sourceDuration) - 0.2)
                       },
                       range: 0...max(0.1, track.sourceDuration - 0.2),
                       format: "%.1fs")
                slider("Trim end",
                       get: { $0.trimEnd ?? $0.sourceDuration },
                       set: { t, v in
                           t.trimEnd = max(v, t.trimStart + 0.2)
                       },
                       range: 0.2...max(0.3, track.sourceDuration),
                       format: "%.1fs")
            }
        }
    }
}
enum SFXKind: String, CaseIterable, Identifiable {
    case pop = "Pop", whoosh = "Whoosh", riser = "Riser", impact = "Impact", ding = "Ding"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .pop: return "circle.circle"
        case .whoosh: return "wind"
        case .riser: return "arrow.up.right"
        case .impact: return "burst.fill"
        case .ding: return "bell.fill"
        }
    }
}

enum SFXSynth {
    static func make(_ kind: SFXKind, in dir: URL) -> String? {
        let sampleRate = 44100.0
        let duration: Double
        switch kind {
        case .pop: duration = 0.18
        case .whoosh: duration = 0.7
        case .riser: duration = 1.4
        case .impact: duration = 0.9
        case .ding: duration = 0.8
        }
        let count = Int(sampleRate * duration)
        var samples = [Int16](repeating: 0, count: count)
        var seed: UInt64 = 88172645463325252
        func noise() -> Double {
            seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
            return Double(Int64(bitPattern: seed % 20000)) / 10000 - 1
        }
        var smoothed = 0.0
        for i in 0..<count {
            let t = Double(i) / sampleRate
            let p = Double(i) / Double(count)
            var value = 0.0
            switch kind {
            case .pop:
                value = sin(2 * .pi * (600 - 350 * p) * t) * exp(-p * 9)
            case .whoosh:
                smoothed = smoothed * 0.82 + noise() * 0.18
                value = smoothed * sin(p * .pi) * 1.6
            case .riser:
                value = sin(2 * .pi * (180 + 900 * p * p) * t) * p * 0.7
            case .impact:
                value = (sin(2 * .pi * 55 * t) * 0.9 + noise() * 0.35) * exp(-p * 5)
            case .ding:
                value = (sin(2 * .pi * 1568 * t) + 0.5 * sin(2 * .pi * 2093 * t))
                    * exp(-p * 6) * 0.6
            }
            samples[i] = Int16(min(max(value, -1), 1) * 30000)
        }
        let name = "sfx-\(kind.rawValue.lowercased())-\(UUID().uuidString).wav"
        let url = dir.appendingPathComponent(name)
        var data = Data()
        func appendString(_ s: String) { data.append(s.data(using: .ascii)!) }
        func appendUInt32(_ v: UInt32) { var x = v.littleEndian; data.append(Data(bytes: &x, count: 4)) }
        func appendUInt16(_ v: UInt16) { var x = v.littleEndian; data.append(Data(bytes: &x, count: 2)) }
        let byteCount = UInt32(count * 2)
        appendString("RIFF"); appendUInt32(36 + byteCount); appendString("WAVEfmt ")
        appendUInt32(16); appendUInt16(1); appendUInt16(1)
        appendUInt32(UInt32(sampleRate)); appendUInt32(UInt32(sampleRate * 2))
        appendUInt16(2); appendUInt16(16)
        appendString("data"); appendUInt32(byteCount)
        samples.withUnsafeBufferPointer { data.append(Data(buffer: $0)) }
        do { try data.write(to: url); return name } catch { return nil }
    }
}

@MainActor
final class VoiceRecorder: NSObject, ObservableObject,
                           AVAudioRecorderDelegate {
    @Published var isRecording = false
    @Published var elapsed = 0.0
    var onError: (String) -> Void = { _ in }
    private var recorder: AVAudioRecorder?
    private var url: URL?
    private var starting = false
    private var startGeneration = 0
    private var timer: Timer?
    func start() {
        guard !isRecording, !starting else { return }
        starting = true
        startGeneration += 1
        let generation = startGeneration
        AVAudioSession.sharedInstance().requestRecordPermission { [weak self] granted in
            Task { @MainActor in
                guard let self else { return }
                self.starting = false
                // Sheet dismissed while the permission prompt was
                // up: beginning now records with no stop UI.
                guard generation == self.startGeneration else { return }
                guard granted else {
                    self.onError("Microphone access denied — allow it in Settings")
                    return
                }
                self.begin()
            }
        }
    }
    /// Invalidate a start still waiting on permission.
    func cancelPendingStart() {
        startGeneration += 1
        starting = false
    }
    private func restorePlaybackSession() {
        // Leaving playAndRecord sent preview audio to the earpiece.
        try? AVAudioSession.sharedInstance().setCategory(.playback,
                                                         options: .mixWithOthers)
        try? AVAudioSession.sharedInstance().setActive(true)
    }
    private func begin() {
        guard !isRecording else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .default,
                                    options: [.defaultToSpeaker, .allowBluetooth])
            try session.setActive(true)
        } catch {
            restorePlaybackSession()
            onError("Recording could not start: \(error.localizedDescription)")
            return
        }
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("voice-\(UUID().uuidString).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]
        do {
            let rec = try AVAudioRecorder(url: file, settings: settings)
            rec.delegate = self
            guard rec.record() else {
                restorePlaybackSession()
                onError("Recording could not start"); return
            }
            recorder = rec; url = file; isRecording = true; elapsed = 0
            timer?.invalidate()
            timer = Timer.scheduledTimer(withTimeInterval: 0.25,
                                         repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self, let rec = self.recorder else { return }
                    self.elapsed = rec.currentTime
                }
            }
        } catch {
            restorePlaybackSession()
            onError("Recording could not start: \(error.localizedDescription)")
        }
    }
    func stop(completion: @escaping (URL?) -> Void) {
        // A second stop must not hand back the previous take's
        // file again (duplicate voiceover from one recording).
        guard isRecording, let recorder else { completion(nil); return }
        recorder.stop()
        self.recorder = nil; isRecording = false
        timer?.invalidate(); timer = nil; elapsed = 0
        restorePlaybackSession()
        let finished = url
        url = nil
        completion(finished)
    }
    nonisolated func audioRecorderEncodeErrorDidOccur(
        _ recorder: AVAudioRecorder, error: Error?) {
        Task { @MainActor in
            // Without this the button stayed on "Stop recording"
            // for a take that had already died (e.g. interruption).
            self.recorder = nil; self.isRecording = false
            self.timer?.invalidate(); self.timer = nil; self.elapsed = 0
            self.url = nil
            self.restorePlaybackSession()
            self.onError("Recording stopped unexpectedly — take not saved")
        }
    }
}
struct OverlayPositionSliders: View {
    @EnvironmentObject var store: CapStore
    var overlay: Overlay
    /// Keyframe sheet disables the transform sliders while the
    /// playhead is outside the overlay (they would write its edge
    /// keyframe unseen); Start/Duration stay usable.
    var transformEnabled = true
    var body: some View {
        VStack(spacing: 10) {
            // Keyframe-aware (value at the playhead); position range
            // matches the preview-drag clamp so a dragged item's
            // slider is never out of range.
            VStack(spacing: 10) {
                CapSlider(title: "Position X", value: Binding(
                    get: { store.overlayTransformValue(.x) },
                    set: { store.setOverlayTransformValue(.x, $0) }),
                    range: -0.1...1.1)
                CapSlider(title: "Position Y", value: Binding(
                    get: { store.overlayTransformValue(.y) },
                    set: { store.setOverlayTransformValue(.y, $0) }),
                    range: -0.1...1.1)
                CapSlider(title: "Scale", value: Binding(
                    get: { store.overlayTransformValue(.scale) },
                    set: { store.setOverlayTransformValue(.scale, $0) }),
                    range: 0.2...3)
                CapSlider(title: "Rotation", value: Binding(
                    get: { store.overlayTransformValue(.rotation) },
                    set: { store.setOverlayTransformValue(.rotation, $0) }),
                    range: -180...180, format: "%.0f°")
                CapSlider(title: "Opacity", value: Binding(
                    get: { store.overlayTransformValue(.opacity) },
                    set: { store.setOverlayTransformValue(.opacity, $0) }),
                    range: 0...1)
            }
            .disabled(!transformEnabled)
            .opacity(transformEnabled ? 1 : 0.4)
            CapSlider(title: "Start", value: Binding(
                get: { overlay.start },
                set: { v in store.updateOverlay { $0.start = v } }),
                range: 0...max(1, store.project.duration), format: "%.1fs")
            CapSlider(title: "Duration", value: Binding(
                get: { overlay.duration },
                set: { v in store.updateOverlay { $0.duration = v } }),
                range: 0.3...max(1, store.project.duration), format: "%.1fs")
        }
    }
}
struct OverlayColorRow: View {
    var title: String
    var current: String
    var action: (String) -> Void
    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(.subheadline).frame(width: 60, alignment: .leading)
            ForEach(["#FFFFFF", "#000000", "#FF1744", "#FFEB3B", "#00E5FF",
                     "#69F0AE", "#FF80AB", "#FFD54F", "#B388FF"], id: \.self) { hex in
                Button { action(hex) } label: {
                    Circle().fill(Color(CapRenderer.color(hex)))
                        .frame(width: 28, height: 28)
                        .overlay {
                            if current == hex {
                                Circle().stroke(CapTheme.accent, lineWidth: 3)
                            }
                        }
                }
            }
        }
    }
}

// MARK: Text
struct TextSheet: View {
    @EnvironmentObject var store: CapStore
    @AppStorage("capTTSText") private var ttsText = ""
    @AppStorage("capTTSRate") private var ttsRate = 0.5
    @AppStorage("capTTSPitch") private var ttsPitch = 1.0
    // Generating state lives on the store (store.isGeneratingTTS):
    // switching tools recreates this sheet and reset a @State
    // guard, allowing a duplicate voiceover mid-render.
    /// Persisted TTS voice (AVSpeechSynthesisVoice identifier;
    /// empty = default en-US voice).
    @AppStorage("capTTSVoiceID") private var ttsVoiceID = ""
    @State private var ttsVoices: [AVSpeechSynthesisVoice] = []
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Button { store.addText() } label: {
                Label("Add text", systemImage: "plus.circle.fill")
                    .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 13)
                    .background(CapTheme.accent).foregroundColor(.black)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
            }
            Text("Text templates / styles").font(.headline)
            ChipGrid(items: TextStylePreset.all, title: { $0.name },
                     icon: { _ in "textformat" },
                     selected: { style in
                         store.selectedOverlay.map {
                             textStyleMatches(style, $0)
                         } ?? false
                     }) { style in
                store.applyTextStyle(style)
            }
            if let overlay = store.selectedOverlay,
               overlay.kind == .text || overlay.kind == .caption {
                overlayEditor(overlay)
            }
            Divider().background(Color.white.opacity(0.12))
            Text("Text to speech").font(.headline)
            TextField("Type what the voice should say", text: $ttsText, axis: .vertical)
                .textFieldStyle(.roundedBorder).lineLimit(2...4)
            CapSlider(title: "Rate", value: $ttsRate, range: 0.3...0.7)
            CapSlider(title: "Pitch", value: $ttsPitch, range: 0.5...1.8)
            HStack(spacing: 10) {
                Picker("Voice", selection: $ttsVoiceID) {
                    Text("Default voice").tag("")
                    ForEach(ttsVoices, id: \.identifier) { voice in
                        Text("\(voice.name) (\(voice.language))")
                            .tag(voice.identifier)
                    }
                }
                .pickerStyle(.menu).tint(CapTheme.accent)
                Spacer()
                Button {
                    TTSEngine.stopPreview()
                } label: {
                    Label("Stop", systemImage: "stop.circle")
                }
                .buttonStyle(.bordered).tint(CapTheme.accent)
                Button {
                    let sample = ttsText.trimmingCharacters(
                        in: .whitespacesAndNewlines)
                    TTSEngine.previewVoice(
                        text: sample.isEmpty
                            ? "Hi, this is your Cap voice." : sample,
                        rate: Float(ttsRate), pitch: Float(ttsPitch),
                        voiceIdentifier: ttsVoiceID.isEmpty ? nil : ttsVoiceID)
                } label: {
                    Label("Preview", systemImage: "play.circle")
                }
                .buttonStyle(.bordered).tint(CapTheme.accent)
                .disabled(store.isGeneratingTTS)
            }
            .onAppear { loadVoices() }
            .onDisappear { TTSEngine.stopPreview() }
            Button {
                let text = ttsSpeakableText(
                    typed: ttsText,
                    selectedKind: store.selectedOverlay?.kind,
                    selectedText: store.selectedOverlay?.text)
                guard !text.isEmpty else {
                    store.status = "Type text first"; return
                }
                // A voiceover with no clips has zero project
                // duration: it would be added inaudible and
                // unexportable, reported as success.
                guard !store.project.clips.isEmpty else {
                    store.status = "Add a clip first"; return
                }
                guard !store.isGeneratingTTS else { return }
                store.isGeneratingTTS = true
                TTSEngine.stopPreview()
                // Capture every input now: rate/pitch/voice read
                // inside the Task could pick up edits made while
                // the render was starting.
                let startAt = store.playhead
                let generation = store.generationToken
                let rate = Float(ttsClampedRate(ttsRate))
                let pitch = Float(ttsClampedPitch(ttsPitch))
                let voiceID = ttsVoiceID.isEmpty ? nil : ttsVoiceID
                let mediaDir = store.mediaDir
                Task {
                    defer { store.isGeneratingTTS = false }
                    guard let name = await TTSEngine.render(
                        text: text, rate: rate, pitch: pitch,
                        voiceIdentifier: voiceID, in: mediaDir) else {
                        store.status = "Text to speech failed"
                        return
                    }
                    guard generation == store.generationToken else {
                        // Rendered file belongs to no project now:
                        // delete it instead of orphaning it in media/.
                        try? FileManager.default.removeItem(
                            at: mediaDir.appendingPathComponent(name))
                        store.status = "Voice cancelled — project changed"
                        return
                    }
                    let added = await store.setMusic(
                        fileName: name, name: "TTS voice", voice: true,
                        start: startAt, stackIfOccupied: true)
                    if !added {
                        try? FileManager.default.removeItem(
                            at: mediaDir.appendingPathComponent(name))
                    }
                }
                store.status = "Generating voice…"
            } label: {
                Label(store.isGeneratingTTS
                      ? "Generating voice…" : "Generate voiceover",
                      systemImage: "waveform")
                    .frame(maxWidth: .infinity).padding(.vertical, 12)
                    .background(CapTheme.panelLight)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .foregroundColor(.white)
            }
            .disabled(store.isGeneratingTTS)
        }
    }
    /// System voices for the picker: current language first, then
    /// English voices, each group by name. A saved voice that the
    /// filter would hide is kept in the list so the picker still
    /// shows the current selection.
    private func loadVoices() {
        // Persisted rate/pitch outside the slider ranges left the
        // sliders pinned while Generate used the raw values.
        ttsRate = ttsClampedRate(ttsRate)
        ttsPitch = ttsClampedPitch(ttsPitch)
        guard ttsVoices.isEmpty else { return }
        let current = String(Locale.current.identifier.prefix(2))
            .lowercased()
        func rank(_ voice: AVSpeechSynthesisVoice) -> Int {
            let lang = voice.language.lowercased()
            if lang.hasPrefix(current) { return 0 }
            if lang.hasPrefix("en") { return 1 }
            return 2
        }
        var voices = AVSpeechSynthesisVoice.speechVoices()
            .filter { rank($0) < 2 }
            .sorted {
                rank($0) != rank($1) ? rank($0) < rank($1)
                    : $0.name < $1.name
            }
        if !ttsVoiceID.isEmpty,
           !voices.contains(where: { $0.identifier == ttsVoiceID }) {
            if let saved = AVSpeechSynthesisVoice(identifier: ttsVoiceID) {
                voices.insert(saved, at: 0)
            } else {
                // Saved voice no longer installed: the picker
                // selection matched no row and showed blank while
                // the engine silently fell back to the default.
                ttsVoiceID = ""
            }
        }
        ttsVoices = voices
    }
    private func overlayEditor(_ overlay: Overlay) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Selected text").font(.headline)
            TextField("Text", text: Binding(
                get: { overlay.text },
                set: { v in store.updateOverlay { $0.text = v } }), axis: .vertical)
                .textFieldStyle(.roundedBorder).lineLimit(1...3)
            HStack(spacing: 8) {
                ForEach(["Heavy", "Bold", "Rounded", "Serif", "Mono", "Italic"], id: \.self) { font in
                    Button(font) { store.updateOverlayDiscrete { $0.fontName = font } }
                        .font(.caption.bold())
                        .padding(.horizontal, 10).padding(.vertical, 7)
                        .background(overlay.fontName == font ? CapTheme.accent : CapTheme.panelLight)
                        .foregroundColor(overlay.fontName == font ? .black : .white)
                        .clipShape(Capsule())
                }
            }
            colorRow(title: "Color", current: overlay.colorHex) { hex in
                store.updateOverlayDiscrete { $0.colorHex = hex }
            }
            colorRow(title: "Stroke", current: overlay.strokeHex) { hex in
                store.updateOverlayDiscrete { $0.strokeHex = hex }
            }
            CapSlider(title: "Size", value: Binding(
                get: { overlay.fontSize },
                set: { v in store.updateOverlay { $0.fontSize = v } }),
                range: 24...220, format: "%.0f")
            CapSlider(title: "Stroke width", value: Binding(
                get: { overlay.strokeWidth },
                set: { v in store.updateOverlay { $0.strokeWidth = v } }),
                range: 0...14, format: "%.0f")
            CapSlider(title: "Spacing", value: Binding(
                get: { overlay.letterSpacing },
                set: { v in store.updateOverlay { $0.letterSpacing = v } }),
                range: 0...30, format: "%.0f")
            HStack(spacing: 8) {
                Text("Background").font(.subheadline)
                Button("None") {
                    store.updateOverlayDiscrete { $0.backgroundHex = nil }
                }
                .font(.caption.bold()).padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(overlay.backgroundHex == nil
                            ? CapTheme.accent : CapTheme.panelLight)
                .foregroundColor(overlay.backgroundHex == nil ? .black : .white)
                .clipShape(Capsule())
            }
            colorRow(title: "BG", current: overlay.backgroundHex ?? "") { hex in
                store.updateOverlayDiscrete { $0.backgroundHex = hex }
            }
            if overlay.kind == .caption {
                Toggle("Karaoke word highlight", isOn: Binding(
                    get: { overlay.karaoke },
                    set: { v in store.updateOverlayDiscrete { $0.karaoke = v } }))
                    .tint(CapTheme.accent)
            }
            OverlayPositionSliders(overlay: overlay)
            Button(role: .destructive) { store.deleteSelected() } label: {
                Label("Delete text", systemImage: "trash")
            }
        }
    }
    func colorRow(title: String, current: String,
                  action: @escaping (String) -> Void) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.subheadline).frame(width: 60, alignment: .leading)
            ForEach(["#FFFFFF", "#000000", "#FF1744", "#FFEB3B", "#00E5FF",
                     "#69F0AE", "#FF80AB", "#FFD54F", "#B388FF"], id: \.self) { hex in
                Button { action(hex) } label: {
                    Circle().fill(Color(CapRenderer.color(hex)))
                        .frame(width: 28, height: 28)
                        .overlay {
                            if current == hex {
                                Circle().stroke(CapTheme.accent, lineWidth: 3)
                            }
                        }
                }
            }
        }
    }
}

enum TTSEngine {
    /// The picked voice, falling back to en-US when the identifier
    /// is empty or that voice is no longer installed.
    static func voice(identifier: String?) -> AVSpeechSynthesisVoice? {
        if let identifier, !identifier.isEmpty,
           let picked = AVSpeechSynthesisVoice(identifier: identifier) {
            return picked
        }
        return AVSpeechSynthesisVoice(language: "en-US")
    }
    /// Retained so a preview keeps speaking after the tap; a new
    /// preview stops the previous one.
    private static var previewSynth: AVSpeechSynthesizer? = nil
    static func stopPreview() {
        previewSynth?.stopSpeaking(at: .immediate)
        previewSynth = nil
    }
    static func previewVoice(text: String, rate: Float, pitch: Float,
                             voiceIdentifier: String?) {
        previewSynth?.stopSpeaking(at: .immediate)
        // Playback category so the preview is audible even with
        // the silent switch on.
        try? AVAudioSession.sharedInstance().setCategory(
            .playback, options: .mixWithOthers)
        try? AVAudioSession.sharedInstance().setActive(true)
        let utterance = AVSpeechUtterance(string: text)
        utterance.rate = Float(ttsClampedRate(Double(rate)))
        utterance.pitchMultiplier = Float(ttsClampedPitch(Double(pitch)))
        utterance.voice = voice(identifier: voiceIdentifier)
        let synth = AVSpeechSynthesizer()
        previewSynth = synth
        synth.speak(utterance)
    }
    static func render(text: String, rate: Float, pitch: Float,
                       voiceIdentifier: String? = nil,
                       in dir: URL) async -> String? {
        let name = "tts-\(UUID().uuidString).wav"
        let url = dir.appendingPathComponent(name)
        let utterance = AVSpeechUtterance(string: text)
        utterance.rate = Float(ttsClampedRate(Double(rate)))
        utterance.pitchMultiplier = Float(ttsClampedPitch(Double(pitch)))
        utterance.voice = voice(identifier: voiceIdentifier)
        // Box retains the synthesizer for the whole render; a bare
        // local could be released mid-render, truncating the file.
        final class Box {
            let synth = AVSpeechSynthesizer()
            let lock = NSLock()
            var file: AVAudioFile? = nil
            var failed = false
            var finished = false
        }
        let box = Box()
        return await withCheckedContinuation { continuation in
            // Write callback and timeout race on different queues:
            // claim the finish under a lock or the continuation can
            // resume twice (crash). The callback also checks
            // `finished` under the same lock before touching the
            // file — after a timeout it used to keep writing (or
            // recreate the just-deleted file as an orphan).
            func finish(_ value: String?) {
                box.lock.lock()
                let already = box.finished
                box.finished = true
                var closing = box.file
                box.file = nil
                box.lock.unlock()
                guard !already else { return }
                if value == nil {
                    box.synth.stopSpeaking(at: .immediate)
                    closing = nil   // flush/close before deleting
                    try? FileManager.default.removeItem(at: url)
                }
                _ = closing
                continuation.resume(returning: value)
            }
            box.synth.write(utterance) { buffer in
                guard let pcm = buffer as? AVAudioPCMBuffer else { return }
                if pcm.frameLength == 0 {
                    // Terminator: success only if real audio was
                    // written. Close under the lock, finish after
                    // releasing it (finish takes the lock itself).
                    box.lock.lock()
                    let ok = !box.finished && !box.failed
                        && (box.file?.length ?? 0) > 0
                    let wasFinished = box.finished
                    box.file = nil
                    box.lock.unlock()
                    if !wasFinished { finish(ok ? name : nil) }
                    return
                }
                box.lock.lock()
                if !box.finished {
                    if box.file == nil {
                        do {
                            box.file = try AVAudioFile(
                                forWriting: url,
                                settings: pcm.format.settings)
                        } catch { box.failed = true }
                    }
                    do {
                        try box.file?.write(from: pcm)
                    } catch { box.failed = true }
                }
                box.lock.unlock()
            }
            // Timeout scaled to text length/rate (a fixed 60s
            // failed long slow text); still a failure, not a
            // silently truncated voiceover.
            let timeout = ttsRenderTimeoutSeconds(
                text: text, rate: Double(rate))
            DispatchQueue.main.asyncAfter(
                deadline: .now() + timeout) { finish(nil) }
        }
    }
}
// MARK: Overlay
struct OverlaySheet: View {
    @EnvironmentObject var store: CapStore
    var onImportPhotos: () -> Void
    var onImportFiles: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Add overlay").font(.headline)
            HStack(spacing: 10) {
                overlayButton("Video / Photo", "photo.on.rectangle") { onImportPhotos() }
                overlayButton("From Files", "folder") { onImportFiles() }
                overlayButton("Text", "textformat") { store.addText() }
                overlayButton("Sticker", "face.smiling") {
                    store.addOverlay(Overlay(kind: .sticker, symbol: "star.fill"))
                }
            }
            Text("Shapes").font(.headline)
            HStack(spacing: 10) {
                ForEach([("rect", "square.fill"), ("ellipse", "circle.fill"),
                         ("triangle", "triangle.fill"), ("line", "minus")], id: \.0) { shape, icon in
                    overlayButton(shape.capitalized, icon) {
                        var o = Overlay(kind: .shape, symbol: shape)
                        o.colorHex = "#00C7D1"
                        store.addOverlay(o)
                    }
                }
            }
            Text("Overlays sit on the row under your clips. Tap one in the timeline, then style it in Text / Stickers (shapes too) / Animation / Keyframe.")
                .font(.caption).foregroundColor(CapTheme.textDim)
        }
    }
    private func overlayButton(_ title: String, _ icon: String,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 20))
                Text(title).font(.caption2).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 14)
            .background(CapTheme.panelLight)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .foregroundColor(.white)
        }
    }
}

// MARK: Effects / Filters / Adjust
struct EffectsSheet: View {
    @EnvironmentObject var store: CapStore
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let clip = store.selectedClip {
                ChipGrid(items: EffectKind.allCases, title: { $0.rawValue },
                         icon: { $0.icon },
                         selected: { clip.effect == $0 }) { effect in
                    store.updateClipDiscrete {
                        $0.effect = effect
                        // A key/cutout at the generic 0.7 default
                        // looks broken (partial ghost); start full.
                        if effect == .chromaKey || effect == .personCutout {
                            $0.effectAmount = 1
                        } else if effect != .none {
                            // Picking a new effect at intensity 0
                            // (left over from the last one) showed
                            // a highlighted chip and no effect.
                            $0.effectAmount = restoredPickAmount(
                                current: $0.effectAmount, fallback: 0.7)
                        }
                    }
                }
                if pickedAmountIsInvisible(isNone: clip.effect == .none,
                                           amount: clip.effectAmount) {
                    Text("Intensity is 0 — the effect is invisible. Raise it to see \(clip.effect.rawValue).")
                        .font(.caption).foregroundColor(CapTheme.textDim)
                }
                CapSlider(title: "Intensity", value: Binding(
                    get: { clip.effectAmount },
                    set: { v in store.updateClip { $0.effectAmount = v } }), range: 0...1)
                if clip.effect == .chromaKey {
                    CapSlider(title: "Key hue", value: Binding(
                        get: { clip.chromaHue },
                        set: { v in store.updateClip { $0.chromaHue = v } }),
                        range: 0...360, format: "%.0f°")
                }
                Button("Apply effect to all clips") {
                    let effect = clip.effect, amount = clip.effectAmount
                    let hue = clip.chromaHue
                    store.applyToAllClips {
                        $0.effect = effect; $0.effectAmount = amount
                        $0.chromaHue = hue
                    }
                }
                .buttonStyle(.bordered).tint(CapTheme.accent)
            } else { SelectClipNote() }
        }
    }
}

struct FiltersSheet: View {
    @EnvironmentObject var store: CapStore
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let clip = store.selectedClip {
                ChipGrid(items: FilterKind.allCases, title: { $0.rawValue },
                         icon: { _ in "camera.filters" },
                         selected: { clip.filter == $0 }) { filter in
                    store.updateClipDiscrete {
                        $0.filter = filter
                        if filter != .none {
                            $0.filterAmount = restoredPickAmount(
                                current: $0.filterAmount, fallback: 1)
                        }
                    }
                }
                if pickedAmountIsInvisible(isNone: clip.filter == .none,
                                           amount: clip.filterAmount) {
                    Text("Intensity is 0 — the filter is invisible. Raise it to see \(clip.filter.rawValue).")
                        .font(.caption).foregroundColor(CapTheme.textDim)
                }
                CapSlider(title: "Intensity", value: Binding(
                    get: { clip.filterAmount },
                    set: { v in store.updateClip { $0.filterAmount = v } }), range: 0...1)
                Button("Apply filter to all clips") {
                    let filter = clip.filter, amount = clip.filterAmount
                    store.applyToAllClips { $0.filter = filter; $0.filterAmount = amount }
                }
                .buttonStyle(.bordered).tint(CapTheme.accent)
            } else { SelectClipNote() }
        }
    }
}

struct AdjustSheet: View {
    @EnvironmentObject var store: CapStore
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let clip = store.selectedClip {
                adjustSlider("Brightness", clip, \.brightness, -0.5...0.5)
                adjustSlider("Contrast", clip, \.contrast, 0.5...1.5)
                adjustSlider("Saturation", clip, \.saturation, 0...2)
                adjustSlider("Exposure", clip, \.exposure, -2...2)
                adjustSlider("Temperature", clip, \.temperature, -1...1)
                adjustSlider("Tint", clip, \.tint, -1...1)
                adjustSlider("Hue", clip, \.hue, -180...180)
                adjustSlider("Sharpen", clip, \.sharpen, 0...1)
                adjustSlider("Vignette", clip, \.vignette, 0...1)
                adjustSlider("Grain", clip, \.grain, 0...1)
                adjustSlider("Fade", clip, \.fade, 0...1)
                adjustSlider("Highlights", clip, \.highlights, -1...1)
                adjustSlider("Shadows", clip, \.shadows, -1...1)
                HStack(spacing: 10) {
                    Button("Reset") {
                        store.updateClipDiscrete { $0.adjust = Adjust() }
                    }
                    .buttonStyle(.bordered).tint(CapTheme.accent)
                    Button("Apply to all clips") {
                        let adjust = clip.adjust
                        store.applyToAllClips { $0.adjust = adjust }
                    }
                    .buttonStyle(.bordered).tint(CapTheme.accent)
                }
            } else { SelectClipNote() }
        }
    }
    private func adjustSlider(_ title: String, _ clip: Clip,
                              _ keyPath: WritableKeyPath<Adjust, Double>,
                              _ range: ClosedRange<Double>) -> some View {
        CapSlider(title: title, value: Binding(
            get: { clip.adjust[keyPath: keyPath] },
            set: { v in store.updateClip { $0.adjust[keyPath: keyPath] = v } }),
            range: range)
    }
}

// MARK: Animation / Speed / Keyframe
struct AnimationSheet: View {
    @EnvironmentObject var store: CapStore
    @State private var slot = "In"
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                ForEach(["In", "Out", "Combo"], id: \.self) { name in
                    Button(name) { slot = name }
                        .font(.subheadline.bold())
                        .padding(.horizontal, 18).padding(.vertical, 8)
                        .background(slot == name ? CapTheme.accent : CapTheme.panelLight)
                        .foregroundColor(slot == name ? .black : .white)
                        .clipShape(Capsule())
                }
            }
            let current = currentAnimation
            ChipGrid(items: AnimationKind.allCases, title: { $0.rawValue },
                     icon: { _ in "wand.and.stars" },
                     selected: { current != nil && current == $0 }) { kind in
                apply(kind)
            }
            if let duration = currentAnimationDuration {
                CapSlider(title: "Duration", value: Binding(
                    get: { duration },
                    set: { v in setAnimationDuration(v) }),
                    range: 0.1...2, format: "%.1fs")
            }
            Text(current == nil
                 ? "Tap a clip or overlay in the timeline first."
                 : slot == "Combo"
                 ? "Combo loops for the whole clip or overlay."
                 : "Applies to the selected clip or overlay.")
                .font(.caption).foregroundColor(CapTheme.textDim)
        }
    }
    /// Nil with nothing selected: returning .none highlighted the
    /// None chip as if an animation choice were applied.
    private var currentAnimation: AnimationKind? {
        if let clip = store.selectedClip {
            switch slot {
            case "Out": return clip.animationOut
            case "Combo": return clip.animationCombo
            default: return clip.animationIn
            }
        }
        if let overlay = store.selectedOverlay {
            switch slot {
            case "Out": return overlay.animationOut
            case "Combo": return overlay.animationCombo
            default: return overlay.animationIn
            }
        }
        return nil
    }
    private var currentAnimationDuration: Double? {
        if let clip = store.selectedClip { return clip.animationDuration }
        if let overlay = store.selectedOverlay {
            return overlay.animationDuration
        }
        return nil
    }
    private func setAnimationDuration(_ v: Double) {
        if store.selectedClip != nil {
            store.updateClip { $0.animationDuration = v }
        } else if store.selectedOverlay != nil {
            store.updateOverlay { $0.animationDuration = v }
        }
    }
    private func seekToAnimationPreview() {
        let window = currentAnimationDuration ?? 0.5
        if let clip = store.selectedClip {
            let start: Double
            if let idx = store.project.clips.firstIndex(
                where: { $0.id == clip.id }) {
                start = store.project.clipStart(idx)
            } else {
                start = clip.startTime
            }
            store.playhead = slot == "Out"
                ? max(start, start + clip.duration - window)
                : start
        } else if let overlay = store.selectedOverlay {
            store.playhead = slot == "Out"
                ? max(overlay.start, overlay.end - window)
                : overlay.start
        }
        store.playhead = min(max(store.playhead, 0),
                             store.project.duration)
    }
    private func apply(_ kind: AnimationKind) {
        if store.selectedClip != nil {
            store.updateClipDiscrete {
                switch slot {
                case "Out": $0.animationOut = kind
                case "Combo": $0.animationCombo = kind
                default: $0.animationIn = kind
                }
            }
        } else if store.selectedOverlay != nil {
            store.updateOverlayDiscrete {
                switch slot {
                case "Out": $0.animationOut = kind
                case "Combo": $0.animationCombo = kind
                default: $0.animationIn = kind
                }
            }
        } else {
            store.status = "Select a clip or overlay first"
            return
        }
        seekToAnimationPreview()
    }
}

struct SpeedSheet: View {
    @EnvironmentObject var store: CapStore
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let clip = store.selectedClip {
                Text("Normal speed").font(.headline)
                HStack(spacing: 8) {
                    ForEach([0.1, 0.25, 0.5, 1.0, 1.5, 2.0, 4.0, 10.0], id: \.self) { speed in
                        Button(String(format: "%gx", speed)) {
                            store.updateClipDiscrete {
                                $0.speed = speed; $0.speedCurve = .normal
                            }
                        }
                        .font(.caption.bold())
                        .padding(.horizontal, 11).padding(.vertical, 8)
                        .background(abs(clip.speed - speed) < 0.01
                                    && clip.speedCurve == .normal
                                    ? CapTheme.accent : CapTheme.panelLight)
                        .foregroundColor(abs(clip.speed - speed) < 0.01
                                         && clip.speedCurve == .normal ? .black : .white)
                        .clipShape(Capsule())
                    }
                }
                CapSlider(title: "Speed", value: Binding(
                    get: { clip.speed },
                    set: { v in store.updateClip { $0.speed = v } }),
                    range: 0.1...10, format: "%.1fx")
                Text("Curve speed").font(.headline)
                ChipGrid(items: SpeedCurve.allCases, title: { $0.rawValue },
                         icon: { _ in "chart.xyaxis.line" },
                         selected: { clip.speedCurve == $0 }) { curve in
                    store.updateClipDiscrete { $0.speedCurve = curve }
                }
            } else { SelectClipNote() }
        }
    }
}

struct KeyframeSheet: View {
    @EnvironmentObject var store: CapStore
    var body: some View {
        let inside = store.playheadInsideKeyframeItem
        let keyframeCount = store.selectedClip?.keyframes.count
            ?? store.selectedOverlay?.keyframes.count ?? 0
        VStack(alignment: .leading, spacing: 16) {
            Text("Keyframes animate position, scale, rotation and opacity between diamond points.")
                .font(.caption).foregroundColor(CapTheme.textDim)
            HStack(spacing: 10) {
                Button {
                    store.addKeyframe()
                } label: {
                    Label("Add keyframe at playhead", systemImage: "diamond.fill")
                        .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 13)
                        .background(CapTheme.accent).foregroundColor(.black)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                }
                Button("Clear") { store.clearKeyframes() }
                    .buttonStyle(.bordered).tint(.red)
                    .disabled(keyframeCount == 0)
            }
            if keyframeCount > 0 {
                HStack(spacing: 10) {
                    Button {
                        store.jumpToAdjacentKeyframe(forward: false)
                    } label: {
                        Label("Previous", systemImage: "diamond")
                    }
                    Button {
                        store.deleteKeyframeAtPlayhead()
                    } label: {
                        Label("Delete at playhead", systemImage: "trash")
                    }
                    .tint(.red)
                    Button {
                        store.jumpToAdjacentKeyframe(forward: true)
                    } label: {
                        Label("Next", systemImage: "diamond.fill")
                    }
                }
                .buttonStyle(.bordered).tint(CapTheme.accent)
            }
            if !inside, let range = store.keyframeItemRange {
                // Add/sliders clamp to the item's edge out here, so
                // they edited its first/last keyframe while it was
                // off screen. Say so and offer the jump instead.
                HStack(spacing: 10) {
                    Text("Playhead is outside the selected item — keyframe controls are paused.")
                        .font(.caption).foregroundColor(CapTheme.textDim)
                    Spacer()
                    Button("Go to start") { store.playhead = range.start }
                        .buttonStyle(.bordered).tint(CapTheme.accent)
                }
            }
            if let clip = store.selectedClip {
                Text("\(clip.keyframes.count) keyframes on \(clip.name)")
                    .font(.subheadline)
                VStack(spacing: 10) {
                    CapSlider(title: "Position X", value: Binding(
                        get: { store.clipTransformValue(.x) },
                        set: { store.setClipTransformValue(.x, $0) }),
                        range: -0.1...1.1)
                    CapSlider(title: "Position Y", value: Binding(
                        get: { store.clipTransformValue(.y) },
                        set: { store.setClipTransformValue(.y, $0) }),
                        range: -0.1...1.1)
                    CapSlider(title: "Scale", value: Binding(
                        get: { store.clipTransformValue(.scale) },
                        set: { store.setClipTransformValue(.scale, $0) }),
                        range: 0.3...3)
                    CapSlider(title: "Rotation", value: Binding(
                        get: { store.clipTransformValue(.rotation) },
                        set: { store.setClipTransformValue(.rotation, $0) }),
                        range: -180...180, format: "%.0f°")
                    CapSlider(title: "Opacity", value: Binding(
                        get: { store.clipTransformValue(.opacity) },
                        set: { store.setClipTransformValue(.opacity, $0) }),
                        range: 0...1)
                }
                .disabled(!inside)
                .opacity(inside ? 1 : 0.4)
                Text("Tip: add a keyframe, move the playhead, then change position/scale/rotation/opacity — the sliders write a keyframe at the playhead and Cap animates between them.")
                    .font(.caption).foregroundColor(CapTheme.textDim)
            } else if let overlay = store.selectedOverlay {
                Text("\(overlay.keyframes.count) keyframes on overlay")
                    .font(.subheadline)
                OverlayPositionSliders(overlay: overlay,
                                       transformEnabled: inside)
                Text("Tip: add a keyframe, move the playhead, then change position/scale/rotation/opacity — the sliders write a keyframe at the playhead and Cap animates between them.")
                    .font(.caption).foregroundColor(CapTheme.textDim)
            } else { SelectClipNote(itemNoun: "clip or overlay") }
        }
    }
}

// MARK: Captions
struct CaptionsSheet: View {
    @EnvironmentObject var store: CapStore
    @State private var manualText = ""
    // Busy lives on the store (store.isGeneratingCaptions):
    // recreating this sheet reset a @State flag and let a second
    // recognition run race the first.
    @State private var showCaptionImporter = false
    @State private var captionSourceID = ""
    @State private var srtExportURL: URL? = nil
    @State private var vttExportURL: URL? = nil
    private var captions: [Overlay] {
        store.project.overlays.filter { $0.kind == .caption }
    }
    /// Changes whenever caption timing/text changes, so the export
    /// files below are rewritten before they can be shared stale.
    private var captionSignature: String {
        captions.map { "\($0.start)-\($0.end)-\($0.text)" }
            .joined(separator: "|")
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Button {
                guard !store.isGeneratingCaptions else { return }
                store.isGeneratingCaptions = true
                Task {
                    await autoCaptions()
                    store.isGeneratingCaptions = false
                }
            } label: {
                Label(store.isGeneratingCaptions
                      ? "Listening…" : "Auto captions (free)",
                      systemImage: "captions.bubble.fill")
                    .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 14)
                    .background(CapTheme.accent).foregroundColor(.black)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
            }
            .disabled(store.isGeneratingCaptions)
            let sourceOptions = captionSourceOptions(project: store.project)
            if sourceOptions.count > 1 {
                Picker("Caption source", selection: Binding(
                    get: {
                        sourceOptions.contains { $0.id == captionSourceID }
                            ? captionSourceID
                            : (sourceOptions.first?.id ?? "")
                    },
                    set: { captionSourceID = $0 })) {
                    ForEach(sourceOptions) { option in
                        Text(option.label).tag(option.id)
                    }
                }
                .tint(CapTheme.accent)
            }
            Text("Uses speech recognition on the chosen voice/music/clip audio, on-device where available. Captions land on the overlay row — tap to restyle.")
                .font(.caption).foregroundColor(CapTheme.textDim)
            Divider().background(Color.white.opacity(0.12))
            Text("Manual caption").font(.headline)
            TextField("Caption text", text: $manualText)
                .textFieldStyle(.roundedBorder)
            Button("Add caption at playhead") {
                let text = manualText.trimmingCharacters(in: .whitespaces)
                guard !text.isEmpty else {
                    store.status = "Type a caption first"; return
                }
                var o = Overlay(kind: .caption, text: text, y: 0.82)
                o.fontName = "Bold"; o.fontSize = 52
                o.backgroundHex = "#000000"; o.strokeWidth = 0
                store.addOverlay(o)
                manualText = ""
            }
            .buttonStyle(.bordered).tint(CapTheme.accent)
            Button("Restyle all captions (highlight)") {
                store.restyleAllCaptions()
            }
            .buttonStyle(.bordered).tint(CapTheme.accent)
            Button("Delete all captions", role: .destructive) {
                store.deleteAllCaptions()
            }
            .buttonStyle(.bordered).tint(.red)
            Divider().background(Color.white.opacity(0.12))
            Text("Karaoke captions").font(.headline)
            Toggle("Highlight spoken word (all captions)", isOn: Binding(
                get: { !captions.isEmpty && captions.allSatisfy { $0.karaoke } },
                set: { v in store.setKaraokeForAllCaptions(v) }))
                .tint(CapTheme.accent)
                .disabled(captions.isEmpty)
            if let selected = store.selectedOverlay,
               selected.kind == .caption {
                Toggle("Karaoke for selected caption", isOn: Binding(
                    get: { selected.karaoke },
                    set: { v in
                        store.updateOverlayDiscrete { $0.karaoke = v }
                    }))
                    .tint(CapTheme.accent)
            }
            Text("The word being spoken lights up as the caption plays, in preview and export.")
                .font(.caption).foregroundColor(CapTheme.textDim)
            Divider().background(Color.white.opacity(0.12))
            Text("Import / export captions").font(.headline)
            Button {
                showCaptionImporter = true
            } label: {
                Label("Import SRT / VTT file",
                      systemImage: "square.and.arrow.down")
            }
            .buttonStyle(.bordered).tint(CapTheme.accent)
            HStack(spacing: 10) {
                if let srtExportURL {
                    ShareLink(item: srtExportURL) {
                        Label("Export SRT", systemImage: "square.and.arrow.up")
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .background(CapTheme.panelLight)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            .foregroundColor(.white)
                    }
                } else {
                    Button("Export SRT") {
                        store.status = "No captions to export"
                    }
                    .buttonStyle(.bordered).tint(CapTheme.accent)
                }
                if let vttExportURL {
                    ShareLink(item: vttExportURL) {
                        Label("Export VTT", systemImage: "square.and.arrow.up")
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .background(CapTheme.panelLight)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            .foregroundColor(.white)
                    }
                } else {
                    Button("Export VTT") {
                        store.status = "No captions to export"
                    }
                    .buttonStyle(.bordered).tint(CapTheme.accent)
                }
            }
            Text(captions.isEmpty
                 ? "Importing replaces the current captions."
                 : "\(captions.count) captions — importing replaces them; export shares a subtitle file.")
                .font(.caption).foregroundColor(CapTheme.textDim)
        }
        .onAppear { refreshCaptionExports() }
        .onChange(of: captionSignature) { _ in refreshCaptionExports() }
        .fileImporter(
            isPresented: $showCaptionImporter,
            allowedContentTypes: ([UTType(filenameExtension: "srt"),
                                   UTType(filenameExtension: "vtt"),
                                   UTType.plainText] as [UTType?])
                .compactMap { $0 },
            allowsMultipleSelection: false) { result in
            guard case .success(let urls) = result,
                  let url = urls.first else { return }
            importCaptionFile(url)
        }
    }
    /// Read a picked .srt/.vtt file (security-scoped, like media
    /// import) and hand its text to the store.
    private func importCaptionFile(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else {
            store.status = "Could not read that caption file"; return
        }
        // UTF-8 normally; UTF-16 covers Windows-exported subtitle files.
        guard let text = String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .utf16) else {
            store.status = "Could not read that caption file"; return
        }
        store.importCaptions(fromText: text)
    }
    /// Write shareable .srt/.vtt temp files for the current captions
    /// (nil when there is nothing to export).
    private func refreshCaptionExports() {
        func write(_ text: String?, _ name: String) -> URL? {
            guard let text else { return nil }
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent(name)
            do {
                try text.write(to: url, atomically: true, encoding: .utf8)
                return url
            } catch { return nil }
        }
        srtExportURL = write(store.exportSRT(), "cap-captions.srt")
        vttExportURL = write(store.exportVTT(), "cap-captions.vtt")
    }
    private func autoCaptions() async {
        // Source carries its full timeline mapping (trim/speed/position),
        // not just an offset: recognition timestamps are source seconds.
        // The picker chooses among voice/music/stacked audio/clips;
        // default is the first option (voice slot first).
        let options = captionSourceOptions(project: store.project)
        guard let source = options.first(where: { $0.id == captionSourceID })
                ?? options.first else {
            store.status = "Add voice, music or a clip first"; return
        }
        let generation = store.generationToken
        let authorized = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
        guard authorized else {
            store.status = "Speech permission denied"; return
        }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
              recognizer.isAvailable else {
            store.status = "Speech recognizer unavailable"; return
        }
        store.status = "Listening to \(source.label)…"
        let request = SFSpeechURLRecognitionRequest(
            url: store.mediaURL(source.fileName))
        request.shouldReportPartialResults = false
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }
        enum Outcome {
            case lines([(start: Double, end: Double, text: String)])
            case failed(String)
        }
        let outcome: Outcome = await withCheckedContinuation { continuation in
            var done = false
            func finish(_ value: Outcome) {
                guard !done else { return }
                done = true; continuation.resume(returning: value)
            }
            let task = recognizer.recognitionTask(with: request) { result, error in
                if let result, result.isFinal {
                    // Group ~4 words, but break on pauses, long lines
                    // and sentence ends so captions don't hang in silence.
                    // Drop speech trimmed out of the source: it maps
                    // outside the audible window and used to caption
                    // into the project at wrong times.
                    let segments = result.bestTranscription.segments.filter {
                        $0.timestamp + $0.duration > source.trimStart
                            && $0.timestamp < source.sourceEnd
                    }
                    var grouped: [(Double, Double, String)] = []
                    var bucket: [SFTranscriptionSegment] = []
                    func flush() {
                        guard let first = bucket.first, let last = bucket.last
                        else { return }
                        grouped.append((source.map(first.timestamp),
                                        source.map(last.timestamp + last.duration),
                                        bucket.map(\.substring)
                                            .joined(separator: " ")))
                        bucket = []
                    }
                    for segment in segments {
                        if let last = bucket.last {
                            let gap = segment.timestamp
                                - (last.timestamp + last.duration)
                            let span = segment.timestamp + segment.duration
                                - (bucket.first?.timestamp ?? segment.timestamp)
                            if gap > 0.6 || span > 2.5 { flush() }
                        }
                        bucket.append(segment)
                        let word = segment.substring
                        if bucket.count >= 4 || word.hasSuffix(".")
                            || word.hasSuffix("!") || word.hasSuffix("?") {
                            flush()
                        }
                    }
                    flush()
                    finish(.lines(grouped))
                } else if let error {
                    finish(.failed(error.localizedDescription))
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 120) {
                if !done {
                    task.cancel()
                    finish(.failed("timed out — try a shorter source"))
                }
            }
        }
        guard generation == store.generationToken else {
            store.status = "Captions cancelled — project changed"; return
        }
        switch outcome {
        case .lines(let lines): store.addCaptions(lines)
        case .failed(let why): store.status = "Auto captions failed: \(why)"
        }
    }
}

// MARK: Stickers
struct StickersSheet: View {
    @EnvironmentObject var store: CapStore
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Stickers").font(.headline)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 54), spacing: 10)], spacing: 10) {
                ForEach(StickerCatalog.symbols, id: \.self) { symbol in
                    Button {
                        var o = Overlay(kind: .sticker, symbol: symbol)
                        o.colorHex = "#FFD54F"
                        store.addOverlay(o)
                    } label: {
                        Image(systemName: symbol).font(.system(size: 26))
                            .frame(maxWidth: .infinity).padding(.vertical, 14)
                            .background(CapTheme.panelLight)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                            .foregroundColor(.yellow)
                    }
                }
            }
            Text("Emoji stickers").font(.headline)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 54), spacing: 10)], spacing: 10) {
                ForEach(StickerCatalog.emoji, id: \.self) { emoji in
                    Button {
                        store.addOverlay(Overlay(kind: .sticker,
                                                 symbol: "emoji:\(emoji)"))
                    } label: {
                        Text(emoji).font(.system(size: 28))
                            .frame(maxWidth: .infinity).padding(.vertical, 10)
                            .background(CapTheme.panelLight)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                }
            }
            // Shapes style here too: they were addable from Overlay
            // but had no color/size/delete controls anywhere.
            if let overlay = store.selectedOverlay,
               overlay.kind == .sticker || overlay.kind == .shape {
                Text(overlay.kind == .shape ? "Selected shape"
                                            : "Selected sticker")
                    .font(.headline)
                if overlay.kind == .shape {
                    HStack(spacing: 8) {
                        ForEach([("rect", "square.fill"),
                                 ("ellipse", "circle.fill"),
                                 ("triangle", "triangle.fill"),
                                 ("line", "minus")], id: \.0) { shape, icon in
                            Button {
                                store.updateOverlayDiscrete {
                                    $0.symbol = shape
                                }
                            } label: {
                                Image(systemName: icon)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .background(overlay.symbol == shape
                                                ? CapTheme.accent
                                                : CapTheme.panelLight)
                                    .foregroundColor(overlay.symbol == shape
                                                     ? .black : .white)
                                    .clipShape(RoundedRectangle(
                                        cornerRadius: 10))
                            }
                        }
                    }
                }
                OverlayPositionSliders(overlay: overlay)
                // Emoji ignore tint; showing the color row for them
                // promised a change that never rendered.
                if !overlay.symbol.hasPrefix("emoji:") {
                    OverlayColorRow(title: "Color",
                                    current: overlay.colorHex) { hex in
                        store.updateOverlayDiscrete { $0.colorHex = hex }
                    }
                }
                HStack(spacing: 10) {
                    Button { store.duplicateSelected() } label: {
                        Label("Duplicate",
                              systemImage: "plus.square.on.square")
                    }
                    Spacer()
                    Button(role: .destructive) {
                        store.deleteSelected()
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
            } else {
                Text("Tap a sticker or shape in the timeline to style it here.")
                    .font(.caption).foregroundColor(CapTheme.textDim)
            }
        }
    }
}

// MARK: Canvas
struct CanvasSheet: View {
    @EnvironmentObject var store: CapStore
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Ratio").font(.headline)
            // Wrapping grid: a single row of 7 ratio buttons
            // overflowed the phone width.
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 10)],
                      spacing: 10) {
                ForEach(CanvasRatio.allCases) { ratio in
                    Button(ratio.rawValue) {
                        store.mutate { $0.ratio = ratio }
                    }
                    .font(.subheadline.bold())
                    .frame(maxWidth: .infinity).padding(.vertical, 10)
                    .background(store.project.ratio == ratio
                                ? CapTheme.accent : CapTheme.panelLight)
                    .foregroundColor(store.project.ratio == ratio ? .black : .white)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                }
            }
            Text("Clip framing").font(.headline)
            HStack(spacing: 10) {
                framingButton("Fill canvas", fitWhole: false)
                framingButton("Fit whole clip", fitWhole: true)
            }
            Text(store.project.fitWholeClip
                 ? "Whole clip stays visible; the background below fills the rest."
                 : "Clips cover the canvas and the overflow is cropped. Pick Fit to show the background.")
                .font(.caption).foregroundColor(CapTheme.textDim)
            Toggle("Blurred background fill", isOn: Binding(
                get: { store.project.backgroundBlur },
                set: { v in store.mutate { $0.backgroundBlur = v } }))
                .tint(CapTheme.accent)
            Text("Background color").font(.headline)
            HStack(spacing: 10) {
                ForEach(["#000000", "#FFFFFF", "#101018", "#1A237E", "#4A148C",
                         "#004D40", "#BF360C"], id: \.self) { hex in
                    Button {
                        store.mutate { $0.backgroundHex = hex; $0.backgroundBlur = false }
                    } label: {
                        Circle().fill(Color(CapRenderer.color(hex)))
                            .frame(width: 36, height: 36)
                            .overlay {
                                // Ring only when this color is what
                                // actually shows (blur off).
                                if !store.project.backgroundBlur,
                                   store.project.backgroundHex == hex {
                                    Circle().stroke(CapTheme.accent, lineWidth: 3)
                                }
                            }
                    }
                }
            }
            ColorPicker("Custom color", selection: Binding(
                get: { Color(CapRenderer.color(store.project.backgroundHex)) },
                set: { color in
                    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                    UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
                    let hex = String(format: "#%02X%02X%02X",
                                     Int(min(max(r, 0), 1) * 255),
                                     Int(min(max(g, 0), 1) * 255),
                                     Int(min(max(b, 0), 1) * 255))
                    store.mutateContinuous {
                        $0.backgroundHex = hex; $0.backgroundBlur = false
                    }
                }), supportsOpacity: false)
                .tint(CapTheme.accent)
            Text("Frame rate").font(.headline)
            HStack(spacing: 10) {
                ForEach([24, 30, 60], id: \.self) { fps in
                    Button("\(fps)fps") { store.mutate { $0.fps = fps } }
                        .font(.subheadline.bold())
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(store.project.fps == fps
                                    ? CapTheme.accent : CapTheme.panelLight)
                        .foregroundColor(store.project.fps == fps ? .black : .white)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
            }
        }
    }
    private func framingButton(_ title: String, fitWhole: Bool) -> some View {
        Button(title) { store.mutate { $0.fitWholeClip = fitWhole } }
            .font(.subheadline.bold())
            .frame(maxWidth: .infinity).padding(.vertical, 10)
            .background(store.project.fitWholeClip == fitWhole
                        ? CapTheme.accent : CapTheme.panelLight)
            .foregroundColor(store.project.fitWholeClip == fitWhole
                             ? .black : .white)
            .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}

// MARK: AI tools (on-device approximations, honest labels)
struct AISheet: View {
    @EnvironmentObject var store: CapStore
    var onOpenTool: (CapTool) -> Void = { _ in }
    // Script draft + building flag live on the store: recreating
    // this sheet wiped the draft and reset the guard, so a second
    // Build stacked duplicate scenes and voice over the first.
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("AI tools — free, on-device").font(.headline)
            aiEffectButton("Remove background (person)",
                           "person cutout; main clips show blurred fill behind",
                           "person.crop.rectangle.badge.plus", .personCutout)
            aiEffectButton("Retouch", "on-device smoothing",
                           "face.smiling", .retouch)
            aiEffectButton("Relight", "brightness / shadow lift",
                           "lightbulb.fill", .relight)
            aiButton("Auto captions", "captions.bubble.fill") {
                onOpenTool(.captions)
            }
            aiButton("Auto beats + split at beats", "metronome") {
                // Chain detection into the split the label promises
                // (it used to only detect). autoBeats snapshots
                // before applying beats, so beats+split undo as one.
                store.autoBeats { count in
                    if count > 0 {
                        store.splitClipsAtBeats(pushUndoSnapshot: false)
                    }
                }
            }
            aiButton("Split clip into 30s parts", "scissors") {
                splitIntoShorts()
            }
            Divider().background(Color.white.opacity(0.12))
            Text("Script to video — gradient scenes + captions + voice").font(.headline)
            TextField("One line per scene…", text: Binding(
                get: { store.scriptDraft },
                set: { store.scriptDraft = $0 }), axis: .vertical)
                .textFieldStyle(.roundedBorder).lineLimit(3...6)
            Button {
                scriptToVideo()
            } label: {
                Label(store.isBuildingScript ? "Building…" : "Build from script",
                      systemImage: "wand.and.stars")
                    .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 13)
                    .background(CapTheme.accent).foregroundColor(.black)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
            }
            .disabled(store.isBuildingScript)
            Text("Cloud AI generation, AI avatars and big asset libraries need their servers/accounts — Cap does everything that can run free on your phone.")
                .font(.caption).foregroundColor(CapTheme.textDim)
        }
    }
    /// Toggle an AI effect on the selected clip: says so when
    /// nothing is selected (Retouch/Relight used to no-op
    /// silently), resets intensity (a prior 0 made "on"
    /// invisible), and tapping again turns it off.
    private func aiEffectButton(_ title: String, _ subtitle: String,
                                _ icon: String,
                                _ effect: EffectKind) -> some View {
        let isOn = store.selectedClip?.effect == effect
        return aiButton(title, icon, subtitle: subtitle, selected: isOn) {
            guard store.selectedClip != nil else {
                store.status = "Select a clip first"; return
            }
            if isOn {
                store.updateClipDiscrete { $0.effect = .none }
                store.status = "\(title) off"
            } else {
                store.updateClipDiscrete {
                    $0.effect = effect; $0.effectAmount = 1
                }
                store.status = "\(title) on"
            }
        }
    }
    private func aiButton(_ title: String, _ icon: String,
                          subtitle: String? = nil, selected: Bool = false,
                          action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon).foregroundColor(CapTheme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline)
                    if let subtitle {
                        Text(subtitle).font(.caption2)
                            .foregroundColor(CapTheme.textDim)
                    }
                }
                Spacer()
                if selected {
                    Image(systemName: "checkmark")
                        .foregroundColor(CapTheme.accent)
                }
                Text("FREE").font(.caption2.bold()).foregroundColor(CapTheme.accent)
            }
            .padding(14)
            .background(CapTheme.panelLight)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .foregroundColor(.white)
        }
    }
    private func splitIntoShorts() {
        guard let clip = store.selectedClip,
              let idx = store.project.clips.firstIndex(where: { $0.id == clip.id })
        else { store.status = "Select a long main clip first"; return }
        let pieces = shortsPieces(clip)
        guard pieces.count > 1 else {
            store.status = "Clip is already 30s or shorter"; return
        }
        store.pushUndo()
        store.project.clips.replaceSubrange(idx...idx, with: pieces)
        store.selectedClipID = pieces.first?.id
        store.save()
        store.status = "Split into \(pieces.count) parts (30s each, last may be shorter)"
    }
    private func scriptToVideo() {
        guard !store.isBuildingScript else { return }
        let lines = store.scriptDraft.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else { store.status = "Write a script first"; return }
        // Gradient background image clip.
        let size = CGSize(width: 1080, height: 1920)
        // scale 1: default screen scale made this a 3240x5760 PNG.
        let bgFormat = UIGraphicsImageRendererFormat()
        bgFormat.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: bgFormat)
            .image { ctx in
            let colors = [UIColor(white: 0.16, alpha: 1).cgColor,
                          UIColor(white: 0.05, alpha: 1).cgColor]
            let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                      colors: colors as CFArray, locations: [0, 1])!
            ctx.cgContext.drawLinearGradient(
                gradient, start: .zero,
                end: CGPoint(x: size.width, y: size.height), options: [])
        }
        guard let data = image.pngData() else {
            store.status = "Script build failed — background render"
            return
        }
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("script-bg-\(UUID().uuidString).png")
        try? data.write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }
        guard let stored = try? store.copyIntoMedia(tmp) else {
            store.status = "Script build failed — could not save background"
            return
        }
        let generation = store.generationToken
        // Scene length follows line length (~2.4 words/sec at TTS rate
        // 0.5) instead of a fixed 3s that desynced voice and captions.
        let sceneDurations = lines.map { line in
            min(12, max(1.5, Double(line.split(separator: " ").count) / 2.4))
        }
        let total = sceneDurations.reduce(0, +)
        store.isBuildingScript = true
        // One undo snapshot for the whole build (background +
        // captions + voice), not one per fragment.
        store.pushUndo()
        Task {
            defer { store.isBuildingScript = false }
            let added = await store.addClip(fileName: stored,
                                            name: "Script background",
                                            isImage: true,
                                            pushUndoSnapshot: false)
            guard added, generation == store.generationToken,
                  let bgID = store.selectedClipID else {
                store.status = "Script cancelled — project changed"; return
            }
            // addClip selected the new background clip; size it to the
            // script and remember where its scenes start.
            let sceneStart = store.project.clips.isEmpty ? 0
                : store.project.clipStart(store.project.clips.count - 1)
            store.updateClip { $0.trimEnd = total }
            var t = sceneStart
            for (line, dur) in zip(lines, sceneDurations) {
                var o = Overlay(kind: .caption, text: line, start: t,
                                duration: dur, y: 0.5)
                o.fontName = "Heavy"; o.fontSize = 84
                o.animationIn = .pop
                store.project.overlays.append(o)
                t += dur
            }
            store.save()
            let captionIDs = Set(store.project.overlays.suffix(lines.count).map(\.id))
            let joined = lines.joined(separator: ". ")
            if let name = await TTSEngine.render(text: joined, rate: 0.5,
                                                 pitch: 1, in: store.mediaDir) {
                // Revalidate after the render: if the background
                // was deleted/trimmed meanwhile, sceneStart is
                // stale and voice+captions would land wrong.
                guard generation == store.generationToken,
                      let bgIndex = store.project.clips
                        .firstIndex(where: { $0.id == bgID }) else {
                    store.project.overlays.removeAll {
                        captionIDs.contains($0.id)
                    }
                    store.save()
                    try? FileManager.default.removeItem(
                        at: store.mediaURL(name))
                    store.status = "Script voice cancelled — background removed"
                    return
                }
                // Voice starts with the scenes, not at 0 over old
                // clips, and stacks instead of replacing an
                // existing voiceover.
                let voiceAdded = await store.setMusic(
                    fileName: name, name: "Script voice", voice: true,
                    start: store.project.clipStart(bgIndex),
                    stackIfOccupied: true, pushUndoSnapshot: false)
                if voiceAdded {
                    store.status = "Script video built"
                } else {
                    try? FileManager.default.removeItem(
                        at: store.mediaURL(name))
                    store.status = "Script scenes built — voice failed"
                }
            } else {
                store.status = "Script scenes built — voice failed"
            }
        }
    }
}

// MARK: Project
struct ProjectSheet: View {
    @EnvironmentObject var store: CapStore
    @State private var nameText = ""
    @State private var pendingDelete: SavedProjectInfo? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Commit on submit, not per keystroke: the old binding
            // saved blank names and rewrote project files (and
            // re-rendered the preview) on every character.
            TextField("Project name", text: $nameText)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    store.renameCurrent(nameText)
                    // Show what actually stuck (blank rejected,
                    // whitespace collapsed, length capped).
                    nameText = store.project.name
                }
            HStack(spacing: 10) {
                Button("Save project") {
                    // A typed-but-unsubmitted name was silently
                    // dropped: Save wrote the old name.
                    guard normalizedProjectName(nameText) != nil else {
                        store.status = "Name can't be empty"
                        nameText = store.project.name
                        return
                    }
                    store.renameCurrent(nameText)
                    nameText = store.project.name
                    store.saveNamed()
                }
                    .buttonStyle(.borderedProminent)
                    .tint(CapTheme.accent).foregroundColor(.black)
                Button("New project") {
                    // Commit a typed name to the outgoing project
                    // before it is archived under the old one.
                    if normalizedProjectName(nameText) != nil {
                        store.renameCurrent(nameText)
                    }
                    if store.newProject() {
                        nameText = store.project.name
                    }
                }
                    .buttonStyle(.bordered).tint(CapTheme.accent)
            }
            // The open project is not a "saved" row: tapping it said
            // "Already editing" and deleting it deleted the file
            // under the edit in progress.
            let others = store.savedProjects.filter {
                $0.fileName != "saved-\(store.project.id.uuidString).json"
            }
            if !others.isEmpty {
                Text("Saved projects").font(.headline)
                ForEach(others) { info in
                    HStack(spacing: 10) {
                        Button {
                            store.openSaved(info)
                        } label: {
                            HStack {
                                Image(systemName: "film").foregroundColor(CapTheme.accent)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(info.name).foregroundColor(.white)
                                    Text(info.detail).font(.caption2)
                                        .foregroundColor(CapTheme.textDim)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .foregroundColor(CapTheme.textDim)
                            }
                        }
                        Button { store.duplicateSaved(info) } label: {
                            Image(systemName: "plus.square.on.square")
                                .foregroundColor(CapTheme.accent)
                        }
                        Button { pendingDelete = info } label: {
                            Image(systemName: "trash")
                                .foregroundColor(.red)
                        }
                    }
                    .padding(12)
                    .background(CapTheme.panelLight)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                }
            }
            if let pending = store.project.pendingTemplate {
                Button("Apply saved template: \(pending)") {
                    applyTemplate(pending)
                }
                .buttonStyle(.borderedProminent)
                .tint(CapTheme.accent).foregroundColor(.black)
            }
            Text("Templates").font(.headline)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 76), spacing: 10)], spacing: 10) {
                ForEach(capTemplateNames, id: \.self) { name in
                    Button { applyTemplate(name) } label: {
                        VStack(spacing: 6) {
                            Image(systemName: "square.grid.2x2").font(.system(size: 20))
                            Text(name).font(.caption2).multilineTextAlignment(.center)
                            Text("FREE").font(.system(size: 8, weight: .bold))
                                .foregroundColor(CapTheme.accent)
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 12)
                        .background(CapTheme.panelLight)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .foregroundColor(.white)
                    }
                }
            }
            Text("\(store.project.clips.count) clips · \(store.project.overlays.count) overlays · \(String(format: "%.1f", store.project.duration))s")
                .font(.caption).foregroundColor(CapTheme.textDim)
        }
        .onAppear {
            nameText = store.project.name
            store.refreshSaved()
        }
        .confirmationDialog(
            "Delete saved project?",
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible
        ) {
            if let info = pendingDelete {
                Button("Delete \(info.name)", role: .destructive) {
                    store.deleteSaved(info)
                    pendingDelete = nil
                }
            }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        } message: {
            Text("This deletes the saved edit file. It can't be undone.")
        }
    }
    private func applyTemplate(_ name: String) {
        guard capTemplateNames.contains(name) else {
            // Legacy/unknown pending name: say so and clear it
            // instead of applying Cinematic under that name.
            store.project.pendingTemplate = nil
            store.save()
            store.status = "Unknown template: \(name)"
            return
        }
        let needsCaptions = name == "Caption Style"
        let ready = needsCaptions
            ? store.project.overlays.contains { $0.kind == .caption }
            : !store.project.clips.isEmpty
        guard ready else {
            // Remember it (Caption Style too — it used to be the
            // one template not saved as pending); apply is manual
            // once clips/captions arrive, so say that.
            store.project.pendingTemplate = name
            store.save()
            store.status = needsCaptions
                ? "\(name) saved — add captions, then apply it here"
                : "\(name) saved — add clips, then apply it here"
            return
        }
        var candidate = store.project
        applyCapTemplate(name, to: &candidate)
        if candidate.pendingTemplate == name {
            candidate.pendingTemplate = nil
        }
        guard candidate != store.project else {
            store.status = "\(name) already applied"; return
        }
        store.pushUndo()
        store.project = candidate
        store.save()
        if name == "Beat Cut" {
            if store.project.music == nil {
                store.status = "Beat Cut applied — add music for beat sync"
            } else {
                // Detect AND split on the beats, under the one
                // undo snapshot above (it used to only detect,
                // then overwrite this status).
                store.autoBeats(pushUndoSnapshot: false) { count in
                    if count > 0 {
                        store.splitClipsAtBeats(pushUndoSnapshot: false)
                    } else {
                        store.status = "Beat Cut applied — no beats detected"
                    }
                }
                store.status = "Beat Cut applied — detecting beats…"
            }
        } else {
            store.status = "Template applied: \(name)"
        }
    }
}

import SwiftUI
import AVFoundation
import PhotosUI
import UniformTypeIdentifiers

// AE Cap: same AE engine, CapCut-style layout (original implementation).
// Big preview on top, timeline strip under it, bottom tool row; each tool
// opens a bottom sheet with that tool's controls. Every AE feature
// (stopwatch keyframes, graph editor, effect stack, beat markers, export)
// stays reachable inside the sheets.

// MARK: - Import transferable

struct MovieFile: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let ext = received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
            let dest = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString + "." + ext)
            try FileManager.default.copyItem(at: received.file, to: dest)
            return MovieFile(url: dest)
        }
    }
}

// MARK: - Player layer view

struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer
    func makeUIView(context: Context) -> PlayerUIView {
        let v = PlayerUIView()
        v.playerLayer.player = player
        v.playerLayer.videoGravity = .resizeAspect
        v.backgroundColor = .black
        return v
    }
    func updateUIView(_ uiView: PlayerUIView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
    }
    final class PlayerUIView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
}

// MARK: - Bottom tools (CapCut-style tool row)

enum CapTool: String, CaseIterable, Identifiable {
    case edit = "Edit"
    case audio = "Audio"
    case text = "Text"
    case overlay = "Overlay"
    case effects = "Effects"
    case adjust = "Adjust"
    case keyframe = "Keyframe"
    case beat = "Beat"
    case project = "Project"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .edit: return "scissors"
        case .audio: return "music.note"
        case .text: return "textformat"
        case .overlay: return "square.stack.3d.up"
        case .effects: return "sparkles"
        case .adjust: return "slider.horizontal.3"
        case .keyframe: return "diamond"
        case .beat: return "metronome"
        case .project: return "folder"
        }
    }
}

// MARK: - Main screen

struct ContentView: View {
    @State private var copiedKeyframeProperty: TransformProperty? = nil
    @State private var expandBlendMask = false
    @EnvironmentObject var store: ProjectStore
    @StateObject private var exporter = Exporter()
    @State private var activeTool: CapTool? = nil
    @State private var pendingImport: String? = nil  // "photos" | "files" 
    @State private var player = AVPlayer()
    @State private var isPlaying = false
    @State private var timeObserver: Any? = nil
    @State private var rebuildWork: DispatchWorkItem? = nil
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showPhotoPicker = false
    @State private var showFileImporter = false
    @State private var showExport = false
    @State private var pxPerSecond: Double = 42
    @State private var showGuides = false
    @State private var dragStart: (x: Double, y: Double)? = nil
    @State private var loopPlayback = false
    @State private var lastRebuildAt = Date.distantPast
    @State private var rebuildGeneration = 0
    @State private var lastBuildWarning = ""
    private let rebuildQueue = DispatchQueue(label: "aecap.preview.rebuild", qos: .userInitiated)
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        VStack(spacing: 0) {
            header
            preview
            transport
            TimelinePanel(pxPerSecond: $pxPerSecond,
                          onImportVideo: { showPhotoPicker = true },
                          onImportFile: { showFileImporter = true },
                          seek: { seek(to: $0) })
                .frame(maxHeight: .infinity)
            toolRow
        }
        .overlay(alignment: .bottom) {
            if !store.statusMessage.isEmpty {
                Text(store.statusMessage)
                    .font(.caption)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Color.white.opacity(0.14))
                    .clipShape(Capsule())
                    .padding(.bottom, 84)
                    .allowsHitTesting(false)
            }
        }
        .background(Color.black.ignoresSafeArea())
        .foregroundColor(.white)
        .onAppear {
            rebuildPlayer(preserveTime: false)
            installTimeObserver()
        }
        .onChange(of: store.project) { _ in
            exporter.invalidate()
            scheduleRebuild()
        }
        .onChange(of: scenePhase) { phase in
            if phase == .background || phase == .inactive {
                store.saveNow()
            }
        }
        .onChange(of: store.panelRequest) { request in
            if request != nil {
                activeTool = nil
                store.panelRequest = nil
            }
        }
        .onChange(of: store.playhead) { newValue in
            if !isPlaying {
                let current = player.currentTime().seconds
                if abs(current - newValue) > 0.06 { seek(to: newValue) }
            }
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: $photoItems,
                      maxSelectionCount: 12, matching: .any(of: [.videos, .images]))
        .onChange(of: photoItems) { items in
            guard !items.isEmpty else { return }
            Task { await importPhotos(items) }
            photoItems = []
        }
        .fileImporter(isPresented: $showFileImporter,
                      allowedContentTypes: [.movie, .audio, .mp3, .mpeg4Audio, .wav, .image, .png, .jpeg],
                      allowsMultipleSelection: true) { result in
            if case .success(let urls) = result {
                Task { await importFiles(urls) }
            }
        }
        .sheet(isPresented: $showExport) {
            ExportView(exporter: exporter)
                .environmentObject(store)
        }
        .sheet(item: $activeTool, onDismiss: {
            // Present pickers only after the sheet fully dismisses,
            // otherwise UIKit drops the presentation (dead import buttons).
            if pendingImport == "photos" { showPhotoPicker = true }
            if pendingImport == "files" { showFileImporter = true }
            pendingImport = nil
        }) { tool in
            toolSheet(tool)
                .environmentObject(store)
                .presentationDetents([.height(360), .large])
                .presentationDragIndicator(.visible)
        }
    }

    // MARK: Header (slim CapCut-style top bar)
    private var header: some View {
        HStack(spacing: 16) {
            Button { store.undo() } label: {
                Image(systemName: "arrow.uturn.backward")
            }
            .disabled(!store.canUndo)
            .opacity(store.canUndo ? 1 : 0.35)
            .accessibilityLabel("Undo")
            Button { store.redo() } label: {
                Image(systemName: "arrow.uturn.forward")
            }
            .disabled(!store.canRedo)
            .opacity(store.canRedo ? 1 : 0.35)
            .accessibilityLabel("Redo")
            VStack(alignment: .leading, spacing: 0) {
                Text(store.project.name)
                    .font(.subheadline.bold())
                    .lineLimit(1)
                Text("\(store.project.width)×\(store.project.height) · \(store.project.fps)fps")
                    .font(.caption2)
                    .foregroundColor(JETheme.textDim)
                    .lineLimit(1)
            }
            Spacer()
            Button { showGuides.toggle() } label: {
                Image(systemName: "grid")
                    .foregroundColor(showGuides ? JETheme.accent : .white)
            }
            .accessibilityLabel("Toggle Guides")
            Button {
                pause()
                showExport = true
            } label: {
                Text("Export")
                    .font(.subheadline.bold())
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    .background(JETheme.accent)
                    .foregroundColor(.black)
                    .clipShape(Capsule())
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.black)
    }

    // MARK: Preview (big, on top)
    private var preview: some View {
        GeometryReader { geo in
            let aspect = CGFloat(store.project.width) / CGFloat(store.project.height)
            let w = min(geo.size.width, geo.size.height * aspect)
            let h = w / aspect
            ZStack {
                Color.black
                PlayerLayerView(player: player)
                    .frame(width: w, height: h)
                if showGuides {
                    GuidesOverlay()
                        .frame(width: w, height: h)
                        .allowsHitTesting(false)
                }
                if store.project.layers.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "film.stack")
                            .font(.largeTitle)
                            .foregroundColor(JETheme.accent)
                        Text("Import clips to start your edit")
                            .font(.subheadline)
                            .foregroundColor(JETheme.textDim)
                        Button("Import Video") { showPhotoPicker = true }
                            .buttonStyle(.borderedProminent)
                            .tint(JETheme.accent)
                            .foregroundColor(.black)
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { value in
                        guard let layer = store.selectedLayer, w > 0,
                              !layer.locked,
                              store.playhead >= layer.start,
                              store.playhead < layer.end else { return }
                        let local = store.playhead - layer.start
                        if dragStart == nil {
                            dragStart = (layer.value(.positionX, atLocalTime: local),
                                         layer.value(.positionY, atLocalTime: local))
                        }
                        guard let start = dragStart else { return }
                        let scale = Double(store.project.width) / Double(w)
                        store.setPropertyValue(.positionX, start.x + Double(value.translation.width) * scale)
                        store.setPropertyValue(.positionY, start.y + Double(value.translation.height) * scale)
                    }
                    .onEnded { _ in dragStart = nil }
            )
        }
        .frame(height: 285)
    }

    // MARK: Transport (simple, CapCut-style)
    private var transport: some View {
        HStack(spacing: 13) {
            Text(timeString(store.playhead))
                .font(.caption.monospacedDigit())
            Button { seek(to: 0); store.playhead = 0 } label: {
                Image(systemName: "backward.end.fill")
            }
            .accessibilityLabel("Go to Start")
            Button { jumpBeat(next: false) } label: {
                Image(systemName: "chevron.left.to.line")
            }
            Button { stepFrame(-1) } label: {
                Image(systemName: "backward.frame.fill")
            }
            Button { togglePlay() } label: {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 30))
                    .foregroundColor(.white)
            }
            Button { stepFrame(1) } label: {
                Image(systemName: "forward.frame.fill")
            }
            Button { jumpBeat(next: true) } label: {
                Image(systemName: "chevron.right.to.line")
            }
            Button {
                store.statusMessage = store.addBeatAtPlayhead()
                    ? "Beat marker added" : "Beat marker already there"
            } label: {
                Image(systemName: "metronome")
            }
            .accessibilityLabel("Add Beat Marker")
            Button { loopPlayback.toggle() } label: {
                Image(systemName: "repeat")
                    .foregroundColor(loopPlayback ? JETheme.accent : JETheme.textDim)
            }
            .accessibilityLabel("Loop Preview")
            Spacer()
            Text(timeString(store.project.duration))
                .font(.caption.monospacedDigit())
                .foregroundColor(JETheme.textDim)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.black)
    }

    /// Timecode readout 0:00:00:00 (hours:minutes:seconds:frames)
    private func timeString(_ t: Double) -> String {
        let fps = max(1, store.project.fps)
        let totalFrames = Int((t * Double(fps)).rounded())
        let f = totalFrames % fps
        let sec = (totalFrames / fps) % 60
        let m = (totalFrames / (fps * 60)) % 60
        let h = totalFrames / (fps * 3600)
        return String(format: "%d:%02d:%02d", m + h * 60, sec, f)
    }

    private func stepFrame(_ direction: Int) {
        let fps = Double(max(1, store.project.fps))
        let t = min(max(store.playhead + Double(direction) / fps, 0),
                    store.project.duration)
        store.playhead = t
        seek(to: t)
    }

    private func jumpBeat(next: Bool) {
        let beats = store.project.beats.sorted()
        let target = next ? beats.first(where: { $0 > store.playhead + 0.01 })
                          : beats.last(where: { $0 < store.playhead - 0.01 })
        if let target {
            store.playhead = target
            seek(to: target)
        }
    }

    // MARK: Bottom tool row
    private var toolRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(CapTool.allCases) { tool in
                    Button {
                        activeTool = tool
                    } label: {
                        VStack(spacing: 5) {
                            Image(systemName: tool.icon)
                                .font(.system(size: 21))
                            Text(tool.rawValue)
                                .font(.caption2)
                        }
                        .frame(width: 57)
                        .padding(.vertical, 10)
                        .foregroundColor(.white)
                    }
                }
                Button {
                    pause()
                    showExport = true
                } label: {
                    VStack(spacing: 5) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 21))
                            .foregroundColor(JETheme.accent)
                        Text("Export")
                            .font(.caption2)
                            .foregroundColor(JETheme.accent)
                    }
                    .frame(width: 57)
                    .padding(.vertical, 10)
                }
            }
            .padding(.horizontal, 8)
        }
        .background(JETheme.panel)
        .overlay(alignment: .top) {
            Rectangle().fill(Color.white.opacity(0.10)).frame(height: 1)
        }
    }

    // MARK: Tool sheets — every AE feature lives in here
    @ViewBuilder
    private func toolSheet(_ tool: CapTool) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(tool.rawValue).font(.headline)
                    if !store.statusMessage.isEmpty {
                        Text(store.statusMessage)
                            .font(.caption2)
                            .foregroundColor(JETheme.accent)
                            .lineLimit(1)
                    }
                }
                Spacer()
                Text(timeString(store.playhead))
                    .font(.caption.monospacedDigit())
                    .foregroundColor(JETheme.textDim)
                Button { togglePlay() } label: {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 18))
                }
                .accessibilityLabel(isPlaying ? "Pause" : "Play")
                Button("Done") { activeTool = nil }
                    .font(.subheadline.bold())
                    .foregroundColor(JETheme.accent)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            Divider().background(Color.white.opacity(0.12))
            switch tool {
            case .edit:
                VStack(spacing: 0) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            overlayButton("Split", "scissors") {
                                store.splitSelectedAtPlayhead()
                            }
                            overlayButton("Duplicate", "plus.square.on.square") {
                                store.duplicateSelected()
                            }
                            overlayButton("Front", "arrow.up") {
                                store.moveSelected(front: true)
                            }
                            overlayButton("Back", "arrow.down") {
                                store.moveSelected(front: false)
                            }
                            overlayButton("Delete", "trash") {
                                store.deleteSelected()
                            }
                            Menu {
                                ForEach(["Wipe", "Distort", "Zoom", "Spin", "Flash", "Flicker"], id: \.self) { kind in
                                    Button(kind) { store.addTransitionPreset(kind) }
                                }
                            } label: {
                                VStack(spacing: 6) {
                                    Image(systemName: "arrow.left.arrow.right").font(.system(size: 20))
                                    Text("Transition").font(.caption2)
                                }
                                .frame(width: 76)
                                .padding(.vertical, 12)
                                .background(JETheme.panelLight)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                                .foregroundColor(.white)
                            }
                        }
                        .padding(12)
                    }
                    TransformPanel(copiedKeyframeProperty: $copiedKeyframeProperty)
                }
            case .keyframe:
                // Transform stopwatches, graph editor, keyframe chips.
                TransformPanel(copiedKeyframeProperty: $copiedKeyframeProperty)
            case .adjust:
                VStack(spacing: 0) {
                    AdjustSliders()
                    EffectControlsPanel(expandBlendMask: $expandBlendMask)
                }
            case .effects:
                // Effect stack + blend mode + mask.
                EffectControlsPanel(expandBlendMask: $expandBlendMask)
            case .text:
                VStack(spacing: 0) {
                    Button {
                        store.addTextLayer()
                    } label: {
                        Label("Add Text", systemImage: "plus.circle.fill")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(JETheme.accent)
                    .foregroundColor(.black)
                    .padding(14)
                    if store.selectedLayer?.kind == .text {
                        TransformPanel(copiedKeyframeProperty: $copiedKeyframeProperty)
                    } else {
                        VStack(spacing: 8) {
                            Image(systemName: "textformat").font(.title2)
                            Text("Add text, or tap a text clip in the timeline")
                                .foregroundColor(JETheme.textDim)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(20)
                    }
                }
            case .overlay:
                VStack(spacing: 0) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            overlayButton("Video / Photo", "photo.on.rectangle") {
                                pendingImport = "photos"
                                activeTool = nil
                            }
                            overlayButton("From Files", "folder") {
                                pendingImport = "files"
                                activeTool = nil
                            }
                            overlayButton("Adjustment", "circle.lefthalf.filled") {
                                store.addAdjustmentLayer()
                            }
                            overlayButton("Solid", "square.fill") {
                                store.addSolidLayer()
                            }
                            overlayButton("Null", "square.dashed") {
                                store.addNullLayer()
                            }
                            overlayButton("Text", "textformat") {
                                store.addTextLayer()
                            }
                            overlayButton("Shape", "star") {
                                store.addShapeLayer()
                            }
                        }
                        .padding(14)
                    }
                    ProjectPanel(onImportVideo: {
                                     pendingImport = "photos"; activeTool = nil
                                 },
                                 onImportFile: {
                                     pendingImport = "files"; activeTool = nil
                                 })
                }
            case .audio:
                AudioSheet(onImportFile: {
                    pendingImport = "files"
                    activeTool = nil
                })
            case .beat:
                BeatSheet(seek: { seek(to: $0) })
            case .project:
                ProjectPanel(onImportVideo: {
                                 pendingImport = "photos"; activeTool = nil
                             },
                             onImportFile: {
                                 pendingImport = "files"; activeTool = nil
                             })
            }
        }
        .background(JETheme.background.ignoresSafeArea())
        .foregroundColor(.white)
        .preferredColorScheme(.dark)
    }

    private func overlayButton(_ title: String, _ icon: String,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 20))
                Text(title).font(.caption2)
            }
            .frame(width: 76)
            .padding(.vertical, 12)
            .background(JETheme.panelLight)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .foregroundColor(.white)
        }
    }

    // MARK: Player management
    private func installTimeObserver() {
        guard timeObserver == nil else { return }
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 30), queue: .main) { time in
            if isPlaying {
                store.playhead = time.seconds
                if time.seconds >= store.project.duration - 0.03 {
                    seek(to: 0)
                    store.playhead = 0
                    if loopPlayback {
                        player.play()
                    } else {
                        pause()
                    }
                }
            }
        }
    }

    private func scheduleRebuild() {
        // Throttle, don't debounce: preview must track a slider drag live
        // (rebuild at most ~8x/sec), not only after the finger lifts.
        rebuildWork?.cancel()
        let sinceLast = Date().timeIntervalSince(lastRebuildAt)
        let delay = max(0, 0.12 - sinceLast)
        let work = DispatchWorkItem { [self] in
            lastRebuildAt = Date()
            rebuildPlayer(preserveTime: true)
        }
        rebuildWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func rebuildPlayer(preserveTime: Bool) {
        let wasPlaying = isPlaying
        let t = preserveTime ? store.playhead : 0
        let project = store.project
        // Build off the main thread on a serial queue (parallel builds
        // could finish out of order and show stale preview); generation
        // token drops any build superseded while it ran.
        rebuildGeneration += 1
        let generation = rebuildGeneration
        rebuildQueue.async { [store] in
            let built = CompositionBuilder.build(project: project, renderScale: 0.5) {
                store.mediaURL($0)
            }
            DispatchQueue.main.async { [self] in
                guard generation == rebuildGeneration else { return }
                let item = AVPlayerItem(asset: built.composition)
                item.videoComposition = built.videoComposition
                item.audioMix = built.audioMix
                player.replaceCurrentItem(with: item)
                seek(to: t)
                if wasPlaying && isPlaying { player.play() }
                var warningText = built.warnings.first ?? ""
                if built.warnings.count > 1 {
                    warningText += " (+\(built.warnings.count - 1) more)"
                }
                if warningText.isEmpty {
                    if store.statusMessage == lastBuildWarning {
                        store.statusMessage = ""
                    }
                    lastBuildWarning = ""
                } else if warningText != lastBuildWarning,
                          store.statusMessage.isEmpty
                            || store.statusMessage == lastBuildWarning
                            || Date().timeIntervalSince(store.statusSetAt) > 3 {
                    store.statusMessage = warningText
                    lastBuildWarning = warningText
                }
            }
        }
    }

    private func seek(to t: Double) {
        let clamped = min(max(t, 0), max(0, store.project.duration - 0.01))
        player.seek(to: CMTime(seconds: clamped, preferredTimescale: 600),
                    toleranceBefore: CMTime(value: 1, timescale: 120),
                    toleranceAfter: CMTime(value: 1, timescale: 120))
    }

    private func togglePlay() {
        if isPlaying {
            pause()
        } else {
            if store.playhead >= store.project.duration - 0.05 {
                seek(to: 0)
                store.playhead = 0
            }
            player.play()
            isPlaying = true
        }
    }
    private func pause() {
        player.pause()
        isPlaying = false
    }

    // MARK: Import
    private func importPhotos(_ items: [PhotosPickerItem]) async {
        for item in items {
            let isImage = item.supportedContentTypes.contains {
                $0.conforms(to: .image)
            }
            if !isImage,
               let movie = try? await item.loadTransferable(type: MovieFile.self) {
                if let stored = try? store.copyIntoMedia(movie.url) {
                    await store.addVideoLayer(fileName: stored,
                                              displayName: "Clip \(store.project.layers.filter { $0.kind == .video }.count + 1)")
                } else {
                    store.statusMessage = "Could not import that clip"
                }
            } else if isImage,
                      let data = try? await item.loadTransferable(type: Data.self) {
                // Still image / PNG overlay.
                let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
                let tmp = FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString + "." + ext)
                if (try? data.write(to: tmp)) != nil,
                   let stored = try? store.copyIntoMedia(tmp) {
                    store.addImageLayer(fileName: stored,
                                        displayName: "Image \(store.project.layers.filter { $0.kind == .image }.count + 1)")
                } else {
                    store.statusMessage = "Could not import that image"
                }
            } else {
                store.statusMessage = "That item could not be imported"
            }
        }
    }

    private func importFiles(_ urls: [URL]) async {
        for url in urls {
            let ext = url.pathExtension.lowercased()
            let isAudio = ["mp3", "m4a", "wav", "aac", "aiff", "flac"].contains(ext)
            let isImage = ["png", "jpg", "jpeg", "heic", "gif", "webp", "tiff"].contains(ext)
            guard let stored = try? store.copyIntoMedia(url) else {
                store.statusMessage = "Could not import \(url.lastPathComponent)"
                continue
            }
            if isImage {
                store.addImageLayer(fileName: stored,
                                    displayName: url.deletingPathExtension().lastPathComponent)
            } else if isAudio {
                await store.setAudio(fileName: stored, displayName: url.deletingPathExtension().lastPathComponent)
            } else {
                await store.addVideoLayer(fileName: stored,
                                          displayName: url.deletingPathExtension().lastPathComponent)
            }
        }
    }
}


// MARK: - Adjust sliders (direct brightness/contrast/saturation)

struct AdjustSliders: View {
    @EnvironmentObject var store: ProjectStore

    var body: some View {
        if let layer = store.selectedLayer, layer.kind != .null, !layer.locked {
            VStack(spacing: 10) {
                adjustSlider("Brightness", type: "brightnessContrast",
                             param: "intensity", range: -100...100, layer: layer)
                adjustSlider("Contrast", type: "brightnessContrast",
                             param: "secondary", range: 0...200, layer: layer)
                adjustSlider("Saturation", type: "hueSaturation",
                             param: "secondary", range: 0...300, layer: layer)
            }
            .padding(14)
        }
    }

    private func adjustSlider(_ title: String, type: String, param: String,
                              range: ClosedRange<Double>, layer: JELayer) -> some View {
        let effect = layer.effects.first { $0.type == type }
        let fallback: Double = param == "intensity" ? 0 : 100
        let current = effect.map {
            param == "intensity" ? $0.intensity : $0.secondary
        } ?? fallback
        return HStack {
            Text(title).font(.subheadline)
                .frame(width: 92, alignment: .leading)
            Slider(value: Binding(
                get: { current },
                set: { v in
                    if let effect {
                        store.setEffectValue(effectID: effect.id, param: param, v)
                    } else {
                        store.addEffect(type: type)
                        if let created = store.selectedLayer?.effects.last {
                            store.setEffectValue(effectID: created.id, param: param, v)
                        }
                    }
                }), in: range)
                .tint(JETheme.accent)
            Text(String(format: "%.0f", current))
                .font(.caption.monospacedDigit())
                .frame(width: 38, alignment: .trailing)
        }
    }
}

// MARK: - Audio sheet (song import / volume / trim)

struct AudioSheet: View {
    @EnvironmentObject var store: ProjectStore
    var onImportFile: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let audio = store.project.audio {
                    HStack {
                        Image(systemName: "music.note").foregroundColor(JETheme.accent)
                        Text(audio.name).lineLimit(1)
                        Spacer()
                        Text(String(format: "%.1fs", audio.sourceDuration))
                            .foregroundColor(JETheme.textDim)
                    }
                    HStack {
                        Text("Volume").frame(width: 80, alignment: .leading)
                        Slider(value: Binding(
                            get: { store.project.audio?.volume ?? 1 },
                            set: { store.project.audio?.volume = $0 }), in: 0...1)
                            .tint(JETheme.accent)
                    }
                    HStack {
                        Text("Trim start").frame(width: 80, alignment: .leading)
                        Slider(value: Binding(
                            get: { store.project.audio?.trimStart ?? 0 },
                            set: { store.project.audio?.trimStart = $0 }),
                               in: 0...max(0.01, audio.sourceDuration - 0.5))
                            .tint(JETheme.accent)
                        Text(String(format: "%.1fs", audio.trimStart))
                            .font(.caption.monospacedDigit())
                    }
                    HStack {
                        Text("Fade in").frame(width: 80, alignment: .leading)
                        Slider(value: Binding(
                            get: { store.project.audio?.fadeIn ?? 0 },
                            set: { store.project.audio?.fadeIn = $0 }), in: 0...10)
                            .tint(JETheme.accent)
                        Text(String(format: "%.1fs", audio.fadeIn))
                            .font(.caption.monospacedDigit())
                    }
                    HStack {
                        Text("Fade out").frame(width: 80, alignment: .leading)
                        Slider(value: Binding(
                            get: { store.project.audio?.fadeOut ?? 0 },
                            set: { store.project.audio?.fadeOut = $0 }), in: 0...10)
                            .tint(JETheme.accent)
                        Text(String(format: "%.1fs", audio.fadeOut))
                            .font(.caption.monospacedDigit())
                    }
                    Text("Drag the song row in the timeline to line the drop up with your edit. Clip volume and mute live in Edit.")
                        .font(.caption)
                        .foregroundColor(JETheme.textDim)
                    Button(role: .destructive) {
                        store.project.audio = nil
                    } label: { Label("Remove song", systemImage: "trash") }
                } else {
                    Text("No song yet.")
                        .foregroundColor(JETheme.textDim)
                }
                Button {
                    onImportFile()
                } label: {
                    Label("Import Song from Files", systemImage: "folder")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.borderedProminent)
                .tint(JETheme.accent)
                .foregroundColor(.black)
                Spacer()
            }
            .padding(16)
        }
    }
}

// MARK: - Beat sheet (beat markers)

struct BeatSheet: View {
    @EnvironmentObject var store: ProjectStore
    var seek: (Double) -> Void
    @AppStorage("ae.bpm") private var bpm: String = "120"

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("\(store.project.beats.count) beat markers")
                    .font(.headline)
                Text("Play the song and tap Add Beat on each hit, or generate markers from the BPM. Clips and trims snap to beats in the timeline.")
                    .font(.caption)
                    .foregroundColor(JETheme.textDim)
                Button {
                    store.statusMessage = store.addBeatAtPlayhead()
                        ? "Beat marker added" : "Beat marker already there"
                } label: {
                    Label("Add Beat at Playhead", systemImage: "metronome")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.borderedProminent)
                .tint(JETheme.accent)
                .foregroundColor(.black)
                Button {
                    store.detectBeatsFromSong()
                } label: {
                    Label("Auto-Detect Beats from Song", systemImage: "waveform")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.bordered)
                HStack(spacing: 12) {
                    Button("Previous Beat") { jump(next: false) }
                        .buttonStyle(.bordered)
                    Button("Next Beat") { jump(next: true) }
                        .buttonStyle(.bordered)
                }
                HStack {
                    TextField("BPM", text: $bpm)
                        .keyboardType(.decimalPad)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 90)
                    Button("Generate from BPM") {
                        if let value = Double(bpm), value > 0 {
                            store.generateBeats(bpm: value)
                            store.statusMessage = "Beat markers generated (replaced previous)"
                        } else {
                            store.statusMessage = "Enter a BPM number first"
                        }
                    }
                    .buttonStyle(.bordered)
                }
                Button("Clear All Beats", role: .destructive) {
                    store.clearBeats()
                }
                Divider().background(Color.white.opacity(0.12))
                Text("Markers & Work Area").font(.headline)
                HStack(spacing: 12) {
                    Button("Add Marker") { store.addMarkerAtPlayhead() }
                        .buttonStyle(.bordered)
                    Button("Work Start") { store.setWorkAreaStart() }
                        .buttonStyle(.bordered)
                    Button("Work End") { store.setWorkAreaEnd() }
                        .buttonStyle(.bordered)
                }
                Spacer()
            }
            .padding(16)
        }
    }

    private func jump(next: Bool) {
        let beats = store.project.beats.sorted()
        let target = next ? beats.first(where: { $0 > store.playhead + 0.01 })
                          : beats.last(where: { $0 < store.playhead - 0.01 })
        if let target {
            store.playhead = target
            seek(target)
        }
    }
}

/// Rule-of-thirds + safe-margin guides over the Composition panel.
struct GuidesOverlay: View {
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            Path { path in
                for i in 1...2 {
                    path.move(to: CGPoint(x: w * CGFloat(i) / 3, y: 0))
                    path.addLine(to: CGPoint(x: w * CGFloat(i) / 3, y: h))
                    path.move(to: CGPoint(x: 0, y: h * CGFloat(i) / 3))
                    path.addLine(to: CGPoint(x: w, y: h * CGFloat(i) / 3))
                }
            }
            .stroke(Color.white.opacity(0.35), lineWidth: 1)
            Rectangle()
                .stroke(Color.yellow.opacity(0.5), lineWidth: 1)
                .padding(.horizontal, w * 0.05)
                .padding(.vertical, h * 0.05)
            Rectangle()
                .stroke(Color.cyan.opacity(0.4), lineWidth: 1)
                .padding(.horizontal, w * 0.1)
                .padding(.vertical, h * 0.1)
        }
    }
}

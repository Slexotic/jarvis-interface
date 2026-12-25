import SwiftUI
import AVFoundation
import PhotosUI
import UniformTypeIdentifiers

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

// MARK: - Main screen

enum EditorPanel: String, CaseIterable {
    case timeline = "Timeline"
    case transform = "Transform"
    case effects = "Effect Controls"
    case project = "Project"
    var icon: String {
        switch self {
        case .timeline: return "rectangle.stack"
        case .transform: return "move.3d"
        case .effects: return "slider.horizontal.3"
        case .project: return "folder"
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var store: ProjectStore
    @StateObject private var exporter = Exporter()
    @State private var panel: EditorPanel = .timeline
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
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        VStack(spacing: 0) {
            header
            preview
            transport
            Divider().background(Color.white.opacity(0.12))
            panelContent
                .frame(maxHeight: .infinity)
            tabBar
        }
        .background(JETheme.background.ignoresSafeArea())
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
    }

    // MARK: Header
    private var header: some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(store.project.name)
                        .font(.headline)
                        .lineLimit(1)
                    Text("Composition \(store.project.width)×\(store.project.height) · \(store.project.fps)fps")
                        .font(.caption2)
                        .foregroundColor(JETheme.textDim)
                        .lineLimit(1)
                }
                Spacer()
                Button {
                    pause()
                    showExport = true
                } label: {
                    Label("Render", systemImage: "square.and.arrow.up")
                        .font(.subheadline.bold())
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(JETheme.accent)
                        .foregroundColor(.black)
                        .clipShape(Capsule())
                }
            }
            HStack(spacing: 18) {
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
                Button { showPhotoPicker = true } label: {
                    Image(systemName: "photo.on.rectangle.angled")
                }
                .accessibilityLabel("Import from Photos")
                Button { store.addTextLayer() } label: {
                    Image(systemName: "textformat")
                }
                .accessibilityLabel("Add Text Layer")
                Button { store.addAdjustmentLayer() } label: {
                    Image(systemName: "circle.lefthalf.filled")
                }
                .accessibilityLabel("Add Adjustment Layer")
                Button { store.addNullLayer() } label: {
                    Image(systemName: "square.dashed")
                }
                .accessibilityLabel("Add Null Object")
                Button { showGuides.toggle() } label: {
                    Image(systemName: "grid")
                        .foregroundColor(showGuides ? JETheme.accent : .white)
                }
                .accessibilityLabel("Toggle Guides")
                Spacer()
                if !store.statusMessage.isEmpty {
                    Text(store.statusMessage)
                        .font(.caption2)
                        .foregroundColor(JETheme.textDim)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .font(.subheadline)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(JETheme.panel)
    }

    // MARK: Preview
    private var preview: some View {
        VStack(spacing: 0) {
            PanelHeader(title: "Composition", subtitle: store.project.name)
            GeometryReader { geo in
            let aspect = CGFloat(store.project.width) / CGFloat(store.project.height)
            // Fit the actual picture rect inside the panel so guides and
            // drag mapping match the video for every comp size (16:9 too).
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
            .frame(height: 300)
        }
    }

    // MARK: Transport
    private var transport: some View {
        VStack(spacing: 6) {
            PanelHeader(title: "Preview")
                .padding(.horizontal, -14)
                .padding(.top, -8)
                .padding(.bottom, 2)
            HStack(spacing: 18) {
                Button { seek(to: 0); store.playhead = 0 } label: {
                    Image(systemName: "backward.end.fill")
                }
                Button { stepFrame(-1) } label: {
                    Image(systemName: "backward.frame.fill")
                }
                Button { jumpBeat(next: false) } label: {
                    Image(systemName: "chevron.left.to.line")
                }
                Button { togglePlay() } label: {
                    Image(systemName: isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 42))
                        .foregroundColor(JETheme.accent)
                }
                Button { jumpBeat(next: true) } label: {
                    Image(systemName: "chevron.right.to.line")
                }
                Button { stepFrame(1) } label: {
                    Image(systemName: "forward.frame.fill")
                }
                Button {
                    store.statusMessage = store.addBeatAtPlayhead()
                        ? "Beat marker added" : "Beat marker already there"
                } label: {
                    Label("Beat", systemImage: "metronome")
                        .font(.caption.bold())
                }
                Button { store.addMarkerAtPlayhead() } label: {
                    Image(systemName: "diamond.fill")
                        .foregroundColor(.cyan)
                        .font(.caption)
                }
                .accessibilityLabel("Add Marker")
                Button { loopPlayback.toggle() } label: {
                    Image(systemName: "repeat")
                        .foregroundColor(loopPlayback ? JETheme.accent : JETheme.textDim)
                }
                .accessibilityLabel("Loop Preview")
            }
            HStack {
                Text(timeString(store.playhead))
                    .font(.caption.monospacedDigit())
                Slider(value: Binding(
                    get: { store.playhead },
                    set: { store.playhead = $0; seek(to: $0) }
                ), in: 0...max(0.1, store.project.duration))
                .tint(JETheme.accent)
                Text(timeString(store.project.duration))
                    .font(.caption.monospacedDigit())
                    .foregroundColor(JETheme.textDim)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(JETheme.panel)
    }

    /// Timecode readout 0:00:00:00 (hours:minutes:seconds:frames)
    private func timeString(_ t: Double) -> String {
        let fps = max(1, store.project.fps)
        let totalFrames = Int((t * Double(fps)).rounded())
        let f = totalFrames % fps
        let sec = (totalFrames / fps) % 60
        let m = (totalFrames / (fps * 60)) % 60
        let h = totalFrames / (fps * 3600)
        return String(format: "%d:%02d:%02d:%02d", h, m, sec, f)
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

    // MARK: Panels
    @ViewBuilder
    private var panelContent: some View {
        switch panel {
        case .timeline:
            TimelinePanel(pxPerSecond: $pxPerSecond,
                          onImportVideo: { showPhotoPicker = true },
                          onImportFile: { showFileImporter = true },
                          seek: { seek(to: $0) })
        case .transform:
            TransformPanel()
        case .effects:
            EffectControlsPanel()
        case .project:
            ProjectPanel(onImportVideo: { showPhotoPicker = true },
                         onImportFile: { showFileImporter = true })
        }
    }

    private var tabBar: some View {
        HStack(spacing: 0) {
            ForEach(EditorPanel.allCases, id: \.self) { p in
                Button {
                    panel = p
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: p.icon)
                        Text(p.rawValue).font(.caption2)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(panel == p ? JETheme.panelLight : Color.clear)
                    .overlay(alignment: .top) {
                        Rectangle()
                            .fill(panel == p ? JETheme.accent : Color.clear)
                            .frame(height: 2)
                    }
                    .foregroundColor(panel == p ? .white : JETheme.textDim)
                }
                .accessibilityAddTraits(panel == p ? [.isSelected] : [])
            }
        }
        .background(JETheme.panel)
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
        // Build off the main thread (asset loading + text rendering),
        // preview at half resolution; export renders full-res.
        DispatchQueue.global(qos: .userInitiated).async { [store] in
            let built = CompositionBuilder.build(project: project, renderScale: 0.5) {
                store.mediaURL($0)
            }
            DispatchQueue.main.async { [self] in
                let item = AVPlayerItem(asset: built.composition)
                item.videoComposition = built.videoComposition
                item.audioMix = built.audioMix
                player.replaceCurrentItem(with: item)
                seek(to: t)
                if wasPlaying && isPlaying { player.play() }
                if let warning = built.warnings.first {
                    store.statusMessage = warning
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

import SwiftUI
import UIKit
import AVFoundation
import CoreMedia
import PhotosUI
import UniformTypeIdentifiers
import CoreTransferable
import ImageIO

// MARK: - Import transferable

struct MovieFile: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            // Cap before the temp copy, not after.
            let size = (try? FileManager.default.attributesOfItem(
                atPath: received.file.path))?[.size] as? Int ?? 0
            guard size > 0, size <= 4_000_000_000 else {
                throw CocoaError(.fileReadTooLarge)
            }
            let rawExt = received.file.pathExtension.lowercased()
            let ext = !rawExt.isEmpty && rawExt.count <= 5
                && rawExt.allSatisfy({ $0.isLetter || $0.isNumber })
                ? rawExt : "mov"
            let dest = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString + "." + ext)
            try FileManager.default.copyItem(at: received.file, to: dest)
            return MovieFile(url: dest)
        }
    }
}

/// Image import lands as a temp file, not in-memory Data: the size
/// cap must run before a huge RAW/panorama payload is materialised.
struct ImageFile: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .image) { image in
            SentTransferredFile(image.url)
        } importing: { received in
            let size = (try? FileManager.default.attributesOfItem(
                atPath: received.file.path))?[.size] as? Int ?? 0
            guard size > 0, size <= 64 * 1024 * 1024 else {
                throw CocoaError(.fileReadTooLarge)
            }
            let rawExt = received.file.pathExtension.lowercased()
            let ext = !rawExt.isEmpty && rawExt.count <= 5
                && rawExt.allSatisfy({ $0.isLetter || $0.isNumber })
                ? rawExt : "jpg"
            let dest = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString + "." + ext)
            try FileManager.default.copyItem(at: received.file, to: dest)
            return ImageFile(url: dest)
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
    /// Serial preview-build queue: throttled rebuilds must not pile up
    /// concurrent composition builds competing for CPU/decoders.
    private static let buildQueue = DispatchQueue(
        label: "ae.preview-build", qos: .userInitiated)
    /// Latest rebuild generation, readable from the build queue so
    /// stale queued builds skip instead of piling up during drags.
    private static let generationLock = NSLock()
    private static var latestGeneration = 0
    private static func nextGeneration() -> Int {
        generationLock.lock(); defer { generationLock.unlock() }
        latestGeneration += 1
        return latestGeneration
    }
    private static func isLatest(_ generation: Int) -> Bool {
        generationLock.lock(); defer { generationLock.unlock() }
        return generation == latestGeneration
    }
    @EnvironmentObject var store: ProjectStore
    @StateObject private var exporter = Exporter()
    @State private var panel: EditorPanel = .timeline
    @State private var expandBlendMask = false
    @State private var copiedKeyframeProperty: TransformProperty? = nil
    @State private var player = AVPlayer()
    @State private var isPlaying = false
    @State private var stallTicks = 0  // rate==0 while "playing" (interruption)
    @State private var timeObserver: Any? = nil
    @State private var rebuildWork: DispatchWorkItem? = nil
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showPhotoPicker = false
    @State private var showFileImporter = false
    @State private var showExport = false
    @State private var importInFlight = false
    @AppStorage("ae.pxPerSecond") private var pxPerSecond: Double = 90
    @State private var showGuides = false
    @State private var dragStart: (x: Double, y: Double)? = nil
    @State private var dragWarned = false
    @AppStorage("ae.loopPreview") private var loopPlayback = true
    @State private var fullPreviewQuality = false // AE Full vs Half preview resolution
    @State private var lastRebuildAt = Date.distantPast
    @State private var rebuildGeneration = 0
    @State private var lastBuildWarning = ""
    @State private var lastProject: JEProject? = nil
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
            lastProject = store.project
            rebuildPlayer(preserveTime: true)
            installTimeObserver()
        }
        .onChange(of: store.pauseRequest) { _ in pause() }
        .onChange(of: exporter.message) { msg in
            // Terminal render outcomes must be visible outside the sheet.
            if !msg.isEmpty, !msg.hasPrefix("Rendering") {
                store.statusMessage = msg
            }
        }
        .onChange(of: store.project) { new in
            // Beats/markers never enter render or export.
            // Name/work-area change the export file/range but not
            // the preview: invalidate export only, no rebuild.
            var renderRelevant = true
            var exportRelevant = true
            if var old = lastProject {
                let nameChanged = old.name != new.name
                let areaChanged = old.workStart != new.workStart
                    || old.workEnd != new.workEnd
                old.name = new.name; old.beats = new.beats
                old.markers = new.markers
                old.workStart = new.workStart; old.workEnd = new.workEnd
                renderRelevant = old != new
                exportRelevant = renderRelevant || nameChanged || areaChanged
            }
            lastProject = new
            if exportRelevant { exporter.invalidate() }
            if renderRelevant { scheduleRebuild() }
        }
        .onChange(of: exporter.isExporting) { exporting in
            if exporting { rebuildWork?.cancel() }
            else { scheduleRebuild() }
        }
        .onChange(of: scenePhase) { phase in
            // .inactive fires for Control Center/calls too; the
            // debounced autosave covers those. Synchronous flush
            // only when actually backgrounding.
            if phase == .background {
                // .playback session would keep song/clip audio
                // playing behind other apps; pause first.
                if isPlaying { pause() }
                store.saveNow()
            }
        }
        .onChange(of: store.panelRequest) { request in
            if let request, let target = EditorPanel(rawValue: request) {
                panel = target
            }
            store.panelRequest = nil
        }
        .onChange(of: store.playhead) { newValue in
            if !isPlaying {
                let current = player.currentTime().seconds
                // Quarter-frame: keyframe jumps 10-60ms away
                // moved timecode without updating the frame.
                if abs(current - newValue)
                    > 0.25 / Double(max(1, store.project.fps)) {
                    seek(to: newValue, exact: true)
                }
            }
        }
        .onChange(of: showPhotoPicker) { if $0 { pause() } }
        .onChange(of: showFileImporter) { if $0 { pause() } }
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
            switch result {
            case .success(let urls):
                Task { await importFiles(urls) }
            case .failure(let error):
                if (error as NSError).code != NSUserCancelledError {
                    store.statusMessage = "Import failed: \(error.localizedDescription)"
                }
            }
        }
        .sheet(isPresented: $showExport) {
            ExportView(exporter: exporter)
                .environmentObject(store)
        }
    }

    // MARK: Header
    private var header: some View {
        VStack(spacing: 2) {
            HStack(spacing: 8) {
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
                    Label(exporter.isExporting
                          ? "Rendering \(percentValue(exporter.progress))%"
                          : "Render",
                          systemImage: exporter.isExporting
                          ? "hourglass" : "square.and.arrow.up")
                        .font(.subheadline.bold())
                        .accessibilityLabel(exporter.isExporting
                            ? "Rendering, \(percentValue(exporter.progress)) percent. Tap to open Render Queue"
                            : "Render — opens Render Queue")
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .frame(minHeight: 40)
                        .background(JETheme.accent)
                        .foregroundColor(.black)
                        .clipShape(Capsule())
                }
                .accessibilityIdentifier("render")
            }
            HStack(spacing: 6) {
                Button { pause(); store.undo() } label: {
                    VStack(spacing: 1) { Image(systemName: "arrow.uturn.backward"); Text("Undo").font(.caption2) }.frame(minWidth: 40, minHeight: 36).contentShape(Rectangle())
                }
                .disabled(!store.canUndo)
                .opacity(store.canUndo ? 1 : 0.35)
                .accessibilityLabel("Undo")
                .accessibilityIdentifier("undo")
                Button { pause(); store.redo() } label: {
                    VStack(spacing: 1) { Image(systemName: "arrow.uturn.forward"); Text("Redo").font(.caption2) }.frame(minWidth: 40, minHeight: 36).contentShape(Rectangle())
                }
                .disabled(!store.canRedo)
                .opacity(store.canRedo ? 1 : 0.35)
                .accessibilityLabel("Redo")
                .accessibilityIdentifier("redo")
                Menu {
                    Button("Photos (video or image)") { showPhotoPicker = true }
                    Button("Files (video, song, image)") { showFileImporter = true }
                } label: {
                    VStack(spacing: 1) { Image(systemName: "photo.on.rectangle.angled"); Text("Import").font(.caption2) }.frame(minWidth: 40, minHeight: 36).contentShape(Rectangle())
                }
                .disabled(importInFlight)
                .opacity(importInFlight ? 0.35 : 1)
                .accessibilityLabel("Import")
                .accessibilityIdentifier("import")
                Button { pause(); store.addTextLayer() } label: {
                    VStack(spacing: 1) { Image(systemName: "textformat"); Text("Text").font(.caption2) }.frame(minWidth: 40, minHeight: 36).contentShape(Rectangle())
                }
                .accessibilityLabel("Text — add text layer")
                Button { pause(); store.addAdjustmentLayer() } label: {
                    VStack(spacing: 1) { Image(systemName: "circle.lefthalf.filled"); Text("Adj Layer").font(.caption2) }.frame(minWidth: 40, minHeight: 36).contentShape(Rectangle())
                }
                .accessibilityLabel("Adj Layer — add adjustment layer")
                Button { pause(); store.addNullLayer() } label: {
                    VStack(spacing: 1) { Image(systemName: "square.dashed"); Text("Null").font(.caption2) }.frame(minWidth: 40, minHeight: 36).contentShape(Rectangle())
                }
                .accessibilityLabel("Null — add null object")
                Button {
                    showGuides.toggle()
                    store.statusMessage = showGuides
                        ? "Guides: white thirds, yellow action-safe, cyan title-safe"
                        : "Guides off"
                } label: {
                    VStack(spacing: 1) { Image(systemName: "square.grid.3x3"); Text("Guides").font(.caption2) }.frame(minWidth: 40, minHeight: 36).contentShape(Rectangle())
                        .foregroundColor(showGuides ? JETheme.accent : .white)
                }
                .accessibilityLabel("Guides — toggle guides")
                .accessibilityValue(showGuides ? "On" : "Off")
                Spacer()
            }
            .font(.subheadline)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            Text(store.statusMessage.isEmpty ? " " : store.statusMessage)
                .font(.caption2)
                .foregroundColor(JETheme.textDim)
                // 3-line cap: uncapped status starved the panel;
                // full text still reaches VoiceOver via the label.
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 15,
                       alignment: .topLeading)
                .accessibilityHidden(true)  // announced via store
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 2)
        .background(JETheme.panel)
        // Cap the whole header, not just the toolbar row: at
        // accessibility sizes Render/status starved the panel.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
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
                    .accessibilityHidden(true)
                if showGuides {
                    GuidesOverlay()
                        .frame(width: w, height: h)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                if let layer = store.selectedLayer,
                   store.playhead >= layer.start, store.playhead < layer.end {
                    // Selected-layer name chip: what a preview drag moves.
                    ZStack(alignment: .topLeading) {
                        Text("Selected: \(layer.name)")
                            .font(.caption2.bold())
                            .foregroundColor(.black)
                            .padding(.horizontal, 5).padding(.vertical, 2)
                            .background(JETheme.accent)
                            .clipShape(RoundedRectangle(cornerRadius: 3))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: max(40, w - 24), alignment: .leading)
                    }
                    .padding(6)
                    .frame(width: w, height: h, alignment: .topLeading)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
                if store.project.layers.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "film")
                            .font(.largeTitle)
                            .foregroundColor(JETheme.accent)
                            .accessibilityHidden(true)
                        Text(store.project.audio == nil ? "Import clips to start your edit" : "Song added — import clips to start your edit")
                            .font(.subheadline)
                            .foregroundColor(JETheme.textDim)
                        Button("Import Video or Image") { showPhotoPicker = true }
                            .buttonStyle(.borderedProminent)
                            .tint(JETheme.accentDark)
                            .disabled(importInFlight)
                            .opacity(importInFlight ? 0.35 : 1)
                        if true {
                            Button(store.project.audio == nil
                                   ? "Add from Files (clips / song)"
                                   : "Add Clips from Files") {
                                if importInFlight { store.statusMessage = "Import already running — wait for it to finish" }
                                else { showFileImporter = true }
                            }
                            .buttonStyle(.bordered)
                            .tint(JETheme.accent)
                        }
                    }
                    // Fixed preview height: cap Dynamic Type so the
                    // Import action never clips at AX sizes.
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .padding(.horizontal, 12)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { value in
                        // Drag must start on the picture, not the
                        // letterbox/panel around it.
                        let picX = (geo.size.width - w) / 2
                        let picY = (geo.size.height - h) / 2
                        guard value.startLocation.x >= picX,
                              value.startLocation.x <= picX + w,
                              value.startLocation.y >= picY,
                              value.startLocation.y <= picY + h else {
                            if !dragWarned {
                                dragWarned = true
                                store.statusMessage = "Drag on the picture to move the selected layer"
                            }
                            return
                        }
                        if isPlaying { pause() }
                        let sel = store.selectedLayer
                        let anySolo = store.project.layers.contains {
                            $0.solo && $0.enabled }
                        let invisible = sel.map {
                            !$0.enabled || (anySolo && !$0.solo)
                        } ?? false
                        guard let layer = sel, w > 0,
                              !layer.locked, !invisible,
                              store.playhead >= layer.start,
                              store.playhead < layer.end else {
                            if !dragWarned {
                                dragWarned = true
                                if let layer = sel {
                                    store.statusMessage = layer.locked
                                        ? "\(layer.name) is locked — unlock it to drag"
                                        : invisible
                                        ? "\(layer.name) is hidden/soloed out — show it to drag"
                                        : "Playhead is outside \(layer.name) — move it onto the layer to drag"
                                } else {
                                    store.statusMessage = "Select a layer in the Timeline to drag it"
                                }
                            }
                            return
                        }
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
                    .onEnded { _ in dragStart = nil; dragWarned = false; store.flushUndoStep() }
            )
            }
            // Portrait picture was ~78pt wide at 0.165 of an
            // iPhone 12 screen (139pt tall x 9/16) — too small to
            // judge an edit. 0.24 gives ~203pt tall / ~114pt wide
            // for 9:16; header/transport/tab slimming reclaims
            // ~27pt so the panel still gets ~285pt of the 763pt
            // safe height. Non-portrait unchanged.
            .frame(height: store.project.height > store.project.width
                   ? min(212, max(148, UIScreen.main.bounds.height * 0.24))
                   : min(130, max(96, UIScreen.main.bounds.height * 0.14)))
            // .ignore would swallow the empty-state Import button
            // for VoiceOver; contain while it is on screen.
            .accessibilityElement(children: store.project.layers.isEmpty
                                  ? .contain : .ignore)
            .accessibilityLabel("Composition preview")
            .accessibilityValue(store.selectedLayer.map {
                "Selected layer \($0.name), playhead \(String(format: "%.1f", store.playhead)) seconds"
            } ?? "No layer selected")
            .accessibilityHint("Position and scale are in Transform sliders")
        }
    }

    // MARK: Transport
    private var transport: some View {
        VStack(spacing: 1) {
            HStack(spacing: 6) {
                Button { seek(to: 0); store.playhead = 0 } label: {
                    Image(systemName: "backward.end.fill")
                        .frame(minWidth: 36, minHeight: 36).contentShape(Rectangle())
                        .accessibilityLabel("Go to start")
                }
                Button { stepFrame(-1) } label: {
                    Image(systemName: "backward.frame.fill")
                        .frame(minWidth: 36, minHeight: 36).contentShape(Rectangle())
                        .accessibilityLabel("Previous frame")
                }
                Button { jumpBeat(next: false) } label: {
                    VStack(spacing: 1) {
                        Image(systemName: "chevron.left.to.line")
                        Text("Beat").font(.caption2)
                    }
                    .frame(minWidth: 36, minHeight: 36).contentShape(Rectangle())
                    .accessibilityLabel("Previous beat")
                }
                Button { togglePlay() } label: {
                    Image(systemName: isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 36))
                        .frame(minWidth: 40, minHeight: 36).contentShape(Rectangle())
                        .foregroundColor(JETheme.accent)
                        .accessibilityLabel(isPlaying ? "Pause" : "Play")
                        .accessibilityIdentifier("playPause")
                }
                Button { jumpBeat(next: true) } label: {
                    VStack(spacing: 1) {
                        Image(systemName: "chevron.right.to.line")
                        Text("Beat").font(.caption2)
                    }
                    .frame(minWidth: 36, minHeight: 36).contentShape(Rectangle())
                    .accessibilityLabel("Next beat")
                }
                Button { stepFrame(1) } label: {
                    Image(systemName: "forward.frame.fill")
                        .frame(minWidth: 36, minHeight: 36).contentShape(Rectangle())
                        .accessibilityLabel("Next frame")
                }
                Button {
                    // AE End = last frame, not one past it.
                    let end = max(0, store.project.duration
                        - 1.0 / Double(max(1, store.project.fps)))
                    seek(to: end)
                    store.playhead = end
                } label: {
                    Image(systemName: "forward.end.fill")
                        .frame(minWidth: 36, minHeight: 36).contentShape(Rectangle())
                        .accessibilityLabel("Go to end")
                }
            }
            // Spacing 10 + shrinkable labels: at xxxLarge the
            // four labels overflowed the 390pt inner width.
            HStack(spacing: 10) {
                Button {
                    if isPlaying {
                        let now = player.currentTime().seconds
                        if now.isFinite { store.playhead = min(max(now, 0), store.project.duration) }
                    }
                    store.addBeatAtPlayhead()
                } label: {
                    Label("Add Beat", systemImage: "metronome")
                        .font(.caption.bold()).lineLimit(1).minimumScaleFactor(0.8)
                        .frame(minHeight: 36).contentShape(Rectangle())
                }
                .accessibilityLabel("Add Beat Marker")
                .accessibilityIdentifier("addBeat")
                Button {
                    if isPlaying {
                        let now = player.currentTime().seconds
                        if now.isFinite { store.playhead = min(max(now, 0), store.project.duration) }
                    }
                    store.addMarkerAtPlayhead()
                } label: {
                    Label("Marker", systemImage: "diamond.fill")
                        .foregroundColor(.cyan)
                        .font(.caption.bold()).lineLimit(1).minimumScaleFactor(0.8)
                        .frame(minWidth: 36, minHeight: 36).contentShape(Rectangle())
                }
                .accessibilityLabel("Add Composition Marker")
                Button {
                    loopPlayback.toggle()
                    let stale = (store.project.workStart ?? 0)
                        >= store.project.duration
                            - 0.5 / Double(max(1, store.project.fps))
                        || ((store.project.workEnd ?? store.project.duration)
                            - (store.project.workStart ?? 0)
                            <= 1.0 / Double(max(1, store.project.fps)))
                    store.statusMessage = loopPlayback
                        ? (store.project.workStart != nil && !stale
                           ? "Loop preview on (Work Area)"
                           : "Loop preview on (full comp)")
                        : "Loop preview off"
                } label: {
                    Label("Loop", systemImage: "repeat")
                        .font(.caption.bold()).lineLimit(1).minimumScaleFactor(0.8)
                        .foregroundColor(loopPlayback ? JETheme.accent : JETheme.textDim)
                        .frame(minWidth: 36, minHeight: 36).contentShape(Rectangle())
                }
                .accessibilityLabel("Loop Preview")
                .accessibilityValue(loopPlayback ? "On" : "Off")
                Button {
                    if exporter.isExporting {
                        store.statusMessage = "Rendering — preview quality changes after export"
                        return
                    }
                    fullPreviewQuality.toggle()
                    store.statusMessage = fullPreviewQuality
                        ? "Preview quality: Full (slower, sharper)"
                        : "Preview quality: Half (faster)"
                    rebuildPlayer(preserveTime: true)
                } label: {
                    Label(fullPreviewQuality ? "Full res" : "Half res",
                          systemImage: "rectangle.on.rectangle")
                        .font(.caption.bold()).lineLimit(1).minimumScaleFactor(0.8)
                        .foregroundColor(fullPreviewQuality ? JETheme.accent : JETheme.textDim)
                        .frame(minWidth: 36, minHeight: 36).contentShape(Rectangle())
                }
                .accessibilityLabel(fullPreviewQuality ? "Full res — preview quality" : "Half res — preview quality")
                .accessibilityIdentifier("previewQuality")
                .accessibilityValue(fullPreviewQuality ? "Full resolution" : "Half resolution")
            }
            HStack {
                Text(timeString(store.playhead))
                    .font(.caption.monospacedDigit())
                Slider(value: Binding(
                    get: { store.playhead },
                    set: { if isPlaying { pause() }; store.playhead = $0; seek(to: $0) }
                ), in: 0...max(0.1, store.project.duration))
                .tint(JETheme.accent)
                .accessibilityLabel("Playhead")
                .accessibilityValue(String(format: "%.1f seconds of %.1f seconds",
                                           store.playhead, store.project.duration))
                Text(timeString(store.project.duration))
                    .font(.caption.monospacedDigit())
                    .foregroundColor(JETheme.textDim)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 2)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .background(JETheme.panel)
    }

    /// Timecode readout 0:00:00:00 (hours:minutes:seconds:frames)
    private func timeString(_ t: Double) -> String {
        let t = t.isFinite ? min(max(0, t), 1_000_000) : 0
        let fps = max(1, store.project.fps)
        let totalFrames = Int(t * Double(fps) + 1e-6)  // floor: readout flips with frame
        let f = totalFrames % fps
        let sec = (totalFrames / fps) % 60
        let m = (totalFrames / (fps * 60)) % 60
        let h = totalFrames / (fps * 3600)
        return String(format: "%d:%02d:%02d:%02d", h, m, sec, f)
    }

    private func stepFrame(_ direction: Int) {
        pause()
        let fps = Double(max(1, store.project.fps))
        // Snap to frame grid first: off-grid playhead + 1/fps
        // disagreed with timecode by a frame.
        let frame = (store.playhead * fps).rounded(.down)
        let snapped = direction > 0
            ? (store.playhead * fps > frame + 0.001 ? frame + 1 : frame + 1)
            : (store.playhead * fps > frame + 0.001 ? frame : frame - 1)
        let t = min(max(snapped / fps, 0),
                    max(0, store.project.duration - 1.0 / fps))
        if t == store.playhead {
            store.statusMessage = direction < 0
                ? "Already at the first frame" : "Already at the last frame"
        }
        store.playhead = t
        seek(to: t, exact: true)
    }

    private func jumpBeat(next: Bool) {
        pause()
        let beats = store.project.beats.sorted()
        let target = next ? beats.first(where: { $0 > store.playhead + 0.01 })
                          : beats.last(where: { $0 < store.playhead - 0.01 })
        if let target {
            let clamped = min(max(target, 0), store.project.duration)
            store.playhead = clamped
            seek(to: clamped)
        } else {
            store.statusMessage = beats.isEmpty
                ? "No beat markers yet — tap Add Beat to add one"
                : (next ? "No beat after the playhead" : "No beat before the playhead")
        }
    }

    // MARK: Panels
    @ViewBuilder
    private var panelContent: some View {
        switch panel {
        case .timeline:
            TimelinePanel(pxPerSecond: $pxPerSecond,
                          onImportVideo: { if importInFlight { store.statusMessage = "Import already running — wait for it to finish" } else { showPhotoPicker = true } },
                          onImportFile: { if importInFlight { store.statusMessage = "Import already running — wait for it to finish" } else { showFileImporter = true } },
                          seek: { seek(to: $0) }, pause: { pause() },
                          onOpenEffects: {
                              expandBlendMask = true
                              panel = .effects
                          })
        case .transform:
            TransformPanel(copiedKeyframeProperty: $copiedKeyframeProperty)
        case .effects:
            EffectControlsPanel(expandBlendMask: $expandBlendMask)
        case .project:
            ProjectPanel(onImportVideo: { if importInFlight { store.statusMessage = "Import already running — wait for it to finish" } else { showPhotoPicker = true } },
                         onImportFile: { if importInFlight { store.statusMessage = "Import already running — wait for it to finish" } else { showFileImporter = true } })
        }
    }

    private var tabBar: some View {
        HStack(spacing: 0) {
            ForEach(EditorPanel.allCases, id: \.self) { p in
                Button {
                    panel = p
                } label: {
                    VStack(spacing: 2) {
                        Image(systemName: p.icon)
                        Text(p == .effects ? "Effects" : p.rawValue)
                            .font(.caption2).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 3)
                    .background(panel == p ? JETheme.panelLight : Color.clear)
                    .overlay(alignment: .top) {
                        Rectangle()
                            .fill(panel == p ? JETheme.accent : Color.clear)
                            .frame(height: 2)
                    }
                    .foregroundColor(panel == p ? .white : JETheme.textDim)
                }
                .accessibilityLabel(p == .effects ? "Effects — Effect Controls" : p.rawValue)
                .accessibilityAddTraits(panel == p ? [.isSelected] : [])
                .accessibilityIdentifier("panel-\(p.rawValue)")
            }
        }
        // Fixed chrome rows clip at accessibility text sizes;
        // cap chrome, panel content still scales fully.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .background(JETheme.panel)
    }

    // MARK: Player management
    private func installTimeObserver() {
        guard timeObserver == nil else { return }
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 60), queue: .main) { time in
            // Interruption/background pauses AVPlayer behind our back:
            // rate 0 for ~1s while isPlaying means reconcile the UI.
            // (Rebuilds briefly zero the rate, then play() resumes.)
            // Waiting-to-buffer is not a stall: rate 0 while
            // .waitingToPlayAtSpecifiedRate flipped UI to paused,
            // then the player started alone, desynced.
            if isPlaying && player.rate == 0
                && player.timeControlStatus != .waitingToPlayAtSpecifiedRate {
                stallTicks += 1
                if stallTicks > 60 {
                    pause()  // sync playhead + release audio session
                    stallTicks = 0
                    store.statusMessage = "Preview stalled — a clip may not decode. Try re-importing it"
                }
            } else {
                stallTicks = 0
            }
            if isPlaying {
                store.playhead = time.seconds.isFinite ? time.seconds : store.playhead
                // Loop honours the Work Area (B/N) like AE tutorials:
                // with one set, preview loops just that range.
                // Stale work area past shortened comp: loop full
                // comp instead of trapping at the last frame.
                let staleArea = (store.project.workStart ?? 0)
                    >= store.project.duration
                        - 0.5 / Double(max(1, store.project.fps))
                    || ((store.project.workEnd ?? store.project.duration)
                        - (store.project.workStart ?? 0)
                        <= 1.0 / Double(max(1, store.project.fps)))
                let loopEnd = loopPlayback && !staleArea
                    ? min(store.project.workEnd ?? store.project.duration,
                          store.project.duration)
                    : store.project.duration
                if time.seconds >= loopEnd - 0.5 / Double(max(1, store.project.fps)) {  // half-frame: last frame shows like export
                    if loopPlayback {
                        let loopStart = !staleArea
                            ? max(0, min(store.project.workStart ?? 0, loopEnd))
                            : 0
                        seek(to: loopStart)
                        store.playhead = loopStart
                        player.play()
                    } else {
                        // Rest on the last frame (Add Beat after a
                        // natural end must not stamp 0s).
                        store.playhead = loopEnd
                        pause()
                        store.playhead = loopEnd
                    }
                }
            }
        }
    }

    private func scheduleRebuild() {
        // Mid-export edits: invalidate still fires, but rebuilding
        // preview beside the render doubles composition memory.
        // onChange(isExporting) rebuilds once when it ends.
        if exporter.isExporting { return }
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
        rebuildWork?.cancel()
        lastRebuildAt = Date()
        let generation = Self.nextGeneration()
        rebuildGeneration = generation
        let t = preserveTime ? store.playhead : 0
        let project = store.project
        let renderScale = fullPreviewQuality ? 1.0 : 0.5
        // Build off the main thread (asset loading + text rendering),
        // preview at half resolution; export renders full-res.
        Self.buildQueue.async { [store] in
            // A newer rebuild is queued: skip this stale build entirely
            // instead of draining a backlog after a long drag.
            guard Self.isLatest(generation) else { return }
            let built = CompositionBuilder.build(project: project, renderScale: renderScale) {
                store.mediaURL($0)
            }
            DispatchQueue.main.async { [self] in
                guard generation == rebuildGeneration, !exporter.isExporting else { return }
                let item = AVPlayerItem(asset: built.composition)
                item.videoComposition = built.videoComposition
                item.audioMix = built.audioMix
                player.replaceCurrentItem(with: item)
                // Respect play/scrub that happened during the build:
                // stale captured t/wasPlaying must not snap back or
                // leave the button showing Pause over a frozen frame.
                seek(to: preserveTime ? store.playhead : t)
                if isPlaying { player.play() }
                // Build warnings: show once, don't re-spam/clobber,
                // clear when resolved, note extras.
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

    private func seek(to t: Double, exact: Bool = false) {
        let clamped = min(max(t.isFinite ? t : 0, 0), max(0, store.project.duration - 0.01))
        // Frame-stepping needs zero tolerance: at 60fps the scrub
        // tolerance is half a frame each way and can redisplay
        // the same frame while the timecode advances.
        let tol = exact ? CMTime.zero : CMTime(value: 1, timescale: 120)
        player.seek(to: CMTime(seconds: clamped, preferredTimescale: 600),
                    toleranceBefore: tol, toleranceAfter: tol)
    }

    private func togglePlay() {
        if exporter.isExporting, !isPlaying {
            store.statusMessage = "Rendering — preview resumes after export"
            return
        }
        if isPlaying {
            pause()
        } else if store.project.layers.isEmpty && store.project.audio == nil {
            store.statusMessage = "Import a clip first, then press play"
        } else {
            if store.playhead >= store.project.duration - 0.05 {
                seek(to: 0)
                store.playhead = 0
            }
            do {
                try AVAudioSession.sharedInstance().setActive(true)
            } catch {
                store.statusMessage = "Audio interrupted — try play again in a moment"
                return
            }
            player.play()
            isPlaying = true
        }
    }
    private func pause() {
        let wasPlaying = isPlaying
        if wasPlaying {
            // Sync playhead to displayed frame (observer lags
            // ~33ms; beat/split captured the stale value).
            let now = player.currentTime().seconds
            // Only sync within observer lag: a larger gap is a
            // pending jump (keyframe/preset) pause must not clobber.
            if now.isFinite, abs(store.playhead - now) < 0.15 {
                store.playhead = min(max(now, 0), store.project.duration)
            }
        }
        player.pause()
        isPlaying = false
        // Release the session only on the playing->paused edge:
        // ruler scrub calls pause() every drag tick and churned
        // the session (resuming other apps' audio repeatedly).
        if wasPlaying {
            try? AVAudioSession.sharedInstance()
                .setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    // MARK: Import
    /// Animated WebP/APNG and multipage TIFF/HEIF import as
    /// first-frame stills like GIFs; detect by frame count,
    /// not extension.
    private func isMultiFrameImage(_ url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil)
        else { return false }
        return CGImageSourceGetCount(source) > 1
    }

    @MainActor private func importPhotos(_ items: [PhotosPickerItem]) async {
        // Serialize batches: interleaved imports race append order
        // and status messages.
        guard !importInFlight else {
            store.statusMessage = "Import already running — wait for it to finish"
            return
        }
        importInFlight = true
        pause()  // audio behind picker + playhead jump lost otherwise
        store.beginImportBatch()
        store.statusMessage = "Importing…"
        defer { importInFlight = false; store.endImportBatch() }
        let batchGeneration = store.currentImportGeneration
        let batchPlayhead = store.playhead
        let layersBefore = store.project.layers.count
        var failures = 0
        var gifNote = false
        var importNotes: [String] = []
        var imagesImported = 0
        for item in items {
            guard batchGeneration == store.currentImportGeneration else {
                store.statusMessage = "Import stopped — project changed"
                return
            }
            let isMovie = item.supportedContentTypes.contains {
                $0.conforms(to: .movie) || $0.conforms(to: .livePhoto)
            }
            let isImage = !isMovie && item.supportedContentTypes.contains {
                $0.conforms(to: .image)
            }
            var movieFile: MovieFile?
            var imageFile: ImageFile?
            var loadError: String?
            if !isImage {
                do { movieFile = try await item.loadTransferable(type: MovieFile.self) }
                catch { loadError = error.localizedDescription }
            } else {
                do { imageFile = try await item.loadTransferable(type: ImageFile.self) }
                catch { loadError = error.localizedDescription }
            }
            if let movie = movieFile {
                // Transfer suspends: New Project during it must not
                // receive this clip.
                guard batchGeneration == store.currentImportGeneration else {
                    try? FileManager.default.removeItem(at: movie.url)
                    store.statusMessage = "Import stopped — project changed"
                    return
                }
                let storedMovie = Result { try store.copyIntoMedia(movie.url) }
                if case .success(let stored) = storedMovie {
                    if await !store.addVideoLayer(fileName: stored,
                                              displayName: "Clip \(store.project.layers.filter { $0.kind == .video }.count + 1)",
                                              expectedGeneration: batchGeneration) {
                        failures += 1
                    }
                } else {
                    failures += 1
                    if case .failure(let e) = storedMovie {
                        store.statusMessage = "Could not import that clip: \(e.localizedDescription)"
                    }
                }
                // Per-iteration delete: defer in a loop runs at
                // function exit, accumulating every temp copy.
                try? FileManager.default.removeItem(at: movie.url)
            } else if let image = imageFile {
                guard batchGeneration == store.currentImportGeneration else {
                    try? FileManager.default.removeItem(at: image.url)
                    store.statusMessage = "Import stopped — project changed"
                    return
                }
                // Still image / PNG overlay. Size cap on the temp file
                // before copying into media (never loaded into memory).
                let size = (try? FileManager.default.attributesOfItem(
                    atPath: image.url.path))?[.size] as? Int ?? 0
                guard size > 0, size <= 64 * 1024 * 1024 else {
                    failures += 1
                    store.statusMessage = size <= 0 ? "That image file is empty" : "That image is too large to import"
                    try? FileManager.default.removeItem(at: image.url)
                    continue
                }
                let rawExt = image.url.pathExtension.lowercased()
                let ext = ["png", "jpg", "jpeg", "heic", "heif", "gif", "webp", "tiff"].contains(rawExt) ? rawExt : "jpg"
                let storedImage = Result { try store.copyIntoMedia(image.url) }
                if case .success(let stored) = storedImage {
                    store.playhead = batchPlayhead
                    let imageOK = store.addImageLayer(fileName: stored,
                                        displayName: "Image \(store.project.layers.filter { $0.kind == .image }.count + 1)")
                    if imageOK { imagesImported += 1 } else { failures += 1 }
                    if imageOK, ext == "gif" || isMultiFrameImage(image.url) {
                        gifNote = true
                        store.statusMessage += " — animated image added as a still (first frame)"
                    }
                } else {
                    failures += 1
                    if case .failure(let e) = storedImage {
                        store.statusMessage = "Could not import that image: \(e.localizedDescription)"
                    }
                }
                try? FileManager.default.removeItem(at: image.url)
            } else {
                failures += 1
                store.statusMessage = loadError.map {
                    "That item could not be imported: \($0) — check iCloud download / connection and retry"
                } ?? "That item could not be imported"
            }
            // Success-side notes (muted/matte/truncation) must
            // survive the batch summary, not be overwritten by it.
            for (needle, note) in [
                ("clip audio muted", "clip audio muted under the song"),
                ("clip(s) under the song", "clips muted under the song"),
                ("track matte cleared", "top track matte cleared"),
                ("first hour; trim", "clip truncated to the first hour"),
                ("embedded subtitles", "embedded subtitles not carried"),
                ("only the first hour can export", "song past the first hour won't export"),
            ] where store.statusMessage.contains(needle)
                && !importNotes.contains(note) {
                importNotes.append(note)
            }
        }
        if items.count > 1 {
            let added = store.project.layers.count - layersBefore
            // Keep the specific failure reason the loop just set —
            // the summary alone loses why (too large, unreadable…).
            let last = store.statusMessage
            let reason = failures > 0 && !last.isEmpty
                && !last.hasPrefix("Added") && !last.hasPrefix("Animated image added")
                && !last.hasPrefix("Song set")
                ? " (\(last))" : ""
            store.statusMessage = "Added \(added) of \(items.count) items"
                + (failures > 0 ? " — \(failures) couldn't be imported\(reason)" : "")
                + (gifNote ? " (animated images added as stills)" : "")
                + (importNotes.isEmpty ? "" : " — " + importNotes.joined(separator: "; "))
                + (imagesImported > 1 ? " — images stacked at the playhead, drag them apart in Timeline" : "")
        }
    }

    @MainActor private func importFiles(_ urls: [URL]) async {
        guard !importInFlight else {
            store.statusMessage = "Import already running — wait for it to finish"
            return
        }
        importInFlight = true
        pause()
        store.beginImportBatch()
        store.statusMessage = "Importing…"
        defer { importInFlight = false; store.endImportBatch() }
        // Cap the batch like Photos import: hundreds of files froze
        // the main actor copying one by one.
        let truncated = urls.count > 12
        let urls = Array(urls.prefix(12))
        var songsImported = 0
        let batchGeneration = store.currentImportGeneration
        let batchPlayhead = store.playhead
        let layersBefore = store.project.layers.count
        var failures = 0
        var gifNote = false
        var importNotes: [String] = []
        var imagesImported = 0
        for url in urls {
            guard batchGeneration == store.currentImportGeneration else {
                store.statusMessage = "Import stopped — project changed"
                return
            }
            let ext = url.pathExtension.lowercased()
            let ut = UTType(filenameExtension: ext)
            let isAudio = ut?.conforms(to: .audio) == true
                || ["mp3", "m4a", "wav", "aac", "aiff", "aif", "flac", "caf", "ogg", "opus"].contains(ext)
            let isImage = ut?.conforms(to: .image) == true
                || ["png", "jpg", "jpeg", "heic", "heif", "gif", "webp", "tiff", "tif", "bmp"].contains(ext)
            if isImage {
                // Same 64MB cap as Photos import.
                let scoped = url.startAccessingSecurityScopedResource()
                let size = (try? FileManager.default.attributesOfItem(
                    atPath: url.path))?[.size] as? Int ?? 0
                if scoped { url.stopAccessingSecurityScopedResource() }
                guard size > 0, size <= 64 * 1024 * 1024 else {
                    failures += 1
                    store.statusMessage = size <= 0 ? "That image file is empty" : "That image is too large to import"
                    continue
                }
            }
            let storedResult = Result { try store.copyIntoMedia(url) }
            guard case .success(let stored) = storedResult else {
                failures += 1
                if case .failure(let e) = storedResult {
                    store.statusMessage = "Could not import \(url.lastPathComponent): \(e.localizedDescription)"
                }
                continue
            }
            guard batchGeneration == store.currentImportGeneration else {
                try? FileManager.default.removeItem(at: store.mediaURL(stored))
                store.statusMessage = "Import stopped — project changed"
                return
            }
            if isImage {
                store.playhead = batchPlayhead
                let imageOK = store.addImageLayer(fileName: stored,
                                    displayName: url.deletingPathExtension().lastPathComponent)
                if imageOK { imagesImported += 1 } else { failures += 1 }
                if imageOK, ext == "gif" || isMultiFrameImage(store.mediaURL(stored)) {
                    gifNote = true
                    store.statusMessage += " — animated image added as a still (first frame)"
                }
            } else if isAudio {
                if await store.setAudio(fileName: stored, displayName: url.deletingPathExtension().lastPathComponent, expectedGeneration: batchGeneration) {
                    songsImported += 1
                } else {
                    failures += 1
                }
            } else {
                // Extensionless/unknown-extension files: probe tracks
                // so a song without .mp3 still imports as the song
                // instead of failing as video.
                let probe = AVURLAsset(url: store.mediaURL(stored))
                let probeVideo = ((try? await probe.loadTracks(
                    withMediaType: .video)) ?? []).isEmpty == false
                let probeAudio = ((try? await probe.loadTracks(
                    withMediaType: .audio)) ?? []).isEmpty == false
                if !probeVideo && probeAudio {
                    if await store.setAudio(
                        fileName: stored,
                        displayName: url.deletingPathExtension()
                            .lastPathComponent,
                        expectedGeneration: batchGeneration) {
                        songsImported += 1
                    } else {
                        failures += 1
                    }
                } else if await !store.addVideoLayer(
                    fileName: stored,
                    displayName: url.deletingPathExtension()
                        .lastPathComponent,
                    expectedGeneration: batchGeneration) {
                    failures += 1
                }
            }
            // Success-side notes (muted/matte/truncation) must
            // survive the batch summary, not be overwritten by it.
            for (needle, note) in [
                ("clip audio muted", "clip audio muted under the song"),
                ("clip(s) under the song", "clips muted under the song"),
                ("track matte cleared", "top track matte cleared"),
                ("first hour; trim", "clip truncated to the first hour"),
                ("embedded subtitles", "embedded subtitles not carried"),
                ("only the first hour can export", "song past the first hour won't export"),
            ] where store.statusMessage.contains(needle)
                && !importNotes.contains(note) {
                importNotes.append(note)
            }
        }
        if urls.count > 1 {
            let added = store.project.layers.count - layersBefore
            let last = store.statusMessage
            let reason = failures > 0 && !last.isEmpty
                && !last.hasPrefix("Added") && !last.hasPrefix("Animated image added")
                && !last.hasPrefix("Song set")
                ? " (\(last))" : ""
            store.statusMessage = "Imported \(urls.count - failures) of \(urls.count) files (\(added) new layers)"
                + (failures > 0 ? " — \(failures) couldn't be imported\(reason)" : "")
                + (gifNote ? " (animated images added as stills)" : "")
                + (importNotes.isEmpty ? "" : " — " + importNotes.joined(separator: "; "))
                + (imagesImported > 1 ? " — images stacked at the playhead, drag them apart in Timeline" : "")
                + (songsImported > 1 ? " — only the last song is kept" : "")
                + (truncated ? " — first 12 files only" : "")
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

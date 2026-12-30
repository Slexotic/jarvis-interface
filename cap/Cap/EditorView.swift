import SwiftUI
import AVFoundation
import PhotosUI
import UniformTypeIdentifiers

enum CapTool: String, CaseIterable, Identifiable {
    case edit = "Edit", audio = "Audio", text = "Text", overlay = "Overlay"
    case effects = "Effects", filters = "Filters", adjust = "Adjust"
    case animation = "Animation", speed = "Speed", keyframe = "Keyframe"
    case captions = "Captions", stickers = "Stickers", canvas = "Canvas"
    case ai = "AI tools", project = "Project"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .edit: return "scissors"
        case .audio: return "music.note"
        case .text: return "textformat"
        case .overlay: return "square.stack.3d.up"
        case .effects: return "sparkles"
        case .filters: return "camera.filters"
        case .adjust: return "slider.horizontal.3"
        case .animation: return "wand.and.stars"
        case .speed: return "gauge.with.dots.needle.67percent"
        case .keyframe: return "diamond"
        case .captions: return "captions.bubble"
        case .stickers: return "face.smiling"
        case .canvas: return "rectangle.dashed"
        case .ai: return "brain"
        case .project: return "folder"
        }
    }
}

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

struct EditorView: View {
    @EnvironmentObject var store: CapStore
    @Environment(\.scenePhase) private var scenePhase
    var onClose: () -> Void
    var initialTool: CapTool? = nil
    /// Home "Photo editor": open the picker for a MAIN clip on entry
    /// (importing it as an overlay left a PiP with no base clip,
    /// zero project duration and no way to export).
    var initialImportPhotos = false
    @StateObject private var exporter = CapExporter()
    @State private var activeTool: CapTool? = nil
    @State private var showExport = false
    @State private var showPhotoPicker = false
    @State private var showFileImporter = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var pendingImport: String? = nil
    @State private var importAsOverlay = false
    @State private var isPlaying = false
    @State private var previewImage: UIImage? = nil
    @State private var playTimer: Timer? = nil
    @State private var audioPlayer: AVPlayer? = nil
    @State private var pxPerSecond: Double = 46
    @State private var renderGeneration = 0
    @State private var importTask: Task<Void, Never>? = nil

    var body: some View {
        VStack(spacing: 0) {
            header
            preview
            transport
            timeline
            toolRow
        }
        .background(Color.black.ignoresSafeArea())
        .foregroundColor(.white)
        .overlay(alignment: .bottom) {
            if !store.status.isEmpty {
                Text(store.status).font(.caption)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(Color.white.opacity(0.16))
                    .clipShape(Capsule())
                    .padding(.bottom, 86)
                    .allowsHitTesting(false)
            }
        }
        .onAppear {
            renderPreview()
            if let initialTool { openTool(initialTool) }
            if initialImportPhotos {
                importAsOverlay = false
                showPhotoPicker = true
            }
        }
        .onChange(of: store.project) { project in
            // A deleted music/voice/extra track left its selection
            // behind, so the next track added there was born
            // selected (drag/trim armed without a tap).
            if selectedAudioVoice == false, project.music == nil {
                selectedAudioVoice = nil
            }
            if selectedAudioVoice == true, project.voice == nil {
                selectedAudioVoice = nil
            }
            if let id = selectedAudioClipID,
               !project.audioClips.contains(where: { $0.id == id }) {
                selectedAudioClipID = nil
            }
            renderPreview()
        }
        .onChange(of: store.playhead) { _ in if !isPlaying { renderPreview() } }
        .onChange(of: scenePhase) { phase in
            // Wall-clock playhead vs AVPlayer: backgrounding or an
            // interruption desynced them and isPlaying lied.
            if phase != .active { pause() }
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: $photoItems,
                      maxSelectionCount: 20, matching: .any(of: [.videos, .images]))
        .onChange(of: photoItems) { items in
            guard !items.isEmpty else { return }
            let asOverlay = importAsOverlay
            importAsOverlay = false
            enqueueImport { await importPhotos(items, asOverlay: asOverlay) }
            photoItems = []
        }
        .fileImporter(isPresented: $showFileImporter,
                      allowedContentTypes: [.movie, .audio, .mp3, .mpeg4Audio,
                                            .wav, .image, .png, .jpeg],
                      allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                let asOverlay = importAsOverlay
                importAsOverlay = false
                enqueueImport { await importFiles(urls, asOverlay: asOverlay) }
            case .failure(let error):
                importAsOverlay = false
                if (error as NSError).code != CocoaError.Code.userCancelled.rawValue {
                    store.status = "Import failed: \(error.localizedDescription)"
                }
            }
        }
        .sheet(isPresented: $showExport) {
            ExportSheet(exporter: exporter).environmentObject(store)
                .presentationDetents([.height(430), .large])
                // Dismissing mid-export orphaned the render: it
                // finished with no UI left to share/save it.
                .interactiveDismissDisabled(exporter.isExporting)
        }
        .sheet(item: $activeTool, onDismiss: {
            if pendingImport == "photos" { showPhotoPicker = true }
            if pendingImport == "files" { showFileImporter = true }
            pendingImport = nil
        }) { tool in
            ToolSheet(tool: tool,
                      onImportPhotos: {
                          importAsOverlay = false
                          pendingImport = "photos"; activeTool = nil
                      },
                      onImportFiles: {
                          importAsOverlay = false
                          pendingImport = "files"; activeTool = nil
                      },
                      onImportOverlay: {
                          importAsOverlay = true
                          pendingImport = "photos"; activeTool = nil
                      },
                      onImportOverlayFiles: {
                          importAsOverlay = true
                          pendingImport = "files"; activeTool = nil
                      },
                      onOpenTool: { openTool($0) })
                .environmentObject(store)
                .presentationDetents([.height(380), .large])
                .presentationDragIndicator(.visible)
        }
    }

    // MARK: Header — back, undo/redo, title, teal Export pill
    private var header: some View {
        HStack(spacing: 16) {
            Button { pause(); store.save(); onClose() } label: {
                Image(systemName: "chevron.left").font(.headline)
            }
            .accessibilityLabel("Back to projects")
            Button { pause(); store.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                .disabled(!store.canUndo).opacity(store.canUndo ? 1 : 0.35)
                .accessibilityLabel("Undo")
            Button { pause(); store.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                .disabled(!store.canRedo).opacity(store.canRedo ? 1 : 0.35)
                .accessibilityLabel("Redo")
            VStack(alignment: .leading, spacing: 0) {
                Text(store.project.name).font(.subheadline.bold()).lineLimit(1)
                    .truncationMode(.tail)
                Text("\(store.project.ratio.rawValue) · \(store.project.fps)fps · FREE")
                    .font(.caption2).foregroundColor(CapTheme.textDim)
            }
            Spacer()
            Button {
                pause(); showExport = true
            } label: {
                Text("Export").font(.subheadline.bold())
                    .padding(.horizontal, 18).padding(.vertical, 8)
                    .background(CapTheme.accent).foregroundColor(.black)
                    .clipShape(Capsule())
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
    }

    // MARK: Preview — tap selects overlay/PiP (tap empty = play/pause),
    // drag moves it (center guides snap), pinch scales, two-finger
    // rotate rotates. Keyframed items get a keyframe at the playhead.
    @State private var previewDragOverlay: Overlay? = nil
    @State private var previewDragClip: Clip? = nil
    @State private var previewDragLocal = 0.0
    @State private var previewDragMoved = false
    @State private var previewPinchOrigin: (scale: Double, rotation: Double)? = nil
    @State private var previewCurrentScale = 1.0
    @State private var previewCurrentRotation = 0.0
    @State private var previewGuideX = false
    @State private var previewGuideY = false
    @State private var previewMagnifyActive = false
    @State private var previewRotateActive = false

    private enum PreviewHit: Equatable { case overlay(UUID), clip(UUID) }
    /// Topmost item under a normalized canvas point at the playhead:
    /// overlays (last drawn on top), then PiP clips, then the selected
    /// main clip (so a selected main clip can be reframed by drag).
    private func previewHit(at point: CGPoint,
                            includeMainFallback: Bool = true) -> PreviewHit? {
        let size = store.project.ratio.size
        let aspect = Double(size.w) / Double(size.h)
        for o in store.project.overlays.reversed()
        where store.playhead >= o.start && store.playhead < o.end {
            let tr = o.transform(atLocal: store.playhead - o.start)
            let half = overlayHitHalfExtents(o, scale: tr.scale, aspect: aspect)
            if abs(Double(point.x) - tr.x) <= half.x,
               abs(Double(point.y) - tr.y) <= half.y {
                return .overlay(o.id)
            }
        }
        for c in store.project.overlayClips.reversed()
        where store.playhead >= c.startTime
            && store.playhead < c.startTime + c.duration {
            let tr = c.transform(atLocal: store.playhead - c.startTime)
            let half = clipHitHalfExtents(scale: tr.scale)
            if abs(Double(point.x) - tr.x) <= half.x,
               abs(Double(point.y) - tr.y) <= half.y {
                return .clip(c.id)
            }
        }
        guard includeMainFallback else { return nil }
        if let id = store.selectedClipID,
           let idx = store.project.clips.firstIndex(where: { $0.id == id }),
           store.playhead >= store.project.clipStart(idx),
           store.playhead < store.project.clipStart(idx)
               + store.project.clips[idx].duration {
            return .clip(id)
        }
        return nil
    }
    private func previewSelect(_ hit: PreviewHit) {
        switch hit {
        case .overlay(let id):
            store.selectedOverlayID = id; store.selectedClipID = nil
        case .clip(let id):
            store.selectedClipID = id; store.selectedOverlayID = nil
        }
        store.status = "Drag to move · pinch to scale · rotate with two fingers"
    }
    /// Snapshot the hit item for a drag/pinch/rotate gesture.
    private func previewBegin(_ hit: PreviewHit) {
        pause(); store.pushUndo()
        previewDragMoved = false
        switch hit {
        case .overlay(let id):
            previewDragOverlay = store.project.overlays.first { $0.id == id }
            previewDragClip = nil
            previewDragLocal = previewDragOverlay.map {
                min(max(store.playhead - $0.start, 0), $0.duration) } ?? 0
        case .clip(let id):
            previewDragClip = store.project.overlayClips.first { $0.id == id }
                ?? store.project.clips.first { $0.id == id }
            previewDragOverlay = nil
            if let idx = store.project.clips.firstIndex(where: { $0.id == id }) {
                previewDragLocal = min(max(
                    store.playhead - store.project.clipStart(idx), 0),
                    store.project.clips[idx].duration)
            } else {
                previewDragLocal = previewDragClip.map {
                    min(max(store.playhead - $0.startTime, 0), $0.duration)
                } ?? 0
            }
        }
    }
    private func previewInitCurrent() {
        let tr = previewDragOverlay?.transform(atLocal: previewDragLocal)
            ?? previewDragClip?.transform(atLocal: previewDragLocal)
        previewCurrentScale = tr?.scale ?? 1
        previewCurrentRotation = tr?.rotation ?? 0
    }
    private func previewApply(x: Double, y: Double,
                              scale: Double, rotation: Double) {
        let nx = previewSnapCenter(clampedPreviewPosition(x))
        let ny = previewSnapCenter(clampedPreviewPosition(y))
        previewGuideX = nx == 0.5 && abs(x - 0.5) <= 0.02
        previewGuideY = ny == 0.5 && abs(y - 0.5) <= 0.02
        let ns = min(max(scale, 0.05), 5)
        let nr = snappedPreviewRotation(rotation)
        previewCurrentScale = ns
        previewCurrentRotation = nr
        if var o = previewDragOverlay {
            o.setPreviewTransform(atLocal: previewDragLocal,
                                  x: nx, y: ny, scale: ns, rotation: nr)
            store.replaceOverlay(o)
        } else if var c = previewDragClip {
            c.setPreviewTransform(atLocal: previewDragLocal,
                                  x: nx, y: ny, scale: ns, rotation: nr)
            store.replaceClip(c)
        }
    }
    private func previewEnd() {
        previewDragOverlay = nil; previewDragClip = nil
        previewPinchOrigin = nil
        previewGuideX = false; previewGuideY = false
        store.save()
    }
    /// Selection box + center guides for the selected item.
    @ViewBuilder
    private func previewSelection(canvasW: CGFloat, canvasH: CGFloat,
                                  originX: CGFloat, originY: CGFloat) -> some View {
        let size = store.project.ratio.size
        let aspect = Double(size.w) / Double(size.h)
        let box: (x: Double, y: Double, halfX: Double, halfY: Double,
                  rotation: Double)? = {
            if let o = store.selectedOverlay,
               store.playhead >= o.start, store.playhead < o.end {
                let tr = o.transform(atLocal: store.playhead - o.start)
                let half = overlayHitHalfExtents(o, scale: tr.scale,
                                                 aspect: aspect)
                return (tr.x, tr.y, half.x, half.y, tr.rotation)
            }
            if let c = store.selectedClip {
                let isOverlay = store.project.overlayClips
                    .contains { $0.id == c.id }
                let start = isOverlay ? c.startTime
                    : store.project.clips.firstIndex { $0.id == c.id }
                        .map { store.project.clipStart($0) } ?? 0
                guard store.playhead >= start,
                      store.playhead < start + c.duration else { return nil }
                let tr = c.transform(atLocal: store.playhead - start)
                let half = clipHitHalfExtents(scale: tr.scale)
                return (tr.x, tr.y, half.x, half.y, tr.rotation)
            }
            return nil
        }()
        if let box {
            RoundedRectangle(cornerRadius: 4)
                .stroke(CapTheme.accent, lineWidth: 1.5)
                .frame(width: CGFloat(box.halfX * 2) * canvasW,
                       height: CGFloat(box.halfY * 2) * canvasH)
                .rotationEffect(.degrees(box.rotation))
                .position(x: originX + CGFloat(box.x) * canvasW,
                          y: originY + CGFloat(box.y) * canvasH)
                .allowsHitTesting(false)
        }
        if previewGuideX {
            Rectangle().fill(CapTheme.accent).frame(width: 1, height: canvasH)
                .position(x: originX + canvasW / 2, y: originY + canvasH / 2)
                .allowsHitTesting(false)
        }
        if previewGuideY {
            Rectangle().fill(CapTheme.accent).frame(width: canvasW, height: 1)
                .position(x: originX + canvasW / 2, y: originY + canvasH / 2)
                .allowsHitTesting(false)
        }
    }

    private var preview: some View {
        GeometryReader { geo in
            let size = store.project.ratio.size
            let aspect = CGFloat(size.w) / CGFloat(size.h)
            let w = min(geo.size.width, geo.size.height * aspect)
            let h = w / aspect
            let originX = (geo.size.width - w) / 2
            let originY = (geo.size.height - h) / 2
            ZStack {
                Color.black
                if let previewImage {
                    Image(uiImage: previewImage)
                        .resizable().scaledToFit()
                        .frame(width: w, height: h)
                }
                previewSelection(canvasW: w, canvasH: h,
                                 originX: originX, originY: originY)
                if store.project.clips.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 44)).foregroundColor(CapTheme.accent)
                        Text("Add clips to start").font(.headline)
                        Button("Add video / photo") { importAsOverlay = false; showPhotoPicker = true }
                            .buttonStyle(.borderedProminent)
                            .tint(CapTheme.accent).foregroundColor(.black)
                        Button("Import from Files") { importAsOverlay = false; showFileImporter = true }
                            .font(.caption).foregroundColor(CapTheme.textDim)
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard previewPinchOrigin == nil,
                              hypot(value.translation.width,
                                    value.translation.height) > 6
                        else { return }
                        if previewDragOverlay == nil && previewDragClip == nil {
                            let start = CGPoint(
                                x: (value.startLocation.x - originX) / w,
                                y: (value.startLocation.y - originY) / h)
                            guard start.x >= 0, start.x <= 1,
                                  start.y >= 0, start.y <= 1,
                                  let hit = previewHit(at: start)
                            else { return }
                            previewSelect(hit)
                            previewBegin(hit)
                        }
                        previewDragMoved = true
                        let dx = Double(value.translation.width / w)
                        let dy = Double(value.translation.height / h)
                        if let o = previewDragOverlay {
                            let tr = o.transform(atLocal: previewDragLocal)
                            previewApply(x: tr.x + dx, y: tr.y + dy,
                                         scale: tr.scale, rotation: tr.rotation)
                        } else if let c = previewDragClip {
                            let tr = c.transform(atLocal: previewDragLocal)
                            previewApply(x: tr.x + dx, y: tr.y + dy,
                                         scale: tr.scale, rotation: tr.rotation)
                        }
                    }
                    .onEnded { value in
                        if previewDragMoved {
                            previewEnd()
                        } else if hypot(value.translation.width,
                                        value.translation.height) <= 6,
                                  !store.project.clips.isEmpty {
                            let point = CGPoint(
                                x: (value.location.x - originX) / w,
                                y: (value.location.y - originY) / h)
                            if point.x >= 0, point.x <= 1,
                               point.y >= 0, point.y <= 1,
                               // Main-clip fallback is drag-only:
                               // with it, tapping the preview after
                               // selecting a clip always opened Edit
                               // and play/pause was unreachable.
                               let hit = previewHit(at: point,
                                                    includeMainFallback: false) {
                                let already = (store.selectedOverlayID != nil
                                    && hit == .overlay(store.selectedOverlayID!))
                                    || (store.selectedClipID != nil
                                        && hit == .clip(store.selectedClipID!))
                                if already {
                                    // Stickers/shapes style in Stickers,
                                    // not Text (their controls aren't there).
                                    openTool(store.selectedOverlay.map {
                                        overlayStyleToolName($0.kind) == "Stickers"
                                            ? CapTool.stickers : CapTool.text
                                    } ?? .edit)
                                } else {
                                    previewSelect(hit)
                                }
                            } else {
                                togglePlay()
                            }
                        }
                        previewDragMoved = false
                    }
            , including: store.project.clips.isEmpty ? .none : .all)
            .simultaneousGesture(
                MagnificationGesture()
                    .onChanged { value in
                        // A pinch starting mid-drag re-began the
                        // gesture and reset the drag snapshot.
                        guard !previewDragMoved else { return }
                        previewMagnifyActive = true
                        if previewPinchOrigin == nil {
                            guard let hit = store.selectedOverlayID
                                    .map(PreviewHit.overlay)
                                    ?? store.selectedClipID.map(PreviewHit.clip)
                            else { return }
                            previewBegin(hit); previewInitCurrent()
                            let tr = previewDragOverlay?.transform(
                                atLocal: previewDragLocal)
                                ?? previewDragClip?.transform(
                                    atLocal: previewDragLocal)
                            previewPinchOrigin = (tr?.scale ?? 1,
                                                  tr?.rotation ?? 0)
                        }
                        guard let origin = previewPinchOrigin else { return }
                        let tr = previewDragOverlay?.transform(
                            atLocal: previewDragLocal)
                            ?? previewDragClip?.transform(
                                atLocal: previewDragLocal)
                        previewApply(x: tr?.x ?? 0.5, y: tr?.y ?? 0.5,
                                     scale: origin.scale * Double(value),
                                     rotation: previewCurrentRotation)
                    }
                    .onEnded { _ in
                        // Lifting one finger must not end the
                        // surviving rotate gesture (it re-origined
                        // and double-counted).
                        previewMagnifyActive = false
                        if !previewRotateActive { previewEnd() }
                    }
            , including: store.project.clips.isEmpty ? .none : .all)
            .simultaneousGesture(
                RotationGesture()
                    .onChanged { angle in
                        guard !previewDragMoved else { return }
                        previewRotateActive = true
                        if previewPinchOrigin == nil {
                            guard let hit = store.selectedOverlayID
                                    .map(PreviewHit.overlay)
                                    ?? store.selectedClipID.map(PreviewHit.clip)
                            else { return }
                            previewBegin(hit); previewInitCurrent()
                            let tr = previewDragOverlay?.transform(
                                atLocal: previewDragLocal)
                                ?? previewDragClip?.transform(
                                    atLocal: previewDragLocal)
                            previewPinchOrigin = (tr?.scale ?? 1,
                                                  tr?.rotation ?? 0)
                        }
                        guard let origin = previewPinchOrigin else { return }
                        let tr = previewDragOverlay?.transform(
                            atLocal: previewDragLocal)
                            ?? previewDragClip?.transform(
                                atLocal: previewDragLocal)
                        previewApply(x: tr?.x ?? 0.5, y: tr?.y ?? 0.5,
                                     scale: previewCurrentScale,
                                     rotation: origin.rotation
                                         + angle.degrees)
                    }
                    .onEnded { _ in
                        previewRotateActive = false
                        if !previewMagnifyActive { previewEnd() }
                    }
            , including: store.project.clips.isEmpty ? .none : .all)
        }
        .frame(height: 300)
    }

    private var transport: some View {
        HStack(spacing: 16) {
            Text(transportTimeText(store.playhead)).font(.caption.monospacedDigit())
            Button { seek(0) } label: { Image(systemName: "backward.end.fill") }
                .accessibilityLabel("Go to start")
            Button { step(-1) } label: { Image(systemName: "backward.frame.fill") }
                .accessibilityLabel("Previous frame")
            Button { togglePlay() } label: {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 30))
            }
            .accessibilityLabel(isPlaying ? "Pause" : "Play")
            Button { step(1) } label: { Image(systemName: "forward.frame.fill") }
                .accessibilityLabel("Next frame")
            Button { seek(store.project.duration) } label: {
                Image(systemName: "forward.end.fill")
            }
            .accessibilityLabel("Go to end")
            Button {
                store.addBeat()
            } label: { Image(systemName: "metronome") }
            .accessibilityLabel("Toggle beat marker")
            Spacer()
            Text(transportTimeText(store.project.duration))
                .font(.caption.monospacedDigit()).foregroundColor(CapTheme.textDim)
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
    }
    private func step(_ direction: Int) {
        seek(store.playhead + Double(direction) / Double(max(1, store.project.fps)))
    }
    private func seek(_ t: Double) {
        store.playhead = min(max(t, 0), max(0, store.project.duration))
        if isPlaying, let audioPlayer {
            audioPlayer.seek(
                to: CMTime(seconds: store.playhead, preferredTimescale: 600),
                toleranceBefore: .zero, toleranceAfter: .zero)
        }
        renderPreview()
    }

    // MARK: Timeline — clips, transition diamonds, overlay + audio rows, fixed playhead
    // Gestures: drag empty/unselected area scrubs (snapping to clip
    // edges/beats), pinch or +/- zooms, tap selects, tap selected
    // opens its tools, dragging a selected item moves/reorders it,
    // white edge handles on the selected item trim it.
    @State private var dragOrigin: Double? = nil
    @State private var timelineDragVertical = false
    @State private var dragStartWidth = 0.0
    @State private var zoomOrigin: Double? = nil
    @State private var selectedAudioVoice: Bool? = nil  // nil none, false music, true voice
    @State private var selectedAudioClipID: UUID? = nil  // stacked extra audio
    @State private var trimClipSnapshot: Clip? = nil
    @State private var trimOverlaySnapshot: Overlay? = nil
    @State private var trimAudioSnapshot: AudioTrack? = nil
    @State private var moveClipSnapshot: Clip? = nil
    @State private var moveOverlaySnapshot: Overlay? = nil
    @State private var moveAudioSnapshot: AudioTrack? = nil
    @State private var reorderOrigin: (id: UUID, start: Double, duration: Double)? = nil

    private var snapThreshold: Double { 9 / max(1, pxPerSecond) }
    private func snap(_ t: Double) -> Double {
        snappedTime(t, targets: store.project.snapTargets,
                    threshold: snapThreshold)
    }
    /// Snap a moving item by whichever edge (start or end) is closer
    /// to a target.
    private func snappedStart(_ start: Double, duration: Double) -> Double {
        let byStart = snap(start)
        let byEnd = snap(start + duration) - duration
        return abs(byStart - start) <= abs(byEnd - start) ? byStart : byEnd
    }
    private func beginDrag() {
        pause()
        store.pushUndo()
    }

    private var timeline: some View {
        GeometryReader { geo in
            let centerX = geo.size.width / 2
            // Many overlay/audio lanes overflow the fixed space
            // between transport and tool row; the rows scroll
            // vertically then (playhead/zoom stay fixed), and
            // stay put when everything already fits.
            let overlayItems = store.project.overlayClips.map {
                    (start: $0.startTime, end: $0.startTime + $0.duration)
                } + store.project.overlays.map {
                    (start: $0.start, end: $0.end)
                }
            let overlayLanes = (timelineLanes(overlayItems).max() ?? 0) + 1
            let extraLanes = store.project.audioClips.isEmpty ? 0
                : (timelineLanes(store.project.audioClips.map {
                    (start: $0.start, end: $0.end)
                }).max() ?? 0) + 1
            let contentHeight = timelineContentHeight(
                overlayLanes: overlayLanes,
                hasMusic: store.project.music != nil,
                hasVoice: store.project.voice != nil,
                extraAudioLanes: extraLanes)
            ZStack(alignment: .topLeading) {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 6) {
                        ruler
                        clipRow
                        overlayRow
                        audioRow
                    }
                    .padding(.leading, centerX)
                    .padding(.trailing, centerX)
                    .padding(.top, 6)
                    .offset(x: -store.playhead * pxPerSecond)
                    .frame(width: geo.size.width,
                           alignment: .topLeading)
                }
                .scrollDisabled(contentHeight <= geo.size.height)
            }
            .overlay(alignment: .top) {
                // Fixed white playhead line in the center.
                Rectangle().fill(Color.white).frame(width: 2)
                    .frame(maxHeight: .infinity)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .topTrailing) {
                HStack(spacing: 6) {
                    zoomButton("minus.magnifyingglass") {
                        pxPerSecond = max(12, pxPerSecond / 1.5)
                    }
                    zoomButton("plus.magnifyingglass") {
                        pxPerSecond = min(240, pxPerSecond * 1.5)
                    }
                }
                .padding(8)
            }
            .contentShape(Rectangle())
            // Simultaneous so vertical lane scrolling still works;
            // 12pt minimum lets item move/trim drags (6-8pt)
            // claim the touch first, and a drag they claimed or
            // a vertical-dominant drag never scrubs.
            .simultaneousGesture(
                DragGesture(minimumDistance: 12)
                    .onChanged { value in
                        // Pinch-zoom runs simultaneously; its drag
                        // translation used to scrub the playhead
                        // while zooming.
                        guard zoomOrigin == nil else { return }
                        if dragOrigin == nil && !timelineDragVertical,
                           abs(value.translation.height)
                               > abs(value.translation.width)
                           || reorderOrigin != nil
                           || moveClipSnapshot != nil
                           || moveOverlaySnapshot != nil
                           || moveAudioSnapshot != nil
                           || trimClipSnapshot != nil
                           || trimOverlaySnapshot != nil
                           || trimAudioSnapshot != nil {
                            timelineDragVertical = true
                        }
                        guard !timelineDragVertical else { return }
                        if dragOrigin == nil {
                            pause()
                            dragOrigin = store.playhead
                            dragStartWidth = Double(value.translation.width)
                        }
                        let delta = -(Double(value.translation.width)
                                      - dragStartWidth) / pxPerSecond
                        seek(snap((dragOrigin ?? store.playhead) + delta))
                    }
                    .onEnded { _ in
                        dragOrigin = nil
                        timelineDragVertical = false
                    }
            )
            .simultaneousGesture(
                MagnificationGesture()
                    .onChanged { value in
                        if zoomOrigin == nil { zoomOrigin = pxPerSecond }
                        pxPerSecond = min(240, max(12,
                            (zoomOrigin ?? pxPerSecond) * Double(value)))
                    }
                    .onEnded { _ in zoomOrigin = nil }
            )
        }
        .frame(maxHeight: .infinity)
        .background(CapTheme.background)
    }
    private func zoomButton(_ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 13, weight: .semibold))
                .frame(width: 30, height: 30)
                .background(Color.white.opacity(0.14))
                .clipShape(Circle()).foregroundColor(.white)
        }
        .accessibilityLabel(icon.hasPrefix("minus")
                            ? "Zoom timeline out" : "Zoom timeline in")
    }

    private var ruler: some View {
        let duration = max(store.project.duration, 10)
        // Tick spacing adapts to zoom so a long project at low zoom
        // does not build thousands of tick views.
        let step = pxPerSecond < 18 ? 10 : pxPerSecond < 36 ? 5
            : pxPerSecond < 90 ? 2 : 1
        let ticks = Array(stride(from: 0, through: Int(duration), by: step))
        return ZStack(alignment: .topLeading) {
            ForEach(ticks, id: \.self) { sec in
                VStack(spacing: 1) {
                    Rectangle().fill(Color.white.opacity(0.35))
                        .frame(width: 1, height: sec % (step * 5) == 0 ? 9 : 5)
                    if sec % (step * 5) == 0 {
                        Text("\(sec)s").font(.system(size: 8))
                            .foregroundColor(CapTheme.textDim)
                    }
                }
                .offset(x: Double(sec) * pxPerSecond)
            }
            ForEach(Array(store.project.beats.enumerated()), id: \.offset) { _, beat in
                Circle().fill(CapTheme.accent).frame(width: 5, height: 5)
                    .offset(x: beat * pxPerSecond - 2, y: 14)
            }
        }
        .frame(width: duration * pxPerSecond, height: 22, alignment: .topLeading)
    }

    /// White trim handle centered on an item edge. Dragging reports
    /// output-seconds delta from drag start.
    private func trimHandle(left: Bool, height: CGFloat,
                            onDrag: @escaping (Double) -> Void,
                            onEnd: @escaping () -> Void) -> some View {
        RoundedRectangle(cornerRadius: 4)
            .fill(Color.white)
            .frame(width: 14, height: height)
            .overlay {
                Image(systemName: left ? "chevron.compact.left"
                                       : "chevron.compact.right")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(.black)
            }
            .contentShape(Rectangle())
            .offset(x: left ? -7 : 7)
            .highPriorityGesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { onDrag(Double($0.translation.width) / pxPerSecond) }
                    .onEnded { _ in onEnd() }
            )
    }

    private var clipRow: some View {
        HStack(spacing: 0) {
            ForEach(Array(store.project.clips.enumerated()), id: \.element.id) { index, clip in
                let selected = store.selectedClipID == clip.id
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(LinearGradient(colors: [CapTheme.clipTrack,
                                                      Color(white: 0.12)],
                                             startPoint: .leading, endPoint: .trailing))
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 3) {
                            Image(systemName: clip.isImage ? "photo" : "film")
                                .font(.system(size: 9))
                            Text(clip.name).font(.system(size: 10, weight: .semibold))
                                .lineLimit(1)
                        }
                        Text(String(format: "%.1fs", clip.duration))
                            .font(.system(size: 9)).opacity(0.85)
                        if clip.speed != 1 || clip.speedCurve != .normal {
                            Text(clip.speedCurve == .normal
                                 ? String(format: "%.1fx", clip.speed)
                                 : clip.speedCurve.rawValue)
                                .font(.system(size: 8, weight: .bold))
                                .padding(.horizontal, 4).padding(.vertical, 1)
                                .background(Color.black.opacity(0.45))
                                .clipShape(Capsule())
                        }
                    }
                    .padding(6)
                    if selected {
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.white, lineWidth: 2.5)
                    }
                }
                // Exact width: a minimum width shifted every later
                // clip off the ruler/playhead for short clips.
                .frame(width: max(2, clip.duration * pxPerSecond), height: 62)
                .clipped()
                .overlay(alignment: .leading) {
                    if selected {
                        trimHandle(left: true, height: 62,
                                   onDrag: { trimMainClip(clip, index: index,
                                                          left: true, delta: $0) },
                                   onEnd: endTrim)
                    }
                }
                .overlay(alignment: .trailing) {
                    if selected {
                        trimHandle(left: false, height: 62,
                                   onDrag: { trimMainClip(clip, index: index,
                                                          left: false, delta: $0) },
                                   onEnd: endTrim)
                    }
                }
                .zIndex(selected ? 2 : 0)
                .onTapGesture {
                    if selected {
                        openTool(.edit)
                    } else {
                        store.selectedClipID = clip.id
                        store.selectedOverlayID = nil
                        selectedAudioVoice = nil; selectedAudioClipID = nil
                        store.status = "Drag to reorder · edges trim · tap again for tools"
                    }
                }
                .highPriorityGesture(
                    DragGesture(minimumDistance: 8)
                        .onChanged { value in
                            if reorderOrigin?.id != clip.id {
                                beginDrag()
                                reorderOrigin = (clip.id,
                                                 store.project.clipStart(index),
                                                 clip.duration)
                            }
                            guard let origin = reorderOrigin else { return }
                            let center = origin.start + origin.duration / 2
                                + Double(value.translation.width) / pxPerSecond
                            var target = 0
                            for (i, other) in store.project.clips.enumerated()
                            where other.id != clip.id {
                                let otherCenter = store.project.clipStart(i)
                                    + other.duration / 2
                                if otherCenter < center { target += 1 }
                            }
                            store.moveClip(id: clip.id, toIndex: target)
                        }
                        .onEnded { _ in reorderOrigin = nil; store.save() },
                    including: selected ? .all : .none)
                // Transition diamond between clips (overlay, no layout
                // width). Hidden while either neighbour is selected:
                // its 26pt button sat over both trim handles at the
                // cut, so internal edges could not be trimmed at all
                // (Edit still offers transitions for the selected clip).
                if index < store.project.clips.count - 1,
                   !selected,
                   store.selectedClipID
                       != store.project.clips[index + 1].id {
                    Button {
                        store.selectedClipID = clip.id
                        store.selectedOverlayID = nil
                        openTool(.edit)
                        store.status = "Pick a transition in Edit"
                    } label: {
                        ZStack {
                            Rectangle().fill(Color.white)
                                .frame(width: 20, height: 20)
                                .rotationEffect(.degrees(45))
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                            Image(systemName: clip.transition == .none
                                  ? "plus" : clip.transition.icon)
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(.black)
                        }
                        .frame(width: 26, height: 62)
                    }
                    .offset(x: -13)
                    .frame(width: 0)
                    .zIndex(3)
                }
            }
            Button {
                pause(); importAsOverlay = false; showPhotoPicker = true
            } label: {
                VStack(spacing: 4) {
                    Image(systemName: "plus").font(.headline)
                    Text("Add").font(.caption2)
                }
                .frame(width: 52, height: 62)
                .background(CapTheme.panelLight)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .foregroundColor(.white)
            }
            .padding(.leading, 6)
        }
    }

    private func trimMainClip(_ clip: Clip, index: Int, left: Bool, delta: Double) {
        if trimClipSnapshot?.id != clip.id {
            beginDrag()
            trimClipSnapshot = clip
        }
        guard let snapshot = trimClipSnapshot else { return }
        var adjusted = delta
        let start = store.project.clipStart(index)
        if left {
            adjusted = snap(start + delta) - start
        } else {
            adjusted = snap(start + snapshot.duration + delta)
                - (start + snapshot.duration)
        }
        var copy = snapshot
        copy.applyTrim(leftEdge: left, outputDelta: adjusted)
        store.replaceClip(copy)
    }
    private func endTrim() {
        trimClipSnapshot = nil
        trimOverlaySnapshot = nil
        trimAudioSnapshot = nil
        store.save()
    }

    private var overlayRow: some View {
        // Overlapping overlays get separate lanes instead of hiding
        // each other in one row.
        let items = store.project.overlayClips.map {
                (start: $0.startTime, end: $0.startTime + $0.duration)
            } + store.project.overlays.map { (start: $0.start, end: $0.end) }
        let lanes = timelineLanes(items)
        let laneCount = max(1, (lanes.max() ?? 0) + 1)
        return ZStack(alignment: .topLeading) {
            ForEach(Array(store.project.overlayClips.enumerated()),
                    id: \.element.id) { i, clip in
                let selected = store.selectedClipID == clip.id
                HStack(spacing: 3) {
                    Image(systemName: "square.stack.3d.up").font(.system(size: 9))
                    Text(clip.name).font(.system(size: 10)).lineLimit(1)
                }
                .padding(.horizontal, 6)
                .frame(width: max(2, clip.duration * pxPerSecond), height: 26,
                       alignment: .leading)
                .background(Color(white: 0.30))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .clipped()
                .overlay {
                    if selected {
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color.white, lineWidth: 2)
                    }
                }
                .overlay(alignment: .leading) {
                    if selected {
                        trimHandle(left: true, height: 26,
                                   onDrag: { trimOverlayClip(clip, left: true, delta: $0) },
                                   onEnd: endTrim)
                    }
                }
                .overlay(alignment: .trailing) {
                    if selected {
                        trimHandle(left: false, height: 26,
                                   onDrag: { trimOverlayClip(clip, left: false, delta: $0) },
                                   onEnd: endTrim)
                    }
                }
                .offset(x: clip.startTime * pxPerSecond,
                        y: CGFloat(lanes[i]) * 28)
                .zIndex(selected ? 2 : 0)
                .onTapGesture {
                    if selected {
                        openTool(.edit)
                    } else {
                        store.selectedClipID = clip.id
                        store.selectedOverlayID = nil
                        selectedAudioVoice = nil; selectedAudioClipID = nil
                        store.status = "Drag to move · edges trim · tap again for tools"
                    }
                }
                .highPriorityGesture(
                    DragGesture(minimumDistance: 6)
                        .onChanged { value in
                            if moveClipSnapshot?.id != clip.id {
                                beginDrag()
                                moveClipSnapshot = clip
                            }
                            guard let snapshot = moveClipSnapshot else { return }
                            var copy = snapshot
                            let raw = snapshot.startTime
                                + Double(value.translation.width) / pxPerSecond
                            copy.startTime = min(
                                max(0, snappedStart(raw, duration: snapshot.duration)),
                                max(0, store.project.duration - 0.1))
                            store.replaceClip(copy)
                        }
                        .onEnded { _ in moveClipSnapshot = nil; store.save() },
                    including: selected ? .all : .none)
            }
            ForEach(Array(store.project.overlays.enumerated()),
                    id: \.element.id) { i, overlay in
                let selected = store.selectedOverlayID == overlay.id
                HStack(spacing: 3) {
                    Image(systemName: overlayTimelineIcon(overlay))
                        .font(.system(size: 9))
                    Text(overlayTimelineLabel(overlay))
                        .font(.system(size: 10)).lineLimit(1)
                }
                .padding(.horizontal, 6)
                .frame(width: max(2, overlay.duration * pxPerSecond), height: 26,
                       alignment: .leading)
                .background(overlay.kind == .caption ? Color(white: 0.45)
                            : Color(white: 0.38))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .clipped()
                .overlay {
                    if selected {
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color.white, lineWidth: 2)
                    }
                }
                .overlay(alignment: .leading) {
                    if selected {
                        trimHandle(left: true, height: 26,
                                   onDrag: { trimOverlay(overlay, left: true, delta: $0) },
                                   onEnd: endTrim)
                    }
                }
                .overlay(alignment: .trailing) {
                    if selected {
                        trimHandle(left: false, height: 26,
                                   onDrag: { trimOverlay(overlay, left: false, delta: $0) },
                                   onEnd: endTrim)
                    }
                }
                .offset(x: overlay.start * pxPerSecond,
                        y: CGFloat(lanes[store.project.overlayClips.count + i]) * 28)
                .zIndex(selected ? 2 : 0)
                .onTapGesture {
                    if selected {
                        openTool(overlayStyleToolName(overlay.kind) == "Stickers"
                                 ? .stickers : .text)
                    } else {
                        store.selectedOverlayID = overlay.id
                        store.selectedClipID = nil
                        selectedAudioVoice = nil; selectedAudioClipID = nil
                        store.status = "Drag to move · edges trim · tap again for tools"
                    }
                }
                .highPriorityGesture(
                    DragGesture(minimumDistance: 6)
                        .onChanged { value in
                            if moveOverlaySnapshot?.id != overlay.id {
                                beginDrag()
                                moveOverlaySnapshot = overlay
                            }
                            guard let snapshot = moveOverlaySnapshot else { return }
                            var copy = snapshot
                            let raw = snapshot.start
                                + Double(value.translation.width) / pxPerSecond
                            copy.start = min(
                                max(0, snappedStart(raw, duration: snapshot.duration)),
                                max(0, store.project.duration - snapshot.duration))
                            store.replaceOverlay(copy)
                        }
                        .onEnded { _ in moveOverlaySnapshot = nil; store.save() },
                    including: selected ? .all : .none)
            }
        }
        .frame(width: max(10, store.project.duration * pxPerSecond),
               height: CGFloat(laneCount) * 28,
               alignment: .topLeading)
    }

    private func trimOverlayClip(_ clip: Clip, left: Bool, delta: Double) {
        if trimClipSnapshot?.id != clip.id {
            beginDrag()
            trimClipSnapshot = clip
        }
        guard let snapshot = trimClipSnapshot else { return }
        var adjusted = delta
        if left {
            adjusted = max(snap(snapshot.startTime + delta) - snapshot.startTime,
                           -snapshot.startTime)
        } else {
            let end = snapshot.startTime + snapshot.duration
            adjusted = snap(end + delta) - end
        }
        var copy = snapshot
        copy.applyTrim(leftEdge: left, outputDelta: adjusted)
        if left {
            // Right edge stays put while the left edge moves.
            copy.startTime = max(0, snapshot.startTime
                                 + (snapshot.duration - copy.duration))
        }
        store.replaceClip(copy)
    }
    private func trimOverlay(_ overlay: Overlay, left: Bool, delta: Double) {
        if trimOverlaySnapshot?.id != overlay.id {
            beginDrag()
            trimOverlaySnapshot = overlay
        }
        guard let snapshot = trimOverlaySnapshot else { return }
        var copy = snapshot
        if left {
            let newStart = min(
                max(0, snap(snapshot.start + delta)),
                snapshot.end - 0.2)
            copy.start = newStart
            copy.duration = snapshot.end - newStart
        } else {
            let newEnd = min(
                max(snapshot.start + 0.2, snap(snapshot.end + delta)),
                max(snapshot.start + 0.2, store.project.duration))
            copy.duration = newEnd - snapshot.start
        }
        store.replaceOverlay(copy)
    }

    private var audioRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let music = store.project.music {
                audioBar(track: music,
                         selected: selectedAudioVoice == false,
                         icon: "music.note",
                         color: Color(red: 0, green: 0.42, blue: 0.45),
                         onSelect: {
                             selectedAudioVoice = false
                             selectedAudioClipID = nil
                         },
                         onReplace: { store.replaceAudio(voice: false, $0) })
            }
            if let voice = store.project.voice {
                audioBar(track: voice,
                         selected: selectedAudioVoice == true,
                         icon: "mic.fill",
                         color: Color(white: 0.40),
                         onSelect: {
                             selectedAudioVoice = true
                             selectedAudioClipID = nil
                         },
                         onReplace: { store.replaceAudio(voice: true, $0) })
            }
            if !store.project.audioClips.isEmpty {
                // Stacked extra audio in greedy lanes so overlapping
                // SFX/takes never hide each other.
                let clips = store.project.audioClips
                let lanes = timelineLanes(
                    clips.map { (start: $0.start, end: $0.end) })
                ZStack(alignment: .topLeading) {
                    ForEach(Array(clips.enumerated()), id: \.element.id) {
                        index, clip in
                        audioBar(track: clip,
                                 selected: selectedAudioClipID == clip.id,
                                 icon: "waveform",
                                 color: Color(white: 0.42),
                                 onSelect: {
                                     selectedAudioClipID = clip.id
                                     selectedAudioVoice = nil
                                 },
                                 onReplace: { store.replaceAudioClip($0) })
                            .offset(y: Double(lanes[index]) * 30)
                    }
                }
                .frame(height: Double((lanes.max() ?? 0) + 1) * 30,
                       alignment: .topLeading)
            }
            if store.project.music == nil && store.project.voice == nil
                && store.project.audioClips.isEmpty {
                Button { openTool(.audio) } label: {
                    Label("Add audio", systemImage: "music.note")
                        .font(.caption)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(CapTheme.panelLight)
                        .clipShape(Capsule()).foregroundColor(.white)
                }
            }
        }
    }
    private func audioBar(track: AudioTrack, selected: Bool,
                          icon: String, color: Color,
                          onSelect: @escaping () -> Void,
                          onReplace: @escaping (AudioTrack) -> Void)
        -> some View {
        // Exact audible length: the bar used to span the whole project
        // regardless of the track's real duration/trim.
        let audible = min(track.duration,
                          max(0, store.project.duration - track.start))
        return HStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 10))
            Text(track.name).font(.system(size: 10)).lineLimit(1)
            // Waveform-ish bars.
            HStack(spacing: 1.5) {
                ForEach(0..<24, id: \.self) { i in
                    Rectangle().fill(Color.white.opacity(0.75))
                        .frame(width: 2, height: CGFloat(4 + (i * 7) % 12))
                }
            }
        }
        .padding(.horizontal, 8)
        .frame(width: max(2, audible * pxPerSecond), height: 26,
               alignment: .leading)
        .background(color)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .clipped()
        .overlay {
            if selected {
                RoundedRectangle(cornerRadius: 6)
                    .stroke(Color.white, lineWidth: 2)
            }
        }
        .overlay(alignment: .leading) {
            if selected {
                trimHandle(left: true, height: 26,
                           onDrag: { trimAudio(track, left: true, delta: $0, onReplace: onReplace) },
                           onEnd: endTrim)
            }
        }
        .overlay(alignment: .trailing) {
            if selected {
                trimHandle(left: false, height: 26,
                           onDrag: { trimAudio(track, left: false, delta: $0, onReplace: onReplace) },
                           onEnd: endTrim)
            }
        }
        .offset(x: track.start * pxPerSecond)
        .zIndex(selected ? 2 : 0)
        .onTapGesture {
            if selected {
                openTool(.audio)
            } else {
                onSelect()
                store.selectedClipID = nil
                store.selectedOverlayID = nil
                store.status = "Drag to move · edges trim · tap again for tools"
            }
        }
        .highPriorityGesture(
            DragGesture(minimumDistance: 6)
                .onChanged { value in
                    if moveAudioSnapshot == nil {
                        beginDrag()
                        moveAudioSnapshot = track
                    }
                    guard let snapshot = moveAudioSnapshot else { return }
                    var copy = snapshot
                    let raw = snapshot.start
                        + Double(value.translation.width) / pxPerSecond
                    copy.start = min(
                        max(0, snappedStart(raw, duration: snapshot.duration)),
                        max(0, store.project.duration - 0.1))
                    onReplace(copy)
                }
                .onEnded { _ in moveAudioSnapshot = nil; store.save() },
            including: selected ? .all : .none)
    }
    private func trimAudio(_ track: AudioTrack, left: Bool,
                           delta: Double,
                           onReplace: (AudioTrack) -> Void) {
        if trimAudioSnapshot == nil {
            beginDrag()
            trimAudioSnapshot = track
        }
        guard let snapshot = trimAudioSnapshot else { return }
        var copy = snapshot
        let speed = max(0.1, snapshot.speed)
        if left {
            let targetStart = max(0, snap(snapshot.start + delta))
            let wantedTrim = snapshot.trimStart
                + (targetStart - snapshot.start) * speed
            copy.trimStart = min(
                max(0, wantedTrim),
                (snapshot.trimEnd ?? snapshot.sourceDuration) - 0.2)
            copy.start = snapshot.start
                + (copy.trimStart - snapshot.trimStart) / speed
        } else {
            let targetEnd = snap(snapshot.end + delta)
            let wantedEnd = (snapshot.trimEnd ?? snapshot.sourceDuration)
                + (targetEnd - snapshot.end) * speed
            copy.trimEnd = max(min(snapshot.sourceDuration, wantedEnd),
                               snapshot.trimStart + 0.2)
        }
        onReplace(copy)
    }

    /// Open a tool sheet, pausing first where a moving playhead
    /// breaks the tool (see capToolPausesPlayback: Edit/Stickers
    /// transform sliders trailed keyframes, Speed changed the
    /// timeline under the audio player, Captions added at a
    /// wandering playhead — those used to keep playing). Every
    /// route into a tool goes through here; timeline tap-again
    /// and the transition diamond used to set activeTool directly
    /// and skip the pause. The sheet is modal, so the transport
    /// cannot pause playback once it is up.
    private func openTool(_ tool: CapTool) {
        if capToolPausesPlayback(tool.rawValue) { pause() }
        activeTool = tool
    }

    // MARK: Bottom tool row
    private var toolRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                ForEach(CapTool.allCases) { tool in
                    Button { openTool(tool) } label: {
                        VStack(spacing: 5) {
                            Image(systemName: tool.icon).font(.system(size: 21))
                            Text(tool.rawValue).font(.caption2)
                        }
                        .frame(width: 58).padding(.vertical, 10)
                        .foregroundColor(.white)
                    }
                    .accessibilityLabel(tool.rawValue)
                }
            }
            .padding(.horizontal, 8)
        }
        .background(Color.black)
        .overlay(alignment: .top) {
            Rectangle().fill(Color.white.opacity(0.10)).frame(height: 1)
        }
    }

    // MARK: Playback / preview rendering
    @State private var renderInFlight = false
    @State private var renderPending = false
    private func renderPreview() {
        // Coalesce: scrubbing/trimming fires this per drag frame and
        // the renderer serializes on a lock, so queueing every frame
        // built a backlog of stale previews that lagged the finger.
        // Render one, then render only the latest state once more.
        if renderInFlight {
            renderPending = true
            return
        }
        renderInFlight = true
        renderGeneration += 1
        let generation = renderGeneration
        let project = store.project
        let t = store.playhead
        Task.detached(priority: .userInitiated) {
            let image = CapRenderer.shared.frame(
                project: project, at: t, scale: 0.35) { name in
                    FileManager.default.urls(for: .documentDirectory,
                                             in: .userDomainMask)[0]
                        .appendingPathComponent("media").appendingPathComponent(name)
                }
            await MainActor.run {
                if generation == renderGeneration { previewImage = image }
                renderInFlight = false
                if renderPending {
                    renderPending = false
                    renderPreview()
                }
            }
        }
    }
    private func togglePlay() {
        if isPlaying { pause() } else { play() }
    }
    private func play() {
        guard store.project.duration > 0 else { return }
        if store.playhead >= store.project.duration - 0.05 { store.playhead = 0 }
        isPlaying = true
        // Playback category: default soloAmbient respects the silent
        // switch, and a leftover playAndRecord routes to earpiece.
        try? AVAudioSession.sharedInstance().setCategory(.playback,
                                                         options: .mixWithOthers)
        try? AVAudioSession.sharedInstance().setActive(true)
        // Audio preview from the shared audio composition.
        let built = CapExporter.audioBuild(project: store.project) {
            store.mediaURL($0)
        }
        let item = AVPlayerItem(asset: built.composition)
        item.audioMix = CapExporter.audioMix(
            tracks: built.composition.tracks(withMediaType: .audio),
            segments: built.segments)
        let player = AVPlayer(playerItem: item)
        audioPlayer = player
        playGeneration += 1
        let generation = playGeneration
        player.seek(
            to: CMTime(seconds: store.playhead, preferredTimescale: 600),
            toleranceBefore: .zero, toleranceAfter: .zero) { _ in
            Task { @MainActor in
                guard generation == playGeneration, isPlaying else { return }
                player.play()
                startPlayTimer()
            }
        }
    }
    @State private var playGeneration = 0
    private func startPlayTimer() {
        playTimer?.invalidate()
        // Advance by wall-clock delta: a fixed 1/30 per tick played
        // in slow motion whenever rendering a frame took longer,
        // drifting effect phase from audio/export timing.
        var lastTick = Date()
        playTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { _ in
            let now = Date()
            let delta = now.timeIntervalSince(lastTick)
            lastTick = now
            Task { @MainActor in
                store.playhead += min(delta, 0.25)
                if store.playhead >= store.project.duration {
                    pause(); store.playhead = store.project.duration
                }
                renderPreview()
            }
        }
    }
    private func pause() {
        isPlaying = false
        playGeneration += 1
        playTimer?.invalidate(); playTimer = nil
        audioPlayer?.pause(); audioPlayer = nil
        }

    // MARK: Import
    /// Batches run one at a time: starting a second picker batch
    /// while the first was still loading interleaved the clips
    /// and pushed undo snapshots mid-batch.
    private func enqueueImport(_ work: @escaping () async -> Void) {
        let previous = importTask
        importTask = Task {
            await previous?.value
            await work()
        }
    }
    private func importPhotos(_ items: [PhotosPickerItem],
                              asOverlay: Bool) async {
        var added = 0, failed = 0
        for item in items {
            let isImage = item.supportedContentTypes.contains { $0.conforms(to: .image) }
            var ok = false
            if !isImage, let movie = try? await item.loadTransferable(type: MovieFile.self),
               let stored = try? store.copyIntoMedia(movie.url) {
                // One undo snapshot for the whole batch (first
                // success only): 20 picks used to need 20 undos
                // and flooded the 60-entry undo stack.
                ok = asOverlay
                    ? await store.addOverlayClip(fileName: stored, name: "Overlay",
                                                 isImage: false,
                                                 pushUndoSnapshot: added == 0)
                    : await store.addClip(fileName: stored,
                                          name: "Clip \(store.project.clips.count + 1)",
                                          isImage: false,
                                          pushUndoSnapshot: added == 0)
                try? FileManager.default.removeItem(at: movie.url)
            } else if isImage, let data = try? await item.loadTransferable(type: Data.self) {
                let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
                let tmp = FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString + "." + ext)
                if (try? data.write(to: tmp)) != nil,
                   let stored = try? store.copyIntoMedia(tmp) {
                    ok = asOverlay
                        ? await store.addOverlayClip(fileName: stored, name: "Overlay photo",
                                                     isImage: true,
                                                     pushUndoSnapshot: added == 0)
                        : await store.addClip(fileName: stored,
                                              name: "Photo \(store.project.clips.count + 1)",
                                              isImage: true,
                                              pushUndoSnapshot: added == 0)
                }
                try? FileManager.default.removeItem(at: tmp)
            }
            if ok { added += 1 } else { failed += 1 }
        }
        if failed > 0 {
            store.status = added > 0
                ? "Added \(added), \(failed) could not be imported"
                : "Import failed — could not read that media"
        } else if added > 1 {
            store.status = "Added \(added) items — one undo removes the batch"
        }
        renderPreview()
    }
    private func importFiles(_ urls: [URL], asOverlay: Bool) async {
        var added = 0, failed = 0
        for url in urls {
            let ext = url.pathExtension.lowercased()
            let isAudio = ["mp3", "m4a", "wav", "aac", "aiff", "aif",
                           "flac", "caf", "m4b", "opus"].contains(ext)
            let isImage = ["png", "jpg", "jpeg", "heic", "heif", "gif",
                           "webp", "tiff", "tif", "bmp"].contains(ext)
            guard let stored = try? store.copyIntoMedia(url) else {
                failed += 1; continue
            }
            let name = url.deletingPathExtension().lastPathComponent
            let ok: Bool
            if isAudio {
                // Audio cannot be a PiP overlay; it goes to music.
                ok = await store.setMusic(fileName: stored, name: name,
                                          stackIfOccupied: true,
                                          pushUndoSnapshot: added == 0)
            } else if asOverlay {
                ok = await store.addOverlayClip(fileName: stored, name: name,
                                                isImage: isImage,
                                                pushUndoSnapshot: added == 0)
            } else {
                ok = await store.addClip(fileName: stored, name: name,
                                         isImage: isImage,
                                         pushUndoSnapshot: added == 0)
            }
            if ok { added += 1 } else { failed += 1 }
        }
        if failed > 0 {
            store.status = added > 0
                ? "Added \(added), \(failed) could not be imported"
                : "Import failed — could not read that media"
        } else if added > 1 {
            store.status = "Added \(added) items — one undo removes the batch"
        }
        renderPreview()
    }
}

// MARK: - Export sheet
struct ExportSheet: View {
    @EnvironmentObject var store: CapStore
    @ObservedObject var exporter: CapExporter
    @AppStorage("capExportResolution") private var resolution = 1080
    @AppStorage("capExportFPS") private var storedFPS = 0  // 0 = project fps
    private var fps: Int { storedFPS > 0 ? storedFPS : store.project.fps }
    /// The finished file no longer matches what is on screen
    /// (edited / switched project / changed settings since).
    private var exportIsStale: Bool {
        guard exporter.exportedURL != nil else { return false }
        return exporter.exportedProject != store.project
            || exporter.exportedResolution != resolution
            || exporter.exportedFPS != fps
    }
    var body: some View {
        ScrollView {
        VStack(alignment: .leading, spacing: 16) {
            Text("Export").font(.title3.bold())
            Text("No watermark · everything free")
                .font(.caption).foregroundColor(CapTheme.accent)
            HStack(spacing: 10) {
                ForEach([720, 1080, 2160], id: \.self) { res in
                    Button {
                        resolution = res
                    } label: {
                        Text(res == 2160 ? "4K" : "\(res)p")
                            .font(.subheadline.bold())
                            .padding(.horizontal, 16).padding(.vertical, 9)
                            .background(resolution == res ? CapTheme.accent : CapTheme.panelLight)
                            .foregroundColor(resolution == res ? .black : .white)
                            .clipShape(Capsule())
                    }
                }
            }
            .disabled(exporter.isExporting)
            HStack(spacing: 10) {
                ForEach([24, 30, 60], id: \.self) { rate in
                    Button("\(rate)fps") { storedFPS = rate }
                        .font(.subheadline.bold())
                        .padding(.horizontal, 16).padding(.vertical, 9)
                        .background(fps == rate ? CapTheme.accent : CapTheme.panelLight)
                        .foregroundColor(fps == rate ? .black : .white)
                        .clipShape(Capsule())
                }
            }
            .disabled(exporter.isExporting)
            // What will actually be written: dimensions follow the
            // ratio (resolution is the short side, so "1080p"
            // portrait is 1080x1920), size from the same bit rate
            // the exporter uses, plus ~192kbps audio.
            let dims = exportDimensions(ratio: store.project.ratio,
                                        resolution: resolution)
            let estMB = store.project.duration
                * Double(exportBitRate(width: dims.w, height: dims.h,
                                       fps: fps) + 192_000) / 8 / 1_000_000
            Text("\(dims.w) x \(dims.h) · \(fps)fps · "
                 + String(format: "%.1fs", store.project.duration)
                 + " · roughly " + String(format: "%.1f MB", estMB))
                .font(.caption).foregroundColor(CapTheme.textDim)
            if store.project.clips.isEmpty {
                Text("Add a clip first")
                    .font(.caption).foregroundColor(CapTheme.textDim)
            }
            if exporter.isExporting {
                ProgressView(value: exporter.progress)
                    .tint(CapTheme.accent)
                Text("\(Int(exporter.progress * 100))%")
                    .font(.caption.monospacedDigit())
            }
            if !exporter.status.isEmpty {
                Text(exporter.status).font(.caption).foregroundColor(CapTheme.textDim)
            }
            Button {
                Task {
                    await exporter.export(project: store.project,
                                          resolution: resolution, fps: fps) {
                        store.mediaURL($0)
                    }
                }
            } label: {
                Text(exporter.isExporting ? "Rendering…" : "Export video")
                    .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 14)
                    .background(CapTheme.accent).foregroundColor(.black)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
            }
            .disabled(exporter.isExporting || store.project.clips.isEmpty)
            if exporter.isExporting {
                Button("Cancel export") { exporter.cancelExport() }
                    .foregroundColor(.red)
            }
            if let url = exporter.exportedURL {
                if exportIsStale {
                    Text("Previous export — project or settings changed since. Export again for the current edit.")
                        .font(.caption).foregroundColor(.orange)
                }
                HStack(spacing: 10) {
                    Button { exporter.saveToPhotos() } label: {
                        Label(exporter.savedToPhotos ? "Saved to Photos"
                                : exporter.savingToPhotos ? "Saving…"
                                : "Save to Photos",
                              systemImage: "photo.badge.plus")
                            .frame(maxWidth: .infinity).padding(.vertical, 12)
                            .background(CapTheme.panelLight)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    .disabled(exporter.savingToPhotos || exporter.savedToPhotos)
                    ShareLink(item: url) {
                        Label("Share", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity).padding(.vertical, 12)
                            .background(CapTheme.panelLight)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                }
                .foregroundColor(.white)
            }
            Spacer()
        }
        .padding(20)
        }
        .background(CapTheme.sheet.ignoresSafeArea())
        .foregroundColor(.white)
    }
}

import SwiftUI
import Foundation

/// Timeline: ruler with beat markers, layer rows, drag to move,
/// edge handles to trim, playhead scrubbing.
struct TimelinePanel: View {
    @EnvironmentObject var store: ProjectStore
    @Binding var pxPerSecond: Double
    var onImportVideo: () -> Void
    var onImportFile: () -> Void
    var seek: (Double) -> Void
    var pause: () -> Void = {}
    var onOpenEffects: () -> Void = {}

    @State private var pinchBase: Double? = nil
    @State private var waveformPeaks: [Float] = []
    @State private var waveformFailedStamp: String? = nil
    @State private var dragKeyframeOrigins: [UUID: [String: [JEKeyframe]]] = [:]
    @State private var dragRemapOrigins: [UUID: [JEKeyframe]] = [:]
    @State private var dragOrigins: [UUID: (start: Double, duration: Double, trim: Double)] = [:]
    @State private var audioSelected = false
    @AppStorage("hideShy") private var hideShy = false

    /// Zoom capped so long comps can't create million-point canvases
    /// (jetsam/blank-render risk): content stays under ~30k pt wide.
    private var effPx: Double {
        min(pxPerSecond, max(2, 30000 / max(store.project.duration, 1)))
    }
    /// One zoom range for slider/buttons/pinch/clamps: the clamps
    /// used max(13, ...) while the slider capped lower on long
    /// comps, leaving pxPerSecond above the slider's bound.
    private var zoomFloor: Double {
        min(12, 30000 / max(store.project.duration, 1))
    }
    private var zoomCap: Double {
        max(zoomFloor + 0.01, min(180, 30000 / max(store.project.duration, 1)))
    }
    private var contentWidth: CGFloat {
        // Layer/audio material past a fixed comp duration must stay
        // scrollable-to (trim handles), even though preview/export
        // cut at duration.
        let layerEnd = store.project.layers.map { $0.end }.max() ?? 0
        let audioEnd = store.project.audio.map {
            $0.start + max(0, $0.sourceDuration - $0.trimStart - $0.trimEnd)
        } ?? 0
        let extent = max(store.project.duration, layerEnd, audioEnd, 5)
        return CGFloat(min(extent, 3600) * effPx) + 160
    }

    var body: some View {
        // Matte sources once per pass (was O(n^2) firstIndex per row).
        let matteSourceIDs = Set(zip(store.project.layers,
                                     store.project.layers.dropFirst())
            .filter { $0.1.matteMode != "none" }.map { $0.0.id })
        return VStack(spacing: 0) {
            PanelHeader(title: "Timeline", subtitle: store.project.name)
            toolbar
            ScrollViewReader { proxy in
            ScrollView([.horizontal, .vertical], showsIndicators: true) {
                ZStack(alignment: .topLeading) {
                    VStack(alignment: .leading, spacing: 4) {
                        ruler
                        if store.project.layers.count > 1 {
                            Text("Top row = front (overlays rows below) · clips play left to right")
                                .font(.caption2).foregroundColor(JETheme.textDim)
                        }
                        if store.project.layers.isEmpty {
                            Text(store.project.audio == nil
                                 ? "Tap Add to import a clip or create a layer"
                                 : "Song added — tap Add to import clips over it")
                                .font(.caption).foregroundColor(JETheme.textDim)
                                .padding(.vertical, 8)
                        }
                        ForEach(store.project.layers.filter {
                            !hideShy || !$0.shy || $0.id == store.selectedLayerID
                        }) { layer in
                            layerRow(layer, matteSourceIDs: matteSourceIDs)
                        }
                        if hideShy, store.project.layers.contains(where: {
                            $0.shy && $0.id != store.selectedLayerID
                        }) {
                            Text("Shy layers hidden — tap Shy Hidden to show them")
                                .font(.caption2).foregroundColor(JETheme.textDim)
                        }
                        if let audio = store.project.audio {
                            audioRow(audio)
                        }
                        Color.clear.frame(height: 18)
                    }
                    .frame(width: contentWidth, alignment: .leading)
                    playheadLine
                    // Layout-positioned anchor (offset views don't
                    // count for scrollTo) so import/selection can
                    // scroll the playhead into view.
                    Color.clear.frame(width: 1, height: 1)
                        .padding(.leading, CGFloat(store.playhead * effPx))
                        .id("playheadAnchor")
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 8)
                .padding(.top, 6)
            }
            .onChange(of: store.selectedLayerID) { _ in
                // Follow import landings (playhead jumps to the new
                // clip start); plain taps must not yank the view.
                guard let sel = store.selectedLayer,
                      abs(store.playhead - sel.start) < 0.05 else { return }
                DispatchQueue.main.async {
                    withAnimation { proxy.scrollTo("playheadAnchor", anchor: .center) }
                }
            }
            }
            .simultaneousGesture(
                MagnificationGesture()
                    .onChanged { value in
                        if pinchBase == nil { pinchBase = pxPerSecond }
                        pxPerSecond = min(zoomCap, max(zoomFloor, (pinchBase ?? 42) * Double(value)))
                    }
                    .onEnded { _ in pinchBase = nil }
            )
            HStack {
                Button {
                    let floor = zoomFloor
                    if pxPerSecond <= floor + 0.01 {
                        store.statusMessage = "Timeline zoom minimum"
                    }
                    pxPerSecond = max(floor, pxPerSecond * 0.8)
                } label: {
                    Image(systemName: "minus.magnifyingglass")
                        .frame(minWidth: 38, minHeight: 38)
                        .contentShape(Rectangle())
                }
                .foregroundColor(JETheme.textDim)
                .accessibilityLabel("Zoom timeline out")
                Slider(value: $pxPerSecond,
                       in: zoomFloor...zoomCap)
                    .tint(JETheme.accent)
                    .accessibilityLabel("Timeline zoom")
                    .accessibilityValue("\(Int((effPx / 42 * 100).rounded())) percent")
                Button {
                    let cap = zoomCap
                    if pxPerSecond >= cap - 0.01 {
                        store.statusMessage = "Timeline zoom maximum"
                    }
                    pxPerSecond = min(cap, pxPerSecond * 1.25)
                } label: {
                    Image(systemName: "plus.magnifyingglass")
                        .frame(minWidth: 38, minHeight: 38)
                        .contentShape(Rectangle())
                }
                .foregroundColor(JETheme.textDim)
                .accessibilityLabel("Zoom timeline in")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 4)
        }
        .background(JETheme.background)
        .onAppear {
            // Loaded long project: zoom may start above the slider cap.
pxPerSecond = min(max(pxPerSecond, zoomFloor), zoomCap)
        }
        .onChange(of: store.selectedLayerID) { _ in audioSelected = false }
        .onChange(of: store.project.duration) { _ in
            // Keep zoom inside its effective cap when the comp grows.
pxPerSecond = min(max(pxPerSecond, zoomFloor), zoomCap)
        }
        .onChange(of: store.project.audio?.fileName) { _ in
            audioSelected = false
        }
    }

    // MARK: Toolbar
    private var toolbar: some View {
        ScrollView(.horizontal, showsIndicators: true) {
            HStack(spacing: 10) {
                Menu {
                    Button { onImportVideo() } label: {
                        Label("Video / Image from Photos", systemImage: "photo.on.rectangle")
                    }
                    Button { onImportFile() } label: {
                        Label("Video / Song / Image from Files", systemImage: "folder")
                    }
                    Divider()
                    Button { store.addTextLayer() } label: {
                        Label("Text Layer", systemImage: "textformat")
                    }
                    Button { store.addAdjustmentLayer() } label: {
                        Label("Adjustment Layer", systemImage: "circle.lefthalf.filled")
                    }
                    Button { store.addSolidLayer() } label: {
                        Label("Solid Layer", systemImage: "square.fill")
                    }
                    Button { store.addNullLayer() } label: {
                        Label("Null Object", systemImage: "square.dashed")
                    }
                    Button { store.addShapeLayer() } label: {
                        Label("Shape Layer", systemImage: "star")
                    }
                } label: {
                    Label("Add", systemImage: "plus.circle.fill")
                        .font(.subheadline.bold())
                        .frame(minHeight: 38).contentShape(Rectangle())
                }
                toolButton("Split", "scissors", vo: "Split \(store.selectedLayer?.name ?? "layer") at playhead") { store.splitSelectedAtPlayhead() }
                toolButton("Split at Beats", "music.note.list", vo: "Split \(store.selectedLayer?.name ?? "layer") at every beat marker inside it") { store.splitSelectedAtBeats() }
                Menu {
                    Button { store.rippleDeleteSelected() } label: {
                        Label("Ripple Delete Selected", systemImage: "trash")
                    }
                    .disabled(store.selectedLayerID == nil || audioSelected)
                    Divider()
                    Button { store.trimSelectedHeadToPlayhead() } label: {
                        Label("Trim Head to Playhead", systemImage: "arrow.left.to.line")
                    }
                    .disabled(store.selectedLayerID == nil || audioSelected)
                    Button { store.trimSelectedTailToPlayhead() } label: {
                        Label("Trim Tail to Playhead", systemImage: "arrow.right.to.line")
                    }
                    .disabled(store.selectedLayerID == nil || audioSelected)
                    Divider()
                    Button { store.sequenceLayers() } label: {
                        Label("Sequence Layers (End to End)", systemImage: "arrow.right.circle")
                    }
                    Button { store.sequenceLayers(overlap: 0.25) } label: {
                        Label("Sequence Layers (0.25s Overlap)", systemImage: "arrow.right.circle.fill")
                    }
                } label: {
                    Label("Ripple / Trim / Sequence", systemImage: "wand.and.stars")
                        .font(.subheadline)
                        .frame(minHeight: 38).contentShape(Rectangle())
                }
                .foregroundColor(JETheme.textDim)
                .accessibilityLabel("Ripple delete, trim to playhead, sequence layers")
                toolButton("Delete", "trash", allowAudio: true, vo: audioSelected ? "Delete song \(store.project.audio?.name ?? "")" : "Delete layer \(store.selectedLayer?.name ?? "")") {
                    if audioSelected {
                        store.deleteAudio()
                        audioSelected = false
                    } else {
                        store.deleteSelected()
                    }
                }
                    .foregroundColor(Color(red: 1, green: 0.45, blue: 0.4))
                // AE tutorials put Mode/Matte in Timeline switches;
                // here they live in Effect Controls — signpost it.
                Button {
                    hideShy.toggle()
                    store.statusMessage = hideShy
                        ? (store.project.layers.contains {
                               $0.shy && $0.id != store.selectedLayerID }
                           ? "Hide Shy on — shy layers tucked away"
                           : "Hide Shy on — no shy layers yet (long-press a clip)")
                        : "Shy layers shown"
                } label: {
                    Label(hideShy ? "Shy Hidden" : "Hide Shy", systemImage: hideShy ? "eye.slash.fill" : "eye.slash")
                        .font(.subheadline)
                        .frame(minHeight: 38).contentShape(Rectangle())
                }
                .foregroundColor(hideShy ? JETheme.accent : JETheme.textDim)
                .accessibilityLabel(hideShy ? "Shy Hidden — show shy layers" : "Hide Shy — hide shy layers")
                .accessibilityValue(hideShy ? "On" : "Off")
                Menu {
                    Section("At the playhead — park it on the cut first") {
                    ForEach(["Whip Blur", "Distort", "Zoom", "Spin", "Flash", "Flicker"],
                            id: \.self) { kind in
                        Button(kind) { store.addTransitionPreset(kind) }
                    }
                    }
                } label: {
                    Label("Transition FX", systemImage: "arrow.left.arrow.right")
                        .font(.subheadline)
                        .frame(minHeight: 38).contentShape(Rectangle())
                }
                toolButton("Duplicate", "plus.square.on.square", vo: "Duplicate \(store.selectedLayer?.name ?? "layer")") { store.duplicateSelected() }
                toolButton("Bring Forward", "arrow.up", vo: "Bring \(store.selectedLayer?.name ?? "layer") forward") { store.moveSelected(front: true) }
                toolButton("Send Backward", "arrow.down", vo: "Send \(store.selectedLayer?.name ?? "layer") backward") { store.moveSelected(front: false) }
                Button { onOpenEffects() } label: {
                    Text("Blend Mode · Track Matte · Mask → Effects")
                        .font(.caption2).foregroundColor(JETheme.accent)
                        .fixedSize()
                        .frame(minHeight: 38).contentShape(Rectangle())
                }
                .disabled(store.selectedLayerID == nil || audioSelected)
                .opacity(store.selectedLayerID == nil || audioSelected ? 0.4 : 1)
                .accessibilityLabel("Blend Mode, Track Matte, Mask — open Effect Controls")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
        .background(JETheme.panel)
        // Overflow affordance: the scroll indicator only shows
        // mid-scroll, so fade + chevron hint there are more tools.
        .overlay(alignment: .trailing) {
            HStack(spacing: 0) {
                LinearGradient(
                    colors: [JETheme.panel.opacity(0), JETheme.panel],
                    startPoint: .leading, endPoint: .trailing)
                    .frame(width: 24)
                Image(systemName: "chevron.compact.right")
                    .font(.caption.bold())
                    .foregroundColor(JETheme.textDim)
                    .frame(width: 16)
                    .background(JETheme.panel)
            }
            .frame(maxHeight: .infinity)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func toolButton(_ title: String, _ icon: String,
                            allowAudio: Bool = false, vo: String? = nil,
                            action: @escaping () -> Void) -> some View {
        let audioBlocks = audioSelected && !allowAudio
        return Button(action: action) {
            Label(title, systemImage: icon)
                .font(.subheadline)
                .padding(.vertical, 6)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .disabled(audioBlocks
                  || (store.selectedLayerID == nil && !audioSelected)
                  || (store.selectedLayer?.locked == true && !audioSelected))
        .opacity(audioBlocks
                 || (store.selectedLayerID == nil && !audioSelected)
                 || (store.selectedLayer?.locked == true && !audioSelected) ? 0.4 : 1)
        .accessibilityLabel(vo ?? title)
        .accessibilityHint(audioBlocks
            ? "Song selected — only Delete applies to the song"
            : store.selectedLayerID == nil && !audioSelected
            ? "Select a layer first"
            : store.selectedLayer?.locked == true && !audioSelected
            ? "Layer is locked — unlock it first" : "")
    }

    // MARK: Ruler
    private var ruler: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)),
                         with: .color(JETheme.panelLight))
            let fps = Double(max(1, store.project.fps))
            let frameStep = effPx / fps
            let totalSeconds = max(store.project.duration, 5) + 1
            // Frame ticks (only when they are far enough apart to read)
            if frameStep >= 3 && totalSeconds * fps <= 6000 {
                var f = 0
                while Double(f) / fps <= totalSeconds {
                    let x = Double(f) / fps * effPx
                    let isSecond = f % Int(fps) == 0
                    var tick = Path()
                    tick.move(to: CGPoint(x: x, y: size.height))
                    tick.addLine(to: CGPoint(x: x, y: size.height - (isSecond ? 10 : 5)))
                    context.stroke(tick, with: .color(.white.opacity(isSecond ? 0.55 : 0.25)),
                                   lineWidth: 1)
                    f += 1
                }
            }
            // Second labels + major ticks
            let labelStride = RulerLogic.labelStride(pxPerSecond: effPx,
                                                     totalSeconds: totalSeconds)
            for sec in stride(from: 0, through: Int(totalSeconds), by: labelStride) {
                let x = CGFloat(Double(sec) * effPx)
                var tick = Path()
                tick.move(to: CGPoint(x: x, y: size.height))
                tick.addLine(to: CGPoint(x: x, y: size.height - 10))
                context.stroke(tick, with: .color(.white.opacity(0.55)), lineWidth: 1)
                context.draw(Text("\(sec)s").font(.system(size: 9))
                                .foregroundColor(JETheme.textDim),
                             at: CGPoint(x: x + 3, y: 7), anchor: .leading)
            }
            // Work area bar (export range)
            if let ws = store.project.workStart, let we = store.project.workEnd {
                let x0 = CGFloat(ws * effPx)
                let x1 = CGFloat(we * effPx)
                context.fill(Path(CGRect(x: x0, y: 0, width: max(2, x1 - x0),
                                         height: 4)),
                             with: .color(.yellow.opacity(0.85)))
            }
            // Composition markers (cyan diamonds). Stride to pixel
            // columns: up to 1k markers / 10k beats stroked per
            // playhead tick (~30/s) saturated playback.
            var lastMarkerX = -10.0
            for marker in store.project.markers {
                if marker * effPx > Double(size.width) { break }
                let x = CGFloat(marker * effPx)
                if abs(Double(x) - lastMarkerX) < 1 { continue }
                lastMarkerX = Double(x)
                var diamond = Path()
                diamond.move(to: CGPoint(x: x, y: 2))
                diamond.addLine(to: CGPoint(x: x + 5, y: 8))
                diamond.addLine(to: CGPoint(x: x, y: 14))
                diamond.addLine(to: CGPoint(x: x - 5, y: 8))
                diamond.closeSubpath()
                context.fill(diamond, with: .color(.cyan))
            }
            // Beat markers (same pixel-column stride)
            var lastBeatX = -10.0
            for beat in store.project.beats {
                if beat * effPx > Double(size.width) { break }
                let x = CGFloat(beat * effPx)
                if abs(Double(x) - lastBeatX) < 1 { continue }
                lastBeatX = Double(x)
                var marker = Path()
                marker.move(to: CGPoint(x: x, y: 0))
                marker.addLine(to: CGPoint(x: x, y: size.height))
                context.stroke(marker, with: .color(JETheme.beat), lineWidth: 2)
            }
        }
        .frame(width: contentWidth, height: 30)  // scrub ruler
        .contentShape(Rectangle())
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(JETheme.border, lineWidth: 1))
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    pause()  // observer must not fight the scrub
                    let t = max(0, Double(value.location.x) / effPx)
                    store.playhead = min(store.snapped(t, threshold: 10 / effPx, includePlayhead: false),
                                         store.project.duration)
                    seek(store.playhead)
                }
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Timeline ruler")
        .accessibilityValue("Playhead \(String(format: "%.1f", store.playhead)) of \(String(format: "%.1f", store.project.duration)) seconds")
        .accessibilityAdjustableAction { direction in
            pause()
            let step = direction == .increment ? 1.0 : -1.0
            store.playhead = min(max(store.playhead + step, 0),
                                 store.project.duration)
            seek(store.playhead)
        }
        .accessibilityAction(named: "Next frame") {
            pause()
            store.playhead = min(store.playhead
                                 + 1.0 / Double(max(1, store.project.fps)),
                                 store.project.duration)
            seek(store.playhead)
        }
        .accessibilityAction(named: "Previous frame") {
            pause()
            store.playhead = max(store.playhead
                                 - 1.0 / Double(max(1, store.project.fps)), 0)
            seek(store.playhead)
        }
    }

    private var playheadLine: some View {
        Rectangle()
            .fill(JETheme.accent)
            .frame(width: 2)
            .frame(maxHeight: .infinity)
            .offset(x: CGFloat(store.playhead * effPx))
            .allowsHitTesting(false)
            .accessibilityHidden(true)  // ruler carries playhead VO
    }

    // MARK: Rows
    private func layerColor(_ layer: JELayer) -> Color {
        switch layer.kind {
        case .video: return Color(red: 0.16, green: 0.38, blue: 0.62)
        case .text: return Color(red: 0.45, green: 0.30, blue: 0.65)
        case .adjustment: return Color(red: 0.55, green: 0.35, blue: 0.15)
        case .solid: return Color(red: 0.30, green: 0.30, blue: 0.34)
        case .null: return Color(red: 0.42, green: 0.18, blue: 0.18)
        case .image: return Color(red: 0.14, green: 0.45, blue: 0.38)
        case .shape: return Color(red: 0.55, green: 0.45, blue: 0.12)
        }
    }


    private func layerAccessibilityLabel(_ layer: JELayer,
                                         matteSourceIDs: Set<UUID>) -> String {
        var parts = ["\(layer.name), \(layer.kind.label)",
                     "starts \(String(format: "%.1f", layer.start)) seconds",
                     "\(String(format: "%.1f", layer.duration)) seconds"]
        if layer.locked { parts.append("locked") }
        if !layer.enabled { parts.append("hidden") }
        if layer.solo { parts.append("soloed") }
        if layer.guideLayer { parts.append("guide layer, not exported") }
        if layer.matteMode != "none" { parts.append("track matte") }
        if layer.shy { parts.append("shy") }
        if !layer.effectsEnabled && !layer.effects.isEmpty { parts.append("effects off") }
        if layer.speed != 1 {
            parts.append("speed \(String(format: "%.2g", layer.speed)) times")
        }
        if matteSourceIDs.contains(layer.id) { parts.append("track matte source") }
        if layer.mask != nil || !layer.extraMasks.isEmpty {
            parts.append(layer.masksEnabled ? "masked" : "masks off")
        }
        if layer.blendMode != "normal" {
            parts.append("blend \(EffectCatalog.blendModeLabel(layer.blendMode))")
        }
        if layer.parentID != nil { parts.append("parented") }
        return parts.joined(separator: ", ")
    }


    @ViewBuilder
    private func layerBadges(_ layer: JELayer, matteSourceIDs: Set<UUID>,
                             showBadges: Bool,
                             showCriticalBadges: Bool) -> some View {
                Group {
                if layer.locked {
                    Image(systemName: "lock.fill").font(.caption2).foregroundColor(.orange)
                }
                if showCriticalBadges && layer.solo {
                    Text("SOLO").font(.caption2.bold()).foregroundColor(.yellow)
                }
                if showCriticalBadges && layer.matteMode != "none" {
                    Text("MATTE").font(.caption2.bold()).foregroundColor(.cyan)
                }
                if showCriticalBadges && matteSourceIDs.contains(layer.id) {
                    Text("MATTE SRC").font(.caption2.bold())
                        .foregroundColor(.cyan.opacity(0.7))
                }
                if showCriticalBadges && layer.guideLayer {
                    Text("GUIDE").font(.caption2.bold()).foregroundColor(.cyan)
                }
                if showBadges && layer.shy {
                    Text("SHY").font(.caption2.bold()).foregroundColor(.white.opacity(0.85))
                }
                if showBadges && !layer.effectsEnabled && !layer.effects.isEmpty {
                    Text("FX OFF").font(.caption2.bold()).foregroundColor(.orange)
                }
                if showBadges && layer.speed != 1 {
                    Text(String(format: "%.2gx", layer.speed))
                        .font(.caption2)
                        .foregroundColor(.yellow)
                }
                }
    }


    @ViewBuilder
    private func layerSwitches(_ layer: JELayer) -> some View {
                Button { audioSelected = false; store.toggleEnabled(layer.id) } label: {
                    Image(systemName: layer.enabled ? "eye.fill" : "eye.slash")
                        .font(.caption2)
                        .frame(width: 44, height: 40)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(layer.enabled ? "Hide \(layer.name) at \(String(format: "%.1f", layer.start)) seconds" : "Show \(layer.name) at \(String(format: "%.1f", layer.start)) seconds")
                Button { audioSelected = false; store.toggleSolo(layer.id) } label: {
                    Text("S").font(.caption2.bold())
                        .frame(width: 44, height: 40)
                        .contentShape(Rectangle())
                        .foregroundColor(layer.solo ? .yellow : .white.opacity(0.92))
                }
                .accessibilityLabel("Solo \(layer.name) at \(String(format: "%.1f", layer.start)) seconds")
                .accessibilityValue(layer.solo ? "Soloed" : "Not soloed")
                Button { audioSelected = false; store.toggleLocked(layer.id) } label: {
                    Image(systemName: layer.locked ? "lock.fill" : "lock.open")
                        .font(.caption2)
                        .frame(width: 44, height: 40)
                        .contentShape(Rectangle())
                        .foregroundColor(layer.locked ? .orange : .white.opacity(0.92))
                }
                .accessibilityLabel(layer.locked ? "Unlock \(layer.name) at \(String(format: "%.1f", layer.start)) seconds" : "Lock \(layer.name) at \(String(format: "%.1f", layer.start)) seconds")
    }


    private func layerRowContent(_ layer: JELayer, matteSourceIDs: Set<UUID>,
                                 width: CGFloat, showBadges: Bool,
                                 showCriticalBadges: Bool) -> some View {
            HStack(spacing: 4) {
                Image(systemName: layer.kind.icon).font(.caption2).accessibilityHidden(true)
                Text(layer.name)
                    .font(.caption.bold())
                    .lineLimit(1)
                    .layoutPriority(1)
                layerBadges(layer, matteSourceIDs: matteSourceIDs,
                            showBadges: showBadges,
                            showCriticalBadges: showCriticalBadges)
                Spacer(minLength: 0)
                // Wide clips carry switches in-row; a selected
                // narrow clip gets the floating pill in layerRow
                // (3x44pt switches cannot fit inside it).
                if width >= 280 { layerSwitches(layer) }
            }
    }


    @ViewBuilder
    private func layerContextMenu(_ layer: JELayer) -> some View {

                Button {
                    store.toggleEnabled(layer.id)
                } label: {
                    Label(layer.enabled ? "Hide Layer" : "Show Layer",
                          systemImage: layer.enabled ? "eye.slash" : "eye.fill")
                }
                Button {
                    store.toggleSolo(layer.id)
                } label: {
                    Label(layer.solo ? "Unsolo Layer" : "Solo Layer",
                          systemImage: "s.circle")
                }
                Button {
                    store.toggleGuideLayer(layer.id)
                } label: {
                    Label(layer.guideLayer ? "Guide Layer Off" : "Guide Layer (preview only)",
                          systemImage: "ruler")
                }
                Button {
                    store.toggleShy(layer.id)
                } label: {
                    Label(layer.shy ? "Shy Off" : "Shy Layer",
                          systemImage: "eye.slash")
                }
                Button {
                    store.toggleLocked(layer.id)
                } label: {
                    Label(layer.locked ? "Unlock Layer" : "Lock Layer",
                          systemImage: layer.locked ? "lock.open" : "lock.fill")
                }
                Divider()
                Button {
                    store.selectedLayerID = layer.id; audioSelected = false
                    store.duplicateSelected()
                } label: {
                    Label("Duplicate Layer", systemImage: "plus.square.on.square")
                }
                Button(role: .destructive) {
                    store.deleteLayer(layer.id)
                } label: {
                    Label("Delete Layer", systemImage: "trash")
                }
                }


    private func layerClip(_ layer: JELayer, matteSourceIDs: Set<UUID>,
                           width: CGFloat, selected: Bool,
                           showBadges: Bool,
                           showCriticalBadges: Bool) -> some View {
            layerRowContent(layer, matteSourceIDs: matteSourceIDs,
                            width: width, showBadges: showBadges,
                            showCriticalBadges: showCriticalBadges)
            // Narrow clips: 20pt handle padding would leave ~4pt for
            // the name/icon at minimum width.
            .padding(.horizontal, width < 90 ? 4 : 20)
            .frame(width: width, height: 40)
            .background(layerColor(layer).opacity(layer.enabled ? 0.95 : 0.35))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(selected && !audioSelected ? JETheme.accent
                            : selected ? JETheme.accent.opacity(0.4)
                            : Color.white.opacity(0.15),
                            lineWidth: selected ? 2.5 : 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(alignment: .bottomLeading) { keyframeDots(layer) }
            .offset(x: CGFloat(layer.start * effPx))
            .gesture(moveGesture(layer))
            .onTapGesture {
                store.selectedLayerID = layer.id; audioSelected = false
                store.statusMessage = layer.kind == .video
                    ? "\(layer.name) selected — Split above · Speed/Volume in Transform · filters in Effects tab"
                    : layer.kind == .null
                    ? "\(layer.name) selected — parent clips to it in Transform; effects don't render on a Null"
                    : "\(layer.name) selected — Split above · filters in Effects tab"
            }
            // Short clips have no room for in-row eye/Solo/lock
            // switches: selected ones get the pill in layerRow,
            // long-press reaches them at any width regardless.
            .contextMenu { layerContextMenu(layer) }
            .modifier(LayerA11y(store: store, layer: layer,
                                label: layerAccessibilityLabel(
                                    layer, matteSourceIDs: matteSourceIDs),
                                selected: selected,
                                audioSelected: $audioSelected))
    }

    /// Eye/Solo/lock for a selected clip too narrow to hold them:
    /// a pill in the empty timeline space right of the clip (the
    /// row's +160pt tail always leaves room for its 136pt). A
    /// sibling in the full-width row ZStack, so it stays tappable
    /// where an overlay spilling out of the clip might not.
    private func selectedSwitchPill(_ layer: JELayer,
                                    width: CGFloat) -> some View {
        HStack(spacing: 0) { layerSwitches(layer) }
            .background(JETheme.panelLight)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6)
                .stroke(JETheme.accent, lineWidth: 1))
            .offset(x: CGFloat(layer.start * effPx) + width + 4)
    }

    private func layerRow(_ layer: JELayer,
                          matteSourceIDs: Set<UUID>) -> some View {
        let selected = store.selectedLayerID == layer.id
        let width = max(44, CGFloat(layer.duration * effPx))  // true width; 44 = min hit area
        // In-row switches need >=280pt (3x44 + padding + name);
        // below that they overflowed under trim handles (cycle
        // 1227), so a selected narrow clip gets a switch pill
        // beside it instead. Badges yield in the >=280 band
        // where switches squeeze the name.
        let showBadges = width >= 240 || (selected && width < 240)
        // SOLO/MATTE/GUIDE explain the picture; never hide them on
        // selection (150-239pt band drops only SHY/FX OFF/speed).
        let showCriticalBadges = showBadges || selected || width >= 90
        return ZStack(alignment: .topLeading) {
            Color.clear.frame(height: 40)
            layerClip(layer, matteSourceIDs: matteSourceIDs,
                      width: width, selected: selected,
                      showBadges: showBadges,
                      showCriticalBadges: showCriticalBadges)
            trimHandle(layer, left: true)
                .offset(x: CGFloat(layer.start * effPx))
            trimHandle(layer, left: false)
                .offset(x: CGFloat(layer.start * effPx) + max(18, CGFloat(layer.duration * effPx) - 18))
            if selected && !audioSelected && width < 280 {
                selectedSwitchPill(layer, width: width)
            }
        }
        .frame(width: contentWidth, height: 40, alignment: .topLeading)
    }

    private func keyframeDots(_ layer: JELayer) -> some View {
        // Diamonds sit at their true time position from the clip's
        // leading edge, in an overlay outside the content row.
        // Stride-sample each track first: merging/sorting up to
        // 64 tracks x 2000 keyframes per row per render for <=120 dots.
        var sampled: [Double] = []
        for track in Array(layer.keyframes.values) + [layer.timeRemapKeyframes] {
            let strideStep = max(1, track.count / 60)
            var i = 0
            while i < track.count {
                if track[i].time >= 0, track[i].time <= layer.duration {
                    sampled.append(track[i].time)
                }
                i += strideStep
            }
        }
        let allTimes = Set(sampled).sorted()
        // Cap dot views: convert-audio tracks hold hundreds; sample evenly.
        let times: [Double] = allTimes.count <= 120 ? allTimes
            : (0..<120).map { allTimes[$0 * allTimes.count / 120] }
        return ZStack(alignment: .bottomLeading) {
            ForEach(times, id: \.self) { t in
                Image(systemName: "diamond.fill")
                    .font(.system(size: 7))
                    .foregroundColor(.yellow)
                    .offset(x: min(max(CGFloat(t * effPx) - 3, 0),
                                   max(0, CGFloat(layer.duration * effPx) - 7)), y: -2)
            }
        }
        .frame(width: 1, height: 10, alignment: .bottomLeading)
        .allowsHitTesting(false)
        .accessibilityHidden(true)  // decorative; chips carry VO
    }

    @State private var audioDragOrigin: Double? = nil

    /// Waveform identity: replaced song under same file name must rescan.
    private var waveformStamp: String {
        // No filesystem stat here: this runs in the view body on
        // every playhead tick. Name+duration identifies the song;
        // a same-name replacement with identical duration is the
        // only stale case, and re-import mints a new file name.
        guard let audio = store.project.audio else { return "none" }
        return "\(audio.fileName)|\(audio.sourceDuration)"
    }

    private func audioRow(_ audio: JEAudio) -> some View {
        let dur = max(0.2, min(audio.sourceDuration - audio.trimStart - audio.trimEnd,
                               store.project.duration - audio.start))
        return ZStack(alignment: .leading) {
            // Full-song waveform shifted by trim, clipped to the row, so
            // peaks line up with the audio actually heard.
            WaveformView(peaks: waveformPeaks)
                .frame(width: max(28, min(contentWidth + CGFloat(audio.trimStart * effPx),
                                          CGFloat(audio.sourceDuration * effPx))),
                       height: 38)
                .offset(x: -CGFloat(audio.trimStart * effPx))
            HStack(spacing: 4) {
                Image(systemName: "music.note").font(.caption2).accessibilityHidden(true)
                Text(audio.name).font(.caption.bold()).lineLimit(1)
                if waveformFailedStamp == waveformStamp,
                   CGFloat(dur * effPx) >= 160 {
                    Text("Waveform unavailable")
                        .font(.caption2).foregroundColor(.white.opacity(0.92))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
        }
        .frame(width: max(44, CGFloat(dur * effPx)), height: 38)
        .background(Color(red: 0.14, green: 0.45, blue: 0.30))
        .task(id: waveformStamp) {
            waveformPeaks = []
            waveformFailedStamp = nil
            let stamp = waveformStamp
            let url = store.mediaURL(audio.fileName)
            let flag = WaveformCancelFlag()
            let peaks = await withTaskCancellationHandler {
                await Task.detached(priority: .utility) {
                    Waveform.peaks(url: url, buckets: min(20000, max(400, Int(min(max(audio.sourceDuration, 0), 400) * 50))), cancelFlag: flag)
                }.value
            } onCancel: {
                flag.cancel()
            }
            if !Task.isCancelled {
                waveformPeaks = peaks
                // buckets >= 400: empty after scan = failure.
                waveformFailedStamp = peaks.isEmpty ? stamp : nil
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6)
            .stroke(audioSelected ? JETheme.accent : Color.clear, lineWidth: 2.5))
        .onTapGesture {
            audioSelected = true
            store.statusMessage = "Song selected — Delete removes it, drag moves it. Volume, trim, fades + Auto-Detect Beats are in Project"
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel((audio.start >= store.project.duration
            ? "Song \(audio.name), starts past the composition end — not heard in preview or export"
            : "Song \(audio.name), starts \(String(format: "%.1f", audio.start)) seconds, \(String(format: "%.1f", dur)) seconds long"
                + (audio.sourceDuration - audio.trimStart - audio.trimEnd
                   > store.project.duration - audio.start + 0.01
                   ? ", continues past the composition end — only \(String(format: "%.1f", dur)) seconds heard"
                   : ""))
            + (waveformFailedStamp == waveformStamp ? ", waveform unavailable" : ""))
        .accessibilityHint("Swipe up or down to move in time; Delete in the toolbar removes it")
        .accessibilityAction {
            audioSelected = true
            store.statusMessage = "Song selected — Delete removes it, drag moves it. Volume, trim, fades + Auto-Detect Beats are in Project"
        }
        .accessibilityValue("Starts \(String(format: "%.1f", audio.start)) seconds")
        .accessibilityAddTraits(audioSelected ? [.isSelected, .isButton] : .isButton)
        .accessibilityAdjustableAction { direction in
            audioSelected = true
            let step = direction == .increment ? 0.1 : -0.1
            if let start = store.project.audio?.start {
                let cap = store.project.layers.isEmpty
                    ? 3600 : max(0, store.project.duration - 0.1)
                // Past-cap start (comp shortened): step toward cap
                // by 0.1, don't teleport to it.
                let hi = start > cap ? (step > 0 ? start : max(cap, start + step)) : cap
                store.project.audio?.start = min(hi, max(0, start + step))
            }
        }
        .offset(x: CGFloat(audio.start * effPx))
        .gesture(
            DragGesture(minimumDistance: 6)
                .onChanged { value in
                    pause()
                    // Drag the song to line its drop up with the edit.
                    // Select it too: Delete must not hit a layer after
                    // the user just dragged the song.
                    audioSelected = true
                    if audioDragOrigin == nil { audioDragOrigin = audio.start }
                    let delta = Double(value.translation.width) / effPx
                    let cap = store.project.layers.isEmpty
                        ? 3600 : max(0, store.project.duration - 0.1)
                    let origin = audioDragOrigin ?? 0
                    // Past-cap origin: no rightward move, leftward
                    // moves by the actual delta (no teleport to cap).
                    let hi = origin > cap ? max(cap, origin + min(delta, 0)) : cap
                    let proposed = min(hi, max(0, origin + delta))
                    store.project.audio?.start = min(hi, max(0,
                        store.snapped(proposed, threshold: 10 / effPx)))
                }
                .onEnded { _ in
                    if let origin = audioDragOrigin,
                       let start = store.project.audio?.start,
                       abs(start - origin) > 0.01 {
                        store.statusMessage = String(
                            format: "Song starts at %.2fs — Undo restores", start)
                    }
                    audioDragOrigin = nil
                    store.flushUndoStep()
                }
        )
        .frame(width: contentWidth, height: 38, alignment: .leading)
    }

    // MARK: Gestures
    private func origin(for layer: JELayer) -> (start: Double, duration: Double, trim: Double) {
        if let o = dragOrigins[layer.id] { return o }
        let o = (start: layer.start, duration: layer.duration, trim: layer.trimStart)
        dragOrigins[layer.id] = o
        dragKeyframeOrigins[layer.id] = layer.keyframes
        dragRemapOrigins[layer.id] = layer.timeRemapKeyframes
        return o
    }

    private func moveGesture(_ layer: JELayer) -> some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { value in
                pause()  // moving playhead fought the drag/snap
                store.selectedLayerID = layer.id; audioSelected = false
                guard !layer.locked else {
                    if store.statusMessage != "\(layer.name) is locked" {
                        store.statusMessage = "\(layer.name) is locked"
                    }
                    return
                }
                let o = origin(for: layer)
                let delta = Double(value.translation.width) / effPx
                let newStart = store.snapped(max(0, o.start + delta), excluding: layer.id, threshold: 10 / effPx)
                store.updateLayer(layer.id) {
                    // Clamp start, not duration: dragging to the
                    // 3600 cap must not silently shorten the clip.
                    $0.start = min(max(0, 3600 - $0.duration), max(0, newStart))
                }
            }
            .onEnded { _ in
                let moved = dragOrigins[layer.id].map {
                    abs((store.project.layers.first { $0.id == layer.id }?.start ?? $0.start) - $0.start) > 0.01 } ?? false
                dragOrigins[layer.id] = nil; dragKeyframeOrigins[layer.id] = nil; dragRemapOrigins[layer.id] = nil
                store.flushUndoStep()
                if moved, let now = store.project.layers.first(where: { $0.id == layer.id }) {
                    store.statusMessage = String(format: "%@ moved to %.2fs — Undo puts it back", now.name, now.start)
                }
            }
    }

    private func trimHandle(_ layer: JELayer, left: Bool) -> some View {
        RoundedRectangle(cornerRadius: 3)
            .fill(Color.white.opacity(0.25))
            .frame(width: 18, height: 40)
            .overlay(
                Image(systemName: left ? "chevron.compact.left" : "chevron.compact.right")
                    .font(.caption2)
                    .foregroundColor(.white.opacity(0.8))
            )
            .accessibilityElement()
            .accessibilityLabel(left ? "Trim start of \(layer.name)"
                                     : "Trim end of \(layer.name)")
            .accessibilityValue(left
                ? String(format: "starts %.1f seconds", layer.start)
                : String(format: "%.1f seconds long", layer.duration))
            .accessibilityHint("Swipe up or down to trim")
            .accessibilityAdjustableAction { direction in
                guard !layer.locked else {
                    store.statusMessage = "Layer is locked — unlock it to trim"
                    return
                }
                let step = direction == .increment ? 0.1 : -0.1
                store.selectedLayerID = layer.id; audioSelected = false
                store.updateLayer(layer.id) { l in
                    if left {
                        var d = min(max(step, -l.start), l.duration - min(0.1, l.duration))
                        if l.kind == .video {
                            d = max(d, -l.trimStart / max(l.speed, 0.01))
                        }
                        l.start += d; l.duration -= d
                        if l.kind == .video { l.trimStart = max(0, l.trimStart + d * l.speed) }
                        for key in Array(l.keyframes.keys) {
                            l.keyframes[key] = l.keyframes[key]?.map { kf in
                                var k = kf; k.time -= d; return k
                            }
                        }
                        l.timeRemapKeyframes = l.timeRemapKeyframes.map { kf in
                            var k = kf; k.time -= d; return k
                        }
                    } else {
                        var newDuration = max(min(0.1, l.duration), l.duration + step)
                        if l.kind == .video, l.sourceDuration > 0 {
                            let maxDur = (l.sourceDuration - l.trimStart)
                                / max(l.speed, 0.01)
                            newDuration = min(newDuration, max(0.1, maxDur))
                        }
                        l.duration = newDuration
                    }
                }
            }
            .onTapGesture {
                store.selectedLayerID = layer.id; audioSelected = false
                store.statusMessage = "\(layer.name) selected — drag the edge to trim"
            }
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { value in
                        pause()
                        store.selectedLayerID = layer.id; audioSelected = false
                        guard !layer.locked else {
                            if store.statusMessage != "\(layer.name) is locked" {
                                store.statusMessage = "\(layer.name) is locked"
                            }
                            return
                        }
                        let o = origin(for: layer)
                        let delta = Double(value.translation.width) / effPx
                        // Snap BEFORE mutate: snapped() reads
                        // store.project, which updateLayer holds
                        // inout — overlapping access risk inside.
                        let snappedStart = left
                            ? store.snapped(o.start + delta,
                                            excluding: layer.id,
                                            threshold: 10 / effPx)
                            : o.start
                        let snappedEnd = left
                            ? o.start + o.duration
                            : store.snapped(o.start + o.duration + delta,
                                            excluding: layer.id,
                                            threshold: 10 / effPx)
                        store.updateLayer(layer.id) { l in
                            if left {
                                // Trim head: start and source in-point move together.
                                var d = snappedStart - o.start
                                d = max(d, -o.start)
                                if l.kind == .video {
                                    d = max(d, -o.trim / max(l.speed, 0.01))
                                }
                                d = min(d, o.duration - min(0.1, o.duration))
                                l.start = o.start + d
                                l.duration = o.duration - d
                                l.trimStart = l.kind == .video
                                    ? o.trim + d * l.speed : o.trim
                                // Keyframes stay glued to content.
                                if let originKfs = dragKeyframeOrigins[layer.id] {
                                    var shifted: [String: [JEKeyframe]] = [:]
                                    for (key, kfs) in originKfs {
                                        shifted[key] = kfs.map { kf in
                                            var k = kf
                                            k.time = kf.time - d
                                            return k
                                        }
                                    }
                                    l.keyframes = shifted
                                }
                                if let originRemap = dragRemapOrigins[layer.id] {
                                    l.timeRemapKeyframes = originRemap.map { kf in
                                        var k = kf; k.time = kf.time - d; return k
                                    }
                                }
                            } else {
                                var newDuration = min(max(0.05, 3600 - o.start),
                                                      max(min(0.1, o.duration), snappedEnd - o.start))
                                if l.kind == .video, l.sourceDuration > 0 {
                                    let maxDur = (l.sourceDuration - l.trimStart) / max(l.speed, 0.01)
                                    newDuration = min(newDuration, max(0.1, maxDur))
                                }
                                l.duration = newDuration
                            }
                        }
                    }
                    .onEnded { _ in
                        if let o = dragOrigins[layer.id],
                           let now = store.project.layers.first(
                               where: { $0.id == layer.id }),
                           abs(now.duration - o.duration) > 0.01
                            || abs(now.start - o.start) > 0.01 {
                            store.statusMessage = String(
                                format: "Trimmed to %.2fs, starts %.2fs — Undo restores",
                                now.duration, now.start)
                        }
                        dragOrigins[layer.id] = nil
                        dragKeyframeOrigins[layer.id] = nil
                        dragRemapOrigins[layer.id] = nil
                        store.flushUndoStep()
                    }
            )
    }
}

private struct LayerA11y: ViewModifier {
    let store: ProjectStore
    let layer: JELayer
    let label: String
    let selected: Bool
    @Binding var audioSelected: Bool
    func body(content: Content) -> some View {
        content
            .accessibilityElement(children: .contain)
            .accessibilityLabel(label)
            .accessibilityValue("Starts \(String(format: "%.1f", layer.start)) seconds")
            .accessibilityAction { store.selectedLayerID = layer.id; audioSelected = false }
            .accessibilityAction(named: layer.enabled ? "Hide Layer" : "Show Layer") {
                store.toggleEnabled(layer.id)
            }
            .accessibilityAction(named: layer.solo ? "Unsolo Layer" : "Solo Layer") {
                store.toggleSolo(layer.id)
            }
            .accessibilityAction(named: layer.locked ? "Unlock Layer" : "Lock Layer") {
                store.toggleLocked(layer.id)
            }
            .accessibilityAction(named: "Duplicate Layer") {
                store.selectedLayerID = layer.id; audioSelected = false
                store.duplicateSelected()
            }
            .accessibilityAction(named: "Delete Layer") {
                store.deleteLayer(layer.id)
            }
            .accessibilityAction(named: layer.guideLayer ? "Unguide Layer" : "Guide Layer") {
                store.toggleGuideLayer(layer.id)
            }
            .accessibilityAction(named: layer.shy ? "Unshy Layer" : "Shy Layer") {
                store.toggleShy(layer.id)
            }
            .accessibilityHint("Swipe up or down to move in time")
            .accessibilityAdjustableAction { direction in
                // Select moved layer: toolbar Delete must hit it,
                // not a previously selected song (cycle 1254).
                store.selectedLayerID = layer.id; audioSelected = false
                let step = direction == .increment ? 0.1 : -0.1
                store.updateLayer(layer.id) {
                    $0.start = min(max(0, 3600 - $0.duration), max(0, $0.start + step))
                }
            }
            .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    }
}


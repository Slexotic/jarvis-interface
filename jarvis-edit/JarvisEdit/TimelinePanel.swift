import SwiftUI

/// Timeline: ruler with beat markers, layer rows, drag to move,
/// edge handles to trim, playhead scrubbing.
struct TimelinePanel: View {
    @EnvironmentObject var store: ProjectStore
    @Binding var pxPerSecond: Double
    var onImportVideo: () -> Void
    var onImportFile: () -> Void
    var seek: (Double) -> Void

    @State private var pinchBase: Double? = nil
    @State private var waveformPeaks: [Float] = []
    @State private var dragKeyframeOrigins: [UUID: [String: [JEKeyframe]]] = [:]
    @State private var dragOrigins: [UUID: (start: Double, duration: Double, trim: Double)] = [:]

    private var contentWidth: CGFloat {
        CGFloat(max(store.project.duration, 5) * pxPerSecond) + 160
    }

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(title: "Timeline", subtitle: store.project.name)
            toolbar
            ScrollView([.horizontal, .vertical], showsIndicators: true) {
                ZStack(alignment: .topLeading) {
                    VStack(alignment: .leading, spacing: 4) {
                        ruler
                        ForEach(store.project.layers) { layer in
                            layerRow(layer)
                        }
                        if let audio = store.project.audio {
                            audioRow(audio)
                        }
                        Color.clear.frame(height: 30)
                    }
                    .frame(width: contentWidth, alignment: .leading)
                    playheadLine
                }
                .padding(.horizontal, 8)
                .padding(.top, 6)
            }
            .simultaneousGesture(
                MagnificationGesture()
                    .onChanged { value in
                        if pinchBase == nil { pinchBase = pxPerSecond }
                        pxPerSecond = min(180, max(12, (pinchBase ?? 42) * Double(value)))
                    }
                    .onEnded { _ in pinchBase = nil }
            )
            HStack {
                Image(systemName: "minus.magnifyingglass")
                    .foregroundColor(JETheme.textDim)
                Slider(value: $pxPerSecond, in: 12...180)
                    .tint(JETheme.accent)
                Image(systemName: "plus.magnifyingglass")
                    .foregroundColor(JETheme.textDim)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 4)
        }
        .background(JETheme.background)
    }

    // MARK: Toolbar
    private var toolbar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                Menu {
                    Button { onImportVideo() } label: {
                        Label("Video from Photos", systemImage: "photo.on.rectangle")
                    }
                    Button { onImportFile() } label: {
                        Label("Video / Song from Files", systemImage: "folder")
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
                }
                Menu {
                    ForEach(["Wipe", "Distort", "Zoom", "Spin", "Flash", "Flicker"],
                            id: \.self) { kind in
                        Button(kind) { store.addTransitionPreset(kind) }
                    }
                } label: {
                    Label("Transition", systemImage: "arrow.left.arrow.right")
                        .font(.subheadline)
                }
                toolButton("Split", "scissors") { store.splitSelectedAtPlayhead() }
                toolButton("Duplicate", "plus.square.on.square") { store.duplicateSelected() }
                toolButton("Bring to Front", "arrow.up") { store.moveSelected(front: true) }
                toolButton("Send to Back", "arrow.down") { store.moveSelected(front: false) }
                toolButton("Delete", "trash") { store.deleteSelected() }
                    .foregroundColor(.red.opacity(0.85))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
        .background(JETheme.panel)
    }

    private func toolButton(_ title: String, _ icon: String,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.subheadline)
        }
        .disabled(store.selectedLayerID == nil)
        .opacity(store.selectedLayerID == nil ? 0.4 : 1)
    }

    // MARK: Ruler
    private var ruler: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)),
                         with: .color(JETheme.panelLight))
            let fps = Double(max(1, store.project.fps))
            let frameStep = pxPerSecond / fps
            let totalSeconds = max(store.project.duration, 5) + 1
            // Frame ticks (only when they are far enough apart to read)
            if frameStep >= 3 && totalSeconds * fps <= 6000 {
                var f = 0
                while Double(f) / fps <= totalSeconds {
                    let x = Double(f) / fps * pxPerSecond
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
            let labelStride = pxPerSecond < 20 ? 5 : (pxPerSecond < 35 ? 2 : 1)
            for sec in stride(from: 0, through: Int(totalSeconds), by: labelStride) {
                let x = CGFloat(sec) * pxPerSecond
                var tick = Path()
                tick.move(to: CGPoint(x: x, y: size.height))
                tick.addLine(to: CGPoint(x: x, y: size.height - 10))
                context.stroke(tick, with: .color(.white.opacity(0.55)), lineWidth: 1)
                context.draw(Text("\(sec)s").font(.system(size: 9))
                                .foregroundColor(JETheme.textDim),
                             at: CGPoint(x: x + 3, y: 7), anchor: .leading)
            }
            // Composition markers (cyan diamonds)
            for marker in store.project.markers {
                let x = CGFloat(marker * pxPerSecond)
                var diamond = Path()
                diamond.move(to: CGPoint(x: x, y: 2))
                diamond.addLine(to: CGPoint(x: x + 5, y: 8))
                diamond.addLine(to: CGPoint(x: x, y: 14))
                diamond.addLine(to: CGPoint(x: x - 5, y: 8))
                diamond.closeSubpath()
                context.fill(diamond, with: .color(.cyan))
            }
            // Beat markers
            for beat in store.project.beats {
                let x = CGFloat(beat * pxPerSecond)
                var marker = Path()
                marker.move(to: CGPoint(x: x, y: 0))
                marker.addLine(to: CGPoint(x: x, y: size.height))
                context.stroke(marker, with: .color(JETheme.beat), lineWidth: 2)
            }
        }
        .frame(width: contentWidth, height: 26)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(JETheme.border, lineWidth: 1))
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let t = max(0, Double(value.location.x) / pxPerSecond)
                    store.playhead = min(t, store.project.duration)
                    seek(store.playhead)
                }
        )
    }

    private var playheadLine: some View {
        Rectangle()
            .fill(JETheme.accent)
            .frame(width: 2)
            .frame(maxHeight: .infinity)
            .offset(x: CGFloat(store.playhead * pxPerSecond))
            .allowsHitTesting(false)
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

    private func layerRow(_ layer: JELayer) -> some View {
        let selected = store.selectedLayerID == layer.id
        let width = max(72, CGFloat(layer.duration * pxPerSecond))
        return ZStack(alignment: .topLeading) {
            Color.clear.frame(height: 46)
            HStack(spacing: 4) {
                Image(systemName: layer.kind.icon).font(.caption2)
                Text(layer.name)
                    .font(.caption.bold())
                    .lineLimit(1)
                if layer.locked {
                    Image(systemName: "lock.fill").font(.caption2).foregroundColor(.orange)
                }
                if layer.solo {
                    Text("SOLO").font(.caption2.bold()).foregroundColor(.yellow)
                }
                if layer.matteMode != "none" {
                    Text("MATTE").font(.caption2.bold()).foregroundColor(.cyan)
                }
                if layer.speed != 1 {
                    Text(String(format: "%.2gx", layer.speed))
                        .font(.caption2)
                        .foregroundColor(.yellow)
                }
                Spacer(minLength: 0)
                Button { store.toggleEnabled(layer.id) } label: {
                    Image(systemName: layer.enabled ? "eye.fill" : "eye.slash")
                        .font(.caption2)
                }
                .accessibilityLabel(layer.enabled ? "Hide layer" : "Show layer")
                Button { store.toggleSolo(layer.id) } label: {
                    Text("S").font(.caption2.bold())
                        .foregroundColor(layer.solo ? .yellow : .white.opacity(0.6))
                }
                .accessibilityLabel("Solo layer")
                Button { store.toggleLocked(layer.id) } label: {
                    Image(systemName: layer.locked ? "lock.fill" : "lock.open")
                        .font(.caption2)
                        .foregroundColor(layer.locked ? .orange : .white.opacity(0.6))
                }
                .accessibilityLabel(layer.locked ? "Unlock layer" : "Lock layer")
            }
            .padding(.horizontal, 20)
            .frame(width: width, height: 46)
            .background(layerColor(layer).opacity(layer.enabled ? 0.95 : 0.35))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(selected ? JETheme.accent : Color.white.opacity(0.15),
                            lineWidth: selected ? 2.5 : 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(alignment: .bottomLeading) { keyframeDots(layer) }
            .offset(x: CGFloat(layer.start * pxPerSecond))
            .gesture(moveGesture(layer))
            .onTapGesture { store.selectedLayerID = layer.id }
            trimHandle(layer, left: true)
                .offset(x: CGFloat(layer.start * pxPerSecond))
            trimHandle(layer, left: false)
                .offset(x: CGFloat(layer.start * pxPerSecond) + width - 18)
        }
        .frame(width: contentWidth, height: 46, alignment: .topLeading)
    }

    private func keyframeDots(_ layer: JELayer) -> some View {
        // Diamonds sit at their true time position from the clip's
        // leading edge, in an overlay outside the content row.
        let times = Set(layer.keyframes.values.flatMap { $0.map { $0.time } })
        return ZStack(alignment: .bottomLeading) {
            ForEach(Array(times).sorted(), id: \.self) { t in
                Image(systemName: "diamond.fill")
                    .font(.system(size: 7))
                    .foregroundColor(.yellow)
                    .offset(x: CGFloat(t * pxPerSecond) - 3, y: -2)
            }
        }
        .frame(width: 1, height: 10, alignment: .bottomLeading)
        .allowsHitTesting(false)
    }

    @State private var audioDragOrigin: Double? = nil

    private func audioRow(_ audio: JEAudio) -> some View {
        let dur = max(0.2, min(audio.sourceDuration - audio.trimStart,
                               store.project.duration - audio.start))
        return ZStack(alignment: .leading) {
            // Full-song waveform shifted by trim, clipped to the row, so
            // peaks line up with the audio actually heard.
            WaveformView(peaks: waveformPeaks)
                .frame(width: max(28, CGFloat(audio.sourceDuration * pxPerSecond)),
                       height: 34)
                .offset(x: -CGFloat(audio.trimStart * pxPerSecond))
            HStack(spacing: 4) {
                Image(systemName: "music.note").font(.caption2)
                Text(audio.name).font(.caption.bold()).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
        }
        .frame(width: max(28, CGFloat(dur * pxPerSecond)), height: 34)
        .background(Color(red: 0.14, green: 0.45, blue: 0.30))
        .task(id: audio.fileName) {
            let url = store.mediaURL(audio.fileName)
            let peaks = await Task.detached(priority: .utility) {
                Waveform.peaks(url: url)
            }.value
            waveformPeaks = peaks
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .offset(x: CGFloat(audio.start * pxPerSecond))
        .gesture(
            DragGesture(minimumDistance: 6)
                .onChanged { value in
                    // Drag the song to line its drop up with the edit.
                    if audioDragOrigin == nil { audioDragOrigin = audio.start }
                    let delta = Double(value.translation.width) / pxPerSecond
                    let proposed = max(0, (audioDragOrigin ?? 0) + delta)
                    store.project.audio?.start = store.snapped(
                        proposed, threshold: 10 / pxPerSecond)
                }
                .onEnded { _ in audioDragOrigin = nil }
        )
        .frame(width: contentWidth, height: 34, alignment: .leading)
    }

    // MARK: Gestures
    private func origin(for layer: JELayer) -> (start: Double, duration: Double, trim: Double) {
        if let o = dragOrigins[layer.id] { return o }
        let o = (start: layer.start, duration: layer.duration, trim: layer.trimStart)
        dragOrigins[layer.id] = o
        dragKeyframeOrigins[layer.id] = layer.keyframes
        return o
    }

    private func moveGesture(_ layer: JELayer) -> some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { value in
                store.selectedLayerID = layer.id
                guard !layer.locked else { return }
                let o = origin(for: layer)
                let delta = Double(value.translation.width) / pxPerSecond
                let newStart = store.snapped(max(0, o.start + delta), excluding: layer.id, threshold: 10 / pxPerSecond)
                store.updateLayer(layer.id) { $0.start = max(0, newStart) }
            }
            .onEnded { _ in dragOrigins[layer.id] = nil; dragKeyframeOrigins[layer.id] = nil }
    }

    private func trimHandle(_ layer: JELayer, left: Bool) -> some View {
        RoundedRectangle(cornerRadius: 3)
            .fill(Color.white.opacity(0.25))
            .frame(width: 18, height: 46)
            .overlay(
                Image(systemName: left ? "chevron.compact.left" : "chevron.compact.right")
                    .font(.caption2)
                    .foregroundColor(.white.opacity(0.8))
            )
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { value in
                        store.selectedLayerID = layer.id
                        guard !layer.locked else { return }
                        let o = origin(for: layer)
                        let delta = Double(value.translation.width) / pxPerSecond
                        store.updateLayer(layer.id) { l in
                            if left {
                                // Trim head: start and source in-point move together.
                                var d = store.snapped(o.start + delta,
                                                      excluding: layer.id,
                                                      threshold: 10 / pxPerSecond) - o.start
                                d = max(d, -o.start)
                                if l.kind == .video {
                                    d = max(d, -o.trim / max(l.speed, 0.01))
                                }
                                d = min(d, o.duration - 0.1)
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
                            } else {
                                let snappedEnd = store.snapped(o.start + o.duration + delta,
                                                               excluding: layer.id,
                                                               threshold: 10 / pxPerSecond)
                                var newDuration = max(0.1, snappedEnd - o.start)
                                if l.kind == .video, l.sourceDuration > 0 {
                                    let maxDur = (l.sourceDuration - l.trimStart) / max(l.speed, 0.01)
                                    newDuration = min(newDuration, max(0.1, maxDur))
                                }
                                l.duration = newDuration
                            }
                        }
                    }
                    .onEnded { _ in dragOrigins[layer.id] = nil; dragKeyframeOrigins[layer.id] = nil }
            )
    }
}

import SwiftUI
import UIKit
import AVFoundation

// MARK: - Color helpers

extension Color {
    init(hex: String) {
        self = Color(UIColor(hex: hex) ?? .white)
    }
    var hexString: String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard UIColor(self).getRed(&r, green: &g, blue: &b, alpha: &a) else {
            return "#FFFFFF"
        }
        func byte(_ v: CGFloat) -> Int { Int(min(max(v, 0), 1) * 255) }
        return String(format: "#%02X%02X%02X", byte(r), byte(g), byte(b))
    }
}

private struct EmptySelection: View {
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "hand.tap").font(.title2)
            Text("Select a layer in the Timeline")
                .foregroundColor(JETheme.textDim)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Transform panel

struct TransformPanel: View {
    @EnvironmentObject var store: ProjectStore
    @State private var graphProperty: TransformProperty? = nil
    @State private var collapsed: Set<String> = []
    @State private var numericProperty: TransformProperty? = nil
    @State private var numericText: String = ""

    var body: some View {
        if let layer = store.selectedLayer {
            VStack(spacing: 0) {
                PanelHeader(title: "Transform", subtitle: layer.name)
                ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header(layer)
                    layerSwitches(layer)
                    if layer.kind == .text { textControls(layer) }
                    if layer.kind == .solid { solidControls(layer) }
                    if layer.kind == .shape { shapeControls(layer) }
                    if layer.kind == .video { clipControls(layer) }
                    Divider().background(Color.white.opacity(0.15))
                    Text("Transform").font(.headline)
                    ForEach(TransformProperty.allCases, id: \.self) { p in
                        propertyRow(layer, p)
                    }
                }
                .padding(14)
                }
            }
            .background(JETheme.background)
            .sheet(item: $graphProperty) { p in
                GraphEditorSheet(property: p)
                    .environmentObject(store)
            }
            .alert("Enter value", isPresented: Binding(
                get: { numericProperty != nil },
                set: { if !$0 { numericProperty = nil } })) {
                TextField("Value", text: $numericText)
                    .keyboardType(.decimalPad)
                Button("Set") {
                    if let p = numericProperty, let v = Double(numericText) {
                        store.setPropertyValue(p, v)
                    }
                    numericProperty = nil
                }
                Button("Cancel", role: .cancel) { numericProperty = nil }
            } message: {
                Text(numericProperty?.label ?? "")
            }
        } else {
            EmptySelection().background(JETheme.background)
        }
    }

    private func header(_ layer: JELayer) -> some View {
        HStack {
            Image(systemName: layer.kind.icon).foregroundColor(JETheme.accent)
            TextField("Layer name", text: Binding(
                get: { layer.name },
                set: { v in store.updateSelected { $0.name = v } }))
                .font(.headline)
            Toggle("", isOn: Binding(
                get: { layer.enabled },
                set: { v in store.updateSelected { $0.enabled = v } }))
                .labelsHidden()
                .tint(JETheme.accent)
        }
    }

    private func layerSwitches(_ layer: JELayer) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 18) {
                Toggle(isOn: Binding(
                    get: { layer.solo },
                    set: { _ in store.toggleSolo(layer.id) })) {
                    Text("Solo").font(.subheadline)
                }
                .toggleStyle(.button)
                .tint(.yellow)
                Toggle(isOn: Binding(
                    get: { layer.locked },
                    set: { _ in store.toggleLocked(layer.id) })) {
                    Label("Lock", systemImage: "lock.fill").font(.subheadline)
                }
                .toggleStyle(.button)
                .tint(.orange)
                Toggle(isOn: Binding(
                    get: { layer.motionBlur },
                    set: { v in store.updateSelected { $0.motionBlur = v } })) {
                    Label("Motion Blur", systemImage: "wind").font(.subheadline)
                }
                .toggleStyle(.button)
                .tint(JETheme.accent)
            }
            HStack {
                Text("Parent").foregroundColor(JETheme.textDim)
                Spacer()
                Picker("Parent", selection: Binding(
                    get: { layer.parentID },
                    set: { v in store.updateSelected { $0.parentID = v } })) {
                    Text("None").tag(UUID?.none)
                    ForEach(store.project.layers.filter { candidate in
                        // Exclude self and descendants (would create a cycle).
                        guard candidate.id != layer.id else { return false }
                        var cursor: JELayer? = candidate
                        var hops = 0
                        while let c = cursor, hops < 32 {
                            if c.parentID == layer.id { return false }
                            cursor = store.project.layers.first { $0.id == c.parentID }
                            hops += 1
                        }
                        return true
                    }) { candidate in
                        Text(candidate.name).tag(UUID?.some(candidate.id))
                    }
                }
                .pickerStyle(.menu)
            }
            HStack {
                Text("loopOut").foregroundColor(JETheme.textDim)
                Spacer()
                Picker("loopOut", selection: Binding(
                    get: { layer.loopMode },
                    set: { v in store.updateSelected { $0.loopMode = v } })) {
                    Text("Off").tag("none")
                    Text("Cycle").tag("cycle")
                    Text("Ping-Pong").tag("pingpong")
                }
                .pickerStyle(.menu)
            }
        }
        .padding(10)
        .background(JETheme.panel)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(JETheme.border, lineWidth: 1))
    }

    private func shapeControls(_ layer: JELayer) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Shape", selection: Binding(
                get: { layer.shapeType },
                set: { v in store.updateSelected { $0.shapeType = v } })) {
                Text("Rectangle").tag("rect")
                Text("Ellipse").tag("ellipse")
                Text("Star").tag("star")
            }
            .pickerStyle(.segmented)
            ColorPicker("Fill Color", selection: Binding(
                get: { Color(hex: layer.solidColorHex) },
                set: { c in store.updateSelected { $0.solidColorHex = c.hexString } }),
                        supportsOpacity: false)
            ColorPicker("Stroke Color", selection: Binding(
                get: { Color(hex: layer.textColorHex) },
                set: { c in store.updateSelected { $0.textColorHex = c.hexString } }),
                        supportsOpacity: false)
            HStack {
                Text("Stroke width").foregroundColor(JETheme.textDim)
                Slider(value: Binding(
                    get: { layer.shapeStrokeWidth },
                    set: { v in store.updateSelected { $0.shapeStrokeWidth = v } }),
                       in: 0...60)
                    .tint(JETheme.accent)
                Text("\(Int(layer.shapeStrokeWidth))").font(.caption.monospacedDigit())
            }
        }
    }

    private func textControls(_ layer: JELayer) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Text", text: Binding(
                get: { layer.text },
                set: { v in store.updateSelected { $0.text = v } }),
                      axis: .vertical)
                .textFieldStyle(.roundedBorder)
            HStack {
                Text("Font size").foregroundColor(JETheme.textDim)
                Slider(value: Binding(
                    get: { layer.fontSize },
                    set: { v in store.updateSelected { $0.fontSize = v } }),
                       in: 24...320)
                    .tint(JETheme.accent)
                Text("\(Int(layer.fontSize))").font(.caption.monospacedDigit())
            }
            HStack {
                Text("Tracking").foregroundColor(JETheme.textDim)
                Slider(value: Binding(
                    get: { layer.letterSpacing },
                    set: { v in store.updateSelected { $0.letterSpacing = v } }),
                       in: -5...60)
                    .tint(JETheme.accent)
                Text("\(Int(layer.letterSpacing))").font(.caption.monospacedDigit())
            }
            HStack {
                Text("Stroke").foregroundColor(JETheme.textDim)
                Slider(value: Binding(
                    get: { layer.textStrokeWidth },
                    set: { v in store.updateSelected { $0.textStrokeWidth = v } }),
                       in: 0...16)
                    .tint(JETheme.accent)
                Text("\(Int(layer.textStrokeWidth))").font(.caption.monospacedDigit())
            }
            Toggle("Drop shadow", isOn: Binding(
                get: { layer.textShadow },
                set: { v in store.updateSelected { $0.textShadow = v } }))
                .foregroundColor(JETheme.textDim)
            HStack {
                Text("Font").foregroundColor(JETheme.textDim)
                Spacer()
                Picker("Font", selection: Binding(
                    get: { layer.fontName },
                    set: { v in store.updateSelected { $0.fontName = v } })) {
                    ForEach(["System Heavy", "System Bold", "System",
                             "Rounded Bold", "Serif Bold", "Monospaced Bold"],
                            id: \.self) { name in
                        Text(name).tag(name)
                    }
                }
                .pickerStyle(.menu)
            }
            Picker("Alignment", selection: Binding(
                get: { layer.textAlignment },
                set: { v in store.updateSelected { $0.textAlignment = v } })) {
                Text("Left").tag("left")
                Text("Center").tag("center")
                Text("Right").tag("right")
            }
            .pickerStyle(.segmented)
            HStack {
                Text("Text Animator").foregroundColor(JETheme.textDim)
                Spacer()
                Picker("Text Animator", selection: Binding(
                    get: { layer.textAnim },
                    set: { v in store.updateSelected { $0.textAnim = v } })) {
                    Text("None").tag("none")
                    Text("Typewriter").tag("typewriter")
                    Text("Rise per Character").tag("rise")
                    Text("Fade per Character").tag("fade")
                    Text("Bounce per Character").tag("bounce")
                }
                .pickerStyle(.menu)
            }
            ColorPicker("Text Color", selection: Binding(
                get: { Color(hex: layer.textColorHex) },
                set: { c in store.updateSelected { $0.textColorHex = c.hexString } }),
                        supportsOpacity: false)
        }
    }

    private func solidControls(_ layer: JELayer) -> some View {
        ColorPicker("Solid Color", selection: Binding(
            get: { Color(hex: layer.solidColorHex) },
            set: { c in store.updateSelected { $0.solidColorHex = c.hexString } }),
                    supportsOpacity: false)
    }

    private func clipControls(_ layer: JELayer) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Time Stretch / Speed").foregroundColor(JETheme.textDim)
                Slider(value: Binding(
                    get: { layer.speed },
                    set: { v in
                        store.updateSelected { l in
                            // Keep the same source range: duration scales with speed.
                            let sourceLen = l.duration * l.speed
                            let oldDuration = l.duration
                            l.speed = v
                            l.duration = max(0.1, sourceLen / v)
                            let factor = l.duration / max(oldDuration, 0.01)
                            for key in l.keyframes.keys {
                                l.keyframes[key] = l.keyframes[key]?.map { kf in
                                    var k = kf; k.time *= factor; return k
                                }
                            }
                        }
                    }), in: 0.1...4)
                    .tint(JETheme.accent)
                Text(String(format: "%.2gx", layer.speed))
                    .font(.caption.monospacedDigit())
            }
            HStack(spacing: 4) {
                ForEach([0.25, 0.5, 1.0, 2.0], id: \.self) { s in
                    Button(String(format: "%gx", s)) {
                        store.updateSelected { l in
                            let sourceLen = l.duration * l.speed
                            let oldDuration = l.duration
                            l.speed = s
                            l.duration = max(0.1, sourceLen / s)
                            let factor = l.duration / max(oldDuration, 0.01)
                            for key in l.keyframes.keys {
                                l.keyframes[key] = l.keyframes[key]?.map { kf in
                                    var k = kf; k.time *= factor; return k
                                }
                            }
                        }
                    }
                    .buttonStyle(.bordered)
                    .tint(layer.speed == s ? JETheme.accent : .gray)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Time Remapping (bake)").font(.caption).foregroundColor(JETheme.textDim)
                HStack(spacing: 8) {
                    Button("Reverse") { store.bakeSelected(mode: .reverse, label: "Reverse") }
                    Button("Ramp In") { store.bakeSelected(mode: .rampIn, label: "Ramp In") }
                    Button("Ramp Out") { store.bakeSelected(mode: .rampOut, label: "Ramp Out") }
                    Button("Freeze") { store.bakeSelected(mode: .freeze, label: "Freeze") }
                }
                .buttonStyle(.bordered)
                .font(.caption)
                .disabled(store.isBaking || layer.locked)
                if store.isBaking {
                    Text("Baking…").font(.caption).foregroundColor(JETheme.textDim)
                }
            }
            HStack {
                Toggle("Mute clip audio", isOn: Binding(
                    get: { layer.muted },
                    set: { v in store.updateSelected { $0.muted = v } }))
                    .tint(JETheme.accent)
            }
            HStack {
                Text("Volume").foregroundColor(JETheme.textDim)
                Slider(value: Binding(
                    get: { layer.volume },
                    set: { v in store.updateSelected { $0.volume = v } }),
                       in: 0...1)
                    .tint(JETheme.accent)
            }
            HStack {
                Text("Audio fade in").foregroundColor(JETheme.textDim)
                Slider(value: Binding(
                    get: { layer.audioFadeIn },
                    set: { v in store.updateSelected { $0.audioFadeIn = v } }),
                       in: 0...3)
                    .tint(JETheme.accent)
                Text(String(format: "%.1fs", layer.audioFadeIn))
                    .font(.caption.monospacedDigit())
            }
            HStack {
                Text("Audio fade out").foregroundColor(JETheme.textDim)
                Slider(value: Binding(
                    get: { layer.audioFadeOut },
                    set: { v in store.updateSelected { $0.audioFadeOut = v } }),
                       in: 0...3)
                    .tint(JETheme.accent)
                Text(String(format: "%.1fs", layer.audioFadeOut))
                    .font(.caption.monospacedDigit())
            }
            Divider().background(Color.white.opacity(0.12))
            VStack(alignment: .leading, spacing: 6) {
                Text("Time Remapping — velocity keyframes (bake)")
                    .font(.caption).foregroundColor(JETheme.textDim)
                Text("Add keyframes mapping clip time to source time, shape them, then bake. Speed between keyframes is your velocity ramp.")
                    .font(.caption2).foregroundColor(JETheme.textDim)
                HStack(spacing: 8) {
                    Button("Add Keyframe at Playhead") {
                        let local = min(max(store.playhead - layer.start, 0), layer.duration)
                        let src = TimeRemapMapping.sourceTime(
                            keyframes: layer.timeRemapKeyframes, local: local,
                            fallback: layer.trimStart + local * layer.speed)
                        store.updateSelected { l in
                            l.timeRemapKeyframes.removeAll { abs($0.time - local) < 0.02 }
                            l.timeRemapKeyframes.append(
                                JEKeyframe(time: local, value: src, easing: .easyEase))
                            l.timeRemapKeyframes.sort { $0.time < $1.time }
                        }
                    }
                    Button("Bake Time Remap") {
                        store.bakeSelected(mode: .custom, label: "Time Remap")
                    }
                    .disabled(store.isBaking || layer.locked
                              || layer.timeRemapKeyframes.count < 2)
                }
                .buttonStyle(.bordered)
                .font(.caption)
                ForEach(layer.timeRemapKeyframes) { kf in
                    HStack {
                        Text(String(format: "◆ %.2fs → source %.2fs (%.0f%% speed)",
                                    kf.time, kf.value,
                                    TimeRemapMapping.speed(
                                        keyframes: layer.timeRemapKeyframes,
                                        local: kf.time) * 100))
                            .font(.caption2.monospacedDigit())
                        Spacer()
                        Button(role: .destructive) {
                            store.updateSelected { l in
                                l.timeRemapKeyframes.removeAll { $0.id == kf.id }
                            }
                        } label: { Image(systemName: "trash").font(.caption2) }
                    }
                }
                if layer.timeRemapKeyframes.count >= 2 {
                    Button("Clear time-remap keyframes", role: .destructive) {
                        store.updateSelected { $0.timeRemapKeyframes = [] }
                    }
                    .font(.caption)
                }
            }
        }
    }

    private func propertyRow(_ layer: JELayer, _ p: TransformProperty) -> some View {
        let local = min(max(store.playhead - layer.start, 0), layer.duration)
        let value = layer.value(p, atLocalTime: local)
        let kfs = layer.keyframes[p.rawValue] ?? []
        let keyframed = !kfs.isEmpty
        return VStack(spacing: 4) {
            HStack(spacing: 8) {
                Button {
                    if collapsed.contains(p.rawValue) {
                        collapsed.remove(p.rawValue)
                    } else {
                        collapsed.insert(p.rawValue)
                    }
                } label: {
                    Image(systemName: collapsed.contains(p.rawValue)
                          ? "arrowtriangle.right.fill" : "arrowtriangle.down.fill")
                        .font(.system(size: 9))
                        .foregroundColor(JETheme.textDim)
                }
                Button {
                    store.toggleStopwatch(p)
                } label: {
                    Image(systemName: keyframed ? "stopwatch.fill" : "stopwatch")
                        .foregroundColor(keyframed ? .yellow : JETheme.textDim)
                }
                Text(p.label)
                    .font(.subheadline)
                    .lineLimit(1)
                    .frame(width: 96, alignment: .leading)
                Spacer()
                if keyframed {
                    Button {
                        if let data = try? JSONEncoder().encode(kfs),
                           let text = String(data: data, encoding: .utf8) {
                            UIPasteboard.general.string = text
                            store.statusMessage = "Keyframes copied"
                        }
                    } label: { Image(systemName: "doc.on.doc") }
                    Button { store.jumpToKeyframe(p, next: false) } label: {
                        Image(systemName: "chevron.left")
                    }
                    Button { store.addKeyframe(p) } label: {
                        Image(systemName: "diamond")
                    }
                    Button { store.jumpToKeyframe(p, next: true) } label: {
                        Image(systemName: "chevron.right")
                    }
                    if kfs.count >= 2 {
                        Button { graphProperty = p } label: {
                            Image(systemName: "chart.xyaxis.line")
                                .foregroundColor(JETheme.accent)
                        }
                    }
                }
                if !keyframed {
                    Button {
                        if let text = UIPasteboard.general.string,
                           let data = text.data(using: .utf8),
                           let pasted = try? JSONDecoder().decode([JEKeyframe].self, from: data),
                           !pasted.isEmpty {
                            store.updateSelected { l in
                                l.keyframes[p.rawValue] = pasted.map { kf in
                                    var k = kf; k.id = UUID(); return k
                                }
                            }
                            store.statusMessage = "Keyframes pasted"
                        } else {
                            store.statusMessage = "Clipboard has no copied keyframes"
                        }
                    } label: { Image(systemName: "doc.on.clipboard") }
                }
                Button {
                    numericText = String(format: "%.2f", value)
                    numericProperty = p
                } label: {
                    Text(String(format: p == .anchorX || p == .anchorY ? "%.2f" : "%.0f", value))
                        .font(.caption.monospacedDigit())
                        .frame(width: 44, alignment: .trailing)
                }
                .accessibilityLabel("Enter \(p.label) value")
            }
            if !collapsed.contains(p.rawValue) {
                Slider(value: Binding(
                    get: { value },
                    set: { store.setPropertyValue(p, $0) }),
                       in: p.range(compSize: store.project.compSize))
                    .tint(keyframed ? .yellow : JETheme.accent)
            }
            if keyframed {
                ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(kfs.sorted { $0.time < $1.time }) { kf in
                        Button {
                            store.playhead = layer.start + kf.time
                        } label: {
                            Text(String(format: "◆ %.2fs", kf.time))
                                .font(.caption2)
                                .padding(.horizontal, 6).padding(.vertical, 3)
                                .background(Color.yellow.opacity(0.18))
                                .clipShape(Capsule())
                        }
                        .contextMenu {
                            Button(role: .destructive) {
                                store.deleteKeyframe(p, id: kf.id)
                            } label: { Label("Delete keyframe", systemImage: "trash") }
                        }
                    }
                }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(JETheme.panel)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(JETheme.border, lineWidth: 1))
    }
}

extension TransformProperty: Identifiable {
    public var id: String { rawValue }
}

// MARK: - Graph editor

struct GraphEditorSheet: View {
    @EnvironmentObject var store: ProjectStore
    let property: TransformProperty
    @Environment(\.dismiss) private var dismiss
    @State private var segment: Int = 0
    @State private var graphMode: String = "easing"  // easing|value|speed

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                if let layer = store.selectedLayer,
                   let kfs = layer.keyframes[property.rawValue],
                   kfs.count >= 2 {
                    let sorted = kfs.sorted { $0.time < $1.time }
                    Picker("Segment", selection: $segment) {
                        ForEach(0..<(sorted.count - 1), id: \.self) { i in
                            Text("\(String(format: "%.2f", sorted[i].time))s → \(String(format: "%.2f", sorted[i + 1].time))s")
                                .tag(i)
                        }
                    }
                    .pickerStyle(.menu)

                    Picker("Graph", selection: $graphMode) {
                        Text("Easing").tag("easing")
                        Text("Value Graph").tag("value")
                        Text("Speed Graph").tag("speed")
                    }
                    .pickerStyle(.segmented)
                    let idx = min(segment, sorted.count - 2)
                    let kf = sorted[idx]
                    if graphMode == "easing" {
                        curveCanvas(kf: kf)
                    } else {
                        valueSpeedCanvas(sorted: sorted, speed: graphMode == "speed")
                    }
                    ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        presetButton("Linear", .linear, kf: kf)
                        presetButton("Easy Ease", .easyEase, kf: kf)
                        presetButton("Ease In", .easeIn, kf: kf)
                        presetButton("Ease Out", .easeOut, kf: kf)
                        presetButton("Hold", .hold, kf: kf)
                    }
                    }
                    Text("Drag the handles to shape the speed curve. Steep = fast, flat = slow — this is the graph editor move from the tutorials.")
                        .font(.caption)
                        .foregroundColor(JETheme.textDim)
                        .multilineTextAlignment(.center)
                } else {
                    Text("Add at least two keyframes first.")
                        .foregroundColor(JETheme.textDim)
                }
                Spacer()
            }
            .padding(18)
            .background(JETheme.background.ignoresSafeArea())
            .foregroundColor(.white)
            .navigationTitle("Graph Editor — \(property.label)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button("Done") { dismiss() }
            }
        }
        .preferredColorScheme(.dark)
    }

    /// Value graph (property over time) and speed graph (rate of change),
    /// the two views tutorials use after F9 Easy Ease.
    private func valueSpeedCanvas(sorted: [JEKeyframe], speed: Bool) -> some View {
        let size = CGSize(width: 300, height: 210)
        return Canvas { context, _ in
            context.fill(Path(CGRect(origin: .zero, size: size)),
                         with: .color(JETheme.panel))
            guard let layer = store.selectedLayer,
                  let first = sorted.first, let last = sorted.last,
                  last.time > first.time else { return }
            let span = last.time - first.time
            func x(_ t: Double) -> CGFloat {
                CGFloat((t - first.time) / span) * (size.width - 24) + 12
            }
            if speed {
                // Derivative sampled across the range, bars + line.
                var speeds: [(Double, Double)] = []
                let steps = 60
                for i in 0...steps {
                    let t = first.time + span * Double(i) / Double(steps)
                    let e = span / Double(steps) / 2
                    let a = layer.value(property, atLocalTime: max(first.time, t - e))
                    let b = layer.value(property, atLocalTime: min(last.time, t + e))
                    speeds.append((t, (b - a) / (2 * e)))
                }
                let maxAbs = max(0.001, speeds.map { abs($0.1) }.max() ?? 1)
                let midY = size.height / 2
                var zero = Path()
                zero.move(to: CGPoint(x: 8, y: midY))
                zero.addLine(to: CGPoint(x: size.width - 8, y: midY))
                context.stroke(zero, with: .color(.white.opacity(0.3)), lineWidth: 1)
                var line = Path()
                for (i, sample) in speeds.enumerated() {
                    let pt = CGPoint(x: x(sample.0),
                                     y: midY - CGFloat(sample.1 / maxAbs) * (size.height / 2 - 16))
                    if i == 0 { line.move(to: pt) } else { line.addLine(to: pt) }
                }
                context.stroke(line, with: .color(.orange), lineWidth: 2.5)
                context.draw(Text("Speed (units/sec), peak \(String(format: "%.0f", maxAbs))")
                                .font(.caption2).foregroundColor(JETheme.textDim),
                             at: CGPoint(x: 12, y: 12), anchor: .leading)
            } else {
                let values = sorted.map { $0.value }
                let lo = values.min() ?? 0
                let hi = values.max() ?? 1
                let range = max(0.001, hi - lo)
                func y(_ v: Double) -> CGFloat {
                    size.height - 16 - CGFloat((v - lo) / range) * (size.height - 32)
                }
                var line = Path()
                let steps = 80
                for i in 0...steps {
                    let t = first.time + span * Double(i) / Double(steps)
                    let pt = CGPoint(x: x(t),
                                     y: y(layer.value(property, atLocalTime: t)))
                    if i == 0 { line.move(to: pt) } else { line.addLine(to: pt) }
                }
                context.stroke(line, with: .color(JETheme.accent), lineWidth: 2.5)
                for kf in sorted {
                    let r = CGRect(x: x(kf.time) - 4, y: y(kf.value) - 4,
                                   width: 8, height: 8)
                    context.fill(Path(ellipseIn: r), with: .color(.yellow))
                }
                context.draw(Text("\(property.label): \(String(format: "%.0f", lo)) to \(String(format: "%.0f", hi))")
                                .font(.caption2).foregroundColor(JETheme.textDim),
                             at: CGPoint(x: 12, y: 12), anchor: .leading)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func presetButton(_ title: String, _ easing: JEEasing, kf: JEKeyframe) -> some View {
        Button(title) {
            store.setEasing(property, keyframeID: kf.id, easing: easing)
        }
        .buttonStyle(.bordered)
        .tint(kf.easing.kind == easing.kind ? JETheme.accent : .gray)
        .font(.caption)
    }

    private func curveCanvas(kf: JEKeyframe) -> some View {
        let size = CGSize(width: 300, height: 210)
        func point(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: x * size.width, y: (1 - y) * size.height)
        }
        return ZStack {
            RoundedRectangle(cornerRadius: 12).fill(JETheme.panel)
            Path { path in
                path.move(to: point(0, 0))
                path.addCurve(to: point(1, 1),
                              control1: point(kf.easing.c1x, kf.easing.c1y),
                              control2: point(kf.easing.c2x, kf.easing.c2y))
            }
            .stroke(JETheme.accent, lineWidth: 3)
            Path { path in
                path.move(to: point(0, 0))
                path.addLine(to: point(kf.easing.c1x, kf.easing.c1y))
                path.move(to: point(1, 1))
                path.addLine(to: point(kf.easing.c2x, kf.easing.c2y))
            }
            .stroke(Color.white.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
            handle(at: point(kf.easing.c1x, kf.easing.c1y)) { loc in
                var e = kf.easing
                e.kind = "custom"
                e.c1x = min(max(Double(loc.x / size.width), 0), 1)
                e.c1y = min(max(1 - Double(loc.y / size.height), -0.4), 1.4)
                store.setEasing(property, keyframeID: kf.id, easing: e)
            }
            handle(at: point(kf.easing.c2x, kf.easing.c2y)) { loc in
                var e = kf.easing
                e.kind = "custom"
                e.c2x = min(max(Double(loc.x / size.width), 0), 1)
                e.c2y = min(max(1 - Double(loc.y / size.height), -0.4), 1.4)
                store.setEasing(property, keyframeID: kf.id, easing: e)
            }
        }
        .frame(width: size.width, height: size.height)
        .coordinateSpace(name: "graphCanvas")
    }

    private func handle(at position: CGPoint,
                        onDrag: @escaping (CGPoint) -> Void) -> some View {
        Circle()
            .fill(.yellow)
            .frame(width: 26, height: 26)
            .overlay(Circle().stroke(Color.black.opacity(0.4), lineWidth: 2))
            .position(position)
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named("graphCanvas"))
                    .onChanged { value in onDrag(value.location) }
            )
    }
}

// MARK: - Effect Controls panel

struct EffectControlsPanel: View {
    @EnvironmentObject var store: ProjectStore

    var body: some View {
        if let layer = store.selectedLayer {
            VStack(spacing: 0) {
                PanelHeader(title: "Effect Controls", subtitle: layer.name)
                ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Image(systemName: layer.kind.icon).foregroundColor(JETheme.accent)
                        Text(layer.name).font(.headline)
                        Spacer()
                        Text("Effect Controls")
                            .font(.caption)
                            .foregroundColor(JETheme.textDim)
                    }
                    if layer.kind == .null {
                        Text("Null Objects carry transform/parenting only — effects, blend mode and masks don't render on them. Parent other layers to this null instead.")
                            .font(.caption)
                            .foregroundColor(JETheme.textDim)
                    } else {
                        blendAndMask(layer)
                    }
                    Divider().background(Color.white.opacity(0.15))
                    HStack {
                        Text("Effects").font(.headline)
                        Spacer()
                        presetsMenu(layer)
                        addEffectMenu
                    }
                    if layer.effects.isEmpty {
                        Text("No effects yet. Add Shake, Zoom Punch or Glow to start.")
                            .font(.subheadline)
                            .foregroundColor(JETheme.textDim)
                    }
                    ForEach(Array(layer.effects.enumerated()), id: \.element.id) { index, effect in
                        effectRow(layer, effect, index: index)
                    }
                }
                .padding(14)
                }
            }
            .background(JETheme.background)
        } else {
            EmptySelection().background(JETheme.background)
        }
    }

    private func presetsMenu(_ layer: JELayer) -> some View {
        Menu {
            Section("Built-in Presets") {
                ForEach(ProjectStore.builtinPresets) { preset in
                    Button(preset.name) { store.applyPreset(preset) }
                }
            }
            let saved = store.savedPresets()
            if !saved.isEmpty {
                Section("My Presets") {
                    ForEach(saved) { preset in
                        Button(preset.name) { store.applyPreset(preset) }
                    }
                }
            }
            Divider()
            Button {
                store.savePreset(name: "\(layer.name) Preset")
            } label: {
                Label("Save Effects as Preset", systemImage: "square.and.arrow.down")
            }
        } label: {
            Label("Presets", systemImage: "wand.and.stars")
                .font(.subheadline)
        }
    }

    private var addEffectMenu: some View {
        Menu {
            ForEach(EffectCatalog.categories, id: \.self) { category in
                Section(category) {
                    ForEach(EffectCatalog.all.filter { $0.category == category }) { spec in
                        Button(spec.name) { store.addEffect(type: spec.type) }
                    }
                }
            }
        } label: {
            Label("Add Effect", systemImage: "plus.circle.fill")
                .font(.subheadline.bold())
        }
    }

    private func blendAndMask(_ layer: JELayer) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Blend Mode").foregroundColor(JETheme.textDim)
                Spacer()
                Picker("Blend Mode", selection: Binding(
                    get: { layer.blendMode },
                    set: { v in store.updateSelected { $0.blendMode = v } })) {
                    ForEach(EffectCatalog.blendModes, id: \.self) { mode in
                        Text(EffectCatalog.blendModeLabel(mode)).tag(mode)
                    }
                }
                .pickerStyle(.menu)
            }
            HStack {
                Text("Track Matte").foregroundColor(JETheme.textDim)
                Spacer()
                Picker("Track Matte", selection: Binding(
                    get: { layer.matteMode },
                    set: { v in store.updateSelected { $0.matteMode = v } })) {
                    Text("None").tag("none")
                    Text("Alpha Matte").tag("alpha")
                    Text("Alpha Inverted").tag("alphaInvert")
                    Text("Luma Matte").tag("luma")
                    Text("Luma Inverted").tag("lumaInvert")
                }
                .pickerStyle(.menu)
            }
            if layer.matteMode != "none" {
                Text("Uses the layer above this one as the matte; that layer is consumed (hidden) like in AE.")
                    .font(.caption2).foregroundColor(JETheme.textDim)
            }
            Toggle("Mask", isOn: Binding(
                get: { layer.mask != nil },
                set: { on in store.updateSelected { $0.mask = on ? JEMask() : nil } }))
                .tint(JETheme.accent)
            if let mask = layer.mask {
                Picker("Shape", selection: Binding(
                    get: { mask.shape },
                    set: { v in store.updateSelected { $0.mask?.shape = v } })) {
                    Text("Ellipse").tag("ellipse")
                    Text("Rectangle").tag("rect")
                }
                .pickerStyle(.segmented)
                maskSlider("Mask X", value: mask.x, range: -0.5...1) { v in
                    store.updateSelected { $0.mask?.x = v }
                }
                maskSlider("Mask Y", value: mask.y, range: -0.5...1) { v in
                    store.updateSelected { $0.mask?.y = v }
                }
                maskSlider("Mask Width", value: mask.width, range: 0.05...1.5) { v in
                    store.updateSelected { $0.mask?.width = v }
                }
                maskSlider("Mask Height", value: mask.height, range: 0.05...1.5) { v in
                    store.updateSelected { $0.mask?.height = v }
                }
                maskSlider("Mask Expansion", value: mask.expansion, range: -100...100) { v in
                    store.updateSelected { $0.mask?.expansion = v }
                }
                maskSlider("Feather", value: mask.feather, range: 0...200) { v in
                    store.updateSelected { $0.mask?.feather = v }
                }
                maskSlider("Mask Opacity", value: mask.opacity, range: 0...100) { v in
                    store.updateSelected { $0.mask?.opacity = v }
                }
                Toggle("Invert mask", isOn: Binding(
                    get: { mask.invert },
                    set: { v in store.updateSelected { $0.mask?.invert = v } }))
                    .tint(JETheme.accent)
            }
        }
        .padding(10)
        .background(JETheme.panel)
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func maskSlider(_ title: String, value: Double,
                            range: ClosedRange<Double>,
                            set: @escaping (Double) -> Void) -> some View {
        HStack {
            Text(title).font(.subheadline).foregroundColor(JETheme.textDim)
                .frame(width: 110, alignment: .leading)
            Slider(value: Binding(get: { value }, set: set), in: range)
                .tint(JETheme.accent)
            Text(String(format: "%.2f", value))
                .font(.caption.monospacedDigit())
                .frame(width: 44, alignment: .trailing)
        }
    }

    private func effectRow(_ layer: JELayer, _ effect: JEEffect, index: Int) -> some View {
        let spec = EffectCatalog.spec(effect.type)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Toggle("", isOn: Binding(
                    get: { effect.enabled },
                    set: { v in
                        store.updateSelected { l in
                            if let i = l.effects.firstIndex(where: { $0.id == effect.id }) {
                                l.effects[i].enabled = v
                            }
                        }
                    }))
                    .labelsHidden()
                    .tint(JETheme.accent)
                VStack(alignment: .leading, spacing: 0) {
                    Text(spec?.name ?? effect.type).font(.subheadline.bold())
                    Text(spec?.category ?? "").font(.caption2).foregroundColor(JETheme.textDim)
                }
                Spacer()
                Button {
                    store.updateSelected { l in
                        guard index > 0 else { return }
                        l.effects.swapAt(index, index - 1)
                    }
                } label: { Image(systemName: "arrow.up") }
                .disabled(index == 0)
                Button {
                    store.updateSelected { l in
                        guard index < l.effects.count - 1 else { return }
                        l.effects.swapAt(index, index + 1)
                    }
                } label: { Image(systemName: "arrow.down") }
                .disabled(index >= layer.effects.count - 1)
                Button(role: .destructive) {
                    store.deleteEffect(effectID: effect.id)
                } label: { Image(systemName: "trash") }
            }
            if let spec {
                HStack {
                    Button {
                        store.toggleEffectStopwatch(effectID: effect.id, param: "intensity")
                    } label: {
                        Image(systemName: "stopwatch")
                            .foregroundColor(layer.keyframes[JELayer.effectKey(effect.id, "intensity")]?.isEmpty == false
                                             ? JETheme.accent2 : JETheme.textDim)
                    }
                    Button {
                        store.addEffectKeyframe(effectID: effect.id, param: "intensity")
                    } label: {
                        Image(systemName: "diamond")
                            .font(.caption2)
                            .foregroundColor(JETheme.textDim)
                    }
                    .accessibilityLabel("Add keyframe")
                    Text(spec.paramName).font(.caption).foregroundColor(JETheme.textDim)
                        .lineLimit(2)
                        .frame(width: 84, alignment: .leading)
                    Slider(value: Binding(
                        get: { layer.evaluatedEffect(effect, atLocalTime: min(max(store.playhead - layer.start, 0), layer.duration)).intensity },
                        set: { v in store.setEffectValue(effectID: effect.id, param: "intensity", v) }),
                        in: spec.paramRange)
                        .tint(JETheme.accent)
                    Text(String(format: "%.1f", layer.evaluatedEffect(effect, atLocalTime: min(max(store.playhead - layer.start, 0), layer.duration)).intensity))
                        .font(.caption.monospacedDigit())
                        .frame(width: 44, alignment: .trailing)
                }
                if let secondaryName = spec.secondaryName {
                    HStack {
                        Button {
                            store.toggleEffectStopwatch(effectID: effect.id, param: "secondary")
                        } label: {
                            Image(systemName: "stopwatch")
                                .foregroundColor(layer.keyframes[JELayer.effectKey(effect.id, "secondary")]?.isEmpty == false
                                                 ? JETheme.accent2 : JETheme.textDim)
                        }
                        Button {
                            store.addEffectKeyframe(effectID: effect.id, param: "secondary")
                        } label: {
                            Image(systemName: "diamond")
                                .font(.caption2)
                                .foregroundColor(JETheme.textDim)
                        }
                        .accessibilityLabel("Add keyframe")
                        Text(secondaryName).font(.caption).foregroundColor(JETheme.textDim)
                            .lineLimit(2)
                            .frame(width: 84, alignment: .leading)
                        Slider(value: Binding(
                            get: { layer.evaluatedEffect(effect, atLocalTime: min(max(store.playhead - layer.start, 0), layer.duration)).secondary },
                            set: { v in store.setEffectValue(effectID: effect.id, param: "secondary", v) }),
                            in: spec.secondaryRange)
                            .tint(JETheme.accent2)
                        Text(String(format: "%.1f", layer.evaluatedEffect(effect, atLocalTime: min(max(store.playhead - layer.start, 0), layer.duration)).secondary))
                            .font(.caption.monospacedDigit())
                            .frame(width: 44, alignment: .trailing)
                    }
                }
            }
        }
        .padding(10)
        .background(JETheme.panel)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .opacity(effect.enabled ? 1 : 0.5)
    }
}

// MARK: - Project panel

struct ProjectPanel: View {
    @EnvironmentObject var store: ProjectStore
    var onImportVideo: () -> Void
    var onImportFile: () -> Void
    @State private var bpm: String = "120"
    private var workAreaLabel: String {
        if let s = store.project.workStart, let e = store.project.workEnd {
            return String(format: "Export %.1fs – %.1fs", s, e)
        }
        return "Export: full composition"
    }
    @State private var confirmNew = false

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(title: "Project", subtitle: store.project.name)
            List {
            Section("Project") {
                TextField("Project name", text: $store.project.name)
                Picker("Composition Settings", selection: Binding(
                    get: { "\(store.project.width)x\(store.project.height)" },
                    set: { v in
                        let parts = v.split(separator: "x").compactMap { Int($0) }
                        if parts.count == 2 {
                            store.resizeComposition(width: parts[0], height: parts[1])
                        }
                    })) {
                    Text("1080 × 1920 (9:16)").tag("1080x1920")
                    Text("720 × 1280 (9:16)").tag("720x1280")
                    Text("1080 × 1080 (1:1)").tag("1080x1080")
                    Text("1920 × 1080 (16:9)").tag("1920x1080")
                }
                Picker("Frame rate", selection: $store.project.fps) {
                    Text("24 fps").tag(24)
                    Text("30 fps").tag(30)
                    Text("60 fps").tag(60)
                }
                Button { onImportVideo() } label: {
                    Label("Import Video from Photos", systemImage: "photo.on.rectangle")
                }
                Button { onImportFile() } label: {
                    Label("Import Video / Song from Files", systemImage: "folder")
                }
            }
            Section("Audio (Song)") {
                if let audio = store.project.audio {
                    HStack {
                        Image(systemName: "music.note").foregroundColor(JETheme.accent)
                        Text(audio.name).lineLimit(1)
                        Spacer()
                        Text(String(format: "%.1fs", audio.sourceDuration))
                            .foregroundColor(JETheme.textDim)
                    }
                    HStack {
                        Text("Volume")
                        Slider(value: Binding(
                            get: { store.project.audio?.volume ?? 1 },
                            set: { store.project.audio?.volume = $0 }), in: 0...1)
                            .tint(JETheme.accent)
                    }
                    HStack {
                        Text("Trim start")
                        Slider(value: Binding(
                            get: { store.project.audio?.trimStart ?? 0 },
                            set: { store.project.audio?.trimStart = $0 }),
                               in: 0...max(0.01, audio.sourceDuration - 0.5))
                            .tint(JETheme.accent)
                        Text(String(format: "%.1fs", audio.trimStart))
                            .font(.caption.monospacedDigit())
                    }
                    HStack {
                        Text("Fade in")
                        Slider(value: Binding(
                            get: { store.project.audio?.fadeIn ?? 0 },
                            set: { store.project.audio?.fadeIn = $0 }), in: 0...5)
                            .tint(JETheme.accent)
                        Text(String(format: "%.1fs", audio.fadeIn))
                            .font(.caption.monospacedDigit())
                    }
                    HStack {
                        Text("Fade out")
                        Slider(value: Binding(
                            get: { store.project.audio?.fadeOut ?? 0 },
                            set: { store.project.audio?.fadeOut = $0 }), in: 0...5)
                            .tint(JETheme.accent)
                        Text(String(format: "%.1fs", audio.fadeOut))
                            .font(.caption.monospacedDigit())
                    }
                    Button(role: .destructive) {
                        store.project.audio = nil
                    } label: { Label("Remove song", systemImage: "trash") }
                } else {
                    Text("No song yet — import one from Files.")
                        .foregroundColor(JETheme.textDim)
                }
            }
            Section("Beat Markers") {
                Button {
                    store.detectBeatsFromSong()
                } label: {
                    Label("Auto-Detect Beats from Song", systemImage: "waveform")
                }
                .disabled(store.project.audio == nil)
                HStack {
                    Text("\(store.project.beats.count) markers")
                    Spacer()
                    Button("Tap at playhead") { store.addBeatAtPlayhead() }
                }
                HStack {
                    TextField("BPM", text: $bpm)
                        .keyboardType(.decimalPad)
                        .frame(width: 80)
                    Button("Generate from BPM") {
                        if let value = Double(bpm), value > 0 {
                            store.generateBeats(bpm: value)
                            store.statusMessage = "Beat markers generated (replaced previous)"
                        } else {
                            store.statusMessage = "Enter a BPM number first"
                        }
                    }
                    Spacer()
                    Button("Clear", role: .destructive) { store.clearBeats() }
                }
            }
            Section("Markers & Work Area") {
                HStack {
                    Text("\(store.project.markers.count) markers")
                    Spacer()
                    Button("Add Marker") { store.addMarkerAtPlayhead() }
                    Button("Clear", role: .destructive) { store.clearMarkers() }
                }
                HStack {
                    Button("Work Start = Playhead") { store.setWorkAreaStart() }
                    Spacer()
                    Button("Work End = Playhead") { store.setWorkAreaEnd() }
                }
                .font(.caption)
                HStack {
                    Text(workAreaLabel).foregroundColor(JETheme.textDim)
                    Spacer()
                    Button("Clear Work Area", role: .destructive) {
                        store.clearWorkArea()
                    }
                    .font(.caption)
                }
            }
            Section("Layers (front first — drag to reorder)") {
                ForEach(store.project.layers) { layer in
                    Button {
                        store.selectedLayerID = layer.id
                    } label: {
                        HStack {
                            Image(systemName: layer.kind.icon)
                                .foregroundColor(store.selectedLayerID == layer.id
                                                 ? JETheme.accent : JETheme.textDim)
                            Text(layer.name).foregroundColor(.white)
                            Spacer()
                            Text(String(format: "%.1f–%.1fs", layer.start, layer.end))
                                .font(.caption)
                                .foregroundColor(JETheme.textDim)
                        }
                    }
                }
                .onMove { store.moveLayers(from: $0, to: $1) }
                .onDelete { offsets in
                    for i in offsets.sorted(by: >)
                    where store.project.layers.indices.contains(i) {
                        store.deleteLayer(store.project.layers[i].id)
                    }
                }
            }
            Section {
                Button(role: .destructive) { confirmNew = true } label: {
                    Label("New Project", systemImage: "doc.badge.plus")
                }
            }
            }
            .scrollContentBackground(.hidden)
        }
        .background(JETheme.background)
        .environment(\.editMode, .constant(.active))
        .confirmationDialog("Start a new project? Current project will be replaced.",
                            isPresented: $confirmNew, titleVisibility: .visible) {
            Button("New Project", role: .destructive) { store.newProject() }
            Button("Cancel", role: .cancel) {}
        }
    }
}

// MARK: - Export sheet

struct ExportView: View {
    @EnvironmentObject var store: ProjectStore
    @ObservedObject var exporter: Exporter
    @Environment(\.dismiss) private var dismiss
    @State private var showShare = false
    @State private var useHEVC = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                Image(systemName: "film.stack")
                    .font(.system(size: 44))
                    .foregroundColor(JETheme.accent)
                Text("\(store.project.name)\n\(store.project.width)×\(store.project.height) · \(store.project.fps)fps · \(String(format: "%.1f", store.project.duration))s")
                    .multilineTextAlignment(.center)
                    .foregroundColor(JETheme.textDim)
                Picker("Codec", selection: $useHEVC) {
                    Text("H.264").tag(false)
                    Text("HEVC (H.265)").tag(true)
                }
                .pickerStyle(.segmented)
                if exporter.isExporting {
                    ProgressView(value: exporter.progress)
                        .tint(JETheme.accent)
                    Text("Rendering \(Int(exporter.progress * 100))%")
                        .font(.caption.monospacedDigit())
                    Button("Cancel", role: .destructive) { exporter.cancel() }
                } else {
                    Button {
                        exporter.export(project: store.project,
                                        preset: useHEVC
                                            ? AVAssetExportPresetHEVCHighestQuality
                                            : AVAssetExportPresetHighestQuality) {
                            store.mediaURL($0)
                        }
                    } label: {
                        Label("Render Export", systemImage: "square.and.arrow.up.fill")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(JETheme.accent)
                }
                if exporter.exportedURL != nil && !exporter.isExporting {
                    Button {
                        exporter.saveToPhotos()
                    } label: {
                        Label("Save to Photos", systemImage: "photo.badge.arrow.down")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.bordered)
                    Button {
                        showShare = true
                    } label: {
                        Label("Share / Save to Files", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.bordered)
                }
                if !exporter.message.isEmpty {
                    Text(exporter.message)
                        .font(.subheadline)
                        .foregroundColor(JETheme.textDim)
                        .multilineTextAlignment(.center)
                }
                Spacer()
            }
            .padding(20)
            .background(JETheme.background.ignoresSafeArea())
            .foregroundColor(.white)
            .navigationTitle("Render Queue")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .sheet(isPresented: $showShare) {
                if let url = exporter.exportedURL {
                    ShareSheet(items: [url])
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

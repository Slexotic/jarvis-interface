import Foundation
import SwiftUI
import UIKit
import AVFoundation
import UniformTypeIdentifiers

// MARK: - Color helpers

extension Color {
    init(hex: String) {
        self = Color(uiColor: UIColor(hex: hex) ?? .white)
    }
    var hexString: String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard UIColor(self).getRed(&r, green: &g, blue: &b, alpha: &a) else {
            return "#FFFFFF"
        }
        // Round, don't truncate: 128/255*255 can land at 127.999
        // and drift the picked color down a step every round-trip.
        func byte(_ v: CGFloat) -> Int { Int(min(max(v.isFinite ? v : 0, 0), 1) * 255 + 0.5) }
        return String(format: "#%02X%02X%02X", UInt32(byte(r)), UInt32(byte(g)), UInt32(byte(b)))
    }
}

private struct EmptySelection: View {
    @EnvironmentObject var store: ProjectStore
    var body: some View {
        ScrollView {
        VStack(spacing: 10) {
            Image(systemName: "hand.tap").font(.title2).accessibilityHidden(true)
            Text(store.project.layers.isEmpty
                 ? "No layers yet — import in the Timeline, or add one:"
                 : "Select a layer in the Timeline")
                .foregroundColor(JETheme.textDim)
                .multilineTextAlignment(.center)
            if store.project.layers.isEmpty {
                Button("Import Clips in Project") {
                    store.panelRequest = "Project"
                    store.statusMessage = "Import a clip or song to start"
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(JETheme.accentDark)
                .accessibilityHint("Opens the Project panel")
                HStack(spacing: 8) {
                    Button("Text") { store.addTextLayer() }
                    Button("Adjustment") { store.addAdjustmentLayer() }
                    Button("Solid") { store.addSolidLayer() }
                    Button("Shape") { store.addShapeLayer() }
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .tint(JETheme.accent)
            }
            Button("Go to Timeline") { store.panelRequest = "Timeline" }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(JETheme.accentDark)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        }
    }
}

// MARK: - Transform panel

struct TransformPanel: View {
    /// Parent candidates excluding self/descendants, O(n) via ID map
    /// (was O(n^2 hops) per render at the 500-layer cap).
    private func parentCandidates(for layer: JELayer) -> [JELayer] {
        // Descendants of `layer` via one children-map BFS: true O(n)
        // (walking every candidate's ancestor chain was O(n^2) with a
        // fresh Set per candidate, on the playhead-tick render path).
        var children: [UUID: [UUID]] = [:]
        for l in store.project.layers {
            if let p = l.parentID { children[p, default: []].append(l.id) }
        }
        var descendants = Set<UUID>()
        var queue = children[layer.id] ?? []
        while let id = queue.popLast() {
            if descendants.insert(id).inserted {
                queue.append(contentsOf: children[id] ?? [])
            }
        }
        return store.project.layers.filter {
            $0.id != layer.id && !descendants.contains($0.id)
        }
    }

    /// Tagged keyframe clipboard: "AEKF1:<property>:<json>".
    /// Returns JSON only when the tag matches (or legacy untagged).
    static func keyframeClipboard(_ raw: String,
                                  for p: TransformProperty) -> String? {
        guard raw.hasPrefix("AEKF1:") else { return raw }
        let rest = raw.dropFirst("AEKF1:".count)
        guard let colon = rest.firstIndex(of: ":"),
              String(rest[..<colon]) == p.rawValue else { return nil }
        return String(rest[rest.index(after: colon)...])
    }

    @EnvironmentObject var store: ProjectStore
    @State private var graphProperty: TransformProperty? = nil
    /// Property whose keyframes were copied in-app this session
    /// (owned by ContentView so it survives panel switches: copy,
    /// pick another layer in Timeline, come back, paste). Reading
    /// UIPasteboard in body to detect a paste target would trigger
    /// the iOS paste-permission prompt on panel open, so the
    /// paste row keys off this instead (see propertyRow).
    @Binding var copiedKeyframeProperty: TransformProperty?
    @State private var collapsed: Set<String> = []
    @State private var numericProperty: TransformProperty? = nil
    @State private var numericText: String = ""
    @State private var showSpeedEntry = false
    @State private var speedText: String = ""
    @State private var modalLayerID: UUID?  // import landing must not retarget open modals
    @FocusState private var nameFocused: Bool

    var body: some View {
        if let layer = store.selectedLayer {
            VStack(spacing: 0) {
                PanelHeader(title: "Edit / Keyframe", subtitle: layer.name)
                ScrollView {
                VStack(alignment: .leading, spacing: 9) {
                    header(layer)
                    layerSwitches(layer)
                    if layer.locked {
                        Label("Layer is locked — unlock it to edit",
                              systemImage: "lock.fill")
                            .font(.caption)
                            .foregroundColor(.orange)
                    }
                    if !layer.enabled {
                        Label(layer.solo
                              ? "Layer is hidden — its Solo is inactive until you unhide it (eye switch)."
                              : "Layer is hidden — changes won't show until you unhide it (eye switch).",
                              systemImage: "eye.slash")
                            .font(.caption).foregroundColor(.orange)
                    } else if store.project.layers.contains(
                        where: { $0.solo && $0.enabled }) && !layer.solo {
                        Label("Another layer is soloed — this layer isn't rendering right now.",
                              systemImage: "person.crop.circle.badge.exclamationmark")
                            .font(.caption).foregroundColor(.orange)
                    }
                    if let idx = store.project.layers.firstIndex(where: { $0.id == layer.id }),
                       idx + 1 < store.project.layers.count,
                       store.project.layers[idx + 1].matteMode != "none" {
                        Label("This layer is consumed as the track matte for \(store.project.layers[idx + 1].name) — it doesn't render on its own.",
                              systemImage: "circle.lefthalf.filled")
                            .font(.caption).foregroundColor(.orange)
                    }
                    if layer.guideLayer {
                        Label("Guide Layer — shows in preview only, never in the export.",
                              systemImage: "ruler")
                            .font(.caption).foregroundColor(.cyan)
                    }
                    if store.playhead < layer.start
                        || store.playhead >= layer.start + layer.duration {
                        Label("Playhead is outside this layer — keyframes edit at its nearest edge.",
                              systemImage: "exclamationmark.circle")
                            .font(.caption).foregroundColor(.orange)
                    }
                    if layer.kind == .null
                        && !store.project.layers.contains(where: { $0.parentID == layer.id }) {
                        Label("Null Object: select each clip, then set its Parent (in Transform) to this Null to move them together.",
                              systemImage: "link")
                            .font(.caption).foregroundColor(JETheme.textDim)
                    }
                    Group {
                        if layer.kind == .text { textControls(layer) }
                        if layer.kind == .solid { solidControls(layer) }
                        if layer.kind == .shape { shapeControls(layer) }
                        if layer.kind == .video { clipControls(layer) }
                        Divider().background(Color.white.opacity(0.15))
                        if layer.keyframes.values.allSatisfy({ $0.isEmpty }) {
                            Text("Keyframes: tap a stopwatch, move the playhead, then change the value. Long-press a ◆ chip for easing (Easy Ease = F9).")
                                .font(.caption2).foregroundColor(JETheme.textDim)
                        } else {
                            Text("Long-press a ◆ chip for easing (Easy Ease = F9), move or delete.")
                                .font(.caption2).foregroundColor(JETheme.textDim)
                        }
                        HStack {
                            Text("Transform").font(.headline).accessibilityAddTraits(.isHeader)
                            Spacer()
                            Toggle(isOn: Binding(
                                get: { layer.linkScale },
                                set: { v in
                                    store.updateSelectedDiscrete { $0.linkScale = v }
                                    if v {
                                        // Sync now, not on next edit
                                        // (silent snap read as a jump).
                                        let local = min(max(store.playhead - layer.start, 0), layer.duration)
                                        store.setPropertyValue(.scaleY,
                                            layer.value(.scaleX, atLocalTime: local))
                                        store.statusMessage = "Scale linked — Y matched to X at playhead"
                                    }
                                })) {
                                Label("Link Scale", systemImage: "link")
                                    .font(.caption)
                            }
                            .toggleStyle(.button)
                            .tint(JETheme.accent)
                            .accessibilityLabel("Link Scale X and Y")
                        }
                        ForEach(TransformProperty.allCases, id: \.self) { p in
                            propertyRow(layer, p)
                        }
                    }
                    .disabled(layer.locked)
                    .opacity(layer.locked ? 0.45 : 1)
                }
                .padding(10)
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .background(JETheme.background)
            .sheet(item: $graphProperty) { p in
                GraphEditorSheet(property: p)
                    .environmentObject(store)
            }
            .onChange(of: store.selectedLayerID) { newID in
                if graphProperty != nil, modalLayerID != newID {
                    graphProperty = nil
                    store.statusMessage = "Selection changed — graph closed"
                }
            }
            .alert("Enter value", isPresented: Binding(
                get: { numericProperty != nil },
                set: { if !$0 { numericProperty = nil } })) {
                TextField("Value", text: $numericText)
                    .keyboardType(.numbersAndPunctuation)
                    .accessibilityLabel(numericProperty.map { "Enter \($0.label) value" } ?? "Enter value")
                Button("Set") {
                    if modalLayerID != store.selectedLayerID {
                        store.statusMessage = "Selection changed — value not applied"
                    } else if let p = numericProperty, let raw = Double(numericText.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")), raw.isFinite {
                        // Anchor entered in comp pixels, stored as fraction.
                        let scale = p == .anchorX ? Double(store.project.width)
                            : p == .anchorY ? Double(store.project.height) : 1
                        let v = raw / max(1, scale)
                        let r = p.range(compSize: store.project.compSize)
                        store.setPropertyValue(p, v)
                        if v < r.lowerBound || v > r.upperBound {
                            store.statusMessage =
                                "\(p.label) clamped to \(Int(r.lowerBound * scale))…\(Int(r.upperBound * scale))\(scale > 1 ? "px" : "")"
                        }
                    } else {
                        store.statusMessage = "That wasn't a number — value unchanged"
                    }
                    numericProperty = nil
                }
                Button("Cancel", role: .cancel) { numericProperty = nil }
            } message: {
                if let p = numericProperty {
                    let r = p.range(compSize: store.project.compSize)
                    let scale = p == .anchorX ? Double(store.project.width)
                        : p == .anchorY ? Double(store.project.height) : 1
                    Text("\(p.label) — range \(Int(r.lowerBound * scale)) to \(Int(r.upperBound * scale))\(scale > 1 ? "px" : "")")
                }
            }
            .alert("Enter speed", isPresented: $showSpeedEntry) {
                TextField("0.50 or 200%", text: $speedText)
                    .keyboardType(.numbersAndPunctuation)
                    .accessibilityLabel("Enter speed, for example 0.50 or 200 percent")
                Button("Set") {
                    if modalLayerID != store.selectedLayerID {
                        store.statusMessage = "Selection changed — speed not applied"
                    } else if let v = parseSpeedEntry(speedText) {
                        store.setSpeedSelected(min(max(v, 0.1), 4), discrete: true)
                        if v < 0.1 || v > 4 {
                            store.statusMessage = "Speed clamped to 0.10x…4.00x"
                        }
                    } else {
                        store.statusMessage = "That wasn't a speed — try 0.50 or 200%"
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Speed 0.10x–4.00x, or stretch percent like 200% for half speed.")
            }
        } else {
            EmptySelection().background(JETheme.background)
        }
    }

    private func header(_ layer: JELayer) -> some View {
        HStack {
            Image(systemName: layer.kind.icon).foregroundColor(JETheme.accent)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(layer.kind.label) layer")
            TextField("Layer name", text: Binding(
                get: { layer.name },
                set: { v in store.updateSelected { $0.name = String(v.prefix(200)) } }))
                .onSubmit {
                    if layer.name.trimmingCharacters(
                        in: .whitespacesAndNewlines).isEmpty {
                        store.updateSelected { $0.name = "Layer" }
                        store.statusMessage = "Layer name can't be empty"
                    }
                    store.flushUndoStep()
                }
                .accessibilityLabel("Layer name")
                .font(.headline)
                .disabled(layer.locked)
                .focused($nameFocused)
                .onChange(of: nameFocused) { focused in
                    // Scroll/tab dismiss skips onSubmit: blank name
                    // otherwise autosaves until relaunch sanitize.
                    if !focused, layer.name.trimmingCharacters(
                        in: .whitespacesAndNewlines).isEmpty {
                        store.updateSelected { $0.name = "Layer" }
                        store.statusMessage = "Layer name can't be empty"
                    }
                    if !focused { store.flushUndoStep() }
                }
            Image(systemName: layer.enabled ? "eye.fill" : "eye.slash")
                .foregroundColor(JETheme.textDim)
                .accessibilityHidden(true)
            Toggle("", isOn: Binding(
                get: { layer.enabled },
                set: { v in if v != layer.enabled { store.toggleEnabled(layer.id) } }))
                .labelsHidden()
                .tint(JETheme.accent)
                .accessibilityLabel("Layer visibility")
                .accessibilityValue(layer.enabled ? "Shown" : "Hidden")
                .accessibilityHint("Hiding also silences this layer's clip audio")
        }
    }

    private func layerSwitches(_ layer: JELayer) -> some View {
        VStack(alignment: .leading, spacing: 7) {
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
                    get: { layer.guideLayer },
                    set: { _ in store.toggleGuideLayer(layer.id) })) {
                    Label("Guide", systemImage: "ruler").font(.subheadline)
                }
                .toggleStyle(.button)
                .tint(.cyan)
                .accessibilityLabel("Guide Layer — shows in preview, never exported")
            }
            // Second row: four button toggles overflow 390pt in one
            // HStack. Shy lives here visibly (was long-press only,
            // while Hide Shy is a timeline toolbar button).
            HStack(spacing: 18) {
                Toggle(isOn: Binding(
                    get: { layer.shy },
                    set: { _ in store.toggleShy(layer.id) })) {
                    Label("Shy", systemImage: "eye.slash.circle").font(.subheadline)
                }
                .toggleStyle(.button)
                .tint(.purple)
                .accessibilityLabel("Shy Layer — Hide Shy in the timeline tucks it away")
                if layer.kind != .null && layer.kind != .adjustment {
                Toggle(isOn: Binding(
                    get: { layer.motionBlur },
                    set: { v in store.updateSelectedDiscrete { $0.motionBlur = v } })) {
                    Label("Motion Blur", systemImage: "wind").font(.subheadline)
                }
                .toggleStyle(.button)
                .tint(JETheme.accent)
                .disabled(layer.locked)
                .accessibilityHint("Blurs fast position movement; scale and rotation zooms are not blurred")
                }
            }
            if layer.motionBlur {
                Text("Motion Blur blurs fast Position movement (not Scale/Rotation zooms).")
                    .font(.caption2).foregroundColor(JETheme.textDim)
            }
            HStack(spacing: 10) {
                Text("Center").foregroundColor(JETheme.textDim)
                Button("Center in Comp") {
                    store.requestPause()  // atomic keyframe time
                    store.flushUndoStep()
                    store.setPropertyValue(.positionX, Double(store.project.width) / 2)
                    store.setPropertyValue(.positionY, Double(store.project.height) / 2)
                    let keyframed = !(layer.keyframes["positionX"]?.isEmpty ?? true)
                        || !(layer.keyframes["positionY"]?.isEmpty ?? true)
                    let outside = store.playhead < layer.start
                        || store.playhead >= layer.start + layer.duration
                    store.statusMessage = outside
                        ? "Center keyframe set at clip edge — move playhead inside the clip to see it"
                        : keyframed
                        ? "Centered at the playhead keyframe (Position is keyframed)"
                        : layer.parentID == nil
                        ? "Centered in composition"
                        : "Centered in parent space (layer is parented)"
                }
                .buttonStyle(.bordered).controlSize(.large).font(.caption)
                .disabled(layer.locked)
                Button("Center Anchor Point") {
                    store.requestPause()  // atomic keyframe time
                    // Compensate position so the layer does not jump
                    // (AE keeps it in place).
                    store.flushUndoStep()
                    let local = min(max(store.playhead - layer.start, 0), layer.duration)
                    let tr = layer.evaluatedTransform(atLocalTime: local)
                    let dx0 = (0.5 - tr.anchorX) * Double(store.project.width)
                        * tr.scaleX / 100
                    let dy0 = (0.5 - tr.anchorY) * Double(store.project.height)
                        * tr.scaleY / 100
                    // Compensation rotates with the layer, or a
                    // rotated layer jumps despite the status claim.
                    let rad = tr.rotation * Double.pi / 180
                    let dx = dx0 * cos(rad) - dy0 * sin(rad)
                    let dy = dx0 * sin(rad) + dy0 * cos(rad)
                    store.setPropertyValue(.anchorX, 0.5)
                    store.setPropertyValue(.anchorY, 0.5)
                    store.setPropertyValue(.positionX, tr.positionX + dx)
                    store.setPropertyValue(.positionY, tr.positionY + dy)
                    let kf = ["anchorX","anchorY","positionX","positionY"].contains {
                        !(layer.keyframes[$0]?.isEmpty ?? true) }
                    let out = store.playhead < layer.start
                        || store.playhead >= layer.start + layer.duration
                    store.statusMessage = out
                        ? "Anchor keyframes set at clip edge — move playhead inside the clip to see it"
                        : kf
                        ? "Anchor centered at the playhead keyframe (transform is keyframed — check other keyframes)"
                        : layer.parentID == nil
                        ? "Anchor point centered (layer kept in place)"
                        : "Anchor point centered (parented — check position)"
                }
                .buttonStyle(.bordered).controlSize(.large).font(.caption)
                .disabled(layer.locked)
            }
            if store.project.layers.contains(where: { $0.parentID == layer.id }) {
                Text("Children rotate/scale around the comp center — this layer's Anchor Point doesn't move their pivot here.")
                    .font(.caption2).foregroundColor(JETheme.textDim)
            }
            // Name counts once per render, not a full filter per
            // candidate (O(n^2) on the playhead-tick path).
            // reduce, not var+for: for-in needs buildArray, which
            // ViewBuilder lacks (verified compile error, cycle 1223).
            let nameCounts = store.project.layers.reduce(into: [String: Int]()) {
                $0[$1.name, default: 0] += 1
            }
            HStack {
                Text("Parent").foregroundColor(JETheme.textDim)
                Spacer()
                Picker("Parent", selection: Binding(
                    get: { layer.parentID },
                    set: { v in store.updateSelectedDiscrete { $0.parentID = v } })) {
                    Text("None").tag(UUID?.none)
                    ForEach(parentCandidates(for: layer)) { candidate in
                        Text((nameCounts[candidate.name] ?? 0) > 1
                             ? "\(candidate.name) (\(candidate.kind.label), \(String(format: "%.1fs", candidate.start)))"
                             : candidate.name)
                            .tag(UUID?.some(candidate.id))
                    }
                }
                .pickerStyle(.menu)
                .disabled(layer.locked)
            }
            HStack {
                Text("loopOut (expression)").foregroundColor(JETheme.textDim)
                Spacer()
                Picker("loopOut", selection: Binding(
                    get: { layer.loopMode },
                    set: { v in store.updateSelectedDiscrete { $0.loopMode = v } })) {
                    Text("Off").tag("none")
                    Text("loopOut(\"cycle\")").tag("cycle")
                    Text("loopOut(\"pingpong\")").tag("pingpong")
                }
                .pickerStyle(.menu)
                .disabled(layer.locked)
            }
            if layer.loopMode != "none" {
                let active = layer.keyframes.values.contains(where: { $0.count >= 2 })
                Text(active
                     ? "loopOut is looping each track with 2+ keyframes on this layer (transform + effects) after its last keyframe."
                     : "loopOut applies to every keyframed track on this layer (transform + effects); each needs 2+ keyframes and repeats after its last one.")
                    .font(.caption2)
                    .foregroundColor(active ? JETheme.textDim : .orange)
            }
        }
        .padding(10)
        .background(JETheme.panel)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(JETheme.border, lineWidth: 1))
    }

    private func shapeControls(_ layer: JELayer) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Picker("Shape", selection: Binding(
                get: { layer.shapeType },
                set: { v in store.updateSelectedDiscrete { $0.shapeType = v } })) {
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
                .disabled(layer.shapeStrokeWidth <= 0)
                .opacity(layer.shapeStrokeWidth <= 0 ? 0.4 : 1)
            if layer.shapeStrokeWidth <= 0 {
                Text("Stroke width is 0 — raise it to see the stroke color.")
                    .font(.caption2).foregroundColor(JETheme.textDim)
            }
            HStack {
                Text("Stroke width").foregroundColor(JETheme.textDim)
                Slider(value: Binding(
                    get: { layer.shapeStrokeWidth },
                    set: { v in store.updateSelected { $0.shapeStrokeWidth = v } }),
                       in: 0...max(60, layer.shapeStrokeWidth), onEditingChanged: { if !$0 { store.flushUndoStep() } })
                    .tint(JETheme.accent)
                    .accessibilityLabel("Shape stroke width")
                    .accessibilityValue("\(Int(layer.shapeStrokeWidth)) pixels")
                Text("\(Int(layer.shapeStrokeWidth))").font(.caption.monospacedDigit())
            }
        }
    }

    private func textControls(_ layer: JELayer) -> some View {
        // 10/10 ViewBuilder children — Group any new rows.
        VStack(alignment: .leading, spacing: 7) {
            TextField("Text", text: Binding(
                get: { layer.text },
                set: { v in store.updateSelected { $0.text = String(v.prefix(2000)) } }),
                      axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Text content")
                .toolbar {
                    ToolbarItemGroup(placement: .keyboard) {
                        Spacer()
                        Button("Done") {
                            store.flushUndoStep()
                            UIApplication.shared.sendAction(
                                #selector(UIResponder.resignFirstResponder),
                                to: nil, from: nil, for: nil)
                        }
                    }
                }
            HStack {
                Text("Font size").foregroundColor(JETheme.textDim)
                Slider(value: Binding(
                    get: { layer.fontSize },
                    set: { v in store.updateSelected { $0.fontSize = v } }),
                       in: 8...max(320, layer.fontSize), onEditingChanged: { if !$0 { store.flushUndoStep() } })
                    .tint(JETheme.accent)
                    .accessibilityLabel("Font size")
                    .accessibilityValue("\(Int(layer.fontSize)) points")
                Text("\(Int(layer.fontSize))").font(.caption.monospacedDigit())
            }
            HStack {
                Text("Tracking (letter spacing, px)").foregroundColor(JETheme.textDim)
                Slider(value: Binding(
                    get: { layer.letterSpacing },
                    set: { v in store.updateSelected { $0.letterSpacing = v } }),
                       in: min(-5, layer.letterSpacing)...max(60, layer.letterSpacing), onEditingChanged: { if !$0 { store.flushUndoStep() } })
                    .tint(JETheme.accent)
                    .accessibilityLabel("Letter spacing")
                    .accessibilityValue("\(Int(layer.letterSpacing)) pixels")
                Text("\(Int(layer.letterSpacing))").font(.caption.monospacedDigit())
            }
            HStack {
                Text("Stroke").foregroundColor(JETheme.textDim)
                Slider(value: Binding(
                    get: { layer.textStrokeWidth },
                    set: { v in store.updateSelected { $0.textStrokeWidth = v } }),
                       in: 0...max(16, layer.textStrokeWidth), onEditingChanged: { if !$0 { store.flushUndoStep() } })
                    .tint(JETheme.accent)
                    .accessibilityLabel("Text stroke width")
                    .accessibilityValue("\(Int(layer.textStrokeWidth)) pixels")
                Text("\(Int(layer.textStrokeWidth))").font(.caption.monospacedDigit())
            }
            if layer.textStrokeWidth > 0 {
                Text("Stroke is a dark outline — it fattens the letters like a bold edge.")
                    .font(.caption2).foregroundColor(JETheme.textDim)
            }
            Toggle("Drop shadow", isOn: Binding(
                get: { layer.textShadow },
                set: { v in store.updateSelectedDiscrete { $0.textShadow = v } }))
                .foregroundColor(JETheme.textDim)
            HStack {
                Text("Font").foregroundColor(JETheme.textDim)
                Spacer()
                Picker("Font", selection: Binding(
                    get: { layer.fontName },
                    set: { v in store.updateSelectedDiscrete { $0.fontName = v } })) {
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
                set: { v in store.updateSelectedDiscrete { $0.textAlignment = v } })) {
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
                    set: { v in
                        store.updateSelectedDiscrete { $0.textAnim = v }
                        // Animator runs over first 1.2s: parked past
                        // it, switching looks dead (cycle 1213).
                        if v != "none",
                           store.playhead > layer.start + min(1.2, layer.duration)
                            || store.playhead < layer.start {
                            store.playhead = layer.start
                            store.statusMessage = "Text Animator — playhead moved to layer start"
                        }
                    })) {
                    Text("None").tag("none")
                    Text("Typewriter").tag("typewriter")
                    Text("Rise per Character").tag("rise")
                    Text("Fade per Character").tag("fade")
                    Text("Bounce per Character").tag("bounce")
                }
                .pickerStyle(.menu)
            }
            Group {
            if layer.textAnim != "none" {
                Text(layer.text.contains("\n")
                     ? "Animator runs over the first \(String(format: "%.1f", min(1.2, layer.duration)))s — note: it lays text on one line, line breaks are ignored."
                     : "Animator runs over the first \(String(format: "%.1f", min(1.2, layer.duration)))s of the layer.")
                    .font(.caption2).foregroundColor(JETheme.textDim)
            }
            if layer.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("Text is empty — nothing renders until you type.")
                    .font(.caption2).foregroundColor(.orange)
            }
            ColorPicker("Text Color", selection: Binding(
                get: { Color(hex: layer.textColorHex) },
                set: { c in store.updateSelected { $0.textColorHex = c.hexString } }),
                        supportsOpacity: false)
            }
        }
    }

    private func solidControls(_ layer: JELayer) -> some View {
        ColorPicker("Solid Color", selection: Binding(
            get: { Color(hex: layer.solidColorHex) },
            set: { c in store.updateSelected { $0.solidColorHex = c.hexString } }),
                    supportsOpacity: false)
    }

    private func clipControls(_ layer: JELayer) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("Speed (Time Stretch)").foregroundColor(JETheme.textDim)
                Spacer()
                Button {
                    store.requestPause()
                    speedText = String(format: "%.10g", layer.speed)
                    modalLayerID = store.selectedLayerID
                    showSpeedEntry = true
                } label: {
                    Text(String(format: "%.2gx · %.0f%% stretch", layer.speed, 100 / max(layer.speed, 0.01)))
                        .font(.caption.monospacedDigit())
                        .frame(minHeight: 36).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(layer.locked)
                .accessibilityLabel("Enter speed value, currently \(String(format: "%.2f", layer.speed)) times")
            }
            Slider(value: Binding(
                get: { layer.speed },
                set: { v in store.setSpeedSelected(v) }), in: 0.1...4,
                   onEditingChanged: { editing in
                       if editing { store.requestPause() }
                       else { store.flushUndoStep() }
                   })
                .tint(JETheme.accent)
                .accessibilityLabel("Speed, Time Stretch")
                .accessibilityValue(String(format: "%.2g times, %.0f percent stretch", layer.speed, 100 / max(layer.speed, 0.01)))
            HStack(spacing: 4) {
                ForEach([0.25, 0.5, 1.0, 2.0], id: \.self) { s in
                    Button(String(format: "%gx", s)) {
                        store.requestPause()
                        store.setSpeedSelected(s, discrete: true)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .tint(layer.speed == s ? JETheme.accent : .white.opacity(0.75))
                    .accessibilityAddTraits(layer.speed == s ? .isSelected : [])
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Speed Curve / Velocity (bake)").font(.caption).foregroundColor(JETheme.textDim)
                Text("Bake renders a new clip — clip audio is dropped, Undo restores the original.")
                    .font(.caption2).foregroundColor(JETheme.textDim)
                // 2-col grid: horizontal scroll hid Freeze at 390pt.
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())],
                          spacing: 8) {
                    Button("Reverse") { store.bakeSelected(mode: .reverse, label: "Reverse") }
                    Button("Ramp In (slow→fast)") { store.bakeSelected(mode: .rampIn, label: "Ramp In") }
                    Button("Ramp Out (fast→slow)") { store.bakeSelected(mode: .rampOut, label: "Ramp Out") }
                    Button("Freeze First Frame") { store.bakeSelected(mode: .freeze, label: "Freeze First Frame") }
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .font(.caption)
                .disabled(store.isBaking || layer.locked)
                if store.isBaking {
                    HStack(spacing: 8) {
                        ProgressView(value: store.bakeProgress)
                            .tint(JETheme.accent)
                            .accessibilityLabel("Baking clip")
                            .accessibilityValue("\(percentValue(store.bakeProgress)) percent")
                        Text("\(percentValue(store.bakeProgress))%")
                            .font(.caption.monospacedDigit())
                            .foregroundColor(JETheme.textDim)
                        Button("Cancel") { store.cancelBake() }
                            .font(.caption)
                    }
                }
            }
            if layer.hasAudio == false {
                Text("This clip has no audio track — Mute, Audio Levels and fades won't change anything.")
                    .font(.caption2).foregroundColor(.orange)
            }
            HStack {
                Toggle("Mute clip audio", isOn: Binding(
                    get: { layer.muted },
                    set: { v in store.updateSelectedDiscrete { $0.muted = v } }))
                    .tint(JETheme.accent)
                    .disabled(layer.hasAudio == false)
                    .opacity(layer.hasAudio == false ? 0.4 : 1)
            }
            HStack {
                Text("Audio Levels (Volume)").foregroundColor(JETheme.textDim)
                Slider(value: Binding(
                    get: { layer.volume },
                    set: { v in store.updateSelected { $0.volume = v } }),
                       in: 0...1, onEditingChanged: { if !$0 { store.flushUndoStep() } })
                    .tint(JETheme.accent)
                    .disabled(layer.muted || layer.hasAudio == false)
                    .opacity(layer.muted || layer.hasAudio == false ? 0.4 : 1)
                    .accessibilityLabel("Clip audio levels")
                    .accessibilityValue(layer.volume <= 0.001 ? "minus infinity decibels" : String(format: "%.1f decibels", 20 * log10(layer.volume)))
                Text(layer.volume <= 0.001 ? "-inf dB"
                     : String(format: "%.1f dB", 20 * log10(layer.volume)))
                    .font(.caption.monospacedDigit())
                    .frame(width: 62, alignment: .trailing)
            }
            Group {
            Text("0.0 dB is full volume — levels only turn down, no boost past the original.")
                .font(.caption2).foregroundColor(JETheme.textDim)
            HStack {
                Text("Audio fade in").foregroundColor(JETheme.textDim)
                Slider(value: Binding(
                    get: { layer.audioFadeIn },
                    set: { v in store.updateSelected { $0.audioFadeIn = v } }),
                       in: 0...max(3, layer.audioFadeIn), onEditingChanged: { if !$0 { store.flushUndoStep() } })
                    .tint(JETheme.accent)
                    .accessibilityLabel("Clip audio fade in")
                    .accessibilityValue(String(format: "%.1f seconds", layer.audioFadeIn))
                    .disabled(layer.muted || layer.hasAudio == false)
                    .opacity(layer.muted || layer.hasAudio == false ? 0.4 : 1)
                Text(String(format: "%.1fs", layer.audioFadeIn))
                    .font(.caption.monospacedDigit())
            }
            HStack {
                Text("Audio fade out").foregroundColor(JETheme.textDim)
                Slider(value: Binding(
                    get: { layer.audioFadeOut },
                    set: { v in store.updateSelected { $0.audioFadeOut = v } }),
                       in: 0...max(3, layer.audioFadeOut), onEditingChanged: { if !$0 { store.flushUndoStep() } })
                    .tint(JETheme.accent)
                    .accessibilityLabel("Clip audio fade out")
                    .accessibilityValue(String(format: "%.1f seconds", layer.audioFadeOut))
                    .disabled(layer.muted || layer.hasAudio == false)
                    .opacity(layer.muted || layer.hasAudio == false ? 0.4 : 1)
                Text(String(format: "%.1fs", layer.audioFadeOut))
                    .font(.caption.monospacedDigit())
            }
            Divider().background(Color.white.opacity(0.12))
            VStack(alignment: .leading, spacing: 6) {
                Text("Time Remapping — velocity keyframes (bake)")
                    .font(.caption).foregroundColor(JETheme.textDim)
                Text("Add keyframes mapping clip time to source time, shape them, then bake. Speed between keyframes is your velocity ramp. Preview updates after Bake; Bake needs at least 2 keyframes. Outside the first/last keyframe the frame freezes. Baking flattens transparency and drops clip audio.")
                    .font(.caption2).foregroundColor(JETheme.textDim)
                HStack(spacing: 8) {
                    Button("Add Keyframe at Playhead") {
                        if layer.timeRemapKeyframes.count >= 500 {
                            store.statusMessage = "Time-remap keyframe limit reached (500)"
                            return
                        }
                        if store.playhead < layer.start
                            || store.playhead > layer.start + layer.duration {
                            store.statusMessage = "Playhead is outside the clip — keyframe added at its nearest edge"
                        }
                        let local = min(max(store.playhead - layer.start, 0), layer.duration)
                        let src = TimeRemapMapping.sourceTime(
                            keyframes: layer.timeRemapKeyframes, local: local,
                            fallback: layer.trimStart + local * layer.speed)
                        store.updateSelectedDiscrete { l in
                            l.timeRemapKeyframes.removeAll { abs($0.time - local) < 0.02 }
                            l.timeRemapKeyframes.append(
                                JEKeyframe(time: local, value: src, easing: .linear))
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
                .controlSize(.large)
                .font(.caption)
                ForEach(layer.timeRemapKeyframes) { kf in
                    HStack {
                        Text(String(format: "◆ %.2fs → source %.2fs (%.0f%% speed)",
                                    layer.start + kf.time, kf.value,
                                    TimeRemapMapping.speed(
                                        keyframes: layer.timeRemapKeyframes,
                                        local: kf.time) * 100))
                            .font(.caption2.monospacedDigit())
                        Spacer()
                        Button(role: .destructive) {
                            store.updateSelectedDiscrete { l in
                                l.timeRemapKeyframes.removeAll { $0.id == kf.id }
                            }
                            if !layer.locked {
                                store.statusMessage = "Time-remap keyframe deleted — Undo restores"
                            }
                        } label: { Image(systemName: "trash").font(.caption2)
                            .frame(minWidth: 40, minHeight: 40).contentShape(Rectangle()) }
                        .accessibilityLabel("Delete time-remap keyframe at \(String(format: "%.2f", layer.start + kf.time)) seconds")
                    }
                    HStack(spacing: 6) {
                        Text("Source").font(.caption2)
                            .foregroundColor(JETheme.textDim)
                        Slider(value: Binding(
                            get: { kf.value },
                            set: { v in store.updateSelected { l in
                                if let i = l.timeRemapKeyframes
                                    .firstIndex(where: { $0.id == kf.id }) {
                                    l.timeRemapKeyframes[i].value = v
                                }
                            } }),
                               in: 0...max(1, layer.sourceDuration, kf.value), onEditingChanged: { if !$0 { store.flushUndoStep() } })
                            .tint(JETheme.accent)
                            .accessibilityLabel("Source time at \(String(format: "%.2f", layer.start + kf.time)) seconds")
                            .accessibilityValue(String(format: "%.2f seconds", kf.value))
                    }
                }
                if layer.timeRemapKeyframes.count >= 2 {
                    Button("Clear time-remap keyframes", role: .destructive) {
                        store.updateSelectedDiscrete { $0.timeRemapKeyframes = [] }
                        if !layer.locked {
                            store.statusMessage = "Time-remap keyframes cleared — Undo restores"
                        }
                    }
                    .font(.caption)
                }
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
                        .frame(minWidth: 40, minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityLabel(collapsed.contains(p.rawValue)
                    ? "Expand \(p.label)" : "Collapse \(p.label)")
                Button {
                    store.toggleStopwatch(p)
                } label: {
                    Image(systemName: keyframed ? "stopwatch.fill" : "stopwatch")
                        .foregroundColor(keyframed ? .yellow : JETheme.textDim)
                        .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                .accessibilityLabel(keyframed
                    ? "Remove \(p.label) keyframing" : "Keyframe \(p.label)")
                .accessibilityValue(keyframed ? "Keyframed" : "Not keyframed")
                Text(p.label)
                    .font(.subheadline)
                    .lineLimit(2)
                    .minimumScaleFactor(0.75)
                    .frame(width: 118, alignment: .leading)
                Spacer(minLength: 0)
                Button {
                    numericText = p == .anchorX
                        ? String(format: "%.10g", value * Double(store.project.width))
                        : p == .anchorY
                            ? String(format: "%.10g", value * Double(store.project.height))
                            : String(format: "%.10g", value)
                    store.requestPause()
                    modalLayerID = store.selectedLayerID
                    numericProperty = p
                } label: {
                    // Anchor shown in comp pixels like AE tutorials
                    // (stored as a fraction internally).
                    Text(p == .anchorX
                         ? String(format: "%.0fpx", value * Double(store.project.width))
                         : p == .anchorY
                            ? String(format: "%.0fpx", value * Double(store.project.height))
                            : String(format: "%.0f", value))
                        .font(.caption.monospacedDigit())
                        .frame(width: 56, height: 44, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Enter \(p.label) value, currently \(p == .anchorX ? String(format: "%.0f pixels", value * Double(store.project.width)) : p == .anchorY ? String(format: "%.0f pixels", value * Double(store.project.height)) : String(format: "%.0f", value))")
            }
            // Icon row only when it has work: keyframed (copy/nav/
            // graph/paste) or this property's keyframes were just
            // copied in-app (paste target). Otherwise it was a
            // lone paste button eating 40pt per property.
            if !collapsed.contains(p.rawValue)
                && (keyframed || copiedKeyframeProperty == p) {
            HStack(spacing: 4) {
                Spacer()
                if keyframed {
                    Button {
                        if let data = try? JSONEncoder().encode(kfs),
                           let text = String(data: data, encoding: .utf8) {
                            UIPasteboard.general.string = "AEKF1:\(p.rawValue):" + text
                            copiedKeyframeProperty = p
                            store.statusMessage = "\(p.label) keyframes copied"
                        } else {
                            store.statusMessage = "Could not copy keyframes"
                        }
                    } label: { Image(systemName: "doc.on.doc")
                        .frame(minWidth: 40, minHeight: 40).contentShape(Rectangle()) }
                    .accessibilityLabel("Copy \(p.label) keyframes")
                    Button { store.jumpToKeyframe(p, next: false) } label: {
                        Image(systemName: "chevron.left")
                            .frame(minWidth: 40, minHeight: 40).contentShape(Rectangle())
                    }
                    .accessibilityLabel("Previous \(p.label) keyframe")
                    Button { store.addKeyframe(p) } label: {
                        Image(systemName: "diamond")
                            .frame(minWidth: 40, minHeight: 40).contentShape(Rectangle())
                    }
                    .accessibilityLabel("Add \(p.label) keyframe at playhead")
                    Button { store.jumpToKeyframe(p, next: true) } label: {
                        Image(systemName: "chevron.right")
                            .frame(minWidth: 40, minHeight: 40).contentShape(Rectangle())
                    }
                    .accessibilityLabel("Next \(p.label) keyframe")
                    if kfs.count >= 2 {
                        Button { modalLayerID = store.selectedLayerID; graphProperty = p } label: {
                            Image(systemName: "waveform.path.ecg")
                                .foregroundColor(JETheme.accent)
                                .frame(minWidth: 40, minHeight: 40).contentShape(Rectangle())
                        }
                        .accessibilityLabel("Open \(p.label) graph editor")
                    } else if kfs.count == 1 {
                        // Graph entry hint: the editor needs a
                        // second keyframe; say so instead of the
                        // graph button silently not existing yet.
                        HStack(spacing: 3) {
                            Image(systemName: "waveform.path.ecg")
                            Text("Graph: add 1 more ◆").font(.caption2)
                                .lineLimit(1).minimumScaleFactor(0.8)
                        }
                        .foregroundColor(JETheme.textDim)
                        .frame(minHeight: 40)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Graph editor needs 2 keyframes — add one more")
                    }
                }
                Button {
                    if let rawText0 = UIPasteboard.general.string,
                       let rawText = Optional(rawText0.hasPrefix("\u{FEFF}")
                           ? String(rawText0.dropFirst()) : rawText0),
                       rawText.utf8.count <= 2_000_000,
                       rawText.filter({ $0 == "{" }).count <= 1100,
                       let text = Self.keyframeClipboard(rawText, for: p),
                       let data = text.data(using: .utf8),
                       let pasted = try? JSONDecoder().decode([JEKeyframe].self, from: data),
                       !pasted.isEmpty {
                        let r = p.range(compSize: store.project.compSize)
                        var seenTimes: [Double] = []
                        let cleaned = Array(pasted
                                .compactMap { kf -> JEKeyframe? in
                                    guard kf.time.isFinite,
                                          kf.value.isFinite else { return nil }
                                    var k = kf; k.id = UUID()
                                    k.time = min(max(k.time, 0), layer.duration)
                                    k.value = min(max(k.value, r.lowerBound),
                                                  r.upperBound)
                                    k.easing.c1x = min(max(k.easing.c1x, 0), 1)
                                    k.easing.c2x = min(max(k.easing.c2x, 0), 1)
                                    k.easing.c1y = min(max(k.easing.c1y, -2), 3)
                                    k.easing.c2y = min(max(k.easing.c2y, -2), 3)
                                    if seenTimes.contains(
                                        where: { abs($0 - k.time) < 0.001 }) {
                                        return nil
                                    }
                                    seenTimes.append(k.time)
                                    return k
                                }.sorted { $0.time < $1.time }.prefix(500))
                        if cleaned.isEmpty {
                            store.statusMessage = "Clipboard keyframes were invalid — nothing pasted"
                        } else {
                            store.updateSelectedDiscrete { l in
                                l.keyframes[p.rawValue] = cleaned
                                // Linked Scale: paste mirrors to the
                                // other axis (fresh IDs) or it squashes.
                                if l.linkScale,
                                   p == .scaleX || p == .scaleY {
                                    let other: TransformProperty =
                                        p == .scaleX ? .scaleY : .scaleX
                                    l.keyframes[other.rawValue] =
                                        cleaned.map { kf in
                                            var k = kf; k.id = UUID()
                                            return k
                                        }
                                }
                            }
                            store.statusMessage = layer.locked ? "Layer is locked"
                                : cleaned.count < pasted.count
                                ? "Pasted \(cleaned.count) of \(pasted.count) keyframes (cap/duplicates dropped) — Undo restores"
                                : "Keyframes replaced — Undo restores"
                        }
                    } else {
                        let clip = UIPasteboard.general.string
                        if let clip, clip.count > 2_000_000 {
                            store.statusMessage = "Clipboard keyframes are too large to paste"
                        } else if let clip, clip.hasPrefix("AEKF1:"),
                                  Self.keyframeClipboard(clip, for: p) == nil {
                            store.statusMessage = "Those keyframes are for a different property — copy \(p.label) keyframes first"
                        } else if clip?.hasPrefix("AEKF1:") == true {
                            store.statusMessage = "Clipboard keyframes were damaged — copy them again"
                        } else {
                            store.statusMessage = "Clipboard has no copied keyframes"
                        }
                    }
                } label: { Image(systemName: "doc.on.clipboard")
                    .frame(minWidth: 40, minHeight: 40).contentShape(Rectangle()) }
                .accessibilityLabel("Paste \(p.label) keyframes")
            }
            }
            if !collapsed.contains(p.rawValue) {
                Slider(value: Binding(
                    get: { value },
                    set: { store.setPropertyValue(p, $0) }),
                       in: p.range(compSize: store.project.compSize),
                       onEditingChanged: { if $0 { store.requestPause() } else { store.flushUndoStep() } })
                    .tint(keyframed ? .yellow : JETheme.accent)
                    .accessibilityLabel(p.label)
                    .accessibilityValue(p == .anchorX
                        ? String(format: "%.0f pixels", value * Double(store.project.width))
                        : p == .anchorY
                        ? String(format: "%.0f pixels", value * Double(store.project.height))
                        : String(format: "%.0f", value))
                    .accessibilityAdjustableAction { direction in
                        store.requestPause()  // VO swipe must not spray
                        // keyframes at advancing playhead (cycle 1236)
                        let step: Double = (p == .anchorX || p == .anchorY)
                            ? 0.01 : 1
                        store.setPropertyValue(
                            p, value + (direction == .increment ? step : -step))
                    }
            }
            if keyframed && !collapsed.contains(p.rawValue) {
                ScrollView(.horizontal, showsIndicators: true) {
                LazyHStack(spacing: 6) {
                    ForEach(kfs.sorted { $0.time < $1.time }) { kf in
                        Button {
                            store.requestPause(); store.playhead = layer.start + kf.time
                        } label: {
                            Text(String(format: "◆ %.2fs %@", layer.start + kf.time,
                                        kf.easing.displayName))
                                .font(.caption2)
                                .padding(.horizontal, 8).padding(.vertical, 8)
                                .frame(minHeight: 44).contentShape(Rectangle())
                                .background(Color.yellow.opacity(0.18))
                                .clipShape(Capsule())
                        }
                        .accessibilityLabel("\(p.label) keyframe at \(String(format: "%.2f", layer.start + kf.time)) seconds, \(kf.easing.displayName)")
                        .accessibilityHint("Tap to go to keyframe. Long-press to move or delete")
                        .contextMenu {
                            Button(kf.easing.kind == "linear" ? "✓ Linear" : "Linear") { store.setEasing(p, keyframeID: kf.id, easing: .linear, discrete: true) }
                            Button(kf.easing.kind == "easyEase" ? "✓ Easy Ease (F9)" : "Easy Ease (F9)") { store.setEasing(p, keyframeID: kf.id, easing: .easyEase, discrete: true) }
                            Button(kf.easing.kind == "easeIn" ? "✓ Ease Out (slow start)" : "Ease Out (slow start)") { store.setEasing(p, keyframeID: kf.id, easing: .easeIn, discrete: true) }
                            Button(kf.easing.kind == "easeOut" ? "✓ Ease In (slow end)" : "Ease In (slow end)") { store.setEasing(p, keyframeID: kf.id, easing: .easeOut, discrete: true) }
                            Button(kf.easing.kind == "hold" ? "✓ Hold" : "Hold") { store.setEasing(p, keyframeID: kf.id, easing: .hold, discrete: true) }
                            Divider()
                            Button {
                                store.moveKeyframeToPlayhead(key: p.rawValue, id: kf.id)
                            } label: { Label("Move to playhead", systemImage: "arrow.left.and.right") }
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


// MARK: - Graph editor

struct GraphEditorSheet: View {
    @EnvironmentObject var store: ProjectStore
    let property: TransformProperty
    @Environment(\.dismiss) private var dismiss
    @State private var segment: Int = 0
    @State private var segmentSeeded = false
    @State private var graphMode: String = "easing"  // easing|value|speed

    var body: some View {
        NavigationStack {
          // ScrollView: fixed stack clipped presets/caption at
          // accessibility Dynamic Type sizes.
          ScrollView {
            VStack(spacing: 10) {
                if let layer = store.selectedLayer,
                   let kfs = layer.keyframes[property.rawValue],
                   kfs.count >= 2 {
                    let sorted = kfs.sorted { $0.time < $1.time }
                    // Open on the segment under the playhead, not
                    // segment 0 (presets silently edited segment 1).
                    Color.clear.frame(height: 0).onAppear {
                        guard !segmentSeeded else { return }
                        segmentSeeded = true
                        let local = store.playhead - layer.start
                        var idx = 0
                        for i in 0..<(sorted.count - 1) where local >= sorted[i].time {
                            idx = i
                        }
                        segment = min(idx, sorted.count - 2)
                    }
                    if graphMode == "easing" {
                    Picker("Segment", selection: $segment) {
                        ForEach(0..<(sorted.count - 1), id: \.self) { i in
                            Text("\(String(format: "%.2f", layer.start + sorted[i].time))s → \(String(format: "%.2f", layer.start + sorted[i + 1].time))s")
                                .tag(i)
                        }
                    }
                    .pickerStyle(.menu)
                    }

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
                    if graphMode == "easing" {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())],
                              spacing: 8) {
                        presetButton("Linear", .linear, kf: kf)
                        presetButton("Easy Ease (F9)", .easyEase, kf: kf)
                        presetButton("Ease Out — slow start (Ctrl+Shift+F9)", .easeIn, kf: kf)
                        presetButton("Ease In — slow end (Shift+F9)", .easeOut, kf: kf)
                        presetButton("Hold", .hold, kf: kf)
                    }
                    }
                    Text(graphMode == "easing"
                         ? "Drag the handles to shape the easing curve. Steep = fast, flat = slow — this is the Graph Editor (Shift+F3) move from the desktop tutorials."
                         : "Value/Speed graphs are for reading the curve — switch to Easing to drag handles.")
                        .font(.caption)
                        .foregroundColor(JETheme.textDim)
                        .multilineTextAlignment(.center)
                } else {
                    Text(store.selectedLayer == nil
                         ? "Select a layer first."
                         : (store.selectedLayer?.keyframes[property.rawValue]?.count ?? 0) == 1
                         ? "One \(property.label) keyframe so far — add a second at another time to shape the curve between them."
                         : "Add at least two \(property.label) keyframes first (stopwatch, move playhead, change value).")
                        .foregroundColor(JETheme.textDim)
                        .multilineTextAlignment(.center)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity)
          }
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

    /// Anchor stored as fraction; graph reads in comp pixels like
    /// the property row (0 to 1 read as broken).
    private var graphDisplayScale: Double {
        switch property {
        case .anchorX: return Double(store.project.width)
        case .anchorY: return Double(store.project.height)
        default: return 1
        }
    }
    private var graphUnit: String {
        (property == .anchorX || property == .anchorY) ? "px" : ""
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
                    let ta = max(first.time, t - e)
                    let tb = min(last.time, t + e)
                    let a = layer.value(property, atLocalTime: ta)
                    let b = layer.value(property, atLocalTime: tb)
                    speeds.append((t, (b - a) / max(tb - ta, 0.0001)))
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
                context.draw(Text("Speed (\(graphUnit.isEmpty ? "units" : graphUnit)/sec), peak \(String(format: "%.0f", maxAbs * graphDisplayScale))")
                                .font(.caption2).foregroundColor(JETheme.textDim),
                             at: CGPoint(x: 12, y: 12), anchor: .leading)
            } else {
                let values = sorted.map { $0.value }
                // Sample evaluated curve: easing overshoot goes past
                // keyframe values and must stay on-canvas/labelled.
                let sampled = (0...80).map {
                    layer.value(property, atLocalTime:
                        first.time + span * Double($0) / 80) }
                let lo = min(values.min() ?? 0, sampled.min() ?? 0)
                let hi = max(values.max() ?? 1, sampled.max() ?? 1)
                let range = max(0.001, hi - lo)
                func y(_ v: Double) -> CGFloat {
                    size.height - 16 - CGFloat((v - lo) / range) * (size.height - 32)
                }
                var line = Path()
                let steps = 80
                for i in 0...steps {
                    let t = first.time + span * Double(i) / Double(steps)
                    let pt = CGPoint(x: x(t), y: y(sampled[i]))
                    if i == 0 { line.move(to: pt) } else { line.addLine(to: pt) }
                }
                context.stroke(line, with: .color(JETheme.accent), lineWidth: 2.5)
                for kf in sorted {
                    let r = CGRect(x: x(kf.time) - 4, y: y(kf.value) - 4,
                                   width: 8, height: 8)
                    context.fill(Path(ellipseIn: r), with: .color(.yellow))
                }
                context.draw(Text("\(property.label): \(String(format: "%.0f", lo * graphDisplayScale)) to \(String(format: "%.0f", hi * graphDisplayScale))\(graphUnit)")
                                .font(.caption2).foregroundColor(JETheme.textDim),
                             at: CGPoint(x: 12, y: 12), anchor: .leading)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(graphSummary(sorted: sorted, speed: speed))
    }

    private func graphSummary(sorted: [JEKeyframe], speed: Bool) -> String {
        guard let first = sorted.first, let last = sorted.last else {
            return "Graph"
        }
        if speed {
            var peak = 0.0
            for i in 1..<sorted.count {
                let dt = sorted[i].time - sorted[i - 1].time
                if dt > 0 {
                    peak = max(peak, abs(sorted[i].value - sorted[i - 1].value) / dt)
                }
            }
            return "Speed graph for \(property.label), peak about \(Int((peak * graphDisplayScale).rounded())) \(graphUnit.isEmpty ? "units" : graphUnit) per second"
        }
        let values = sorted.map { $0.value }
        return "Value graph for \(property.label), from \(Int(((values.min() ?? 0) * graphDisplayScale).rounded())) to \(Int(((values.max() ?? 0) * graphDisplayScale).rounded()))\(graphUnit), \(sorted.count) keyframes"
    }

    private func presetButton(_ title: String, _ easing: JEEasing, kf: JEKeyframe) -> some View {
        Button(title) {
            store.setEasing(property, keyframeID: kf.id, easing: easing, discrete: true)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .tint(kf.easing.kind == easing.kind ? JETheme.accent : .white.opacity(0.75))
        .accessibilityAddTraits(kf.easing.kind == easing.kind ? [.isSelected] : [])
        .font(.caption)
    }

    private func curveCanvas(kf: JEKeyframe) -> some View {
        let size = CGSize(width: 300, height: 210)
        // Plot inset by half a handle (22pt): corner handles stay
        // fully inside the canvas instead of hanging over captions.
        // Y domain -0.4...1.4 (drag clamp range) mapped into the
        // inset so overshoot handles stay on-canvas and reachable;
        // pasted extremes (-2...3) clamp to the edge for display.
        func point(_ x: Double, _ y: Double) -> CGPoint {
            let cy = min(max(y, -0.4), 1.4)
            return CGPoint(x: 22 + CGFloat(x) * (size.width - 44),
                    y: 22 + CGFloat((1.4 - cy) / 1.8) * (size.height - 44))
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
            handle(at: point(kf.easing.c1x, kf.easing.c1y),
                   label: "Outgoing easing handle",
                   value: "x \(String(format: "%.2f", kf.easing.c1x)), y \(String(format: "%.2f", kf.easing.c1y))",
                   onAdjust: { delta in
                       var e = kf.easing
                       e.kind = "custom"
                       e.c1y = min(max(e.c1y + delta, -0.4), 1.4)
                       store.setEasing(property, keyframeID: kf.id, easing: e)
                   },
                   onAdjustX: { delta in
                       var e = kf.easing
                       e.kind = "custom"
                       e.c1x = min(max(e.c1x + delta, 0), 1)
                       store.setEasing(property, keyframeID: kf.id, easing: e)
                   }) { loc in
                var e = kf.easing
                e.kind = "custom"
                e.c1x = min(max(Double((loc.x - 22) / (size.width - 44)), 0), 1)
                e.c1y = min(max(1.4 - Double((loc.y - 22) / (size.height - 44)) * 1.8, -0.4), 1.4)
                store.setEasing(property, keyframeID: kf.id, easing: e)
            }
            handle(at: point(kf.easing.c2x, kf.easing.c2y),
                   label: "Incoming easing handle",
                   value: "x \(String(format: "%.2f", kf.easing.c2x)), y \(String(format: "%.2f", kf.easing.c2y))",
                   onAdjust: { delta in
                       var e = kf.easing
                       e.kind = "custom"
                       e.c2y = min(max(e.c2y + delta, -0.4), 1.4)
                       store.setEasing(property, keyframeID: kf.id, easing: e)
                   },
                   onAdjustX: { delta in
                       var e = kf.easing
                       e.kind = "custom"
                       e.c2x = min(max(e.c2x + delta, 0), 1)
                       store.setEasing(property, keyframeID: kf.id, easing: e)
                   }) { loc in
                var e = kf.easing
                e.kind = "custom"
                e.c2x = min(max(Double((loc.x - 22) / (size.width - 44)), 0), 1)
                e.c2y = min(max(1.4 - Double((loc.y - 22) / (size.height - 44)) * 1.8, -0.4), 1.4)
                store.setEasing(property, keyframeID: kf.id, easing: e)
            }
        }
        .frame(width: size.width, height: size.height)
        .coordinateSpace(name: "graphCanvas")
    }

    private func handle(at position: CGPoint, label: String, value: String,
                        onAdjust: @escaping (Double) -> Void,
                        onAdjustX: @escaping (Double) -> Void,
                        onDrag: @escaping (CGPoint) -> Void) -> some View {
        Circle()
            .fill(.yellow)
            .frame(width: 44, height: 44)
            .overlay(Circle().fill(.yellow).frame(width: 26, height: 26)
                .overlay(Circle().stroke(Color.black.opacity(0.4), lineWidth: 2)))
            .contentShape(Circle())
            .position(position)
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named("graphCanvas"))
                    .onChanged { value in onDrag(value.location) }
                    .onEnded { _ in store.flushUndoStep() }
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityValue(value)
            .accessibilityHint("Swipe up or down to shape the curve, or drag")
            .accessibilityAdjustableAction { direction in
                onAdjust(direction == .increment ? 0.05 : -0.05)
            }
            .accessibilityAction(named: "Move handle right") {
                onAdjustX(0.05)
            }
            .accessibilityAction(named: "Move handle left") {
                onAdjustX(-0.05)
            }
    }
}

// MARK: - Effect Controls panel

struct EffectControlsPanel: View {
    @EnvironmentObject var store: ProjectStore
    /// Set by the Timeline Blend/Matte/Mask signpost; consumed on
    /// appear so that arrival lands with the group expanded,
    /// while a plain tab tap still opens collapsed on effects.
    @Binding var expandBlendMask: Bool
    @State private var lutEffectID: UUID? = nil
    @State private var lutGeneration = UUID()  // latest import wins
    @State private var showLUTImporter = false
    @State private var showPresetName = false
    @State private var presetName = ""
    @State private var presetLayerID: UUID?
    @State private var presetToDelete: ProjectStore.EffectPreset? = nil
    @State private var effectSearch = ""
    @State private var showBlendMask = false
    @State private var numericEffectID: UUID? = nil
    @State private var numericEffectParam = "intensity"
    @State private var numericEffectLabel = ""
    @State private var numericEffectRange: ClosedRange<Double> = 0...100
    @State private var numericEffectText = ""

    var body: some View {
        if let layer = store.selectedLayer {
            VStack(spacing: 0) {
                PanelHeader(title: "Effects / Adjust", subtitle: layer.name)
                ScrollView {
                VStack(alignment: .leading, spacing: 9) {
                    HStack {
                        Image(systemName: layer.kind.icon).foregroundColor(JETheme.accent)
                            .accessibilityHidden(true)
                        Text(layer.name).font(.headline).lineLimit(2)
                        Spacer()
                        Text(layer.kind.label)
                            .font(.caption)
                            .foregroundColor(JETheme.textDim)
                    }
                    if !layer.enabled {
                        Label("Layer is hidden — effect changes won't show until you unhide it.",
                              systemImage: "eye.slash")
                            .font(.caption).foregroundColor(.orange)
                    } else if store.project.layers.contains(
                        where: { $0.solo && $0.enabled }) && !layer.solo {
                        Label("Another layer is soloed — this layer isn't rendering right now.",
                              systemImage: "person.crop.circle.badge.exclamationmark")
                            .font(.caption).foregroundColor(.orange)
                    }
                    if layer.kind != .null {
                    Toggle(isOn: Binding(
                        get: { layer.effectsEnabled },
                        set: { on in store.updateSelectedDiscrete { $0.effectsEnabled = on } })) {
                        Label("Effects (fx)", systemImage: "sparkles")
                            .font(.subheadline)
                    }
                    .tint(JETheme.accent)
                    .disabled(layer.locked)
                    if layer.effects.count > 1 {
                        Text("Shake/Wiggle/Zoom/Slide/Spin/Fade/Bounce always apply before pixel effects, wherever they sit in the stack.")
                            .font(.caption2).foregroundColor(JETheme.textDim)
                    }
                    if !layer.effectsEnabled && !layer.effects.isEmpty {
                        Text("fx is off — all effects on this layer are bypassed (settings kept).")
                            .font(.caption2).foregroundColor(.orange)
                    }
                    if layer.guideLayer {
                        Text("Guide Layer — shows in preview only, never in the export.")
                            .font(.caption2).foregroundColor(.cyan)
                    }
                    }
                    if let idx = store.project.layers.firstIndex(where: { $0.id == layer.id }),
                       idx + 1 < store.project.layers.count,
                       store.project.layers[idx + 1].matteMode != "none" {
                        Label("This layer is the track matte for \(store.project.layers[idx + 1].name) — its picture, transform, effects, masks and opacity shape the matte; only its blend mode and own matte are skipped.",
                              systemImage: "circle.lefthalf.filled")
                            .font(.caption).foregroundColor(.orange)
                    }
                    if store.playhead < layer.start
                        || store.playhead >= layer.start + layer.duration {
                        Label("Playhead is outside this layer — effect keyframes edit at its nearest edge.",
                              systemImage: "exclamationmark.circle")
                            .font(.caption).foregroundColor(.orange)
                    }
                    if layer.kind == .null {
                        Text("Null Objects carry transform/parenting only — effects, blend mode and masks don't render on them. Select a clip and set its Parent to this Null instead.")
                            .font(.caption)
                            .foregroundColor(JETheme.textDim)
                    } else {
                        // Collapsed by default: Effect Controls must
                        // open on effects, not Blend/Matte/Mask.
                        DisclosureGroup(isExpanded: $showBlendMask) {
                            blendAndMask(layer)
                        } label: {
                            // Collapsed group must still advertise an
                            // active blend/matte/mask, or a clipped
                            // layer looks unexplained.
                            let active = [
                                layer.blendMode != "normal"
                                    ? EffectCatalog.blendModeLabel(layer.blendMode) : nil,
                                layer.matteMode != "none" ? "Matte on" : nil,
                                layer.mask != nil && layer.masksEnabled ? "Mask on" : nil
                            ].compactMap { $0 }
                            Text(active.isEmpty
                                 ? "Blend Mode · Track Matte · Mask"
                                 : "Blend · Matte · Mask — \(active.joined(separator: ", "))")
                                .font(.subheadline.bold())
                                .foregroundColor(active.isEmpty ? .white : .orange)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .tint(JETheme.accent)
                    }
                    if layer.kind != .null {
                    Divider().background(Color.white.opacity(0.15))
                    HStack {
                        Text("Effects").font(.headline).accessibilityAddTraits(.isHeader)
                        Spacer()
                        presetsMenu(layer)
                        addEffectMenu
                    }
                    HStack(spacing: 6) {
                        TextField("Search effects (e.g. Turbulent Displace)",
                                  text: $effectSearch)
                            .textFieldStyle(.roundedBorder)
                            .autocorrectionDisabled()
                            .submitLabel(.search)
                            .onSubmit {
                                UIApplication.shared.sendAction(
                                    #selector(UIResponder.resignFirstResponder),
                                    to: nil, from: nil, for: nil)
                            }
                            .accessibilityLabel("Search effects")
                        if !effectSearch.isEmpty {
                            Button { effectSearch = "" } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .frame(minWidth: 44, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .accessibilityLabel("Clear effect search")
                        }
                    }
                    let query = effectSearch.trimmingCharacters(in: .whitespaces)
                    if !query.isEmpty {
                        let matches = EffectCatalog.all.filter {
                            EffectCatalog.matches($0, query: query)
                        }
                        if matches.isEmpty {
                            Text("No effects match \"\(effectSearch)\"")
                                .font(.caption2).foregroundColor(JETheme.textDim)
                        }
                        if matches.count > 12 {
                            Text("Showing 12 of \(matches.count) — keep typing to narrow")
                                .font(.caption2).foregroundColor(JETheme.textDim)
                        }
                        ForEach(matches.prefix(12), id: \.type) { spec in
                            Button {
                                store.addEffect(type: spec.type)
                                effectSearch = ""
                            } label: {
                                HStack {
                                    Image(systemName: "plus.circle")
                                    Text(spec.name)
                                    Spacer()
                                    Text(spec.category)
                                        .font(.caption2)
                                        .foregroundColor(JETheme.textDim)
                                }
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Add \(spec.name) effect")
                        }
                    }
                    if layer.effects.isEmpty {
                        Text(layer.kind == .adjustment
                             ? "Adjustment Layer with no effects does nothing — add an effect and it applies to everything below."
                             : "No effects yet. Add Shake, Zoom Punch or Glow to start.")
                            .font(.subheadline)
                            .foregroundColor(JETheme.textDim)
                    }
                    ForEach(Array(layer.effects.enumerated()), id: \.element.id) { index, effect in
                        effectRow(layer, effect, index: index)
                    }
                    }
                }
                .padding(10)
                .disabled(layer.locked)
                .opacity(layer.locked ? 0.45 : 1)
                }
                .scrollDismissesKeyboard(.interactively)
                if layer.locked {
                    Label("Layer is locked — unlock it in Transform to edit effects",
                          systemImage: "lock.fill")
                        .font(.caption)
                        .foregroundColor(.orange)
                        .padding(.vertical, 8)
                }
            }
            .background(JETheme.background)
            .onAppear {
                if expandBlendMask {
                    showBlendMask = true
                    expandBlendMask = false
                }
            }
            .fileImporter(isPresented: $showLUTImporter,
                          allowedContentTypes: [UTType(importedAs: "com.exotic.cube")],
                          allowsMultipleSelection: false) { result in
                if case .failure(let error) = result {
                    if (error as NSError).code != NSUserCancelledError {
                        store.statusMessage = "Could not import that .cube file"
                    }
                    return
                }
                guard case .success(let urls) = result, let url = urls.first,
                      let effectID = lutEffectID else { return }
                guard let target = store.selectedLayer, !target.locked,
                      target.effects.contains(where: { $0.id == effectID })
                else {
                    store.statusMessage = "LUT not imported — layer/effect changed or locked"
                    return
                }
                // Copy first (while security scope is held), then
                // validate off-main: parsing up to 16MB of .cube text
                // on the main thread froze the UI. An unparseable
                // .cube would silently render as identity forever.
                let scoped = url.startAccessingSecurityScopedResource()
                let lutSize = (try? FileManager.default
                    .attributesOfItem(atPath: url.path)[.size] as? Int) ?? nil
                let storedResult: Result<String, Error>? =
                    (lutSize ?? .max) <= 16_000_000
                    ? Result { try store.copyIntoMedia(url) } : nil
                if scoped { url.stopAccessingSecurityScopedResource() }
                guard case .success(let stored)? = storedResult else {
                    if lutSize == nil {
                        store.statusMessage = "That .cube file couldn't be read — not imported"
                    } else if (lutSize ?? 0) > 16_000_000 {
                        store.statusMessage = "That .cube file is over 16MB — not imported"
                    } else if case .failure(let e)? = storedResult {
                        store.statusMessage = "LUT copy failed: \(e.localizedDescription)"
                    }
                    return
                }
                let storedURL = store.mediaURL(stored)
                let displayName = url.lastPathComponent
                store.statusMessage = "Checking LUT…"
                let gen = UUID(); lutGeneration = gen
                DispatchQueue.global(qos: .userInitiated).async { [store] in
                    let raw = try? Data(contentsOf: storedURL)
                    let valid = raw.map {
                        CubeLUT.parse(EffectEngine.decodeCubeText($0)) != nil
                    } ?? false
                    DispatchQueue.main.async {
                        guard gen == lutGeneration else {
                            // Superseded by a newer import/remove.
                            try? FileManager.default.removeItem(at: storedURL)
                            return
                        }
                        guard valid else {
                            try? FileManager.default.removeItem(at: storedURL)
                            store.statusMessage = "That .cube file couldn't be read as a 3D LUT — not imported"
                            return
                        }
                        guard let target = store.selectedLayer, !target.locked,
                              target.effects.contains(where: { $0.id == effectID })
                        else {
                            try? FileManager.default.removeItem(at: storedURL)
                            store.statusMessage = "LUT not imported — layer/effect changed or locked"
                            return
                        }
                        if store.setEffectFile(effectID: effectID, fileName: stored) {
                            store.statusMessage = "LUT imported: \(displayName)"
                        } else {
                            try? FileManager.default.removeItem(at: storedURL)
                        }
                    }
                }
            }
            .alert("Enter value", isPresented: Binding(
                get: { numericEffectID != nil },
                set: { if !$0 { numericEffectID = nil } })) {
                TextField("Value", text: $numericEffectText)
                    .keyboardType(.numbersAndPunctuation)
                    .accessibilityLabel(numericEffectLabel)
                Button("Set") {
                    if let id = numericEffectID,
                       let raw = Double(numericEffectText.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")), raw.isFinite {
                        store.setEffectValue(effectID: id,
                                             param: numericEffectParam, raw)
                        if raw < numericEffectRange.lowerBound
                            || raw > numericEffectRange.upperBound {
                            store.statusMessage =
                                "\(numericEffectLabel) clamped to \(String(format: "%.4g", numericEffectRange.lowerBound))…\(String(format: "%.4g", numericEffectRange.upperBound))"
                        }
                    } else {
                        store.statusMessage = "That wasn't a number — value unchanged"
                    }
                    numericEffectID = nil
                }
                Button("Cancel", role: .cancel) { numericEffectID = nil }
            } message: {
                Text("\(numericEffectLabel) — range \(String(format: "%.4g", numericEffectRange.lowerBound)) to \(String(format: "%.4g", numericEffectRange.upperBound))")
            }
            .alert("Save Preset", isPresented: $showPresetName) {
                TextField("Preset name", text: $presetName)
                        .accessibilityLabel("Preset name")
                Button("Save") {
                    if presetLayerID != store.selectedLayerID {
                        store.statusMessage = "Selection changed — preset not saved"
                    } else {
                        let name = presetName.trimmingCharacters(
                            in: .whitespacesAndNewlines)
                        store.savePreset(name: name.isEmpty ? "My Preset" : name)
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Saves this layer's effects stack. Applying a preset replaces a layer's effects.")
            }
            .confirmationDialog(
                "Delete preset \"\(presetToDelete?.name ?? "")\"?",
                isPresented: Binding(
                    get: { presetToDelete != nil },
                    set: { if !$0 { presetToDelete = nil } }),
                titleVisibility: .visible) {
                Button("Delete Preset", role: .destructive) {
                    if let preset = presetToDelete {
                        store.deletePreset(preset)
                    }
                    presetToDelete = nil
                }
                Button("Cancel", role: .cancel) { presetToDelete = nil }
            } message: {
                Text("This can't be undone. Layers already using it keep their effects.")
            }
        } else {
            EmptySelection().background(JETheme.background)
        }
    }

    private func presetsMenu(_ layer: JELayer) -> some View {
        Menu {
            Section("Built-in Presets — applying replaces this layer's effects") {
                ForEach(ProjectStore.builtinPresets) { preset in
                    Button(preset.name) { store.applyPreset(preset) }
                        .accessibilityLabel("Apply preset \(preset.name), replaces effects")
                }
            }
            let saved = store.savedPresets()
            if !saved.isEmpty {
                Section("My Presets") {
                    ForEach(saved) { preset in
                        Button(preset.name) { store.applyPreset(preset) }
                            .accessibilityLabel("Apply preset \(preset.name), replaces effects")
                    }
                }
                Section("Delete Preset") {
                    ForEach(saved) { preset in
                        Button(role: .destructive) {
                            presetToDelete = preset
                        } label: {
                            Label(preset.name, systemImage: "trash")
                        }
                        .accessibilityLabel("Delete preset \(preset.name)")
                    }
                }
            }
            Divider()
            Button {
                presetName = "\(String(layer.name.prefix(53))) Preset"
                presetLayerID = layer.id
                showPresetName = true
            } label: {
                Label(layer.effects.isEmpty
                      ? "Save Effects as Preset (add an effect first)"
                      : "Save Effects as Preset",
                      systemImage: "square.and.arrow.down")
            }
            .disabled(layer.effects.isEmpty)
        } label: {
            Label("Presets", systemImage: "sparkles")
                .font(.subheadline)
                .frame(minHeight: 44).contentShape(Rectangle())
        }
    }

    private var addEffectMenu: some View {
        Menu {
            if effectSearch.trimmingCharacters(in: .whitespaces).isEmpty {
                ForEach(EffectCatalog.categories, id: \.self) { category in
                    Section(category) {
                        ForEach(EffectCatalog.all.filter { $0.category == category }) { spec in
                            Button(spec.name) { store.addEffect(type: spec.type) }
                        }
                    }
                }
            } else {
                let query = effectSearch.trimmingCharacters(in: .whitespaces)
                let matches = EffectCatalog.all.filter {
                    EffectCatalog.matches($0, query: query)
                }
                if matches.isEmpty {
                    Text("No effects match")
                }
                if matches.count > 12 {
                    Text("Showing 12 of \(matches.count) — keep typing")
                }
                ForEach(matches.prefix(12)) { spec in
                    Button("\(spec.name) — \(spec.category)") {
                        store.addEffect(type: spec.type)
                        effectSearch = ""
                    }
                }
            }
        } label: {
            Label("Add Effect", systemImage: "plus.circle.fill")
                .font(.subheadline.bold())
                .frame(minHeight: 44).contentShape(Rectangle())
        }
    }

    private func blendAndMask(_ layer: JELayer) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("Blend Mode").foregroundColor(JETheme.textDim)
                Spacer()
                Picker("Blend Mode", selection: Binding(
                    get: { layer.blendMode },
                    set: { v in store.updateSelectedDiscrete { $0.blendMode = v } })) {
                    ForEach(EffectCatalog.blendModes, id: \.self) { mode in
                        Text(EffectCatalog.blendModeLabel(mode)).tag(mode)
                    }
                }
                .pickerStyle(.menu)
            }
            if layer.blendMode != "normal"
                && store.project.layers.last?.id == layer.id {
                Text("Bottom layer: blend mode mixes with the black background, so Multiply/Darken can black out the frame.")
                    .font(.caption2).foregroundColor(.orange)
            }
            let layerIndex = store.project.layers.firstIndex { $0.id == layer.id }
            let matteSource = layerIndex.flatMap {
                $0 > 0 ? store.project.layers[$0 - 1] : nil
            }
            let matteUsable = layer.kind != .adjustment && matteSource != nil
                && matteSource?.kind != .null
                && matteSource?.kind != .adjustment
            HStack {
                Text("Track Matte").foregroundColor(JETheme.textDim)
                Spacer()
                Picker("Track Matte", selection: Binding(
                    get: { layer.matteMode },
                    set: { v in
                        // Consuming/revealing a locked source is an
                        // edit to that layer; guard like delete/move.
                        if v != layer.matteMode, matteSource?.locked == true {
                            store.statusMessage = "Matte source \(matteSource?.name ?? "") is locked — unlock it to change the matte"
                            return
                        }
                        store.updateSelectedDiscrete { $0.matteMode = v }
                    })) {
                    Text("None").tag("none")
                    Text("Alpha Matte").tag("alpha")
                    Text("Alpha Inverted Matte").tag("alphaInvert")
                    Text("Luma Matte").tag("luma")
                    Text("Luma Inverted Matte").tag("lumaInvert")
                }
                .pickerStyle(.menu)
                .disabled(!matteUsable && layer.matteMode == "none")
            }
            if !matteUsable {
                Text(layer.kind == .adjustment
                     ? "Track mattes don't apply to Adjustment Layers."
                     : matteSource == nil
                        ? "Move a layer above this one to use it as a track matte."
                        : "The layer above is a Null/Adjustment layer, so it can't be a matte source."
                          + (layer.matteMode != "none"
                             ? " The matte set on this layer is inactive until a usable layer is above it."
                             : ""))
                    .font(.caption2).foregroundColor(.orange)
            } else if layer.matteMode != "none", let matteSource {
                let anySoloM = store.project.layers.contains {
                    $0.solo && $0.enabled && !$0.guideLayer }
                Text(!matteSource.enabled
                     ? "Matte inactive: source \(matteSource.name) is hidden — no matte applied."
                     : matteSource.guideLayer
                        ? "Matte inactive in export: source \(matteSource.name) is a Guide Layer."
                        : anySoloM && !matteSource.solo
                            ? "Matte inactive: source \(matteSource.name) is soloed out."
                            : "Matte source: \(matteSource.name) (consumed/hidden, like in AE).")
                    .font(.caption2).foregroundColor(JETheme.textDim)
            }
            Toggle(layer.extraMasks.isEmpty ? "Mask" : "Masks", isOn: Binding(
                get: { layer.masksEnabled
                    && (layer.mask != nil || !layer.extraMasks.isEmpty) },
                set: { on in store.updateSelectedDiscrete {
                    $0.masksEnabled = on
                    if on && $0.mask == nil && $0.extraMasks.isEmpty {
                        $0.mask = JEMask()
                    }
                } }))
                .tint(JETheme.accent)
            if !layer.masksEnabled
                && (layer.mask != nil || !layer.extraMasks.isEmpty) {
                Text("Masks are off — edits below apply when you turn Mask back on.")
                    .font(.caption2).foregroundColor(.orange)
            }
            // Show controls whenever masks exist, even while off.
            // No mask yet: toggle above creates the first one —
            // showing Add Mask under an OFF toggle read as broken.
            if layer.mask != nil || !layer.extraMasks.isEmpty {
            Group {
            if let mask = layer.mask {
                HStack {
                    Text("Mask Shape").foregroundColor(JETheme.textDim)
                    Spacer()
                    Picker("Mask Shape", selection: Binding(
                        get: { mask.shape },
                        set: { v in store.updateSelectedDiscrete {
                            $0.mask?.shape = v
                            if v == "pen" && ($0.mask?.points.count ?? 0) < 3 {
                                $0.mask?.points = [
                                    MaskPoint(x: 0.5, y: 0.12),
                                    MaskPoint(x: 0.85, y: 0.4),
                                    MaskPoint(x: 0.72, y: 0.85),
                                    MaskPoint(x: 0.28, y: 0.85),
                                    MaskPoint(x: 0.15, y: 0.4)]
                            }
                        } })) {
                        Text("Ellipse").tag("ellipse")
                        Text("Rectangle").tag("rect")
                        Text("Triangle").tag("triangle")
                        Text("Diamond").tag("diamond")
                        Text("Pen (freeform)").tag("pen")
                    }
                    .pickerStyle(.menu)
                    Button(role: .destructive) {
                        store.flushUndoStep()
                        store.updateSelected {
                            // Promote Mask 2 so the rest survive.
                            $0.mask = $0.extraMasks.isEmpty
                                ? nil : $0.extraMasks.removeFirst()
                        }
                        if !layer.locked {
                            store.statusMessage = "Mask 1 deleted — Undo restores"
                        }
                    } label: { Image(systemName: "trash").frame(minWidth: 40, minHeight: 40).contentShape(Rectangle()) }
                    .accessibilityLabel("Delete mask 1")
                }
                // Say it before Mask 2 exists: AE defaults to Add
                // (union), here extra masks always intersect.
                Text("Extra masks intersect (not Add) — a pixel must pass every mask to show.")
                    .font(.caption2).foregroundColor(JETheme.textDim)
                if mask.shape == "pen" {
                    Text("Pen mask: \(mask.points.count) points. X: 0 = left, 1 = right. Y: 0 = top, 1 = bottom. Feather/expansion/invert/opacity also apply.")
                        .font(.caption2).foregroundColor(JETheme.textDim)
                    ForEach(Array(mask.points.enumerated()), id: \.offset) { pi, pt in
                        maskSlider("Point \(pi + 1) X", value: pt.x,
                                   range: -0.5...1.5) { v in
                            store.updateSelected {
                                if $0.mask?.points.indices.contains(pi) == true {
                                    $0.mask?.points[pi].x = v
                                }
                            }
                        }
                        maskSlider("Point \(pi + 1) Y", value: pt.y,
                                   range: -0.5...1.5) { v in
                            store.updateSelected {
                                if $0.mask?.points.indices.contains(pi) == true {
                                    $0.mask?.points[pi].y = v
                                }
                            }
                        }
                    }
                    HStack {
                        Button("Add Point") {
                            guard !layer.locked else {
                                store.statusMessage = "Layer is locked"; return
                            }
                            store.updateSelectedDiscrete {
                                guard var pts = $0.mask?.points,
                                      pts.count < 64,
                                      let first = pts.first,
                                      let last = pts.last else { return }
                                pts.append(MaskPoint(
                                    x: (first.x + last.x) / 2,
                                    y: (first.y + last.y) / 2))
                                $0.mask?.points = pts
                            }
                            store.statusMessage = "Mask 1: point \(mask.points.count + 1) added on the closing edge — move its X/Y sliders to shape the mask"
                        }
                        .disabled(mask.points.count >= 64 || mask.points.isEmpty)
                        .accessibilityLabel("Add point to mask 1")
                        Spacer()
                        Button("Remove Last Point", role: .destructive) {
                            store.updateSelectedDiscrete {
                                if ($0.mask?.points.count ?? 0) > 3 {
                                    $0.mask?.points.removeLast()
                                }
                            }
                        }
                        .disabled(mask.points.count <= 3)
                        .accessibilityLabel("Remove last point from mask 1")
                    }
                    .font(.subheadline)
                }
                if mask.shape != "pen" {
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
                }
                maskSlider("Mask Expansion", value: mask.expansion, range: -500...500) { v in
                    store.updateSelected { $0.mask?.expansion = v }
                }
                maskSlider("Mask Feather", value: mask.feather, range: 0...500) { v in
                    store.updateSelected { $0.mask?.feather = v }
                }
                maskSlider("Mask Opacity", value: mask.opacity, range: 0...100) { v in
                    store.updateSelected { $0.mask?.opacity = v }
                }
                Toggle("Invert mask", isOn: Binding(
                    get: { mask.invert },
                    set: { v in store.updateSelectedDiscrete { $0.mask?.invert = v } }))
                    .tint(JETheme.accent)
            }
            ForEach(Array(layer.extraMasks.enumerated()), id: \.element.id) { index, extra in
                HStack {
                    Text("Mask \(index + 2)").font(.subheadline.bold())
                    Picker("Mask \(index + 2) shape", selection: Binding(
                        get: { extra.shape },
                        set: { v in store.updateSelectedDiscrete {
                            if $0.extraMasks.indices.contains(index) {
                                $0.extraMasks[index].shape = v
                                if v == "pen"
                                    && $0.extraMasks[index].points.count < 3 {
                                    $0.extraMasks[index].points = [
                                        MaskPoint(x: 0.5, y: 0.12),
                                        MaskPoint(x: 0.85, y: 0.4),
                                        MaskPoint(x: 0.72, y: 0.85),
                                        MaskPoint(x: 0.28, y: 0.85),
                                        MaskPoint(x: 0.15, y: 0.4)]
                                }
                            }
                        } })) {
                        Text("Ellipse").tag("ellipse")
                        Text("Rectangle").tag("rect")
                        Text("Triangle").tag("triangle")
                        Text("Diamond").tag("diamond")
                        Text("Pen").tag("pen")
                    }
                    .pickerStyle(.menu)
                    Button(role: .destructive) {
                        store.updateSelectedDiscrete {
                            if $0.extraMasks.indices.contains(index) {
                                $0.extraMasks.remove(at: index)
                            }
                        }
                        if !layer.locked {
                            store.statusMessage = "Mask \(index + 2) deleted — Undo restores"
                        }
                    } label: { Image(systemName: "trash").frame(minWidth: 40, minHeight: 40).contentShape(Rectangle()) }
                    .accessibilityLabel("Delete mask \(index + 2)")
                }
                if extra.shape == "pen" {
                    Text("Pen mask: \(extra.points.count) points. X: 0 = left, 1 = right. Y: 0 = top, 1 = bottom.")
                        .font(.caption2).foregroundColor(JETheme.textDim)
                    ForEach(Array(extra.points.enumerated()), id: \.offset) { pi, pt in
                        maskSlider("Point \(pi + 1) X", value: pt.x,
                                   range: -0.5...1.5,
                                   voPrefix: "Mask \(index + 2)") { v in
                            store.updateSelected {
                                if $0.extraMasks.indices.contains(index),
                                   $0.extraMasks[index].points.indices.contains(pi) {
                                    $0.extraMasks[index].points[pi].x = v
                                }
                            }
                        }
                        maskSlider("Point \(pi + 1) Y", value: pt.y,
                                   range: -0.5...1.5,
                                   voPrefix: "Mask \(index + 2)") { v in
                            store.updateSelected {
                                if $0.extraMasks.indices.contains(index),
                                   $0.extraMasks[index].points.indices.contains(pi) {
                                    $0.extraMasks[index].points[pi].y = v
                                }
                            }
                        }
                    }
                    HStack {
                        Button("Add Point") {
                            guard !layer.locked else {
                                store.statusMessage = "Layer is locked"; return
                            }
                            store.updateSelectedDiscrete {
                                guard $0.extraMasks.indices.contains(index),
                                      $0.extraMasks[index].points.count < 64,
                                      let first = $0.extraMasks[index].points.first,
                                      let last = $0.extraMasks[index].points.last
                                else { return }
                                $0.extraMasks[index].points.append(MaskPoint(
                                    x: (first.x + last.x) / 2,
                                    y: (first.y + last.y) / 2))
                            }
                            store.statusMessage = "Mask \(index + 2): point \(extra.points.count + 1) added on the closing edge — move its X/Y sliders to shape the mask"
                        }
                        .disabled(extra.points.count >= 64 || extra.points.isEmpty)
                        .accessibilityLabel("Add point to mask \(index + 2)")
                        Spacer()
                        Button("Remove Last Point", role: .destructive) {
                            store.updateSelectedDiscrete {
                                if $0.extraMasks.indices.contains(index),
                                   $0.extraMasks[index].points.count > 3 {
                                    $0.extraMasks[index].points.removeLast()
                                }
                            }
                        }
                        .disabled(extra.points.count <= 3)
                        .accessibilityLabel("Remove last point from mask \(index + 2)")
                    }
                    .font(.subheadline)
                }
                if extra.shape != "pen" {
                maskSlider("Mask X", value: extra.x, range: -0.5...1, voPrefix: "Mask \(index + 2)") { v in
                    store.updateSelected {
                        if $0.extraMasks.indices.contains(index) {
                            $0.extraMasks[index].x = v
                        }
                    }
                }
                maskSlider("Mask Y", value: extra.y, range: -0.5...1, voPrefix: "Mask \(index + 2)") { v in
                    store.updateSelected {
                        if $0.extraMasks.indices.contains(index) {
                            $0.extraMasks[index].y = v
                        }
                    }
                }
                maskSlider("Mask Width", value: extra.width, range: 0.05...1.5, voPrefix: "Mask \(index + 2)") { v in
                    store.updateSelected {
                        if $0.extraMasks.indices.contains(index) {
                            $0.extraMasks[index].width = v
                        }
                    }
                }
                maskSlider("Mask Height", value: extra.height, range: 0.05...1.5, voPrefix: "Mask \(index + 2)") { v in
                    store.updateSelected {
                        if $0.extraMasks.indices.contains(index) {
                            $0.extraMasks[index].height = v
                        }
                    }
                }
                }
                maskSlider("Mask Expansion", value: extra.expansion, range: -500...500, voPrefix: "Mask \(index + 2)") { v in
                    store.updateSelected {
                        if $0.extraMasks.indices.contains(index) {
                            $0.extraMasks[index].expansion = v
                        }
                    }
                }
                maskSlider("Mask Feather", value: extra.feather, range: 0...500, voPrefix: "Mask \(index + 2)") { v in
                    store.updateSelected {
                        if $0.extraMasks.indices.contains(index) {
                            $0.extraMasks[index].feather = v
                        }
                    }
                }
                maskSlider("Mask Opacity", value: extra.opacity, range: 0...100, voPrefix: "Mask \(index + 2)") { v in
                    store.updateSelected {
                        if $0.extraMasks.indices.contains(index) {
                            $0.extraMasks[index].opacity = v
                        }
                    }
                }
                Toggle("Invert mask \(index + 2)", isOn: Binding(
                    get: { extra.invert },
                    set: { v in store.updateSelectedDiscrete {
                        if $0.extraMasks.indices.contains(index) {
                            $0.extraMasks[index].invert = v
                        }
                    } }))
                    .tint(JETheme.accent)
            }
            if layer.extraMasks.count >= 8 {
                Text("Mask limit reached (9 masks).")
                    .font(.caption2).foregroundColor(JETheme.textDim)
            }
            if layer.mask == nil || layer.extraMasks.count < 8 {
                Button {
                    guard !layer.locked else {
                        store.statusMessage = "Layer is locked"; return
                    }
                    let wasOff = !layer.masksEnabled
                        && (layer.mask != nil || !layer.extraMasks.isEmpty)
                    store.updateSelectedDiscrete {
                        if $0.mask == nil {
                            $0.mask = JEMask()
                        } else {
                            $0.extraMasks.append(JEMask())
                        }
                        $0.masksEnabled = true
                    }
                    if wasOff {
                        store.statusMessage = "Mask added — all masks turned back on"
                    }
                } label: {
                    Label("Add Mask", systemImage: "plus.circle")
                        .font(.subheadline)
                }
            }
            }
            }
        }
        .padding(10)
        .background(JETheme.panel)
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    /// Range-aware effect value format: sub-2 ranges keep 2 decimals
    /// (Decay 0.25 must not open as 0.2), large ranges read as ints.
    /// Prefill precision: rounded display format rewrote the
    /// value when Set was tapped with no edit.
    private func fxPrecise(_ v: Double, _ range: ClosedRange<Double>) -> String {
        String(format: "%.10g", v)
    }
    private func fxFormat(_ v: Double, _ range: ClosedRange<Double>) -> String {
        let span = range.upperBound - range.lowerBound
        if span <= 2 { return String(format: "%.2f", v) }
        if span >= 100 { return String(format: "%.0f", v) }
        return String(format: "%.1f", v)
    }

    private func maskSlider(_ title: String, value: Double,
                            range: ClosedRange<Double>,
                            voPrefix: String = "",
                            set: @escaping (Double) -> Void) -> some View {
        HStack {
            Text(title).font(.subheadline).foregroundColor(JETheme.textDim)
                .lineLimit(2).minimumScaleFactor(0.75)
                .frame(width: 118, alignment: .leading)
            Slider(value: Binding(get: { value }, set: set),
                   in: min(range.lowerBound, value)...max(range.upperBound, value), onEditingChanged: { if !$0 { store.flushUndoStep() } })
                .tint(JETheme.accent)
                .accessibilityLabel(voPrefix.isEmpty ? title : "\(voPrefix) \(title)")
                .accessibilityValue(String(format: "%.2f", value))
            Text(String(format: "%.2f", value))
                .font(.caption.monospacedDigit())
                .frame(width: 58, alignment: .trailing)
        }
    }

    @ViewBuilder
    private func effectKeyframeChips(_ layer: JELayer, _ effect: JEEffect,
                                     param: String, label: String) -> some View {
        let kfs = (layer.keyframes[JELayer.effectKey(effect.id, param)] ?? [])
            .sorted { $0.time < $1.time }
        if !kfs.isEmpty {
            ScrollView(.horizontal, showsIndicators: true) {
                LazyHStack(spacing: 6) {
                    ForEach(kfs) { kf in
                        Button {
                            store.requestPause(); store.playhead = layer.start + kf.time
                        } label: {
                            Text(String(format: "◆ %.2fs %@", layer.start + kf.time,
                                        kf.easing.displayName))
                                .font(.caption2)
                                .padding(.horizontal, 8).padding(.vertical, 6)
                                .frame(minHeight: 44).contentShape(Rectangle())
                                .background(Color.yellow.opacity(0.18))
                                .clipShape(Capsule())
                        }
                        .accessibilityLabel("Go to \(label) keyframe at \(String(format: "%.2f", layer.start + kf.time)) seconds")
                        .accessibilityHint("Long press for easing or delete")
                        .contextMenu {
                            Button(kf.easing.kind == "linear" ? "✓ Linear" : "Linear") {
                                store.setEffectKeyframeEasing(
                                    effectID: effect.id, param: param,
                                    id: kf.id, easing: .linear)
                            }
                            Button(kf.easing.kind == "easyEase" ? "✓ Easy Ease" : "Easy Ease") {
                                store.setEffectKeyframeEasing(
                                    effectID: effect.id, param: param,
                                    id: kf.id, easing: .easyEase)
                            }
                            Button(kf.easing.kind == "easeIn" ? "✓ Ease Out (slow start)" : "Ease Out (slow start)") {
                                store.setEffectKeyframeEasing(
                                    effectID: effect.id, param: param,
                                    id: kf.id, easing: .easeIn)
                            }
                            Button(kf.easing.kind == "easeOut" ? "✓ Ease In (slow end)" : "Ease In (slow end)") {
                                store.setEffectKeyframeEasing(
                                    effectID: effect.id, param: param,
                                    id: kf.id, easing: .easeOut)
                            }
                            Button(kf.easing.kind == "hold" ? "✓ Hold" : "Hold") {
                                store.setEffectKeyframeEasing(
                                    effectID: effect.id, param: param,
                                    id: kf.id, easing: .hold)
                            }
                            Button {
                                store.moveKeyframeToPlayhead(
                                    key: JELayer.effectKey(effect.id, param), id: kf.id)
                            } label: { Label("Move to playhead", systemImage: "arrow.left.and.right") }
                            Button(role: .destructive) {
                                store.deleteEffectKeyframe(
                                    effectID: effect.id, param: param, id: kf.id)
                            } label: {
                                Label("Delete keyframe", systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
    }

    private func effectRow(_ layer: JELayer, _ effect: JEEffect, index: Int) -> some View {
        let spec = EffectCatalog.spec(effect.type)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Toggle("", isOn: Binding(
                    get: { effect.enabled },
                    set: { v in
                        store.updateSelectedDiscrete { l in
                            if let i = l.effects.firstIndex(where: { $0.id == effect.id }) {
                                l.effects[i].enabled = v
                            }
                        }
                    }))
                    .labelsHidden()
                    .tint(JETheme.accent)
                    .accessibilityLabel("Effect \(index + 1) \(spec?.name ?? effect.type) enabled")
                VStack(alignment: .leading, spacing: 0) {
                    Text(spec?.name ?? effect.type).font(.subheadline.bold())
                        .lineLimit(2).truncationMode(.tail)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(spec?.category ?? "Unknown effect — kept for compatibility, not rendered")
                        .font(.caption2).foregroundColor(spec == nil ? .orange : JETheme.textDim)
                        .lineLimit(2).truncationMode(.tail)
                }
                Spacer()
                Button {
                    store.updateSelectedDiscrete { l in
                        // Reorder by ID: render-time index can be stale.
                        guard let i = l.effects.firstIndex(where: { $0.id == effect.id }),
                              i > 0 else { return }
                        l.effects.swapAt(i, i - 1)
                        store.statusMessage = "Effect \(i) of \(l.effects.count)"
                    }
                } label: { Image(systemName: "arrow.up")
                    .frame(minWidth: 40, minHeight: 40).contentShape(Rectangle()) }
                .disabled(index == 0 || layer.locked)
                .accessibilityLabel("Move effect \(index + 1) \(spec?.name ?? effect.type) up")
                Button {
                    store.updateSelectedDiscrete { l in
                        guard let i = l.effects.firstIndex(where: { $0.id == effect.id }),
                              i < l.effects.count - 1 else { return }
                        l.effects.swapAt(i, i + 1)
                        store.statusMessage = "Effect \(i + 2) of \(l.effects.count)"
                    }
                } label: { Image(systemName: "arrow.down")
                    .frame(minWidth: 40, minHeight: 40).contentShape(Rectangle()) }
                .disabled(index >= layer.effects.count - 1 || layer.locked)
                .accessibilityLabel("Move effect \(index + 1) \(spec?.name ?? effect.type) down")
                Button(role: .destructive) {
                    store.deleteEffect(effectID: effect.id)
                } label: { Image(systemName: "trash")
                    .frame(minWidth: 40, minHeight: 40).contentShape(Rectangle()) }
                .disabled(layer.locked)
                .accessibilityLabel("Delete effect \(index + 1) \(spec?.name ?? effect.type)")
            }
            if effect.type == "lutFile" {
                HStack {
                    Button {
                        lutEffectID = effect.id
                        showLUTImporter = true
                    } label: {
                        Label(effect.fileName == nil ? "Import .cube LUT" : "Replace .cube LUT",
                              systemImage: "folder")
                            .font(.subheadline)
                    }
                    .disabled(!effect.enabled)
                    .opacity(effect.enabled ? 1 : 0.45)
                    .accessibilityLabel("Effect \(index + 1) \(effect.fileName == nil ? "Import" : "Replace") .cube LUT")
                    if effect.fileName != nil {
                        let lutState = effect.fileName.map {
                            CompositionBuilder.lutParseable(url: store.mediaURL($0))
                        } ?? nil
                        Text(lutState == true ? "LUT loaded"
                             : lutState == false ? "LUT unreadable — replace it"
                             : "LUT missing — re-import it")
                            .font(.caption)
                            .foregroundColor(lutState == true
                                             ? JETheme.textDim : .orange)
                        Button("Remove", role: .destructive) {
                            lutGeneration = UUID()  // cancel pending check
                            store.flushUndoStep()
                            if store.setEffectFile(effectID: effect.id, fileName: nil) {
                                store.statusMessage = "LUT removed — Undo restores"
                            }
                        }
                        .font(.caption)
                        .accessibilityLabel("Remove LUT from effect \(index + 1)")
                    } else {
                        Text("Mix does nothing until a .cube is imported.")
                            .font(.caption2).foregroundColor(.orange)
                    }
                }
                Text("A .cube file is a 3D color LUT (from LUT packs). Mix blends it with the original colors.")
                    .font(.caption2).foregroundColor(JETheme.textDim)
            }
            if effect.type == "dip" {
                HStack {
                    Text("Dip to").font(.caption).foregroundColor(JETheme.textDim)
                    Spacer()
                    Picker("Effect \(index + 1) dip to", selection: Binding(
                        get: { layer.evaluatedEffect(
                            effect,
                            atLocalTime: min(max(store.playhead - layer.start, 0),
                                             layer.duration)).secondary >= 0.5 ? 1 : 0 },
                        set: { v in
                            store.flushUndoStep()
                            store.setEffectValue(
                                effectID: effect.id, param: "secondary", Double(v))
                            store.flushUndoStep()
                        })) {
                        Text("Black").tag(0)
                        Text("White").tag(1)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 160)
                }
                .disabled(!effect.enabled)
            }
            if effect.type == "lutPreset" {
                HStack {
                    Text("Preset").font(.caption).foregroundColor(JETheme.textDim)
                    Spacer()
                    Picker("Effect \(index + 1) LUT preset", selection: Binding(
                        get: { Int(layer.evaluatedEffect(
                            effect,
                            atLocalTime: min(max(store.playhead - layer.start, 0),
                                             layer.duration)).secondary.rounded()) },
                        set: { v in
                            store.flushUndoStep()
                            store.setEffectValue(
                                effectID: effect.id, param: "secondary", Double(v))
                            store.flushUndoStep()
                        })) {
                        Text("Teal & Orange").tag(0)
                        Text("Faded Film").tag(1)
                        Text("Vivid").tag(2)
                        Text("Cold").tag(3)
                    }
                    .pickerStyle(.menu)
                }
                .disabled(!effect.enabled)
            }
            if let spec {
                HStack {
                    Button {
                        store.toggleEffectStopwatch(effectID: effect.id, param: "intensity")
                    } label: {
                        Image(systemName: layer.keyframes[JELayer.effectKey(effect.id, "intensity")]?.isEmpty == false
                              ? "stopwatch.fill" : "stopwatch")
                            .foregroundColor(layer.keyframes[JELayer.effectKey(effect.id, "intensity")]?.isEmpty == false
                                             ? JETheme.accent2 : JETheme.textDim)
                            .frame(minWidth: 40, minHeight: 40).contentShape(Rectangle())
                    }
                    .accessibilityLabel(layer.keyframes[JELayer.effectKey(effect.id, "intensity")]?.isEmpty == false
                        ? "Remove effect \(index + 1) \(spec.name) \(spec.paramName) keyframing" : "Keyframe effect \(index + 1) \(spec.name) \(spec.paramName)")
                    .accessibilityValue(layer.keyframes[JELayer.effectKey(effect.id, "intensity")]?.isEmpty == false
                        ? "Keyframed" : "Not keyframed")
                    Button {
                        store.addEffectKeyframe(effectID: effect.id, param: "intensity")
                    } label: {
                        Image(systemName: "diamond")
                            .font(.caption2)
                            .foregroundColor(JETheme.textDim)
                            .frame(minWidth: 40, minHeight: 40).contentShape(Rectangle())
                    }
                    .accessibilityLabel("Add effect \(index + 1) \(spec.name) \(spec.paramName) keyframe at playhead")
                    Text(spec.paramName).font(.caption).foregroundColor(JETheme.textDim)
                        .lineLimit(2)
                        .frame(width: 84, alignment: .leading)
                    Slider(value: Binding(
                        get: { layer.evaluatedEffect(effect, atLocalTime: min(max(store.playhead - layer.start, 0), layer.duration)).intensity },
                        set: { v in store.setEffectValue(effectID: effect.id, param: "intensity", v) }),
                        in: spec.paramRange,
                        onEditingChanged: { if $0 { store.requestPause() } else { store.flushUndoStep() } })
                        .tint(JETheme.accent)
                        .accessibilityLabel("Effect \(index + 1) \(spec.name) \(spec.paramName)")
                        .accessibilityValue(fxFormat(layer.evaluatedEffect(effect, atLocalTime: min(max(store.playhead - layer.start, 0), layer.duration)).intensity, spec.paramRange))
                    Button {
                        store.requestPause()
                        numericEffectID = effect.id
                        numericEffectParam = "intensity"
                        numericEffectLabel = "Effect \(index + 1) \(spec.name) \(spec.paramName)"
                        numericEffectRange = spec.paramRange
                        numericEffectText = fxPrecise(layer.evaluatedEffect(effect, atLocalTime: min(max(store.playhead - layer.start, 0), layer.duration)).intensity, spec.paramRange)
                    } label: {
                        Text(fxFormat(layer.evaluatedEffect(effect, atLocalTime: min(max(store.playhead - layer.start, 0), layer.duration)).intensity, spec.paramRange))
                            .font(.caption.monospacedDigit())
                            .frame(minWidth: 40, minHeight: 36, alignment: .trailing)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Enter effect \(index + 1) \(spec.name) \(spec.paramName) value")
                    .accessibilityValue(fxFormat(layer.evaluatedEffect(effect, atLocalTime: min(max(store.playhead - layer.start, 0), layer.duration)).intensity, spec.paramRange))
                }
                .disabled(!effect.enabled)
                effectKeyframeChips(layer, effect, param: "intensity",
                                    label: "Effect \(index + 1) \(spec.name) \(spec.paramName)")
                    .disabled(!effect.enabled)
                if let secondaryName = spec.secondaryName, effect.type != "lutPreset", effect.type != "dip" {
                    HStack {
                        Button {
                            store.toggleEffectStopwatch(effectID: effect.id, param: "secondary")
                        } label: {
                            Image(systemName: layer.keyframes[JELayer.effectKey(effect.id, "secondary")]?.isEmpty == false
                                  ? "stopwatch.fill" : "stopwatch")
                                .foregroundColor(layer.keyframes[JELayer.effectKey(effect.id, "secondary")]?.isEmpty == false
                                                 ? JETheme.accent2 : JETheme.textDim)
                                .frame(minWidth: 40, minHeight: 40).contentShape(Rectangle())
                        }
                        .accessibilityLabel(layer.keyframes[JELayer.effectKey(effect.id, "secondary")]?.isEmpty == false
                        ? "Remove effect \(index + 1) \(spec.name) \(secondaryName) keyframing" : "Keyframe effect \(index + 1) \(spec.name) \(secondaryName)")
                    .accessibilityValue(layer.keyframes[JELayer.effectKey(effect.id, "secondary")]?.isEmpty == false
                        ? "Keyframed" : "Not keyframed")
                        Button {
                            store.addEffectKeyframe(effectID: effect.id, param: "secondary")
                        } label: {
                            Image(systemName: "diamond")
                                .font(.caption2)
                                .foregroundColor(JETheme.textDim)
                                .frame(minWidth: 40, minHeight: 40).contentShape(Rectangle())
                        }
                        .accessibilityLabel("Add effect \(index + 1) \(spec.name) \(secondaryName) keyframe at playhead")
                        Text(secondaryName).font(.caption).foregroundColor(JETheme.textDim)
                            .lineLimit(2)
                            .frame(width: 84, alignment: .leading)
                        if secondaryName.contains("Hue") {
                            // Tappable color well so hue sliders aren't
                            // blind (green screen = 120 degrees); picking
                            // a color sets the hue, slider stays for
                            // keyframed fine control.
                            let hueDeg = layer.evaluatedEffect(
                                effect, atLocalTime: min(max(store.playhead - layer.start, 0),
                                                         layer.duration)).secondary
                            ColorPicker("Pick \(secondaryName) color", selection: Binding(
                                get: { Color(hue: ((hueDeg.truncatingRemainder(dividingBy: 360)) + 360)
                                                .truncatingRemainder(dividingBy: 360) / 360,
                                            saturation: 0.85, brightness: 0.95) },
                                set: { c in
                                    var h: CGFloat = 0
                                    // Grayscale picks have no hue:
                                    // getHue returns false, keep old hue
                                    // instead of snapping to red (0).
                                    if UIColor(c).getHue(&h, saturation: nil,
                                                         brightness: nil, alpha: nil) {
                                        store.flushUndoStep()
                                        store.setEffectValue(effectID: effect.id,
                                                             param: "secondary",
                                                             Double(h) * 360)
                                        store.flushUndoStep()
                                    } else {
                                        store.statusMessage = "Gray has no hue — pick a color"
                                    }
                                }), supportsOpacity: false)
                                .labelsHidden()
                                .frame(width: 44, height: 44)
                                .accessibilityLabel("Pick \(secondaryName) color")
                        }
                        Slider(value: Binding(
                            get: { layer.evaluatedEffect(effect, atLocalTime: min(max(store.playhead - layer.start, 0), layer.duration)).secondary },
                            set: { v in store.setEffectValue(effectID: effect.id, param: "secondary", v) }),
                            in: spec.secondaryRange,
                            onEditingChanged: { if $0 { store.requestPause() } else { store.flushUndoStep() } })
                            .tint(JETheme.accent2)
                            .accessibilityLabel("Effect \(index + 1) \(spec.name) \(secondaryName)")
                            .accessibilityValue(fxFormat(layer.evaluatedEffect(effect, atLocalTime: min(max(store.playhead - layer.start, 0), layer.duration)).secondary, spec.secondaryRange))
                        Button {
                            store.requestPause()
                            numericEffectID = effect.id
                            numericEffectParam = "secondary"
                            numericEffectLabel = "Effect \(index + 1) \(spec.name) \(secondaryName)"
                            numericEffectRange = spec.secondaryRange
                            numericEffectText = fxPrecise(layer.evaluatedEffect(effect, atLocalTime: min(max(store.playhead - layer.start, 0), layer.duration)).secondary, spec.secondaryRange)
                        } label: {
                            Text(fxFormat(layer.evaluatedEffect(effect, atLocalTime: min(max(store.playhead - layer.start, 0), layer.duration)).secondary, spec.secondaryRange))
                                .font(.caption.monospacedDigit())
                                .frame(minWidth: 40, minHeight: 36, alignment: .trailing)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Enter effect \(index + 1) \(spec.name) \(secondaryName) value")
                        .accessibilityValue(fxFormat(layer.evaluatedEffect(effect, atLocalTime: min(max(store.playhead - layer.start, 0), layer.duration)).secondary, spec.secondaryRange))
                    }
                    .disabled(!effect.enabled)
                    effectKeyframeChips(layer, effect, param: "secondary",
                                        label: "Effect \(index + 1) \(spec.name) \(secondaryName)")
                        .disabled(!effect.enabled)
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
    @AppStorage("ae.bpm") private var bpm: String = "120"
    @FocusState private var bpmFocused: Bool
    @FocusState private var projectNameFocused: Bool
    private var workAreaLabel: String {
        // Match ExportView clamp/fallback: stale work area past a
        // shortened comp must not promise a range that won't export.
        if let s = store.project.workStart, let e = store.project.workEnd,
           s < store.project.duration - 0.05 {
            return String(format: "Export %.1fs – %.1fs",
                          max(s, 0), min(e, store.project.duration))
        }
        return "Export: full composition"
    }
    @State private var confirmNew = false
    @State private var editMode: EditMode = .inactive

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(title: "Project", subtitle: store.project.name)
            HStack {
                Spacer()
                if !store.project.layers.isEmpty || editMode == .active {
                    EditButton().font(.subheadline)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 4)
            List {
            Section("Composition Settings") {
                TextField("Project name", text: Binding(
                    get: { store.project.name },
                    set: { store.project.name = String($0.prefix(200)) }))
                        .onSubmit {
                            if store.project.name.trimmingCharacters(
                                in: .whitespacesAndNewlines).isEmpty {
                                store.project.name = "Untitled Edit"
                                store.statusMessage = "Project name can't be empty"
                            }
                            store.flushUndoStep()
                        }
                        .accessibilityLabel("Project name")
                        .focused($projectNameFocused)
                        .onChange(of: projectNameFocused) { focused in
                            if !focused, store.project.name
                                .trimmingCharacters(
                                    in: .whitespacesAndNewlines).isEmpty {
                                store.project.name = "Untitled Edit"
                                store.statusMessage = "Project name can't be empty"
                            }
                            if !focused { store.flushUndoStep() }
                        }
                Picker("Composition Size (Canvas Ratio)", selection: Binding(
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
                    if !["1080x1920", "720x1280", "1080x1080", "1920x1080"]
                        .contains("\(store.project.width)x\(store.project.height)") {
                        Text("\(store.project.width) × \(store.project.height) (current)")
                            .tag("\(store.project.width)x\(store.project.height)")
                    }
                }
                Picker("Frame rate", selection: Binding(
                    get: { store.project.fps },
                    set: { v in
                        store.flushUndoStep()
                        store.project.fps = [24, 30, 60].contains(v) ? v : 30
                    })) {
                    Text("24 fps").tag(24)
                    Text("30 fps").tag(30)
                    Text("60 fps").tag(60)
                    if ![24, 30, 60].contains(store.project.fps) {
                        Text("\(store.project.fps) fps (current)")
                            .tag(store.project.fps)
                    }
                }
                Toggle("Fixed composition duration", isOn: Binding(
                    get: { store.project.fixedDuration != nil },
                    set: { on in
                        store.flushUndoStep()
                        store.project.fixedDuration = on
                            ? min(max((store.project.duration * 2).rounded(.up) / 2, 0.5), 3600) : nil  // ceil: never cut tail
                    }))
                if store.project.fixedDuration != nil {
                    Stepper(value: Binding(
                        get: { store.project.fixedDuration
                            ?? store.project.duration },
                        set: { v in
                            store.flushUndoStep()
                            store.project.fixedDuration = min(max(v, 0.5), 3600)
                        }),
                            in: 0.5...3600, step: 0.5) {
                        Text(String(format: "Duration %.1fs",
                                    store.project.duration))
                    }
                    Text("Layers past the duration are cut off in preview/export, like AE Composition Settings.")
                        .font(.caption2).foregroundColor(JETheme.textDim)
                }
                Button { onImportVideo() } label: {
                    Label("Import Video / Image from Photos", systemImage: "photo.on.rectangle")
                }
                Button { onImportFile() } label: {
                    Label("Import Video / Song / Image from Files", systemImage: "folder")
                }
            }
            Section("Audio (Song)") {
                if let audio = store.project.audio {
                    HStack {
                        Image(systemName: "music.note").foregroundColor(JETheme.accent)
                        Text(audio.name).lineLimit(1)
                        Spacer()
                        Text(audio.trimStart + audio.trimEnd > 0.001
                             ? String(format: "%.1fs of %.1fs",
                                      max(0, audio.sourceDuration
                                          - audio.trimStart - audio.trimEnd),
                                      audio.sourceDuration)
                             : String(format: "%.1fs", audio.sourceDuration))
                            .foregroundColor(JETheme.textDim)
                    }
                    HStack {
                        Text("Audio Levels (Volume)")
                        Slider(value: Binding(
                            get: { store.project.audio?.volume ?? 1 },
                            set: { store.project.audio?.volume = $0 }), in: 0...1, onEditingChanged: { if !$0 { store.flushUndoStep() } })
                            .tint(JETheme.accent)
                            .accessibilityLabel("Song audio levels")
                    .accessibilityValue(audio.volume <= 0.001 ? "minus infinity decibels" : String(format: "%.1f decibels", 20 * log10(audio.volume)))
                        Text(audio.volume <= 0.001 ? "-inf dB"
                             : String(format: "%.1f dB",
                                      20 * log10(audio.volume)))
                            .font(.caption.monospacedDigit())
                            .frame(width: 62, alignment: .trailing)
                    }
                    HStack {
                        Text("Trim from start")
                        Slider(value: Binding(
                            get: { store.project.audio?.trimStart ?? 0 },
                            set: { store.project.audio?.trimStart = $0 }),
                               in: 0...max(0.01, audio.trimStart, audio.sourceDuration - audio.trimEnd - 0.5), onEditingChanged: { if !$0 { store.flushUndoStep() } })
                            .tint(JETheme.accent)
                    .accessibilityLabel("Song trim from start")
                    .accessibilityValue(String(format: "%.1f seconds trimmed from start", audio.trimStart))
                        Text(String(format: "%.1fs", audio.trimStart))
                            .font(.caption.monospacedDigit())
                    }
                    HStack {
                        Text("Trim from end")
                        Slider(value: Binding(
                            get: { store.project.audio?.trimEnd ?? 0 },
                            set: { store.project.audio?.trimEnd = $0 }),
                               in: 0...max(0.01, audio.trimEnd, audio.sourceDuration - audio.trimStart - 0.5), onEditingChanged: { if !$0 { store.flushUndoStep() } })
                            .tint(JETheme.accent)
                    .accessibilityLabel("Song trim from end")
                    .accessibilityValue(String(format: "%.1f seconds trimmed from end", audio.trimEnd))
                        Text(String(format: "%.1fs", audio.trimEnd))
                            .font(.caption.monospacedDigit())
                    }
                    HStack {
                        Text("Fade in")
                        Slider(value: Binding(
                            get: { store.project.audio?.fadeIn ?? 0 },
                            set: { store.project.audio?.fadeIn = $0 }), in: 0...max(5, audio.fadeIn), onEditingChanged: { if !$0 { store.flushUndoStep() } })
                            .tint(JETheme.accent)
                    .accessibilityLabel("Song fade in")
                    .accessibilityValue(String(format: "%.1f seconds", audio.fadeIn))
                        Text(String(format: "%.1fs", audio.fadeIn))
                            .font(.caption.monospacedDigit())
                    }
                    HStack {
                        Text("Fade out")
                        Slider(value: Binding(
                            get: { store.project.audio?.fadeOut ?? 0 },
                            set: { store.project.audio?.fadeOut = $0 }), in: 0...max(5, audio.fadeOut), onEditingChanged: { if !$0 { store.flushUndoStep() } })
                            .tint(JETheme.accent)
                    .accessibilityLabel("Song fade out")
                    .accessibilityValue(String(format: "%.1f seconds", audio.fadeOut))
                        Text(String(format: "%.1fs", audio.fadeOut))
                            .font(.caption.monospacedDigit())
                    }
                    if audio.start >= store.project.duration {
                        Text("Song starts past the composition end — not heard. Move it earlier in the Timeline.")
                            .font(.caption2).foregroundColor(.orange)
                    } else if audio.volume <= 0 {
                        Text("Song volume is 0 — trim/fades won't be heard until you raise Audio Levels.")
                            .font(.caption2).foregroundColor(.orange)
                    }
                    Button(role: .destructive) {
                        store.deleteAudio()
                    } label: { Label("Remove song", systemImage: "trash") }
                } else {
                    Button { onImportFile() } label: {
                        Label("No song yet — add one from Files", systemImage: "music.note")
                    }
                }
            }
            Section("Beat Markers") {
                Button {
                    store.detectBeatsFromSong()
                } label: {
                    Label(store.detectingBeats ? "Detecting Beats…" : "Auto-Detect Beats from Song",
                          systemImage: "waveform")
                }
                .disabled(store.project.audio == nil || store.detectingBeats)
                Button {
                    store.convertAudioToKeyframes()
                } label: {
                    Label(store.convertingAudio ? "Converting Audio…" : "Convert Audio to Keyframes (Scale)",
                          systemImage: "waveform.path.ecg")
                }
                .disabled(store.convertingAudio
                          || store.project.audio == nil
                          || store.selectedLayer == nil
                          || store.selectedLayer?.locked == true
                          || store.selectedLayer?.enabled == false
                          || store.selectedLayer?.kind == .adjustment
                          || (store.selectedLayer?.kind == .null
                              && !store.project.layers.contains {
                                  $0.parentID == store.selectedLayerID }))
                Text(store.project.audio == nil
                     ? "Import a song first — Auto-Detect and Convert need one."
                     : store.selectedLayer == nil
                     ? "Auto-Detect works now. Convert needs a selected layer (applies to its Scale)."
                     : store.selectedLayer?.locked == true
                     ? "Auto-Detect works now. Selected layer is locked — unlock it to convert."
                     : store.selectedLayer?.enabled == false
                     ? "Auto-Detect works now. Selected layer is hidden — Convert would not show."
                     : store.selectedLayer?.kind == .adjustment
                     ? "Auto-Detect works now. Convert needs a clip or a Null with children — Adjustment Layers don't take Scale keyframes."
                     : store.selectedLayer?.kind == .null
                        && !store.project.layers.contains {
                            $0.parentID == store.selectedLayerID }
                     ? "Auto-Detect works now. This Null has no children — parent a clip to it first for Convert."
                     : "Convert replaces the selected layer's Scale keyframes. Auto-Detect / Generate replace all beat markers. Undo restores.")
                    .font(.caption2).foregroundColor(JETheme.textDim)
                HStack {
                    Text("\(store.project.beats.count) beat markers")
                    Spacer()
                    Button("Add") {
                        store.addBeatAtPlayhead()
                    }
                    .accessibilityLabel("Add beat marker at playhead")
                    Button("Delete", role: .destructive) {
                        store.deleteBeatNearestPlayhead()
                    }
                    .disabled(store.project.beats.isEmpty)
                    .accessibilityLabel("Delete nearest beat marker")
                }
                .buttonStyle(.borderless)
                .frame(minHeight: 44)
                HStack {
                    TextField("BPM", text: $bpm)
                        .accessibilityLabel("Beats per minute")
                        .keyboardType(.decimalPad)
                        .focused($bpmFocused)
                        .toolbar {
                            ToolbarItemGroup(placement: .keyboard) {
                                Spacer()
                                Button("Done") { bpmFocused = false }
                            }
                        }
                        .frame(width: 80, height: 44)
                    Button("Generate from BPM") {
                        if let value = Double(bpm.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")), value >= 20, value <= 400 {
                            store.generateBeats(bpm: value)  // store sets status
                        } else if Double(bpm.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")) != nil {
                            store.statusMessage = "BPM must be 20–400"
                        } else {
                            store.statusMessage = "Enter a BPM number first"
                        }
                    }
                    Spacer()
                    Button("Every 2nd") { store.thinBeats() }
                        .disabled(store.project.beats.count <= 1)
                        .accessibilityLabel("Every 2nd — keep every second beat marker")
                    Button("Clear", role: .destructive) { store.clearBeats() }
                        .disabled(store.project.beats.isEmpty)
                        .accessibilityLabel("Clear beat markers")
                }
                .buttonStyle(.borderless)
                .frame(minHeight: 44)
                HStack {
                    Button("Nudge −1f") { store.nudgeBeats(frames: -1) }
                        .disabled(store.project.beats.isEmpty)
                        .accessibilityLabel("Nudge −1f — all beats one frame earlier")
                    Button("Nudge +1f") { store.nudgeBeats(frames: 1) }
                        .disabled(store.project.beats.isEmpty)
                        .accessibilityLabel("Nudge +1f — all beats one frame later")
                    Spacer()
                    Button("Every 2nd (odd)") { store.thinBeats(phase: 1) }
                        .disabled(store.project.beats.count <= 1)
                        .accessibilityLabel("Every 2nd (odd) — keep every second beat marker, odd phase")
                }
                .buttonStyle(.borderless)
                .frame(minHeight: 44)
            }
            Section("Markers & Work Area") {
                HStack {
                    Text("\(store.project.markers.count) markers")
                    Spacer()
                    Button("Add") { store.addMarkerAtPlayhead() }
                        .accessibilityLabel("Add composition marker at playhead")
                    Button("Delete", role: .destructive) {
                        store.deleteMarkerNearestPlayhead()
                    }
                    .disabled(store.project.markers.isEmpty)
                    .accessibilityLabel("Delete nearest composition marker")
                    Button("Clear", role: .destructive) { store.clearMarkers() }
                        .disabled(store.project.markers.isEmpty)
                        .accessibilityLabel("Clear composition markers")
                }
                .buttonStyle(.borderless)
                .frame(minHeight: 44)
                HStack {
                    Button("Set Start (B)") { store.setWorkAreaStart() }
                    Spacer()
                    Button("Set End (N)") { store.setWorkAreaEnd() }
                }
                .buttonStyle(.borderless)
                .frame(minHeight: 44)
                .font(.caption)
                HStack {
                    Text(workAreaLabel).foregroundColor(JETheme.textDim)
                    Spacer()
                    Button("Clear Work Area", role: .destructive) {
                        store.clearWorkArea()
                    }
                    .font(.caption)
                    .disabled(store.project.workStart == nil
                              && store.project.workEnd == nil)
                }
            }
            Section("Layers (front first — tap Edit above to drag-reorder)") {
                if store.project.layers.isEmpty {
                    Text("No layers yet — Import a clip, add Text/Adjustment/Null from the toolbar, or Solid/Shape from Timeline → Add.")
                        .font(.caption).foregroundColor(JETheme.textDim)
                }
                ForEach(store.project.layers) { layer in
                    Button {
                        store.selectedLayerID = layer.id
                        store.statusMessage = "\(layer.name) selected — edit it in Timeline / Transform / Effect Controls"
                    } label: {
                        HStack {
                            Image(systemName: layer.kind.icon)
                                .foregroundColor(store.selectedLayerID == layer.id
                                                 ? JETheme.accent : JETheme.textDim)
                            Text(layer.name).foregroundColor(.white).lineLimit(1)
                            if store.selectedLayerID == layer.id {
                                Image(systemName: "checkmark")
                                    .foregroundColor(JETheme.accent)
                            }
                            Spacer()
                            Text(String(format: "%.1f–%.1fs", layer.start, layer.end))
                                .font(.caption)
                                .foregroundColor(JETheme.textDim)
                        }
                    }
                    .accessibilityLabel("\(layer.name), \(layer.kind.label), \(String(format: "%.1f", layer.start)) to \(String(format: "%.1f", layer.end)) seconds\(layer.locked ? ", locked" : "")\(layer.enabled ? "" : ", hidden")\(layer.solo ? ", soloed" : "")\(layer.guideLayer ? ", guide layer" : "")")
                    .accessibilityAddTraits(
                        store.selectedLayerID == layer.id ? .isSelected : [])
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
                if store.hasRecoveryProject {
                    Button { store.restoreRecoveryProject() } label: {
                        Label("Restore Previous Project",
                              systemImage: "arrow.uturn.backward")
                    }
                }
                Button(role: .destructive) { confirmNew = true } label: {
                    Label("New Project", systemImage: "doc.badge.plus")
                }
            }
            }
            .scrollContentBackground(.hidden)
        }
        .background(JETheme.background)
        .environment(\.editMode, $editMode)
        .confirmationDialog("Start a new project? Current project will be replaced (Undo can bring it back).",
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
    @State private var shareURL: URL?  // captured: invalidation must not blank an open sheet
    @AppStorage("ae.exportUseHEVC") private var useHEVC = false
    private var exportDuration: Double {
        // Clamp to comp like the exporter: stale work area past a
        // shortened comp must not promise a longer export.
        let dur = store.project.duration
        if let s = store.project.workStart, let e = store.project.workEnd,
           s < dur - 0.05 {
            return max(0, min(e, dur) - max(s, 0))
        }
        return dur
    }
    private var workAreaNote: String {
        if let s = store.project.workStart, let e = store.project.workEnd,
           s < store.project.duration - 0.05 {
            return String(format: " (work area %.1f–%.1fs)",
                          max(s, 0), min(e, store.project.duration))
        }
        return ""
    }

    var body: some View {
        NavigationStack {
          // ScrollView: fixed stack clipped at accessibility sizes.
          ScrollView {
            VStack(spacing: 12) {
                Image(systemName: "film")
                    .accessibilityHidden(true)
                    .font(.system(size: 44))
                    .foregroundColor(JETheme.accent)
                Text("\(store.project.name)\n\(store.project.width)×\(store.project.height) · \(store.project.fps)fps · \(String(format: "%.1f", exportDuration))s\(workAreaNote)")
                    .multilineTextAlignment(.center)
                    .foregroundColor(JETheme.textDim)
                Picker("Codec", selection: $useHEVC) {
                    Text("H.264").tag(false)
                    Text("HEVC (H.265)").tag(true)
                }
                .pickerStyle(.segmented)
                .disabled(exporter.isExporting)
                Text("Render exports your video — then Save to Photos or Share it.")
                    .font(.caption).foregroundColor(JETheme.textDim)
                if !store.project.layers.contains(where: {
                    $0.enabled && !$0.guideLayer
                }) && store.project.audio == nil {
                    Text("Nothing to render yet — add a visible layer or a song first. Guide layers never export.")
                        .font(.caption).foregroundColor(.orange)
                }
                Text(useHEVC
                     ? "HEVC: smaller file, same quality — TikTok accepts it."
                     : "H.264: plays everywhere. HEVC makes a smaller file.")
                    .font(.caption2).foregroundColor(JETheme.textDim)
                .onChange(of: useHEVC) { _ in
                    let hadExport = exporter.exportedURL != nil
                    exporter.invalidate()
                    if hadExport { exporter.message = "Codec changed — render again" }
                }
                if exporter.isExporting {
                    ProgressView(value: exporter.progress)
                        .tint(JETheme.accent)
                        .accessibilityLabel("Rendering")
                        .accessibilityValue("\(percentValue(exporter.progress)) percent")
                    Text("Rendering \(percentValue(exporter.progress))%")
                        .font(.caption.monospacedDigit())
                    Button("Cancel", role: .destructive) { exporter.cancel() }
                } else {
                    Button {
                        store.requestPause()  // two compositors = thermal/jetsam
                        exporter.export(project: store.project,
                                        preset: useHEVC
                                            ? AVAssetExportPresetHEVCHighestQuality
                                            : AVAssetExportPresetHighestQuality) {
                            store.mediaURL($0)
                        }
                    } label: {
                        Label("Render", systemImage: "square.and.arrow.up.fill")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(JETheme.accentDark)
                    .disabled(!store.project.layers.contains(where: {
                        $0.enabled && !$0.guideLayer
                    }) && store.project.audio == nil)
                }
                if exporter.exportedURL != nil && !exporter.isExporting {
                    Button {
                        exporter.saveToPhotos()
                    } label: {
                        Label(exporter.isSavingToPhotos ? "Saving…" : exporter.savedToPhotos ? "Save to Photos Again" : "Save to Photos",
                              systemImage: exporter.savedToPhotos
                                ? "checkmark.circle.fill" : "square.and.arrow.down")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.bordered)
                    .disabled(exporter.isSavingToPhotos)
                    Button {
                        shareURL = exporter.exportedURL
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
            }
            .padding(20)
            .frame(maxWidth: .infinity)
          }
            .background(JETheme.background.ignoresSafeArea())
            .foregroundColor(.white)
            .navigationTitle("Render Queue")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .sheet(isPresented: $showShare) {
                if let url = shareURL {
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

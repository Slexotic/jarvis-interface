import Foundation
import CoreGraphics

// MARK: - Jarvis Edit data model
// Original code. Layer/effect naming follows the vocabulary fan editors know
// from desktop compositing tutorials so those workflows map onto the phone.

enum LayerKind: String, Codable, CaseIterable {
    case video, text, adjustment, solid, null, image
    var label: String {
        switch self {
        case .video: return "Video"
        case .text: return "Text"
        case .adjustment: return "Adjustment Layer"
        case .solid: return "Solid"
        case .null: return "Null Object"
        case .image: return "Image"
        }
    }
    var icon: String {
        switch self {
        case .video: return "film"
        case .text: return "textformat"
        case .adjustment: return "circle.lefthalf.filled"
        case .solid: return "square.fill"
        case .null: return "square.dashed"
        case .image: return "photo"
        }
    }
}

/// Animatable transform properties (stopwatch keyframing, like desktop compositors).
enum TransformProperty: String, Codable, CaseIterable {
    case anchorX, anchorY, positionX, positionY, scaleX, scaleY, rotation, opacity
    var label: String {
        switch self {
        case .anchorX: return "Anchor Point X"
        case .anchorY: return "Anchor Point Y"
        case .positionX: return "Position X"
        case .positionY: return "Position Y"
        case .scaleX: return "Scale X %"
        case .scaleY: return "Scale Y %"
        case .rotation: return "Rotation °"
        case .opacity: return "Opacity %"
        }
    }
    func range(compSize: CGSize) -> ClosedRange<Double> {
        switch self {
        case .positionX: return -compSize.width...(compSize.width * 2)
        case .positionY: return -compSize.height...(compSize.height * 2)
        default: return range
        }
    }
    var range: ClosedRange<Double> {
        switch self {
        case .anchorX, .anchorY: return 0...1
        case .positionX: return -1080...2160
        case .positionY: return -1920...3840
        case .scaleX, .scaleY: return 1...400
        case .rotation: return -360...360
        case .opacity: return 0...100
        }
    }
}

/// Cubic-bezier easing for the segment that starts at a keyframe.
struct JEEasing: Codable, Equatable {
    var kind: String = "easyEase"   // linear | hold | easeIn | easeOut | easyEase | custom
    var c1x: Double = 0.33
    var c1y: Double = 0.0
    var c2x: Double = 0.67
    var c2y: Double = 1.0

    static let linear = JEEasing(kind: "linear", c1x: 0, c1y: 0, c2x: 1, c2y: 1)
    static let hold = JEEasing(kind: "hold", c1x: 0, c1y: 0, c2x: 1, c2y: 1)
    static let easeIn = JEEasing(kind: "easeIn", c1x: 0.42, c1y: 0, c2x: 1, c2y: 1)
    static let easeOut = JEEasing(kind: "easeOut", c1x: 0, c1y: 0, c2x: 0.58, c2y: 1)
    static let easyEase = JEEasing(kind: "easyEase", c1x: 0.33, c1y: 0, c2x: 0.67, c2y: 1)

    /// Map linear segment progress t (0...1) through the curve.
    func apply(_ t: Double) -> Double {
        let x = min(max(t, 0), 1)
        switch kind {
        case "linear": return x
        case "hold": return x >= 1 ? 1 : 0
        default: break
        }
        // Solve cubic bezier x(u) = x for u (Newton + bisection fallback), return y(u).
        func bx(_ u: Double) -> Double {
            let v = 1 - u
            return 3 * v * v * u * c1x + 3 * v * u * u * c2x + u * u * u
        }
        func by(_ u: Double) -> Double {
            let v = 1 - u
            return 3 * v * v * u * c1y + 3 * v * u * u * c2y + u * u * u
        }
        func dbx(_ u: Double) -> Double {
            let v = 1 - u
            return 3 * v * v * c1x + 6 * v * u * (c2x - c1x) + 3 * u * u * (1 - c2x)
        }
        var u = x
        for _ in 0..<8 {
            let err = bx(u) - x
            if abs(err) < 0.0001 { return by(u) }
            let d = dbx(u)
            if abs(d) < 0.0001 { break }
            u -= err / d
            u = min(max(u, 0), 1)
        }
        var lo = 0.0, hi = 1.0
        u = x
        for _ in 0..<24 {
            if bx(u) < x { lo = u } else { hi = u }
            u = (lo + hi) / 2
        }
        return by(u)
    }
}

struct JEKeyframe: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var time: Double            // layer-local seconds
    var value: Double
    var easing: JEEasing = .easyEase
}

struct JETransform: Codable, Equatable {
    var anchorX: Double = 0.5
    var anchorY: Double = 0.5
    var positionX: Double = 540
    var positionY: Double = 960
    var scaleX: Double = 100
    var scaleY: Double = 100
    var rotation: Double = 0
    var opacity: Double = 100

    func value(for p: TransformProperty) -> Double {
        switch p {
        case .anchorX: return anchorX
        case .anchorY: return anchorY
        case .positionX: return positionX
        case .positionY: return positionY
        case .scaleX: return scaleX
        case .scaleY: return scaleY
        case .rotation: return rotation
        case .opacity: return opacity
        }
    }
    mutating func set(_ v: Double, for p: TransformProperty) {
        switch p {
        case .anchorX: anchorX = v
        case .anchorY: anchorY = v
        case .positionX: positionX = v
        case .positionY: positionY = v
        case .scaleX: scaleX = v
        case .scaleY: scaleY = v
        case .rotation: rotation = v
        case .opacity: opacity = v
        }
    }
}

struct JEMask: Codable, Equatable {
    var shape: String = "ellipse"   // rect | ellipse
    var x: Double = 0.15            // fractions of composition
    var y: Double = 0.15
    var width: Double = 0.7
    var height: Double = 0.7
    var feather: Double = 40        // pixels
    var invert: Bool = false
    var opacity: Double = 100       // mask opacity %
    var expansion: Double = 0       // mask expansion px (+grow / -shrink)
}

struct JEEffect: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var type: String
    var enabled: Bool = true
    var intensity: Double
    var secondary: Double
}

struct JELayer: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var name: String
    var kind: LayerKind
    var mediaFileName: String? = nil    // file inside Documents/Media
    var sourceDuration: Double = 0      // full source length (video)
    var text: String = "Text"
    var fontSize: Double = 120
    var textColorHex: String = "#FFFFFF"
    var solidColorHex: String = "#101018"
    var start: Double = 0               // timeline seconds
    var duration: Double = 3            // timeline seconds
    var trimStart: Double = 0           // source seconds
    var speed: Double = 1.0             // velocity: 0.1 ... 4
    var transform: JETransform = JETransform()
    var keyframes: [String: [JEKeyframe]] = [:]
    var effects: [JEEffect] = []
    var blendMode: String = "normal"
    var mask: JEMask? = nil
    var enabled: Bool = true
    var solo: Bool = false
    var locked: Bool = false
    var parentID: UUID? = nil       // parenting: follow a null/other layer
    var motionBlur: Bool = false
    var letterSpacing: Double = 0
    var fontName: String = "System Heavy"
    var textAlignment: String = "center"   // left | center | right
    var textStrokeWidth: Double = 2
    var textShadow: Bool = true
    var muted: Bool = false
    var volume: Double = 1.0

    var end: Double { start + duration }

    func isActive(at t: Double) -> Bool { enabled && t >= start && t < end }

    /// Value of a transform property at layer-local time, keyframes applied.
    func value(_ p: TransformProperty, atLocalTime t: Double) -> Double {
        keyframedValue(key: p.rawValue, fallback: transform.value(for: p), atLocalTime: t)
    }

    /// Generic keyframed value (transform properties and effect params).
    func keyframedValue(key: String, fallback: Double, atLocalTime t: Double) -> Double {
        guard let kfs = keyframes[key], !kfs.isEmpty else {
            return fallback
        }
        let sorted = zip(kfs, kfs.dropFirst()).allSatisfy { $0.time <= $1.time }
            ? kfs : kfs.sorted { $0.time < $1.time }
        if t <= sorted[0].time { return sorted[0].value }
        if t >= sorted[sorted.count - 1].time { return sorted[sorted.count - 1].value }
        for i in 0..<(sorted.count - 1) {
            let a = sorted[i], b = sorted[i + 1]
            if t >= a.time && t <= b.time {
                let span = max(b.time - a.time, 0.0001)
                let progress = a.easing.apply((t - a.time) / span)
                return a.value + (b.value - a.value) * progress
            }
        }
        return fallback
    }

    static func effectKey(_ effectID: UUID, _ param: String) -> String {
        "fx.\(effectID.uuidString).\(param)"
    }

    /// Effect with intensity/secondary replaced by keyframed values.
    func evaluatedEffect(_ effect: JEEffect, atLocalTime t: Double) -> JEEffect {
        var e = effect
        e.intensity = keyframedValue(key: Self.effectKey(effect.id, "intensity"),
                                     fallback: effect.intensity, atLocalTime: t)
        e.secondary = keyframedValue(key: Self.effectKey(effect.id, "secondary"),
                                     fallback: effect.secondary, atLocalTime: t)
        return e
    }

    func evaluatedTransform(atLocalTime t: Double) -> JETransform {
        var tr = transform
        for p in TransformProperty.allCases {
            tr.set(value(p, atLocalTime: t), for: p)
        }
        return tr
    }
}

struct JEAudio: Codable, Equatable {
    var fileName: String
    var name: String
    var sourceDuration: Double = 0
    var start: Double = 0
    var trimStart: Double = 0
    var volume: Double = 1.0
}

struct JEProject: Codable, Equatable {
    var name: String = "Untitled Edit"
    var width: Int = 1080
    var height: Int = 1920
    var fps: Int = 30
    var layers: [JELayer] = []          // index 0 = front (top of timeline stack)
    var audio: JEAudio? = nil
    var beats: [Double] = []

    var compSize: CGSize { CGSize(width: width, height: height) }
    var duration: Double {
        let layerEnd = layers.map { $0.end }.max() ?? 0
        let audioEnd = audio.map { $0.start + max(0, $0.sourceDuration - $0.trimStart) } ?? 0
        // Song is trimmed to the comp; it must not extend it with black tail.
        // No 3s floor when layers exist: a 1.5s edit must export 1.5s.
        return layerEnd > 0 ? layerEnd : max(3, audioEnd)
    }
}

// MARK: - Effect catalog (familiar categories/names, original implementations)

struct EffectSpec: Identifiable {
    var id: String { type }
    let type: String
    let name: String
    let category: String
    let paramName: String
    let paramRange: ClosedRange<Double>
    let paramDefault: Double
    let secondaryName: String?
    let secondaryRange: ClosedRange<Double>
    let secondaryDefault: Double
}

enum EffectCatalog {
    static let all: [EffectSpec] = [
        EffectSpec(type: "gaussianBlur", name: "Gaussian Blur", category: "Blur & Sharpen",
                   paramName: "Blurriness", paramRange: 0...100, paramDefault: 20,
                   secondaryName: nil, secondaryRange: 0...1, secondaryDefault: 0),
        EffectSpec(type: "sharpen", name: "Sharpen", category: "Blur & Sharpen",
                   paramName: "Sharpen Amount", paramRange: 0...2, paramDefault: 0.6,
                   secondaryName: nil, secondaryRange: 0...1, secondaryDefault: 0),
        EffectSpec(type: "glow", name: "Glow", category: "Stylize",
                   paramName: "Glow Intensity", paramRange: 0...2, paramDefault: 0.8,
                   secondaryName: "Glow Radius", secondaryRange: 1...80, secondaryDefault: 30),
        EffectSpec(type: "brightnessContrast", name: "Brightness & Contrast", category: "Color Correction",
                   paramName: "Brightness", paramRange: -100...100, paramDefault: 0,
                   secondaryName: "Contrast %", secondaryRange: 0...200, secondaryDefault: 100),
        EffectSpec(type: "hueSaturation", name: "Hue/Saturation", category: "Color Correction",
                   paramName: "Hue °", paramRange: -180...180, paramDefault: 0,
                   secondaryName: "Saturation %", secondaryRange: 0...300, secondaryDefault: 100),
        EffectSpec(type: "tint", name: "Tint", category: "Color Correction",
                   paramName: "Amount %", paramRange: 0...100, paramDefault: 50,
                   secondaryName: "Tint Hue °", secondaryRange: 0...360, secondaryDefault: 210),
        EffectSpec(type: "rgbSplit", name: "RGB Split (Chromatic Aberration)", category: "Distort",
                   paramName: "Offset px", paramRange: 0...60, paramDefault: 12,
                   secondaryName: nil, secondaryRange: 0...1, secondaryDefault: 0),
        EffectSpec(type: "vignette", name: "Vignette", category: "Stylize",
                   paramName: "Amount", paramRange: 0...2, paramDefault: 0.8,
                   secondaryName: "Radius", secondaryRange: 0...2, secondaryDefault: 1.0),
        EffectSpec(type: "grain", name: "Noise / Grain", category: "Noise & Grain",
                   paramName: "Amount %", paramRange: 0...100, paramDefault: 25,
                   secondaryName: nil, secondaryRange: 0...1, secondaryDefault: 0),
        EffectSpec(type: "flash", name: "White Flash (on layer start)", category: "Transition",
                   paramName: "Intensity %", paramRange: 0...100, paramDefault: 90,
                   secondaryName: "Decay sec", secondaryRange: 0.05...1.5, secondaryDefault: 0.25),
        EffectSpec(type: "shake", name: "Shake", category: "Distort",
                   paramName: "Intensity px", paramRange: 0...120, paramDefault: 35,
                   secondaryName: "Speed", secondaryRange: 1...60, secondaryDefault: 24),
        EffectSpec(type: "zoomPunch", name: "Zoom Punch (on layer start)", category: "Transition",
                   paramName: "Punch %", paramRange: 0...150, paramDefault: 45,
                   secondaryName: "Decay sec", secondaryRange: 0.05...1.5, secondaryDefault: 0.35),
        EffectSpec(type: "directionalBlur", name: "Directional Blur", category: "Blur & Sharpen",
                   paramName: "Blur Length", paramRange: 0...80, paramDefault: 25,
                   secondaryName: "Angle °", secondaryRange: -180...180, secondaryDefault: 0),
        EffectSpec(type: "twirl", name: "Twirl", category: "Distort",
                   paramName: "Angle °", paramRange: -720...720, paramDefault: 180,
                   secondaryName: "Radius", secondaryRange: 50...900, secondaryDefault: 420),
        EffectSpec(type: "dropShadow", name: "Drop Shadow", category: "Stylize",
                   paramName: "Distance px", paramRange: 0...80, paramDefault: 18,
                   secondaryName: "Softness", secondaryRange: 0...60, secondaryDefault: 16),
        EffectSpec(type: "curves", name: "Curves (S-Curve)", category: "Color Correction",
                   paramName: "Strength %", paramRange: -100...100, paramDefault: 35,
                   secondaryName: nil, secondaryRange: 0...1, secondaryDefault: 0),
        EffectSpec(type: "levels", name: "Levels", category: "Color Correction",
                   paramName: "Input Black %", paramRange: 0...60, paramDefault: 8,
                   secondaryName: "Gamma", secondaryRange: 0.4...2.4, secondaryDefault: 1.0),
        EffectSpec(type: "sepia", name: "Sepia Tone", category: "Color Correction",
                   paramName: "Intensity %", paramRange: 0...100, paramDefault: 70,
                   secondaryName: nil, secondaryRange: 0...1, secondaryDefault: 0),
        EffectSpec(type: "invert", name: "Invert", category: "Channel",
                   paramName: "Amount %", paramRange: 0...100, paramDefault: 100,
                   secondaryName: nil, secondaryRange: 0...1, secondaryDefault: 0),
        EffectSpec(type: "posterize", name: "Posterize", category: "Stylize",
                   paramName: "Levels", paramRange: 2...32, paramDefault: 8,
                   secondaryName: nil, secondaryRange: 0...1, secondaryDefault: 0),
        EffectSpec(type: "mosaic", name: "Mosaic / Pixelate", category: "Stylize",
                   paramName: "Block Size", paramRange: 2...80, paramDefault: 18,
                   secondaryName: nil, secondaryRange: 0...1, secondaryDefault: 0),
        EffectSpec(type: "slideIn", name: "Slide In (on layer start)", category: "Transition",
                   paramName: "Distance px", paramRange: 0...1080, paramDefault: 540,
                   secondaryName: "Decay sec", secondaryRange: 0.05...1.5, secondaryDefault: 0.35),
        EffectSpec(type: "spinIn", name: "Spin In (on layer start)", category: "Transition",
                   paramName: "Spin °", paramRange: -720...720, paramDefault: 180,
                   secondaryName: "Decay sec", secondaryRange: 0.05...1.5, secondaryDefault: 0.4),
        EffectSpec(type: "fadeInOut", name: "Fade In / Out", category: "Transition",
                   paramName: "Fade sec", paramRange: 0.05...2, paramDefault: 0.3,
                   secondaryName: nil, secondaryRange: 0...1, secondaryDefault: 0),
        EffectSpec(type: "chromaKey", name: "Chroma Key (Keylight-style)", category: "Keying",
                   paramName: "Tolerance %", paramRange: 1...80, paramDefault: 32,
                   secondaryName: "Key Hue ° (120=green, 240=blue)", secondaryRange: 0...360, secondaryDefault: 120),
        EffectSpec(type: "bulge", name: "Bulge / Pinch", category: "Distort",
                   paramName: "Amount %", paramRange: -100...100, paramDefault: 45,
                   secondaryName: "Radius", secondaryRange: 50...900, secondaryDefault: 420),
    ]
    static func spec(_ type: String) -> EffectSpec? { all.first { $0.type == type } }
    static var categories: [String] {
        var seen: [String] = []
        for s in all where !seen.contains(s.category) { seen.append(s.category) }
        return seen
    }
    static let blendModes = ["normal", "multiply", "screen", "overlay", "softLight",
                             "hardLight", "lighten", "darken", "difference", "add", "subtract"]
    static func blendModeLabel(_ mode: String) -> String {
        switch mode {
        case "softLight": return "Soft Light"
        case "hardLight": return "Hard Light"
        default: return mode.capitalized
        }
    }
}


// MARK: - Pure logic (unit-tested in CI via Tests/main.swift)

enum TimeRemapCurve {
    /// Maps output progress p (0...1) to source progress for bake modes.
    static func mapped(mode: String, p: Double) -> Double {
        let p = min(max(p, 0), 1)
        switch mode {
        case "reverse": return 1 - p
        case "rampIn": return p * p * (3 - 2 * p) * 0.35 + pow(p, 2.4) * 0.65
        case "rampOut":
            let q = 1 - p
            return 1 - (pow(q, 2.4) * 0.65 + q * q * (3 - 2 * q) * 0.35)
        case "freeze": return 0
        default: return p
        }
    }
}

extension JELayer {
    /// Divide every keyframe track at layer-local time `local`.
    /// Returns (first, second) keyframe dictionaries; second is rebased to 0
    /// and the value at the split is pinned on both sides.
    func splitKeyframes(atLocal local: Double)
        -> (first: [String: [JEKeyframe]], second: [String: [JEKeyframe]]) {
        var first: [String: [JEKeyframe]] = [:]
        var second: [String: [JEKeyframe]] = [:]
        for (key, kfs) in keyframes where !kfs.isEmpty {
            let valueAtSplit = keyframedValue(key: key, fallback: kfs[0].value,
                                              atLocalTime: local)
            var firstKfs = kfs.filter { $0.time < local }
            firstKfs.append(JEKeyframe(time: local, value: valueAtSplit, easing: .easyEase))
            var secondKfs = [JEKeyframe(time: 0, value: valueAtSplit,
                                        easing: kfs.last(where: { $0.time < local })?.easing ?? .easyEase)]
            secondKfs += kfs.filter { $0.time > local }.map { kf in
                var k = kf; k.id = UUID(); k.time -= local; return k
            }
            first[key] = firstKfs
            second[key] = secondKfs
        }
        return (first, second)
    }

    /// Clamp corrupt/hand-edited values into safe ranges.
    mutating func sanitize() {
        func finite(_ v: Double, _ fallback: Double) -> Double { v.isFinite ? v : fallback }
        start = min(max(finite(start, 0), 0), 3600)
        duration = min(max(finite(duration, 1), 0.05), 3600)
        trimStart = min(max(finite(trimStart, 0), 0), 86400)
        speed = min(max(finite(speed, 1), 0.1), 4)
        sourceDuration = min(max(finite(sourceDuration, 0), 0), 86400)
        fontSize = min(max(finite(fontSize, 120), 8), 1000)
        volume = min(max(finite(volume, 1), 0), 1)
        transform.opacity = min(max(finite(transform.opacity, 100), 0), 100)
        for key in keyframes.keys {
            keyframes[key] = keyframes[key]?.filter { $0.time.isFinite && $0.value.isFinite }
            if keyframes[key]?.isEmpty == true { keyframes[key] = nil }
        }
    }
}

extension JEProject {
    mutating func sanitize() {
        width = min(max(width, 16), 4096)
        height = min(max(height, 16), 4096)
        fps = [24, 30, 60].contains(fps) ? fps : 30
        beats = beats.filter { $0.isFinite && $0 >= 0 }.sorted()
        for i in layers.indices { layers[i].sanitize() }
        if var a = audio {
            a.trimStart = min(max(a.trimStart.isFinite ? a.trimStart : 0, 0), 86400)
            a.start = min(max(a.start.isFinite ? a.start : 0, 0), 3600)
            a.volume = min(max(a.volume.isFinite ? a.volume : 1, 0), 1)
            audio = a
        }
    }
}

// MARK: - Tolerant decoding
// Synthesized Codable ignores property defaults: one new field would make
// every saved project undecodable. These decoders default missing keys so
// projects survive app updates.

extension JEEasing {
    private enum CodingKeys: String, CodingKey { case kind, c1x, c1y, c2x, c2y }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "easyEase"
        c1x = try c.decodeIfPresent(Double.self, forKey: .c1x) ?? 0.33
        c1y = try c.decodeIfPresent(Double.self, forKey: .c1y) ?? 0
        c2x = try c.decodeIfPresent(Double.self, forKey: .c2x) ?? 0.67
        c2y = try c.decodeIfPresent(Double.self, forKey: .c2y) ?? 1
    }
}

extension JEKeyframe {
    private enum CodingKeys: String, CodingKey { case id, time, value, easing }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        time = try c.decodeIfPresent(Double.self, forKey: .time) ?? 0
        value = try c.decodeIfPresent(Double.self, forKey: .value) ?? 0
        easing = try c.decodeIfPresent(JEEasing.self, forKey: .easing) ?? .easyEase
    }
}

extension JETransform {
    private enum CodingKeys: String, CodingKey {
        case anchorX, anchorY, positionX, positionY, scaleX, scaleY, rotation, opacity
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = JETransform()
        anchorX = try c.decodeIfPresent(Double.self, forKey: .anchorX) ?? d.anchorX
        anchorY = try c.decodeIfPresent(Double.self, forKey: .anchorY) ?? d.anchorY
        positionX = try c.decodeIfPresent(Double.self, forKey: .positionX) ?? d.positionX
        positionY = try c.decodeIfPresent(Double.self, forKey: .positionY) ?? d.positionY
        scaleX = try c.decodeIfPresent(Double.self, forKey: .scaleX) ?? d.scaleX
        scaleY = try c.decodeIfPresent(Double.self, forKey: .scaleY) ?? d.scaleY
        rotation = try c.decodeIfPresent(Double.self, forKey: .rotation) ?? d.rotation
        opacity = try c.decodeIfPresent(Double.self, forKey: .opacity) ?? d.opacity
    }
}

extension JEMask {
    private enum CodingKeys: String, CodingKey {
        case shape, x, y, width, height, feather, invert, opacity, expansion
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = JEMask()
        shape = try c.decodeIfPresent(String.self, forKey: .shape) ?? d.shape
        x = try c.decodeIfPresent(Double.self, forKey: .x) ?? d.x
        y = try c.decodeIfPresent(Double.self, forKey: .y) ?? d.y
        width = try c.decodeIfPresent(Double.self, forKey: .width) ?? d.width
        height = try c.decodeIfPresent(Double.self, forKey: .height) ?? d.height
        feather = try c.decodeIfPresent(Double.self, forKey: .feather) ?? d.feather
        invert = try c.decodeIfPresent(Bool.self, forKey: .invert) ?? d.invert
        opacity = try c.decodeIfPresent(Double.self, forKey: .opacity) ?? d.opacity
        expansion = try c.decodeIfPresent(Double.self, forKey: .expansion) ?? d.expansion
    }
}

extension JEEffect {
    private enum CodingKeys: String, CodingKey { case id, type, enabled, intensity, secondary }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        type = try c.decodeIfPresent(String.self, forKey: .type) ?? "gaussianBlur"
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        intensity = try c.decodeIfPresent(Double.self, forKey: .intensity) ?? 0
        secondary = try c.decodeIfPresent(Double.self, forKey: .secondary) ?? 0
    }
}

extension JELayer {
    private enum CodingKeys: String, CodingKey {
        case id, name, kind, mediaFileName, sourceDuration, text, fontSize,
             textColorHex, solidColorHex, start, duration, trimStart, speed,
             transform, keyframes, effects, blendMode, mask, enabled, solo,
             locked, parentID, motionBlur, letterSpacing, fontName,
             textAlignment, textStrokeWidth, textShadow, muted, volume
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Layer"
        kind = (try? c.decodeIfPresent(LayerKind.self, forKey: .kind)) ?? nil ?? .video
        mediaFileName = try c.decodeIfPresent(String.self, forKey: .mediaFileName)
        sourceDuration = try c.decodeIfPresent(Double.self, forKey: .sourceDuration) ?? 0
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? "Text"
        fontSize = try c.decodeIfPresent(Double.self, forKey: .fontSize) ?? 120
        textColorHex = try c.decodeIfPresent(String.self, forKey: .textColorHex) ?? "#FFFFFF"
        solidColorHex = try c.decodeIfPresent(String.self, forKey: .solidColorHex) ?? "#101018"
        start = try c.decodeIfPresent(Double.self, forKey: .start) ?? 0
        duration = try c.decodeIfPresent(Double.self, forKey: .duration) ?? 3
        trimStart = try c.decodeIfPresent(Double.self, forKey: .trimStart) ?? 0
        speed = try c.decodeIfPresent(Double.self, forKey: .speed) ?? 1
        transform = try c.decodeIfPresent(JETransform.self, forKey: .transform) ?? JETransform()
        keyframes = try c.decodeIfPresent([String: [JEKeyframe]].self, forKey: .keyframes) ?? [:]
        effects = try c.decodeIfPresent([JEEffect].self, forKey: .effects) ?? []
        blendMode = try c.decodeIfPresent(String.self, forKey: .blendMode) ?? "normal"
        mask = try c.decodeIfPresent(JEMask.self, forKey: .mask)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        solo = try c.decodeIfPresent(Bool.self, forKey: .solo) ?? false
        locked = try c.decodeIfPresent(Bool.self, forKey: .locked) ?? false
        parentID = try c.decodeIfPresent(UUID.self, forKey: .parentID)
        motionBlur = try c.decodeIfPresent(Bool.self, forKey: .motionBlur) ?? false
        letterSpacing = try c.decodeIfPresent(Double.self, forKey: .letterSpacing) ?? 0
        fontName = try c.decodeIfPresent(String.self, forKey: .fontName) ?? "System Heavy"
        textAlignment = try c.decodeIfPresent(String.self, forKey: .textAlignment) ?? "center"
        textStrokeWidth = try c.decodeIfPresent(Double.self, forKey: .textStrokeWidth) ?? 2
        textShadow = try c.decodeIfPresent(Bool.self, forKey: .textShadow) ?? true
        muted = try c.decodeIfPresent(Bool.self, forKey: .muted) ?? false
        volume = try c.decodeIfPresent(Double.self, forKey: .volume) ?? 1
    }
}

extension JEAudio {
    private enum CodingKeys: String, CodingKey {
        case fileName, name, sourceDuration, start, trimStart, volume
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        fileName = try c.decodeIfPresent(String.self, forKey: .fileName) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Song"
        sourceDuration = try c.decodeIfPresent(Double.self, forKey: .sourceDuration) ?? 0
        start = try c.decodeIfPresent(Double.self, forKey: .start) ?? 0
        trimStart = try c.decodeIfPresent(Double.self, forKey: .trimStart) ?? 0
        volume = try c.decodeIfPresent(Double.self, forKey: .volume) ?? 1
    }
}

extension JEProject {
    private enum CodingKeys: String, CodingKey {
        case name, width, height, fps, layers, audio, beats
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Untitled Edit"
        width = try c.decodeIfPresent(Int.self, forKey: .width) ?? 1080
        height = try c.decodeIfPresent(Int.self, forKey: .height) ?? 1920
        fps = try c.decodeIfPresent(Int.self, forKey: .fps) ?? 30
        layers = try c.decodeIfPresent([JELayer].self, forKey: .layers) ?? []
        audio = try c.decodeIfPresent(JEAudio.self, forKey: .audio)
        beats = try c.decodeIfPresent([Double].self, forKey: .beats) ?? []
    }
}

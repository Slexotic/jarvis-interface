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
        let sorted = kfs.sorted { $0.time < $1.time }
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
        return layerEnd > 0 ? max(3, layerEnd) : max(3, audioEnd)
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
}

import Foundation
import CoreGraphics

// MARK: - Jarvis Edit data model
// Original code. Layer/effect naming follows the vocabulary fan editors know
// from desktop compositing tutorials so those workflows map onto the phone.

/// Per-element lossy decode: one malformed element must not empty
/// the whole collection (which autosave would then cement).
struct Lossy<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws {
        value = try? T(from: decoder)
    }
}
extension Array where Element: Decodable {
    static func lossy(_ wrapped: [Lossy<Element>]?) -> [Element] {
        (wrapped ?? []).compactMap { $0.value }
    }
}

enum LayerKind: String, Codable, CaseIterable {
    case video, text, adjustment, solid, null, image, shape
    var label: String {
        switch self {
        case .video: return "Video"
        case .text: return "Text"
        case .adjustment: return "Adjustment Layer"
        case .solid: return "Solid"
        case .null: return "Null Object"
        case .image: return "Image"
        case .shape: return "Shape Layer"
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
        case .shape: return "star"
        }
    }
}

/// Animatable transform properties (stopwatch keyframing, like desktop compositors).
enum TransformProperty: String, Codable, CaseIterable, Identifiable {
    var id: String { rawValue }
    case anchorX, anchorY, positionX, positionY, scaleX, scaleY, rotation, opacity
    var label: String {
        switch self {
        case .anchorX: return "Anchor Point X (A)"
        case .anchorY: return "Anchor Point Y (A)"
        case .positionX: return "Position X (P)"
        case .positionY: return "Position Y (P)"
        case .scaleX: return "Scale X % (S)"
        case .scaleY: return "Scale Y % (S)"
        case .rotation: return "Rotation ° (R)"
        case .opacity: return "Opacity % (T)"
        }
    }
    func range(compSize: CGSize) -> ClosedRange<Double> {
        // Negative/NaN comp size would trap ClosedRange (lower>upper).
        guard compSize.width.isFinite, compSize.height.isFinite,
              compSize.width > 0, compSize.height > 0 else { return range }
        switch self {
        case .positionX: return -Double(compSize.width)...(Double(compSize.width) * 2)
        case .positionY: return -Double(compSize.height)...(Double(compSize.height) * 2)
        default: return range
        }
    }
    var range: ClosedRange<Double> {
        switch self {
        case .anchorX, .anchorY: return -1...2  // pan-behind: anchor outside layer
        case .positionX: return -1080...2160
        case .positionY: return -1920...3840
        case .scaleX, .scaleY: return -400...400
        case .rotation: return -720...720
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

    var displayName: String {
        switch kind {
        case "linear": return "Linear"
        case "hold": return "Hold"
        case "easeIn": return "Ease Out (slow start)"  // AE: accelerates out of keyframe
        case "easeOut": return "Ease In (slow end)"  // AE: decelerates into keyframe
        case "easyEase": return "Easy Ease"
        default: return "Custom"
        }
    }
    static let linear = JEEasing(kind: "linear", c1x: 0, c1y: 0, c2x: 1, c2y: 1)
    static let hold = JEEasing(kind: "hold", c1x: 0, c1y: 0, c2x: 1, c2y: 1)
    static let easeIn = JEEasing(kind: "easeIn", c1x: 0.42, c1y: 0, c2x: 1, c2y: 1)
    static let easeOut = JEEasing(kind: "easeOut", c1x: 0, c1y: 0, c2x: 0.58, c2y: 1)
    static let easyEase = JEEasing(kind: "easyEase", c1x: 0.33, c1y: 0, c2x: 0.67, c2y: 1)

    /// Map linear segment progress t (0...1) through the curve.
    func apply(_ t: Double) -> Double {
        let x = min(max(t.isFinite ? t : 0, 0), 1)
        // Non-finite controls (pre-sanitize in-memory state) made
        // Newton+bisection return NaN into remap/keyframe callers.
        guard c1x.isFinite, c1y.isFinite, c2x.isFinite, c2y.isFinite
        else { return JEEasing.easyEase.apply(x) }
        let cx1 = min(max(c1x, 0), 1), cx2 = min(max(c2x, 0), 1)
        let cy1 = min(max(c1y, -2), 3), cy2 = min(max(c2y, -2), 3)
        switch kind {
        case "linear": return x
        case "hold": return x >= 1 ? 1 : 0
        default: break
        }
        // Solve cubic bezier x(u) = x for u (Newton + bisection fallback), return y(u).
        func bx(_ u: Double) -> Double {
            let v = 1 - u
            return 3 * v * v * u * cx1 + 3 * v * u * u * cx2 + u * u * u
        }
        func by(_ u: Double) -> Double {
            let v = 1 - u
            return 3 * v * v * u * cy1 + 3 * v * u * u * cy2 + u * u * u
        }
        func dbx(_ u: Double) -> Double {
            let v = 1 - u
            return 3 * v * v * cx1 + 6 * v * u * (cx2 - cx1) + 3 * u * u * (1 - cx2)
        }
        var u = x
        for _ in 0..<8 {
            let err = bx(u) - x
            // No absolute-x early exit: steep handles (c1x=c2x=0)
            // returned progress 0.0004 where true was 0.17, then
            // bisection jumped to 0.18 — visible pop.
            let d = dbx(u)
            if abs(d) < 0.0001 { break }
            let step = err / d
            u -= step
            u = min(max(u, 0), 1)
            if abs(err) < 1e-7, abs(step) < 1e-7 { return by(u) }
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

extension JEEasing {
    /// De Casteljau subdivision at segment progress p: left/right
    /// easings that reproduce the original curve on each side, so
    /// splitting a layer mid-Easy-Ease keeps velocity continuous
    /// instead of replaying the slow start on the second half.
    func subdivided(atProgress p: Double) -> (left: JEEasing, right: JEEasing)? {
        guard kind != "linear", kind != "hold",
              p.isFinite, p > 0.001, p < 0.999 else { return nil }
        // Solve bx(u) = p by bisection (bx monotonic for c1x,c2x in 0...1).
        func bx(_ u: Double) -> Double {
            let v = 1 - u
            return 3 * v * v * u * c1x + 3 * v * u * u * c2x + u * u * u
        }
        var lo = 0.0, hi = 1.0, u = p
        for _ in 0..<40 {
            if bx(u) < p { lo = u } else { hi = u }
            u = (lo + hi) / 2
        }
        func lerp(_ a: Double, _ b: Double) -> Double { a + (b - a) * u }
        // Control points P0(0,0) P1(c1) P2(c2) P3(1,1).
        let q1x = lerp(0, c1x), q1y = lerp(0, c1y)
        let mx = lerp(c1x, c2x), my = lerp(c1y, c2y)
        let q2x = lerp(q1x, mx), q2y = lerp(q1y, my)
        let r2x = lerp(c2x, 1), r2y = lerp(c2y, 1)
        let r1x = lerp(mx, r2x), r1y = lerp(my, r2y)
        let px = lerp(q2x, r1x), py = lerp(q2y, r1y)  // point on curve
        guard px > 0.001, px < 0.999, py > 0.0001, py < 0.9999 else { return nil }
        let left = JEEasing(kind: "custom",
                            c1x: q1x / px, c1y: q1y / py,
                            c2x: q2x / px, c2y: q2y / py)
        let right = JEEasing(kind: "custom",
                             c1x: (r1x - px) / (1 - px),
                             c1y: (r1y - py) / (1 - py),
                             c2x: (r2x - px) / (1 - px),
                             c2y: (r2y - py) / (1 - py))
        // Extreme custom curves subdivide to x controls outside
        // 0...1; clamping them rewrites the motion (verified error
        // up to 0.27 of segment). Refuse like the y guard below.
        for e in [left, right] {
            guard (0...1).contains(e.c1x), (0...1).contains(e.c2x)
            else { return nil }
        }
        // Overshoot curves near py=0/1 subdivide into c1y/c2y in the
        // thousands; sanitize clamps to -2...3 on relaunch and the
        // motion collapses. Refuse; caller keeps original easing.
        for e in [left, right] {
            guard (-2...3).contains(e.c1y), (-2...3).contains(e.c2y)
            else { return nil }
        }
        return (left, right)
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

struct MaskPoint: Codable, Equatable {
    var x: Double = 0.5   // fraction of composition width
    var y: Double = 0.5   // fraction of composition height
}

extension MaskPoint {
    enum CodingKeys: String, CodingKey { case x, y }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        x = ((try? c.decodeIfPresent(Double.self, forKey: .x)) ?? nil) ?? 0.5
        y = ((try? c.decodeIfPresent(Double.self, forKey: .y)) ?? nil) ?? 0.5
    }
}

struct JEMask: Codable, Equatable, Identifiable {
    var id: UUID = UUID()
    var shape: String = "ellipse"   // rect|ellipse|triangle|diamond|pen
    var points: [MaskPoint] = []    // pen-mask vertices (shape == "pen")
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
    var fileName: String? = nil   // e.g. imported .cube LUT in Documents/Media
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
    var extraMasks: [JEMask] = []   // additional masks, applied in order
    var masksEnabled: Bool = true   // master mask toggle (settings kept)
    var effectsEnabled: Bool = true // AE fx switch: all effects off, settings kept
    var linkScale: Bool = true     // AE chain-link: Scale X/Y move together
    var enabled: Bool = true
    var solo: Bool = false
    var locked: Bool = false
    var guideLayer: Bool = false // AE Guide Layer: preview only, never exported
    var shy: Bool = false        // AE Shy: hidden from timeline when Hide Shy is on
    var parentID: UUID? = nil       // parenting: follow a null/other layer
    var motionBlur: Bool = false
    var letterSpacing: Double = 0
    var fontName: String = "System Heavy"
    var textAlignment: String = "center"   // left | center | right
    var textStrokeWidth: Double = 2
    var textShadow: Bool = true
    var muted: Bool = false
    var volume: Double = 1.0
    var hasAudio: Bool? = nil   // nil = unknown (old project); false = silent clip
    // Track matte: use the layer above as alpha/luma matte (tutorial staple).
    var matteMode: String = "none"      // none|alpha|alphaInvert|luma|lumaInvert
    // Per-character text animator preset.
    var textAnim: String = "none"       // none|typewriter|rise|fade|bounce
    // loopOut expression preset for keyframe tracks.
    var loopMode: String = "none"       // none|cycle|pingpong
    var audioFadeIn: Double = 0         // clip audio fade seconds
    var audioFadeOut: Double = 0
    var shapeType: String = "rect"      // rect|ellipse|star (shape layers)
    var shapeStrokeWidth: Double = 8
    // Freeform time-remap keyframes: time = layer-local, value = source sec.
    var timeRemapKeyframes: [JEKeyframe] = []

    var end: Double { start + duration }

    func isActive(at t: Double) -> Bool { enabled && t >= start && t < end }

    /// Value of a transform property at layer-local time, keyframes applied.
    func value(_ p: TransformProperty, atLocalTime t: Double) -> Double {
        keyframedValue(key: p.rawValue, fallback: transform.value(for: p), atLocalTime: t)
    }

    /// Generic keyframed value (transform properties and effect params).
    func keyframedValue(key: String, fallback: Double, atLocalTime t: Double) -> Double {
        // Non-finite keyframes poison sorts (comparator not a
        // strict weak ordering) and interpolate to NaN.
        let rawKfs = keyframes[key] ?? []
        let kfs = rawKfs.contains { !$0.time.isFinite || !$0.value.isFinite }
            ? rawKfs.filter { $0.time.isFinite && $0.value.isFinite }
            : rawKfs
        guard !kfs.isEmpty else { return fallback }
        // Writers + sanitize keep tracks sorted. Verify fully for
        // small tracks, sample long ones (endpoints + stride): a
        // reversed 100-kf track evaluated as its last value.
        let looksSorted: Bool
        if kfs.count <= 32 {
            looksSorted = zip(kfs, kfs.dropFirst())
                .allSatisfy { $0.time <= $1.time }
        } else {
            var ok = kfs.first!.time <= kfs.last!.time
            var i = 0
            while ok, i + 16 < kfs.count {
                ok = kfs[i].time <= kfs[i + 16].time
                i += 16
            }
            looksSorted = ok
        }
        let sorted = looksSorted ? kfs : kfs.sorted { $0.time < $1.time }
        var t = t
        if !t.isFinite { t = t > 0 ? sorted[sorted.count - 1].time : sorted[0].time }
        // loopOut("cycle"/"pingpong") expression preset.
        if loopMode == "cycle" || loopMode == "pingpong", sorted.count >= 2, t > sorted[sorted.count - 1].time {
            let first = sorted[0].time, last = sorted[sorted.count - 1].time
            let span = last - first
            if span > 0.001 {
                let rel = (t - first).truncatingRemainder(dividingBy: loopMode == "pingpong" ? span * 2 : span)
                t = loopMode == "pingpong"
                    ? first + (rel <= span ? rel : span * 2 - rel)
                    : first + rel
            }
        }
        if t <= sorted[0].time {
            // Duplicates at the first time: last wins, matching
            // sanitize dedupe and the binary search below.
            return sorted.last(where: { $0.time == sorted[0].time })?.value
                ?? sorted[0].value
        }
        if t >= sorted[sorted.count - 1].time { return sorted[sorted.count - 1].value }
        // Binary search the segment (evaluated every frame per track;
        // long converted-audio tracks can hold hundreds of keyframes).
        var lo = 0, hi = sorted.count
        while lo < hi {
            let mid = (lo + hi) / 2
            // <= : land past duplicates so the last duplicate wins,
            // matching sanitize dedupe (first-wins evaluated
            // differently before vs after relaunch).
            if sorted[mid].time <= t { lo = mid + 1 } else { hi = mid }
        }
        let i = max(0, lo - 1)
        guard i < sorted.count - 1 else { return sorted[sorted.count - 1].value }
        let a = sorted[i], b = sorted[i + 1]
        let span = max(b.time - a.time, 0.0001)
        let progress = a.easing.apply((t - a.time) / span)
        return a.value + (b.value - a.value) * progress
    }

    static func effectKey(_ effectID: UUID, _ param: String) -> String {
        "fx.\(effectID.uuidString).\(param)"
    }

    /// Effect with intensity/secondary replaced by keyframed values.
    func evaluatedEffect(_ effect: JEEffect, atLocalTime t: Double) -> JEEffect {
        var e = effect
        // Fast path: no keyframe tracks at all (the common case) —
        // skip building UUID dictionary keys every frame per effect.
        if !keyframes.isEmpty {
            e.intensity = keyframedValue(key: Self.effectKey(effect.id, "intensity"),
                                         fallback: effect.intensity, atLocalTime: t)
            e.secondary = keyframedValue(key: Self.effectKey(effect.id, "secondary"),
                                         fallback: effect.secondary, atLocalTime: t)
        }
        if let spec = EffectCatalog.spec(e.type) {
            e.intensity = e.intensity.isFinite
                ? min(max(e.intensity, spec.paramRange.lowerBound), spec.paramRange.upperBound)
                : spec.paramDefault
            e.secondary = e.secondary.isFinite
                ? min(max(e.secondary, spec.secondaryRange.lowerBound), spec.secondaryRange.upperBound)
                : spec.secondaryDefault
        } else {
            e.intensity = min(max(e.intensity.isFinite ? e.intensity : 0, -10000), 10000)
            e.secondary = min(max(e.secondary.isFinite ? e.secondary : 0, -10000), 10000)
        }
        return e
    }

    func evaluatedTransform(atLocalTime t: Double) -> JETransform {
        // NaN base -> sanitize defaults, not 0 (0 scale/opacity
        // collapsed the layer invisibly at the origin).
        func fallbackDefault(_ p: TransformProperty) -> Double {
            switch p {
            case .anchorX, .anchorY: return 0.5
            case .positionX: return 540
            case .positionY: return 960
            case .scaleX, .scaleY, .opacity: return 100
            case .rotation: return 0
            }
        }
        var tr = transform
        if keyframes.isEmpty {
            // Fast path (common case): clamp base only, no
            // per-property dictionary lookups every frame.
            for p in TransformProperty.allCases {
                let base = transform.value(for: p)
                tr.set(base.isFinite ? min(max(base, -10000), 10000)
                       : fallbackDefault(p), for: p)
            }
        } else {
        for p in TransformProperty.allCases {
            let v = value(p, atLocalTime: t)
            // Non-finite falls back to the base value, not 0 (0 scale/
            // opacity collapsed the layer invisibly at the origin).
            let base = transform.value(for: p)
            tr.set(v.isFinite ? min(max(v, -10000), 10000)
                   : (base.isFinite ? base : fallbackDefault(p)), for: p)
        }
        }
        tr.scaleX = min(max(tr.scaleX, -1000), 1000)
        tr.scaleY = min(max(tr.scaleY, -1000), 1000)
        tr.opacity = min(max(tr.opacity, 0), 100)
        tr.rotation = min(max(tr.rotation, -3600), 3600)
        tr.anchorX = min(max(tr.anchorX, -2), 3)
        tr.anchorY = min(max(tr.anchorY, -2), 3)
        tr.positionX = min(max(tr.positionX, -8192), 8192)
        tr.positionY = min(max(tr.positionY, -8192), 8192)
        return tr
    }
}

struct JEAudio: Codable, Equatable {
    var fileName: String
    var name: String
    var sourceDuration: Double = 0
    var start: Double = 0
    var trimStart: Double = 0
    var trimEnd: Double = 0  // seconds trimmed off the song's end
    var volume: Double = 1.0
    var fadeIn: Double = 0
    var fadeOut: Double = 0
}

struct JEProject: Codable, Equatable {
    var name: String = "Untitled Edit"
    var width: Int = 1080
    var height: Int = 1920
    var fps: Int = 30
    var layers: [JELayer] = []          // index 0 = front (top of timeline stack)
    var audio: JEAudio? = nil
    var beats: [Double] = []
    var markers: [Double] = []          // composition markers (M key in AE)
    var workStart: Double? = nil        // work area / export range
    var workEnd: Double? = nil
    var fixedDuration: Double? = nil    // Composition Settings duration

    var compSize: CGSize { CGSize(width: width, height: height) }
    /// Longest-edge cap when decoding still-image layers. 2x the comp's
    /// longest edge keeps zoom/punch-in headroom; 4096 ceiling stops a
    /// 48MP+ photo decoding at full size on every composition rebuild.
    var stillImageMaxDimension: Int {
        min(4096, max(1024, min(max(max(width, height), 16), 4096) * 2))
    }
    var duration: Double {
        if let fixedDuration, fixedDuration.isFinite, fixedDuration > 0 {
            return min(fixedDuration, 3600)
        }
        // Single-pass max, no array allocations: duration is read
        // ~500x/tick via timeline geometry (cycle 1217).
        var layerEnd = 0.0
        for l in layers where l.end.isFinite && l.end > layerEnd {
            layerEnd = l.end
        }
        let audioEnd = audio.map { $0.start + max(0, $0.sourceDuration - $0.trimStart - $0.trimEnd) } ?? 0
        let safeAudioEnd = audioEnd.isFinite ? audioEnd : 0
        // Song is trimmed to the comp; it must not extend it with black tail.
        // No 3s floor when layers exist: a 1.5s edit must export 1.5s.
        return layerEnd > 0 ? min(layerEnd, 3600) : max(3, min(safeAudioEnd, 3600))
    }
}

/// Decode-expansion guard: structural { [ , tokens outside JSON
/// strings proxy element count. String contents must not count —
/// legit max-size text layers full of commas would otherwise be
/// quarantined as "oversize" on relaunch (data loss).
func jsonDecodeExpansionRisk(_ data: Data) -> Bool {
    var tokens = 0
    var inString = false
    var escaped = false
    for byte in data {
        if inString {
            if escaped { escaped = false }
            else if byte == 0x5C { escaped = true }        // backslash
            else if byte == 0x22 { inString = false }      // closing quote
            continue
        }
        if byte == 0x22 { inString = true }
        else if byte == 0x7B || byte == 0x5B || byte == 0x2C {
            tokens += 1  // { [ ,
            if tokens > 1_200_000 { return true }
        }
    }
    return false
}

/// Preset name uniquified within the 60-char load cap: appending
/// " 2" to a 60-char name then truncating on relaunch recreated
/// duplicate names.
func uniquePresetName(_ raw: String, taken: Set<String>) -> String {
    var base = String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
    if base.isEmpty { base = "My Preset" }
    let takenLower = Set(taken.map { $0.lowercased() })
    if !takenLower.contains(base.lowercased()) { return base }
    var n = 2
    while true {
        let suffix = " \(n)"
        let candidate = String(base.prefix(60 - suffix.count)) + suffix
        if !takenLower.contains(candidate.lowercased()) { return candidate }
        n += 1
    }
}

/// Bake output size: area cap (1080x1920) + per-side cap 4096,
/// even dimensions, aspect preserved. Nil when scaling would
/// crush a side below 2px (extreme panorama): refusing keeps the
/// original clip instead of a distorted bake.
func bakeDimensions(width: Int, height: Int) -> (width: Int, height: Int)? {
    guard width >= 2, height >= 2, width <= 16384, height <= 16384
    else { return nil }
    let maxPixels = 1080.0 * 1920.0
    let pixels = Double(width) * Double(height)
    let s = min(pixels > maxPixels ? sqrt(maxPixels / pixels) : 1,
                4096.0 / Double(width), 4096.0 / Double(height))
    var w = width, h = height
    if s < 1 {
        w = Int(Double(width) * s)
        h = Int(Double(height) * s)
    }
    guard w >= 2, h >= 2 else { return nil }
    return (max(2, w - w % 2), max(2, h - h % 2))
}

/// Bare media filename from a stored path: split on / AND \,
/// reject empty/all-dots ("..." slipped past "."/".." checks and
/// became phantom media). Nil = no usable file.
func safeMediaFileName(_ raw: String, cap: Int = 160) -> String? {
    let base = raw.split(whereSeparator: { $0 == "/" || $0 == "\\" })
        .last.map(String.init) ?? ""
    // Trim + strip control chars: " clip.mp4 " / NUL names passed
    // through and became phantom missing media. Negative cap
    // trapped prefix().
    let cleaned = base.trimmingCharacters(in: .whitespacesAndNewlines)
        .filter { !$0.unicodeScalars.contains {
            CharacterSet.controlCharacters.contains($0)
                || $0.properties.generalCategory == .format } }
    // Grapheme cap preserves extension like the byte cap below:
    // prefix() alone turned "clip.mp4" cap 5 into phantom "clip."
    // and stripped ".cube" at the 120-char effect-sanitize cap.
    var name = cleaned
    if name.count > max(0, cap) {
        let ext = (name as NSString).pathExtension
        let suffix = ext.isEmpty ? "" : "." + ext
        if !suffix.isEmpty, suffix.count < max(0, cap) {
            name = String(name.dropLast(suffix.count)
                .prefix(max(0, cap) - suffix.count)) + suffix
        } else {
            name = String(name.prefix(max(0, cap)))
        }
    }
    // Byte cap too: 160 emoji graphemes exceed the 255-byte FS
    // limit; truncate the stem, keep the extension.
    if name.utf8.count > 200 {
        let ext = (name as NSString).pathExtension
        let suffix = ext.isEmpty ? "" : "." + ext
        var stem = ext.isEmpty ? name
            : String(name.dropLast(suffix.count))
        while stem.utf8.count + suffix.utf8.count > 200, !stem.isEmpty {
            stem.removeLast()
        }
        name = stem + suffix
    }
    if name.isEmpty || name.allSatisfy({ $0 == "." }) { return nil }
    // Leading-dot (hidden) or extension-only names are phantoms;
    // an over-long extension alone can exceed the FS byte limit.
    if name.hasPrefix(".") || name.hasSuffix(".") { return nil }
    if name.utf8.count > 200 { return nil }
    return name
}

/// Progress fraction -> whole percent, trap-safe: Int(NaN/inf)
/// crashes, and progress sources can report non-finite values.
func percentValue(_ p: Double) -> Int {
    p.isFinite ? Int((min(max(p, 0), 1) * 100).rounded()) : 0
}

/// Speed entry parse: "0.5"/"0.5x" = speed, "200%" = AE stretch
/// percent (half speed). Nil for junk/non-positive/non-finite.
func parseSpeedEntry(_ raw: String) -> Double? {
    // Internal spaces too: "0.5 x" / "200 %" are natural entries.
    let t = raw.replacingOccurrences(of: ",", with: ".")
        .filter { !$0.isWhitespace }.lowercased()
    // Prefix only: contains("0x") also rejected "0.10x"/"10x".
    let core = t.hasSuffix("%") || t.hasSuffix("x") ? String(t.dropLast()) : t
    if core.hasPrefix("0x") || core.hasPrefix("-0x")
        || core.hasPrefix("+0x") { return nil }
    let v: Double? = t.hasSuffix("%")
        ? Double(t.dropLast()).flatMap { $0 > 0 ? 100 / $0 : nil }
        : Double(t.hasSuffix("x") ? String(t.dropLast()) : t)
    guard let v, v.isFinite, v > 0 else { return nil }
    return v
}

/// Speed change keeping the same source range. Duration floor matches
/// sanitize (0.05); when the floor bites, effective speed is reduced
/// so duration*speed (the source range) never drifts/inflates.
func rescaledSpeed(duration: Double, speed: Double,
                   newSpeed: Double) -> (duration: Double, speed: Double) {
    let rawLen = duration * speed
    let sourceLen = rawLen.isFinite ? min(max(0.01, rawLen), 14400) : 0.01
    let target = min(max(newSpeed.isFinite ? newSpeed : 1, 0.1), 4)
    let newDuration = min(3600, max(0.05, sourceLen / target))
    return (newDuration, sourceLen / newDuration)
}

/// Insertion range for a track whose timeRange may start after 0
/// (edit-list/start-offset files): inserting before track start
/// fails or throws. Returns source start, seconds skipped at the
/// head, and usable source length; nil when nothing is usable.
func trackInsertRange(trimStart: Double, wantedSourceLen: Double,
                      trackStart: Double, trackEnd: Double,
                      timelineRoomSource: Double)
    -> (srcStart: Double, skipped: Double, sourceLen: Double)? {
    guard trimStart.isFinite, wantedSourceLen.isFinite,
          trackStart.isFinite, trackEnd.isFinite,
          timelineRoomSource.isFinite else { return nil }
    let srcStart = max(trimStart, trackStart)
    let skipped = srcStart - trimStart
    let sourceLen = min(wantedSourceLen - skipped,
                        trackEnd - srcStart,
                        timelineRoomSource - skipped)
    guard sourceLen > 0.01 else { return nil }
    return (srcStart, skipped, sourceLen)
}

/// Output fps for a bake (reverse/ramp/freeze/custom). Short clips keep
/// comp fps; long clips step down so total frames stay bounded
/// (~900 target, hard ceiling ~3600) instead of baking for hours.
func bakeOutputFPS(duration: Double, fps: Int) -> Int {
    let fps = min(max(fps, 1), 240)
    guard duration.isFinite, duration >= 0.05 else { return fps }
    let byTarget = Int(900.0 / duration)
    let byCeiling = Int(3600.0 / duration)
    return max(1, min(fps, max(byTarget, min(8, byCeiling))))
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
                   secondaryName: "Contrast (100 = neutral)", secondaryRange: 0...200, secondaryDefault: 100),
        EffectSpec(type: "hueSaturation", name: "Hue/Saturation", category: "Color Correction",
                   paramName: "Master Hue °", paramRange: -180...180, paramDefault: 0,
                   secondaryName: "Master Saturation (100 = neutral)", secondaryRange: 0...300, secondaryDefault: 100),
        EffectSpec(type: "tint", name: "Tint", category: "Color Correction",
                   paramName: "Amount to Tint %", paramRange: 0...100, paramDefault: 50,
                   secondaryName: "Tint Hue ° (Map White To)", secondaryRange: 0...360, secondaryDefault: 210),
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
                   paramName: "Blur Length", paramRange: 0...120, paramDefault: 25,
                   secondaryName: "Direction °", secondaryRange: -180...180, secondaryDefault: 0),
        EffectSpec(type: "twirl", name: "Twirl", category: "Distort",
                   paramName: "Angle °", paramRange: -720...720, paramDefault: 180,
                   secondaryName: "Radius", secondaryRange: 50...900, secondaryDefault: 420),
        EffectSpec(type: "dropShadow", name: "Drop Shadow", category: "Perspective",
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
        EffectSpec(type: "posterize", name: "Posterize (Color Levels)", category: "Stylize",
                   paramName: "Levels", paramRange: 0...32, paramDefault: 8,
                   secondaryName: nil, secondaryRange: 0...1, secondaryDefault: 0),
        EffectSpec(type: "mosaic", name: "Mosaic / Pixelate", category: "Stylize",
                   paramName: "Block Size", paramRange: 0...80, paramDefault: 18,
                   secondaryName: nil, secondaryRange: 0...1, secondaryDefault: 0),
        EffectSpec(type: "slideIn", name: "Slide In (from left, on layer start)", category: "Transition",
                   paramName: "Distance px", paramRange: 0...1080, paramDefault: 540,
                   secondaryName: "Decay sec", secondaryRange: 0.05...1.5, secondaryDefault: 0.35),
        EffectSpec(type: "spinIn", name: "Spin In (on layer start)", category: "Transition",
                   paramName: "Spin °", paramRange: -720...720, paramDefault: 180,
                   secondaryName: "Decay sec", secondaryRange: 0.05...1.5, secondaryDefault: 0.4),
        EffectSpec(type: "fadeInOut", name: "Fade In / Out", category: "Transition",
                   paramName: "Fade sec", paramRange: 0...2, paramDefault: 0.3,
                   secondaryName: nil, secondaryRange: 0...1, secondaryDefault: 0),
        EffectSpec(type: "chromaKey", name: "Chroma Key (Keylight-style)", category: "Keying",
                   paramName: "Tolerance %", paramRange: 1...80, paramDefault: 32,
                   secondaryName: "Key Hue °", secondaryRange: 0...360, secondaryDefault: 120),
        EffectSpec(type: "bulge", name: "Bulge / Pinch", category: "Distort",
                   paramName: "Amount %", paramRange: -100...100, paramDefault: 45,
                   secondaryName: "Radius", secondaryRange: 50...900, secondaryDefault: 420),
        EffectSpec(type: "zoomBlur", name: "Radial Blur (Zoom)", category: "Blur & Sharpen",
                   paramName: "Amount", paramRange: 0...120, paramDefault: 45,
                   secondaryName: nil, secondaryRange: 0...1, secondaryDefault: 0),
        EffectSpec(type: "bokehBlur", name: "Camera Lens Blur", category: "Blur & Sharpen",
                   paramName: "Radius", paramRange: 0...60, paramDefault: 18,
                   secondaryName: nil, secondaryRange: 0...1, secondaryDefault: 0),
        EffectSpec(type: "unsharp", name: "Unsharp Mask", category: "Blur & Sharpen",
                   paramName: "Amount", paramRange: 0...2, paramDefault: 0.7,
                   secondaryName: "Radius", secondaryRange: 1...40, secondaryDefault: 2.5),
        EffectSpec(type: "deepGlow", name: "Deep Glow", category: "Stylize",
                   paramName: "Glow Intensity", paramRange: 0...2, paramDefault: 0.9,
                   secondaryName: "Threshold %", secondaryRange: 0...95, secondaryDefault: 45),
        EffectSpec(type: "blackWhite", name: "Black & White", category: "Color Correction",
                   paramName: "Amount %", paramRange: 0...100, paramDefault: 100,
                   secondaryName: nil, secondaryRange: 0...1, secondaryDefault: 0),
        EffectSpec(type: "vibrance", name: "Vibrance", category: "Color Correction",
                   paramName: "Amount", paramRange: -1...1, paramDefault: 0.5,
                   secondaryName: nil, secondaryRange: 0...1, secondaryDefault: 0),
        EffectSpec(type: "exposure", name: "Exposure", category: "Color Correction",
                   paramName: "Exposure EV", paramRange: -3...3, paramDefault: 0.6,
                   secondaryName: nil, secondaryRange: 0...1, secondaryDefault: 0),
        EffectSpec(type: "temperature", name: "Temperature", category: "Color Correction",
                   paramName: "Temperature K", paramRange: 2500...9000, paramDefault: 6500,
                   secondaryName: nil, secondaryRange: 0...1, secondaryDefault: 0),
        EffectSpec(type: "lutPreset", name: "LUT Grade", category: "Color Correction",
                   paramName: "Mix %", paramRange: 0...100, paramDefault: 80,
                   secondaryName: "Preset", secondaryRange: 0...3, secondaryDefault: 0),
        EffectSpec(type: "lutFile", name: "LUT (.cube File)", category: "Color Correction",
                   paramName: "Mix %", paramRange: 0...100, paramDefault: 100,
                   secondaryName: nil, secondaryRange: 0...1, secondaryDefault: 0),
        EffectSpec(type: "threshold", name: "Threshold", category: "Stylize",
                   paramName: "Level %", paramRange: 1...99, paramDefault: 50,
                   secondaryName: nil, secondaryRange: 0...1, secondaryDefault: 0),
        EffectSpec(type: "findEdges", name: "Find Edges", category: "Stylize",
                   paramName: "Intensity", paramRange: 0...10, paramDefault: 3,
                   secondaryName: nil, secondaryRange: 0...1, secondaryDefault: 0),
        EffectSpec(type: "kaleidoscope", name: "CC Kaleida", category: "Stylize",
                   paramName: "Segments", paramRange: 1...24, paramDefault: 8,
                   secondaryName: "Angle °", secondaryRange: -180...180, secondaryDefault: 0),
        EffectSpec(type: "mirrorTile", name: "Motion Tile (Mirror Edges)", category: "Stylize",
                   paramName: "Tile Width", paramRange: 60...1080, paramDefault: 420,
                   secondaryName: "Angle °", secondaryRange: -180...180, secondaryDefault: 0),
        EffectSpec(type: "ccLens", name: "CC Lens", category: "Distort",
                   paramName: "Convergence %", paramRange: -100...100, paramDefault: 45,
                   secondaryName: "Radius", secondaryRange: 80...1000, secondaryDefault: 520),
        EffectSpec(type: "fisheye", name: "Warp Fisheye", category: "Distort",
                   paramName: "Bend %", paramRange: -100...100, paramDefault: 55,
                   secondaryName: "Radius", secondaryRange: 80...1000, secondaryDefault: 560),
        EffectSpec(type: "turbulentDisplace", name: "Turbulent Displace", category: "Distort",
                   paramName: "Amplitude px", paramRange: 0...160, paramDefault: 55,
                   secondaryName: "Size", secondaryRange: 1...40, secondaryDefault: 10),
        EffectSpec(type: "waveWarp", name: "Wave Warp", category: "Distort",
                   paramName: "Wave Height px", paramRange: 0...120, paramDefault: 36,
                   secondaryName: "Wave Width", secondaryRange: 20...500, secondaryDefault: 160),
        EffectSpec(type: "tilt3d", name: "3D Tilt (Rotate X/Y)", category: "Distort",
                   paramName: "Rotate Y °", paramRange: -60...60, paramDefault: 24,
                   secondaryName: "Rotate X °", secondaryRange: -60...60, secondaryDefault: 0),
        EffectSpec(type: "lumaKey", name: "Luma Key", category: "Keying",
                   paramName: "Threshold %", paramRange: 1...95, paramDefault: 35,
                   secondaryName: "Edge Feather %", secondaryRange: 1...60, secondaryDefault: 18),
        EffectSpec(type: "choker", name: "Simple Choker", category: "Matte",
                   paramName: "Choke Matte px (- shrink)", paramRange: -40...40, paramDefault: -6,
                   secondaryName: nil, secondaryRange: 0...1, secondaryDefault: 0),
        EffectSpec(type: "fill", name: "Fill", category: "Generate",
                   paramName: "Amount %", paramRange: 0...100, paramDefault: 70,
                   secondaryName: "Fill Color Hue °", secondaryRange: 0...360, secondaryDefault: 265),
        EffectSpec(type: "letterbox", name: "Letterbox Bars", category: "Stylize",
                   paramName: "Bar Height %", paramRange: 0...35, paramDefault: 11,
                   secondaryName: nil, secondaryRange: 0...1, secondaryDefault: 0),
        EffectSpec(type: "lightLeak", name: "Light Leak", category: "Generate",
                   paramName: "Intensity %", paramRange: 0...100, paramDefault: 65,
                   secondaryName: "Hue °", secondaryRange: 0...360, secondaryDefault: 28),
        EffectSpec(type: "oldFilm", name: "Old Film", category: "Stylize",
                   paramName: "Amount %", paramRange: 0...100, paramDefault: 70,
                   secondaryName: nil, secondaryRange: 0...1, secondaryDefault: 0),
        EffectSpec(type: "dip", name: "Dip to Black / White", category: "Transition",
                   paramName: "Dip sec", paramRange: 0...2, paramDefault: 0.35,
                   secondaryName: "0=Black 1=White", secondaryRange: 0...1, secondaryDefault: 0),
        EffectSpec(type: "whipPan", name: "Whip Pan Blur (on layer start)", category: "Transition",
                   paramName: "Blur px", paramRange: 0...160, paramDefault: 70,
                   secondaryName: "Decay sec", secondaryRange: 0.05...1.5, secondaryDefault: 0.3),
        EffectSpec(type: "strobe", name: "Strobe / Flicker", category: "Transition",
                   paramName: "Rate Hz", paramRange: 1...30, paramDefault: 10,
                   secondaryName: "Depth %", secondaryRange: 0...100, secondaryDefault: 85),
        EffectSpec(type: "wiggle", name: "Wiggle (expression)", category: "Distort",
                   paramName: "Amount px", paramRange: 0...160, paramDefault: 28,
                   secondaryName: "Frequency Hz", secondaryRange: 0.2...12, secondaryDefault: 2.5),
        EffectSpec(type: "bounce", name: "Scale Bounce (on layer start)", category: "Transition",
                   paramName: "Bounce %", paramRange: 0...120, paramDefault: 45,
                   secondaryName: "Decay sec", secondaryRange: 0.1...2, secondaryDefault: 0.6),
    ]
    private static let byType: [String: EffectSpec] = Dictionary(
        all.map { ($0.type, $0) }, uniquingKeysWith: { first, _ in first })
    static func spec(_ type: String) -> EffectSpec? { byType[type] }
    /// Tutorial/plugin aliases so searching the name a tutorial uses
    /// (Keylight, S_Shake, Apply Color LUT…) finds our equivalent.
    static func aliases(for type: String) -> String {
        switch type {
        case "chromaKey": return "keylight green screen blue screen keying spill suppressor color key remove background remove bg auto cutout custom cutout background remover removing advanced spill suppressor key cleaner primatte ultra key linear color key"
        case "fisheye", "ccLens": return "optics compensation lens distortion"
        case "temperature": return "lumetri color temperature tint filter adjust white balance warm cool cold photo filter"
        case "vibrance": return "lumetri color filter adjust"
        case "gaussianBlur": return "fast box blur gaussian blur blur face background blur"
        case "shake": return "s_shake sapphire camera shake animation combo glitch twitch impact beat transition"
        case "lutFile": return "apply color lut color lookup magic bullet filmconvert dehancer filter utility 3d lut"
        case "lutPreset": return "apply color lut color lookup magic bullet filmconvert dehancer filter utility 3d lut teal orange faded film vivid cold"
        case "rgbSplit": return "chromatic aberration fringing glitch twitch shift channels"
        case "zoomBlur": return "radial zoom cc radial blur radial fast blur motion blur rsmb reelsmart cc force motion blur pixel motion blur"
        case "directionalBlur": return "motion blur rsmb reelsmart cc force motion blur pixel motion blur"
        case "deepGlow", "glow": return "s_glow glow sapphire saber neon halation bloom soft glow dreamy glow diffusion deepglow"
        case "lightLeak": return "lens flare optical flares flare shine light rays cc light rays"
        case "turbulentDisplace": return "turbulent displace displacement map warp s_distort turbulentdisplace"
        case "mirrorTile": return "motion tile mirror motiontile"
        case "wiggle": return "expression wiggle"
        case "kaleidoscope": return "kaleida kaleidoscope mirror"
        case "grain": return "noise film grain add grain adjust filter lumetri"
        case "mosaic": return "pixelate mosaic censor pixelate face"
        case "bokehBlur": return "camera lens blur bokeh background blur portrait blur depth of field rack focus blur face tilt shift miniature defocus"
        case "choker": return "simple choker matte choke refine hard matte refine soft matte set matte"
        case "bounce": return "animation combo bounce in elastic pop"
        case "slideIn": return "animation combo"
        case "spinIn": return "animation combo rotate rotation"
        case "fadeInOut": return "animation combo dissolve cross dissolve crossfade opacity"
        case "hueSaturation": return "hsl colorize adjust filter hue shift lumetri saturation"
        case "curves": return "rgb curves adjust filter lumetri color balance color wheels selective color"
        case "brightnessContrast": return "adjust filter brilliance lumetri exposure contrast"
        case "levels": return "adjust filter highlights shadows whites blacks fade lumetri color balance color wheels selective color"
        case "exposure": return "adjust filter lumetri exposure"
        case "sharpen", "unsharp": return "adjust filter clarity texture lumetri sharpen"
        case "vignette": return "adjust filter lumetri vignette"
        case "tilt3d": return "3d layer x rotation y rotation orientation"
        case "flash", "whipPan": return "animation combo"
        case "strobe": return "animation combo glitch twitch strobe light"
        case "zoomPunch": return "animation zoom in zoom out punch out"
        case "dip": return "fade"
        case "blackWhite": return "grayscale greyscale monochrome desaturate blackwhite"
        case "invert": return "negative invert color"
        case "sepia": return "photo filter vintage retro"
        case "tint": return "tritone duotone lumetri tint temperature"
        case "lumaKey": return "extract"
        case "waveWarp": return "wavewarp"
        case "findEdges": return "findedges"
        case "oldFilm": return "vhs film damage dust scratches"
        case "letterbox": return "cinematic bars black bars crop bars"
        default: return ""
        }
    }
    /// Tokenized search: every word must match name/category/
    /// aliases/parameter names, so tutorial phrases ("sapphire
    /// shake", "glow radius", "choke matte") find their effect.
    /// Normalized search haystacks, built once (cycle 1219):
    /// matches() runs 56x per tick while searching during playback.
    private static let haystacks: [String: String] = {
        var out: [String: String] = [:]
        for spec in all {
            out[spec.type] = (spec.name + " " + spec.category + " "
                + aliases(for: spec.type) + " " + spec.paramName
                + " " + (spec.secondaryName ?? ""))
                .lowercased()
                .replacingOccurrences(of: "&", with: " and ")
                .replacingOccurrences(of: "/", with: " ")
        }
        return out
    }()
    static func matches(_ spec: EffectSpec, query: String) -> Bool {
        func norm(_ s: String) -> String {
            s.lowercased()
                .replacingOccurrences(of: "&", with: " and ")
                .replacingOccurrences(of: "/", with: " ")
        }
        let hay = haystacks[spec.type] ?? norm(spec.name + " " + spec.category + " "
                   + aliases(for: spec.type) + " " + spec.paramName
                   + " " + (spec.secondaryName ?? ""))
        // Cap pasted mega-queries: tokenizing 1MB x 56 specs per
        // body pass hangs search (cycle 1221).
        return norm(String(query.prefix(200)))
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .prefix(8)
            .map { tok -> String in
                var t = String(tok)
                if t.count > 3, t.hasSuffix("s") { t = String(t.dropLast()) }
                if t == "colour" { t = "color" }
                if t == "grading" { t = "grade" }
                return t
            }
            .filter { !["effect", "and", "the", "a", "an"].contains($0) }
            .allSatisfy { hay.contains($0) }
    }
    static var categories: [String] {
        // Alphabetical, like AE's Effect menu (cycle 1216).
        Array(Set(all.map { $0.category })).sorted()
    }
    static let blendModes = ["normal", "multiply", "screen", "overlay", "softLight",
                             "hardLight", "lighten", "darken", "difference", "add", "subtract",
                             "colorDodge", "colorBurn", "exclusion", "divide",
                             "hue", "saturation", "color", "luminosity"]
    static func blendModeLabel(_ mode: String) -> String {
        switch mode {
        case "softLight": return "Soft Light"
        case "hardLight": return "Hard Light"
        case "colorDodge": return "Color Dodge"
        case "colorBurn": return "Color Burn"
        case "add": return "Linear Dodge (Add)"
        default: return mode.capitalized
        }
    }
}


// MARK: - Pure logic (unit-tested in CI via Tests/main.swift)

enum TimeRemapCurve {
    /// Maps output progress p (0...1) to source progress for bake modes.
    static func mapped(mode: String, p: Double) -> Double {
        let p = p.isFinite ? min(max(p, 0), 1) : 0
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

/// Freeform time remapping: keyframes map layer-local time -> source time.
enum TimeRemapMapping {
    static func sourceTime(keyframes: [JEKeyframe], local: Double,
                           fallback: Double) -> Double {
        guard !keyframes.isEmpty else { return fallback }
        // Dedupe duplicate times last-wins (sanitize semantics);
        // first segment match otherwise evaluated the first value.
        var deduped: [JEKeyframe] = []
        for kf in keyframes.sorted(by: { $0.time < $1.time }) {
            if let last = deduped.last, last.time == kf.time {
                deduped[deduped.count - 1] = kf
            } else { deduped.append(kf) }
        }
        let sorted = deduped
        if local <= sorted[0].time { return sorted[0].value }
        if local >= sorted[sorted.count - 1].time {
            return sorted[sorted.count - 1].value
        }
        for i in 0..<(sorted.count - 1) {
            let a = sorted[i], b = sorted[i + 1]
            if local >= a.time && local <= b.time {
                let span = max(b.time - a.time, 0.0001)
                let p = a.easing.apply((local - a.time) / span)
                return a.value + (b.value - a.value) * p
            }
        }
        return fallback
    }
    /// Instantaneous playback speed (source sec per comp sec) at local time.
    static func speed(keyframes: [JEKeyframe], local: Double) -> Double {
        guard local.isFinite else { return 0 }
        let e = 0.01
        // One-sided at the ends: central difference past the last
        // keyframe reads the clamped region and halves true speed.
        let times = keyframes.map { $0.time }.filter { $0.isFinite }
        let firstT = times.min() ?? 0, lastT = times.max() ?? local
        // Outside the keyframed range source time is frozen: speed 0,
        // not the edge segment's speed slid back into range.
        guard local >= firstT, local <= lastT else { return 0 }
        var lo = max(firstT, local - e), hi = min(lastT, local + e)
        // At a keyframe, report the outgoing segment's speed, not
        // the average across the kink (hold segment read 5050%).
        if local < lastT - 0.001,
           times.contains(where: { abs($0 - local) < 0.001 }) {
            lo = local; hi = min(lastT, local + e)
        }
        if hi - lo < 0.0001 { lo = max(firstT, hi - e); hi = min(lastT, lo + e) }
        let a = sourceTime(keyframes: keyframes, local: lo, fallback: 0)
        let b = sourceTime(keyframes: keyframes, local: hi, fallback: 0)
        return (b - a) / max(hi - lo, 0.0001)
    }
}

/// Geometric (transform-space) effect contributions, pure and unit-tested.
/// Shake is S_Shake-style: smooth seeded noise (not white jitter) driving
/// position, rotation and zoom together.
enum GeometricEffects {
    struct Contribution: Equatable {
        var offsetX = 0.0
        var offsetY = 0.0
        var extraScale = 1.0
        var rotation = 0.0
        var opacity = 1.0
    }
    static func hash(_ v: Double) -> Double {
        let s = sin(v) * 43758.5453
        return s - floor(s)
    }
    /// Smooth 1D value noise in -1...1.
    static func noise(_ x: Double, seed: Double) -> Double {
        let i = floor(x)
        let f = x - i
        let u = f * f * (3 - 2 * f)
        let a = hash(i * 127.1 + seed * 311.7)
        let b = hash((i + 1) * 127.1 + seed * 311.7)
        return (a + (b - a) * u) * 2 - 1
    }
    static func contribution(type: String, intensity: Double, secondary: Double,
                             local: Double, duration: Double) -> Contribution {
        // Bound, not just finite-check: 1e308 intensity made
        // offsets/extraScale inf; uncapped local fed noise(inf).
        // 1200: slideIn catalog range tops at 1080 (was clamped
        // to 1000, slider top unreachable).
        let intensity = intensity.isFinite
            ? min(max(intensity, -1200), 1200) : 0
        let secondary = secondary.isFinite
            ? min(max(secondary, -1000), 1000) : 0
        let local = local.isFinite ? min(max(0, local), 3600) : 0
        let duration = duration.isFinite ? min(max(0, duration), 3600) : 0
        var c = Contribution()
        switch type {
        case "shake":
            let freq = 2 + max(1, min(60, secondary)) * 0.35
            let t = local * freq
            c.offsetX = intensity * noise(t, seed: 1)
            c.offsetY = intensity * noise(t, seed: 2)
            c.rotation = intensity * 0.045 * noise(t, seed: 3)
            c.extraScale = 1 + abs(intensity) * 0.0032  // cover offset+rotation edges even at 720 wide
        case "wiggle":
            let freq = min(max(0.1, secondary), 60)
            let t = min(local, 3600) * freq
            c.offsetX = intensity * noise(t, seed: 11)
            c.offsetY = intensity * noise(t, seed: 12)
            c.rotation = intensity * 0.03 * noise(t, seed: 13)
            c.extraScale = 1 + abs(intensity) * 0.0032
        case "zoomPunch":
            let decay = max(0.05, secondary)
            c.extraScale = 1 + (intensity / 100) * exp(-local / decay * 2.2)
        case "slideIn":
            let decay = max(0.05, secondary)
            c.offsetX = -intensity * exp(-local / decay * 2.2)
        case "spinIn":
            let decay = max(0.05, secondary)
            c.rotation = intensity * exp(-local / decay * 2.2)
        case "fadeInOut":
            // Cap fade at half the layer: short clips never reached
            // full opacity (0.5s clip, 0.3s fade peaked at 83%).
            if intensity > 0.001 {
                let fade = duration > 0
                    ? min(intensity, duration / 2) : intensity
                c.opacity = min(1, local / fade, max(0, (duration - local) / fade))
            }
        case "bounce":
            let decay = max(0.1, secondary)
            let osc = cos(local / decay * Double.pi * 3) * exp(-local / decay * 2)
            c.extraScale = max(0.05, 1 + (intensity / 100) * osc)
        default:
            break
        }
        // Bound outputs too: zoomPunch -1000 mirrored (extraScale
        // -9), bounce reached 11, within the input clamp.
        c.extraScale = min(max(c.extraScale, 0.05), 3)
        return c
    }
    static let geometricTypes: Set<String> = ["shake", "wiggle", "zoomPunch",
                                              "slideIn", "spinIn", "fadeInOut", "bounce"]
}

/// Auto beat/onset detection from waveform peaks (pure, unit-tested).
enum BeatDetection {
    static func beats(fromPeaks peaks: [Float], duration: Double,
                      minInterval: Double = 0.24) -> [Double] {
        guard peaks.count > 8, duration.isFinite, duration > 0.5,
              minInterval.isFinite, minInterval >= 0 else { return [] }
        // One NaN/negative peak poisoned flux for two buckets.
        let peaks = peaks.map { $0.isFinite ? max(0, $0) : 0 }
        let bucketDur = duration / Double(peaks.count)
        // Onset strength = positive energy flux vs local average.
        var flux = [Double](repeating: 0, count: peaks.count)
        for i in 1..<peaks.count {
            let d = Double(peaks[i]) - Double(peaks[i - 1])
            flux[i] = d.isFinite ? max(0, d) : 0
        }
        // First downbeat at 0:00 is an onset vs silence.
        flux[0] = peaks[0].isFinite ? max(0, Double(peaks[0])) : 0
        let sortedFlux = flux.sorted()
        let median = sortedFlux[sortedFlux.count / 2]
        let p90 = sortedFlux[min(sortedFlux.count - 1, Int(Double(sortedFlux.count) * 0.9))]
        // Absolute floor: sparse kicks collapse median/p90 to 0 and
        // the noise floor became beats; require real onset energy.
        let peakMax = flux.max() ?? 0
        let ampMax = peaks.map { $0.isFinite ? Double($0) : 0 }.max() ?? 0
        guard ampMax > 0.001 else { return [] }  // silence, not quiet song
        let threshold = max(median + (p90 - median) * 0.45, min(peakMax * 0.18, p90 * 0.8), peakMax * 0.08)  // unconditional floor: sparse kicks zero median/p90
        // Local threshold: global-only missed quiet verses under a
        // loud drop and invented beats in near-silence.
        var prefix = [Double](repeating: 0, count: flux.count + 1)
        for i in flux.indices { prefix[i + 1] = prefix[i] + flux[i] }
        let win = max(4, Int(2.0 / bucketDur))
        var beats: [Double] = []
        var beatFlux: [Double] = []
        var windowStart = -Double.infinity
        for i in 0..<peaks.count {
            let t = Double(i) * bucketDur
            let lo = max(0, i - win), hi = min(flux.count, i + win)
            let localMean = (prefix[hi] - prefix[lo])
                / Double(max(1, hi - lo))
            let localThreshold = max(threshold * 0.35,
                                     localMean * 2.2,
                                     min(0.015, peakMax * 0.15))
            guard flux[i] > localThreshold,
                  Double(peaks[i]) > min(0.02, ampMax * 0.1),
                  i == 0 || flux[i] >= flux[i - 1],
                  i == peaks.count - 1 || flux[i] >= flux[i + 1]
            else { continue }
            if let last = beats.last, t - last < minInterval - 1e-9 {  // FP epsilon: on-grid 0.24s spacings computed 0.23999...
                // Strongest in window wins, but only inside the
                // anchored window; past it, skip rather than
                // append a beat violating min interval vs chosen.
                if t - windowStart < minInterval - 1e-9,
                   flux[i] > (beatFlux.last ?? 0) {
                    beats[beats.count - 1] = t
                    beatFlux[beatFlux.count - 1] = flux[i]
                }
                continue
            }
            beats.append(t)
            beatFlux.append(flux[i])
            windowStart = t
        }
        return beats
    }
}

/// Snap-to-candidate logic (pure, unit-tested).
enum SnapLogic {
    static func snapped(_ t: Double, candidates: [Double], threshold: Double) -> Double {
        guard t.isFinite, threshold.isFinite, threshold > 0 else { return t }
        // Single pass, no filtered-array allocation per drag event
        // (beats alone can number 10,000).
        var best: Double? = nil
        var bestDist = Double.infinity
        for c in candidates where c.isFinite {
            let d = abs(c - t)
            if d < bestDist { bestDist = d; best = c }
        }
        guard let best, bestDist < threshold else { return t }
        return best
    }
}

/// Timeline edit math (pure, unit-tested): split-at-beats plan,
/// ripple delete, trim-to-playhead and Sequence Layers. Store
/// methods own locked/matte guards and status messages; every
/// number that decides where a cut or shift lands lives here.
enum TimelineEditMath {
    /// Shortest piece a split/trim may leave. Matches the split
    /// guard (playhead strictly more than this from both edges),
    /// so a planned cut is never refused by the split itself.
    static let minSegment = 0.05

    /// Beat times that can split [start, end): strictly inside,
    /// each resulting segment longer than minSegment. Greedy
    /// left-to-right — a beat too close to the previous accepted
    /// cut (or either edge) is skipped, later beats still count.
    /// Unsorted/duplicate/non-finite beats are tolerated.
    static func beatSplitTimes(start: Double, end: Double,
                               beats: [Double]) -> [Double] {
        guard start.isFinite, end.isFinite, end > start else { return [] }
        var accepted: [Double] = []
        var lastCut = start
        for beat in beats.filter({ $0.isFinite }).sorted() {
            // 1e-9 margin: a gap of exactly minSegment must not
            // pass here then fail the split's strict edge guard.
            guard beat - lastCut > minSegment + 1e-9,
                  end - beat > minSegment + 1e-9 else { continue }
            accepted.append(beat)
            lastCut = beat
        }
        return accepted
    }

    /// Ripple delete: a layer starting at/after the deleted
    /// layer's end shifts left by the deleted duration, closing
    /// the gap. Layers before or overlapping the deleted span
    /// stay put (overlays keep their timing).
    static func rippleStart(_ start: Double, deletedStart: Double,
                            deletedEnd: Double) -> Double {
        guard start.isFinite, deletedStart.isFinite,
              deletedEnd.isFinite, deletedEnd > deletedStart,
              start >= deletedEnd else { return start }
        return max(0, start - (deletedEnd - deletedStart))
    }

    /// Playhead follows the same ripple: inside the deleted span
    /// it lands on the cut point, after it shifts with content.
    static func ripplePlayhead(_ t: Double, deletedStart: Double,
                               deletedEnd: Double) -> Double {
        guard t.isFinite, deletedStart.isFinite,
              deletedEnd.isFinite, deletedEnd > deletedStart
        else { return t }
        if t >= deletedEnd { return t - (deletedEnd - deletedStart) }
        return t > deletedStart ? deletedStart : t
    }

    /// Trim head to playhead: seconds to cut off the front, or
    /// nil when the playhead is not strictly inside the layer
    /// leaving more than minSegment (extending is the edge drag).
    static func trimHeadDelta(start: Double, end: Double,
                              playhead: Double) -> Double? {
        guard start.isFinite, end.isFinite, playhead.isFinite,
              playhead - start > minSegment + 1e-9,
              end - playhead > minSegment + 1e-9 else { return nil }
        return playhead - start
    }

    /// Trim tail to playhead: the layer's new duration, or nil
    /// under the same strictly-inside rule as trimHeadDelta.
    static func trimTailDuration(start: Double, end: Double,
                                 playhead: Double) -> Double? {
        guard start.isFinite, end.isFinite, playhead.isFinite,
              playhead - start > minSegment + 1e-9,
              end - playhead > minSegment + 1e-9 else { return nil }
        return playhead - start
    }

    /// Sequence Layers: start times laying durations end-to-end
    /// from firstStart, each next layer overlapping the previous
    /// by `overlap` seconds (AE's transition overlap). Overlap
    /// is clamped per step so starts always move forward and a
    /// short clip is never swallowed whole.
    static func sequenceStarts(durations: [Double], firstStart: Double,
                               overlap: Double) -> [Double] {
        guard firstStart.isFinite else { return [] }
        let wanted = overlap.isFinite ? max(0, overlap) : 0
        var starts: [Double] = []
        var cursor = max(0, firstStart)
        for duration in durations {
            starts.append(cursor)
            let dur = duration.isFinite ? max(0, duration) : 0
            let stepOverlap = min(wanted, max(0, dur - minSegment))
            cursor += max(minSegment, dur - stepOverlap)
        }
        return starts
    }
}

/// Timeline ruler label stride (pure, unit-tested): nice step whose
/// labels are at least ~28pt apart and never more than ~150 labels,
/// so a 3600s comp doesn't draw thousands of second labels.
enum UndoLogic {
    /// Snapshot depth shrinks for huge projects (500-layer snapshots
    /// x60 is real memory on a 4GB phone).
    static func cap(layers: Int) -> Int {
        layers > 200 ? 15 : layers > 80 ? 30 : 60
    }
}

enum RulerLogic {
    static func labelStride(pxPerSecond: Double, totalSeconds: Double) -> Int {
        let px = pxPerSecond.isFinite && pxPerSecond > 0
            ? pxPerSecond : 35
        let total = totalSeconds.isFinite && totalSeconds > 0 ? totalSeconds : 6
        for step in [1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600] {
            if Double(step) * px >= 28 && total / Double(step) <= 150 {
                return step
            }
        }
        return 3600
    }
}

/// Human name for an undo/redo step (pure, unit-tested): what changed
/// between two project snapshots, in tutorial words.
enum HistoryNaming {
    static func describe(from old: JEProject, to new: JEProject) -> String {
        let oldIDs = Set(old.layers.map(\.id))
        let newIDs = Set(new.layers.map(\.id))
        if let added = new.layers.first(where: { !oldIDs.contains($0.id) }) {
            return "add \(added.name)"
        }
        if let removed = old.layers.first(where: { !newIDs.contains($0.id) }) {
            return "delete \(removed.name)"
        }
        if old.name != new.name { return "rename project" }
        if old.width != new.width || old.height != new.height
            || old.fps != new.fps || old.fixedDuration != new.fixedDuration {
            return "Composition Settings"
        }
        if old.audio != new.audio { return "song change" }
        if old.beats != new.beats { return "beat markers" }
        if old.markers != new.markers { return "composition markers" }
        if old.workStart != new.workStart || old.workEnd != new.workEnd {
            return "work area"
        }
        let oldByID = Dictionary(old.layers.map { ($0.id, $0) },
                                 uniquingKeysWith: { first, _ in first })
        for layer in new.layers {
            guard let before = oldByID[layer.id],
                  before != layer else { continue }
            if before.effects.count != layer.effects.count {
                return "effects on \(layer.name)"
            }
            if before.keyframes != layer.keyframes {
                return "keyframes on \(layer.name)"
            }
            if before.start != layer.start || before.duration != layer.duration
                || before.speed != layer.speed {
                return "timing of \(layer.name)"
            }
            return "edit \(layer.name)"
        }
        return "edit"
    }
}

/// Safe export file name from a project name (pure, unit-tested).
enum ExportNaming {
    static func safeFileName(_ name: String) -> String {
        var bad = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        bad.formUnion(.controlCharacters)
        // Strip bidi/format controls: displayed extension spoofing.
        let noFormat = String(String.UnicodeScalarView(
            name.unicodeScalars.filter { $0.properties.generalCategory != .format }))
        let cleaned = noFormat.components(separatedBy: bad).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // Re-trim after the cap (cut can land on a space) and drop
        // leading dots so "..." / ".hidden" never become the file name.
        var capped = String(cleaned.prefix(60))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // Loop: ". .hidden" -> " .hidden" -> ".hidden" needs repeats.
        while capped.hasPrefix(".") || capped.hasPrefix(" ") {
            capped.removeFirst()
            capped = capped.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // 60 graphemes of emoji can exceed the 255-byte filename cap.
        while capped.hasSuffix(".") { capped.removeLast() }
        while capped.utf8.count > 180 { capped.removeLast() }
        capped = capped.trimmingCharacters(in: .whitespacesAndNewlines)
        while capped.hasSuffix(".") || capped.hasSuffix(" ") {
            capped.removeLast()
        }
        return capped.isEmpty ? "Untitled Edit" : capped
    }
}

extension JETransform {
    /// Parenting math (pure): child offset from comp centre is carried by
    /// the parent's position/scale/rotation; opacity multiplies.
    func parented(by p: JETransform, compWidth: Double, compHeight: Double) -> JETransform {
        var out = self
        let dx = (positionX - compWidth / 2) * p.scaleX / 100
        let dy = (positionY - compHeight / 2) * p.scaleY / 100
        let rad = p.rotation * Double.pi / 180
        out.positionX = p.positionX + dx * cos(rad) - dy * sin(rad)
        out.positionY = p.positionY + dx * sin(rad) + dy * cos(rad)
        out.scaleX = scaleX * p.scaleX / 100
        out.scaleY = scaleY * p.scaleY / 100
        // Single-axis mirror flips child rotation sign:
        // diag(-1,1)·R(t) = R(-t)·diag(-1,1).
        out.rotation = (p.scaleX * p.scaleY < 0)
            ? p.rotation - rotation : rotation + p.rotation
        out.opacity = opacity * p.opacity / 100
        // Same bounds evaluatedTransform enforces: deep chains must
        // not compound to inf/NaN.
        func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double {
            v.isFinite ? min(max(v, lo), hi) : 0
        }
        out.positionX = clamp(out.positionX, -8192, 8192)
        out.positionY = clamp(out.positionY, -8192, 8192)
        out.scaleX = clamp(out.scaleX, -1000, 1000)
        out.scaleY = clamp(out.scaleY, -1000, 1000)
        out.rotation = clamp(out.rotation, -3600, 3600)
        out.opacity = clamp(out.opacity, 0, 100)
        return out
    }
}

extension JELayer {
    /// Divide every keyframe track at layer-local time `local`.
    /// Returns (first, second) keyframe dictionaries; second is rebased to 0
    /// and the value at the split is pinned on both sides.
    func splitKeyframes(atLocal local: Double)
        -> (first: [String: [JEKeyframe]], second: [String: [JEKeyframe]]) {
        guard local.isFinite else { return (keyframes, [:]) }
        var first: [String: [JEKeyframe]] = [:]
        var second: [String: [JEKeyframe]] = [:]
        for (key, unsorted) in keyframes where !unsorted.isEmpty {
            let kfs = unsorted.sorted { $0.time < $1.time }
            let valueAtSplit = keyframedValue(key: key, fallback: kfs[0].value,
                                              atLocalTime: local)
            var firstKfs = kfs.filter { $0.time < local }
            firstKfs.append(JEKeyframe(time: local, value: valueAtSplit, easing: .easyEase))
            var secondEasing = kfs.last(where: { $0.time <= local })?.easing ?? .easyEase
            // Mid-segment split: subdivide the easing so both halves
            // keep the original motion (no velocity jump at the cut).
            // Exact keyframe at the cut: its own easing already governs
            // both sides; subdividing the neighbouring segment would
            // overwrite it and change velocity at the split.
            if !kfs.contains(where: { abs($0.time - local) < 1e-9 }),
               let a = kfs.last(where: { $0.time < local }),
               let b = kfs.first(where: { $0.time > local }),
               b.time > a.time,
               let sub = a.easing.subdivided(
                   atProgress: (local - a.time) / (b.time - a.time)) {
                if let idx = firstKfs.lastIndex(where: { $0.time == a.time }) {
                    firstKfs[idx].easing = sub.left
                }
                secondEasing = sub.right
            }
            var secondKfs = [JEKeyframe(time: 0, value: valueAtSplit,
                                        easing: secondEasing)]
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
        start = min(max(finite(start, 0), 0), 3599.95)
        duration = min(max(finite(duration, 1), 0.05), 3600)
        if start + duration > 3600 { duration = max(0.05, 3600 - start) }
        trimStart = min(max(finite(trimStart, 0), 0), 86400)
        speed = min(max(finite(speed, 1), 0.1), 4)
        sourceDuration = min(max(finite(sourceDuration, 0), 0), 86400)
        // trimStart past the source rendered blank for the whole
        // span (audio trims were fitted in cycle 1230; layer wasn't).
        if sourceDuration > 0, timeRemapKeyframes.isEmpty {
            trimStart = min(trimStart, max(0, sourceDuration - duration * speed))
        }
        fontSize = min(max(finite(fontSize, 120), 8), 1000)
        volume = min(max(finite(volume, 1), 0), 1)
        audioFadeIn = min(max(finite(audioFadeIn, 0), 0), 30)
        audioFadeOut = min(max(finite(audioFadeOut, 0), 0), 30)
        shapeStrokeWidth = min(max(finite(shapeStrokeWidth, 8), 0), 200)
        if !["none", "alpha", "alphaInvert", "luma", "lumaInvert"].contains(matteMode) {
            matteMode = "none"
        }
        // Null/Adjustment can never carry a matte; Null masks never
        // render and have no UI to clear (cycle 1244).
        if kind == .null || kind == .adjustment { matteMode = "none" }
        if kind == .null { mask = nil; extraMasks = [] }
        // Promote extra-only mask state into main slot (cycle 1244).
        if mask == nil, !extraMasks.isEmpty {
            mask = extraMasks.removeFirst()
        }
        if !["none", "typewriter", "rise", "fade", "bounce"].contains(textAnim) {
            textAnim = "none"
        }
        if !["none", "cycle", "pingpong"].contains(loopMode) { loopMode = "none" }
        if !["rect", "ellipse", "star"].contains(shapeType) { shapeType = "rect" }
        if !["left", "center", "right"].contains(textAlignment) { textAlignment = "center" }
        timeRemapKeyframes = timeRemapKeyframes
            .filter { $0.time.isFinite && $0.value.isFinite }
            .map { kf in
                var k = kf
                k.time = min(max(k.time, -3600), 7200)
                k.value = min(max(k.value, 0), 86400)
                if !["linear", "hold", "easeIn", "easeOut", "easyEase", "custom"]
                    .contains(k.easing.kind) { k.easing.kind = "easyEase" }
                k.easing.c1x = min(max(finite(k.easing.c1x, 0.33), 0), 1)
                k.easing.c2x = min(max(finite(k.easing.c2x, 0.67), 0), 1)
                k.easing.c1y = min(max(finite(k.easing.c1y, 0), -2), 3)
                k.easing.c2y = min(max(finite(k.easing.c2y, 1), -2), 3)
                return k
            }
            .sorted { $0.time < $1.time }
        var dedupedRemap: [JEKeyframe] = []
        var remapCluster = -Double.infinity
        for kf in timeRemapKeyframes {
            if !dedupedRemap.isEmpty, abs(remapCluster - kf.time) < 0.0001 {
                dedupedRemap[dedupedRemap.count - 1] = kf
            } else { dedupedRemap.append(kf); remapCluster = kf.time }
        }
        timeRemapKeyframes = dedupedRemap
        transform.opacity = min(max(finite(transform.opacity, 100), 0), 100)
        transform.anchorX = min(max(finite(transform.anchorX, 0.5), -2), 3)
        transform.anchorY = min(max(finite(transform.anchorY, 0.5), -2), 3)
        transform.positionX = min(max(finite(transform.positionX, 540), -8192), 8192)
        transform.positionY = min(max(finite(transform.positionY, 960), -8192), 8192)
        transform.scaleX = min(max(finite(transform.scaleX, 100), -1000), 1000)
        transform.scaleY = min(max(finite(transform.scaleY, 100), -1000), 1000)
        transform.rotation = min(max(finite(transform.rotation, 0), -3600), 3600)
        letterSpacing = min(max(finite(letterSpacing, 0), -100), 500)
        textStrokeWidth = min(max(finite(textStrokeWidth, 2), 0), 100)
        name = String(name.prefix(200))
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { name = "Layer" }
        text = String(text.prefix(2000))
        if let name = mediaFileName {
            mediaFileName = safeMediaFileName(name)
        }
        if !EffectCatalog.blendModes.contains(blendMode) { blendMode = "normal" }
        fontName = ["System Heavy", "System Bold", "System",
                        "Rounded Bold", "Serif Bold", "Monospaced Bold"]
                .contains(fontName) ? fontName : "System Heavy"
        textColorHex = String(textColorHex.prefix(16))
        solidColorHex = String(solidColorHex.prefix(16))
        if var m = mask {
            m.x = min(max(finite(m.x, 0.15), -2), 3)
            m.y = min(max(finite(m.y, 0.15), -2), 3)
            m.width = min(max(finite(m.width, 0.7), 0.01), 4)
            m.height = min(max(finite(m.height, 0.7), 0.01), 4)
            m.feather = min(max(finite(m.feather, 40), 0), 500)
            m.opacity = min(max(finite(m.opacity, 100), 0), 100)
            m.expansion = min(max(finite(m.expansion, 0), -500), 500)
            if !["rect", "ellipse", "triangle", "diamond", "pen"].contains(m.shape) { m.shape = "ellipse" }
            m.points = Array(m.points.prefix(64)).map {
                MaskPoint(x: min(max(finite($0.x, 0.5), -0.5), 1.5),
                          y: min(max(finite($0.y, 0.5), -0.5), 1.5))
            }
            mask = m
        }
        extraMasks = Array(extraMasks.prefix(8)).map { m in
            var m = m
            m.x = min(max(finite(m.x, 0.15), -2), 3)
            m.y = min(max(finite(m.y, 0.15), -2), 3)
            m.width = min(max(finite(m.width, 0.7), 0.01), 4)
            m.height = min(max(finite(m.height, 0.7), 0.01), 4)
            m.feather = min(max(finite(m.feather, 40), 0), 500)
            m.opacity = min(max(finite(m.opacity, 100), 0), 100)
            m.expansion = min(max(finite(m.expansion, 0), -500), 500)
            if !["rect", "ellipse", "triangle", "diamond", "pen"].contains(m.shape) { m.shape = "ellipse" }
            m.points = Array(m.points.prefix(64)).map {
                MaskPoint(x: min(max(finite($0.x, 0.5), -0.5), 1.5),
                          y: min(max(finite($0.y, 0.5), -0.5), 1.5))
            }
            return m
        }
        var seenEffectIDs = Set<UUID>()
        var renewedEffectIDs: [(old: UUID, new: UUID)] = []
        effects = Array(effects.prefix(50)).map { e in
            var e = e
            if seenEffectIDs.contains(e.id) {
                let old = e.id
                e.id = UUID()
                renewedEffectIDs.append((old, e.id))
            }
            seenEffectIDs.insert(e.id)
            return e
        }.map { e in
            var e = e
            if let spec = EffectCatalog.spec(e.type) {
                e.intensity = min(max(finite(e.intensity, spec.paramDefault),
                                      spec.paramRange.lowerBound),
                                  spec.paramRange.upperBound)
                e.secondary = min(max(finite(e.secondary, spec.secondaryDefault),
                                      spec.secondaryRange.lowerBound),
                                  spec.secondaryRange.upperBound)
            } else {
                e.intensity = min(max(finite(e.intensity, 0), -10000), 10000)
                e.secondary = min(max(finite(e.secondary, 0), -10000), 10000)
            }
            e.type = String(e.type.prefix(64))
            if let name = e.fileName {
                e.fileName = safeMediaFileName(name, cap: 120)
            }
            return e
        }
        // Renewed duplicate effect IDs: copy their keyframe tracks to the
        // new ID so animation is not orphaned (first effect keeps the
        // original track; both shared one ID, so both keep the motion).
        for (oldID, newID) in renewedEffectIDs {
            for param in ["intensity", "secondary"] {
                let oldKey = Self.effectKey(oldID, param)
                let newKey = Self.effectKey(newID, param)
                if keyframes[newKey] == nil, let track = keyframes[oldKey] {
                    keyframes[newKey] = track.map { kf in
                        var k = kf; k.id = UUID(); return k
                    }
                }
            }
        }
        var seenMaskIDs = Set<UUID>()
        if mask != nil {
            if seenMaskIDs.contains(mask!.id) { mask!.id = UUID() }
            seenMaskIDs.insert(mask!.id)
        }
        for m in extraMasks.indices {
            if seenMaskIDs.contains(extraMasks[m].id) { extraMasks[m].id = UUID() }
            seenMaskIDs.insert(extraMasks[m].id)
        }
        for key in keyframes.keys {
            var seenKfIDs = Set<UUID>()
            keyframes[key] = keyframes[key]?.map { kf in
                var k = kf
                if seenKfIDs.contains(k.id) { k.id = UUID() }
                seenKfIDs.insert(k.id)
                return k
            }
        }
        var seenRemapIDs = Set<UUID>()
        timeRemapKeyframes = timeRemapKeyframes.map { kf in
            var k = kf
            if seenRemapIDs.contains(k.id) { k.id = UUID() }
            seenRemapIDs.insert(k.id)
            return k
        }
        timeRemapKeyframes = Array(timeRemapKeyframes.suffix(500))  // latest, like keyframe tracks
        // Prune effect-keyframe tracks whose effect no longer exists
        // (deleted effect / hand-edited file): dead weight that would
        // otherwise crowd real tracks out of the track cap below.
        let liveEffectIDs = Set(effects.map { $0.id.uuidString })
        // Normalize fx key UUID case: evaluatedEffect looks up
        // uppercase, lowercase hand-edited keys were kept but dead.
        var normalized: [String: [JEKeyframe]] = [:]
        for (key, track) in keyframes {
            let parts = key.split(separator: ".")
            if key.hasPrefix("fx."), parts.count == 3 {
                normalized["fx.\(String(parts[1]).uppercased()).\(parts[2])"] = track
            } else { normalized[key] = track }
        }
        keyframes = normalized
        keyframes = keyframes.filter { key, _ in
            guard key.hasPrefix("fx.") else { return key.count <= 64 }
            let parts = key.split(separator: ".")
            return parts.count == 3 && liveEffectIDs.contains(String(parts[1]).uppercased())
                && (parts[2] == "intensity" || parts[2] == "secondary")
        }
        if keyframes.count > 108 {
            // Keep transform tracks first, then effect tracks.
            let transformKeys = TransformProperty.allCases.map { $0.rawValue }
            // Transform first, then live fx tracks, unknown/future
            // keys last: a junk track must never evict a real one.
            func rank(_ k: String) -> Int {
                transformKeys.contains(k) ? 0 : (k.hasPrefix("fx.") ? 1 : 2)
            }
            let ordered = keyframes.keys.sorted {
                let a = rank($0), b = rank($1)
                return a != b ? a < b : $0 < $1
            }
            let keep = Set(ordered.prefix(108))
            keyframes = keyframes.filter { keep.contains($0.key) }
        }
        for key in keyframes.keys {
            keyframes[key] = keyframes[key]?
                .filter { $0.time.isFinite && $0.value.isFinite }
                .map { kf in
                    var kf = kf
                    kf.time = min(max(kf.time, -3600), 7200)
                    kf.value = min(max(kf.value, -100000), 100000)
                    if !["linear", "hold", "easeIn", "easeOut", "easyEase", "custom"]
                        .contains(kf.easing.kind) { kf.easing.kind = "easyEase" }
                    kf.easing.c1x = min(max(finite(kf.easing.c1x, 0.33), 0), 1)
                    kf.easing.c2x = min(max(finite(kf.easing.c2x, 0.67), 0), 1)
                    kf.easing.c1y = min(max(finite(kf.easing.c1y, 0), -2), 3)
                    kf.easing.c2y = min(max(finite(kf.easing.c2y, 1), -2), 3)
                    return kf
                }
            if var track = keyframes[key] {
                track.sort { $0.time < $1.time }
                var deduped: [JEKeyframe] = []
                var clusterStart = -Double.infinity
                for kf in track {
                    if !deduped.isEmpty, abs(clusterStart - kf.time) < 0.0001 {
                        deduped[deduped.count - 1] = kf  // later value wins
                    } else { deduped.append(kf); clusterStart = kf.time }
                }
                keyframes[key] = Array(deduped.suffix(2000))  // latest survive (test gate)
            }
            if keyframes[key]?.isEmpty == true { keyframes[key] = nil }
        }
    }
}

extension JEProject {
    mutating func sanitize() {
        width = min(max(width, 16), 4096)
        height = min(max(height, 16), 4096)
        // Total-pixel cap (4K): 4096x4096 hand-edited comps would
        // blow preview/export memory at 16.7MP per frame.
        if width * height > 3840 * 2160 {
            let scale = (3840.0 * 2160.0 / Double(width * height)).squareRoot()
            width = max(16, Int(Double(width) * scale))
            height = max(16, Int(Double(height) * scale))
        }
        fps = [24, 30, 60].contains(fps) ? fps : 30
        // 16000: detection over a 3600s comp can legitimately
        // produce ~15000 beats; 10000 silently dropped the tail.
        // Dedupe within 0.1ms: duplicates skew Every-2nd thinning.
        func deduped(_ xs: [Double], cap: Int) -> [Double] {
            var out: [Double] = []
            for x in xs.filter({ $0.isFinite && $0 >= 0 && $0 <= 3600 }).sorted() {
                if let last = out.last, x - last <= 0.0001 { continue }
                out.append(x)
                if out.count >= cap { break }
            }
            return out
        }
        beats = deduped(beats, cap: 16000)
        markers = deduped(markers, cap: 1000)
        layers = Array(layers.prefix(500))
        var seenIDs = Set<UUID>()
        for i in layers.indices {
            if seenIDs.contains(layers[i].id) { layers[i].id = UUID() }
            seenIDs.insert(layers[i].id)
        }
        name = String(name.prefix(200))
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            name = "Untitled Edit"
        }
        if let s = workStart, let e = workEnd {
            let cs = min(max(s, 0), 3600), ce = min(max(e, 0), 3600)
            if s.isFinite && e.isFinite && ce > cs {
                workStart = cs; workEnd = ce
            } else { workStart = nil; workEnd = nil }
        }
        // Single-sided work area: complete to comp bounds instead
        // of discarding the user's mark entirely.
        if let s = workStart, workEnd == nil {
            if s.isFinite, s < 3600 {
                workStart = min(max(s, 0), 3599.95); workEnd = 3600
            } else { workStart = nil }
        }
        if let e = workEnd, workStart == nil {
            if e.isFinite, e > 0 {
                workStart = 0; workEnd = min(e, 3600)
            } else { workEnd = nil }
        }
        if let d = fixedDuration {
            fixedDuration = d.isFinite ? min(max(d, 0.1), 3600) : nil
        }
        // Repair dangling / cyclic parents.
        let ids = Set(layers.map { $0.id })
        // ID -> parentID map: chain walks were O(n) per hop (O(n^3)
        // at 500 layers on the launch path).
        var parentByID: [UUID: UUID?] = [:]
        for l in layers { parentByID[l.id] = l.parentID }
        for i in layers.indices {
            guard var cursor = layers[i].parentID else { continue }
            if !ids.contains(cursor) || cursor == layers[i].id {
                layers[i].parentID = nil
                parentByID[layers[i].id] = nil
                continue
            }
            // Visited-set cycle detection: a hop cap would unparent
            // legitimate chains deeper than the cap on every load.
            // Only unparent a layer that is itself IN the cycle:
            // A->B->C->B must break B/C, not orphan innocent A.
            // Visited set, not path scan: firstIndex per hop made
            // deep chains O(depth^2) on the launch path. Cyclic-in-
            // self is exactly returning to this layer's own id.
            var visited: Set<UUID> = []
            var cyclic = false
            while true {
                if cursor == layers[i].id { cyclic = true; break }
                if !visited.insert(cursor).inserted { break }
                guard let next = parentByID[cursor] ?? nil else { break }
                cursor = next
            }
            if cyclic { layers[i].parentID = nil; parentByID[layers[i].id] = nil }
        }
        for i in layers.indices { layers[i].sanitize() }
        if var a = audio {
            a.fileName = safeMediaFileName(a.fileName) ?? ""
            a.sourceDuration = min(max(a.sourceDuration.isFinite
                                       ? a.sourceDuration : 0, 0), 86400)
            a.trimStart = min(max(a.trimStart.isFinite ? a.trimStart : 0, 0), 86400)
            a.trimEnd = min(max(a.trimEnd.isFinite ? a.trimEnd : 0, 0), 86400)
            // Trims must fit inside the song (cycle 1230).
            if a.sourceDuration > 0 {
                a.trimStart = min(a.trimStart, a.sourceDuration)
                a.trimEnd = min(a.trimEnd, a.sourceDuration - a.trimStart)
            }
            a.start = min(max(a.start.isFinite ? a.start : 0, 0), 3600)
            a.volume = min(max(a.volume.isFinite ? a.volume : 1, 0), 1)
            a.fadeIn = min(max(a.fadeIn.isFinite ? a.fadeIn : 0, 0), 30)
            a.fadeOut = min(max(a.fadeOut.isFinite ? a.fadeOut : 0, 0), 30)
            a.name = String(a.name.prefix(200))
            if a.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                a.name = "Song"
            }
            audio = a.fileName.isEmpty ? nil : a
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
        kind = String((((try? c.decodeIfPresent(String.self, forKey: .kind)) ?? nil) ?? "easyEase").prefix(32))
        c1x = ((try? c.decodeIfPresent(Double.self, forKey: .c1x)) ?? nil) ?? 0.33
        c1y = ((try? c.decodeIfPresent(Double.self, forKey: .c1y)) ?? nil) ?? 0
        c2x = ((try? c.decodeIfPresent(Double.self, forKey: .c2x)) ?? nil) ?? 0.67
        c2y = ((try? c.decodeIfPresent(Double.self, forKey: .c2y)) ?? nil) ?? 1
    }
}

extension JEKeyframe {
    private enum CodingKeys: String, CodingKey { case id, time, value, easing }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = ((try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? nil) ?? UUID()
        time = ((try? c.decodeIfPresent(Double.self, forKey: .time)) ?? nil) ?? 0
        value = ((try? c.decodeIfPresent(Double.self, forKey: .value)) ?? nil) ?? 0
        easing = ((try? c.decodeIfPresent(JEEasing.self, forKey: .easing)) ?? nil) ?? .easyEase
    }
}

extension JETransform {
    private enum CodingKeys: String, CodingKey {
        case anchorX, anchorY, positionX, positionY, scaleX, scaleY, rotation, opacity
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = JETransform()
        anchorX = ((try? c.decodeIfPresent(Double.self, forKey: .anchorX)) ?? nil) ?? d.anchorX
        anchorY = ((try? c.decodeIfPresent(Double.self, forKey: .anchorY)) ?? nil) ?? d.anchorY
        positionX = ((try? c.decodeIfPresent(Double.self, forKey: .positionX)) ?? nil) ?? d.positionX
        positionY = ((try? c.decodeIfPresent(Double.self, forKey: .positionY)) ?? nil) ?? d.positionY
        scaleX = ((try? c.decodeIfPresent(Double.self, forKey: .scaleX)) ?? nil) ?? d.scaleX
        scaleY = ((try? c.decodeIfPresent(Double.self, forKey: .scaleY)) ?? nil) ?? d.scaleY
        rotation = ((try? c.decodeIfPresent(Double.self, forKey: .rotation)) ?? nil) ?? d.rotation
        opacity = ((try? c.decodeIfPresent(Double.self, forKey: .opacity)) ?? nil) ?? d.opacity
    }
}

extension JEMask {
    private enum CodingKeys: String, CodingKey {
        case id, shape, points, x, y, width, height, feather, invert, opacity, expansion
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = JEMask()
        id = ((try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? nil) ?? UUID()
        shape = ((try? c.decodeIfPresent(String.self, forKey: .shape)) ?? nil) ?? d.shape
        points = [MaskPoint].lossy((try? c.decodeIfPresent([Lossy<MaskPoint>].self, forKey: .points)) ?? nil)
        x = ((try? c.decodeIfPresent(Double.self, forKey: .x)) ?? nil) ?? d.x
        y = ((try? c.decodeIfPresent(Double.self, forKey: .y)) ?? nil) ?? d.y
        width = ((try? c.decodeIfPresent(Double.self, forKey: .width)) ?? nil) ?? d.width
        height = ((try? c.decodeIfPresent(Double.self, forKey: .height)) ?? nil) ?? d.height
        feather = ((try? c.decodeIfPresent(Double.self, forKey: .feather)) ?? nil) ?? d.feather
        invert = ((try? c.decodeIfPresent(Bool.self, forKey: .invert)) ?? nil) ?? d.invert
        opacity = ((try? c.decodeIfPresent(Double.self, forKey: .opacity)) ?? nil) ?? d.opacity
        expansion = ((try? c.decodeIfPresent(Double.self, forKey: .expansion)) ?? nil) ?? d.expansion
    }
}

extension JEEffect {
    private enum CodingKeys: String, CodingKey { case id, type, enabled, intensity, secondary, fileName }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = ((try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? nil) ?? UUID()
        let rawType = ((try? c.decodeIfPresent(String.self, forKey: .type)) ?? nil)
        type = rawType ?? "gaussianBlur"
        enabled = ((try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? nil) ?? true
        // Missing params on a known typed effect take spec
        // defaults (contrast 100, not flat 0); untyped {} stays 0.
        let spec = rawType.flatMap { EffectCatalog.spec($0) }
        intensity = ((try? c.decodeIfPresent(Double.self, forKey: .intensity)) ?? nil)
            ?? spec?.paramDefault ?? 0
        secondary = ((try? c.decodeIfPresent(Double.self, forKey: .secondary)) ?? nil)
            ?? spec?.secondaryDefault ?? 0
        fileName = ((try? c.decodeIfPresent(String.self, forKey: .fileName)) ?? nil)
    }
}

extension JELayer {
    private enum CodingKeys: String, CodingKey {
        case id, name, kind, mediaFileName, sourceDuration, text, fontSize,
             textColorHex, solidColorHex, start, duration, trimStart, speed,
             transform, keyframes, effects, blendMode, mask, extraMasks, masksEnabled, effectsEnabled, linkScale, enabled, solo, guideLayer, shy,
             locked, parentID, motionBlur, letterSpacing, fontName,
             textAlignment, textStrokeWidth, textShadow, muted, volume,
             matteMode, textAnim, loopMode, audioFadeIn, audioFadeOut,
             shapeType, shapeStrokeWidth, timeRemapKeyframes, hasAudio
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = ((try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? nil) ?? UUID()
        name = ((try? c.decodeIfPresent(String.self, forKey: .name)) ?? nil) ?? "Layer"
        kind = (try? c.decodeIfPresent(LayerKind.self, forKey: .kind)) ?? nil ?? .video
        mediaFileName = ((try? c.decodeIfPresent(String.self, forKey: .mediaFileName)) ?? nil)
        sourceDuration = ((try? c.decodeIfPresent(Double.self, forKey: .sourceDuration)) ?? nil) ?? 0
        text = ((try? c.decodeIfPresent(String.self, forKey: .text)) ?? nil) ?? "Text"
        fontSize = ((try? c.decodeIfPresent(Double.self, forKey: .fontSize)) ?? nil) ?? 120
        textColorHex = ((try? c.decodeIfPresent(String.self, forKey: .textColorHex)) ?? nil) ?? "#FFFFFF"
        solidColorHex = ((try? c.decodeIfPresent(String.self, forKey: .solidColorHex)) ?? nil) ?? "#101018"
        start = ((try? c.decodeIfPresent(Double.self, forKey: .start)) ?? nil) ?? 0
        duration = ((try? c.decodeIfPresent(Double.self, forKey: .duration)) ?? nil) ?? 3
        trimStart = ((try? c.decodeIfPresent(Double.self, forKey: .trimStart)) ?? nil) ?? 0
        speed = ((try? c.decodeIfPresent(Double.self, forKey: .speed)) ?? nil) ?? 1
        transform = ((try? c.decodeIfPresent(JETransform.self, forKey: .transform)) ?? nil) ?? JETransform()
        keyframes = (((try? c.decodeIfPresent([String: Lossy<[Lossy<JEKeyframe>]>].self, forKey: .keyframes)) ?? nil) ?? [:])
            .compactMapValues { $0.value.map { [JEKeyframe].lossy($0) } }
        effects = [JEEffect].lossy((try? c.decodeIfPresent([Lossy<JEEffect>].self, forKey: .effects)) ?? nil)
        blendMode = ((try? c.decodeIfPresent(String.self, forKey: .blendMode)) ?? nil) ?? "normal"
        mask = ((try? c.decodeIfPresent(JEMask.self, forKey: .mask)) ?? nil)
        extraMasks = [JEMask].lossy((try? c.decodeIfPresent([Lossy<JEMask>].self, forKey: .extraMasks)) ?? nil)
        masksEnabled = ((try? c.decodeIfPresent(Bool.self, forKey: .masksEnabled)) ?? nil) ?? true
        effectsEnabled = ((try? c.decodeIfPresent(Bool.self, forKey: .effectsEnabled)) ?? nil) ?? true
        linkScale = ((try? c.decodeIfPresent(Bool.self, forKey: .linkScale)) ?? nil) ?? true
        enabled = ((try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? nil) ?? true
        solo = ((try? c.decodeIfPresent(Bool.self, forKey: .solo)) ?? nil) ?? false
        guideLayer = ((try? c.decodeIfPresent(Bool.self, forKey: .guideLayer)) ?? nil) ?? false
        shy = ((try? c.decodeIfPresent(Bool.self, forKey: .shy)) ?? nil) ?? false
        locked = ((try? c.decodeIfPresent(Bool.self, forKey: .locked)) ?? nil) ?? false
        parentID = ((try? c.decodeIfPresent(UUID.self, forKey: .parentID)) ?? nil)
        motionBlur = ((try? c.decodeIfPresent(Bool.self, forKey: .motionBlur)) ?? nil) ?? false
        letterSpacing = ((try? c.decodeIfPresent(Double.self, forKey: .letterSpacing)) ?? nil) ?? 0
        fontName = ((try? c.decodeIfPresent(String.self, forKey: .fontName)) ?? nil) ?? "System Heavy"
        textAlignment = ((try? c.decodeIfPresent(String.self, forKey: .textAlignment)) ?? nil) ?? "center"
        textStrokeWidth = ((try? c.decodeIfPresent(Double.self, forKey: .textStrokeWidth)) ?? nil) ?? 2
        textShadow = ((try? c.decodeIfPresent(Bool.self, forKey: .textShadow)) ?? nil) ?? true
        muted = ((try? c.decodeIfPresent(Bool.self, forKey: .muted)) ?? nil) ?? false
        hasAudio = ((try? c.decodeIfPresent(Bool.self, forKey: .hasAudio)) ?? nil)
        volume = ((try? c.decodeIfPresent(Double.self, forKey: .volume)) ?? nil) ?? 1
        matteMode = ((try? c.decodeIfPresent(String.self, forKey: .matteMode)) ?? nil) ?? "none"
        textAnim = ((try? c.decodeIfPresent(String.self, forKey: .textAnim)) ?? nil) ?? "none"
        loopMode = ((try? c.decodeIfPresent(String.self, forKey: .loopMode)) ?? nil) ?? "none"
        audioFadeIn = ((try? c.decodeIfPresent(Double.self, forKey: .audioFadeIn)) ?? nil) ?? 0
        audioFadeOut = ((try? c.decodeIfPresent(Double.self, forKey: .audioFadeOut)) ?? nil) ?? 0
        shapeType = ((try? c.decodeIfPresent(String.self, forKey: .shapeType)) ?? nil) ?? "rect"
        shapeStrokeWidth = ((try? c.decodeIfPresent(Double.self, forKey: .shapeStrokeWidth)) ?? nil) ?? 8
        timeRemapKeyframes = [JEKeyframe].lossy((try? c.decodeIfPresent([Lossy<JEKeyframe>].self, forKey: .timeRemapKeyframes)) ?? nil)
    }
}

extension JEAudio {
    private enum CodingKeys: String, CodingKey {
        case fileName, name, sourceDuration, start, trimStart, trimEnd, volume, fadeIn, fadeOut
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        fileName = ((try? c.decodeIfPresent(String.self, forKey: .fileName)) ?? nil) ?? ""
        name = ((try? c.decodeIfPresent(String.self, forKey: .name)) ?? nil) ?? "Song"
        sourceDuration = ((try? c.decodeIfPresent(Double.self, forKey: .sourceDuration)) ?? nil) ?? 0
        start = ((try? c.decodeIfPresent(Double.self, forKey: .start)) ?? nil) ?? 0
        trimStart = ((try? c.decodeIfPresent(Double.self, forKey: .trimStart)) ?? nil) ?? 0
        trimEnd = ((try? c.decodeIfPresent(Double.self, forKey: .trimEnd)) ?? nil) ?? 0
        volume = ((try? c.decodeIfPresent(Double.self, forKey: .volume)) ?? nil) ?? 1
        fadeIn = ((try? c.decodeIfPresent(Double.self, forKey: .fadeIn)) ?? nil) ?? 0
        fadeOut = ((try? c.decodeIfPresent(Double.self, forKey: .fadeOut)) ?? nil) ?? 0
    }
}

extension JEProject {
    private enum CodingKeys: String, CodingKey {
        case name, width, height, fps, layers, audio, beats, markers, workStart, workEnd, fixedDuration
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = ((try? c.decodeIfPresent(String.self, forKey: .name)) ?? nil) ?? "Untitled Edit"
        width = ((try? c.decodeIfPresent(Int.self, forKey: .width)) ?? nil) ?? 1080
        height = ((try? c.decodeIfPresent(Int.self, forKey: .height)) ?? nil) ?? 1920
        fps = ((try? c.decodeIfPresent(Int.self, forKey: .fps)) ?? nil) ?? 30
        // Present-but-wrong-typed layers/audio must THROW so the
        // quarantine/recovery path engages; swallowing the error
        // decoded as an empty project and autosave cemented the wipe.
        // Missing/null still defaults (old-schema files).
        if c.contains(.layers), !(try c.decodeNil(forKey: .layers)) {
            layers = [JELayer].lossy(try c.decode([Lossy<JELayer>].self, forKey: .layers))
        } else { layers = [] }
        if c.contains(.audio), !(try c.decodeNil(forKey: .audio)) {
            audio = try c.decode(JEAudio.self, forKey: .audio)
        } else { audio = nil }
        beats = [Double].lossy((try? c.decodeIfPresent([Lossy<Double>].self, forKey: .beats)) ?? nil)
        markers = [Double].lossy((try? c.decodeIfPresent([Lossy<Double>].self, forKey: .markers)) ?? nil)
        workStart = ((try? c.decodeIfPresent(Double.self, forKey: .workStart)) ?? nil)
        workEnd = ((try? c.decodeIfPresent(Double.self, forKey: .workEnd)) ?? nil)
        fixedDuration = ((try? c.decodeIfPresent(Double.self, forKey: .fixedDuration)) ?? nil)
    }
}

/// .cube 3D LUT parser (pure, unit-tested). Returns cube size and RGBA
/// float data in the layout CIColorCube expects (red fastest-varying).
enum CubeLUT {
    static func parse(_ text: String) -> (size: Int, rgba: [Float])? {
        var size = 0
        var rgb: [Float] = []
        // Lazy line iteration: split() materialized every line of a
        // multi-MB junk file before the oversize guard could exit.
        var parseFailed = false
        text.enumerateLines { rawLine, stop in
            if parseFailed { stop = true; return }
            // Strip BOM from Windows-authored .cube files.
            let line = rawLine.trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}"))
            // Inline comments: strip from first # (TITLE discarded).
            let uncommented = line.split(separator: "#",
                                         maxSplits: 1).first.map(String.init) ?? ""
            let cleanLine = uncommented.trimmingCharacters(in: .whitespaces)
            if cleanLine.isEmpty { return }
            // .cube files from Windows tools use CRLF and often tabs.
            // maxSplits: a 16MB single line must not materialize
            // millions of tokens before the count guard fails it.
            let parts = cleanLine.split(maxSplits: 4,
                                   whereSeparator: { $0 == " " || $0 == "\t" })
                .map(String.init)
            guard let head = parts.first else { return }
            func fail() { parseFailed = true; stop = true }
            switch head.uppercased() {
            case "LUT_3D_SIZE":
                // Exact count, once, before data: trailing junk or a
                // repeated size silently re-grading is worse than refusal.
                guard parts.count == 2, size == 0, rgb.isEmpty,
                      let n = Int(parts[1]),
                      (2...64).contains(n) else { fail(); return }
                size = n
            case "DOMAIN_MIN":
                // Non-default domain would silently shift colors: refuse.
                guard parts.count == 4,
                      Float(parts[1]) == 0, Float(parts[2]) == 0,
                      Float(parts[3]) == 0 else { fail(); return }
            case "DOMAIN_MAX":
                guard parts.count == 4,
                      Float(parts[1]) == 1, Float(parts[2]) == 1,
                      Float(parts[3]) == 1 else { fail(); return }
            case "LUT_1D_SIZE":
                // Combined 1D+3D: dropping the 1D shaper silently
                // shifts colors vs every other tool. Refuse, like
                // non-default DOMAIN/INPUT_RANGE above.
                fail(); return
            case "TITLE":
                return
            case "LUT_1D_INPUT_RANGE", "LUT_3D_INPUT_RANGE":
                // Non-default input range would shift colors silently.
                guard parts.count == 3,
                      Float(parts[1]) == 0, Float(parts[2]) == 1
                else { fail(); return }
                return
            default:
                guard parts.count == 3,
                      let r = Float(parts[0]), let g = Float(parts[1]),
                      let b = Float(parts[2]),
                      r.isFinite, g.isFinite, b.isFinite else { fail(); return }
                // Malformed/unknown line: refusing beats silently
                // shifting every later colour if the count compensates.
                if rgb.count > 64 * 64 * 64 * 3 { fail(); return }
                // Extended-range cubes (film emulation) exceed
                // 0...1 legitimately; pass through with a sane bound
                // instead of silently re-grading.
                rgb.append(min(max(r, -4), 4))
                rgb.append(min(max(g, -4), 4))
                rgb.append(min(max(b, -4), 4))
            }
        }
        guard !parseFailed, size >= 2,
              rgb.count == size * size * size * 3 else { return nil }
        var rgba: [Float] = []
        rgba.reserveCapacity(size * size * size * 4)
        var i = 0
        while i < rgb.count {
            rgba.append(rgb[i]); rgba.append(rgb[i + 1])
            rgba.append(rgb[i + 2]); rgba.append(1)
            i += 3
        }
        return (size, rgba)
    }

    /// Built-in identity LUT data (for tests / no-op grade).
    static func identity(size: Int) -> [Float] {
        let size = min(max(size, 2), 64)
        var rgba: [Float] = []
        let denom = Float(max(1, size - 1))
        for b in 0..<size {
            for g in 0..<size {
                for r in 0..<size {
                    rgba.append(Float(r) / denom)
                    rgba.append(Float(g) / denom)
                    rgba.append(Float(b) / denom)
                    rgba.append(1)
                }
            }
        }
        return rgba
    }
}

extension CubeLUT {
    /// Built-in grade presets as generated cubes (0 Teal & Orange,
    /// 1 Faded Film, 2 Vivid, 3 Cold). Pure, unit-tested.
    static func preset(_ index: Int, size: Int = 16) -> [Float] {
        let size = min(max(size, 2), 64)
        var rgba: [Float] = []
        let denom = Float(max(1, size - 1))
        func clamp(_ v: Float) -> Float { min(max(v, 0), 1) }
        for b in 0..<size {
            for g in 0..<size {
                for r in 0..<size {
                    var red = Float(r) / denom
                    var green = Float(g) / denom
                    var blue = Float(b) / denom
                    let lum = 0.2126 * red + 0.7152 * green + 0.0722 * blue
                    switch index {
                    case 1: // Faded Film: lifted blacks, soft whites
                        red = 0.08 + red * 0.84
                        green = 0.08 + green * 0.84
                        blue = 0.09 + blue * 0.83
                    case 2: // Vivid: saturation push around luma
                        red = lum + (red - lum) * 1.45
                        green = lum + (green - lum) * 1.45
                        blue = lum + (blue - lum) * 1.45
                    case 3: // Cold
                        red *= 0.88; green *= 0.97; blue = blue * 1.08 + 0.03
                    default: // Teal & Orange split tone
                        let warm = (lum - 0.5) * 0.22
                        red += warm; green += warm * 0.25; blue -= warm
                        blue += (0.5 - lum) * 0.10
                        green += (0.5 - lum) * 0.05
                    }
                    rgba.append(clamp(red)); rgba.append(clamp(green))
                    rgba.append(clamp(blue)); rgba.append(1)
                }
            }
        }
        return rgba
    }
}

/// Pre-compose grouping math (pure foundation for the design in
/// overnight/PRECOMPOSE-DESIGN.md; UI/compositor wiring waits for CI).
enum PrecomposeMath {
    /// Given selected layers' timeline spans, the comp layer spans
    /// min(start)...max(end); child starts rebase by -compStart.
    static func plan(spans: [(start: Double, duration: Double)])
        -> (compStart: Double, compDuration: Double, rebasedStarts: [Double])? {
        guard !spans.isEmpty,
              spans.allSatisfy({ $0.start.isFinite && $0.duration.isFinite
                                 && $0.duration > 0 }) else { return nil }
        let compStart = spans.map { $0.start }.min() ?? 0
        let compEnd = spans.map { $0.start + $0.duration }.max() ?? compStart
        return (compStart, compEnd - compStart,
                spans.map { $0.start - compStart })
    }

    /// Nesting depth guard for sanitize (design cap: 3).
    static func depthAllowed(_ depth: Int) -> Bool { depth >= 0 && depth <= 3 }
}

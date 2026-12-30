import Foundation

// Cap — original video editor. No third-party code, assets or branding.
// Everything is free: no paywall, no watermark, no locked features.

enum CanvasRatio: String, Codable, CaseIterable, Identifiable {
    case portrait = "9:16", landscape = "16:9", square = "1:1", feed = "4:5", classic = "4:3"
    case portrait34 = "3:4", cinema = "2.35:1"
    var id: String { rawValue }
    var size: (w: Int, h: Int) {
        switch self {
        case .portrait: return (1080, 1920)
        case .landscape: return (1920, 1080)
        case .square: return (1080, 1080)
        case .feed: return (1080, 1350)
        case .classic: return (1440, 1080)
        case .portrait34: return (1080, 1440)
        case .cinema: return (1880, 800)
        }
    }
}

/// Scale that maps a source frame into the canvas. Fill (crop)
/// covers the canvas and cuts off the overflow; Fit shows the
/// whole source and leaves the rest to the background. The
/// renderer always filled, so the blurred/color background could
/// never show around a normal clip and changing ratio silently
/// cropped instead of letterboxing.
func canvasFitScale(sourceW: Double, sourceH: Double,
                    canvasW: Double, canvasH: Double,
                    fitWhole: Bool) -> Double {
    guard sourceW > 0, sourceH > 0, canvasW > 0, canvasH > 0 else { return 1 }
    let sx = canvasW / sourceW, sy = canvasH / sourceH
    return fitWhole ? min(sx, sy) : max(sx, sy)
}

/// Output pixel size for an export resolution. Resolution is the
/// SHORT side (720p portrait = 720x1280, 4K landscape =
/// 3840x2160); dimensions are even for H.264.
func exportDimensions(ratio: CanvasRatio, resolution: Int) -> (w: Int, h: Int) {
    let size = ratio.size
    let scale = Double(max(144, resolution)) / Double(min(size.w, size.h))
    func even(_ v: Double) -> Int { max(2, Int(v) / 2 * 2) }
    return (even(Double(size.w) * scale), even(Double(size.h) * scale))
}

/// Video bit rate the exporter writes (shared with the export
/// sheet's size estimate so the estimate matches the file).
func exportBitRate(width: Int, height: Int, fps: Int) -> Int {
    min(max(Int(Double(width * height * max(1, fps)) * 0.2), 2_000_000),
        45_000_000)
}

/// "#RRGGBB" (any case, optional #) normalized, nil if not a
/// plain 6-digit hex color. The old parser scanned a hex prefix,
/// so "12zz" silently became near-black instead of invalid.
func normalizedHexColor(_ raw: String) -> String? {
    var s = raw.trimmingCharacters(in: .whitespaces)
    if s.hasPrefix("#") { s.removeFirst() }
    guard s.count == 6, s.allSatisfy({ $0.isHexDigit }) else { return nil }
    return "#" + s.uppercased()
}

/// Largest size with the source aspect that fits a square box.
/// Sticker symbols were drawn into a square rect, stretching
/// non-square symbols (music.note, arrows) out of shape.
func aspectFitSize(sourceW: Double, sourceH: Double,
                   box: Double) -> (w: Double, h: Double) {
    guard sourceW > 0, sourceH > 0, box > 0 else { return (box, box) }
    let scale = min(box / sourceW, box / sourceH)
    return (sourceW * scale, sourceH * scale)
}

/// Pixel rect (UIKit top-left origin, integral, clamped to the
/// canvas) that contains a rotated/scaled overlay whose unrotated
/// half-extents are halfW/halfH around (centerX, centerY) in
/// canvas pixels. Sticker/shape overlays rasterized into a
/// full-canvas bitmap each frame (~33MB at 4K, retained in the
/// lazy CI graph); cropping to this AABB keeps the same pixels
/// for a fraction of the memory. Nil when nothing is on canvas.
func overlayCropRect(centerX: Double, centerY: Double,
                     halfW: Double, halfH: Double,
                     rotationDegrees: Double, scale: Double,
                     canvasW: Double, canvasH: Double)
    -> (x: Double, y: Double, w: Double, h: Double)? {
    guard canvasW > 0, canvasH > 0, halfW > 0, halfH > 0,
          scale > 0 else { return nil }
    let rad = abs(rotationDegrees) * .pi / 180
    let c = abs(cos(rad)), s = abs(sin(rad))
    let aabbHalfW = (halfW * c + halfH * s) * scale
    let aabbHalfH = (halfW * s + halfH * c) * scale
    let x0 = max(0, (centerX - aabbHalfW).rounded(.down))
    let y0 = max(0, (centerY - aabbHalfH).rounded(.down))
    let x1 = min(canvasW, (centerX + aabbHalfW).rounded(.up))
    let y1 = min(canvasH, (centerY + aabbHalfH).rounded(.up))
    guard x1 > x0, y1 > y0 else { return nil }
    return (x0, y0, x1 - x0, y1 - y0)
}

/// Home project search: blank query matches everything, otherwise
/// a case/diacritic-insensitive substring of the project name.
func projectNameMatches(_ name: String, query: String) -> Bool {
    let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !q.isEmpty else { return true }
    return name.range(of: q, options: [.caseInsensitive,
                                        .diacriticInsensitive]) != nil
}

/// Project names come from rename fields and saved files: a pasted
/// multi-line mega-string broke the home row and status line, and
/// duplicate-of-duplicate grew the name without bound. Collapse
/// whitespace, cap the length, nil when nothing is left.
func normalizedProjectName(_ raw: String) -> String? {
    let collapsed = raw
        .components(separatedBy: .whitespacesAndNewlines)
        .filter { !$0.isEmpty }
        .joined(separator: " ")
    guard !collapsed.isEmpty else { return nil }
    let capped = String(collapsed.prefix(80))
        .trimmingCharacters(in: .whitespaces)
    return capped.isEmpty ? nil : capped
}

/// "X copy", truncating X so the suffix always survives the cap.
func duplicatedProjectName(_ raw: String) -> String {
    let base = normalizedProjectName(raw) ?? "Untitled Edit"
    let suffix = " copy"
    guard base.count + suffix.count > 80 else { return base + suffix }
    let trimmed = String(base.prefix(80 - suffix.count))
        .trimmingCharacters(in: .whitespaces)
    return trimmed + suffix
}

/// Which editor tool styles an overlay kind. Preview and timeline
/// tap-to-open both route through here: stickers/shapes style in
/// Stickers, where their controls live (cycle 28: the timeline
/// tap still sent shapes to Text).
func overlayStyleToolName(_ kind: OverlayKind) -> String {
    switch kind {
    case .sticker, .shape: return "Stickers"
    case .text, .caption: return "Text"
    }
}

/// Timeline row label/icon for an overlay. Shapes carry their
/// kind in `symbol` and default `text` ("Text"), so the row used
/// to read "Text" with a smiley icon; stickers showed the raw SF
/// Symbol name. Blank text/caption falls back to its kind name.
func overlayTimelineLabel(_ overlay: Overlay) -> String {
    switch overlay.kind {
    case .shape:
        return overlay.symbol.isEmpty ? "Shape"
            : overlay.symbol.prefix(1).uppercased()
                + overlay.symbol.dropFirst()
    case .sticker:
        return "Sticker"
    case .text, .caption:
        let trimmed = overlay.text
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty
            ? (overlay.kind == .caption ? "Caption" : "Text")
            : trimmed
    }
}
func overlayTimelineIcon(_ overlay: Overlay) -> String {
    switch overlay.kind {
    case .text: return "textformat"
    case .caption: return "captions.bubble"
    case .sticker: return "face.smiling"
    case .shape:
        switch overlay.symbol {
        case "ellipse": return "circle"
        case "triangle": return "triangle"
        case "line": return "line.diagonal"
        default: return "rectangle"
        }
    }
}

/// Transport clock ("1:05.3"); hostile/negative input clamps to
/// zero instead of rendering "-1:-5.-3" or trapping on infinity.
func transportTimeText(_ seconds: Double) -> String {
    let clamped = min(max(seconds.isFinite ? seconds : 0, 0), 359999.9)
    let total = Int(clamped * 10)
    return String(format: "%d:%02d.%d",
                  total / 600, (total / 10) % 60, total % 10)
}

/// Whether a text/caption overlay exactly matches a style preset
/// (the fields applying the preset writes). The style chips used
/// `selected: { _ in false }`, so no chip ever showed as applied
/// even right after tapping it.
func textStyleMatches(_ style: TextStylePreset,
                      _ overlay: Overlay) -> Bool {
    (overlay.kind == .text || overlay.kind == .caption)
        && overlay.fontName == style.fontName
        && normalizedHexColor(overlay.colorHex) == style.colorHex
        && normalizedHexColor(overlay.strokeHex) == style.strokeHex
        && abs(overlay.strokeWidth - style.strokeWidth) < 0.01
        && overlay.backgroundHex.flatMap(normalizedHexColor)
            == style.backgroundHex
        && overlay.animationIn == style.animationIn
}

/// A picked effect/filter at intensity 0 renders as nothing while
/// its chip stays highlighted — the sheet must say so, and picking
/// a new one must restore a visible amount (the AI sheet already
/// reset intensity; Effects/Filters did not).
func pickedAmountIsInvisible(isNone: Bool, amount: Double) -> Bool {
    !isNone && !(amount > 0)
}
func restoredPickAmount(current: Double, fallback: Double) -> Double {
    current > 0 ? current : fallback
}

/// Whether opening a tool must pause playback first. Tools that
/// write at the playhead (Edit/Stickers transform sliders trail a
/// trail of keyframes, Captions adds at the playhead, Speed
/// changes the timeline under the audio player, transition and
/// animation picks seek) or record/generate audio break under a
/// moving playhead, and the modal sheet hides the transport.
/// Overlay joins them: its
/// Text/Sticker/Shape/PiP buttons place at the playhead, so live
/// playback landed items wherever it wandered behind the sheet.
/// Effects/Filters/Adjust/Canvas stay live so the preview
/// can play while they are tuned.
func capToolPausesPlayback(_ toolName: String) -> Bool {
    switch toolName {
    case "Edit", "Audio", "Text", "Overlay", "Animation", "Speed",
         "Keyframe", "Captions", "Stickers", "AI tools", "Project":
        return true
    default:
        return false
    }
}

/// Voiceover elapsed label ("0:07"); hostile/negative input clamps.
func recordingElapsedText(_ seconds: Double) -> String {
    let total = Int(min(max(seconds.isFinite ? seconds : 0, 0), 359999))
    return String(format: "%d:%02d", total / 60, total % 60)
}

/// Normalize a rotation to -180...180 without snapping (sanitize:
/// a hand-edited 720 left the rotation slider out of range).
func normalizedRotation(_ degrees: Double) -> Double {
    guard degrees.isFinite else { return 0 }
    var d = degrees.truncatingRemainder(dividingBy: 360)
    if d > 180 { d -= 360 }
    if d < -180 { d += 360 }
    return d
}

/// Copy of an overlay for Duplicate: new identity, placed right
/// after the original on the timeline (clamped inside the project
/// so the copy is never born past the end, invisible).
func duplicatedOverlay(_ overlay: Overlay,
                       projectDuration: Double) -> Overlay {
    var copy = overlay
    copy.id = UUID()
    if projectDuration > 0 {
        copy.start = min(overlay.end,
                         max(0, projectDuration - overlay.duration))
    }
    return copy
}

enum TransitionKind: String, Codable, CaseIterable, Identifiable {
    case none = "None", fade = "Fade", dissolve = "Dissolve"
    case slideLeft = "Slide Left", slideRight = "Slide Right"
    case slideUp = "Slide Up", slideDown = "Slide Down"
    case zoomIn = "Zoom In", zoomOut = "Zoom Out", blur = "Blur"
    case flashWhite = "Flash White", flashBlack = "Flash Black"
    case glitch = "Glitch", spin = "Spin", whip = "Whip"
    case bounce = "Bounce", dipBlack = "Dip Black", dipWhite = "Dip White"
    case shake = "Shake", rgbSplit = "RGB Split"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .none: return "minus.circle"
        case .fade, .dissolve: return "circle.lefthalf.filled"
        case .slideLeft: return "arrow.left"
        case .slideRight: return "arrow.right"
        case .slideUp: return "arrow.up"
        case .slideDown: return "arrow.down"
        case .zoomIn: return "plus.magnifyingglass"
        case .zoomOut: return "minus.magnifyingglass"
        case .blur: return "drop.fill"
        case .flashWhite: return "sun.max.fill"
        case .flashBlack: return "moon.fill"
        case .glitch, .rgbSplit: return "waveform.path"
        case .spin: return "arrow.triangle.2.circlepath"
        case .whip: return "wind"
        case .bounce: return "arrow.up.and.down"
        case .dipBlack, .dipWhite: return "rectangle.lefthalf.inset.filled"
        case .shake: return "iphone.radiowaves.left.and.right"
        }
    }
}

enum FilterKind: String, Codable, CaseIterable, Identifiable {
    case none = "Original", vivid = "Vivid", cinema = "Cinema", tealOrange = "Teal Orange"
    case faded = "Faded Film", cold = "Cold", warm = "Warm", mono = "Mono"
    case noir = "Noir", sepia = "Sepia", golden = "Golden Hour", neon = "Neon"
    case pastel = "Pastel", moody = "Moody", bright = "Bright", retro = "Retro"
    case ice = "Ice", sunset = "Sunset", forest = "Forest", rose = "Rose"
    var id: String { rawValue }
    /// brightness, contrast, saturation, temperature shift
    var grade: (b: Double, c: Double, s: Double, t: Double) {
        switch self {
        case .none: return (0, 1, 1, 0)
        case .vivid: return (0.02, 1.15, 1.45, 0)
        case .cinema: return (-0.02, 1.2, 0.85, -0.05)
        case .tealOrange: return (0, 1.18, 1.2, 0.12)
        case .faded: return (0.08, 0.82, 0.75, 0.05)
        case .cold: return (0, 1.05, 0.9, -0.25)
        case .warm: return (0.03, 1.05, 1.15, 0.25)
        case .mono: return (0, 1.1, 0, 0)
        case .noir: return (-0.05, 1.45, 0, 0)
        case .sepia: return (0.02, 1.0, 0.35, 0.35)
        case .golden: return (0.05, 1.08, 1.3, 0.35)
        case .neon: return (0, 1.25, 1.8, -0.1)
        case .pastel: return (0.1, 0.85, 0.8, 0.05)
        case .moody: return (-0.08, 1.25, 0.8, -0.08)
        case .bright: return (0.12, 0.95, 1.15, 0)
        case .retro: return (0.04, 0.9, 0.85, 0.18)
        case .ice: return (0.05, 1.0, 0.75, -0.35)
        case .sunset: return (0.02, 1.1, 1.35, 0.3)
        case .forest: return (-0.02, 1.12, 1.1, -0.05)
        case .rose: return (0.06, 0.95, 1.2, 0.15)
        }
    }
}

enum EffectKind: String, Codable, CaseIterable, Identifiable {
    case none = "None", blur = "Blur", glow = "Glow", shake = "Shake"
    case zoomPunch = "Zoom Punch", flash = "Flash", glitch = "Glitch"
    case oldFilm = "Old Film", lightLeak = "Light Leak", strobe = "Strobe"
    case mirror = "Mirror", kaleidoscope = "Kaleidoscope", fisheye = "Fisheye"
    case bulge = "Bulge", twirl = "Twirl", mosaic = "Mosaic"
    case posterize = "Posterize", invert = "Invert", vignette = "Vignette"
    case grain = "Grain", letterbox = "Letterbox", chromaKey = "Chroma Key"
    case rgbSplit = "RGB Split", sharpen = "Sharpen", dreamy = "Dreamy"
    case retouch = "Retouch", relight = "Relight", personCutout = "Remove BG"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .none: return "minus.circle"
        case .blur, .dreamy: return "drop.fill"
        case .glow, .lightLeak: return "sun.max.fill"
        case .shake: return "iphone.radiowaves.left.and.right"
        case .zoomPunch: return "plus.magnifyingglass"
        case .flash, .strobe: return "bolt.fill"
        case .glitch, .rgbSplit: return "waveform.path"
        case .oldFilm, .grain: return "film"
        case .mirror: return "rectangle.split.2x1"
        case .kaleidoscope: return "sparkles"
        case .fisheye, .bulge: return "circle.circle"
        case .twirl: return "tornado"
        case .mosaic: return "square.grid.3x3.fill"
        case .posterize: return "paintpalette.fill"
        case .invert: return "circle.righthalf.filled"
        case .vignette, .letterbox: return "rectangle.inset.filled"
        case .chromaKey: return "person.crop.rectangle"
        case .sharpen: return "triangle.fill"
        case .retouch: return "face.smiling"
        case .relight: return "lightbulb.fill"
        case .personCutout: return "person.crop.rectangle.badge.plus"
        }
    }
}

enum AnimationKind: String, Codable, CaseIterable, Identifiable {
    case none = "None", fade = "Fade", pop = "Pop", slideUp = "Slide Up"
    case slideDown = "Slide Down", slideLeft = "Slide Left", slideRight = "Slide Right"
    case zoom = "Zoom", spin = "Spin", bounce = "Bounce", shake = "Shake"
    case pulse = "Pulse", typewriter = "Typewriter", rise = "Rise"
    var id: String { rawValue }
}

enum SpeedCurve: String, Codable, CaseIterable, Identifiable {
    case normal = "Normal", montage = "Montage", hero = "Hero"
    case bullet = "Bullet Time", flashIn = "Flash In", flashOut = "Flash Out"
    case rampUp = "Ramp Up", rampDown = "Ramp Down", smooth = "Smooth Slow-Mo"
    var id: String { rawValue }
    /// Maps output progress 0...1 to source progress 0...1.
    func map(_ p: Double) -> Double {
        let x = min(max(p, 0), 1)
        let mapped: Double
        switch self {
        case .normal: mapped = x
        case .montage: mapped = x < 0.5 ? x * 0.6 : 0.3 + (x - 0.5) * 1.4
        case .hero: mapped = x < 0.35 ? x * 1.6 : (x < 0.65 ? 0.56 + (x - 0.35) * 0.35 : 0.665 + (x - 0.65) * 0.96)
        case .bullet: mapped = x < 0.4 ? x * 1.5 : (x < 0.6 ? 0.6 + (x - 0.4) * 0.2 : 0.64 + (x - 0.6) * 0.9)
        case .flashIn: mapped = pow(x, 0.55)
        case .flashOut: mapped = pow(x, 1.8)
        case .rampUp: mapped = x * x * (3 - 2 * x) * 0.4 + x * x * 0.6
        case .rampDown: mapped = 1 - pow(1 - x, 2)
        case .smooth: mapped = x * x * (3 - 2 * x)
        }
        // Hero overshoots 1.0 by 0.001 at the end; never map past
        // the trimmed source span.
        return min(max(mapped, 0), 1)
    }
}

struct Adjust: Codable, Equatable {
    var brightness = 0.0      // -0.5...0.5
    var contrast = 1.0        // 0.5...1.5
    var saturation = 1.0      // 0...2
    var exposure = 0.0        // -2...2
    var temperature = 0.0     // -1...1
    var tint = 0.0            // -1...1
    var hue = 0.0             // degrees
    var sharpen = 0.0         // 0...1
    var vignette = 0.0        // 0...1
    var grain = 0.0           // 0...1
    var fade = 0.0            // 0...1
    var highlights = 0.0
    var shadows = 0.0
}

struct Keyframe: Codable, Identifiable, Equatable {
    var id = UUID()
    var time: Double          // seconds from item start
    var x = 0.5, y = 0.5      // normalized position
    var scale = 1.0
    var rotation = 0.0        // degrees
    var opacity = 1.0
}

struct Clip: Codable, Identifiable, Equatable {
    var id = UUID()
    var fileName: String
    var name: String
    var isImage = false
    var sourceDuration: Double
    var trimStart = 0.0
    var trimEnd: Double? = nil          // source seconds; nil = full
    var speed = 1.0                     // 0.1...10
    var speedCurve: SpeedCurve = .normal
    var reverse = false
    var freeze = false
    var volume = 1.0
    var muted = false
    var audioFadeIn = 0.0
    var audioFadeOut = 0.0
    var filter: FilterKind = .none
    var filterAmount = 1.0
    var effect: EffectKind = .none
    var effectAmount = 0.7
    var adjust = Adjust()
    var transition: TransitionKind = .none   // into NEXT clip
    var transitionDuration = 0.5
    var animationIn: AnimationKind = .none
    var animationOut: AnimationKind = .none
    var animationCombo: AnimationKind = .none
    var animationDuration = 0.5   // in/out window seconds
    var maskShape = "none"              // none|rect|ellipse|split
    var maskFeather = 0.3
    var chromaHue = 120.0               // degrees
    var scale = 1.0
    var rotation = 0.0
    var opacity = 1.0
    var posX = 0.5
    var posY = 0.5
    var startTime = 0.0   // overlay clips only
    var keyframes: [Keyframe] = []

    var sourceSpan: Double {
        if isImage { return max(0.1, (trimEnd ?? sourceDuration) - trimStart) }
        return max(0.1, min(sourceDuration, trimEnd ?? sourceDuration) - trimStart)
    }
    var duration: Double { freeze ? max(0.5, sourceSpan) : sourceSpan / max(0.1, speed) }
    /// Trim one timeline edge by an output-seconds delta (dragging the
    /// left edge right is positive, dragging the right edge right is
    /// positive). Source delta scales by speed (freeze: 1:1, its span
    /// IS its duration); reversed clips show their source end first,
    /// so their left edge trims trimEnd and right edge trimStart.
    /// Span never drops below 0.2 source-seconds and never extends
    /// past the source. Returns the output duration change applied.
    @discardableResult
    mutating func applyTrim(leftEdge: Bool, outputDelta: Double) -> Double {
        let before = duration
        let rate = freeze ? 1.0 : max(0.1, speed)
        // Reversed: dragging either edge right moves the source
        // boundary down (playback start is the source end).
        let srcDelta = outputDelta * rate * (reverse && !freeze ? -1 : 1)
        let end = trimEnd ?? sourceDuration
        let minSpan = 0.2
        if leftEdge != (reverse && !freeze) {
            // Edge that moves trimStart: dragging right shortens.
            trimStart = min(max(0, trimStart + srcDelta), end - minSpan)
        } else {
            // Edge that moves trimEnd: dragging right lengthens.
            trimEnd = max(min(sourceDuration, end + srcDelta),
                          trimStart + minSpan)
        }
        return duration - before
    }
    /// Source time for output-local time.
    func sourceTime(atLocal t: Double) -> Double {
        if freeze { return trimStart }
        let p = min(max(t / max(duration, 0.001), 0), 1)
        var mapped = speedCurve.map(p)
        if reverse { mapped = 1 - mapped }
        return trimStart + mapped * sourceSpan
    }
}

enum OverlayKind: String, Codable { case text, sticker, shape, caption }

struct Overlay: Codable, Identifiable, Equatable {
    var id = UUID()
    var kind: OverlayKind = .text
    var text = "Text"
    var symbol = "star.fill"            // sticker SF Symbol
    var start = 0.0
    var duration = 2.0
    var x = 0.5, y = 0.5
    var scale = 1.0
    var rotation = 0.0
    var opacity = 1.0
    var fontSize = 72.0
    var fontName = "Heavy"              // Heavy|Bold|Rounded|Serif|Mono|Italic
    var colorHex = "#FFFFFF"
    var strokeHex = "#000000"
    var strokeWidth = 4.0
    var shadow = true
    var backgroundHex: String? = nil
    var letterSpacing = 0.0
    var animationIn: AnimationKind = .none
    var animationOut: AnimationKind = .none
    var animationCombo: AnimationKind = .none
    var animationDuration = 0.5   // in/out window seconds
    var keyframes: [Keyframe] = []
    /// Karaoke captions: highlight the currently-spoken word
    /// (word timing proportional to word length). Default off so
    /// existing projects render identically.
    var karaoke = false
    var end: Double { start + duration }
}

struct AudioTrack: Codable, Identifiable, Equatable {
    var id = UUID()
    var fileName: String
    var name: String
    var sourceDuration: Double
    var start = 0.0
    var trimStart = 0.0
    var trimEnd: Double? = nil          // source seconds; nil = full
    var volume = 0.8
    var fadeIn = 0.0
    var fadeOut = 0.0
    var speed = 1.0
    /// Extra stacked clips only: true for voiceover/TTS takes, false
    /// for music/SFX. Drives auto-ducking (voice ducks music) and
    /// the auto-captions source picker ordering.
    var isVoice = false
    var sourceSpan: Double {
        max(0, min(sourceDuration, trimEnd ?? sourceDuration) - trimStart)
    }
    /// Timeline seconds this track occupies (before project-end clamp).
    var duration: Double { sourceSpan / max(0.1, speed) }
    var end: Double { start + duration }
}

struct CapProject: Codable, Equatable {
    var id = UUID()
    var version = 1
    var name = "Untitled Edit"
    var ratio: CanvasRatio = .portrait
    var fps = 30
    var backgroundHex = "#000000"
    var backgroundBlur = true
    /// false = clips fill/crop the canvas (old behavior, kept as
    /// default so existing edits render identically); true = the
    /// whole clip fits inside and the blurred/color background
    /// shows around it (CapCut's canvas background).
    var fitWholeClip = false
    var clips: [Clip] = []
    var overlayClips: [Clip] = []   // PiP video/photo overlays
    var overlays: [Overlay] = []
    var music: AudioTrack? = nil
    var voice: AudioTrack? = nil
    /// Extra stacked audio (SFX, second music/voice takes). CapCut
    /// allows many audio clips; with only music+voice slots every
    /// SFX replaced the voiceover and a second import replaced the
    /// music. These mix alongside music/voice in preview + export.
    var audioClips: [AudioTrack] = []
    var beats: [Double] = []
    /// Auto-ducking: music (and stacked non-voice audio) drops to
    /// `duckLevel` of its volume while voice plays, in preview and
    /// export. Off by default so old projects sound identical.
    var duckMusic = false
    var duckLevel = 0.25
    var pendingTemplate: String? = nil  // home template awaiting clips
    func overlap(after index: Int) -> Double {
        guard clips.indices.contains(index), index + 1 < clips.count,
              clips[index].transition != .none else { return 0 }
        return min(clips[index].transitionDuration, clips[index].duration / 2,
                   clips[index + 1].duration / 2)
    }
    var duration: Double {
        var total = clips.reduce(0) { $0 + $1.duration }
        for i in clips.indices { total -= overlap(after: i) }
        return max(0, total)
    }
    func clipStart(_ index: Int) -> Double {
        var start = clips.prefix(index).reduce(0) { $0 + $1.duration }
        for i in 0..<index { start -= overlap(after: i) }
        return start
    }
    func clipIndex(at t: Double) -> (index: Int, local: Double)? {
        for (i, c) in clips.enumerated() {
            let start = clipStart(i)
            if t >= start, t < start + c.duration { return (i, t - start) }
        }
        if let last = clips.indices.last { return (last, clips[last].duration) }
        return nil
    }
    /// Times a scrub/move/trim should magnetize to: project ends,
    /// clip boundaries, beats, overlay and audio edges.
    var snapTargets: [Double] {
        var targets = [0.0, duration]
        for i in clips.indices {
            targets.append(clipStart(i))
            targets.append(clipStart(i) + clips[i].duration - overlap(after: i))
        }
        targets += beats
        for c in overlayClips { targets += [c.startTime, c.startTime + c.duration] }
        for o in overlays { targets += [o.start, o.end] }
        if let music { targets += [music.start, music.end] }
        if let voice { targets += [voice.start, voice.end] }
        for a in audioClips { targets += [a.start, a.end] }
        return targets.filter { $0 >= 0 && $0 <= duration }
    }
}

/// Snap `t` to the nearest target within `threshold` seconds.
func snappedTime(_ t: Double, targets: [Double], threshold: Double) -> Double {
    guard threshold > 0,
          let best = targets.min(by: { abs($0 - t) < abs($1 - t) }),
          abs(best - t) <= threshold else { return t }
    return best
}

/// Greedy lane assignment so overlapping timeline items stack in rows
/// instead of drawing on top of each other. Input order is preserved
/// in the result; items are placed by start time.
func timelineLanes(_ items: [(start: Double, end: Double)]) -> [Int] {
    var lanes = [Int](repeating: 0, count: items.count)
    var laneEnds: [Double] = []
    for i in items.indices.sorted(by: { items[$0].start < items[$1].start }) {
        if let lane = laneEnds.firstIndex(where: { $0 <= items[i].start + 0.001 }) {
            lanes[i] = lane
            laneEnds[lane] = items[i].end
        } else {
            lanes[i] = laneEnds.count
            laneEnds.append(items[i].end)
        }
    }
    return lanes
}

/// Height the timeline rows need at the current lane counts
/// (ruler 22 + clips 62 + overlay lanes 28 + audio rows, 6pt
/// row gaps, 6pt top padding). The editor compares this with
/// the space it actually has: with many overlay/audio lanes
/// the rows used to overflow past the tool row with the lower
/// lanes unreachable, so the timeline scrolls vertically
/// only when this exceeds the viewport.
func timelineContentHeight(overlayLanes: Int, hasMusic: Bool,
                           hasVoice: Bool,
                           extraAudioLanes: Int) -> Double {
    var audioRows: [Double] = []
    if hasMusic { audioRows.append(26) }
    if hasVoice { audioRows.append(26) }
    if extraAudioLanes > 0 {
        audioRows.append(Double(extraAudioLanes) * 30)
    }
    // No audio at all still shows the "Add audio" pill (~28pt).
    let audioHeight = audioRows.isEmpty
        ? 28
        : audioRows.reduce(0, +) + Double(audioRows.count - 1) * 4
    return 6 + 22 + 62 + Double(max(1, overlayLanes)) * 28
        + audioHeight + 18
}

// MARK: - Catalogs (all free)

struct TextStylePreset: Identifiable, Hashable {
    var id: String { name }
    var name: String
    var fontName: String
    var colorHex: String
    var strokeHex: String
    var strokeWidth: Double
    var backgroundHex: String?
    var animationIn: AnimationKind
    static let all: [TextStylePreset] = [
        .init(name: "Bold White", fontName: "Heavy", colorHex: "#FFFFFF", strokeHex: "#000000", strokeWidth: 5, backgroundHex: nil, animationIn: .pop),
        .init(name: "Caption", fontName: "Bold", colorHex: "#FFFFFF", strokeHex: "#000000", strokeWidth: 0, backgroundHex: "#000000", animationIn: .fade),
        .init(name: "Neon", fontName: "Heavy", colorHex: "#00E5FF", strokeHex: "#0033FF", strokeWidth: 3, backgroundHex: nil, animationIn: .pop),
        .init(name: "Gold Title", fontName: "Serif", colorHex: "#FFD54F", strokeHex: "#5D4037", strokeWidth: 2, backgroundHex: nil, animationIn: .rise),
        .init(name: "Red Impact", fontName: "Heavy", colorHex: "#FF1744", strokeHex: "#FFFFFF", strokeWidth: 4, backgroundHex: nil, animationIn: .bounce),
        .init(name: "Soft Rounded", fontName: "Rounded", colorHex: "#FFFFFF", strokeHex: "#FF80AB", strokeWidth: 3, backgroundHex: nil, animationIn: .fade),
        .init(name: "Typewriter", fontName: "Mono", colorHex: "#69F0AE", strokeHex: "#000000", strokeWidth: 2, backgroundHex: "#101010", animationIn: .typewriter),
        .init(name: "Elegant", fontName: "Italic", colorHex: "#F5F5F5", strokeHex: "#000000", strokeWidth: 1, backgroundHex: nil, animationIn: .fade),
        .init(name: "Outline", fontName: "Heavy", colorHex: "#000000", strokeHex: "#FFFFFF", strokeWidth: 6, backgroundHex: nil, animationIn: .zoom),
        .init(name: "Highlight", fontName: "Bold", colorHex: "#000000", strokeHex: "#000000", strokeWidth: 0, backgroundHex: "#FFEB3B", animationIn: .slideUp),
    ]
}

enum StickerCatalog {
    static let symbols = [
        "star.fill", "heart.fill", "bolt.fill", "flame.fill", "crown.fill",
        "sparkles", "music.note", "play.fill", "camera.fill", "eye.fill",
        "hand.thumbsup.fill", "face.smiling.fill", "moon.fill", "sun.max.fill",
        "cloud.fill", "snowflake", "leaf.fill", "pawprint.fill", "gamecontroller.fill",
        "trophy.fill", "gift.fill", "balloon.fill", "party.popper.fill", "arrow.up.right",
        "checkmark.circle.fill", "xmark.circle.fill", "exclamationmark.triangle.fill",
        "questionmark.circle.fill", "circle.fill", "square.fill", "triangle.fill",
        "diamond.fill", "hexagon.fill", "seal.fill", "shield.fill", "key.fill",
    ]
    static let emoji = ["🔥", "💯", "⭐", "❤️", "😂", "😱", "👑", "⚡", "🎬", "🎵",
                        "✨", "💥", "👀", "🙌", "🥶", "😎", "🤯", "👏", "💀", "🚀"]
}

func interpolateKeyframes(_ kfs: [Keyframe], at t: Double,
                          fallback: (x: Double, y: Double, scale: Double, rotation: Double, opacity: Double))
    -> (x: Double, y: Double, scale: Double, rotation: Double, opacity: Double) {
    let sorted = kfs.sorted { $0.time < $1.time }
    guard let first = sorted.first else { return fallback }
    if t <= first.time { return (first.x, first.y, first.scale, first.rotation, first.opacity) }
    if let last = sorted.last, t >= last.time {
        return (last.x, last.y, last.scale, last.rotation, last.opacity)
    }
    for i in 0..<(sorted.count - 1) {
        let a = sorted[i], b = sorted[i + 1]
        if t >= a.time && t <= b.time {
            let p = (t - a.time) / max(0.0001, b.time - a.time)
            let e = p * p * (3 - 2 * p)
            // Shortest path across the -180/180 wrap: 170 -> -170
            // is a 20-degree turn, not a 340-degree spin the long
            // way through 0.
            let rotation = normalizedRotation(
                a.rotation
                + normalizedRotation(b.rotation - a.rotation) * e)
            return (a.x + (b.x - a.x) * e, a.y + (b.y - a.y) * e,
                    a.scale + (b.scale - a.scale) * e,
                    rotation,
                    a.opacity + (b.opacity - a.opacity) * e)
        }
    }
    return fallback
}


// MARK: - Split / merge clips

/// Split a clip at output-local points (seconds from its start,
/// strictly inside). Each piece keeps the exact timeline span the
/// points define: a curve-speed clip's pieces get the average speed
/// of their span, because resetting the curve at the old constant
/// speed moved the cut off the playhead/beat (the source span a
/// curve covers in half the time is not half the source). Audio
/// fades belong to the whole clip (first piece keeps fade-in, last
/// keeps fade-out; middle pieces used to fade at every cut), in/out
/// animations likewise, the transition stays on the last piece, and
/// keyframed pieces get boundary keyframes at the interpolated
/// transform so the picture does not jump at the cut.
func splitClipPieces(_ clip: Clip, atLocalPoints points: [Double]) -> [Clip] {
    let cuts = Array(Set(points.filter {
        $0 > 0.05 && $0 < clip.duration - 0.05
    })).sorted()
    guard !cuts.isEmpty else { return [clip] }
    let bounds = [0.0] + cuts + [clip.duration]
    var pieces: [Clip] = []
    for i in 0..<(bounds.count - 1) {
        let start = bounds[i], end = bounds[i + 1]
        var piece = clip
        piece.id = UUID()
        if clip.freeze {
            // Freeze duration is its source span; split the span so
            // the frozen pieces keep the original total duration.
            piece.trimEnd = piece.trimStart + (end - start)
        } else if clip.reverse {
            // Reversed playback shows the source end first; the
            // first timeline piece owns the later source span.
            piece.trimStart = clip.sourceTime(atLocal: end)
            piece.trimEnd = clip.sourceTime(atLocal: start)
        } else {
            piece.trimStart = clip.sourceTime(atLocal: start)
            piece.trimEnd = clip.sourceTime(atLocal: end)
        }
        piece.speedCurve = .normal
        if !clip.freeze {
            // Average speed over this span, so the piece lasts
            // exactly end-start (clamped to the supported range).
            piece.speed = min(max(piece.sourceSpan / max(0.05, end - start),
                                  0.1), 10)
        }
        if i > 0 {
            piece.animationIn = .none
            piece.audioFadeIn = 0
        }
        if i < bounds.count - 2 {
            piece.animationOut = .none
            piece.audioFadeOut = 0
            piece.transition = .none
        }
        if clip.keyframes.isEmpty {
            piece.keyframes = []
        } else {
            piece.keyframes = clip.keyframes
                .filter { $0.time > start && $0.time < end }
                .map { var k = $0; k.time -= start; return k }
            let head = clip.transform(atLocal: start)
            upsertKeyframe(&piece.keyframes, at: 0, x: head.x, y: head.y,
                           scale: head.scale, rotation: head.rotation,
                           opacity: head.opacity)
            let tail = clip.transform(atLocal: end)
            upsertKeyframe(&piece.keyframes, at: end - start,
                           x: tail.x, y: tail.y, scale: tail.scale,
                           rotation: tail.rotation, opacity: tail.opacity)
        }
        pieces.append(piece)
    }
    return pieces
}

/// Merge two adjacent main-track clips back into one, or nil when
/// they cannot merge without changing the edit: different source,
/// non-contiguous trims, different speed/curve/reverse/freeze or
/// look/audio settings, or a transition on the cut between them
/// (merging would remove its overlap and shift everything after).
/// Inverse of splitClipPieces for the common split-then-merge case.
func mergedClip(_ a: Clip, _ b: Clip) -> Clip? {
    guard a.fileName == b.fileName, a.isImage == b.isImage,
          a.sourceDuration == b.sourceDuration,
          a.reverse == b.reverse, a.freeze == b.freeze,
          a.speedCurve == .normal, b.speedCurve == .normal,
          abs(a.speed - b.speed) < 0.0001,
          a.transition == .none else { return nil }
    // Everything except identity, trims, keyframes, fades and the
    // in/out/transition ownership must match, or one half's look
    // would silently win over the other's.
    func normalized(_ c: Clip) -> Clip {
        var n = c
        n.id = a.id; n.name = a.name
        n.trimStart = 0; n.trimEnd = nil; n.keyframes = []
        n.animationIn = .none; n.animationOut = .none
        n.transition = .none; n.transitionDuration = 0
        n.audioFadeIn = 0; n.audioFadeOut = 0
        return n
    }
    guard normalized(a) == normalized(b) else { return nil }
    var merged = a
    if a.freeze {
        guard abs(a.trimStart - b.trimStart) < 0.001,
              a.trimStart + a.sourceSpan + b.sourceSpan
                <= a.sourceDuration + 0.001 else { return nil }
        merged.trimEnd = a.trimStart + a.sourceSpan + b.sourceSpan
    } else if a.reverse {
        guard abs((b.trimEnd ?? b.sourceDuration) - a.trimStart) < 0.001
        else { return nil }
        merged.trimStart = b.trimStart
        merged.trimEnd = a.trimEnd
    } else {
        guard abs((a.trimEnd ?? a.sourceDuration) - b.trimStart) < 0.001
        else { return nil }
        merged.trimEnd = b.trimEnd
    }
    merged.animationOut = b.animationOut
    merged.transition = b.transition
    merged.transitionDuration = b.transitionDuration
    merged.audioFadeOut = b.audioFadeOut
    if a.keyframes.isEmpty && b.keyframes.isEmpty {
        merged.keyframes = []
    } else {
        // Keep the transform continuous across the old cut: a's
        // keyframes, then b's rebased past a (dropping a coincident
        // boundary keyframe, which would make a zero-length segment).
        var kfs = a.keyframes
        let hasBoundary = a.keyframes.contains {
            abs($0.time - a.duration) <= 0.04
        }
        for k in b.keyframes where !(hasBoundary && k.time <= 0.04) {
            var rebased = k
            rebased.time += a.duration
            kfs.append(rebased)
        }
        merged.keyframes = kfs.sorted { $0.time < $1.time }
    }
    return merged
}

/// Split a clip into <=`partDuration` TIMELINE parts ("long video
/// to shorts"). The old sheet loop cut 30 SOURCE seconds (15s parts
/// at 2x, 60s at 0.5x), dropped a final remainder of <=0.5s, and
/// copied transition/animation/keyframes onto every piece. This
/// goes through splitClipPieces, so reverse/curve/freeze spans,
/// fades, animations and keyframes are owned correctly and the
/// tail remainder is kept. A clip already short enough returns
/// unchanged (caller must not claim a split happened).
func shortsPieces(_ clip: Clip, partDuration: Double = 30) -> [Clip] {
    guard partDuration > 0, clip.duration > partDuration + 0.05 else {
        return [clip]
    }
    var cuts: [Double] = []
    var t = partDuration
    while t < clip.duration - 0.05 { cuts.append(t); t += partDuration }
    var pieces = splitClipPieces(clip, atLocalPoints: cuts)
    for i in pieces.indices { pieces[i].name = clip.name + " part \(i + 1)" }
    return pieces
}

let capTemplateNames = ["Beat Cut", "Glow Edit", "Caption Style",
                        "Velocity", "Cinematic"]

/// Apply a named template to a candidate project. False for an
/// unknown name (a legacy pendingTemplate used to fall into the
/// default branch and silently apply Cinematic under the unknown
/// name). Amounts/durations are set explicitly: a clip previously
/// set to effect/filter intensity 0 or transition 0s stayed
/// invisible while the sheet claimed "Template applied". The last
/// clip gets no transition (it transitions into a next clip that
/// does not exist); PiP clips get the look too, so the template
/// does not stop at the main track.
@discardableResult
func applyCapTemplate(_ name: String, to project: inout CapProject) -> Bool {
    func styleClips(filter: FilterKind?, effect: EffectKind?,
                    transition: TransitionKind?) {
        for i in project.clips.indices {
            if let filter {
                project.clips[i].filter = filter
                project.clips[i].filterAmount = 1
            }
            if let effect {
                project.clips[i].effect = effect
                project.clips[i].effectAmount = 0.8
            }
            if let transition {
                project.clips[i].transition =
                    i + 1 < project.clips.count ? transition : .none
                project.clips[i].transitionDuration = 0.5
            }
        }
        for i in project.overlayClips.indices {
            if let filter {
                project.overlayClips[i].filter = filter
                project.overlayClips[i].filterAmount = 1
            }
            if let effect {
                project.overlayClips[i].effect = effect
                project.overlayClips[i].effectAmount = 0.8
            }
        }
    }
    switch name {
    case "Beat Cut":
        styleClips(filter: nil, effect: .zoomPunch, transition: .zoomIn)
    case "Glow Edit":
        styleClips(filter: .vivid, effect: .glow, transition: .flashWhite)
    case "Caption Style":
        for i in project.overlays.indices
        where project.overlays[i].kind == .caption {
            project.overlays[i].backgroundHex = "#FFEB3B"
            project.overlays[i].colorHex = "#000000"
            project.overlays[i].fontName = "Heavy"
            project.overlays[i].opacity = 1
            project.overlays[i].strokeWidth = 0
        }
    case "Velocity":
        for i in project.clips.indices {
            project.clips[i].speedCurve = .montage
        }
        styleClips(filter: nil, effect: nil, transition: .whip)
    case "Cinematic":
        project.ratio = .landscape
        styleClips(filter: .cinema, effect: .letterbox, transition: .fade)
    default:
        return false
    }
    return true
}

/// An export that silently dropped frames is not a success: the
/// old gate allowed up to ~50% missing frames under an "Exported"
/// status. Fail past a small allowance for a transient nil buffer.
func exportFramesFailed(total: Int, appended: Int) -> Bool {
    guard total > 0 else { return true }
    let missing = total - appended
    return missing > max(3, total / 100)
}

// MARK: - Preview direct manipulation (drag / pinch / rotate on canvas)

/// Snap a normalized preview coordinate to the canvas center guide.
func previewSnapCenter(_ v: Double, threshold: Double = 0.02) -> Double {
    abs(v - 0.5) <= threshold ? 0.5 : v
}
/// Keep a dragged item reachable: partly off-canvas is allowed
/// (CapCut-style), fully lost off-canvas is not.
func clampedPreviewPosition(_ v: Double) -> Double {
    min(max(v, -0.1), 1.1)
}
/// Snap rotation to right angles when close, normalize to -180...180.
func snappedPreviewRotation(_ degrees: Double) -> Double {
    var d = degrees.truncatingRemainder(dividingBy: 360)
    if d > 180 { d -= 360 }
    if d < -180 { d += 360 }
    for target in [-180.0, -90, 0, 90, 180] where abs(d - target) <= 3 {
        return target == 180 ? 180 : target
    }
    return d
}
/// Approximate normalized half-extents of an overlay for hit-testing
/// and the selection box. fontSize is in 1080-wide canvas units, so
/// y extents scale by the canvas aspect (w/h).
func overlayHitHalfExtents(_ o: Overlay, scale: Double, aspect: Double)
    -> (x: Double, y: Double) {
    let s = max(0.05, scale)
    switch o.kind {
    case .sticker, .shape:
        let half = max(0.04, o.fontSize * 0.9 * s / 1080)
        return (half, max(0.03, half * aspect))
    case .text, .caption:
        let lines = Double(max(1, o.text.components(separatedBy: "\n").count))
        let longest = o.text.components(separatedBy: "\n")
            .map { $0.count }.max() ?? o.text.count
        let halfW = min(0.48, max(0.09,
            Double(max(1, longest)) * o.fontSize * 0.30 * s / 1080))
        let halfH = max(0.03, o.fontSize * 0.62 * s * lines * aspect / 1080)
        return (halfW, halfH)
    }
}
/// PiP fits the whole source inside the canvas then scales about
/// its center, so normalized half-extents are at most half the
/// scale on each axis (floored so a tiny PiP is still tappable).
func clipHitHalfExtents(scale: Double) -> (x: Double, y: Double) {
    let half = max(0.06, 0.5 * max(0.05, scale))
    return (half, half)
}
/// Insert or replace (within 40ms) a keyframe, keeping time order.
/// Dragging a keyframed item must write a keyframe at the playhead:
/// the renderer interpolates keyframes and ignores the base
/// position/scale/rotation, so writing the base values alone made
/// drags and position sliders appear to do nothing. Returns false
/// when the keyframe already there is identical, so a no-op Add
/// tap does not push an undo snapshot and clear redo.
@discardableResult
func upsertKeyframe(_ kfs: inout [Keyframe], at t: Double,
                    x: Double, y: Double, scale: Double,
                    rotation: Double, opacity: Double) -> Bool {
    let kf = Keyframe(time: max(0, t), x: x, y: y, scale: scale,
                      rotation: rotation, opacity: opacity)
    if let i = kfs.firstIndex(where: { abs($0.time - t) <= 0.04 }) {
        var replaced = kf
        replaced.id = kfs[i].id
        guard replaced != kfs[i] else { return false }
        kfs[i] = replaced
    } else {
        kfs.append(kf)
    }
    kfs.sort { $0.time < $1.time }
    return true
}

/// Local time of the next/previous keyframe from `local`, or nil
/// when there is none that way. Keyframes within 40ms of the
/// playhead count as "here", so Next from on a keyframe moves to
/// the following one instead of staying put.
func keyframeTimeToJump(_ kfs: [Keyframe], fromLocal local: Double,
                        forward: Bool) -> Double? {
    let times = kfs.map(\.time).sorted()
    if forward {
        return times.first { $0 > local + 0.04 }
    }
    return times.last { $0 < local - 0.04 }
}

// MARK: - Text to speech (pure helpers, unit-tested)
/// What Generate should speak: the typed text, else the selected
/// text/caption overlay's words. A selected sticker/shape carries
/// the default text "Text" and used to be spoken literally.
func ttsSpeakableText(typed: String, selectedKind: OverlayKind?,
                      selectedText: String?) -> String {
    let typed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
    if !typed.isEmpty { return typed }
    guard selectedKind == .text || selectedKind == .caption,
          let selectedText else { return "" }
    return selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
}
/// Slider ranges, enforced in the engine too: a persisted value
/// outside them (older build, hand-edited defaults) left the
/// slider pinned at one end while Generate used the raw value.
func ttsClampedRate(_ rate: Double) -> Double {
    rate.isFinite ? min(max(rate, 0.3), 0.7) : 0.5
}
func ttsClampedPitch(_ pitch: Double) -> Double {
    pitch.isFinite ? min(max(pitch, 0.5), 1.8) : 1.0
}
/// Render timeout scaled to the text: a fixed 60s failed long
/// text at a slow rate even though the render was healthy
/// (~13 chars/sec at rate 0.5, so chars/(26*rate) seconds of
/// speech; allow 1.5x that plus slack, capped at 10 minutes).
func ttsRenderTimeoutSeconds(text: String, rate: Double) -> Double {
    let speech = Double(text.count) / (26 * ttsClampedRate(rate))
    return min(600, max(60, speech * 1.5 + 10))
}

/// One component of a clip/overlay transform, for slider bindings.
enum TransformField {
    case x, y, scale, rotation, opacity
}

extension Overlay {
    /// Current transform at a local time (keyframe-interpolated).
    func transform(atLocal t: Double)
        -> (x: Double, y: Double, scale: Double, rotation: Double, opacity: Double) {
        interpolateKeyframes(keyframes, at: t,
                             fallback: (x, y, scale, rotation, opacity))
    }
    func transformValue(_ field: TransformField, atLocal t: Double) -> Double {
        let tr = transform(atLocal: t)
        switch field {
        case .x: return tr.x
        case .y: return tr.y
        case .scale: return tr.scale
        case .rotation: return tr.rotation
        case .opacity: return tr.opacity
        }
    }
    /// Slider write: with keyframes present the renderer ignores the
    /// base values, so the change must land in a keyframe at the
    /// playhead (other components keep their interpolated values).
    /// Writing base alone made every transform slider a no-op on a
    /// keyframed item — including the Keyframe sheet's own workflow.
    mutating func setTransformValue(_ field: TransformField, _ value: Double,
                                    atLocal t: Double) {
        if keyframes.isEmpty {
            switch field {
            case .x: x = value
            case .y: y = value
            case .scale: scale = value
            case .rotation: rotation = value
            case .opacity: opacity = value
            }
        } else {
            var tr = transform(atLocal: t)
            switch field {
            case .x: tr.x = value
            case .y: tr.y = value
            case .scale: tr.scale = value
            case .rotation: tr.rotation = value
            case .opacity: tr.opacity = value
            }
            upsertKeyframe(&keyframes, at: t, x: tr.x, y: tr.y,
                           scale: tr.scale, rotation: tr.rotation,
                           opacity: tr.opacity)
        }
    }
    mutating func setPreviewTransform(atLocal t: Double, x newX: Double,
                                      y newY: Double, scale newScale: Double,
                                      rotation newRotation: Double) {
        if keyframes.isEmpty {
            x = newX; y = newY; scale = newScale; rotation = newRotation
        } else {
            upsertKeyframe(&keyframes, at: t, x: newX, y: newY,
                           scale: newScale, rotation: newRotation,
                           opacity: transform(atLocal: t).opacity)
        }
    }
    /// Clear keyframes keeping what is on screen at `t`: the base
    /// values were frozen when keyframing started (sliders write
    /// keyframes only), so clearing alone snapped the overlay
    /// back to that stale transform.
    mutating func clearKeyframesBakingTransform(atLocal t: Double) {
        let tr = transform(atLocal: t)
        x = tr.x; y = tr.y; scale = tr.scale
        rotation = tr.rotation; opacity = tr.opacity
        keyframes = []
    }
}

extension Clip {
    func transform(atLocal t: Double)
        -> (x: Double, y: Double, scale: Double, rotation: Double, opacity: Double) {
        interpolateKeyframes(keyframes, at: t,
                             fallback: (posX, posY, scale, rotation, opacity))
    }
    func transformValue(_ field: TransformField, atLocal t: Double) -> Double {
        let tr = transform(atLocal: t)
        switch field {
        case .x: return tr.x
        case .y: return tr.y
        case .scale: return tr.scale
        case .rotation: return tr.rotation
        case .opacity: return tr.opacity
        }
    }
    /// Slider write, keyframe-aware like Overlay.setTransformValue.
    mutating func setTransformValue(_ field: TransformField, _ value: Double,
                                    atLocal t: Double) {
        if keyframes.isEmpty {
            switch field {
            case .x: posX = value
            case .y: posY = value
            case .scale: scale = value
            case .rotation: rotation = value
            case .opacity: opacity = value
            }
        } else {
            var tr = transform(atLocal: t)
            switch field {
            case .x: tr.x = value
            case .y: tr.y = value
            case .scale: tr.scale = value
            case .rotation: tr.rotation = value
            case .opacity: tr.opacity = value
            }
            upsertKeyframe(&keyframes, at: t, x: tr.x, y: tr.y,
                           scale: tr.scale, rotation: tr.rotation,
                           opacity: tr.opacity)
        }
    }
    mutating func setPreviewTransform(atLocal t: Double, x newX: Double,
                                      y newY: Double, scale newScale: Double,
                                      rotation newRotation: Double) {
        if keyframes.isEmpty {
            posX = newX; posY = newY; scale = newScale; rotation = newRotation
        } else {
            upsertKeyframe(&keyframes, at: t, x: newX, y: newY,
                           scale: newScale, rotation: newRotation,
                           opacity: transform(atLocal: t).opacity)
        }
    }
    /// Clear keyframes keeping what is on screen at `t` (see
    /// Overlay.clearKeyframesBakingTransform).
    mutating func clearKeyframesBakingTransform(atLocal t: Double) {
        let tr = transform(atLocal: t)
        posX = tr.x; posY = tr.y; scale = tr.scale
        rotation = tr.rotation; opacity = tr.opacity
        keyframes = []
    }
}

/// Audio fades for a main clip: at least the transition overlap on
/// each side, so overlapping transition audio crossfades instead of
/// both clips summing at full volume (clipping + abrupt cut). A
/// longer user fade wins.
func transitionAudioFades(project: CapProject, index: Int)
    -> (fadeIn: Double, fadeOut: Double) {
    guard project.clips.indices.contains(index) else { return (0, 0) }
    let clip = project.clips[index]
    let overlapBefore = index > 0 ? project.overlap(after: index - 1) : 0
    let overlapAfter = project.overlap(after: index)
    return (max(clip.audioFadeIn, overlapBefore),
            max(clip.audioFadeOut, overlapAfter))
}

/// Animation transform for in/out/combo at local time.
/// dy is in "up is positive" units: the clip renderer adds it to a CI
/// (bottom-left origin) translation and the overlay renderer subtracts
/// it from a top-left-origin center, so positive dy starts ABOVE the
/// final spot. Slide Up must therefore start at negative dy (below)
/// and rise to 0 — the signs were previously swapped vs transitions.
func animationTransform(kind: AnimationKind, progress p: Double, isOut: Bool,
                        time: Double, isCombo: Bool = false)
    -> (dx: Double, dy: Double, scale: Double, rotation: Double, opacity: Double) {
    // p: 0...1 through the animation window. Combo loops every second:
    // ping-pong the progress so the loop point has no visible jump
    // (a plain restart snapped fade/slide/spin back every second).
    let clamped = min(max(p, 0), 1)
    let q: Double
    if isCombo {
        q = clamped < 0.5 ? clamped * 2 : (1 - clamped) * 2
    } else {
        q = isOut ? 1 - clamped : clamped
    }
    let e = 1 - pow(1 - q, 3)
    switch kind {
    case .none: return (0, 0, 1, 0, 1)
    case .fade: return (0, 0, 1, 0, e)
    case .pop: return (0, 0, 0.5 + 0.5 * e + sin(q * .pi) * 0.15, 0, e)
    case .slideUp: return (0, -(1 - e) * 0.25, 1, 0, e)
    case .slideDown: return (0, (1 - e) * 0.25, 1, 0, e)
    case .slideLeft: return ((1 - e) * 0.3, 0, 1, 0, e)
    case .slideRight: return (-(1 - e) * 0.3, 0, 1, 0, e)
    case .zoom: return (0, 0, 0.3 + 0.7 * e, 0, e)
    case .spin: return (0, 0, 1, (1 - e) * 180, e)
    case .bounce: return (0, abs(sin(q * .pi * 2)) * (1 - q) * 0.12, 1, 0, e)
    case .shake:
        // Envelope by e so In grows in and Out actually exits
        // instead of snapping off mid-offset at the window end.
        return (sin(time * 40) * 0.01 * e, cos(time * 34) * 0.008 * e,
                1, sin(time * 30) * 2 * e, e)
    case .pulse:
        return (0, 0, 1 + sin(time * 6) * 0.06 * e, 0, e)
    case .typewriter:
        // Character reveal is overlay-text-only (renderer); as a combo
        // or on a clip it pulses instead of silently doing a rise.
        if isCombo { return (0, 0, 1 + sin(time * 6) * 0.06, 0, 1) }
        return (0, -(1 - e) * 0.05, 1, 0, e)
    case .rise: return (0, -(1 - e) * 0.05, 1, 0, e)
    }
}

/// In/out animation window for an item: the requested duration, but
/// never more than the item itself — and when both in and out are set
/// each gets at most half, so a short clip still reaches full
/// visibility in the middle instead of overlapping fades.
func animationWindow(requested: Double, itemDuration: Double,
                     hasIn: Bool, hasOut: Bool) -> Double {
    let cap = max(0.001, (hasIn && hasOut) ? itemDuration / 2 : itemDuration)
    return min(max(requested, min(0.05, cap)), cap)
}

// MARK: - Tolerant decoding
// Synthesized Decodable ignores property defaults: adding a field in a
// future build would make every older saved project fail to decode and
// load as blank. These decoders fall back to defaults for missing or
// unknown values so old projects always open.
struct CapKey: CodingKey {
    var stringValue: String
    init(_ s: String) { stringValue = s }
    init?(stringValue: String) { self.stringValue = stringValue }
    var intValue: Int? { nil }
    init?(intValue: Int) { nil }
}
extension KeyedDecodingContainer where K == CapKey {
    func value<T: Decodable>(_ key: String, _ fallback: T) -> T {
        ((try? decodeIfPresent(T.self, forKey: CapKey(key))) ?? nil) ?? fallback
    }
    func optionalValue<T: Decodable>(_ key: String) -> T? {
        (try? decodeIfPresent(T.self, forKey: CapKey(key))) ?? nil
    }
    func enumValue<E: RawRepresentable>(_ key: String, _ fallback: E) -> E
        where E.RawValue == String {
        let raw: String? = optionalValue(key)
        guard let raw else { return fallback }
        return E(rawValue: raw) ?? fallback
    }
}
extension Adjust {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CapKey.self)
        self.init()
        brightness = c.value("brightness", brightness)
        contrast = c.value("contrast", contrast)
        saturation = c.value("saturation", saturation)
        exposure = c.value("exposure", exposure)
        temperature = c.value("temperature", temperature)
        tint = c.value("tint", tint)
        hue = c.value("hue", hue)
        sharpen = c.value("sharpen", sharpen)
        vignette = c.value("vignette", vignette)
        grain = c.value("grain", grain)
        fade = c.value("fade", fade)
        highlights = c.value("highlights", highlights)
        shadows = c.value("shadows", shadows)
    }
}
extension Keyframe {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CapKey.self)
        self.init(time: c.value("time", 0.0))
        id = c.value("id", id)
        x = c.value("x", x); y = c.value("y", y)
        scale = c.value("scale", scale)
        rotation = c.value("rotation", rotation)
        opacity = c.value("opacity", opacity)
    }
}
extension Clip {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CapKey.self)
        self.init(fileName: c.value("fileName", ""),
                  name: c.value("name", "Clip"),
                  isImage: c.value("isImage", false),
                  sourceDuration: c.value("sourceDuration", 3.0))
        id = c.value("id", id)
        trimStart = c.value("trimStart", trimStart)
        trimEnd = c.optionalValue("trimEnd")
        speed = c.value("speed", speed)
        speedCurve = c.enumValue("speedCurve", speedCurve)
        reverse = c.value("reverse", reverse)
        freeze = c.value("freeze", freeze)
        volume = c.value("volume", volume)
        muted = c.value("muted", muted)
        audioFadeIn = c.value("audioFadeIn", audioFadeIn)
        audioFadeOut = c.value("audioFadeOut", audioFadeOut)
        filter = c.enumValue("filter", filter)
        filterAmount = c.value("filterAmount", filterAmount)
        effect = c.enumValue("effect", effect)
        effectAmount = c.value("effectAmount", effectAmount)
        adjust = c.value("adjust", adjust)
        transition = c.enumValue("transition", transition)
        transitionDuration = c.value("transitionDuration", transitionDuration)
        animationIn = c.enumValue("animationIn", animationIn)
        animationOut = c.enumValue("animationOut", animationOut)
        animationCombo = c.enumValue("animationCombo", animationCombo)
        animationDuration = c.value("animationDuration", animationDuration)
        maskShape = c.value("maskShape", maskShape)
        maskFeather = c.value("maskFeather", maskFeather)
        chromaHue = c.value("chromaHue", chromaHue)
        scale = c.value("scale", scale)
        rotation = c.value("rotation", rotation)
        opacity = c.value("opacity", opacity)
        posX = c.value("posX", posX)
        posY = c.value("posY", posY)
        startTime = c.value("startTime", startTime)
        keyframes = c.value("keyframes", keyframes)
    }
}
extension Overlay {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CapKey.self)
        self.init()
        id = c.value("id", id)
        kind = c.enumValue("kind", kind)
        text = c.value("text", text)
        symbol = c.value("symbol", symbol)
        start = c.value("start", start)
        duration = c.value("duration", duration)
        x = c.value("x", x); y = c.value("y", y)
        scale = c.value("scale", scale)
        rotation = c.value("rotation", rotation)
        opacity = c.value("opacity", opacity)
        fontSize = c.value("fontSize", fontSize)
        fontName = c.value("fontName", fontName)
        colorHex = c.value("colorHex", colorHex)
        strokeHex = c.value("strokeHex", strokeHex)
        strokeWidth = c.value("strokeWidth", strokeWidth)
        shadow = c.value("shadow", shadow)
        backgroundHex = c.optionalValue("backgroundHex")
        letterSpacing = c.value("letterSpacing", letterSpacing)
        animationIn = c.enumValue("animationIn", animationIn)
        animationOut = c.enumValue("animationOut", animationOut)
        animationCombo = c.enumValue("animationCombo", animationCombo)
        animationDuration = c.value("animationDuration", animationDuration)
        keyframes = c.value("keyframes", keyframes)
        karaoke = c.value("karaoke", karaoke)
    }
}
extension AudioTrack {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CapKey.self)
        self.init(fileName: c.value("fileName", ""),
                  name: c.value("name", "Audio"),
                  sourceDuration: c.value("sourceDuration", 0.0))
        id = c.value("id", id)
        start = c.value("start", start)
        trimStart = c.value("trimStart", trimStart)
        trimEnd = c.optionalValue("trimEnd")
        volume = c.value("volume", volume)
        fadeIn = c.value("fadeIn", fadeIn)
        fadeOut = c.value("fadeOut", fadeOut)
        speed = c.value("speed", speed)
        isVoice = c.value("isVoice", isVoice)
    }
}
extension CapProject {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CapKey.self)
        self.init()
        id = c.value("id", id)
        version = c.value("version", version)
        name = c.value("name", name)
        ratio = c.enumValue("ratio", ratio)
        fps = c.value("fps", fps)
        backgroundHex = c.value("backgroundHex", backgroundHex)
        backgroundBlur = c.value("backgroundBlur", backgroundBlur)
        fitWholeClip = c.value("fitWholeClip", fitWholeClip)
        clips = c.value("clips", clips)
        overlayClips = c.value("overlayClips", overlayClips)
        overlays = c.value("overlays", overlays)
        music = c.optionalValue("music")
        voice = c.optionalValue("voice")
        audioClips = c.value("audioClips", audioClips)
        beats = c.value("beats", beats)
        duckMusic = c.value("duckMusic", duckMusic)
        duckLevel = c.value("duckLevel", duckLevel)
        pendingTemplate = c.optionalValue("pendingTemplate")
    }
    var hasContent: Bool {
        !clips.isEmpty || !overlayClips.isEmpty || !overlays.isEmpty
            || music != nil || voice != nil || !audioClips.isEmpty
    }
    /// Clamp values that would break playback/export if a save was
    /// hand-edited or written by a buggy build.
    mutating func sanitize() {
        name = normalizedProjectName(name) ?? "Untitled Edit"
        fps = min(max(fps, 1), 120)
        backgroundHex = normalizedHexColor(backgroundHex) ?? "#000000"
        func clean(_ clip: inout Clip) {
            clip.speed = min(max(clip.speed, 0.1), 10)
            clip.trimStart = max(0, clip.trimStart)
            if clip.sourceDuration <= 0 { clip.sourceDuration = 3 }
            if let end = clip.trimEnd, end <= clip.trimStart {
                clip.trimEnd = nil
            }
            clip.transitionDuration = min(max(clip.transitionDuration, 0), 3)
            clip.animationDuration = min(max(clip.animationDuration, 0.1), 2)
            clip.volume = min(max(clip.volume, 0), 1.5)
            clip.opacity = min(max(clip.opacity, 0), 1)
            clip.rotation = normalizedRotation(clip.rotation)
            clip.scale = min(max(clip.scale, 0.05), 10)
            // Effect/filter values feed blur radii and cube math: a
            // hand-edited 100 would hang the renderer, not just look odd.
            clip.filterAmount = min(max(clip.filterAmount, 0), 1)
            clip.effectAmount = min(max(clip.effectAmount, 0), 1)
            clip.maskFeather = min(max(clip.maskFeather, 0), 1)
            clip.chromaHue = clip.chromaHue.truncatingRemainder(
                dividingBy: 360)
            if clip.chromaHue < 0 { clip.chromaHue += 360 }
            clip.posX = min(max(clip.posX, -1), 2)
            clip.posY = min(max(clip.posY, -1), 2)
            clip.startTime = max(0, clip.startTime)
            clip.adjust.brightness = min(max(clip.adjust.brightness, -0.5), 0.5)
            clip.adjust.contrast = min(max(clip.adjust.contrast, 0.5), 1.5)
            clip.adjust.saturation = min(max(clip.adjust.saturation, 0), 2)
            clip.adjust.exposure = min(max(clip.adjust.exposure, -2), 2)
            clip.adjust.temperature = min(max(clip.adjust.temperature, -1), 1)
            clip.adjust.tint = min(max(clip.adjust.tint, -1), 1)
            clip.adjust.hue = min(max(clip.adjust.hue, -180), 180)
            clip.adjust.sharpen = min(max(clip.adjust.sharpen, 0), 1)
            clip.adjust.vignette = min(max(clip.adjust.vignette, 0), 1)
            clip.adjust.grain = min(max(clip.adjust.grain, 0), 1)
            clip.adjust.fade = min(max(clip.adjust.fade, 0), 1)
            clip.adjust.highlights = min(max(clip.adjust.highlights, -1), 1)
            clip.adjust.shadows = min(max(clip.adjust.shadows, -1), 1)
        }
        for i in clips.indices { clean(&clips[i]) }
        for i in overlayClips.indices { clean(&overlayClips[i]) }
        // A pasted mega-string / runaway overlay count made every
        // preview+export frame pay full text layout per overlay.
        if overlays.count > 256 { overlays = Array(overlays.prefix(256)) }
        for i in overlays.indices {
            if overlays[i].text.count > 1000 {
                overlays[i].text = String(overlays[i].text.prefix(1000))
            }
            overlays[i].duration = max(0.1, overlays[i].duration)
            overlays[i].start = max(0, overlays[i].start)
            overlays[i].opacity = min(max(overlays[i].opacity, 0), 1)
            overlays[i].animationDuration = min(
                max(overlays[i].animationDuration, 0.1), 2)
            overlays[i].scale = min(max(overlays[i].scale, 0.05), 10)
            overlays[i].rotation = normalizedRotation(overlays[i].rotation)
            overlays[i].letterSpacing = min(max(overlays[i].letterSpacing, 0), 30)
            overlays[i].x = min(max(overlays[i].x, -1), 2)
            overlays[i].y = min(max(overlays[i].y, -1), 2)
            overlays[i].fontSize = min(max(overlays[i].fontSize, 8), 400)
            overlays[i].strokeWidth = min(max(overlays[i].strokeWidth, 0), 30)
            // Garbage colors rendered black (invisible text on a
            // dark edit); normalize with visible defaults.
            overlays[i].colorHex = normalizedHexColor(
                overlays[i].colorHex) ?? "#FFFFFF"
            overlays[i].strokeHex = normalizedHexColor(
                overlays[i].strokeHex) ?? "#000000"
            if let bg = overlays[i].backgroundHex {
                overlays[i].backgroundHex = normalizedHexColor(bg)
            }
            // Unknown shape/sticker symbols rendered nothing at all.
            if overlays[i].kind == .shape,
               !["rect", "ellipse", "triangle", "line"]
                .contains(overlays[i].symbol) {
                overlays[i].symbol = "rect"
            }
            if overlays[i].kind == .sticker,
               overlays[i].symbol.trimmingCharacters(
                   in: .whitespaces).isEmpty {
                overlays[i].symbol = "star.fill"
            }
        }
        func cleanKeyframes(_ kfs: inout [Keyframe]) {
            for i in kfs.indices {
                kfs[i].time = max(0, kfs[i].time)
                kfs[i].scale = min(max(kfs[i].scale, 0.05), 10)
                kfs[i].rotation = normalizedRotation(kfs[i].rotation)
                kfs[i].opacity = min(max(kfs[i].opacity, 0), 1)
                kfs[i].x = min(max(kfs[i].x, -1), 2)
                kfs[i].y = min(max(kfs[i].y, -1), 2)
            }
            // Sort + drop near-duplicates (double-tapped Add used to
            // stack keyframes at one time; interpolation between
            // coincident points is ill-defined). Keep the later one,
            // matching upsertKeyframe's 40ms replacement window.
            kfs.sort { $0.time < $1.time }
            var deduped: [Keyframe] = []
            for kf in kfs {
                if let last = deduped.last, kf.time - last.time <= 0.04 {
                    deduped[deduped.count - 1] = kf
                } else {
                    deduped.append(kf)
                }
            }
            kfs = deduped
        }
        for i in clips.indices { cleanKeyframes(&clips[i].keyframes) }
        for i in overlayClips.indices {
            cleanKeyframes(&overlayClips[i].keyframes)
        }
        for i in overlays.indices { cleanKeyframes(&overlays[i].keyframes) }
        beats = beats.filter { $0 >= 0 }.sorted()
        duckLevel = min(max(duckLevel.isFinite ? duckLevel : 0.25, 0), 1)
        func cleanAudio(_ track: inout AudioTrack?) {
            guard var t = track else { return }
            t.sourceDuration = t.sourceDuration.isFinite
                ? min(max(t.sourceDuration, 0), 86400) : 0
            t.start = min(max(t.start.isFinite ? t.start : 0, 0), 86400)
            t.trimStart = min(max(t.trimStart.isFinite ? t.trimStart : 0, 0),
                              t.sourceDuration)
            if let end = t.trimEnd {
                t.trimEnd = (end > t.trimStart && end.isFinite)
                    ? min(end, t.sourceDuration) : nil
            }
            t.fadeIn = min(max(t.fadeIn.isFinite ? t.fadeIn : 0, 0), 30)
            t.fadeOut = min(max(t.fadeOut.isFinite ? t.fadeOut : 0, 0), 30)
            t.speed = min(max(t.speed.isFinite ? t.speed : 1, 0.1), 10)
            t.volume = min(max(t.volume.isFinite ? t.volume : 0.8, 0), 1.5)
            track = t
        }
        cleanAudio(&music)
        cleanAudio(&voice)
        // Extra audio: same clamps, unique ids (timeline selection
        // is by id), no empty-file ghosts, sane count cap.
        audioClips = Array(audioClips.filter { !$0.fileName.isEmpty }
            .prefix(64))
        var seenAudioIDs: Set<UUID> = []
        for i in audioClips.indices {
            var t: AudioTrack? = audioClips[i]
            cleanAudio(&t)
            if let t { audioClips[i] = t }
            if !seenAudioIDs.insert(audioClips[i].id).inserted {
                audioClips[i].id = UUID()
                seenAudioIDs.insert(audioClips[i].id)
            }
        }
    }
}

/// Map a speech-recognition timestamp in source-file seconds onto the
/// project timeline: timelineStart + (source - trimStart) / speed.
/// (Auto-captions previously used only the track start, so trimmed,
/// sped-up or non-first sources captioned at the wrong times.)
func captionTimelineTime(source: Double, trimStart: Double,
                         speed: Double, timelineStart: Double) -> Double {
    timelineStart + (source - trimStart) / max(0.1, speed)
}

// MARK: - Auto-ducking + caption sources
// Pure functions so unit tests can cover them without AVFoundation.

/// Merge overlapping / near-touching intervals (a short gap between
/// voice takes should not pump the music back up and down).
func mergedDuckIntervals(_ intervals: [(start: Double, end: Double)],
                         gap: Double = 0.4)
    -> [(start: Double, end: Double)] {
    let valid = intervals.filter { $0.end > $0.start }
        .sorted { $0.start < $1.start }
    var merged: [(start: Double, end: Double)] = []
    for interval in valid {
        if let last = merged.last, interval.start <= last.end + gap {
            merged[merged.count - 1].end = max(last.end, interval.end)
        } else {
            merged.append(interval)
        }
    }
    return merged
}

extension CapProject {
    /// Timeline spans where voice (voice slot + stacked voice takes)
    /// is audible; empty unless ducking is on. Silent (volume 0)
    /// voice does not duck the music.
    var duckIntervals: [(start: Double, end: Double)] {
        guard duckMusic else { return [] }
        let voices = [voice].compactMap { $0 }
            + audioClips.filter { $0.isVoice }
        let spans = voices.filter { $0.volume > 0 && $0.duration > 0 }
            .map { (start: max(0, $0.start),
                    end: duration > 0 ? min($0.end, duration) : $0.end) }
        return mergedDuckIntervals(spans)
    }
}

/// Volume fraction (0...1 of the segment volume) over time for one
/// audio segment: user fades multiplied by ducking (ramp down/up
/// over 0.25s around each voice span). Returns breakpoints; the
/// exporter ramps linearly between consecutive points, which also
/// keeps fade+duck overlaps from fighting over one AVAudioMix ramp.
func audioEnvelopePoints(start: Double, end: Double,
                         fadeIn: Double, fadeOut: Double,
                         fadeInFrom: Double = 0, fadeInTo: Double = 1,
                         fadeOutFrom: Double = 1, fadeOutTo: Double = 0,
                         duckIntervals: [(start: Double, end: Double)] = [],
                         duckLevel: Double = 1)
    -> [(time: Double, fraction: Double)] {
    let length = max(0.01, end - start)
    let effFadeIn = min(max(0, fadeIn), length)
    let effFadeOut = min(max(0, fadeOut), length - effFadeIn)
    let ramp = 0.25
    func fraction(at t: Double) -> Double {
        var f = 1.0
        if effFadeIn > 0, t < start + effFadeIn {
            let p = min(max((t - start) / effFadeIn, 0), 1)
            f = fadeInFrom + (fadeInTo - fadeInFrom) * p
        } else if effFadeOut > 0, t > end - effFadeOut {
            let p = min(max((t - (end - effFadeOut)) / effFadeOut, 0), 1)
            f = fadeOutFrom + (fadeOutTo - fadeOutFrom) * p
        }
        var duck = 1.0
        for interval in duckIntervals {
            if t >= interval.start, t <= interval.end {
                duck = min(duck, duckLevel)
            } else if t > interval.start - ramp, t < interval.start {
                let p = (t - (interval.start - ramp)) / ramp
                duck = min(duck, 1 + (duckLevel - 1) * p)
            } else if t > interval.end, t < interval.end + ramp {
                let p = (t - interval.end) / ramp
                duck = min(duck, duckLevel + (1 - duckLevel) * p)
            }
        }
        return min(max(f * duck, 0), 1.5)
    }
    var times: [Double] = [start, end]
    if effFadeIn > 0 { times.append(start + effFadeIn) }
    if effFadeOut > 0 { times.append(end - effFadeOut) }
    for interval in duckIntervals {
        times += [interval.start - ramp, interval.start,
                  interval.end, interval.end + ramp]
    }
    let sorted = Array(Set(times.filter { $0 >= start && $0 <= end }))
        .sorted()
    return sorted.map { (time: $0, fraction: fraction(at: $0)) }
}

/// One selectable auto-captions source with its full timeline
/// mapping. `sourceEnd` is the audible source window end: speech
/// trimmed out of the track must not caption into the project.
struct CaptionSourceOption: Identifiable, Equatable {
    var id: String
    var label: String
    var fileName: String
    var trimStart: Double
    var sourceEnd: Double
    var speed: Double
    var timelineStart: Double
    func map(_ t: Double) -> Double {
        captionTimelineTime(source: t, trimStart: trimStart,
                            speed: speed, timelineStart: timelineStart)
    }
}

/// Caption sources in preference order: voice slot, stacked voice
/// takes, music, stacked non-voice audio, then every audible main
/// and PiP clip (previously only the first clip, and stacked
/// voiceover/TTS could never be captioned at all).
func captionSourceOptions(project: CapProject) -> [CaptionSourceOption] {
    var options: [CaptionSourceOption] = []
    func audio(_ track: AudioTrack, id: String, label: String) {
        guard !track.fileName.isEmpty, track.sourceSpan > 0 else { return }
        options.append(CaptionSourceOption(
            id: id, label: label, fileName: track.fileName,
            trimStart: track.trimStart,
            sourceEnd: track.trimStart + track.sourceSpan,
            speed: track.speed, timelineStart: track.start))
    }
    if let voice = project.voice {
        audio(voice, id: "voice", label: "Voice: \(voice.name)")
    }
    for track in project.audioClips where track.isVoice {
        audio(track, id: "extra-\(track.id.uuidString)",
              label: "Voice: \(track.name)")
    }
    if let music = project.music {
        audio(music, id: "music", label: "Music: \(music.name)")
    }
    for track in project.audioClips where !track.isVoice {
        audio(track, id: "extra-\(track.id.uuidString)",
              label: "Audio: \(track.name)")
    }
    for (i, clip) in project.clips.enumerated()
    where !clip.isImage && !clip.reverse && !clip.freeze {
        options.append(CaptionSourceOption(
            id: "clip-\(clip.id.uuidString)",
            label: "Clip: \(clip.name)", fileName: clip.fileName,
            trimStart: clip.trimStart,
            sourceEnd: clip.trimStart + clip.sourceSpan,
            speed: clip.speed, timelineStart: project.clipStart(i)))
    }
    for clip in project.overlayClips
    where !clip.isImage && !clip.reverse && !clip.freeze {
        options.append(CaptionSourceOption(
            id: "overlay-\(clip.id.uuidString)",
            label: "PiP clip: \(clip.name)", fileName: clip.fileName,
            trimStart: clip.trimStart,
            sourceEnd: clip.trimStart + clip.sourceSpan,
            speed: clip.speed, timelineStart: clip.startTime))
    }
    return options
}

// MARK: - Caption files (SRT / WebVTT) + karaoke
// Pure functions so unit tests can cover them without the UI.

typealias CaptionLine = (start: Double, end: Double, text: String)

/// Parse one caption timestamp: HH:MM:SS,mmm / HH:MM:SS.mmm /
/// MM:SS.mmm (hours optional, fraction optional). nil if invalid.
func parseCaptionTimestamp(_ token: String) -> Double? {
    let t = token.trimmingCharacters(in: .whitespaces)
    guard !t.isEmpty, !t.hasPrefix("-"), !t.hasPrefix("+") else { return nil }
    let parts = t.split(separator: ":", omittingEmptySubsequences: false)
    guard parts.count == 2 || parts.count == 3 else { return nil }
    func digits(_ sub: Substring) -> Int? {
        guard !sub.isEmpty,
              sub.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Int(String(sub))
    }
    let secPieces = parts[parts.count - 1].split(
        omittingEmptySubsequences: false,
        whereSeparator: { $0 == "," || $0 == "." })
    guard secPieces.count == 1 || secPieces.count == 2,
          let seconds = digits(secPieces[0]), seconds < 60,
          let minutes = digits(parts[parts.count - 2]) else { return nil }
    var hours = 0
    if parts.count == 3 {
        guard minutes < 60, let h = digits(parts[0]) else { return nil }
        hours = h
    }
    var ms = 0
    if secPieces.count == 2 {
        // ".5" means 500ms; extra digits past milliseconds truncate.
        let frac = String(secPieces[1])
        guard !frac.isEmpty, frac.allSatisfy({ $0.isASCII && $0.isNumber }),
              let value = Int(String((frac + "000").prefix(3)))
        else { return nil }
        ms = value
    }
    return Double(hours * 3600 + minutes * 60 + seconds) + Double(ms) / 1000
}

/// Strip HTML-ish caption markup (<i>, <b>, <font ...>, <v Name>,
/// karaoke <00:00:01.000> tags) and ASS override blocks ({\an8}).
func stripCaptionMarkup(_ s: String) -> String {
    let chars = Array(s)
    var out = ""
    var i = 0
    while i < chars.count {
        if chars[i] == "<" {
            while i < chars.count, chars[i] != ">" { i += 1 }
            i += 1  // past ">" (or past the end)
        } else if chars[i] == "{", i + 1 < chars.count, chars[i + 1] == "\\" {
            while i < chars.count, chars[i] != "}" { i += 1 }
            i += 1
        } else {
            out.append(chars[i])
            i += 1
        }
    }
    // Common entities; &amp; last so "&amp;lt;" stays literal "&lt;".
    for (entity, replacement) in [("&nbsp;", " "), ("&lt;", "<"),
                                  ("&gt;", ">"), ("&quot;", "\""),
                                  ("&#39;", "'"), ("&apos;", "'"),
                                  ("&amp;", "&")] {
        out = out.replacingOccurrences(of: entity, with: replacement)
    }
    return out
}

/// Sort by start, drop empty/zero/negative-duration lines, clamp
/// overlaps to the next line's start (same-start duplicates keep
/// the longest). Shared by import and export so they agree.
func normalizedCaptionLines(_ lines: [CaptionLine]) -> [CaptionLine] {
    // Broken into typed steps: the chained tuple expression timed
    // out the type checker on CI (cycle 10 compile failure).
    var cleaned: [CaptionLine] = []
    for line in lines {
        let start = max(0.0, line.start)
        let text = line.text.trimmingCharacters(
            in: .whitespacesAndNewlines)
        if line.end > start, !text.isEmpty {
            cleaned.append((start: start, end: line.end, text: line.text))
        }
    }
    cleaned.sort {
        $0.start != $1.start ? $0.start < $1.start : $0.end > $1.end
    }
    var kept: [CaptionLine] = []
    for line in cleaned {
        if var last = kept.last {
            if line.start <= last.start { continue }
            if line.start < last.end {
                last.end = line.start
                kept[kept.count - 1] = last
            }
        }
        kept.append(line)
    }
    return kept
}

/// Parse an SRT or WebVTT file's text into caption lines. Handles
/// cue numbers/identifiers, the WEBVTT header, NOTE/STYLE/REGION
/// blocks, cue settings after the end time, markup tags, multi-line
/// cue text (joined with a space), CRLF/CR and BOM. Invalid,
/// zero/negative-duration and empty cues are dropped; out-of-order
/// cues are sorted and overlaps clamped.
func parseCaptions(_ raw: String) -> [CaptionLine] {
    var text = raw.replacingOccurrences(of: "\u{FEFF}", with: "")
    text = text.replacingOccurrences(of: "\r\n", with: "\n")
        .replacingOccurrences(of: "\r", with: "\n")
    // Split into blank-line-separated blocks.
    var blocks: [[String]] = []
    var block: [String] = []
    for line in text.components(separatedBy: "\n") {
        if line.trimmingCharacters(in: .whitespaces).isEmpty {
            if !block.isEmpty { blocks.append(block); block = [] }
        } else {
            block.append(line)
        }
    }
    if !block.isEmpty { blocks.append(block) }

    var lines: [CaptionLine] = []
    for var cue in blocks {
        let first = cue[0].trimmingCharacters(in: .whitespaces)
        if first.hasPrefix("WEBVTT") {
            cue.removeFirst()
            if cue.isEmpty { continue }
        } else if first == "NOTE" || first.hasPrefix("NOTE ")
                    || first.hasPrefix("NOTE\t") || first == "STYLE"
                    || first == "REGION" {
            continue
        }
        guard let timingIndex = cue.firstIndex(where: { $0.contains("-->") })
        else { continue }
        let timing = cue[timingIndex].components(separatedBy: "-->")
        guard timing.count >= 2,
              let startToken = timing[0].split(
                  whereSeparator: { $0.isWhitespace }).last,
              let endToken = timing[1].split(
                  whereSeparator: { $0.isWhitespace }).first,
              let start = parseCaptionTimestamp(String(startToken)),
              let end = parseCaptionTimestamp(String(endToken)),
              end > start else { continue }
        // Cue settings after the end time are ignored (endToken is
        // the first token); text lines join with a space.
        let cueText = cue[(timingIndex + 1)...]
            .map { stripCaptionMarkup($0) }
            .joined(separator: " ")
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        guard !cueText.isEmpty else { continue }
        lines.append((start: start, end: end, text: cueText))
    }
    return normalizedCaptionLines(lines)
}

/// HH:MM:SS<sep>mmm. Rounds via total milliseconds so 59.9996s
/// formats as 00:01:00,000 — never a 1000ms or 60s field.
func captionTimestamp(_ seconds: Double, separator: Character) -> String {
    let totalMs = Int((max(0, seconds) * 1000).rounded())
    let ms = totalMs % 1000
    let totalSec = totalMs / 1000
    return String(format: "%02d:%02d:%02d\(separator)%03d",
                  totalSec / 3600, (totalSec / 60) % 60, totalSec % 60, ms)
}

private func captionExportText(_ text: String) -> String {
    text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
}

/// Numbered SRT (comma milliseconds). Empty input -> "".
func formatSRT(_ lines: [CaptionLine]) -> String {
    let kept = normalizedCaptionLines(lines)
    guard !kept.isEmpty else { return "" }
    let blocks = kept.enumerated().map { index, line in
        "\(index + 1)\n"
            + "\(captionTimestamp(line.start, separator: ",")) --> "
            + "\(captionTimestamp(line.end, separator: ","))\n"
            + captionExportText(line.text)
    }
    return blocks.joined(separator: "\n\n") + "\n"
}

/// WebVTT (header, dot milliseconds). Empty input -> header only.
func formatVTT(_ lines: [CaptionLine]) -> String {
    let kept = normalizedCaptionLines(lines)
    guard !kept.isEmpty else { return "WEBVTT\n" }
    let blocks = kept.map { line in
        "\(captionTimestamp(line.start, separator: ".")) --> "
            + "\(captionTimestamp(line.end, separator: "."))\n"
            + captionExportText(line.text)
    }
    return "WEBVTT\n\n" + blocks.joined(separator: "\n\n") + "\n"
}

/// Words of a caption with their ranges in the original text, so
/// the renderer can highlight one word in the exact same layout.
func karaokeWords(in text: String) -> [(word: String, range: NSRange)] {
    var result: [(word: String, range: NSRange)] = []
    var wordStart: String.Index? = nil
    func flush(end: String.Index) {
        if let start = wordStart {
            result.append((word: String(text[start..<end]),
                           range: NSRange(start..<end, in: text)))
            wordStart = nil
        }
    }
    for index in text.indices {
        if text[index].isWhitespace {
            flush(end: index)
        } else if wordStart == nil {
            wordStart = index
        }
    }
    flush(end: text.endIndex)
    return result
}

/// Index of the word being spoken at `elapsed` into a caption of
/// `duration`, with each word's share proportional to its length.
/// nil for no words or a non-positive duration; elapsed before the
/// start gives the first word, past the end the last.
func karaokeWordIndex(elapsed: Double, duration: Double,
                      words: [String]) -> Int? {
    guard !words.isEmpty, duration > 0, duration.isFinite,
          elapsed.isFinite else { return nil }
    if elapsed >= duration { return words.count - 1 }
    let fraction = max(0, elapsed) / duration
    let weights = words.map { Double(max(1, $0.count)) }
    let target = fraction * weights.reduce(0, +)
    var cumulative = 0.0
    for (index, weight) in weights.enumerated() {
        cumulative += weight
        if target < cumulative { return index }
    }
    return words.count - 1
}

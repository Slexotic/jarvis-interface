import Foundation
import AVFoundation
import CoreImage
import UIKit
import Vision

// Frame renderer shared by preview and export: what you see is what exports.
final class CapRenderer {
    static let shared = CapRenderer()
    let context = CIContext(options: [.useSoftwareRenderer: false])
    private var generators: [String: AVAssetImageGenerator] = [:]
    private var imageCache: [String: CIImage] = [:]
    private let lock = NSLock()
    private let renderLock = NSLock()
    /// Longest source-frame dimension to decode, matched to the canvas
    /// being rendered so 4K export uses full source detail while the
    /// small preview stays fast. (Was a fixed 1080x1920 box, which
    /// capped landscape at 1080 wide and made 4K an upscale.)
    var sourceCap: CGFloat = 1920
    private var chromaCubes: [Int: Data] = [:]
    private var maskCache: [String: CIImage] = [:]
    private let personLock = NSLock()
    private lazy var personRequest: VNGeneratePersonSegmentationRequest = {
        let r = VNGeneratePersonSegmentationRequest()
        r.qualityLevel = .balanced
        r.outputPixelFormat = kCVPixelFormatType_OneComponent8
        return r
    }()

    /// Canvas sizes here are PIXELS. UIGraphicsImageRenderer defaults to
    /// the screen scale (2x/3x), so a 1080-wide canvas silently became a
    /// 3240-wide bitmap and the flip/crop math put text, stickers and
    /// masks off-canvas on device. Pin scale to 1 everywhere we draw
    /// into canvas coordinates.
    static func pixelRenderer(size: CGSize) -> UIGraphicsImageRenderer {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format)
    }

    func generator(for url: URL) -> AVAssetImageGenerator {
        lock.lock(); defer { lock.unlock() }
        if let g = generators[url.lastPathComponent] {
            g.maximumSize = CGSize(width: sourceCap, height: sourceCap)
            return g
        }
        let asset = AVURLAsset(url: url)
        let g = AVAssetImageGenerator(asset: asset)
        g.appliesPreferredTrackTransform = true
        g.requestedTimeToleranceBefore = CMTime(seconds: 0.04, preferredTimescale: 600)
        g.requestedTimeToleranceAfter = CMTime(seconds: 0.04, preferredTimescale: 600)
        g.maximumSize = CGSize(width: sourceCap, height: sourceCap)
        generators[url.lastPathComponent] = g
        return g
    }

    func clipImage(_ clip: Clip, atLocal t: Double, mediaURL: (String) -> URL) -> CIImage? {
        let url = mediaURL(clip.fileName)
        if clip.isImage {
            lock.lock(); defer { lock.unlock() }
            if let cached = imageCache[clip.fileName] { return cached }
            guard let ui = UIImage(contentsOfFile: url.path) else { return nil }
            let fixed = ui.fixedOrientation()
            guard let cg = fixed.cgImage else { return nil }
            let img = CIImage(cgImage: cg)
            imageCache[clip.fileName] = img
            return img
        }
        let gen = generator(for: url)
        let time = CMTime(seconds: clip.sourceTime(atLocal: t), preferredTimescale: 600)
        renderLock.lock(); defer { renderLock.unlock() }
        guard let cg = try? gen.copyCGImage(at: time, actualTime: nil) else { return nil }
        return CIImage(cgImage: cg)
    }

    // MARK: Color helpers
    static func color(_ hex: String) -> UIColor {
        guard let normalized = normalizedHexColor(hex) else { return .black }
        var v: UInt64 = 0
        Scanner(string: String(normalized.dropFirst())).scanHexInt64(&v)
        return UIColor(red: CGFloat((v >> 16) & 0xff) / 255,
                       green: CGFloat((v >> 8) & 0xff) / 255,
                       blue: CGFloat(v & 0xff) / 255, alpha: 1)
    }
    static func ciColor(_ hex: String, alpha: Double = 1) -> CIColor {
        let c = color(hex)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getRed(&r, green: &g, blue: &b, alpha: &a)
        return CIColor(red: r, green: g, blue: b, alpha: CGFloat(alpha))
    }

    func grade(_ image: CIImage, clip: Clip, unit: Double = 1) -> CIImage {
        var img = image
        let f = clip.filter.grade
        let amt = clip.filterAmount
        let adj = clip.adjust
        if let filter = CIFilter(name: "CIColorControls") {
            filter.setValue(img, forKey: kCIInputImageKey)
            filter.setValue(f.b * amt + adj.brightness, forKey: kCIInputBrightnessKey)
            filter.setValue(1 + (f.c - 1) * amt + (adj.contrast - 1), forKey: kCIInputContrastKey)
            filter.setValue(min(2, max(0, 1 + (f.s - 1) * amt + (adj.saturation - 1))), forKey: kCIInputSaturationKey)
            img = filter.outputImage ?? img
        }
        if adj.exposure != 0, let filter = CIFilter(name: "CIExposureAdjust") {
            filter.setValue(img, forKey: kCIInputImageKey)
            filter.setValue(adj.exposure, forKey: kCIInputEVKey)
            img = filter.outputImage ?? img
        }
        let tempShift = f.t * amt + adj.temperature
        if tempShift != 0 || adj.tint != 0, let filter = CIFilter(name: "CITemperatureAndTint") {
            filter.setValue(img, forKey: kCIInputImageKey)
            // Warm = target white point BELOW 6500K (neutral 6500 ->
            // target 5000 warms). The old code moved inputNeutral the
            // other way, so Warm/Cold filters and the Temperature
            // slider were inverted. Tint: + = magenta, - = green.
            filter.setValue(CIVector(x: 6500, y: 0), forKey: "inputNeutral")
            filter.setValue(CIVector(x: 6500 - tempShift * 2500,
                                     y: adj.tint * 80),
                            forKey: "inputTargetNeutral")
            img = filter.outputImage ?? img
        }
        if adj.hue != 0, let filter = CIFilter(name: "CIHueAdjust") {
            filter.setValue(img, forKey: kCIInputImageKey)
            filter.setValue(adj.hue * .pi / 180, forKey: kCIInputAngleKey)
            img = filter.outputImage ?? img
        }
        if adj.sharpen > 0, let filter = CIFilter(name: "CISharpenLuminance") {
            filter.setValue(img, forKey: kCIInputImageKey)
            filter.setValue(adj.sharpen * 1.5, forKey: kCIInputSharpnessKey)
            filter.setValue(1.69 * unit, forKey: kCIInputRadiusKey)
            img = filter.outputImage ?? img
        }
        if adj.highlights != 0 || adj.shadows != 0,
           let filter = CIFilter(name: "CIHighlightShadowAdjust") {
            filter.setValue(img, forKey: kCIInputImageKey)
            // inputHighlightAmount is 0...1 with 1 = unchanged and
            // lower = darker highlights, so 1 + positive was clamped
            // away (the whole + half of the slider did nothing).
            // Negative slider darkens highlights here; positive is
            // applied as a lift below.
            filter.setValue(adj.highlights < 0 ? 1 + adj.highlights * 0.8 : 1,
                            forKey: "inputHighlightAmount")
            // inputShadowAmount is 0...1 (0 = unchanged); the negative
            // half of the slider was clamped/dead. Negative shadows
            // crush via the dip below.
            filter.setValue(max(0, adj.shadows) * 0.8,
                            forKey: "inputShadowAmount")
            img = filter.outputImage ?? img
        }
        if adj.highlights > 0, let filter = CIFilter(name: "CIColorControls") {
            filter.setValue(img, forKey: kCIInputImageKey)
            filter.setValue(adj.highlights * 0.07, forKey: kCIInputBrightnessKey)
            filter.setValue(1 + adj.highlights * 0.08, forKey: kCIInputContrastKey)
            img = filter.outputImage ?? img
        }
        if adj.shadows < 0, let filter = CIFilter(name: "CIColorControls") {
            filter.setValue(img, forKey: kCIInputImageKey)
            filter.setValue(adj.shadows * 0.08, forKey: kCIInputBrightnessKey)
            filter.setValue(1 - adj.shadows * 0.05, forKey: kCIInputContrastKey)
            img = filter.outputImage ?? img
        }
        if clip.filter == .sepia, amt > 0,
           let filter = CIFilter(name: "CISepiaTone") {
            // Sepia was just desaturate+warm; use the real tone curve.
            filter.setValue(img, forKey: kCIInputImageKey)
            filter.setValue(0.85 * amt, forKey: kCIInputIntensityKey)
            img = filter.outputImage ?? img
        }
        if adj.fade > 0 {
            // Lift blacks toward gray.
            let lift = CIImage(color: CIColor(red: 0.25, green: 0.25, blue: 0.25,
                                              alpha: CGFloat(adj.fade * 0.35)))
                .cropped(to: img.extent)
            img = lift.composited(over: img)
        }
        return img
    }


    /// Scale opacity correctly for premultiplied CI images: RGB and
    /// alpha together. Scaling alpha alone left RGB at full strength,
    /// so fades/opacity rendered nearly opaque (selftest caught it:
    /// a half-faded red clip measured r=0.94, not ~0.5).
    func scaledAlpha(_ image: CIImage, _ alpha: Double) -> CIImage {
        let a = CGFloat(min(max(alpha, 0), 1))
        return image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: a, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: a, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: a, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: a)])
    }

    func effect(_ image: CIImage, clip: Clip, local t: Double, canvas: CGRect) -> CIImage {
        var img = image
        let a = min(max(clip.effectAmount, 0), 1)
        // Pixel radii/shifts were absolute: preview renders at 0.35x
        // and 4K export at 2x, so blur/shake/mosaic looked ~6x stronger
        // in preview than in the export. Scale by canvas width.
        let u = Double(min(canvas.width, canvas.height)) / 1080
        func fadeAlpha(_ image: CIImage, _ alpha: Double) -> CIImage {
            scaledAlpha(image, alpha)
        }
        func grainOverlay(_ image: CIImage, amount: Double) -> CIImage {
            // CIRandomGenerator is idempotent: unshifted, the same
            // noise froze to the screen every frame. Offset by a
            // time hash and scale features with the canvas.
            guard let noise = CIFilter(name: "CIRandomGenerator")?
                .outputImage else { return image }
            let seed = Int(floor(t * 24))
            let ox = Double((seed * 37) % 512), oy = Double((seed * 91) % 512)
            let shifted = noise
                .transformed(by: CGAffineTransform(scaleX: u, y: u))
                .transformed(by: CGAffineTransform(translationX: ox * u,
                                                   y: oy * u))
                .cropped(to: canvas)
            let gray = shifted.applyingFilter("CIColorControls",
                parameters: [kCIInputSaturationKey: 0,
                             kCIInputBrightnessKey: -0.38,
                             kCIInputContrastKey: 0.6])
            return fadeAlpha(gray, amount).applyingFilter(
                "CIOverlayBlendMode",
                parameters: [kCIInputBackgroundImageKey: image])
                .cropped(to: canvas)
        }
        func vignette(_ image: CIImage, _ amount: Double) -> CIImage {
            // CIVignette.inputRadius is normalized (~1), not pixels;
            // canvas.width*0.75 was CIVignetteEffect semantics on the
            // wrong filter. Use CIVignetteEffect with pixel radius.
            image.applyingFilter("CIVignetteEffect", parameters: [
                kCIInputCenterKey: CIVector(x: canvas.midX, y: canvas.midY),
                kCIInputRadiusKey: min(canvas.width, canvas.height) * 0.72,
                kCIInputIntensityKey: min(max(amount, 0), 1),
                "inputFalloff": 0.55]).cropped(to: canvas)
        }
        // Adjust vignette/grain BEFORE the effect: after chroma/person
        // cutout they speckled/darkened the transparent keyed area and
        // composited over the clip underneath.
        if clip.adjust.vignette > 0 {
            img = vignette(img, clip.adjust.vignette)
        }
        if clip.adjust.grain > 0 {
            img = grainOverlay(img, amount: clip.adjust.grain * 0.25)
        }
        let preEffect = img
        func apply(_ name: String, _ values: [String: Any]) {
            guard let filter = CIFilter(name: name) else { return }
            // Clamp edges: blur/distortion of a canvas-extent image
            // samples transparent black outside and darkens/tears
            // the frame borders.
            filter.setValue(img.clampedToExtent(), forKey: kCIInputImageKey)
            for (k, v) in values { filter.setValue(v, forKey: k) }
            if let out = filter.outputImage { img = out.cropped(to: canvas) }
        }
        switch clip.effect {
        case .none: break
        case .blur: apply("CIGaussianBlur", [kCIInputRadiusKey: a * 30 * u])
        case .dreamy:
            let blurred = img.clampedToExtent().applyingFilter("CIGaussianBlur",
                                             parameters: [kCIInputRadiusKey: 18 * a * u])
            img = fadeAlpha(blurred, a).applyingFilter("CIScreenBlendMode",
                                         parameters: [kCIInputBackgroundImageKey: img])
                .cropped(to: canvas)
        case .glow:
            let blurred = img.clampedToExtent().applyingFilter("CIGaussianBlur",
                                             parameters: [kCIInputRadiusKey: 24 * a * u])
                .applyingFilter("CIColorControls",
                                parameters: [kCIInputBrightnessKey: 0.15 * a])
            img = fadeAlpha(blurred, a).applyingFilter("CIScreenBlendMode",
                                         parameters: [kCIInputBackgroundImageKey: img])
                .cropped(to: canvas)
        case .shake:
            let dx = sin(t * 47) * 14 * a * u, dy = cos(t * 39) * 10 * a * u
            img = img.clampedToExtent()
                .transformed(by: CGAffineTransform(translationX: dx, y: dy))
                .cropped(to: canvas)
        case .zoomPunch:
            let decay = exp(-t * 6)
            let s = 1 + 0.45 * a * decay
            img = scale(img, by: s, around: CGPoint(x: canvas.midX, y: canvas.midY))
        case .flash:
            let alpha = max(0, 0.9 * a * exp(-t * 8))
            let white = CIImage(color: CIColor(red: 1, green: 1, blue: 1, alpha: CGFloat(alpha)))
                .cropped(to: canvas)
            img = white.composited(over: img)
        case .glitch, .rgbSplit:
            let shift = (clip.effect == .glitch ? (sin(t * 31) > 0.6 ? 18 : 6) : 10) * a * u
            img = rgbSplit(img, shift: shift, canvas: canvas)
        case .oldFilm, .grain:
            img = grainOverlay(img,
                               amount: clip.effect == .oldFilm ? a * 0.35 : a * 0.25)
            if clip.effect == .oldFilm {
                img = grade(img, clip: { var c = clip; c.filter = .sepia; c.filterAmount = a; c.adjust = Adjust(); return c }(), unit: u)
            }
        case .lightLeak:
            // Blurring a uniform infinite color image is still uniform:
            // that was a pulsing full-frame wash, not a leak. Use a
            // radial gradient anchored near the top-right corner.
            let pulse = 0.55 * a * (0.6 + 0.4 * sin(t * 2))
            if let leak = CIFilter(name: "CIGaussianGradient", parameters: [
                kCIInputCenterKey: CIVector(x: canvas.width * 0.92,
                                            y: canvas.height * 0.95),
                "inputColor0": CIColor(red: 1, green: 0.55, blue: 0.2,
                                       alpha: CGFloat(pulse)),
                "inputColor1": CIColor(red: 1, green: 0.4, blue: 0.1,
                                       alpha: 0),
                kCIInputRadiusKey: max(canvas.width, canvas.height) * 0.75,
            ])?.outputImage?.cropped(to: canvas) {
                img = leak.applyingFilter("CIScreenBlendMode",
                    parameters: [kCIInputBackgroundImageKey: img])
                    .cropped(to: canvas)
            }
        case .strobe:
            if Int(t * 12) % 2 == 0 {
                let white = CIImage(color: CIColor(red: 1, green: 1, blue: 1,
                                                  alpha: CGFloat(0.75 * a))).cropped(to: canvas)
                img = white.composited(over: img)
            }
        case .mirror:
            let half = img.cropped(to: CGRect(x: canvas.minX, y: canvas.minY,
                                              width: canvas.width / 2, height: canvas.height))
            let flipped = half.transformed(by: CGAffineTransform(scaleX: -1, y: 1)
                .translatedBy(x: -canvas.width, y: 0))
            img = flipped.composited(over: img).cropped(to: canvas)
        case .kaleidoscope:
            apply("CIKaleidoscope", ["inputCount": 6 + Int(a * 8),
                                     kCIInputCenterKey: CIVector(x: canvas.midX, y: canvas.midY),
                                     kCIInputAngleKey: t * 0.3])
        case .fisheye, .bulge:
            apply("CIBumpDistortion", [kCIInputCenterKey: CIVector(x: canvas.midX, y: canvas.midY),
                                       kCIInputRadiusKey: min(canvas.width, canvas.height)
                                           * (clip.effect == .fisheye ? 0.48 : 0.72),
                                       kCIInputScaleKey: (clip.effect == .fisheye ? 0.9 : 0.45) * a])
        case .twirl:
            apply("CITwirlDistortion", [kCIInputCenterKey: CIVector(x: canvas.midX, y: canvas.midY),
                                        kCIInputRadiusKey: min(canvas.width, canvas.height) * 0.62,
                                        kCIInputAngleKey: 2.2 * a])
        case .mosaic:
            apply("CIPixellate", [kCIInputScaleKey: (8 + a * 40) * u,
                                  kCIInputCenterKey: CIVector(x: canvas.midX, y: canvas.midY)])
        case .posterize:
            apply("CIColorPosterize", ["inputLevels": max(2, 12 - a * 9)])
        case .invert:
            apply("CIColorInvert", [:])
        case .vignette:
            img = vignette(img, a)
        case .letterbox:
            let bar = canvas.height * 0.11 * a
            let black = CIColor(red: 0, green: 0, blue: 0, alpha: 1)
            let top = CIImage(color: black).cropped(to: CGRect(x: 0, y: canvas.height - bar,
                                                               width: canvas.width, height: bar))
            let bottom = CIImage(color: black).cropped(to: CGRect(x: 0, y: 0,
                                                                  width: canvas.width, height: bar))
            img = top.composited(over: bottom.composited(over: img))
        case .chromaKey:
            img = chromaKey(img, hue: clip.chromaHue, amount: a, canvas: canvas)
        case .sharpen:
            apply("CISharpenLuminance", [kCIInputSharpnessKey: a * 1.8,
                                         kCIInputRadiusKey: 1.69 * u])
        case .retouch:
            let smooth = img.clampedToExtent().applyingFilter("CIGaussianBlur",
                                            parameters: [kCIInputRadiusKey: 6 * a * u])
            img = fadeAlpha(smooth.applyingFilter("CIColorControls", parameters: [
                kCIInputBrightnessKey: 0.03 * a, kCIInputSaturationKey: 1 + 0.05 * a]), a)
                .applyingFilter("CIScreenBlendMode",
                                parameters: [kCIInputBackgroundImageKey: img])
                .cropped(to: canvas)
        case .relight:
            img = img.applyingFilter("CIHighlightShadowAdjust", parameters: [
                "inputHighlightAmount": 1 - 0.3 * a,
                "inputShadowAmount": 0.6 * a])
                .applyingFilter("CIExposureAdjust",
                                parameters: [kCIInputEVKey: 0.35 * a])
                .cropped(to: canvas)
        case .personCutout:
            img = personCutout(img, amount: a, canvas: canvas)
        }
        // Effects whose math is not identity at intensity 0 (invert,
        // mirror, mosaic at scale 8, posterize at 12 levels, screen-
        // blend glow/dreamy/retouch brightening even unblurred,
        // chroma/person cutout ignoring the slider entirely): cross-
        // fade with the original so Intensity 0 = untouched and the
        // slider actually controls strength.
        // Chroma/person are NOT crossfaded: fading the keyed image
        // over the opaque original left a ghost of the green screen
        // at the default 0.7. Their intensity scales the key/mask
        // itself instead. Dreamy/glow/retouch fade their blurred
        // layer, so they are identity at 0 without a crossfade.
        let blended: Set<EffectKind> = [.invert, .mirror, .kaleidoscope,
            .mosaic, .posterize]
        if blended.contains(clip.effect), a < 1 {
            if a <= 0.001 {
                img = preEffect
            } else {
                let faded = scaledAlpha(img, a)
                img = faded.composited(over: preEffect).cropped(to: canvas)
            }
        }
        return img.cropped(to: canvas)
    }

    func rgbSplit(_ img: CIImage, shift: Double, canvas: CGRect) -> CIImage {
        func channel(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, dx: Double) -> CIImage {
            img.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: r, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: g, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: b, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            ]).transformed(by: CGAffineTransform(translationX: dx, y: 0))
        }
        let red = channel(1, 0, 0, dx: -shift)
        let rest = channel(0, 1, 1, dx: shift)
        return red.applyingFilter("CIAdditionCompositing",
            parameters: [kCIInputBackgroundImageKey: rest]).cropped(to: canvas)
    }

    func chromaKey(_ img: CIImage, hue: Double, amount: Double,
                   canvas: CGRect) -> CIImage {
        // Color-cube alpha key around the chosen hue (green screen
        // default). The 32^3 cube was rebuilt with 32768 UIColor hue
        // conversions on EVERY frame (preview + export); cache it per
        // rounded degree. Soft alpha edge + despill instead of the
        // old hard threshold that left a colored fringe.
        // Quantize hue to 2-degree steps and amount to 0.05 so slider
        // drags reuse cubes instead of rebuilding 32^3 each frame.
        let hueStep = Int(((hue.truncatingRemainder(dividingBy: 360) + 360)
            .truncatingRemainder(dividingBy: 360) / 2).rounded()) % 180
        let amountStep = Int((min(max(amount, 0), 1) * 20).rounded())
        let key = hueStep * 100 + amountStep
        lock.lock()
        var data = chromaCubes[key]
        lock.unlock()
        if data == nil {
            let size = 32
            var cube = [Float](repeating: 0, count: size * size * size * 4)
            let target = Double(hueStep * 2) / 360
            var offset = 0
            func smooth(_ x: Double, _ lo: Double, _ hi: Double) -> Double {
                let t = min(max((x - lo) / (hi - lo), 0), 1)
                return t * t * (3 - 2 * t)
            }
            for b in 0..<size {
                for g in 0..<size {
                    for r in 0..<size {
                        var rf = Double(r) / Double(size - 1)
                        var gf = Double(g) / Double(size - 1)
                        var bf = Double(b) / Double(size - 1)
                        var hh: CGFloat = 0, ss: CGFloat = 0, vv: CGFloat = 0
                        UIColor(red: rf, green: gf, blue: bf, alpha: 1)
                            .getHue(&hh, saturation: &ss, brightness: &vv,
                                    alpha: nil)
                        var dh = abs(Double(hh) - target)
                        dh = min(dh, 1 - dh)
                        // 1 = fully keyed out, 0 = keep.
                        let strength = Double(amountStep) / 20
                            * (1 - smooth(dh, 0.04, 0.09))
                            * smooth(Double(ss), 0.22, 0.42)
                            * smooth(Double(vv), 0.08, 0.22)
                        if strength > 0 {
                            // Despill: pull the dominant channel toward
                            // the runner-up so edges lose the key color.
                            let sorted = [rf, gf, bf].sorted()
                            // Light despill only: full despill plus
                            // premultiplication double-darkened
                            // partially keyed pixels (CI selftest:
                            // chroma at 0.7 rendered near-black).
                            let cap = sorted[2]
                                - (sorted[2] - sorted[1]) * strength * 0.15
                            rf = min(rf, cap); gf = min(gf, cap)
                            bf = min(bf, cap)
                        }
                        // Cube data must be PREMULTIPLIED: unscaled
                        // RGB with partial alpha fringes bright
                        // key-color at soft edges.
                        let alpha = 1 - strength
                        cube[offset] = Float(rf * alpha)
                        cube[offset + 1] = Float(gf * alpha)
                        cube[offset + 2] = Float(bf * alpha)
                        cube[offset + 3] = Float(alpha)
                        offset += 4
                    }
                }
            }
            data = cube.withUnsafeBufferPointer { Data(buffer: $0) }
            lock.lock()
            if chromaCubes.count > 72 { chromaCubes.removeAll() }
            chromaCubes[key] = data
            lock.unlock()
        }
        return img.applyingFilter("CIColorCubeWithColorSpace", parameters: [
            "inputCubeDimension": 32, "inputCubeData": data!,
            "inputColorSpace": CGColorSpaceCreateDeviceRGB(),
        ]).cropped(to: canvas)
    }

    func scale(_ img: CIImage, by s: Double, around center: CGPoint) -> CIImage {
        img.transformed(by: CGAffineTransform(translationX: center.x, y: center.y)
            .scaledBy(x: s, y: s)
            .translatedBy(x: -center.x, y: -center.y))
    }

    func blurredBackground(_ img: CIImage, canvas: CGRect) -> CIImage {
        let extent = img.extent
        guard extent.width > 0, extent.height > 0 else {
            return CIImage(color: CIColor(red: 0, green: 0, blue: 0,
                                          alpha: 1)).cropped(to: canvas)
        }
        let bgScale = max(canvas.width / extent.width,
                          canvas.height / extent.height) * 1.2
        return img.transformed(by: CGAffineTransform(scaleX: bgScale,
                                                     y: bgScale))
            .transformed(by: CGAffineTransform(
                translationX: canvas.midX - extent.width * bgScale / 2
                    - extent.minX * bgScale,
                y: canvas.midY - extent.height * bgScale / 2
                    - extent.minY * bgScale))
            .clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [
                kCIInputRadiusKey: 60 * min(canvas.width, canvas.height)
                    / 1080])
            .applyingFilter("CIColorControls",
                            parameters: [kCIInputBrightnessKey: -0.08])
            .cropped(to: canvas)
    }

    func fit(_ img: CIImage, into canvas: CGRect, project: CapProject,
             includeBackground: Bool = true) -> CIImage {
        let extent = img.extent
        guard extent.width > 0, extent.height > 0 else {
            return CIImage(color: Self.ciColor(project.backgroundHex)).cropped(to: canvas)
        }
        // Background: blurred fill or solid color.
        let background = project.backgroundBlur
            ? blurredBackground(img, canvas: canvas)
            : CIImage(color: Self.ciColor(project.backgroundHex))
                .cropped(to: canvas)
        // PiP always fits the whole source (fill cropped a wide
        // PiP to the canvas aspect, losing its sides); the main
        // track follows the project's Fill/Fit framing choice.
        let fgScale = canvasFitScale(
            sourceW: Double(extent.width), sourceH: Double(extent.height),
            canvasW: Double(canvas.width), canvasH: Double(canvas.height),
            fitWhole: !includeBackground || project.fitWholeClip)
        if !includeBackground {
            // PiP overlay: no blurred/solid backing baked in, so the
            // area around the (scaled/positioned) clip stays
            // transparent instead of showing a shrunken full canvas.
            return img.transformed(by: CGAffineTransform(scaleX: fgScale, y: fgScale))
                .transformed(by: CGAffineTransform(
                    translationX: canvas.midX - extent.width * fgScale / 2 - extent.minX * fgScale,
                    y: canvas.midY - extent.height * fgScale / 2 - extent.minY * fgScale))
                .cropped(to: canvas)
        }
        // Fill (crop) or Fit (whole clip over the background)
        // per project framing; scale slider zooms further.
        let fg = img.transformed(by: CGAffineTransform(scaleX: fgScale, y: fgScale))
            .transformed(by: CGAffineTransform(
                translationX: canvas.midX - extent.width * fgScale / 2 - extent.minX * fgScale,
                y: canvas.midY - extent.height * fgScale / 2 - extent.minY * fgScale))
        return fg.composited(over: background).cropped(to: canvas)
    }

    func masked(_ img: CIImage, clip: Clip, canvas: CGRect) -> CIImage {
        guard clip.maskShape != "none" else { return img }
        // Mask was re-rasterized full-canvas every frame; cache by
        // shape/feather/size.
        let feather = min(max(clip.maskFeather, 0), 1)
        let cacheKey = "\(clip.maskShape)|\(Int(feather * 20))|"
            + "\(Int(canvas.width))x\(Int(canvas.height))"
        lock.lock(); let cachedMask = maskCache[cacheKey]; lock.unlock()
        if let cachedMask {
            let clear = CIImage(color: CIColor(red: 0, green: 0, blue: 0,
                                               alpha: 0)).cropped(to: canvas)
            return img.applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: clear,
                kCIInputMaskImageKey: cachedMask,
            ]).cropped(to: canvas)
        }
        let renderer = Self.pixelRenderer(size: canvas.size)
        let maskUI = renderer.image { ctx in
            UIColor.black.setFill()
            ctx.fill(canvas)
            UIColor.white.setFill()
            switch clip.maskShape {
            case "ellipse":
                UIBezierPath(ovalIn: canvas.insetBy(dx: canvas.width * 0.12,
                                                    dy: canvas.height * 0.12)).fill()
            case "split":
                ctx.fill(CGRect(x: 0, y: canvas.height * 0.25,
                                width: canvas.width, height: canvas.height * 0.5))
            default:
                UIBezierPath(roundedRect: canvas.insetBy(dx: canvas.width * 0.1,
                                                         dy: canvas.height * 0.1),
                             cornerRadius: 60 * min(canvas.width, canvas.height) / 1080).fill()
            }
        }
        guard let maskCG = maskUI.cgImage else { return img }
        var mask = CIImage(cgImage: maskCG)
        // UIKit origin is top-left; flip to CI bottom-left
        // (same flip overlayImage needs — see there).
        mask = mask.transformed(by: CGAffineTransform(
            a: 1, b: 0, c: 0, d: -1, tx: 0, ty: canvas.height))
        if feather > 0 {
            // Clamp first: the white shape touches frame edges for
            // split/rect, and blur against outside-black faded the
            // mask at the borders.
            mask = mask.clampedToExtent().applyingFilter("CIGaussianBlur",
                parameters: [kCIInputRadiusKey: feather * 40
                    * Double(min(canvas.width, canvas.height)) / 1080])
                .cropped(to: canvas)
        }
        lock.lock()
        if maskCache.count > 24 { maskCache.removeAll() }
        maskCache[cacheKey] = mask
        lock.unlock()
        let clear = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0)).cropped(to: canvas)
        return img.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: clear, kCIInputMaskImageKey: mask,
        ]).cropped(to: canvas)
    }

    func clipFrame(_ clip: Clip, local t: Double, project: CapProject,
                   canvas: CGRect, isOverlay: Bool = false,
                   mediaURL: (String) -> URL) -> CIImage {
        guard let raw = clipImage(clip, atLocal: t, mediaURL: mediaURL) else {
            // Missing media: main track shows the background color; an
            // overlay must stay transparent, not cover the frame.
            return isOverlay
                ? CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0))
                    .cropped(to: canvas)
                : CIImage(color: Self.ciColor(project.backgroundHex))
                    .cropped(to: canvas)
        }
        var img = fit(raw, into: canvas, project: project,
                      includeBackground: !isOverlay)
        img = grade(img, clip: clip,
                    unit: Double(min(canvas.width, canvas.height)) / 1080)
        img = effect(img, clip: clip, local: t, canvas: canvas)
        img = masked(img, clip: clip, canvas: canvas)

        // Keyframes + animation in/out/combo.
        let kf = interpolateKeyframes(clip.keyframes, at: t,
            fallback: (clip.posX, clip.posY, clip.scale, clip.rotation, clip.opacity))
        var dx = (kf.x - 0.5) * canvas.width
        var dy = (0.5 - kf.y) * canvas.height
        var scaleFactor = kf.scale
        var rotation = kf.rotation
        var opacity = kf.opacity
        let animWindow = animationWindow(
            requested: clip.animationDuration, itemDuration: clip.duration,
            hasIn: clip.animationIn != .none,
            hasOut: clip.animationOut != .none)
        if clip.animationIn != .none, t < animWindow {
            let tr = animationTransform(kind: clip.animationIn, progress: t / animWindow,
                                        isOut: false, time: t)
            dx += tr.dx * canvas.width; dy += tr.dy * canvas.height
            scaleFactor *= tr.scale; rotation += tr.rotation; opacity *= tr.opacity
        }
        let remaining = clip.duration - t
        if clip.animationOut != .none, remaining < animWindow {
            let tr = animationTransform(kind: clip.animationOut,
                                        progress: 1 - remaining / animWindow,
                                        isOut: true, time: t)
            dx += tr.dx * canvas.width; dy += tr.dy * canvas.height
            scaleFactor *= tr.scale; rotation += tr.rotation; opacity *= tr.opacity
        }
        if clip.animationCombo != .none {
            let tr = animationTransform(kind: clip.animationCombo,
                                        progress: comboProgress(t, period: clip.animationDuration),
                                        isOut: false, time: t, isCombo: true)
            dx += tr.dx * canvas.width; dy += tr.dy * canvas.height
            scaleFactor *= tr.scale; rotation += tr.rotation
            opacity *= tr.opacity
        }
        // Scale/rotate around the clip's own center (keyframe
        // position), not the canvas center: a corner PiP with
        // Pop/Spin orbited instead of growing in place. Rotation is
        // negated so positive degrees turn clockwise, matching
        // overlays (UIKit y-down) instead of opposite.
        let pivot = CGPoint(x: canvas.midX + (kf.x - 0.5) * canvas.width,
                            y: canvas.midY + (0.5 - kf.y) * canvas.height)
        if scaleFactor != 1 {
            img = scale(img, by: scaleFactor, around: pivot)
        }
        if rotation != 0 {
            img = img.transformed(by: CGAffineTransform(
                translationX: pivot.x, y: pivot.y)
                .rotated(by: -rotation * .pi / 180)
                .translatedBy(x: -pivot.x, y: -pivot.y))
        }
        if dx != 0 || dy != 0 {
            img = img.transformed(by: CGAffineTransform(translationX: dx, y: dy))
        }
        if opacity < 1 {
            img = scaledAlpha(img, opacity)
        }
        // Was: `startTime > 0 || scale < 0.99` guessed overlay-ness.
        // A PiP starting at 0 scaled to full size got an opaque
        // background baked in and covered the main clip; a main clip
        // with mask/chroma/shake/scale showed transparent (black)
        // edges instead of the project background.
        if isOverlay { return img.cropped(to: canvas) }
        // Holes from mask/chroma/transform/opacity show the same
        // blurred fill as the rest of the frame, not flat black.
        let bg = project.backgroundBlur
            ? blurredBackground(raw, canvas: canvas)
            : CIImage(color: Self.ciColor(project.backgroundHex))
                .cropped(to: canvas)
        return img.composited(over: bg).cropped(to: canvas)
    }

    /// Combo loop progress: the duration slider is the loop period.
    func comboProgress(_ t: Double, period: Double) -> Double {
        let p = max(0.1, period)
        return t.truncatingRemainder(dividingBy: p) / p
    }

    func transitionFrame(from a: CIImage, to b: CIImage, kind: TransitionKind,
                         progress p: Double, canvas: CGRect) -> CIImage {
        let e = p * p * (3 - 2 * p)
        func fade(_ img: CIImage, _ alpha: Double) -> CIImage {
            scaledAlpha(img, alpha)
        }
        switch kind {
        case .none: return b
        case .fade:
            return fade(b, e).composited(over: a).cropped(to: canvas)
        case .dissolve:
            // Fade plus a slow settle-zoom and softening, so it is
            // not pixel-identical to Fade.
            let settled = scale(b, by: 1.06 - 0.06 * e,
                                around: CGPoint(x: canvas.midX, y: canvas.midY))
            let soft = settled.clampedToExtent().applyingFilter(
                "CIGaussianBlur",
                parameters: [kCIInputRadiusKey:
                    sin(p * .pi) * 12 * Double(min(canvas.width, canvas.height)) / 1080])
                .cropped(to: canvas)
            return fade(soft, e).composited(over: a).cropped(to: canvas)
        case .slideLeft:
            let moved = b.transformed(by: CGAffineTransform(
                translationX: (1 - e) * canvas.width, y: 0))
            return moved.composited(over: a).cropped(to: canvas)
        case .slideRight:
            let moved = b.transformed(by: CGAffineTransform(
                translationX: -(1 - e) * canvas.width, y: 0))
            return moved.composited(over: a).cropped(to: canvas)
        case .slideUp:
            let moved = b.transformed(by: CGAffineTransform(
                translationX: 0, y: -(1 - e) * canvas.height))
            return moved.composited(over: a).cropped(to: canvas)
        case .slideDown:
            let moved = b.transformed(by: CGAffineTransform(
                translationX: 0, y: (1 - e) * canvas.height))
            return moved.composited(over: a).cropped(to: canvas)
        case .zoomIn:
            let zoomed = scale(b, by: 0.4 + 0.6 * e,
                               around: CGPoint(x: canvas.midX, y: canvas.midY))
            return fade(zoomed, e).composited(over: a).cropped(to: canvas)
        case .zoomOut:
            let zoomed = scale(a, by: 1 + e * 0.8,
                               around: CGPoint(x: canvas.midX, y: canvas.midY))
            return fade(b, e).composited(over: zoomed).cropped(to: canvas)
        case .blur, .whip:
            let radius = sin(p * .pi) * (kind == .whip ? 60 : 35) * Double(min(canvas.width, canvas.height)) / 1080
            // Clamp first or the blur darkens the frame edges.
            let blurredA = a.clampedToExtent().applyingFilter(
                "CIGaussianBlur", parameters: [kCIInputRadiusKey: radius])
                .cropped(to: canvas)
            var blurredB = b.clampedToExtent().applyingFilter(
                "CIGaussianBlur", parameters: [kCIInputRadiusKey: radius])
                .cropped(to: canvas)
            if kind == .whip {
                // Directional: the incoming clip whips across.
                blurredB = blurredB.transformed(by: CGAffineTransform(
                    translationX: (1 - e) * canvas.width * 0.35, y: 0))
            }
            return fade(blurredB, e).composited(over: blurredA).cropped(to: canvas)
        case .flashWhite, .flashBlack, .dipWhite, .dipBlack:
            let white = kind == .flashWhite || kind == .dipWhite
            let base = p < 0.5 ? a : b
            // Flash hits fast and decays; Dip is a smooth bell.
            let isFlash = kind == .flashWhite || kind == .flashBlack
            let alpha = isFlash ? pow(sin(p * .pi), 0.35) : sin(p * .pi)
            let overlay = CIImage(color: CIColor(red: white ? 1 : 0, green: white ? 1 : 0,
                                                 blue: white ? 1 : 0,
                                                 alpha: CGFloat(alpha))).cropped(to: canvas)
            return overlay.composited(over: base).cropped(to: canvas)
        case .glitch, .rgbSplit:
            let shift = sin(p * .pi) * 26 * Double(min(canvas.width, canvas.height)) / 1080
            var split = rgbSplit(b, shift: shift, canvas: canvas)
            if kind == .glitch {
                // Extra horizontal tear/jitter on top of the split.
                let tear = sin(p * 90) * sin(p * .pi)
                    * Double(min(canvas.width, canvas.height)) / 1080 * 18
                split = split.transformed(by: CGAffineTransform(
                    translationX: tear, y: tear * 0.15))
            }
            return fade(split, e).composited(over: a).cropped(to: canvas)
        case .spin:
            let spun = b.transformed(by: CGAffineTransform(translationX: canvas.midX, y: canvas.midY)
                .rotated(by: -(1 - e) * .pi)
                .scaledBy(x: 0.5 + 0.5 * e, y: 0.5 + 0.5 * e)
                .translatedBy(x: -canvas.midX, y: -canvas.midY))
            return fade(spun, e).composited(over: a).cropped(to: canvas)
        case .bounce:
            let dy = abs(sin(p * .pi * 2)) * (1 - p) * canvas.height * 0.15
            let moved = b.transformed(by: CGAffineTransform(translationX: 0, y: dy))
            return fade(moved, e).composited(over: a).cropped(to: canvas)
        case .shake:
            let dx = sin(p * 60) * 18 * sin(p * .pi) * Double(min(canvas.width, canvas.height)) / 1080
            let moved = b.transformed(by: CGAffineTransform(translationX: dx, y: 0))
            return fade(moved, e).composited(over: a).cropped(to: canvas)
        }
    }

    // MARK: Overlays (text / sticker / shape / caption)
    func overlayImage(_ o: Overlay, at t: Double, canvas: CGRect) -> CIImage? {
        let local = t - o.start
        guard local >= 0, local < o.duration else { return nil }
        var text = o.text
        let window = animationWindow(
            requested: o.animationDuration, itemDuration: o.duration,
            hasIn: o.animationIn != .none, hasOut: o.animationOut != .none)
        if o.animationIn == .typewriter, local < window {
            // Typing speed follows the duration slider.
            let chars = max(1, Int(Double(text.count)
                                   * min(1, local / window)))
            text = String(text.prefix(chars))
        } else if o.animationOut == .typewriter,
                  o.duration - local < window {
            // Reverse-type: characters delete through the out window.
            let remaining = max(0, (o.duration - local) / window)
            let chars = Int(Double(text.count) * remaining)
            text = String(text.prefix(chars))
        }
        let kf = interpolateKeyframes(o.keyframes, at: local,
            fallback: (o.x, o.y, o.scale, o.rotation, o.opacity))
        var dx = 0.0, dy = 0.0, scaleFactor = kf.scale
        var rotation = kf.rotation, opacity = kf.opacity
        if o.animationIn != .none, local < window {
            let tr = animationTransform(kind: o.animationIn, progress: local / window,
                                        isOut: false, time: local)
            dx += tr.dx; dy += tr.dy; scaleFactor *= tr.scale
            rotation += tr.rotation; opacity *= tr.opacity
        }
        let remaining = o.duration - local
        if o.animationOut != .none, remaining < window {
            let tr = animationTransform(kind: o.animationOut,
                                        progress: 1 - remaining / window,
                                        isOut: true, time: local)
            dx += tr.dx; dy += tr.dy; scaleFactor *= tr.scale
            rotation += tr.rotation; opacity *= tr.opacity
        }
        if o.animationCombo != .none {
            let tr = animationTransform(kind: o.animationCombo,
                                        progress: comboProgress(local, period: o.animationDuration),
                                        isOut: false, time: local, isCombo: true)
            dx += tr.dx; dy += tr.dy; scaleFactor *= tr.scale
            rotation += tr.rotation; opacity *= tr.opacity
        }

        // Invisible or fully off-canvas overlays still cost a
        // full-canvas bitmap each (~33MB at 4K, all retained in
        // the lazy CI graph until the frame renders).
        guard opacity > 0.001 else { return nil }
        let size = canvas.size
        let unit = size.width / 1080
        let centerX = kf.x + dx, centerY = kf.y - dy
        let radius: Double = (o.kind == .text || o.kind == .caption)
            ? 0.95 * scaleFactor
            : o.fontSize * 1.3 * scaleFactor / 1080 + 0.05
        guard centerX + radius >= 0, centerX - radius <= 1,
              centerY + radius >= 0, centerY - radius <= 1
        else { return nil }
        // Sticker/shape content has known bounds: rasterize only
        // its rotated AABB instead of a full-canvas bitmap.
        // Text keeps the full canvas (wrap/shrink-to-fit layout
        // is computed against it). Emoji can be wide (ZWJ
        // sequences), so its half-width is generous.
        var crop = CGRect(origin: .zero, size: size)
        if o.kind == .sticker || o.kind == .shape {
            let pad = 4 * Double(unit) + 2
            let half: (w: Double, h: Double)
            if o.kind == .shape {
                half = (o.fontSize * 1.1 * Double(unit) + pad,
                        o.fontSize * 1.1 * Double(unit) + pad)
            } else if o.symbol.hasPrefix("emoji:") {
                half = (o.fontSize * 2.6 * Double(unit) + pad,
                        o.fontSize * 1.0 * Double(unit) + pad)
            } else {
                half = (o.fontSize * 0.9 * Double(unit) + pad,
                        o.fontSize * 0.9 * Double(unit) + pad)
            }
            guard let r = overlayCropRect(
                centerX: centerX * Double(size.width),
                centerY: centerY * Double(size.height),
                halfW: half.w, halfH: half.h,
                rotationDegrees: rotation, scale: scaleFactor,
                canvasW: Double(size.width),
                canvasH: Double(size.height))
            else { return nil }
            crop = CGRect(x: r.x, y: r.y, width: r.w, height: r.h)
        }
        let renderer = Self.pixelRenderer(size: crop.size)
        let ui = renderer.image { ctx in
            let cg = ctx.cgContext
            cg.translateBy(x: -crop.minX, y: -crop.minY)
            let center = CGPoint(x: (kf.x + dx) * size.width,
                                 y: (kf.y - dy) * size.height)
            cg.translateBy(x: center.x, y: center.y)
            cg.rotate(by: CGFloat(rotation * .pi / 180))
            cg.scaleBy(x: CGFloat(scaleFactor), y: CGFloat(scaleFactor))
            cg.setAlpha(CGFloat(min(max(opacity, 0), 1)))

            switch o.kind {
            case .sticker:
                if o.symbol.hasPrefix("emoji:") {
                    let emoji = String(o.symbol.dropFirst(6))
                    let font = UIFont.systemFont(ofSize: CGFloat(o.fontSize * 1.6) * unit)
                    let attrs: [NSAttributedString.Key: Any] = [.font: font]
                    let bounds = (emoji as NSString).size(withAttributes: attrs)
                    (emoji as NSString).draw(at: CGPoint(x: -bounds.width / 2,
                                                         y: -bounds.height / 2),
                                             withAttributes: attrs)
                } else {
                    // Aspect-fit (a square rect stretched non-square
                    // symbols), rendered at target size so it stays
                    // crisp at 4K, with a visible fallback if a saved
                    // symbol name no longer exists.
                    let side = CGFloat(o.fontSize * 1.8) * unit
                    let config = UIImage.SymbolConfiguration(
                        // Bitmap must match on-canvas pixels: at
                        // scale 3-5 the unscaled symbol was
                        // magnified by the CTM and went blurry.
                        pointSize: min(max(8, side * CGFloat(scaleFactor)), 2048))
                    let symbol = (UIImage(systemName: o.symbol,
                                          withConfiguration: config)
                        ?? UIImage(systemName: "star.fill",
                                   withConfiguration: config))?
                        .withTintColor(Self.color(o.colorHex),
                                       renderingMode: .alwaysOriginal)
                    if let symbol {
                        let fit = aspectFitSize(
                            sourceW: Double(symbol.size.width),
                            sourceH: Double(symbol.size.height),
                            box: Double(side))
                        symbol.draw(in: CGRect(
                            x: -CGFloat(fit.w) / 2, y: -CGFloat(fit.h) / 2,
                            width: CGFloat(fit.w), height: CGFloat(fit.h)))
                    }
                }
            case .shape:
                let side = CGFloat(o.fontSize * 2.2) * unit
                let rect = CGRect(x: -side / 2, y: -side / 2, width: side, height: side)
                Self.color(o.colorHex).setFill()
                switch o.symbol {
                case "ellipse": UIBezierPath(ovalIn: rect).fill()
                case "triangle":
                    let path = UIBezierPath()
                    path.move(to: CGPoint(x: 0, y: -side / 2))
                    path.addLine(to: CGPoint(x: side / 2, y: side / 2))
                    path.addLine(to: CGPoint(x: -side / 2, y: side / 2))
                    path.close(); path.fill()
                case "line":
                    cg.setStrokeColor(Self.color(o.colorHex).cgColor)
                    // Thickness follows the shape size; a fixed width
                    // made big lines hair-thin and small ones blobs.
                    cg.setLineWidth(max(2 * unit, side * 0.06))
                    cg.setLineCap(.round)
                    cg.move(to: CGPoint(x: -side / 2, y: 0))
                    cg.addLine(to: CGPoint(x: side / 2, y: 0))
                    cg.strokePath()
                default:
                    UIBezierPath(roundedRect: rect,
                                 cornerRadius: side * 0.12).fill()
                }
            case .text, .caption:
                // No floating caption pill for empty/whitespace text.
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let paragraph = NSMutableParagraphStyle()
                    paragraph.alignment = .center
                    paragraph.lineBreakMode = .byCharWrapping
                    // Kern disconnects Arabic/Indic joining scripts.
                    let joining = text.unicodeScalars.contains {
                        (0x0600...0x06FF).contains($0.value)
                            || (0x0900...0x097F).contains($0.value)
                    }
                    func attrs(fontSize: CGFloat) -> [NSAttributedString.Key: Any] {
                        var a: [NSAttributedString.Key: Any] = [
                            .font: Self.font(name: o.fontName, size: fontSize),
                            .foregroundColor: Self.color(o.colorHex),
                            .paragraphStyle: paragraph,
                            .kern: joining ? 0 : o.letterSpacing * Double(fontSize)
                                / max(1, o.fontSize),
                        ]
                        if o.strokeWidth > 0 {
                            a[.strokeColor] = Self.color(o.strokeHex)
                            // Stroke width is % of font size, which already
                            // scales with unit — don't multiply by unit again.
                            a[.strokeWidth] = -o.strokeWidth * 100
                                / max(1, o.fontSize)
                        }
                        if o.shadow {
                            let shadow = NSShadow()
                            shadow.shadowColor = UIColor.black
                                .withAlphaComponent(0.55)
                            let shrink = fontSize
                                / max(1, CGFloat(o.fontSize) * unit)
                            shadow.shadowOffset = CGSize(width: 0,
                                                         height: 4 * unit * shrink)
                            shadow.shadowBlurRadius = 8 * unit * shrink
                            a[.shadow] = shadow
                        }
                        return a
                    }
                    // Shrink to fit instead of clipping long text.
                    let maxWidth = size.width * 0.92
                    let maxHeight = size.height * 0.92
                    var fontSize = CGFloat(o.fontSize) * unit
                    var bounds = CGRect.zero
                    for _ in 0..<8 {
                        bounds = (text as NSString).boundingRect(
                            with: CGSize(width: maxWidth, height: .greatestFiniteMagnitude),
                            options: [.usesLineFragmentOrigin, .usesFontLeading],
                            attributes: attrs(fontSize: fontSize), context: nil)
                        // Floor scales with unit: an absolute 10px floor
                        // stopped preview (unit 0.35) shrinking long
                        // text that export fitted — preview != export.
                        if bounds.height <= maxHeight
                            || fontSize <= 10 * unit { break }
                        fontSize *= max(0.5, maxHeight / bounds.height)
                    }
                    let drawRect = CGRect(x: -bounds.width / 2,
                                          y: -bounds.height / 2,
                                          width: bounds.width,
                                          height: bounds.height)
                    if let bg = o.backgroundHex {
                        Self.color(bg).withAlphaComponent(0.75).setFill()
                        let shrink = fontSize
                            / max(1, CGFloat(o.fontSize) * unit)
                        UIBezierPath(
                            roundedRect: drawRect.insetBy(
                                dx: -18 * unit * shrink,
                                dy: -10 * unit * shrink),
                            cornerRadius: 16 * unit * shrink).fill()
                    }
                    if o.karaoke {
                        // Same font/wrap/layout as normal text: draw
                        // the attributed string with only the spoken
                        // word recolored + underlined, so preview and
                        // export highlight identically. Word timing is
                        // proportional to word length over the caption.
                        let attributed = NSMutableAttributedString(
                            string: text, attributes: attrs(fontSize: fontSize))
                        let words = karaokeWords(in: text)
                        if let index = karaokeWordIndex(
                            elapsed: local, duration: o.duration,
                            words: words.map { $0.word }) {
                            let upper = o.colorHex.uppercased()
                            let highlight = Self.color(
                                upper == "#FFEB3B" || upper == "#FFD54F"
                                    ? "#00E5FF" : "#FFEB3B")
                            attributed.addAttributes([
                                .foregroundColor: highlight,
                                .underlineStyle: NSUnderlineStyle.single.rawValue,
                                .underlineColor: highlight,
                            ], range: words[index].range)
                        }
                        attributed.draw(in: drawRect)
                    } else {
                        (text as NSString).draw(
                            in: drawRect,
                            withAttributes: attrs(fontSize: fontSize))
                    }
                }
            }
        }
        guard let cg = ui.cgImage else { return nil }
        // CIImage(cgImage:) is upright in CI (y-up) space: extent
        // origin is the bitmap's bottom-left. Crop is in UIKit
        // top-left coords, so place bottom-left at
        // (crop.minX, canvas.height - crop.maxY), NO flip.
        // Runs 130-136 disentangled this from a row-inverted
        // selftest pixel() helper (fixed cycle 27b; export
        // orientation top=red confirms the helper now): flip
        // variants mirrored placement and/or apex, no-flip was
        // only ever measured through the inverted helper, and a
        // parallel flip edit (ty=crop.maxY) rode into run 136.
        return CIImage(cgImage: cg)
            .transformed(by: CGAffineTransform(
                translationX: crop.minX,
                y: canvas.height - crop.maxY))
    }

    static func font(name: String, size: CGFloat) -> UIFont {
        switch name {
        case "Bold": return .systemFont(ofSize: size, weight: .bold)
        case "Rounded":
            let base = UIFont.systemFont(ofSize: size, weight: .bold)
            if let d = base.fontDescriptor.withDesign(.rounded) {
                return UIFont(descriptor: d, size: size)
            }
            return base
        case "Serif":
            let base = UIFont.systemFont(ofSize: size, weight: .bold)
            if let d = base.fontDescriptor.withDesign(.serif) {
                return UIFont(descriptor: d, size: size)
            }
            return base
        case "Mono": return .monospacedSystemFont(ofSize: size, weight: .bold)
        case "Italic": return .italicSystemFont(ofSize: size)
        default: return .systemFont(ofSize: size, weight: .heavy)
        }
    }

    // MARK: Full frame
    func frame(project: CapProject, at t: Double, scale: Double = 1,
               mediaURL: (String) -> URL) -> UIImage? {
        let size = project.ratio.size
        let canvas = CGRect(x: 0, y: 0,
                            width: Double(size.w) * scale,
                            height: Double(size.h) * scale)
        sourceCap = max(1080, max(canvas.width, canvas.height))
        var img = CIImage(color: Self.ciColor(project.backgroundHex)).cropped(to: canvas)
        if let (index, local) = project.clipIndex(at: t) {
            let clip = project.clips[index]
            img = clipFrame(clip, local: local, project: project,
                            canvas: canvas, mediaURL: mediaURL)
            // Transition into next clip overlaps the tail of this clip.
            if clip.transition != .none, index + 1 < project.clips.count {
                let remaining = clip.duration - local
                // Same overlap the timeline uses (capped by BOTH
                // clips). Capping only by this clip started the
                // transition before the overlap when the next clip
                // was short, previewed it past its end, then
                // jump-cut mid-transition at the real cut point.
                let td = project.overlap(after: index)
                if td > 0.001, remaining < td {
                    let next = project.clips[index + 1]
                    let nextFrame = clipFrame(next, local: td - remaining,
                                              project: project, canvas: canvas,
                                              mediaURL: mediaURL)
                    img = transitionFrame(from: img, to: nextFrame,
                                          kind: clip.transition,
                                          progress: 1 - remaining / td, canvas: canvas)
                }
            }
        }
        for overlayClip in project.overlayClips {
            let local = t - overlayClip.startTime
            if local >= 0, local < overlayClip.duration {
                let pip = clipFrame(overlayClip, local: local, project: project,
                                    canvas: canvas, isOverlay: true,
                                    mediaURL: mediaURL)
                img = pip.composited(over: img).cropped(to: canvas)
            }
        }
        for overlay in project.overlays {
            if let overlayImg = overlayImage(overlay, at: t, canvas: canvas) {
                img = overlayImg.composited(over: img).cropped(to: canvas)
            }
        }
        guard let cg = context.createCGImage(img, from: canvas) else { return nil }
        return UIImage(cgImage: cg)
    }
}

extension CapRenderer {
    func personCutout(_ img: CIImage, amount: Double,
                      canvas: CGRect) -> CIImage {
        guard amount > 0.001,
              let cg = context.createCGImage(img, from: canvas) else {
            return img
        }
        // Reuse one request (fresh per frame lost Vision's inter-frame
        // smoothing and flickered); lock because preview and export
        // can render concurrently.
        personLock.lock()
        defer { personLock.unlock() }
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        guard (try? handler.perform([personRequest])) != nil,
              let maskBuffer = personRequest.results?.first?.pixelBuffer
        else { return img }
        var mask = CIImage(cvPixelBuffer: maskBuffer)
        mask = mask.transformed(by: CGAffineTransform(
            scaleX: canvas.width / mask.extent.width,
            y: canvas.height / mask.extent.height))
            .clampedToExtent()
            .applyingFilter("CIGaussianBlur",
                            parameters: [kCIInputRadiusKey: 2 * min(canvas.width, canvas.height) / 1080])
            .cropped(to: canvas)
        if amount < 1 {
            // Blend mask toward white (= keep everything) so intensity
            // 0 is identity without ghosting the background back in.
            mask = mask.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: CGFloat(amount), y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: CGFloat(amount), z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: CGFloat(amount), w: 0),
                "inputBiasVector": CIVector(x: CGFloat(1 - amount),
                                            y: CGFloat(1 - amount),
                                            z: CGFloat(1 - amount), w: 0),
            ]).cropped(to: canvas)
        }
        let clear = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0))
            .cropped(to: canvas)
        return img.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: clear, kCIInputMaskImageKey: mask,
        ]).cropped(to: canvas)
    }
}

extension UIImage {
    func fixedOrientation() -> UIImage {
        if imageOrientation == .up { return self }
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { _ in draw(in: CGRect(origin: .zero, size: size)) }
    }
}

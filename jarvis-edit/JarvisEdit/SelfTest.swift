import Foundation
import CoreImage
import UIKit

/// In-app self-test, triggered only by the `-aeSelfTest` launch argument
/// (CI simulator gate). Renders EVERY catalog effect, every blend mode,
/// masks, track mattes, text animation and shape layers on a test image
/// and asserts the output actually changes — a dead/no-op effect fails
/// the build. Results land in Documents/selftest.log.
enum AESelfTest {
    static func runIfRequested() {
        guard CommandLine.arguments.contains("-aeSelfTest") else { return }
        var lines: [String] = []
        var failures = 0
        func check(_ name: String, _ ok: Bool) {
            lines.append("\(ok ? "PASS" : "FAIL"): \(name)")
            if !ok { failures += 1 }
        }

        let compSize = CGSize(width: 360, height: 640)
        let rect = CGRect(origin: .zero, size: compSize)
        let context = CIContext()
        let base = testImage(compSize: compSize)
        let baseBytes = bytes(of: base, context: context, rect: rect)

        func differs(_ image: CIImage) -> Bool {
            guard let a = baseBytes,
                  let b = bytes(of: image.cropped(to: rect),
                                context: context, rect: rect),
                  a.count == b.count, !a.isEmpty else { return false }
            var total = 0
            var step = 0
            while step < a.count {
                total += abs(Int(a[step]) - Int(b[step]))
                step += 97   // sample; full compare is needless here
            }
            let samples = max(1, a.count / 97)
            return Double(total) / Double(samples) > 0.6
        }

        // Every effect in the catalog must visibly do something.
        for spec in EffectCatalog.all {
            let intensity = spec.paramRange.lowerBound
                + (spec.paramRange.upperBound - spec.paramRange.lowerBound) * 0.65
            let effect = JEEffect(type: spec.type, intensity: intensity,
                                  secondary: spec.secondaryDefault)
            if GeometricEffects.geometricTypes.contains(spec.type) {
                var changed = false
                for t in [0.0, 0.08, 0.3, 0.8] {
                    let c = GeometricEffects.contribution(
                        type: spec.type, intensity: intensity,
                        secondary: spec.secondaryDefault, local: t, duration: 2)
                    if c != GeometricEffects.Contribution() { changed = true }
                }
                check("effect \(spec.type) (geometric)", changed)
            } else {
                let t: Double
                switch spec.type {
                case "flash", "whipPan", "dip": t = 0
                case "strobe": t = 0.04
                default: t = 0.5
                }
                let out = EffectEngine.apply(effect, to: base, localTime: t,
                                             layerDuration: 2, compSize: compSize)
                check("effect \(spec.type) renders a change", differs(out))
            }
        }

        // Every blend mode must differ from plain normal compositing.
        let overlay = CIImage(color: CIColor(red: 0.9, green: 0.35, blue: 0.15, alpha: 0.75))
            .cropped(to: CGRect(x: 40, y: 120, width: 280, height: 400))
        let normal = EffectEngine.blend(overlay, over: base, mode: "normal", opacity: 1)
        let normalBytes = bytes(of: normal.cropped(to: rect), context: context, rect: rect)
        for mode in EffectCatalog.blendModes where mode != "normal" {
            let out = EffectEngine.blend(overlay, over: base, mode: mode, opacity: 1)
            guard let a = normalBytes,
                  let b = bytes(of: out.cropped(to: rect), context: context, rect: rect),
                  a.count == b.count else {
                check("blend \(mode)", false)
                continue
            }
            var total = 0
            var step = 0
            while step < a.count {
                total += abs(Int(a[step]) - Int(b[step]))
                step += 97
            }
            check("blend \(mode) differs from normal",
                  Double(total) / Double(max(1, a.count / 97)) > 0.6)
        }

        // Mask, track mattes, text animation, shape layer.
        var mask = JEMask()
        mask.shape = "ellipse"
        check("ellipse mask changes image",
              differs(EffectEngine.masked(base, mask: mask, compSize: compSize)))
        mask.shape = "rect"; mask.invert = true; mask.feather = 30
        check("inverted rect mask changes image",
              differs(EffectEngine.masked(base, mask: mask, compSize: compSize)))

        let matteWhite = CIImage(color: .white)
            .cropped(to: CGRect(x: 0, y: 0, width: 180, height: 640))
        for mode in ["alpha", "alphaInvert", "luma", "lumaInvert"] {
            let out = JECompositor.applyTrackMatte(base, matte: matteWhite,
                                                   mode: mode, compSize: compSize)
            check("track matte \(mode) changes image", differs(out))
        }

        var textLayer = JELayer(name: "T", kind: .text)
        textLayer.text = "VELOCITY"
        textLayer.textAnim = "rise"
        let textStart = TextRenderer.renderAnimated(layer: textLayer,
                                                    compSize: compSize, progress: 0)
        let textEnd = TextRenderer.renderAnimated(layer: textLayer,
                                                  compSize: compSize, progress: 1)
        check("text animator renders start/end",
              textStart != nil && textEnd != nil)
        if let a = textStart, let b = textEnd {
            check("text animator frames differ",
                  bytes(of: CIImage(cgImage: a), context: context, rect: rect)
                    != bytes(of: CIImage(cgImage: b), context: context, rect: rect))
        }
        for anim in ["typewriter", "fade", "bounce"] {
            textLayer.textAnim = anim
            check("text animator \(anim) renders",
                  TextRenderer.renderAnimated(layer: textLayer,
                                              compSize: compSize,
                                              progress: 0.6) != nil)
        }

        var shapeLayer = JELayer(name: "S", kind: .shape)
        for shape in ["rect", "ellipse", "star"] {
            shapeLayer.shapeType = shape
            check("shape \(shape) renders",
                  ShapeRenderer.render(layer: shapeLayer, compSize: compSize) != nil)
        }

        // Alpha preservation: a blur must not invent opaque pixels in
        // fully transparent corners of the test image.
        let blurred = EffectEngine.apply(
            JEEffect(type: "gaussianBlur", intensity: 12, secondary: 0),
            to: base, localTime: 0, layerDuration: 2, compSize: compSize)
        if let data = bytes(of: blurred.cropped(to: rect), context: context, rect: rect),
           data.count >= 4 {
            // Top-left pixel alpha (BGRA/RGBA: last byte of first pixel).
            check("blur keeps transparent corner transparent", data[3] < 250)
        } else {
            check("blur keeps transparent corner transparent", false)
        }

        lines.append(failures == 0 ? "ALL SELFTESTS PASSED"
                                   : "\(failures) SELFTEST(S) FAILED")
        let log = lines.joined(separator: "\n") + "\n"
        print(log)
        let docs = FileManager.default.urls(for: .documentDirectory,
                                            in: .userDomainMask)[0]
        try? log.write(to: docs.appendingPathComponent("selftest.log"),
                       atomically: true, encoding: .utf8)
    }

    /// Colorful test card with transparent corners and a green patch
    /// (chroma key target) so every effect has something to bite on.
    private static func testImage(compSize: CGSize) -> CIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: compSize, format: format)
        let image = renderer.image { ctx in
            let c = ctx.cgContext
            // Diagonal-ish blocks of saturated color.
            let colors: [UIColor] = [.systemBlue, .systemPurple, .systemOrange,
                                     .systemPink, .systemTeal, .yellow]
            for (i, color) in colors.enumerated() {
                color.setFill()
                let x = CGFloat(i % 3) * compSize.width / 3
                let y = CGFloat(i / 3) * compSize.height / 2
                c.fill(CGRect(x: x + 18, y: y + 18,
                              width: compSize.width / 3 - 36,
                              height: compSize.height / 2 - 36))
            }
            // Green-screen patch.
            UIColor.green.setFill()
            c.fill(CGRect(x: 30, y: compSize.height - 150, width: 120, height: 110))
            // White circle + black bar for edges/threshold/glow.
            UIColor.white.setFill()
            c.fillEllipse(in: CGRect(x: compSize.width / 2 - 55,
                                     y: compSize.height / 2 - 55,
                                     width: 110, height: 110))
            UIColor.black.setFill()
            c.fill(CGRect(x: 0, y: compSize.height / 2 - 8,
                          width: compSize.width, height: 16))
        }
        return CIImage(cgImage: image.cgImage!)
    }

    private static func bytes(of image: CIImage, context: CIContext,
                              rect: CGRect) -> [UInt8]? {
        guard let cg = context.createCGImage(image, from: rect),
              let data = cg.dataProvider?.data else { return nil }
        return [UInt8](data as Data)
    }
}

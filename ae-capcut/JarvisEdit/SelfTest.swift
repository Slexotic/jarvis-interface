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

        // Stale-log false pass: a hang/crash must not leave last
        // run's ALL PASSED behind. Marker is the FIRST write,
        // before any rendering that could crash.
        let docs0 = FileManager.default.urls(for: .documentDirectory,
                                             in: .userDomainMask)[0]
        let logURL0 = docs0.appendingPathComponent("selftest.log")
        // Delete first + verify the marker landed: try? writes on a
        // full disk left a stale ALL PASSED satisfying the gate.
        try? FileManager.default.removeItem(at: logURL0)
        do {
            try "SELFTEST RUNNING\n".write(
                to: logURL0, atomically: true, encoding: .utf8)
            let landed = (try? String(contentsOf: logURL0,
                                      encoding: .utf8)) ?? ""
            if !landed.contains("SELFTEST RUNNING") {
                print("SELFTEST LOG UNWRITABLE")
                return
            }
        } catch {
            print("SELFTEST LOG UNWRITABLE: \(error)")
            return
        }
        let compSize = CGSize(width: 360, height: 640)
        let rect = CGRect(origin: .zero, size: compSize)
        // Same options as production compositor/baker.
        let context = CIContext(options: [
            .workingColorSpace: CGColorSpaceCreateDeviceRGB(),
            .cacheIntermediates: false])
        let base = testImage(compSize: compSize)
        let baseBytes = bytes(of: base, context: context, rect: rect)
        check("base image renders", baseBytes != nil && !(baseBytes?.isEmpty ?? true))
        check("catalog types unique",
              Set(EffectCatalog.all.map { $0.type }).count
                  == EffectCatalog.all.count)
        check("blend modes unique + normal present",
              Set(EffectCatalog.blendModes).count
                  == EffectCatalog.blendModes.count
                  && EffectCatalog.blendModes.contains("normal"))
        check("blend modes exactly 19", EffectCatalog.blendModes.count == 19)
        check("alphaRestore kernel compiled",
              EffectEngine.alphaRestoreAvailable)

        func diffMetric(_ image: CIImage) -> Double {
            guard let a = baseBytes,
                  let b = bytes(of: image.cropped(to: rect),
                                context: context, rect: rect),
                  a.count == b.count, !a.isEmpty else { return -1 }
            var total = 0
            var step = 0
            while step < a.count {
                total += abs(Int(a[step]) - Int(b[step]))
                step += 97   // sample; full compare is needless here
            }
            let samples = max(1, a.count / 97)
            return Double(total) / Double(samples)
        }
        func differs(_ image: CIImage) -> Bool { diffMetric(image) > 0.6 }
        // Edge-local effects (unsharp/sharpen) only change a thin
        // halo at edges; on the flat-block base their whole-frame
        // MEAN diff is diluted below 0.6 even when the halo is
        // strong (unsharp measured mean 0.22 at amount 1.3).
        // Peak per-pixel diff is the honest metric for them.
        func peakDiffMetric(_ image: CIImage) -> Int {
            guard let a = baseBytes,
                  let b = bytes(of: image.cropped(to: rect),
                                context: context, rect: rect),
                  a.count == b.count, !a.isEmpty else { return -1 }
            var peak = 0
            for i in 0..<a.count {
                let d = abs(Int(a[i]) - Int(b[i]))
                if d > peak { peak = d }
            }
            return peak
        }

        // Identity checks must prove the render succeeded:
        // !differs also passes when bytes() fails outright.
        func sameAsBase(_ image: CIImage) -> Bool {
            guard let a = baseBytes, !a.isEmpty,
                  let b = bytes(of: image.cropped(to: rect),
                                context: context, rect: rect),
                  a.count == b.count else { return false }
            var total = 0
            var step = 0
            while step < a.count {
                total += abs(Int(a[step]) - Int(b[step]))
                step += 97
            }
            return Double(total) / Double(max(1, a.count / 97)) <= 0.6
        }

        // Every effect in the catalog must visibly do something.
        for spec in EffectCatalog.all {
            let intensity = spec.paramRange.lowerBound
                + (spec.paramRange.upperBound - spec.paramRange.lowerBound) * 0.65
            let effect = JEEffect(type: spec.type, intensity: intensity,
                                  secondary: spec.secondaryDefault)
            if spec.type == "lutFile" {
                // Needs an imported .cube file; identity without one is
                // correct, verified separately below.
                check("effect lutFile identity without file",
                      sameAsBase(EffectEngine.apply(effect, to: base,
                                                  localTime: 0.5,
                                                  layerDuration: 2,
                                                  compSize: compSize)))
            } else if GeometricEffects.geometricTypes.contains(spec.type) {
                // Render through the compositor wiring, not just the
                // contribution struct: a dropped extraScale/offset
                // in transformed() must fail here.
                var changed = false
                for t in [0.0, 0.08, 0.3, 0.8] {
                    let c = GeometricEffects.contribution(
                        type: spec.type, intensity: intensity,
                        secondary: spec.secondaryDefault, local: t, duration: 2)
                    var tr = JETransform()
                    tr.positionX = Double(compSize.width) / 2
                    tr.positionY = Double(compSize.height) / 2
                    tr.rotation = c.rotation
                    let rendered = JECompositor.transformed(
                        base, transform: tr, compSize: compSize,
                        extraScale: c.extraScale,
                        offset: CGPoint(x: CGFloat(c.offsetX), y: CGFloat(c.offsetY)),
                        compSized: true)
                    let faded = EffectEngine.blend(
                        rendered, over: CIImage(color: .black).cropped(to: rect),
                        mode: "normal", opacity: c.opacity)
                    // Compare against identity-transformed base over
                    // black, so fade/offset/scale all register.
                    var itr = JETransform()
                    itr.positionX = Double(compSize.width) / 2
                    itr.positionY = Double(compSize.height) / 2
                    let identity = EffectEngine.blend(
                        JECompositor.transformed(
                            base, transform: itr,
                            compSize: compSize, extraScale: 1,
                            offset: .zero, compSized: true),
                        over: CIImage(color: .black).cropped(to: rect),
                        mode: "normal", opacity: 1)
                    if let a = bytes(of: identity.cropped(to: rect),
                                     context: context, rect: rect),
                       let b = bytes(of: faded.cropped(to: rect),
                                     context: context, rect: rect),
                       a.count == b.count {
                        var total = 0; var step = 0
                        while step < a.count {
                            total += abs(Int(a[step]) - Int(b[step]))
                            step += 97
                        }
                        if Double(total) / Double(max(1, a.count / 97)) > 0.6 {
                            changed = true
                        }
                    }
                }
                check("effect \(spec.type) (geometric renders)", changed)
            } else {
                let t: Double
                switch spec.type {
                case "flash", "whipPan", "dip": t = 0
                case "strobe": t = 0.04
                default: t = 0.5
                }
                let out = EffectEngine.apply(effect, to: base, localTime: t,
                                             layerDuration: 2, compSize: compSize)
                // Measured value in the name: a FAIL must say how
                // close it was, not just that it failed.
                let metric = diffMetric(out)
                if spec.type == "unsharp" || spec.type == "sharpen" {
                    let peak = peakDiffMetric(out)
                    check("effect \(spec.type) renders a change (diff \(String(format: "%.2f", metric)) peak \(peak))",
                          peak > 12 && metric > 0.05)
                } else {
                    check("effect \(spec.type) renders a change (diff \(String(format: "%.2f", metric)))",
                          metric > 0.6)
                }
            }
        }

        // Zero-amount identity (the class that hid the Find Edges
        // black-silhouette bug): amount effects at 0 must not
        // change the image.
        for type in ["gaussianBlur", "invert", "tint", "sepia",
                     "vignette", "letterbox", "fill", "findEdges"] {
            let spec = EffectCatalog.spec(type)
            check("effect \(type) in catalog", spec != nil)
            check("effect \(type) zero is identity",
                  sameAsBase(EffectEngine.apply(
                      JEEffect(type: type, intensity: 0,
                               secondary: spec?.secondaryDefault ?? 0),
                      to: base, localTime: 0.5, layerDuration: 2,
                      compSize: compSize)))
        }
        // Identity-endpoint table (cycle 1211): every skip-switch /
        // guard identity endpoint must return the input unchanged.
        // Catches posterize-0/kaleidoscope-1 class regressions.
        let identityTable: [(String, Double, Double, Double)] = [
            ("curves",0,0,0.5), ("fill",0,265,0.5), ("ccLens",0,520,0.5),
            ("fisheye",0,560,0.5), ("choker",0,0,0.5), ("deepGlow",0,45,0.5),
            ("sharpen",0,0,0.5), ("glow",0,30,0.5), ("rgbSplit",0,0,0.5),
            ("grain",0,0,0.5), ("exposure",0,0,0.5), ("vibrance",0,0,0.5),
            ("blackWhite",0,0,0.5), ("directionalBlur",0,0,0.5),
            ("zoomBlur",0,0,0.5), ("bokehBlur",0,0,0.5), ("unsharp",0,8,0.5),
            ("twirl",0,420,0.5), ("bulge",0,420,0.5), ("oldFilm",0,0,0.5),
            ("tilt3d",0,0,0.5), ("levels",0,1,0.5), ("posterize",0,0,0.5),
            ("mosaic",1,0,0.5), ("kaleidoscope",1,0,0.5),
            ("brightnessContrast",0,100,0.5), ("hueSaturation",0,100,0.5),
            ("temperature",6500,0,0.5),
            ("flash",0,0.25,0), ("lightLeak",0,28,0.5),
            ("turbulentDisplace",0,10,0.5), ("waveWarp",0,160,0.5),
            ("lutPreset",0,0,0.5), ("lutFile",0,0,0.5),
            ("strobe",10,0,0.06), ("whipPan",0,0.3,0),
        ]
        for (type, i, sec, t) in identityTable {
            check("effect \(type) in catalog", EffectCatalog.spec(type) != nil)
            check("effect \(type) identity endpoint", sameAsBase(EffectEngine.apply(
                JEEffect(type: type, intensity: i, secondary: sec),
                to: base, localTime: t, layerDuration: 2, compSize: compSize)))
        }
        for type in ["shake","wiggle","zoomPunch","slideIn","spinIn","bounce"] {
            check("geometric \(type) zero is identity",
                  GeometricEffects.contribution(type: type, intensity: 0,
                      secondary: 0.35, local: 0.3, duration: 2)
                      == GeometricEffects.Contribution())
        }
        check("geometric fadeInOut mid-layer opacity 1",
              GeometricEffects.contribution(type: "fadeInOut", intensity: 0.3,
                  secondary: 0, local: 1, duration: 2).opacity == 1)
        // Transition effects identity outside the layer range and
        // at NaN time (dip past end was a full veil).
        for type in ["dip", "flash", "whipPan"] {
            check("effect \(type) in catalog",
                  EffectCatalog.spec(type) != nil)
            check("effect \(type) past end is identity",
                  sameAsBase(EffectEngine.apply(
                      JEEffect(type: type, intensity: 80, secondary: 0.3),
                      to: base, localTime: 5, layerDuration: 2,
                      compSize: compSize)))
            check("effect \(type) NaN time is identity",
                  sameAsBase(EffectEngine.apply(
                      JEEffect(type: type, intensity: 80, secondary: 0.3),
                      to: base, localTime: .nan, layerDuration: 2,
                      compSize: compSize)))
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
        if let a = textStart, let b = textEnd,
           let ba = bytes(of: CIImage(cgImage: a), context: context, rect: rect),
           let bb = bytes(of: CIImage(cgImage: b), context: context, rect: rect) {
            check("text animator frames differ", ba != bb)
        } else {
            check("text animator frames differ", false)
        }
        // Non-nil CGImage can be fully transparent: count alpha.
        func hasVisiblePixels(_ img: CGImage?) -> Bool {
            guard let img,
                  let data = bytes(of: CIImage(cgImage: img),
                                   context: context, rect: rect)
            else { return false }
            var i = 3
            while i < data.count {
                if data[i] > 10 { return true }
                i += 4 * 37
            }
            return false
        }
        for anim in ["typewriter", "fade", "bounce"] {
            textLayer.textAnim = anim
            check("text animator \(anim) renders visible",
                  hasVisiblePixels(TextRenderer.renderAnimated(
                      layer: textLayer, compSize: compSize, progress: 0.6)))
        }

        var shapeLayer = JELayer(name: "S", kind: .shape)
        for shape in ["rect", "ellipse", "star"] {
            shapeLayer.shapeType = shape
            check("shape \(shape) renders visible",
                  hasVisiblePixels(ShapeRenderer.render(
                      layer: shapeLayer, compSize: compSize)))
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

        // Deep Glow / Flash must not paint opaque boxes in transparent
        // corners (alpha-math family fixed cycles 116+).
        for (name, fx, t) in [("flash", JEEffect(type: "flash", intensity: 80, secondary: 0.4), 0.0),
                              ("dip", JEEffect(type: "dip", intensity: 0.4, secondary: 0), 0.0)] {
            let out = EffectEngine.apply(fx, to: base, localTime: t,
                                         layerDuration: 2, compSize: compSize)
            if let data = bytes(of: out.cropped(to: rect),
                                context: context, rect: rect), data.count >= 4 {
                check("\(name) keeps transparent corner clear", data[0] < 8 && data[1] < 8 && data[2] < 8 && data[3] < 8)
            } else {
                check("\(name) keeps transparent corner transparent", false)
            }
        }
        // Deep Glow halo legitimately spreads into transparent
        // surroundings (that is the effect), so the full-frame test
        // card's corner 18px from a bright block is the wrong probe
        // (and intensity 80 was outside its 0...2 catalog range).
        // Probe far from a small centered patch instead: no opaque
        // box, halo decayed to ~clear at the corner.
        // Comp-extent image (like a text/PNG layer) with only a
        // small bright patch: an opaque-box bug would fill the
        // corner, a real halo decays before reaching it.
        let glowPatch = CIImage(color: CIColor(red: 1, green: 1, blue: 1, alpha: 1))
            .cropped(to: CGRect(x: 150, y: 290, width: 60, height: 60))
            .composited(over: CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0))
                .cropped(to: rect))
        let glowOut = EffectEngine.apply(
            JEEffect(type: "deepGlow", intensity: 1.2, secondary: 45),
            to: glowPatch, localTime: 0.5, layerDuration: 2, compSize: compSize)
        if let data = bytes(of: glowOut.cropped(to: rect),
                            context: context, rect: rect), data.count >= 4 {
            check("deepGlow keeps transparent corner clear (got \(data[0]),\(data[1]),\(data[2]),\(data[3]))",
                  data[0] < 8 && data[1] < 8 && data[2] < 8 && data[3] < 8)
        } else {
            check("deepGlow keeps transparent corner clear", false)
        }
        // Premultiplied-leak family: color effects must not paint RGB
        // into transparent corners (invert/brightness/B&W boxes).
        for (name, fx) in [("invert", JEEffect(type: "invert", intensity: 100, secondary: 0)),
                           ("invertPartial", JEEffect(type: "invert", intensity: 50, secondary: 0)),
                           ("brightness", JEEffect(type: "brightnessContrast", intensity: 80, secondary: 120)),
                           ("blackWhite", JEEffect(type: "blackWhite", intensity: 100, secondary: 0)),
                           ("threshold", JEEffect(type: "threshold", intensity: 50, secondary: 0)),
                           ("temperature", JEEffect(type: "temperature", intensity: 4000, secondary: 0))] {
            let out = EffectEngine.apply(fx, to: base, localTime: 0.5,
                                         layerDuration: 2, compSize: compSize)
            if let data = bytes(of: out.cropped(to: rect),
                                context: context, rect: rect), data.count >= 4 {
                check("\(name) keeps transparent corner clear",
                      data[0] < 8 && data[1] < 8 && data[2] < 8 && data[3] < 8)
            } else {
                check("\(name) keeps transparent corner clear", false)
            }
        }
        // Identity / no-op guards: unknown effects and zero opacity must
        // leave the image alone, never crash or paint.
        check("unknown effect is identity", sameAsBase(EffectEngine.apply(
            JEEffect(type: "noSuchEffect", intensity: 50, secondary: 50),
            to: base, localTime: 0.5, layerDuration: 2, compSize: compSize)))
        check("blend opacity 0 is identity", sameAsBase(EffectEngine.blend(
            overlay, over: base, mode: "screen", opacity: 0)))
        // Non-finite chroma inputs must not trap in Int() quantization.
        let chromaOut = EffectEngine.apply(
            JEEffect(type: "chromaKey", intensity: .nan, secondary: .infinity),
            to: base, localTime: 0.5, layerDuration: 2, compSize: compSize)
        // Render it: a lazy CIImage alone can't trap.
        check("chromaKey non-finite inputs safe",
              bytes(of: chromaOut.cropped(to: rect),
                    context: context, rect: rect) != nil)
        var expandMask = JEMask()
        expandMask.shape = "rect"; expandMask.expansion = 24; expandMask.feather = 0
        check("mask expansion changes image",
              differs(EffectEngine.masked(base, mask: expandMask, compSize: compSize)))
        check("catalog has exactly 56 effects", EffectCatalog.all.count == 56)
        // Type-string pin: saved projects persist these strings; a
        // consistent rename must fail here consciously, not silently
        // break old projects (cycle 1211).
        check("catalog type set pinned",
              Set(EffectCatalog.all.map { $0.type }) == [
                "gaussianBlur","sharpen","glow","brightnessContrast","hueSaturation",
                "tint","rgbSplit","vignette","grain","flash","shake","zoomPunch",
                "directionalBlur","twirl","dropShadow","curves","levels","sepia",
                "invert","posterize","mosaic","slideIn","spinIn","fadeInOut",
                "chromaKey","bulge","zoomBlur","bokehBlur","unsharp","deepGlow",
                "blackWhite","vibrance","exposure","temperature","lutPreset",
                "lutFile","threshold","findEdges","kaleidoscope","mirrorTile",
                "ccLens","fisheye","turbulentDisplace","waveWarp","tilt3d",
                "lumaKey","choker","fill","letterbox","lightLeak","oldFilm",
                "dip","whipPan","strobe","wiggle","bounce"])
        check("geometric type set pinned", GeometricEffects.geometricTypes == [
            "shake","wiggle","zoomPunch","slideIn","spinIn","fadeInOut","bounce"])
        check("lutFile without file is identity", sameAsBase(EffectEngine.apply(
            JEEffect(type: "lutFile", intensity: 100, secondary: 0),
            to: base, localTime: 0.5, layerDuration: 2, compSize: compSize)))
        var secondMask = JEMask()
        secondMask.shape = "rect"; secondMask.x = 0.4; secondMask.feather = 10
        let doubleMasked = EffectEngine.masked(
            EffectEngine.masked(base, mask: mask, compSize: compSize),
            mask: secondMask, compSize: compSize)
        check("stacked masks change image", differs(doubleMasked))
        for shape in ["triangle", "diamond"] {
            var poly = JEMask()
            poly.shape = shape; poly.feather = 0
            check("\(shape) mask changes image",
                  differs(EffectEngine.masked(base, mask: poly, compSize: compSize)))
        }

        // Real .cube file LUT: write a swap-R/B cube into Media, render
        // it, and verify alpha corners stay transparent (CIColorCube
        // forces alpha=1; the engine must re-mask).
        let mediaDir = docs0.appendingPathComponent("Media", isDirectory: true)
        try? FileManager.default.createDirectory(at: mediaDir,
                                                 withIntermediateDirectories: true)
        var cubeText = "LUT_3D_SIZE 2\n"
        for b in [0.0, 1.0] { for g in [0.0, 1.0] { for r in [0.0, 1.0] {
            cubeText += "\(b) \(g) \(r)\n"
        } } }
        // UUID name: a fixed name could clobber a user LUT that a
        // crafted project references as selftest.cube.
        let cubeName = "selftest-\(UUID().uuidString).cube"
        try? cubeText.write(to: mediaDir.appendingPathComponent(cubeName),
                            atomically: true, encoding: .utf8)
        var lutFx = JEEffect(type: "lutFile", intensity: 100, secondary: 0)
        lutFx.fileName = cubeName
        let lutOut = EffectEngine.apply(lutFx, to: base, localTime: 0.5,
                                        layerDuration: 2, compSize: compSize)
        check("lutFile renders a change", differs(lutOut))
        if let data = bytes(of: lutOut.cropped(to: rect),
                            context: context, rect: rect), data.count >= 4 {
            check("lutFile keeps transparent corner transparent", data[3] < 40)
        } else {
            check("lutFile keeps transparent corner transparent", false)
        }
        let presetOut = EffectEngine.apply(
            JEEffect(type: "lutPreset", intensity: 100, secondary: 1),
            to: base, localTime: 0.5, layerDuration: 2, compSize: compSize)
        if let data = bytes(of: presetOut.cropped(to: rect),
                            context: context, rect: rect), data.count >= 4 {
            check("lutPreset keeps transparent corner transparent", data[3] < 40)
        } else {
            check("lutPreset keeps transparent corner transparent", false)
        }

        try? FileManager.default.removeItem(
            at: mediaDir.appendingPathComponent(cubeName))

        var penMask = JEMask()
        penMask.shape = "pen"; penMask.feather = 0
        penMask.points = [MaskPoint(x: 0.5, y: 0.1),
                          MaskPoint(x: 0.9, y: 0.9),
                          MaskPoint(x: 0.1, y: 0.9)]
        check("pen mask changes image",
              differs(EffectEngine.masked(base, mask: penMask,
                                         compSize: compSize)))
        penMask.points = [MaskPoint(x: 0.5, y: 0.5)]
        check("pen mask under 3 points is identity",
              sameAsBase(EffectEngine.masked(base, mask: penMask,
                                          compSize: compSize)))

        // All LUT presets render a change (not just preset 1 alpha).
        for preset in 0...3 {
            let out = EffectEngine.apply(
                JEEffect(type: "lutPreset", intensity: 100,
                         secondary: Double(preset)),
                to: base, localTime: 0.5, layerDuration: 2, compSize: compSize)
            check("lutPreset \(preset) renders a change", differs(out))
        }
        // Text animator alignment + shadow actually move/paint pixels.
        var alignLayer = JELayer(name: "A", kind: .text)
        alignLayer.text = "AE"
        alignLayer.textAnim = "rise"
        alignLayer.textAlignment = "left"
        let leftImg = TextRenderer.renderAnimated(
            layer: alignLayer, compSize: compSize, progress: 1)
        alignLayer.textAlignment = "right"
        let rightImg = TextRenderer.renderAnimated(
            layer: alignLayer, compSize: compSize, progress: 1)
        if let l = leftImg, let r = rightImg,
           let bl = bytes(of: CIImage(cgImage: l), context: context, rect: rect),
           let br = bytes(of: CIImage(cgImage: r), context: context,
                          rect: rect) {
            check("text animator alignment moves text", bl != br)
        } else {
            check("text animator alignment moves text", false)
        }
        alignLayer.textAlignment = "center"
        alignLayer.textShadow = false
        let noShadow = TextRenderer.renderAnimated(
            layer: alignLayer, compSize: compSize, progress: 1)
        alignLayer.textShadow = true
        let shadow = TextRenderer.renderAnimated(
            layer: alignLayer, compSize: compSize, progress: 1)
        if let a = noShadow, let b = shadow,
           let ba = bytes(of: CIImage(cgImage: a), context: context, rect: rect),
           let bb = bytes(of: CIImage(cgImage: b), context: context,
                          rect: rect) {
            check("text animator shadow paints", ba != bb)
        } else {
            check("text animator shadow paints", false)
        }

        // Partial-alpha regression (cycle 147): color effects must not
        // square alpha (128 -> 64), chroma must not invent opaque
        // black, letterbox/strobe must respect layer alpha.
        let halfRed = CIImage(color: CIColor(red: 1, green: 0, blue: 0, alpha: 0.5))
            .cropped(to: rect)
        func centerAlpha(_ image: CIImage) -> Int {
            guard let data = bytes(of: image.cropped(to: rect),
                                   context: context, rect: rect),
                  data.count >= 4 else { return -1 }
            let stride = data.count / Int(compSize.height)
            let idx = Int(compSize.height / 2) * stride
                + Int(compSize.width / 2) * 4 + 3
            return idx < data.count ? Int(data[idx]) : -1
        }
        let brightHalf = EffectEngine.apply(
            JEEffect(type: "brightnessContrast", intensity: 20, secondary: 100),
            to: halfRed, localTime: 0.5, layerDuration: 2, compSize: compSize)
        check("brightness keeps partial alpha ~128 (got \(centerAlpha(brightHalf)))",
              abs(centerAlpha(brightHalf) - 128) <= 24)
        let chromaHalf = EffectEngine.apply(
            JEEffect(type: "chromaKey", intensity: 30, secondary: 120),
            to: halfRed, localTime: 0.5, layerDuration: 2, compSize: compSize)
        check("chroma keeps partial alpha ~128 (got \(centerAlpha(chromaHalf)))",
              abs(centerAlpha(chromaHalf) - 128) <= 24)
        let strobeHalf = EffectEngine.apply(
            JEEffect(type: "strobe", intensity: 10, secondary: 80),
            to: halfRed, localTime: 0.06, layerDuration: 2, compSize: compSize)
        check("strobe keeps partial alpha ~128",
              abs(centerAlpha(strobeHalf) - 128) <= 24)
        let letterboxed = EffectEngine.apply(
            JEEffect(type: "letterbox", intensity: 12, secondary: 0),
            to: base, localTime: 0.5, layerDuration: 2, compSize: compSize)
        if let data = bytes(of: letterboxed.cropped(to: rect),
                            context: context, rect: rect), data.count >= 4 {
            check("letterbox keeps transparent corner clear",
                  data[0] < 8 && data[1] < 8 && data[2] < 8 && data[3] < 8)
        } else {
            check("letterbox keeps transparent corner clear", false)
        }

        // Exact-value checks: invert of solid red is cyan at full
        // alpha; half-opacity white over black is mid-grey.
        func centerPixel(_ image: CIImage) -> [Int] {
            guard let data = bytes(of: image.cropped(to: rect),
                                   context: context, rect: rect),
                  data.count >= 4 else { return [-1, -1, -1, -1] }
            let stride = data.count / Int(compSize.height)
            let idx = Int(compSize.height / 2) * stride
                + Int(compSize.width / 2) * 4
            guard idx + 3 < data.count else { return [-1, -1, -1, -1] }
            return [Int(data[idx]), Int(data[idx + 1]),
                    Int(data[idx + 2]), Int(data[idx + 3])]
        }
        let solidRed = CIImage(color: CIColor(red: 1, green: 0, blue: 0, alpha: 1))
            .cropped(to: rect)
        let inverted = EffectEngine.apply(
            JEEffect(type: "invert", intensity: 100, secondary: 0),
            to: solidRed, localTime: 0.5, layerDuration: 2, compSize: compSize)
        let inv = centerPixel(inverted)
        // Channel order may be RGBA or BGRA; cyan has one low channel
        // (red), two high, alpha full either way.
        check("invert red exact-ish cyan",
              inv[3] > 240 && inv.filter { $0 > 200 }.count >= 3
                && inv.filter { $0 < 60 }.count == 1)
        let black = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 1))
            .cropped(to: rect)
        let white = CIImage(color: CIColor(red: 1, green: 1, blue: 1, alpha: 1))
            .cropped(to: rect)
        let halfBlend = EffectEngine.blend(white, over: black,
                                           mode: "normal", opacity: 0.5)
        let hb = centerPixel(halfBlend)
        // Gamma-space compositing: half-opacity white over black
        // is ~128. (Got 64 when blend scaled RGB+alpha in
        // CIColorMatrix, squaring opacity — aecap94.)
        check("half-opacity blend mid-grey (got \(hb))",
              hb[3] > 240 && hb[0] > 90 && hb[0] < 175
                && abs(hb[0] - hb[1]) <= 12 && abs(hb[1] - hb[2]) <= 12)

        // Inverted matte smaller than comp: base must show outside it.
        let smallMatte = CIImage(color: .white)
            .cropped(to: CGRect(x: 90, y: 160, width: 180, height: 320))
        let invMatte = JECompositor.applyTrackMatte(
            solidRed, matte: smallMatte, mode: "alphaInvert",
            compSize: compSize)
        if let data = bytes(of: invMatte.cropped(to: rect),
                            context: context, rect: rect), data.count >= 4 {
            check("alphaInvert shows base outside matte", data[3] > 200)
        } else {
            check("alphaInvert shows base outside matte", false)
        }
        let invLuma = JECompositor.applyTrackMatte(
            solidRed, matte: smallMatte, mode: "lumaInvert",
            compSize: compSize)
        if let data = bytes(of: invLuma.cropped(to: rect),
                            context: context, rect: rect), data.count >= 4 {
            check("lumaInvert shows base outside matte", data[3] > 200)
        } else {
            check("lumaInvert shows base outside matte", false)
        }

        // RGB Split at offset 0 on semi-transparent solid = identity
        // alpha (was 1-(1-a)^3 dark fringe on text/PNG edges).
        let semi = CIImage(color: CIColor(red: 0.8, green: 0.4, blue: 0.2, alpha: 0.5))
            .cropped(to: rect)
        let splitOut = EffectEngine.apply(
            JEEffect(type: "rgbSplit", intensity: 0, secondary: 0),
            to: semi, localTime: 0.5, layerDuration: 2, compSize: compSize)
        if let data = bytes(of: splitOut.cropped(to: rect),
                            context: context, rect: rect), data.count >= 4 {
            check("rgbSplit preserves semi alpha", abs(Int(data[3]) - 128) <= 12)
        } else {
            check("rgbSplit preserves semi alpha", false)
        }
        // Choker grow expands past the layer extent (image layers).
        let inset = CIImage(color: CIColor(red: 1, green: 0, blue: 0, alpha: 1))
            .cropped(to: CGRect(x: 100, y: 200, width: 160, height: 240))
        let choked = EffectEngine.apply(
            JEEffect(type: "choker", intensity: 20, secondary: 0),
            to: inset, localTime: 0.5, layerDuration: 2, compSize: compSize)
        // Sample 10px left of the rect (x=90, mid-height): alpha > 0.
        let probe = CGRect(x: 88, y: 318, width: 4, height: 4)
        if let data = bytes(of: choked.cropped(to: probe),
                            context: context, rect: probe), data.count >= 4 {
            check("choker grow past extent", data[3] > 40)
        } else {
            check("choker grow past extent", false)
        }

        // Choker shrink on a full-frame opaque layer must bite at
        // the frame edge (clamped alpha made it a no-op there).
        let shrunk = EffectEngine.apply(
            JEEffect(type: "choker", intensity: -20, secondary: 0),
            to: CIImage(color: CIColor(red: 1, green: 0, blue: 0, alpha: 1))
                .cropped(to: rect),
            localTime: 0.5, layerDuration: 2, compSize: compSize)
        let corner = CGRect(x: 0, y: 0, width: 4, height: 4)
        if let data = bytes(of: shrunk.cropped(to: corner),
                            context: context, rect: corner), data.count >= 4 {
            check("choker shrink bites frame edge", data[3] < 40)
        } else {
            check("choker shrink bites frame edge", false)
        }

        check("selftest check count pinned", lines.count >= 150)
        lines.append(failures == 0 ? "ALL SELFTESTS PASSED"
                                   : "\(failures) SELFTEST(S) FAILED")
        let log = lines.joined(separator: "\n") + "\n"
        print(log)
        let docs = FileManager.default.urls(for: .documentDirectory,
                                            in: .userDomainMask)[0]
        do {
            try log.write(to: docs.appendingPathComponent("selftest.log"),
                          atomically: true, encoding: .utf8)
        } catch {
            // Gate greps the file; a failed final write must not
            // leave the RUNNING marker looking like a hang only —
            // say so on stdout for the CI log.
            print("SELFTEST LOG WRITE FAILED: \(error)")
        }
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
        if let cg = image.cgImage { return CIImage(cgImage: cg) }
        return CIImage(color: .red).cropped(to: CGRect(origin: .zero, size: compSize))
    }

    private static func bytes(of image: CIImage, context: CIContext,
                              rect: CGRect) -> [UInt8]? {
        // Render into a fixed RGBA8 bitmap. Raw CGImage dataProvider
        // bytes vary in row padding/format between the UIGraphics
        // base image and CoreImage outputs, so count mismatch made
        // every differs() check fail (69 selftest failures, run
        // 51838842941) while identity checks passed only when the
        // input image was returned untouched.
        let w = Int(rect.width.rounded()), h = Int(rect.height.rounded())
        guard w > 0, h > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: w * h * 4)
        buffer.withUnsafeMutableBytes { ptr in
            guard let base = ptr.baseAddress else { return }
            context.render(image, toBitmap: base, rowBytes: w * 4,
                           bounds: rect, format: .RGBA8,
                           colorSpace: CGColorSpaceCreateDeviceRGB())
        }
        return buffer
    }
}

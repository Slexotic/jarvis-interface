import Foundation
import CoreImage
import UIKit

/// Original CoreImage implementations of the familiar effect set.
enum EffectEngine {

    /// Drop every dictionary cache (memory warning). NSCache-based
    /// text/shape caches purge themselves; these don't.
    static func purgeCaches() {
        cubeLock.lock(); cubeCache.removeAll(); cubeLock.unlock()
        lutFileCacheLock.lock()
        lutFileCache.removeAll(); lutPresetCache.removeAll()
        lutFailCache.removeAll(); lutStampCache.removeAll()
        lutFileCacheLock.unlock()
        polyMaskLock.lock()
        polyMaskCache.removeAll(); polyMaskOrder.removeAll()
        polyMaskBytes.removeAll()
        polyMaskLock.unlock()
    }

    static func apply(_ effect: JEEffect, to image: CIImage, localTime: Double,
                      layerDuration: Double, compSize: CGSize) -> CIImage {
        // Hostile/NaN time or size must no-op, not blow out or vanish
        // the layer (max(0, NaN) is NaN, so downstream clamps fail).
        guard compSize.width.isFinite, compSize.height.isFinite,
              compSize.width > 0, compSize.height > 0,
              compSize.width <= 8192, compSize.height <= 8192,
              // Area cap too: 8192x8192 passes per-side guards and
              // pins a 256MB bitmap (sanitize caps comps at 8.3MP).
              compSize.width * compSize.height <= 16_777_216
        else { return image }
        // Hostile time no-ops (comment promised, code clamped to
        // layer start = max-strength flash/dip/whip).
        guard localTime.isFinite, layerDuration.isFinite
        else { return image }
        let cap = 3600.0
        let rawLocal = localTime
        let localTime = min(max(localTime, 0), cap)
        // Defence in depth: callers pass evaluatedEffect output, but
        // NaN params into filter inputs render garbage/black.
        var effect = effect
        // Magnitude bound too: huge finite params (1e308) passed
        // finiteness and made infinite extents / giant allocations.
        // Clamp to catalog ranges, not just magnitude: blur radius
        // 10000 / kaleidoscope count 10000 are hang-sized work.
        if let spec = EffectCatalog.spec(effect.type) {
            effect.intensity = effect.intensity.isFinite
                ? min(max(effect.intensity, spec.paramRange.lowerBound),
                      spec.paramRange.upperBound)
                : spec.paramDefault
            effect.secondary = effect.secondary.isFinite
                ? min(max(effect.secondary, spec.secondaryRange.lowerBound),
                      spec.secondaryRange.upperBound)
                : spec.secondaryDefault
        } else {
            effect.intensity = effect.intensity.isFinite
                ? min(max(effect.intensity, -1000), 1000) : 0
            effect.secondary = effect.secondary.isFinite
                ? min(max(effect.secondary, -1000), 1000) : 0
        }
        let layerDuration = min(max(layerDuration, 0), cap)
        // Transition effects are identity outside the layer range
        // (dip past end was a full veil; flash/whip before start
        // rendered at maximum).
        let outsideRange = rawLocal < 0 || rawLocal > layerDuration
        // Identity skip: default/zeroed effects must not run
        // full-frame filter chains every frame.
        switch effect.type {
        case "curves", "invert", "fill", "ccLens", "fisheye",
             "choker", "deepGlow":
            if effect.intensity == 0 { return image }
        case "tilt3d", "dropShadow":
            // Drop Shadow 0/0 still darkened semi-transparent
            // layers (silhouette under the layer).
            if effect.intensity == 0 && effect.secondary == 0 { return image }
        case "levels":
            if effect.intensity == 0 && effect.secondary == 1 { return image }
        case "posterize":
            // <1.5 rounds to <2 levels: identity, not harshest
            // 2-level pop at 0.51 (cycle 1229).
            if effect.intensity < 1.5 { return image }
        case "mosaic":
            if effect.intensity <= 1 { return image }
        case "kaleidoscope":
            if effect.intensity < 1.5 { return image }
        case "brightnessContrast":
            if effect.intensity == 0 && effect.secondary == 100 { return image }
        case "hueSaturation":
            if effect.intensity == 0 && effect.secondary == 100 { return image }
        case "temperature":
            if effect.intensity == 6500 { return image }
        case "gaussianBlur", "sharpen", "glow", "tint", "rgbSplit",
             "vignette", "grain", "sepia", "exposure", "vibrance",
             "blackWhite", "directionalBlur", "zoomBlur",
             "bokehBlur", "unsharp", "twirl", "bulge", "oldFilm":
            if effect.intensity == 0 { return image }
        default: break
        }
        let extent = image.extent
        switch effect.type {
        case "gaussianBlur":
            return filtered("CIGaussianBlur", filtered("CIAffineClamp", image, [:]),
                            ["inputRadius": effect.intensity]).cropped(to: extent)
        case "sharpen":
            return alphaPreserving(filtered("CISharpenLuminance",
                filtered("CIAffineClamp", image, [:]),
                ["inputSharpness": effect.intensity]).cropped(to: extent),
                over: image)
        case "glow":
            return filtered("CIBloom", filtered("CIAffineClamp", image, [:]),
                            ["inputIntensity": effect.intensity,
                             "inputRadius": effect.secondary]).cropped(to: extent)
        case "brightnessContrast":
            return alphaPreserving(filtered("CIColorControls", image,
                            ["inputBrightness": effect.intensity / 200,
                             "inputContrast": effect.secondary / 100,
                             "inputSaturation": 1.0]), over: image)
        case "hueSaturation":
            let hue = filtered("CIHueAdjust", image,
                               ["inputAngle": effect.intensity * Double.pi / 180])
            return alphaPreserving(filtered("CIColorControls", hue,
                            ["inputBrightness": 0, "inputContrast": 1,
                             "inputSaturation": effect.secondary / 100]), over: image)
        case "tint":
            let color = UIColor(hue: CGFloat(((effect.secondary.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)) / 360),
                                saturation: 0.85, brightness: 0.9, alpha: 1)
            let mono = filtered("CIColorMonochrome", image,
                                ["inputColor": CIColor(color: color),
                                 "inputIntensity": effect.intensity / 100])
            return alphaPreserving(mono, over: image)
        case "rgbSplit":
            return rgbSplit(image, offset: effect.intensity)
        case "vignette":
            // CIVignette has no inputCenter (that is CIVignetteEffect);
            // it centres on the image extent. Dead key removed.
            return filtered("CIVignette", image,
                            ["inputIntensity": effect.intensity,
                             "inputRadius": effect.secondary])
        case "grain":
            return grain(image, amount: effect.intensity / 100, compSize: compSize, time: localTime)
        case "flash":
            if outsideRange { return image }
            let decay = max(0.05, effect.secondary)
            let alpha = (effect.intensity / 100) * max(0, 1 - localTime / decay)
            guard alpha > 0.001 else { return image }
            let white = CIImage(color: CIColor(red: 1, green: 1, blue: 1, alpha: CGFloat(alpha)))
                .cropped(to: CGRect(origin: .zero, size: compSize))
            // Clip to the layer's own alpha: a flash on a text/PNG layer
            // must not paint a full-frame white box.
            return alphaMasked(white, over: image).composited(over: image)
        case "directionalBlur":
            return filtered("CIMotionBlur", filtered("CIAffineClamp", image, [:]),
                            ["inputRadius": effect.intensity,
                             "inputAngle": -effect.secondary * Double.pi / 180])  // CI is Y-up, model Y-down
                .cropped(to: extent)
        case "twirl":
            let center = CIVector(x: compSize.width / 2, y: compSize.height / 2)
            return filtered("CITwirlDistortion", image,
                            ["inputCenter": center,
                             "inputRadius": effect.secondary,
                             "inputAngle": -effect.intensity * Double.pi / 180])  // CI Y-up
                .cropped(to: extent)
        case "dropShadow":
            // Alpha silhouette, blackened, blurred, offset, under the layer.
            var shadow = filtered("CIColorMatrix", image, [
                "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0.65),
                "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 0)
            ])
            let pad = abs(effect.intensity) + effect.secondary + 4
            if effect.secondary > 0 {
                // Crop wide before offsetting: cropping to extent first
                // shears the blurred shadow at the layer boundary.
                shadow = filtered("CIGaussianBlur", shadow,
                                  ["inputRadius": effect.secondary])
                    .cropped(to: extent.insetBy(dx: CGFloat(-pad), dy: CGFloat(-pad)))
            }
            shadow = shadow.transformed(by: CGAffineTransform(
                translationX: CGFloat(effect.intensity * 0.6), y: CGFloat(-effect.intensity)))
            return image.composited(over: shadow)
                .cropped(to: extent.insetBy(dx: CGFloat(-pad), dy: CGFloat(-pad)))
        case "curves":
            let k = effect.intensity / 100 * 0.22
            return alphaPreserving(filtered("CIToneCurve", image, [
                "inputPoint0": CIVector(x: 0, y: 0),
                "inputPoint1": CIVector(x: 0.25, y: CGFloat(max(0, 0.25 - k))),
                "inputPoint2": CIVector(x: 0.5, y: 0.5),
                "inputPoint3": CIVector(x: 0.75, y: CGFloat(min(1, 0.75 + k))),
                "inputPoint4": CIVector(x: 1, y: 1)
            ]), over: image)
        case "levels":
            let black = effect.intensity / 100
            let scale = 1 / max(0.1, 1 - black)
            var out = filtered("CIColorMatrix", image, [
                "inputRVector": CIVector(x: CGFloat(scale), y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: CGFloat(scale), z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: CGFloat(scale), w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                "inputBiasVector": CIVector(x: CGFloat(-black * scale), y: CGFloat(-black * scale),
                                            z: CGFloat(-black * scale), w: 0)
            ])
            // Clamp below-black negatives: pow(negative, fractional)
            // in gamma is undefined/NaN in Metal.
            out = filtered("CIColorClamp", out, ["inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0)])
            out = filtered("CIGammaAdjust", out, ["inputPower": 1 / max(0.05, effect.secondary)])
            return alphaPreserving(out, over: image)
        case "sepia":
            return alphaPreserving(filtered("CISepiaTone", image,
                            ["inputIntensity": effect.intensity / 100]), over: image)
        case "invert":
            let inverted = alphaPreserving(filtered("CIColorInvert", image, [:]), over: image)
            let amount = effect.intensity / 100
            if amount >= 0.999 { return inverted }
            return blend(inverted, over: image, mode: "normal", opacity: amount)
        case "posterize":
            return alphaPreserving(filtered("CIColorPosterize", image,
                            ["inputLevels": max(2, effect.intensity.rounded())]), over: image)
        case "mosaic":
            return filtered("CIPixellate", image,
                            ["inputScale": effect.intensity,
                             "inputCenter": CIVector(x: compSize.width / 2,
                                                     y: compSize.height / 2)])
                .cropped(to: extent)
        case "chromaKey":
            return chromaKey(image, tolerance: effect.intensity / 100,
                             hueDegrees: effect.secondary)
        case "bulge":
            let center = CIVector(x: compSize.width / 2, y: compSize.height / 2)
            return filtered("CIBumpDistortion", image,
                            ["inputCenter": center,
                             "inputRadius": effect.secondary,
                             "inputScale": effect.intensity / 100])
                .cropped(to: extent)

        case "zoomBlur":
            return filtered("CIZoomBlur", filtered("CIAffineClamp", image, [:]),
                            ["inputCenter": CIVector(x: compSize.width / 2, y: compSize.height / 2),
                             "inputAmount": effect.intensity]).cropped(to: extent)
        case "bokehBlur":
            return filtered("CIBokehBlur", filtered("CIAffineClamp", image, [:]),
                            ["inputRadius": effect.intensity,
                             "inputRingAmount": 0.5, "inputRingSize": 0.1,
                             "inputSoftness": 1.0]).cropped(to: extent)
        case "unsharp":
            return alphaPreserving(filtered("CIUnsharpMask",
                filtered("CIAffineClamp", image, [:]),
                ["inputRadius": effect.secondary,
                 "inputIntensity": effect.intensity]).cropped(to: extent),
                over: image)
        case "deepGlow":
            return deepGlow(image, intensity: effect.intensity,
                            threshold: effect.secondary / 100, extent: extent)
        case "blackWhite":
            let bw = alphaPreserving(filtered("CIColorControls", image,
                              ["inputBrightness": 0, "inputContrast": 1.05,
                               "inputSaturation": 0]), over: image)
            let amount = effect.intensity / 100
            return amount >= 0.999 ? bw : blend(bw, over: image, mode: "normal", opacity: amount)
        case "vibrance":
            return alphaPreserving(filtered("CIVibrance", image, ["inputAmount": effect.intensity]), over: image)
        case "exposure":
            return alphaPreserving(filtered("CIExposureAdjust", image, ["inputEV": effect.intensity]), over: image)
        case "temperature":
            // Higher K = warmer; 6500 = identity.
            return alphaPreserving(filtered("CITemperatureAndTint", image,
                            ["inputNeutral": CIVector(x: CGFloat(effect.intensity), y: 0),
                             "inputTargetNeutral": CIVector(x: 6500, y: 0)]),
                            over: image)
        case "lutPreset":
            // Mix 0 = identity before any cube build/file parse.
            if min(max(effect.intensity / 100, 0), 1) <= 0.001 { return image }
            let presetIndex = Int(min(max(effect.secondary.isFinite ? effect.secondary : 0, 0), 3).rounded())
            let cubeData = Self.lutPresetData(presetIndex)
            let gradedRaw = filtered("CIColorCubeWithColorSpace", image, [
                "inputCubeDimension": 16,
                "inputCubeData": cubeData,
                "inputColorSpace": CGColorSpaceCreateDeviceRGB()
            ]).cropped(to: extent)
            // CIColorCube forces alpha=1: re-mask to layer alpha so a
            // LUT on text/PNG doesn't paint an opaque box.
            let graded = alphaMasked(gradedRaw, over: image)
            let mix = min(max(effect.intensity / 100, 0), 1)
            if mix >= 0.999 { return graded }
            if mix <= 0.001 { return image }
            return blend(graded, over: image, mode: "normal", opacity: mix)
        case "lutFile":
            // Mix 0 = identity before any cube build/file parse.
            if min(max(effect.intensity / 100, 0), 1) <= 0.001 { return image }
            guard let fileName = effect.fileName,
                  let cube = Self.loadCube(fileName: fileName) else {
                return image
            }
            let cubeData = cube.data
            let gradedRaw = filtered("CIColorCubeWithColorSpace", image, [
                "inputCubeDimension": cube.size,
                "inputCubeData": cubeData,
                "inputColorSpace": CGColorSpaceCreateDeviceRGB()
            ]).cropped(to: extent)
            // CIColorCube forces alpha=1: re-mask to layer alpha so a
            // LUT on text/PNG doesn't paint an opaque box.
            let graded = alphaMasked(gradedRaw, over: image)
            let mix = min(max(effect.intensity / 100, 0), 1)
            if mix >= 0.999 { return graded }
            if mix <= 0.001 { return image }
            return blend(graded, over: image, mode: "normal", opacity: mix)
        case "threshold":
            // CIColorThreshold is iOS 17+; on iOS 16 fall back to
            // grayscale + brightness shift + 2-level posterize so
            // the effect is never a silent no-op.
            if CIFilter(name: "CIColorThreshold") != nil {
                return alphaPreserving(filtered("CIColorThreshold", image,
                                ["inputThreshold": effect.intensity / 100]), over: image)
            }
            let gray = filtered("CIColorControls", image,
                                ["inputSaturation": 0,
                                 "inputBrightness": 0.5 - effect.intensity / 100])
            return alphaPreserving(filtered("CIColorPosterize", gray,
                                ["inputLevels": 2]), over: image)
        case "findEdges":
            // CIEdges at 0 is a black silhouette, not identity.
            guard effect.intensity > 0.001 else { return image }
            return alphaPreserving(filtered("CIEdges", image, ["inputIntensity": effect.intensity]), over: image)
        case "kaleidoscope":
            return filtered("CIKaleidoscope", image,
                            ["inputCenter": CIVector(x: compSize.width / 2, y: compSize.height / 2),
                             "inputCount": max(2, effect.intensity.rounded()),
                             "inputAngle": -effect.secondary * Double.pi / 180])  // CI is Y-up, model Y-down
                .cropped(to: extent)
        case "mirrorTile":
            return filtered("CIFourfoldReflectedTile", image,
                            ["inputCenter": CIVector(x: compSize.width / 2, y: compSize.height / 2),
                             "inputAngle": -effect.secondary * Double.pi / 180,  // CI Y-up
                             "inputAcuteAngle": Double.pi / 2,
                             "inputWidth": effect.intensity])
                .cropped(to: extent)
        case "ccLens":
            return filtered("CITorusLensDistortion", image,
                            ["inputCenter": CIVector(x: compSize.width / 2, y: compSize.height / 2),
                             "inputRadius": effect.secondary,
                             "inputWidth": effect.secondary * 0.55,
                             "inputRefraction": 1 + effect.intensity / 100])
                .cropped(to: extent)
        case "fisheye":
            return filtered("CIBumpDistortion", image,
                            ["inputCenter": CIVector(x: compSize.width / 2, y: compSize.height / 2),
                             "inputRadius": effect.secondary,
                             "inputScale": effect.intensity / 100])
                .cropped(to: extent)
        case "turbulentDisplace":
            return turbulentDisplace(image, amount: effect.intensity,
                                     size: effect.secondary, time: localTime,
                                     compSize: compSize, extent: extent)
        case "waveWarp":
            return waveWarp(image, height: effect.intensity, width: effect.secondary,
                            time: localTime, compSize: compSize, extent: extent)
        case "tilt3d":
            return tilt3D(image, rotateY: effect.intensity, rotateX: effect.secondary,
                          compSize: compSize, extent: extent)
        case "lumaKey":
            return lumaKey(image, threshold: effect.intensity / 100,
                           softness: max(0.01, effect.secondary / 100))
        case "choker":
            return choker(image, amount: effect.intensity, extent: extent)
        case "fill":
            let color = UIColor(hue: CGFloat(((effect.secondary.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)) / 360),
                                saturation: 0.8, brightness: 0.9, alpha: 1)
            let solid = CIImage(color: CIColor(color: color))
                .cropped(to: CGRect(origin: .zero, size: compSize))
            let filled = alphaMasked(solid, over: image)
            let amount = effect.intensity / 100
            return amount >= 0.999 ? filled
                : blend(filled, over: image, mode: "normal", opacity: amount)
        case "letterbox":
            let barH = compSize.height * CGFloat(effect.intensity / 100)
            guard barH > 0.5 else { return image }
            let black = CIImage(color: .black)
            let top = black.cropped(to: CGRect(x: 0, y: compSize.height - barH,
                                               width: compSize.width, height: barH))
            let bottom = black.cropped(to: CGRect(x: 0, y: 0,
                                                  width: compSize.width, height: barH))
            // Clip bars to layer alpha like Flash/Dip: on an adjustment
            // layer the composite is opaque so bars still span the frame;
            // on text/PNG they must not occlude layers below.
            let bars = top.composited(over: bottom)
            return alphaMasked(bars, over: image).composited(over: image)
        case "lightLeak":
            return lightLeak(image, intensity: effect.intensity / 100,
                             hue: effect.secondary, time: localTime, compSize: compSize)
        case "oldFilm":
            var out = filtered("CISepiaTone", image,
                               ["inputIntensity": effect.intensity / 100 * 0.8])
            out = filtered("CIVignette", out,
                           ["inputIntensity": effect.intensity / 100 * 1.4,
                            "inputRadius": 1.1])
            return grain(out, amount: effect.intensity / 100 * 0.5,
                         compSize: compSize, time: localTime)
        case "dip":
            if outsideRange { return image }
            // Cap at half the layer like fade: short clips never
            // cleared the veil (0.5s clip, 0.35s dip = 28% veil).
            if effect.intensity <= 0.001 { return image }
            let dip = layerDuration > 0
                ? min(effect.intensity, layerDuration / 2)
                : effect.intensity
            let edge = min(localTime, max(0, layerDuration - localTime))
            let alpha = max(0, 1 - edge / dip)
            guard alpha > 0.001 else { return image }
            let v: CGFloat = effect.secondary >= 0.5 ? 1 : 0
            let veil = CIImage(color: CIColor(red: v, green: v, blue: v, alpha: CGFloat(alpha)))
                .cropped(to: CGRect(origin: .zero, size: compSize))
            // Alpha-clip like Flash: dip on text/PNG must not paint a
            // full-frame box (adjustment composite is opaque, so it
            // still veils the whole frame there).
            return alphaMasked(veil, over: image).composited(over: image)
        case "whipPan":
            if outsideRange { return image }
            let decay = max(0.05, effect.secondary)
            let blur = effect.intensity * exp(-localTime / decay * 2.2)
            guard blur > 0.5 else { return image }
            return filtered("CIMotionBlur", filtered("CIAffineClamp", image, [:]),
                            ["inputRadius": blur, "inputAngle": 0])
                .cropped(to: extent)
        case "strobe":
            let phase = (localTime * max(1, effect.intensity)).truncatingRemainder(dividingBy: 1)
            let depth = effect.secondary / 100
            let alpha = phase < 0.5 ? 1.0 : 1.0 - depth
            guard alpha < 0.999 else { return image }
            // Darken RGB, keep alpha: fading toward clear would make an
            // adjustment layer's whole composite semi-transparent.
            let k = CGFloat(alpha)
            return filtered("CIColorMatrix", image, [
                "inputRVector": CIVector(x: k, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: k, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: k, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 0)
            ])
        default:
            return image
        }
    }


    // MARK: Deep Glow (threshold + multi-radius falloff, downscaled)
    private static func deepGlow(_ image: CIImage, intensity: Double,
                                 threshold: Double, extent: CGRect) -> CIImage {
        guard intensity > 0.001 else { return image }
        // Isolate brights above threshold.
        let t = CGFloat(min(max(threshold, 0), 0.95))
        let scale = 1 / max(0.05, 1 - t)
        var brights = filtered("CIColorMatrix", image, [
            "inputRVector": CIVector(x: CGFloat(scale), y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: CGFloat(scale), z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: CGFloat(scale), w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputBiasVector": CIVector(x: -t * scale, y: -t * scale, z: -t * scale, w: 0)
        ])
        // Negative shadow values would darken via screen blend.
        brights = filtered("CIColorClamp", brights,
                           ["inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0)])
            .cropped(to: extent)
        var glow: CIImage? = nil
        for (radius, weight) in [(8.0, 0.42), (24.0, 0.27), (64.0, 0.19), (140.0, 0.12)] {  // weights sum ~1: slider top still changes look
            // Downscale before big blurs: same look, far cheaper on iPhone 12.
            let ds: CGFloat = radius > 30 ? 0.25 : 0.5
            var layer = brights.transformed(by: CGAffineTransform(scaleX: ds, y: ds))
            // AffineClamp like Glow: unclamped blur dims glow at
            // frame edges vs center.
            layer = filtered("CIGaussianBlur",
                             filtered("CIAffineClamp", layer, [:]),
                             ["inputRadius": radius * Double(ds)])
            layer = layer.transformed(by: CGAffineTransform(scaleX: 1 / ds, y: 1 / ds))
                .cropped(to: extent)
            let weighted = blend(layer, over: CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0)).cropped(to: extent),
                                 mode: "normal", opacity: weight * intensity)
            glow = glow.map { blend(weighted, over: $0, mode: "screen", opacity: 1) }
                ?? weighted
        }
        guard let glow else { return image }
        return blend(glow, over: image, mode: "screen", opacity: 1).cropped(to: extent)
    }

    // MARK: Turbulent Displace / Wave Warp (displacement maps)
    private static func displacement(_ image: CIImage, map: CIImage,
                                     scale: Double, extent: CGRect) -> CIImage {
        filtered("CIDisplacementDistortion", image,
                 ["inputDisplacementImage": map, "inputScale": scale])
            .cropped(to: extent)
    }

    private static func turbulentDisplace(_ image: CIImage, amount: Double,
                                          size: Double, time: Double,
                                          compSize: CGSize, extent: CGRect) -> CIImage {
        guard amount > 0.1,
              let noise = CIFilter(name: "CIRandomGenerator")?.outputImage
        else { return image }
        // Evolution: drift the noise field over time, blur to smooth
        // blobs. Ping-pong the shift: random noise has no period, so a
        // hard modulo wrap pops every ~17s; reversing is continuous.
        let rel = (max(0, time) * 60).truncatingRemainder(dividingBy: 2048)
        let shift = CGFloat(rel <= 1024 ? rel : 2048 - rel)
        var map = noise.transformed(by: CGAffineTransform(translationX: shift, y: shift * 0.6))
        map = map.cropped(to: CGRect(origin: .zero, size: compSize))
        // Displacement maps don't need full res: blur at 0.25x, scale back.
        map = map.transformed(by: CGAffineTransform(scaleX: 0.25, y: 0.25))
        map = filtered("CIGaussianBlur", filtered("CIAffineClamp", map, [:]),
                       ["inputRadius": max(1, size * 0.5)])
        // Contrast-normalize: blur collapses map sigma, so Size
        // inversely destroyed Amount (default ~1.3px, not 55px).
        let gain = min(10.0, 1.7 * max(1, size * 0.5))
        map = filtered("CIColorMatrix", map, [
            "inputRVector": CIVector(x: gain, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: gain, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: gain, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputBiasVector": CIVector(x: 0.5 * (1 - gain),
                                        y: 0.5 * (1 - gain),
                                        z: 0.5 * (1 - gain), w: 0)])
        map = map.transformed(by: CGAffineTransform(scaleX: 4, y: 4))
            .cropped(to: CGRect(origin: .zero, size: compSize))
        return displacement(image, map: map, scale: amount, extent: extent)
    }

    private static func waveWarp(_ image: CIImage, height: Double, width: Double,
                                 time: Double, compSize: CGSize, extent: CGRect) -> CIImage {
        guard height > 0.1 else { return image }
        // Sine stripes as displacement map via a stripes generator.
        let stripes = filtered("CIStripesGenerator",
                               CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: compSize)),
                               ["inputCenter": CIVector(x: compSize.width / 2, y: compSize.height / 2),
                                // CIDisplacementDistortion reads the map's
                                // grayscale: black/white gives full-range
                                // displacement (purple/green was ~0.7 and
                                // rendered no measurable change in SelfTest).
                                "inputColor0": CIColor(red: 0, green: 0, blue: 0),
                                "inputColor1": CIColor(red: 1, green: 1, blue: 1),
                                "inputWidth": max(10, width / 2),
                                "inputSharpness": 0.1])
        // Wrap at one stripe period (2 * inputWidth) so the map is
        // seamless instead of popping every ~8.5s.
        let period = max(20, width)
        let shift = CGFloat((max(0, time) * 120).truncatingRemainder(dividingBy: period))
        let map = stripes.transformed(by: CGAffineTransform(translationX: shift, y: 0))
            .cropped(to: CGRect(origin: .zero, size: compSize))
        return displacement(image, map: map, scale: height, extent: extent)
    }

    // MARK: 3D tilt via perspective transform
    private static func tilt3D(_ image: CIImage, rotateY: Double, rotateX: Double,
                               compSize: CGSize, extent: CGRect) -> CIImage {
        let w = extent.width, h = extent.height
        let insetY = CGFloat(abs(sin(rotateY * Double.pi / 180))) * h * 0.22
        let insetX = CGFloat(abs(sin(rotateX * Double.pi / 180))) * w * 0.22
        // Rotate Y shortens one vertical edge; Rotate X shortens one
        // horizontal edge (perspective, not trapezoid compression).
        let leftV = rotateY >= 0 ? insetY : 0
        let rightV = rotateY >= 0 ? 0 : insetY
        let topH = rotateX >= 0 ? insetX : 0
        let bottomH = rotateX >= 0 ? 0 : insetX
        let x0 = extent.minX, y0 = extent.minY
        return filtered("CIPerspectiveTransform", image, [
            "inputTopLeft": CIVector(x: x0 + topH, y: y0 + h - leftV),
            "inputTopRight": CIVector(x: x0 + w - topH, y: y0 + h - rightV),
            "inputBottomRight": CIVector(x: x0 + w - bottomH, y: y0 + rightV),
            "inputBottomLeft": CIVector(x: x0 + bottomH, y: y0 + leftV)
        ]).cropped(to: extent)
    }

    // MARK: Luma key / choker
    private static func lumaKey(_ image: CIImage, threshold: Double,
                                softness: Double) -> CIImage {
        // Alpha = ramp(luminance): dark areas keyed out.
        // Cap feather so ramp can complete at threshold extremes.
        let softness = min(softness,
                           2 * min(threshold, 1 - threshold))
        let scale = 1 / max(0.01, softness)
        let bias = -(threshold - softness / 2) * scale
        let ramp = filtered("CIColorMatrix", image, [
            "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputAVector": CIVector(x: 0.2126 * scale, y: 0.7152 * scale,
                                     z: 0.0722 * scale, w: 0),
            "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: bias)
        ])
        // Apply as alpha mask: premultiplied RGB scales with alpha
        // instead of leaving RGB > alpha (bright fringes).
        guard let f = CIFilter(name: "CIBlendWithAlphaMask", parameters: [
            kCIInputImageKey: image,
            kCIInputBackgroundImageKey: CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0))
                .cropped(to: image.extent),
            kCIInputMaskImageKey: ramp
        ]), let out = f.outputImage else { return image }
        return out
    }

    private static func choker(_ image: CIImage, amount: Double, extent: CGRect) -> CIImage {
        guard abs(amount) > 0.1 else { return image }
        // Grow must expand past the layer extent (image layers),
        // like Drop Shadow's pad; shrink keeps the extent.
        let extent = amount > 0
            ? extent.insetBy(dx: -CGFloat(abs(amount)), dy: -CGFloat(abs(amount)))
            : extent
        // Morph the alpha channel, then re-apply as mask.
        var alpha = filtered("CIColorMatrix", image, [
            "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 0)
        ]).cropped(to: extent)
        let morph = amount > 0 ? "CIMorphologyMaximum" : "CIMorphologyMinimum"
        // Shrink must NOT clamp: clamped alpha extends infinitely
        // past the extent, so a full-frame layer never shrinks at
        // its edges (default -6 was a no-op there). Unclamped,
        // outside-extent samples read as transparent.
        let morphInput = amount > 0 ? filtered("CIAffineClamp", alpha, [:]) : alpha
        alpha = filtered(morph, morphInput,
                         ["inputRadius": abs(amount)]).cropped(to: extent)
        // Grow needs color outside the silhouette: dilate RGBA itself,
        // then mask by the dilated alpha. Shrink masks the original.
        let source = amount > 0
            ? filtered("CIMorphologyMaximum", filtered("CIAffineClamp", image, [:]),
                       ["inputRadius": abs(amount)]).cropped(to: extent)
            : image
        guard let f = CIFilter(name: "CIBlendWithAlphaMask", parameters: [
            kCIInputImageKey: source,
            kCIInputBackgroundImageKey: CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0))
                .cropped(to: extent),
            kCIInputMaskImageKey: alpha
        ]), let out = f.outputImage else { return image }
        return out
    }

    // MARK: Light leak
    private static func lightLeak(_ image: CIImage, intensity: Double,
                                  hue: Double, time: Double, compSize: CGSize) -> CIImage {
        guard intensity > 0.001 else { return image }
        let color = UIColor(hue: CGFloat(((hue.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)) / 360),
                            saturation: 0.9, brightness: 1, alpha: 1)
        let drift = CGFloat(sin(time * 0.7)) * compSize.width * 0.18
        guard let f = CIFilter(name: "CIRadialGradient", parameters: [
            "inputCenter": CIVector(x: compSize.width * 0.85 + drift, y: compSize.height * 0.9),
            "inputRadius0": 0,
            "inputRadius1": max(compSize.width, compSize.height) * 0.95,
            "inputColor0": CIColor(color: color),
            "inputColor1": CIColor(red: 0, green: 0, blue: 0, alpha: 0)
        ]), let leak = f.outputImage else { return image }
        let leaked = blend(leak.cropped(to: CGRect(origin: .zero, size: compSize)),
                           over: image, mode: "screen", opacity: intensity)
        return alphaPreserving(leaked, over: image)
    }

    /// For effects that already preserve the layer's alpha (color
    /// grades): clear leaked RGB where alpha is 0 without squaring
    /// partial alpha. alphaMasked would multiply alpha by itself,
    /// eroding text/PNG antialiased edges. Mask alpha is scaled x32
    /// so it acts as a step: any real coverage passes at full strength.
    /// Exact alpha restore: output alpha is min(effect alpha, layer
    /// alpha) with premultiplied RGB scaled to match. Handles both
    /// filter families — alpha-preserving grades (fg.a == layer a,
    /// unchanged) and alpha-replacing ones like the chroma cube
    /// (fg.a == key alpha, scaled by layer a) — which no single
    /// mask blend can: alphaMasked squares partial alpha, and a
    /// step mask passes opaque alpha through (SelfTest partial-
    /// alpha failures, run 51844045057).
    private static let alphaRestoreKernel = CIColorKernel(source: """
        kernel vec4 alphaRestore(__sample fg, __sample orig) {
            float outA = min(fg.a, orig.a);
            float s = min(outA / max(fg.a, 0.0001), 1.0);
            return vec4(fg.rgb * s, outA);
        }
        """)
    /// SelfTest gate: distinguishes a dead kernel (fallback step-mask
    /// math) from wrong kernel math in the alpha checks below.
    static var alphaRestoreAvailable: Bool { alphaRestoreKernel != nil }

    private static func alphaPreserving(_ effectImage: CIImage,
                                        over image: CIImage) -> CIImage {
        if let kernel = alphaRestoreKernel,
           let out = kernel.apply(extent: image.extent,
                                  roiCallback: { _, rect in rect },
                                  arguments: [effectImage, image]) {
            return out
        }
        // Clamp after the x512 step: unclamped mask alpha (256 at
        // 50% coverage) extrapolates the blend far past the
        // foreground, blowing partial alpha to opaque (SelfTest
        // brightness/chroma partial-alpha failures, run 51844045057).
        let stepMask = filtered("CIColorClamp", filtered("CIColorMatrix", image, [
            "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 512),
            "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 0)
        ]), ["inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
             "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1)])
        guard let f = CIFilter(name: "CIBlendWithAlphaMask", parameters: [
            kCIInputImageKey: effectImage,
            kCIInputBackgroundImageKey: CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0))
                .cropped(to: image.extent),
            kCIInputMaskImageKey: stepMask
        ]), let out = f.outputImage else { return effectImage }
        return out
    }

    /// Composite `effectImage` over `image`, clipped to image's alpha.
    /// For opaque-foreground effects (LUT cube, fill, flash/dip veils)
    /// where output alpha should become the layer's alpha.
    private static func alphaMasked(_ effectImage: CIImage, over image: CIImage) -> CIImage {
        guard let f = CIFilter(name: "CIBlendWithAlphaMask", parameters: [
            kCIInputImageKey: effectImage,
            kCIInputBackgroundImageKey: CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0))
                .cropped(to: image.extent),
            kCIInputMaskImageKey: image
        ]), let out = f.outputImage else {
            return effectImage.composited(over: image)
        }
        return out
    }

    // MARK: Chroma key (color-cube keying, cube cached per parameter set)
    private static var cubeCache: [String: Data] = [:]
    private static let cubeLock = NSLock()
    // .cube file LUT cache (declared here: stored properties are
    // illegal in extensions, and the name must not collide above).
    private static var lutFileCache: [String: (size: Int, data: Data)] = [:]
    private static var lutPresetCache: [Int: Data] = [:]
    private static var lutFailCache: [String: String] = [:]  // name -> size+mtime stamp
    private static var lutStampCache: [String: String] = [:]  // success cache stamp
    private static let lutFileCacheLock = NSLock()

    private static func chromaKey(_ image: CIImage, tolerance: Double,
                                  hueDegrees: Double) -> CIImage {
        // Quantize to bucket centre BEFORE building: key was
        // bucketed but cube used exact first-seen values, so the
        // same params keyed differently depending on scrub history.
        let tolRaw = min(max(tolerance.isFinite ? tolerance : 0.3, 0.01), 0.8)
        let tol = min(0.8, (Double(Int(tolRaw * 40)) + 0.5) / 40)
        let hueRaw = min(max(hueDegrees.isFinite ? hueDegrees : 120, -3600), 3600)
        let hueNorm = (hueRaw.truncatingRemainder(dividingBy: 360) + 360)
            .truncatingRemainder(dividingBy: 360)
        let hueDegrees = Double(Int(hueNorm)) + 0.5
        // Coarse quantization: keyframed tolerance must not rebuild the
        // 32^3 cube every frame.
        let key = "\(Int(tol * 40))-\(Int((hueDegrees.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)))"  // 1-degree buckets: 5-degree first-wins shifted key colour
        cubeLock.lock()
        var data = cubeCache[key]
        cubeLock.unlock()
        if data == nil {
            // Key color from hue at full saturation/value (green screen = 120°).
            var kr: CGFloat = 0, kg: CGFloat = 0, kb: CGFloat = 0
            UIColor(hue: CGFloat(((hueDegrees.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)) / 360),
                    saturation: 1, brightness: 1, alpha: 1)
                .getRed(&kr, green: &kg, blue: &kb, alpha: nil)
            let size = 32
            var cube = [Float](repeating: 0, count: size * size * size * 4)
            var offset = 0
            for b in 0..<size {
                for g in 0..<size {
                    for r in 0..<size {
                        let fr = Double(r) / Double(size - 1)
                        let fg = Double(g) / Double(size - 1)
                        let fb = Double(b) / Double(size - 1)
                        let dist = sqrt(pow(fr - Double(kr), 2) + pow(fg - Double(kg), 2)
                                        + pow(fb - Double(kb), 2))
                        // Soft edge: alpha ramps from 0 at tol*0.6 to 1 at tol.
                        let alpha = min(1, max(0, (dist - tol * 0.6) / (tol * 0.4)))
                        cube[offset] = Float(fr * alpha)
                        cube[offset + 1] = Float(fg * alpha)
                        cube[offset + 2] = Float(fb * alpha)
                        cube[offset + 3] = Float(alpha)
                        offset += 4
                    }
                }
            }
            data = cube.withUnsafeBufferPointer { Data(buffer: $0) }
            cubeLock.lock()
            if cubeCache.count > 8, let k = cubeCache.keys.first { cubeCache[k] = nil }
            cubeCache[key] = data
            cubeLock.unlock()
        }
        guard let data else { return image }
        let keyed = filtered("CIColorCube", image,
                             ["inputCubeDimension": 32, "inputCubeData": data])
        // Cube alpha comes from RGB distance alone: transparent pixels
        // are premultiplied black, far from the key color, and would
        // become opaque black. alphaPreserving's step mask clears
        // those corners without squaring partial alpha the way
        // alphaMasked did (128 -> 64, SelfTest run 51844045057).
        return alphaPreserving(keyed, over: image)
    }

    private static func filtered(_ name: String, _ image: CIImage,
                                 _ params: [String: Any]) -> CIImage {
        guard let filter = CIFilter(name: name) else { return image }
        // Generator filters (e.g. CIStripesGenerator) have no inputImage;
        // setting an undefined KVC key raises NSUnknownKeyException.
        if filter.inputKeys.contains(kCIInputImageKey) {
            filter.setValue(image, forKey: kCIInputImageKey)
        }
        for (k, v) in params where filter.inputKeys.contains(k) {
            filter.setValue(v, forKey: k)
        }
        return filter.outputImage ?? image
    }

    private static func channel(_ image: CIImage, r: Bool, g: Bool, b: Bool,
                                keepAlpha: Bool = true) -> CIImage {
        filtered("CIColorMatrix", image, [
            "inputRVector": CIVector(x: r ? 1 : 0, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: g ? 1 : 0, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: b ? 1 : 0, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: keepAlpha ? 1 : 0),
            "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 0)
        ])
    }

    private static func rgbSplit(_ image: CIImage, offset: Double) -> CIImage {
        let extent = image.extent
        // Clamp edges so shifted channels don't leave fringe bands.
        let image = filtered("CIAffineClamp", image, [:])  // infinite extent; final crop below
        // Alpha rides only on G: full alpha on all three channels
        // screen-blends to 1-(1-a)^3, dark-fringing text/PNG edges.
        let r = channel(image, r: true, g: false, b: false, keepAlpha: false)
            .transformed(by: CGAffineTransform(translationX: CGFloat(offset), y: 0))
        let g = channel(image, r: false, g: true, b: false)
        let b = channel(image, r: false, g: false, b: true, keepAlpha: false)
            .transformed(by: CGAffineTransform(translationX: CGFloat(-offset), y: 0))
        // Addition of premultiplied channels is exact; screen
        // blend with alpha-0 R/B contributed nothing on opaque.
        var out = blend(r, over: g, mode: "add", opacity: 1)
        out = blend(b, over: out, mode: "add", opacity: 1)
        return out.cropped(to: extent)
    }

    private static func grain(_ image: CIImage, amount: Double,
                              compSize: CGSize, time: Double) -> CIImage {
        guard amount > 0.001,
              let noise = CIFilter(name: "CIRandomGenerator")?.outputImage else { return image }
        // Shift the noise each frame so the grain dances.
        let shift = CGFloat((time * 977).truncatingRemainder(dividingBy: 512))
        var n = noise.transformed(by: CGAffineTransform(translationX: shift, y: shift * 0.7))
        n = n.cropped(to: CGRect(origin: .zero, size: compSize))
        n = filtered("CIColorControls", n,
                     ["inputBrightness": 0, "inputContrast": 1, "inputSaturation": 0])
        let grained = blend(n, over: image, mode: "overlay", opacity: amount * 0.55)
            .cropped(to: image.extent)
        return alphaPreserving(grained, over: image)
    }

    // MARK: Mask
    private static var polyMaskCache: [String: CIImage] = [:]
    private static var polyMaskOrder: [String] = []  // LRU, oldest first
    private static var polyMaskBytes: [String: Int] = [:]
    private static let polyMaskLock = NSLock()

    /// Call with polyMaskLock held.
    private static func polyMaskTouch(_ key: String) {
        polyMaskOrder.removeAll { $0 == key }
        polyMaskOrder.append(key)
    }
    /// Call with polyMaskLock held.
    private static func polyMaskStore(_ key: String, _ image: CIImage,
                                      byteOverride: Int? = nil) {
        polyMaskCache[key] = image
        // Byte cap, not just count: full-comp masks are ~8MB at
        // 1080x1920 (more at 4K), 16 of them could pin 128MB+.
        let e = image.extent
        let px = max(0, e.width) * max(0, e.height)
        // Final masks are lazy graphs over the raw entry; counting
        // both at full bitmap size double-counted and evicted
        // main+extra masks at 4K despite the 128MB cap.
        polyMaskBytes[key] = byteOverride
            ?? ((e.isInfinite || !px.isFinite)
                ? 64_000_000 : Int(min(px, 64_000_000)) * 4)
        polyMaskTouch(key)
        // 128MB: at 4K a mask estimates 33MB, so 64MB made main +
        // extra mask evict each other and re-render feather blur
        // every frame. Final masks are lazy graphs, not bitmaps.
        while (polyMaskCache.count > 16
               || polyMaskBytes.values.reduce(0, +) > 128_000_000),
              let oldest = polyMaskOrder.first, oldest != key {
            polyMaskOrder.removeFirst()
            polyMaskCache[oldest] = nil
            polyMaskBytes[oldest] = nil
        }
    }

    static func masked(_ image: CIImage, mask: JEMask, compSize: CGSize) -> CIImage {
        guard compSize.width.isFinite, compSize.height.isFinite,
              compSize.width > 0, compSize.height > 0,
              mask.x.isFinite, mask.y.isFinite,
              mask.width.isFinite, mask.height.isFinite,
              mask.feather.isFinite, mask.expansion.isFinite,
              mask.opacity.isFinite,
              compSize.width <= 8192, compSize.height <= 8192,
              compSize.width * compSize.height <= 16_777_216,
              mask.points.allSatisfy({ $0.x.isFinite && $0.y.isFinite })
        else { return image }
        // Magnitude bounds matching sanitize: finite-but-huge
        // feather/expansion/geometry is hang-sized blur/morphology.
        var mask = mask
        mask.x = min(max(mask.x, -2), 3); mask.y = min(max(mask.y, -2), 3)
        mask.width = min(max(mask.width, 0.01), 4)
        mask.height = min(max(mask.height, 0.01), 4)
        mask.feather = min(max(mask.feather, 0), 500)
        mask.expansion = min(max(mask.expansion, -500), 500)
        mask.opacity = min(max(mask.opacity, 0), 100)
        mask.points = Array(mask.points.prefix(64)).map {
            MaskPoint(x: min(max($0.x, -0.5), 1.5),
                      y: min(max($0.y, -0.5), 1.5))
        }
        if !["rect", "ellipse", "triangle", "diamond", "pen"]
            .contains(mask.shape) { mask.shape = "ellipse" }
        if mask.shape == "pen", mask.points.count >= 3 {
            // Degenerate (identical/collinear) pen fills zero area
            // and hides the layer: no mask beats a black mask.
            // BBox, not signed area: bowtie pen has two filled
            // lobes but ~zero signed area and rendered unmasked.
            let xs = mask.points.map(\.x), ys = mask.points.map(\.y)
            let bw = (xs.max() ?? 0) - (xs.min() ?? 0)
            let bh = (ys.max() ?? 0) - (ys.min() ?? 0)
            if bw < 1e-4 || bh < 1e-4 { return image }
        }
        let rect = CGRect(x: CGFloat(mask.x) * compSize.width,
                          y: CGFloat(1 - mask.y - mask.height) * compSize.height,
                          width: CGFloat(mask.width) * compSize.width,
                          height: CGFloat(mask.height) * compSize.height)
        if mask.shape == "pen" && mask.points.count < 3 { return image }
        // Masks have no keyframes: cache the final (expanded/feathered/
        // inverted) mask instead of re-blurring full-frame every frame.
        let pointsKey = mask.shape == "pen" ? mask.points.map { "\($0.x),\($0.y)" }.joined(separator: ";") : ""
        let finalKey = "\(mask.shape)|\(mask.x)|\(mask.y)|\(mask.width)|\(mask.height)|\(mask.feather)|\(mask.invert)|\(mask.expansion)|\(pointsKey)|\(compSize.width)x\(compSize.height)"
        polyMaskLock.lock()
        let cachedFinal = polyMaskCache[finalKey]
        if cachedFinal != nil { polyMaskTouch(finalKey) }
        polyMaskLock.unlock()
        var maskImage: CIImage
        if let cachedFinal {
            maskImage = cachedFinal
        } else {
            if mask.shape == "ellipse" {
                // Unit circle gradient scaled to the mask rect = true ellipse.
                guard let f = CIFilter(name: "CIRadialGradient", parameters: [
                    "inputCenter": CIVector(x: 0, y: 0),
                    "inputRadius0": 0.999,
                    "inputRadius1": 1.0,
                    "inputColor0": CIColor.white,
                    "inputColor1": CIColor.black
                ]), let out = f.outputImage else { return image }
                maskImage = out
                    .transformed(by: CGAffineTransform(scaleX: rect.width / 2, y: rect.height / 2)
                        .concatenating(CGAffineTransform(translationX: rect.midX, y: rect.midY)))
                    .cropped(to: CGRect(origin: .zero, size: compSize))
            } else if mask.shape == "triangle" || mask.shape == "diamond"
                        || (mask.shape == "pen" && mask.points.count >= 3) {
                // Polygon masks drawn in UIKit coords (y down, mask fractions).
                // Cached: a full-comp UIKit render per frame is wasteful.
                let pointsKey = mask.points.map { "\($0.x),\($0.y)" }.joined(separator: ";")
                let cacheKey = "\(mask.shape)|\(mask.x)|\(mask.y)|\(mask.width)|\(mask.height)|\(pointsKey)|\(compSize.width)x\(compSize.height)"
                polyMaskLock.lock()
                let cachedPoly = polyMaskCache[cacheKey]
                if cachedPoly != nil { polyMaskTouch(cacheKey) }
                polyMaskLock.unlock()
                if let cachedPoly {
                    maskImage = cachedPoly
                } else {
                let format = UIGraphicsImageRendererFormat()
                format.scale = 1
                format.opaque = true
                let renderer = UIGraphicsImageRenderer(size: compSize, format: format)
                let uiRect = CGRect(x: CGFloat(mask.x) * compSize.width,
                                    y: CGFloat(mask.y) * compSize.height,
                                    width: CGFloat(mask.width) * compSize.width,
                                    height: CGFloat(mask.height) * compSize.height)
                let drawn = renderer.image { ctx in
                    UIColor.black.setFill()
                    ctx.fill(CGRect(origin: .zero, size: compSize))
                    UIColor.white.setFill()
                    let path = UIBezierPath()
                    if mask.shape == "pen" {
                        for (i, pt) in mask.points.enumerated() {
                            let p = CGPoint(x: CGFloat(pt.x) * compSize.width,
                                            y: CGFloat(pt.y) * compSize.height)
                            if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
                        }
                    } else if mask.shape == "triangle" {
                        path.move(to: CGPoint(x: uiRect.midX, y: uiRect.minY))
                        path.addLine(to: CGPoint(x: uiRect.maxX, y: uiRect.maxY))
                        path.addLine(to: CGPoint(x: uiRect.minX, y: uiRect.maxY))
                    } else {
                        path.move(to: CGPoint(x: uiRect.midX, y: uiRect.minY))
                        path.addLine(to: CGPoint(x: uiRect.maxX, y: uiRect.midY))
                        path.addLine(to: CGPoint(x: uiRect.midX, y: uiRect.maxY))
                        path.addLine(to: CGPoint(x: uiRect.minX, y: uiRect.midY))
                    }
                    path.close()
                    path.fill()
                }
                guard let cg = drawn.cgImage else { return image }
                maskImage = CIImage(cgImage: cg)
                    .cropped(to: CGRect(origin: .zero, size: compSize))
                polyMaskLock.lock()
                polyMaskStore(cacheKey, maskImage)
                polyMaskLock.unlock()
                }
            } else if mask.shape == "pen" {
                return image  // <3 points: no mask yet, never a surprise rectangle
            } else {
                maskImage = CIImage(color: .white).cropped(to: rect)
                    .composited(over: CIImage(color: .black)
                        .cropped(to: CGRect(origin: .zero, size: compSize)))
                    .cropped(to: CGRect(origin: .zero, size: compSize))
            }
            if mask.expansion != 0 {
                // Clamp first like feather: shrink sampled the
                // transparent outside-frame and drew a dark border
                // inside masks extending past the frame.
                let morph = mask.expansion > 0 ? "CIMorphologyMaximum" : "CIMorphologyMinimum"
                let clamped = filtered("CIAffineClamp", maskImage, [:])
                maskImage = filtered(morph, clamped,
                                     ["inputRadius": abs(mask.expansion)])
                    .cropped(to: CGRect(origin: .zero, size: compSize))
            }
            if mask.feather > 0 {
                // Clamp edges before blurring so masks touching the frame edge
                // don't darken at the border.
                let clamped = filtered("CIAffineClamp", maskImage, [:])
                maskImage = filtered("CIGaussianBlur", clamped,
                                     ["inputRadius": mask.feather])
                    .cropped(to: CGRect(origin: .zero, size: compSize))
            }
            if mask.invert {
                maskImage = filtered("CIColorInvert", maskImage, [:])
            }
            polyMaskLock.lock()
            polyMaskStore(finalKey, maskImage, byteOverride: 2_000_000)
            polyMaskLock.unlock()
        }
        let maskedResult: CIImage
        guard let blend = CIFilter(name: "CIBlendWithMask", parameters: [
            kCIInputImageKey: image,
            kCIInputBackgroundImageKey: CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0))
                .cropped(to: image.extent),
            kCIInputMaskImageKey: maskImage
        ]) else { return image }
        maskedResult = blend.outputImage ?? image
        if mask.opacity < 99.9 {
            // AE mask opacity: inside fades, outside stays hidden.
            let o = CGFloat(min(max(mask.opacity / 100, 0), 1))
            // Alpha only: CIColorMatrix works on unpremultiplied
            // values, so scaling RGB too squares the fade.
            return filtered("CIColorMatrix", maskedResult, [
                "inputRVector": CIVector(x: 1, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: 1, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: 1, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: o)
            ])
        }
        return maskedResult
    }

    // MARK: Blending + opacity
    static func blend(_ image: CIImage, over background: CIImage,
                      mode: String, opacity: Double) -> CIImage {
        var img = image
        let o = CGFloat(min(max(opacity.isFinite ? opacity : 0, 0), 1))
        if o < 0.999 {
            // Alpha only: CIColorMatrix operates on unpremultiplied
            // values and repremultiplies, so scaling RGB as well
            // squares opacity (half-opacity white over black
            // rendered 64, not 128 — SelfTest run aecap94).
            img = filtered("CIColorMatrix", img, [
                "inputRVector": CIVector(x: 1, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: 1, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: 1, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: o),
                "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 0)
            ])
        }
        let filterName: String?
        switch mode {
        case "multiply": filterName = "CIMultiplyBlendMode"
        case "screen": filterName = "CIScreenBlendMode"
        case "overlay": filterName = "CIOverlayBlendMode"
        case "softLight": filterName = "CISoftLightBlendMode"
        case "hardLight": filterName = "CIHardLightBlendMode"
        case "lighten": filterName = "CILightenBlendMode"
        case "darken": filterName = "CIDarkenBlendMode"
        case "difference": filterName = "CIDifferenceBlendMode"
        case "add": filterName = "CIAdditionCompositing"
        case "subtract": filterName = "CISubtractBlendMode"
        case "colorDodge": filterName = "CIColorDodgeBlendMode"
        case "colorBurn": filterName = "CIColorBurnBlendMode"
        case "exclusion": filterName = "CIExclusionBlendMode"
        case "divide": filterName = "CIDivideBlendMode"
        case "hue": filterName = "CIHueBlendMode"
        case "saturation": filterName = "CISaturationBlendMode"
        case "color": filterName = "CIColorBlendMode"
        case "luminosity": filterName = "CILuminosityBlendMode"
        default: filterName = nil
        }
        guard let filterName,
              let f = CIFilter(name: filterName, parameters: [
                kCIInputImageKey: img,
                kCIInputBackgroundImageKey: background
              ]),
              let out = f.outputImage else {
            return img.composited(over: background)
        }
        // CI blend filters already composite source over
        // background (PDF blend model); compositing again
        // double-applied alpha/color over non-opaque backgrounds.
        if mode == "add" {
            // Linear Dodge clamps per-layer in AE; raw addition
            // left alpha ~2 breaking later blends.
            return filtered("CIColorClamp", out, [
                "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1)])
        }
        return out
    }
}

extension EffectEngine {
    /// Parsed .cube cache (compositor renders off-main; lock-guarded).

    /// Preset cube Data, built once per preset (was rebuilt every frame).
    static func lutPresetData(_ index: Int) -> Data {
        lutFileCacheLock.lock()
        if let cached = lutPresetCache[index] {
            lutFileCacheLock.unlock()
            return cached
        }
        lutFileCacheLock.unlock()
        let cube = CubeLUT.preset(index)
        let data = cube.withUnsafeBufferPointer { Data(buffer: $0) }
        lutFileCacheLock.lock()
        if lutPresetCache.count >= 8, let k = lutPresetCache.keys.first { lutPresetCache[k] = nil }
        lutPresetCache[index] = data
        lutFileCacheLock.unlock()
        return data
    }

    /// .cube text decode: UTF-16/32 BOM files (older Windows
    /// tools) decoded as lossy UTF-8 became NUL-interleaved junk
    /// and the LUT silently did nothing.
    static func decodeCubeText(_ data: Data) -> String {
        let b = [UInt8](data.prefix(4))
        if b.count >= 4, (b[0] == 0xFF && b[1] == 0xFE && b[2] == 0 && b[3] == 0)
            || (b[0] == 0 && b[1] == 0 && b[2] == 0xFE && b[3] == 0xFF) {
            if let s = String(data: data, encoding: .utf32) { return s }
        }
        if b.count >= 2, (b[0] == 0xFF && b[1] == 0xFE)
            || (b[0] == 0xFE && b[1] == 0xFF) {
            if let s = String(data: data, encoding: .utf16) { return s }
        }
        return String(decoding: data, as: UTF8.self)
    }

    static func loadCube(fileName rawName: String) -> (size: Int, data: Data)? {
        guard let fileName = safeMediaFileName(rawName) else { return nil }
        let docs = FileManager.default.urls(for: .documentDirectory,
                                            in: .userDomainMask)[0]
        let url = docs.appendingPathComponent("Media", isDirectory: true)
            .appendingPathComponent(fileName)
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let fileSize = attrs?[.size] as? Int
        let stamp = "\(fileSize ?? -1)-\((attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? -1)"
        // Replaced .cube under same name must take effect: success
        // cache is only valid for the stamp it was parsed from.
        lutFileCacheLock.lock()
        if lutStampCache[fileName] == stamp, let cached = lutFileCache[fileName] {
            lutFileCacheLock.unlock()
            return cached
        }
        lutFileCacheLock.unlock()
        // Negative cache keyed by size+mtime: a corrupt/missing cube
        // must not re-read+re-parse every frame, but restoring or
        // replacing the file (new stamp) recovers automatically.
        lutFileCacheLock.lock()
        let knownBad = lutFailCache[fileName] == stamp
        lutFileCacheLock.unlock()
        if knownBad { return nil }
        guard let fileSize, fileSize <= 16_000_000,
              let raw = try? Data(contentsOf: url),
              // Lossy decode: a Latin-1 byte in a TITLE line must not
              // silently kill the whole LUT.
              let text = Optional(decodeCubeText(raw)),
              let parsed = CubeLUT.parse(text) else {
            lutFileCacheLock.lock()
            if lutFailCache.count >= 16, let k = lutFailCache.keys.first {
                lutFailCache[k] = nil
            }
            lutFailCache[fileName] = stamp
            lutFileCacheLock.unlock()
            return nil
        }
        // Convert to Data once: per-frame conversion copied up to
        // ~4MB (64^3 cube) on every render.
        let entry = (size: parsed.size,
                     data: parsed.rgba.withUnsafeBufferPointer { Data(buffer: $0) })
        lutFileCacheLock.lock()
        if lutFileCache.count >= 8, let k = lutFileCache.keys.first {
            lutFileCache[k] = nil  // bounded, evict one
            lutStampCache[k] = nil
        }
        lutFileCache[fileName] = entry
        lutStampCache[fileName] = stamp
        lutFileCacheLock.unlock()
        return entry
    }
}

import Foundation
import CoreImage
import UIKit

/// Original CoreImage implementations of the familiar effect set.
enum EffectEngine {

    static func apply(_ effect: JEEffect, to image: CIImage, localTime: Double,
                      layerDuration: Double, compSize: CGSize) -> CIImage {
        let extent = image.extent
        switch effect.type {
        case "gaussianBlur":
            return filtered("CIGaussianBlur", image,
                            ["inputRadius": effect.intensity]).cropped(to: extent)
        case "sharpen":
            return filtered("CISharpenLuminance", image,
                            ["inputSharpness": effect.intensity])
        case "glow":
            return filtered("CIBloom", image,
                            ["inputIntensity": effect.intensity,
                             "inputRadius": effect.secondary]).cropped(to: extent)
        case "brightnessContrast":
            return filtered("CIColorControls", image,
                            ["inputBrightness": effect.intensity / 200,
                             "inputContrast": effect.secondary / 100,
                             "inputSaturation": 1.0])
        case "hueSaturation":
            let hue = filtered("CIHueAdjust", image,
                               ["inputAngle": effect.intensity * Double.pi / 180])
            return filtered("CIColorControls", hue,
                            ["inputBrightness": 0, "inputContrast": 1,
                             "inputSaturation": effect.secondary / 100])
        case "tint":
            let color = UIColor(hue: CGFloat(effect.secondary.truncatingRemainder(dividingBy: 360) / 360),
                                saturation: 0.85, brightness: 0.9, alpha: 1)
            let mono = filtered("CIColorMonochrome", image,
                                ["inputColor": CIColor(color: color),
                                 "inputIntensity": effect.intensity / 100])
            return mono
        case "rgbSplit":
            return rgbSplit(image, offset: effect.intensity)
        case "vignette":
            return filtered("CIVignette", image,
                            ["inputIntensity": effect.intensity,
                             "inputRadius": effect.secondary])
        case "grain":
            return grain(image, amount: effect.intensity / 100, compSize: compSize, time: localTime)
        case "flash":
            let decay = max(0.05, effect.secondary)
            let alpha = (effect.intensity / 100) * max(0, 1 - localTime / decay)
            guard alpha > 0.001 else { return image }
            let white = CIImage(color: CIColor(red: 1, green: 1, blue: 1, alpha: CGFloat(alpha)))
                .cropped(to: CGRect(origin: .zero, size: compSize))
            // Clip to the layer's own alpha: a flash on a text/PNG layer
            // must not paint a full-frame white box.
            return alphaMasked(white, over: image)
        case "directionalBlur":
            return filtered("CIMotionBlur", image,
                            ["inputRadius": effect.intensity,
                             "inputAngle": effect.secondary * Double.pi / 180])
                .cropped(to: extent)
        case "twirl":
            let center = CIVector(x: compSize.width / 2, y: compSize.height / 2)
            return filtered("CITwirlDistortion", image,
                            ["inputCenter": center,
                             "inputRadius": effect.secondary,
                             "inputAngle": effect.intensity * Double.pi / 180])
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
            if effect.secondary > 0 {
                shadow = filtered("CIGaussianBlur", shadow,
                                  ["inputRadius": effect.secondary]).cropped(to: extent)
            }
            shadow = shadow.transformed(by: CGAffineTransform(
                translationX: effect.intensity * 0.6, y: -effect.intensity))
            let pad = effect.intensity + effect.secondary + 4
            return image.composited(over: shadow)
                .cropped(to: extent.insetBy(dx: -pad, dy: -pad))
        case "curves":
            let k = effect.intensity / 100 * 0.22
            return filtered("CIToneCurve", image, [
                "inputPoint0": CIVector(x: 0, y: 0),
                "inputPoint1": CIVector(x: 0.25, y: max(0, 0.25 - k)),
                "inputPoint2": CIVector(x: 0.5, y: 0.5),
                "inputPoint3": CIVector(x: 0.75, y: min(1, 0.75 + k)),
                "inputPoint4": CIVector(x: 1, y: 1)
            ])
        case "levels":
            let black = effect.intensity / 100
            let scale = 1 / max(0.1, 1 - black)
            var out = filtered("CIColorMatrix", image, [
                "inputRVector": CIVector(x: scale, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: scale, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: scale, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                "inputBiasVector": CIVector(x: -black * scale, y: -black * scale,
                                            z: -black * scale, w: 0)
            ])
            out = filtered("CIGammaAdjust", out, ["inputPower": effect.secondary])
            return out
        case "sepia":
            return filtered("CISepiaTone", image,
                            ["inputIntensity": effect.intensity / 100])
        case "invert":
            let inverted = filtered("CIColorInvert", image, [:])
            let amount = effect.intensity / 100
            if amount >= 0.999 { return inverted }
            return blend(inverted, over: image, mode: "normal", opacity: amount)
        case "posterize":
            return filtered("CIColorPosterize", image,
                            ["inputLevels": effect.intensity])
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
            return filtered("CIZoomBlur", image,
                            ["inputCenter": CIVector(x: compSize.width / 2, y: compSize.height / 2),
                             "inputAmount": effect.intensity]).cropped(to: extent)
        case "bokehBlur":
            return filtered("CIBokehBlur", image,
                            ["inputRadius": effect.intensity,
                             "inputRingAmount": 0.5, "inputRingSize": 0.1,
                             "inputSoftness": 1.0]).cropped(to: extent)
        case "unsharp":
            return filtered("CIUnsharpMask", image,
                            ["inputRadius": effect.secondary,
                             "inputIntensity": effect.intensity])
        case "deepGlow":
            return deepGlow(image, intensity: effect.intensity,
                            threshold: effect.secondary / 100, extent: extent)
        case "blackWhite":
            let bw = filtered("CIColorControls", image,
                              ["inputBrightness": 0, "inputContrast": 1.05,
                               "inputSaturation": 0])
            let amount = effect.intensity / 100
            return amount >= 0.999 ? bw : blend(bw, over: image, mode: "normal", opacity: amount)
        case "vibrance":
            return filtered("CIVibrance", image, ["inputAmount": effect.intensity])
        case "exposure":
            return filtered("CIExposureAdjust", image, ["inputEV": effect.intensity])
        case "temperature":
            return filtered("CITemperatureAndTint", image,
                            ["inputNeutral": CIVector(x: 6500, y: 0),
                             "inputTargetNeutral": CIVector(x: effect.intensity, y: 0)])
        case "threshold":
            return filtered("CIColorThreshold", image,
                            ["inputThreshold": effect.intensity / 100])
        case "findEdges":
            return filtered("CIEdges", image, ["inputIntensity": effect.intensity])
        case "kaleidoscope":
            return filtered("CIKaleidoscope", image,
                            ["inputCenter": CIVector(x: compSize.width / 2, y: compSize.height / 2),
                             "inputCount": max(2, effect.intensity.rounded()),
                             "inputAngle": effect.secondary * Double.pi / 180])
                .cropped(to: extent)
        case "mirrorTile":
            return filtered("CIFourfoldReflectedTile", image,
                            ["inputCenter": CIVector(x: compSize.width / 2, y: compSize.height / 2),
                             "inputAngle": effect.secondary * Double.pi / 180,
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
                             "inputScale": effect.intensity / 55])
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
            let color = UIColor(hue: CGFloat(effect.secondary.truncatingRemainder(dividingBy: 360) / 360),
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
            return top.composited(over: bottom.composited(over: image))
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
            let dip = max(0.05, effect.intensity)
            let edge = min(localTime, max(0, layerDuration - localTime))
            let alpha = max(0, 1 - edge / dip)
            guard alpha > 0.001 else { return image }
            let v: CGFloat = effect.secondary >= 0.5 ? 1 : 0
            let veil = CIImage(color: CIColor(red: v, green: v, blue: v, alpha: CGFloat(alpha)))
                .cropped(to: CGRect(origin: .zero, size: compSize))
            return veil.composited(over: image)
        case "whipPan":
            let decay = max(0.05, effect.secondary)
            let blur = effect.intensity * exp(-localTime / decay * 2.2)
            guard blur > 0.5 else { return image }
            return filtered("CIMotionBlur", image,
                            ["inputRadius": blur, "inputAngle": 0])
                .cropped(to: extent)
        case "strobe":
            let phase = (localTime * max(1, effect.intensity)).truncatingRemainder(dividingBy: 1)
            let depth = effect.secondary / 100
            let alpha = phase < 0.5 ? 1.0 : 1.0 - depth
            guard alpha < 0.999 else { return image }
            return blend(image, over: CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0))
                            .cropped(to: extent),
                         mode: "normal", opacity: alpha)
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
            "inputRVector": CIVector(x: scale, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: scale, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: scale, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputBiasVector": CIVector(x: -t * scale, y: -t * scale, z: -t * scale, w: 0)
        ])
        brights = brights.cropped(to: extent)
        var glow: CIImage? = nil
        for (radius, weight) in [(8.0, 0.55), (24.0, 0.35), (64.0, 0.25), (140.0, 0.16)] {
            // Downscale before big blurs: same look, far cheaper on iPhone 12.
            let ds: CGFloat = radius > 30 ? 0.25 : 0.5
            var layer = brights.transformed(by: CGAffineTransform(scaleX: ds, y: ds))
            layer = filtered("CIGaussianBlur", layer,
                             ["inputRadius": radius * Double(ds)])
            layer = layer.transformed(by: CGAffineTransform(scaleX: 1 / ds, y: 1 / ds))
                .cropped(to: extent)
            let weighted = blend(layer, over: CIImage(color: .black).cropped(to: extent),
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
        // Evolution: drift the noise field over time, blur to smooth blobs.
        let shift = CGFloat((time * 60).truncatingRemainder(dividingBy: 1024))
        var map = noise.transformed(by: CGAffineTransform(translationX: shift, y: shift * 0.6))
        map = map.cropped(to: CGRect(origin: .zero, size: compSize))
        map = filtered("CIGaussianBlur", filtered("CIAffineClamp", map, [:]),
                       ["inputRadius": max(1, size * 2)])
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
                                "inputColor0": CIColor(red: 0.5, green: 0.5, blue: 0.5),
                                "inputColor1": CIColor(red: 0.5, green: 1, blue: 0.5),
                                "inputWidth": max(10, width / 2),
                                "inputSharpness": 0.35])
        let shift = CGFloat((time * 120).truncatingRemainder(dividingBy: 1024))
        let map = stripes.transformed(by: CGAffineTransform(translationX: 0, y: shift))
            .cropped(to: CGRect(origin: .zero, size: compSize))
        return displacement(image, map: map, scale: height, extent: extent)
    }

    // MARK: 3D tilt via perspective transform
    private static func tilt3D(_ image: CIImage, rotateY: Double, rotateX: Double,
                               compSize: CGSize, extent: CGRect) -> CIImage {
        let w = compSize.width, h = compSize.height
        let insetY = CGFloat(abs(sin(rotateY * Double.pi / 180))) * h * 0.22
        let insetX = CGFloat(abs(sin(rotateX * Double.pi / 180))) * w * 0.22
        let leftInset = rotateY >= 0 ? insetY : 0
        let rightInset = rotateY >= 0 ? 0 : insetY
        let bottomInset = rotateX >= 0 ? insetX : 0
        let topInset = rotateX >= 0 ? 0 : insetX
        return filtered("CIPerspectiveTransform", image, [
            "inputTopLeft": CIVector(x: leftInset, y: h - topInset),
            "inputTopRight": CIVector(x: w - rightInset, y: h - topInset),
            "inputBottomRight": CIVector(x: w - rightInset, y: bottomInset),
            "inputBottomLeft": CIVector(x: leftInset, y: bottomInset)
        ]).cropped(to: extent)
    }

    // MARK: Luma key / choker
    private static func lumaKey(_ image: CIImage, threshold: Double,
                                softness: Double) -> CIImage {
        // Alpha = ramp(luminance): dark areas keyed out.
        let scale = 1 / max(0.01, softness)
        let bias = -(threshold - softness / 2) * scale
        return filtered("CIColorMatrix", image, [
            "inputRVector": CIVector(x: 1, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: 1, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: 1, w: 0),
            "inputAVector": CIVector(x: 0.2126 * scale, y: 0.7152 * scale,
                                     z: 0.0722 * scale, w: 0),
            "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: bias)
        ])
    }

    private static func choker(_ image: CIImage, amount: Double, extent: CGRect) -> CIImage {
        guard abs(amount) > 0.1 else { return image }
        // Morph the alpha channel, then re-apply as mask.
        var alpha = filtered("CIColorMatrix", image, [
            "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 0)
        ]).cropped(to: extent)
        let morph = amount > 0 ? "CIMorphologyMaximum" : "CIMorphologyMinimum"
        alpha = filtered(morph, filtered("CIAffineClamp", alpha, [:]),
                         ["inputRadius": abs(amount)]).cropped(to: extent)
        guard let f = CIFilter(name: "CIBlendWithAlphaMask", parameters: [
            kCIInputImageKey: image,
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
        let color = UIColor(hue: CGFloat(hue.truncatingRemainder(dividingBy: 360) / 360),
                            saturation: 0.9, brightness: 1, alpha: 1)
        let drift = CGFloat(sin(time * 0.7)) * compSize.width * 0.18
        guard let f = CIFilter(name: "CIRadialGradient", parameters: [
            "inputCenter": CIVector(x: compSize.width * 0.85 + drift, y: compSize.height * 0.9),
            "inputRadius0": 0,
            "inputRadius1": max(compSize.width, compSize.height) * 0.95,
            "inputColor0": CIColor(color: color),
            "inputColor1": CIColor(red: 0, green: 0, blue: 0, alpha: 0)
        ]), let leak = f.outputImage else { return image }
        return blend(leak.cropped(to: CGRect(origin: .zero, size: compSize)),
                     over: image, mode: "screen", opacity: intensity)
    }

    /// Composite `effectImage` over `image`, clipped to image's alpha.
    private static func alphaMasked(_ effectImage: CIImage, over image: CIImage) -> CIImage {
        guard let f = CIFilter(name: "CIBlendWithAlphaMask", parameters: [
            kCIInputImageKey: effectImage,
            kCIInputBackgroundImageKey: image,
            kCIInputMaskImageKey: image
        ]), let out = f.outputImage else {
            return effectImage.composited(over: image)
        }
        return out
    }

    // MARK: Chroma key (color-cube keying, cube cached per parameter set)
    private static var cubeCache: [String: Data] = [:]
    private static let cubeLock = NSLock()

    private static func chromaKey(_ image: CIImage, tolerance: Double,
                                  hueDegrees: Double) -> CIImage {
        let tol = min(max(tolerance, 0.01), 0.8)
        // Coarse quantization: keyframed tolerance must not rebuild the
        // 32^3 cube every frame.
        let key = "\(Int(tol * 40))-\(Int(hueDegrees / 5))"
        cubeLock.lock()
        var data = cubeCache[key]
        cubeLock.unlock()
        if data == nil {
            // Key color from hue at full saturation/value (green screen = 120°).
            var kr: CGFloat = 0, kg: CGFloat = 0, kb: CGFloat = 0
            UIColor(hue: CGFloat(hueDegrees.truncatingRemainder(dividingBy: 360) / 360),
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
            if cubeCache.count > 8 { cubeCache.removeAll() }
            cubeCache[key] = data
            cubeLock.unlock()
        }
        guard let data else { return image }
        return filtered("CIColorCube", image,
                        ["inputCubeDimension": 32, "inputCubeData": data])
    }

    private static func filtered(_ name: String, _ image: CIImage,
                                 _ params: [String: Any]) -> CIImage {
        guard let filter = CIFilter(name: name) else { return image }
        filter.setValue(image, forKey: kCIInputImageKey)
        for (k, v) in params { filter.setValue(v, forKey: k) }
        return filter.outputImage ?? image
    }

    private static func channel(_ image: CIImage, r: Bool, g: Bool, b: Bool) -> CIImage {
        filtered("CIColorMatrix", image, [
            "inputRVector": CIVector(x: r ? 1 : 0, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: g ? 1 : 0, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: b ? 1 : 0, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 0)
        ])
    }

    private static func rgbSplit(_ image: CIImage, offset: Double) -> CIImage {
        let extent = image.extent
        let r = channel(image, r: true, g: false, b: false)
            .transformed(by: CGAffineTransform(translationX: offset, y: 0))
        let g = channel(image, r: false, g: true, b: false)
        let b = channel(image, r: false, g: false, b: true)
            .transformed(by: CGAffineTransform(translationX: -offset, y: 0))
        var out = blend(r, over: g, mode: "screen", opacity: 1)
        out = blend(b, over: out, mode: "screen", opacity: 1)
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
        return alphaMasked(grained, over: image)
    }

    // MARK: Mask
    static func masked(_ image: CIImage, mask: JEMask, compSize: CGSize) -> CIImage {
        let rect = CGRect(x: mask.x * compSize.width,
                          y: (1 - mask.y - mask.height) * compSize.height,
                          width: mask.width * compSize.width,
                          height: mask.height * compSize.height)
        var maskImage: CIImage
        if mask.shape == "ellipse" {
            // Unit circle gradient scaled to the mask rect = true ellipse.
            guard let f = CIFilter(name: "CIRadialGradient", parameters: [
                "inputCenter": CIVector(x: 0, y: 0),
                "inputRadius0": 0.85,
                "inputRadius1": 1.0,
                "inputColor0": CIColor.white,
                "inputColor1": CIColor.black
            ]), let out = f.outputImage else { return image }
            maskImage = out
                .transformed(by: CGAffineTransform(scaleX: rect.width / 2, y: rect.height / 2)
                    .concatenating(CGAffineTransform(translationX: rect.midX, y: rect.midY)))
                .cropped(to: CGRect(origin: .zero, size: compSize))
        } else {
            maskImage = CIImage(color: .white).cropped(to: rect)
                .composited(over: CIImage(color: .black)
                    .cropped(to: CGRect(origin: .zero, size: compSize)))
        }
        if mask.expansion != 0 {
            let morph = mask.expansion > 0 ? "CIMorphologyMaximum" : "CIMorphologyMinimum"
            maskImage = filtered(morph, maskImage,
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
        let maskedResult: CIImage
        guard let blend = CIFilter(name: "CIBlendWithMask", parameters: [
            kCIInputImageKey: image,
            kCIInputBackgroundImageKey: CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0))
                .cropped(to: image.extent),
            kCIInputMaskImageKey: maskImage
        ]) else { return image }
        maskedResult = blend.outputImage ?? image
        if mask.opacity < 99.9 {
            return self.blend(maskedResult, over: image, mode: "normal",
                              opacity: mask.opacity / 100)
        }
        return maskedResult
    }

    // MARK: Blending + opacity
    static func blend(_ image: CIImage, over background: CIImage,
                      mode: String, opacity: Double) -> CIImage {
        var img = image
        let o = CGFloat(min(max(opacity, 0), 1))
        if o < 0.999 {
            // CoreImage is premultiplied: scale RGB with alpha or fades brighten.
            img = filtered("CIColorMatrix", img, [
                "inputRVector": CIVector(x: o, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: o, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: o, w: 0),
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
        // Blend modes ignore alpha edges; composite the result over background
        // using the layer alpha so transparent areas stay transparent.
        return out.composited(over: background)
    }
}

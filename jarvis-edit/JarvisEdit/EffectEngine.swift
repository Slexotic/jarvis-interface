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
        default:
            return image
        }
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

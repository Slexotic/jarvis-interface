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
            return white.composited(over: image)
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
            return image.composited(over: shadow)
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
        default:
            return image
        }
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
        return blend(n, over: image, mode: "overlay", opacity: amount * 0.55)
            .cropped(to: image.extent)
    }

    // MARK: Mask
    static func masked(_ image: CIImage, mask: JEMask, compSize: CGSize) -> CIImage {
        let rect = CGRect(x: mask.x * compSize.width,
                          y: (1 - mask.y - mask.height) * compSize.height,
                          width: mask.width * compSize.width,
                          height: mask.height * compSize.height)
        var maskImage: CIImage
        if mask.shape == "ellipse" {
            // Radial gradient approximates an ellipse mask.
            let center = CIVector(x: rect.midX, y: rect.midY)
            let radius = max(rect.width, rect.height) / 2
            guard let f = CIFilter(name: "CIRadialGradient", parameters: [
                "inputCenter": center,
                "inputRadius0": radius * 0.85,
                "inputRadius1": radius,
                "inputColor0": CIColor.white,
                "inputColor1": CIColor.black
            ]), let out = f.outputImage else { return image }
            maskImage = out.cropped(to: CGRect(origin: .zero, size: compSize))
        } else {
            maskImage = CIImage(color: .white).cropped(to: rect)
                .composited(over: CIImage(color: .black)
                    .cropped(to: CGRect(origin: .zero, size: compSize)))
        }
        if mask.feather > 0 {
            maskImage = filtered("CIGaussianBlur", maskImage,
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
        if opacity < 0.999 {
            img = filtered("CIColorMatrix", img, [
                "inputRVector": CIVector(x: 1, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: 1, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: 1, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: CGFloat(max(0, opacity))),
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

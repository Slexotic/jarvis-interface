import Foundation
import AVFoundation
import CoreImage
import UIKit

// MARK: - Composition building (preview and export share this exact path)

struct BuiltComposition {
    let composition: AVMutableComposition
    let videoComposition: AVMutableVideoComposition
    let audioMix: AVMutableAudioMix
    let duration: Double
    var warnings: [String] = []
}

enum CompositionBuilder {
    static func build(project: JEProject, renderScale: Double = 1,
                      mediaURL: (String) -> URL) -> BuiltComposition {
        let composition = AVMutableComposition()
        let totalDuration = project.duration
        var snapshots: [LayerSnapshot] = []
        var warnings: [String] = []
        var canvasTrackID: CMPersistentTrackID = kCMPersistentTrackID_Invalid
        var audioParams: [AVMutableAudioMixInputParameters] = []

        // Canvas track guarantees composition duration even for text-only projects.
        if let canvas = composition.addMutableTrack(withMediaType: .video,
                                                    preferredTrackID: kCMPersistentTrackID_Invalid) {
            canvas.insertEmptyTimeRange(CMTimeRange(start: .zero,
                                                    duration: CMTime(seconds: totalDuration, preferredTimescale: 600)))
            canvasTrackID = canvas.trackID
        }

        // Render order: back layer first. project.layers[0] is the front.
        let anySolo = project.layers.contains { $0.solo && $0.enabled }
        if anySolo && !project.layers.contains(where: {
            $0.solo && $0.enabled && $0.kind != .null && $0.kind != .adjustment
        }) {
            warnings.append("Solo is on for a Null/Adjustment layer — video layers are hidden")
        }
        for layer in project.layers.reversed()
        where layer.enabled && (!anySolo || layer.solo) {
            var snapshot = LayerSnapshot(layer: layer, trackID: kCMPersistentTrackID_Invalid,
                                         preferredTransform: .identity, textImage: nil)
            switch layer.kind {
            case .video:
                guard let fileName = layer.mediaFileName,
                      FileManager.default.fileExists(atPath: mediaURL(fileName).path) else {
                    warnings.append("Missing clip file for \(layer.name)")
                    continue
                }
                let asset = AVURLAsset(url: mediaURL(fileName))
                guard let srcVideo = asset.tracks(withMediaType: .video).first,
                      let track = composition.addMutableTrack(withMediaType: .video,
                                                              preferredTrackID: kCMPersistentTrackID_Invalid)
                else {
                    warnings.append("Could not read clip \(layer.name)")
                    continue
                }
                let assetDur = asset.duration.seconds
                let sourceLen = min(layer.duration * layer.speed,
                                    max(0, assetDur - layer.trimStart))
                guard sourceLen > 0.01 else { continue }
                let effectiveDuration = sourceLen / layer.speed
                let srcRange = CMTimeRange(start: CMTime(seconds: layer.trimStart, preferredTimescale: 600),
                                           duration: CMTime(seconds: sourceLen, preferredTimescale: 600))
                let insertAt = CMTime(seconds: layer.start, preferredTimescale: 600)
                do {
                    try track.insertTimeRange(srcRange, of: srcVideo, at: insertAt)
                    if abs(layer.speed - 1.0) > 0.001 {
                        track.scaleTimeRange(CMTimeRange(start: insertAt,
                                                         duration: CMTime(seconds: sourceLen, preferredTimescale: 600)),
                                             toDuration: CMTime(seconds: effectiveDuration, preferredTimescale: 600))
                    }
                } catch { continue }
                snapshot.trackID = track.trackID
                snapshot.preferredTransform = srcVideo.preferredTransform
                snapshot.layer.duration = effectiveDuration

                if !layer.muted, let srcAudio = asset.tracks(withMediaType: .audio).first,
                   let aTrack = composition.addMutableTrack(withMediaType: .audio,
                                                            preferredTrackID: kCMPersistentTrackID_Invalid) {
                    // Clamp to the audio track's own length: a short audio
                    // track must not discard all clip audio.
                    let audioAvail = max(0, srcAudio.timeRange.duration.seconds
                                         + srcAudio.timeRange.start.seconds
                                         - layer.trimStart)
                    let audioLen = min(sourceLen, audioAvail)
                    let audioRange = CMTimeRange(
                        start: CMTime(seconds: layer.trimStart, preferredTimescale: 600),
                        duration: CMTime(seconds: audioLen, preferredTimescale: 600))
                    do {
                        guard audioLen > 0.01 else { throw NSError(domain: "ae", code: 1) }
                        try aTrack.insertTimeRange(audioRange, of: srcAudio, at: insertAt)
                        if abs(layer.speed - 1.0) > 0.001 {
                            aTrack.scaleTimeRange(CMTimeRange(start: insertAt,
                                                              duration: CMTime(seconds: audioLen, preferredTimescale: 600)),
                                                  toDuration: CMTime(seconds: audioLen / layer.speed, preferredTimescale: 600))
                        }
                        let params = AVMutableAudioMixInputParameters(track: aTrack)
                        params.setVolume(Float(layer.volume), at: insertAt)
                        audioParams.append(params)
                    } catch { /* clip audio optional */ }
                }
            case .text:
                snapshot.textImage = TextRenderer.render(layer: layer, compSize: project.compSize)
            case .image:
                if let fileName = layer.mediaFileName {
                    snapshot.stillImage = CIImage(
                        contentsOf: mediaURL(fileName),
                        options: [.applyOrientationProperty: true])
                    if snapshot.stillImage == nil {
                        warnings.append("Missing image file for \(layer.name)")
                    }
                }
            case .adjustment, .solid, .null:
                break
            }
            snapshots.append(snapshot)
        }

        // Song / audio track
        if let audio = project.audio {
            let asset = AVURLAsset(url: mediaURL(audio.fileName))
            if let srcAudio = asset.tracks(withMediaType: .audio).first,
               let aTrack = composition.addMutableTrack(withMediaType: .audio,
                                                        preferredTrackID: kCMPersistentTrackID_Invalid) {
                let assetDur = min(asset.duration.seconds,
                                   srcAudio.timeRange.duration.seconds
                                   + srcAudio.timeRange.start.seconds)
                let len = min(max(0, assetDur - audio.trimStart),
                              max(0, totalDuration - audio.start))
                if len > 0.01 {
                    let range = CMTimeRange(start: CMTime(seconds: audio.trimStart, preferredTimescale: 600),
                                            duration: CMTime(seconds: len, preferredTimescale: 600))
                    let at = CMTime(seconds: audio.start, preferredTimescale: 600)
                    if (try? aTrack.insertTimeRange(range, of: srcAudio, at: at)) != nil {
                        let params = AVMutableAudioMixInputParameters(track: aTrack)
                        params.setVolume(Float(audio.volume), at: at)
                        audioParams.append(params)
                    }
                }
            }
        }

        // Segment instructions at layer boundaries so AVFoundation only
        // keeps decoders open for clips active in each segment — a long
        // sequential edit must not hold every track open at once.
        var breakpoints: Set<Double> = [0, totalDuration]
        for snap in snapshots {
            breakpoints.insert(min(max(snap.layer.start, 0), totalDuration))
            breakpoints.insert(min(max(snap.layer.end, 0), totalDuration))
        }
        let sortedPoints = breakpoints.sorted()
        var instructions: [JEInstruction] = []
        for i in 0..<(sortedPoints.count - 1) {
            let segStart = sortedPoints[i]
            let segEnd = sortedPoints[i + 1]
            guard segEnd - segStart > 0.001 else { continue }
            let mid = (segStart + segEnd) / 2
            let active = snapshots.filter { $0.layer.isActive(at: mid) }
            var ids: [NSNumber] = [NSNumber(value: canvasTrackID)]
            for snap in active where snap.trackID != kCMPersistentTrackID_Invalid {
                ids.append(NSNumber(value: snap.trackID))
            }
            instructions.append(JEInstruction(
                timeRange: CMTimeRange(
                    start: CMTime(seconds: segStart, preferredTimescale: 600),
                    duration: CMTime(seconds: segEnd - segStart, preferredTimescale: 600)),
                snapshots: active,
                allLayers: project.layers,
                compSize: project.compSize,
                trackIDs: ids))
        }
        if instructions.isEmpty {
            instructions = [JEInstruction(
                timeRange: CMTimeRange(start: .zero,
                                       duration: CMTime(seconds: totalDuration, preferredTimescale: 600)),
                snapshots: snapshots, allLayers: project.layers,
                compSize: project.compSize,
                trackIDs: [NSNumber(value: canvasTrackID)])]
        }

        let videoComposition = AVMutableVideoComposition()
        videoComposition.customVideoCompositorClass = JECompositor.self
        let scale = min(max(renderScale, 0.1), 1)
        videoComposition.renderSize = CGSize(
            width: max(2, (project.compSize.width * scale / 2).rounded() * 2),
            height: max(2, (project.compSize.height * scale / 2).rounded() * 2))
        videoComposition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(max(1, project.fps)))
        videoComposition.instructions = instructions

        let audioMix = AVMutableAudioMix()
        audioMix.inputParameters = audioParams

        return BuiltComposition(composition: composition,
                                videoComposition: videoComposition,
                                audioMix: audioMix,
                                duration: totalDuration,
                                warnings: warnings)
    }
}

// MARK: - Instruction

struct LayerSnapshot {
    var layer: JELayer
    var trackID: CMPersistentTrackID
    var preferredTransform: CGAffineTransform
    var textImage: CGImage?
    var stillImage: CIImage? = nil
}

final class JEInstruction: NSObject, AVVideoCompositionInstructionProtocol {
    var timeRange: CMTimeRange
    var enablePostProcessing: Bool = false
    var containsTweening: Bool = true
    var requiredSourceTrackIDs: [NSValue]?
    var passthroughTrackID: CMPersistentTrackID = kCMPersistentTrackID_Invalid

    let snapshots: [LayerSnapshot]
    let allLayers: [JELayer]   // parenting lookup incl. hidden/soloed-out parents
    let compSize: CGSize

    init(timeRange: CMTimeRange, snapshots: [LayerSnapshot], allLayers: [JELayer],
         compSize: CGSize, trackIDs: [NSNumber]) {
        self.timeRange = timeRange
        self.snapshots = snapshots
        self.allLayers = allLayers
        self.compSize = compSize
        self.requiredSourceTrackIDs = trackIDs
        super.init()
    }
}

// MARK: - Text pre-render (main thread, cached in the snapshot)

enum TextRenderer {
    private static let cache = NSCache<NSString, CGImage>()
    static func render(layer: JELayer, compSize: CGSize) -> CGImage? {
        let key = [layer.text, "\(layer.fontSize)", layer.textColorHex,
                   "\(layer.letterSpacing)", "\(layer.textStrokeWidth)",
                   "\(layer.textShadow)", layer.fontName, layer.textAlignment,
                   "\(Int(compSize.width))x\(Int(compSize.height))"]
            .joined(separator: "|") as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let rendered = renderUncached(layer: layer, compSize: compSize)
        if let rendered { cache.setObject(rendered, forKey: key) }
        return rendered
    }

    private static func renderUncached(layer: JELayer, compSize: CGSize) -> CGImage? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: compSize, format: format)
        let image = renderer.image { _ in
            let color = UIColor(hex: layer.textColorHex) ?? .white
            let font: UIFont
            switch layer.fontName {
            case "System Bold":
                font = UIFont.systemFont(ofSize: CGFloat(layer.fontSize), weight: .bold)
            case "System":
                font = UIFont.systemFont(ofSize: CGFloat(layer.fontSize), weight: .regular)
            case "Rounded Bold":
                let base = UIFont.systemFont(ofSize: CGFloat(layer.fontSize), weight: .bold)
                font = base.fontDescriptor.withDesign(.rounded)
                    .map { UIFont(descriptor: $0, size: CGFloat(layer.fontSize)) } ?? base
            case "Serif Bold":
                let base = UIFont.systemFont(ofSize: CGFloat(layer.fontSize), weight: .bold)
                font = base.fontDescriptor.withDesign(.serif)
                    .map { UIFont(descriptor: $0, size: CGFloat(layer.fontSize)) } ?? base
            case "Monospaced Bold":
                font = UIFont.monospacedSystemFont(ofSize: CGFloat(layer.fontSize), weight: .bold)
            default:
                font = UIFont.systemFont(ofSize: CGFloat(layer.fontSize), weight: .heavy)
            }
            let paragraph = NSMutableParagraphStyle()
            switch layer.textAlignment {
            case "left": paragraph.alignment = .left
            case "right": paragraph.alignment = .right
            default: paragraph.alignment = .center
            }
            paragraph.lineBreakMode = .byWordWrapping
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: color,
                .paragraphStyle: paragraph,
                .strokeColor: UIColor.black.withAlphaComponent(0.55),
                .strokeWidth: -max(0, layer.textStrokeWidth),
                .kern: layer.letterSpacing
            ]
            let text = layer.text as NSString
            let maxWidth = compSize.width * 0.92
            let bounds = text.boundingRect(
                with: CGSize(width: maxWidth, height: compSize.height),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: attrs, context: nil)
            let rect = CGRect(x: (compSize.width - bounds.width) / 2,
                              y: (compSize.height - bounds.height) / 2,
                              width: bounds.width, height: bounds.height)
            if layer.textShadow, let ctx = UIGraphicsGetCurrentContext() {
                ctx.saveGState()
                ctx.setShadow(offset: CGSize(width: 0, height: 6), blur: 14,
                              color: UIColor.black.withAlphaComponent(0.65).cgColor)
                text.draw(in: rect, withAttributes: attrs)
                ctx.restoreGState()
            } else {
                text.draw(in: rect, withAttributes: attrs)
            }
        }
        return image.cgImage
    }
}

extension UIColor {
    convenience init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt64(s, radix: 16) else { return nil }
        self.init(red: CGFloat((v >> 16) & 0xFF) / 255,
                  green: CGFloat((v >> 8) & 0xFF) / 255,
                  blue: CGFloat(v & 0xFF) / 255,
                  alpha: 1)
    }
}

// MARK: - Compositor

final class JECompositor: NSObject, AVVideoCompositing {
    private let ciContext = CIContext(options: [.workingColorSpace: CGColorSpaceCreateDeviceRGB()])
    private let rgbSpace = CGColorSpaceCreateDeviceRGB()
    private let queue = DispatchQueue(label: "jarvisedit.compositor", qos: .userInitiated)
    private var renderContext: AVVideoCompositionRenderContext?
    private var generation = 0
    private let generationLock = NSLock()

    var sourcePixelBufferAttributes: [String: Any]? {
        [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
    }
    var requiredPixelBufferAttributesForRenderContext: [String: Any] {
        [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
    }
    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {
        renderContext = newRenderContext
    }
    func cancelAllPendingVideoCompositionRequests() {
        generationLock.lock()
        generation += 1
        generationLock.unlock()
    }

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        generationLock.lock()
        let gen = generation
        generationLock.unlock()
        queue.async { [weak self] in
            guard let self else { request.finishCancelledRequest(); return }
            self.generationLock.lock()
            let cancelled = gen != self.generation
            self.generationLock.unlock()
            if cancelled {
                // Stale scrub/seek frame: skip the full render.
                request.finishCancelledRequest()
                return
            }
            guard let instruction = request.videoCompositionInstruction as? JEInstruction,
                  let output = request.renderContext.newPixelBuffer() else {
                request.finish(with: NSError(domain: "AECompositor", code: 1,
                                              userInfo: [NSLocalizedDescriptionKey:
                                                "Could not allocate render buffer"]))
                return
            }
            let time = request.compositionTime.seconds
            let image = self.renderFrame(instruction: instruction, time: time, request: request)
            let bounds = CGRect(origin: .zero, size: instruction.compSize)
            self.ciContext.render(image, to: output, bounds: bounds,
                                  colorSpace: self.rgbSpace)
            request.finish(withComposedVideoFrame: output)
        }
    }

    private func renderFrame(instruction: JEInstruction, time: Double,
                             request: AVAsynchronousVideoCompositionRequest) -> CIImage {
        let compSize = instruction.compSize
        let compRect = CGRect(origin: .zero, size: compSize)
        var composite = CIImage(color: .black).cropped(to: compRect)

        for snapshot in instruction.snapshots {
            let layer = snapshot.layer
            guard layer.isActive(at: time) else { continue }
            let local = time - layer.start

            let effects = layer.effects.map { layer.evaluatedEffect($0, atLocalTime: local) }
            if layer.kind == .adjustment {
                var adjusted = composite
                for effect in effects where effect.enabled {
                    adjusted = EffectEngine.apply(effect, to: adjusted, localTime: local,
                                                  layerDuration: layer.duration, compSize: compSize)
                }
                // Adjustment layers honour transform, mask, blend mode and
                // parenting like every other layer (UI offers all of them).
                var tr = layer.evaluatedTransform(atLocalTime: local)
                tr = Self.applyParent(tr, layer: layer, layers: instruction.allLayers,
                                      time: time, compSize: compSize)
                let isIdentity = abs(tr.positionX - compSize.width / 2) < 0.5
                    && abs(tr.positionY - compSize.height / 2) < 0.5
                    && abs(tr.scaleX - 100) < 0.01 && abs(tr.scaleY - 100) < 0.01
                    && abs(tr.rotation) < 0.01
                if !isIdentity {
                    adjusted = Self.transformed(adjusted, transform: tr,
                                                compSize: compSize,
                                                extraScale: 1, offset: .zero)
                }
                if let mask = layer.mask {
                    adjusted = EffectEngine.masked(adjusted, mask: mask, compSize: compSize)
                }
                let opacity = tr.opacity / 100
                if opacity < 0.999 || layer.blendMode != "normal" || !isIdentity
                    || layer.mask != nil {
                    adjusted = EffectEngine.blend(adjusted, over: composite,
                                                  mode: layer.blendMode, opacity: opacity)
                }
                composite = adjusted.cropped(to: compRect)
                continue
            }

            var source: CIImage?
            switch layer.kind {
            case .video:
                if let buffer = request.sourceFrame(byTrackID: snapshot.trackID) {
                    var img = CIImage(cvPixelBuffer: buffer)
                    if snapshot.preferredTransform != .identity {
                        img = img.transformed(by: snapshot.preferredTransform)
                        img = img.transformed(by: CGAffineTransform(translationX: -img.extent.origin.x,
                                                                    y: -img.extent.origin.y))
                    }
                    source = img
                }
            case .text:
                if let cg = snapshot.textImage { source = CIImage(cgImage: cg) }
            case .image:
                source = snapshot.stillImage
            case .solid:
                let c = CIColor(color: UIColor(hex: layer.solidColorHex) ?? .black)
                source = CIImage(color: c).cropped(to: compRect)
            case .adjustment, .null:
                source = nil
            }
            guard var img = source else { continue }

            // Transform (keyframes + shake / zoom-punch effect contributions)
            let tr = layer.evaluatedTransform(atLocalTime: local)
            var extraScale = 1.0
            var shakeOffset = CGPoint.zero
            var fadeOpacity = 1.0
            var spinExtra = 0.0
            for effect in effects where effect.enabled {
                switch effect.type {
                case "shake":
                    let step = max(1.0, effect.secondary)
                    let frame = floor(local * step)
                    shakeOffset.x += effect.intensity * (Self.hash(frame * 12.9898) - 0.5) * 2
                    shakeOffset.y += effect.intensity * (Self.hash(frame * 78.233) - 0.5) * 2
                case "zoomPunch":
                    let decay = max(0.05, effect.secondary)
                    extraScale *= 1 + (effect.intensity / 100) * exp(-local / decay * 2.2)
                case "slideIn":
                    let decay = max(0.05, effect.secondary)
                    shakeOffset.x -= effect.intensity * exp(-local / decay * 2.2)
                case "spinIn":
                    let decay = max(0.05, effect.secondary)
                    spinExtra += effect.intensity * exp(-local / decay * 2.2)
                case "fadeInOut":
                    let fade = max(0.05, effect.intensity)
                    fadeOpacity *= min(1, local / fade, max(0, (layer.duration - local) / fade))
                default:
                    break
                }
            }
            var effective = tr
            effective.rotation += spinExtra
            effective = Self.applyParent(effective, layer: layer,
                                         layers: instruction.allLayers, time: time,
                                         compSize: compSize)
            img = Self.transformed(img, transform: effective, compSize: compSize,
                                   extraScale: extraScale, offset: shakeOffset,
                                   aspectFit: layer.kind == .image)
            if layer.motionBlur {
                img = Self.motionBlurred(img, layer: layer, local: local, compSize: compSize)
            }

            // Pixel effects (shake/zoom/fade already applied geometrically)
            for effect in effects where effect.enabled
            && !["shake", "zoomPunch", "fadeInOut", "slideIn", "spinIn"].contains(effect.type) {
                img = EffectEngine.apply(effect, to: img, localTime: local,
                                         layerDuration: layer.duration, compSize: compSize)
            }

            if let mask = layer.mask {
                img = EffectEngine.masked(img, mask: mask, compSize: compSize)
            }

            let opacity = (effective.opacity / 100) * fadeOpacity
            composite = EffectEngine.blend(img, over: composite,
                                           mode: layer.blendMode, opacity: opacity)
                .cropped(to: compRect)
        }
        return composite
    }

    /// Aspect-fill source into the composition, then anchor/scale/rotate/position.
    /// Model position is in composition points from the top-left (tutorial style);
    /// CoreImage origin is bottom-left, so Y is flipped here.
    static func transformed(_ image: CIImage, transform tr: JETransform,
                            compSize: CGSize, extraScale: Double,
                            offset: CGPoint, aspectFit: Bool = false) -> CIImage {
        let src = image.extent.size
        guard src.width > 0, src.height > 0 else { return image }
        // Video fills the comp; still-image overlays fit (PNGs must not crop).
        let baseScale = aspectFit
            ? min(compSize.width / src.width, compSize.height / src.height)
            : max(compSize.width / src.width, compSize.height / src.height)
        let sx = baseScale * (tr.scaleX / 100) * extraScale
        let sy = baseScale * (tr.scaleY / 100) * extraScale
        let anchorPx = CGPoint(x: tr.anchorX * src.width,
                               y: (1 - tr.anchorY) * src.height)
        let pos = CGPoint(x: tr.positionX + offset.x,
                          y: compSize.height - tr.positionY - offset.y)
        let radians = CGFloat(-tr.rotation * Double.pi / 180)
        let t = CGAffineTransform(translationX: -anchorPx.x, y: -anchorPx.y)
            .concatenating(CGAffineTransform(scaleX: sx, y: sy))
            .concatenating(CGAffineTransform(rotationAngle: radians))
            .concatenating(CGAffineTransform(translationX: pos.x, y: pos.y))
        return image.transformed(by: t)
    }

    /// Parenting: child follows parent position/scale/rotation/opacity
    /// (null objects are the usual parent, like the tutorials).
    static func applyParent(_ tr: JETransform, layer: JELayer,
                            layers: [JELayer], time: Double,
                            compSize: CGSize, depth: Int = 0) -> JETransform {
        guard depth < 6, let parentID = layer.parentID,
              let parent = layers.first(where: { $0.id == parentID })
        else { return tr }
        let parentLocal = min(max(time - parent.start, 0), parent.duration)
        var p = parent.evaluatedTransform(atLocalTime: parentLocal)
        p = applyParent(p, layer: parent, layers: layers, time: time,
                        compSize: compSize, depth: depth + 1)
        var out = tr
        // Child position is treated as an offset from composition centre,
        // carried by the parent: parent at centre + child at centre = no shift,
        // moving/scaling/rotating the parent moves the child with it.
        let dx = (tr.positionX - compSize.width / 2) * p.scaleX / 100
        let dy = (tr.positionY - compSize.height / 2) * p.scaleY / 100
        let rad = p.rotation * Double.pi / 180
        out.positionX = p.positionX + dx * cos(rad) - dy * sin(rad)
        out.positionY = p.positionY + dx * sin(rad) + dy * cos(rad)
        out.scaleX = tr.scaleX * p.scaleX / 100
        out.scaleY = tr.scaleY * p.scaleY / 100
        out.rotation = tr.rotation + p.rotation
        out.opacity = tr.opacity * p.opacity / 100
        return out
    }

    /// Motion-blur approximation: directional blur along the layer's
    /// frame-to-frame movement (shutter-style, tutorials' toggle).
    static func motionBlurred(_ image: CIImage, layer: JELayer,
                              local: Double, compSize: CGSize) -> CIImage {
        let now = layer.evaluatedTransform(atLocalTime: local)
        let before = layer.evaluatedTransform(atLocalTime: max(0, local - 1.0 / 30.0))
        let dx = now.positionX - before.positionX
        let dy = now.positionY - before.positionY
        let dist = sqrt(dx * dx + dy * dy)
        guard dist > 2, let f = CIFilter(name: "CIMotionBlur") else { return image }
        f.setValue(image, forKey: kCIInputImageKey)
        f.setValue(min(60, dist * 0.8), forKey: "inputRadius")
        f.setValue(atan2(-dy, dx), forKey: "inputAngle")
        return (f.outputImage ?? image).cropped(to: CGRect(origin: .zero, size: compSize))
    }

    static func hash(_ v: Double) -> Double {
        let s = sin(v) * 43758.5453
        return s - floor(s)
    }
}

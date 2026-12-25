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
        // Track mattes: the layer above a matted layer is consumed as its
        // matte (not rendered standalone), like the tutorials.
        var matteSourceID: [UUID: UUID] = [:]
        var consumedIDs: Set<UUID> = []
        for i in project.layers.indices
        where project.layers[i].matteMode != "none" && i > 0 {
            matteSourceID[project.layers[i].id] = project.layers[i - 1].id
            consumedIDs.insert(project.layers[i - 1].id)
        }
        for layer in project.layers.reversed()
        where (layer.enabled && (!anySolo || layer.solo))
            || consumedIDs.contains(layer.id) {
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
                        Self.applyFades(params, start: layer.start,
                                        duration: effectiveDuration,
                                        volume: layer.volume,
                                        fadeIn: layer.audioFadeIn,
                                        fadeOut: layer.audioFadeOut)
                        audioParams.append(params)
                    } catch { /* clip audio optional */ }
                }
            case .text:
                snapshot.textImage = TextRenderer.render(layer: layer, compSize: project.compSize)
            case .shape:
                snapshot.textImage = ShapeRenderer.render(layer: layer, compSize: project.compSize)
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
                        Self.applyFades(params, start: audio.start, duration: len,
                                        volume: audio.volume,
                                        fadeIn: audio.fadeIn, fadeOut: audio.fadeOut)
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
        // Attach matte snapshots to their base layers.
        let snapshotByID = Dictionary(uniqueKeysWithValues: snapshots.map { ($0.layer.id, $0) })
        for i in snapshots.indices {
            if let srcID = matteSourceID[snapshots[i].layer.id],
               let matte = snapshotByID[srcID] {
                snapshots[i].matteLayer = matte.layer
                snapshots[i].matteTrackID = matte.trackID
                snapshots[i].mattePreferredTransform = matte.preferredTransform
                snapshots[i].matteTextImage = matte.textImage
                snapshots[i].matteStillImage = matte.stillImage
            }
        }
        let sortedPoints = breakpoints.sorted()
        var instructions: [JEInstruction] = []
        for i in 0..<(sortedPoints.count - 1) {
            let segStart = sortedPoints[i]
            let segEnd = sortedPoints[i + 1]
            guard segEnd - segStart > 0.001 else { continue }
            let mid = (segStart + segEnd) / 2
            let active = snapshots.filter {
                $0.layer.isActive(at: mid) && !consumedIDs.contains($0.layer.id)
            }
            var ids: [NSNumber] = [NSNumber(value: canvasTrackID)]
            for snap in active {
                if snap.trackID != kCMPersistentTrackID_Invalid {
                    ids.append(NSNumber(value: snap.trackID))
                }
                if snap.matteTrackID != kCMPersistentTrackID_Invalid {
                    ids.append(NSNumber(value: snap.matteTrackID))
                }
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

extension CompositionBuilder {
    static func applyFades(_ params: AVMutableAudioMixInputParameters,
                           start: Double, duration: Double, volume: Double,
                           fadeIn: Double, fadeOut: Double) {
        let vol = Float(min(max(volume, 0), 1))
        if fadeIn > 0.01 {
            let d = min(fadeIn, duration)
            params.setVolumeRamp(fromStartVolume: 0, toEndVolume: vol,
                                 timeRange: CMTimeRange(
                                    start: CMTime(seconds: start, preferredTimescale: 600),
                                    duration: CMTime(seconds: d, preferredTimescale: 600)))
        }
        if fadeOut > 0.01 {
            let d = min(fadeOut, duration)
            params.setVolumeRamp(fromStartVolume: vol, toEndVolume: 0,
                                 timeRange: CMTimeRange(
                                    start: CMTime(seconds: start + duration - d,
                                                  preferredTimescale: 600),
                                    duration: CMTime(seconds: d, preferredTimescale: 600)))
        }
    }
}

// MARK: - Instruction

struct LayerSnapshot {
    var layer: JELayer
    var trackID: CMPersistentTrackID
    var preferredTransform: CGAffineTransform
    var textImage: CGImage?
    var stillImage: CIImage? = nil
    // Track matte source (layer above), consumed by this layer.
    var matteLayer: JELayer? = nil
    var matteTrackID: CMPersistentTrackID = kCMPersistentTrackID_Invalid
    var mattePreferredTransform: CGAffineTransform = .identity
    var matteTextImage: CGImage? = nil
    var matteStillImage: CIImage? = nil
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

    /// Per-character text animator (range-selector style presets).
    /// progress 0...1 across the animation; characters stagger in.
    static func renderAnimated(layer: JELayer, compSize: CGSize,
                               progress: Double) -> CGImage? {
        let step = Int((min(max(progress, 0), 1) * 50).rounded())
        let key = ["anim", layer.textAnim, "\(step)", layer.text,
                   "\(layer.fontSize)", layer.textColorHex, layer.fontName,
                   "\(layer.letterSpacing)", "\(layer.textStrokeWidth)",
                   "\(Int(compSize.width))x\(Int(compSize.height))"]
            .joined(separator: "|") as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: compSize, format: format)
        let p = Double(step) / 50
        let image = renderer.image { ctx in
            let color = UIColor(hex: layer.textColorHex) ?? .white
            let font = font(for: layer)
            let chars = Array(layer.text)
            guard !chars.isEmpty else { return }
            let widths: [CGFloat] = chars.map { ch in
                (String(ch) as NSString).size(withAttributes: [
                    .font: font, .kern: layer.letterSpacing]).width
            }
            let totalW = widths.reduce(0, +)
            var x = (compSize.width - totalW) / 2
            let baseY = compSize.height / 2 - font.lineHeight / 2
            for (i, ch) in chars.enumerated() {
                let start = chars.count > 1
                    ? Double(i) / Double(chars.count) * 0.7 : 0
                let local = min(max((p - start) / 0.3, 0), 1)
                let eased = local * local * (3 - 2 * local)
                var alpha = eased
                var dy: CGFloat = 0
                var scale: CGFloat = 1
                switch layer.textAnim {
                case "typewriter":
                    alpha = local > 0 ? 1 : 0
                case "rise":
                    dy = CGFloat(1 - eased) * font.pointSize * 0.9
                case "bounce":
                    let osc = cos(local * Double.pi * 2.5) * exp(-local * 3)
                    scale = CGFloat(max(0.05, 1 + 0.55 * osc * (1 - local)))
                    dy = CGFloat(1 - eased) * font.pointSize * 0.4
                default:
                    break
                }
                if alpha > 0.003 {
                    ctx.cgContext.saveGState()
                    ctx.cgContext.setAlpha(CGFloat(alpha))
                    let cx = x + widths[i] / 2
                    let cy = baseY + dy + font.lineHeight / 2
                    ctx.cgContext.translateBy(x: cx, y: cy)
                    ctx.cgContext.scaleBy(x: scale, y: scale)
                    ctx.cgContext.translateBy(x: -cx, y: -cy)
                    (String(ch) as NSString).draw(
                        at: CGPoint(x: x, y: baseY + dy),
                        withAttributes: [
                            .font: font, .foregroundColor: color,
                            .strokeColor: UIColor.black.withAlphaComponent(0.55),
                            .strokeWidth: -max(0, layer.textStrokeWidth),
                            .kern: layer.letterSpacing])
                    ctx.cgContext.restoreGState()
                }
                x += widths[i]
            }
        }
        if let cg = image.cgImage { cache.setObject(cg, forKey: key) }
        return image.cgImage
    }

    static func font(for layer: JELayer) -> UIFont {
        switch layer.fontName {
        case "System Bold":
            return UIFont.systemFont(ofSize: CGFloat(layer.fontSize), weight: .bold)
        case "System":
            return UIFont.systemFont(ofSize: CGFloat(layer.fontSize), weight: .regular)
        case "Rounded Bold":
            let base = UIFont.systemFont(ofSize: CGFloat(layer.fontSize), weight: .bold)
            return base.fontDescriptor.withDesign(.rounded)
                .map { UIFont(descriptor: $0, size: CGFloat(layer.fontSize)) } ?? base
        case "Serif Bold":
            let base = UIFont.systemFont(ofSize: CGFloat(layer.fontSize), weight: .bold)
            return base.fontDescriptor.withDesign(.serif)
                .map { UIFont(descriptor: $0, size: CGFloat(layer.fontSize)) } ?? base
        case "Monospaced Bold":
            return UIFont.monospacedSystemFont(ofSize: CGFloat(layer.fontSize), weight: .bold)
        default:
            return UIFont.systemFont(ofSize: CGFloat(layer.fontSize), weight: .heavy)
        }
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

// MARK: - Shape layer rendering (rect / ellipse / star, fill + stroke)

enum ShapeRenderer {
    private static let cache = NSCache<NSString, CGImage>()
    static func render(layer: JELayer, compSize: CGSize) -> CGImage? {
        let key = [layer.shapeType, layer.solidColorHex, layer.textColorHex,
                   "\(layer.shapeStrokeWidth)",
                   "\(Int(compSize.width))x\(Int(compSize.height))"]
            .joined(separator: "|") as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: compSize, format: format)
        let image = renderer.image { ctx in
            let w = compSize.width * 0.62
            let h = compSize.height * 0.36
            let rect = CGRect(x: (compSize.width - w) / 2,
                              y: (compSize.height - h) / 2, width: w, height: h)
            let path: UIBezierPath
            switch layer.shapeType {
            case "ellipse":
                path = UIBezierPath(ovalIn: rect)
            case "star":
                path = UIBezierPath()
                let cx = rect.midX, cy = rect.midY
                let outer = min(w, h) / 2
                let inner = outer * 0.45
                for i in 0..<10 {
                    let r = i % 2 == 0 ? outer : inner
                    let angle = -Double.pi / 2 + Double(i) * Double.pi / 5
                    let pt = CGPoint(x: cx + CGFloat(cos(angle)) * r,
                                     y: cy + CGFloat(sin(angle)) * r)
                    if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
                }
                path.close()
            default:
                path = UIBezierPath(roundedRect: rect, cornerRadius: 28)
            }
            (UIColor(hex: layer.solidColorHex) ?? .white).setFill()
            path.fill()
            if layer.shapeStrokeWidth > 0 {
                path.lineWidth = CGFloat(layer.shapeStrokeWidth)
                (UIColor(hex: layer.textColorHex) ?? .white).setStroke()
                path.stroke()
            }
            _ = ctx
        }
        if let cg = image.cgImage { cache.setObject(cg, forKey: key) }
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
                // Geometric effects first: Shake/Wiggle/Zoom on an adjustment
                // layer is the classic tutorial move and must move the frame.
                var geo = GeometricEffects.Contribution()
                for effect in effects where effect.enabled
                && GeometricEffects.geometricTypes.contains(effect.type) {
                    let c = GeometricEffects.contribution(
                        type: effect.type, intensity: effect.intensity,
                        secondary: effect.secondary, local: local,
                        duration: layer.duration)
                    geo.offsetX += c.offsetX; geo.offsetY += c.offsetY
                    geo.extraScale *= c.extraScale; geo.rotation += c.rotation
                    geo.opacity *= c.opacity
                }
                if geo.offsetX != 0 || geo.offsetY != 0 || geo.extraScale != 1
                    || geo.rotation != 0 {
                    var gt = JETransform()
                    gt.positionX = compSize.width / 2
                    gt.positionY = compSize.height / 2
                    gt.rotation = geo.rotation
                    adjusted = Self.transformed(
                        adjusted, transform: gt, compSize: compSize,
                        extraScale: geo.extraScale,
                        offset: CGPoint(x: geo.offsetX, y: geo.offsetY))
                        .cropped(to: compRect)
                }
                for effect in effects where effect.enabled
                && !GeometricEffects.geometricTypes.contains(effect.type) {
                    adjusted = EffectEngine.apply(effect, to: adjusted, localTime: local,
                                                  layerDuration: layer.duration, compSize: compSize)
                }
                if geo.opacity < 0.999 {
                    adjusted = EffectEngine.blend(adjusted, over: composite,
                                                  mode: "normal", opacity: geo.opacity)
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
                if layer.textAnim != "none" {
                    let animDur = min(layer.duration, 1.2)
                    let progress = animDur > 0 ? min(1, local / animDur) : 1
                    if let cg = TextRenderer.renderAnimated(layer: layer,
                                                            compSize: compSize,
                                                            progress: progress) {
                        source = CIImage(cgImage: cg)
                    }
                } else if let cg = snapshot.textImage {
                    source = CIImage(cgImage: cg)
                }
            case .shape:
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
            for effect in effects where effect.enabled
            && GeometricEffects.geometricTypes.contains(effect.type) {
                let c = GeometricEffects.contribution(
                    type: effect.type, intensity: effect.intensity,
                    secondary: effect.secondary, local: local,
                    duration: layer.duration)
                shakeOffset.x += c.offsetX
                shakeOffset.y += c.offsetY
                extraScale *= c.extraScale
                spinExtra += c.rotation
                fadeOpacity *= c.opacity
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
            && !GeometricEffects.geometricTypes.contains(effect.type) {
                img = EffectEngine.apply(effect, to: img, localTime: local,
                                         layerDuration: layer.duration, compSize: compSize)
            }

            if let mask = layer.mask {
                img = EffectEngine.masked(img, mask: mask, compSize: compSize)
            }

            if layer.matteMode != "none", let matteLayer = snapshot.matteLayer {
                if let matteImage = Self.matteSourceImage(
                    snapshot: snapshot, matteLayer: matteLayer, time: time,
                    request: request, compSize: compSize,
                    allLayers: instruction.allLayers) {
                    img = Self.applyTrackMatte(img, matte: matteImage,
                                               mode: layer.matteMode,
                                               compSize: compSize)
                }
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
        return tr.parented(by: p, compWidth: compSize.width,
                           compHeight: compSize.height)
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

    /// Render the track-matte source layer's image (consumed, not composited).
    static func matteSourceImage(snapshot: LayerSnapshot, matteLayer: JELayer,
                                 time: Double,
                                 request: AVAsynchronousVideoCompositionRequest,
                                 compSize: CGSize, allLayers: [JELayer]) -> CIImage? {
        var source: CIImage?
        switch matteLayer.kind {
        case .video:
            if let buffer = request.sourceFrame(byTrackID: snapshot.matteTrackID) {
                var img = CIImage(cvPixelBuffer: buffer)
                if snapshot.mattePreferredTransform != .identity {
                    img = img.transformed(by: snapshot.mattePreferredTransform)
                    img = img.transformed(by: CGAffineTransform(
                        translationX: -img.extent.origin.x,
                        y: -img.extent.origin.y))
                }
                source = img
            }
        case .text, .shape:
            if let cg = snapshot.matteTextImage { source = CIImage(cgImage: cg) }
        case .image:
            source = snapshot.matteStillImage
        case .solid:
            let c = CIColor(color: UIColor(hex: matteLayer.solidColorHex) ?? .white)
            source = CIImage(color: c).cropped(
                to: CGRect(origin: .zero, size: compSize))
        case .adjustment, .null:
            source = nil
        }
        guard let img = source else { return nil }
        let local = min(max(time - matteLayer.start, 0), matteLayer.duration)
        var tr = matteLayer.evaluatedTransform(atLocalTime: local)
        tr = applyParent(tr, layer: matteLayer, layers: allLayers,
                         time: time, compSize: compSize)
        return transformed(img, transform: tr, compSize: compSize,
                           extraScale: 1, offset: .zero,
                           aspectFit: matteLayer.kind == .image)
    }

    static func applyTrackMatte(_ image: CIImage, matte: CIImage,
                                mode: String, compSize: CGSize) -> CIImage {
        let compRect = CGRect(origin: .zero, size: compSize)
        let clear = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0))
            .cropped(to: compRect)
        func filtered(_ name: String, _ img: CIImage,
                      _ params: [String: Any]) -> CIImage {
            guard let f = CIFilter(name: name) else { return img }
            f.setValue(img, forKey: kCIInputImageKey)
            for (k, v) in params { f.setValue(v, forKey: k) }
            return f.outputImage ?? img
        }
        switch mode {
        case "alpha", "alphaInvert":
            var mask = matte
            if mode == "alphaInvert" {
                mask = filtered("CIColorMatrix", mask, [
                    "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                    "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                    "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                    "inputAVector": CIVector(x: 0, y: 0, z: 0, w: -1),
                    "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1)
                ])
            }
            guard let f = CIFilter(name: "CIBlendWithAlphaMask", parameters: [
                kCIInputImageKey: image,
                kCIInputBackgroundImageKey: clear,
                kCIInputMaskImageKey: mask
            ]), let out = f.outputImage else { return image }
            return out.cropped(to: compRect)
        case "luma", "lumaInvert":
            var mask = filtered("CIColorControls", matte,
                                ["inputBrightness": 0, "inputContrast": 1,
                                 "inputSaturation": 0])
            if mode == "lumaInvert" {
                mask = filtered("CIColorInvert", mask, [:])
            }
            guard let f = CIFilter(name: "CIBlendWithMask", parameters: [
                kCIInputImageKey: image,
                kCIInputBackgroundImageKey: clear,
                kCIInputMaskImageKey: mask.cropped(to: compRect)
            ]), let out = f.outputImage else { return image }
            return out.cropped(to: compRect)
        default:
            return image
        }
    }

    static func hash(_ v: Double) -> Double {
        let s = sin(v) * 43758.5453
        return s - floor(s)
    }
}

import Foundation
import UIKit
import AVFoundation

enum SelfTest {
    static func runIfRequested() {
        guard ProcessInfo.processInfo.arguments.contains("-capSelfTest") else { return }
        Task { @MainActor in await run() }
    }

    @MainActor
    private static func run() async {
        var lines = ["SELFTEST RUNNING"]
        var failures = 0
        func check(_ name: String, _ ok: Bool) {
            lines.append("\(ok ? "PASS" : "FAIL") \(name)")
            if !ok { failures += 1 }
        }
        // Speed curves monotonic-ish endpoints.
        for curve in SpeedCurve.allCases {
            check("curve \(curve.rawValue) endpoints",
                  abs(curve.map(0)) < 0.01 && abs(curve.map(1) - 1) < 0.05)
        }
        // Clip duration / source mapping.
        var clip = Clip(fileName: "x.mp4", name: "x", isImage: false, sourceDuration: 10)
        clip.trimStart = 2; clip.trimEnd = 8; clip.speed = 2
        check("clip duration", abs(clip.duration - 3) < 0.001)
        check("clip source start", abs(clip.sourceTime(atLocal: 0) - 2) < 0.01)
        clip.reverse = true
        check("clip reverse", abs(clip.sourceTime(atLocal: 0) - 8) < 0.01)
        // Project math.
        var project = CapProject()
        project.clips = [clip, clip]
        check("project duration", abs(project.duration - 6) < 0.001)
        check("clip index", project.clipIndex(at: 4)?.index == 1)
        // Transition overlap math (audio/export timing depends on it).
        var overlapProject = CapProject()
        var oc1 = Clip(fileName: "a.mp4", name: "a", isImage: false, sourceDuration: 4)
        oc1.transition = .fade; oc1.transitionDuration = 1
        overlapProject.clips = [oc1,
            Clip(fileName: "b.mp4", name: "b", isImage: false, sourceDuration: 4)]
        check("transition overlap", abs(overlapProject.duration - 7) < 0.001
              && abs(overlapProject.clipStart(1) - 3) < 0.001)
        // Keyframe interpolation.
        let kfs = [Keyframe(time: 0, x: 0, y: 0, scale: 1, rotation: 0, opacity: 0),
                   Keyframe(time: 2, x: 1, y: 1, scale: 2, rotation: 90, opacity: 1)]
        let mid = interpolateKeyframes(kfs, at: 1,
            fallback: (0.5, 0.5, 1, 0, 1))
        check("keyframe mid", abs(mid.x - 0.5) < 0.01 && abs(mid.opacity - 0.5) < 0.01)
        // Rotation interpolates the short way across -180/180.
        let wrapKfs = [Keyframe(time: 0, x: 0.5, y: 0.5, scale: 1,
                                rotation: 170, opacity: 1),
                       Keyframe(time: 2, x: 0.5, y: 0.5, scale: 1,
                                rotation: -170, opacity: 1)]
        let wrapMid = interpolateKeyframes(wrapKfs, at: 1,
                                           fallback: (0.5, 0.5, 1, 0, 1))
        check("keyframe rotation wrap",
              abs(abs(wrapMid.rotation) - 180) < 0.01)
        check("tts helpers",
              ttsSpeakableText(typed: "", selectedKind: .sticker,
                               selectedText: "Text").isEmpty
              && ttsClampedRate(2) == 0.7
              && ttsRenderTimeoutSeconds(
                  text: String(repeating: "a", count: 1300),
                  rate: 0.3) > 200)
        // Catalogs non-empty (all free).
        check("transitions catalog", TransitionKind.allCases.count >= 18)
        check("filters catalog", FilterKind.allCases.count >= 18)
        check("effects catalog", EffectKind.allCases.count >= 24)
        check("animations catalog", AnimationKind.allCases.count >= 12)
        check("text styles", TextStylePreset.all.count >= 10)
        check("stickers", StickerCatalog.symbols.count >= 30)
        // Render a frame with text overlay (no media needed).
        project.clips = []
        project.overlays = [Overlay(kind: .text, text: "Cap", start: 0, duration: 2)]
        let docs = FileManager.default.urls(for: .documentDirectory,
                                            in: .userDomainMask)[0]
        let frame = CapRenderer.shared.frame(project: project, at: 0.5, scale: 0.25) {
            docs.appendingPathComponent("media").appendingPathComponent($0)
        }
        check("render text frame", frame != nil)
        // Codable round trip.
        let data = try? JSONEncoder().encode(project)
        let back = data.flatMap { try? JSONDecoder().decode(CapProject.self, from: $0) }
        check("project codable", back?.overlays.count == 1)
        // Legacy save (missing fields, unknown enum) must still decode.
        let legacy = #"{"name":"Old","clips":[{"fileName":"a.mp4","name":"a","sourceDuration":5,"transition":"Bogus"}]}"#
        let legacyProject = try? JSONDecoder().decode(
            CapProject.self, from: Data(legacy.utf8))
        check("legacy project decode",
              legacyProject?.clips.first?.transition == TransitionKind.none
              && legacyProject?.fps == 30)

        check("caption timeline map", abs(captionTimelineTime(
            source: 7, trimStart: 2, speed: 2, timelineStart: 3) - 5.5) < 0.001)
        // SRT/WebVTT import + export round trip (mirror of unit tests).
        let srtParsed = parseCaptions(
            "2\r\n00:00:04,000 --> 00:00:06,500 X1:10\r\n<i>Second</i> line\r\n\r\n"
            + "1\r\n00:00:01,000 --> 00:00:04,500\r\nFirst &amp; foremost\r\n")
        check("srt parse sort/clamp/tags", srtParsed.count == 2
              && srtParsed[0].end == 4
              && srtParsed[0].text == "First & foremost"
              && srtParsed[1].text == "Second line")
        let vttParsed = parseCaptions(
            "WEBVTT\n\nNOTE\nskip 00:00:99.000 --> nope\n\n"
            + "00:01.500 --> 00:03.000 align:center\n<v A>Hello</v> world\n")
        check("vtt parse header/note/settings", vttParsed.count == 1
              && abs(vttParsed[0].start - 1.5) < 0.001
              && vttParsed[0].text == "Hello world")
        let exportLines: [CaptionLine] = [(0, 1.5, "Hello world"),
                                          (59.9996, 61, "Edge"),
                                          (3661.5, 3663.25, "Hour")]
        let vttBack = parseCaptions(formatVTT(exportLines))
        check("caption format ms edge",
              formatSRT(exportLines).contains("00:01:00,000 --> 00:01:01,000")
              && formatVTT(exportLines).contains("01:01:01.500 --> 01:01:03.250")
              && parseCaptions(formatSRT(exportLines)).count == 3
              && vttBack.count == 3 && vttBack[1].start == 60)
        check("karaoke word index",
              karaokeWordIndex(elapsed: 0.9, duration: 5,
                               words: ["a", "bbbb"]) == 0
              && karaokeWordIndex(elapsed: 1, duration: 5,
                                  words: ["a", "bbbb"]) == 1
              && karaokeWordIndex(elapsed: 99, duration: 5,
                                  words: ["a", "bbbb"]) == 1
              && karaokeWordIndex(elapsed: 1, duration: 5,
                                  words: []) == nil)
        let legacyOverlay = try? JSONDecoder().decode(
            Overlay.self, from: Data(#"{"kind":"caption","text":"hi"}"#.utf8))
        check("legacy overlay karaoke off", legacyOverlay?.karaoke == false)
        // Timeline gesture math: trim handles, snapping, lanes.
        var tc = Clip(fileName: "t.mp4", name: "t", isImage: false, sourceDuration: 10)
        tc.trimStart = 2; tc.trimEnd = 8; tc.speed = 2
        tc.applyTrim(leftEdge: true, outputDelta: 0.5)
        check("trim handle speed-scaled", abs(tc.trimStart - 3) < 0.001)
        tc.reverse = true
        tc.applyTrim(leftEdge: true, outputDelta: 0.5)
        check("reverse trim handle edge", abs((tc.trimEnd ?? 0) - 7) < 0.001)
        check("snap + lanes", snappedTime(2.05, targets: [2], threshold: 0.1) == 2
              && timelineLanes([(0, 3), (1, 2), (3, 4)]) == [0, 1, 0])
        var at = AudioTrack(fileName: "m.mp3", name: "m", sourceDuration: 20)
        at.trimStart = 5; at.trimEnd = 15; at.speed = 2
        check("audio trim duration", abs(at.duration - 5) < 0.001)
        // Preview drag on a keyframed overlay writes a keyframe at
        // the playhead (base values are ignored by the renderer).
        var dragO = Overlay(kind: .text, text: "Hi", start: 0, duration: 4)
        dragO.keyframes = [Keyframe(time: 0, x: 0.2, y: 0.2, scale: 1,
                                    rotation: 0, opacity: 1),
                           Keyframe(time: 4, x: 0.8, y: 0.8, scale: 1,
                                    rotation: 0, opacity: 1)]
        dragO.setPreviewTransform(atLocal: 2, x: 0.5, y: 0.5, scale: 2,
                                  rotation: 90)
        check("preview drag keyframe upsert",
              dragO.keyframes.count == 3
              && dragO.transform(atLocal: 2).scale == 2
              && previewSnapCenter(0.51) == 0.5
              && snappedPreviewRotation(88) == 90)
        check("transition audio crossfade",
              transitionAudioFades(project: overlapProject, index: 0).fadeOut == 1
              && transitionAudioFades(project: overlapProject, index: 1).fadeIn == 1)

        // Pixel-level render checks. The old gate only checked a frame
        // was non-nil, which passed while screen-scale bitmaps put
        // text/masks off-canvas and intensity-0 effects still applied.
        func pixel(_ image: UIImage?, _ fx: Double, _ fy: Double)
            -> (r: Double, g: Double, b: Double)? {
            guard let cg = image?.cgImage else { return nil }
            let w = cg.width, h = cg.height
            var buf = [UInt8](repeating: 0, count: w * h * 4)
            guard let ctx = CGContext(
                data: &buf, width: w, height: h, bitsPerComponent: 8,
                bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return nil }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            // Bitmap buffer rows run top-to-bottom in memory, so
            // fy (from the top) indexes rows directly. The old
            // (1 - fy) mapping inverted every sample; symmetric
            // checks (center/corners/fit/export-vs-preview) hid
            // it, and only the asymmetric overlay placement and
            // triangle checks exposed it (CI runs 130-135).
            let x = min(w - 1, max(0, Int(fx * Double(w))))
            let y = min(h - 1, max(0, Int(fy * Double(h))))
            let i = (y * w + x) * 4
            return (Double(buf[i]) / 255, Double(buf[i + 1]) / 255,
                    Double(buf[i + 2]) / 255)
        }
        func solidPNG(_ name: String, _ color: UIColor) -> Bool {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let img = UIGraphicsImageRenderer(
                size: CGSize(width: 64, height: 64), format: format)
                .image { c in
                    color.setFill()
                    c.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
                }
            let media = docs.appendingPathComponent("media")
            try? FileManager.default.createDirectory(
                at: media, withIntermediateDirectories: true)
            guard let data = img.pngData() else { return false }
            return (try? data.write(
                to: media.appendingPathComponent(name))) != nil
        }
        let mediaURL: (String) -> URL = {
            docs.appendingPathComponent("media").appendingPathComponent($0)
        }
        // Text overlay must actually land on canvas (white on black).
        var textProject = CapProject()
        textProject.backgroundBlur = false
        var cap = Overlay(kind: .text, text: "CAP", start: 0, duration: 2)
        cap.fontSize = 200
        textProject.overlays = [cap]
        let textFrame = CapRenderer.shared.frame(
            project: textProject, at: 0.5, scale: 0.25,
            mediaURL: mediaURL)
        var brightest = 0.0
        for fy in stride(from: 0.35, through: 0.65, by: 0.02) {
            for fx in stride(from: 0.2, through: 0.8, by: 0.02) {
                if let px = pixel(textFrame, fx, fy) {
                    brightest = max(brightest, px.r)
                }
            }
        }
        check("text overlay on canvas", brightest > 0.7)
        // Karaoke caption: the spoken word renders in the highlight
        // color; the same caption with karaoke off has none of it.
        func yellowPixels(_ frame: UIImage?) -> Int {
            var count = 0
            for fy in stride(from: 0.36, through: 0.64, by: 0.02) {
                for fx in stride(from: 0.1, through: 0.9, by: 0.02) {
                    if let px = pixel(frame, fx, fy),
                       px.r > 0.6, px.g > 0.55, px.b < 0.45,
                       px.r - px.b > 0.3 {
                        count += 1
                    }
                }
            }
            return count
        }
        var karaokeProject = CapProject()
        karaokeProject.backgroundBlur = false
        var karaokeCaption = Overlay(kind: .caption, text: "HELLO WORLD",
                                     start: 0, duration: 2, y: 0.5)
        karaokeCaption.fontSize = 120
        karaokeCaption.backgroundHex = "#000000"
        karaokeCaption.strokeWidth = 0
        karaokeCaption.shadow = false
        karaokeCaption.karaoke = true
        karaokeProject.overlays = [karaokeCaption]
        let karaokeFrame = CapRenderer.shared.frame(
            project: karaokeProject, at: 0.1, scale: 0.25,
            mediaURL: mediaURL)
        let karaokeYellow = yellowPixels(karaokeFrame)
        check("karaoke highlight pixels \(karaokeYellow)",
              karaokeYellow >= 3)
        karaokeProject.overlays[0].karaoke = false
        let plainCaptionFrame = CapRenderer.shared.frame(
            project: karaokeProject, at: 0.1, scale: 0.25,
            mediaURL: mediaURL)
        check("karaoke off no highlight",
              yellowPixels(plainCaptionFrame) == 0)
        // Shape + sticker overlays render their color at center
        // (shapes had no styling UI; stickers stretched to square).
        var shapeProject = CapProject()
        shapeProject.backgroundBlur = false
        var shapeOverlay = Overlay(kind: .shape, symbol: "ellipse",
                                   start: 0, duration: 2)
        shapeOverlay.colorHex = "#FF0000"
        shapeOverlay.fontSize = 200
        shapeProject.overlays = [shapeOverlay]
        let shapePx = pixel(CapRenderer.shared.frame(
            project: shapeProject, at: 0.5, scale: 0.25,
            mediaURL: mediaURL), 0.5, 0.5)
        check("shape overlay renders r=\(shapePx?.r ?? -1)",
              (shapePx?.r ?? 0) > 0.7 && (shapePx?.g ?? 1) < 0.3)
        var stickerProject = CapProject()
        stickerProject.backgroundBlur = false
        var stickerOverlay = Overlay(kind: .sticker, symbol: "star.fill",
                                     start: 0, duration: 2)
        stickerOverlay.colorHex = "#FFD54F"
        stickerOverlay.fontSize = 200
        stickerProject.overlays = [stickerOverlay]
        let stickerFrame = CapRenderer.shared.frame(
            project: stickerProject, at: 0.5, scale: 0.25,
            mediaURL: mediaURL)
        check("sticker overlay renders \(yellowPixels(stickerFrame))",
              yellowPixels(stickerFrame) >= 3)
        // Overlay placement is NOT vertically mirrored: a shape
        // at y=0.82 (caption position) renders near the bottom,
        // not the top, and a triangle's apex points up. Every
        // earlier pixel check was center-symmetric, so a flip
        // regression (cycle 25 run 130) passed them all. Also
        // covers AABB-cropped rasterization off-center (x=0.25).
        var placedProject = CapProject()
        placedProject.backgroundBlur = false
        var placedShape = Overlay(kind: .shape, symbol: "ellipse",
                                  start: 0, duration: 2)
        placedShape.x = 0.25; placedShape.y = 0.82
        placedShape.colorHex = "#FF0000"; placedShape.fontSize = 200
        placedProject.overlays = [placedShape]
        let placedFrame = CapRenderer.shared.frame(
            project: placedProject, at: 0.5, scale: 0.25,
            mediaURL: mediaURL)
        let placedPx = pixel(placedFrame, 0.25, 0.82)
        let mirroredPx = pixel(placedFrame, 0.25, 0.18)
        check("overlay y not mirrored (bottom r=\(placedPx?.r ?? -1) top r=\(mirroredPx?.r ?? -1))",
              (placedPx?.r ?? 0) > 0.7 && (placedPx?.g ?? 1) < 0.3
              && (mirroredPx?.r ?? 1) < 0.3)
        var triProject = CapProject()
        triProject.backgroundBlur = false
        var triShape = Overlay(kind: .shape, symbol: "triangle",
                               start: 0, duration: 2)
        triShape.colorHex = "#FF0000"; triShape.fontSize = 400
        triProject.overlays = [triShape]
        let triFrame = CapRenderer.shared.frame(
            project: triProject, at: 0.5, scale: 0.25,
            mediaURL: mediaURL)
        // Right of center: inside the wide base (below center),
        // outside the narrow apex half (above center).
        let triBasePx = pixel(triFrame, 0.68, 0.60)
        let triApexPx = pixel(triFrame, 0.68, 0.40)
        check("triangle apex points up",
              (triBasePx?.r ?? 0) > 0.7 && (triBasePx?.g ?? 1) < 0.3
              && (triApexPx?.r ?? 1) < 0.3)
        // Solid red image clip: invert at intensity 0 is identity,
        // at 1 it inverts; chroma key removes green to background.
        if solidPNG("selftest-red.png", .red),
           solidPNG("selftest-green.png", .green) {
            func imageProject(_ file: String, _ effect: EffectKind,
                              _ amount: Double) -> CapProject {
                var pr = CapProject()
                pr.backgroundBlur = false
                var c = Clip(fileName: file, name: file, isImage: true,
                             sourceDuration: 3)
                c.effect = effect; c.effectAmount = amount
                pr.clips = [c]
                return pr
            }
            let plain = pixel(CapRenderer.shared.frame(
                project: imageProject("selftest-red.png", .none, 0.7),
                at: 0.5, scale: 0.25, mediaURL: mediaURL), 0.5, 0.5)
            let invert0 = pixel(CapRenderer.shared.frame(
                project: imageProject("selftest-red.png", .invert, 0),
                at: 0.5, scale: 0.25, mediaURL: mediaURL), 0.5, 0.5)
            let invert1 = pixel(CapRenderer.shared.frame(
                project: imageProject("selftest-red.png", .invert, 1),
                at: 0.5, scale: 0.25, mediaURL: mediaURL), 0.5, 0.5)
            check("invert intensity 0 identity",
                  plain != nil && invert0 != nil
                  && abs(plain!.r - invert0!.r) < 0.05 && plain!.r > 0.8)
            check("invert intensity 1 inverts",
                  invert1 != nil && invert1!.r < 0.2 && invert1!.g > 0.8)
            let keyed = pixel(CapRenderer.shared.frame(
                project: imageProject("selftest-green.png", .chromaKey, 1),
                at: 0.5, scale: 0.25, mediaURL: mediaURL), 0.5, 0.5)
            check("chroma key to background",
                  keyed != nil && keyed!.g < 0.2)
            // PiP overlay at t=0 must not cover the main clip corners.
            var pipProject = imageProject("selftest-red.png", .none, 0.7)
            var pip = Clip(fileName: "selftest-green.png", name: "pip",
                           isImage: true, sourceDuration: 3)
            pip.startTime = 0; pip.scale = 0.4
            pip.posX = 0.5; pip.posY = 0.5
            pipProject.overlayClips = [pip]
            let pipFrame = CapRenderer.shared.frame(
                project: pipProject, at: 0.5, scale: 0.25,
                mediaURL: mediaURL)
            let corner = pixel(pipFrame, 0.05, 0.05)
            let center = pixel(pipFrame, 0.5, 0.5)
            check("pip overlay corners transparent",
                  corner != nil && corner!.r > 0.8 && corner!.g < 0.2
                  && center != nil && center!.g > 0.8)
            // Canvas framing: a wide clip in a portrait canvas.
            // Fit shows the whole clip with background above/below;
            // Fill covers the canvas (background unreachable).
            let wideFormat = UIGraphicsImageRendererFormat()
            wideFormat.scale = 1
            let wideImg = UIGraphicsImageRenderer(
                size: CGSize(width: 128, height: 64), format: wideFormat)
                .image { c in
                    UIColor.red.setFill()
                    c.fill(CGRect(x: 0, y: 0, width: 128, height: 64))
                }
            if let wideData = wideImg.pngData(),
               (try? wideData.write(to: docs.appendingPathComponent(
                   "media/selftest-wide.png"))) != nil {
                var fitProject = CapProject()
                fitProject.backgroundBlur = false
                fitProject.backgroundHex = "#FFFFFF"
                fitProject.fitWholeClip = true
                fitProject.clips = [Clip(fileName: "selftest-wide.png",
                                         name: "wide", isImage: true,
                                         sourceDuration: 3)]
                let fitFrame = CapRenderer.shared.frame(
                    project: fitProject, at: 0.5, scale: 0.25,
                    mediaURL: mediaURL)
                let fitTop = pixel(fitFrame, 0.5, 0.05)
                let fitCenter = pixel(fitFrame, 0.5, 0.5)
                check("fit whole clip shows background",
                      fitTop != nil && fitTop!.r > 0.85 && fitTop!.g > 0.85
                      && fitCenter != nil && fitCenter!.r > 0.8
                      && fitCenter!.g < 0.2)
                fitProject.fitWholeClip = false
                let fillTop = pixel(CapRenderer.shared.frame(
                    project: fitProject, at: 0.5, scale: 0.25,
                    mediaURL: mediaURL), 0.5, 0.05)
                check("fill canvas crops to cover",
                      fillTop != nil && fillTop!.r > 0.8 && fillTop!.g < 0.2)
                // Wide PiP fits whole: above its letterboxed band
                // the main clip shows (fill used to crop the PiP
                // to the canvas aspect and cover that area).
                var widePipProject = imageProject("selftest-red.png", .none, 0.7)
                var widePip = Clip(fileName: "selftest-green.png",
                                   name: "pip", isImage: true,
                                   sourceDuration: 3)
                widePip.startTime = 0; widePip.scale = 0.4
                widePip.posX = 0.5; widePip.posY = 0.5
                widePipProject.overlayClips = [widePip]
                let widePipAbove = pixel(CapRenderer.shared.frame(
                    project: widePipProject, at: 0.5, scale: 0.25,
                    mediaURL: mediaURL), 0.5, 0.32)
                check("pip fits whole source",
                      widePipAbove != nil && widePipAbove!.r > 0.8
                      && widePipAbove!.g < 0.2)
            }
            // Masked main clip: corner shows background, center clip.
            var maskProject = imageProject("selftest-red.png", .none, 0.7)
            maskProject.clips[0].maskShape = "ellipse"
            maskProject.clips[0].maskFeather = 0
            let maskFrame = CapRenderer.shared.frame(
                project: maskProject, at: 0.5, scale: 0.25,
                mediaURL: mediaURL)
            let mCorner = pixel(maskFrame, 0.03, 0.03)
            let mCenter = pixel(maskFrame, 0.5, 0.5)
            // Vignette darkens corners, not the center.
            let vigFrame = CapRenderer.shared.frame(
                project: imageProject("selftest-red.png", .vignette, 1),
                at: 0.5, scale: 0.25, mediaURL: mediaURL)
            let vCorner = pixel(vigFrame, 0.02, 0.02)
            let vCenter = pixel(vigFrame, 0.5, 0.5)
            check("vignette corner darkens",
                  vCorner != nil && vCenter != nil
                  && vCorner!.r < vCenter!.r - 0.15)
            // Chroma at partial intensity partially keys (no opaque
            // ghost rectangle, no full key either).
            let keyed07 = pixel(CapRenderer.shared.frame(
                project: imageProject("selftest-green.png", .chromaKey, 0.7),
                at: 0.5, scale: 0.25, mediaURL: mediaURL), 0.5, 0.5)
            check("chroma partial intensity g=\(keyed07?.g ?? -1)",
                  keyed07 != nil && keyed07!.g > 0.05 && keyed07!.g < 0.55)
            // Negative shadows crush (was clamped/dead).
            _ = solidPNG("selftest-gray.png", UIColor(white: 0.5, alpha: 1))
            let plainGray = pixel(CapRenderer.shared.frame(
                project: imageProject("selftest-gray.png", .none, 0.7),
                at: 0.5, scale: 0.25, mediaURL: mediaURL), 0.5, 0.5)
            var shadowProject = imageProject("selftest-gray.png", .none, 0.7)
            shadowProject.clips[0].adjust.shadows = -1
            let shadowPx = pixel(CapRenderer.shared.frame(
                project: shadowProject, at: 0.5, scale: 0.25,
                mediaURL: mediaURL), 0.5, 0.5)
            check("shadows negative crushes r=\(shadowPx?.r ?? -1) plain=\(plainGray?.r ?? -1)",
                  shadowPx != nil && plainGray != nil
                  && shadowPx!.r < plainGray!.r - 0.03)
            // Transition into a SHORT next clip: no transition
            // before the overlap, blended inside it, pure next
            // clip after the cut (renderer previously used a
            // longer window than the timeline overlap).
            var transProject = CapProject()
            transProject.backgroundBlur = false
            var firstClip = Clip(fileName: "selftest-red.png",
                                 name: "first", isImage: true,
                                 sourceDuration: 4)
            firstClip.transition = .fade
            firstClip.transitionDuration = 2
            var secondClip = Clip(fileName: "selftest-green.png",
                                  name: "second", isImage: true,
                                  sourceDuration: 4)
            secondClip.trimEnd = 0.4
            transProject.clips = [firstClip, secondClip]
            let beforeTrans = pixel(CapRenderer.shared.frame(
                project: transProject, at: 3.7, scale: 0.25,
                mediaURL: mediaURL), 0.5, 0.5)
            let midTrans = pixel(CapRenderer.shared.frame(
                project: transProject, at: 3.9, scale: 0.25,
                mediaURL: mediaURL), 0.5, 0.5)
            let afterTrans = pixel(CapRenderer.shared.frame(
                project: transProject, at: 4.05, scale: 0.25,
                mediaURL: mediaURL), 0.5, 0.5)
            check("transition short-next timing",
                  beforeTrans != nil && beforeTrans!.r > 0.8
                  && beforeTrans!.g < 0.2
                  && midTrans != nil && midTrans!.r > 0.2
                  && midTrans!.g > 0.2
                  && afterTrans != nil && afterTrans!.g > 0.8
                  && afterTrans!.r < 0.2)
            // Animation duration + combo opacity actually render:
            // fade-in over 1s is half at 0.5s; combo fade is
            // invisible at the loop ends, full mid-loop.
            var fadeProject = imageProject("selftest-red.png", .none, 0.7)
            fadeProject.clips[0].animationIn = .fade
            fadeProject.clips[0].animationDuration = 1
            let fadeMid = pixel(CapRenderer.shared.frame(
                project: fadeProject, at: 0.25, scale: 0.25,
                mediaURL: mediaURL), 0.5, 0.5)
            let fadeDone = pixel(CapRenderer.shared.frame(
                project: fadeProject, at: 1.5, scale: 0.25,
                mediaURL: mediaURL), 0.5, 0.5)
            check("animation duration renders r=\(fadeMid?.r ?? -1)",
                  fadeMid != nil && fadeMid!.r > 0.25 && fadeMid!.r < 0.75
                  && fadeDone != nil && fadeDone!.r > 0.8)
            var comboProject = imageProject("selftest-red.png", .none, 0.7)
            comboProject.clips[0].animationCombo = .fade
            comboProject.clips[0].animationDuration = 1  // loop period
            let comboStart = pixel(CapRenderer.shared.frame(
                project: comboProject, at: 0.02, scale: 0.25,
                mediaURL: mediaURL), 0.5, 0.5)
            let comboMid = pixel(CapRenderer.shared.frame(
                project: comboProject, at: 0.5, scale: 0.25,
                mediaURL: mediaURL), 0.5, 0.5)
            check("combo fade opacity renders",
                  comboStart != nil && comboStart!.r < 0.25
                  && comboMid != nil && comboMid!.r > 0.8)
            check("mask ellipse geometry",
                  mCorner != nil && mCorner!.r < 0.2
                  && mCenter != nil && mCenter!.r > 0.8)
        } else {
            check("selftest media written", false)
        }
        // Export smoke: render a real 1s project (two-tone image +
        // music) end-to-end and verify the file. Nothing before
        // this exercised AVAssetWriter/ExportSession on CI, so a
        // flipped, silent, wrong-size or empty export would have
        // shipped. Top/bottom are compared against the preview
        // renderer with the same sampler, so a vertical flip in
        // the writer pixel-buffer path fails here.
        func twoTonePNG(_ name: String) -> Bool {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let img = UIGraphicsImageRenderer(
                size: CGSize(width: 64, height: 64), format: format)
                .image { c in
                    UIColor.red.setFill()
                    c.fill(CGRect(x: 0, y: 0, width: 64, height: 32))
                    UIColor.blue.setFill()
                    c.fill(CGRect(x: 0, y: 32, width: 64, height: 32))
                }
            guard let data = img.pngData() else { return false }
            return (try? data.write(to: mediaURL(name))) != nil
        }
        func sineWAV(_ name: String) -> Bool {
            let rate = 44100
            var data = Data()
            func appendLE<T: FixedWidthInteger>(_ v: T) {
                var x = v.littleEndian
                withUnsafeBytes(of: &x) { data.append(contentsOf: $0) }
            }
            let samples = rate  // 1 second, mono 16-bit
            data.append(contentsOf: Array("RIFF".utf8))
            appendLE(UInt32(36 + samples * 2))
            data.append(contentsOf: Array("WAVEfmt ".utf8))
            appendLE(UInt32(16)); appendLE(UInt16(1)); appendLE(UInt16(1))
            appendLE(UInt32(rate)); appendLE(UInt32(rate * 2))
            appendLE(UInt16(2)); appendLE(UInt16(16))
            data.append(contentsOf: Array("data".utf8))
            appendLE(UInt32(samples * 2))
            for i in 0..<samples {
                let v = sin(2 * Double.pi * 440 * Double(i) / Double(rate))
                appendLE(Int16(v * 16000))
            }
            return (try? data.write(to: mediaURL(name))) != nil
        }
        if twoTonePNG("selftest-twotone.png"), sineWAV("selftest-tone.wav") {
            var exportProject = CapProject()
            exportProject.ratio = .square
            exportProject.fps = 24
            exportProject.backgroundBlur = false
            exportProject.clips = [Clip(fileName: "selftest-twotone.png",
                                        name: "twotone", isImage: true,
                                        sourceDuration: 1)]
            exportProject.music = AudioTrack(fileName: "selftest-tone.wav",
                                             name: "tone", sourceDuration: 1)
            var extraTone = AudioTrack(fileName: "selftest-tone.wav",
                                       name: "extra", sourceDuration: 1)
            extraTone.volume = 0.5
            exportProject.audioClips = [extraTone]
            let audioBuilt = CapExporter.audioBuild(
                project: exportProject, mediaURL: mediaURL)
            check("extra audio clip in audio build segments=\(audioBuilt.segments.count)",
                  audioBuilt.segments.count == 2)
            var duckTestProject = exportProject
            duckTestProject.duckMusic = true
            var duckVoiceTrack = AudioTrack(
                fileName: "selftest-tone.wav", name: "vo",
                sourceDuration: 1)
            duckVoiceTrack.volume = 0.5
            duckTestProject.voice = duckVoiceTrack
            let duckBuilt = CapExporter.audioBuild(
                project: duckTestProject, mediaURL: mediaURL)
            check("ducking on music+extra, not voice segments=\(duckBuilt.segments.count)",
                  duckBuilt.segments.count == 3
                  && duckBuilt.segments[0].duckIntervals.count == 1
                  && duckBuilt.segments[1].duckIntervals.isEmpty
                  && duckBuilt.segments[2].duckIntervals.count == 1)
            let previewFrame = CapRenderer.shared.frame(
                project: exportProject, at: 0.5, scale: 0.25,
                mediaURL: mediaURL)
            let previewTop = pixel(previewFrame, 0.5, 0.25)
            let previewBottom = pixel(previewFrame, 0.5, 0.75)
            let exporter = CapExporter()
            await exporter.export(project: exportProject, resolution: 720,
                                  mediaURL: mediaURL)
            check("export smoke status \(exporter.status)",
                  exporter.exportedURL != nil)
            if let url = exporter.exportedURL {
                let attrs = try? FileManager.default.attributesOfItem(
                    atPath: url.path)
                let size = (attrs?[.size] as? NSNumber)?.intValue ?? 0
                let asset = AVURLAsset(url: url)
                let vTrack = asset.tracks(withMediaType: .video).first
                let natural = vTrack?.naturalSize ?? .zero
                check("export smoke file size=\(size) dur=\(asset.duration.seconds)",
                      size > 10000
                      && asset.duration.seconds > 0.9
                      && asset.duration.seconds < 1.3)
                check("export smoke tracks \(natural)",
                      abs(natural.width - 720) < 2
                      && abs(natural.height - 720) < 2
                      && !asset.tracks(withMediaType: .audio).isEmpty)
                let gen = AVAssetImageGenerator(asset: asset)
                gen.appliesPreferredTrackTransform = true
                let cg = try? gen.copyCGImage(
                    at: CMTime(seconds: 0.5, preferredTimescale: 600),
                    actualTime: nil)
                let exportedFrame = cg.map { UIImage(cgImage: $0) }
                let exportTop = pixel(exportedFrame, 0.5, 0.25)
                let exportBottom = pixel(exportedFrame, 0.5, 0.75)
                check("export smoke orientation top=\(String(describing: exportTop)) bottom=\(String(describing: exportBottom))",
                      previewTop != nil && previewBottom != nil
                      && exportTop != nil && exportBottom != nil
                      && abs(exportTop!.r - previewTop!.r) < 0.25
                      && abs(exportTop!.b - previewTop!.b) < 0.25
                      && abs(exportBottom!.r - previewBottom!.r) < 0.25
                      && abs(exportBottom!.b - previewBottom!.b) < 0.25
                      && abs(previewTop!.r - previewBottom!.r) > 0.5)
            }
        } else {
            check("export smoke media written", false)
        }
        lines.append(failures == 0 ? "ALL SELFTESTS PASSED"
                     : "\(failures) SELFTEST(S) FAILED")
        let url = docs.appendingPathComponent("selftest.log")
        try? lines.joined(separator: "\n").write(to: url, atomically: true,
                                                 encoding: .utf8)
    }
}

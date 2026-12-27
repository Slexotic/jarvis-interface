import Foundation
import UIKit

enum SelfTest {
    static func runIfRequested() {
        guard ProcessInfo.processInfo.arguments.contains("-capSelfTest") else { return }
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
        lines.append(failures == 0 ? "ALL SELFTESTS PASSED"
                     : "\(failures) SELFTEST(S) FAILED")
        let url = docs.appendingPathComponent("selftest.log")
        try? lines.joined(separator: "\n").write(to: url, atomically: true,
                                                 encoding: .utf8)
    }
}

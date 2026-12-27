import Foundation

var failures = 0
func check(_ name: String, _ ok: Bool) {
    print("\(ok ? "PASS" : "FAIL") \(name)")
    if !ok { failures += 1 }
}
for curve in SpeedCurve.allCases {
    check("curve \(curve.rawValue)", abs(curve.map(0)) < 0.01 && abs(curve.map(1) - 1) < 0.05)
}
var clip = Clip(fileName: "x.mp4", name: "x", isImage: false, sourceDuration: 10)
clip.trimStart = 2; clip.trimEnd = 8; clip.speed = 2
check("duration", abs(clip.duration - 3) < 0.001)
check("source", abs(clip.sourceTime(atLocal: 0) - 2) < 0.01)
var project = CapProject()
project.clips = [clip, clip]
check("project duration", abs(project.duration - 6) < 0.001)
var overlapProject = CapProject()
var oc1 = Clip(fileName: "a.mp4", name: "a", isImage: false, sourceDuration: 4)
oc1.transition = .fade; oc1.transitionDuration = 1
let oc2 = Clip(fileName: "b.mp4", name: "b", isImage: false, sourceDuration: 4)
overlapProject.clips = [oc1, oc2]
check("transition overlap duration", abs(overlapProject.duration - 7) < 0.001)
check("transition overlap start", abs(overlapProject.clipStart(1) - 3) < 0.001)
var frozen = Clip(fileName: "f.mp4", name: "f", isImage: false, sourceDuration: 10)
frozen.trimStart = 2; frozen.trimEnd = 5; frozen.freeze = true
check("freeze duration", abs(frozen.duration - 3) < 0.001)
check("freeze source", abs(frozen.sourceTime(atLocal: 1.5) - 2) < 0.001)
check("catalogs", TransitionKind.allCases.count >= 18
      && FilterKind.allCases.count >= 18 && EffectKind.allCases.count >= 24)
if failures > 0 { print("\(failures) FAILURES"); exit(1) }
print("ALL TESTS PASSED")

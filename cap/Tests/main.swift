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
// Legacy save from an older build: missing fields + unknown enum raw
// value must decode with defaults, never fail (which wiped projects).
let legacy = #"{"name":"Old Edit","clips":[{"fileName":"a.mp4","name":"a","sourceDuration":5,"transition":"BogusKind","speedCurve":"Nope"}],"overlays":[{"kind":"text","text":"hi"}]}"#
let legacyProject = try? JSONDecoder().decode(CapProject.self, from: Data(legacy.utf8))
check("legacy decode", legacyProject != nil)
check("legacy speed \(String(describing: legacyProject?.clips.first?.speed))",
      legacyProject?.clips.first?.speed == 1)
check("legacy transition \(String(describing: legacyProject?.clips.first?.transition))",
      legacyProject?.clips.first?.transition == TransitionKind.none)
check("legacy curve \(String(describing: legacyProject?.clips.first?.speedCurve))",
      legacyProject?.clips.first?.speedCurve == .normal)
check("legacy ratio \(String(describing: legacyProject?.ratio))",
      legacyProject?.ratio == .portrait)
check("legacy fps \(String(describing: legacyProject?.fps))",
      legacyProject?.fps == 30)
check("legacy fontSize \(String(describing: legacyProject?.overlays.first?.fontSize))",
      legacyProject?.overlays.first?.fontSize == 72)
check("legacy hasContent", legacyProject?.hasContent == true)
// Round trip preserves project identity (saved-file key).
var identified = CapProject(); identified.name = "Keep Me"
let roundTrip = (try? JSONEncoder().encode(identified)).flatMap {
    try? JSONDecoder().decode(CapProject.self, from: $0)
}
check("project id roundtrip", roundTrip?.id == identified.id
      && roundTrip?.name == "Keep Me")
// Sanitize clamps hostile values.
var hostile = CapProject(); hostile.fps = 9999
var badClip = Clip(fileName: "b.mp4", name: "b", isImage: false, sourceDuration: -4)
badClip.speed = 500; badClip.trimStart = -2
badClip.effectAmount = 100; badClip.filterAmount = -3
badClip.maskFeather = 50; badClip.chromaHue = -120
badClip.adjust.temperature = 9; badClip.adjust.grain = 7
hostile.clips = [badClip]; hostile.sanitize()
check("sanitize", hostile.fps == 120 && hostile.clips[0].speed == 10
      && hostile.clips[0].trimStart == 0 && hostile.clips[0].sourceDuration == 3
      && hostile.clips[0].effectAmount == 1
      && hostile.clips[0].filterAmount == 0
      && hostile.clips[0].maskFeather == 1
      && hostile.clips[0].chromaHue == 240
      && hostile.clips[0].adjust.temperature == 1
      && hostile.clips[0].adjust.grain == 1)
// Caption source->timeline mapping (trim/speed/position).
check("caption map plain", abs(captionTimelineTime(
    source: 5, trimStart: 0, speed: 1, timelineStart: 0) - 5) < 0.001)
check("caption map trimmed+sped+offset", abs(captionTimelineTime(
    source: 7, trimStart: 2, speed: 2, timelineStart: 3) - 5.5) < 0.001)
check("caption map before trim is early", captionTimelineTime(
    source: 1, trimStart: 2, speed: 1, timelineStart: 3) < 3)
var templated = CapProject(); templated.pendingTemplate = "Glow Edit"
let templatedBack = (try? JSONEncoder().encode(templated)).flatMap {
    try? JSONDecoder().decode(CapProject.self, from: $0)
}
check("pending template roundtrip",
      templatedBack?.pendingTemplate == "Glow Edit")
// Timeline trim math (drag handles): speed scaling, reverse edges,
// source bounds, minimum span.
var trimClip = Clip(fileName: "t.mp4", name: "t", isImage: false, sourceDuration: 10)
trimClip.trimStart = 2; trimClip.trimEnd = 8; trimClip.speed = 2
trimClip.applyTrim(leftEdge: true, outputDelta: 0.5)
check("trim left speed-scaled", abs(trimClip.trimStart - 3) < 0.001
      && abs(trimClip.duration - 2.5) < 0.001)
trimClip.applyTrim(leftEdge: false, outputDelta: -0.5)
check("trim right speed-scaled", abs((trimClip.trimEnd ?? 0) - 7) < 0.001)
trimClip.applyTrim(leftEdge: true, outputDelta: -100)
check("trim left clamps to source", trimClip.trimStart == 0)
trimClip.applyTrim(leftEdge: false, outputDelta: 100)
check("trim right clamps to source", (trimClip.trimEnd ?? 0) == 10)
trimClip.applyTrim(leftEdge: true, outputDelta: 100)
check("trim min span", abs(trimClip.sourceSpan - 0.2) < 0.001)
var revClip = Clip(fileName: "r.mp4", name: "r", isImage: false, sourceDuration: 10)
revClip.trimStart = 2; revClip.trimEnd = 8; revClip.reverse = true
revClip.applyTrim(leftEdge: true, outputDelta: 1)
check("reverse left trims end", abs((revClip.trimEnd ?? 0) - 7) < 0.001
      && revClip.trimStart == 2)
revClip.applyTrim(leftEdge: false, outputDelta: -1)
check("reverse right trims start", abs(revClip.trimStart - 3) < 0.001)
var freezeClip = Clip(fileName: "fz.mp4", name: "fz", isImage: false, sourceDuration: 10)
freezeClip.trimStart = 2; freezeClip.trimEnd = 5; freezeClip.freeze = true
freezeClip.speed = 4
freezeClip.applyTrim(leftEdge: false, outputDelta: 1)
check("freeze trim 1:1", abs((freezeClip.trimEnd ?? 0) - 6) < 0.001
      && abs(freezeClip.duration - 4) < 0.001)
// Snapping + lanes + audio trim duration.
check("snap within threshold",
      snappedTime(2.05, targets: [0, 2, 5], threshold: 0.1) == 2)
check("snap outside threshold",
      snappedTime(2.3, targets: [0, 2, 5], threshold: 0.1) == 2.3)
check("lanes overlap stack",
      timelineLanes([(0, 3), (1, 2), (3, 4), (1.5, 5)]) == [0, 1, 0, 2])
var track = AudioTrack(fileName: "m.mp3", name: "m", sourceDuration: 20)
track.start = 2; track.trimStart = 5; track.trimEnd = 15; track.speed = 2
check("audio duration trimmed+sped", abs(track.duration - 5) < 0.001
      && abs(track.end - 7) < 0.001)
let trackBack = (try? JSONEncoder().encode(track)).flatMap {
    try? JSONDecoder().decode(AudioTrack.self, from: $0)
}
check("audio trimEnd roundtrip", trackBack?.trimEnd == 15)
var snapProject = CapProject()
snapProject.clips = [Clip(fileName: "a.mp4", name: "a", isImage: false, sourceDuration: 4)]
snapProject.beats = [1.5]
check("snap targets include beats+edges",
      snapProject.snapTargets.contains(1.5)
      && snapProject.snapTargets.contains(0)
      && snapProject.snapTargets.contains(4))
if failures > 0 { print("\(failures) FAILURES"); exit(1) }
print("ALL TESTS PASSED")

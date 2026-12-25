import Foundation

// Pure-logic unit tests, compiled with Models.swift and run in CI.
// Any failure exits non-zero and fails the build.
var failures = 0
func check(_ name: String, _ cond: Bool) {
    print("\(cond ? "PASS" : "FAIL"): \(name)")
    if !cond { failures += 1 }
}
func approx(_ a: Double, _ b: Double, _ tol: Double = 0.001) -> Bool {
    abs(a - b) <= tol
}

// Easing
check("linear easing identity", approx(JEEasing.linear.apply(0.37), 0.37))
check("hold easing holds", JEEasing.hold.apply(0.99) == 0 && JEEasing.hold.apply(1) == 1)
check("easyEase endpoints", approx(JEEasing.easyEase.apply(0), 0) && approx(JEEasing.easyEase.apply(1), 1))
check("easyEase midpoint", approx(JEEasing.easyEase.apply(0.5), 0.5, 0.02))
check("easeIn slower start", JEEasing.easeIn.apply(0.25) < 0.25)
check("easeOut faster start", JEEasing.easeOut.apply(0.25) > 0.25)

// Keyframe interpolation
var layer = JELayer(name: "T", kind: .video)
layer.duration = 4
layer.keyframes["scaleX"] = [
    JEKeyframe(time: 0, value: 100, easing: .linear),
    JEKeyframe(time: 2, value: 200, easing: .linear),
    JEKeyframe(time: 4, value: 200, easing: .linear)
]
check("kf at start", approx(layer.value(.scaleX, atLocalTime: 0), 100))
check("kf midpoint linear", approx(layer.value(.scaleX, atLocalTime: 1), 150))
check("kf clamps before", approx(layer.value(.scaleX, atLocalTime: -1), 100))
check("kf clamps after", approx(layer.value(.scaleX, atLocalTime: 99), 200))
check("no kf uses base", approx(layer.value(.opacity, atLocalTime: 1), 100))

// Split keyframes
let divided = layer.splitKeyframes(atLocal: 1)
check("split first pinned", approx(divided.first["scaleX"]?.last?.value ?? -1, 150))
check("split second rebased", approx(divided.second["scaleX"]?.first?.time ?? -1, 0)
      && approx(divided.second["scaleX"]?.first?.value ?? -1, 150))
check("split second keeps later kf",
      divided.second["scaleX"]?.contains { approx($0.time, 1) && approx($0.value, 200) } == true)

// Time remap curves (Ramp Out regression: was -0.7 at p=0)
check("rampOut starts at 0", approx(TimeRemapCurve.mapped(mode: "rampOut", p: 0), 0))
check("rampOut ends at 1", approx(TimeRemapCurve.mapped(mode: "rampOut", p: 1), 1))
check("rampIn starts/ends", approx(TimeRemapCurve.mapped(mode: "rampIn", p: 0), 0)
      && approx(TimeRemapCurve.mapped(mode: "rampIn", p: 1), 1))
var monotonic = true
var prev = -1.0
for i in 0...50 {
    let v = TimeRemapCurve.mapped(mode: "rampOut", p: Double(i) / 50)
    if v < prev - 0.0001 || v < 0 || v > 1 { monotonic = false }
    prev = v
}
check("rampOut monotonic in 0...1", monotonic)
check("reverse endpoints", approx(TimeRemapCurve.mapped(mode: "reverse", p: 0), 1)
      && approx(TimeRemapCurve.mapped(mode: "reverse", p: 1), 0))
check("freeze constant", approx(TimeRemapCurve.mapped(mode: "freeze", p: 0.7), 0))

// Project duration: no 3s floor with layers
var project = JEProject()
var short = JELayer(name: "S", kind: .video)
short.start = 0; short.duration = 1.5
project.layers = [short]
check("short edit duration 1.5", approx(project.duration, 1.5))
project.layers = []
check("empty comp duration floor", approx(project.duration, 3))

// JSON round-trip
project.layers = [layer]
project.beats = [0.5, 1.0]
project.audio = JEAudio(fileName: "song.mp3", name: "Song", sourceDuration: 30)
let data = try! JSONEncoder().encode(project)
let decoded = try! JSONDecoder().decode(JEProject.self, from: data)
check("json round-trip layers", decoded.layers.count == 1
      && decoded.layers[0].keyframes["scaleX"]?.count == 3)
check("json round-trip beats/audio", decoded.beats == [0.5, 1.0]
      && decoded.audio?.fileName == "song.mp3")

// Old-schema JSON (missing newer fields) must still decode
let oldJSON = """
{"name":"Old","width":1080,"height":1920,"fps":30,"layers":[
 {"name":"Clip","kind":"video","start":0,"duration":2,
  "transform":{"positionX":540,"positionY":960}}]}
"""
let old = try! JSONDecoder().decode(JEProject.self, from: Data(oldJSON.utf8))
check("old schema decodes", old.layers.count == 1 && old.layers[0].name == "Clip")
check("old schema defaults", old.layers[0].speed == 1 && old.beats.isEmpty
      && old.layers[0].fontName == "System Heavy")

// Unknown layer kind must not wipe the project
let weirdJSON = """
{"layers":[{"name":"X","kind":"hologram","duration":1}]}
"""
let weird = try! JSONDecoder().decode(JEProject.self, from: Data(weirdJSON.utf8))
check("unknown kind tolerated", weird.layers.count == 1)

// Sanitize corrupt values
var corrupt = JEProject()
corrupt.width = -5; corrupt.fps = 999
var bad = JELayer(name: "B", kind: .video)
bad.duration = -2; bad.speed = 0; bad.start = -10
corrupt.layers = [bad]
corrupt.sanitize()
check("sanitize clamps", corrupt.width >= 16 && corrupt.fps == 30
      && corrupt.layers[0].duration > 0 && corrupt.layers[0].speed >= 0.1
      && corrupt.layers[0].start >= 0)

// Effect catalog sanity: every spec has valid ranges/defaults
var catalogOK = true
for spec in EffectCatalog.all {
    if !spec.paramRange.contains(spec.paramDefault) { catalogOK = false }
    if spec.secondaryName != nil && !spec.secondaryRange.contains(spec.secondaryDefault) {
        catalogOK = false
    }
}
check("effect catalog defaults in range", catalogOK)
check("blend labels", EffectCatalog.blendModeLabel("softLight") == "Soft Light")

print(failures == 0 ? "ALL TESTS PASSED" : "\(failures) TEST(S) FAILED")
exit(failures == 0 ? 0 : 1)

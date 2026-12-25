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


// MARK: - Overnight deep-test additions (passes 4-7)

// Catalog integrity: unique types, enough effects, blend modes present
let types = EffectCatalog.all.map { $0.type }
check("effect types unique", Set(types).count == types.count)
check("effect catalog >= 45", types.count >= 45)
for required in ["zoomBlur", "deepGlow", "turbulentDisplace", "ccLens",
                 "wiggle", "blackWhite", "lumaKey", "letterbox"] {
    check("catalog has \(required)", types.contains(required))
}
check("blend modes >= 18", EffectCatalog.blendModes.count >= 18)
check("blend label dodge", EffectCatalog.blendModeLabel("colorDodge") == "Color Dodge")

// loopOut cycle / pingpong
var loopLayer = JELayer(name: "L", kind: .video)
loopLayer.keyframes["opacity"] = [
    JEKeyframe(time: 0, value: 0, easing: .linear),
    JEKeyframe(time: 1, value: 100, easing: .linear)
]
loopLayer.loopMode = "cycle"
check("loopOut cycle repeats", approx(loopLayer.value(.opacity, atLocalTime: 2.5), 50))
check("loopOut cycle at wrap", approx(loopLayer.value(.opacity, atLocalTime: 3.0), 0, 0.01)
      || approx(loopLayer.value(.opacity, atLocalTime: 3.0), 100, 0.01))
loopLayer.loopMode = "pingpong"
check("loopOut pingpong reverses", approx(loopLayer.value(.opacity, atLocalTime: 1.5), 50))
check("loopOut pingpong returns", approx(loopLayer.value(.opacity, atLocalTime: 2.0), 0, 0.01))
loopLayer.loopMode = "none"
check("loopOut off clamps", approx(loopLayer.value(.opacity, atLocalTime: 5), 100))

// Freeform time remap mapping + speed (velocity editing)
let remap = [
    JEKeyframe(time: 0, value: 0, easing: .linear),
    JEKeyframe(time: 1, value: 3, easing: .linear),   // 300% speed
    JEKeyframe(time: 2, value: 3.4, easing: .linear), // 40% slow-mo
    JEKeyframe(time: 3, value: 5.4, easing: .linear)  // 200%
]
check("time remap fast segment", approx(
    TimeRemapMapping.sourceTime(keyframes: remap, local: 0.5, fallback: 0), 1.5))
check("time remap slow segment", approx(
    TimeRemapMapping.sourceTime(keyframes: remap, local: 1.5, fallback: 0), 3.2))
check("time remap clamps", approx(
    TimeRemapMapping.sourceTime(keyframes: remap, local: 99, fallback: 0), 5.4))
check("time remap speed fast", approx(
    TimeRemapMapping.speed(keyframes: remap, local: 0.5), 3, 0.05))
check("time remap speed slow", approx(
    TimeRemapMapping.speed(keyframes: remap, local: 1.5), 0.4, 0.05))
check("time remap empty fallback", approx(
    TimeRemapMapping.sourceTime(keyframes: [], local: 1, fallback: 7), 7))

// Geometric effects: bounded, smooth shake, decay envelopes
var shakeMax = 0.0
var shakeJumps = 0.0
var prevX = 0.0
for i in 0...240 {
    let t = Double(i) / 60
    let c = GeometricEffects.contribution(type: "shake", intensity: 40,
                                          secondary: 24, local: t, duration: 4)
    shakeMax = max(shakeMax, abs(c.offsetX), abs(c.offsetY))
    if i > 0 { shakeJumps = max(shakeJumps, abs(c.offsetX - prevX)) }
    prevX = c.offsetX
}
check("shake bounded by intensity", shakeMax <= 40.01)
check("shake is smooth not white jitter", shakeJumps < 26)
let shakeC = GeometricEffects.contribution(type: "shake", intensity: 40,
                                           secondary: 24, local: 0.37, duration: 4)
check("shake drives rotation+zoom", shakeC.rotation != 0 || shakeC.extraScale != 1)
let wiggleC = GeometricEffects.contribution(type: "wiggle", intensity: 30,
                                            secondary: 2.5, local: 0.41, duration: 4)
check("wiggle moves", wiggleC.offsetX != 0 || wiggleC.offsetY != 0)
check("zoom punch decays", GeometricEffects.contribution(
    type: "zoomPunch", intensity: 50, secondary: 0.3, local: 0, duration: 2).extraScale > 1.4
    && approx(GeometricEffects.contribution(
        type: "zoomPunch", intensity: 50, secondary: 0.3, local: 3, duration: 4).extraScale, 1, 0.01))
check("fade in/out ends", approx(GeometricEffects.contribution(
    type: "fadeInOut", intensity: 0.3, secondary: 0, local: 0, duration: 2).opacity, 0)
    && approx(GeometricEffects.contribution(
        type: "fadeInOut", intensity: 0.3, secondary: 0, local: 1, duration: 2).opacity, 1))
check("bounce settles", approx(GeometricEffects.contribution(
    type: "bounce", intensity: 45, secondary: 0.6, local: 4, duration: 5).extraScale, 1, 0.02))
check("noise bounded", (0...100).allSatisfy {
    abs(GeometricEffects.noise(Double($0) * 0.37, seed: 5)) <= 1.001
})

// Beat detection on synthetic peaks (kick every 0.5s over quiet bed)
var peaks = [Float](repeating: 0.08, count: 1000)  // 10s at 100 buckets/s
for beat in stride(from: 50, to: 1000, by: 50) {
    peaks[beat] = 0.95
    if beat + 1 < 1000 { peaks[beat + 1] = 0.5 }
}
let detected = BeatDetection.beats(fromPeaks: peaks, duration: 10)
check("beat detection finds kicks", detected.count >= 15)
check("beat detection spacing", zip(detected, detected.dropFirst())
    .allSatisfy { $0.1 - $0.0 >= 0.23 })
check("beat detection silence", BeatDetection.beats(
    fromPeaks: [Float](repeating: 0, count: 500), duration: 5).isEmpty)
check("beat detection tiny input", BeatDetection.beats(
    fromPeaks: [0.5], duration: 1).isEmpty)

// Snap logic
check("snap hits candidate", SnapLogic.snapped(1.02, candidates: [0, 1, 2],
                                               threshold: 0.09) == 1)
check("snap misses far", SnapLogic.snapped(1.4, candidates: [0, 1, 2],
                                           threshold: 0.09) == 1.4)
check("snap empty candidates", SnapLogic.snapped(1.4, candidates: [],
                                                  threshold: 0.09) == 1.4)

// Export naming
check("export name sanitizes", ExportNaming.safeFileName("a/b:c") == "a-b-c")
check("export name empty fallback", ExportNaming.safeFileName("   ") == "Untitled Edit")
check("export name caps length", ExportNaming.safeFileName(
    String(repeating: "x", count: 200)).count == 60)

// Parenting math
var child = JETransform()
child.positionX = 640; child.positionY = 960  // 100 right of centre (1080 wide)
var parent = JETransform()
parent.positionX = 540; parent.positionY = 960
parent.scaleX = 200; parent.scaleY = 200; parent.opacity = 50
let parented = child.parented(by: parent, compWidth: 1080, compHeight: 1920)
check("parent scale carries child offset", approx(parented.positionX, 740))
check("parent opacity multiplies", approx(parented.opacity, 50))
parent.rotation = 90; parent.scaleX = 100; parent.scaleY = 100
let rotated = child.parented(by: parent, compWidth: 1080, compHeight: 1920)
check("parent rotation carries child", approx(rotated.positionX, 540, 0.01)
      && approx(rotated.positionY, 1060, 0.01))

// New fields survive JSON + sanitize rejects junk
var fancy = JELayer(name: "F", kind: .shape)
fancy.matteMode = "lumaInvert"; fancy.textAnim = "rise"
fancy.loopMode = "pingpong"; fancy.shapeType = "star"
fancy.timeRemapKeyframes = remap
var fancyProject = JEProject()
fancyProject.layers = [fancy]
fancyProject.markers = [1.5]
fancyProject.workStart = 0.5; fancyProject.workEnd = 2.5
fancyProject.audio = JEAudio(fileName: "s.mp3", name: "S", sourceDuration: 30)
fancyProject.audio?.fadeIn = 1.5
let fancyData = try! JSONEncoder().encode(fancyProject)
let fancyDecoded = try! JSONDecoder().decode(JEProject.self, from: fancyData)
check("new fields round-trip", fancyDecoded.layers[0].matteMode == "lumaInvert"
      && fancyDecoded.layers[0].kind == .shape
      && fancyDecoded.layers[0].timeRemapKeyframes.count == 4
      && fancyDecoded.markers == [1.5]
      && fancyDecoded.workEnd == 2.5
      && fancyDecoded.audio?.fadeIn == 1.5)
var junk = JELayer(name: "J", kind: .video)
junk.matteMode = "banana"; junk.textAnim = "explode"; junk.loopMode = "forever"
junk.audioFadeIn = .nan; junk.shapeType = "blob"
junk.sanitize()
check("sanitize rejects junk enums", junk.matteMode == "none"
      && junk.textAnim == "none" && junk.loopMode == "none"
      && junk.shapeType == "rect" && junk.audioFadeIn == 0)

// Effect keyframe evaluation
var fxLayer = JELayer(name: "FX", kind: .video)
let glow = JEEffect(type: "deepGlow", intensity: 0, secondary: 40)
fxLayer.effects = [glow]
fxLayer.keyframes[JELayer.effectKey(glow.id, "intensity")] = [
    JEKeyframe(time: 0, value: 0, easing: .linear),
    JEKeyframe(time: 1, value: 2, easing: .linear)
]
check("effect keyframes evaluate",
      approx(fxLayer.evaluatedEffect(glow, atLocalTime: 0.5).intensity, 1))

// Split preserves effect keyframes on both halves
let fxSplit = fxLayer.splitKeyframes(atLocal: 0.5)
check("split keeps effect tracks both sides",
      fxSplit.first[JELayer.effectKey(glow.id, "intensity")] != nil
      && fxSplit.second[JELayer.effectKey(glow.id, "intensity")] != nil)

// Hold easing segment + custom overshoot easing stay finite
var holdLayer = JELayer(name: "H", kind: .video)
holdLayer.keyframes["rotation"] = [
    JEKeyframe(time: 0, value: 10, easing: .hold),
    JEKeyframe(time: 1, value: 90, easing: .linear)
]
check("hold segment holds value",
      approx(holdLayer.value(.rotation, atLocalTime: 0.99), 10)
      && approx(holdLayer.value(.rotation, atLocalTime: 1), 90))
let overshoot = JEEasing(kind: "custom", c1x: 0.2, c1y: 1.6, c2x: 0.4, c2y: 1)
check("overshoot easing finite + endpoints",
      approx(overshoot.apply(0), 0, 0.02) && approx(overshoot.apply(1), 1, 0.02)
      && overshoot.apply(0.5).isFinite)

print(failures == 0 ? "ALL TESTS PASSED" : "\(failures) TEST(S) FAILED")
exit(failures == 0 ? 0 : 1)

import Foundation

// Pure-logic unit tests, compiled with Models.swift and run in CI.
// Any failure exits non-zero and fails the build.
var failures = 0
var checkCount = 0
func check(_ name: String, _ cond: Bool) {
    checkCount += 1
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


// Sanitize: corrupt/huge values clamp, counts cap, duplicate IDs fixed
var corrupt2 = JEProject()
corrupt2.layers = (0..<600).map { _ in
    var l = JELayer(name: String(repeating: "x", count: 500), kind: .video)
    l.transform.scaleX = 1e308
    l.transform.positionX = .infinity
    l.letterSpacing = 1e20
    l.effects = [JEEffect(type: "gaussianBlur", intensity: 1e6, secondary: .nan)]
    l.keyframes = ["opacity": [JEKeyframe(time: .nan, value: 1e308)]]
    return l
}
corrupt2.layers[1].id = corrupt2.layers[0].id
corrupt2.sanitize()
check("sanitize caps layers", corrupt2.layers.count == 500)
check("sanitize clamps scale", corrupt2.layers[0].transform.scaleX <= 1000)
check("sanitize fixes inf position", corrupt2.layers[0].transform.positionX.isFinite)
check("sanitize clamps letterSpacing", corrupt2.layers[0].letterSpacing <= 500)
check("sanitize clamps effect intensity",
      (corrupt2.layers[0].effects.first?.intensity ?? 9999) <= 200)
check("sanitize drops nan keyframes", corrupt2.layers[0].keyframes.isEmpty)
check("sanitize dedupes ids", corrupt2.layers[0].id != corrupt2.layers[1].id)
check("sanitize caps name", corrupt2.layers[0].name.count <= 200)

// MARK: - Cycle 2 boundary tests
var activeLayer = JELayer(name: "A", kind: .video)
activeLayer.start = 1; activeLayer.duration = 2
check("isActive inside", activeLayer.isActive(at: 1) && activeLayer.isActive(at: 2.99))
check("isActive end exclusive", !activeLayer.isActive(at: 3) && !activeLayer.isActive(at: 0.99))
activeLayer.enabled = false
check("isActive disabled", !activeLayer.isActive(at: 2))

var unsorted = JELayer(name: "U", kind: .video)
unsorted.keyframes["opacity"] = [
    JEKeyframe(time: 2, value: 100, easing: .linear),
    JEKeyframe(time: 0, value: 0, easing: .linear)
]
check("unsorted keyframes evaluate", approx(unsorted.value(.opacity, atLocalTime: 1), 50))
var dupTime = JELayer(name: "D", kind: .video)
dupTime.keyframes["opacity"] = [
    JEKeyframe(time: 1, value: 10, easing: .linear),
    JEKeyframe(time: 1, value: 90, easing: .linear)
]
check("duplicate-time keyframes finite", dupTime.value(.opacity, atLocalTime: 1).isFinite)
check("easing clamps out of range",
      approx(JEEasing.linear.apply(-5), 0) && approx(JEEasing.linear.apply(5), 1)
      && JEEasing.easyEase.apply(2).isFinite)

var tr = JETransform()
for p in TransformProperty.allCases { tr.set(42, for: p) }
check("transform set/get all", TransformProperty.allCases.allSatisfy { tr.value(for: $0) == 42 })
check("mask defaults sane", JEMask().width > 0 && JEMask().opacity == 100)
check("unknown effect spec nil", EffectCatalog.spec("noSuchEffect") == nil)
check("unknown blend label capitalizes",
      EffectCatalog.blendModeLabel("vividLight") == "Vividlight")
check("geometric unknown is identity",
      GeometricEffects.contribution(type: "nope", intensity: 50, secondary: 1,
                                    local: 1, duration: 2) == GeometricEffects.Contribution())
check("slideIn decays to zero", approx(GeometricEffects.contribution(
    type: "slideIn", intensity: 300, secondary: 0.3, local: 5, duration: 6).offsetX, 0, 0.01))
check("spinIn starts rotated", GeometricEffects.contribution(
    type: "spinIn", intensity: 180, secondary: 0.3, local: 0, duration: 2).rotation == 180)
check("snap threshold exclusive", SnapLogic.snapped(1.09, candidates: [1],
                                                    threshold: 0.09) == 1.09)
check("beat detection zero duration",
      BeatDetection.beats(fromPeaks: [Float](repeating: 1, count: 100), duration: 0).isEmpty)
check("export name keeps spaces", ExportNaming.safeFileName("My Edit 2") == "My Edit 2")
check("time remap single keyframe", approx(TimeRemapMapping.sourceTime(
    keyframes: [JEKeyframe(time: 1, value: 4)], local: 0, fallback: 0), 4))
var audioOnly = JEProject()
audioOnly.audio = JEAudio(fileName: "s.mp3", name: "S", sourceDuration: 10)
check("audio-only duration", approx(audioOnly.duration, 10))
check("layer kind labels", LayerKind.allCases.allSatisfy { !$0.label.isEmpty && !$0.icon.isEmpty })
check("transform ranges ordered", TransformProperty.allCases.allSatisfy {
    $0.range.lowerBound < $0.range.upperBound
})

// .cube LUT parser
var cubeText = "TITLE \"test\"\nLUT_3D_SIZE 2\nDOMAIN_MIN 0 0 0\nDOMAIN_MAX 1 1 1\n"
for b in 0...1 { for g in 0...1 { for r in 0...1 {
    cubeText += "\(r) \(g) \(b)\n"
} } }
let parsedLUT = CubeLUT.parse(cubeText)
check("cube LUT parses", parsedLUT?.size == 2 && parsedLUT?.rgba.count == 32)
check("cube LUT identity data", parsedLUT?.rgba == CubeLUT.identity(size: 2))
check("cube LUT rejects truncated", CubeLUT.parse("LUT_3D_SIZE 4\n0 0 0\n") == nil)
check("cube LUT rejects bad size", CubeLUT.parse("LUT_3D_SIZE 1\n0 0 0\n") == nil
      && CubeLUT.parse("LUT_3D_SIZE 999\n") == nil)
check("cube LUT rejects empty", CubeLUT.parse("") == nil)
check("cube LUT rejects combined 1D+3D", CubeLUT.parse("LUT_1D_SIZE 2\n0 0 0\n1 1 1\nLUT_3D_SIZE 2\n0 0 0\n") == nil)
check("identity LUT size 4 count", CubeLUT.identity(size: 4).count == 256)

check("LUT presets generated", (0...3).allSatisfy {
    CubeLUT.preset($0).count == 16 * 16 * 16 * 4
        && CubeLUT.preset($0).allSatisfy { $0 >= 0 && $0 <= 1 }
})
check("LUT preset differs from identity",
      CubeLUT.preset(0) != CubeLUT.identity(size: 16))
check("catalog has lutPreset",
      types.contains("lutPreset") && EffectCatalog.spec("lutPreset") != nil)

var multiMask = JELayer(name: "M", kind: .video)
multiMask.mask = JEMask()
multiMask.extraMasks = [JEMask(), JEMask()]
var mmProject = JEProject(); mmProject.layers = [multiMask]
let mmData = try! JSONEncoder().encode(mmProject)
let mmDecoded = try! JSONDecoder().decode(JEProject.self, from: mmData)
check("extra masks round-trip", mmDecoded.layers[0].extraMasks.count == 2)
var manyMasks = JELayer(name: "MM", kind: .video)
manyMasks.extraMasks = (0..<20).map { _ in var m = JEMask(); m.shape = "blob"; return m }
manyMasks.sanitize()
check("extra masks capped + shape fixed",
      manyMasks.extraMasks.count == 8
      && manyMasks.extraMasks.allSatisfy { $0.shape == "ellipse" })

var lutLayer = JELayer(name: "LUT", kind: .video)
var lutFx = JEEffect(type: "lutFile", intensity: 100, secondary: 0)
lutFx.fileName = "grade.cube"
lutLayer.effects = [lutFx]
var lutProject = JEProject(); lutProject.layers = [lutLayer]
let lutData = try! JSONEncoder().encode(lutProject)
let lutDecoded = try! JSONDecoder().decode(JEProject.self, from: lutData)
check("effect fileName round-trips",
      lutDecoded.layers[0].effects[0].fileName == "grade.cube")

check("cube LUT rejects non-default domain",
      CubeLUT.parse("LUT_3D_SIZE 2\nDOMAIN_MAX 2 2 2\n"
          + String(repeating: "0 0 0\n", count: 8)) == nil)

// Cycle 18: LUT parser robustness + mask sanitize parity.
let crlfCube = "TITLE \"x\"\r\nLUT_3D_SIZE 2\r\n"
    + String(repeating: "0\t0\t0\r\n", count: 8)
check("cube LUT parses CRLF + tabs", CubeLUT.parse(crlfCube)?.size == 2)
check("cube LUT rejects wrong data count",
      CubeLUT.parse("LUT_3D_SIZE 2\n" + String(repeating: "0 0 0\n", count: 7)) == nil)
check("cube LUT rejects size 1",
      CubeLUT.parse("LUT_3D_SIZE 1\n0 0 0\n") == nil)
check("cube LUT rejects size 65",
      CubeLUT.parse("LUT_3D_SIZE 65\n") == nil)
let sciCube = "LUT_3D_SIZE 2\n" + String(repeating: "1e0 5e-1 0\n", count: 8)
check("cube LUT parses scientific notation",
      CubeLUT.parse(sciCube)?.rgba.first == 1)
var badMask = JELayer(name: "BM", kind: .video)
var bm = JEMask(); bm.shape = "blob"; badMask.mask = bm
badMask.sanitize()
check("main mask shape sanitized", badMask.mask?.shape == "ellipse")
var nanLayer = JELayer(name: "N", kind: .video)
nanLayer.start = .nan; nanLayer.duration = .infinity; nanLayer.speed = .nan
nanLayer.sanitize()
check("sanitize kills NaN/inf timing",
      nanLayer.start == 0 && nanLayer.duration == 1 && nanLayer.speed == 1)
var travFx = JEEffect(type: "lutFile", intensity: 100, secondary: 0)
travFx.fileName = "../../etc/passwd.cube"
var travLayer = JELayer(name: "T", kind: .video); travLayer.effects = [travFx]
travLayer.sanitize()
check("effect fileName path traversal stripped",
      travLayer.effects[0].fileName == "passwd.cube")

let pcPlan = PrecomposeMath.plan(spans: [(2, 3), (4, 4), (1, 1)])
check("precompose plan span + rebase",
      pcPlan?.compStart == 1 && pcPlan?.compDuration == 7
      && pcPlan?.rebasedStarts == [1, 3, 0])
check("precompose plan rejects empty/invalid",
      PrecomposeMath.plan(spans: []) == nil
      && PrecomposeMath.plan(spans: [(0, 0)]) == nil
      && PrecomposeMath.plan(spans: [(.nan, 1)]) == nil)
check("precompose depth cap",
      PrecomposeMath.depthAllowed(3) && !PrecomposeMath.depthAllowed(4))

check("catalog types unique",
      Set(EffectCatalog.all.map { $0.type }).count == EffectCatalog.all.count)
check("catalog defaults inside ranges",
      EffectCatalog.all.allSatisfy {
          $0.paramRange.contains($0.paramDefault)
          && $0.secondaryRange.contains($0.secondaryDefault)
          && $0.paramRange.lowerBound < $0.paramRange.upperBound
      })
check("blend modes unique + normal first",
      Set(EffectCatalog.blendModes).count == EffectCatalog.blendModes.count
      && EffectCatalog.blendModes.first == "normal")

let combinedCube = "LUT_1D_SIZE 2\n0 0 0\n1 1 1\nLUT_3D_SIZE 2\n"
    + String(repeating: "0.5 0.5 0.5\n", count: 8)
check("cube LUT refuses combined 1D+3D (full data)",
      CubeLUT.parse(combinedCube) == nil)
var travMedia = JELayer(name: "TM", kind: .video)
travMedia.mediaFileName = "../../secret.mp4"
travMedia.blendMode = "bogus"
travMedia.sanitize()
check("media fileName traversal stripped + blend fixed",
      travMedia.mediaFileName == "secret.mp4" && travMedia.blendMode == "normal")
var cycA = JELayer(name: "A", kind: .null)
var cycB = JELayer(name: "B", kind: .null)
cycA.parentID = cycB.id; cycB.parentID = cycA.id
var cycProject = JEProject(); cycProject.layers = [cycA, cycB]
cycProject.sanitize()
check("cyclic parents repaired",
      cycProject.layers[0].parentID == nil
      || cycProject.layers[1].parentID == nil)
var dupFx = JELayer(name: "D", kind: .video)
let sharedFx = JEEffect(type: "glow", intensity: 1, secondary: 10)
dupFx.effects = [sharedFx, sharedFx]
dupFx.sanitize()
check("duplicate effect IDs repaired",
      dupFx.effects[0].id != dupFx.effects[1].id)

let wrongTyped = #"{"name":"X","width":"1080","fps":29.97,"layers":[{"name":"L","kind":"video","duration":"3","speed":2}]}"#
let wtDecoded = try? JSONDecoder().decode(JEProject.self,
                                          from: Data(wrongTyped.utf8))
check("wrong-typed fields default instead of wiping project",
      wtDecoded?.width == 1080 && wtDecoded?.layers.first?.duration == 3
      && wtDecoded?.layers.first?.speed == 2)


// masksEnabled + mask identity tolerance
do {
    let json = #"{"name":"t","width":1080,"height":1920,"fps":30,"layers":[{"name":"L","kind":"solid","masksEnabled":false,"mask":{"shape":"rect"},"extraMasks":[{"shape":"triangle"}]}]}"#
    let p = try! JSONDecoder().decode(JEProject.self, from: Data(json.utf8))
    check("masksEnabled decodes", p.layers[0].masksEnabled == false)
    check("mask shape decodes", p.layers[0].mask?.shape == "rect")
    check("extra mask decodes", p.layers[0].extraMasks[0].shape == "triangle")
    let re = try! JSONEncoder().encode(p)
    let p2 = try! JSONDecoder().decode(JEProject.self, from: re)
    check("mask id round-trips", p2.layers[0].mask?.id == p.layers[0].mask?.id)
    check("masksEnabled round-trips", p2.layers[0].masksEnabled == false)
}


// Pen mask points: round-trip + sanitize cap/clamp
do {
    var pen = JEMask()
    pen.shape = "pen"
    pen.points = [MaskPoint(x: 0.5, y: 0.1), MaskPoint(x: 0.9, y: 0.9),
                  MaskPoint(x: 0.1, y: 0.9)]
    let data = try! JSONEncoder().encode(pen)
    let back = try! JSONDecoder().decode(JEMask.self, from: data)
    check("pen points round-trip", back.shape == "pen"
          && back.points == pen.points)
    var wild = JELayer(name: "P", kind: .solid)
    var wildMask = JEMask()
    wildMask.shape = "pen"
    wildMask.points = (0..<100).map { _ in MaskPoint(x: 99, y: -99) }
    wild.mask = wildMask
    wild.sanitize()
    check("pen points capped + clamped",
          wild.mask?.points.count == 64
          && wild.mask?.points.first?.x == 1.5
          && wild.mask?.points.first?.y == -0.5
          && wild.mask?.shape == "pen")
}


// Fixed composition duration
do {
    var proj = JEProject()
    var l = JELayer(name: "L", kind: .solid); l.duration = 10
    proj.layers = [l]
    check("duration derived from layers", proj.duration == 10)
    proj.fixedDuration = 4
    check("fixed duration wins", proj.duration == 4)
    let data = try! JSONEncoder().encode(proj)
    let back = try! JSONDecoder().decode(JEProject.self, from: data)
    check("fixed duration round-trips", back.fixedDuration == 4)
    proj.fixedDuration = .nan
    proj.sanitize()
    check("fixed duration NaN cleared", proj.fixedDuration == nil)
}

// Cycle 57: easing endpoints/monotonicity, transform accessors, ranges
do {
    for e in [JEEasing.linear, .easeIn, .easeOut, .easyEase] {
        check("easing \(e.kind) endpoints",
              abs(e.apply(0)) < 0.001 && abs(e.apply(1) - 1) < 0.001)
    }
    check("easing hold steps", JEEasing.hold.apply(0.99) == 0
          && JEEasing.hold.apply(1) == 1)
    check("easing clamps outside", JEEasing.linear.apply(-2) == 0
          && JEEasing.linear.apply(5) == 1)
    let samples = (0...10).map { JEEasing.easyEase.apply(Double($0) / 10) }
    check("easyEase monotonic",
          zip(samples, samples.dropFirst()).allSatisfy { $0 <= $1 + 0.0001 })
    var tr = JETransform()
    for p in TransformProperty.allCases {
        tr.set(42, for: p)
        check("transform set/get \(p.rawValue)", tr.value(for: p) == 42)
    }
    let comp = CGSize(width: 1080, height: 1920)
    check("position range follows comp",
          TransformProperty.positionX.range(compSize: comp) == -1080...2160
          && TransformProperty.positionY.range(compSize: comp) == -1920...3840)
    var act = JELayer(name: "A", kind: .solid)
    act.start = 2; act.duration = 3
    check("isActive boundaries", !act.isActive(at: 1.99)
          && act.isActive(at: 2) && act.isActive(at: 4.99)
          && !act.isActive(at: 5))
    act.enabled = false
    check("isActive disabled", !act.isActive(at: 3))
}


// Cycle 94: sanitize infinity, loopOut modes, time-remap speed
do {
    var proj = JEProject()
    proj.audio = JEAudio(fileName: "s.mp3", name: "S",
                         sourceDuration: .infinity)
    var lay = JELayer(name: "V", kind: .video)
    lay.duration = .infinity; lay.sourceDuration = .nan
    proj.layers = [lay]
    proj.sanitize()
    check("sanitize caps infinite audio duration",
          proj.audio?.sourceDuration == 0)
    check("sanitize caps infinite layer duration",
          proj.layers[0].duration == 1
          && proj.layers[0].sourceDuration == 0)
    var loop = JELayer(name: "L", kind: .solid)
    loop.keyframes["opacity"] = [JEKeyframe(time: 0, value: 0),
                                 JEKeyframe(time: 1, value: 10)]
    loop.loopMode = "pingpong"
    check("loopOut pingpong folds back",
          abs(loop.keyframedValue(key: "opacity", fallback: 0,
                                  atLocalTime: 1.5) - 5) < 0.001)
    loop.loopMode = "cycle"
    check("loopOut cycle repeats",
          abs(loop.keyframedValue(key: "opacity", fallback: 0,
                                  atLocalTime: 2.5) - 5) < 0.001)
    let remap = [JEKeyframe(time: 0, value: 0, easing: .linear),
                 JEKeyframe(time: 2, value: 1, easing: .linear)]
    check("time-remap speed is slope",
          abs(TimeRemapMapping.speed(keyframes: remap, local: 1)
              - 0.5) < 0.01)
    let frozen = [JEKeyframe(time: 0, value: 3),
                  JEKeyframe(time: 2, value: 3)]
    check("time-remap freeze speed zero",
          abs(TimeRemapMapping.speed(keyframes: frozen, local: 1)) < 0.001)
}

// Cycle 109: non-finite pure-logic guards + speed at t=0
do {
    check("remap NaN progress safe", TimeRemapCurve.mapped(mode: "reverse", p: .nan) == 1)
    let remap = [JEKeyframe(time: 0, value: 0, easing: .linear), JEKeyframe(time: 2, value: 1, easing: .linear)]
    check("remap speed at zero not halved",
          abs(TimeRemapMapping.speed(keyframes: remap, local: 0) - 0.5) < 0.01)
    check("remap speed NaN safe", TimeRemapMapping.speed(keyframes: remap, local: .nan) == 0)
    let c = GeometricEffects.contribution(type: "fadeInOut", intensity: .nan,
                                          secondary: .infinity, local: .nan, duration: .nan)
    check("geometric NaN inputs finite", c.opacity.isFinite && c.extraScale.isFinite)
    check("beat detection infinite duration empty",
          BeatDetection.beats(fromPeaks: [Float](repeating: 1, count: 100), duration: .infinity).isEmpty)
    check("snap ignores NaN candidates", SnapLogic.snapped(1, candidates: [.nan, 1.05], threshold: 0.1) == 1.05)
    check("snap NaN threshold identity", SnapLogic.snapped(1, candidates: [1], threshold: .nan) == 1)
    check("snap ignores infinite candidates", SnapLogic.snapped(1, candidates: [.infinity, 1.05], threshold: 0.1) == 1.05)
    check("snap negative threshold identity", SnapLogic.snapped(1, candidates: [1], threshold: -1) == 1)
    check("snap exact hit", SnapLogic.snapped(2, candidates: [0, 2, 4], threshold: 0.1) == 2)
    check("safe filename caps and cleans",
          ExportNaming.safeFileName("a/b:c").count == 5
          && ExportNaming.safeFileName(String(repeating: "x", count: 100)).count == 60)
}

// Cycles 115+: audit fixes — evaluated clamps, sanitize dedupe/alignment
do {
    var lay = JELayer(name: "B", kind: .video)
    let fx = JEEffect(type: "gaussianBlur", intensity: 10, secondary: 0)
    lay.effects = [fx]
    lay.keyframes[JELayer.effectKey(fx.id, "intensity")] =
        [JEKeyframe(time: 0, value: 100000)]
    let spec = EffectCatalog.spec("gaussianBlur")!
    check("evaluated effect keyframe clamped to spec",
          lay.evaluatedEffect(fx, atLocalTime: 0).intensity == spec.paramRange.upperBound)
    lay.keyframes["scaleX"] = [JEKeyframe(time: 0, value: 100000)]
    check("evaluated transform scale clamped",
          lay.evaluatedTransform(atLocalTime: 0).scaleX == 1000)
    var proj = JEProject()
    var dup = JELayer(name: "D", kind: .solid)
    dup.textAlignment = "diagonal"
    dup.keyframes["opacity"] = [JEKeyframe(time: 1, value: 10),
                                JEKeyframe(time: 0, value: 0),
                                JEKeyframe(time: 1, value: 90)]
    proj.layers = [dup]
    proj.sanitize()
    check("sanitize alignment defaults center",
          proj.layers[0].textAlignment == "center")
    check("sanitize keyframes sorted deduped last-wins",
          proj.layers[0].keyframes["opacity"]?.count == 2
          && proj.layers[0].keyframes["opacity"]?.last?.value == 90)
}

// Cycles 116+: duration NaN, sanitize sort-before-cap, fileName guard
do {
    var proj = JEProject()
    var nanLay = JELayer(name: "N", kind: .solid)
    nanLay.duration = .nan
    proj.layers = [nanLay]
    check("project duration NaN-proof", proj.duration.isFinite)
    var fx = JEEffect(type: "lutFile", intensity: 100, secondary: 0)
    fx.fileName = ".."
    var lay2 = JELayer(name: "L", kind: .solid)
    lay2.effects = [fx]
    lay2.keyframes["opacity"] = (0..<2005).reversed().map {
        JEKeyframe(time: Double($0), value: Double($0))
    }
    proj.layers = [lay2]
    proj.sanitize()
    check("sanitize effect fileName .. cleared",
          proj.layers[0].effects[0].fileName == nil)
    check("sanitize cap keeps latest keyframes",
          proj.layers[0].keyframes["opacity"]?.count == 2000
          && proj.layers[0].keyframes["opacity"]?.last?.time == 2004)
}

// Cycles 124+: split easing, phantom audio, finiteness, dup IDs
do {
    var lay = JELayer(name: "S", kind: .video)
    lay.duration = 4
    lay.keyframes["scaleX"] = [
        JEKeyframe(time: 2, value: 200, easing: .linear),
        JEKeyframe(time: 0, value: 100, easing: .hold),
        JEKeyframe(time: 1, value: 100, easing: .hold)
    ]
    let div = lay.splitKeyframes(atLocal: 1)
    check("split exact-kf keeps hold easing",
          div.second["scaleX"]?.first?.easing.kind == "hold")
    let div2 = lay.splitKeyframes(atLocal: 0.5)
    check("split unsorted picks chronological easing",
          div2.second["scaleX"]?.first?.easing.kind == "hold")

    var proj = JEProject()
    proj.audio = JEAudio(fileName: "..", name: "x", sourceDuration: 30)
    proj.sanitize()
    check("phantom audio dropped by sanitize", proj.audio == nil)

    var lay3 = JELayer(name: "U", kind: .solid)
    let unknown = JEEffect(type: "noSuchEffect", intensity: .nan,
                           secondary: .infinity)
    let ev = lay3.evaluatedEffect(unknown, atLocalTime: 0)
    check("unknown effect evaluated finite",
          ev.intensity.isFinite && ev.secondary.isFinite)
    var tr = JETransform()
    var parent = JETransform()
    parent.scaleX = 1000; parent.scaleY = 1000; parent.opacity = 100
    for _ in 0..<10 { tr = tr.parented(by: parent, compWidth: 1080, compHeight: 1920) }
    check("parented chain stays finite/bounded",
          tr.scaleX.isFinite && abs(tr.scaleX) <= 1000
          && tr.positionX.isFinite && abs(tr.positionX) <= 8192)

    var lay4 = JELayer(name: "D", kind: .solid)
    var m1 = JEMask(); var m2 = JEMask(); m2.id = m1.id
    lay4.mask = m1; lay4.extraMasks = [m2]
    let dupID = UUID()
    lay4.keyframes["opacity"] = [
        JEKeyframe(id: dupID, time: 0, value: 100),
        JEKeyframe(id: dupID, time: 1, value: 50)
    ]
    proj.layers = [lay4]
    proj.sanitize()
    let out = proj.layers[0]
    check("sanitize dedupes mask IDs", out.mask?.id != out.extraMasks[0].id)
    check("sanitize dedupes keyframe IDs",
          Set((out.keyframes["opacity"] ?? []).map { $0.id }).count == 2)

    check("easing NaN safe", JEEasing.linear.apply(.nan).isFinite
          && JEEasing.easyEase.apply(.nan).isFinite)
}


do {
    let cs = CGSize(width: 720, height: 1280)
    check("transform ranges comp-relative",
          TransformProperty.positionX.range(compSize: cs) == -720...1440
          && TransformProperty.positionY.range(compSize: cs) == -1280...2560
          && TransformProperty.opacity.range(compSize: cs) == 0...100)
}


do {
    var lay = JELayer(name: "R", kind: .video)
    var bad = JEKeyframe(time: 99999, value: 1e9)
    bad.easing.c1x = 1e9; bad.easing.c2y = .nan
    lay.timeRemapKeyframes = [JEKeyframe(time: 1, value: 2),
                              JEKeyframe(time: 1, value: 3), bad]
    var proj = JEProject(); proj.layers = [lay]
    proj.workStart = -5; proj.workEnd = 99999
    proj.sanitize()
    let remap = proj.layers[0].timeRemapKeyframes
    check("sanitize remap clamps + dedupes",
          remap.count == 2 && remap[0].value == 3
          && remap[1].time <= 7200 && remap[1].value <= 86400
          && remap[1].easing.c1x <= 1 && remap[1].easing.c2y.isFinite)
    check("sanitize work area clamps",
          proj.workStart == 0 && proj.workEnd == 3600)
}

// Still-image decode cap: 2x longest comp edge, clamped 1024...4096
do {
    var p = JEProject()  // 1080x1920
    check("still cap 1080x1920", p.stillImageMaxDimension == 3840)
    p.width = 720; p.height = 1280
    check("still cap 720x1280", p.stillImageMaxDimension == 2560)
    p.width = 3840; p.height = 2160
    check("still cap ceiling 4096", p.stillImageMaxDimension == 4096)
    p.width = 16; p.height = 16
    check("still cap floor 1024", p.stillImageMaxDimension == 1024)
}

// Bake fps: comp fps for short, bounded frames for long
check("bake fps short", bakeOutputFPS(duration: 10, fps: 30) == 30)
check("bake fps 60s", bakeOutputFPS(duration: 60, fps: 30) == 15)
check("bake fps 200s", bakeOutputFPS(duration: 200, fps: 30) == 8)
check("bake fps 600s ceiling", bakeOutputFPS(duration: 600, fps: 60) == 6)
check("bake fps nan safe", bakeOutputFPS(duration: .nan, fps: 30) == 30)

// Keyframe binary search: exact hits, duplicates, long tracks
do {
    var lay = JELayer(name: "K", kind: .video)
    lay.keyframes["opacity"] = (0...200).map {
        JEKeyframe(time: Double($0), value: Double($0), easing: .linear)
    }
    check("kf long track mid", approx(lay.value(.opacity, atLocalTime: 150.5), 150.5))
    check("kf long track exact", approx(lay.value(.opacity, atLocalTime: 77), 77))
    lay.keyframes["opacity"] = [
        JEKeyframe(time: 0, value: 0, easing: .linear),
        JEKeyframe(time: 1, value: 10, easing: .linear),
        JEKeyframe(time: 1, value: 20, easing: .linear),
        JEKeyframe(time: 2, value: 30, easing: .linear),
    ]
    check("kf duplicate time last wins", approx(lay.value(.opacity, atLocalTime: 1), 20))
    check("kf after duplicate", approx(lay.value(.opacity, atLocalTime: 1.5), 25))
}

// Speed rescale: source range invariant, floor doesn't inflate it
do {
    let r1 = rescaledSpeed(duration: 4, speed: 1, newSpeed: 2)
    check("speed 2x halves duration", approx(r1.duration, 2) && approx(r1.speed, 2))
    let r2 = rescaledSpeed(duration: 0.2, speed: 1, newSpeed: 4)
    check("speed floor keeps source range",
          approx(r2.duration * r2.speed, 0.2) && r2.duration >= 0.05)
    let r3 = rescaledSpeed(duration: 4, speed: 1, newSpeed: .nan)
    check("speed nan safe", approx(r3.duration * r3.speed, 4))
}

// bakeOutputFPS subnormal/zero safety (audit P3)
check("bake fps subnormal", bakeOutputFPS(duration: 1e-300, fps: 30) == 30)
check("bake fps zero", bakeOutputFPS(duration: 0, fps: 30) == 30)

// Empty-name sanitize fallbacks
do {
    var lay = JELayer(name: "   ", kind: .video)
    lay.sanitize()
    check("empty layer name fallback", lay.name == "Layer")
    var proj = JEProject()
    proj.name = "  "
    proj.sanitize()
    check("empty project name fallback", proj.name == "Untitled Edit")
}

// Ruler label stride caps
do {
    var p = JEProject()
    p.audio = JEAudio(fileName: "s.mp3", name: "S", sourceDuration: 30,
                      start: 0, trimStart: 5, trimEnd: 10)
    check("song trim end duration", approx(p.duration, 15))
    let oldJSON = Data("{\"fileName\":\"s.mp3\",\"name\":\"S\",\"sourceDuration\":30}".utf8)
    let decoded = try? JSONDecoder().decode(JEAudio.self, from: oldJSON)
    check("old audio JSON trimEnd defaults 0", decoded?.trimEnd == 0)
}
check("undo cap small", UndoLogic.cap(layers: 10) == 60)
check("undo cap mid", UndoLogic.cap(layers: 100) == 30)
check("undo cap huge", UndoLogic.cap(layers: 500) == 15)
check("ruler stride zoomed", RulerLogic.labelStride(pxPerSecond: 60, totalSeconds: 30) == 1)
check("ruler stride default", RulerLogic.labelStride(pxPerSecond: 35, totalSeconds: 30) == 1)
check("ruler stride zoomed out", RulerLogic.labelStride(pxPerSecond: 10, totalSeconds: 30) == 5)
check("ruler stride hour comp",
      RulerLogic.labelStride(pxPerSecond: 35, totalSeconds: 3601) == 30)
check("ruler stride nan safe",
      RulerLogic.labelStride(pxPerSecond: .nan, totalSeconds: .nan) == 1)

// Undo naming
do {
    var a = JEProject()
    var b = JEProject()
    b.layers = [JELayer(name: "Clip 1", kind: .video)]
    check("history add", HistoryNaming.describe(from: a, to: b) == "add Clip 1")
    check("history delete", HistoryNaming.describe(from: b, to: a) == "delete Clip 1")
    a = b; b.beats = [0.5]
    check("history beats", HistoryNaming.describe(from: a, to: b) == "beat markers")
    a = b; b.width = 720
    check("history comp settings",
          HistoryNaming.describe(from: a, to: b) == "Composition Settings")
}

do {
    var a = JEProject()
    a.layers = [JELayer(name: "Clip", kind: .video)]
    var b = a
    b.layers[0].start = 2
    check("history timing",
          HistoryNaming.describe(from: a, to: b) == "timing of Clip")
    check("ruler labels capped",
          [12.0, 42, 180].allSatisfy {
              3601 / Double(RulerLogic.labelStride(pxPerSecond: $0,
                                                   totalSeconds: 3601)) <= 151
          })
}

// History naming remaining branches + ruler extremes
do {
    var a = JEProject()
    a.layers = [JELayer(name: "Clip", kind: .video)]
    var b = a
    b.layers[0].effects = [JEEffect(type: "glow", intensity: 1, secondary: 10)]
    check("history effects",
          HistoryNaming.describe(from: a, to: b) == "effects on Clip")
    a = b; b.layers[0].keyframes["opacity"] = [JEKeyframe(time: 0, value: 50)]
    check("history keyframes",
          HistoryNaming.describe(from: a, to: b) == "keyframes on Clip")
    a = b; b.workStart = 1
    check("history work area",
          HistoryNaming.describe(from: a, to: b) == "work area")
    check("history identical",
          HistoryNaming.describe(from: a, to: a) == "edit")
    check("ruler stride inf/zero guards",
          RulerLogic.labelStride(pxPerSecond: .infinity, totalSeconds: 30) == 1
          && RulerLogic.labelStride(pxPerSecond: 0, totalSeconds: 0) >= 1)
}

// Sanitize: duplicate effect IDs renewed, keyframe tracks copied not orphaned
do {
    var l = JELayer(name: "Clip", kind: .video)
    let fx = JEEffect(type: "glow", intensity: 1, secondary: 10)
    l.effects = [fx, fx]
    l.keyframes[JELayer.effectKey(fx.id, "intensity")] =
        [JEKeyframe(time: 0, value: 0), JEKeyframe(time: 1, value: 5)]
    l.sanitize()
    check("sanitize dup effect ids renewed",
          l.effects.count == 2 && l.effects[0].id != l.effects[1].id)
    check("sanitize dup effect kf track copied",
          l.keyframes[JELayer.effectKey(l.effects[1].id, "intensity")]?.count == 2)
    check("sanitize dup effect kf ids renewed",
          Set((l.keyframes[JELayer.effectKey(l.effects[0].id, "intensity")] ?? [])
              .map { $0.id })
          .isDisjoint(with: (l.keyframes[JELayer.effectKey(l.effects[1].id, "intensity")] ?? [])
              .map { $0.id }))
}

// Sanitize: orphan effect-keyframe tracks pruned, live ones kept
do {
    var l = JELayer(name: "Clip", kind: .video)
    let fx = JEEffect(type: "glow", intensity: 1, secondary: 10)
    l.effects = [fx]
    l.keyframes[JELayer.effectKey(fx.id, "intensity")] =
        [JEKeyframe(time: 0, value: 1)]
    l.keyframes[JELayer.effectKey(UUID(), "intensity")] =
        [JEKeyframe(time: 0, value: 1)]
    l.keyframes["fx.not-a-uuid.intensity"] = [JEKeyframe(time: 0, value: 1)]
    l.keyframes["opacity"] = [JEKeyframe(time: 0, value: 100)]
    l.sanitize()
    check("sanitize orphan fx tracks pruned",
          l.keyframes.count == 2
          && l.keyframes[JELayer.effectKey(fx.id, "intensity")] != nil
          && l.keyframes["opacity"] != nil)
}

// Speed rescale duration ceiling + deep parent chain survives sanitize
do {
    let r = rescaledSpeed(duration: 400, speed: 1, newSpeed: 0.1)
    check("rescaledSpeed duration capped", r.duration == 3600)
    var p = JEProject()
    p.layers = (0..<100).map { JELayer(name: "L\($0)", kind: .null) }
    for i in 1..<100 { p.layers[i].parentID = p.layers[i - 1].id }
    p.sanitize()
    check("deep parent chain kept", p.layers[99].parentID == p.layers[98].id)
    p.layers[0].parentID = p.layers[99].id
    p.sanitize()
    check("parent cycle broken", p.layers.contains { $0.parentID == nil })
}

// Track-insert range: start-offset tracks, clamps, rejects
do {
    let a = trackInsertRange(trimStart: 0, wantedSourceLen: 5,
                             trackStart: 0.5, trackEnd: 10,
                             timelineRoomSource: 20)
    check("insert offset skipped", a?.srcStart == 0.5 && a?.skipped == 0.5
          && a?.sourceLen == 4.5)
    let b = trackInsertRange(trimStart: 2, wantedSourceLen: 5,
                             trackStart: 0.5, trackEnd: 6,
                             timelineRoomSource: 20)
    check("insert end clamp", b?.srcStart == 2 && b?.sourceLen == 4)
    check("insert past end nil", trackInsertRange(
        trimStart: 9.99, wantedSourceLen: 5, trackStart: 0,
        trackEnd: 10, timelineRoomSource: 20) == nil)
    check("insert nan nil", trackInsertRange(
        trimStart: .nan, wantedSourceLen: 5, trackStart: 0,
        trackEnd: 10, timelineRoomSource: 20) == nil)
    let c = trackInsertRange(trimStart: 0, wantedSourceLen: 5,
                             trackStart: 1, trackEnd: 10,
                             timelineRoomSource: 3)
    check("insert room clamp", c?.sourceLen == 2)
    // Cube input range: default ok, non-default refused
    let cube = "LUT_3D_SIZE 2\nLUT_3D_INPUT_RANGE 0 1\n"
        + String(repeating: "0 0 0\n", count: 8)
    check("cube default range ok", CubeLUT.parse(cube) != nil)
    check("cube shifted range refused", CubeLUT.parse(
        cube.replacingOccurrences(of: "0 1", with: "0 0.5")) == nil)
    // Comp pixel cap + layer end cap + string caps (cycles 364-366)
    var bigComp = JEProject(); bigComp.width = 4096; bigComp.height = 4096
    bigComp.sanitize()
    check("comp pixel cap 4K", bigComp.width * bigComp.height <= 3840 * 2160
          && bigComp.width == bigComp.height)
    var longLayer = JELayer(name: "L", kind: .solid)
    longLayer.start = 3500; longLayer.duration = 3500
    longLayer.sanitize()
    check("layer end cap", longLayer.start + longLayer.duration <= 3600.001)
    var strLayer = JELayer(name: "V", kind: .video)
    strLayer.effects = [JEEffect(type: String(repeating: "x", count: 500), intensity: 0, secondary: 0)]
    strLayer.sanitize()
    check("effect type cap", (strLayer.effects.first?.type.count ?? 999) <= 64)
    // Export naming edges (cycle 418)
    check("export name dots fallback", ExportNaming.safeFileName("...") == "Untitled Edit")
    check("export name leading dot stripped", ExportNaming.safeFileName(".hidden edit") == "hidden edit")
    check("export name cap retrim", ExportNaming.safeFileName(
        String(repeating: "x", count: 59) + " yyyyy").count == 59)
    // History naming edges (cycle 419)
    var renamed = JEProject(); renamed.name = "New Name"
    check("history rename", HistoryNaming.describe(from: JEProject(), to: renamed) == "rename project")
    var fixed = JEProject(); fixed.fixedDuration = 10
    check("history fixed duration", HistoryNaming.describe(from: JEProject(), to: fixed) == "Composition Settings")
    // Font whitelist + effect search aliases (cycles 427-428)
    var fontLayer = JELayer(name: "T", kind: .text)
    fontLayer.fontName = "Comic Sans MS"
    fontLayer.sanitize()
    check("font whitelist", fontLayer.fontName == "System Heavy")
    check("alias keylight", EffectCatalog.aliases(for: "chromaKey").contains("keylight"))
    check("alias s_shake", EffectCatalog.aliases(for: "shake").contains("s_shake"))
    // Audit test-gap batch (cycle 445)
    var child = JETransform(); child.rotation = 30
    var mirrorParent = JETransform(); mirrorParent.scaleX = -100
    check("parented mirror rotation", approx(
        child.parented(by: mirrorParent, compWidth: 1080, compHeight: 1920).rotation, -30))
    var wild = JELayer(name: "W", kind: .solid)
    wild.transform.rotation = 9999; wild.transform.opacity = -5
    wild.transform.anchorX = 99; wild.transform.positionX = .nan
    let ev = wild.evaluatedTransform(atLocalTime: 0)
    check("evaluated clamps", ev.rotation == 3600 && ev.opacity == 0
          && ev.anchorX == 3 && ev.positionX == 540)
    check("beat NaN peaks empty", BeatDetection.beats(
        fromPeaks: [Float](repeating: .nan, count: 200), duration: 10).isEmpty)
    check("rescaled inf finite", rescaledSpeed(
        duration: .infinity, speed: 1, newSpeed: 2).speed.isFinite)
    check("bake fps cap", bakeOutputFPS(duration: 0.05, fps: 10000) <= 240)
    check("remap unknown identity", approx(TimeRemapCurve.mapped(mode: "bogus", p: 0.4), 0.4))
    check("remap p clamp", approx(TimeRemapCurve.mapped(mode: "reverse", p: 2), 0))
    var loopLayer = JELayer(name: "L", kind: .solid)
    loopLayer.loopMode = "cycle"
    loopLayer.keyframes["opacity"] = [JEKeyframe(time: 1, value: 10),
                                      JEKeyframe(time: 3, value: 20)]
    check("loopOut wrap point", approx(loopLayer.keyframedValue(
        key: "opacity", fallback: 0, atLocalTime: 5), 10))
    loopLayer.loopMode = "pingpong"
    check("loopOut pingpong point", approx(loopLayer.keyframedValue(
        key: "opacity", fallback: 0, atLocalTime: 9), 10))
    // Easing + sanitize edges (cycle 450)
    check("hold easing mid", JEEasing.hold.apply(0.99) == 0
          && JEEasing.hold.apply(1) == 1)
    check("linear easing NaN", JEEasing.linear.apply(.nan) == 0)
    check("easy ease endpoints", approx(JEEasing.easyEase.apply(0), 0)
          && approx(JEEasing.easyEase.apply(1), 1)
          && approx(JEEasing.easyEase.apply(0.5), 0.5, 0.01))
    var wa = JEProject(); wa.workStart = 5; wa.workEnd = 2; wa.sanitize()
    check("work area inverted cleared", wa.workStart == nil && wa.workEnd == nil)
    var dup = JEProject()
    let dupLayer = JELayer(name: "D", kind: .solid)
    dup.layers = [dupLayer, dupLayer]; dup.sanitize()
    check("duplicate layer ids uniquified", dup.layers[0].id != dup.layers[1].id)
    var mk = JEProject(); mk.markers = [3, -1, .nan, 1]; mk.sanitize()
    check("markers filtered sorted", mk.markers == [1, 3])
    // Lossy decode: one bad element must not empty the collection.
    let lossyJSON = "{\"layers\":[42,{\"name\":\"Good\",\"kind\":\"solid\"}],\"beats\":[1,\"x\",2]}"
    let lossyProj = try! JSONDecoder().decode(
        JEProject.self, from: Data(lossyJSON.utf8))
    check("lossy layers keep good", lossyProj.layers.count == 1
          && lossyProj.layers[0].name == "Good")
    check("lossy beats keep good", lossyProj.beats == [1, 2])
    // Guide Layer: old JSON defaults false; explicit true round-trips.
    check("guide defaults false", lossyProj.layers[0].guideLayer == false)
    var guideProj = JEProject()
    var guideLayer = JELayer(name: "G", kind: .solid)
    guideLayer.guideLayer = true
    guideProj.layers = [guideLayer]
    let guideData = try! JSONEncoder().encode(guideProj)
    let guideBack = try! JSONDecoder().decode(JEProject.self, from: guideData)
    check("guide round-trips", guideBack.layers.first?.guideLayer == true)
    check("fx defaults on", lossyProj.layers[0].effectsEnabled == true)
    guideProj.layers[0].effectsEnabled = false
    let fxData = try! JSONEncoder().encode(guideProj)
    let fxBack = try! JSONDecoder().decode(JEProject.self, from: fxData)
    check("fx off round-trips", fxBack.layers.first?.effectsEnabled == false)
    check("shy defaults false", lossyProj.layers[0].shy == false)
    // One corrupt keyframe track must not drop the layer's other tracks.
    let kfJSON = "{\"layers\":[{\"name\":\"K\",\"kind\":\"solid\",\"keyframes\":{\"scaleX\":[{\"time\":0,\"value\":100}],\"opacity\":\"junk\"}}]}"
    let kfProj = try! JSONDecoder().decode(JEProject.self, from: Data(kfJSON.utf8))
    check("lossy kf track keeps good track",
          kfProj.layers.first?.keyframes["scaleX"]?.count == 1
          && kfProj.layers.first?.keyframes["opacity"] == nil)
}

check("speed parse plain", parseSpeedEntry("0.5") == 0.5)
check("speed parse x", parseSpeedEntry("2x") == 2)
check("speed parse stretch", parseSpeedEntry("200%") == 0.5)
check("speed parse comma", parseSpeedEntry("0,25") == 0.25)
check("speed parse junk", parseSpeedEntry("fast") == nil)
check("speed parse zero", parseSpeedEntry("0") == nil)
check("speed parse neg stretch", parseSpeedEntry("-50%") == nil)

// Track cap: 50 effects x 2 params + transform tracks must survive
// sanitize (was 64: effect animation silently dropped on relaunch).
var capLayer = JELayer(name: "Cap", kind: .solid)
for _ in 0..<50 {
    let fx = JEEffect(type: "glow", intensity: 50, secondary: 0)
    capLayer.effects.append(fx)
    capLayer.keyframes[JELayer.effectKey(fx.id, "intensity")] =
        [JEKeyframe(time: 0, value: 50, easing: .linear)]
    capLayer.keyframes[JELayer.effectKey(fx.id, "secondary")] =
        [JEKeyframe(time: 0, value: 0, easing: .linear)]
}
capLayer.keyframes["scaleX"] = [JEKeyframe(time: 0, value: 100, easing: .linear)]
capLayer.sanitize()
check("sanitize keeps 101 kf tracks", capLayer.keyframes.count == 101)

// Cycles 621+: junk kf track must not evict a real fx track at cap.
var junkLayer = capLayer
junkLayer.keyframes["zzjunk"] = [JEKeyframe(time: 0, value: 1, easing: .linear)]
for i in 0..<10 {
    junkLayer.keyframes["junk\(i)"] = [JEKeyframe(time: 0, value: 1, easing: .linear)]
}
junkLayer.sanitize()
check("junk tracks evicted before fx", junkLayer.keyframes.count == 108
      && junkLayer.keyframes.keys.filter { $0.hasPrefix("fx.") }.count == 100)
check("export name dot-space", ExportNaming.safeFileName(". .hidden") == "hidden")
check("export name emoji bytes",
      ExportNaming.safeFileName(String(repeating: "🔥", count: 60)).utf8.count <= 180)
var hostile = JEProject()
hostile.width = Int.max; hostile.height = 10
check("still cap no overflow", hostile.stillImageMaxDimension == 4096)
hostile.fixedDuration = 1e9
check("duration clamped", hostile.duration == 3600)
check("range hostile comp",
      TransformProperty.positionX.range(compSize: CGSize(width: -5, height: CGFloat.nan))
        == TransformProperty.positionX.range)
var loopInfLayer = JELayer(name: "Loop", kind: .solid)
loopInfLayer.loopMode = "cycle"
loopInfLayer.keyframes["scaleX"] = [JEKeyframe(time: 0, value: 100, easing: .linear),
                                 JEKeyframe(time: 1, value: 200, easing: .linear)]
check("loopOut t=inf is last", loopInfLayer.value(.scaleX, atLocalTime: .infinity) == 200)
check("beat sparse noise floor",
      BeatDetection.beats(fromPeaks: (0..<400).map { $0 % 50 == 0 ? Float(0.9) : Float(0.01) },
                          duration: 12).count <= 8)

check("expansion commas in string ok",
      !jsonDecodeExpansionRisk(Data(
        ("{\"text\":\"" + String(repeating: ",", count: 1_300_000)
         + "\"}").utf8)))
check("expansion escaped quote in string ok",
      !jsonDecodeExpansionRisk(Data(
        ("{\"text\":\"\\\"" + String(repeating: "{[,", count: 500_000)
         + "\"}").utf8)))
check("expansion real array risky",
      jsonDecodeExpansionRisk(Data(
        ("[" + String(repeating: "0,", count: 1_300_000) + "0]").utf8)))
check("preset unique 60-char",
      uniquePresetName(String(repeating: "a", count: 60),
                       taken: [String(repeating: "a", count: 60)]).count == 60)
check("preset unique whitespace",
      uniquePresetName("   ", taken: []) == "My Preset")
check("bake dims panorama refused",
      bakeDimensions(width: 16384, height: 2) == nil)
check("bake dims portrait kept",
      bakeDimensions(width: 1080, height: 1920)?.width == 1080
      && bakeDimensions(width: 1080, height: 1920)?.height == 1920)
check("bake dims odd evened",
      bakeDimensions(width: 1081, height: 1920)?.width == 1080)
check("bake dims 4k area capped",
      (bakeDimensions(width: 4096, height: 4096)?.width ?? 9999) <= 1440)

do {
    let e = JEEasing.easyEase
    let sub = e.subdivided(atProgress: 0.5)
    check("easing subdivided exists", sub != nil)
    if let sub {
        check("easing subdivided left continuous",
              approx(sub.left.apply(0.5), e.apply(0.25) / e.apply(0.5), 0.01))
        check("easing subdivided right continuous",
              approx(sub.right.apply(0.5),
                     (e.apply(0.75) - e.apply(0.5)) / (1 - e.apply(0.5)),
                     0.01))
    }
    check("easing subdivided linear nil",
          JEEasing.linear.subdivided(atProgress: 0.5) == nil)
}

// Cycles 701+: split exactly on a keyframe keeps its easing both sides
do {
    var l = JELayer(name: "S", kind: .solid)
    l.keyframes["scaleX"] = [
        JEKeyframe(time: 0, value: 100, easing: .easyEase),
        JEKeyframe(time: 1, value: 150, easing: .easyEase),
        JEKeyframe(time: 2, value: 200, easing: .easyEase)]
    let d = l.splitKeyframes(atLocal: 1)
    check("split on kf keeps left easing",
          d.first["scaleX"]?.first?.easing == JEEasing.easyEase)
    check("split on kf keeps right easing",
          d.second["scaleX"]?.first?.easing == JEEasing.easyEase)
}
check("ruler stride zoomed out",
      RulerLogic.labelStride(pxPerSecond: 0.1, totalSeconds: 3600) >= 300)
check("preset name newline-only",
      uniquePresetName("\n\n", taken: []) == "My Preset")
check("export name strips controls + trailing dots",
      ExportNaming.safeFileName("a\nb...") == "a-b")
check("cube LUT rejects malformed line",
      CubeLUT.parse("LUT_3D_SIZE 2\n0 0 0\njunk line here\n"
                    + String(repeating: "0 0 0\n", count: 7)) == nil)

// Cycles 717+: audit-verified pure fixes
do {
    let e = JEEasing(kind: "custom", c1x: 0.33, c1y: 1.2,
                     c2x: 0.67, c2y: 1.4)
    let sub = e.subdivided(atProgress: 0.41)
    check("subdivided survives sanitize clamp",
          sub == nil || ((-2...3).contains(sub!.right.c1y)
                         && (-2...3).contains(sub!.right.c2y)
                         && (-2...3).contains(sub!.left.c1y)
                         && (-2...3).contains(sub!.left.c2y)))
    var l = JELayer(name: "N", kind: .solid)
    l.keyframes["scaleX"] = [
        JEKeyframe(time: 0, value: 100), JEKeyframe(time: 1, value: 150),
        JEKeyframe(time: 2, value: 200)]
    let d = l.splitKeyframes(atLocal: .nan)
    check("split NaN keeps tracks",
          (d.first["scaleX"]?.count ?? 0) >= 3)
    var s = JELayer(name: "S2", kind: .solid)
    s.start = 3600; s.duration = 3; s.sanitize()
    check("sanitize end cap at start 3600", s.start + s.duration <= 3600.001)
}
check("cube rejects 4-component lines",
      CubeLUT.parse("LUT_3D_SIZE 2\n"
                    + String(repeating: "0 0 0 1\n", count: 8)) == nil)
check("export name dot-space-dot",
      ExportNaming.safeFileName("x. .") == "x")
do {
    let remap = [JEKeyframe(time: 0, value: 0, easing: .linear),
                 JEKeyframe(time: 1, value: 3, easing: .linear),
                 JEKeyframe(time: 2, value: 3.4, easing: .linear),
                 JEKeyframe(time: 3, value: 5.4, easing: .linear)]
    check("remap speed at last kf",
          approx(TimeRemapMapping.speed(keyframes: remap, local: 3), 2, 0.05))
}

check("speed entry spaced suffix",
      approx(parseSpeedEntry("0.5 x") ?? -1, 0.5)
      && approx(parseSpeedEntry("200 %") ?? -1, 0.5))

check("subdivided extreme custom refused",
      JEEasing(kind: "custom", c1x: 0.986, c1y: 0.056,
               c2x: 0.001, c2y: 0.912)
          .subdivided(atProgress: 0.758) == nil)
check("cube extended range preserved",
      (CubeLUT.parse("LUT_3D_SIZE 2\n"
                     + String(repeating: "1.5 -0.25 0.5\n", count: 8))?
          .rgba.first ?? 0) > 1.4)
do {
    var proj = JEProject()
    var a = JELayer(name: "A", kind: .video)
    var b = JELayer(name: "B", kind: .null)
    var c = JELayer(name: "C", kind: .null)
    a.parentID = b.id; b.parentID = c.id; c.parentID = b.id
    proj.layers = [a, b, c]
    proj.sanitize()
    check("parent cycle spares innocent",
          proj.layers[0].parentID == b.id
          && (proj.layers[1].parentID == nil
              || proj.layers[2].parentID == nil))
}
check("temperature default neutral",
      EffectCatalog.spec("temperature")?.paramDefault == 6500)

check("speed parse overflow/empty/suffix-only refused",
      parseSpeedEntry("1e999") == nil
      && parseSpeedEntry("") == nil
      && parseSpeedEntry("%") == nil
      && parseSpeedEntry("x") == nil
      && parseSpeedEntry("0%") == nil)

do {
    // Sparse kicks + noise bed: threshold floor must keep noise
    // bumps from becoming beats.
    var peaks = [Float](repeating: 0, count: 400)
    for i in stride(from: 20, to: 400, by: 40) { peaks[i] = 0.95 }
    for i in stride(from: 40, to: 400, by: 40) { peaks[i] = 0.02 }
    let beats = BeatDetection.beats(fromPeaks: peaks, duration: 20)
    check("beat sparse kicks ignore noise bed", beats.count <= 12)
}
check("geometric huge inputs finite", {
    let c = GeometricEffects.contribution(
        type: "shake", intensity: 1e308, secondary: 1e308,
        local: 1e308, duration: 1e308)
    return c.offsetX.isFinite && c.offsetY.isFinite
        && c.rotation.isFinite && c.extraScale.isFinite
}())

// Wrong-typed layers/audio throw (quarantine), missing defaults.
check("wrong-type layers throws",
      (try? JSONDecoder().decode(JEProject.self,
          from: Data(#"{"layers":{}}"#.utf8))) == nil)
check("wrong-type audio throws",
      (try? JSONDecoder().decode(JEProject.self,
          from: Data(#"{"audio":"junk"}"#.utf8))) == nil)
check("null layers/audio default",
      (try? JSONDecoder().decode(JEProject.self,
          from: Data(#"{"layers":null,"audio":null}"#.utf8))) != nil)
// Duplicate keyframes at track start: last wins (sanitize parity).
do {
    var lay = JELayer(name: "D", kind: .video)
    lay.keyframes["opacity"] = [
        JEKeyframe(time: 0, value: 10, easing: .linear),
        JEKeyframe(time: 0, value: 20, easing: .linear),
        JEKeyframe(time: 2, value: 30, easing: .linear),
    ]
    check("kf duplicate at start last wins",
          approx(lay.value(.opacity, atLocalTime: 0), 20))
    check("remap duplicate last wins",
          approx(TimeRemapMapping.sourceTime(
              keyframes: lay.keyframes["opacity"] ?? [],
              local: 0, fallback: -1), 20))
}

check("safe filename dots/backslash",
      safeMediaFileName("...") == nil
      && safeMediaFileName("..\\..\\secret.mp4") == "secret.mp4"
      && safeMediaFileName("a/b/clip.mp4") == "clip.mp4"
      && safeMediaFileName("") == nil)
check("geometric extraScale bounded",
      GeometricEffects.contribution(type: "zoomPunch", intensity: -1000,
          secondary: 1, local: 0, duration: 2).extraScale >= 0.05
      && GeometricEffects.contribution(type: "bounce", intensity: 1000,
          secondary: 1, local: 0, duration: 2).extraScale <= 3)
check("every geometric type non-identity", GeometricEffects.geometricTypes.allSatisfy {
    GeometricEffects.contribution(type: $0, intensity: 50, secondary: 1,
        local: 0.3, duration: 2) != GeometricEffects.Contribution()
})

check("percentValue trap-safe",
      percentValue(.nan) == 0 && percentValue(.infinity) == 0
      && percentValue(0.5) == 50 && percentValue(2) == 100
      && percentValue(-1) == 0)

// Cycles 845+: remap speed frozen outside range, cube strictness,
// filename byte cap.
do {
    let kfs = [JEKeyframe(time: 1, value: 0, easing: .linear),
               JEKeyframe(time: 2, value: 2, easing: .linear)]
    check("remap speed zero outside range",
          TimeRemapMapping.speed(keyframes: kfs, local: 0) == 0
          && TimeRemapMapping.speed(keyframes: kfs, local: 5) == 0
          && approx(TimeRemapMapping.speed(keyframes: kfs, local: 1.5), 2, 0.05))
}
check("cube rejects trailing junk + repeated size",
      CubeLUT.parse("LUT_3D_SIZE 2 junk\n0 0 0\n") == nil
      && CubeLUT.parse("LUT_3D_SIZE 2\nLUT_3D_SIZE 2\n") == nil
      && CubeLUT.parse("DOMAIN_MAX 1 1 1 junk\nLUT_3D_SIZE 2\n") == nil)
check("safe filename byte cap keeps extension", {
    let long = String(repeating: "\u{1F600}", count: 100) + ".mp4"
    guard let name = safeMediaFileName(long) else { return false }
    return name.utf8.count <= 200 && name.hasSuffix(".mp4")
}())
check("newline-only names fall back", {
    var proj = JEProject(); proj.name = "\n"
    var lay = JELayer(name: "\n", kind: .video)
    proj.layers = [lay]; lay.name = "\n"
    proj.sanitize()
    return proj.name == "Untitled Edit"
        && proj.layers.first?.name == "Layer"
}())

// Cycles 870+: fade/dip short-layer peak, slide clamp, filename
// hardening, easing whitelist, single-sided work area, beats cap.
check("fade peaks at full opacity on short layer", approx(
    GeometricEffects.contribution(type: "fadeInOut", intensity: 0.3,
        secondary: 0, local: 0.25, duration: 0.5).opacity, 1))
check("slideIn full 1080 reachable", approx(
    GeometricEffects.contribution(type: "slideIn", intensity: 1080,
        secondary: 0.3, local: 0, duration: 2).offsetX, -1080))
check("safe filename trims + rejects phantom", 
      safeMediaFileName(" clip.mp4 ") == "clip.mp4"
      && safeMediaFileName(".mp4") == nil
      && safeMediaFileName(".hidden.mp4") == nil
      && safeMediaFileName("clip.mp4", cap: -5) == nil)
check("easing kind whitelist", {
    var lay = JELayer(name: "C", kind: .video)
    lay.keyframes["positionX"] = [JEKeyframe(
        time: 0, value: 0,
        easing: JEEasing(kind: "banana", c1x: 0, c1y: 0, c2x: 1, c2y: 1))]
    lay.sanitize()
    return lay.keyframes["positionX"]?.first?.easing.kind == "easyEase"
}())
check("single-sided work area completed", {
    var proj = JEProject(); proj.workStart = 2; proj.workEnd = nil
    proj.sanitize()
    let startOK = proj.workStart == 2 && proj.workEnd == 3600
    var proj2 = JEProject(); proj2.workStart = nil; proj2.workEnd = 5
    proj2.sanitize()
    return startOK && proj2.workStart == 0 && proj2.workEnd == 5
}())
check("beats cap keeps detected tail", {
    var proj = JEProject()
    proj.beats = (0..<15000).map { Double($0) * 0.24 }
    proj.sanitize()
    return proj.beats.count == 15000
}())

check("filename grapheme cap keeps extension",
      safeMediaFileName("clip.mp4", cap: 5) == "c.mp4"
      && safeMediaFileName(String(repeating: "a", count: 130) + ".cube",
                           cap: 120)?.hasSuffix(".cube") == true
      && safeMediaFileName("clip.", cap: 160) == nil)
check("easing non-finite controls finite out",
      JEEasing(kind: "custom", c1x: .nan, c1y: .infinity,
               c2x: 1, c2y: 1).apply(0.5).isFinite)
check("speed entry rejects hex", parseSpeedEntry("0x1p4") == nil
      && parseSpeedEntry("0.5x") == 0.5)
check("remap cap keeps latest", {
    var lay = JELayer(name: "R", kind: .video)
    lay.timeRemapKeyframes = (0..<600).map {
        JEKeyframe(time: Double($0), value: Double($0)) }
    lay.sanitize()
    return lay.timeRemapKeyframes.count == 500
        && lay.timeRemapKeyframes.first?.time == 100
}())
check("shake cover scale at 720 wide", {
    let c = GeometricEffects.contribution(
        type: "shake", intensity: 120, secondary: 24,
        local: 0.5, duration: 2)
    return (c.extraScale - 1) * 360 >= 120
}())

check("speed entry 0.10x and 10x parse",
      parseSpeedEntry("0.10x") == 0.1 && parseSpeedEntry("10x") == 10
      && parseSpeedEntry("0x10") == nil)
check("reversed long track evaluates sorted", {
    var lay = JELayer(name: "Rev", kind: .video)
    lay.keyframes["opacity"] = (0..<100).reversed().map {
        JEKeyframe(time: Double($0), value: Double($0),
                   easing: .linear) }
    return approx(lay.value(.opacity, atLocalTime: 50.5), 50.5, 0.01)
}())
check("catalog categories exact alphabetical",
      EffectCatalog.categories == ["Blur & Sharpen", "Channel",
          "Color Correction", "Distort", "Generate", "Keying",
          "Matte", "Noise & Grain", "Perspective", "Stylize",
          "Transition"])
check("search glitch and cutout terms", {
    guard let rgb = EffectCatalog.spec("rgbSplit"),
          let chroma = EffectCatalog.spec("chromaKey"),
          let bw = EffectCatalog.spec("blackWhite"),
          let dip = EffectCatalog.spec("dip") else { return false }
    return EffectCatalog.matches(rgb, query: "glitch")
        && EffectCatalog.matches(chroma, query: "remove bg")
        && EffectCatalog.matches(chroma, query: "blue screen")
        && EffectCatalog.matches(bw, query: "grayscale")
        && EffectCatalog.matches(dip, query: "fade to black")
}())
check("search plurals and grading phrases", {
    guard let lut = EffectCatalog.spec("lutPreset"),
          let blur = EffectCatalog.spec("directionalBlur"),
          let fade = EffectCatalog.spec("fadeInOut") else { return false }
    return EffectCatalog.matches(lut, query: "color grading")
        && EffectCatalog.matches(lut, query: "colour correction")
        && EffectCatalog.matches(blur, query: "motion blur")
        && EffectCatalog.matches(blur, query: "rsmb")
        && EffectCatalog.matches(fade, query: "cross dissolve")
        && EffectCatalog.matches(fade, query: "transitions")
}())
check("bounce overshoot then undershoot", {
    let a = GeometricEffects.contribution(
        type: "bounce", intensity: 45, secondary: 0.6,
        local: 0, duration: 2).extraScale
    let b = GeometricEffects.contribution(
        type: "bounce", intensity: 45, secondary: 0.6,
        local: 0.2, duration: 2).extraScale
    return approx(a, 1.45, 0.01) && b < 0.85
}())
check("fade ends at zero", {
    let end = GeometricEffects.contribution(
        type: "fadeInOut", intensity: 0.3, secondary: 0,
        local: 2, duration: 2).opacity
    let near = GeometricEffects.contribution(
        type: "fadeInOut", intensity: 0.3, secondary: 0,
        local: 1.85, duration: 2).opacity
    return end == 0 && approx(near, 0.5, 0.01)
}())
check("mirror scale preserved", {
    var lay = JELayer(name: "M", kind: .video)
    lay.transform.scaleX = -100
    lay.transform.rotation = -30
    let tr = lay.evaluatedTransform(atLocalTime: 0)
    return tr.scaleX == -100 && tr.rotation == -30
}())
check("history song/markers branches", {
    var a = JEProject(); var b = JEProject()
    b.audio = JEAudio(fileName: "s.mp3", name: "S")
    let song = HistoryNaming.describe(from: a, to: b)
    a = JEProject(); b = JEProject(); b.markers = [1]
    return song == "song change"
        && HistoryNaming.describe(from: a, to: b)
            == "composition markers"
}())

check("easing steep handles continuous", {
    let e = JEEasing(kind: "custom", c1x: 0, c1y: 1.4, c2x: 0, c2y: -0.4)
    return abs(e.apply(0.00009) - e.apply(0.00011)) < 0.02
        && e.apply(0.0001) > 0.1
}())

check("effect search tokenized tutorial phrases", {
    guard let shake = EffectCatalog.spec("shake"),
          let glow = EffectCatalog.spec("glow"),
          let chroma = EffectCatalog.spec("chromaKey") else { return false }
    return EffectCatalog.matches(shake, query: "sapphire shake")
        && EffectCatalog.matches(glow, query: "glow radius")
        && EffectCatalog.matches(chroma, query: "remove background")
        && !EffectCatalog.matches(shake, query: "glow radius")
}())

check("dedupe cluster anchor, not chain", {
    var l = JELayer(name: "C", kind: .solid)
    let kfs = (0..<10).map { JEKeyframe(time: Double($0) * 0.00006,
                                        value: Double($0), easing: .linear) }
    l.keyframes["opacity"] = kfs; l.timeRemapKeyframes = kfs
    l.sanitize()
    return l.keyframes["opacity"]?.count == 5
        && l.keyframes["opacity"]?.map { $0.value } == [1, 3, 5, 7, 9]
        && l.timeRemapKeyframes.count == 5
}())
check("beat crescendo does not collapse to one", {
    var peaks = [Float](repeating: 0, count: 1000)
    for k in 0...10 { peaks[100 + 30 * k] = Float(0.30 + 0.05 * Double(k)) }
    let b = BeatDetection.beats(fromPeaks: peaks, duration: 10)
    return b.count >= 10 && approx(b.last ?? -1, 4.0, 0.01)
}())
check("beat detection quiet song relative floors", {
    var peaks = [Float](repeating: 0.0008, count: 1000)
    for beat in stride(from: 50, to: 1000, by: 50) { peaks[beat] = 0.0095 }
    let b = BeatDetection.beats(fromPeaks: peaks, duration: 10)
    var silent = [Float](repeating: 0, count: 1000)
    // 0.0009, not 0.001: Float(0.001) > 0.001 passes the silence
    // guard and yields 19 beats (traced, cycle 1226).
    for beat in stride(from: 50, to: 1000, by: 50) { silent[beat] = 0.0009 }
    return b.count == 19
        && BeatDetection.beats(fromPeaks: silent, duration: 10).isEmpty
}())
check("remap speed at kink is outgoing segment", {
    let kfs = [JEKeyframe(time: 0, value: 0, easing: .linear),
               JEKeyframe(time: 1, value: 3, easing: .linear),
               JEKeyframe(time: 2, value: 3.4, easing: .linear)]
    return approx(TimeRemapMapping.speed(keyframes: kfs, local: 1), 0.4, 0.05)
}())
check("search stemming synonyms vibrance", {
    func m(_ type: String, _ q: String) -> Bool {
        EffectCatalog.spec(type).map { EffectCatalog.matches($0, query: q) } ?? false }
    return m("lutPreset", "colours grading effects")
        && m("brightnessContrast", "brightness and contrast")
        && m("hueSaturation", "hue/saturation")
        && !m("vibrance", "temperature")
        && m("temperature", "white balance")
        && !m("vibrance", "white balance")
}())
check("transform clamp parity fast vs keyframed", {
    var l = JELayer(name: "W", kind: .solid)
    l.transform.anchorX = -99; l.transform.anchorY = 99
    l.transform.positionX = -99999; l.transform.positionY = 99999
    l.transform.scaleX = -9999; l.transform.scaleY = 9999
    l.transform.rotation = -9999; l.transform.opacity = 999
    let fast = l.evaluatedTransform(atLocalTime: 0)
    l.keyframes["opacity"] = [JEKeyframe(time: 0, value: 999, easing: .linear)]
    let keyed = l.evaluatedTransform(atLocalTime: 0)
    return fast == keyed && fast.opacity == 100 && fast.scaleX == -1000
}())
check("catalog per-effect category and names", {
    func cat(_ t: String) -> String { EffectCatalog.spec(t)?.category ?? "" }
    func nm(_ t: String) -> String { EffectCatalog.spec(t)?.name ?? "" }
    return cat("dropShadow") == "Perspective"
        && cat("kaleidoscope") == "Stylize"
        && cat("mirrorTile") == "Stylize"
        && cat("choker") == "Matte"
        && nm("posterize") == "Posterize (Color Levels)"
        && nm("kaleidoscope") == "CC Kaleida"
        && EffectCatalog.all.count == 56
        && EffectCatalog.blendModes.count == 19
}())
check("effect decode missing params take spec defaults", {
    func dec(_ s: String) -> JEEffect? {
        try? JSONDecoder().decode(JEEffect.self, from: Data(s.utf8)) }
    let bc = dec("{\"type\":\"brightnessContrast\"}")
    let partial = dec("{\"type\":\"brightnessContrast\",\"intensity\":20}")
    let temp = dec("{\"type\":\"temperature\"}")
    let untyped = dec("{}")
    let unknown = dec("{\"type\":\"noSuchEffect\"}")
    return bc?.intensity == 0 && bc?.secondary == 100
        && partial?.intensity == 20 && partial?.secondary == 100
        && temp?.intensity == 6500
        && untyped?.intensity == 0 && unknown?.secondary == 0
}())
check("lowercase fx key still evaluates after sanitize", {
    var l = JELayer(name: "F", kind: .solid)
    let fx = JEEffect(type: "gaussianBlur", intensity: 0, secondary: 0)
    l.effects = [fx]
    l.keyframes["fx.\(fx.id.uuidString.lowercased()).intensity"] =
        [JEKeyframe(time: 0, value: 10, easing: .linear)]
    l.sanitize()
    return approx(l.evaluatedEffect(fx, atLocalTime: 0).intensity, 10)
}())
check("cube BOM stripped",
      CubeLUT.parse("\u{FEFF}LUT_3D_SIZE 2\n"
          + String(repeating: "0 0 0\n", count: 8))?.size == 2)
check("alias phrases resolve", {
    func m(_ type: String, _ q: String) -> Bool {
        EffectCatalog.spec(type).map { EffectCatalog.matches($0, query: q) } ?? false }
    return m("chromaKey", "color key") && m("hueSaturation", "hsl")
        && m("curves", "rgb curves") && m("tilt3d", "3d rotation")
        && m("shake", "animation combo") && m("shake", "s_shake")
        && m("grain", "adjust filter") && m("grain", "add grain")
        && !m("grain", "animation combo")
}())

check("beat endpoints detectable", {
    var peaks = [Float](repeating: 0, count: 1000)
    peaks[0] = 0.9; peaks[999] = 0.9
    for k in 1...8 { peaks[k * 100] = 0.8 }
    let b = BeatDetection.beats(fromPeaks: peaks, duration: 10)
    return b.first == 0 && (b.last ?? 0) > 9.9
}())

check("beat refractory anchored window", {
    var peaks = [Float](repeating: 0, count: 1000)
    peaks[100] = 0.5; peaks[120] = 0.9; peaks[140] = 0.95; peaks[150] = 0.9
    for k in 2...8 { peaks[k * 100] = 0.8 }
    let b = BeatDetection.beats(fromPeaks: peaks, duration: 10)
    let gapsOK = zip(b, b.dropFirst()).allSatisfy { $1 - $0 >= 0.24 - 0.001 }
    return gapsOK && b.contains { approx($0, 1.2, 0.02) }
        && !b.contains { approx($0, 1.4, 0.02) }
}())
check("cube inline comments", {
    CubeLUT.parse("LUT_3D_SIZE 2 # size\n"
        + String(repeating: "0 0 0 # note\n", count: 8))?.size == 2
        && CubeLUT.parse("LUT_3D_SIZE 2\n0 0 #0\n"
            + String(repeating: "0 0 0\n", count: 7)) == nil
}())
check("easing controls clamped in apply", {
    let wild = JEEasing(kind: "custom", c1x: -5, c1y: 99, c2x: 5, c2y: -99)
    let clamped = JEEasing(kind: "custom", c1x: 0, c1y: 3, c2x: 1, c2y: -2)
    return [0.1, 0.3, 0.5, 0.7, 0.9].allSatisfy {
        approx(wild.apply($0), clamped.apply($0), 0.0001)
    }
}())
check("search query caps", {
    guard let glow = EffectCatalog.spec("glow") else { return false }
    return EffectCatalog.matches(glow, query:
               String(repeating: "glow ", count: 40) + "zzzqqq")
        && !EffectCatalog.matches(glow, query: "glow zzzqqq")
        && EffectCatalog.matches(glow, query:
               "glow glow glow glow glow glow glow glow zzzqqq")
        && !EffectCatalog.matches(glow, query:
               "glow glow glow glow glow glow glow zzzqqq")
}())
check("beats/markers over 3600 dropped not clamped", {
    var p = JEProject()
    p.beats = [3600, 3600.01, 90000, 1]; p.markers = [7200, 2]
    p.sanitize()
    return p.beats == [1, 3600] && p.markers == [2]
}())
check("kf/remap negative time floor -3600", {
    var l = JELayer(name: "H", kind: .video)
    l.keyframes["opacity"] = [JEKeyframe(time: -10000, value: 50)]
    l.timeRemapKeyframes = [JEKeyframe(time: -10000, value: 5)]
    l.audioFadeIn = 45; l.audioFadeOut = -1
    l.sanitize()
    return l.keyframes["opacity"]?.first?.time == -3600
        && l.timeRemapKeyframes.first?.time == -3600
        && l.audioFadeIn == 30 && l.audioFadeOut == 0
}())
check("duration edge branches", {
    var p = JEProject()
    var inf = JELayer(name: "I", kind: .video)
    inf.start = 0; inf.duration = .infinity
    p.layers = [inf]
    p.audio = JEAudio(fileName: "s.mp3", name: "S", sourceDuration: 10)
    let infFallsToAudio = approx(p.duration, 10)
    var short = JELayer(name: "S", kind: .video); short.duration = 1.5
    p.layers = [short]
    let songNoExtend = approx(p.duration, 1.5)
    p.fixedDuration = 0
    let fixedZeroIgnored = approx(p.duration, 1.5)
    p.layers = []; p.audio?.start = .infinity
    return infFallsToAudio && songNoExtend && fixedZeroIgnored
        && approx(p.duration, 3)
}())
check("search empty query matches all", {
    EffectCatalog.all.allSatisfy { EffectCatalog.matches($0, query: "") }
        && EffectCatalog.all.allSatisfy { EffectCatalog.matches($0, query: "effects") }
}())
check("search stopwords", EffectCatalog.all.contains {
    $0.type == "hueSaturation"
        && EffectCatalog.matches($0, query: "hue and saturation")
})
check("beat NaN peak cleaned", {
    var pk = [Float](repeating: 0.01, count: 200)
    for i in stride(from: 10, to: 200, by: 20) { pk[i] = 1 }
    pk[9] = .nan
    return BeatDetection.beats(fromPeaks: pk, duration: 10).count >= 5
}())
check("trimStart clamped to source", {
    var l = JELayer(name: "T", kind: .video)
    l.sourceDuration = 3; l.trimStart = 86400; l.duration = 3; l.speed = 1
    l.sanitize()
    return approx(l.trimStart, 0)
}())
// Timeline edit math: split at beats / ripple / trim / sequence
check("beat split inside only", TimelineEditMath.beatSplitTimes(
    start: 1, end: 4, beats: [0.5, 1, 2, 3, 4, 4.5]) == [2, 3])
check("beat split unsorted dupes junk", TimelineEditMath.beatSplitTimes(
    start: 0, end: 3, beats: [2, .nan, 1, 1, .infinity]) == [1, 2])
check("beat split min segment edges", TimelineEditMath.beatSplitTimes(
    start: 0, end: 2, beats: [0.05, 0.5, 0.53, 1.95]).isEmpty == false
    && TimelineEditMath.beatSplitTimes(
        start: 0, end: 2, beats: [0.05, 0.5, 0.53, 1.95]) == [0.5])
check("beat split empty/invalid", TimelineEditMath.beatSplitTimes(
    start: 2, end: 2, beats: [2]).isEmpty
    && TimelineEditMath.beatSplitTimes(
        start: .nan, end: 3, beats: [1]).isEmpty)
check("ripple shifts later layers only", approx(
    TimelineEditMath.rippleStart(5, deletedStart: 2, deletedEnd: 4), 3)
    && approx(TimelineEditMath.rippleStart(
        4, deletedStart: 2, deletedEnd: 4), 2)
    && approx(TimelineEditMath.rippleStart(
        3, deletedStart: 2, deletedEnd: 4), 3)
    && approx(TimelineEditMath.rippleStart(
        1, deletedStart: 2, deletedEnd: 4), 1))
check("ripple playhead follows content", approx(
    TimelineEditMath.ripplePlayhead(6, deletedStart: 2, deletedEnd: 4), 4)
    && approx(TimelineEditMath.ripplePlayhead(
        3, deletedStart: 2, deletedEnd: 4), 2)
    && approx(TimelineEditMath.ripplePlayhead(
        1, deletedStart: 2, deletedEnd: 4), 1))
check("trim head delta inside only", approx(
    TimelineEditMath.trimHeadDelta(start: 1, end: 5, playhead: 2.5) ?? -1, 1.5)
    && TimelineEditMath.trimHeadDelta(start: 1, end: 5, playhead: 1) == nil
    && TimelineEditMath.trimHeadDelta(start: 1, end: 5, playhead: 0.5) == nil
    && TimelineEditMath.trimHeadDelta(start: 1, end: 5, playhead: 4.99) == nil)
check("trim tail duration inside only", approx(
    TimelineEditMath.trimTailDuration(start: 1, end: 5, playhead: 3) ?? -1, 2)
    && TimelineEditMath.trimTailDuration(start: 1, end: 5, playhead: 5) == nil
    && TimelineEditMath.trimTailDuration(start: 1, end: 5, playhead: 6) == nil
    && TimelineEditMath.trimTailDuration(
        start: 1, end: 5, playhead: .nan) == nil)
check("sequence end to end anchored", TimelineEditMath.sequenceStarts(
    durations: [2, 3, 1], firstStart: 0.5, overlap: 0) == [0.5, 2.5, 5.5])
check("sequence overlap joins", TimelineEditMath.sequenceStarts(
    durations: [2, 2], firstStart: 0, overlap: 0.25) == [0, 1.75])
check("sequence overlap clamped forward", {
    let s = TimelineEditMath.sequenceStarts(
        durations: [0.1, 2, 2], firstStart: 0, overlap: 5)
    return s.count == 3 && s[1] > s[0] && s[2] > s[1]
}())
check("sequence junk durations finite", TimelineEditMath.sequenceStarts(
    durations: [.nan, 1], firstStart: 1, overlap: .nan)
    .allSatisfy { $0.isFinite })
check("parent opacity child partial", {
    var c = JETransform(); c.opacity = 80
    var p = JETransform(); p.opacity = 50
    return approx(c.parented(by: p, compWidth: 1080,
                             compHeight: 1920).opacity, 40)
}())
check("grandparent opacity chain multiplies", {
    var c = JETransform(); c.opacity = 100
    var p = JETransform(); p.opacity = 50
    let once = c.parented(by: p, compWidth: 1080, compHeight: 1920)
    return approx(once.parented(by: p, compWidth: 1080,
                                compHeight: 1920).opacity, 25)
}())

check("test count pinned", checkCount >= 365)

print(failures == 0 ? "ALL TESTS PASSED" : "\(failures) TEST(S) FAILED")
exit(failures == 0 ? 0 : 1)

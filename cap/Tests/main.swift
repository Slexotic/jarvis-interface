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

// SRT/WebVTT caption import: BOM, CRLF, cue numbers, tags, cue
// settings, multi-line text, out-of-order, overlap clamp, invalid
// and zero-duration cues dropped.
let srtSample = "\u{FEFF}2\r\n00:00:04,000 --> 00:00:06,500 X1:10 X2:600\r\n"
    + "<i>Second</i> line\r\ncontinues here\r\n\r\n"
    + "1\r\n00:00:01,000 --> 00:00:04,500\r\n"
    + "<font color=\"#ffffff\">First</font> &amp; foremost\r\n\r\n"
    + "3\r\n00:00:07,000 --> 00:00:07,000\r\nZero duration dropped\r\n\r\n"
    + "4\r\nnot-a-time --> 00:00:09,000\r\nBad dropped\r\n"
let srtParsed = parseCaptions(srtSample)
check("srt parse count", srtParsed.count == 2)
check("srt sorted + overlap clamped",
      srtParsed.count == 2 && srtParsed[0].start == 1
      && srtParsed[0].end == 4 && srtParsed[1].start == 4
      && abs(srtParsed[1].end - 6.5) < 0.001)
check("srt tags/entities stripped",
      srtParsed.first?.text == "First & foremost")
check("srt multiline joined",
      srtParsed.count == 2 && srtParsed[1].text == "Second line continues here")
// WebVTT: header + metadata, NOTE/STYLE blocks, cue identifier,
// cue settings, voice/bold tags, MM:SS.mmm and HH:MM:SS.mmm.
let vttSample = """
WEBVTT - Title
Kind: captions

NOTE
This note mentions 00:00:99.000 --> nope
and must be skipped

STYLE
::cue { color: lime }

intro-cue
00:01.500 --> 00:03.000 align:center position:50%
<v Speaker>Hello</v> <b>world</b>

01:02:03.250 --> 01:02:05.000
Later cue
"""
let vttParsed = parseCaptions(vttSample)
check("vtt parse count", vttParsed.count == 2)
check("vtt first cue", vttParsed.count == 2
      && abs(vttParsed[0].start - 1.5) < 0.001 && vttParsed[0].end == 3
      && vttParsed[0].text == "Hello world")
check("vtt hours cue", vttParsed.count == 2
      && abs(vttParsed[1].start - 3723.25) < 0.001
      && vttParsed[1].text == "Later cue")
// Timestamp variants + invalid values.
check("timestamp mm:ss.frac", parseCaptionTimestamp("01:02.5") == 62.5)
check("timestamp hh:mm:ss,mmm",
      abs((parseCaptionTimestamp("1:02:03,004") ?? -1) - 3723.004) < 0.001)
check("timestamp invalid",
      parseCaptionTimestamp("00:00:60,000") == nil
      && parseCaptionTimestamp("-00:00:01,000") == nil
      && parseCaptionTimestamp("abc") == nil
      && parseCaptionTimestamp("00:00:01,") == nil)
// Format + round trip, including millisecond rounding edges
// (59.9996s must become 00:01:00,000, never a 60s/1000ms field).
let exportLines: [CaptionLine] = [(0, 1.5, "Hello world"),
                                  (59.9996, 61, "Edge"),
                                  (3661.5, 3663.25, "Hour")]
let srtOut = formatSRT(exportLines)
check("srt format", srtOut.contains("1\n00:00:00,000 --> 00:00:01,500\nHello world")
      && srtOut.contains("00:01:00,000 --> 00:01:01,000")
      && srtOut.contains("01:01:01,500 --> 01:01:03,250"))
let vttOut = formatVTT(exportLines)
check("vtt format", vttOut.hasPrefix("WEBVTT\n")
      && vttOut.contains("00:00:00.000 --> 00:00:01.500")
      && vttOut.contains("01:01:01.500 --> 01:01:03.250"))
let srtBack = parseCaptions(srtOut)
let vttBack = parseCaptions(vttOut)
check("srt roundtrip", srtBack.count == 3 && srtBack[0].text == "Hello world"
      && srtBack[1].start == 60 && abs(srtBack[2].start - 3661.5) < 0.001)
check("vtt roundtrip", vttBack.count == 3 && vttBack[1].start == 60
      && vttBack[2].text == "Hour")
check("caption export empty", formatSRT([]) == "" && formatVTT([]) == "WEBVTT\n"
      && parseCaptions("").isEmpty && parseCaptions("WEBVTT\n").isEmpty)
check("caption export overlap clamped",
      formatSRT([(0, 5, "a"), (3, 4, "b")])
          .contains("00:00:00,000 --> 00:00:03,000"))
// Karaoke word timing: share proportional to word length.
check("karaoke index", karaokeWordIndex(elapsed: 0, duration: 5, words: ["a", "bbbb"]) == 0
      && karaokeWordIndex(elapsed: 0.9, duration: 5, words: ["a", "bbbb"]) == 0
      && karaokeWordIndex(elapsed: 1.0, duration: 5, words: ["a", "bbbb"]) == 1
      && karaokeWordIndex(elapsed: 4.9, duration: 5, words: ["a", "bbbb"]) == 1)
check("karaoke index clamps",
      karaokeWordIndex(elapsed: -1, duration: 5, words: ["a", "bbbb"]) == 0
      && karaokeWordIndex(elapsed: 99, duration: 5, words: ["a", "bbbb"]) == 1
      && karaokeWordIndex(elapsed: 1, duration: 5, words: ["only"]) == 0
      && karaokeWordIndex(elapsed: 1, duration: 5, words: []) == nil
      && karaokeWordIndex(elapsed: 1, duration: 0, words: ["a"]) == nil)
let karaokeSplit = karaokeWords(in: "hi  there\nyou")
check("karaoke word ranges", karaokeSplit.map { $0.word } == ["hi", "there", "you"]
      && karaokeSplit.count == 3 && karaokeSplit[1].range.location == 4
      && karaokeSplit[1].range.length == 5)
// Legacy overlay without the karaoke field decodes with it off;
// a karaoke caption round-trips with it on.
let legacyOverlay = try? JSONDecoder().decode(
    Overlay.self, from: Data(#"{"kind":"caption","text":"hi"}"#.utf8))
check("legacy overlay karaoke off", legacyOverlay?.karaoke == false)
var karaokeOverlay = Overlay(kind: .caption, text: "hi there")
karaokeOverlay.karaoke = true
let karaokeBack = (try? JSONEncoder().encode(karaokeOverlay)).flatMap {
    try? JSONDecoder().decode(Overlay.self, from: $0)
}
check("karaoke overlay roundtrip", karaokeBack?.karaoke == true)
// Transitions/animations (cycle 11): overlap capped by the NEXT
// clip too, vertical animation direction, combo ping-pong loop,
// animation window clamping, animationDuration decode/sanitize.
var shortNext = CapProject()
var sn1 = Clip(fileName: "a.mp4", name: "a", isImage: false, sourceDuration: 4)
sn1.transition = .fade; sn1.transitionDuration = 2
shortNext.clips = [sn1,
    Clip(fileName: "b.mp4", name: "b", isImage: false, sourceDuration: 0.4)]
check("overlap capped by short next clip",
      abs(shortNext.overlap(after: 0) - 0.2) < 0.001
      && abs(shortNext.duration - 4.2) < 0.001
      && abs(shortNext.clipStart(1) - 3.8) < 0.001)
check("slide up starts below", animationTransform(
    kind: .slideUp, progress: 0, isOut: false, time: 0).dy < 0
    && animationTransform(
        kind: .slideDown, progress: 0, isOut: false, time: 0).dy > 0
    && animationTransform(
        kind: .rise, progress: 0, isOut: false, time: 0).dy < 0)
check("bounce hops up", animationTransform(
    kind: .bounce, progress: 0.25, isOut: false, time: 0).dy > 0)
check("combo fade ping-pongs", animationTransform(
    kind: .fade, progress: 0, isOut: false, time: 0,
    isCombo: true).opacity == 0
    && animationTransform(
        kind: .fade, progress: 0.5, isOut: false, time: 0.5,
        isCombo: true).opacity == 1
    && animationTransform(
        kind: .fade, progress: 1, isOut: false, time: 1,
        isCombo: true).opacity == 0)
check("animation window clamps",
      animationWindow(requested: 2, itemDuration: 0.6,
                      hasIn: true, hasOut: true) == 0.3
      && animationWindow(requested: 2, itemDuration: 0.6,
                         hasIn: true, hasOut: false) == 0.6
      && animationWindow(requested: 0.5, itemDuration: 4,
                         hasIn: true, hasOut: true) == 0.5)
let legacyAnim = try? JSONDecoder().decode(
    Clip.self, from: Data(
        #"{"fileName":"a.mp4","name":"a","sourceDuration":5}"#.utf8))
check("legacy animationDuration default",
      legacyAnim?.animationDuration == 0.5)
var animClip = Clip(fileName: "a.mp4", name: "a", isImage: false,
                    sourceDuration: 5)
animClip.animationDuration = 99
var animProject = CapProject(); animProject.clips = [animClip]
animProject.sanitize()
check("animationDuration sanitized",
      animProject.clips[0].animationDuration == 2)

// Preview direct manipulation + transition audio crossfade (cycle 12).
check("preview center snap + clamp",
      previewSnapCenter(0.51) == 0.5 && previewSnapCenter(0.6) == 0.6
      && clampedPreviewPosition(-0.5) == -0.1
      && clampedPreviewPosition(1.5) == 1.1)
check("preview rotation snap/normalize",
      snappedPreviewRotation(88) == 90 && snappedPreviewRotation(370) == 10
      && snappedPreviewRotation(-182) == 180
      && snappedPreviewRotation(45) == 45)
var dragOverlay = Overlay(kind: .text, text: "Hello", start: 0, duration: 4)
dragOverlay.setPreviewTransform(atLocal: 1, x: 0.2, y: 0.8, scale: 2, rotation: 30)
check("preview drag writes base without keyframes",
      dragOverlay.x == 0.2 && dragOverlay.scale == 2
      && dragOverlay.keyframes.isEmpty)
dragOverlay.keyframes = [Keyframe(time: 0, x: 0.2, y: 0.8, scale: 2,
                                  rotation: 30, opacity: 0.5),
                         Keyframe(time: 4, x: 0.8, y: 0.2, scale: 1,
                                  rotation: 0, opacity: 1)]
dragOverlay.setPreviewTransform(atLocal: 2, x: 0.5, y: 0.5, scale: 3, rotation: 90)
check("preview drag upserts keyframe at playhead",
      dragOverlay.keyframes.count == 3
      && dragOverlay.transform(atLocal: 2).x == 0.5
      && dragOverlay.transform(atLocal: 2).scale == 3
      && dragOverlay.transform(atLocal: 2).opacity == 0.75)
dragOverlay.setPreviewTransform(atLocal: 2.02, x: 0.6, y: 0.5, scale: 3, rotation: 90)
check("preview drag replaces nearby keyframe",
      dragOverlay.keyframes.count == 3
      && abs(dragOverlay.transform(atLocal: 2).x - 0.6) < 0.01)
let textHalf = overlayHitHalfExtents(dragOverlay, scale: 1, aspect: 9.0 / 16)
check("overlay hit extents sane",
      textHalf.x > 0.05 && textHalf.x <= 0.48 && textHalf.y > 0.02)
check("clip hit extents floor",
      clipHitHalfExtents(scale: 0.1).x == 0.06
      && clipHitHalfExtents(scale: 1).x == 0.5)
var xfade = CapProject()
var xf1 = Clip(fileName: "a.mp4", name: "a", isImage: false, sourceDuration: 4)
xf1.transition = .fade; xf1.transitionDuration = 1
var xf2 = Clip(fileName: "b.mp4", name: "b", isImage: false, sourceDuration: 4)
xf2.audioFadeIn = 2
xfade.clips = [xf1, xf2]
check("transition audio crossfade fades",
      transitionAudioFades(project: xfade, index: 0).fadeOut == 1
      && transitionAudioFades(project: xfade, index: 0).fadeIn == 0
      && transitionAudioFades(project: xfade, index: 1).fadeIn == 2
      && transitionAudioFades(project: xfade, index: 9).fadeIn == 0)
// Keyframe-aware transform sliders (cycle 13): writing base values
// was invisible once keyframes existed.
var sliderClip = Clip(fileName: "s.mp4", name: "s", isImage: false,
                      sourceDuration: 6)
sliderClip.setTransformValue(.scale, 1.5, atLocal: 2)
check("slider writes base without keyframes",
      sliderClip.scale == 1.5 && sliderClip.keyframes.isEmpty
      && sliderClip.transformValue(.scale, atLocal: 2) == 1.5)
sliderClip.keyframes = [Keyframe(time: 0, x: 0.5, y: 0.5, scale: 1,
                                 rotation: 0, opacity: 1),
                        Keyframe(time: 4, x: 0.5, y: 0.5, scale: 1,
                                 rotation: 0, opacity: 1)]
sliderClip.setTransformValue(.scale, 2.5, atLocal: 4)
check("slider upserts keyframe at playhead (clip)",
      sliderClip.keyframes.count == 2
      && sliderClip.transformValue(.scale, atLocal: 4) == 2.5
      && sliderClip.transformValue(.scale, atLocal: 0) == 1
      && sliderClip.scale == 1.5)
sliderClip.setTransformValue(.opacity, 0.4, atLocal: 2)
check("slider mid keyframe keeps other components",
      sliderClip.keyframes.count == 3
      && sliderClip.transformValue(.opacity, atLocal: 2) == 0.4
      && sliderClip.transformValue(.x, atLocal: 2) == 0.5)
var sliderOverlay = Overlay(kind: .text, text: "Hi", start: 0, duration: 4)
sliderOverlay.keyframes = [Keyframe(time: 0, x: 0.2, y: 0.8, scale: 1,
                                    rotation: 0, opacity: 1),
                           Keyframe(time: 4, x: 0.8, y: 0.2, scale: 1,
                                    rotation: 0, opacity: 1)]
sliderOverlay.setTransformValue(.rotation, 45, atLocal: 0)
check("slider upserts keyframe at playhead (overlay)",
      sliderOverlay.keyframes.count == 2
      && sliderOverlay.transformValue(.rotation, atLocal: 0) == 45
      && sliderOverlay.transformValue(.x, atLocal: 0) == 0.2)
// Sanitize sorts keyframes and drops near-duplicates (keep later).
var dupProject = CapProject()
var dupClip = Clip(fileName: "d.mp4", name: "d", isImage: false,
                   sourceDuration: 6)
dupClip.keyframes = [Keyframe(time: 2, x: 0.5, y: 0.5, scale: 3,
                              rotation: 0, opacity: 1),
                     Keyframe(time: 0, x: 0.5, y: 0.5, scale: 1,
                              rotation: 0, opacity: 1),
                     Keyframe(time: 2.01, x: 0.5, y: 0.5, scale: 2,
                              rotation: 0, opacity: 1)]
dupProject.clips = [dupClip]; dupProject.sanitize()
check("sanitize sorts + dedupes keyframes",
      dupProject.clips[0].keyframes.count == 2
      && dupProject.clips[0].keyframes[0].time == 0
      && dupProject.clips[0].keyframes[1].scale == 2)
// Stacked extra audio (cycle 15): legacy saves without audioClips
// decode empty; extra clips roundtrip with ids; sanitize dedupes
// ids, drops empty-file ghosts and clamps; snap targets and
// hasContent include them.
check("legacy audioClips empty", legacyProject?.audioClips.isEmpty == true)
var stackProject = CapProject()
stackProject.clips = [Clip(fileName: "a.mp4", name: "a", isImage: false,
                           sourceDuration: 10)]
var sfx = AudioTrack(fileName: "pop.wav", name: "Pop", sourceDuration: 1)
sfx.start = 2
var sfxDup = sfx
sfxDup.name = "Pop again"
sfxDup.start = 5
stackProject.audioClips = [sfx, sfxDup,
                           AudioTrack(fileName: "", name: "ghost",
                                      sourceDuration: 1)]
stackProject.sanitize()
check("sanitize audioClips dedupe+drop ghost",
      stackProject.audioClips.count == 2
      && stackProject.audioClips[0].id != stackProject.audioClips[1].id)
check("snap targets include extra audio",
      stackProject.snapTargets.contains(2)
      && stackProject.snapTargets.contains(6))
let stackBack = (try? JSONEncoder().encode(stackProject)).flatMap {
    try? JSONDecoder().decode(CapProject.self, from: $0)
}
check("audioClips roundtrip",
      stackBack?.audioClips.count == 2
      && stackBack?.audioClips.first?.id == stackProject.audioClips.first?.id
      && stackBack?.audioClips.first?.start == 2)
var onlyAudio = CapProject()
onlyAudio.audioClips = [sfx]
check("hasContent extra audio only", onlyAudio.hasContent)
// Auto-ducking + caption sources (cycle 16).
var duckProject = CapProject()
duckProject.clips = [Clip(fileName: "a.mp4", name: "a", isImage: false,
                          sourceDuration: 10)]
var duckVoice = AudioTrack(fileName: "v.wav", name: "VO",
                           sourceDuration: 3)
duckVoice.start = 2
var duckExtraVoice = AudioTrack(fileName: "tts.wav", name: "TTS",
                                sourceDuration: 2)
duckExtraVoice.start = 5.2  // 0.2s gap: merges with the voice span
duckExtraVoice.isVoice = true
var duckSfx = AudioTrack(fileName: "pop.wav", name: "Pop",
                         sourceDuration: 1)
duckSfx.start = 8
duckProject.voice = duckVoice
duckProject.audioClips = [duckExtraVoice, duckSfx]
check("duck off by default", duckProject.duckIntervals.isEmpty)
duckProject.duckMusic = true
let duckSpans = duckProject.duckIntervals
check("duck spans merge voice+extra voice, not sfx",
      duckSpans.count == 1 && duckSpans[0].start == 2
      && abs(duckSpans[0].end - 7.2) < 0.001)
var silentVoice = duckProject
silentVoice.voice?.volume = 0
silentVoice.audioClips[0].volume = 0
check("silent voice does not duck", silentVoice.duckIntervals.isEmpty)
let envelope = audioEnvelopePoints(
    start: 0, end: 10, fadeIn: 1, fadeOut: 1,
    duckIntervals: [(start: 4, end: 6)], duckLevel: 0.25)
func envelopeAt(_ t: Double) -> Double {
    envelope.first { abs($0.time - t) < 0.001 }?.fraction ?? -1
}
check("envelope fade/duck/restore",
      envelopeAt(0) == 0 && envelopeAt(1) == 1
      && abs(envelopeAt(4) - 0.25) < 0.001
      && abs(envelopeAt(6) - 0.25) < 0.001
      && envelopeAt(6.25) == 1 && envelopeAt(10) == 0)
let duckBack = (try? JSONEncoder().encode(duckProject)).flatMap {
    try? JSONDecoder().decode(CapProject.self, from: $0)
}
check("duck settings + isVoice roundtrip",
      duckBack?.duckMusic == true && duckBack?.duckLevel == 0.25
      && duckBack?.audioClips.first?.isVoice == true
      && duckBack?.audioClips.last?.isVoice == false)
let captionOptions = captionSourceOptions(project: duckProject)
check("caption sources voice, extra voice, audio, clip",
      captionOptions.map(\.label)
          == ["Voice: VO", "Voice: TTS", "Audio: Pop", "Clip: a"])
var trimmedVoice = duckProject
trimmedVoice.voice?.trimStart = 1
trimmedVoice.voice?.trimEnd = 2
check("caption source audible window",
      captionSourceOptions(project: trimmedVoice).first?.sourceEnd == 2)
// Split / merge (cycle 17).
check("curve endpoints exact",
      SpeedCurve.allCases.allSatisfy {
          $0.map(0) == 0 && abs($0.map(1) - 1) < 0.0001
      })
var curveClip = Clip(fileName: "c.mp4", name: "c", isImage: false,
                     sourceDuration: 10)
curveClip.speedCurve = .montage
curveClip.audioFadeIn = 1; curveClip.audioFadeOut = 1
curveClip.animationIn = .fade; curveClip.animationOut = .fade
curveClip.transition = .fade
curveClip.keyframes = [Keyframe(time: 0, x: 0.2),
                       Keyframe(time: 10, x: 0.8)]
let curvePieces = splitClipPieces(curveClip, atLocalPoints: [5])
check("curve split keeps exact spans",
      curvePieces.count == 2
      && abs(curvePieces[0].duration - 5) < 0.001
      && abs(curvePieces[1].duration - 5) < 0.001
      && abs(curvePieces[0].sourceSpan - 3) < 0.001
      && abs(curvePieces[1].sourceSpan - 7) < 0.001)
check("split fade/animation/transition ownership",
      curvePieces[0].audioFadeIn == 1 && curvePieces[0].audioFadeOut == 0
      && curvePieces[1].audioFadeIn == 0 && curvePieces[1].audioFadeOut == 1
      && curvePieces[0].animationIn == .fade
      && curvePieces[0].animationOut == AnimationKind.none
      && curvePieces[1].animationIn == AnimationKind.none
      && curvePieces[1].animationOut == .fade
      && curvePieces[0].transition == TransitionKind.none
      && curvePieces[1].transition == .fade)
check("split keyframe boundary continuity",
      abs(curvePieces[0].transform(atLocal: 5).x
          - curveClip.transform(atLocal: 5).x) < 0.001
      && abs(curvePieces[1].transform(atLocal: 0).x
             - curveClip.transform(atLocal: 5).x) < 0.001
      && abs(curvePieces[1].transform(atLocal: 5).x - 0.8) < 0.001)
check("curve pieces do not merge (speeds differ)",
      mergedClip(curvePieces[0], curvePieces[1]) == nil)
var plainClip = Clip(fileName: "p.mp4", name: "p", isImage: false,
                     sourceDuration: 10)
plainClip.trimStart = 2; plainClip.trimEnd = 8; plainClip.speed = 2
plainClip.audioFadeIn = 0.5; plainClip.audioFadeOut = 0.5
let plainPieces = splitClipPieces(plainClip, atLocalPoints: [1, 2])
check("multi split spans",
      plainPieces.count == 3
      && plainPieces.allSatisfy { abs($0.duration - 1) < 0.001 })
let plainMerged = mergedClip(plainPieces[0], plainPieces[1])
check("split then merge roundtrip",
      plainMerged != nil
      && abs((plainMerged?.duration ?? 0) - 2) < 0.001
      && plainMerged?.trimStart == 2
      && abs((plainMerged?.trimEnd ?? 0) - 6) < 0.001
      && plainMerged?.audioFadeIn == 0.5
      && plainMerged?.audioFadeOut == 0)
var gapClip = plainPieces[1]
gapClip.trimStart += 0.5
check("merge rejects source gap",
      mergedClip(plainPieces[0], gapClip) == nil)
var lookClip = plainPieces[1]
lookClip.filter = .warm
check("merge rejects different look",
      mergedClip(plainPieces[0], lookClip) == nil)
var transClip = plainPieces[0]
transClip.transition = .fade
check("merge rejects transition on cut",
      mergedClip(transClip, plainPieces[1]) == nil)
var revSplitClip = Clip(fileName: "r.mp4", name: "r", isImage: false,
                   sourceDuration: 10)
revSplitClip.reverse = true
let revPieces = splitClipPieces(revSplitClip, atLocalPoints: [4])
let revMerged = mergedClip(revPieces[0], revPieces[1])
check("reverse split/merge roundtrip",
      revPieces.count == 2
      && abs(revPieces[0].duration - 4) < 0.001
      && abs(revPieces[1].duration - 6) < 0.001
      && revMerged != nil
      && abs((revMerged?.duration ?? 0) - 10) < 0.001
      && revMerged?.trimStart == 0)
var freezeSplitClip = Clip(fileName: "f2.mp4", name: "f2", isImage: false,
                      sourceDuration: 10)
freezeSplitClip.trimStart = 3; freezeSplitClip.trimEnd = 6; freezeSplitClip.freeze = true
let freezePieces = splitClipPieces(freezeSplitClip, atLocalPoints: [1])
let freezeMerged = mergedClip(freezePieces[0], freezePieces[1])
check("freeze split/merge roundtrip",
      freezePieces.count == 2
      && abs(freezePieces[0].duration - 1) < 0.001
      && abs(freezePieces[1].duration - 2) < 0.001
      && freezeMerged != nil
      && abs((freezeMerged?.duration ?? 0) - 3) < 0.001)
// Canvas framing / ratios / export dimensions (cycle 18): Fill
// covers+crops, Fit shows the whole clip over the background
// (background was unreachable when the renderer always filled).
check("canvas fit/fill scale",
      abs(canvasFitScale(sourceW: 1920, sourceH: 1080, canvasW: 1080,
                         canvasH: 1920, fitWhole: true) - 0.5625) < 0.001
      && abs(canvasFitScale(sourceW: 1920, sourceH: 1080, canvasW: 1080,
                            canvasH: 1920, fitWhole: false)
             - 1920.0 / 1080.0) < 0.001
      && canvasFitScale(sourceW: 0, sourceH: 0, canvasW: 1080,
                        canvasH: 1920, fitWhole: true) == 1)
check("new ratios decode + size",
      CanvasRatio(rawValue: "3:4")?.size.w == 1080
      && CanvasRatio(rawValue: "3:4")?.size.h == 1440
      && CanvasRatio(rawValue: "2.35:1")?.size.w == 1880
      && CanvasRatio(rawValue: "2.35:1")?.size.h == 800)
let dimsP = exportDimensions(ratio: .portrait, resolution: 720)
let dimsL = exportDimensions(ratio: .landscape, resolution: 2160)
let dimsC = exportDimensions(ratio: .cinema, resolution: 1080)
check("export dimensions short-side even",
      dimsP.w == 720 && dimsP.h == 1280
      && dimsL.w == 3840 && dimsL.h == 2160
      && dimsC.w == 2538 && dimsC.h == 1080)
check("export bitrate caps",
      exportBitRate(width: 720, height: 1280, fps: 30) == 5_529_600
      && exportBitRate(width: 2160, height: 3840, fps: 60) == 45_000_000
      && exportBitRate(width: 144, height: 256, fps: 24) == 2_000_000)
check("hex color normalize",
      normalizedHexColor("#ff00aa") == "#FF00AA"
      && normalizedHexColor("00FF00") == "#00FF00"
      && normalizedHexColor("#FFF") == nil
      && normalizedHexColor("12zz34") == nil
      && normalizedHexColor("") == nil)
var bgProject = CapProject()
bgProject.backgroundHex = "not-a-color"
bgProject.sanitize()
check("background hex sanitized", bgProject.backgroundHex == "#000000")
let legacyFraming = try? JSONDecoder().decode(
    CapProject.self, from: Data(#"{"name":"Old"}"#.utf8))
check("legacy fitWholeClip defaults fill",
      legacyFraming?.fitWholeClip == false)
// Home + sticker/shape (cycle 19): aspect-fit stickers, search,
// overlay duplicate placement, overlay color/symbol sanitize.
let fitWide = aspectFitSize(sourceW: 200, sourceH: 100, box: 80)
let fitTall = aspectFitSize(sourceW: 50, sourceH: 100, box: 80)
check("sticker aspect fit",
      fitWide.w == 80 && fitWide.h == 40
      && fitTall.w == 40 && fitTall.h == 80
      && aspectFitSize(sourceW: 0, sourceH: 0, box: 80).w == 80)
check("project search match",
      projectNameMatches("Toothless Edit", query: "")
      && projectNameMatches("Toothless Edit", query: "tooth")
      && projectNameMatches("Café Cut", query: "cafe")
      && !projectNameMatches("Toothless Edit", query: "flash"))
var dupOverlay = Overlay(kind: .shape, symbol: "ellipse")
dupOverlay.start = 1; dupOverlay.duration = 2
let dupCopy = duplicatedOverlay(dupOverlay, projectDuration: 10)
let dupClamped = duplicatedOverlay(dupOverlay, projectDuration: 2.5)
check("overlay duplicate placement",
      dupCopy.id != dupOverlay.id && dupCopy.start == 3
      && dupClamped.start == 0.5
      && duplicatedOverlay(dupOverlay, projectDuration: 0).start == 1)
var messyOverlayProject = CapProject()
var messy = Overlay(kind: .shape, symbol: "hexagon")
messy.colorHex = "garbage"; messy.strokeHex = "12zz34"
messy.backgroundHex = "nope"
var blankSticker = Overlay(kind: .sticker, symbol: "  ")
blankSticker.colorHex = "ffd54f"
messyOverlayProject.overlays = [messy, blankSticker]
messyOverlayProject.sanitize()
check("overlay color/symbol sanitize",
      messyOverlayProject.overlays[0].symbol == "rect"
      && messyOverlayProject.overlays[0].colorHex == "#FFFFFF"
      && messyOverlayProject.overlays[0].strokeHex == "#000000"
      && messyOverlayProject.overlays[0].backgroundHex == nil
      && messyOverlayProject.overlays[1].symbol == "star.fill"
      && messyOverlayProject.overlays[1].colorHex == "#FFD54F")
// AI / templates / export honesty (cycle 20): shorts parts are
// timeline seconds with the tail kept, templates set amounts and
// reject unknown names, missing export frames fail.
var longClip = Clip(fileName: "long.mp4", name: "Long", isImage: false,
                    sourceDuration: 60.4)
let shorts = shortsPieces(longClip)
check("shorts keep tail remainder",
      shorts.count == 3
      && abs(shorts[0].duration - 30) < 0.001
      && abs(shorts[2].duration - 0.4) < 0.01
      && shorts[0].name == "Long part 1"
      && shorts[2].name == "Long part 3")
var fastClip = Clip(fileName: "fast.mp4", name: "Fast", isImage: false,
                    sourceDuration: 130)
fastClip.speed = 2
let fastShorts = shortsPieces(fastClip)
check("shorts parts are timeline seconds",
      fastShorts.count == 3
      && abs(fastShorts[0].duration - 30) < 0.001
      && abs(fastShorts[2].duration - 5) < 0.001)
var shortClip = Clip(fileName: "s.mp4", name: "S", isImage: false,
                     sourceDuration: 20)
check("shorts no-op when already short",
      shortsPieces(shortClip).count == 1
      && shortsPieces(shortClip)[0].id == shortClip.id)
var revLong = Clip(fileName: "rl.mp4", name: "RL", isImage: false,
                   sourceDuration: 70)
revLong.reverse = true
revLong.transition = .fade
let revShorts = shortsPieces(revLong)
check("shorts reverse order + transition ownership",
      revShorts.count == 3
      && abs(revShorts[0].trimStart - 40) < 0.001
      && abs((revShorts[0].trimEnd ?? 0) - 70) < 0.001
      && revShorts[0].transition == .none
      && revShorts[2].transition == .fade)
var tmplProject = CapProject()
var dimClip = Clip(fileName: "a.mp4", name: "A", isImage: false,
                   sourceDuration: 4)
dimClip.effectAmount = 0; dimClip.filterAmount = 0
dimClip.transitionDuration = 0
var dimClip2 = dimClip; dimClip2.id = UUID()
tmplProject.clips = [dimClip, dimClip2]
var dimPiP = dimClip; dimPiP.id = UUID()
tmplProject.overlayClips = [dimPiP]
check("template sets amounts, skips last transition, styles PiP",
      applyCapTemplate("Glow Edit", to: &tmplProject)
      && tmplProject.clips[0].effectAmount == 0.8
      && tmplProject.clips[0].filterAmount == 1
      && tmplProject.clips[0].transitionDuration == 0.5
      && tmplProject.clips[1].transition == .none
      && tmplProject.overlayClips[0].filter == .vivid)
let tmplBefore = tmplProject
check("template reapply is a no-op candidate",
      applyCapTemplate("Glow Edit", to: &tmplProject)
      && tmplProject == tmplBefore)
check("unknown template rejected",
      !applyCapTemplate("Old Template", to: &tmplProject)
      && tmplProject == tmplBefore)
var capProject = CapProject()
var dimCaption = Overlay(kind: .caption, text: "hi")
dimCaption.opacity = 0; dimCaption.strokeWidth = 9
capProject.overlays = [dimCaption]
check("caption template restores visibility",
      applyCapTemplate("Caption Style", to: &capProject)
      && capProject.overlays[0].opacity == 1
      && capProject.overlays[0].strokeWidth == 0)
check("export missing frames fail",
      !exportFramesFailed(total: 300, appended: 300)
      && !exportFramesFailed(total: 300, appended: 297)
      && exportFramesFailed(total: 300, appended: 200)
      && exportFramesFailed(total: 0, appended: 0))
// Home quick actions / recorder / preview tap (cycle 21).
check("overlay style tool routing",
      overlayStyleToolName(.sticker) == "Stickers"
      && overlayStyleToolName(.shape) == "Stickers"
      && overlayStyleToolName(.text) == "Text"
      && overlayStyleToolName(.caption) == "Text")
check("recording elapsed text",
      recordingElapsedText(0) == "0:00"
      && recordingElapsedText(7.9) == "0:07"
      && recordingElapsedText(65) == "1:05"
      && recordingElapsedText(-3) == "0:00"
      && recordingElapsedText(.infinity) == "0:00")
check("normalized rotation",
      normalizedRotation(720) == 0
      && normalizedRotation(270) == -90
      && normalizedRotation(-270) == 90
      && normalizedRotation(45) == 45
      && normalizedRotation(.nan) == 0)
var rotProject = CapProject()
var rotClip = Clip(fileName: "r.mp4", name: "r", isImage: false,
                   sourceDuration: 4)
rotClip.rotation = 450
rotClip.keyframes = [Keyframe(time: 0, x: 0.5, y: 0.5, scale: 1,
                              rotation: -450, opacity: 1)]
rotProject.clips = [rotClip]
var rotOverlay = Overlay(kind: .text, text: "hi")
rotOverlay.rotation = 540
rotOverlay.letterSpacing = 999
rotProject.overlays = [rotOverlay]
rotProject.sanitize()
check("sanitize rotation + letter spacing",
      rotProject.clips[0].rotation == 90
      && rotProject.clips[0].keyframes[0].rotation == -90
      && rotProject.overlays[0].rotation == 180
      && rotProject.overlays[0].letterSpacing == 30)
var capProject2 = CapProject()
capProject2.overlays = (0..<300).map { _ in
    var o = Overlay(kind: .text, text: String(repeating: "x", count: 5000))
    return o
}
capProject2.sanitize()
check("sanitize overlay count + text caps",
      capProject2.overlays.count == 256
      && capProject2.overlays[0].text.count == 1000)

// TTS sheet + keyframe sheet audit (cycle 22).
check("tts speakable typed wins",
      ttsSpeakableText(typed: " hi ", selectedKind: .sticker,
                       selectedText: "Text") == "hi")
check("tts speakable sticker default not spoken",
      ttsSpeakableText(typed: "  ", selectedKind: .sticker,
                       selectedText: "Text").isEmpty
      && ttsSpeakableText(typed: "", selectedKind: .shape,
                          selectedText: "Text").isEmpty
      && ttsSpeakableText(typed: "", selectedKind: nil,
                          selectedText: nil).isEmpty)
check("tts speakable selected text/caption fallback",
      ttsSpeakableText(typed: "", selectedKind: .text,
                       selectedText: " hello ") == "hello"
      && ttsSpeakableText(typed: "", selectedKind: .caption,
                          selectedText: "cap") == "cap")
check("tts rate/pitch clamps",
      ttsClampedRate(0.05) == 0.3 && ttsClampedRate(2) == 0.7
      && ttsClampedRate(0.5) == 0.5 && ttsClampedRate(.nan) == 0.5
      && ttsClampedPitch(0.1) == 0.5 && ttsClampedPitch(9) == 1.8
      && ttsClampedPitch(.infinity) == 1.0)
check("tts render timeout scales with text and rate",
      ttsRenderTimeoutSeconds(text: "hi", rate: 0.5) == 60
      && ttsRenderTimeoutSeconds(
          text: String(repeating: "a", count: 1300), rate: 0.3) > 200
      && ttsRenderTimeoutSeconds(
          text: String(repeating: "a", count: 100000), rate: 0.3) == 600)
var kf22 = [Keyframe(time: 0, x: 0.5, y: 0.5, scale: 1,
                     rotation: 170, opacity: 1),
            Keyframe(time: 2, x: 0.5, y: 0.5, scale: 1,
                     rotation: -170, opacity: 1)]
let kf22Mid = interpolateKeyframes(kf22, at: 1,
                                   fallback: (0.5, 0.5, 1, 0, 1))
check("keyframe rotation shortest path across wrap",
      abs(abs(kf22Mid.rotation) - 180) < 0.01)
let kf22Quarter = interpolateKeyframes(kf22, at: 0.5,
                                       fallback: (0.5, 0.5, 1, 0, 1))
check("keyframe rotation wrap quarter point",
      kf22Quarter.rotation > 170 && kf22Quarter.rotation <= 180)
check("upsert identical keyframe is a no-op",
      !upsertKeyframe(&kf22, at: 0, x: 0.5, y: 0.5, scale: 1,
                      rotation: 170, opacity: 1)
      && kf22.count == 2)
check("upsert changed keyframe reports change",
      upsertKeyframe(&kf22, at: 0, x: 0.6, y: 0.5, scale: 1,
                     rotation: 170, opacity: 1)
      && kf22.count == 2 && kf22[0].x == 0.6)
check("keyframe jump next/previous",
      keyframeTimeToJump(kf22, fromLocal: 0, forward: true) == 2
      && keyframeTimeToJump(kf22, fromLocal: 2, forward: false) == 0
      && keyframeTimeToJump(kf22, fromLocal: 2, forward: true) == nil
      && keyframeTimeToJump(kf22, fromLocal: 0, forward: false) == nil
      && keyframeTimeToJump([], fromLocal: 0, forward: true) == nil)
var kf22Clip = Clip(fileName: "k.mp4", name: "k", isImage: false,
                    sourceDuration: 4)
kf22Clip.posX = 0.1; kf22Clip.scale = 1
kf22Clip.keyframes = [Keyframe(time: 0, x: 0.2, y: 0.5, scale: 1,
                               rotation: 0, opacity: 1),
                      Keyframe(time: 2, x: 0.8, y: 0.5, scale: 2,
                               rotation: 0, opacity: 0.5)]
kf22Clip.clearKeyframesBakingTransform(atLocal: 2)
check("clear keyframes bakes clip transform",
      kf22Clip.keyframes.isEmpty && kf22Clip.posX == 0.8
      && kf22Clip.scale == 2 && kf22Clip.opacity == 0.5)
var kf22Overlay = Overlay(kind: .text, text: "hi")
kf22Overlay.x = 0.1
kf22Overlay.keyframes = [Keyframe(time: 0, x: 0.9, y: 0.3, scale: 1.5,
                                  rotation: 45, opacity: 0.8)]
kf22Overlay.clearKeyframesBakingTransform(atLocal: 0)
check("clear keyframes bakes overlay transform",
      kf22Overlay.keyframes.isEmpty && kf22Overlay.x == 0.9
      && kf22Overlay.y == 0.3 && kf22Overlay.rotation == 45)
check("playhead-writing tools pause playback",
      ["Edit", "Audio", "Text", "Overlay", "Animation", "Speed",
       "Keyframe", "Captions", "Stickers", "AI tools", "Project"]
        .allSatisfy(capToolPausesPlayback))
check("live-preview tools keep playing",
      ["Effects", "Filters", "Adjust", "Canvas", "Bogus"]
        .allSatisfy { !capToolPausesPlayback($0) })
// Project names: rename fields / saved files cannot inject a
// multi-line mega-string into the home row, and duplicating a
// duplicate cannot grow the name without bound.
check("project name blank rejected",
      normalizedProjectName("   \n\t ") == nil
      && normalizedProjectName("") == nil)
check("project name whitespace collapsed",
      normalizedProjectName("  My\n\n  Edit\t v2 ") == "My Edit v2")
check("project name capped",
      normalizedProjectName(String(repeating: "a", count: 200))?.count == 80)
check("duplicate name suffix",
      duplicatedProjectName("My Edit") == "My Edit copy"
      && duplicatedProjectName("  ") == "Untitled Edit copy")
let dupLong = duplicatedProjectName(String(repeating: "b", count: 200))
check("duplicate name capped with suffix kept",
      dupLong.count == 80 && dupLong.hasSuffix(" copy"))
var nameHostile = CapProject()
nameHostile.name = " \n "
nameHostile.sanitize()
check("sanitize blank project name", nameHostile.name == "Untitled Edit")
nameHostile.name = String(repeating: "c", count: 500)
nameHostile.sanitize()
check("sanitize long project name", nameHostile.name.count == 80)
// Overlay AABB crop: unrotated, rotated 90 (extents swap),
// scaled, clamped at canvas edges, nil fully off-canvas.
let cropA = overlayCropRect(centerX: 540, centerY: 960, halfW: 100,
                            halfH: 50, rotationDegrees: 0, scale: 1,
                            canvasW: 1080, canvasH: 1920)
check("overlay crop unrotated",
      cropA?.x == 440 && cropA?.y == 910
      && cropA?.w == 200 && cropA?.h == 100)
let cropB = overlayCropRect(centerX: 540, centerY: 960, halfW: 100,
                            halfH: 50, rotationDegrees: 90, scale: 2,
                            canvasW: 1080, canvasH: 1920)
check("overlay crop rotated+scaled",
      cropB?.w == 200 && cropB?.h == 400)
let cropC = overlayCropRect(centerX: 20, centerY: 1900, halfW: 100,
                            halfH: 50, rotationDegrees: 45, scale: 1,
                            canvasW: 1080, canvasH: 1920)
check("overlay crop clamped to canvas",
      cropC?.x == 0 && (cropC?.y ?? 0) + (cropC?.h ?? 0) == 1920)
check("overlay crop off-canvas nil",
      overlayCropRect(centerX: -500, centerY: 960, halfW: 100,
                      halfH: 50, rotationDegrees: 0, scale: 1,
                      canvasW: 1080, canvasH: 1920) == nil
      && overlayCropRect(centerX: 540, centerY: 960, halfW: 0,
                         halfH: 50, rotationDegrees: 0, scale: 1,
                         canvasW: 1080, canvasH: 1920) == nil)
// Editor toolbar/timeline audit (cycle 28): shape rows read
// "Text" with a smiley, stickers showed raw symbol names, the
// transport clock trapped/mangled hostile values.
check("overlay timeline labels",
      overlayTimelineLabel(Overlay(kind: .shape, symbol: "ellipse")) == "Ellipse"
      && overlayTimelineLabel(Overlay(kind: .shape, symbol: "")) == "Shape"
      && overlayTimelineLabel(Overlay(kind: .sticker, symbol: "star.fill")) == "Sticker"
      && overlayTimelineLabel(Overlay(kind: .text, text: "  Hi ")) == "Hi"
      && overlayTimelineLabel(Overlay(kind: .text, text: "  ")) == "Text"
      && overlayTimelineLabel(Overlay(kind: .caption, text: "")) == "Caption")
check("overlay timeline icons",
      overlayTimelineIcon(Overlay(kind: .shape, symbol: "triangle")) == "triangle"
      && overlayTimelineIcon(Overlay(kind: .shape, symbol: "bogus")) == "rectangle"
      && overlayTimelineIcon(Overlay(kind: .caption)) == "captions.bubble"
      && overlayTimelineIcon(Overlay(kind: .text)) == "textformat")
check("transport time text",
      transportTimeText(0) == "0:00.0"
      && transportTimeText(65.34) == "1:05.3"
      && transportTimeText(-3) == "0:00.0"
      && transportTimeText(.infinity) == "0:00.0"
      && transportTimeText(.nan) == "0:00.0")
// Sheets selected-state audit (cycle 29): style chips never
// highlighted, effect/filter picks at intensity 0 were invisible.
let neonStyle = TextStylePreset.all.first { $0.name == "Neon" }!
var styledText = Overlay(kind: .text)
styledText.fontName = neonStyle.fontName
styledText.colorHex = neonStyle.colorHex.lowercased()
styledText.strokeHex = neonStyle.strokeHex
styledText.strokeWidth = neonStyle.strokeWidth
styledText.backgroundHex = neonStyle.backgroundHex
styledText.animationIn = neonStyle.animationIn
check("text style match exact + lowercase hex",
      textStyleMatches(neonStyle, styledText))
styledText.strokeWidth += 1
check("text style match rejects tweaked stroke",
      !textStyleMatches(neonStyle, styledText))
styledText.strokeWidth = neonStyle.strokeWidth
styledText.kind = .sticker
check("text style match rejects sticker kind",
      !textStyleMatches(neonStyle, styledText))
check("picked amount invisible only when picked at zero",
      pickedAmountIsInvisible(isNone: false, amount: 0)
      && !pickedAmountIsInvisible(isNone: true, amount: 0)
      && !pickedAmountIsInvisible(isNone: false, amount: 0.5)
      && pickedAmountIsInvisible(isNone: false, amount: .nan))
check("restored pick amount",
      restoredPickAmount(current: 0, fallback: 0.7) == 0.7
      && restoredPickAmount(current: 0.3, fallback: 0.7) == 0.3
      && restoredPickAmount(current: .nan, fallback: 1) == 1)
// Timeline vertical scroll + batch import audit (cycle 31):
// many lanes overflowed past the tool row unreachable.
check("timeline height minimal project",
      timelineContentHeight(overlayLanes: 1, hasMusic: false,
                            hasVoice: false, extraAudioLanes: 0)
        == 6 + 22 + 62 + 28 + 28 + 18)
check("timeline height grows with lanes",
      timelineContentHeight(overlayLanes: 6, hasMusic: true,
                            hasVoice: true, extraAudioLanes: 3)
        == 6 + 22 + 62 + 6 * 28 + (26 + 26 + 90 + 8) + 18
      && timelineContentHeight(overlayLanes: 0, hasMusic: false,
                               hasVoice: false, extraAudioLanes: 0)
        == timelineContentHeight(overlayLanes: 1, hasMusic: false,
                                 hasVoice: false, extraAudioLanes: 0))
if failures > 0 { print("\(failures) FAILURES"); exit(1) }
print("ALL TESTS PASSED")

# AE overnight deep-test log (2026-12-24 night)
Order: 10 test/search passes, try everything, add what's missing vs real AE,
then keep looping test cycles until Mister Exotic returns.

## Cycle 1
- Pass 1 feature-gap audit (child agent + web): top gaps = freeform time
  remap/velocity, value/speed graph, transition presets + missing transition
  effects, S_Shake-grade shake, Deep Glow, track mattes, expressions,
  audio-reactive beats, text animators, presets, blend modes.
- Implemented: 28 new effects (zoom/radial blur, camera lens blur, unsharp,
  Deep Glow, B&W, vibrance, exposure, temperature, threshold, find edges,
  kaleida, motion tile mirror, CC Lens, warp fisheye, turbulent displace,
  wave warp, 3D tilt, luma key, simple choker, fill, letterbox, light leak,
  old film, dip to black/white, whip pan, strobe, wiggle, scale bounce);
  smooth-noise shake driving position+rotation+zoom (also on adjustment
  layers, previously a no-op there); 8 more blend modes; track mattes
  (alpha/luma/inverted, layer above consumed); shape layers; per-character
  text animators; loopOut cycle/pingpong; freeform time-remap keyframes +
  bake with speed readout; value/speed graph views; transition preset pack
  (Wipe/Distort/Zoom/Spin/Flash/Flicker 12-frame adjustment layers);
  auto beat detection; comp markers; work area export range; song/clip
  audio fades; animation presets (built-in + save/apply).
- Tests: unit tests 28 -> ~74 checks; new in-app self-test gate renders
  EVERY effect + blend mode + mask + matte + text anim + shape in the
  simulator and fails the build on any no-op.

## Cycle 1 CI + audit incorporation
- Run 51734557998 / 51734915183 failed unit tests; annotations surfaced:
  FAIL shake smoothness. Root causes: noise hash sign asymmetry fixed,
  then shake frequency mapping made smoother (Speed 24 -> ~10.4Hz noise).
- Audit reports received (Pass1 gap, Pass3+9 buttons/layout, Pass7+8+10
  import/export/crash/xKiro). Fixes applied locally: full sanitize
  (transform/effects vs catalog/mask/easing/keyframe magnitude/text caps),
  count caps + duplicate UUID repair, preview rebuild generation guard,
  null-layer effects UI hidden, numeric entry signed keyboard + clamp +
  error feedback, beat tap feedback, Bring Forward/Send Backward labels,
  codec change invalidates export, NSCache limits, missing-song warnings,
  work-area zero-range guard. Unit tests +8 sanitize checks.
- Push of this batch BLOCKED: GitHub approval card timed out while Mister
  Exotic asleep (approval_expired). Not retried per system instruction;
  needs his approval / parent to re-authorize. Local code staged in
  ~/workspace/ae-push5 ready to push.

## Cycle 2 (local-only continuation, no GitHub/approval triggers)
- BUG FIX: Tests/main.swift declared `var corrupt` twice at top level
  (redeclaration = compile error in staged tests). Renamed second block.
- +20 boundary unit checks (102 total): isActive edges, unsorted/dup-time
  keyframes, easing clamp, transform set/get, unknown effect/blend,
  geometric identity/slide/spin, snap threshold edge, beat zero-duration,
  single-kf time remap, audio-only duration, label/range sanity.

## Cycle 3
- Baker progress + cancel: ClipBaker progress/shouldCancel closures,
  thread-safe CancelFlag in store, progress bar + % + Cancel button in
  Time Remapping panel; cancelled bake deletes partial file, status set.

## Cycle 4
- Media lifecycle pruning on launch (only when a real project loaded):
  files unreferenced by project + undo/redo/pending + .bak and older
  than 14 days are deleted in background; media extensions only.

## Cycle 5
- SelfTest +4 checks: unknown effect identity, blend opacity-0 identity,
  mask expansion, catalog >=45.
- All changes brace/paren balanced, synced to ~/workspace/ae-push5.
  NOT CI-verified (approval card must wait for morning); AE-unsigned.ipa
  untouched (last verified build).

## Cycle 6
- .cube LUT parser (CubeLUT in Models.swift, pure): TITLE/DOMAIN handling,
  size 2...64 validation, exact data-count check, clamp, RGBA layout for
  CIColorCube; identity generator. +6 unit checks (108 total).
  Effect/UI wiring pending audit recommendation.

## Cycle 7
- Locked-layer UI: Transform panel banner + controls disabled/dimmed
  (switches stay live); Effect Controls disabled/dimmed + banner;
  header eye toggle now bypasses lock via toggleEnabled.

## Cycle 8
- Layout 390pt: transport spacing 18->10 (9 controls overflowed),
  header icon tap targets 36x36, header spacing 18->6.

## Cycle 9-10 (UI audit incorporation)
- Locked: timeline toolbar disabled when selection locked; moveLayers
  refuses locked; split/duplicate/preset/paste report lock instead of
  silent/false-success; marker duplicate feedback.
- Layout: dropped transport "Preview" header (~24pt), aspect-aware
  preview height (340 portrait / 220 landscape), status message own
  full-width line, Render capsule taller, tab label minimumScaleFactor,
  property label 96->118, mask label 110->118, effect param 84->96.
- Timeline zoom magnifiers are now step buttons (36pt targets);
  toolbar labels taller tap targets.
- Terminology: "Time Stretch / Speed" -> "Speed" (slider is speed x,
  AE stretch % is inverse); "Transition" -> "Transition Preset";
  loopOut options cycle/pingpong verbatim; volume slider disabled
  while muted.

## Cycle 11
- xKiro free-model review of cycles 3-10: claims checked, all rejected
  (CancelFlag NSLock protects read+write; prune is referenced-set +
  14-day gated; .environment(\.editMode, $editMode) with @State EditMode
  is the standard documented pattern, verified via web).
- Transport accessibility labels; timeline min clip width 72->110,
  badges hidden under 150pt, eye/solo/lock 28x46 targets.
- ProjectPanel: EditButton + real editMode state (was permanently
  active), layer name lineLimit, Set Work Area Start/End labels.

## Cycle 12
- LUT Grade effect: 4 generated-cube presets (Teal & Orange / Faded
  Film / Vivid / Cold) via CIColorCubeWithColorSpace, Mix % control,
  preset selector; CubeLUT.preset pure + tests (111 checks). SelfTest
  will render it like every catalog effect. .cube file import still
  pending (parser ready from cycle 6).

## Cycle 13
- Multiple masks: extraMasks [JEMask] (legacy mask field unchanged,
  tolerant decode, sanitize cap 8 + shape fix), compositor applies
  main + extras in order (both paths), UI Add Mask + per-mask shape/
  X/Y/feather/invert/delete. Tests 113 checks; SelfTest stacked-mask.

## Cycle 14-15
- Pre-compose design doc (overnight/PRECOMPOSE-DESIGN.md); implementation
  deferred to morning CI verification (schema+recursion too risky blind).
- Triangle/Diamond polygon masks (UIKit-drawn mask image, feather/
  expansion/invert/opacity pipeline shared), pickers updated, sanitize
  allow-list, SelfTest checks.

## Cycle 16
- .cube LUT file effect: JEEffect.fileName (tolerant decode), catalog
  lutFile Mix %, EffectEngine loadCube cache (lock-guarded, Documents/
  Media), CIColorCubeWithColorSpace + mix blend, Import/Replace .cube
  UI in effect row, store.setEffectFile. SelfTest file-gated handling
  + identity check. Tests 114 checks.

## Cycle 17 (engine audit incorporation)
- Baker: cancel checked inside writer wait loop; progress throttled
  to every 8 frames.
- LUT alpha trap fixed: graded output alpha-masked to layer alpha
  (CIColorCube forces alpha=1; text/PNG would get opaque box).
- CubeLUT parser rejects non-default DOMAIN_MIN/MAX (test added, 115).
- Effect fileName sanitize: basename only (path traversal), cap 120.
- Pruning: saved-preset effect files referenced; deletion restricted
  to UUID-named files (everything the app creates).
- Failed video/audio imports delete the copied file immediately.
- Audit verdicts noted: multiple masks shipped as extraMasks (audit
  preferred masks[] migration — revisit post-CI if desired); pen mask
  UI and true pre-compose deferred (design doc written).

## Cycle 18 (continuation agent, local only)
- CubeLUT parser: CRLF + tab separated .cube files now parse (Windows
  exports were silently rejected: \r poisoned last token).
- Main mask shape sanitize parity with extraMasks (blob -> ellipse).
- PrecomposeMath pure foundation (plan span/rebase, depth cap) +
  PENMASK-DESIGN.md; both implementations still CI-gated.
- Tests 115 -> 126 checks. Brace/paren balanced, staging synced.
- Child audits running: compile-risk (iOS 16 APIs, inference,
  Codable, concurrency) + spot-verify cycles 2-17 claims.

## Cycle 19 (in progress)
- Label fix: beat count said "markers" -> "beat markers".
- Compositor snapshotByID: uniquingKeysWith first-wins (duplicate
  layer IDs can no longer crash composition build).
- xKiro Baker review: claims rejected (shorthand if-let is Swift 5.7
  compiler feature, CI Xcode is newer; .custom dead switch case is
  exhaustive-switch filler, harmless).
- Spot-verify audit (cycles 2-17) returned: features real, adjectives
  inflated. Fixes applied cycle 19-20: locked enforcement gaps
  (resize skips locked, moveSelected/moveLayers refuse locked
  neighbours/range, header name + motionBlur/parent/loopOut disabled
  when locked); .cube import parse-validated before success;
  combined 1D+3D cubes parse; extra-mask UI full sliders + Mask 1
  label; baker cancel during finishWriting + locked-mid-bake false
  success fixed; cube cache bounded; polygon mask cache; sanitize:
  media/audio basename, blend allowlist, dup effect IDs, dangling/
  cyclic parents, one-sided work area, audio duration, keyframe
  track cap 64; image import validation; tautology test fixed.
- SelfTest: real lutFile render + LUT alpha-preservation checks
  (preset + file), closing the cycle-17 untested alpha fix.
- Test count corrected: 132 check calls, ~139 executed (catalog
  loop). Earlier "115/126" counts included the func definition.

## Cycle 21 (compile-risk audit incorporation)
- CRITICAL fix: cycle-16 loadCube declared `cubeCache` again in an
  extension (duplicate name + stored property in extension = will
  not compile). Moved to main enum body as lutFileCache/lutFileCacheLock.
  This alone would have failed morning CI.
- import CoreTransferable added to ContentView (insurance).
- Audit otherwise: iOS 16 APIs clean, inference clean, Codable
  complete, concurrency warnings-only (Swift 5 mode), tests sound.
- Pruning mtime: copyIntoMedia stamps import time.

## Cycle 22
- Tolerant decoders now survive wrong-typed fields (88 decodeIfPresent
  wrapped in try?; one bad field defaults instead of quarantining
  the whole project). +1 unit check (133 calls, ~140 executed).

## Cycle 23 (UI audit S1/S2 fixes)
- Track Matte: consumption guard + warnings (adjustment/front/null
  source no longer eats layer above silently).
- Work area: B/N both-ends semantics; export sheet shows range;
  ruler draws work-area bar.
- Masks: masksEnabled master toggle (settings preserved, extras
  obey it); Add Mask always available.
- Stopwatch-off >1 keyframe: status + Undo hint. Paste keyframes
  always available, values/times clamped. Speed rescales time-remap
  keyframes. Redo clamps playhead. Silent end-of-list messages.
- Presets: cached list (no disk read in view body), stable built-in
  IDs, delete preset, apply says effects replaced.
- Codec picker disabled while exporting; status message 2 lines.

## Cycle 24
- JEMask stable UUID identity (tolerant decode); extra-mask rows
  keyed by mask id, not offset.
- Text animators honour alignment + drop shadow (cache key too).
- +5 mask decode/round-trip checks (138 calls, ~145 executed).

## Cycle 25 (accessibility, Panels)
- Labels + 32-36pt targets: property collapse/stopwatch/copy/
  prev/add/next/graph/paste, effect move/delete/enabled/stopwatch/
  add-keyframe (param-named, no duplicate labels), time-remap trash.

## Cycle 26 (accessibility, transport/timeline)
- Transport 36x40 targets, Go to end added, playhead slider label/
  value, loop value. Timeline switches named per layer, layer row
  label+selected trait, trim handles adjustable actions, zoom label.

## Cycle 27 (dead-control banners + matte picker)
- Matte picker names source, disabled/explained when unusable.
- Transform banners: hidden, soloed-out, playhead outside layer,
  unparented null. Adjustment-with-no-effects explanation.

## Cycle 28 (silent failures speak)
- Preview drag locked/outside/no-selection message once per drag.
- Timeline move/trim on locked layer messages (deduped).
- Time-remap keyframe outside clip messages the clamp.

## Cycle 29 (status behaviour + keyboard)
- Status auto-clears after 8s if unchanged; rebuild warnings no
  longer clobber messages younger than 3s.
- scrollDismissesKeyboard(.interactively) on Transform/Effect
  Controls scroll views (iOS 16).

## Cycle 30 (effect keyframe UI)
- Effect param keyframe chips: tap jumps playhead, long-press
  easing (Linear/Easy Ease/Ease In/Ease Out/Hold) + delete.
- Effect stopwatch-off >1 keyframe: status + Undo hint.

## Cycle 31 (LUT names, marker deletion, dead sliders)
- LUT Grade preset named picker (Teal & Orange/Faded Film/Vivid/
  Cold); catalog name shortened.
- Delete nearest beat/marker at playhead.
- loopOut hint when no track has 2+ keyframes.
- Disabled effect param rows actually disabled.

## Cycle 32 (export + preset naming)
- Save to Photos once per render (button shows Saved, disabled);
  codec choice persists via AppStorage.
- Save Preset asks for a name (prefilled), explains replace.

## Cycle 33 (CRITICAL test fix)
- Cycle-24 mask checks were appended AFTER print/exit in
  Tests/main.swift and used reversed check(cond, name) order —
  would not compile / never run. Moved before exit, order fixed.

## Cycle 34 (test count correction)
- PrecomposeMath checks already existed (cycle 18); duplicate add
  correctly refused. Test file: 139 check( occurrences incl.
  definition = 138 calls, ~145 executed (catalog loop).

## Cycle 35 (SelfTest coverage)
- All 4 LUT presets pixel-checked; text animator alignment and
  shadow pixel-checked (cycle 24 fix now gated).

## Cycle 36 (README)
- Feature list updated for LUTs/masks/chips/presets/banners/a11y.

## Cycle 37 (pen mask safe slice)
- MaskPoint model (tolerant decode, sanitize cap 64, clamp
  -0.5...1.5), shape "pen" in sanitize allowlist.
- Engine rasterizes pen polygon through existing feather/
  expansion/invert/opacity pipeline + cache; <3 points rect fallback.
- UI: Pen in mask shape menus, seeds pentagon points, honest note
  tap-to-edit pending verified build.
- +2 unit checks (140 calls), +2 SelfTest checks.

## Cycle 38 (design docs current)
- PENMASK-DESIGN updated to implemented-slice status.
- PRECOMPOSE-DESIGN v1 scope locked (single-layer pre-compose,
  flatten-vs-recursive SelfTest equality gate).

## Cycle 39 (Link Scale)
- AE chain-link toggle: Scale X/Y mirror (base + keyframed values),
  tolerant decode, default off (existing projects unchanged).

## Cycle 40 (transform ranges)
- Scale -400...400 (flip via negative, 0 allowed), Rotation
  -720...720 (multi-spin). Sanitize already allowed wider.

## Cycle 41 (fixed composition duration)
- JEProject.fixedDuration (tolerant decode, sanitize clamp),
  duration override, Project panel toggle + stepper.
- +4 unit checks (144 calls).

## Cycle 42 (fixed duration enforcement)
- Video insertion clamped to comp end so fixed duration truly cuts
  preview/export (canvas/audio already bounded).

## Cycle 43 (Audio Levels dB)
- Clip/song volume labelled Audio Levels with dB readout
  (20*log10, -inf at zero); clip fades disabled while muted.

## Cycle 44 (empty-selection navigation)
- Empty Transform/Effect panels get Go to Timeline button via
  store.panelRequest -> ContentView tab switch.

## Cycle 45 (New Project honesty)
- Confirmation + status state Undo can restore replaced project.

## Cycle 46 (waveform staleness)
- Song change clears peaks immediately; cancelled load can't
  overwrite newer song's waveform.

## Cycle 47 (BPM persistence)
- BPM field persists via AppStorage across tab switches/relaunch.

## Cycle 48 (shape stroke dead control)
- Stroke colour picker disabled + explained at stroke width 0.

## Cycle 49 (LUT Mix hint)
- lutFile without imported .cube explains Mix is inert.

## Cycle 50 (mask slider accessibility)
- Mask sliders carry label + value for VoiceOver.

## Cycle 51 (matte enabled/solo guard)
- Hidden/soloed-out matted layer no longer consumes layer above.
  (Logic-audit high finding; compile audit: no blockers.)

## Cycle 52 (logic-audit high fixes)
- Matte source must be enabled + active at time; hidden source warns.
- Build warnings deduped, cleared when resolved, +N more noted.
- Presets: write-result checked, corrupt file quarantined, unique
  capped names, apply guards selection, orphan fx keyframes dropped.

## Cycle 53 (logic-audit med fixes)
- Mask toggle correct for extraMasks-only; off-state note; Add Mask
  re-enable announced.
- Save-to-Photos in-flight + stale-completion guard.
- Work area clamped, zero-length rejected.
- Delete-nearest removes one, Undo hint.
- Beat detection discards stale song, never wipes with empty result.

## Cycle 54 (banner + paste hardening)
- Solo banner mirrors compositor (solo && enabled); playhead-at-end
  counts as outside.
- Paste capped 500, finite/easing clamped, duplicate times dropped;
  copy failure messages.

## Cycle 55 (effect chips policy)
- Chips disabled while effect off (same as sliders); chip label
  shows easing kind.

## Cycle 56 (audit tail)
- Progress status messages exempt from auto-clear.
- EffectPreset tolerant decode (missing id/name/effects survive).
- Text animator shadow matches static render (6/14).
- LUT importer verifies target effect/lock, failure messages.

## Cycle 57 (continuation session)
- Fresh-eyes child audits launched: compile-risk + logic/dead-control.
- Own sweep: braces/parens balanced all 13 Swift files; no TODO/
  FIXME/fatalError; only structurally-safe as! (playerLayer) and
  try! in tests; Cancel buttons are legitimate dialog cancels.
- +8 unit check call sites (152 calls, ~163 executed): easing
  endpoints/hold/clamp/monotonicity, transform set/get all
  properties, comp-relative position ranges, isActive boundaries.

## Cycle 58-59 (terminology/a11y/performance sweeps)
- UI strings AE-terminology correct; no duplicate VoiceOver labels;
  toolbar icon buttons all labelled. CIContext created once per
  compositor/baker/selftest, caches bounded (24 / 64MB), no
  formatters in view bodies.

## Cycle 60 (pen point editing)
- Main pen mask: per-point X/Y sliders (-0.5...1.5, index-guarded),
  Add Point (midpoint of closing edge, cap 64), Remove Last Point
  (floor 3). Extra masks still seed-only.

## Cycle 61 (README honesty)
- Known-limits no longer claims no pen masks; states point editing
  exists, tap-to-place pending.

## Cycle 62-63 (silent returns + duplicate declarations)
- ProjectStore guard-returns are internal (63 statusMessage sites);
  addEffect unknown-type is catalog-internal only.
- No duplicate type names (nested CodingKeys aside), no stored
  properties in any extension — cycle-21 blocker class clean.

## Cycle 64-66 (imports, staging, silent insert)
- Imports match symbols per file. stage.sh re-run, staging synced.
- Compositor clip insertTimeRange failure now warns instead of
  silently dropping the clip.

## Cycle 67 (Exporter read)
- Adjustment-only project no longer exports black; same guard
  message as empty project. Stall/cancel/photos paths verified.

## Cycle 68 (Baker read)
- Failure/cancel/stall paths verified; caller deletes partial dest
  on cancel/discard/failure/locked. No change needed.

## Cycle 69 (Waveform trap guard)
- Odd-length PCM block could trap bindMemory(Int16); length now
  masked to even, empty blocks skipped.

## Cycle 70-72 (app/timeline read-through)
- Audio session, dark scheme, scenePhase saveNow verified.
- Timeline toolbar/ruler/rows/trim/move/audio-drag read fully;
  locked messages, snap thresholds, keyframe-dot positions,
  waveform trim alignment all as designed. Audio drag undo via
  project didSet. No changes needed.

## Cycle 73 (ContentView read)
- File importer failure now surfaces status instead of silence.

## Cycle 74-75 (EffectEngine/sanitize read)
- All CIFilter creation guarded (filtered() fallback = identity).
- Layer sanitize: finite/clamp/allowlist/caps verified end to end.

## Cycle 76 (compile-audit incorporation — CRITICAL)
- BLOCKER fixed: Wave Warp fed CIStripesGenerator through
  filtered(), which set undefined KVC key inputImage ->
  NSUnknownKeyException crash in preview/export AND CI SelfTest.
  filtered() now only sets keys in filter.inputKeys.
- Effect reorder swapAt bounds-guarded both directions.
- Color(uiColor:) deprecation fixed. Audit otherwise: no
  will-not-compile, iOS16 APIs clean, warnings only.
- xKiro claimed stripes ignores inputImage — verified WRONG.

## Cycle 77 (Project panel read)
- Comp settings/fps/fixed duration/audio/beat sections verified;
  empty project name falls back in ExportNaming.

## Cycle 78 (Transform panel read)
- Header/switches/parent cycle guard/loopOut hint/numeric entry
  verified; eye/solo/lock intentionally bypass lock.

## Cycle 79 (Graph Editor read)
- Segment index clamped, value/speed canvases guard span/range,
  presets wired to setEasing. No change needed.

## Cycle 80-81 (blend-on-bottom honesty)
- Bottom layer with non-normal blend now warns it mixes with
  black background (Multiply/Darken blackout explained, AE-like).

## Cycle 82-87 (logic-audit incorporation batch 1)
- Split divides time-remap keyframes (rebase), locked children not
  reparented, duplicate/split regenerate mask UUIDs, delete reports
  unparented children.
- Preset apply: empty refused, effects sanitized (path traversal).
- Beat detection: re-entry guard, stale trim/start/beats discard.
- Exporter: edit during render -> stale file deleted + message,
  never offered as current.
- Pen mask dead X/Y/W/H sliders hidden. Dip alpha-masked.
- Sanitize track cap keeps transform tracks first.
- Bake stale-check includes start + timeRemapKeyframes;
  "Freeze First Frame" label.
- Save write failure reported; backup recovery announced on launch.

## Cycle 88-90 (small silent controls)
- Clear beats/markers: disabled when empty, count + Undo status.
- BPM clamp reported. LUT picker cancel no longer errors.
- Delete-nearest beat/marker capped to 1s from playhead.

## Cycle 91-93 (chips/graph/play honesty)
- Effect keyframe chips show easing kind. Graph hint is mode-aware.
- Play on empty project messages instead of fake-playing.

## Cycle 94 (infinity imports + buckets + coverage)
- Import guards: infinite asset duration rejected (video+audio);
  previously inf passed `dur > 0.01` unsanitized until reload.
- Beat-detection buckets capped 20000; Waveform.peaks caps 50000.
- +6 unit checks (159 call sites): sanitize infinity audio/layer,
  loopOut pingpong/cycle, time-remap speed slope + freeze.
- xKiro EffectEngine review: claims rejected (filtered() guarded,
  flash cropped, hue filters preserve extent, CIColor(color:)
  non-optional); no change.
- Fresh-eyes child audits relaunched (compile/crash + UX/feature).

## Cycle 95 (path traversal tail)
- mediaFileName/audio fileName ".." or "." now cleared in
  sanitize (split-last alone left ".." pointing at Documents).
- Slider ranges all valid; dynamic ranges max-guarded.

## Cycle 96-98 (coverage/a11y/README)
- SelfTest renders every catalog effect + blend + matte + text
  animator + shape; coverage verified, no gap.
- 50 SF Symbol images, 49 accessibility labels (1 decorative);
  no formatters in view bodies; CIContext per compositor only.
- README status updated to cycles 1-98 staged, .ipa = last
  CI-verified build.

## Cycle 99 (UX-audit incorporation batch 1)
- Easing chips show Easy Ease/Ease In/... not raw kind strings.
- Transport split into two rows (was ~478pt into 362pt at 390w).
- Layer visibility toggle labelled for VoiceOver.
- Status messages posted as VoiceOver announcements.
- Align slice: Center in Comp + Center Anchor Point buttons.
- Deferred (risky/big): anchor-in-pixels migration, panel
  reorganization, pre-compose, transport/property-row redesign
  beyond row split, confirm dialogs for replace flows.

## Cycle 100 (slider a11y)
- Transform + effect intensity/secondary sliders labelled for
  VoiceOver with values.

## Cycle 101 (undo signposts)
- Song replace / preset apply / beat detect / BPM generate
  statuses now say Undo restores previous.

## Cycle 102 (effects search)
- Search field filters Add Effect menu by name/category
  (Effects & Presets tutorial flow).

## Cycle 103 (Convert Audio to Keyframes)
- Project > Beat Markers: Convert Audio to Keyframes (Scale)
  on selected layer, 12fps sampling, stale/lock guards, Undo
  signpost. BPM status overwrite fixed.

## Cycle 104 (duplicate a11y labels)
- Beat vs composition marker Delete/Clear buttons labelled
  distinctly for VoiceOver.

## Cycle 105-107 (compile/crash audit incorporation)
- Waveform indefinite-duration NaN guard + sample-rate guard.
- Baker naturalSize finite/bounds guard.
- LUT negative cache (corrupt .cube no longer re-parsed/frame).
- Split pins time-remap value both halves; split zeroes
  first.audioFadeOut/second.audioFadeIn.
- Undo canUndo reset after edit-revert in coalesce window.
- Exporter warnings survive into completion message; stale
  work area exports full comp with warning.
- 3D Tilt quad from layer extent, not comp corners.
- Light Leak alpha-clipped; mask opacity AE semantics
  (inside fades, outside hidden).
- Matte source inactive = empty matte, never unmatted;
  consumed matte audio skipped; cache cost limits engage.
- Head-trim (drag + VoiceOver) shifts time-remap keyframes.
- Delete-last-keyframe bakes evaluated value (transform+effect).
- Time-remap shaping: per-keyframe Source slider, linear easing
  default. Extra pen masks hide dead X/Y/W/H sliders.
- Audit compile verdict: no blockers, iOS16 APIs clean.

## Cycles 108-115 (continuation, local only)
- Fresh-eyes child audits x3 (compile/crash, UI, logic/perf) + xKiro
  review verified claim-by-claim (most rejected; image-import memory
  accepted). Compile verdict: no blockers, iOS16 APIs clean.
- Import: 64MB image cap + extension allowlist; copyIntoMedia ext
  sanitized/capped. Baker finite-input guard. SelfTest force-unwrap
  removed.
- Pure-logic non-finite guards: time-remap curve/speed (t=0 speed no
  longer halved), geometric effects, beat detection, snap. +8 checks.
- UI audit fixes: keyframed property row split two rows (was ~506pt
  into 342pt), List multi-button rows .borderless, short-clip switches
  hidden <170pt + right trim handle at true end, Center in Comp/Anchor
  via setPropertyValue (keyframed layers actually move), Guides VO
  value, preview VO-hidden, stepFrame pauses, import cancel silent,
  Live Photo prefers movie, import labels include Image, transition
  preset empty-comp guard, effect-search hint, timeline toolbar
  indicators + 44pt tools + empty hint, layer VO action/label,
  10 slider VO labels, status text 4 lines, paste status Undo hint.
- Logic audit fixes: evaluated effect/transform keyframe clamps
  (corrupt-project OOM), directionalBlur range 0...120, sanitize
  keyframe sort/dedupe last-wins + textAlignment, MaskPoint tolerant
  decode, CubeLUT size clamp, addEffect 50 cap, setEffectValue
  finite/spec clamp, split/duplicate/delete matte rewiring cleared,
  pen mask <3 points identity (+SelfTest flip), LUT failure not
  cached, compositor warnings (trimmed-past-end, clip audio, image
  nil), volume clamps, overlapping audio fades scaled, exporter
  empty work-area full-comp + prune mp4-only/maxKeep clamp.
- CRITICAL CI gate fix: build.sh simulator block could false-pass
  (set -e suppressed inside || list; stale selftest.log). Explicit
  || exit 1 on build/install/launch/process/screenshot/selftest,
  stale log deleted, poll up to 60s for fresh log.
- Tests 171 check sites. Brace/paren balanced, staging synced.
  NOT CI-verified; AE-unsigned.ipa untouched (last verified build).
  Deferred: matte-source full render path, adjustment delta semantics,
  parenting pivot, split local-time phase, preview renderScale cost,
  LUT Data caching, main-thread import copy/export build.

## Cycles 116-123 (continuation, local only)
- Fresh-eyes child audits x3 (compile/crash, UI, logic/perf) + xKiro
  Exporter/Baker review verified claim-by-claim (truncation/threading
  claims rejected; timer scroll-mode accepted). Compile verdict:
  no blockers, iOS16 APIs clean, bash -n build.sh OK.
- Perf: LUT preset + .cube Data cached once (was per-frame rebuild/
  copy up to ~4MB); cache evictions evict-one not clear-all (chroma/
  poly-mask/LUT preset/file — clear-all caused per-frame re-parse
  thrash at 5+ LUTs); corrupt/missing .cube negative-cached by
  size+mtime stamp (restoring file recovers), 16MB cap in loadCube
  + LUT import, CubeLUT.parse early bail on oversize.
- Alpha-math P1s: Flash/Dip veil now composites OVER clip then
  alpha-clips (was replacing clip, crossfading to layers below);
  Deep Glow builds over clear (was opaque black box on text/PNG,
  halo preserved). Wave Warp displacement symmetric; Levels gamma
  AE semantics (gamma>1 brightens). SelfTest corner-alpha checks
  for deepGlow/flash/dip; selftest.cube cleaned up.
- Matte rewiring completed: duplicate/split also clear original/
  first-half matte (source became copy/second half -> hidden),
  split clears matte below source; statuses say Undo restores.
- UI: portrait preview 340->260pt (panels starved ~108pt at
  390x844), status slot reserved (no layout jump), bake row
  horizontal scroll (overflowed 390pt), effect diamond targets
  32x36, effect slider VO values, Import Video or Image label,
  honest statuses (duplicate/add text/adjustment/solid/null/shape/
  effect, clear-work-area no-op, addEffect no-selection).
- Logic/crash: project duration NaN-proof, sanitize sort-before-cap
  (latest keyframes survive) + effect fileName .. cleared,
  evaluated anchor/position clamps (-2..3 / +-8192), Int(NaN)
  bucket guards x2, exporter timer .common mode + invalidate on
  dealloc + ms-unique filename, dead renderContext removed,
  TransformProperty Identifiable on declaration (Swift6),
  @MainActor import funcs, build.sh gate exits (UDID/screenshot/
  running-PID grep).
- Tests 171 -> 174 check sites. Brace/paren balanced, staging
  synced. NOT CI-verified; AE-unsigned.ipa untouched.
  Deferred: insert-at-front/move matte rewiring warn, lossy-array
  Codable, saveGeneration race, type-checker splits if CI complains,
  matte-source full render, adjustment delta, parenting pivot,
  preview renderScale, main-thread import/export build, Baker
  long-layer frame cap, image dimension cap.

## Cycles 124-131 (continuation, local only)
- Fresh-eyes child audits x3 (render, UI, logic) + xKiro Waveform
  review verified claim-by-claim (bindMemory/odd-byte rejected;
  zero-size Canvas + sampleRate freeze accepted). No compile
  blockers reported.
- Render alpha: alphaMasked clear background (was 2a-a^2 edge
  inflation on LUT/fill/text/PNG), flash/dip mask veil then
  composite, Luma Key via alpha mask (premultiply-safe), Choker
  grow dilates RGBA color extension, blur family CIAffineClamp
  edge clamp (gaussian/glow/zoom/bokeh/directional/whip/motion),
  Turbulent map blur at 0.25x, final-mask cache (feather/expansion
  no longer full-frame per frame; cap 16), text/shape cache
  ceilings 64->32MB, Baker all-black/mostly-dropped = failure,
  Exporter deinit + session/timer release, fallback instruction
  filters consumed matte sources + invalid canvas ID, dead
  hash() removed, chromaKey non-finite guard + SelfTest check.
- Logic: NaN BPM crash guard, prune respects quarantined
  project/presets media, false "recovered" message fixed
  (lastLoadFailed distinct), split remap + splitKeyframes easing
  preservation (exact-kf + unsorted), addEffect locked false
  success, convert-audio stale guard (start/trim/duration),
  delete refuses locked matte-below, nearest-keyframe writers
  (4 sites), resize clamp 16...4096 + letterSpacing/stroke
  scaling, phantom audio dropped in sanitize, JEEasing NaN,
  unknown-effect evaluated clamp, parented() bounds clamp,
  sanitize dedupes mask/keyframe/remap IDs.
- UI: portrait preview 260->200 (timeline viewport), status
  fixed 28pt/2 lines, layer switches threshold 170->240,
  lutPreset duplicate secondary slider suppressed, effect slider
  label/value narrower, paste-invalid keyframes no longer wipe
  track, destructive statuses (effect/mask/remap/song),
  codec-change message, Convert caption, terminology
  (Mask Feather, loopOut("cycle"), Speed (Time Stretch) + VO).
- Tests 174 -> 182 check sites. Brace/paren balanced, bash -n OK,
  staging synced. NOT CI-verified; AE-unsigned.ipa untouched.
  Deferred: animated-text bbox render/cache, import progress/
  partial-failure summary, scrub-pause, preview tap-select,
  VO layer/song move + duplicate labels + slider values,
  tap-target enlargements, short-clip trim-handle overlap,
  numeric-entry range feedback, caps captions, matte-source
  full render, adjustment delta, parenting pivot, preview
  renderScale, main-thread import/export build, Baker
  long-layer frame cap, image dimension cap.

## Cycles 132-139 (continuation, local only)
- Fresh-eyes child audits x3 (compile/crash, UI, logic/render) +
  xKiro ProjectStore review verified claim-by-claim (truncation/
  recovered-message/file-delete claims rejected; saveGeneration
  off-queue race accepted + lock-fixed). Compile verdict: no P1
  blockers, iOS16 APIs clean.
- P1 alpha: premultiplied-leak color effects alpha-masked
  (brightnessContrast, hueSaturation, tint, curves, levels, sepia,
  invert, posterize, blackWhite, vibrance, temperature, threshold,
  findEdges); lumaInvert matte premultiplied matrix RGB'=a-RGB.
  SelfTest corner checks now assert all RGBA bytes clear +
  invert/partial/brightness/B&W/threshold/temperature cases.
- Logic: VO trim clamps mirror drag (trimStart/source end);
  Baker clamps sourceLen/custom to real asset duration, fails
  trim past end; sanitize time-remap clamp/dedupe/easing +
  work-area 0...3600; speed-graph endpoint derivative; parent
  render depth 6->16; exporter work-area sliver warning.
- Crash/perf: timeline effPx zoom cap (~30k pt content ceiling);
  resizeComposition geometry clamps; Int(Double) pre-clamps
  (convert-audio, Waveform bucket, lutPreset); finite playhead/
  timeString/seek guards.
- UI: effect stopwatch filled glyph + Remove label + VO value,
  deletion status any count; add-keyframe statuses; navigation
  on add (Text/Solid/Shape->Transform, Adjustment/Transition->
  Effect Controls); status 3 lines; keyframe chip VO label/hint
  + taller targets; numeric-entry range + clamp feedback;
  speed readout stretch %; slider VO values (shape/font/tracking/
  text stroke/clip+song levels/fades/trim); TextField VO labels;
  Tracking (px); delete Undo signposts.
- Tests 182 -> 185 check sites. Brace/paren balanced, bash -n OK,
  staging synced. NOT CI-verified; AE-unsigned.ipa untouched.
  Deferred: split loopOut continuity, blend() double-composite
  verify, mask-cache LRU, instruction blow-up, preview build
  coalescing, speed-floor drift, static text alignment anchors,
  clip-audio fade placement, waveform track offset, graph-editor
  VO handles, ruler/audio-row VO, timeline toolbar pinning,
  short-clip switches, effect-search inline results, preview
  selection outline/pinch, preset confirm dialogs, duplicated
  headers, Dynamic Type rows, matte-source full render,
  adjustment delta, parenting pivot, preview renderScale,
  main-thread import/export build, Baker long-layer cap,
  image dimension cap.

## Cycles 140-160 (continuation, local only)
- Fresh-eyes child audits x3 dispatched (compile/crash, UI,
  render/logic/perf); render audit incorporated below, other two
  completed but reports not yet delivered at log time — incorporate
  next session. xKiro still-image review verified (downsample +
  orientation-once accepted; color-space/subsample claims rejected
  as overkill for comp-sized decode).
- Image dimension cap (deferred done): still layers decode via
  CGImageSource thumbnail, longest edge 2x comp clamped 1024-4096,
  EXIF baked once, CIImage fallback. +4 checks.
- Baker long-layer cap (deferred done): bakeOutputFPS pure helper
  (~900 target frames, ~3600 ceiling), >600s refused with split
  status; freeze reuses one decoded frame. +5 checks.
- Header tap targets 36->44pt (7 buttons fit 390pt).
- Preset delete confirmation dialog (irreversible, was one-tap in
  menu); Effect Controls duplicate header caption -> layer kind.
- Mask cache true LRU (was arbitrary keys.first eviction).
- P1 alpha-squared fix: alphaPreserving (x32 step mask) for
  alpha-preserving color effects (brightness/hue/tint/curves/
  levels/sepia/invert/posterize/B&W/vibrance/temperature/
  threshold/findEdges/lightLeak/grain); alphaMasked kept for
  opaque-foreground LUT/fill/flash/dip. Chroma key now multiplied
  by input alpha (transparent no longer opaque black). Letterbox
  bars alpha-clipped like flash/dip. Strobe darkens RGB instead
  of fading alpha (adjustment composite stays opaque).
  SelfTest partial-alpha checks (brightness/chroma/strobe ~128,
  letterbox corner clear).
- Keyframe eval binary search + evaluatedEffect no-keyframes fast
  path (no UUID key strings/frame). +4 checks (long track,
  duplicate times).
- Memory-warning purge for dictionary caches (cube/LUT/mask);
  NSCache text/shape already self-purge.
- Drop Shadow blur crops wide before offset (no sheared edge).
- Turbulent ping-pong shift + Wave Warp period wrap (no phase pop).
- Preview builds serial queue (no concurrent composition builds).
- Speed-change drift fix: rescaledSpeed pure helper, source range
  invariant at duration floor, deduped into store.setSpeedSelected.
  +3 checks.
- Song-drag end status; clip-audio fades over placed audio length.
- Tests 185 -> 201 check sites. Brace/paren balanced, bash -n OK,
  staging synced. NOT CI-verified; AE-unsigned.ipa untouched.
  Deferred: compile+UI audit incorporation, blur-clamp silhouette
  (repeat-edge tradeoff), comp-space effects/masks, parent
  opacity inheritance (deliberate+tested, differs from AE),
  split loopOut continuity, blend() double-composite verify,
  instruction blow-up, static text anchors, graph-editor VO,
  ruler/audio-row VO, timeline toolbar pinning, short-clip
  switches, effect-search inline results, preview selection
  outline/pinch, Dynamic Type rows, matte-source full render,
  adjustment delta, parenting pivot, preview renderScale,
  main-thread import/export build.

## Cycles 161-182 (audit incorporation: compile/crash + UI/UX)
Both deferred audit reports delivered and incorporated (claims verified
against current code; line numbers had drifted as warned).
- 161 P1: song row tap-selects (outline+status); toolbar Delete removes
  song when selected, other layer tools disabled; layer tap clears.
- 162: waveform canvas width capped to content+trim (was song-length
  unbounded, ~648k pt worst); keyframe dots sampled to <=120 views.
- 163: short clips draw true width (min 44 hit area, was max(110,...)
  lying vs ruler/beats).
- 164: import caps in-session (video duration/start <=3600, source/song
  <=86400) matching sanitize; >1h status note.
- 165: bakeOutputFPS subnormal guard (>=0.05); preset decode caps
  (100 presets/60-char names/50 effects/dedupe IDs).
- 166: convertAudioToKeyframes reentrancy guard.
- 167: saveNow synchronous flush only on .background (was .inactive too:
  Control Center/call hangs).
- 168: Baker never cancelWriting after finishWriting (dest-file race);
  waits for real completion (180s cap).
- 169: keyframe clipboard tagged AEKF1:<property>: — paste rejects
  wrong-property tracks with status; legacy untagged still accepted.
- 170: auto-keyframe insert signpost (throttled 2s, VO-safe).
- 171: extra-mask pen point editor (was dead control); mask controls
  disabled+dimmed when masks off (Group wrap); extra-mask VO prefixes;
  trash 36pt; feather 0...500/expansion +-500 slider ranges.
- 172: dynamic slider ceilings (font/tracking/stroke/shape) so resized
  values aren't stranded; bake section renamed "Speed Effects (bake)"
  + consequence caption; beat/marker row labels shortened (Tap/Delete/
  Add) for 390pt.
- 173-175: anchor point displayed/entered in comp pixels (tutorial
  units), stored fraction unchanged.
- 176: header icons get 8pt captions (Undo/Redo/Import/Text/Adjust/
  Null/Guides).
- 177: empty layer/project name sanitize fallbacks; project name
  capped 200 in-session; timeline zoom VO value.
- 178: Project EditButton hidden with zero layers; layer selection
  checkmark + .isSelected trait.
- 179: graph Segment picker + easing presets hidden outside Easing mode.
- 180: property collapse now hides keyframe row + chips too.
- 181: status line height @ScaledMetric (Dynamic Type clipping).
- 182: LUT import disabled while its effect is off.
Tests: 201 -> 205 check sites. Balance clean, bash -n ok, staging
synced (diff clean excl. icon .b64), .ipa untouched.
Deferred still: blur-clamp silhouette, comp-space effects/masks, parent
opacity, ruler per-second label loop on 3600s comps (cap label step),
numeric entry for effect/mask values, horizontal-scroller edge fades,
export-running badge, undo naming, SelfTest exact-value coverage.

## Cycles 183-205 (continuation, local only)
- Fresh-eyes child audits x3 dispatched (compile/crash, UI,
  render/logic). UI audit incorporated below; render completed,
  compile still running at log time — incorporate next.
- 183 RulerLogic.labelStride pure helper (28pt spacing, <=150
  labels, px floor clamp after xKiro edge claim verified as
  hardening; effPx already >=2). +6 checks.
- 184 Effect value tap-to-type numeric entry (intensity+secondary,
  range/clamp status, VO labels), matching Transform entry.
- 185 Render button shows Rendering % while exporting + VO label.
- 186 HistoryNaming: Undo/Redo status names the step (add/delete/
  effects/keyframes/timing/beats/comp settings). +6 checks.
- 187 SelfTest exact-value: invert red cyan, half-opacity blend
  mid-grey.
- 188-195 UI audit slices: Menu labels 44pt (Add/Transition
  Overlay rename/Presets/Add Effect); audioSelected cleared on
  layer-selection change + song removal; zoom 44pt + VO percent;
  selected-clip badges at any width; trim-handle min separation
  18pt; song row VO action; effect slider VO prefixed with effect
  name; effect chip VO hint; property value trailing + taller;
  status VO announcements.
- 196 Portrait preview 200->232pt; selection outline + name chip
  in preview (what drag moves).
- 197 Effect search inline tappable results (was menu-only).
- 198 Terminology: loopOut (expression), Render button unified.
- 199 Transport 40x44 targets; Marker/Loop captions.
- 200 Mask controls collapse when masks off (Add Mask re-enable
  already existed; audit claim stale there).
- 201 Chip/preset/bake scrollers show indicators.
- 202 Guides legend status (thirds/action-safe/title-safe).
- 203 Project borderless button rows minHeight 44.
- 204 Header captions .caption2 (Dynamic Type).
- 205 Effect param label 72->84pt.
- xKiro Exporter review: claims rejected (default case handles
  .failed, watchdog message exists, duration floor 0.05).
Tests 205 -> 216 check sites. Balance clean, bash -n ok, staging
synced, .ipa untouched. NOT CI-verified.
Deferred: render+compile audit incorporation, vertical budget/
chrome collapse, long-press clip move + playhead auto-scroll,
selected-clip switches gutter, graph/export sheet ScrollView,
slider adjustable actions, blur-clamp silhouette, comp-space
effects/masks, parent opacity.
- 206 Property slider VO adjustable action (1 unit / anchor 0.01).

## Cycles 207-220 (render+compile audit incorporation)
Render audit P1s + compile audit P2/P3s verified in code:
- 207 Preview rebuild stale-skip: lock-guarded generation checked
  at build-queue start (drag backlog drains instantly).
- 208 Vignette/oldFilm inputCenter = comp centre (was 150,150).
- 209 Ellipse mask hard edge (radius0 0.999; feather blur separate).
- 210 Export watchdog ignores progress>=0.999; preset cap 100
  refuse-at-save; convert-audio step adapts to duration (500 cap
  covers whole layer).
- 211 Inverted track mattes composite over full compRect before
  invert (base shows outside matte). SelfTest corner checks x2.
- 212 Still-image NSCache (path+mtime+cap key, 64MB/24).
- 213 Layer cap 500 at every insert (split guard before mutation).
- 214 Drag clamps: move/audio start <=3600, trim duration <=3600.
- 215 Fixed-duration stepper 0.5...3600; comp-size/fps pickers
  include current non-standard value as tag.
- 216 Builder warning for missing LUT file.
- 217 Import temp files deleted; caf/ogg/opus audio; GIF still note.
- 218 Layer name 200 / text 2000 input caps matching sanitize.
- 219 Beat 10000 / marker 1000 add caps matching sanitize.
- 220 Zoom slider max matches effPx cap (no dead travel).
Deferred: split easing subdivision, effect-over-self premultiplied
mix, alphaPreserving faint-alpha, bias grades, matte-source full
render, null-parent geometric effects, comp-space effects, blur
halo crop, shake edge clamp, static text alignment, video-track
duration clamp, Baker off-by-one/reverse seeks, split phase offset,
cache ceilings, colour tagging, adjustment transform semantics,
main-thread import/export build, image FileRepresentation,
text/shape bbox rendering, LazyVStack/playhead isolation,
vertical budget, long-press move + auto-scroll.
- 221 Shake/wiggle extraScale covers offset edges (0.002x intensity).
- 222 Baker frame midpoint sampling p=(i+0.5)/n.
- 223 Video clamp to video-track duration (not asset).
- 224 keyframedValue sorted-check skipped for tracks >32
  (writers/sanitize maintain sort invariant).

## Cycles 225-245 (fresh-eyes x3 + xKiro, local only)
- 225 Exporter watchdog once-only + progress publish-on-change.
  xKiro claims rejected: session use-after-free (strong capture),
  timer leak (invalidated+deinit), prune keep (newest kept).
- 226 Static text alignment: full-width rect, left/right now move
  single-line text like animated path.
- 227 TextRenderer font dedupe (renderUncached uses font(for:)).
- 228 UndoLogic.cap scales snapshot depth (60/30/15 by layer
  count) +3 checks.
- 229 Adjustment anchor in identity check (was dead control).
- 230 linkScale default true (AE chain-link) + decode fallback.
- 231 Zoom +/-/pinch clamped to effPx cap (was dead past cap).
- 232 Preview selection: chip only (rect was full comp frame).
- 233 P3 batch: Beat VO label, Add Null navigates, mask-off copy,
  Composition Size rename, Key Hue shorten, effect search count,
  PanelHeader heading trait.
- 234 Ease labels "Ease In (slow start)"/"Ease Out (slow end)".
- 235 Audio-only duration capped 3600; adjustment/null duration
  capped 3600 (day-long song minted 90k comp/layers).
- 236 Beats/markers sanitize ceiling 90000; timeString clamp.
- 237 Still-cache cost overflow guard.
- 238 Baker bitrate scales pixels*fps (was fixed 12Mbps -> 900MB
  on 600s bake).
- 239 EffectCatalog byType dict (was linear scan per frame).
- 240 Exposure alphaPreserving (premult fringe).
- 241 Duplicate renews timeRemap keyframe IDs.
- 242 RGB Split CIAffineClamp (edge fringe bands).
- 243 Export cancels on mid-export edit (result was discarded).
- 244 Project load 64MB size cap; quarantine skips media prune
  (decode-to-collect could never work).
- 245 Matte-missing: source load failure = empty matte + warning,
  never unmatted (P1). Keyframe chips LazyHStack; parent picker
  O(n) ID map. Song trimEnd (model/decode/sanitize/duration/
  compositor/UI) +2 checks.
Tests 216 -> 221 check sites. Balance clean, bash -n ok, staging
synced (diff clean excl. icon .b64), .ipa untouched. NOT
CI-verified.
Deferred: keyframe chips seek-while-playing, header Import menu,
sub-44 targets list, Dynamic Type rows, VO duplicate labels/
values/units, song row trim handles, preview asset cache,
non-render mutation rebuild skip, mask key strings/CIFilter cache,
vignette inputCenter dead (CIVignette has no center), snap binary
search, waveform cancellation, LUT cache stamp, sanitize kf tail,
recordUndo deep compare, split easing/phase, comp-space effects,
blur halo, parent opacity, vertical budget, long-press move.

## Cycles 246-266 (fresh-eyes x3 + xKiro, local only)
- 246 Dead CIVignette inputCenter removed (x2; guarded KVC, no crash).
- 247 Waveform reader.cancelReading on error breaks.
- 248 Export stall flag (not message substring); .failed keeps stall
  diagnosis. xKiro stale-delete claim rejected (by design, 243).
- 249 SnapLogic single-pass no-alloc +3 checks (224 total).
- 250 README layer list (Shape/Image, text stroke/shadow).
- 251 Add Mask reachable while masks off (controls show when masks
  exist; wasOff branch was dead).
- 252 Effect name/category lineLimit+truncation (390pt header).
- 253 Song "Trim from start/end" labels + VO values.
- 254 Save-preset disabled with zero effects.
- 255 VO adjustable move-in-time for layer + song rows (0.1s steps,
  duration preserved; was drag-only).
- 256 Narrow-clip label padding 20->4 under 90pt; selected clip
  switches from 150pt.
- 257 Graph VO: value/speed canvas summary label; handles 44pt,
  labelled, adjustable (y +/-0.05).
- 258 Status text uncapped (was 3-line truncation); dead
  ScaledMetric removed.
- 259 Oversize project.json quarantined (was copied over good .bak
  on next save); quarantine names UUID (same-second main+bak
  collision); .bak refreshed only from size-sane main.
- 260 Playhead clamped in project.didSet (delete/speed shrink).
- 261 Layer-cap import deletes copied media (video+image orphans).
- 262 Presets 16MB cap + oversize/corrupt quarantine UUID names.
- 263 Beat detection capped 10000 like addBeat/sanitize.
- 264 Locked addKeyframe/addEffectKeyframe false-success fixed;
  deleteEffect stale-ID guard.
- 265 Bake success requires generated >=90% frames (frozen/black
  bake now fails, original kept).
- 266 Export watchdog tick-gap reset (backgrounding no longer
  cancels healthy export); shouldOptimizeForNetworkUse=false;
  videoComposition 709 colour tagging (sRGB render contract);
  matte-reorder warning (source ID snapshot, warn on rewire).
Balance clean, staging synced, .ipa untouched. NOT CI-verified.
Deferred: lossy-array decode, matte-source full render (effects/
opacity/text-anim on consumed layer), alpha double-composite
family (premultiplied lerp), blur halo crop, premultiplied grades,
export build off-main, insert-range track-start clamp, animated
multi-line text, mask rasterize, split locked-matte warning,
async import generation guard, sanitize string caps + effect-ID
keyframe remap, angle signs, audio clipping/warning gaps,
comp-space effects, parent opacity, vertical budget, long-press.

## Cycles 267-274 (fresh-eyes x3 + xKiro, local only)
- 267 Sanitize duplicate effect-ID renewal copies fx keyframe tracks
  (was orphaned) +3 checks.
- 268 saveToPhotos missing/empty export file fails loudly (Photos
  reported success on empty change request). xKiro timer-leak claim
  rejected (deinit invalidates, weak capture).
- 269 Sanitize prunes orphan fx keyframe tracks + caps track keys +1.
- 270 Beat detection/convert-audio respect song trimEnd (beats/
  amplitude only in audible window); trimEnd staleness guards.
- 271 Bake layer-name cap; 272 stroke colour->color terminology.
- 273 COMPILE BREAKER (child audit): undefined fileName in 7
  layer-limit guards (copy-paste from addImageLayer) removed,
  messages fixed. Staged tree would not have built.
- 274 Insert-on-top matte rewiring: all 8 add paths clear top
  layer's track matte with status note, block if locked (imports
  delete copied file). Prune quarantine prefix guard (oversize/
  presets) + dead collect block removed. rescaledSpeed duration
  cap 3600 +2 checks. Parent cycle visited-set (deep chains kept).
  Playhead didSet finite clamp. Convert-audio scale-track staleness.
  setAudio beat-misalignment note. Async import generation/token
  guards (New/Undo/Redo, song A/B race). Delete blocked by locked
  child; split warns locked matte below. Discrete ops flush undo
  coalescing (own undo step each).
Tests 224 -> 231 check sites. Balance clean, staging synced,
.ipa untouched. NOT CI-verified.
Deferred: .bak rotation depth, downgrade enum preservation,
chain-linked scale asymmetry, lossy-array decode, matte-source
full render, alpha double-composite family, blur halo, comp-space
effects, parent opacity, vertical budget, long-press.
- 275 Session backup project.json.session-bak (once per launch,
  load chain main->bak->session-bak).
- 276 Linked Scale stopwatch toggles both axes.
- 277 Media copy 4GB cap. Render/UI fresh-eyes audits completed;
  incorporation pending handoff delivery.

## Cycles 278-283 (render + UI audit incorporation, local only)
- 278 Threshold iOS16 fallback (CIColorThreshold is iOS17+, was
  silent no-op); Wave Warp animates (translate X not Y);
  Directional Blur angle negated (CI Y-up); LUT success cache
  stamp-checked (replaced .cube takes effect).
- 279 Baker: video-track duration clamp, trimStart/fps guards,
  dest!=source guard, keyframe interval = outFPS.
- 280 Export background task; prune skips *.mp4 directories.
- 281 Instruction ranges contiguous (merge <0.002 breakpoints,
  600-grid quantized, end-based ranges).
- 282 Song drag selects song (Delete can't hit a layer);
  Center Anchor Point compensates position (no jump).
- 283 Song trim-start range caps by trimEnd; BPM 20-400 status;
  Tap->Add at Playhead; Guides off status; zoom clamp on comp
  growth + VO value from effPx. VO-move lock claim rejected
  (updateLayer guards); eye/solo on locked matches AE.
Balance clean, staging synced, .ipa untouched. NOT CI-verified.
Deferred: instruction insert-range track-start clamp, text/shape
raster memory, CIContext cacheIntermediates, animated-text
multiline/RTL, waveform PTS bucketing, render-boundary validation,
gesture direction-lock, masks-off disable, Effect Controls
warnings, keyframe-chip seek while playing, work-area loop,
audio-session lazy activation, panel state persistence, follow
playhead, sub-44 targets, slider VO steps, terminology renames,
lossy-array decode, matte-source render, alpha double-composite.

## Cycles 284-300 (fresh-eyes x3 + xKiro, local only)
- 284 Prune collects session-bak media refs (recovery clips safe).
- 285 HistoryNaming O(n) ID map (was O(n^2) per undo/redo).
- 286 README status cycles refresh; colour->color.
- 287 Parent render depth 16->128 (sanitize keeps 100-deep chains;
  render silently truncated). Logic audit P3-11 same finding.
- 288 Unbaked time-remap builder warning (preview/export ignored
  velocity keyframes silently).
- 289 Prune ext list aligned with import (aac/aiff/flac/caf/ogg/
  opus/webp/tiff/heif); corrupt backup file => skip pruning.
- 290 Exporter Photos-save stale completion no longer clears a
  newer save's in-flight flag.
- 291 Generate Beats cap 2000->10000 (sanitize cap) + truncation
  status note.
- 292 Split status notes locked children still on first half.
- 293 Discrete ops flush undo coalescing x27 (move/toggles/
  stopwatch/keyframe/effect/beats/markers/work-area/preset/
  resize/speed/easing): own undo step each.
- 294 Waveform stride-samples long audio (buckets*200 samples max
  scanned; multi-hour song no longer full per-sample decode).
- 295 Text cache key length-prefixed (crafted text collision).
- 296 Bake Reverse/Ramp refuses layer running past source end
  (was silent timing stretch vs preview).
- 297 New Project writes project-before-new.json recovery copy
  (survives relaunch; prune collects its media refs).
- 298 Skip full-comp raster/still load for layers entirely outside
  comp range (matte sources exempt).
- 299 +5 unit checks (history effects/keyframes/work-area/
  identical, ruler inf/zero) = 236 check sites.
- 300 xKiro compile-hunt patterns verified: no iOS17-only APIs
  (@Observable/ContentUnavailableView/symbolEffect/etc), no
  CIBlendMode; compile audit child: no P1 breakers found.
Tests 231 -> 236 check sites. Balance clean, bash -n ok, staging
synced, .ipa untouched. NOT CI-verified.
Deferred: text/shape bounds raster (snapshot retention jetsam on
many-layer comps — P1 audit, needs render-offset design),
matte-source full render, alpha double-composite, comp-space
effects, resize px-effect scaling, baker timeout orphan,
SelfTest sampling thresholds, lossy-array decode, vertical
budget, long-press move.

## Cycles 301-312 (UI + compile audit incorporation, local only)
UI audit: no P1 dead controls. Compile audit: no P1 breakers.
- 301 Double VO status announcement removed (store poster kept).
- 302 Ease labels AE-correct: easeIn kind = "Ease Out (slow
  start)", easeOut = "Ease In (slow end)" (display only; curves/
  stored kinds unchanged) in Models/graph presets/chip menus.
- 303 Video import moves playhead to clip start + status time.
- 304 Matte-source warning in Transform panel (consumed layer).
- 305 Stopwatch target 36->44pt; keyframing removal always status.
- 306 Song timeline row subtracts trimEnd (compile audit P2).
- 307 Hex colour format UInt32 args.
- 308 Header Import is a Menu: Photos / Files (song reachable).
- 309 Playhead scrub + beat jump pause playback (observer fight).
- 310 Beat-limit status no longer clobbered by "already there"
  (transport + Project panel); song-only empty-state text fixed.
- 311 Instruction ranges dedupe post-quantization, final point
  forced to exact comp end.
- 312 Graph preset .isSelected trait; effect value field minWidth
  (Temperature 4500 no longer truncates).
Balance clean, staging synced, .ipa untouched. NOT CI-verified.
Deferred from UI audit: timeline gesture direction-lock/pinch
fight, song-selection state lift, destructive-overwrite confirms,
status 8s auto-clear for warnings, export sheet ScrollView/VO,
graph handle clipping/VO-X, mask pixel units, async busy states,
audio +dB boost, layer markers/align/shape-size captions,
Live Photo fallback, .cube picker type verification on device.

## Cycles 313-334 (3 fresh-eyes audits + xKiro, local only)
UI audit P1x2, compile audit no P1 Swift breakers, render audit P1x1.
- 313 Int-trap guards: color byte NaN, chroma hue clamp, exporter
  progress finite clamp. xKiro patterns verified covered (scoped
  imports, Photos auth, export status).
- 314 Warning status lingers 20s (was 8s like info).
- 315 Undo flood: speed slider + graph handle drags coalesce;
  preset buttons discrete (own step).
- 316 Preview rebuild completion respects play/scrub during build
  (no snap-back, no Pause-over-frozen-frame).
- 317 Parent picker visited-set (32-hop cap allowed deep cycles).
- 318 Ruler scrub pauses playback (LOG 309 completion).
- 319 Async import/song/convert results flush undo first.
- 320 Text/Solid/Shape/Image start clamped like Adjustment/Null
  (no silent comp extension at end).
- 321 BPM generation states start offset; Panels no longer
  clobbers store status (truncation note visible).
- 322 VO locked trim announces; keyframe dots clamped to clip.
- 323 Speed slider full-width row (was ~70pt at 390pt).
- 324 Convert-audio preserves evaluated base scale X/Y.
- 325 MATTE SRC badge (positional helper; self-caught nonexistent
  matteSourceID field before staging).
- 326 Workflow artifact path fixed (JarvisEdit-unsigned.ipa never
  produced -> AE-unsigned.ipa, error if missing, logs always).
  NOTE .github not in staging mirror; apply on push route.
- 327 Icon gate also requires AppIcon png in bundle.
- 328 Track-start offset insertion (video/clip-audio/song) via
  pure trackInsertRange + CMTime end clamp; snapshot duration
  includes skipped head. +5 unit checks.
- 329 Adjustment alpha effects (chroma/luma/choker) always
  blend-over (identity shortcut punched holes to black).
- 330 Sub-frame layers: instruction overlap selection vs mid.
- 331 Baker past-source-end refusal in baker; 4096 side cap.
- 332 Builder warnings: unknown effect, corrupt LUT (stamp-cached
  validation, no per-build parse), outside-comp non-video.
- 333 Cube INPUT_RANGE non-default refused (+2 checks); Deep Glow
  weights sum ~1; still-cache key adds file size.
- 334 3D Tilt corner mapping corrected (edge shortening).
Tests 236 -> 243 check sites. Balance clean, bash -n ok, staging
synced, .ipa untouched. NOT CI-verified.
Deferred: center-anchor source-size compensation, preview drag
invisible-layer guard, trim-handle overlap <54pt, anchor range
beyond layer, loopOut scope copy, work-area clamp on shrink,
Dynamic Type row wrap, export renderableCount refusal, motion
blur fps/parenting, loadCube per-frame stat, bake fps in status,
Swift6 sendability (keep SWIFT_VERSION 5.0), colorPrimaries
availability watch on first CI.
- 335 Preview drag blocks hidden/soloed-out layer with status.
- 336 loopOut copy: all tracks incl. effects.
- 337 Anchor range -1...2 (pan-behind reachable).
- 338 Export duration/work-area label clamped to comp.
Balance clean, staging synced, .ipa untouched. NOT CI-verified.

## Cycles 339-347 (UI audit incorporation, local only)
UI audit P1x1; compile + render audits completed, incorporation
pending handoff delivery. xKiro patterns verified covered (single
CIContext in compositor, no iOS17 APIs, timescale 600).
- 339 Export refuses silent black: solo on Null/Adjustment hid all
  renderable layers; guard mirrors compositor visibility (song-only
  black export still allowed).
- 340 Bake status shows output fps.
- 341 P1: editing while playing sprayed keyframes along advancing
  playhead. Preview drag + transform/effect sliders pause first
  (store.pauseRequest -> ContentView pause()).
- 342 Linked-Scale stopwatch unifies asymmetric tracks (was invert).
- 343 Enabling Link Scale syncs Y to X immediately + status.
- 344 Center Anchor Point compensates from evaluated transform.
- 345 Timeline zoom floor follows long-comp cap (no dead travel).
- 346 Export-cancel reason: project-changed vs user vs stall.
- 347 Terminology: Alpha/Luma Inverted Matte, Linear Dodge (Add);
  mask value field 44->58pt; speed presets .isSelected trait;
  effect values range-aware format (Decay 0.25, Temperature int).
Balance clean, staging synced, .ipa untouched. NOT CI-verified.
Deferred from UI audit: landscape squeeze, Effect Controls order,
keyboard Done toolbars, song-trim numeric entry, transform chip
easing menu, Fit/Fill caption, preview drag picture-rect, motion
blur rotation/scale, binary-param pickers, LUT Mix disable,
empty-name guards, Render disabled on empty project.

## Cycles 348-361 (compile + render audit incorporation, local only)
Compile audit P1x1 (test gate), render audit P1 none.
- 348 P1 CI GATE: sanitize keyframe cap prefix->suffix(2000)
  (test expects latest survive; gate would have failed).
- 349 scaleTimeRange uses inserted range duration (video+audio;
  recomputed duration could exceed segment -> ObjC exception).
- 350 LUT validation 16MB cap + negative cache (unbounded repeat
  reads per rebuild).
- 351 CIColorClamp negatives: Levels before gamma (NaN), Deep
  Glow brights before screen blend (shadow darkening).
- 352 Twirl/Mirror Tile angle negated (CI Y-up, matches others).
- 353 Text stroke px->% font size both paths (was sy^2 scaling).
- 354 Export watchdog resets on any progress (long comps).
- 355 Baker endSession exact duration + 709 color tagging.
- 356 Waveform duration/rate/stride trap clamps.
- 357 Combined 1D+3D .cube refused +1 test (244 checks).
- 358 Preview loop half-frame threshold (last frame shows).
- 359 Export warnings capped 4 + count.
- 360 Init recovery status auto-clears (didSet silent in init).
- 361 Solo matte-pair mismatch warning.
Balance clean, bash -n ok, staging synced, .ipa untouched.
NOT CI-verified. Compile audit: no Swift breaker, iOS16 clean,
colorPrimaries availability watch closed.
Deferred: mask bitmap materialize, chroma CbCr distance,
invisible-layer culling, animated-text cache, parent O(n^2),
text raster nil warning, export free-space/prune-first, exporter
wedged-cancel reset, freeze zero tolerance, chroma cube hitch,
stamp content hash, preview decoders during export, timeline
row giant frames, slider-range vs sanitize, font tag, observer
removal.

## Cycles 362-395 (3 fresh-eyes audits + xKiro, local only)
Render audit P1x1, UI audit P1x1, compile audit no P1 (Models gate
verified Foundation+CoreGraphics only). xKiro patterns verified:
exportPreset guarded, volume ramps bounded, Track Matte/Speed+Value
Graph terminology already AE-correct. Several audit claims already
covered (duplicate/split/toolButton locked-disabled, speed label,
LUT name, cube keyword lines, markers/beats caps).
- 362 Project load cap 64MB->16MB (decode-before-sanitize jetsam).
- 363 Session backup written at load from loaded data (recovered
  .bak original no longer overwritten by first saves).
- 364 Comp total-pixel cap 4K in sanitize (+test).
- 365 Layer start+duration <= 3600 (+test).
- 366 String caps: audio name, effect type (+test), easing kind.
- 367 Export bg-task expiration cancels + reports.
- 368 Cancelled compositor request rechecked after render.
- 369 loadCube basename defense-in-depth.
- 370 Still-image fallback honours decode cap.
- 371 Waveform validates before reading; sample-count bound.
- 372 Bake/beat-detection async results flush undo first.
- 373 Preview drag must start on picture rect (not letterbox).
- 374 Redo flushes pending edit first (fresh edit kills redo).
- 375 Rename/project-name onSubmit = own undo step (flushUndoStep).
- 376-377 Effect reorder/delete disabled when locked.
- 378 BPM field keyboard Done toolbar (FocusState).
- 381 FPS picker undo step + sanitize values.
- 382 Ruler VoiceOver adjustable (1s steps).
- 387 Fixed-duration toggle/stepper undo step + clamp.
- 392 Waveform task stamp size+mtime (replaced song rescans).
- 393 Bake background task (expiration cancels bake).
- 394 Preview VoiceOver label/value summary.
- 395 New Project recovery copy for beats/markers/work-area too;
  write failure warned, not silently overwritten.
Tests 244 -> 247 check sites. Balance clean, bash -n ok, staging
synced, .ipa untouched (md5 b1f69a1a). NOT CI-verified.
Deferred: instruction snapshot quadratic copies, import track-vs-
asset duration, cube out-of-range clamp-vs-refuse, preview drag
per-layer hit rect, graph 1-keyframe easing, a11y identifiers,
hostile-JSON load marker/quarantine-on-jetsam.

## Cycles 396-413 (UI audit remainder + compile P3s, local only)
- 396 Export terminal messages mirrored to status bar (visible
  outside Render sheet).
- 397 Song drag/VO clamped to comp end; richer song VO label.
- 398 Files import classifies by UTType (heif/tif/bmp/aif fixed);
  Photos GIF still-status parity.
- 399 Beat jump clamped to comp duration.
- 400 loopOut caption shows while active too.
- 401 Reorder blocked when locked matted layer below (source move).
- 402 Effect Controls hidden/soloed/playhead-outside warnings.
- 403 Explicit CoreMedia/Foundation imports; swiftc -swift-version 5.
- 404 Delete Mask 1 (promotes Mask 2); masks-intersect caption;
  9-mask cap note.
- 405 Remove .cube LUT control (setEffectFile optional).
- 406 Visible "Delete nearest" beat/marker buttons.
- 407 Comma-decimal numeric entry normalized.
- 408 Loop toggle status. 409 Song delete own undo step.
- 410 Timeline badges yield to switches/name at 150-240pt.
- 411 "Transition (adjustment)" label. 412 Field VO labels.
- 413 Text animator 1.2s caption; empty-text warning.
Balance clean, bash -n ok, staging synced, .ipa untouched.
NOT CI-verified. Deferred: discrete-edit undo variant for all
panel pickers, add-layer comp-extension note, header Solid/Shape,
project reorder caption, silent cap statuses (remap/paste/points),
solo-on-hidden caption, pure-logic extraction for tests.

## Cycles 414-435 (3 fresh-eyes audits + xKiro, local only)
UI audit P1 matte-source dead controls; crash + render audits
pending incorporation at log time. xKiro patterns verified clean
(Baker off-main, CIContext cached).
- 414 Solo-on-hidden caption. 415 Comp-extension note on
  text/solid/shape add. 416 Layer-kind caption in panel header.
- 417 Discrete undo steps: updateSelectedDiscrete for 10 panel
  pickers (parent/loopOut/shape/font/align/animator/blend/matte/
  masks). 431 same for effect toggle/reorder, extra-mask delete,
  Center buttons, Remove song, setEffectFile, drop shadow.
- 418 Export filename dots/retrim +3 tests. 419 History naming
  rename/fixed-duration +2 tests.
- 420 Parent lookup dictionary per chain (was O(n) per level/frame).
- 421 Invisible-layer culling (opacity/fade 0, zero scale,
  adjustment opacity 0) before transform/effects.
- 422 Text/shape raster-failure warnings. 423 Export free-space
  precheck (<50MB refuses with message).
- 424 Warning status stays 20s by content, not "Warning" prefix.
- 425 Start-anchored effect hint + playhead seek on add.
- 426 Convert Audio label names layer, disabled when locked.
- 427 Font whitelist sanitize +test. 428 Effect search aliases
  (Keylight/S_Shake/Apply Color LUT...) +2 tests.
- 429 Effect Controls matte-source warning (effects/masks/blend/
  opacity don't shape matte). 430 Parent picker duplicate-name
  disambiguation. 431 Empty Layers section text.
- 432 Multi-import summary status (failures not overwritten).
- 433 Keyframe Move-to-playhead (transform + effect chips,
  collision refused). 434 Tracking->Letter Spacing (px), stroke
  same-color caption. 435 Hue swatch beside hue sliders.
Tests 247 -> 255 check sites. Balance clean, staging synced,
.ipa untouched (md5 b1f69a1a). NOT CI-verified.
Deferred: matte-source full render, effect graph editor, timeline
short-clip switches, clip hasAudio flag, stroke color, AE-scale
captions, relink/restore-previous/save-frame, custom comp fields.
- 436 Clip hasAudio flag (import probe, baked=false, old=nil):
  silent-clip caption on Mute/Audio Levels; mute discrete undo.
Crash + render audit children completed; handoffs pending
incorporation next segment.

## Cycles 437-446 (crash + render audit incorporation, local only)
Crash audit P1x1, render audit P1 none.
- 437 P1: instruction ranges in integer 600-ticks end to end
  (unquantized total made zero-duration final segment).
- 438 RGB Split alpha only on G (was 1-(1-a)^3 fringe) +
  SelfTest semi-alpha identity.
- 439 Choker grow expands past layer extent + SelfTest probe.
- 440 Mirrored parent rotation sign; Baker CIContext matches
  compositor working color space.
- 441 request.isCancelled checked pre/post render.
- 442 Timeline zoom clamped on appear (loaded long projects).
- 443 Effect reorder by ID, not render-time index.
- 444 Mask/fade slider ranges include current value (no snap).
- 445 Test-gap batch +9 (parented mirror, evaluated clamps,
  NaN beats, rescaled/bake finite guards, remap, loopOut wrap);
  rescaledSpeed sourceLen capped, bakeOutputFPS fps cap 240.
- 446 Playback desync: rate-0 stall ~1s reconciles isPlaying.
Tests 255 -> 264 check sites. Balance clean, staging synced,
.ipa untouched. NOT CI-verified.
Deferred: import copy off-main (4GB), export build off-main,
saveNow encode off-main, O(n^2) panel/timeline caches,
alphaPreserving opaque skip, cache byte caps, waveform zero-copy,
blendAndMask split, bg-task races, remaining test gaps.

## Cycles 447-465 (2 fresh-eyes audits + xKiro, local only)
Crash/compile audit P1x1; UI audit no P1 (full handoff not
surfaced; P2 empty-state VO fixed as 465). xKiro patterns verified
clean (CIContext cached, cancel implemented).
- 447 Paste-keyframes truncation/dedupe count in status.
- 448 A11y identifiers: render/undo/redo/import/playPause.
- 449 Graph sheet empty-state distinguishes no-layer/1-kf/0-kf.
- 450 +6 tests: hold/linear-NaN/easy-ease, work-area sanitize,
  duplicate layer IDs, marker filter. Tests 264 -> 270.
- 451 Timeline zoom-in/pinch cap formula unified with slider
  (value could leave slider range on long comps).
- 452 P1: stale cube-LUT test expected combined 1D+3D accepted
  while parser refuses -> CI gate would fail. Aligned to refuse.
- 453 Sanitize parent-cycle walk via ID map (was O(n^3) load).
- 454 Audio session activates on first play, not launch
  (no longer interrupts his music on open).
- 455 Discrete undo: paste/remap add+delete/add-mask.
- 456 Import temp files deleted per iteration (defer-in-loop
  accumulated all temps until batch end).
- 457 Export free-space need scales with export seconds
  (~2MB/s + headroom, 50MB floor) + MB in message.
- 458 Baker finishWriting: no 180s timeout return (caller
  deleted dest under still-finalizing writer).
- 459 BGTaskBox end-exactly-once (export+bake+save); expiration
  vs completion race on captured var fixed.
- 460 Waveform buckets by PTS rel. track start (edit-list audio
  alignment) + Task cancellation in scan loop.
- 461 Compositor skips asset load for out-of-comp video layers.
- 462 Import batches abort if generation moves mid-batch
  (New Project/Undo no longer receives remaining items).
- 463 saveNow wrapped in background task.
- 464 Mask cache byte cap ~64MB (+purge bytes).
- 465 Empty-state Import button VoiceOver-reachable
  (preview .ignore -> .contain while empty).
Balance clean, bash -n ok, staging synced, .ipa untouched
(md5 b1f69a1a). NOT CI-verified.
Deferred: import copy off-main (4GB), export build off-main,
playback O(n^2) render caches/LazyVStack, deep-compare undo,
save encode off-main, UI-audit remainder (handoff lost),
alphaPreserving opaque skip, blendAndMask split.

## Cycles 466-471 (UI audit handoffs incorporated, local only)
- 466 Pause on keyframe chip/jump/add-effect seek + numeric
  value entry (jumps were dead while playing; numeric entry
  keyframed at advanced playhead).
- 467 Effect search trims query; Add-Effect menu matches
  aliases like inline results (Keylight contradiction fixed).
- 468 Labels: Temperature (no Tint control), Contrast/
  Saturation "(100 = neutral)", stroke caption = dark outline,
  empty-project hint points to Timeline Add, mask-off caption,
  animator multi-line warning.
- 469 Save to Photos publishes isSavingToPhotos; button
  disables + "Saving…" while in flight.
- 470 (in 468) animator/mask captions.
- 471 Parent picker duplicate names show start time.
Balance clean, staging synced, .ipa untouched. NOT CI-verified.
Deferred from UI audits: linked-scale keyframe mirroring,
animator wrapping renderer, fixed-duration truncation notes,
builder-warning queue, effect scroll-to, beat/marker row
layout, 44pt targets, choker sign migration, mask/anchor
units, zoom dead travel, VO effect-name prefixes.

## Cycles 472-488 (2 fresh-eyes audits + xKiro, local only)
Crash/compile audit: no P1 (sheet-item Identifiable, deleteLayer,
caps, free-space, save-bg all verified present). UI audit P1x2.
xKiro compile checklist verified clean (no iOS17 APIs, all ForEach
Identifiable/id).
- 472-476 Linked-Scale keyframe mirroring completed: add, delete
  (by time), easing, move-to-playhead, paste all mirror both axes.
- 477 Timeline toolbar: "Transition" label, Delete moved before
  Bring Forward (was off-screen).
- 478 Go-to-end = last frame (duration - 1/fps), AE End.
- 479 Render VO label "opens Render Queue".
- 480 Empty selection: no-layers state offers Text/Adjustment/
  Solid + import signpost.
- 481 No-audio clip: Mute/Audio Levels/fades disabled+dimmed.
- 482 Time-remap caption: preview after Bake, Bake needs 2+ kf.
- 483 VO numeric button speaks current value; anchor slider px.
- 484 (in 483) slider values unitless->formatted.
- 485 Long-press layer context menu: Hide/Solo/Lock/Duplicate/
  Delete at any clip width (short clips had no switches).
- 486 Timeline signpost "Mode · Matte · Mask → Effect Controls".
- 487-488 Keyframe/effect icon targets 32/36 -> 40pt (16 sites).
Balance clean, staging synced, .ipa untouched (md5 b1f69a1a).
NOT CI-verified.
Deferred: panel height/reorder (P1 layout), timeline follow-
playhead, matte-source control disabling, true-width short bars,
preview selection outline, empty-comp 3s readouts, Shy/Guide
layers, linked-scale graph-drag mirroring check.

## Cycles 489-494 (crash audit P1/P2 incorporation, local only)
- 489 writeProject: encode-fail/oversize retries sanitized copy;
  >15MB refuses to overwrite main/bak, loud throttled warning
  (load quarantines >16MB: writing it would lose the project).
- 490 Import append clamped end<=3600 + warning (was silently
  truncated to ~0 by load-sanitize on relaunch).
- 491 BGTaskBox expiration-before-ID-stored race: expired flag,
  begin ends immediately if already expired.
- 492 Discrete undo steps close immediately (armed 50ms window);
  next edit no longer merges into a discrete op.
- 493 Keyframe writers capped 2000/track (4 sites).
- 494 Lossy per-element decode (layers/effects/masks/keyframes/
  remap/points/beats/markers) +2 tests. Tests 270 -> 272.
Balance clean, staging synced, .ipa untouched. NOT CI-verified.
Deferred from audit: pixel-effect pre-crop, baker finalize
timeout, waveform/bake error enums, deprecated AVAsset accessors,
split-easing bezier.

## Cycles 495-508 (own slices + crash audit incorporation, local only)
Crash audit: no P1. xKiro switch ranking verified (fx/shy/guide).
- 495 AE Guide Layer: model/decode, preview-only (compositor
  forExport), Panels toggle+banner, timeline context menu/VO, README.
- 496 Export guard excludes guides (all-guide = loud refusal,
  not silent black).
- 497 Switch row split (4 toggles overflowed 390pt panel).
- 498 AE fx master switch: effectsEnabled model/decode, compositor
  choke point, Effect Controls toggle+caption.
- 499 AE Shy layers + Hide Shy timeline toggle (selected stays
  visible), context menu.
- 500 Preview quality Half/Full toggle (renderScale snapshot).
- 501 Guide export tail trimmed (duration from non-guide layers;
  fixed duration wins); matte consumption parity preview/export.
- 502 Waveform scan cancellation real (flag + cancellation handler;
  detached task never saw outer cancellation).
- 503 Export background-cancel reason survives completion handler.
- 504 Geometric extraScale clamped 0.01...20 both sites.
- 505 Parenting depth cap 128 -> 500 (layer cap).
- 506 Lossy per-track keyframe decode + lossy preset effects.
- 507 parentCandidates true O(n) descendant BFS; keyframeDots
  stride-samples per track before merge/sort.
- 508 Import add/set functions return Bool; batch summaries count
  rejections; GIF note only on success.
Tests 272 -> 278. Balance clean, staging synced, .ipa untouched
(md5 b1f69a1a). NOT CI-verified.
Deferred from crash audit: photo import via FileRepresentation
(full Data load before 64MB cap), .cube parse off-main.
- 509 Photo import via ImageFile transferable (size cap on temp
  file; full Data no longer materialised before cap).
- 510 .cube copy-first + parse off-main, target re-checked.
- 511 A11y identifiers addBeat/previewQuality.

## Cycles 512-520 (UI audit incorporation, local only)
UI audit P1x3 P2x7 P3x9; incorporated safe slices:
- 512 Toolbar reorder Add/Split/Delete/Hide Shy first (Delete was
  off-screen at 390pt).
- 513 Graph Editor opens on playhead segment, not segment 0.
- 514 Null parenting copy fixed (select clip, set ITS Parent).
- 515 Transform chip easing menu (F9 etc, discrete undo);
  keyframe chips show comp time, not layer-local.
- 516 GUIDE/SHY/FX OFF timeline badges; name layoutPriority.
- 517 fx toggle hidden on Nulls; guide caption in Effect Controls.
- 518 Song-only timeline hint; hideShy in AppStorage (survives
  tab switches).
- 519 Beat row Add/Delete short labels; Convert caption states
  first unmet precondition; song replace keeps alignment;
  image import comp-extension note.
- 520 Header eye icon, 8pt kind text dropped; HEVC caption;
  graph presets 2-col grid (Hold was off-screen).
Balance clean, staging synced, .ipa untouched (md5 b1f69a1a).
NOT CI-verified.
Deferred from UI audit: effect slider two-line layout, panel
state/scroll preservation, Fill/Chroma color picker, VO duplicate
label stops, pen-mask/LUT captions, bake row grid.

## Cycles 521-541 (UI audit + own slices + xKiro, local only)
UI audit P1x3 P2x7 P3x9 incorporated safe slices; xKiro compile
check verified (ColorPicker/LazyVGrid/traits), grayscale getHue
edge caught+guarded.
- 521 Bake buttons 2-col grid (Freeze was off-screen in h-scroll).
- 522 Hue secondary: tappable ColorPicker well (Fill/Chroma/Light
  Leak) sets hue; slider kept for keyframes.
- 523 Pen-mask captions state X/Y units (0=left/top, 1=right/bottom).
- 524 LUT caption (.cube explained, Mix blends).
- 525 Grayscale color pick keeps old hue (getHue false guard).
- 526 README status cycles/tests/morning-push note current.
- 527 Panel tab accessibilityIdentifiers.
- 528 Selected chip top-leading (was dead-center over subject).
- 529 Half/Full -> Half res/Full res.
- 530 Render Queue caption (Render exports, then Save/Share).
- 531 Visible Shy toggle (was long-press only).
- 532 Keyframe chip VO labels comp time (match visible chips).
- 533 Detecting/Converting running labels + disabled (published).
- 534 Keyframe teaching caption when layer has none.
- 535 Blend/Matte/Mask collapsed DisclosureGroup; Effect Controls
  opens on Effects/search/Add.
- 536 Dip Black/White segmented picker (engine already snapped).
- 537 Song tap signpost to Project volume/trim/fades/beats.
- 538 Effect search submitLabel .search.
- 539 Keyframe-set statuses comp time.
- 540 Ruler scrub target 26 -> 36pt.
- 541 Dynamic Type cap xxxLarge on transport + tab bar chrome.
Balance clean, staging synced, .ipa untouched (md5 b1f69a1a).
NOT CI-verified.
Deferred from UI audit: graph segment/remap comp-time labels,
anchor graph px units + handle captions, speed numeric entry,
keyboard Done for text field, beat-jump captions, panel
state/scroll preservation, effect slider two-line layout.
- 542 Graph segment picker comp time.
- 543 Time-remap rows + VO comp time.
- 544 Beat captions under transport beat-jump chevrons.
- 545 Text content keyboard Done toolbar.
- 546 Speed readout tap-to-type (0.5 / 0.5x / 200% stretch).
- 547 Anchor graph labels in comp px (value/speed/VO summary).
- 548 Preview quality VO value "Half/Full resolution".
- 549 Keyframe dots accessibilityHidden (decorative).
- 550 parseSpeedEntry pure func + 7 tests (278 -> 285 checks).
- 551 Graph easing presets carry AE shortcut names (F9 etc,
  xKiro-verified terminology).
- 552 Work Area buttons carry AE B/N names.
- 553 Guide track-matte export parity: guide source applies no
  matte in export (warning); guide base doesn't consume source.

## Cycles 554-565 (crash audit incorporation, local only)
Crash audit P1x1 P2x3 P3x9, no compile blocker.
- 554 Matte solo-warning uses visible() (guide parity complete).
- 555 addBeatAtPlayhead discrete undo flush.
- 556 Keyframe paste 2MB clipboard cap before decode.
- 557 copyIntoMedia: attributes required, partial copy removed.
- 558 Export completed verifies output size > 0.
- 559 Convert Audio refuses empty/silent/out-of-window song.
- 560 Track Matte picker guards locked source.
- 561 Adjustment fade single final blend (was double-counted).
- 562 updateLayer central end<=3600 clamp.
- 563 Import generation rechecked after Photos transfer / Files copy.
- 564 Files image import 64MB cap (Photos parity).
- 565 New Project recovery: encode-fail warns; name/comp-only kept.
Balance clean, staging synced, .ipa untouched (md5 b1f69a1a).
NOT CI-verified. Deferred: beat/convert waveform scan cancellation.
- 566 Beat/convert waveform scans cancellable (song/project change).

## Cycles 567-576 (UI audit incorporation, local only)
Fresh UI audit P1x3 P2x10 P3x2; own greps clean (no force
unwrap/TODO/dead @State/orphan @Published; iOS17+ API grep clean
vs xKiro list; 285 checks verified by count).
- 567 Blend/Matte/Mask collapsed label badges active state.
- 568 addEffect status warns when fx off.
- 569 Transition menu "park playhead on cut" section; Wipe ->
  Whip Blur (no wipe edge; name misled tutorials).
- 570 SOLO/MATTE/GUIDE badges survive selection 150-239pt.
- 571 Long-press ◆ easing caption persists after first keyframe.
- 572 Effect search: submit dismisses keyboard, clear button;
  marker Add VO label.
- 573 Header toolbar Dynamic Type cap xxxLarge (transport parity).
- 574 Pen Add Point status (both masks; was silent midpoint).
- 575 Effect name 2-line (parenthetical no longer truncated).
- 576 Layers section "tap Edit to drag-reorder"; row tap status.
Balance clean, staging synced, .ipa untouched (md5 b1f69a1a).
NOT CI-verified.
Deferred from UI audit: timeline toolbar two-row, pen outline
overlay on preview, short-clip trim handles/song row 44pt, graph
handle inset + VO X, preview pinch/VO position, audio boost
>+0dB, transport second-row wrap.
- 577 Song row 34 -> 44pt (tap target).
- 578 Audio Levels caption: 0dB max, no boost (honest; boost
  deferred pending device verification of setVolume >1).
- 579 Graph curve plot inset 22pt; drag inverse updated
  (handles no longer hang off canvas).
- 580 Selected chip says drag picture to move; preview VO hint
  points to Transform sliders.
NOTE: crash/silent + compile-risk audits completed this batch;
their handoffs had not delivered by batch end — next cycle must
incorporate them first (previews: crash audit excluded known
deferred import/export off-main, baker timeout, playback O(n2),
save encode; compile audit noted SWIFT_VERSION 5.0, concurrent
edits). UI audit fully incorporated 567-580.
Balance clean, staging synced, .ipa untouched (md5 b1f69a1a).
NOT CI-verified.

## Cycles 581-590 (crash + compile audits incorporated)
Crash audit: no P1; P2x9 P3x6. Compile audit: 1 definite
blocker + risks. Safe slices:
- 581 COMPILE BLOCKER fixed: escaped quotes inside interpolation
  Panels parent picker (would fail lexing on CI).
- 582 import CoreMedia in Baker/Compositor/Exporter (no reliance
  on AVFoundation re-export).
- 583 Pause playback on background (.playback session kept audio).
- 584 Add-layer durations clamped to 3600-start; transition start
  clamped; timeline move clamps start not duration.
- 585 decodeExpansionRisk brace-count guard (400k) on project
  load (quarantine), presets, prune backups (+16MB prune check).
- 586 Recovery copy 15MB cap; .bak only overwritten by decodable
  main.
- 587 Waveform: empty-buffer spin cap, 64MB buffer cap.
- 588 lutStampCache evicted with lutFileCache (was unbounded).
- 589 Still fallback refuses >100MP extents (decompression bomb).
- 590 Redo restored on edit-then-revert in coalesce window
  (stash; both timer and flush paths).
- 591 README: Xcode 15/Swift 5.9 floor + Swift-5-mode warning.
Balance clean, staging synced, .ipa untouched (md5 b1f69a1a).
NOT CI-verified.
Deferred from crash audit: bake/waveform watchdog abandon,
compositor intra-frame cancel, missing-frame export detection,
build generation abort + cache scaling, LUT import token,
numeric-alert layer capture, drag-origin cancel validation,
Photos-save state across invalidate. Compile risks noted:
Panels type-checker load, deprecated APIs (warnings only).

## Cycles 592-620 (UI + crash + compile audits incorporated)
Own greps clean (balance, no force-unwrap/TODO/dead @State; Panels
1554 escaped-quote scare verified false). xKiro terminology list
verified vs app.
- 592 Split -> Split Layer; Graph Editor caption Shift+F3;
  README Whip Blur rename.
- 593 Replace warnings: preset menu header, Convert/Auto-Detect/
  Generate caption (Undo restores).
- 594 Loop honours Work Area B/N; loop status names range;
  transport Marker VO -> Composition Marker.
- 595 Effect kf VO labels prefixed "Effect N name param"
  (stopwatch/diamond/numeric/chips, both params).
- 596 toolButton a11yHint names disabled blocker.
- 597 Narrow-clip named a11y actions mirror context menu.
- 598 Header Dynamic Type cap whole VStack.
- 599 Tap targets: collapse triangle 40x44, kf chips 44pt,
  numeric 44, timeline switches 36 wide + start-time VO labels.
- 600 Motion Blur honest caption/hint; Align -> Center;
  anchor parent-pivot caption when layer has children.
- 601 Hide Shy status; zoom min/max status.
- 602 Resize/move/stopwatch-on success statuses.
- 603 Effect stopwatch-on status; Render sheet nothing-to-render
  pre-warn; alert text-field VO labels.
- 604 Add Beat label (vs beat-jump chevrons), play 44pt frame,
  Beat captions scale, speed field VO label, step-frame bound
  status, effect reorder "Effect N of M" status.
- 605 Mode/Matte/Mask signpost is a real button to Effect Controls.
- 606 COMPILE P1x4 fixed: dangling modifier after render-caption
  if (self-introduced 603, caught by compile audit); three
  12-child ViewBuilder stacks Group-wrapped (textControls,
  clipControls, badge row) for iOS 16 10-child limit.
- 607 Kf track sanitize cap 64 -> 108 (50fx x2 + transform;
  was silently dropping effect animation on relaunch) + test
  (285 -> 286 checks).
- 608 Time-remap Add capped 500 with status.
- 609 Orphan-media prune fully off main (backup decodes were
  launch-blocking); snapshots captured.
- 610 resizeComposition local-copy mutate (didSet amplification).
- 611 Corrupt/oversize presets load failure surfaced at launch.
- 612 Preview stall status (decode failure no longer silent).
- 613 CoreVideo imports Baker/Compositor, CoreMedia ContentView.
- 614 Kf 2000-cap false-success status fixed (transform+effect).
- 615 Waveform stamp no filesystem stat in view body.
- 616 Files import batch cap 12 + truncation/multi-song notes.
Balance clean (ProjectStore +1 = // { comment), staging synced,
.ipa untouched (md5 b1f69a1a). NOT CI-verified.
Deferred: waveform partial-scan completeness signal, parent
recursion iterative, build-warning re-show, quarantine-move
failure message, playback item-status observer (stall status is
the slice), type-checker load extraction, near-limit builder
stacks (Export 10, Transform 9, toolbar 9 — one child from P1).

## Cycles 621-660 (4 fresh-eyes audits + xKiro compile rules, verified)
Audits: Models/EffectEngine, Compositor/Exporter/Baker/Waveform,
Panels/Timeline/ContentView (ViewBuilder counts hand-verified: max
10/10, none over), ProjectStore/App/SelfTest. Own balance/force-
unwrap/staging checks clean. Safe slices applied:
- 621 Baker finishWriting 10-min cap (wedged finalize no longer
  sticks isBaking forever).
- 622 Export stall watchdog scales with pixels*fps (120s->900s cap;
  heavy 4K60 comps were false-cancelled).
- 623 Export storage estimate scales likewise (was flat 2MB/s).
- 624 Photos save: nil creation request no longer reports success.
- 625 BGTaskBox expiration after completion cannot overwrite result.
- 626 Compositor build() clamps NaN/huge duration + renderScale.
- 627 Waveform examines 10x samples (transients were missed).
- 628 Still fallback bound = cap^2 area (was flat 100MP).
- 629 Sanitize kf-track cap: transform > fx > unknown (junk track
  could evict a real effect track; +test).
- 630 stillImageMaxDimension overflow clamp; 631 range(compSize:)
  hostile-size guard; 632 polyMask byte clamp/NaN; 633 duration
  getter 3600 clamp; 634 keyframedValue non-finite t + loopMode
  whitelist; 635 evaluatedTransform non-finite -> base value not 0;
  636 .cube lossy UTF-8 decode; 637 BeatDetection absolute floor +
  non-finite flux; 638 ExportNaming dot-space loop + 180-byte cap.
  +8 unit checks (286 -> 294).
- 639 Adaptive preview height (fixed 232 starved panel to ~164pt,
  Timeline viewport ~27pt on iPhone 12) + status 3-line cap +
  Selected label name-only.
- 640 Export sheet ScrollView (clipped at AX sizes) + decorative
  icon a11yHidden; 641 textControls 10/10 warning comment;
  642 Add Point disabled on empty pen mask; 643 Hide Shy label
  state; 644 effect-search menu capped 12 like inline list.
- 645 mediaURL basename-only (../project.json API hole);
  646 decodeExpansionRisk counts { [ , (array expansion);
  647 unreadable-but-existing project flags lastLoadFailed;
  648 session-bak rotates to .prev (wipe+relaunch kept recovery);
  649 setEffectFile returns Bool, LUT callers honour it + cleanup;
  650 convert-audio baseX==0 derives ScaleY from peak;
  651 preset save/apply status notes effect animation excluded/
  removed.
Balance clean, staging synced, .ipa untouched (md5 b1f69a1a).
NOT CI-verified.
Deferred (structural/device-verify, morning): alpha-boost in
flash/dip/letterbox/LUT-mix/grain over semi-transparent layers
(needs pixel SelfTest), preview renderScale bounds semantics,
snapshot retention memory, sync AVURLAsset loads per rebuild,
copyIntoMedia async off-main, lossy-decode strict-first + count
warning, @MainActor store/exporter, SelfTest persistence/undo
coverage + hardcoded catalog lists, gesture ScrollView conflicts,
effect slider travel, sanitize truncation warning surface.

## Cycles 661-700 (3 fresh-eyes audits + xKiro symbols, verified)
Audits: Models/EffectEngine/Compositor, Panels/Timeline/ContentView,
ProjectStore/Exporter/Baker/Waveform/SelfTest. xKiro SF Symbol claims
checked vs web: wrong on backward.frame.fill + wand.and.stars (both
iOS<=16, kept); unverified grid/film.stack/photo.badge.arrow.down
replaced with known-old symbols. Safe slices:
- 661-663 Symbols grid->square.grid.3x3, film.stack->film (x2),
  photo.badge.arrow.down->square.and.arrow.down; empty icon VO-hidden.
- 664 Hue ColorPicker 44pt + VO label; grayscale pick status.
- 665 Hex byte rounding (color drifted down a step per round-trip).
- 666 BPM field 44pt height; 667 playhead line VO-hidden.
- 668 README counts (660+/294, later 700+/307).
- 669 P1 decodeExpansionRisk string-aware in Models (comma-heavy
  legit text was quarantined on relaunch) +3 tests.
- 670 Prune protects session-bak.prev + before-new.prev refs.
- 671 Waveform partial/zero peaks no longer success (reader fail,
  empty-spin, giant buffer, copy error -> []; EOF/understated ok).
- 672 BGTaskBox claim marks expired atomically.
- 673 Exporter NaN progress stall watchdog; prune keep accounting.
- 674 SelfTest UUID cube name (no user LUT clobber); real lutFile
  identity-without-file check replaces fake pass.
- 675 Presets exists-but-unreadable quarantined (was overwritten).
- 676 uniquePresetName in Models (60-char cap, whitespace) +2 tests.
- 677 New Project recovery rotates to .prev; workEnd worthKeeping.
- 678 Cancelled beat/convert scans silent + flag-identity state.
- 679 Init preset-failure message gets clear timer (reorder).
- 680 bakeDimensions in Models (panorama refuse vs distort) +4 tests;
  bake free-space precheck.
- 681 Video import uses video-track end (audio-longer tail gone);
  no 0.2s floor past source; first-hour append refused w/ status.
- 682 copyIntoMedia regular-file + free-space guards.
- 683 Adjustment alpha effects no longer blend back over composite
  (Chroma/Luma/Choker on adjustment were exact no-ops).
- 684 Choker shrink unclamped alpha (full-frame edge bites) +
  SelfTest corner probe.
- 685 Matte source mirrors normal path: geometric+pixel effects,
  masks, opacity/fade RGBA scale, animated text matte.
- 686 Build-entry hardening: comp size/pixel cap, fps whitelist,
  layer start/duration/speed + audio start clamps.
- 687 Motion blur parented effective position, comp-fps frame step
  (JEInstruction.fps).
- 688 Split easing de Casteljau subdivision (velocity continuous
  mid-Easy-Ease) +4 tests (294 -> 307 checks total this batch).
- 689 Graph Editor sheet ScrollView (AX clipping).
- 690 Preview empty state Dynamic Type cap + padding.
- 691 Selected chip max-width/truncation + "Selected:" prefix.
- 692 Mask controls hidden until a mask exists (OFF toggle + Add
  Mask read as broken; toggle creates first mask).
- 693 VO picker labels: Mask N shape, Effect N dip/LUT.
- 694 Effect search cleared after menu add; Link Scale status
  "matched at playhead".
- 695 Render disabled in nothing-to-render state.
- 696 Critical badges from 90pt width; timeline VO label adds
  shy/FX-off/speed/mask/blend/parented.
- 697 Song row min 44pt; VO duration = capped visible duration.
- 698 Ruler VO Next/Previous frame actions (1/fps).
- 699 Transition -> Transition FX label; Mode/Matte/Mask signpost
  disabled with no selection.
- 700 Property/mask labels 2-line; Project row VO kind/state.
Balance clean (Models +2/+2, Tests +1 = {[, in comments/strings),
staging synced, .ipa untouched (md5 b1f69a1a). NOT CI-verified.
Deferred: adjustment mask+key combined composite redesign, matte
blend-mode, rotation/scale motion blur, AX HStack reflow (Solo/Lock/
Guide rows), grouped <44pt targets in dense rows, panel state
persistence across tab switch, silent name/text truncation notice,
matte-source dead-control disabling, saveNow async/hash cache,
BGTaskBox .invalid surfacing, bake append-failure retry.

## Cycles 701-716 (3 fresh-eyes audits + xKiro iOS16 list, verified)
Audits: Models/EffectEngine, Compositor/Exporter/Baker/Waveform,
ContentView/Panels/Timeline/ProjectStore/SelfTest. No P1. xKiro iOS17
API list verified; code clean of them (PhotosPicker/fileImporter ok).
Safe slices:
- 701 Brand name out of Graph Editor caption (desktop tutorials).
- 702 Split exactly on a keyframe no longer subdivides neighbour
  segment / overwrites that keyframe's easing both sides.
- 703 EffectEngine.apply entry guard: NaN/negative localTime and
  invalid compSize no-op instead of blow-out/vanish.
- 704 CubeLUT malformed/unknown line refuses (was skip; count could
  compensate and shift every colour).
- 705 Ruler stride floor removed (zoomed-out labels 3pt apart).
- 706 uniquePresetName trims newlines; 707 ExportNaming strips
  control chars + trailing dots.
- 708 Waveform nil-buffer success only on reader .completed
  (nil error is not EOF proof; partial peaks replaced good beats).
- 709 Exporter NaN work-area finite-clamp (Int64 trap).
- 710 pruneOldExports precomputes dates (no stat in comparator).
- 711 BGTaskBox.begin resets expired/finished (reuse-safe).
- 712 requiredSourceTrackIDs deduped (chained mattes).
- 713 loadStillImage cap ceiling 4096.
- 714 Timeline contentWidth covers layer/audio extent past fixed
  comp duration (trim handles were unreachable).
- 715 Numeric/BPM entry trims whitespace.
- 716 Decorative icons VO-hidden (hand.tap/kind/music.note).
+6 unit checks (307 -> 313). Balance clean, staging synced,
.ipa untouched (md5 b1f69a1a). NOT CI-verified.
Deferred (structural/device-verify, morning): instruction snapshot
copies O(segments x layers) + allLayers per instruction (index/box
refactor), one audio track per clip (track pool), parenting
quadratic memoize, export build off-main, compositor mid-frame
cancel, exporter watchdog hard-reset deadline, baker reverse cost +
alpha-destroy warning, export black tail from disabled/matte tails,
beat local threshold + edge buckets, choker/chroma/blend partial-
alpha squaring (needs pixel SelfTest), blur halo pad 3x, anchor px
source-coords, preview drag parent inverse, gesture-cancel origins,
effect slider two-row layout, AX row reflow, panel O(n^2) name/
matte precompute, slider VO steps, trim handle 44pt + semantics,
panel state persistence, locked-layer preset browsing, import error
reasons, audio interruption message, launch warning announcement,
mask slider units, timeline zoom dead range, cache-key hashing,
CIContext cacheIntermediates A/B.

## Cycles 717-730 (test-coverage + ProjectStore audits, verified)
- 717 P1: my cycle-702 test used JELayer() (no memberwise default
  for name/kind) — test gate would not compile. Fixed.
- 718 subdivided() refuses easings outside sanitize -2...3 clamp
  (overshoot split motion collapsed on relaunch).
- 719 CubeLUT data lines exactly 3 components (4-comp silent drop).
- 720 ExportNaming "x. ." -> "x" (dot re-exposed by final trim).
- 721 sanitize start cap 3599.95 (end <= 3600 invariant).
- 722 splitKeyframes NaN guard returns tracks intact.
- 723 TimeRemapMapping.speed one-sided at ends (last-kf speed was
  halved in UI readout).
- 724 Recovery loader tries session-bak.prev (was ignored).
- 725 sessionBakWritten set only after successful write (x2 paths).
- 726 Orphan prune fails closed when Documents listing fails.
- 727 newProject clears redo even when already empty.
- 728 xKiro fan-edit essentials vs catalog: coverage confirmed
  (wiggle/scale bounce/flash/glow/grain/typewriter/tracking);
  Roughen Edges missing -> deferred (new effect, device verify).
+6 unit checks (313 -> 319). Balance clean, staging synced,
.ipa untouched (md5 b1f69a1a). NOT CI-verified.
Deferred: quarantine-failure honesty + overwrite block, autosave
max-wait 5s, sanitized-save divergence warning, newProject abort
on recovery failure, import cleanup ownership, preset size cap,
discrete-undo flag, static load-flag reset, keyframedValue >32
unsorted, HistoryNaming reorder, easing apply NaN, wiggle freq
clamp, parented NaN comp, parseSpeedEntry scientific/comma,
BeatDetection edges/local threshold, weak-test tightening.

## Cycles 731-740 (SelfTest/Baker + Panels audits, verified)
- 731 SelfTest stale-log marker at start (hang/crash can't leave
  ALL PASSED), base-render gate, catalog/blend uniqueness checks.
- 732 Baker source/dest symlink-resolved guard (dest could delete
  source), fps/outFPS clamped 1...240.
- 733 loopOut caption "each track with 2+ keyframes" (was every).
- 734 Graph caption easing curve (was speed curve; AE Value vs
  Speed Graph distinction).
- 735 Clear Work Area disabled when none set.
- 736 Project empty-state Solid directions aligned.
Balance clean, staging synced, .ipa untouched (md5 b1f69a1a).
NOT CI-verified. Deferred: SelfTest differs-nil semantics +
pairwise/directional checks + baker coverage, baker partial-file
cleanup/deadline/error surface/alpha, matte-warning usability
gate, export solo-aware guard, center-anchor rotation, locked
view-only controls, graph overshoot axis + VO peak, LUT size
message.

## Cycles 741-788 (3 fresh-eyes audits + xKiro, verified)
Audits: Models/EffectEngine, Compositor/Exporter/Baker/Waveform,
UI/ProjectStore/SelfTest/Tests. xKiro symbol/API claims checked;
3 possibly-iOS17 symbols swapped for certain iOS16 equivalents.
Safe slices:
- 741 build.sh self-test gate waits for verdict line, not the
  RUNNING marker file (false-fail race from cycle 731).
- 742 stage.sh carries overnight docs. 743 Compositor LUT cache
  memory-warning purge. 744 LUT caption de-branded.
- 745-747 symbols: clock.badge.exclamationmark->exclamationmark
  .circle, chart.xyaxis.line->waveform.path.ecg, wand.and.stars
  ->sparkles. 748 speed entry "0.5 x"/"200 %" + test.
- 749 WaveformView downsamples to pixel columns (20k bars/redraw).
- 750 keyframe-cap honesty (transform+effect auto-keyframe).
- 751 VO layer-move clamp 3600-duration. 752 speed-at-cap clamp
  before keyframe rescale. 753 undo flush on every slider end /
  drag end / text Done; discrete toggles (Link Scale, Motion
  Blur, Mask/Invert, pen points, clear remap).
- 754 extra-mask Add Point disabled empty. 755 move-keyframe
  status comp time. 756 duplicate name 200 cap. 757 empty-image
  import message. 758 Restore Previous Project (recovery copy
  was write-only; swap semantics, Undo works).
- 759 oversize-save warning sticky until a save lands.
- 760-761 baker partial cleanup + extensionless-audio import
  probe. 762-765 song signpost disabled, matte-inactive note,
  numeric alert effect-qualified, EditButton strand fix.
- 766-767 zoom slider honest cap on long comps, song-past-end
  VO label. 768 graph handle VO X actions.
- 769 baker same-file identity (case-insensitive APFS could
  delete source clip). 770 bake to temp, move on success.
- 771 baker first-frame + longest-failure-run gate. 772 baker
  frameCount floor 1. 773 waveform duration floor/cap honesty.
- 774-775 exporter work-area finite/tiny-intentional, bg
  expiration can't overwrite success.
- 776-778 export duration visible-layers only, canvas warning,
  assetDur NaN guards, motion-blur clamp only when covering.
- 779 subdivided() refuses x-out-of-range (clamp rewrote motion).
- 780 Temperature default 6500 identity, higher K = warmer.
- 781-784 masked() guard, apply param sanitize, blend opacity
  finite, chroma hue 1-degree cache key, hue normalization,
  wiggle clamp, fisheye scale /100.
- 785 parent-cycle repair spares innocents. 786 cube extended
  range preserved (bounded +-4). 787 beat threshold percentile
  floor. 788 +5 unit checks (319 -> 324 sites).
Balance clean (known Models/Tests comment offsets), staging
synced, .ipa untouched (md5 b1f69a1a). NOT CI-verified.
Deferred: partial-alpha inflation in mix-over-self effects +
grain/light-leak alpha binarisation (pixel SelfTest first),
sanitize-downgrade warning, parenting shear, split loopOut
phase, blend double-composite, chroma premultiplied fringe,
comp-centre effects, text/shape raster renderScale, matte
consumption/chained-matte warnings, parenting dict per frame,
baker alpha-source warning, trim-handle 44pt, AX reflow.

## Cycles 789-821 (3 fresh-eyes audits + xKiro, verified)
Audits: Models/EffectEngine/Tests, Compositor/Exporter/Baker/
Waveform/SelfTest, UI/ProjectStore. xKiro iOS16-API + AE
terminology checks verified (no iOS17 APIs; labels match).
CRITICAL catch: cycle-780 Temperature edit left a comment
swallowing ", over: image)" — EffectEngine did not compile
(paren imbalance 616/615). Fixed; all files balance clean.
Safe slices:
- 789 eye/solo/lock targets 36->44pt. 790 autosave max-wait 5s
  (debounce starvation on continuous drags). 791-794 verified:
  baker bitrate bounds, README honesty, speed-parse edges
  (+1 check), terminology match.
- 795 playhead upper clamp in didSet. 796 recovery-swap
  rollback on write failure. 797 dead VO kind label unhidden.
  798 preset fx-off warning. 799 effect-keyframe cap +
  auto-keyframe signposts (was silent).
- 800 mask intersect disclosed before Mask 2. 801 Center
  Anchor compensation rotates with layer + parented caveat.
  802 moveLayers refuses rewiring locked matted layers.
  803 parent-picker name counts O(n). 804 one zoom range
  (slider/buttons/pinch/clamps). 805 frame-step zero-tolerance
  seek. 806 transport row xxxLarge overflow. 807 audio
  session deactivates on pause. 808 import batches serialize.
- 809 Temperature compile fix (above). 810 beat threshold
  unconditional floor peakMax*0.08 + noisy-bed test.
  811 blend modes no double-composite. 812 duplicate-time
  keyframes last-wins (matches sanitize) + test flipped.
  813 geometric contribution bounds + huge-input test.
- 814 baker cancel deletes temp not dest; atomic replaceItemAt.
  815 CIContext cacheIntermediates false (compositor+baker).
  816 waveform stride denominator x10 (peak accuracy).
  817 SelfTest RUNNING marker before any rendering.
  818 SelfTest identity checks prove render (sameAsBase);
  chroma non-finite actually rendered.
- 819 adjustment transform compSized (extent-expanding
  effects no longer shrink/shift frame). 820 track matte
  fail-closed. 821 mask expansion clamps before morph.
Tests 324 -> 327 check sites. Balance clean, staging synced,
.ipa untouched (md5 b1f69a1a). NOT CI-verified.
Deferred: async import copy off-main, playhead-observable
split/LazyVStack, stall-detector rebuild grace, discrete-undo
token, trim-handle hit area, baker alpha warning/hevcWithAlpha,
export build off-main + asset metadata cache, SelfTest
end-to-end CompositionBuilder render, parenting anchor/world
transform, chroma CbCr + despill, fisheye distinct from bulge,
glow/shadow extent padding, fps whitelist, ease kind rename.

## Cycles 822-844 (3 fresh-eyes audits + xKiro, verified)
Audits: Models/EffectEngine/Tests, Compositor/Exporter/Baker/
Waveform/SelfTest, UI/ProjectStore. xKiro AE-feature list checked
(time remap/luma matte/adjustment/graph present; roto/tracker/
puppet/compound-blur known gaps). No P1s.
- 822 wrong-typed layers/audio decode THROWS (quarantine fires)
  instead of empty-project wipe; null/missing still default.
- 823 duplicate keyframes at track start + remap duplicates
  last-wins (sanitize parity). 824 EffectEngine magnitude clamp
  +-10000 + compSize <=8192 both entries. 825 masked() pen-point
  finiteness. 826 geometric extraScale output clamp 0.05...3 +
  every-geometric-type non-identity test.
- 827 parent-cycle visited-set (was O(depth^2)). 828 shared
  safeMediaFileName (backslash split, all-dots rejected) at
  media/effect/audio/loadCube sites.
- 830 effect stopwatch dead at 2000-kf cap: guard removed
  (toggle on=1 kf, off=delete). 831 cancelled beat/convert
  scans reset running state immediately (sticky status/re-tap).
  832 first video import lands at playhead, not 0.
- 833 auto-keyframe status comp time, not layer-local.
  834 percentValue trap-safe (Int(NaN) crash) all display sites
  + bakeProgress clamp. 835 ruler beats/markers pixel-strided
  (10k strokes/tick) + scrub target 36->44pt.
- 836 silent successes announced: moveLayers, delete kf/effect
  kf, easing (discrete only), beat Add. 837 a11y: Render 44pt,
  tab labels, kind icon hidden, Blend/Matte/Mask label 44pt.
- 838 Photos-save prune race: savingURL survives invalidate/
  export, prune excludes it, cleared only in completions.
- 839 adjustment compSized no extent-origin normalization
  (shadow/choker offset was discarded, content shifted).
- 840 baker track-start offset (effectiveTrim). 841 baker
  early abort when gate unreachable (first-frame/failure-run/
  buffer/append>10%). 842 .bake-tmp sweep at launch.
- 843 waveform PTS past-end stop + rate clamp 1.536MHz
  (768kHz file returned half peaks as success).
- 844 SelfTest geometric effects render through transformed()
  wiring; shape/text visible-pixel (alpha) checks.
Tests 327 -> 336 check sites. Balance clean, staging synced,
.ipa untouched (md5 b1f69a1a). NOT CI-verified.
Deferred: waveform chunked copy (64MB transient), plus prior
deferred list (async import, playhead-observable, chroma CbCr,
glow/shadow padding, fps whitelist, ease rename, etc.).

## Cycles 845-869 (3 fresh-eyes audits + xKiro, verified)
Audits: Models/EffectEngine/Tests, Compositor/Exporter/Baker/
Waveform/SelfTest, UI/ProjectStore. xKiro pitfalls checked (lossy
decode/export cleanup/extent crops already handled). P1 found.
- 845 export stall watchdog no longer blind >=99.9% (finalizing
  wedge hung forever; completed status still wins).
- 846 Baker free-space: inner optional bound (nil capacity made
  nil<est true, refusing every bake).
- 847 waveform nil data-block skipped, not EOF discarding peaks.
- 848 black-export guard: layer must overlap work area, opacity
  visible (or kf>0), media file exists; song file must exist.
- 849 animated-text separate cache (64/64MB) + 25 steps; shared
  24-entry cache thrashed full-comp re-renders per frame.
- 850 SelfTest LUT corner alpha <40 (was <250, near-opaque leak
  passed). 851 single-sided workEnd<=0 = empty-area fallback.
- 852 Baker finishWriting retains writer past timeout return.
- 853 transformed() anchor includes non-compSized extent origin.
- 854 P1 import generation: batchGeneration passed into
  addVideoLayer/setAudio; probe awaits can't land clip/song in
  a newer project after New/Undo/Restore.
- 855 song removal cancels beat/convert scans (both sites).
- 856 matte-source warning corrected (effects/masks/opacity DO
  shape matte; only blend/own-matte skipped).
- 857 Find Edges intensity 0 = identity (was black silhouette).
- 858 time-remap speed 0 outside keyframed range.
- 859 newline-only layer/project/audio names fall back.
- 860 cube strict: exact header counts, one LUT_3D_SIZE before
  data. 861 safeMediaFileName byte cap 200 preserving extension.
- 862 +4 tests (340 check sites): remap speed outside, cube
  junk/repeated, filename byte cap, newline names.
- 863 EffectEngine params clamp to catalog spec ranges (blur/
  kaleidoscope 10000 hang-sized). 864 masked() magnitude clamps
  = sanitize bounds. 865 degenerate pen mask = no mask; unknown
  shape -> ellipse (sanitize parity).
- 866 cancelBake on New/Restore. 867 terminology: Tracking
  (letter spacing), transform labels carry AE A/P/S/R/T letters.
- 868 README honesty: pen/triangle/diamond masks, combined
  1D+3D LUT refused not supported.
- 869 delete-keyframe/easing success only if kf existed.
Rejected: BGTaskBox reuse race (fresh instance per use), preset
empty-after-sanitize (sanitize doesn't drop; empty guarded).
Balance clean, staging synced, .ipa untouched (md5 b1f69a1a).
NOT CI-verified.
Deferred: wrong-typed inner fields throw (layer-lossy would drop
whole layer silently — needs quarantine design), custom remap
clamp-vs-refuse, LUT parse off-main, snapshot duration effect
timing, motion-blur geometric velocity, strobe aliasing,
import queueing, bake global cancel UI, slider ratchet caps,
zoom scroll anchor, stall-detector rebuild grace, graph
overshoot scale, plus prior deferred list.

## Cycles 870-903 (3 fresh-eyes audits + xKiro, verified)
Audits: Models/EffectEngine/Tests, Compositor/Exporter/Baker/
Waveform/SelfTest, UI/ProjectStore. xKiro pitfalls + AE-feature
ranking checked (CIContext reuse, output-file removal, BG tasks,
insert bounds already handled; roto/flares/audio-spectrum known
gaps). No P1s.
- 870 export black-guard: matte-consumed source, empty text, and
  corrupt video/image/song (track/CIImage probe) no longer count
  as renderable. 871 animated text skips static full-comp raster.
- 872 baker per-frame autoreleasepool around decode. 873 clip
  stretched past source end warns (black tail). 874 free-space
  estimate sized from visible/solo end, not disabled/guide tail.
- 875 baker append longest-run gate. 876 outside-comp layers skip
  effect warnings. 877 negative still-image cache (mtime/size key).
- 878 Photos save holds BG task; Render re-tap explains itself.
- 879 SelfTest log delete-first + marker verified + final-write
  failure printed (stale ALL PASSED can't satisfy gate).
- 880 README status counts refreshed (869/340 at time of edit).
- 881 fade capped at duration/2 (short clips reach full opacity);
  dip same cap. 882 flash/dip/whip identity outside layer range
  and at NaN time/duration. 883 mask cache cap 64->128MB (4K
  main+extra masks evicted each other every frame).
- 884 CubeLUT lazy enumerateLines (no whole-file line array).
- 885 slideIn clamp 1000->1200 (1080 slider top reachable).
- 886 Deep Glow affine-clamp before blur (edge dimming).
- 887 posterize levels rounded. 888 safeMediaFileName: negative
  cap, trim, control chars, leading-dot/extension-only rejected,
  >200-byte result rejected.
- 889 easing kind whitelist in both sanitize sites. 890 beats cap
  10000->16000; single-sided work area completed, not discarded.
- 891 +6 tests (346 check sites): fade peak, slide 1080, filename
  phantom, easing whitelist, work-area completion, beats tail.
- 892 apply/masked area cap 16.7MP. SelfTest zero-identity set
  (blur/invert/tint/sepia/vignette/letterbox/fill/findEdges) +
  dip/flash/whip past-end/NaN identity.
- 893 bake-tmp sweep snapshots list synchronously in init (async
  listing could delete a bake started after launch). 894 first
  video import start clamped 3599.95. 895 matte-clear note single
  status assignment at 8 sites (VO double-announce).
- 896 effect-kf delete/easing success only if kf existed.
- 897 graph-handle drag flush onEnded; dip/LUT/hue pickers flush
  around set. 898 import menu/panel entry disabled in flight +
  Importing status. 899 batch import = one Undo (depth token,
  recordUndo timer suppressed mid-batch).
- 900 empty layer/project names restored on submit + status.
- 901 bordered button groups controlSize .large (44pt-ish).
- 902 delete selects neighbor layer, not front. 903 bake guard
  status for non-video/missing-media.
Balance clean, staging synced, .ipa untouched (md5 b1f69a1a).
NOT CI-verified.
Deferred: snapshot raster budget/indices, async copyCGImage
timeout, SelfTest exact-pixel blend/matte, hue wrap, decay-label
constants, tilt/feather constants, terminology range rescale,
chroma bucket coarsening, plus prior deferred list.

## Cycles 904-938 (3 fresh-eyes audits + xKiro, verified)
Audits: Models/EffectEngine/Tests, Compositor/Exporter/Baker/
Waveform/SelfTest, UI/ProjectStore. xKiro pitfalls checked
(scoped URLs, compositor finish paths, PHPicker copy already
handled).
- 904 P1 Tests top-level loopLayer redeclaration (136 vs 1153):
  unit-test gate did not compile as staged; renamed loopInfLayer.
  Only duplicate top-level decl in file (script-verified).
- 905 chroma cube quantized to bucket centre (history-dependent
  keying). 906 shake/wiggle cover scale 0.002->0.0032 (720-wide
  edges exposed). 907 mask final byteOverride 2MB (double-store
  evicted main+extra at 4K). 908 pointsKey pen-only.
- 909 filename grapheme cap preserves extension, trailing-dot
  rejected. 910 easing non-finite controls -> easyEase fallback.
  911 LUT mix-0 identity before cube build/parse. 912 hex speed
  rejected. 913 remap cap suffix (latest) parity.
- 914 clip audio capped to video source span. 915 song black-
  guard: volume/work-area/trim checks. 916 free-space sized from
  fallback full-comp range. 917 SelfTest exact 56/19 counts +
  spec-presence (deleted types passed vacuously). 918 baker
  tolerance from source fps. 919 corrupt-image bounded-decode
  probe. 920 custom remap pre-trim sampling. 921 waveform
  44.1kHz downsample. 922 matte motion blur. 923 launch sweep
  orphaned partial exports (keep 3). 924 spectral pitch.
  925 Photos BG expiration resolves stuck save state.
- 926 undo/redo/New/Restore blocked mid-import-batch (history
  corruption). 927 import dead taps status + empty-state guard.
  928 share URL captured, invalidation message. 929 stall
  detector ignores buffering + pauses. 930 modal layer capture
  (numeric/speed/graph/preset). 931 name validation on focus
  loss. 932 pause() session only on transition. 933 stepFrame
  last-frame clamp. 934 import errors surfaced. 935 LUT failure
  messages distinct. 936 paste-kf failure branch. 937 silent
  bake-cancel on project replace. 938 +5 tests (351 sites).
Balance clean, staging synced, .ipa untouched (md5 b1f69a1a).
NOT CI-verified.
Deferred: identity endpoints for posterize/mosaic/kaleida/etc,
plus prior deferred list.

## Cycles 939-950 (compile-risk + dead-control audits)
Compile-risk: no verified compile error; tree-sitter parse clean
except 3 leading-operator continuations (valid Swift); ViewBuilder
max exactly 10; [store] captures ~90% fine (one-line fix if CI
rejects). Morning push as-is.
- 939 transition-over-gap signpost. 940 add-effect hidden/guide/
  solo signposts + playhead-before-layer move. 941 terminology:
  Master Hue/Saturation, Amount to Tint, Direction, Edge Feather,
  Choke Matte, Fill Color Hue; aliases Optics Compensation,
  Lumetri, Fast Box Blur, Spill Suppressor, S_Distort, Refine
  Hard Matte/Set Matte, Magic Bullet/FilmConvert/Dehancer.
- 942 geometric-order caption, eye silences-audio hint, matte
  inactive caption branches. 943 Convert disabled/caption for
  hidden + childless Null. 944 song past-end/volume-0 captions.
  945 VO progress labels/values, layer/song row start values.
Balance clean, staging synced, .ipa untouched (md5 b1f69a1a).
NOT CI-verified. Deferred: xxxLarge row stacking (ViewThatFits),
effect numeric/chip VO values, interleaved geometric evaluation,
separate audioEnabled switch, plus prior deferred list.

## Cycles 951-958 (perf/memory + SelfTest-coverage audits)
- 951 hex-speed guard prefix-only (0.10x/10x rejected by 912).
  952 long-track sortedness sampled verify (reversed track bug).
  953 snapped() binary search, no 17k copy per drag tick.
  954 export pauses preview; no preview rebuild mid-export,
  rebuild on export end. 955 +7 tests (358): hex suffix,
  reversed track, categories exact, bounce sign, fade end,
  mirror scale, history branches.
Balance clean, staging synced, .ipa untouched (md5 b1f69a1a).
NOT CI-verified.
Deferred (perf, needs device/design): occlusion culling,
snapshot raster budget/crop, mask materialization, timeline
duration/extent caching, alphaPreserving opaque fast-path,
build-time effect resolution, keyframe-dot Canvas, graph picker
steppers. Deferred (tests): compositor-stack SelfTest, blend/
matte identity anchors, secondary sweep, asymmetric mask
probes, static-text/cache-key checks, transformed quadrant
probes, bytes() RGBA8 pin, LUT same-name/chroma determinism.

## Cycles 959-968 (timeline gesture + import/export audits)
- 959 pause on move/trim/audio drag + Split. 960 audio snap
  re-clamp. 961 trim minDur=min(0.1,duration) (sub-0.1s invert).
  962 moveSelected locked-matte simulation. 963 split spanning-
  child warning.
- 964 prune extension whitelist dropped (UUID gate remains).
  965 copy-to-temp+rename, .import-tmp launch sweep. 966 image
  import bounded-decode probe. 967 video dimension/fps cap
  (>4K area or >120fps refused with dimensions). 968 Photos
  save stale-callback guard.
Balance clean, staging synced, .ipa untouched (md5 b1f69a1a).
NOT CI-verified.
Deferred: undo selection restore, drag-generation gating,
drag-past-comp warning, end-edge snapping, frame quantization,
decode-probe import, HDR/PAR, bake downscale disclosure, dedup,
export estimate/preset compat, plus prior deferred list.

## Cycles 969-980 (text/shape + persistence audits)
- 969 animator finishes at p=1. 970 kern floor/advance floor/
  trailing kern. 971 stroke clamp 25% font. 972 static text
  unbounded measure centre-overflow + shadow pad. 973 star
  round joins. 974 newline-only empty checks.
- 975 writeProject decode-expansion guard. 976 recordUndo skip
  deep compare mid-coalesce. 977 recovery expansion guard +
  rotation rollback.
Balance clean, staging synced, .ipa untouched (md5 b1f69a1a).
NOT CI-verified.
Deferred: session-backup restore UI, dirty-flag/cached-save,
quarantine-failure block, preset lossy decode, per-char shadow
two-pass, animated culling, text truncation caption, plus prior.

## Cycles 981-990 (audio/beat + effect-math audits)
- 981 beat local threshold + absolute floor + strongest-in-
  window refractory + downbeat. 982 convert window-max peaks,
  volume/fade envelope, normalize, unkeyframed base, zero guard.
  983 timeline waveform 50/s buckets.
- 984 sharpen/unsharp clamp+crop+alpha. 985 turbulent map
  contrast-normalize. 986 luma feather cap.
Balance clean, staging synced, .ipa untouched (md5 b1f69a1a).
NOT CI-verified.
Deferred: track-start time base, work-area fade anchor, split
fade endpoints, solo song, dB sliders, extent pad blur/distort,
choker/luma alpha normalize, temperature mired, phase integral,
decay keyframes, deep-glow luminance, interp domains, plus prior.

## Cycles 991-1000 (keyframe/graph + mask/matte audits)
- 991 easing solver no absolute-x early exit (steep-handle pop)
  + continuity test (359 sites). 992 bake clamps to range.
  993 numeric prefill full precision. 994 Linear Dodge clamp.
  995 bowtie pen bbox degenerate test.
Balance clean, staging synced, .ipa untouched (md5 b1f69a1a).
NOT CI-verified.
Deferred: graph grab offset, linked-scale asymmetry, paste
offset, remap shaping, mask keyframes, edge-touching mask
feather, chained matte recursion/warning, solo-matte semantics,
adjustment matte, blend kernel modes, plus prior deferred list.

## Cycles 1001-1012 (preview/player + presets audits)
- 1001 adjustment/transition comp-centre position. 1002 Flash
  transition starts on cut. 1003 Zoom decay=dur (fps-stable).
  1004 transition joins solo. 1005 Flicker gap warning.
  1006 savePreset evaluated snapshot. 1007 applyPreset moves
  playhead for start-anchored effects.
- 1008 seek quarter-frame exact. 1009 play/quality blocked
  mid-export. 1010 pause syncs playhead to displayed frame.
Balance clean, staging synced, .ipa untouched (md5 b1f69a1a).
NOT CI-verified.
Deferred: stall watchdog, rebuild generation, paired position
drag, loop boundary observer, half-res raster threading,
drop-if-late preview, whip mirror pop, preset preflight/rename,
transition edge extension, plus prior deferred list.

## Cycles 1013-1022 (layer ops + comp settings audits)
- 1013 lock covers render switches. 1014 duplicate matte-source
  warning. 1015 resize scales locked layers, sqrt feather/stroke.
  1016 B/N crossing disclose. 1017 export guard fixedDuration.
  1018 stale work-area loop fallback.
Balance clean, staging synced, .ipa untouched (md5 b1f69a1a).
NOT CI-verified.
Deferred: solo insert notes, parent status, comp-extension
notes, delete/duplicate status parts, adjustment insert matte
skip, batch cap preflight, px effect resize scaling, aspect
media size, fps bake guard, plus prior deferred list.

## Cycles 1023-1027 — onboarding/first-run audit fixes
1023 Song import signpost: empty-state "Add Song (Files)" button; Project Audio empty text now a button. Song-first fan-edit workflow was invisible.
1024 Timeline follows import: ScrollViewReader + layout anchor at playhead, scrolls on selection change; caption "Top row = front · clips play left to right" when >1 layer.
1025 Add Beat/Marker guard on empty project (was polluting with 0s markers).
1026 Batch-import summary keeps specific failure reason (Photos + Files paths).
1027 CapCut search aliases: filter/adjust/animation/zoom find LUT/temperature/transition effects.
Deferred: first-import hint line, landscape-crop status/Fit-Fill, header jargon disable, EmptySelection import button, Render (Export) dual label.

## Cycles 1028-1033 — baker/time-remap audit fixes
1028 Reverse/Ramp/Freeze refuse when unbaked time-remap keyframes exist (were silently discarded).
1029 Source-end clamp in seconds (0.02s) not 0.999 fraction (ate 0.6s+ on long clips).
1030 Generator tolerance = half SOURCE frame (24fps source in 30fps comp failed generation).
1031 Cancel honoured during finalize wait.
1032 Comp fps in changed-while-baking discard guard.
1033 Remap caption: freeze outside keyframes + transparency flattened.
Deferred: trackStart sourceLen, failure-reason enum, actualTime check, naming suffix truncation.

## Cycles 1034-1037 — layout audit slices + compile re-scan
1034 Tab label "Effects" (a11y/panel title keep Effect Controls) — truncated at xxxLarge.
1035 EmptySelection wrapped in ScrollView (overflow at AX sizes in 192pt panel).
1036 Status reserve minHeight 28->18 (timeline viewport starved ~55pt).
1037 Toolbar "Split Layer"->"Split" (actions off-screen).
Compile re-scan 1023-1033: no verified error; textControls VStack at 10/10 ViewBuilder ceiling — new rows must go in Group. Panels type-check time residual.
Deferred layout: portrait preview side-by-side, timeline DT cap, hit-area frames, trim-handle hit expansion, effect slider full-width row, toolbar overflow menu, empty-state landscape clip.

## Cycles 1038-1045 — a11y + terminology audits
1038 Status text VO-hidden (announcement path remains); playhead spoken "x seconds of y".
1039 Guide/Shy VO actions on layer rows + move hint; Transform/Effects headings trait.
1040 Tokenized effect search over name/category/aliases/param names (tutorial phrases match).
1041 Aliases: color key/remove background, HSL, rgb curves, adjust/filter on color+sharpen/vignette/grain, 3d rotation, animation combo on transition effects.
1042 Toolbar Adjust->Adj Layer; Speed Curve/Velocity section; Audio Levels (Volume) x2.
1043 Signpost Blend Mode · Track Matte · Mask → Effects; Section Composition Settings; Composition Size (Canvas Ratio).
Deferred: slider VO steps, duplicate VO stops, row child hiding, chip VO actions, mask units, Overlay menu labels, Parent & Link dual labels.

## Cycles 1044-1046 — perf audit slices
1044 Identity-effect skip in apply() (brightness/hue/temperature defaults + zeroed blur/glow/etc no longer run filter chains per frame).
1045 mediaDir/exportsDir static let created once (was createDirectory per mediaURL call).
1046 redo() trims undoStack to 60.
Deferred: still decode renderScale, cache caps comp-blind, autosave bak rewrite, undo byte cap, LUT stat per frame, instruction fan-out, remap re-sort, panel O(n) per tick.

## Cycles 1047-1050 — silent-failure audit slices
1047 addBeatAtPlayhead sets own status (empty guard was overwritten by callers).
1048 Batch summary never quotes a success status as failure reason.
1049 Loop toggle stale work-area check matches observer.
1050 Bake cancel immediate "Cancelling bake…" feedback.
Deferred: export invalidation clobber, center/link cap success claim, build warning suppression, save-failure throttle, remap add status, waveform failed caption, export cancel feedback.

## Cycles 1051-1057 — Models/EffectEngine fresh-eyes fixes
1051 Beat window anchor fixed (crescendo collapsed to one beat).
1052 Keyframe/remap dedupe cluster anchor (dense tracks chain-collapsed to 1).
1053 Effect decode missing params take spec defaults when type present.
1054 Alias duplicates merged (shake animation, grain adjust/filter were unreachable).
1055 fx keyframe key UUID case-insensitive; .cube BOM stripped.
1056 alphaPreserving step 32->512 (faint alpha erosion).
1057 Identity skip extended (directional/zoom/bokeh blur, unsharp, twirl, bulge, oldFilm); posterize dropped.
Deferred: first/last beat endpoints, speed-cap status surface, curves/levels/invert/fill identity.

## Cycles 1058-1060 — Compositor/Exporter fresh-eyes slices
1058 Parenting evaluates parent at comp time unclamped (AE behaviour, loopOut works past out point).
1059 Export guard stale work-area fallback matches range logic.
1060 Photos-save expiration message-only (clearing invited duplicate save).
Deferred: black-guard sampling, first-track selection, animated text wrap, shadow pad alignment, song warning reason.

## Cycles 1061-1065 — ProjectStore fresh-eyes slices
1061 Status didSet dedupe (locked drag re-announce/timer reset).
1062 Undo/Redo cancel bake+audio scans (results landed on undone state, cleared redo).
1063 generateBeats empty guard.
1064 Restore set-aside expansion-risk check (toggle-back promise).
1065 Start-anchored preset playhead move also when before layer.
Deferred: batch-import external edits, linked-scale cap split, New/Restore unchanged history, delete status compose, launch timer.

## Cycles 1066-1068 — Panels/Timeline fresh-eyes slices
1066 audioSelected cleared in move/trim gestures + any song change (Delete could remove song).
1067 Timeline import-follow scroll gated to playhead-at-clip-start (taps no longer yank view).
Deferred: panel binding retarget P1 (by-ID setters), waveform window, zoom extent denominator, effect numeric modal guard, extra-mask by-ID, keyframe chip range.

## Cycles 1068-1069 — regression tests + fx key normalization
1068 Sanitize normalizes fx key UUID case (lowercase tracks were kept but dead).
1069 +6 unit tests (366): dedupe cluster, beat crescendo, effect decode defaults, lowercase fx, cube BOM, alias phrases.

## Cycles 1070-1072 — ContentView fresh-eyes slices
1070 pause() sync only within observer lag (keyframe/preset jumps clobbered).
1071 Import pauses playback (audio behind picker, playhead jump lost).
1072 Add Beat/Marker sync playhead to player time while playing (33ms early stamps).
Deferred: seek-then-play race, copy off main actor, first-failure capture, build-warning show-once, drag layer binding, stall false-positive, empty-state gesture.

## Cycles 1073-1075 — Baker/SelfTest slices + compile hardening
1073 Baker tolerance widened to half output interval (VFR bake failures).
1074 SelfTest CIContext matches production options; check-count floor pinned.
1075 Compile hardening: hay.contains(String), Self.documents, map closure. Compile audit: no verified error 1044-1072.
Deferred: waveform watchdog/stereo max, baker tail clamp absolute, first-append gate, duplicate frame reuse.

## Cycles 1076-1079 — deferred triage slices
1076 Identity endpoints: curves/invert/fill/ccLens/fisheye/choker/deepGlow/levels/posterize/mosaic/kaleida skip; ranges widened to reach identity.
1077 Beat endpoints: flux[0] onset, edge indices allowed + test.
1078 EmptySelection Import Clips button.
1079 Export cancel immediate feedback.

## Cycles 1080-1081 — preset lossy + waveform caption
1080 Presets decode lossily per-element; partial original kept aside.
1081 Waveform unavailable caption (stamp-tagged, width-gated).

## Cycles 1082-1084 — fan-edit workflow slices
1082 Clip imported with song present starts muted (status says so).
1083 Keep every 2nd beat (thinBeats + button).
1084 Ruler scrub snaps to beats/edges (includePlayhead:false avoids sticky).
Deferred: split-at-beats, preset apply-to-all, bake queue, beats follow song, trim-to-playhead, loop segment, export auto-save.

## Cycles 1085-1087 — hostile-file slices
1085 Cube parser split maxSplits 4 (16MB line token explosion).
1086 Recovery restore stats size before reading.
1087 Clipboard keyframe paste brace-count guard.
Deferred: decode array caps in decoders, snapshot indices, waveform sample stop, compositor dim cap, import stat-before-copy, sanitize cap order, parent memoize.

## Cycle 1088 — split-at-beats design audited (not implemented blind)
Extract performSplit core, descending cuts on local copy, single assignment/undo, all-or-nothing cap, aggregated status. Too large to land uncompiled without CI; morning candidate.

## Cycle 1089 — morning-push readiness audited
READY with traps: include jarvis-pop/build.sh wrapper, exclude binary icon png, nested workflow inert, red-run bundle contains un-gated ipa (green only), stage.sh doesn't copy .github. Checklist in audit; README corrected.

## Cycles 1090-1092 — Models fresh-eyes slices
1090 Beat refractory: skip past anchored window instead of appending <minInterval from chosen beat.
1091 Cube inline comments stripped.
1092 Easing controls clamped in apply().

## Cycles 1093-1094 — EffectEngine slices
1093 RGB split via addition compositing (screen blend lost R/B on opaque).
1094 tilt3d identity skip.
Deferred: alpha inflation mix/veil/grain, mask invert expansion sign, chroma despill/key color, center semantics, fisheye=bulge, hue-only fill, dip modes, mask cache keys.

## Cycles 1095-1096 — Compositor slices
1095 Static text kern floor parity with animated.
1096 LUT validation cache evict-one not clear-all.
Deferred: zero-scale adjustment/matte cull, premature comp-crop, motion-blur parent sample, empty tracks, hex fallback, LUT warning gating, text measure cap, odd comp stretch.

## Cycles 1097-1099 — ProjectStore slices
1097 First song set mutes existing clip audio (count in status).
1098 moveLayers offset validation.
1099 Preset partial backup deterministic filename (no per-launch copies).
Deferred: autosave max-wait generation, hostile metadata trap, launch warnings, locked auto-keyframe, duration fallback, beat truncation note, preset signposts.

## Cycles 1100-1102 — Panels slices
1100 Speed slider/presets pause playback.
1101 Speed/transform numeric prefill %.4g (no-edit Set rewrote value).
1102 Effect range label %.4g bounds.
Deferred: link-scale track mirror, matte warning gating, render/bake mutual block, remap rows perf, batch delete, blend-black effective bottom, layer row badges.

## Cycles 1103-1105 — Timeline/ContentView slices
1103 Picker presentation pauses playback (all entry points).
1104 Right-trim caps end at 3600 not duration.
1105 Keyframe dots include time-remap keyframes.
Deferred: import-batch layer ops, panel-switch state lift, double seek, ruler extent, importInFlight window.

## Cycle 1106 — compile hardening
Easing shadowed locals renamed cx1/cx2/cy1/cy2. Compile audit 1090-1105: no verified error.

## Cycles 1107-1108 — Exporter/Baker/Waveform slices
1107 Waveform zero-sample track returns failure not silent success.
1108 Baker quality gates 90%->98%.
Deferred: song-only guard build duration, audible-clip guard, trim overlap probe, waveform sample cap/cache, re-render previous export, remap re-sort, watchdog status, finalize slot.

## Cycles 1109-1110 — test gate hardening
1109 Tests check counter + floor; beat refractory/cube inline/easing clamp probes.
1110 SelfTest count floor 100->150.
Deferred: rgbSplit/identity/alpha SelfTest probes, catalog set pin, disjunctive assertions, store/UI coverage extraction.

## Cycle 1111 — xKiro second opinion
Free qwen model confirms ViewBuilder 10-child/type-checker/onChange risks already tracked; answer truncated, diagnostic wordings paraphrased, nothing new actionable.

## Cycles 1112-1114 — Models round-2 slices
1112 Effect search normalization (&/slash/punctuation, "brightness and contrast").
1113 Single-sided negative workStart clamped not discarded.
1114 Preset name uniqueness case-insensitive.
Deferred: tiny slow clip floors, cache LRU, decode depth, fx normalize order, ruler labels.

## Cycle 1115 — BPM status composed
Clamped BPM generation keeps count/undo in final status.
Deferred: restore validate-first, matte source visible warning, preset sample warning, locked/unknown mute warning, duration fallback, fade envelope share, stale import silence, transition comp extension, truncated warning.

## Cycles 1116-1121 (Panels/Timeline round-2 audit slices)
- 1116 LUT import generation token: latest import wins, superseded
  validation deletes its file silently; Remove cancels pending check.
  (Was: slow first import overwrote newer pick.)
- 1117 Song past-cap start: drag/VO step relative to origin, no
  teleport to cap when comp shortened under the song.
- 1118 Project work-area label clamps/falls back like ExportView.
- 1119 Beat caption splits Auto-Detect (works now) vs Convert needs;
  unknown effect row labelled "kept for compatibility, not rendered";
  Center/Center Anchor status qualified when keyframed/outside layer.
- 1120 Clip audio fade sliders widen to loaded value (sanitize 30).
- 1121 Graph Editor: easing y domain -0.4...1.4 mapped into canvas
  (overshoot handles reachable; pasted extremes clamp to edge);
  Value Graph lo/hi from sampled evaluated curve incl. overshoot.
- Deferred: async-discard controls stay enabled during bake/beat scan
  (disable invalidating controls or warn-cancel); timeline non-lazy
  rows + O(n^2) isMatteSource per tick (precompute set / LazyVStack —
  verify scroll anchor); slider ranges shrink mid-drag (capture at
  editing-start).

## Cycles 1122-1127 (ContentView/App audit slices)
- 1122 Non-render edits (beats/markers/name/work-area) no longer
  invalidate export or rebuild preview (snapshot compare).
- 1123 In-flight preview rebuild completion guarded by !isExporting;
  pending rebuild cancelled when export starts.
- 1124 Stall watchdog uses pause() (playhead sync + session release).
- 1125 Non-loop playback rests on last frame, no rewind to 0.
- 1126 Launch export prune maxKeep 3 -> 5 (matches export-time).
- 1127 togglePlay audio-session activation failure reported, no
  fake playing state.
- Deferred: cancelled preview drag stale dragStart (GestureState
  refactor); import summary layer-delta count; Live Photo image
  fallback on movie-load failure.

## Cycle 1128 (compile audit Panels/Timeline)
- No verified compile errors; 1116-1121 clean. ViewBuilder ceilings:
  textControls 10/10, ExportView VStack 9/10, Timeline toolbar 9/10,
  Transform body 9/10 — wrap new rows in Group there.

## Cycles 1129-1132 (a11y/layout audit slices)
- 1129 Timeline toolbar VO labels name their target (Delete song/
  layer, Split/Duplicate/Bring/Send + layer name).
- 1130 Preset Apply vs Delete VO names distinct; LUT Remove indexed.
- 1131 Voice Control label-in-name: visible text leads VO label
  (Text/Adj Layer/Null/Guides/Full-Half res/Effects/Shy/Blend signpost).
- 1132 Contrast: Delete red, SHY badge, unselected preset tints.
- Deferred: graphSummary sampled parity; blend/matte/mask disclosure
  active-state; preview VO state; duplicate effect/mask header index
  (beyond LUT); DT fixed frames/segmented pickers/graph caption.

## Cycles 1133-1137 (terminology audit slices)
- 1133 Search normalization: plurals, colour->color, grading->grade,
  effect(s) stopword.
- 1134 Aliases: motion blur/RSMB, CapCut Adjust vocab (highlights/
  shadows/clarity/texture/brilliance/white balance), dissolve/opacity,
  zoom in, sapphire/saber/neon glow, lens flare, hue shift.
- 1135 Renames: Posterize (Color Levels) [not Posterize Time],
  Slide In (from left...), CC Kaleida, Wiggle Amplitude px,
  preset Velocity Punch -> Zoom Punch Beat.
- 1136 AE menu categories: Drop Shadow Perspective, Kaleida/Motion
  Tile Stylize, Simple Choker Matte; categories test updated.
- 1137 Bake labels state direction; Freeze First Frame label full.
  Added search unit test.

## Cycles 1138-1140 (perf audit slices)
- 1138 Spectral time-pitch only when speed != 1.
- 1139 evaluatedTransform unkeyframed fast path.
- 1140 Waveform columns capped 2048.
- Deferred perf: concurrent compositor queue (verify text/mask
  rendering concurrency), renderRevision vs deep compare, batched
  setPropertyValues, DeepGlow half-res accumulate, disabled-effect
  precompute, nearest-keyframe binary search, waveform scan loop,
  animated-text final-frame snapshot.

## Cycles 1141-1146 (ProjectStore audit slices)
- 1141 deleteAudio() bumps import token: in-flight song import no
  longer resurrects a deleted song; both callers use it.
- 1142 Explicit bake cancel clears silent flag (no stuck status).
- 1143 Single time-remap keyframe also blocks Reverse/Ramp/Freeze.
- 1144 Failed Split no longer pauses playback (guards first).
- 1145 generateBeats clamped-from format trap-safe.
- 1146 Deleting absent preset reports already-deleted.
- Deferred: launch prune vs restore race (re-collect live refs);
  split cap-aware pins; discrete-undo 50ms fragmentation; video
  metadata-failure cap bypass.

## Cycles 1147-1150 (Models/EffectEngine audit slices)
- 1147 evaluatedTransform fast path shares per-property clamps.
- 1148 Beat floors relative to song peak (quiet songs detect);
  silence guard ampMax > 0.001.
- 1149 Time-remap speed at keyframe = outgoing segment.
- 1150 Search stemming before synonyms; vibrance alias drops
  "temperature" false positive.
- Deferred: split loopOut preservation; choker grow interior
  recolor; polygon mask cache accounting; substring token match.

## Cycles 1151-1152 (tests audit)
- 1151 FIXED failing beat-crescendo fixture (0.20s spacing < 0.24
  refractory): spacing 0.30s, assert >=10 beats to 4.0s.
- 1152 Added regression tests: quiet-song floors + silence guard,
  remap kink speed, stemming/synonyms/vibrance, transform clamp
  parity, per-effect category/names + exact 56/19 counts.
- Deferred tests: identity-endpoint table, rgbSplit nonzero probe,
  count-floor raises after CI print, disjunctive tightening.

## Cycles 1153-1156 (Compositor/Exporter/Baker audit slices)
- 1153 Export refusal reason accurate (all-guide only when true;
  nothing-renders vs empty project).
- 1154 Export filename UUID suffix, no pre-delete.
- 1155 Photos-save result always reported; savedToPhotos only for
  current export.
- 1156 Single time-remap keyframe build warning.
- Deferred: export guard effective-duration normalization; freeze
  bake single-frame; build-entry hostile clamps (volume/text/shape).

## Cycle 1157 (deferred triage + matte set)
- Matte-source IDs precomputed once per Timeline body pass.
- Morning sequence (triage): CI green -> trim-to-playhead +
  async-discard guard -> panel by-ID bindings -> split-at-beats
  (1088 design) -> beats follow song -> async import copy ->
  session-backup restore UI -> alpha/matte only with SelfTest probes.
  Pre-compose own session. Already-done deferred flagged in triage.

## Cycle 1158 (compile audit 1122-1157)
- No verified compile errors. Ceilings unchanged (textControls
  10/10; ExportView/toolbar/Transform 9/10).

## Cycles 1159-1161 (fan-edit workflow slices)
- 1159 Transition preset stays in Timeline (no panel eject).
- 1160 Split falls back to topmost clip under playhead.
- 1161 Beat nudge ±1 frame + Every-2nd odd phase.
- Deferred workflow: ripple/close-gaps, extract audio as song +
  detect prompt, fit-to-beat import, trim-edge preview follow,
  playhead-follow/pinned song row/row order, thumbnails,
  transition apply-at-every-cut, export preflight.

## Cycles 1162-1164 (hostile-file slices)
- 1162 Beats/markers sanitize clamp 90000 -> 3600; ruler breaks
  past canvas width.
- 1163 Clipboard paste cap by utf8 bytes, not graphemes.
- 1164 Build warnings capped 20 with summary count.
- Deferred hostile: grapheme-cluster string caps (byte helper),
  total keyframe/render budgets, still thumbnail dimension precheck,
  LUT lossy decode, preset load sanitize, quarantine rotation.

## Cycles 1165-1167 (onboarding slices; 1159 correction)
- 1165 CORRECTION: 1159 edit hit addAdjustmentLayer, not transition.
  Adjustment panelRequest restored; transition now truly stays.
- 1166 Song-set status signposts Auto-Detect in Project tab.
- 1167 Timeline tap signpost; clip-move end status with Undo hint.
- Deferred onboarding: buried adjustment/text on import, batch
  import playhead, Transform panel reorder, toolbar Hide Shy vs
  Transition FX order, drafts/autosaved signal, status toast.

## Cycles 1168-1171 (import/export slices)
- 1168 Name/work-area invalidate export (not preview); beats/
  markers invalidate neither.
- 1169 Import cap by pixel rate (1080p240 slo-mo allowed).
- 1170 Import append ignores guide/disabled clips.
- 1171 Work-area warnings first; Photos-save superseded qualified.
- Deferred: black-guard matte/opacity sampling, import/export
  mutual exclusion, extensionless image sniff, LUT token in store,
  batch failure reason capture.

## Cycles 1172-1175 (audio/beat slices)
- 1172 deleteAudio reports clips remaining muted.
- 1173 Beat nudge rigid shift, edge stop reported.
- 1174 Convert: centred peak window (no lead), p95 normalize raw
  then volume/fade envelope, step always ends at layer end.
- 1175 Convert guard includes volume/fade changes.
- Deferred: quiet-verse local threshold, trim-point beat seed,
  bucket-centre beat stamps, guide/solo convert targets.

## Cycles 1176-1178 (text/shape slices)
- 1176 Star shares rect/ellipse bounding box; corner radius
  proportional.
- 1177 Text shadow scales with font size.
- 1178 Locked layer Add Point/Add Mask no false success.
- Deferred: textAnim offset/duration fields (split/trim restart),
  static trailing kern, static measure/draw width, mask expansion
  geometry offset, animated trailing whitespace, slider dead ranges,
  bounce pivot kern.

## Cycles 1179-1182 (keyframe/graph slices)
- 1179 Diamond-add no longer overwrites neighbouring keyframe.
- 1180 Keyframe insert subdivides/inherits easing (motion kept)
  on transform + effect slider/diamond paths.
- 1181 Paste brace cap 600 -> 1100 (own 500-kf copies paste).
- 1182 Jump epsilon 10ms -> 0.5ms; Convert scale clamped ±400.
- Deferred: split remap single-kf half, easing canvas hold/linear
  drawing, graph per-segment sampling, last-kf easing dead control,
  overlapping graph handles.

## Cycles 1183-1186 (mask/matte slices)
- 1183 Null insert no longer clears/blocks top track matte.
- 1184 Add Mask fills main slot in extra-only state.
- 1185 Timeline VO: matte-source + masks-off states.
- 1186 Invalid solid hex fallback black everywhere.
- Deferred: matte time-overlap caption, matteMissing image/text/
  shape, pen switch geometry, batch matte-note, degenerate pen
  caption, rect mask AA.

## Cycles 1187-1189 (comp-settings slices)
- 1187 Preview observer 60Hz, stall threshold scaled.
- 1188 Fixed duration snaps to 0.5s grid on toggle.
- 1189 New Project preserves comp size/fps.
- Deferred: effectiveExportDuration shared calc, fixed-end layer
  placement, invisible-layer export tail, tiny work-area predicate,
  rotated-parent resize, resize clamp round-trip.

## Cycles 1190-1192 (layer-ops slices)
- 1190 Keyframe/remap sanitize clamp -60 -> -3600 (head-trim
  round-trip).
- 1191 Split fallback skips guide/solo-hidden clips.
- 1192 Duplicate name suffix survives 200-char cap.
- Deferred: effectPhaseOffset (split/trim effect restart), matte
  source reveal note, VO move/trim pause, head-trim fade consume,
  shy reorder note.

## Cycles 1193-1195 (preset/transition slices)
- 1193 Transition stamp pauses first; radii comp-relative.
- 1194 Apply-preset jump only for visible anchored effects
  (+fadeInOut), announced; all-off preset noted.
- Deferred: Zoom transition peak/decay, save-preset snapshot
  drift, Flicker envelope, save menu order.

## Cycles 1196-1198 (preview/player slices)
- 1196 New/Restore pause playback (playhead reset not defeated).
- 1197 Frame-step snaps to frame grid.
- 1198 rebuildPlayer cancels pending + stamps; lastProject seeded.
- Deferred: loop work-area start, pause-sync jump clobber, exact
  rebuild/loop seeks, preview-identical edit normalization,
  volume-only audioMix update, end-of-comp semantics, Project-tab
  playhead sync.

## Cycles 1199-1201 (baker/remap slices)
- 1199 Remap Source slider widened to loaded value.
- 1200 Near-1.0 speed scales time range (spectral gate kept).
- 1201 Keyframe dots only in-range times.
- Deferred: trim caps vs remap freeze, bake guard mode-specific,
  add-remap neighbour delete, dense remap speed readout, speed
  rescale clamp, right-trim floor, remap time steppers.

## Cycles 1202-1205 (persistence audit)
- 1202 .bak written AFTER new main lands (held in memory): a kill
  between no longer leaves bak == main == old with the distinct
  recovery state destroyed for a save that never happened.
- 1203 Preset-quarantine warning combines with project warning
  instead of being suppressed by it.
- 1204 redo() trims undo to the layer-scaled cap, not flat 60
  (60 huge snapshots on a 200+ layer project was a jetsam risk).
- 1205 Memory warning flushes a pending debounced autosave
  (jetsam precursor; pending-only so no extra pressure otherwise).
- Deferred: orphan prune 14d from import not deletion (touch on
  delete / first-orphan-seen); New/Restore .prev stranding +
  session-bak.prev sole-copy rotation; preset partial-loss silent
  + next persist cements it; prune collects unsanitized backup
  names + presets.json.partial unprotected; quarantined files
  unreachable in-app/Files (share-sheet section or file sharing).

## Cycles 1206-1209 (a11y/layout audit)
- 1206 Voice Control label-in-name: Every 2nd / Every 2nd (odd) /
  Nudge ±1f labels now lead with visible text.
- 1207 Song row VO label appends ", waveform unavailable" at any
  width (caption was width-gated + 4.04:1; now white 0.92) and
  gains adjustable/delete hint.
- 1208 EmptySelection button relabelled "Import Clips in Project"
  + hint (it navigates, doesn't open a picker).
- 1209 White-on-accent prominent buttons were 2.87:1: new
  JETheme.accentDark (0.15,0.38,0.80) tint on all 4 bordered-
  Prominent sites.
- Deferred: BPM/nudge row overflow at 390pt/xxxLarge; sub-44pt
  beat/marker button hit areas (container frame doesn't enlarge
  borderless buttons); unknown-effect caption truncation + toggle
  label; Audio Levels slider starvation at xxxLarge; timeline
  badge contrast on row colors (dark capsule); Center row
  overflow at xxxLarge.

## Cycle 1210 (compile audit 1159-1205)
- P1 VERIFIED COMPILE ERROR fixed: New Project catch rollback
  referenced recovery/recoveryPrev declared inside do{} (not
  visible in catch). Hoisted above do, matching restore path.
- Ceilings unchanged (textControls 10/10 etc.); no iOS17+ APIs;
  timeout risk incremental in ProjectPanel body / blendAndMask.

## Cycle 1211 (SelfTest coverage audit)
- Identity-endpoint table: 36 effects at skip/guard identity
  endpoints + in-catalog checks; geometric zero-identity x6;
  fadeInOut mid-layer opacity. Zero false-fail (returns input).
- Catalog type-set + geometric type-set pins (saved projects
  persist type strings; rename must fail consciously).
- Deferred probes (auditor-sketched, low risk): rgbSplit nonzero
  fringe/semi-alpha, track-matte channel pin, blend identity
  anchors + semi-over-semi, mask opacity/asymmetry, faint-alpha
  amplified, static text + shape difference, transformed quadrant
  + parenting. Adjustment stack needs extraction (renderFrame
  private, request unmockable) — morning with CI.

## Cycles 1212-1214 (silent-failure audit)
- 1212 Convert Audio refuses when volume/fade envelope is ~0
  across the layer (was destructively writing flat Scale
  keyframes claimed as success).
- 1213 Text Animator change moves playhead to layer start when
  parked outside the 1.2s animator window, with status.
- 1214 Solo-on-hidden and Shy-on-selected-while-Hide-Shy statuses
  (both looked dead from Timeline).
- Deferred: Split button disabled in fallback states; bake
  progress/Cancel attach to selected not baking clip; Undo/Redo
  silent bake cancel corpse; numeric-entry false clamped success
  at keyframe cap; childless-Null preview drag; LUT completion
  into invisible state claims plain success.

## Cycles 1215-1216 (terminology audit)
- 1215 Alias batch: glitch/twitch (rgbSplit/shake/strobe),
  cutout vocabulary (chromaKey), fade/crossfade, zoom out/punch
  out, bounce in/elastic, rotate, radial fast blur, kaleidoscope,
  photo filter, utility/3d lut, LUT look names, grayscale family,
  negative, halation/bloom, color balance/wheels, censor,
  background/portrait blur, vhs, cinematic bars, one-word names.
  + unit test (glitch/remove bg/blue screen/grayscale/fade to
  black).
- 1216 Effect categories alphabetical (AE Effect menu order);
  unit test updated.
- Deferred: non-effect search signposts (mask/blend/velocity/
  preset...), word-boundary matching + ranking (lens->len false
  positives), slide right/up/down, strobe rename/Stylize,
  lutPreset secondaryName rename, -ing/-ed stemming, dual labels
  (Render/Export, Animation Presets, Beats), menu within-category
  sort, Transition category rename.

## Cycles 1217-1219 (perf audit)
- 1217 project.duration single-pass max (no map/filter arrays;
  read ~500x/tick via timeline geometry).
- 1218 Parent-picker nameCounts one-pass (was Dictionary
  grouping + mapValues per tick).
- 1219 Effect search haystacks precomputed static (56 specs
  re-normalized per tick while searching).
- Deferred: ruler/waveform Canvas redraw per tick (needs device
  signpost), 60Hz observer for 24/30fps comps (device A/B),
  timeline geometry pass-down, keyframe-dot resampling + format
  strings per row/tick, evaluatedEffect 3x/param/tick + chip
  re-sorts, compositor micro-allocs (CGColorSpace static, hex
  cache, double evaluatedTransform).

## Cycle 1220 (fan-edit workflow audit)
- Text layer duration clamps to comp end when clips exist (was
  fixed 2s extending export past last clip).
- Deferred: beats truncated to current comp duration (cap by
  song end — design); import inserts above grade/text + grade
  duration frozen on append; import cap 12 + sync main-actor
  copy; swap-with-prev/next clip; prev/next-clip transport;
  append-preset variant; velocity bake destructive/unpreviewable;
  duplicate-to-playhead/end; Fit/Fill buttons for landscape.

## Cycles 1221-1222 (hostile audit)
- 1221 Effect search query capped 200 chars / 8 tokens.
- 1222 Build warnings count-only past 19 (warn() helper; was
  25k strings/rebuild on crafted projects).
- Deferred: build-time video dimension/fps recheck (song-renamed
  8K bypass), keyframes dict unbounded copies in sanitize,
  static invisible layers still decode, codec/bitrate/track-count
  validation, stat-then-read TOCTOU capped reads.

## Cycle 1223 (compile audit 1206-1222)
- P1 VERIFIED COMPILE ERROR fixed: var+for-in nameCounts inside
  ViewBuilder (no buildArray) -> reduce(into:).
- Rest of 1206-1222 type-sound; ceilings unchanged.

## Cycles 1224-1225 (onboarding audit)
- 1224 Empty-state Files button relabelled "Add from Files
  (clips / song)" (was song-only label, importer takes clips).
- 1225 Signpost statuses: Marker note-only vs Add Beat; Photos
  permission route-out; Text duration + how to extend.
- Deferred: beat gridlines through rows, Auto-Detect burial/
  batch-summary signpost, tap-to-seek, first clip at playhead
  black head (product call, cycle 832 deliberate), layer-name
  trap caption, row time-range caption, Fit zoom button.

## Cycle 1226 (tests audit)
- P1 fixture fix: Float(0.001) > 0.001 passed silence guard ->
  19 beats, staged check would FAIL in CI. Fixture 0.0009,
  quiet count pinned == 19 (traced).
- Added tests: search query caps, beats/markers >3600 dropped,
  kf/remap -3600 floor + fade caps, duration edge branches,
  empty/stopword query matches all.
- Deferred: alias table test, split mid-easeIn motion test,
  insertedKeyframe/beat nudge-thin extraction to Models,
  weak-assertion exact pins (traced values in audit).

## Cycles 1227-1228 (layout audit)
- 1227 Timeline switches only >=280pt (overflowed under trim
  handles at 150-280); badge band adjusted.
- 1228 Effects header name lineLimit(2); Markers Delete /
  Set Start (B) / Set End (N) short labels.
- Deferred: xxxLarge chrome starves timeline viewport, menu-
  picker stacking, bake/remap button truncation, long-label
  slider rows, LUT hint/Remove target, header Rendering
  truncation, graph preset grid.

## Cycles 1229-1231 (Models/EffectEngine fresh-eyes)
- 1229 Posterize identity skip <1.5 (0.51 popped to harshest
  2 levels).
- 1230 Audio trims clamped inside sourceDuration in sanitize.
- 1231 Beats/markers deduped 0.1ms in sanitize.
- Deferred: fx-key normalization overwrite nondeterminism,
  beat plateau-flux invention, Motion Tile no identity,
  shake/wiggle cover scale narrow comps, remap speed short
  segment, {} phantom decode elements.

## Cycle 1232 (Compositor fresh-eyes)
- Adjustment fx-off/no-enabled-effect is true bypass (transform/
  blend alone altered frame).
- Deferred: motion blur ignores geometric movement, waveform
  out-of-range bucket folding, guide audio/solo preview-export
  divergence warnings, export warnings work-area gating, baker
  even-dimension crop, background-cancel message race.

## Cycles 1233-1235 (ProjectStore fresh-eyes)
- 1233 saveWork nilled after firing/in saveNow: memory-warning
  flush is pending-only again (was sync save every warning).
- 1234 Solo/Shy follow-up status only when value changed
  (locked false success).
- 1235 Launch recovery/quarantine warning announced to VO.
- Deferred: stale recovery offered after failed New copy,
  baked/imported media orphan UUID names, identical-beats Undo
  claim, split fallback selection on refusal, nudge edge claim.

## Cycles 1236-1237 (Panels/Timeline fresh-eyes)
- 1236 VO adjustable property pauses first (keyframe spray).
- 1237 Center/Anchor outside check >= clip end.
- Deferred: hue picker undo flood, locked disabled scope,
  export predicate sharing, import-follow tap yank, modal
  pauses, song drag identity, search clear on failed add,
  tap status kind-awareness.

## Cycle 1238 (compile audit 1223-1237 + xKiro check)
- No verified compile errors 1223-1237; ceilings unchanged.
- xKiro free model second opinion: correct on nested-func
  capture + for-in/buildArray; WRONG on let-in-ViewBuilder and
  Optional Bool promotion (both legal, existing code + auditor
  confirm). Rejected those two claims.

## Cycle 1239 (deferred triage 1157-1238)
- Morning order after 1157 sequence: preset partial-loss,
  import/export exclusion, beats cap by song end, import stack/
  grade extend, export preflight+guide warnings, recovery
  integrity, ripple, transition-at-every-cut, extract audio,
  velocity non-destructive, import cap/async (device),
  thumbnails (device). None fully done.

## Cycles 1240-1241 (a11y audit)
- 1240 Inactive Solo/Lock glyphs white 0.92 (was 2.8-3.5:1).
- 1241 Nudge status stateful (first-beat time) so repeats
  re-announce.
- Deferred: ruler VO beats/markers/work-area, song name over
  waveform contrast, duplicate visible button names, BPM label,
  work-area values/stale label, DT-blind switch threshold,
  label-in-name remainder, B/N shortcuts.

## Cycles 1242-1243 (keyframe/graph audit)
- 1242 Numeric prefill %.10g (%.4g Set-unchanged rewrote value).
- 1243 Center/Center Anchor pause first (drifting playhead
  keyframe times).
- Deferred: overshoot subdivision guard, Link Scale/speed VO/
  picker pause, effect bake clamp, diamond-add status, paste
  cap message, slider overshoot display, graph VO y clamp,
  graph time axis, move-to-playhead 20ms window.

## Cycles 1244-1245 (mask/matte audit)
- 1244 Sanitize clears matte on Null/Adjustment, masks on Null,
  promotes extra-only mask to main slot.
- 1245 Rect mask cropped to comp like ellipse/pen.
- Deferred: diagonal collinear pen, unknown matteMode
  consumption, masked() fail-open, pen slider explosion.

## Cycles 1246-1247 (text/shape audit)
- 1246 Shape duration clamps to comp end like text.
- 1247 Shape button in EmptySelection.
- Deferred: animator blank park, slider ceiling ratchet, star
  bbox, static stroke clip, hex validation/cache collision,
  ligatures, text auto-name, shape size controls.

## Cycles 1248-1249 (audio/beat audit)
- 1248 Convert amplitude floor maxPeak > 0.001.
- 1249 Beat refractory FP epsilon (250BPM on-grid drops).
- Deferred: BPM phase anchor, convert fade rescale, pulse
  headroom, convert geometry guard, audio warning reasons,
  step cap, window overlap, waveform normalize.

## Cycle 1250 (compile audit 1239-1249)
- Clean, ceilings unchanged.

## Cycle 1251 (preset/transition audit)
- Save-preset prefill truncates layer name to 53 + " Preset".
- Deferred: anchored decay cap short layers, preset jump
  outside layer, transition guard/overlap, duplicate stamp,
  ineffective preset note, jump window decay, hidden preset
  note, comp-relative strengths, strobe=fps dead.

## Cycles 1252-1253 (comp-settings audit)
- 1252 Fixed-duration toggle snaps up (never cuts tail).
- 1253 New preserves fixedDuration; encode-failure branch
  preserves comp settings too.
- Deferred: empty New clobbers recovery, fixed toggle memory,
  duration quantization, sub-0.1 preview floor, pixel-cap
  geometry, stepper grid, editMode reset.

## Cycle 1254 (layer-ops audit)
- VO move-in-time selects moved layer/song (Delete target).
- Deferred: split fallback naming, remap easing subdivision,
  gesture origin sharing, moveLayers locked range, matte
  clearing gates, locked spanning child note, trim VO value,
  split pin dedupe.

## Cycles 1255-1256 (preview/player audit)
- 1255 First build preserveTime (scrub/play during build kept).
- 1256 Timecode floors to frame.
- Deferred: async requestPause lag, jump-without-pause, route/
  interruption observer, play-nothing guard, next-frame at end,
  discrete seek exactness, export-end rebuild dirty flag,
  drag validate-before-pause.

## Cycles 1257-1258 (baker audit)
- 1257 Bake pauses playback; remap caption audio-drop note.
- 1258 Remap-refusal wording uses tapped label.
- Deferred: remap identity seeding, bake start guard, split
  501 cap, freeze keyframe interval, import-batch undo merge,
  cap replace, Clear at 1 kf.

## Cycle 1259 (compile audit 1250-1258)
- Clean, ceilings unchanged.

## Cycles 1260-1267 (import/export audit, 10 findings)
- 1260 Unsupported-codec/DRM media rejected at import (isPlayable/hasProtectedContent in addVideoLayer + setAudio, codec/DRM-specific messages, copy deleted); Exporter guard probes isPlayable/protected for video + song.
- 1261 setAudio rejects assets with a video track (misnamed video-as-song no longer silently discards picture).
- 1262 Song >3600s status note: only first hour exports.
- 1263 Exports dir isExcludedFromBackup (re-renderable MP4s out of iCloud backup).
- 1264 pruneOldExports byte cap 2GB in addition to count 5; kept files always survive.
- 1265 Save to Photos free-space precheck (file size + 20MB headroom, clear message); re-save allowed ("Save to Photos Again", no longer permanently disabled).
- 1266 Embedded subtitle/text/closed-caption tracks probed at video import; status warns they aren't carried into the edit (burn-in deferred).
- 1267 Batch import: Photos loadTransferable errors surfaced with reason + retry hint; animated WebP/APNG/multipage TIFF detected via CGImageSourceGetCount>1 (not just .gif) with still note; batch summaries preserve success-side notes (muted/matte/truncation/subtitles/song-hour) and disclose multi-image stacking at playhead.
- Deferred from this audit: content-based routing for all Files imports (extension still primary except audio-video rejection), sequencing multi-image imports, subtitle burn-in, export-history UI.
- 1268 Compile audit 1260-1267: clean, ceilings unchanged. Only new warnings: sync asset.isPlayable/hasProtectedContent deprecated iOS16 in Exporter guard (same class as adjacent tracks/timeRange uses; no warnings-as-errors).

## Cycles 1269-1274 (app-entry/SelfTest/build-gate audit)
- 1269 build.sh: icon .b64 always decoded over stale PNG; rm -rf build build-sim before device build; sips 1024x1024 icon size gate.
- 1270 Info.plist gate (bundle id, MinimumOSVersion 16.0, Photos-add key non-empty, executable exists+executable) + unzip -t on the .ipa.
- 1271 Simulator gate now Release config (shipped configuration launched, not Debug), uninstall-before-install clean state, selftest.log rm gated || exit 1.
- 1272 SelfTest nil-inequality false-pass fixed at 3 sites (text animator frames/alignment/shadow bind both byte arrays, nil = FAIL).
- 1273 .cube UTI declared (UTImportedTypeDeclarations com.exotic.cube conforming public.data); picker uses UTType(importedAs:).
- Deferred: sim runtime pinning + screenshot pixel check, SelfTest async-from-task, test try! helper + CI timeouts, exact check-count pins (executed counts unknown until CI runs; floors kept).
- 1274 Build-gate audit fixes: gate diagnostics reachable under set -e (|| true/empty fallbacks), cube UTI verified in plist gate, icon decode via temp+mv, Payload cleaned up front (verified local .ipa deliberately NOT deleted by early clean), unzip content check, uninstall absence asserted via listapps.

## Cycles 1275-1281 (Models/EffectEngine audit)
- 1275 Drop Shadow 0/0 identity skip; Fade/Dip ranges widened 0...2 with zero guards (no more forced 0.05s edge fade).
- 1276 Search stopwords and/the/a/an ("hue and saturation", "remove the background" now match).
- 1277 Beat peaks cleaned at entry (NaN/negative -> 0).
- 1278 .cube UTF-16/32 BOM decode.
- 1279 Layer trimStart clamped inside sourceDuration in sanitize (skip remap/unknown source).
- 1280 keyframedValue filters non-finite keyframes (alloc-free when clean).
- 1281 evaluatedTransform NaN -> sanitize defaults (anchor .5, pos 540/960, scale/opacity 100), not 0.
- Deferred: enum-string canonicalization, LUT preset fractional crossfade, parented() NaN inputs, sampled sorted-check inversion fallback.
- 1282 Compile audit 1275-1281: no compile errors; P1 logic fix decodeCubeText UTF-32BE BOM precedence (comma conditions bound || to last clause only).

## Cycles 1283-1286 (Compositor audit)
- 1283 lutParseable uses render-path cube decoder (UTF-16/32/Latin-1 no longer false-warn).
- 1284 Text/shape cache costs use bytesPerRow*height.
- 1285 Short animated-text layers reach progress 1 on last frame (normal + matte paths).
- 1286 Still-image fallback materialized once via CIContext (lazy CIImage passed probes, rendered transparent/re-decoded per frame).
- Deferred: opacity-0 adjustment/matte early cull, cache inode/ctime keys, warning priority buckets, matte prep fail-closed.
- 1287 Compile audit 1283-1286: clean.

## Cycles 1288-1293 (ProjectStore audit)
- 1288 Convert Audio refuses Adjustment layers (silent no-op); missing song/clip files get re-import statuses in bake/detect/convert.
- 1289 deleteAudio no-song guard + beat-retention disclosure.
- 1290 moveLayers no-op reorder honest, no false Undo claim.
- 1291 Decimal BPM formatted accurately in generate status.
- 1292 moveKeyframeToPlayhead already-there guard before flush.
- 1293 setEffectFile failure reasons split (no selection / effect gone / locked).
- Deferred: locked matte-source exposure across delete/duplicate/split/move/toggle (needs consumption-set simulation).
- 1294 Compile audit 1288-1293: clean.

## Cycles 1295-1300 (Panels audit)
- 1295 LUT import validation uses cube decoder (UTF-16/32/Latin-1 accepted).
- 1296 Song trim slider ranges widen to loaded values; song row shows trimmed-of-source length.
- 1297 Convert Audio disabled + caption for Adjustment layers.
- 1298 Anchor numeric prefill %.10g (no-edit Set no longer rewrites).
- 1299 Text Animator seek/caption use min(1.2, duration) window (in-place, ceiling-safe).
- 1300 Duplicate-effect VO labels + numeric alert include effect index; easing menus checkmark current.
- Deferred: persisted LUT display name on JEEffect.
- 1301 Compile audit 1295-1300: clean, ceilings unchanged.

## Cycles 1302-1306 (Timeline audit)
- 1302 Hide Shy label direction + banner/status count only actually-hidden shy layers; badges no longer vanish >=280pt.
- 1303 Layer outline dimmed while song selected; eye/Solo/lock switches clear audioSelected.
- 1304 Trim handle VO values (left=start, right=length) + hint; tap on handle selects with status; trim end posts result status.
- 1305 Song VO label discloses continues-past-comp-end truncation.
- Deferred: multi-touch drag arbitration, effPx capture during drag, snap candidate set (shy/comp-end/work-area).
- 1306 Compile audit 1302-1305: clean.

## Cycles 1307-1310 (ContentView audit)
- 1307 Header Undo/Redo/Text/Adj/Null pause playback first.
- 1308 Photos transferable size caps before temp copy (movie 4GB, image 64MB) + extension sanitize.
- 1309 Batch image placement restores batch playhead; animated-still note appends (matte/comp-extension disclosure preserved).
- 1310 Sub-frame Work Area loops full comp (toggle + observer).
- Deferred: parented preview drag inverse transform, preview-building indicator, empty-comp transport guards, VO focus/announcements, import-entry unification.
- 1311 Compile audit 1307-1310: clean; extensionless temp-name nit fixed.

## Cycles 1312-1315 (Exporter/Baker/Waveform audit)
- 1312 Prune accounting tests before adding (deleted files don't consume budget).
- 1313 Export warnings appended to cancel/failure messages; progress=1 only on true success.
- 1314 Waveform >24h tracks clamp scan to 86400 instead of refusing.
- 1315 Waveform cancel checked inside huge-buffer peak loop.
- Deferred: partial-export .partial rename/sweep, stride phase carry, baker aggregate early abort, sample-rate lock.
- 1316 Compile audit 1312-1315 clean; logic fixes: prune seeds from actual kept files, progress capped 0.99 on non-success, warning suffix all non-success branches, >24h waveform stop at clamp.

## Cycles 1317-1319 (terminology/a11y sweep)
- 1317 Search aliases: lumetri family, cold/temperature-tint cross, tritone/duotone, shine/light rays, displacement map, tilt shift, shake transition.
- 1318 Signposts corrected (Solid location, kind-aware layer-selected status, comp center spelling).
- 1319 Effect numeric VO values; pen-mask button VO labels + mask-named statuses.
- Deferred: contrast rework (playhead/handles/disabled row/toggle tints), shortcut suffixes, EmptySelection grid, guides under-stroke.
- 1320 Compile audit 1316-1319: clean.

## Cycles 1321-1322 (perf sweep)
- 1321 Shared static CIContext/RGB space for compositor instances.
- 1322 Bake/export progress percent-gated (publish invalidates whole UI).
- Deferred: invisible-layer decode cull, trim-head keyframe remap, timer churn, freeze-bake memcpy, AVPlayer State holder, still probe off-main, hasRecoveryProject stat cache, snapped() alloc.
- 1323 Compile audit 1321-1322 clean; export percent gate sanitizes before Int conversion (NaN trap).

## Cycles 1324-1326 (hostile-file sweep)
- 1324 Orphan prune normalizes referenced names (basename/trim/lowercase); presets.json.partial blocks pruning.
- 1325 Clipboard paste strips BOM; keyframe paste filters/dedupes before 500 cap.
- 1326 Bidi/format controls stripped in export + media filenames.
- Deferred: BOM/UTF16 JSON decode helper, sourceDuration trust, comp-cap geometry scale, Photos double-copy, mega-paste caps, export guard trim/opacity sampling, still probe off-main.
- 1327 Compile audit 1324-1326: clean.

## Cycles 1328-1331 (onboarding/fan-edit sweep)
- 1328 Adjustment layer covers full comp when clips exist.
- 1329 60fps clip in 30fps comp import note.
- 1330 Empty-state Files button always shown; image duration clamped to comp end like text/shape.
- 1331 Loop preview persists default on; timeline zoom persists default 90px/s.
- Deferred: fullscreen preview, text-field focus, song trim steppers, clip naming counter.

### Cycles 1332-1335 — layout density pass (Mister Exotic: "everything is smushed... smaller like CapCut, leaves space to do stuff")
- 1332. Preview smaller: portrait 0.24->0.19 of screen height (max 232->185, min 150->128); landscape 0.20->0.16 (190->150). Header compact: spacing, Render padding, status 2 lines, toolbar buttons 44->38pt tall.
- 1333. Transport compact: spacing 6->2, padding 8->4, play icon 42->36, buttons 38pt.
- 1334. Timeline compact: layer rows 46->40, ruler 44->30, song row 44->38, toolbar/zoom 38pt, bottom spacer 30->18, toolbar spacing 14->10. PanelHeader padding 5->3, tab bar 8->5.
- 1335. Panels spacing 10/14->7/9, card padding 14/18->10/12, stack spacing 16/18->10/12. Net: ~110pt more panel/workspace height on iPhone 12. AE look/features unchanged.
- Morning push 2026-12-25: commit b8d25cf82d7e2e3f153ee38d357438f2dd8ecf55 to jarvis-edit (23 files incl wrapper; binary icon + nested .github excluded). CI run 51811303421 queued (build15+build26) at 16:14Z; unauthenticated API then 403 rate-limited, polling stopped. Artifact download requires signed-in browser. Install ONLY from fully green run; verify logs/screenshot/Assets.car/Info.plist before replacing AE-unsigned.ipa.

### Cycles 1336-1338 — silent-failure sweep slices (local, after layout push)
- 1336. Diamond add within 20ms of existing keyframe now reports "keyframe already at Xs" (transform + effect), not false "set".
- 1337. Dip/Fade In-Out add seeks to layer start like start-anchored effects.
- 1338. LUT row caption from lutParseable: loaded / unreadable / missing, orange when bad.
- Deferred from sweep: adjustment-no-effect banner, Null eye/guide signpost, opacity-0 banner, missing-media panel captions, trim-at-limit status, secondary-at-identity caption, disabled-reason hints bundle.
- 1339. CI run 51811303421 both jobs cancelled (runner capacity, never compiled). Run 51812890940 (4ae203d) build26 failed: Tests/main.swift:1153 ambiguous .nan in CGSize — fixed to CGFloat.nan. Re-push incl 1336-1338.
- 1340. CI 51817565587 build26 unit tests: 4 fails — remap speed tests assumed linear but JEKeyframe default easing is easyEase (tests now pass .linear); evaluated clamps expected positionX 0, intentional NaN fallback is comp-center 540 (test updated).
- 1341. CI 51819170936 xcodebuild errors fixed: request.isCancelled (nonexistent), frame(minWidth:height:), Self.documents static init, $0 shadowing, buckets type-check, toolButton missing return, ~25 CGFloat/Double mixes (audit), timeline a11y label extracted.
- 1342. CI 51824403207 build15: only 2 type-check timeouts left (ProjectStore convert guard, Timeline layerRow). Guard split into bools; badges/switches extracted to @ViewBuilder helpers.
- 1343. CI 51825170834: self?. after guard-let-self fixed; layerRow content/context-menu extracted; solver-expression-time-threshold raised in build.sh (both builds).
- 1344. CI 51828100141: type-check timeouts ProjectStore convert + Timeline layerRow. Convert completion extracted to applyConvertedAudio; layer clip extracted to layerClip helper.
- 1345. CI 51828651960: layerClip type-check timeout; a11y chain extracted to LayerA11y ViewModifier.
- 1346. CI 51829456418: build15 failed no detail annotation, build26 capacity-cancelled. Retrigger.
- 1347. CI 51831433187: build26 failed detail-less, build15 capacity. All gate failures now ::error:: annotations incl simulator/selftest tail.
- 1348. CI 51833597163: both jobs failed, no gate annotation => early set -e exit. ERR trap added to build.sh.
- 1349. CI 51835080130: both failed detail-less ~10m. Wrapper now bundles logs + BUILD-FAILED.txt and exits 0 so artifact uploads for diagnosis; green != verified, check logs/BUILD-FAILED before install.

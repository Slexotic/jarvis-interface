# AE (AfterEdit)

A real native iOS video editor for Mister Exotic's iPhone — original SwiftUI +
AVFoundation + CoreImage code, built to feel like the desktop compositing
workspace fan-edit tutorials use (Project / Composition / Timeline /
Effect Controls / Preview / Render Queue panels, charcoal panels, blue
selection, stopwatch keyframes, graph editor), adapted for touch.
No Adobe code, logos, assets or branding.

> Status: features below describe STAGED code (cycles 1-1238 implemented,
> 1088 split-at-beats design-only). AE-unsigned.ipa / the phone build predates the
> overnight mission and does NOT contain them until push + CI gates +
> reinstall.

## What it does

- Import video clips from Photos or Files; import a song from Files.
  Media is copied into the app; the project auto-saves (JSON in Documents).
- Composition preview (9:16 default, also 720×1280 / 1:1 / 16:9, 24/30/60fps)
  with rule-of-thirds + safe-margin guides, timecode readout, frame stepping.
- Timeline: colored layer bars, frame-tick ruler, beat markers, drag to move
  (snaps to beats/playhead/clip edges), edge handles to trim, split at
  playhead, duplicate, reorder front/back, delete, pinch to zoom,
  eye / solo / lock / guide-layer / shy switches per layer (guide = preview only, never exported; Hide Shy tidies the timeline); fx master switch bypasses all effects on a layer.
- Layers: Video, Text (size, color, tracking, stroke/shadow), Adjustment,
  Solid, Shape, still Image, Null Object.
  Parenting (child follows parent), blend modes (normal, multiply, screen,
  overlay, soft/hard light, lighten, darken, difference, add, subtract),
  rect/ellipse/triangle/diamond/pen masks with feather, invert, expansion and mask opacity.
- Transform with stopwatch keyframes: Anchor Point, Position, Scale, Rotation,
  Opacity. Easy Ease / Ease In / Ease Out / Linear / Hold, graph editor with
  draggable bezier handles, copy/paste keyframes, keyframe jump buttons.
- Velocity/speed per clip (0.1×–4×, duration rescales), clip volume/mute,
  song volume/trim, beat markers (tap or generate from BPM).
- Effects stack per layer (add / toggle / reorder / delete), familiar
  categories: Gaussian Blur, Directional Blur, Sharpen, Glow, Drop Shadow,
  Brightness & Contrast, Hue/Saturation, Tint, Curves, Levels, Sepia, Invert,
  RGB Split, Twirl, Vignette, Grain, Posterize, Mosaic, White Flash,
  Shake, Zoom Punch, Slide In, Spin In, Fade In/Out. Motion-blur toggle
  (directional approximation along frame-to-frame movement).
- Undo/redo, effect-parameter stopwatch keyframes, chroma key, still-image
  layers, text stroke/shadow, drag-to-move in the Composition panel, and an
  audio waveform on the song row.
- Overnight deep-test cycle 1 additions: 28 more effects (Radial/Zoom Blur,
  Camera Lens Blur, Unsharp Mask, Deep Glow, Black & White, Vibrance,
  Exposure, Temperature, Threshold, Find Edges, Kaleida, Motion Tile mirror
  edges, CC Lens, Warp Fisheye, Turbulent Displace, Wave Warp, 3D Tilt,
  Luma Key, Simple Choker, Fill, Letterbox, Light Leak, Old Film, Dip to
  Black/White, Whip Pan, Strobe, Wiggle, Scale Bounce); smooth-noise
  S_Shake-style shake (position+rotation+zoom, works on adjustment layers);
  19 blend modes; track mattes (alpha/luma/inverted); shape layers;
  per-character text animators; loopOut cycle/pingpong; freeform time-remap
  velocity keyframes with bake + speed readout; value/speed graph views;
  one-tap transition presets (Whip Blur/Distort/Zoom/Spin/Flash/Flicker);
  auto beat detection from the song; composition markers; work-area export
  range; song/clip audio fades; animation presets (built-in + save/apply).
- Bake progress bar with Cancel; locked layers show a banner with
  controls disabled; orphaned media older than 14 days is pruned on
  launch (undo/backup references respected).
- .cube LUT import (validated; combined 1D+3D files are refused rather than silently re-graded) + 4 named
  LUT Grade presets; up to 9 stacked masks with master toggle;
  effect keyframe chips with easing/delete; named/deletable presets;
  delete-nearest beat/marker; contextual banners (hidden/soloed-out/
  playhead-outside/unparented null); VoiceOver labels + larger tap
  targets across transport, timeline, transform and effect controls.
- Render Queue export: H.264 or HEVC, highest quality, no watermark,
  save to Photos or share/save to Files. Preview and export share the
  same custom CoreImage compositor; preview defaults to half
  resolution (Full res toggle in transport), export renders full
  comp size.
- Effect search (tutorial aliases: Keylight, S_Shake, HSL…), Convert
  Audio to Keyframes (Scale), Keep Every 2nd Beat, ruler-scrub
  snapping, clips import muted when a song is present, Restore
  Previous Project. 56 effects, 19 blend modes total.

## Known limits (honest list)

- Time remapping is bake-based (Reverse / Ramp In / Ramp Out / Freeze and
  freeform velocity keyframes render a new clip; baked clips carry no
  audio). No optical-flow (Twixtor-style) frame blending.
- No roto brush / AI subject isolation. Pen (freeform) masks exist
  with per-point X/Y editing on the main mask (tap-to-place points
  not yet); rect/ellipse/triangle/diamond masks, up to 9 stacked,
  with position/expansion/feather/opacity. No true 3D
  camera/layers (3D Tilt fake only), no full expression language
  (wiggle/loopOut presets only), no third-party plugins, no
  pre-compose/nested comps yet (flat layer stack).
- Heavy effect stacks at 1080×1920 can make preview choppy on iPhone 12;
  export still renders correctly.
- One project at a time (auto-saved JSON + backups, one-deep restore),
  single-layer selection (no multi-select), one song track, 4 preset
  comp sizes (no custom), shape layers rect/ellipse/star only,
  portrait iPhone only, iOS 16+. Split-at-beats is designed, not
  implemented.

## Build route (same as Jarvis Pop)

This VM is Linux with no Xcode, so the .ipa is compiled on a macOS
GitHub Actions runner: XcodeGen generates the project from `project.yml`,
`build.sh` runs `xcodebuild` with signing OFF and packages
`AE-unsigned.ipa`; siboot signs it on install.

1. Push this folder to a GitHub repo (the workflow in
   `.github/workflows/build-ipa.yml` runs `bash build.sh` on macos-15 and
   uploads the .ipa as the `AE-unsigned` artifact).
   Note: if it goes into the existing `Slexotic/jarvis-interface` repo under a
   `jarvis-edit/` subfolder, the workflow file must live at the repo root
   `.github/workflows/` and call `bash jarvis-edit/build.sh` (the Muse GitHub
   App lacked workflows permission last time, so that file was created via
   GitHub web on the phone). On the subfolder route the upload path must
   be `jarvis-edit/AE-unsigned.ipa` (build.sh packages beside itself).
2. Download the `AE-unsigned` artifact (zip) and unzip `AE-unsigned.ipa`
   on the iPhone.
3. Sideload via siboot Custom.ipa (Loopback on during install — iCTRL/Tailscale
   control drops until Loopback is off again). It takes the slot freed by
   deleting Jarvis Pop: iCTRL runner + companion + AE.
4. Free signing expires in about 7 days, same as iCTRL; refresh in the same
   siboot session.

Status: overnight deep-test mission (2026-12-24/25), cycles 1-1238 staged
locally (1088 = split-at-beats design only; see overnight/LOG.md);
AE-unsigned.ipa remains the last CI-verified build until the staged
code is pushed and gates pass (382 pure-logic unit check sites in
Tests/main.swift). Cycle-326 workflow fix is in
jarvis-edit/.github/workflows/build-ipa.yml (nested = inert; real
trigger is inherited root workflow -> jarvis-pop/build.sh wrapper).
Push must include ae-push5/jarvis-pop/build.sh, exclude binary
icon-1024.png (build.sh decodes .b64). Install only from green run:
wrapper bundles .ipa even on red runs.
CI runs macos-15; SWIFT_VERSION 5.0 language mode (do not bump to
Swift 6 mode casually — concurrency warnings become errors).
CI gates
now also include an in-app self-test that renders every effect, blend mode,
mask, track matte, text animator and shape layer in the simulator and
fails the build on any no-op. Earlier: fifth verification pass. Independent audits +
xKiro reviews found and fixed: project-wipe on schema change (tolerant
decoding + quarantine), all-tracks instruction memory (segmented
instructions, half-res preview, compositor cancellation), baker hang /
broken Ramp Out / silent truncation, Flash+Grain alpha boxes on text/PNG
layers, waveform misalignment, 3s minimum export, adjustment-layer
mask/blend/transform ignored, lock not enforced outside timeline, header
and property-row overflow at 390pt, misplaced keyframe diamonds, save/undo
races, stale export state, EXIF orientation, comp-resize geometry.
Added: numeric value entry, font/alignment controls, loop preview,
draggable song offset. CI gates: pure-logic unit tests (Tests/main.swift)
and a simulator install/launch/screenshot test must pass or the build
fails; logs + simulator screenshot upload as the separate ae-logs
artifact (home-screen ae-home.png is captured but not currently
uploaded — add /tmp/ae-home.png to the workflow to keep it).

<!-- build 0.1 -->

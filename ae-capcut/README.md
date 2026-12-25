# AE Cap — CapCut-look copy of AE

Same engine and every feature as AE (AfterEdit); only the layout changed:
big preview on top, timeline strip under it, CapCut-style bottom tool row
(Edit, Audio, Text, Overlay, Effects, Adjust, Keyframe, Beat, Project,
Export) opening bottom sheets. Display name "AE Cap", bundle
com.exotic.afteredit.cap. Original AE (branch jarvis-edit) is untouched.
Note: free signing holds 3 apps (iCTRL runner + companion + AE), so
installing AE Cap means temporarily swapping one out.

---

# AE (AfterEdit)

A real native iOS video editor for Mister Exotic's iPhone — original SwiftUI +
AVFoundation + CoreImage code, built to feel like the desktop compositing
workspace fan-edit tutorials use (Project / Composition / Timeline /
Effect Controls / Preview / Render Queue panels, charcoal panels, blue
selection, stopwatch keyframes, graph editor), adapted for touch.
No Adobe code, logos, assets or branding.

## What it does

- Import video clips from Photos or Files; import a song from Files.
  Media is copied into the app; the project auto-saves (JSON in Documents).
- Composition preview (9:16 default, also 720×1280 / 1:1 / 16:9, 24/30/60fps)
  with rule-of-thirds + safe-margin guides, timecode readout, frame stepping.
- Timeline: colored layer bars, frame-tick ruler, beat markers, drag to move
  (snaps to beats/playhead/clip edges), edge handles to trim, split at
  playhead, duplicate, reorder front/back, delete, pinch to zoom,
  eye / solo / lock switches per layer.
- Layers: Video, Text (size, colour, tracking), Adjustment, Solid, Null Object.
  Parenting (child follows parent), blend modes (normal, multiply, screen,
  overlay, soft/hard light, lighten, darken, difference, add, subtract),
  rect/ellipse masks with feather, invert and mask opacity.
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
- Render Queue export: H.264 or HEVC, highest quality, no watermark,
  save to Photos or share/save to Files. Preview and export share the exact
  same custom CoreImage compositor, so what you see is what renders.

## Known limits (honest list)

- Time remapping is bake-based (Reverse / Ramp In / Ramp Out / Freeze render
  a new clip; baked clips carry no audio). No freeform time-remap keyframe
  graph, no optical-flow frame blending.
- No roto brush / AI subject isolation, no pen-tool custom mask paths
  (rect/ellipse masks with position/expansion/feather), no 3D camera/layers,
  no expressions, no third-party plugins, no per-character text animators,
  no pre-compose/nested comps yet (flat layer stack), no track mattes yet.
- Heavy effect stacks at 1080×1920 can make preview choppy on iPhone 12;
  export still renders correctly.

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
   GitHub web on the phone).
2. Download `AE-unsigned.ipa` on the iPhone.
3. Sideload via siboot Custom.ipa (Loopback on during install — iCTRL/Tailscale
   control drops until Loopback is off again). It takes the slot freed by
   deleting Jarvis Pop: iCTRL runner + companion + AE.
4. Free signing expires in about 7 days, same as iCTRL; refresh in the same
   siboot session.

Status: fifth verification pass (2026-12-24 night). Independent audits +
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
fails; screenshot + logs are bundled into the artifact for inspection.

<!-- build 0.1 -->

<!-- CI retrigger 2 -->

<!-- CI retrigger 3 -->

# CapCut feature inventory (researched Dec 2026) → Cap coverage

Sources: capcut.com iOS/Pro pages, 2026 reviews/pricing comparisons
(Pro $19.99/mo, 1,200 AI credits, 1TB cloud, 4K/60 watermark-free;
Standard ~$9.99 mobile; premium templates/effects/transitions/music,
auto captions, motion/camera tracking, AI avatars/generation Pro-locked).

## Core editor
- Multi-track timeline, trim/split/merge/duplicate/delete/reorder — Cap: main track + overlay/text/sticker/caption rows + music + voice rows (timeline scrolls vertically when many lanes overflow; multi-pick imports are one undo step and run one batch at a time, failed picks leave no orphan files); split (exact spans incl curve-speed, split-at-beats), merge with next (same source, contiguous, matching settings), duplicate/delete/reorder/trim/speed.
- Keyframes (position/scale/rotation/opacity) — Cap: clips + overlays, add at playhead, interpolated; transform sliders (Edit/Keyframe/Text/Sticker) read/write the value at the playhead, writing a keyframe there when keyframes exist; clip position X/Y sliders included.
- Speed: normal 0.1–10x, curve (Montage/Hero/Bullet/Flash/Ramp/Smooth), reverse, freeze — Cap: all.
- Transitions library — Cap: 19 kinds, duration control, between-clip diamond.
- Animation In/Out/Combo — Cap: 13 kinds on clips + overlays, in/out duration slider (0.1–2s, clamped to item), combo loops ping-pong.
- Filters / Adjust (brightness contrast saturation exposure temp tint hue sharpen vignette grain fade HSL-ish) — Cap: 20 filters + full adjust sliders, apply-to-all.
- Effects (video/body) — Cap: 24 effects incl blur/glow/shake/zoom punch/glitch/RGB/old film/light leak/strobe/mirror/kaleidoscope/fisheye/twirl/mosaic/posterize/invert/letterbox/chroma/sharpen/dreamy + retouch/relight/person cutout.
- Mask (rect/ellipse/split, feather), chroma key, blend via opacity — Cap: mask+feather, chroma hue key, person segmentation cutout (Vision).
- Canvas ratios 9:16/16:9/1:1/4:5/4:3/3:4/2.35:1, background blur/color, Fill (crop) vs Fit (whole clip over background) framing — Cap: all, plus custom background color picker; PiP always fits whole source.
- Overlay (video/photo/text/sticker/shape), PiP position/scale/rotation — Cap: overlay import as clip, text/sticker/shape overlays draggable on the preview canvas (tap select, drag move with center guides, pinch scale, two-finger rotate, selection box; keyframed items get a keyframe at the playhead) plus sliders/keyframes. Transition audio crossfades over the overlap.
- Text: fonts/styles/templates/animation/stroke/shadow/background/spacing — Cap: 6 font families, 10 style presets (applied preset highlights on the selected text), animation, stroke/shadow/bg/spacing. Tool-sheet headers name the selected clip/overlay and wrap status text; effect/filter picks at intensity 0 restore a visible amount.
- Stickers — Cap: SF Symbol + emoji sticker catalog (own/system, not CapCut assets), aspect-fit rendering; shapes (rect/ellipse/triangle/line) style in the Stickers tab (kind/color/position/scale/rotation/opacity/duplicate/delete); overlay Duplicate works for text/sticker/shape/caption.
- Audio: music import, volume/fade/trim/speed, voiceover record (elapsed timer, lands at record-start playhead), beat markers manual (tap toggles, clear-all)/BPM/auto-detect, slider drags are single undo steps, clip volume/mute/fades, auto-ducking music under voice (level slider, preview+export) — Cap: all, plus stacked extra audio clips (SFX/second music/voiceover/TTS stack on their own lanes instead of replacing; timeline drag/trim + full controls each); SFX synthesized in-app (pop/whoosh/riser/impact/ding) instead of CapCut library.
- Captions: auto captions (speech, source picker: voice/stacked voice/music/stacked audio/each clip), caption styles, manual captions, SRT/WebVTT import/export, karaoke word-highlight captions — Cap: Speech framework auto captions from music/voice/clip audio + caption style presets + manual captions + SRT/WebVTT file import (replaces captions) and export via share sheet + karaoke highlight (spoken word lights up, timing proportional to word length; not speech-aligned per word).
- Text-to-speech voices — Cap: system voices with a voice picker (current-language + English voices, persisted choice, preview button), rate/pitch, rendered to voice track; script-to-video uses the default voice.
- Templates — Cap: own template presets (Beat Cut/Glow/Caption/Velocity/Cinematic) applying ratio/filter/effect/transition/text with explicit amounts (stale intensity-0 no longer hides them), PiP styled too, Beat Cut detects beats and splits on them, re-apply is a no-op; NOT CapCut's template/asset/music library (copyrighted service content).
- Auto cut / beat sync — Cap: split-at-beats, auto beat detection.
- Script to video — Cap: script lines → timed captions + TTS voice + gradient background.
- Long video to shorts — Cap: split clip into 30s timeline parts (tail kept, speed/reverse/curve-aware).
- Export 720/1080/4K, fps, no watermark — Cap: 720/1080/2160 (short side, persisted choice), export-sheet 24/30/60 fps picker (persisted), output dimensions + rough size estimate shown, stale previous export labelled after edits/settings change, missing-frame exports fail, never watermark, share/save Photos.
- Projects: save/open/duplicate-ish, autosave — Cap: local saved projects list with home search, row ellipsis menu (open/rename/duplicate/delete), working header search/bell/settings controls; home quick actions (Photo editor starts a photo project importing a main clip; Auto captions/Text/Sounds route to adding a clip first when the project has none).

## Honest gaps (cannot honestly replicate in a sideloaded offline app)
- CapCut's 12M-asset library: their templates, music/SFX catalog, sticker packs, fonts, transitions/effects packs (copyrighted assets + licensed music).
- Cloud AI generation: Seedance text/image-to-video, AI avatars, AI image generation/inpainting, Edit Pilot agent, AI credits system.
- 1TB cloud storage / cross-device sync / team collaboration.
- Camera/motion tracking (manual keyframes instead), vocal isolation, voice cloning, video translator dubbing, AI relight/upscale models (approximated with filters + 4K render), retouch face model (approximated smoothing).
- Trending template feed / social graph / TikTok account integration.

# Jarvis Pop (prototype scaffold, 2026-12-22)

Goal: say "Hey Jarvis", a blue Siri-style Jarvis orb pops up in the corner of the
iPhone (Home Screen or any app), and you talk to it there.
Look (his reference photo, 2026-12-22): glossy glass sphere, dark interior,
smoky curling wisps, glowing center core, strong highlights — recolored blue/cyan
(original was purple/gold). Approved mockup: assets/media-generation-jarvis-orb-blue-*.webp;
orb asset cropped to JarvisPop/jarvis-orb.png. Small circular orb floating (gentle
bob) in the TOP corner (top-right, not bottom), spring pop + blue glow on wake.
First run: drag the PiP orb to the top-right.

## What Apple actually allows
- No third-party app can register a system wake word like Siri, draw an interactive
  overlay over other apps, or start listening from a killed state.
- Closest real design (this scaffold):
  1. Open Jarvis Pop once and tap **Start listening**. The orb automatically floats
     into a corner as a Picture-in-Picture window, and the mic stays hot in the
     background under the `audio` background mode (orange mic dot stays on, battery cost).
     The orb must already be floating: a background app cannot suddenly pop UI over
     another app or pull itself to the front when it hears the wake phrase.
  2. Go to the Home Screen or any app — the orb stays in the top corner (drag it, pinch
     to resize, swipe it to the edge to tuck it away). Rolling on-device speech
     recognition listens for "Hey Jarvis" (restarted before Apple's ~1 minute limit).
  3. On wake, while you stay in that app: the orb brightens/pulses, it answers
     "Yes, sir?", captures your next sentence, sends it to a free xKiro model with a
     Jarvis persona, and speaks the reply in a British voice. Recognition pauses
     while it speaks so it does not hear itself. Tap the orb only if you want the
     full Jarvis screen.
- If the app is swiped away or the phone reboots, reopen it and tap Start listening again.
- Sideloaded with a free Apple ID it uses 1 of 3 slots and expires in about 7 days,
  same as iCTRL/Stardive. Current slots: iCTRL runner + companion + Stardive, so this
  would replace Stardive.
- The brain in the app is a free xKiro model, not Muse/Jarvis in this chat: no Muse
  memory, tools, or phone control in v1. Phone actions via the iCTRL runner are phase 2.

## No-slot alternative (today)
- Shortcut named "Jarvis" that opens Muse, triggered by "Hey Siri, Jarvis",
  Back Tap (double tap), or an AssistiveTouch floating corner button whose
  single-tap runs the Shortcut. Real Jarvis, no expiry, but the wake phrase
  starts with "Hey Siri".

## Build route (no Mac at home)
This VM is Linux with no Xcode and no GitHub login, so the .ipa cannot be compiled here.
`.github/workflows/build-ipa.yml` builds an unsigned .ipa on a macOS GitHub runner
(XcodeGen + xcodebuild, signing off); siboot signs it on install, same as Stardive/Poki.
Needs: a GitHub account/repo to run the workflow, then siboot Custom.ipa install.

Status: scaffold written, not yet compiled or device-tested. Expect a fix-up round
after the first CI build.

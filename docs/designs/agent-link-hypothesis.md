# Agent Link: anchored hypothesis (brainstorm input)

**Date:** 2026-12-10. Repo: Heron, a local-first personal AI agent for macOS. Rust core (`src/`), SwiftUI app (`macos/HeronMac`) talking to the core over loopback HTTP + SSE (`heron-cli serve`). Slint desktop is legacy and gets nothing new.

## The idea

One Settings toggle, "Agent Link". When on, the agent (whatever the owner named it) uses the Mac's camera, microphone and speakers to notice the owner at the desk, listen, speak in a natural local voice, and speak first for a few important events, without the owner typing.

## Decisions the owner already made

1. **Trust of hands-free speech.** Speech is trusted as the owner's only when the camera sees the owner's enrolled face AND the voice matches the owner's enrolled voice (owner was told both can be faked). Everything else heard is outside content (taints the run: it can only ask or tighten, never loosen). Voice never approves anything. High-risk effects stay approved at the desktop only.
2. **When it listens.** Only while the camera sees someone at the desk. No always-on mic when nobody is there.
3. **Camera.** Presence is computed on the Mac; no image kept. One frame goes to the model (a cloud model is acceptable) only when the owner says "look at this".
4. **Speaking first.** Three triggers: morning brief the first time it sees the owner that day, a meeting in 5 minutes, urgent mail. At most 3 times an hour. Quiet hours apply. "Not now" mutes for an hour.
5. **Voice.** Kokoro bundled in the app (+~90 MB) as the default voice end to end. Offer to install `espeak-ng` (GPL, owner-installed, never bundled) for better pronunciation. Pocket TTS optional download. Voice picker with previews; per-agent voices already exist.

## Facts from the code today (main @ 28fa551b)

- The Mac app makes no sound: no audio output anywhere under `macos/`. Rust TTS (`src/speech.rs`, `src/kokoro.rs`, `src/pocket.rs`) fills an in-memory buffer (`src/voice.rs` `LiveVoice.playback`) that nothing plays. No model-download code. `packaging/macos/build-app.sh` builds the core without `--features kokoro`.
- Speech-to-text is Apple Speech on-device (`macos/HeronMac/Sources/HeronUI/Voice/SystemTalkCapture.swift`). Push-to-talk turns go through `chat.send` as trusted owner text. A separate in-flight PR (not this design) makes speech heard after the wake word outside content; this design builds on it.
- Wake word: `src/wake.rs`, text match over transcribed words, no approval variant. Not wired in Swift.
- Taint: `Session.tainted`, `Origin` (`src/agent.rs`), `Policy::decide` (`src/permissions.rs`), `review::tighten` (`src/review.rs`). `tests/security_invariants.rs` sweeps surfaces × modes × taint × effects and has stub surfaces `PhoneCall` and `Room`, capped at Ask.
- Proactive: morning brief and watchers (`src/brief.rs`, `scheduler_tick` → `notify` in `src/app.rs`), phone dedupe + quiet hours (`src/alerts.rs`).
- No camera code, no `NSCameraUsageDescription` (`packaging/macos/Info.plist`), no camera entitlement (`packaging/macos/Heron.entitlements`).
- An approved but unbuilt observation design (`docs/designs/heron-harness2.md` §8) puts observers in `macos/HeronMac/Sources/HeronCore/Observers/` with per-switch consent, a menu-bar "Pause observing", and stop-on-screen-lock. Agent Link should share that pipeline: one presence signal other features reuse.

## Open risks the brainstorm should stress-test

- On-device face identity and speaker verification: which models, licenses (many face-recognition weights are non-commercial), accuracy, enrollment storage.
- Listening "whenever someone is at the desk" with no wake word: which utterances are meant for the agent vs. phone calls and talking to other people.
- Heron hearing its own voice (echo) and its own reading of outside content aloud.
- Speaking private content aloud when another person is present.
- "Look at this" triggered by an untrusted voice sending a camera frame to a cloud model.
- Bundling an ONNX runtime for a universal (arm64 + x86_64) app.
- Battery/CPU cost of continuous presence detection and transcription.

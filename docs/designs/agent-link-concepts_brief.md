# Agent Link

* **Author:** fernandogarzaaa (brainstormed with Claude; six-lens Goldfish review)
* **Date:** 2026-12-10
* **Input:** [agent-link-hypothesis.md](agent-link-hypothesis.md). Code facts checked against main @ 28fa551b.

## Overview

One Settings toggle, "Agent Link", lets the owner's named agent notice the owner at the desk with the camera, listen with the microphone, answer out loud in a natural local voice (Kokoro, bundled), and speak first for three events: the morning brief, a meeting in 5 minutes, and urgent mail. Speech is trusted as the owner's only when the camera sees the owner's enrolled face and the voice matches the enrolled voice. Everything else heard is outside content. Voice never approves anything.

## Analysis

The review found the idea buildable, but not in the order the hypothesis implied, and found five ways it could break the security model.

**What does not exist yet.** The Mac app plays no audio at all. Rust text-to-speech fills a buffer that nothing plays, and `heron-cli serve` cannot reach a speaker. Bundled Kokoro would read letters instead of phonemes without espeak-ng (`src/kokoro.rs:38`), and espeak-ng is found through `PATH`, which a Finder-launched app does not have. Apple has no API that recognises a particular face or voice, so identity needs licence-checked ONNX models (candidates: YuNet + SFace for faces, CAM++/ERes2Net or WeSpeaker for voice; InsightFace/ArcFace weights are non-commercial and are out).

**How it could break the security model.**
1. **Heron can pass its own check.** If Heron reads an email aloud in Pocket's cloned `owner` voice while the owner is on camera, the speaker output comes back through the mic, matches face and voice, and the email's text becomes trusted owner speech. Fix: while Heron is playing audio and for 500 ms after, everything heard is outside content; playback and capture share one AVAudioEngine with Apple's echo canceller on; a transcript that closely matches what Heron just said is dropped; the cloned `owner` voice cannot be used while Agent Link is on.
2. **A trust verdict made in Swift, or a sticky "owner is here" flag, is too weak.** Fix: trust is decided per utterance in the Rust core. Swift sends evidence (face score, voice score, face count, the time span the face was seen, utterance start and end, enrollment version) to a new endpoint that is tainted unless every check passes. It never goes through `chat.send`.
3. **Taint is saved per conversation**, so one TV line heard at the desk would leave the owner's conversation able only to ask. Fix: unverified desk speech runs in its own short tainted session and is never merged into the owner's conversation. A verified turn never makes a tainted session clean.
4. **"Look at this" is not a tool call**, so the permission check never sees a frame going to the model. Fix: make it a tool, `camera_look`, classed as sending data out. An unverified speaker gets "Only the owner can ask me to look"; nothing is captured.
5. **`tests/security_invariants.rs` tests its own copy of the surfaces**, not production code. Fix: route desk turns through the real channel policy (`CHANNELS` already lists `room`, `src/permissions.rs:178`; `App::channel_policy`, `src/app.rs:1264`) with an Ask ceiling, and make the sweep call production code.

**Push-to-talk today.** While Talk is open, every utterance goes to `chat.send` as owner text (`VoiceStore.apply`). The owner's rule (trust only on face and voice match) applies here too, so this is work unit 1. Siri's "Ask Heron" (`AskHeronIntent` → `/api/ask`) is the same hole.

**The proactive triggers in code do not match the owner's decisions.** "Urgent" means the subject contains "urgent" or "asap" (`src/brief.rs:383`), so any sender can make Heron speak and use up the hourly budget, and urgent mail skips quiet hours (`src/alerts.rs:111`). The meeting window is 45 minutes, not 5 (`src/brief.rs:13`). The brief fires on the clock, not on first sighting. Desktop notifications check no quiet hours (`src/app.rs:1320`).

**Shipping.** `ort` (Kokoro), sherpa-onnx (Pocket) and fastembed can each bring their own ONNX Runtime. `heron-cli` runs under the hardened runtime, so a dynamically loaded runtime may fail library validation. Whether `--features kokoro` builds for `x86_64-apple-darwin` is unchecked. A universal app carries the runtime twice, so the size is more than 90 MB.

**Cost.** Use cheap signals first (screen lock, input idle time, lid), then face detection at 1-2 frames per second at low resolution, start the speech recogniser only while a sound classifier hears speech, and score the voice only when an utterance ends. The camera's green light stays on while presence is sampled.

## Goals vs. Non-Goals

* **In-Scope Goals:**
  * One toggle in Settings › Agent Link, with enrollment of face and voice, "Re-enroll", "Delete my face and voice data", and an obvious off switch in the menu bar.
  * Heron speaks replies aloud in the Mac app (Kokoro by default, system voice as fallback), with a voice picker and previews, per-agent voices, Pocket optional.
  * Presence on the Mac: listening only while someone is at the desk. No frame or audio stored.
  * Per-utterance trust in the core: owner-verified speech, otherwise outside content. Applies to Talk and Siri too.
  * Three spoken triggers with a 3-per-hour cap, quiet hours and a one-hour "not now".
  * "Look at this" as a permission-checked tool.
  * New invariants in `tests/security_invariants.rs` that exercise production code.
* **Out-of-Scope Non-Goals:**
  * Voice or camera approving any action. High-risk effects stay desktop-approved.
  * Storing audio, images or video. Sending continuous camera or microphone data anywhere.
  * Cloning any voice other than the owner's; using the owner clone while Agent Link is on.
  * Screen capture (separate roadmap item), the Slint desktop, iOS.
  * Harness2's sealbox ingest pipeline (Agent Link shares its consent, Pause and stop-on-lock controls only).

## Key Decisions & Staging for Next Steps

* **Owner decisions (2026-12-10):** trust only on face + voice match; listen only while someone is at the desk; presence on the Mac and one frame on request (cloud model acceptable); three spoken triggers, 3 per hour, "not now" = 1 hour; bundle Kokoro and offer espeak-ng as an owner-installed extra.
* **Order of work (each slice useful alone):** 1) spoken-turn trust in the core and Talk/Siri routed through it; 2) Swift playback of replies; 3) bundled Kokoro + universal ONNX spike; 4) voice picker with previews; 5) presence observer and controls; 6) spoken proactive triggers; 7) hands-free listening (outside content until identity ships); 8) identity enrollment and matching; 9) "look at this".
* **Shared pipeline:** Agent Link builds `PresenceObserver` in `macos/HeronMac/Sources/HeronCore/Observers/` with harness2 §8's consent, Pause and stop-on-lock. Presence is an in-memory signal. Harness2 1c and Ghost mode consume it.
* **Open product calls for the owner:** see the question that follows this brief in chat.

# Stage 5: Initial Zoom Out — agent-link.md (2026-12-10)

Reviewer: egm-zoom-out (fresh context). Findings and resolution.

| # | Sev | Finding | Resolution |
|---|---|---|---|
| B1 | 🔴 | Kill switch 409s `/voice/utterance` when Agent Link is off, but Talk and Siri route there and Agent Link is off by default | FIXED: switch gates only `source: "desk"`, `/presence` and `camera_look`; talk/siri always accepted as `Outside(no_evidence)` when off. Tests renamed. |
| B2 | 🔴 | "Image tool result" has no basis: `llm::Message.content` is `Option<String>`; no image input anywhere | FIXED: §8 adds a minimal image-input design (transient `images` on the next user-role message, data-URL encoding for OpenAI-compatible providers, CLI providers refuse, never persisted); U11 scope covers `src/llm.rs`. Owner chose this feature, so it stays. |
| M1 | 🟡 | Shipped `/voice/wake` + sticky `wake_listening` is a second spoken-word door; addressing prefix vs `wake_phrase` unclear | FIXED: `/voice/wake` and `wake_listening` retired in U1; addressing prefix = agent name or `wake_phrase`. |
| M2 | 🟡 | Identity spike comes after Talk is degraded; what Owner buys over Outside is unstated; no fallback | FIXED: spike U0 runs first, parallel with U1; §2 states what Owner buys; fallback stated. |
| M3 | 🟡 | G8 / `GET /api/presence` speculative | PARTLY: `GET /presence` dropped; SSE `presence` event kept (the coordinating session asked for one reusable signal; costs one event type). G8 reworded. |
| M4 | 🟡 | Four features bundled in one doc | CONTESTED: owner asked for one Agent Link design. Doc now names three phases with independent PR groups; each phase ships alone. |
| M5 | 🟡 | Brief may never fire if owner-present never happens | FIXED: clock path stays; presence only upgrades it to spoken before noon. |
| N1 | 🟢 | `LiveVoice::hear(trusted)` has no production caller | FIXED: dropped; barge-in rule lives in Swift `AudioOut`, from the verdict. |
| N2 | 🟢 | Altitude drops (frame rates, thresholds, API names) | DISMISSED: kept as starting values implementers need; CPU targets remain the contract (stated in §5). |
| N3 | 🟢 | `App::notify` quiet-hours line contradicts itself | FIXED: quiet hours live in `speak_first::decide` via `alerts::parse_quiet`; `notify` unchanged. |

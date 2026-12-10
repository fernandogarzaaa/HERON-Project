# Stage 8: Intermediate Zoom Out — agent-link.md (2026-12-10)

Reviewer: egm-zoom-out (fresh context), focused on changes made after stages 5–7.

| # | Sev | Finding | Resolution |
|---|---|---|---|
| 1 | 🔴 | After D2/D4, `Owner` unlocked almost nothing yet Phase 3 still builds identity | ESCALATED to owner as OQ4 with options; draft follows recommended (c): verified voice may change Heron's own notes/tasks/reminders without a click, all else asks |
| 2 | 🟡 | 500 ms window pointed the wrong way | FIXED: overlap `[start_ms - 500, end_ms]` |
| 3 | 🟡 | Presence `owner` boolean decided in Swift | FIXED: Swift posts `face_score` + `enrollment_version`; core applies threshold |
| 4 | 🟡 | Verdict-driven barge-in could never fire | FIXED: barge-in = stop command or Talk press; test renamed |
| 5 | 🟡 | Clock FFI in the wrong phase | FIXED: `clock.rs` moved to U9; presence uses core receive time |
| 6 | 🟢 | Room ceiling enforced three times | FIXED: hard cap in `channel_policy` only |
| 7 | 🟢 | Echo drop scope unclear | FIXED: desk only |
| 8 | 🟢 | Apple Mail clause describes nothing in core | FIXED: clause dropped; DMARC noted as defence in depth |
| 9 | 🟢 | Bookkeeping (T11, U4/U8w store, U1 scope, §ref, OQ order) | FIXED |

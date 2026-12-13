# Stage 7: Critic review — agent-link.md (2026-12-10)

Reviewers: egm-design, egm-structural, egm-style (fresh contexts, in parallel). Design blockers 1 and 2 were checked against `src/permissions.rs:480-560` and `src/app.rs:1264-1270` before fixing.

## Design
| # | Sev | Finding | Resolution |
|---|---|---|---|
| D1 | 🔴 | `camera_look` (NetworkEgress) is allowed untainted in every mode; the card never appears | FIXED: built-in once-only ask by tool name (step 4b) in every policy; test `camera_look_asks_in_every_mode` |
| D2 | 🔴 | Ask mode allows `LocalStateWrite` and untainted egress, and allow rules apply first, so "every change asks" was false | FIXED: `Policy::spoken()` step 4c — any mutate/send asks once, no allow rule or grant; test asserts per effect |
| D3 | 🔴 | Outside sessions could read memories/calendar aloud to a visitor or via Siri | FIXED: desk and Siri sessions refuse personal reads and carry no memories/profile; Talk keeps reads (owner at keyboard). Raised to owner as OQ3 |
| D4 | 🔴 | No liveness; replay of a video passes | FIXED by scope: `Owner` unlocks no change and no egress; U0 measures replay; stated in T2 |
| D5 | 🟡 | Presence is sticky | FIXED: 5 s heartbeat, stale after 12 s (T11) |
| D6 | 🟡 | Second look impossible | FIXED: tainted owner conversations may look (it asks every time) |
| D7 | 🟡 | Echo defences miss system voice | FIXED: fallback rendered through the shared engine; every engine posts `/voice/played`; Siri's own speech noted as uncovered |
| D8 | 🟡 | VIP `From` forgeable | FIXED: DMARC pass required; sources without headers are never spoken |
| D9 | 🟡 | Clock FFI, recognition latency, 1-sample face span | FIXED: `src/link/clock.rs` via libc; `STALE_MS` 10 s set by U0; ≥2 bracketing samples |
| D10-13 | 🟢 | `/ask` field, Shortcuts, wake test, room cap | FIXED all |

## Structural
| # | Sev | Finding | Resolution |
|---|---|---|---|
| S1 | 🔴 | "Not now" during playback could never work | FIXED: stop commands matched first, any voice, exempt from echo drop |
| S2 | 🟡 | No Risks section | FIXED: Risks and Mitigations added |
| S3 | 🟡 | Heading levels | FIXED |
| S4 | 🟡 | Threat-table test names unmatched | FIXED: table and units use the same names |
| S5 | 🟡 | Echo list depends on Kokoro | FIXED with D7 |
| S6-10 | 🟡 | L-5 notification, audit string, spoken replies, Siri in room, second look | FIXED |
| S11-20 | 🟢 | Prefixes, states, echo wording, L-3, kill switch, L-8, G2, period, Terms heading, PR 1 wording | FIXED |

## Style
| # | Sev | Finding | Resolution |
|---|---|---|---|
| Y1 | 🔴 | Ambiguous "It" in §6 | FIXED |
| Y2-7 | 🟡 | Broken sentence, term drift, undefined terms, metaphors, unclear clause, direction word | FIXED (terms consolidated in Terms; metaphors removed) |
| Y8-10 | 🟢 | Promotional claim, misplaced item, wording | FIXED |

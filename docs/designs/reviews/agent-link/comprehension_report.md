# Stage 6: Comprehension — agent-link.md (2026-12-10)

Reviewer: egm-comprehension (fresh context). Verdict before fixes: not re-implementable (3 blockers, 7 majors, 5 nits).

| # | Sev | Finding | Resolution |
|---|---|---|---|
| 1 | 🔴 | `/voice/utterance` response, streaming and errors undefined | FIXED: verdict event + `/chat` stream for talk/desk, `/ask` JSON for siri, `{dropped:true}`, 400/409 rules |
| 2 | 🔴 | Core can't apply follow-up window or echo drop with given data | FIXED: `last_playback_end_ms` in request; `/voice/speak` keeps last 3 sentences; normalization and 80% word rule |
| 3 | 🔴 | `camera_look` "allowed" contradicts Ask ceiling; taint of owner conversation contradicts Alt C | FIXED: it asks at the desk; deliberate, approved look taints the conversation, stated and shown in the header |
| 4 | 🟡 | Clock domain undefined | FIXED: `mach_continuous_time` ms in both processes; `now` passed in |
| 5 | 🟡 | Evidence aggregates undefined | FIXED: face_score = minimum over span; voice over whole utterance; face_span = contiguous one-face window |
| 6 | 🟡 | Desk session lifecycle ambiguous | FIXED: reuse within 10 min, then closed and archived |
| 7 | 🟡 | Other route contracts missing | FIXED: §2a table + look timeout |
| 8 | 🟡 | Speak-first Notify duplicates notifications; Alert undefined | FIXED: `Silent` adds nothing; Alert fields and keys defined. Also fixed: Phase 2 would never speak because owner is null — gate now needs "present", details need owner_alone |
| 9 | 🟡 | Addressing ownership Swift vs core | FIXED: core only; diagram and file 26 updated; remainder forwarded |
| 10 | 🟡 | Swift test names missing | FIXED: named per unit; checks require each name |
| 11 | 🟢 | Undefined terms | FIXED: Terms paragraph |
| 12 | 🟢 | Hard-coded owner name | FIXED: placeholder from Settings › Heron |
| 13 | 🟢 | `[start_ms-0, end_ms+500]` | FIXED: one sentence |
| 14 | 🟢 | `/api` prefix inconsistent | FIXED: stated once |
| 15 | 🟢 | File 10 vague | FIXED: `src/tools/mod.rs` |

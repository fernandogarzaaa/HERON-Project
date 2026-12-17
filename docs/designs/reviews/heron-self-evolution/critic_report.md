# Stage 7: Critic review (design, structural, style), heron-self-evolution.md

Reviewers: egm-design (design_critic persona), egm-structural (structural + style lenses), 2026-12-10.
Design: 2 Blockers, 10 Majors, 6 Nits. Structural: 6 Major, 6 Nit. Style: 5 Major, 7 Nit. Resolution: the doc was rewritten in one pass; all findings applied (PROPOSE FIX), none contested.

| Finding | Sev | Resolution in doc |
|---|---|---|
| Push lost Harness2 "not pushed" rows 0/0b; token scope | Blocker | Push rules P1-P3, K4 private text, fine-grained token (§5) |
| Content rules weaker than R7/R9; kokoro.rs eligible with Command | Blocker | K6 on every eligible file; kokoro.rs, pocket.rs block-listed |
| `tainted=false` ≠ no outside influence | Major | New `influenced` bit; `origin_tainted` schedules; repair-profile taint on outside reads; R13 |
| input_ref drops pasted/from-note split | Major | Message provenance; only `typed` sets input_ref |
| `gate = auto` has no carrier; Yolo | Major | `SelfInstall` not a tool; typed `Call.gate: GateVerdict` with private constructor; rule 6c always returns; SI-2 sweeps Yolo + forged summary |
| Learned rule is `shell:<first> *` | Major | Exact command, launcher list, file writes not learned; CUJ 6 fixed |
| No SHA binding | Major | Frozen SHA, clean archive, CI per SHA, hashes in audit head |
| Outside text in keys/tool names; lesson not outside | Major | Unknown keys hashed; `mcp:<hash>`; `lesson_tainted` in OUTSIDE_SOURCES; kind `lesson` never in core() |
| Self-fix loop guard dropped | Major | `commit` column + loop guard |
| Smoke test, db rollback, swap steps missing | Major | Condition 3b; db backup; 7 swap steps; lock; atomic rename; R8 honesty |
| Signing key usable by any codesign caller | Major | Separate keychain, sandbox denials, designated requirement stated; R9 residual |
| No Risks section | Major | Risks R1-R15 + Harness2 reconciliation table |
| Section order, diagram, Forget x3, baseline, C1 vs rate | Major | Reordered; diagram fixed; Forget defined once in §10; G9 baseline; C1 cell |
| run vs turn, "surface" overload, abbreviations, long cells, broken sentence | Major | "run" throughout; `answered_on`; OCR/TCC/Q6/AC/SE defined; cells shortened |
| Nits (rule-order table, K2 cfg_attr, rebase stack, swift sandbox, live(), Forget limits, naming) | Nit | All applied |

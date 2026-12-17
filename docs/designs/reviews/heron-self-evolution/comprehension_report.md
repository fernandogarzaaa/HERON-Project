# Stage 6: Comprehension review, heron-self-evolution.md

Reviewer: egm-comprehension (Goldfish), 2026-12-10. 4 Blockers, 17 Majors, 13 Nits. All applied unless noted.

| # | Sev | Finding | Resolution |
|---|---|---|---|
| 1 | Blocker | Proposal Install button can't pass the gate | Owner-approved install table in §5 |
| 2 | Blocker | `Effect::SelfInstall` path through `Policy::decide` undefined | Classification + rule 6c; local reviewer pauses Auto-install; SI-2/SI-3 rewritten |
| 3 | Blocker | Which Harness2 code gets built | §0b component map; `PromptSource::Repair` in SE0 |
| 4 | Blocker | Where measures run | Rust in core + `/api/selfevo/measures`; genesis via `heron-cli selfevo eval`, CI gate |
| 5-8 | Major | Window/noise order, args_shape algorithm, tool_error vs remote, provenance/storage | Defined; error classes Internal/Remote/Exit; `lessons` side table; `source` column dropped |
| 9 | Major | Cycle selection, records | 1 repair per cycle, ranking, retry, tables `selfevo_cycles`, `selfevo_proposals` |
| 10-12 | Major | "main's copy", R2 vs inline tests, consent version | `git show origin/main:`; R2 by `--list` diff; consent-text version |
| 13-14 | Major | learn() signature/storage/expiry; one repeat-approval function | Defined; `learned_grants` table; audit-based expiry; `is_repeat_approval` |
| 15 | Major | Measure inputs; baseline in repo | Queries over runs; run `tokens`; baseline local only |
| 16-18 | Major | Scope violations; policy_sweep; build flags | SE6 split a/b/c; policy_sweep in SE0 and block list; SE10 grammar + `--dry-run` check; SE9w wiring unit |
| 19 | Major | Undo depth; rollback loop | One zip per install; `health_failed` → lesson |
| 20-21 | Major | AC/Q6 undefined; switching details | Defined in §0b; return-to-first-choice, warning dedupe, egress columns |
| 22-34 | Nit | Various | Applied (Graph defined, line-number note, K1 scope, K5, grep command, cycle id, self-knowledge format, Graph 4 checks, SE5 deps). #23 anchors: replaced by a stable-section note |

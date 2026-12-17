# Stage 5: Initial Zoom Out review, heron-self-evolution.md

Reviewer: egm-zoom-out (Goldfish, fresh context), 2026-12-10. Verdict: changes needed (1 Blocker, 8 Major, 6 Nit).

| id | Sev | Finding | Resolution |
|---|---|---|---|
| B1 | Blocker | Trusted lane had nothing to act on: `args_shape` masked a hash, repair saw only enums, kinds not mapped to actions | Fixed: kind → `action_kind` table (repair/lesson/measure), `input_ref` to the owner's own message, structural `args_shape`, CUJ 2 updated |
| M1 | Major | Switch honoured only half the unattended hold | Fixed: `held_for(provider, attended)` in hub contract covers `model_held` + `blocks_unattended_model`; C6 and SI-6 extended |
| M2 | Major | `usage.rs`, `runs.rs` feed the gate and measures but were auto-eligible | Fixed: block-listed, plus a rule for any file the measures or gate read |
| M3 | Major | No install-rate number for the block list | Fixed: replayed last 30 fixes → 1/30 would install. Added to §4, Alternative B, OQ6 (owner call) |
| M4 | Major | CUJ 6 impossible; approval surface/history not recorded; Effect has no order | Fixed: CUJ 6 uses `shell:cargo fmt` in Ask mode; `approval_answers` record; explicit Effect list |
| M5 | Major | Template vs model call contradiction | Fixed: no tainted-lane model call; owner-clicked Draft |
| M6 | Major | Observation lessons duplicate `reflect_if_due` | Fixed: extend `reflect_if_due`, source `observed`; `lesson` only for failure-log lessons |
| M7 | Major | Per-provider `Level::Careful` doesn't exist | Fixed: warnings are notices only |
| M8 | Major | Four features bundled | Partly contested: owner asked for one design. Added "Approval scope": Graphs 3 and 4 approved separately; switching is a contract built by the hub |
| N1 | Nit | "Local only" speculative | Removed |
| N2 | Nit | `egress_log` columns don't fit | Fixed: existing columns |
| N3 | Nit | Where `Surface` lives | Fixed: harness enum; `Effect::ALL` |
| N4 | Nit | `is_tightening` duplicates the sweep | Fixed: move sweep to `src/policy_sweep.rs` |
| N5 | Nit | Sibling sources taken on early | Fixed: source tag only; siblings add theirs |
| N6 | Nit | ARCHITECTURE.md trust line changes | Fixed: added to Docs |

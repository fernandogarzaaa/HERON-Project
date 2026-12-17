# Stage 8: Intermediate Zoom Out, heron-self-evolution.md

Reviewer: egm-zoom-out (Goldfish), 2026-12-10. 1 Blocker, 6 Major, 3 Nit. All applied.

| id | Sev | Finding | Resolution |
|---|---|---|---|
| B1 | Blocker | `influenced` via confirmed core memories would stop self-repair for good after one confirm click | Influence counts only memories retrieved for a message (relevant band); core block excluded with reason; repair prompt has no memories; SE0 test `confirming_observed_memory_does_not_set_influenced` |
| M1 | Major | Install rate overstated; #157 is test-only and fails condition 5 | Verified (#157 changed only Swift tests): 0 of 30. Updated §4, C1, Alt B, OQ6 |
| M2 | Major | Rebasing each cycle breaks frozen SHA and Undo keys | Rebase only while building the next candidate; install id keys; SHA mapping in cycle record; R6 residual |
| M3 | Major | `src/job_opts.rs` holds security checks | Block-listed; K1 adds `script_only`, `context_from`, `origin_tainted`, `influenced` |
| M4 | Major | SE0 built Graph 2/3 pieces early | New SE8p for SelfInstall/Call.gate/rule 6c/Repair; learned_grants + SelfKnowledge to SE14; approval_answers kept with reason |
| M5 | Major | Install button impossible for unpushed branches | Unpushed proposals offer Review only; condition 1 not waived |
| M6 | Major | Privacy NFR overpromised | Reworded to what K4 enforces |
| N1-N3 | Nit | New-file eligibility; proposal UI duplication; loop guard file column; speculative source tag | Submodules only; reuse Hermes vocabulary and UI; static tool→file map; one-value enum, test dropped |

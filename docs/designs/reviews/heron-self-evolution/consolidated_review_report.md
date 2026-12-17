# Consolidated review report: heron-self-evolution.md

EGM review, uninterrupted full flow (stages 5-9), 2026-12-10. Each stage's findings were resolved in the doc before the next stage ran.

| Stage | Report | Blocker | Major | Nit | Contested |
|---|---|---|---|---|---|
| 5 Zoom out | zoom_out_report.md | 1 | 8 | 6 | M8 partly (owner wants one doc; added Approval scope instead of splitting) |
| 6 Comprehension | comprehension_report.md | 4 | 17 | 13 | 0 |
| 7 Critic (design, structural, style) | critic_report.md | 2 | 21 | 19 | 0 |
| 8 Intermediate zoom out | intermediate_zoom_out_report.md | 1 | 6 | 3 | 0 |
| 9 Implementation readiness + codebase | implementation_readiness_report.md | 1 | 21 | 7 | 0 |

## Facts the reviews established that the owner should see

1. **Install rate.** Under the full gate, 0 of the last 30 fixes would have installed themselves (#157, the only one past the block list, is test-only and fails "new test must fail on the old code"). This is OQ6.
2. **Protections restored from Harness2** that the first draft dropped: push rules (not pushed: secrets, private text, `.github/scripts/packaging/eval`), R7/R9 reach rules (now K6 on every eligible file), pasted/from-note text never auto-eligible, self-fix loop guard, local smoke test, `user_version` Undo rule, token without workflow scope.
3. **Taint is narrower than "no outside influence"**: a new `influenced` bit, `origin_tainted` schedules and `lesson_tainted` close the gaps found; shell output inside the working folder remains a residual (R13).
4. **Learned grants** were going to mint `shell:<first word> *`; now exact command only, launcher list refused.
5. **Signing**: a compromised installed build can sign code with team TCC grants (R9). This is the cost of D1.

## Open owner calls

OQ1-OQ6 in the doc. OQ2 (D5 overrides "permission changes are proposals") and OQ6 (build install machinery now vs PR-plus-Install first) are the two that change the build.

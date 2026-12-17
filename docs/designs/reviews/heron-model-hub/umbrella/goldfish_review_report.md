# Goldfish resolution ledger: heron-model-hub.md

Target: `docs/designs/heron-model-hub.md` (whole file). Findings: `consolidated_review_report.md` in this folder. All PROPOSE FIX items were applied on 2026-12-10, then the umbrella was synced with the six revised child docs.

| Finding | Decision | Change |
|---|---|---|
| B1 X1 understated | PROPOSE FIX | X1 states the engine-escape risk, the correct broken invariants (PLG-8..12, HUB-3 per revised C5), options A/B/C, owner-only routes instead of "Privileged" |
| B2 G1/G3 checks vacuous | PROPOSE FIX | G1 folded into C1.P3; U.G3 lists prefixes and JWT pattern, named tests behind `require-tests.sh` |
| B3 HUB unit | PROPOSE FIX | Split into U.R (`src/server.rs`) and U.HUB (tests); HUB-1 owned by C1.P4; conditional deps; require-tests guards; route-classification rule |
| B4 HUB-3 untestable | PROPOSE FIX | Restated as source scans (a) handler callers, (b) every route classified, plus (c) loopback-peer refusal; seeded route list |
| B5 build order | PROPOSE FIX | Phases rebuilt from child dependency edges; skein blast-radius serialisation stated; needs-human gates via U.GATES; DOC and verify units placed |
| M1 X3 | PROPOSE FIX | "separate origin", residuals R6/P4/P5, Mac only |
| M2 missing collisions | PROPOSE FIX | GF4 stated above the table; X4 (tainted task routing falls back to run provider); X5 (token holders) |
| M3 plugin taint | PROPOSE FIX | X1 and C5: invocation starts tainted unless trusted; outside-content results taint at once |
| M4 X2 residuals | PROPOSE FIX | Always Allow, memory copies, X1 escape, Codex/Claude Code on macOS only |
| M5 HUB-1 limits | PROPOSE FIX | Scope, exemptions, per-request recording ledger, `only_the_pool_builds_clients` guard |
| M6 size | PROPOSE FIX | Recounted: ~108 units, first slice ~32 |
| M7 id collisions | PROPOSE FIX | Doc-qualified ids rule; umbrella units renamed U.* |
| M8 model ref | PROPOSE FIX | Glossary follows C1 |
| M9 effective_scope | PROPOSE FIX | C3's real function names; scope vs own tools |
| M10 Surface::Ghost | PROPOSE FIX | Assigned to C6.H6 |
| M11 C3 stale C1 ids | PROPOSE FIX | Sent to C3's resolver; C3 now uses C1.P7 |
| M12 usage/STEPS | PROPOSE FIX | Points at `src/store.rs`, PK rebuild, schema test |
| M13 G2 row | PROPOSE FIX | G2 replaced by C3.B7 |
| M14 DOC unit | PROPOSE FIX | ACCEPTED_RISKS split into U.RISK-X1/X2/X3 (owner-signed, R-n, Version bump); specific greps; CHANGELOG rule |
| M15 VERIFY | PROPOSE FIX | Depends on per-doc verify units; clippy and Swift added |
| M16 G0 | PROPOSE FIX | Helper signature, inline table modules, named tests, assertion-pattern grep |
| M17 risks / split | PROPOSE FIX | Risks section added; Phase 7 split into 7a/7b/7c (owner decision D1) |
| N1-N16 | PROPOSE FIX | All applied (glossary terms, cites, Off rung, call wording, E2 use, workflow terms) except N13's "two owners", now resolved by E7 |

Contested: none.

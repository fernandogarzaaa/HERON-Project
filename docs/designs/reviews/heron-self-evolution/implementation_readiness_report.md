# Stage 9: Implementation readiness + codebase details, heron-self-evolution.md (Work units, Verification)

Reviewer: egm-implementation-readiness (with codebase-details lens), 2026-12-10. 1 Blocker, 21 Major, 7 Nit. All applied (PROPOSE FIX); none contested.

| Finding | Resolution |
|---|---|
| Blocker: `Call.gate` / `Effect::SelfInstall` break `tests/security_invariants.rs` (struct literal, literal 624) | SE0 adds `Call::new`; SE3 switches the harness to it and computes the count; sizes stated (624 → 728 → 784); SE8p check is `cargo test --locked` |
| SI-3 can't finish in Graph 1 | SE3: SelfCycle capped at Ask; SelfInstall part moved to SE11 |
| Modules never declared | SE0 adds `pub mod` lines and stubs |
| `PromptSource::Repair` in two places | SE0 only; `ALL` sizes stated |
| `policy_sweep` needs tempfile | Signature on `Store::in_memory()`; SE0 copies, SE3 deletes test copy |
| SE0 check names | Fixed; influenced test moved to SE2; new schema test |
| Measures need SE2 fields; `is_repeat_approval` unbuilt | Measures are pure over input structs in SE1; `is_repeat_approval` in SE1 |
| `answered_on` undefined | Loopback + managed-core token + `client: "mac"` rule in §6 |
| Paste field unnamed | Chat request field `provenance`; `owner_typed` left as is |
| Graph 1 pane has no backend, no lessons | SE2 adds routes and a daily lesson job |
| Orphan work (prune, baseline, expiry job, HERON_COMMIT) | Assigned to SE2, SE14, SE0 with tests |
| learned_grants table after SE13 | Table in SE0 |
| genesis shape; `learn` cases; CI | Subject `cat`, verifier runs `target/debug/heron`; SE13e; SE4c and SE6c edit `ci.yml` |
| Tools/sandbox edits outside `src/selfevo/**` | New SE8w (`src/**`) |
| SE9 check too narrow; no seam | `selfevo::`; `SwapEnv` trait |
| `main.rs` test not under `--lib` | `swap_main` in lib; `--lib --bins` |
| Freshness test needs `.git` | Takes a file list; archive walk in the gate; `check-blocklist` defined |
| Host-only checks | Marked (host), `--disable-sandbox`, SE10 `--dry-run` skips build/keychain, smoke build opt-in |
| Hermes UI reuse didn't exist | SE5 builds the list new |
| Docs/CHANGELOG/Graph 4 | SE-D1..D3 docs units; CHANGELOG exception stated; Graph 4 rows with deps |
| Prototype and drill gate nothing | SE8s spike gates SE8p; drill recorded via `heron selfevo drill`, required by the Auto-install sheet |
| Nits (verify units clippy + both audits, `-t eval`, roles for SE2/SE14, journal handler reuse, held_for call sites) | Applied |

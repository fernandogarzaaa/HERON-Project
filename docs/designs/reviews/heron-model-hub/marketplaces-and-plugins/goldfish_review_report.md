# Goldfish review ledger: heron-marketplaces-and-plugins.md (C5)

Resolution of `consolidated_review_report.md` (4 Blockers, 26 Majors, 22 Nits), plus the coordinator's required changes from the revised umbrella. Section references are to the revised doc.

## Coordinator / umbrella requirements

| id | decision | what changed |
|---|---|---|
| U-a groups 7a/7b/7c | PROPOSE FIX | Units regrouped: 7a M1-M8, 7b M9-M13, 7c M14-M21. Wiring split into M6 (7a), M10 (7b), M18 (7c). Separate verify units M13 (7a+7b) and M21 (7c). 7c units gate on `X1: A approved` in gates.md. |
| U-b taint at start and on results | PROPOSE FIX | §6.4: `plugins::start_taint` sets run taint before an untrusted plugin's script runs; inner untrusted outputs taint at once via the normal `execute_inner` path; kv taint bit. PLG-12. |
| U-c M8 depends on C1.P3 | PROPOSE FIX | Config unit (now M4) depends on C1.P3. All umbrella refs qualified (U.G0, U.R, U.GATES). |
| U-d routes classified | PROPOSE FIX | §7: every route in `OWNER_ONLY_ROUTES` via `server::owner_only`; tests `market_routes_are_owner_only`, `plugin_routes_are_owner_only`, `trust_route_is_owner_only`. |
| U-e ACCEPTED_RISKS is U.RISK-X1's | PROPOSE FIX | Doc no longer claims to edit it; proposed text given under "Text for umbrella units". CHANGELOG lines stay with shipping units. |

## Blockers

| id | decision | what changed / why contested |
|---|---|---|
| B1 callTool synthetic name | PROPOSE FIX | §6.4: host calls run through `execute_inner` with the inner tool's real name, summary, risk and read_target; `host_decide` only pre-filters (callable, declared, NetworkRead→Egress) then calls `policy.decide` with the real `Call`. One decision, one Ask card, plugin id in audit provider and approval detail. PLG-9 + twin. Pseudocode removed. |
| B2 Ask has no mechanism | PROPOSE FIX | §6.4: plugin tools dispatched in `execute_call` like `delegate`; `execute_inner` refactor gives the run's own policy, approver, journal, ledger and remote approval (E2). Unattended runs: Ask = Deny, never parked (Alternative J explains). No grants or rules from plugin Asks. Wall time excludes host calls; inner calls keep their own timeouts. M17 tests. |
| B3 taint timing / laundering | PROPOSE FIX | Same `ctx.tainted` Arc for all host calls; immediate taint on untrusted outputs and tainted kv reads; `heron.fetch` removed (use `web_fetch`); `untrusted_errors = !trusted`; kv value format `{"t","v"}` defined. PLG-12 + twin; M17 test `tainted_kv_read_makes_next_write_ask`. OQ2 kept (owner call) but trust only skips the start taint. |
| B4 script ABI | PROPOSE FIX | New §6.2: classic script, `globalThis.plugin.tools[name](args)`, required-key check, return mapping, no Promises, intrinsic list, host function signatures and return shapes, errors. M16 tests. |

## Majors

| id | decision | what changed / why contested |
|---|---|---|
| M1 tool text reaches model | PROPOSE FIX | §6.5: description prefixed `[plugin:<id>]`, cleaned and capped at 600, schema ≤ 8 KB; enable sheet shows exactly that text (CUJ 7). G7 reworded. PLG-14, T10. |
| M2 callTool reach | PROPOSE FIX | Literal allow-list `plugins::CALLABLE` (no shell, memory writes, schedules, MCP, plugins, delegate, computer); `uses_tools` ⊆ CALLABLE; reach table in §6.4; Overview wording fixed. |
| M3 clean-run exfiltration | PROPOSE FIX | Untrusted invocation taints first, so egress and writes ask; NetworkRead promoted to NetworkEgress. T13 added; residual for trusted plugins stated; PLG-10 includes NetworkEgress. |
| M4 limits | PROPOSE FIX | §6.3 one budget table with on-exceed behaviour; atomic flag for idle wall time; no Promise intrinsic (no job queue); regex and sort tests; stop counter in kv; test renamed `..._at_script_time_budget`. |
| M5 engine crash | PROPOSE FIX | R5; dedicated thread with 8 MB stack; `catch_unwind`; `plugin_running:{id}` marker turns the plugin off after a crash. |
| M6 npm/PyPI pin, privacy, caches | PROPOSE FIX | Honest version-only pin with label (OQ4), no periodic recheck (privacy kept, OQ5), CUJ 5 npm path dropped; binary pins hashed every start; per-server npm/uv caches and config; owner caches and rc files denied; Alternative H added. |
| M7 OCI | PROPOSE FIX | OCI dropped from v1 installs (Non-Goals, card "Container, not installable"). |
| M8 argv injection | PROPOSE FIX | §3 identifier/version grammar, argument rules, dash-value refusal. PLG-7 + twin; fixture has a `--call=evil` entry. |
| M9 seatbelt profile | PROPOSE FIX | `Profile::Mcp` in `src/sandbox.rs` (M3) reusing refused paths plus literal credential list; loopback denied except owner ports (no dependence on bind order); Keychain mach decided (deny unless `system_trust`, with test both ways); `active(cfg)` honoured; Linux non-goal; Alternative I added. |
| M10 Privileged vs owner clicks | PROPOSE FIX | Aligned with umbrella X1/X5: owner-only routes, loopback peer, single-use plan code. Accepted risk now owned by U.RISK-X1. |
| M11 nonce/probe/repin | PROPOSE FIX | `PlanBook::peek` for probe, `consume` for install, install refused without probe; secrets held on the plan entry in memory; repin and catalog review require the expected hash equal to server state. PLG-3. |
| M12 hooks | PROPOSE FIX | Hooks cut from v1 (Non-Goals). Plugin code runs only as a tool inside a run. |
| M13 bundle hash | PROPOSE FIX | §5: manifest is an ordinary file; sorted (u64 LE length, path, u64 LE length, content); no canonicalisation. |
| M14 Hermes reuse / private helpers | PROPOSE FIX | Own `plugins::Proposal` with storage key and id scheme; skill writer in `src/plugins/` using public `skills` helpers, flat `<name>.md` layout; full body (64 KB cap); `mcp_name_ok` re-implemented in `market`; `PublicOnlyResolver` widening done in M6 (its scope). |
| M15 work units | PROPOSE FIX | C3.B5 dependency replaced by C3.B9 on M10 only (create path is needed); E5 is a gate-line dependency of M5 (no own builder); OQ1 gate on M14/M15; `attach_with` added and old `attach` kept so M5 compiles alone; M14 check rewritten without `-E` alternation, checks `-i rquickjs` and requires feature `std`. Cross-doc ordering of `tests/security_invariants.rs` relies on skein's blast-radius serialisation (umbrella Risks row). |
| M16 live vs restart | PROPOSE FIX | Restart required in v1 (OQ7, Non-Goals); route replies say so. |
| M17 state inventory | PROPOSE FIX | §8 table with format and restore behaviour; `plugin_on:*` in KEPT_KV and STRICTER_KV; `mcp_off:*` kept. |
| M18 routes | PROPOSE FIX | §7 full table with bodies, replies, errors; uninstall, plugin remove, catalog refresh/remove added; new `MarketCard` type instead of reusing `ConnectorCard`. |
| M19 notify | PROPOSE FIX | `heron.notify` removed from the host API. |
| M20 G4 / downgrade | PROPOSE FIX | G4 scoped to marketplace installs; OQ6 for existing plaintext secrets; installs go to `mcp-installed.toml`, which old builds never read, so a downgrade does not run them. |
| M21 twins | PROPOSE FIX | Every PLG row names its twin; G8 states which are lib tests; T9 points at an M9 test; twin names in M2, M7, M15, M16, M19 checks. |
| M22 test seam / fixtures | PROPOSE FIX | `market::Http` trait named, production impl and limits in M6, fake injected via `App`; fixtures inlined as Appendix A/B and written in pre-steps. |
| M23 TOCTOU | PROPOSE FIX | Binaries run from a pinned copy in the per-server folder; verified script bytes kept in memory. |
| M24 alternatives | PROPOSE FIX | Added A (chosen) pointer, H (lockfile install), I (allow-list profile), J (Ask = Deny). |
| M25 spawn cases | PROPOSE FIX | §4 spawn steps 1-7: missing secret does not start, status in `mcp_status`, probe uses in-memory secrets, 4 KB stderr tail, cwd set. |
| M26 host API size | PROPOSE FIX | Host API is now three functions (`callTool`, `kv.get`, `kv.set`); `fetch`, `log`, `notify` removed. |

## Nits

| id | decision | what changed / why |
|---|---|---|
| N1 unverified crate facts | PROPOSE FIX | Sources stated (crates.io, README, 2026-12-10); M14/M16 checks fail if wrong. Download count dropped. |
| N2 B's broken invariants | PROPOSE FIX | One list (PLG-8..12, HUB-3) in OQ1 and Alt B. Umbrella's list uses old numbers: see umbrella fixes. |
| N3 second vs instead | PROPOSE FIX | OQ1 says B uses the B wording of U.RISK-X1. |
| N4 hook trust | DISMISS | Hooks cut. |
| N5 listing_text on catalog fields | PROPOSE FIX | §2 and §5 apply it to catalog and manifest display fields. |
| N6 heading case | PROPOSE FIX | Sentence case kept for subsections; house top-level titles unchanged. |
| N7 code block tags / TOML | PROPOSE FIX | `text`, `toml`, `json` tags; valid inline-table TOML. |
| N8 garbled sentence | PROPOSE FIX | Verification Plan rewritten. |
| N9 unit count under B | PROPOSE FIX | Overview and OQ1 state which units change. |
| N10 undefined terms | PROPOSE FIX | Umbrella glossary now defines skein, unit ids and workflow terms; doc qualifies every id. |
| N11 units per OQ1 answer | PROPOSE FIX | OQ1. |
| N12 symlinks rejected | PROPOSE FIX | Resolve and pin the target; scripts labelled "interpreter not pinned". |
| N13 catalog cadence | PROPOSE FIX | Owner's Refresh only, hourly floor, egress row. |
| N14 updated_since / extras | PROPOSE FIX | Full walk with `version=latest`; `updated_since` dropped. Commit-SHA label kept as display only (one line). |
| N15 pseudocode | PROPOSE FIX | Removed. |
| N16 `Agent.tainted` cite | PROPOSE FIX | Doc uses `ctx.tainted` / `ToolCtx`. |
| N17 web.rs guard cite | PROPOSE FIX | Cites `src/tools/web.rs:47-56` (`PublicOnlyResolver`). |
| N18 vault key style | PROPOSE FIX | `mcp_{server}_env_{VAR}`, connector style. |
| N19 PluginsConfig Default, source, collisions | PROPOSE FIX | Detailed plan item 4; name may not be in both env and secret_env. |
| N20 pre-step vs Create | PROPOSE FIX | Pre-step no longer creates module files; the creating unit adds its `pub mod` line (umbrella rule). |
| N21 Swift test naming | CONTEST (partly) | `test_lowerCamel` is the house pattern for grep checks (23 existing tests use it, and project memory records it); the regex matches `Module.Class/test_name` output. Note added to Verification Plan. |
| N22 testteeth flags | CONTEST | Same command as the umbrella's U.VERIFY and the user's skein rule (`testteeth run --base main --fail-under 70 -q`). |

Totals: 4 Blockers fixed, 26 Majors fixed, Nits 19 fixed, 1 dismissed (N4), 2 contested (N21 partly, N22).

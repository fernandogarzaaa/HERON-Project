Status: resolved

# Goldfish Annotated Review Report

**Target:** `docs/designs/heron-marketplaces-and-plugins.md` (full file, revision 2)
**Date:** 2026-12-18. **Base:** `main` = `d6ce86d0`.

**How the review ran.** Stages 5, 6, 7 and 9 ran in parallel as fresh Goldfish reviewers (zoom-out, comprehension, design critic, implementation readiness, codebase details), each given only the doc, its persona and standard, and the repository. Stage 8, the structural and style reviewers and the re-audit were skipped for time. One reviewer from an earlier interrupted run (implementation readiness) was relayed by the coordinator and merged. The resolve gate ran as auto-accept under the task's instruction. The fixed decisions (build 7a and 7b now; the script engine is an open question, not a work unit; no mutation gate) were not reopened.

**Totals:** 6 reviewer reports, about 80 raw findings, 47 after de-duplication. **Fixed: 40. Contested or dismissed: 7.** Edits were applied in place; work units went from 13 to 14 (new M7b).

## Fixed (PROPOSE FIX, applied)

| # | Sev | Finding (reviewers) | Fix |
|---|---|---|---|
| 1 | High | Installed servers merged into `cfg.mcp.servers` would be written into `config.toml` by any later save, and a downgrade would start them unsandboxed; consumers unnamed (codebase) | `Config.mcp_installed` (`#[serde(skip)]`), `all_mcp_servers()`, every consumer named, test `saving_config_never_writes_installed_servers` |
| 2 | High | Invariants did not separate this build from 7c: PLG-2 needs `HOST_FUNCTIONS`, `PluginHost` comes from M19, HUB-3 cites PLG-8, T10 cites PLG-14, Verification claims PLG-1-14 (design, zoom-out, IR x2) | Built-now set PLG-1-7 and new PLG-15; PLG-8-14 and T11-T15 labelled 7c; HUB-3 note; T10 uses PLG-15 |
| 3 | High | M5 greps an `E5:` gate line nobody writes; E5 is merged (IR, codebase) | Gate removed; Problem and §4 cite `mcp::server_env` |
| 4 | High | M9 needs `plugins::CALLABLE` (7c) and validates script fields; `enable_state` reads `plugin_on` (IR x2, zoom-out) | `script` is opaque in 7b; script tests dropped; `bundle_state(pin, observed)` |
| 5 | High | No unit sweeps the 7b halves of PLG-2 and PLG-4; M7 runs before plugin routes exist (IR x2, design) | New unit M7b after M10 |
| 6 | Med | "Plugins tab" vs "Marketplace" naming across CUJs, Definitions, diagram, EVE (all) | Plugins tab everywhere; "Marketplace" defined as the MCP servers section |
| 7 | Med | Sidebar `Destination` lives in `AppModel.swift`; a tenth case breaks the 1-9 shortcut test (relayed IR, codebase) | `Destination.plugins` after Agents with no number shortcut; files listed |
| 8 | Med | Skills section has no data source (comprehension, zoom-out, relayed IR) | `plugin_skill_origin:{name}` on accept; `skills` in `GET /api/plugins`; server and Swift tests |
| 9 | Med | QuickJS reads as chosen (Alternative A "chosen", R1/R2/R5, licensing, U.RISK-X1 text) (design, zoom-out) | A is a revision 1 candidate; Alternative R added; 7c-only labels; U.RISK-X1 withdrawn until OQ1 |
| 10 | Med | Reuse `hermes::write_skill` (zoom-out, codebase) | Lifted to `skills::write_skill` in M10, used by both importers |
| 11 | Med | Proposal ids contain `/` but sit in a path segment (zoom-out) | Ids in the JSON body, as the Hermes routes |
| 12 | Med | Production `Http` client drops the redirect and proxy guards; `PublicOnlyResolver` is already `pub` in `permissions.rs`; `get_limited` truncates silently (zoom-out, codebase, IR) | Own client spec with resolver, `no_proxy`, redirect policy, hard cap error; `web.rs` removed from M6; tests |
| 13 | Med | Sandbox read model contradicts `seatbelt_profile` (which already denies home); interpreters under home; unix sockets; `secrets()`/`ca_bundles()`; SBPL network text (codebase, comprehension, design) | §4 rewritten on the real builder; SBPL rules given; LAN residual stated |
| 14 | Med | Read sandbox residuals and TCC attribution, `system_trust` residual (design) | T6 residuals extended |
| 15 | Med | `cfg.server.port` is not the live port (codebase) | `server::bound_ports()` checked at spawn |
| 16 | Med | Server names up to 80 collide after the 64-character tool cut and are replaced silently (codebase) | Cap 32 via `mcp::sanitize`; collision refusal |
| 17 | Med | Pinned copy inside writable `server_dir`; cache purge (design) | Copy in `Application Support/Heron/mcp-bin`, write-denied; missing copy disables; residual stated |
| 18 | Med | Backup claim wrong: backup covers `heron.db` only (codebase) | §8 column corrected; proposals re-derived after restore |
| 19 | Med | Save-remote id derivation fails `validate_id` (codebase) | Derivation, suffix, refusal copy, `MAX_CUSTOM` |
| 20 | Med | Probe timeout 20 s too short for a cold `npx` (codebase) | `connect_with_timeout`, 120 s; 502 and kill on timeout |
| 21 | Med | `GET /api/market` reply schema contradictory; repin has no observed hash (comprehension) | Reply schema with `InstalledRow` and `observed_pin` |
| 22 | Med | Refresh-on-open trigger unclear; no-cache case (comprehension) | GET never fetches; app calls refresh when `stale` |
| 23 | Med | Registry cap aborts every refresh once the registry outgrows it (design) | Partial result within caps, `capped` flag and copy; today's size stated |
| 24 | Med | Plugin update detection and route unspecified; catalog hourly floor (comprehension) | Compare reviewed `bundle_sha256` with `plugin_pin`; `POST /api/plugins/get` again; hourly floor |
| 25 | Med | M2 needs C1.P2; M9 needs C3.B1 (IR x2, codebase) | Dependencies added, symbols named |
| 26 | Med | Appendix B is only an outline (IR) | Needs-human pre-step writes full bodies; tests compare computed hashes |
| 27 | Med | Binary copy and interpreter label untested (IR) | Tests named in M2 |
| 28 | Med | M6 client and GET merge untested; probe 404 (IR) | Tests added |
| 29 | Med | M13 does not check its result file, no clippy or `swift build` (IR x2) | Added; marked (host) |
| 30 | Med | One twin per multi-clause invariant (design) | Per-clause twins for PLG-4 and PLG-6 |
| 31 | Med | `F06` presets and `secret_env` would be two key schemes (codebase) | One `env_secrets` field shared with small-features F06c |
| 32 | Med | T3 misses computer-use and browser tools; umbrella D2 for `/api/market/*` (design) | T3 residual and D2 note |
| 33 | Med | M10 lacks catalog and dismiss route tests (IR x2) | Added |
| 34 | Low | `stderr_tail` may echo a pasted secret (design) | Redacted before it leaves `mcp.rs` |
| 35 | Low | PyPI version regex is a character class (comprehension) | PEP 440 subset regex |
| 36 | Low | Swift checks lacked `--disable-sandbox`, host marker; `\|` alternation (relayed IR, advisor) | Per-name loop, `--disable-sandbox`, (host) |
| 37 | Low | GF4 amendment text missing (design) | GF4 note: amended only with 7c |
| 38 | Low | Stale cites: `set_mcp_enabled`, `Stdio::null`, 121 Swift tests, "5 in 7b", M18 in the diagram (codebase, zoom-out, IR) | Fixed |
| 39 | Low | Hermes name rule loses "no leading `-`" (codebase) | Rule cited in full |
| 40 | Low | Audit C26/C28 unlinked (comprehension) | Named with their audit file |

## Contested or dismissed

| # | Finding | Reason |
|---|---|---|
| C1 | Drop the catalog pending/review state machine (zoom-out) | It is the control behind T8 and PLG-4's catalog half; removing it lets a changed index take effect unseen. Kept. |
| C2 | Drop `plan_sha256` from install (zoom-out) | Binds the sheet the owner saw to what installs (T4, PLG-3). Kept. |
| C3 | Move `CALLABLE` into M9 (IR x2) | Would freeze part of the 7c contract while the engine is undecided; `script` made opaque instead. |
| C4 | Narrow PLG-1's name-substring rule now (design) | Only matters once 7c adds internal kv tools; left for the 7c rewrite. |
| C5 | Adopt umbrella D2's per-launch secret here (design) | Owner question (program open question). Noted in T3. |
| C6 | Single-file scopes are not directory globs (IR) | Consistent with the umbrella's units; each file is owned by one unit, so blast radii stay disjoint. |
| C7 | `attach_keeps_old_signature` is near-vacuous (IR) | It guards M6's caller switch; cheap; kept. |

## Work units judged not ready

* **M2** waits for C1.P2; **M4** for C1.P3; **M6** for U.R; **M7** for U.G0; **M9** for C3.B1; **M10** for C3.B9. C3 ([heron-bots.md](../../../heron-bots.md)) has not been refreshed to `d6ce86d0`, so M9 and M10 are not ready until it is.
* **M9**'s fixture pre-step is needs-human.


## Second pass (2026-12-18)

The late findings relayed to this run were re-checked. Each one is fixed in the text:

| Late finding | Where |
|---|---|
| M9 needs `CALLABLE`, which only 7c builds | `script` is opaque in 7b; `CALLABLE` is 7c only (line 46) |
| PLG-8..14 belong to 7c | Labelled 7c, not built |
| M2 is missing its dependency on C1.P2 | M2 depends on `M1, C1.P2` (line 591) |
| M9 is missing its dependency on C3.B1 | M9 depends on `M2, C3.B1` (line 598) |
| The Plugins tab has several names | One name everywhere, with sections MCP servers, My servers, Bundles, Skills (line 25) |
| A sidebar tab breaks the 1-9 shortcut test | `Destination.plugins` after Agents with no number shortcut; `ScreenStoreTests.swift:1427` stays as it is |
| The Skills section has no data source | kv `plugin_skill_origin:{name}` and `skills` in `GET /api/plugins` |

**New fix in this pass.** [heron-model-hub.md](../../../heron-model-hub.md) F9 and F10 still said "A Marketplace screen" and "the same screen". They now name the Plugins tab's sections. The program doc's unit count for this doc is 14 (it said 13).

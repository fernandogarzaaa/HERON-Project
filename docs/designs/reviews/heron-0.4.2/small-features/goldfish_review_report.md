Status: resolved

# Goldfish Annotated Review Report

**Target:** `docs/designs/heron-0.4.2-small-features.md` (full file)
**Date:** 2026-12-18. **Base:** `main` = `d6ce86d0`.

**How the review ran.** Stages 5 (zoom-out), 6 (comprehension), 7 (design critic) and 9 (implementation readiness, codebase details) ran in parallel as fresh Goldfish reviewers, each given only the doc, its persona and standard, and the repository. Stage 8 (intermediate zoom-out), the structural and style reviewers, and the one allowed re-audit were skipped for time. Two further reviewers from an earlier, interrupted run (implementation readiness, codebase details) were relayed by the coordinator and merged here; duplicates are folded into one row. The resolve gate was run as "auto accept" under the task's instruction to fix what is real and dismiss noise with a reason. All findings were treated as advisory.

**Totals:** 7 reviewer reports, about 75 raw findings, 41 after de-duplication. **Fixed: 36. Contested or dismissed: 5.**

## Fixed (PROPOSE FIX, applied)

| # | Sev | Finding (reviewers) | Fix in the doc |
|---|---|---|---|
| 1 | High | F06+F07: with D1 a release build has a compiled-in Google client ID and no compiled-in secret, so F07's "otherwise use the vault" branch never runs; Google sign-in stays broken (design, zoom-out, codebase, late IR) | F07 rule: compiled-in secret only when present and IDs match, else the vault secret for that exact ID. New test `token_secret_uses_vault_for_bundled_id_without_bundled_secret`. G6/CUJ 6 say Google needs F07 |
| 2 | High | `GET /api/schedules/{id}/runs` already exists (reads `runs`); registering it again panics axum (zoom-out, codebase, late codebase) | F03 extends the existing handler, merges `job_runs` and `runs`, keeps old fields; Problem text names both tables |
| 3 | High | F03 `run_id` is the event id, not `job_runs.id`; Run now and event runs have no row; automations use `runs` (all) | `start_job_run`, run id passed to `job_work`, automation `session_id` in the run record; tests added |
| 4 | High | F06c "Keychain only" has no vault-to-env path; `env` is plaintext (late IR, comprehension, codebase) | `env_secrets` map resolved after `env_clear`; `put_api_key`; route with status codes; refuse without native Keychain; never in `[mcp] trusted`; config-text test |
| 5 | High | F05v placeholders, `-ge 18` vacuous, no pkg@version, "F06v" not a row (IR, late IR, zoom-out) | Exact 18 ids, one line each checked in a loop, line format with `pkg@version` and `OMIT`; needs-human; "F06v" removed |
| 6 | High | Cross-unit API contracts missing: dismiss-all, settings field, install routes, preset route, secret route (comprehension, IR, late IR) | Method, path, body, reply and status codes given for each |
| 7 | High | F04 ask reasons miss the egress gate, local reviewer, outside read, mail draft; a second walk drifts from `decide` (design, zoom-out, codebase, late IR) | `decide_with_reason` is the one walk; `decide_narrowed` = its verdict; full `AskReason` list with `other` |
| 8 | High | F04 live asks are in memory; reason has no path to the card (codebase, late codebase) | Reason on `ApprovalRequest`, live event, `park_approval`, journal insert |
| 9 | High | F04 "stale asks" premise wrong: parked asks decide under `daemon_mode`, not the switched mode; "would be allowed now" uncomputable (codebase, zoom-out) | Feature reframed: background-mode line in the picker, reasons in the Inbox, Dismiss all waiting; "would be allowed now" moved to Non-Goals |
| 10 | High | Prerequisites AL-P2, U03, U04 not runnable; verify lists "F01-F09" (late IR, IR) | Gate lines in the program doc, grepped by the units that need them; verify lists every id, writes and checks its file, marked host |
| 11 | Med | F02 running set: `ServerState.running` unreachable from `App`; scheduled runs not in it (design, codebase, late IR) | Use `App.runs` like `archive_idle_sessions`; scheduled and automation runs held in it; keep sessions with waiting asks |
| 12 | Med | Expiry vs History: links dangle (design, IR, zoom-out) | `delete_session` nulls `job_runs.session_id`; History shows "Transcript deleted"; test |
| 13 | Med | `list_sessions` filters after `LIMIT 500`, owner chats can drop (design, zoom-out, codebase) | Origin filter in SQL; test with more than 500 run sessions |
| 14 | Med | Archive feature ignored (design) | Problem text names it; two archive alternatives added and rejected with reasons |
| 15 | Med | npm installs not version-pinned (design) | `Npm { package, version }`; command shows `pkg@version`; brew residual stated |
| 16 | Med | Install env: `api_key_vars` is empty for most ids; PATH for GUI-launched npm (codebase, late IR) | `env_clear` + `CHILD_ENV_ALLOWED`, PATH rewritten, tests for exact env set and absent tokens |
| 17 | Med | Install route contracts, process group, test seam (comprehension, IR, late IR) | Status codes, `from=N` semantics, `process_group(0)`, `InstallRunner` trait and fake |
| 18 | Med | `install_hint` used in status/error text and a test; `custom-cli` missing (codebase, late codebase) | `install_text`, test rename, `custom-cli` row with `None` |
| 19 | Med | F07 `[oauth] google_client_id` does not exist and duplicates the body/stored client ID path (all) | Dropped; reuse existing precedence; route takes `{client_id, secret}` |
| 20 | Med | F07 `token_secret` signature is `&'static` and pure; callers lack `cfg` (comprehension, codebase) | New signature with a vault closure; callers listed; doc comment and test intent updated |
| 21 | Med | Two secret stores with near-identical names (comprehension) | Runtime vault key and build-time Keychain item named and told apart |
| 22 | Med | `microsoft_client_id_reads_build_variable` cannot observe `option_env!` (IR, codebase, late) | Test dropped; F06a workflow grep plus hand check |
| 23 | Med | F06b check misses README `:123`, `:7`; must keep `:15` (all) | Check refuses `add it to CI` and the line-7 sentence, requires the secret-never sentence |
| 24 | Med | Who the release build is for once owner IDs are compiled in (design) | Risks row: Testing-mode users only; others use their own client ID and F07 |
| 25 | Med | Notion/Linear presets may not exist; trust criterion (design) | G6 conditional on F05v; vendor-published packages only, else `OMIT`; npx residual |
| 26 | Med | Entra app must be multi-tenant (zoom-out) | Stated in F06 |
| 27 | Med | Windows/Linux release jobs (codebase) | Mac build steps only, stated |
| 28 | Med | F02 config, settings key, cutoff unit, kv format, log call (comprehension, codebase) | All specified |
| 29 | Med | F00 upgrade test from format 11 does not exist; step-number test name; fingerprint pair (IR, codebase) | Real test names cited; from format 12; new test named without the step number; full `cargo test` |
| 30 | Med | `src/**` and `macos/**` scopes overlap (late IR, IR) | Two explicit serial chains, encoded in `depends on` |
| 31 | Med | Swift checks prove only names, and count-based greps can double count (IR) | Each name checked one by one; stores named per row (`SessionsStore`, `SchedulesStore`) |
| 32 | Low | F09 overlaps `self_model::describe`; mode must come from the live policy; "after the Safety block" ambiguous (codebase, zoom-out) | F09 extends `describe` with `Source` kinds; after `SAFETY_LINE` at `agent.rs:639`; SE owns later states |
| 33 | Low | F04b per-agent cap already shown (late codebase) | Dropped from F04b |
| 34 | Low | CUJ 3 floor sentence false under D2 (design) | CUJ copy qualified; scheduled-run note kept |
| 35 | Low | F05 is a small subsystem (design, zoom-out) | Overview says so |
| 36 | Low | Citation drift (floors, Graph lines, `option_env!`, `describe_self`) and undefined project terms (comprehension, codebase) | Citations re-grepped; a "Terms from other docs" header line |

## Contested or dismissed

| # | Finding | Reason |
|---|---|---|
| C1 | Replace the F05 runner with copy-the-command only (zoom-out) | The owner asked for an Install button that installs. Added as an alternative and as the fallback if F05a slips. |
| C2 | F02 may be unnecessary once run sessions are hidden (zoom-out) | The owner asked for expiry (item 2). Kept, off by default. |
| C3 | Ship only a fixed "not built" self-evolution line, no hook for later states (zoom-out) | Done in effect: F09 ships the fixed line; the self-evolution doc owns its later states. No three-state code here. |
| C4 | Name a separate `ask_reason` per mode (comprehension: mode order undefined) | Order is now stated (read-only < ask < auto < yolo); no further change. |
| C5 | `--disable-sandbox` on `swift test list` unconfirmed (IR) | Same flag form is used by merged Heron units; not changed. |

## Work units judged not ready

* **F05v** is needs-human: it can run only when the owner (or a supervised agent with web access) checks each official page. F05a and F06c depend on it.
* **F00, F01, F02, F04a** are blocked until the coordinator writes the `AL-P2`, `U03`, `U04` gate lines in the program doc.
* The rest are ready once their dependencies land.


## Second pass (2026-12-18, after the build)

**Late reviewer findings, re-checked against the doc.** Each was already fixed in revision `88fcfc4b`. Confirmed in the text:

| Late finding | Where it is fixed | Ledger row |
|---|---|---|
| Cross-unit API contracts missing | Method, path, body, reply and codes for dismiss-all (line 182), settings key, install routes (now as built), preset and secret routes | #6 |
| F04a ask reasons and "would be allowed now" not buildable | One walk `decide_with_reason`; full `AskReason` list (line 178); "would be allowed now" in Non-Goals (line 65) | #7, #9 |
| Env allowlist for installs | `env_clear` plus `CHILD_ENV_ALLOWED` and `INSTALL_ENV_EXTRA`, PATH rewrite (line 246) | #16 |
| F07a storage rules | Vault key `google_oauth_client_secret:<client_id>`, distinct from the build-time Keychain item; Native Keychain only (line 285) | #4, #19-21 |
| F02 running-session visibility | `App.runs`, scheduled runs held in it (line 145) | #11 |

**Built units synced to the code.** The owner's rule is that the code is the truth, and a doc that diverges is updated in the same change. The branches: `feat/conversations-expiry` (tip `98e15e16`), `feat/install-buttons` (tip `1e990e33`) and `feat/per-agent-model` (tip `4b0e9e3d`). The build session's decision log numbers these differently: its "F01" is per-agent model and its "F03" is the install buttons. They are mapped here by content.

* **Status line, Overview, Non-Goals, Ordering, gates.** These now say which units are built and on which branch. Built rows drop the gate grep, because they were stacked on `integration/0.4.2`, which holds U03, U04 and Agent Link Phase 2. No gate line was written to the program doc.
* **F00.** Built as format 13. `ask_reason` is unwritten until F04a.
* **F01.** It is `ChatStore`, not `SessionsStore`. `BulkDeleteResult` gains `skippedPinned` and `failed`. Pinned conversations are skipped unless the owner opts in. The confirmation is an inline panel. Select mode lists every conversation.
* **F02.**
  * The keep set covers approvals in `new` or `running`.
  * Expiry does not run while Heron is paused.
  * The stamp is written before the pass, and a future-dated stamp re-arms it.
  * An audit row is written only when something was deleted.
  * The picker is in Settings › General.
* **F03.**
  * `include_scheduled=true|1`.
  * No run row is written before the risk notice is accepted, and a stuck row becomes `unknown`.
  * The CLI list still shows runs.
  * One automation run gives two History rows.
  * `limit` is clamped to 1-50.
  * Open transcript opens a normal conversation, not a read-only one. A new alternative records why.
* **F05.**
  * The routes are `POST/GET/DELETE /api/providers/{id}/install`, keyed by provider, not job id. Page and NoInstaller return 400, and errors are `{error}` sentences.
  * `InstallMethod` has `Page{url}` and `NoInstaller`, and no `cask` or `install_page`.
  * `InstallRunner` has 4 methods, and `INSTALL_ENV_EXTRA` is added.
  * Windows cancel uses `taskkill /T`.
  * The table is replaced with the verified rows.
  * The F05v file is `f05v-install-methods.txt`, and F05v is split into F05v-cli (built) and F05v-presets (needs-human).
* **F08.** The single-provider slice is written up, with units F08a and F08b. It collides with the umbrella's `NamedAgent` rule, and that is recorded as an owner call in [heron-model-hub.md](../../../heron-model-hub.md).
* **Microsoft on hold** (owner, 2026-12-17). This is noted in Status, G6, CUJ 5, F06 and F06d. D1 is unchanged.

**Work units judged not ready (replaces the list above).**

* **F05v-presets** is needs-human, and F06c depends on it.
* **F04a** waits for the branches to merge (it builds on F02 and must not conflict with F05a).
* **The Microsoft half of F06** waits for the owner.

## Final fresh reviewer (2026-12-18)

One fresh Goldfish reviewer got only the four changed docs and the repository. It found that the built sections, test names, commits, routes and the install table all match their branches. It reported 5 blockers and 5 notes.

| # | Finding | Action |
|---|---|---|
| B1 | F06a: `integration/0.4.2`'s `release.yml` has three macOS build steps (`--sign`, `--self-signed`, `--unsigned`), so `-eq 2` is wrong | Fixed: the F06 text and the check say three steps with `-eq 3`, with line cites |
| B2 | The chains made F07a, F09 and F07b wait on the needs-human F05v-presets | Fixed: `src/**` is F04a → F07a → F09 → F06c, and `macos/**` is F04b → F07b → F06d; the program's step 3 matches |
| B3 | F04a greps a `U04: merged` gate line that no doc defines and that cannot appear while merges are on hold | Fixed: the gate grep is dropped (U04 is in `integration/0.4.2`), and the Prerequisites paragraph says no check uses gate lines |
| B4 | providers.md:8 said F08 "only points here", and C1's pin glossary lacked the agent model | Fixed: the slice is described, and "agent model" is added as a pin source with `turn_pin`'s order |
| B5 | model-hub U.R and U.HUB checks never run their tests | Fixed: `cargo test` added in front of `require-tests` |
| N1 | The `OWNER_ONLY_ROUTES` seed list lacks the F04a, F06c and F07a routes | Fixed in model-hub and in each section |
| N2 | The branches are already merged into `integration/0.4.2` (`427ee331`) | Fixed: the text now says "not merged to `main`" |
| N3 | "F05 CLI half" is unclear | Fixed in the program doc |
| N4 | model-hub says "nothing is built"; X5's plan code; the "F05a without F04a" wording | Fixed |
| N5 | Swift checks in model-hub and providers lack `--disable-sandbox` and (host); the F05v file is not on the docs branch | The F05v-presets row now says to run it on `integration/0.4.2`. The Swift flags are dismissed for this pass: model-hub U.VERIFY and providers P8 are unbuilt rows in docs outside this resolve's scope, left for their own review |

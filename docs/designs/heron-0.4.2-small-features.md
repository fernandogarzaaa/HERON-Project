# Heron 0.4.2 small features: conversations, Don't ask, installs, connections, capabilities

* **Author:** fernandogarzaaa (drafted with Claude)
* **Date:** 2026-12-18, revised the same day after Goldfish review (ledger: [reviews/heron-0.4.2/small-features/goldfish_review_report.md](reviews/heron-0.4.2/small-features/goldfish_review_report.md)).
* **Status:** Partly built. The owner cleared per-agent model, bulk delete with expiry, and the install buttons to build without a further review round (2026-12-17). These units are built on pushed branches, all merged into `integration/0.4.2` (`427ee331`) but not into `main`:
  * **F00, F01, F02, F03a and F03b** are on `feat/conversations-expiry` (tip `98e15e16`).
  * **The CLI half of F05v, plus F05a and F05b,** are on `feat/install-buttons` (tip `1e990e33`).
  * **A single-provider slice of F08** (units F08a and F08b) is on `feat/per-agent-model` (tip `4b0e9e3d`).

  All three branches were stacked on `integration/0.4.2`, which holds the fixes U03 (`8a50d04e`) and U04 (`f7833636`) and Agent Link Phase 2. Sections for built units describe the code on those branches. Where the build differs from the first draft, a **Built:** note says how. The other units wait for owner approval.
* **Microsoft sign-in is on hold.** On 2026-12-17 the owner said to skip the Entra app registration and leave Microsoft sign-in as it is for now. D1 still stands. The Microsoft halves of F06 (the Entra app, the Microsoft repository variable, the README's §6, and F06d's Microsoft row) wait for the owner. The Google halves do not.
* **Read at:** `main` = `d6ce86d0` (v0.4.1). Line numbers are from that commit unless a line names a branch.
* **Inputs:** the owner's items 2-6 of 2026-12-18 and the scoping report `heron-audit-2026-12-18.md` (Items 2, 3, 4, 5, 6(c)); bug list `heron-0.4.1-audit.md`.
* **Program:** [heron-0.4.2-program.md](heron-0.4.2-program.md) holds the build order across this doc and the larger designs, the gate lines this doc's checks read, and the owner's open questions.
* **Owner decisions used here (2026-12-18):** D1 (public OAuth client IDs may be set in release CI as repository variables; client secrets never), used in F06. D2 (a tainted scheduled run may add to Heron's own task list without asking, and still asks before any send), used in F04 copy; the permission change itself is bug unit U04.
* **Terms from other docs.** *U03* and *U04* are the coordinator's bug units (U03: the foreign-key delete bug B2; U04: the permission side of audit Item 3, including D2). *Agent Link Phase 2* is the branch that adds schema step 12. *U.R* is the route-class unit of [heron-model-hub.md](heron-model-hub.md) (`OWNER_ONLY_ROUTES`); *X5* is that doc's "new owner routes" collision. *C5* is [heron-marketplaces-and-plugins.md](heron-marketplaces-and-plugins.md); *SE14a* and *Graph 1* are units of [heron-self-evolution.md](heron-self-evolution.md). *skein* runs each work unit as an agent in its own worktree and marks it done when its check exits 0. `eval/require-tests.sh <selection> -- <names>` fails unless every named test exists in that `cargo test` selection; it proves names, and the `cargo test` before it proves they pass.

--------------------------------------------------------------------------------

## Overview

Nine owner-visible gaps in 0.4.1, each small. Eight need no new subsystem; F05 adds a small one (an install job runner). This doc gives each one a section and one to three work units:

| # | Gap the owner saw | Feature | Size (rough) | State |
|---|---|---|---|---|
| F01 | The sidebar cannot delete several conversations at once | Multi-select and bulk delete | 0.5 d | Built |
| F02 | Conversations pile up forever | Optional expiry, off by default | 1 d | Built |
| F03 | 84 of 108 conversations on the owner's Mac are "⏰ job" runs | Scheduled runs leave the sidebar and appear under the schedule's history | 1.5 d | Built |
| F04 | "Don't ask" still asks, and the app does not say why | Ceiling note, ask reasons, background-mode note | 1 d | Draft |
| F05 | Missing CLIs only say "Not installed on this Mac." | Install button | 3 d | Built |
| F06 | Microsoft sign-in is greyed out; no GitHub, Notion or Linear | Client IDs in release CI; MCP presets | 1.5 d | Draft; Microsoft on hold |
| F07 | Google accounts sign out and cannot sign back in on a release build | Google client secret in the vault at runtime | 1 d | Draft |
| F08 | Each agent cannot have its own model | A model per named agent on the configured provider (built); mixing providers waits for `heron-providers.md` (C1) and `heron-bots.md` (F5, F6) | 1 d | Slice built |
| F09 | Asked "can you self evolve?", Heron says no and cannot explain | Capability lines in `self_model` and the prompt | 0.5 d | Draft |

## The Problem

* **F01.** `DELETE /api/sessions/{id}` exists (`src/server.rs:917`): it refuses a reply still running (409) and deletes the messages with the session. The Mac sidebar offers it one conversation at a time. Bulk delete today would also hit audit bug B2: a conversation started in a project fails with "FOREIGN KEY constraint failed" (`src/store/intelligence.rs:9`, `src/store.rs:1274`).
* **F02.** Nothing deletes a conversation on its own. Idle Talk and Desk sessions are archived, not deleted (`link::archive_idle_sessions`, `src/link/mod.rs:312`), and the only deletion by age is the 30-day prune of ambient observations (`store.prune_observations`, called at `src/ambient.rs:116`).
* **F03.** Every scheduled run creates a conversation titled "⏰ <job>" with `Origin::Schedule` (in `App::job_work`, `src/app.rs:1752`), and automations create "⚙" ones (`run_automation`, `src/app.rs:1816`). `list_sessions` (`src/server.rs:837-848`) reads the newest 500 sessions in SQL and filters in Rust, so the owner's chats share that window with run sessions. There are two run tables: `job_runs` (`src/store.rs:698`), written by `claim_due_job` and `finish_job_run` (`src/store.rs:1747`, `:1779`) for scheduler-claimed runs only and pruned to the last 500; and `runs` (`add_run`, `src/store.rs:1669`), written by automations and read by the existing `GET /api/schedules/{id}/runs` (`src/server.rs:278`, handler `:2017-2020`, last 10). Neither links to a transcript. "Run now" (`src/app.rs:1902`) and event-triggered runs (`:1974`) pass `run: None` to `run_job` (`:1694`) and get no `job_runs` row.
* **F04.** The mode switch works: the Mac sends `yolo` to `POST /api/mode` (`CoreClient.swift:268`) and the core applies it live (`src/server.rs:819-825`). It still asks because (a) a named agent's ceiling caps the mode (`Policy::mode_narrowed`, `src/permissions.rs:435`; new agents default to `ask`, `src/server.rs:1804`), and the mode picker never says so; (b) several asks hold in every mode (spoken turns, `src/permissions.rs:569`; secrets, `:575`; outside content plus a change or send, `:581`; computer actions, `:587`; the egress gate, `:529`), and no card says which one fired; (c) the 14 asks waiting in `approvals` on the owner's Mac were parked by unattended runs (`Store::park_approval`, `src/store.rs:1559`, via `ParkingApprover`, `src/app.rs:1720`), which decide under `permissions.daemon_mode` or the job's own grants (`src/app.rs:1716-1718`), not the mode the owner just switched. Interactive asks live in memory (`ServerState.approvals`, `src/server.rs:115`) and are parked only on timeout (`:942-961`).
* **F05.** Each `CliSpec` carries a free-text `install_hint` (`src/cli_llm.rs:458-473`), also used in status and error text (`:771-790`, `:1684`, `:2424`). Several are ambiguous (`opencode`: "`@opencode/cli` (2.x) or `opencode` (1.x)") or vague (fx: "from its releases"; Kiro, Muse: no URL).
* **F06.** The Microsoft and Google client IDs are compiled in with `option_env!` (`bundled_client_id`, `src/oauth.rs:369`, reads at `:376-377`). The release workflow sets neither (`.github/workflows/release.yml:113-125`), and `packaging/macos/README-google-signin.md` (`:7`, `:14`, `:123`) says Heron ships no client ID and not to put one in CI, so the installed 0.4.1 has none and the Microsoft row is greyed out. Outlook mail and calendar through Microsoft Graph are already coded (`src/oauth.rs:1168`, `:1180`). The MCP client is stdio only (`McpServerConfig`, `src/config.rs:353-359`); its `env` map is plain text in `config.toml` and passed to the child as-is (`src/mcp.rs:54`). The connectors catalog lists Notion and others as `mcp_candidate` (`src/connectors.rs:58-80`) with no way to start one.
* **F07.** "Signed out" is set only on `invalid_grant` from a refresh (`src/oauth.rs:940`), which matches Google's Testing-mode rule that access ends 7 days after consent (`packaging/macos/README-google-signin.md:41`). It is not the removed shared client ID: a refresh uses the client ID stored in the account record (`src/oauth.rs:933`). But Google's token endpoint asks desktop clients for the client secret, and `token_secret` (`src/oauth.rs:467-468`) sends one only when the build has a compiled-in secret and the record's client ID equals the compiled-in ID. A release build has no compiled-in secret (D1 keeps secrets out of CI), so no Google sign-in or refresh can succeed on it, whichever client ID it uses.
* **F09.** `self_model::describe` (`src/self_model.rs:129`) and the `describe_self` tool (`src/tools/personal.rs:318`) report state (mode from the live policy, refusals, egress, a "limits" line) but not capabilities; the system prompt (`src/agent.rs:621-640`) adds only `SAFETY_LINE`. So "no" is the honest answer to "can you self evolve?" today, and Heron cannot say what it can do instead.

## Goals

* **G1.** The owner can select several conversations and delete them in one action. Running ones are kept and named. Pinned ones are kept unless the owner picks the separate "including pinned" button.
* **G2.** Optional expiry deletes conversations whose last activity is older than N days, never a pinned one, one that is running, or one with an ask waiting or an approved action being carried out. Off by default.
* **G3.** Scheduled and automation runs no longer appear in the sidebar. Each schedule shows its run history, and each run made after this ships links to its transcript (or says the transcript was deleted).
* **G4.** The mode picker says when an agent's ceiling caps the mode and which mode scheduled runs use; every ask card names the rule that asked, and asks that hold in every mode say so.
* **G5.** A missing CLI shows **Install**. npm and Homebrew installs run after the owner's click on a sheet that shows the exact, version-pinned command, with streamed output and Cancel; other installs open the official page. Heron detects the CLI afterwards without a restart.
* **G6.** A release build signs in to Microsoft (Outlook mail and calendar) with the owner's client ID (on hold: the owner has not registered the Entra app yet), and to Google with the owner's client ID plus the secret entered once at runtime (F07). GitHub, Notion and Linear can be added from Connections as preset MCP servers, each only if F05v finds an official stdio package for it.
* **G7.** A release build can sign in to and refresh Google accounts once the owner has entered the client secret.
* **G8.** Asked what it can do, Heron answers from computed capability lines that never claim a feature that is off or absent.

## Non-Goals

* **Per-agent model across providers.** F08 builds only the single-provider slice: a named agent may pin a model on the provider Heron is already configured for. Picking a provider per agent (Claude for one agent, GPT for another, a local model for a third) is designed in C1 and C3.
* **Google verification.** Publishing the Google consent screen to Production (the only end to the 7-day sign-out) needs Google's verification and likely a security assessment for Gmail scopes. That is an owner action outside the code; F07 makes weekly re-sign-in work meanwhile.
* **Remote (Streamable HTTP) MCP.** Notion's and Linear's official servers are remote with OAuth. F06 uses stdio servers with API tokens; remote MCP stays with `docs/connector-platform.md` and C5.
* **Running piped shell installers** (`curl … | bash`) or downloading binaries. Those open the official page.
* **Permission changes.** The D2 carve-out, the ceiling-reset bug B5 and the rest of the permission side of Item 3 are bug unit U04. F04 is UI, one reason field and one read route.
* **"Would be allowed now" on waiting asks.** Recomputing a verdict needs the original call, taint, narrowing and grants, which the `approvals` row does not hold (`src/store.rs:378-381`). Cut.
* **A Slack read source** (a new OAuth provider and sync, about 2-3 d). Later.
* **Backfilling links** for run sessions made before F03 ships.
* **New dependencies.**

## Critical User Journeys

### CUJ 1: Clear old chats (F01, F02)

The owner presses Select in the sidebar and picks 12 conversations. Select mode lists every conversation, not just the recent ones. Cmd-click and Shift-click also select. The owner presses **Delete 12**, and a confirmation panel opens inside the sidebar, not as a system dialog. If any of the 12 are pinned, the panel offers **Delete 10** and a separate **Delete 12, including 2 pinned**. The owner confirms. Those not pinned are deleted, except one that is still replying: it stays, with "1 conversation is still running and was kept". Later, in Settings › General, the owner sets **Delete conversations older than** to 30 days (the choices are Never, 7, 30 and 90) (pinned ones, running ones and ones waiting for an answer are kept; this includes scheduled-run transcripts and archived conversations).

### CUJ 2: Find last night's digest (F03)

The sidebar shows only the owner's chats. In Schedules, **Morning digest** has **History**: one row per run with time, status and **Open transcript**. That opens the run as a normal conversation, not a read-only one: Heron has no read-only chat mode. The conversation keeps its taint, so anything the owner does in it is checked as for any tainted conversation. A run whose transcript was deleted by expiry shows "Transcript deleted". A "Show scheduled runs" toggle at the bottom of the sidebar brings all run sessions back, including old "⏰" ones.

### CUJ 3: Why did it ask? (F04)

The owner sets **Don't ask**. Chatting with the agent Cloudy, an ask still appears. The mode picker shows "Cloudy is limited to Ask (change in Agents)". Another ask's card says "Asked because this conversation includes outside content: Heron asks before changing anything or sending anything then, in every mode." Under the picker: "Scheduled runs use Background mode: Ask (change in Settings › Background)". The Inbox shows the 14 waiting asks from scheduled runs, each with its reason, and **Dismiss all waiting**.

### CUJ 4: Install Codex (F05)

Settings › Model lists Codex as not installed with **Install**. The sheet shows `npm install -g @openai/codex@0.179.0` (the version F05v verified), says it runs third-party code from the npm registry with access to your home folder, and has **Install** and **Cancel**. Output streams in. On success Heron finds `codex`, shows its version, and offers **Sign in** (`codex login`). For Cursor, **Install** opens the official page, and Heron re-detects when the owner comes back to the app (or presses **Check again**). For fx and Muse, which have no official installer, Settings shows no Install button.

### CUJ 5: Connect Outlook and GitHub (F06)

(The Microsoft half is on hold, see Status.) On a release build made with the owner's client IDs in CI, **Sign in with Microsoft** is active and Outlook mail and calendar appear as sources. In Connections › Add, **GitHub** asks for a fine-grained token, saves it in the vault, adds the GitHub MCP server untrusted with its version pinned, and says "Restart Heron to use it".

### CUJ 6: Google signs back in on a release build (F07)

Connections › Google › **Client secret** names the client ID in use (the bundled one, or the owner's own) and takes its secret once. Signing in and weekly refreshes then work on the release build. The sheet repeats that Testing mode signs Heron out every 7 days until the Google app is published.

### CUJ 7: "Can you self evolve?" (F09)

Heron answers from its capability lines: "Not yet. I can't change, merge or install my own code. I keep an activity log you can read, and I can suggest actions as cards. Self-evolution (recording my failures and proposing fixes as draft pull requests for you to review) is designed but not built." When self-evolution Graph 1 ships, that doc's unit replaces the "not built" line with its real state.

## Technical Plan

### F00. One schema step

Step 13 per the program doc (after Agent Link Phase 2's step 12; renumbered at merge if the program doc says so). Two added columns, both defaulted, no rebuild:

* `job_runs.session_id TEXT` (nullable): the conversation the run wrote to.
* `approvals.ask_reason TEXT NOT NULL DEFAULT ''`: the `AskReason` code (F04).

The step is appended to `STEPS` (`src/store.rs:350`) and the fingerprint pair in `the_schema_cannot_change_without_a_new_version` (`src/store.rs:3408-3413`) is re-pinned. The upgrade tests (`a_database_from_the_released_version_is_upgraded_with_everything_in_it_and_a_copy_kept`, `:3119`; `an_upgraded_database_and_a_new_one_are_the_same_shape`, `:3175`) start from format 12. The new test is named without the step number: `job_run_session_and_ask_reason_columns_upgrade`.

**Built** (`feat/conversations-expiry`, `08858793`, `121773ec`): data format 13 (`to_v13`), as above. The `ask_reason` column exists, but nothing writes it until F04a.

### F01. Multi-select and bulk delete

**Built** (`feat/conversations-expiry`, `6f3f1714`). Mac only. There is no new core route.

* **Store.** `ChatStore.bulkDelete(ids:includingPinned: = false) async -> BulkDeleteResult` lives in `ChatAndApprovalsStores.swift`. It calls the existing `DELETE /api/sessions/{id}` for each id in turn. `BulkDeleteResult` has four lists: `deleted`, `keptRunning` (a 409 because the reply is still running), `skippedPinned` and `failed` (id → message).
  * A 409 is reported, not retried.
  * Any other failure is collected, and the loop goes on to the next id.
  * Deleting the open conversation starts a new one.
* **Sidebar.**
  * **Select** mode lists every conversation, not only the first 8. Cmd-click toggles one; Shift-click selects a range.
  * **Delete N** opens a confirmation panel (`BulkDeleteBar`) inside the sidebar, not a system dialog, so a render test can show it.
  * Pinned conversations are skipped unless the owner presses the separate button **Delete N, including M pinned** (`BulkDeletePlan`).
* **Before U03.** Without U03's fix (B2: deleting a conversation started in a project failed on a foreign key), bulk delete would fail on those conversations. U03 is in this branch's base.

### F02. Optional expiry

**Built** (`feat/conversations-expiry`, `37df8551`, `39a2c482`, Mac part in `6f3f1714`):

* **Config.** `Config.conversations: ConversationsConfig { expire_after_days: u32 }` (`#[serde(default)]`, 0 = off). It is left out of `config.toml` while it is the default.
* **Settings key.** `GET /api/settings` and `POST /api/settings` (`src/server.rs:334`) carry `conversations_expire_after_days`. It takes 0, 7, 30 or 90; any other value returns 400.
* **Mac picker.** Settings › General shows **Never**, 7, 30 and 90 days. It reads the settings back after saving, so a refused value leaves the old one showing.
* **`Store::expire_sessions(cutoff_unix: i64, keep: &HashSet<String>) -> Result<usize>`.** It finds old sessions with `sessions_older_than(cutoff)` (`updated_at` in unix seconds below the cutoff). It deletes each one not in `keep` through `delete_session`, so U03's cleanup applies. Archived sessions are not exempt.
* **`delete_session`** also runs `UPDATE job_runs SET session_id = NULL WHERE session_id = ?`.
* **`app::expire_conversations(store, cfg, now, running: &RunsInProgress)`.** It is modelled on `link::archive_idle_sessions` (`src/link/mod.rs:312`). `keep` is the union of three sets:
  * pinned sessions (`sessions_with_flag(SessionFlag::Pinned)`);
  * sessions with an `approvals` row in status `new` or `running` (`sessions_with_open_approvals`), because an approved action still being carried out must not lose its conversation;
  * old sessions that are in `App.runs` (`src/app.rs:70`), meaning they have a run in progress.
* **When it runs.** It is called from `App::run_due_schedules`, after the paused check, so expiry never runs while Heron is paused. It runs at most once in 24 hours.
  * kv `conversations_expired_at` holds the last pass in unix seconds.
  * The stamp is written before the pass, so a pass that fails is retried the next day, not on every scheduler tick.
  * A stamp dated in the future (the clock was moved back) does not block expiry.
* **Audit.** When at least one conversation was deleted, the count goes to the audit log: `store.audit("", "expire_conversations", "{days}", "allow", "deleted {n}")`. A pass that deletes nothing writes no row.
* **Scheduled runs are held.** `App.runs` held HTTP chat runs only. `job_work` and `run_automation` now hold their session id in it (`self.runs.hold(&sid)`) for the life of the run. So a scheduled run that is parked on an approval is never expired mid-run.

### F03. Scheduled runs out of conversations

**Built** (`feat/conversations-expiry`, `827b6192` core, `6f3f1714` Mac):

* **Run ids.** `run_job` passes its `run: Option<i64>` (the `job_runs.id`) down to `job_work` and `run_automation`.
  * When it is `None` ("Run now", event triggers), `run_job` first calls the new `Store::start_job_run(schedule_id) -> Result<i64>`, so every scheduled run has a row, and closes the row with `finish_job_run` when the run ends.
  * Before the risk notice is accepted (`risk_notice::blocks`), no row is written.
  * A failure to write the row never stops the run.
  * A row left `running` by a crash is marked `unknown` on recovery, with an Inbox note.
  * After the session is created, `Store::link_job_run(run_id: i64, session_id: &str)` records it.
* **Automations** keep the `runs` table. `run_automation` adds `"session_id"` to the record JSON it already writes (`src/app.rs:1856`, `:1860`). No schema change. An automation started by the scheduler also has a `job_runs` row, so its History shows two rows for one run: one `job` row and one `automation` row.
* **Sidebar.** `Store::list_sessions(limit, include_runs: bool)` applies `origin NOT IN ('schedule','automation')` in SQL when `include_runs` is false. That way the 500-row window holds only the owner's chats.
  * `GET /api/sessions` lists run sessions when `?include_scheduled=true` or `?include_scheduled=1` is given.
  * The CLI's `heron sessions` list (`src/main.rs`) still shows run sessions: it is not the sidebar.
  * `Origin::Proactive` sessions ("Do it" from a card) stay visible, because the owner started them.
* **History route.** The existing `GET /api/schedules/{id}/runs` handler is extended, not duplicated.
  * It takes `?limit=`: default 10, clamped to 1-50.
  * It returns `[{source: "job"|"automation", ts, finished_at, status, note, tokens, record, session_id}]`, merging `job_runs` and `runs` rows by `ts` descending.
  * A `job` row has `tokens: 0` and `record: {}`. An `automation` row has `finished_at = ts` and `note: ""`.
  * Existing fields keep their names and meaning, so the desktop UI (`src/bin/desktop/views_bridge.rs:295`) still reads them.
  * `session_id` is null for old rows, and for a row whose session no longer exists: `job_runs` is joined to `sessions`, and an automation's id is checked with `session_exists`.
  * The transcript opens through the existing `GET /api/sessions/{id}`.
* **Mac.**
  * `SchedulesStore` gains `history(for:)`.
  * Schedules › **History** lists the rows and reports a load that failed.
  * **Open transcript** (`AppModel.openTranscript`) opens the session as a normal conversation. The first draft said read-only, but no read-only chat mode exists, and adding one changes the composer.
  * A null `session_id` shows "Transcript deleted".
  * The sidebar toggle "Show scheduled runs" passes `include_scheduled`.

### F04. Don't-ask mode UI

* **One walk, with its reason.** `Policy::decide_with_reason(&Call, &ToolCtx, Option<&Narrowing>) -> (Verdict, Option<AskReason>)` replaces the body of `decide_narrowed` (`src/permissions.rs:526`), which becomes `.0` of it, so there is one implementation. Each `return Verdict::Ask` in `decide_unreviewed`, in `egress::gate::tighten` and in `review::tighten` returns its code. `AskReason` (serde `snake_case`): `ask_rule`, `spoken_turn`, `secret`, `outside_content`, `computer`, `outside_read`, `mail_draft`, `egress`, `local_review`, `agent_ceiling` (the narrowed mode is below the session mode and the unnarrowed mode would have allowed), `mode`, `other` (any Ask without a code).
* **Carrying it.** `ApprovalRequest` (`src/permissions.rs:657-673`) gains `reason: AskReason`; the live SSE `approval` event (`src/server.rs:942-943`) carries `reason`; `park_approval` (`src/store.rs:1559`) gains an `ask_reason: &str` parameter, as does the journal's insert (`src/journal/sql.rs:148`); `ParkedApproval` and `approval_rows` return it.
* **Card copy.** One fixed sentence per code. The every-mode codes (`spoken_turn`, `secret`, `outside_content`, `computer`, `egress`) add "Heron asks for this in every mode". With D2 built by U04, the `outside_content` sentence on a scheduled run adds "(adding to Heron's own task list doesn't ask)".
* **Ceiling and background mode.** `GET /api/agents` already returns `mode_ceiling` (`src/server.rs:1790`), and agent rows already show it (`AgentsView.swift:134-139`). The mode picker adds, for the current conversation's agent, "<Agent> is limited to <ceiling> (change in Agents)" when the ceiling is below the chosen mode (order: read-only < ask < auto < yolo), and always "Scheduled runs use Background mode: <daemon_mode>". `daemon_mode` comes from `GET /api/settings`.
* **Waiting asks.** The Inbox lists `approvals` in status `new` with their reason. **Dismiss all waiting** calls a new `POST /api/approvals/dismiss-all` (body `{}`; reply `{dismissed: n}`), which calls the existing `Store::dismiss_approval` (`src/store.rs:1620`) for each `new` row, so a parked run gets the same answer as a single Dismiss. It is guarded like `/api/approvals/{id}` and joins `OWNER_ONLY_ROUTES` when U.R lands. No ask is approved without a click.
* The permission-side fixes (D2 carve-out, B5 ceiling reset on edit, B6 persona under yolo) are bug unit **U04**.

### F05. Install button for missing CLIs

**Built** (`feat/install-buttons`): `0b3732ac` (F05v, CLI half), `adff534a` and `8b44e0f0` (core), `f02c00de` and `22cf1096` (Mac), and `1e990e33` (Windows). The code is in `src/install.rs`, the routes in `src/server.rs`, and the table in `src/cli_llm.rs`.

**Data.** `CliSpec.install_hint: &str` becomes `install: InstallMethod`. The page URL lives inside the `Page` variant, not in a separate field.

```text
enum InstallMethod { Npm { package: &'static str, version: &'static str }, Brew { formula: &'static str }, Page { url: &'static str }, NoInstaller }
fn install_command(m: &InstallMethod) -> Option<Vec<String>>   // ["npm","install","-g","pkg@version"] | ["brew","install",formula]; None for Page and NoInstaller
fn install_command_for(id: &str) -> Option<Vec<String>>         // the table row for a provider id, nothing else
fn install_text(spec: &CliSpec) -> String                        // replaces install_hint in status and error text
```

* **Where names come from.** Package names, formulas and versions live only in this table and come from F05v's file. No model, tool, request body or config value supplies them.
* **`install_hint` is gone.** `install_text` replaces every use of it (`src/cli_llm.rs:771-790`, `:1684`, `:2424`). The test `missing_binary_errors_with_install_hint` is renamed `missing_binary_errors_with_install_text`.
* **No casks.** The build has no `cask` flag, because no verified row uses a cask.
* **Homebrew is not version-pinned.** brew installs the current formula, and the sheet says so.
* **The settings list carries the offer.** `GET /api/providers` returns an `install` object per provider: `{kind: "npm"|"brew"|"page"|"none", command, url}`.

**Table.** F05v checked each row against the vendor's own page on 2026-12-18. A row it could not verify is `Page`, or `NoInstaller` when no official source exists.

| id | Method (built) | Note |
|---|---|---|
| `claude-cli` | `Npm @anthropic-ai/claude-code@2.1.352` | The vendor also lists a brew cask; npm is used because it can be version-pinned |
| `codex-cli` | `Npm @openai/codex@0.179.0` | Same as above |
| `copilot-cli` | `Npm @github/copilot@1.0.128` | |
| `qwen-cli` | `Npm @qwen-code/qwen-code@0.30.6` | |
| `gemini-cli` | `Npm @google/gemini-cli@0.74.1` | |
| `cline-cli` | `Npm cline@3.0.77` | |
| `opencode-cli` | `Npm @opencode/cli@2.6.3` | Checked against the vendor README and the npm repository link |
| `pi-cli` | `Npm @earendil-works/pi-coding-agent@1.10.0` | |
| `goose-cli` | `Brew block-goose-cli` | Not version-pinned |
| `grok-cli` | `Page https://grok.com/product/build` | The vendor page offers only `curl … \| bash`. A `grok-build` cask exists, but the vendor page does not list it |
| `cursor-cli` | `Page https://cursor.com/cli` | The official install is `curl … \| bash` |
| `antigravity-cli`, `kiro-cli` | `Page` (vendor docs URL) | |
| `fx-cli`, `muse-cli` | `NoInstaller` | No official source found. `install_text` says to install it yourself so the binary is on PATH |
| `custom-cli` | `NoInstaller` | No Install button. Its text stays "Set [llm] cli_command to the binary." |

npm runs the package's lifecycle scripts (no `--ignore-scripts`), because Claude Code needs them.

**Routes.** All three share one path, keyed by provider id, with one job at a time. They are guarded by `local_connector_admin` (`src/server.rs:2129`) until U.R lands, then listed in `OWNER_ONLY_ROUTES`. They are not in `another_device_may_call` (`src/server.rs:97`), and another device gets 403. No tool calls these routes, so no model and no "Don't ask" mode can start an install. Errors use Heron's usual body, `{error: "<sentence>"}`.

* **`POST /api/providers/{id}/install`**
  * 202 `{job: u64}` when the install starts, with an audit row `provider.install` that holds the command.
  * 404 for an unknown id.
  * 400 for `Page` and `NoInstaller`: "Heron does not run an installer for X. Install it from <url>." or "There is nothing for Heron to install for X."
  * 409 while another install runs.
  * 409 when `npm` (that is, Node.js) or `brew` does not resolve, with the download URL in the sentence.
  * 500 when the process cannot start.
* **`GET /api/providers/{id}/install?from=N`**
  * Returns `{job, lines: [string], next, dropped: bool, done: bool, exit_code: i32|null, error: string|null, installed: bool|null}`.
  * `N` counts lines since the job started. `dropped` is true when lines from before the start of the 500-line buffer were asked for.
  * `installed` is set after exit 0: true when the binary is now found.
  * A finished job is kept 10 minutes.
  * 404 for an unknown id, or when there is no job for the provider (or it expired).
* **`DELETE /api/providers/{id}/install`**
  * 204 when it cancels, with an audit row `provider.install_cancel`.
  * 404 when nothing is running for that provider.

**Running.** The `InstallRunner` trait has four methods: `resolve(tool)`, `spawn(program, args, env)`, `detect(binary)` and `parent_env(key)`. `RealRunner` is the real one; the tests use a fake.

* **Environment.** The real runner uses no shell and calls `env_clear()`. It then passes only `CHILD_ENV_ALLOWED` (`src/cli_llm.rs:1613`) plus `INSTALL_ENV_EXTRA` (npm's and Homebrew's prefix, cache and registry variables).
* **PATH.** `PATH` is rewritten to put the folder of the resolved `npm` or `brew` first, so that `#!/usr/bin/env node` finds node from a core started by the GUI.
* **Cancel on Unix.** The install runs in its own process group (`process_group(0)`). Cancel sends `SIGTERM` to the group, then `SIGKILL` after a 3-second grace.
* **Cancel on Windows.** The install starts with `CREATE_NEW_PROCESS_GROUP | CREATE_NO_WINDOW`. Cancel runs `taskkill /T /F` on the child, because `npm.cmd` runs `node`.
* **Platforms.** Install stays enabled on Windows and Linux: npm works there, and brew reports that it is missing.
* **Sandbox.** The runner runs outside the agent sandbox, because it needs the registry.

**Errors mapped to fixed sentences.**

* npm `EACCES` or `EPERM`: suggest the `~/.npm-global` prefix, which Heron already searches (`src/cli_llm.rs:516-556`).
* Network errors (`ENOTFOUND`, `ETIMEDOUT`, `ECONNRESET`, `EAI_AGAIN`).
* Any other non-zero exit: its exit code.
* A clean exit when the binary is still not on PATH: the sheet says so.

**Re-detect.** On exit 0, the core looks for the binary, and `GET /api/providers` shows it. The sheet then offers the provider's `login_run` step, if it has one. For `Page` installs, the Mac shows **Check again**. It also re-reads the provider list when the app becomes active, but only while a page install is waiting.

**Mac.**

* The install store lives in `SettingsAndFirstRunStores.swift` and the sheet in `InstallSheetView.swift`.
* While an install runs, the sheet cannot be closed, and a second install cannot start.
* A page URL must be `https`.

**Approval.** Every install runs third-party code with the owner's home access (npm install scripts, Homebrew formulas). The owner's click in the sheet that shows the exact command is the approval, and the sheet says so in one line.

### F06. Connections: Outlook, GitHub, Notion, Linear

* **Client IDs in release CI (owner decision 2026-12-18, D1).** `.github/workflows/release.yml` passes `HERON_GOOGLE_OAUTH_CLIENT_ID: ${{ vars.HERON_GOOGLE_OAUTH_CLIENT_ID }}` and `HERON_MICROSOFT_OAUTH_CLIENT_ID: ${{ vars.HERON_MICROSOFT_OAUTH_CLIENT_ID }}` in the `env:` of all three macOS build steps on `integration/0.4.2` (`build-app.sh --sign`, `--self-signed` and `--unsigned`, `.github/workflows/release.yml:135`, `:141`, `:146`; `--self-signed` came with the stable-identity signing fix `e3ee1600` and is the one releases use now). Build on that base: `main` still has two steps. The Windows and Linux jobs get neither: Connections sign-in is in the Mac app. Repository variables, not secrets: the IDs are public. No client secret is set in CI, ever.
* **README.** `packaging/macos/README-google-signin.md` changes: `:7` (Heron releases now carry the owner's client IDs; other builders still use their own), `:14` and `:123` (the client ID may be a repository variable for release builds), §6 (the Microsoft button is on in releases). `:15` (the secret never goes in CI) stays. The Entra app must be multi-tenant ("any organizational directory and personal Microsoft accounts"), because Heron signs in through `/common`.
* **Owner step (needs-human):** create the Entra app (public client, redirect `http://localhost/oauth/callback/microsoft`, no secret) and set the two variables. **On hold (owner, 2026-12-17):** skip the Entra app for now. Until then the Google variable can be set alone, and F06a still wires both.
* **Outlook.** No code: with the Microsoft client ID compiled in, the existing Graph mail and calendar paths (`src/oauth.rs:1168`, `:1180`) work. The release-build check is F06a's workflow grep plus the hand check; `option_env!` cannot be observed from a unit test.
* **MCP presets.** `PRESETS: &[McpPreset]` in `src/connectors.rs`, each `{ id, name, command, args (with pkg@version), token_env, token_help_url }`, filled only from the preset lines (`github`, `notion`, `linear`) that F05v-presets adds to `docs/designs/reviews/heron-0.4.2/f05v-install-methods.txt`, and only from lines marked `VERIFIED`. A preset is listed only if its package is published by the service's own vendor (for example the GitHub org for GitHub); a third-party package is `OMIT`. Shown on the connector cards that are `mcp_candidate` today.
* **Token storage.** `McpServerConfig` gains `env_secrets: BTreeMap<String, String>` (env var name → vault key, `#[serde(default)]`). `McpClient::connect` (`src/mcp.rs:53-54`) resolves each after `env_clear()` from the vault; a missing secret means the server does not start and `mcp_status` says why. The token is stored with `connectors::put_api_key(cfg, id, token)` (`src/connectors.rs:252`), so its vault key is `connector_<id>_api_key`.
* **Route** `POST /api/connectors/presets/{id}` body `{token}` → `{id, status: "saved_restart"}`; 404 unknown preset; 409 when the vault is not the native Keychain (as `start_oauth` refuses, `src/server.rs:2711`); guarded by `local_connector_admin` and listed in `OWNER_ONLY_ROUTES` when U.R lands. It writes an `[mcp.servers]` entry with `trust = false`, the pinned args and `env_secrets`, never adds the server to `[mcp] trusted`, and the config text never contains the token. "Restart Heron to use it", as today's MCP routes say. When C5 (7a) ships, presets become pinned entries in its review sheet.

### F07. Google client secret at runtime

* **Rule.** For Google: if the build has a compiled-in secret and the record's client ID equals the compiled-in ID, send the compiled-in secret (today's rule); otherwise, if the vault holds `google_oauth_client_secret:<that exact client id>`, send it; otherwise send none. A release build (compiled-in ID, no compiled-in secret, D1) therefore uses the vault secret for its own bundled ID, and an own client ID uses its own. The bundled secret is still never sent with another client ID.
* **Signature.** `token_secret(provider, client_id, bundled_id, bundled_secret, vault: &dyn Fn(&str) -> Option<String>) -> Option<Cow<'static, str>>`, still pure for tests. `token_fields` and `redeem` (`src/oauth.rs:616`) take the resolved secret as an argument; their callers (the sign-in exchange in `server.rs` and `access_token_with_generation`, `src/oauth.rs:934`) hold `cfg` and pass `|k| cfg.load_secret(k)`. The comment at `src/oauth.rs:458-460` ("Never user-entered") and the intent of `src/oauth/tests.rs:98` are updated on purpose.
* **Client ID.** No new config. Sign-in already takes the client ID from the account record, then the request body, then `stored_client_id`, then the bundled one (`src/server.rs:2724-2737`).
* **Route** `POST /api/oauth/google/client-secret` body `{client_id, secret}` → 204; 400 when the client ID fails the same validation `begin` applies (`src/oauth.rs:417`); 409 without the native Keychain; guarded by `local_connector_admin` and listed in `OWNER_ONLY_ROUTES` when U.R lands. The secret goes into the vault under `google_oauth_client_secret:<client_id>`, a runtime key distinct from the build-time Keychain item `heron-google-oauth-client-secret` that `build-local-with-oauth.sh` reads. It is sent only to Google's token endpoint, never in a URL, a log or an error message (redaction test).
* The sheet names the client ID it is for, repeats the 7-day Testing-mode rule and the publish-to-Production path.

### F08. Per-agent model

**Built: the single-provider slice** (`feat/per-agent-model`: core in `b76dedce` and `6274a686`, Mac in `c666e376` and `4b0e9e3d`). The owner cleared per-agent model to build now. C1 (the provider registry) is unbuilt and unapproved, so this slice uses only the provider Heron is already configured for.

* **Data.** `NamedAgent` (`src/agents.rs`) gains `model: Option<String>`, which defaults to none. An agent file from before this change still loads. The value is a bare model name on the configured provider, never `provider:model`.
  * It is checked by the same rule as a job's model pin, `job_opts::check_model_pin`: no spaces, no leading dash, at most 80 characters.
  * `agents::set_model(store, id, model)` sets it, and an empty name clears it.
* **Which model a turn uses.** `Agent::turn_pin(session_id)` decides, in this order:
  1. A job's own pin (`Agent.model_pin`).
  2. The model of the named agent the conversation runs as.
  3. Otherwise Heron's model.

  `@Name` turns and `delegate` calls share the conversation, so they use the agent's model too. A delegate to a generic sub-agent keeps the parent's model. A stored name that fails the check is ignored, and the turn falls back to Heron's model; a hand-edited file never fails a turn. The event stream's `Model` event says why: "<Agent>'s own model".
* **A CLI provider** gets the name as `--model`.
* **The model is not a permission.** It changes nothing the agent may do: the mode ceiling and the rules are unchanged. Test: `a_model_pin_never_widens_what_a_named_agent_may_do`.
* **API.** `GET /api/agents` returns `model` for each agent (`null` for Heron). `POST /api/agents` and `POST /api/agents/{id}` take an optional `model`:
  * a string sets it;
  * `""` or `null` clears it;
  * leaving the field out changes nothing;
  * a name that fails the check returns 400, and nothing is saved.
* **Mac.**
  * The Agents form has a **Model** picker with two choices, "Same as Heron" or "A specific model". The second takes free text, which the core checks. There is no model-list route on this base yet.
  * The agent list names each agent's model.
  * The app sends `model` only when the owner changed it.
  * A name the core refuses keeps the editor open, and nothing is saved.
* **Found while building, fixed in U21.** `POST /api/agents/{id}` without `instructions` wiped the instructions (and a missing `mode_ceiling` reset a read-only agent to `ask`). Fixed on `fix/inv-store` (`d17d4cf5`, merged into `integration/0.4.2`): a missing field keeps the stored value.
* **This conflicts with the umbrella.** [heron-model-hub.md](heron-model-hub.md) § Shared types says C3 adds no new fields to `NamedAgent`. [heron-bots.md](heron-bots.md) keeps bot data in kv `agent_profiles` (owner, round 2, Q3), because an old build drops unknown fields when it saves. Here the field is optional, so an old build that saves the list drops only the model. That narrows nothing.
  * When C3.B8 lands, its `BotProfile.model` (a model ref) supersedes this field. C3.B8 moves the value into `BotProfile.model` and removes `NamedAgent.model`, unless the owner chooses to keep it.
  * This is recorded as an owner call in the umbrella's § Owner choices vs. invariants.
* **Still designed elsewhere.** Mixing providers per agent is in [heron-providers.md](heron-providers.md) (C1: provider registry and `provider:model` refs, P1-P7) and [heron-bots.md](heron-bots.md) (F5 bot creator with a model field, B8-B10; F6 bot calls, B11-B15).

### F09. Capability lines

* `self_model::describe` gains capability lines built with its existing `line()`/`sourced()`/`render()` helpers (`src/self_model.rs:108-205`), each with a `Source` so "no source, no line" holds. New `Source` kinds: `Build` (compile-time features) and `Config`. Lines: tool groups on; connected sources; schedules and automations; code mode; suggestion cards and the proactive level; computer use on or off; MCP servers attached; the permission mode from the live policy (as the existing `mode` line, `:138-140`); and the fixed `Build` lines "I can't change, merge or install my own code" and "Self-evolution: not built". The existing "limits" line (`:141`) is reused, not repeated.
* The system prompt gains a short `# What you can and cannot do` block rendered from those lines, appended after `SAFETY_LINE` (`src/agent.rs:639`). `describe_self` already renders `describe`.
* [heron-self-evolution.md](heron-self-evolution.md) owns the self-evolution line after this: its Graph 1 unit replaces "not built" with "off" or "on, last cycle <date>", and SE14a adds provider lines. F09 owns the function and the prompt block.

## Alternatives Considered

* **F01 as a core batch route.** One `POST /api/sessions/delete {ids}` would be atomic per call, but per-id results are what the owner needs, and the single route already exists. Rejected for now.
* **F02 as auto-archive instead of delete.** Archiving already exists (`SessionFlag::Archived`, `archive_idle_sessions`) and is reversible, but archived rows still pile up and the owner asked for deletion. Rejected; expiry is off by default and keeps pinned, running and waiting ones.
* **F03 by deleting run conversations after each run.** Loses the transcript, which is the useful part when a job fails. Rejected.
* **F03 by archiving run sessions** instead of an origin filter. Hides them without a schema change, but mixes "owner archived it" with "a job made it", and the toggle could no longer show only run sessions. Rejected.
* **F04 `ask_reason` as a second walk over the rules.** Drifts from `decide` on the next rule change, and a wrong "asks in every mode" sentence is misleading security text. Rejected for one walk that returns its reason.
* **F03 opening a run's transcript read-only.** The first draft's choice. No read-only chat mode exists, and adding one changes the composer and its tests. Built as a normal (tainted) conversation instead; a read-only flag on `ChatStore` with a composer guard stays possible later.
* **F04 auto-approving waiting asks the new mode would allow.** Approves actions the owner never saw, and the waiting asks are under the background mode anyway. Rejected.
* **F05 copy-the-command only** (Copy, official page, **Check again**, as CLI sign-in does today, `SettingsAndFirstRunStores.swift:691`). About 0.5 d and no runner. It was the fallback in case F05a slipped; F05a was built, so it is not needed. Rejected as the default because the owner asked for an Install button, and npm installs are the common case.
* **F05 running every installer, including piped shell scripts.** Runs unreviewable remote scripts. Rejected: page links.
* **F05 installing through the agent's shell tool.** Would put installs under the agent's mode and taint, so a model could start one. Rejected: owner route only.
* **F06 remote MCP for Notion and Linear.** Their official servers; needs remote transport and OAuth (about 2-3 d). Later, with C5.
* **F08 waiting for C1 before any per-agent model.** The owner cleared per-agent model to build now, and C1 is unbuilt. The single-provider slice is small, adds no permission, and C3.B8 can move it into `BotProfile.model` later.
* **F07 shipping the Google secret in CI.** Owner decision D1 forbids secrets in CI. Rejected.
* **F07 a new `[oauth] google_client_id` setting.** Duplicates the account-record, body and stored client ID paths that exist. Rejected.
* **F09 a hand-written capabilities paragraph in the persona.** Goes stale the day a feature ships or is turned off. Rejected: computed lines.

## Risks & Mitigations

| Risk | Mitigation |
|---|---|
| Bulk delete removes something the owner wanted | One confirm with the count; running kept; audit row |
| Expiry deletes a conversation a schedule, project or approval still points at | Running, pinned and waiting kept; U03's cleanup per id; `job_runs.session_id` nulled; off by default |
| Expiry deletes scheduled-run transcripts the owner later wants | Stated in the setting's copy; History shows "Transcript deleted" |
| An install runs a malicious package (typo-squat, compromised release) | Names and npm versions only from Heron's table, each verified by F05v; exact command shown before the click; no model input. Homebrew formulas are not version-pinned: stated on the sheet; residual |
| An install route reached by another local process | Loopback guard (`local_connector_admin`); same exposure as every owner route today (umbrella X5) |
| A preset server leaks its token | Token only in the vault and that server's environment; vendor packages only; server untrusted, so its output taints and its calls ask. `npx` fetches the pinned version at each start; its dependencies are not checked by Heron (residual, as C5 OQ4) |
| The Google secret leaks | Vault only; sent only to Google's token endpoint; redaction test |
| A release build signs in through the owner's Google project | In Testing mode only the owner's test users can sign in; others see Google's refusal. Anyone else uses their own client ID (existing path) and enters its secret through F07. Microsoft: the owner's app name is shown at consent |
| Capability text claims something false | Lines computed from config, build flags and the live policy; tests per state |

## Verification Plan

* Named unit tests per work unit, enforced with `eval/require-tests.sh`; Swift test names are checked one by one.
* **genesis:** not applicable. Nothing here judges outputs.
* **Hand checks:** F01 delete 10 including one running; F03 an upgraded 0.4.1 database hides old "⏰" rows and keeps owner chats beyond the 500 newest sessions; F05 install and uninstall Gemini CLI from a clean Node prefix, and the EACCES path with a root-owned prefix; F06 a release build from a branch with the two variables set signs in to Microsoft; F07 a release build signs in to Google after the secret is entered, and refreshes.
* **Hand checks for built units:** F08 give an agent a model, send `@Name` a message, and see the `Model` event name the agent's model; a stored bad name falls back to Heron's model. The build session recorded each built unit running in the real app or core in `orchestrate/heron-fixall/` (outside this repository).
* Mutation testing is not a gate in this round (owner, 2026-12-18).

## Work units

Checks run unsandboxed under the skein supervisor with `OPENROUTER_API_KEY` unset. Units marked **(host)** run on the owner's Mac (SwiftPM cannot build inside a node). In the check column, `\|` stands for a literal `|` (a pipe, or alternation inside quotes).

**Prerequisites outside this doc** were gate lines the coordinator would write in [heron-0.4.2-program.md](heron-0.4.2-program.md) § Gates after checking the merge: `AL-P2: merged <sha>` (schema step 12), `U03: merged <sha>`, `U04: merged <sha>`. A unit that needs one greps it first. **No check uses these lines any more.** Every unit, built or not, builds on `integration/0.4.2`, which already holds U03, U04 and Agent Link Phase 2 (decision log, 2026-12-18 F02 row), so the checks below carry no gate grep: while the merge to `main` is on hold, such a check could never pass inside its worktree.

**Ordering.** `src/**` units edit shared files (`server.rs`, `store.rs`, `config.rs`), so they run one at a time. Built: F00 → F03a → F02 on `feat/conversations-expiry`; F05a on `feat/install-buttons`; F08a on `feat/per-agent-model`. The last two were stacked on `integration/0.4.2`, not on F02. All three branches are now merged into `integration/0.4.2` (not into `main`), and the remaining units build on that. Remaining chain: F04a → F07a → F09 → F06c (F06c last because it waits on the needs-human F05v-presets). The `macos/**` units also chain. Built: F01 → F03b, then F05b and F08b on their own branches. Remaining: F04b → F07b → F06d. The dependencies below encode both chains. A **Built** row's check runs on its branch.

**Swift checks** list each required test name and fail unless `swift test list` shows `test_<name>` for every one of them.

| id | what to build | scope | depends on | check | model role |
|---|---|---|---|---|---|
| F00 | **Built on `feat/conversations-expiry`** (`08858793`, `121773ec`). Schema step 13: `job_runs.session_id`, `approvals.ask_reason`; `STEPS` entry, fingerprint re-pin, upgrade tests from format 12 | `src/**` | Agent Link Phase 2 (in the base) | `cargo test --locked && bash eval/require-tests.sh --lib -- job_run_session_and_ask_reason_columns_upgrade the_schema_cannot_change_without_a_new_version` | feature, refactoring: sonnet high |
| F01 | **Built on `feat/conversations-expiry`** (`6f3f1714`). (host) `ChatStore.bulkDelete(ids:includingPinned:)` and `BulkDeleteResult`; sidebar Select mode listing every conversation, Shift/Cmd-click, **Delete N** with one inline confirmation, pinned skipped unless confirmed separately, per-id results, running ones kept and named | `macos/**` | U03 (in the base) | `swift build --disable-sandbox --package-path macos/HeronMac && swift test --disable-sandbox --package-path macos/HeronMac && L="$(swift test list --disable-sandbox --package-path macos/HeronMac)" && for t in bulkDeleteDeletesEach bulkDeleteKeepsRunning bulkDeleteConfirmsCount bulkDeleteSkipsPinnedUnlessConfirmedExplicitly selectionToggleAndShiftRange; do printf '%s\n' "$L" \| grep -q "/test_$t\$" \|\| exit 1; done` | feature, refactoring: sonnet high |
| F03a | **Built on `feat/conversations-expiry`** (`6e63397a`, `827b6192`). `start_job_run` for unclaimed runs; run id passed to `job_work`; `link_job_run`; automation `session_id` in the run record; SQL origin filter and `include_scheduled`; extended `GET /api/schedules/{id}/runs` | `src/**` | F00 | `cargo test --locked && bash eval/require-tests.sh --lib -- job_run_links_session run_now_gets_job_run_row automation_record_has_session run_now_before_the_notice_is_accepted_writes_no_run_row sidebar_hides_scheduled_sessions sidebar_keeps_owner_chats_beyond_500_runs include_scheduled_lists_them schedule_runs_route_merges_job_and_automation_rows schedule_runs_route_keeps_old_fields` | feature, refactoring: sonnet high |
| F02 | **Built on `feat/conversations-expiry`** (`9575817a`, `37df8551`, `39a2c482`). `ConversationsConfig`; settings key (0, 7, 30, 90); `Store::expire_sessions`; `delete_session` nulls `job_runs.session_id`; `expire_conversations` keeping pinned, running, and approvals `new` or `running`; not while paused; scheduled runs held in `App.runs`; daily kv gate stamped before the pass; audit row when any were deleted | `src/**` | F03a, U03 (in the base) | `cargo test --locked && bash eval/require-tests.sh --lib -- expiry_off_by_default expiry_deletes_old_unpinned_idle expiry_keeps_pinned expiry_keeps_running expiry_keeps_waiting_approval expiry_runs_once_a_day expiry_logs_count expiry_runs_from_the_scheduler_and_not_while_paused scheduled_runs_hold_their_conversation_while_they_run delete_session_clears_job_run_link expire_sessions_deletes_only_old_ones_outside_the_keep_set settings_accepts_expiry_days` | feature, refactoring: sonnet high |
| F03b | **Built on `feat/conversations-expiry`** (`6f3f1714`). (host) `SchedulesStore.history(for:)`; Schedules › History with **Open transcript** (opens a normal conversation) and "Transcript deleted"; "Show scheduled runs" toggle; expiry picker in Settings › General (F02) | `macos/**` | F01, F03a, F02 | `swift build --disable-sandbox --package-path macos/HeronMac && swift test --disable-sandbox --package-path macos/HeronMac && L="$(swift test list --disable-sandbox --package-path macos/HeronMac)" && for t in scheduleHistoryDecodes historyOpensTranscript historyShowsDeletedTranscript historyReportsAFailedLoad sidebarToggleShowsScheduled sessionsAskForScheduledRunsOnlyWhenToldTo expirySettingPostsDays expirySettingRefusesAnOddValueAndKeepsTheOldOne; do printf '%s\n' "$L" \| grep -q "/test_$t\$" \|\| exit 1; done` | feature, refactoring: sonnet high |
| F04a | `decide_with_reason` (one walk) and `AskReason`; reason on `ApprovalRequest`, the live event, `park_approval` and the journal insert; `POST /api/approvals/dismiss-all` | `src/**` | F02, F05a, F08a, U04 (in `integration/0.4.2`) | `cargo test --locked && bash eval/require-tests.sh --lib -- decide_narrowed_equals_decide_with_reason_verdict ask_reason_outside_content ask_reason_egress_gate ask_reason_local_review ask_reason_agent_ceiling ask_reason_outside_read parked_approval_keeps_reason live_approval_event_has_reason dismiss_all_dismisses_only_new dismiss_all_never_approves` | hardest tasks: opus high |
| F04b | (host) Mode picker ceiling note and background-mode line; approval card reason sentence and every-mode label; Inbox **Dismiss all waiting** | `macos/**` | F03b, F05b, F08b, F04a | `swift build --disable-sandbox --package-path macos/HeronMac && swift test --disable-sandbox --package-path macos/HeronMac && L="$(swift test list --disable-sandbox --package-path macos/HeronMac)" && for t in modePickerShowsAgentCeiling modePickerShowsBackgroundMode approvalCardShowsReason everyModeReasonIsLabelled dismissAllCallsRoute; do printf '%s\n' "$L" \| grep -q "/test_$t\$" \|\| exit 1; done` | feature, refactoring: sonnet high |
| F05v-cli | **Built on `feat/install-buttons`** (`0b3732ac`; an agent checked each vendor page, decision log 2026-12-18 05:30 row). One line per CLI id in `docs/designs/reviews/heron-0.4.2/f05v-install-methods.txt`, format `<id>: VERIFIED npm <pkg>@<exact version> <url>`, `<id>: VERIFIED brew <formula> <url>`, `<id>: PAGE <url>`, or `<id>: OMIT <reason>` (becomes `NoInstaller`) | `docs/designs/reviews/heron-0.4.2/**` | none | `for id in claude-cli codex-cli cursor-cli grok-cli opencode-cli antigravity-cli cline-cli copilot-cli qwen-cli gemini-cli pi-cli fx-cli kiro-cli muse-cli goose-cli; do test "$(grep -cE "^$id: (VERIFIED\|PAGE\|OMIT) " docs/designs/reviews/heron-0.4.2/f05v-install-methods.txt)" -eq 1 \|\| exit 1; done` | judgment and prose: opus high |
| F05v-presets | **Needs-human** research, written by the owner or an agent the owner supervises: one line each for `github`, `notion`, `linear` appended to the same file (run on `integration/0.4.2`, where the file exists), format `<id>: VERIFIED npm <pkg>@<exact version> <url> env=<VAR>` (vendor-published package only) or `<id>: OMIT <reason>` | `docs/designs/reviews/heron-0.4.2/**` | F05v-cli | `for id in github notion linear; do test "$(grep -cE "^$id: (VERIFIED\|OMIT) " docs/designs/reviews/heron-0.4.2/f05v-install-methods.txt)" -eq 1 \|\| exit 1; done` | judgment and prose: opus high |
| F05a | **Built on `feat/install-buttons`** (`adff534a`, `8b44e0f0`, `b59c1c2a`, `1e990e33`). `src/install.rs`: `InstallMethod` (`Npm`, `Brew`, `Page{url}`, `NoInstaller`), `install_command`, `install_text` (replaces `install_hint` everywhere), `InstallRunner` (4 methods) and fake, `INSTALL_ENV_EXTRA`; job runner (no shell, allowlisted env, PATH fix, process group or Windows `taskkill /T`, one at a time, 500-line buffer); error mapping; re-detect; `install` object in `GET /api/providers`; `POST/GET/DELETE /api/providers/{id}/install` | `src/**` | F05v-cli | `cargo test --locked && cargo clippy --locked --all-targets -- -D warnings && bash eval/require-tests.sh --lib -- install_command_comes_only_from_table npm_command_pins_version page_method_has_no_command custom_cli_has_no_install install_text_names_the_exact_command install_route_refused_from_another_device install_route_404_unknown install_route_400_for_a_page_method install_route_409_when_busy install_route_409_without_npm install_env_is_exactly_allowed_set install_env_has_no_github_token_or_heron_key real_runner_passes_only_the_allowed_environment install_cancel_kills_process_group install_output_reports_dropped_lines eacces_maps_to_prefix_hint install_success_redetects provider_list_names_each_install_method missing_binary_errors_with_install_text` | hardest tasks: opus high |
| F05b | **Built on `feat/install-buttons`** (`f02c00de`, `22cf1096`). (host) **Install** button, sheet with the exact command and the third-party note, streamed output, Cancel, no close or second start while running, **Check again**, re-read on app activation while a page install waits, **Sign in** after success | `macos/**` | F05a | `swift build --disable-sandbox --package-path macos/HeronMac && swift test --disable-sandbox --package-path macos/HeronMac && L="$(swift test list --disable-sandbox --package-path macos/HeronMac)" && for t in installSheetShowsCommand installStreamsOutput installCancelCallsDelete pageInstallOpensURL checkAgainRedetects appBecomingActiveRereadsOnlyWhileAPageIsWaiting installOffersSignIn aRunningInstallCannotBeClosedOrStartedTwice; do printf '%s\n' "$L" \| grep -q "/test_$t\$" \|\| exit 1; done` | feature, refactoring: sonnet high |
| F06a | Release workflow passes the two client-ID repository variables in the `env:` of all three macOS build steps (`--sign`, `--self-signed`, `--unsigned`); no secret | `.github/**` | none | `test "$(grep -c 'HERON_MICROSOFT_OAUTH_CLIENT_ID: \${{ vars.HERON_MICROSOFT_OAUTH_CLIENT_ID }}' .github/workflows/release.yml)" -eq 3 && test "$(grep -c 'HERON_GOOGLE_OAUTH_CLIENT_ID: \${{ vars.HERON_GOOGLE_OAUTH_CLIENT_ID }}' .github/workflows/release.yml)" -eq 3 && ! grep -q 'OAUTH_CLIENT_SECRET' .github/workflows/release.yml` | feature, refactoring: sonnet high |
| F06b | README: client IDs may be repository variables for releases (D1), secrets never; multi-tenant Entra app; lines 7, 14, 123 and §6 updated | `packaging/**` | F06a | `grep -q 'repository variable' packaging/macos/README-google-signin.md && ! grep -q 'do not put it in CI' packaging/macos/README-google-signin.md && ! grep -q 'add it to CI' packaging/macos/README-google-signin.md && ! grep -q 'Heron does not ship a Google client ID' packaging/macos/README-google-signin.md && grep -q 'never put it in CI' packaging/macos/README-google-signin.md` | judgment and prose: opus high |
| F06c | `McpServerConfig.env_secrets` resolved after `env_clear` in `mcp.rs`; `PRESETS` from F05v-presets' `VERIFIED` lines only; `POST /api/connectors/presets/{id}` writing an untrusted, version-pinned server with the token via `put_api_key` | `src/**` | F09, F05v-presets | `cargo test --locked && bash eval/require-tests.sh --lib -- presets_come_from_verified_table preset_add_writes_untrusted_pinned_server preset_never_added_to_trusted preset_token_only_in_server_env preset_config_text_has_no_token preset_refused_without_native_vault missing_env_secret_does_not_start` | feature, refactoring: sonnet high |
| F06d | (host) Connections: preset cards with token field and help link; Microsoft row active when a client ID is compiled in (the Microsoft half is on hold, but this test needs no Entra app) | `macos/**` | F07b, F06c | `swift build --disable-sandbox --package-path macos/HeronMac && swift test --disable-sandbox --package-path macos/HeronMac && L="$(swift test list --disable-sandbox --package-path macos/HeronMac)" && for t in presetCardAsksForToken presetAddShowsRestartNote microsoftRowActiveWithClientID; do printf '%s\n' "$L" \| grep -q "/test_$t\$" \|\| exit 1; done` | feature, refactoring: sonnet high |
| F07a | Widened `token_secret` with the vault closure; `token_fields`/`redeem` take the resolved secret; `POST /api/oauth/google/client-secret`; redaction | `src/**` | F04a | `cargo test --locked && bash eval/require-tests.sh --lib -- token_secret_uses_bundled_for_bundled_id token_secret_uses_vault_for_bundled_id_without_bundled_secret token_secret_uses_vault_for_own_client token_secret_never_sends_bundled_with_other_id token_secret_none_for_unknown_client client_secret_route_validates_client_id client_secret_route_refused_without_native_vault google_secret_never_in_error_text` | feature, refactoring: sonnet high |
| F07b | (host) **Client secret** sheet naming the client ID in use, with the Testing-mode note | `macos/**` | F04b, F07a | `swift build --disable-sandbox --package-path macos/HeronMac && swift test --disable-sandbox --package-path macos/HeronMac && L="$(swift test list --disable-sandbox --package-path macos/HeronMac)" && for t in googleSecretSheetNamesClientID googleSecretSheetSavesSecret googleSecretSheetNeverEchoesSecret; do printf '%s\n' "$L" \| grep -q "/test_$t\$" \|\| exit 1; done` | feature, refactoring: sonnet high |
| F08a | **Built on `feat/per-agent-model`** (`b76dedce`, `6274a686`). `NamedAgent.model` (bare name, `check_model_pin`); `agents::set_model`; `Agent::turn_pin` (job pin, then agent, then Heron; delegates share it; a bad stored name falls back); `model` in the agents API | `src/**` | none (on `integration/0.4.2`) | `cargo test --locked && bash eval/require-tests.sh --lib -- a_named_agents_model_is_the_one_its_turn_and_its_delegates_ask_for an_agent_without_a_model_and_heron_itself_ask_for_no_pin a_delegate_to_a_generic_sub_agent_keeps_the_parents_model a_model_pin_never_widens_what_a_named_agent_may_do a_turn_on_an_agents_model_says_so_in_the_event_stream an_agent_file_from_before_models_still_loads_without_one an_agents_model_is_checked_like_a_jobs_model_pin an_agents_model_is_saved_listed_cleared_and_checked` | feature, refactoring: sonnet high |
| F08b | **Built on `feat/per-agent-model`** (`c666e376`, `4b0e9e3d`). (host) Agents form **Model** picker ("Same as Heron" or a name), the list shows each agent's model, `model` sent only when changed, a refused name keeps the editor open | `macos/**` | F08a | `swift build --disable-sandbox --package-path macos/HeronMac && swift test --disable-sandbox --package-path macos/HeronMac && L="$(swift test list --disable-sandbox --package-path macos/HeronMac)" && for t in editingAnAgentSendsItsModelOnlyWhenAsked anAgentWithoutAModelDecodesAsSameAsHeron anAgentsModelIsEditedSavedAndClearedFromTheForm aModelNameTheCoreRefusesKeepsTheEditorOpenAndSavesNothing theAgentListNamesEachAgentsModel; do printf '%s\n' "$L" \| grep -q "/test_$t\$" \|\| exit 1; done` | feature, refactoring: sonnet high |
| F09 | Capability lines in `self_model::describe` with `Build` and `Config` sources; prompt block after `SAFETY_LINE` | `src/**` | F07a | `cargo test --locked && bash eval/require-tests.sh --lib -- capability_lines_have_sources capabilities_say_self_evolution_not_built capabilities_never_list_disabled_feature capability_mode_comes_from_live_policy capabilities_block_after_safety_line describe_self_includes_capabilities` | feature, refactoring: sonnet high |
| verify | (host) Runs on the merge of every unit's branch. Full suite, clippy, Swift; writes `docs/designs/reviews/heron-0.4.2/verify/small-features.txt` with the commit and each command's exit code | `docs/designs/reviews/heron-0.4.2/verify/**` | F00, F01, F02, F03a, F03b, F04a, F04b, F05v-cli, F05v-presets, F05a, F05b, F06a, F06b, F06c, F06d, F07a, F07b, F08a, F08b, F09 | `cargo test --locked && cargo clippy --locked --all-targets -- -D warnings && swift build --disable-sandbox --package-path macos/HeronMac && swift test --disable-sandbox --package-path macos/HeronMac && test -s docs/designs/reviews/heron-0.4.2/verify/small-features.txt` | feature, refactoring: sonnet high |

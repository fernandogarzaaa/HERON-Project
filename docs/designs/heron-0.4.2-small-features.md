# Heron 0.4.2 small features: conversations, Don't ask, installs, connections, capabilities

* **Author:** fernandogarzaaa (drafted with Claude)
* **Date:** 2026-12-18, revised the same day after Goldfish review (ledger: [reviews/heron-0.4.2/small-features/goldfish_review_report.md](reviews/heron-0.4.2/small-features/goldfish_review_report.md)).
* **Status:** Draft, waiting for owner approval. Nothing here is built.
* **Read at:** `main` = `d6ce86d0` (v0.4.1). Line numbers are from that commit.
* **Inputs:** the owner's items 2-6 of 2026-12-18 and the scoping report `heron-audit-2026-12-18.md` (Items 2, 3, 4, 5, 6(c)); bug list `heron-0.4.1-audit.md`.
* **Program:** [heron-0.4.2-program.md](heron-0.4.2-program.md) holds the build order across this doc and the larger designs, the gate lines this doc's checks read, and the owner's open questions.
* **Owner decisions used here (2026-12-18):** D1 (public OAuth client IDs may be set in release CI as repository variables; client secrets never), used in F06. D2 (a tainted scheduled run may add to Heron's own task list without asking, and still asks before any send), used in F04 copy; the permission change itself is bug unit U04.
* **Terms from other docs.** *U03* and *U04* are the coordinator's bug units (U03: the foreign-key delete bug B2; U04: the permission side of audit Item 3, including D2). *Agent Link Phase 2* is the branch that adds schema step 12. *U.R* is the route-class unit of [heron-model-hub.md](heron-model-hub.md) (`OWNER_ONLY_ROUTES`); *X5* is that doc's "new owner routes" collision. *C5* is [heron-marketplaces-and-plugins.md](heron-marketplaces-and-plugins.md); *SE14a* and *Graph 1* are units of [heron-self-evolution.md](heron-self-evolution.md). *skein* runs each work unit as an agent in its own worktree and marks it done when its check exits 0. `eval/require-tests.sh <selection> -- <names>` fails unless every named test exists in that `cargo test` selection; it proves names, and the `cargo test` before it proves they pass.

--------------------------------------------------------------------------------

## Overview

Nine owner-visible gaps in 0.4.1, each small. Eight need no new subsystem; F05 adds a small one (an install job runner). This doc gives each one a section and one to three work units:

| # | Gap the owner saw | Feature | Size (rough) |
|---|---|---|---|
| F01 | The sidebar cannot delete several conversations at once | Multi-select and bulk delete | 0.5 d |
| F02 | Conversations pile up forever | Optional expiry, off by default | 1 d |
| F03 | 84 of 108 conversations on the owner's Mac are "⏰ job" runs | Scheduled runs leave the sidebar and appear under the schedule's history | 1.5 d |
| F04 | "Don't ask" still asks, and the app does not say why | Ceiling note, ask reasons, background-mode note | 1 d |
| F05 | Missing CLIs only say "Not installed on this Mac." | Install button | 3 d |
| F06 | Microsoft sign-in is greyed out; no GitHub, Notion or Linear | Client IDs in release CI; MCP presets | 1.5 d |
| F07 | Google accounts sign out and cannot sign back in on a release build | Google client secret in the vault at runtime | 1 d |
| F08 | Each agent cannot have its own model | Pointer to `heron-providers.md` (C1) and `heron-bots.md` (F5, F6) | 0 here |
| F09 | Asked "can you self evolve?", Heron says no and cannot explain | Capability lines in `self_model` and the prompt | 0.5 d |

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

* **G1.** The owner can select several conversations and delete them in one action; running ones are kept and named.
* **G2.** Optional expiry deletes conversations whose last activity is older than N days, never a pinned one, one that is running, or one with an ask waiting. Off by default.
* **G3.** Scheduled and automation runs no longer appear in the sidebar. Each schedule shows its run history, and each run made after this ships links to its transcript (or says the transcript was deleted).
* **G4.** The mode picker says when an agent's ceiling caps the mode and which mode scheduled runs use; every ask card names the rule that asked, and asks that hold in every mode say so.
* **G5.** A missing CLI shows **Install**. npm and Homebrew installs run after the owner's click on a sheet that shows the exact, version-pinned command, with streamed output and Cancel; other installs open the official page. Heron detects the CLI afterwards without a restart.
* **G6.** A release build signs in to Microsoft (Outlook mail and calendar) with the owner's client ID, and to Google with the owner's client ID plus the secret entered once at runtime (F07). GitHub, Notion and Linear can be added from Connections as preset MCP servers, each only if F05v finds an official stdio package for it.
* **G7.** A release build can sign in to and refresh Google accounts once the owner has entered the client secret.
* **G8.** Asked what it can do, Heron answers from computed capability lines that never claim a feature that is off or absent.

## Non-Goals

* **Per-agent model design.** F08 points to C1 and C3; nothing is designed here.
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

The owner presses Select in the sidebar, picks 12 conversations, presses **Delete 12**, confirms. 11 go; one is still replying and stays, with "1 conversation is still running and was kept". Later, in Settings › Conversations, the owner turns on **Delete conversations older than 30 days** (pinned ones, running ones and ones waiting for an answer are kept; this includes scheduled-run transcripts and archived conversations).

### CUJ 2: Find last night's digest (F03)

The sidebar shows only the owner's chats. In Schedules, **Morning digest** has **History**: one row per run with time, status and **Open transcript**, which opens the run read-only. A run whose transcript was deleted by expiry shows "Transcript deleted". A "Show scheduled runs" toggle at the bottom of the sidebar brings all run sessions back, including old "⏰" ones.

### CUJ 3: Why did it ask? (F04)

The owner sets **Don't ask**. Chatting with the agent Cloudy, an ask still appears. The mode picker shows "Cloudy is limited to Ask (change in Agents)". Another ask's card says "Asked because this conversation includes outside content: Heron asks before changing anything or sending anything then, in every mode." Under the picker: "Scheduled runs use Background mode: Ask (change in Settings › Background)". The Inbox shows the 14 waiting asks from scheduled runs, each with its reason, and **Dismiss all waiting**.

### CUJ 4: Install Codex (F05)

Settings › Model lists Codex as not installed with **Install**. The sheet shows `npm install -g @openai/codex@<version F05v verified>`, says it runs third-party code from the npm registry with access to your home folder, and has **Install** and **Cancel**. Output streams in. On success Heron finds `codex`, shows its version, and offers **Sign in** (`codex login`). For Cursor, **Install** opens the official page; **Check again** re-detects when the owner returns.

### CUJ 5: Connect Outlook and GitHub (F06)

On a release build made with the owner's client IDs in CI, **Sign in with Microsoft** is active and Outlook mail and calendar appear as sources. In Connections › Add, **GitHub** asks for a fine-grained token, saves it in the vault, adds the GitHub MCP server untrusted with its version pinned, and says "Restart Heron to use it".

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

### F01. Multi-select and bulk delete

Mac only, in `SessionsStore` (`ChatAndApprovalsStores.swift`) with a `bulkDelete(ids:) async -> BulkDeleteResult { deleted, keptRunning }` method over the existing `CoreClient.deleteSession`. The sidebar list gains a **Select** mode (and Shift/Cmd-click). **Delete N** confirms once, then calls `DELETE /api/sessions/{id}` for each id in turn. A 409 (still running) is collected and reported, not retried. F01 lands after U03 (B2: delete rows that reference the session, or `ON DELETE CASCADE`).

### F02. Optional expiry

* Config: `Config.conversations: ConversationsConfig { expire_after_days: u32 }` (`#[serde(default)]`, 0 = off) added to the hand-written `Default`. Settings GET and POST (`/api/settings`, `src/server.rs:334`) gain the key `conversations_expire_after_days` (0, 7, 30 or 90; other values 400).
* `Store::expire_sessions(cutoff_unix: i64, keep: &HashSet<String>) -> Result<usize>`: deletes sessions whose `updated_at` (unix seconds) is below `cutoff_unix`, skipping ids in `keep`, through `delete_session` per id so U03's cleanup applies. Archived sessions are not exempt.
* `delete_session` also runs `UPDATE job_runs SET session_id = NULL WHERE session_id = ?`.
* `app::expire_conversations(store, cfg, now, running: &RunsInProgress)`, modelled on `link::archive_idle_sessions` (`src/link/mod.rs:312`): `keep` = pinned (`sessions_with_flag(SessionFlag::Pinned)`) ∪ running (`App.runs`, `src/app.rs:70`) ∪ sessions with an `approvals` row in status `new`. Called from `App::run_due_schedules` at most once per 24 h: kv `conversations_expired_at` holds the last run's unix seconds.
* The count goes to the audit log: `store.audit("", "expire_conversations", "{days}", "allow", "deleted {n}")`.
* `App.runs` holds HTTP chat runs only today; F02 also inserts the session id into it for the life of `job_work` and `run_automation`, so a scheduled run parked on an approval is never expired mid-run.

### F03. Scheduled runs out of conversations

* **Run ids.** `run_job` passes its `run: Option<i64>` (the `job_runs.id`) down to `job_work`. When it is `None` ("Run now", event triggers), `run_job` first calls a new `Store::start_job_run(schedule_id) -> Result<i64>` so every scheduled run has a row. After `job_work` creates the session it calls `Store::link_job_run(run_id: i64, session_id: &str)`.
* **Automations** keep the `runs` table; `run_automation` adds `"session_id"` to the record JSON it already writes (`src/app.rs:1856`, `:1860`). No schema change.
* **Sidebar.** `Store::list_sessions(limit, include_runs: bool)` applies `origin NOT IN ('schedule','automation')` in SQL when `include_runs` is false, so the 500-row window holds only the owner's chats. `GET /api/sessions` takes `?include_scheduled=true`. `Origin::Proactive` sessions ("Do it" from a card) stay visible: the owner started them.
* **History route.** The existing `GET /api/schedules/{id}/runs` handler is extended, not duplicated: it takes `?limit=` (default 10, max 50) and returns `[{source: "job"|"automation", ts, finished_at, status, note, tokens, record, session_id}]`, merging `job_runs` and `runs` rows by `ts` descending. Existing fields keep their names and meaning, so the desktop UI (`src/bin/desktop/views_bridge.rs:295`) still reads them. `session_id` is null for old rows and after a delete. The transcript opens through the existing `GET /api/sessions/{id}`.
* **Mac.** `SchedulesStore` gains `history(scheduleID:)`; Schedules › **History** lists rows, **Open transcript** opens the session read-only, a null `session_id` shows "Transcript deleted". Sidebar toggle "Show scheduled runs".

### F04. Don't-ask mode UI

* **One walk, with its reason.** `Policy::decide_with_reason(&Call, &ToolCtx, Option<&Narrowing>) -> (Verdict, Option<AskReason>)` replaces the body of `decide_narrowed` (`src/permissions.rs:526`), which becomes `.0` of it, so there is one implementation. Each `return Verdict::Ask` in `decide_unreviewed`, in `egress::gate::tighten` and in `review::tighten` returns its code. `AskReason` (serde `snake_case`): `ask_rule`, `spoken_turn`, `secret`, `outside_content`, `computer`, `outside_read`, `mail_draft`, `egress`, `local_review`, `agent_ceiling` (the narrowed mode is below the session mode and the unnarrowed mode would have allowed), `mode`, `other` (any Ask without a code).
* **Carrying it.** `ApprovalRequest` (`src/permissions.rs:657-673`) gains `reason: AskReason`; the live SSE `approval` event (`src/server.rs:942-943`) carries `reason`; `park_approval` (`src/store.rs:1559`) gains an `ask_reason: &str` parameter, as does the journal's insert (`src/journal/sql.rs:148`); `ParkedApproval` and `approval_rows` return it.
* **Card copy.** One fixed sentence per code. The every-mode codes (`spoken_turn`, `secret`, `outside_content`, `computer`, `egress`) add "Heron asks for this in every mode". With D2 built by U04, the `outside_content` sentence on a scheduled run adds "(adding to Heron's own task list doesn't ask)".
* **Ceiling and background mode.** `GET /api/agents` already returns `mode_ceiling` (`src/server.rs:1790`), and agent rows already show it (`AgentsView.swift:134-139`). The mode picker adds, for the current conversation's agent, "<Agent> is limited to <ceiling> (change in Agents)" when the ceiling is below the chosen mode (order: read-only < ask < auto < yolo), and always "Scheduled runs use Background mode: <daemon_mode>". `daemon_mode` comes from `GET /api/settings`.
* **Waiting asks.** The Inbox lists `approvals` in status `new` with their reason. **Dismiss all waiting** calls a new `POST /api/approvals/dismiss-all` (body `{}`; reply `{dismissed: n}`), which calls the existing `Store::dismiss_approval` (`src/store.rs:1620`) for each `new` row, so a parked run gets the same answer as a single Dismiss. It is guarded like `/api/approvals/{id}`. No ask is approved without a click.
* The permission-side fixes (D2 carve-out, B5 ceiling reset on edit, B6 persona under yolo) are bug unit **U04**.

### F05. Install button for missing CLIs

**Data.** `CliSpec.install_hint: &str` becomes `install: InstallMethod` plus `install_page: &'static str`:

```text
enum InstallMethod { Npm { package: &'static str, version: &'static str }, Brew { formula: &'static str, cask: bool }, Page, None }
fn install_command(m: &InstallMethod) -> Option<Vec<String>>   // ["npm","install","-g","pkg@version"] | ["brew","install",("--cask"),f]
fn install_text(spec: &CliSpec) -> String                        // replaces install_hint in status and error text
```

Package names and versions live only in this table and come from F05v's file. No model, tool, request body or config value supplies them. `install_text` replaces every `install_hint` use (`src/cli_llm.rs:771-790`, `:1684`, `:2424`); the test `missing_binary_errors_with_install_hint` is renamed `missing_binary_errors_with_install_text`. Homebrew formulas are not version-pinned (brew installs the current formula); the sheet says so.

**Table** (F05v fills in method, package and version per id; a row it cannot verify becomes `Page`):

| id | Method until F05v | Note |
|---|---|---|
| `claude-cli` | `Npm @anthropic-ai/claude-code` | |
| `codex-cli` | `Npm @openai/codex` | |
| `copilot-cli` | `Npm @github/copilot` | |
| `qwen-cli` | `Npm @qwen-code/qwen-code` | |
| `gemini-cli` | `Npm @google/gemini-cli` | |
| `cline-cli` | `Npm cline` | |
| `opencode-cli` | `Page` until F05v settles the package | today's hint names two packages |
| `grok-cli` | `Brew grok-build, cask` | |
| `cursor-cli` | `Page` | official install is `curl … \| bash` |
| `antigravity-cli` | `Page` | |
| `pi-cli`, `fx-cli`, `kiro-cli`, `muse-cli`, `goose-cli` | `Page` | fx, Kiro and Muse need a real URL from F05v |
| `custom-cli` | `None` | no Install button; its text stays "Set [llm] cli_command to the binary" |

**Routes** (guarded by `local_connector_admin`, `src/server.rs:2129`, until U.R lands, then listed in `OWNER_ONLY_ROUTES`; not in `another_device_may_call`, `src/server.rs:97`; no tool calls routes, so no model or "Don't ask" mode can start an install):

* `POST /api/providers/{id}/install` → 202 `{job: u64}`; 404 unknown id; 422 `{error: "page_only", url}` for `Page`/`None`; 409 `{error: "busy"}` while another install runs; 409 `{error: "needs", need: "node"|"brew", url}` when `npm` or `brew` does not resolve.
* `GET /api/providers/install/{job}?from=N` → `{lines: [string], next: N', dropped: bool, done: bool, exit_code: i32|null, error: string|null}`. `N` counts lines since the job started; `dropped` is true when lines before the 500-line buffer's start were asked for. A finished job is kept 10 minutes.
* `DELETE /api/providers/install/{job}` → 204; kills the process group.

**Running.** An `InstallRunner` trait (`fn spawn(&self, argv: &[String], env: &[(String,String)]) -> Result<Child>`) with the real `tokio::process::Command` runner and a test fake. The real runner uses no shell, `env_clear()` plus only `CHILD_ENV_ALLOWED` (`src/cli_llm.rs:1613`), with `PATH` rewritten to put the resolved `npm`/`brew` folder first (so `#!/usr/bin/env node` finds node from a GUI-launched core), and `process_group(0)`; Cancel sends `SIGTERM` then `SIGKILL` to the group. It runs outside the agent sandbox because it needs the registry. One install at a time.

**Errors mapped to fixed sentences:** npm `EACCES` (suggest the `~/.npm-global` prefix Heron already searches, `src/cli_llm.rs:516-556`), network errors, non-zero exit (last 20 lines shown). A version outside `supported` after install is a warning.

**Re-detect.** On exit 0 the core runs `resolve_binary` and the version probe and refreshes `GET /api/providers`; the sheet then offers the provider's `login_run` step if it has one. For `Page` installs, the Mac shows **Check again** and re-detects when the app becomes active.

**Approval.** Every install runs third-party code with the owner's home access (npm install scripts, casks). The owner's click in the sheet that shows the exact command is the approval; the sheet says so in one line.

### F06. Connections: Outlook, GitHub, Notion, Linear

* **Client IDs in release CI (owner decision 2026-12-18, D1).** `.github/workflows/release.yml` passes `HERON_GOOGLE_OAUTH_CLIENT_ID: ${{ vars.HERON_GOOGLE_OAUTH_CLIENT_ID }}` and `HERON_MICROSOFT_OAUTH_CLIENT_ID: ${{ vars.HERON_MICROSOFT_OAUTH_CLIENT_ID }}` in the `env:` of the two macOS build steps (`build-app.sh --sign` and `--unsigned`). The Windows and Linux jobs get neither: Connections sign-in is in the Mac app. Repository variables, not secrets: the IDs are public. No client secret is set in CI, ever.
* **README.** `packaging/macos/README-google-signin.md` changes: `:7` (Heron releases now carry the owner's client IDs; other builders still use their own), `:14` and `:123` (the client ID may be a repository variable for release builds), §6 (the Microsoft button is on in releases). `:15` (the secret never goes in CI) stays. The Entra app must be multi-tenant ("any organizational directory and personal Microsoft accounts"), because Heron signs in through `/common`.
* **Owner step (needs-human):** create the Entra app (public client, redirect `http://localhost/oauth/callback/microsoft`, no secret) and set the two variables.
* **Outlook.** No code: with the Microsoft client ID compiled in, the existing Graph mail and calendar paths (`src/oauth.rs:1168`, `:1180`) work. The release-build check is F06a's workflow grep plus the hand check; `option_env!` cannot be observed from a unit test.
* **MCP presets.** `PRESETS: &[McpPreset]` in `src/connectors.rs`, each `{ id, name, command, args (with pkg@version), token_env, token_help_url }`, filled only from F05v's `VERIFIED` lines. A preset is listed only if its package is published by the service's own vendor (for example the GitHub org for GitHub); a third-party package is `OMIT`. Shown on the connector cards that are `mcp_candidate` today.
* **Token storage.** `McpServerConfig` gains `env_secrets: BTreeMap<String, String>` (env var name → vault key, `#[serde(default)]`). `McpClient::connect` (`src/mcp.rs:53-54`) resolves each after `env_clear()` from the vault; a missing secret means the server does not start and `mcp_status` says why. The token is stored with `connectors::put_api_key(cfg, id, token)` (`src/connectors.rs:252`), so its vault key is `connector_<id>_api_key`.
* **Route** `POST /api/connectors/presets/{id}` body `{token}` → `{id, status: "saved_restart"}`; 404 unknown preset; 409 when the vault is not the native Keychain (as `start_oauth` refuses, `src/server.rs:2711`); guarded by `local_connector_admin`. It writes an `[mcp.servers]` entry with `trust = false`, the pinned args and `env_secrets`, never adds the server to `[mcp] trusted`, and the config text never contains the token. "Restart Heron to use it", as today's MCP routes say. When C5 (7a) ships, presets become pinned entries in its review sheet.

### F07. Google client secret at runtime

* **Rule.** For Google: if the build has a compiled-in secret and the record's client ID equals the compiled-in ID, send the compiled-in secret (today's rule); otherwise, if the vault holds `google_oauth_client_secret:<that exact client id>`, send it; otherwise send none. A release build (compiled-in ID, no compiled-in secret, D1) therefore uses the vault secret for its own bundled ID, and an own client ID uses its own. The bundled secret is still never sent with another client ID.
* **Signature.** `token_secret(provider, client_id, bundled_id, bundled_secret, vault: &dyn Fn(&str) -> Option<String>) -> Option<Cow<'static, str>>`, still pure for tests. `token_fields` and `redeem` (`src/oauth.rs:616`) take the resolved secret as an argument; their callers (the sign-in exchange in `server.rs` and `access_token_with_generation`, `src/oauth.rs:934`) hold `cfg` and pass `|k| cfg.load_secret(k)`. The comment at `src/oauth.rs:458-460` ("Never user-entered") and the intent of `src/oauth/tests.rs:98` are updated on purpose.
* **Client ID.** No new config. Sign-in already takes the client ID from the account record, then the request body, then `stored_client_id`, then the bundled one (`src/server.rs:2724-2737`).
* **Route** `POST /api/oauth/google/client-secret` body `{client_id, secret}` → 204; 400 when the client ID fails the same validation `begin` applies (`src/oauth.rs:417`); 409 without the native Keychain; guarded by `local_connector_admin`. The secret goes into the vault under `google_oauth_client_secret:<client_id>`, a runtime key distinct from the build-time Keychain item `heron-google-oauth-client-secret` that `build-local-with-oauth.sh` reads. It is sent only to Google's token endpoint, never in a URL, a log or an error message (redaction test).
* The sheet names the client ID it is for, repeats the 7-day Testing-mode rule and the publish-to-Production path.

### F08. Per-agent model

Designed in [heron-providers.md](heron-providers.md) (C1: provider registry and `provider:model` refs, P1-P7) and [heron-bots.md](heron-bots.md) (F5 bot creator with a model field, B8-B10; F6 bot calls, B11-B15). Today `NamedAgent` has no model (`src/agents.rs:20-30`) and `delegate` reuses the parent's model. Build order is in the program doc. No units here.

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
* **F04 auto-approving waiting asks the new mode would allow.** Approves actions the owner never saw, and the waiting asks are under the background mode anyway. Rejected.
* **F05 copy-the-command only** (Copy, official page, **Check again**, as CLI sign-in does today, `SettingsAndFirstRunStores.swift:691`). About 0.5 d and no runner. Kept as the fallback if F05a slips; rejected as the default because the owner asked for an Install button, and npm installs are the common case.
* **F05 running every installer, including piped shell scripts.** Runs unreviewable remote scripts. Rejected: page links.
* **F05 installing through the agent's shell tool.** Would put installs under the agent's mode and taint, so a model could start one. Rejected: owner route only.
* **F06 remote MCP for Notion and Linear.** Their official servers; needs remote transport and OAuth (about 2-3 d). Later, with C5.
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
* Mutation testing is not a gate in this round (owner, 2026-12-18).

## Work units

Checks run unsandboxed under the skein supervisor with `OPENROUTER_API_KEY` unset. Units marked **(host)** run on the owner's Mac (SwiftPM cannot build inside a node). In the check column, `\|` stands for a literal `|` (a pipe, or alternation inside quotes).

**Prerequisites outside this doc** are gate lines the coordinator writes in [heron-0.4.2-program.md](heron-0.4.2-program.md) § Gates after checking the merge: `AL-P2: merged <sha>` (schema step 12), `U03: merged <sha>`, `U04: merged <sha>`. A unit that needs one greps it first.

**Ordering.** `src/**` units edit shared files (`server.rs`, `store.rs`, `config.rs`), so they run one at a time in this chain: F00 → F03a → F02 → F04a → F05a → F06c → F07a → F09. The `macos/**` units also chain: F01 → F03b → F04b → F05b → F06d → F07b. The dependencies below encode both chains.

**Swift checks** list each required test name and fail unless `swift test list` shows `test_<name>` for every one of them.

| id | what to build | scope | depends on | check | model role |
|---|---|---|---|---|---|
| F00 | Schema step 13: `job_runs.session_id`, `approvals.ask_reason`; `STEPS` entry, fingerprint re-pin, upgrade tests from format 12 | `src/**` | gate `AL-P2: merged` | `grep -q '^AL-P2: merged' docs/designs/heron-0.4.2-program.md && cargo test --locked && bash eval/require-tests.sh --lib -- job_run_session_and_ask_reason_columns_upgrade the_schema_cannot_change_without_a_new_version` | feature, refactoring: sonnet high |
| F01 | (host) `SessionsStore.bulkDelete`; sidebar Select mode, Shift/Cmd-click, **Delete N** with one confirm, per-id results, running ones kept and named | `macos/**` | gate `U03: merged` | `grep -q '^U03: merged' docs/designs/heron-0.4.2-program.md && swift build --disable-sandbox --package-path macos/HeronMac && swift test --disable-sandbox --package-path macos/HeronMac && L="$(swift test list --disable-sandbox --package-path macos/HeronMac)" && for t in bulkDeleteDeletesEach bulkDeleteKeepsRunning bulkDeleteConfirmsCount; do printf '%s\n' "$L" \| grep -q "/test_$t\$" \|\| exit 1; done` | feature, refactoring: sonnet high |
| F03a | `start_job_run` for unclaimed runs; run id passed to `job_work`; `link_job_run`; automation `session_id` in the run record; SQL origin filter and `include_scheduled`; extended `GET /api/schedules/{id}/runs` | `src/**` | F00 | `cargo test --locked && bash eval/require-tests.sh --lib -- job_run_links_session run_now_gets_job_run_row automation_record_has_session sidebar_hides_scheduled_sessions sidebar_keeps_owner_chats_beyond_500_runs include_scheduled_lists_them schedule_runs_route_merges_job_and_automation_rows schedule_runs_route_keeps_old_fields` | feature, refactoring: sonnet high |
| F02 | `ConversationsConfig`; settings key; `Store::expire_sessions`; `delete_session` nulls `job_runs.session_id`; `expire_conversations` with pinned, running and waiting kept; scheduled runs held in `App.runs`; daily kv gate; audit row | `src/**` | F03a, gate `U03: merged` | `grep -q '^U03: merged' docs/designs/heron-0.4.2-program.md && cargo test --locked && bash eval/require-tests.sh --lib -- expiry_off_by_default expiry_deletes_old_unpinned_idle expiry_keeps_pinned expiry_keeps_running expiry_keeps_waiting_approval expiry_runs_once_a_day expiry_logs_count delete_session_clears_job_run_link settings_accepts_expiry_days` | feature, refactoring: sonnet high |
| F03b | (host) `SchedulesStore.history`; Schedules › History with **Open transcript** and "Transcript deleted"; "Show scheduled runs" toggle; expiry setting (F02) | `macos/**` | F01, F03a, F02 | `swift build --disable-sandbox --package-path macos/HeronMac && swift test --disable-sandbox --package-path macos/HeronMac && L="$(swift test list --disable-sandbox --package-path macos/HeronMac)" && for t in scheduleHistoryDecodes historyOpensTranscript historyShowsDeletedTranscript sidebarToggleShowsScheduled expirySettingPostsDays; do printf '%s\n' "$L" \| grep -q "/test_$t\$" \|\| exit 1; done` | feature, refactoring: sonnet high |
| F04a | `decide_with_reason` (one walk) and `AskReason`; reason on `ApprovalRequest`, the live event, `park_approval` and the journal insert; `POST /api/approvals/dismiss-all` | `src/**` | F02, gate `U04: merged` | `grep -q '^U04: merged' docs/designs/heron-0.4.2-program.md && cargo test --locked && bash eval/require-tests.sh --lib -- decide_narrowed_equals_decide_with_reason_verdict ask_reason_outside_content ask_reason_egress_gate ask_reason_local_review ask_reason_agent_ceiling ask_reason_outside_read parked_approval_keeps_reason live_approval_event_has_reason dismiss_all_dismisses_only_new dismiss_all_never_approves` | hardest tasks: opus high |
| F04b | (host) Mode picker ceiling note and background-mode line; approval card reason sentence and every-mode label; Inbox **Dismiss all waiting** | `macos/**` | F03b, F04a | `swift build --disable-sandbox --package-path macos/HeronMac && swift test --disable-sandbox --package-path macos/HeronMac && L="$(swift test list --disable-sandbox --package-path macos/HeronMac)" && for t in modePickerShowsAgentCeiling modePickerShowsBackgroundMode approvalCardShowsReason everyModeReasonIsLabelled dismissAllCallsRoute; do printf '%s\n' "$L" \| grep -q "/test_$t\$" \|\| exit 1; done` | feature, refactoring: sonnet high |
| F05v | **Needs-human** research, written by the owner or an agent the owner supervises: one line per id in `docs/designs/reviews/heron-0.4.2/install-methods.md`, format `<id>: VERIFIED npm <pkg>@<exact version> <url>` or `<id>: VERIFIED brew <formula> [cask] <url>` or `<id>: PAGE <url>` for CLIs, and `<id>: VERIFIED npm <pkg>@<exact version> <url> env=<VAR>` or `<id>: OMIT <reason>` for presets | `docs/designs/reviews/heron-0.4.2/**` | none | `for id in claude-cli codex-cli cursor-cli grok-cli opencode-cli antigravity-cli cline-cli copilot-cli qwen-cli gemini-cli pi-cli fx-cli kiro-cli muse-cli goose-cli github notion linear; do test "$(grep -cE "^$id: (VERIFIED\|PAGE\|OMIT) " docs/designs/reviews/heron-0.4.2/install-methods.md)" -eq 1 \|\| exit 1; done` | judgment and prose: opus high |
| F05a | `InstallMethod`, `install_page`, `install_text` (replaces `install_hint` everywhere); `InstallRunner` and fake; job runner (no shell, `CHILD_ENV_ALLOWED`, PATH fix, process group, one at a time, 500-line buffer); error mapping; prerequisites; re-detect; the three routes with their status codes | `src/**` | F04a, F05v | `cargo test --locked && cargo clippy --locked --all-targets -- -D warnings && bash eval/require-tests.sh --lib -- install_command_comes_only_from_table npm_command_pins_version page_method_has_no_command custom_cli_has_no_install install_route_refused_from_another_device install_route_404_unknown install_route_409_when_busy install_route_409_without_npm install_env_is_exactly_allowed_set install_env_has_no_github_token_or_heron_key install_cancel_kills_process_group install_output_reports_dropped_lines eacces_maps_to_prefix_hint install_success_redetects missing_binary_errors_with_install_text` | hardest tasks: opus high |
| F05b | (host) **Install** button, sheet with the exact command and the third-party note, streamed output, Cancel, **Check again**, re-detect on app activation, **Sign in** after success | `macos/**` | F04b, F05a | `swift build --disable-sandbox --package-path macos/HeronMac && swift test --disable-sandbox --package-path macos/HeronMac && L="$(swift test list --disable-sandbox --package-path macos/HeronMac)" && for t in installSheetShowsCommand installStreamsOutput installCancelCallsDelete pageInstallOpensURL checkAgainRedetects installOffersSignIn; do printf '%s\n' "$L" \| grep -q "/test_$t\$" \|\| exit 1; done` | feature, refactoring: sonnet high |
| F06a | Release workflow passes the two client-ID repository variables in the `env:` of both macOS build steps; no secret | `.github/**` | none | `test "$(grep -c 'HERON_MICROSOFT_OAUTH_CLIENT_ID: \${{ vars.HERON_MICROSOFT_OAUTH_CLIENT_ID }}' .github/workflows/release.yml)" -eq 2 && test "$(grep -c 'HERON_GOOGLE_OAUTH_CLIENT_ID: \${{ vars.HERON_GOOGLE_OAUTH_CLIENT_ID }}' .github/workflows/release.yml)" -eq 2 && ! grep -q 'OAUTH_CLIENT_SECRET' .github/workflows/release.yml` | feature, refactoring: sonnet high |
| F06b | README: client IDs may be repository variables for releases (D1), secrets never; multi-tenant Entra app; lines 7, 14, 123 and §6 updated | `packaging/**` | F06a | `grep -q 'repository variable' packaging/macos/README-google-signin.md && ! grep -q 'do not put it in CI' packaging/macos/README-google-signin.md && ! grep -q 'add it to CI' packaging/macos/README-google-signin.md && ! grep -q 'Heron does not ship a Google client ID' packaging/macos/README-google-signin.md && grep -q 'never put it in CI' packaging/macos/README-google-signin.md` | judgment and prose: opus high |
| F06c | `McpServerConfig.env_secrets` resolved after `env_clear` in `mcp.rs`; `PRESETS` from F05v's `VERIFIED` lines only; `POST /api/connectors/presets/{id}` writing an untrusted, version-pinned server with the token via `put_api_key` | `src/**` | F05a, F05v | `cargo test --locked && bash eval/require-tests.sh --lib -- presets_come_from_verified_table preset_add_writes_untrusted_pinned_server preset_never_added_to_trusted preset_token_only_in_server_env preset_config_text_has_no_token preset_refused_without_native_vault missing_env_secret_does_not_start` | feature, refactoring: sonnet high |
| F06d | (host) Connections: preset cards with token field and help link; Microsoft row active when a client ID is compiled in | `macos/**` | F05b, F06c | `swift build --disable-sandbox --package-path macos/HeronMac && swift test --disable-sandbox --package-path macos/HeronMac && L="$(swift test list --disable-sandbox --package-path macos/HeronMac)" && for t in presetCardAsksForToken presetAddShowsRestartNote microsoftRowActiveWithClientID; do printf '%s\n' "$L" \| grep -q "/test_$t\$" \|\| exit 1; done` | feature, refactoring: sonnet high |
| F07a | Widened `token_secret` with the vault closure; `token_fields`/`redeem` take the resolved secret; `POST /api/oauth/google/client-secret`; redaction | `src/**` | F06c | `cargo test --locked && bash eval/require-tests.sh --lib -- token_secret_uses_bundled_for_bundled_id token_secret_uses_vault_for_bundled_id_without_bundled_secret token_secret_uses_vault_for_own_client token_secret_never_sends_bundled_with_other_id token_secret_none_for_unknown_client client_secret_route_validates_client_id client_secret_route_refused_without_native_vault google_secret_never_in_error_text` | feature, refactoring: sonnet high |
| F07b | (host) **Client secret** sheet naming the client ID in use, with the Testing-mode note | `macos/**` | F06d, F07a | `swift build --disable-sandbox --package-path macos/HeronMac && swift test --disable-sandbox --package-path macos/HeronMac && L="$(swift test list --disable-sandbox --package-path macos/HeronMac)" && for t in googleSecretSheetNamesClientID googleSecretSheetSavesSecret googleSecretSheetNeverEchoesSecret; do printf '%s\n' "$L" \| grep -q "/test_$t\$" \|\| exit 1; done` | feature, refactoring: sonnet high |
| F09 | Capability lines in `self_model::describe` with `Build` and `Config` sources; prompt block after `SAFETY_LINE` | `src/**` | F07a | `cargo test --locked && bash eval/require-tests.sh --lib -- capability_lines_have_sources capabilities_say_self_evolution_not_built capabilities_never_list_disabled_feature capability_mode_comes_from_live_policy capabilities_block_after_safety_line describe_self_includes_capabilities` | feature, refactoring: sonnet high |
| verify | (host) Full suite, clippy, Swift; writes `docs/designs/reviews/heron-0.4.2/verify/small-features.txt` with the commit and each command's exit code | `docs/designs/reviews/heron-0.4.2/verify/**` | F00, F01, F02, F03a, F03b, F04a, F04b, F05a, F05b, F06a, F06b, F06c, F06d, F07a, F07b, F09 | `cargo test --locked && cargo clippy --locked --all-targets -- -D warnings && swift build --disable-sandbox --package-path macos/HeronMac && swift test --disable-sandbox --package-path macos/HeronMac && test -s docs/designs/reviews/heron-0.4.2/verify/small-features.txt` | feature, refactoring: sonnet high |

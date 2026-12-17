# Heron 0.4.2 small features: conversations, Don't ask, installs, connections, capabilities

* **Author:** fernandogarzaaa (drafted with Claude)
* **Date:** 2026-12-18
* **Status:** Draft, waiting for owner approval. Nothing here is built.
* **Read at:** `main` = `d6ce86d0` (v0.4.1). Line numbers are from that commit.
* **Inputs:** the owner's items 2-6 of 2026-12-18 and the scoping report `heron-audit-2026-12-18.md` (Items 2, 3, 4, 5, 6(c)); bug list `heron-0.4.1-audit.md`.
* **Program:** [heron-0.4.2-program.md](heron-0.4.2-program.md) holds the build order across this doc and the larger designs, and the owner's open questions.
* **Owner decisions used here (2026-12-18):** D1 (public OAuth client IDs may be set in release CI as repository variables; client secrets never), used in F06. D2 (a tainted scheduled run may add to Heron's own task list without asking, and still asks before any send), used in F04 copy; the permission change itself is bug unit U04.

--------------------------------------------------------------------------------

## Overview

Nine owner-visible gaps in 0.4.1, each small, none needing a new subsystem. This doc gives each one a section and one to three work units:

| # | Gap the owner saw | Feature | Size (rough) |
|---|---|---|---|
| F01 | The sidebar cannot delete several conversations at once | Multi-select and bulk delete | 0.5 d |
| F02 | Conversations pile up forever | Optional expiry, off by default | 1 d |
| F03 | 84 of 108 conversations on the owner's Mac are "⏰ job" runs | Scheduled runs leave the sidebar and appear under the schedule's history | 1.5 d |
| F04 | "Don't ask" still asks, and the app does not say why | Ceiling, floor labels and stale asks in the UI | 1 d |
| F05 | Missing CLIs only say "Not installed on this Mac." | Install button | 3 d |
| F06 | Microsoft sign-in is greyed out; no GitHub, Notion or Linear | Client IDs in release CI; MCP presets | 1.5 d |
| F07 | Google accounts sign out and cannot sign back in on a release build | Owner's Google client secret in the Keychain at runtime | 1 d |
| F08 | Each agent cannot have its own model | Pointer to `heron-providers.md` (C1) and `heron-bots.md` (F5, F6) | 0 here |
| F09 | Asked "can you self evolve?", Heron says no and cannot explain | Capabilities block in the prompt and in `describe_self` | 0.5 d |

## The Problem

* **F01.** `DELETE /api/sessions/{id}` exists (`src/server.rs:917`): it refuses a reply still running and deletes the messages with the session. The Mac sidebar offers it one conversation at a time. Bulk delete today would also hit audit bug B2: a conversation started in a project fails with "FOREIGN KEY constraint failed" (`src/store/intelligence.rs:7-14`, `src/store.rs:1274`).
* **F02.** Nothing ever removes a conversation. The only retention in Heron is the 30-day prune of ambient observations (`store.prune_observations`, called at `src/ambient.rs:116`, defined at `src/store.rs:2098`).
* **F03.** Every scheduled run creates a conversation titled "⏰ <job>" with `Origin::Schedule` (`src/app.rs:1752`), and `list_sessions` (`src/server.rs:837`) shows them with the owner's chats. `job_runs` (`src/store.rs:698`) records each run but has no link to its transcript, and no route returns it (only tests call `Store::job_runs`, `src/store.rs:1807`).
* **F04.** The mode switch works: the Mac sends `yolo` to `POST /api/mode` (`CoreClient.swift:268`) and the core applies it live (`src/server.rs:819-825`). It still asks because (a) a named agent's ceiling caps the mode (`Policy::mode_narrowed`, `src/permissions.rs:435`; new agents default to `ask`, `src/server.rs:1804`), and the app never says so; (b) floors that hold in every mode (outside content plus a change or send, `src/permissions.rs:576-578`; secrets, `:572`; spoken turns, `:567`) are not labelled; (c) asks queued before the switch stay `new` in `approvals` (14 on the owner's Mac).
* **F05.** Each `CliSpec` carries a free-text `install_hint` (`src/cli_llm.rs:458-473`). Several are ambiguous (`opencode`: "`@opencode/cli` (2.x) or `opencode` (1.x)") or vague (fx: "from its releases"; Kiro, Muse: no URL).
* **F06.** The Microsoft and Google client IDs are compiled in with `option_env!` (`src/oauth.rs:377-378`). The release workflow sets neither (`.github/workflows/release.yml:113-125`), and `packaging/macos/README-google-signin.md:14` and `:123` say not to put them in CI, so the installed 0.4.1 has no client ID and the Microsoft row is greyed out. Outlook mail and calendar through Microsoft Graph are already coded (`src/oauth.rs:1169`, `:1185`). The MCP client is stdio only (`McpServerConfig`, `src/config.rs:353-359`), and per-server environment such as `GITHUB_TOKEN` is already tested (`src/mcp.rs:355`). The connectors catalog lists Notion and others as `mcp_candidate` (`src/connectors.rs:58-80`) with no way to start one.
* **F07.** "Signed out" is set only on `invalid_grant` from a refresh (`src/oauth.rs:940`), which matches Google's Testing-mode rule that access ends 7 days after consent (`packaging/macos/README-google-signin.md:41`). It is not the removed shared client ID: a refresh uses the client ID stored in the account record (`src/oauth.rs:933`). But in a release build no sign-in or refresh can succeed, because the client secret is sent only when the record's client ID equals the compiled-in one (`token_secret`, `src/oauth.rs:467-468`), and a release has neither.
* **F09.** The system prompt (`src/agent.rs:621-640`) and persona (`src/persona.rs:29-47`) list no abilities beyond tools; `describe_self` (`src/self_model.rs:129`) reports state (mode, refusals, egress) but not capabilities. So "no" is the honest answer to "can you self evolve?" today, and Heron cannot say what it can do instead.

## Goals

* **G1.** The owner can select several conversations and delete them in one action; running ones are skipped and named.
* **G2.** Optional expiry removes conversations older than N days, never a pinned or running one. Off by default.
* **G3.** Scheduled runs no longer appear in the sidebar. Each schedule shows its run history, and each run links to its transcript.
* **G4.** The app says when an agent's ceiling caps the mode, labels every ask that a floor caused, and offers to review or clear asks left from before a mode change.
* **G5.** A missing CLI shows **Install**. npm and Homebrew installs run after the owner's click, with the exact command shown, streamed output and Cancel; other installs open the official page. Heron detects the CLI afterwards without a restart.
* **G6.** A release build can sign in to Microsoft (Outlook mail and calendar) and Google with the owner's client IDs. GitHub, Notion and Linear can be added from Connections as preset MCP servers.
* **G7.** A release build can refresh Google tokens of the owner's own client.
* **G8.** Asked what it can do, Heron answers from a computed capabilities block that never claims a feature that is off or absent.

## Non-Goals

* **Per-agent model design.** F08 points to C1 and C3; nothing is designed here.
* **Google verification.** Publishing the Google consent screen to Production (the only fix for the 7-day sign-out) needs Google's verification and likely a security assessment for Gmail scopes. That is an owner action outside the code; F07 makes weekly re-sign-in work in the meantime.
* **Remote (Streamable HTTP) MCP.** Notion's and Linear's official servers are remote with OAuth. F06 uses stdio servers with API tokens; remote MCP stays with `docs/connector-platform.md` and C5.
* **Running piped shell installers** (`curl … | bash`) or downloading binaries. Those open the official page.
* **Permission changes.** The D2 carve-out, the ceiling-reset bug B5 and the rest of the permission side of Item 3 are bug unit U04. F04 is UI and one read route.
* **A Slack read source** (a new OAuth provider and sync, about 2-3 d). Later.
* **New dependencies.**

## Critical User Journeys

### CUJ 1: Clear old chats (F01, F02)

The owner presses Select in the sidebar, picks 12 conversations, presses **Delete 12**, confirms. 11 go; one is still replying and stays, with "1 conversation is still running and was kept". Later, in Settings › Conversations, the owner turns on **Delete conversations older than 30 days** (pinned ones are kept).

### CUJ 2: Find last night's digest (F03)

The sidebar shows only the owner's chats. In Schedules, **Morning digest** has **History**: one row per run with time, status and a **Open transcript** link that opens the run read-only.

### CUJ 3: Why did it ask? (F04)

The owner sets **Don't ask**. Chatting with the agent Cloudy, an ask still appears. The mode picker shows "Cloudy is limited to Ask (change in Agents)". Another ask's card says "Asked because this conversation includes outside content: Heron always asks before changing anything then." A banner says "14 requests from before you switched are still waiting: Review · Dismiss all".

### CUJ 4: Install Codex (F05)

Settings › Model lists Codex as not installed with **Install**. The sheet shows `npm install -g @openai/codex`, says it runs third-party code from the npm registry, and has **Install** and **Cancel**. Output streams in. On success Heron finds `codex`, shows its version, and offers **Sign in** (`codex login`). For Cursor, **Install** opens the official page; **Check again** re-detects when the owner returns.

### CUJ 5: Connect Outlook and GitHub (F06)

On a release build made with the owner's client IDs in CI, **Sign in with Microsoft** is active and Outlook mail and calendar appear as sources. In Connections › Add, **GitHub** asks for a fine-grained token, saves it in the Keychain, and adds the GitHub MCP server, untrusted.

### CUJ 6: Google signs back in on a release build (F07)

The owner pastes their Google client's secret once in Connections › Google › **Use my own Google client**. Signing in and weekly refreshes then work on the release build.

### CUJ 7: "Can you self evolve?" (F09)

Heron answers: "Not yet. I can't change my own code. I keep an activity log you can read, and I can suggest actions as cards. Self-evolution (recording my failures and proposing fixes as draft pull requests for you to review) is designed but not built." Once the self-evolution graphs ship, the same block says what is on.

## Technical Plan

### F00. One schema step

Step 13, coordinator-assigned after Agent Link Phase 2's step 12 (written `to_v13` here; renumber at merge if the coordinator says so). Two added columns, both defaulted, no rebuild:

* `job_runs.session_id TEXT` (nullable): the conversation the run wrote to.
* `approvals.ask_reason TEXT NOT NULL DEFAULT ''`: a fixed code for why the policy asked (F04).

The schema test (`the_schema_cannot_change_without_a_new_version`) and the upgrade test from format 11 are updated.

### F01. Multi-select and bulk delete

Mac only. The sidebar list gains a **Select** mode (and Shift/Cmd-click). **Delete N** confirms once, then calls `DELETE /api/sessions/{id}` for each id in turn. A 409 (still running) is collected and reported, not retried. Deleting depends on bug unit **U03** (B2: delete rows that reference the session in the format-11 tables, or add `ON DELETE CASCADE`), so F01 lands after U03.

### F02. Optional expiry

* Config `[conversations] expire_after_days = 0` (0 = off). Settings › Conversations: Off, 7, 30, 90 days.
* `Store::expire_sessions(older_than: i64, keep: &HashSet<String>) -> Result<usize>`: deletes sessions whose `updated_at` is older than the cutoff, skipping ids in `keep` (pinned, from `sessions_with_flag(SessionFlag::Pinned)`), and reusing `delete_session` per id so U03's cleanup applies.
* Called from the scheduler tick at most once a day (kv `conversations_expired_at`), the way `prune_observations` runs from the observer pass. Running sessions (`ServerState.running`) are passed in `keep` by the caller in `app.rs`; the store does not know them.
* The run's count is written to the activity log ("Deleted 12 conversations older than 30 days").

### F03. Scheduled runs out of conversations

* **Core.** `App::run_job` (`src/app.rs:1752`) already holds the run's session id; after creating the session it calls `Store::link_job_run(run_id, session_id)` (F00 column). `list_sessions` (`src/server.rs:837`) leaves out sessions with origin `schedule` unless `?include_scheduled=true`. Automations (`Origin::Automation`, `src/app.rs:1816`) are treated the same way.
* **New route** `GET /api/schedules/{id}/runs?limit=50` → `[{run_id, started_at, finished_at, status, note, session_id}]`, from `job_runs`. The transcript opens through the existing `GET /api/sessions/{id}`.
* **Existing rows.** Old "⏰" sessions have no `job_runs` link. They are hidden by origin like new ones and stay reachable through `?include_scheduled=true` (a "Show scheduled runs" toggle at the bottom of the sidebar). No backfill.
* **Mac.** Schedules screen: **History** per schedule, rows open the transcript read-only.

### F04. Don't-ask mode UI

* **Ceiling.** `GET /api/agents` already returns each agent's `mode_ceiling` (`src/server.rs:1790`). The Mac mode picker shows, for the agent of the current conversation, "<Agent> is limited to <ceiling> (change in Agents)" when `ceiling < mode`. Agents list shows the cap on each row.
* **Floor labels.** `Policy::ask_reason(ctx, tool, summary, effect, narrowing) -> AskReason`, a pure function that walks the same rule order as `decide` and returns the first rule that asked: `ask_rule`, `spoken_turn`, `secret`, `outside_content`, `computer`, `agent_ceiling`, `mode`, `local_review`. The approval path stores it in `approvals.ask_reason` (F00). The card shows one fixed sentence per code; floors (`spoken_turn`, `secret`, `outside_content`, `computer`) say "Heron always asks for this, in every mode". With owner decision 2026-12-18 (D2) built by U04, the `outside_content` sentence for a scheduled run adds "(adding to Heron's own task list doesn't ask)".
* **Stale asks.** On `POST /api/mode` the core counts `approvals` with `status='new'` created before the change and publishes `approvals_stale {count}`. The Mac shows a banner with **Review** (opens Inbox filtered to those asks; each shows "Would be allowed now" when `decide` under the new mode returns Allow, computed on read, never applied automatically) and **Dismiss all** (marks them `dismissed`; a parked run gets the same answer as a refusal). No ask is approved without a click.
* The permission-side fixes (D2 carve-out, B5 ceiling reset on edit, B6 persona under yolo) are bug unit **U04**.

### F05. Install button for missing CLIs

**Data.** `CliSpec.install_hint: &str` becomes `install: InstallMethod` plus `install_page: &'static str` (the official page):

```text
enum InstallMethod { Npm { package: &'static str }, Brew { formula: &'static str, cask: bool }, Page }
fn install_command(m: &InstallMethod) -> Option<Vec<&'static str>>   // ["npm","install","-g",pkg] | ["brew","install",("--cask"),f]
```

Package names live only in this table. No model, tool, request body or config value supplies them.

**Table** (from today's hints; each row is checked against the official page by F05v before release, and a row that cannot be verified becomes `Page`):

| Provider | Method | Note |
|---|---|---|
| Claude Code | `Npm @anthropic-ai/claude-code` | |
| Codex | `Npm @openai/codex` | |
| GitHub Copilot | `Npm @github/copilot` | |
| Qwen Code | `Npm @qwen-code/qwen-code` | |
| Gemini CLI | `Npm @google/gemini-cli` | |
| Cline | `Npm cline` | |
| OpenCode | `Npm` once F05v settles the package name; `Page` until then | today's hint names two packages |
| Grok Build | `Brew grok-build, cask` | |
| Cursor | `Page` | official install is `curl … \| bash` |
| Antigravity | `Page` (antigravity.google getting-started) | |
| Pi, fx, Kiro, Muse, Goose | `Page` | fx, Kiro and Muse need a real URL from F05v |

**Route.** `POST /api/providers/{id}/install` starts a job and returns `{job}`; `GET /api/providers/install/{job}?from=N` returns new output lines, `done`, `exit_code`; `DELETE /api/providers/install/{job}` cancels (kills the process group). The route is owner-only: listed in `OWNER_ONLY_ROUTES` once the umbrella's U.R exists, and until then guarded by the same loopback-and-local check as `local_connector_admin` (`src/server.rs:2129`); it is not in `another_device_may_call` (`src/server.rs:97`). No tool calls routes, so no model or "Don't ask" mode can start an install.

**Running.** The core spawns the command directly (`tokio::process::Command`, no shell), with Heron's environment minus model keys (`cli_llm::api_key_vars`), outside the agent sandbox because it needs the registry. One install at a time. Output lines are kept in memory (last 500). Prerequisites: if `npm` or `brew` does not resolve (`resolve_binary`), the route answers 409 with "Install Node.js first" or "Install Homebrew first" and the official link.

**Errors mapped to fixed sentences:** npm `EACCES` (suggest the `~/.npm-global` prefix Heron already searches, `src/cli_llm.rs:516-556`), network errors, `brew` not found, non-zero exit (last 20 lines shown). A version outside `supported` after install is a warning, not a failure.

**Re-detect.** On exit 0 the core runs `resolve_binary` and the version probe and refreshes `GET /api/providers`; the sheet then offers the provider's `login_run` step if it has one. For `Page` installs, the Mac shows **Check again** and re-detects when the app becomes active.

**Approval.** Every install runs third-party code (npm install scripts, casks). The owner's click in the sheet that shows the exact command is the approval; the sheet says so in one line.

### F06. Connections: Outlook, GitHub, Notion, Linear

* **Client IDs in release CI (owner decision 2026-12-18, D1).** `.github/workflows/release.yml` passes `HERON_GOOGLE_OAUTH_CLIENT_ID: ${{ vars.HERON_GOOGLE_OAUTH_CLIENT_ID }}` and `HERON_MICROSOFT_OAUTH_CLIENT_ID: ${{ vars.HERON_MICROSOFT_OAUTH_CLIENT_ID }}` to both build steps (`build-app.sh --sign` and `--unsigned`). Repository variables, not secrets: the IDs are public. No client secret is set in CI, ever. `packaging/macos/README-google-signin.md` (`:14`, `:123`) is changed to say the IDs may be repository variables and the secret may not. The owner creates the Entra app (public client, redirect `http://localhost/oauth/callback/microsoft`, no secret) and sets the two variables; that is a needs-human step.
* **Outlook.** No code: with the Microsoft client ID compiled in, the existing Graph mail and calendar paths (`src/oauth.rs:1169`, `:1185`) work. F06's check is a test that `client_id(Provider::Microsoft)` reads the build variable.
* **MCP presets.** A small table in `src/connectors.rs`, `PRESETS: &[McpPreset]`, each `{ id, name, command, args, token_env, token_help_url }`, shown on the connector cards that are `mcp_candidate` today:

| Preset | Server (stdio) | Token |
|---|---|---|
| GitHub | the official GitHub MCP server (F06v confirms package and version) | `GITHUB_PERSONAL_ACCESS_TOKEN`, fine-grained |
| Notion | Notion's stdio server (F06v confirms) | `NOTION_TOKEN`, internal integration |
| Linear | a stdio Linear server using a personal API key (F06v confirms) | `LINEAR_API_KEY` |

  **Add** asks for the token (Keychain only, as custom connector keys are today), writes an `[mcp.servers]` entry with `trust = false` and the version pinned, and says "Restart Heron to use it" as today's MCP routes do. The token reaches only that server's environment. A preset whose package F06v cannot confirm is left out. When C5 (7a) ships, presets become pinned entries in its review sheet.

### F07. Google client secret at runtime

* Connections › Google › **Use my own Google client**: fields for client ID and client secret. The secret goes into the vault under `google_oauth_client_secret:<client_id>` (`Config::store_secret`, `src/config.rs:942`); the client ID goes into `[oauth] google_client_id`.
* `token_secret` (`src/oauth.rs:467-468`) is widened: for Google, if the account record's client ID equals the compiled-in ID, use the compiled-in secret (today's rule); otherwise, if the vault holds `google_oauth_client_secret:<that client id>`, use it. The secret goes only to Google's token endpoint, never in a URL, a log or an error message (redaction test).
* The sheet repeats the 7-day Testing-mode rule and the publish-to-Production path, so the owner knows weekly sign-in is expected until then.

### F08. Per-agent model

Designed in [heron-providers.md](heron-providers.md) (C1: provider registry and `provider:model` refs, P1-P7) and [heron-bots.md](heron-bots.md) (F5 bot creator with a model field, B8-B10; F6 bot calls, B11-B15). Today `NamedAgent` has no model (`src/agents.rs:20-30`) and `delegate` reuses the parent's model. Build order is in the program doc. No units here.

### F09. Capabilities block

* `self_model::capabilities(cfg, store) -> Vec<Line>`: sourced lines, the same "no source, no line" rule as `describe` (`src/self_model.rs:129`). Each line is computed from configuration or a build flag: permission mode; tool groups on; connected sources; schedules and automations; code mode; suggestion cards and the proactive level; computer use on or off; MCP servers attached; and one line for self-evolution whose text depends on what is built and on: "not built" (today), "off", or "on, last cycle <date>". It always includes the fixed lines "I can't change, merge or install my own code" and "I never read my own data folder or a CLI's login".
* The system prompt gains a short `# What you can and cannot do` block rendered from those lines, after the Safety block (`src/agent.rs:621-640`), and `describe_self` includes them.
* Self-evolution's Graph 3 (SE14a) adds its lines to the same function.

## Alternatives Considered

* **F01 as a core batch route.** One `POST /api/sessions/delete {ids}` would be atomic per call, but per-id results are what the owner needs, and the single route already exists. Rejected for now.
* **F03 by deleting run conversations after each run.** Loses the transcript, which is the useful part when a job fails. Rejected.
* **F04 auto-approving stale asks that the new mode would allow.** Faster, but approves actions the owner never saw. Rejected; "Would be allowed now" plus a click.
* **F05 running every installer, including piped shell scripts.** One button for all rows, but runs unreviewable remote scripts. Rejected: page links.
* **F05 installing through the agent's shell tool.** Would put installs under the agent's mode and taint, so a model could start one. Rejected: owner route only.
* **F06 remote MCP for Notion and Linear.** Their official servers; needs remote transport and OAuth (about 2-3 d). Later, with C5.
* **F07 shipping the Google secret in CI.** Owner decision D1 forbids secrets in CI. Rejected.
* **F09 a hand-written capabilities paragraph in the persona.** Goes stale the day a feature ships or is turned off. Rejected: computed lines.

## Risks & Mitigations

| Risk | Mitigation |
|---|---|
| Bulk delete removes something the owner wanted | One confirm with the count; pinned and running kept; activity-log entry |
| Expiry deletes a conversation a schedule or project still points at | U03's cleanup runs per id; expiry off by default |
| An install runs a malicious package (typo-squat, compromised release) | Package names only from Heron's table, each verified against the official page (F05v); exact command shown before the click; no model input |
| An install route reached by another local process | Owner-only guard (loopback, local request); same exposure as every owner route today (umbrella X5) |
| A preset server leaks its token | Token only in that server's environment, Keychain-stored; server untrusted, so its output taints and its calls ask |
| The Google secret leaks | Vault only; sent only to Google's token endpoint; redaction test |
| Capabilities text claims something false | Lines computed from config and build flags; tests per state |

## Verification Plan

* Named unit tests per work unit, enforced with `eval/require-tests.sh`.
* **genesis:** not applicable. Nothing here judges outputs.
* **Hand checks:** F01 delete 10 including one running; F03 an upgraded 0.4.1 database hides old "⏰" rows; F05 install and uninstall Gemini CLI from a clean Node prefix, and the EACCES path with a root-owned prefix; F06 a release build from a branch with the two variables set signs in to Microsoft; F07 a release build refreshes a Google account after the secret is entered.
* Mutation testing is not a gate in this round (owner, 2026-12-18).

## Work units

Checks run unsandboxed under the skein supervisor with `OPENROUTER_API_KEY` unset. Swift units marked **(host)** run on the owner's Mac. In the check column, `\|` stands for a shell `|`. `U03` and `U04` are the coordinator's bug units (B2 foreign-key delete; the permission side of Item 3).

| id | what to build | scope | depends on | check | model role |
|---|---|---|---|---|---|
| F00 | Schema step 13 (coordinator-assigned): `job_runs.session_id`, `approvals.ask_reason`; schema and upgrade tests | `src/**` | Agent Link P2 merged (step 12) | `cargo test --locked --lib store:: && bash eval/require-tests.sh --lib -- step13_adds_job_run_session_and_ask_reason the_schema_cannot_change_without_a_new_version` | feature, refactoring: sonnet high |
| F01 | (host) Sidebar Select mode, Shift/Cmd-click, **Delete N** with one confirm, per-id results, running ones kept and named | `macos/**` | U03 | `swift build --disable-sandbox --package-path macos/HeronMac && swift test --disable-sandbox --package-path macos/HeronMac && test "$(swift test list --disable-sandbox --package-path macos/HeronMac \| grep -cE 'test_(bulkDeleteDeletesEach\|bulkDeleteKeepsRunning\|bulkDeleteConfirmsCount)$')" -eq 3` | feature, refactoring: sonnet high |
| F02 | `[conversations] expire_after_days`; `Store::expire_sessions`; daily call from the scheduler tick with pinned and running kept; activity-log line; settings route field | `src/**` | U03 | `cargo test --locked && bash eval/require-tests.sh --lib -- expiry_off_by_default expiry_keeps_pinned expiry_keeps_running expiry_runs_once_a_day expiry_logs_count` | feature, refactoring: sonnet high |
| F03a | Link `job_runs` to the run session; hide `schedule` and `automation` sessions from `list_sessions` unless `include_scheduled`; `GET /api/schedules/{id}/runs` | `src/**` | F00 | `cargo test --locked && bash eval/require-tests.sh --lib -- job_run_links_session sidebar_hides_scheduled_sessions include_scheduled_lists_them schedule_runs_route_returns_history` | feature, refactoring: sonnet high |
| F03b | (host) Schedules › History with **Open transcript**; "Show scheduled runs" toggle; settings switch for expiry (F02) | `macos/**` | F03a, F02 | `swift build --disable-sandbox --package-path macos/HeronMac && swift test --disable-sandbox --package-path macos/HeronMac && test "$(swift test list --disable-sandbox --package-path macos/HeronMac \| grep -cE 'test_(scheduleHistoryDecodes\|historyOpensTranscript\|sidebarToggleShowsScheduled\|expirySettingPostsDays)$')" -eq 4` | feature, refactoring: sonnet high |
| F04a | `Policy::ask_reason` (pure, same rule order as `decide`); stored in `approvals.ask_reason`; `approvals_stale` event on mode change; "would be allowed now" on read; dismiss-all route | `src/**` | F00, U04 | `cargo test --locked && bash eval/require-tests.sh --lib -- ask_reason_matches_decide_order ask_reason_outside_content_is_floor ask_reason_agent_ceiling mode_change_counts_stale_asks stale_ask_never_auto_approved dismiss_all_refuses_parked_runs` | hardest tasks: opus high |
| F04b | (host) Mode picker ceiling note; agent rows show cap; approval card reason sentence and floor label; stale-asks banner with Review and Dismiss all | `macos/**` | F04a | `swift build --disable-sandbox --package-path macos/HeronMac && swift test --disable-sandbox --package-path macos/HeronMac && test "$(swift test list --disable-sandbox --package-path macos/HeronMac \| grep -cE 'test_(modePickerShowsAgentCeiling\|approvalCardShowsFloorReason\|staleBannerShowsCount\|dismissAllCallsRoute)$')" -eq 4` | feature, refactoring: sonnet high |
| F05v | Needs-human research: check every row of the F05 table and the F06 presets against the official page; one line per row `<id>: VERIFIED <method> <url>` or `<id>: PAGE <url>` | `docs/designs/reviews/heron-0.4.2/**` | none | `test "$(grep -cE '^[a-z0-9-]+: (VERIFIED\|PAGE) ' docs/designs/reviews/heron-0.4.2/install-methods.md)" -ge 18` | judgment and prose: opus high |
| F05a | `InstallMethod` and `install_page` replace `install_hint`; install job runner (no shell, keys removed, one at a time, cancel, 500-line buffer); error mapping; prerequisites; re-detect; routes with the owner-only guard | `src/**` | F05v | `cargo test --locked && cargo clippy --locked --all-targets -- -D warnings && bash eval/require-tests.sh --lib -- install_command_comes_only_from_table page_method_has_no_command install_route_refused_from_another_device install_route_refused_without_npm install_job_env_has_no_model_keys install_cancel_kills_process eacces_maps_to_prefix_hint install_success_redetects` | hardest tasks: opus high |
| F05b | (host) **Install** button, sheet with the exact command and the third-party note, streamed output, Cancel, **Check again**, re-detect on app activation, **Sign in** after success | `macos/**` | F05a | `swift build --disable-sandbox --package-path macos/HeronMac && swift test --disable-sandbox --package-path macos/HeronMac && test "$(swift test list --disable-sandbox --package-path macos/HeronMac \| grep -cE 'test_(installSheetShowsCommand\|installStreamsOutput\|pageInstallOpensURL\|checkAgainRedetects\|installOffersSignIn)$')" -eq 5` | feature, refactoring: sonnet high |
| F06a | Release workflow passes the two client-ID repository variables to both build steps; no secret | `.github/**` | none | `grep -c 'vars.HERON_MICROSOFT_OAUTH_CLIENT_ID' .github/workflows/release.yml \| grep -qx 2 && grep -c 'vars.HERON_GOOGLE_OAUTH_CLIENT_ID' .github/workflows/release.yml \| grep -qx 2 && ! grep -q 'OAUTH_CLIENT_SECRET' .github/workflows/release.yml` | feature, refactoring: sonnet high |
| F06b | README: client IDs may be repository variables (owner decision 2026-12-18, D1); secrets never; Entra and variable steps | `packaging/**` | F06a | `grep -q 'repository variable' packaging/macos/README-google-signin.md && ! grep -q 'do not put it in CI' packaging/macos/README-google-signin.md` | judgment and prose: opus high |
| F06c | `PRESETS` in `src/connectors.rs` (only rows F05v verified); add-preset route writing an untrusted, version-pinned `[mcp.servers]` entry with the token in the Keychain; Microsoft client-ID test | `src/**` | F05v | `cargo test --locked && bash eval/require-tests.sh --lib -- presets_come_from_table preset_add_writes_untrusted_pinned_server preset_token_only_in_server_env preset_token_stored_in_vault microsoft_client_id_reads_build_variable` | feature, refactoring: sonnet high |
| F06d | (host) Connections: preset cards with token field and help link; Microsoft row active when a client ID is compiled in | `macos/**` | F06c | `swift build --disable-sandbox --package-path macos/HeronMac && swift test --disable-sandbox --package-path macos/HeronMac && test "$(swift test list --disable-sandbox --package-path macos/HeronMac \| grep -cE 'test_(presetCardAsksForToken\|presetAddShowsRestartNote\|microsoftRowActiveWithClientID)$')" -eq 3` | feature, refactoring: sonnet high |
| F07a | Own Google client: config field, vault-stored secret per client ID, widened `token_secret`, redaction | `src/**` | none | `cargo test --locked && bash eval/require-tests.sh --lib -- token_secret_uses_bundled_for_bundled_id token_secret_uses_vault_for_own_client token_secret_none_for_unknown_client google_secret_never_in_error_text` | feature, refactoring: sonnet high |
| F07b | (host) **Use my own Google client** sheet with the Testing-mode note | `macos/**` | F07a | `swift build --disable-sandbox --package-path macos/HeronMac && swift test --disable-sandbox --package-path macos/HeronMac && test "$(swift test list --disable-sandbox --package-path macos/HeronMac \| grep -cE 'test_(ownGoogleClientSavesSecret\|ownGoogleClientNeverEchoesSecret)$')" -eq 2` | feature, refactoring: sonnet high |
| F09 | `self_model::capabilities`; `# What you can and cannot do` block in the system prompt; lines in `describe_self` | `src/**` | none | `cargo test --locked && bash eval/require-tests.sh --lib -- capabilities_lines_have_sources capabilities_say_self_evolution_not_built capabilities_never_list_disabled_feature capabilities_block_in_system_prompt describe_self_includes_capabilities` | feature, refactoring: sonnet high |
| verify | Full suite, clippy, Swift (host); writes its result file | `docs/designs/reviews/heron-0.4.2/verify/**` | F01-F09 | `cargo test --locked && cargo clippy --locked --all-targets -- -D warnings && cargo test --locked --test security_invariants && swift test --disable-sandbox --package-path macos/HeronMac` | feature, refactoring: sonnet high |

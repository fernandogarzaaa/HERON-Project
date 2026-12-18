# Heron model hub (umbrella)

* **Author:** fernandogarzaaa (drafted with Claude)
* **Date:** 2026-12-10
* **Status:** Draft, revised after Goldfish review (`reviews/heron-model-hub/umbrella/`), synced with the six child docs, refreshed 2026-12-18 (revision 2). Not approved; nothing in it is built (small-features F05 and F08 built routes and a field it references, noted where they appear).
* **Read at:** `main` = `d6ce86d0` (v0.4.1). Line numbers were refreshed to that commit where the cited line still exists; a few keep their `28fa551b` numbers.
* **Revision 2 (2026-12-18):** E1, E2, E5, E6 and E7 are merged (#189, #190, #191, #194). C5 builds 7a and 7b only; 7c is C5 OQ1 (owner decision 2026-12-18). C1's schema step is coordinator-assigned (`to_v8` is taken on `main`). E3 is owned by `heron-self-evolution.md` Graph 4 and gated on stable code signing and the privacy floor. Owner decision 2026-12-18 (D2) adds one exception to "tainted change is never Allow": a scheduled run's `task_add` (HUB-2 note). Mutation testing is no longer a gate. Per-agent model (audit Item 1) is C1 plus F5 and F6; [heron-0.4.2-program.md](heron-0.4.2-program.md) places it in the build order.
* **Inputs:** `heron-model-hub-hypothesis.md`, `heron-model-hub-concepts_brief.md` (six-lens brainstorm), owner answers of 2026-12-10 (two rounds, relayed by the parent session).
* **Child docs:** C1 [`heron-providers.md`](heron-providers.md), C2 [`heron-borrowed-cli-login.md`](heron-borrowed-cli-login.md), C3 [`heron-bots.md`](heron-bots.md), C4 [`heron-artifacts.md`](heron-artifacts.md), C5 [`heron-marketplaces-and-plugins.md`](heron-marketplaces-and-plugins.md), C6 [`heron-ghost.md`](heron-ghost.md).

## Overview

Heron 0.4.1 talks to one model provider at a time. The owner wants it to be a hub: their own keys for many providers, detected CLIs, a model per task or per bot, a bot creator, bots that call each other, a lead bot that splits work among specialists (TEAM), MCP and plugin marketplaces, artifacts, and a Ghost permission ladder for proactive work.

This umbrella holds what the six child docs share: the feature list, the glossary, the core concepts, the build order across docs and sibling sessions, who owns which shared type, the invariant prefixes, cross-doc risks, and the section the owner must read before approving: **Owner choices vs. invariants**. Each child doc carries its own threat model, invariants and Work units, and is approved on its own.

Size, counted from the revised Work units tables: about 99 units (umbrella 9, C1 17, C2 13, C3 20, C4 9, C5 13, C6 18). Several are conditional (C1.P10 or P10F/P10W; C2 after its prototype; C6.H15-H16 only after E3). C5's script engine (7c) has no units until the owner answers C5 OQ1. The first useful slice, C1 plus C3 up to bot calls (C3.B1-B15), is about 32 units.

## Owner choices vs. invariants (read before approving)

Heron's security model: only the owner is trusted; a tainted run can only ask or tighten; high-risk effects are approved at the desktop; secrets stay in the Keychain. The design goal GF4 (`heron-v1-features.md:136`) adds: no feature may need a new entry in `docs/ACCEPTED_RISKS.md`. **This round breaks GF4 on purpose**: rows X1 and X2 each need a new accepted risk, and X3 may need one if two WebKit checks fail. The owner's approval of this doc is also approval to amend GF4 (unit U.DOC).

For each collision the child doc designs the narrowest mechanism that keeps the owner's choice. This table states what is still given up. The owner confirms each row at approval.

| # | Owner choice | What it collides with | Narrowest mechanism in the design | What remains given up | Doc |
|---|---|---|---|---|---|
| X1 | Plugin code runs inside Heron's own process with full access, as Hermes Desktop plugins do. | "Plugin code stays out of the approval path and under the policy gate" (owner, round 1). Native code in Heron's process can read the loopback token (`ServerState.token`, `src/server.rs:112`), which approves actions, sets yolo mode and changes `base_url`; it can read every Keychain secret Heron holds, any borrowed CLI token held in memory (X2), and clear a session's taint flag. | **Alternative A (recommended):** plugin code runs in-process inside an embedded QuickJS-NG engine (`rquickjs`). It has no file, socket or process primitives. Its only reach is a three-function host API; a tool call from a script is decided through the agent's own decision path under the inner tool's real name and summary, so owner rules such as `shell:*` still match, and it uses the run's own approver (an Ask with nobody to ask is a deny, never parked). Every plugin invocation starts tainted unless the owner marked the plugin trusted, and a host call whose result is outside content taints the run at once (C5, PLG rows). Install and enable are owner-only routes (U.R), confirmed with a single-use plan code the app sends, and take effect after a restart. C5 splits delivery so the script engine (phase 7c) ships after, and separately from, MCP (7a) and data-only plugins (7b); revision 2 builds 7a and 7b only, and 7c gets units only after the owner answers C5 OQ1 (A QuickJS, R Rhai as already shipped for code mode, C separate process, B native). Option R removes the engine memory-safety exposure below. | **A:** an engine memory-safety bug gives native code execution in Heron's process, which is Alternative B's position. This needs an accepted-risk entry. Within its declared classes, a plugin acts with the owner's current mode. Any local process holding the token can install or enable a plugin. **B (native code, the literal reading of "full access"):** plugins can approve their own actions; PLG-8 to PLG-12 and HUB-3 cannot hold, and every invariant row becomes meaningless for plugin actions (C5 Alternative B). **C (separate sandboxed process):** keeps every invariant but is not "inside Heron". The owner picks A, B or C (C5 OQ1). | C5 |
| X2 | Borrowed CLI login, hybrid: show signed-in status, and call the provider's API directly with the subscription token. Prototype first. | "Heron never reads, copies, or prints a CLI token" (`src/cli_llm.rs:32-34`, `src/config.rs:131`); the CLIs' config folders are `Effect::Refused` to tools. Direct calls with a subscription token may break the provider's terms and risk a ban of the owner's account (the owner was told). | A core-only reader opens one fixed path (Codex) or one Keychain item (Claude Code). Only a desktop owner route under `/api/borrowed` can trigger it; no tool, plugin, tainted run or remote device can. The Refused set stays byte-identical. Only the access token is kept, only in memory, only in Direct mode; Heron never refreshes or writes back. Tokens go only to that CLI's own provider host, through the metered path, with redaction extended. The prototype runs in steps (C2.B0a self-test, B0b read-only probe with the providers' terms read first, B0c one real request only after the owner's written acceptance of the ban risk, B0d revising C2 from the report). The owner then writes one line per CLI in `gates.md` (`C2-OWNER <cli>: DIRECT …`, tied to a hash of the report); no agent may write it, and each adapter unit checks its own CLI's line. C2 recommends approving only the prototype now and re-approving the build units after the report (C2 OQ1), and limiting direct calls to owner-typed turns in the Mac app. | The account-ban risk stays with the owner; Heron cannot remove it. If the owner clicks "Always Allow" at the macOS Keychain prompt, that grant outlives turning the switch off (C2 recommends "Allow"). Token copies can remain in TLS buffers and crash dumps. An X1-A engine escape could read a token held in memory. Covers Codex and Claude Code on macOS only. Claude Code's storage may change without notice. | C2 |
| X3 | Artifacts may run scripts from the start. | Model-written HTML from a tainted run is an exfiltration and clickjacking surface. | Mac app only: a `WKWebView` on a custom `heron-artifact:` scheme (a separate origin, never the core's), optionally in WebKit lockdown mode (C4 OQ3), all network loads blocked by a content rule list and a navigation delegate, a user script in every frame that removes WebRTC (if check P4 shows it still leaks, no page runs scripts without a click), the CSP defined in C4 (`default-src 'none'`, inline and same-scheme scripts and styles, `connect-src 'none'`, `form-action 'none'`), no `WKScriptMessageHandler`, a non-persistent data store, no token. Scripts can draw; they cannot fetch. Files are opened beneath a pinned folder without following links, and hard-linked files are refused. C4 narrows the owner's answer: pages from tainted runs, and pages changed after saving, open with scripts off and a one-click "Run its scripts" button (C4 OQ1). The panel pauses while an approval sheet is open. The web UI shows source and a download only, never a rendered page. | A script can show misleading content inside the panel (for example a fake "approve" button that does nothing); the panel chrome labels the origin run and its taint, and no approval is ever answered inside the panel. A script-built link can carry page data out once the owner confirms "Open in browser" (C4 R6). WebRTC (C4 check P4) and DNS prefetch (C4 check P5) are unproven: if either check fails, it becomes an accepted risk. CPU use is bounded only by closing the panel. | C4 |
| X4 | Model per task type (F4), owner round 1. | "A tainted run asks before its conversation reaches a new third party" (owner, round 2, Q4, stated for bot calls). Routing a tainted run's `summarise` or `background` step to a different provider would send tainted text to a new third party without asking. | When a run is tainted, a task-kind route to a provider other than the one the run started on falls back to the run's own provider. Nothing new is sent out and nothing asks. Only bot calls (C3) ask. | Tainted work does not get the cheaper or specialised task model. | C1 |
| X5 | New owner routes (`/api/agents` grants, `/api/borrowed/*`, `/api/market/*`, `/api/plugins/*`). | Today any local process holding `x-heron-token` is treated as the owner. The new routes widen what that process can do: grant tools, read a borrowed login, install a plugin. | The routes are in `server::OWNER_ONLY_ROUTES` (unit U.R) and require a loopback peer, as `local_connector_admin` (`src/server.rs:2129`) does today. Plugin and MCP installs (C5) need a single-use plan code the app sends; the CLI install routes (small-features F05) run only commands from Heron's own table. C2 adds a per-launch secret that only the Mac app receives for `/api/borrowed/*`; whether every owner-only route should require it is umbrella Open Question 1. | A local process that already holds the token (only processes running as the owner's macOS user can read it) can still do what the owner can. This is unchanged from 0.3.3, but the reach is larger. | all |

**Owner call pending (2026-12-18): per-agent model built before C1 and C3.** The owner cleared per-agent model to build now. [heron-0.4.2-small-features.md](heron-0.4.2-small-features.md) F08 built a single-provider slice on `feat/per-agent-model`, adding `NamedAgent.model`. That departs from the rule in § Shared types (round 2, Q3: bot data lives in kv `agent_profiles`, not new `NamedAgent` fields). It widens nothing: the field is a bare model name checked like a job pin, the mode ceiling and rules are unchanged, and a downgrade only drops it. The owner chooses at merge: keep the field until C3.B8 moves it into `BotProfile.model` (recommended), or move it to `agent_profiles` before merging.

Two further owner choices reverse earlier text and are recorded as amendments (unit U.DOC), not collisions:
- **Bots may call bots on their own.** This reverses `heron-parity.md:153` and `:494`. The bound: a bot called from a schedule or hook runs unattended, so any ask it raises is refused rather than parked (C3 §4.5).
- **Existing named agents get every MCP tool attached at upgrade** (C3 §3.4 "Upgrade snapshot"). A server that failed or changed its tool list at upgrade is recorded as pending, and nothing from it is granted until the owner accepts it (C3 §3.4). Schedules and admin tools cannot be granted to named bots (C3 OQ5), and a called bot never uses or creates conversation grants (C3 OQ7). Cross-provider calls in untainted runs move data to a new provider without a prompt; the call card in the chat shows it (C3 T3).

## Owner decisions at approval

Every child doc lists its open questions with a recommended answer, and builds on that answer until the owner says otherwise. These are the ones that change scope or safety. Approving a doc without comment accepts its recommendations.

| # | Question | Recommended | Doc |
|---|---|---|---|
| D1 | Confirm X1-X5 above, and pick the plugin script engine (C5 OQ1: A QuickJS, R Rhai as in code mode, C separate process, B native). | R (Rhai); 7c is not built until this is answered (owner decision 2026-12-18) | umbrella, C5 OQ1 |
| D2 | Should every owner-only route (not just `/api/borrowed/*`) require a per-launch secret that only the Mac app receives? This would close most of X5, but the web UI and the CLI could no longer use those routes. | No for this round; yes for `/api/borrowed/*` and `/api/plugins/*` | umbrella |
| D3 | Approve only C2's prototype now and re-approve its build units after the report? Limit direct calls to owner-typed Mac turns, 200 a day per CLI? | Yes, yes | C2 OQ1, OQ5 |
| D4 | Callee permissions read as the caller's *scope*, not its own tools (needed for TEAM). Callees never use or create conversation grants. Named bots cannot get schedules or admin tools. TEAM specialists run one at a time. Caps: 8 calls and 300,000 tokens per run tree. | Accept all | C3 OQ3-OQ7 |
| D5 | Tainted or changed artifact pages open with scripts off and a "Run its scripts" button (narrows round 2, Q6). WebKit lockdown mode on every artifact view. | Yes, yes (lockdown if charts still work) | C4 OQ1, OQ3 |
| D6 | `HERON_API_KEY` works only with `HERON_API_KEY_PROVIDER`; a legacy key on a non-registry host is not migrated. | Accept | C1 OQ3, OQ4 |
| D7 | Marketplace contacts the registry, npm, PyPI or a catalog only on the owner's action; existing MCP servers stay unsandboxed with a "not sandboxed" badge; installs need a restart. | Accept | C5 OQ3, OQ5, OQ7 |
| D8 | Ghost rungs Off < Suggest < Observe < Act, Suggest stays silent, 3 interruptions an hour, notifications that leave the Mac carry fixed text unless the owner opts in. | Accept | C6 Q1-Q7 |

## Coordination with sibling sessions

- **Self Evolution** (written to the shared notes as `model-hub-for-self-evolution.md`): its §7 says `select_provider` switches "any session, tainted or not"; X4 governs instead (C1 OQ5). Revision 2 of that doc (PR-first, owner decision 2026-12-18) splits SE14 into SE14a (depends on C1.P5) and SE14b (depends on C1.P7), adopts X4 until its OQ3 is answered, and says Ghost only reads E3. Schema step numbers for both are assigned by the coordinator.
- **Agent Link:** C6.H13 waits for its unit AL-U8 (gate line `AL-U8:`).
- **Parent session:** E4-E7 as listed below. C6.H1 makes `route_chat` keep taint when it opens a thread from a tainted origin, unless the parent session takes that fix with E7.

## The Problem

- Heron has one `Llm` (`SwappableLlm`, `src/llm.rs:446`). Every bot, schedule and delegate uses the same provider. The owner pays one provider and cannot use a cheap model for simple work on another.
- The key comes from `Config::api_key` (`src/config.rs:785-793`): `HERON_API_KEY`, the `api_key_env` variable, then `secret("api_key")`, which can fall back to `~/.heron/secrets.json` (`src/config.rs:924`).
- Named agents have a name, instructions, a ceiling, rules and a voice (`src/agents.rs:20-30`). They have no model and no tool scope, and they cannot call each other except through `delegate`, which reuses the parent's model.
- Every attached MCP tool is visible to every run (`src/mcp.rs:224`), so a bot cannot be narrowed to the tools it needs.
- There is no way to find MCP servers or plugins, no way to see what a run produced, and no permission ladder for proactive work beyond the Off/Suggest/Prepare/Takeover setting (`src/server.rs:2054`, `src/app.rs:2268`).

## Features (the only numbering used in all seven docs)

| # | Feature | Owner sees | Doc | Depends on |
|---|---|---|---|---|
| F1 | Provider keys | Settings > Model lists providers (OpenAI, Anthropic, Google Gemini, OpenRouter, Groq, Mistral, xAI, DeepSeek, Ollama, LM Studio, Custom). Each row takes a key, stored in the Keychain, and shows "key saved / works / limited until 14:05". | C1 | U.G3 |
| F2 | CLI auto-detect | Installed CLIs (Claude Code, Codex, Gemini CLI, Goose, ACP-labelled CLIs, …) appear in the same list with "Installed, signed in / signed out / untested version". | C1 | F1 |
| F3 | Borrowed CLI login | For Codex and Claude Code on macOS, a setting Off / Status only / Direct calls (Off by default). Direct calls only for a CLI whose C2.B0b line says GO. | C2 | F1, X2 confirmed |
| F4 | Model routing | A model per task type (chat, background, summarise, code) and per bot, as input to the one auto-router. The chat shows which model answered and why. | C1 | F1, AR |
| F5 | Bot creator | The Agents screen gains model, tools (MCP and built-in groups), avatar and persona fields; "New bot" starts from a template. | C3 | E1, C3.B7 |
| F6 | Bot calls | A bot calls another by name mid-run, or the owner names one inside a message ("ask @Researcher to …"), which asks the current bot to make the call. The call shows as a collapsible card in the chat with its model, provider and result. An @Name at the very start of a message still opens a linked thread with that bot (`agents::route_chat`), as today. | C3 | F5, E4 |
| F7 | TEAM | A TEAM is a lead bot with a list of specialist bots. The owner talks to the lead; the lead splits the work, calls the specialists and returns one answer. | C3 | F6 |
| F8 | Artifacts | HTML pages, small script apps, images and files a run saved open in a side panel in the Mac app; a Gallery screen lists everything every run produced. | C4 | none beyond run ids |
| F9 | MCP marketplace | The Plugins tab's **MCP servers** section (no separate Marketplace screen, C5) lists public MCP servers (official registry, cached) and the owner's private ones (own URLs, local servers). Install is one click with a review sheet. | C5 | U.G3 |
| F10 | Plugins and skills marketplace | The Plugins tab's **Bundles** and **Skills** sections list plugins (skills, bot templates, MCP entries, optional script code) from pinned catalogs. | C5 | F9; script code also needs X1 confirmed |
| F11 | Ghost | Settings > Ghost: Off / Suggest / Observe / Act ladder (stored as today's off/suggest/prepare/takeover strings), with a silence-first filter on proactive events. | C6 | E7; E3 for C6.H9 only |

Feature numbers follow the owner's order (round 1, decision 6), with F3 and F8 placed where their dependencies allow.

## Glossary

- **Owner:** the one trusted person. Only owner-typed input at the desktop or a paired channel is trusted.
- **Session, run, step:** a session is one conversation (`session_id`). A run is one turn of work in it; a step is one model call in a run. A bot call runs inside its caller's session (C3).
- **Provider:** a place that serves models: an id (`openai`, `groq`, `ollama`, …), an adapter kind (`openai_compat`, `cli`; C2 adds `anthropic_oauth` and `openai_responses_oauth` for borrowed logins only), a base URL whose host is pinned, and a key handle bound to that host. Stored as data, not code.
- **Model ref:** the text `provider:model`, for example `groq:llama-4-scout`, parsed in one place (`ModelRef::parse`, C1). Used by routing and by `BotProfile.model`. `ChatRequest.model` keeps its type; job pins stay bare model names (C1 PRV-5).
- **Bot:** what the owner calls an agent. In code: `NamedAgent` (kv `named_agents`) plus a `BotProfile` (kv `agent_profiles`, new) holding model ref, tool scope and avatar. The default bot is `heron`.
- **Scope and own tools:** a bot's *scope* is what it may authorise: mode ceiling and rules (E1), tool groups, MCP tool grants, call targets. Its *own tools* are what its model is shown; a TEAM lead's own tools are only calls and memory, while its scope covers what its specialists need (C3 OQ4). Computed by C3's pure functions: `bots::allowed_tools`, `agents::narrowing_for_stack`, and for a call `calls::call_narrowing`, which uses `Narrowing::meet` (intersection) for ceiling and rules.
- **Call:** the only way one bot runs another: today's `delegate` with a target bot. A mention inside an owner message asks the current bot to make a call. An @Name at the start of an owner message is not a call: it opens a new linked thread with that bot (`session_from:`, `src/agents.rs:353-358`).
- **TEAM:** a lead bot whose scope lists specialist bots as call targets, plus a prompt that tells it to split and combine. Not a separate mechanism.
- **Run tree:** a root run (one owner turn, or one schedule, automation or proactive run) and every call under it. Taint, caps and spend are counted per run tree.
- **Taint:** one flag per run tree, set when any run in it reads outside content, persisted as `tainted:{session_id}`.
- **Owner-only route:** a loopback API route that answers or bypasses an approval, or widens what a run may do. Listed in one production constant, `server::OWNER_ONLY_ROUTES` (unit U.R), seeded with: `/api/approve`, `/api/approvals/{id}`, `/api/mode`, `/api/settings`, `/api/mcp/{name}/accept`, `/api/mcp/{name}/enabled`, `/api/toolchain/trust`, `/api/tools/{name}`, `/api/agents`, `/api/agents/{id}`, `/api/telegram`, `/api/connectors/custom/{id}/api-key`, `/api/oauth/{provider}/start`, `/api/providers/{id}/accept-version`, `/api/risk-notice`, `/api/hermes/accept`, `/api/suggestions/{id}`, `/api/persona`, `/api/schedules`, `/api/hooks`, plus the new `/api/provider-keys/*`, `POST /api/models` (C1), `/api/providers/{id}/install` (POST, GET, DELETE; 0.4.2 F05, built on `feat/install-buttons`), `/api/borrowed/*` (C2), `/api/market/*`, `/api/plugins/*` (C5) and `POST /api/awareness` (C6), and small-features' `POST /api/approvals/dismiss-all` (F04a), `POST /api/connectors/presets/{id}` (F06c) and `POST /api/oauth/google/client-secret` (F07a). Every unit that adds a route adds it to the owner-only list or to `server::ORDINARY_ROUTES`; the U.R test fails on an unclassified route.
- **Artifact:** files a run saved with the `save_artifact` tool under `<working folder>/Made/<run folder>/<slug>/` (`~/Heron/Made/…` with the default working folder).
- **Plugin:** a pinned bundle of skills, bot templates, MCP server entries and, optionally, script code for the embedded engine (C5).
- **Private MCP server:** one whose source is the owner (typed URL, local command), not a registry. Trust is still an explicit toggle (`mcp.trusted`).
- **Ghost rung:** Off, Suggest, Observe or Act. A ceiling on proactive work, never a grant.
- **Refused set:** paths every tool is refused, built from the CLI registry's config folders (`ReadRoots::refused()`, `src/permissions.rs`).
- **Unit id:** always doc-qualified: `U.G0` (this doc), `C1.P3`, `C2.B0b`, `C3.B12`. C2 and C3 both use `B` numbers, so a bare `B3` is ambiguous. A child doc's bare `G0`, `G1` or `G3` in a depends-on column means `U.G0`, `C1.P3` (G1 was folded into it) or `U.G3`.
- **Workflow terms:** skein runs each Work unit as a node in its own worktree and marks it done when its check exits 0. "Model role" picks the model for that node. "Needs-human" marks a node the owner or the orchestrating session completes by hand.

## Core concepts

Four concepts carry all eleven features. Scope is a property of a bot, not a fifth concept.

```text
Provider ──< Model ref >── Bot (NamedAgent + BotProfile) ──< Call >── Bot
   │                          │
   └─ key handle (Keychain,   └─ scope (ceiling, rules, tools, MCP grants, call targets)
      bound to host)
```

- Every model call, for every provider, goes through the metered path inside `SwappableLlm` (`src/llm.rs:466-495`), which applies the risk-notice gate, records usage and writes the egress ledger. C1 puts a provider pool inside that wrapper so no per-provider client can be built outside it.
- Every bot call goes through `Policy::decide` once E4 lands (or C3.B11/B12 if it lands without the rule). A call to a bot on another provider is `Effect::NetworkEgress`, so a tainted run asks every time (owner round 2, Q4).
- TEAM, artifacts, plugins and Ghost add no new `Effect` variant. They do add owner switches (`plugins.trusted`, "Run its scripts", the borrowed-login setting, task-model choices), each listed in its child doc's invariants.

## Goals

- F1-F11 as listed, each behind its child doc's approval.
- No regression of `tests/security_invariants.rs`. Every new `Surface` row calls production code and has a weakened twin that turns the harness red. Existing rows keep their test copies (`tests/security_invariants.rs:60-92`); this round does not rewrite them.
- Per-provider token, call and rate-limit tracking with a stable read interface (`usage::provider_summary`), owned here (C1.P5) and consumed by the Self Evolution session.
- Small PRs on `local-sync/<topic>` branches, in the build order below. Each unit that changes owner-visible behaviour adds its own CHANGELOG line.

## Non-Goals

- Native Anthropic Messages and Gemini adapters for keyed use. An Anthropic key works only at `api.anthropic.com`, so C1 sends it to Anthropic's own OpenAI-compatible endpoint (experimental, checked in C1 prototype PT-1). Gemini uses its OpenAI layer. Exception: C2 may add native adapters for borrowed logins if C2.B0b says GO.
- A second router beside the auto-router (`heron-auto-router.md`, Alternative E).
- Remote Streamable HTTP MCP: owned by `docs/connector-platform.md` (Architecture item 3, line 22). C5 lists remote servers but installs only stdio ones until that lands.
- New `Effect` variants.
- Parallel TEAM specialists: specialists run one at a time this round (C3 OQ6).
- Sending registry, marketplace or plugin listing text to a model.
- Re-using Nous Research's OAuth client ids or branding; copying any code from EVE---MIRO's AGPL `mirofish/`. Hermes Desktop (MIT) is used for observed behaviour only; no code is copied this round. A later unit that copies code adds the MIT notice.
- New Slint (legacy desktop) features. Swift app and web UI only.

## Work owned elsewhere (dependencies, not built here)

| Id | What | Owner | State |
|---|---|---|---|
| E1 | Named agent's instructions, ceiling and rules applied to every run, delegates included | parent session | merged, #189 |
| E2 | Another device can only ask and answer approvals it is allowed to (`telegram::remote_approvable`). New asks raised by bot calls (C3) and plugins (C5) go through it | parent session | merged, #190 |
| E3 | Observation pipeline (screen, apps, heard speech as outside content), with per-event metadata | `heron-self-evolution.md` Graph 4 | gated: `A1: stable signing shipped` and `PRIVACY-FLOOR: approved` in `heron-0.4.2-program.md` |
| E4 | `delegate` audited and passed through `Policy::decide` | parent session | not confirmed on `main` at `d6ce86d0`; U.GATES records it when checked |
| E5 | MCP child environment cleared, no `HERON_API_KEY` inherited (`src/mcp.rs:53-54`). Environment only; the seatbelt for MCP children is C5.M3/M5 | parent session | merged, #191 |
| E6 | The Usage `/credits` call sends the key only over `https` to host `openrouter.ai`. Per-provider host binding stays C1's own work (C1.P3, C1.P4) | parent session | merged, #194 |
| E7 | Accepting a proactive suggestion ("Do it") opens a new, already tainted conversation and runs the prompt there. C6 depends on it instead of building it | parent session | merged, #194 |
| AR | Auto-router R1/R2 (`heron-auto-router.md`, In Review) | owner approval of that doc | not built |

If E4 lands without the cross-provider `NetworkEgress` rule, C3.B11 adds it.

## Shared types and who changes them

| Type / file | Changed by | Rule |
|---|---|---|
| `NamedAgent` (`src/agents.rs`) | C3 | No new fields on the struct. New bot data lives in kv `agent_profiles`, which old builds never read or rewrite, so a downgrade cannot widen grants. **Built exception, pending the owner:** `feat/per-agent-model` (small-features F08a, not merged) added optional `NamedAgent.model`, a bare model name on the configured provider. An old build that saves the list drops it, which narrows nothing. C3.B8 moves it into `BotProfile.model` and removes the field unless the owner keeps it (see the note under Owner choices vs. invariants). |
| `usage` table (`src/store.rs:702`), `STEPS` (`src/store.rs:350`), `src/usage.rs` | C1, auto-router, Self Evolution | C1.P1 rebuilds `usage` with `provider` and `run_id` in the primary key (SQLite cannot alter a primary key), updates the schema test (`src/store.rs:3386`) and adds `record_usage_for`. Its `STEPS` number is reserved with the Self Evolution session and the auto-router first (gate U.GATES). Old rows get provider `unknown`. A downgrade needs `heron restore`. |
| `tests/security_invariants.rs` | every session | U.G0 first replaces the literal 624 with a computed total and adds the sweep helper, so sessions stop editing the same line. |
| `Surface` enum in that file | C3 adds `BotCall` (C3.B13), C5 adds `PluginHost` (C5.M19), C6 adds `Ghost` (C6.H6) | New rows call production functions (`calls::call_narrowing` with `Narrowing::meet`, `plugins::host_decide`, `ghost::rung_ceiling`), not test copies. |
| `src/server.rs` routes | every session | Each new route is classified in `OWNER_ONLY_ROUTES` or `ORDINARY_ROUTES` (U.R). |

Child docs use C1's real unit ids. Invariant prefixes: PRV (C1), CRD (C2), BOT (C3), ART (C4), PLG (C5), GHO (C6), HUB (this doc).

## Hub invariants

| Id | Invariant | Production code | Test |
|---|---|---|---|
| HUB-1 | Every model request goes through the metered path. Owned and tested by C1.P4 (PRV-4); U.HUB re-runs it. Scope: chat and embeddings, HTTP and CLI providers (CLI calls write an egress row with host `cli:<id>`). Not covered: the `demo` provider, and requests that fail before sending. Tested per request with a recording ledger, not by counting the per-day usage rows. A grep guard fails if anything outside the provider pool constructs a concrete `Llm` client. | `llm::ProviderPool` (C1) | `llm::tests::every_provider_call_is_metered`, `llm::tests::only_the_pool_builds_clients` |
| HUB-2 | For every new `Surface` (`BotCall`, `PluginHost`, `Ghost`), every effect that mutates or sends out is never Allow when tainted. The harness's only exception anywhere is owner decision 2026-12-18 (D2): a scheduled session's `task_add` (`heron-self-evolution.md` SI-1, built by U04); no new surface inherits it. | `calls::call_narrowing`, `plugins::host_decide`, `ghost::rung_ceiling` | `new_surfaces_never_allow_tainted_mutation` and its weakened twin `hub2_weakened_surface_turns_red` |
| HUB-3 | (a) The handler of every route in `OWNER_ONLY_ROUTES` is referenced only from `build_router`, so no tool, served MCP tool, Telegram command or plugin host function can reach it. (b) Every `.route(` in `src/server.rs` is listed in `OWNER_ONLY_ROUTES` or `ORDINARY_ROUTES`. (c) Every owner-only route refuses a non-loopback peer. Both (a) and (b) are source scans, because axum routes cannot be listed at runtime. | `server::OWNER_ONLY_ROUTES`, `server::ORDINARY_ROUTES`, `server::owner_only` | `server::tests::every_route_is_classified`, `server::tests::owner_only_handlers_have_one_caller`, `owner_only_routes_refuse_remote_peers` |

## Risks across the docs

| Risk | Effect | Mitigation |
|---|---|---|
| `STEPS` number clash with Agent Link P2, 0.4.2, Self Evolution or the auto-router | Two branches add the same schema step; one database refuses to open | The coordinator assigns numbers in order (AL-P2 12, 0.4.2 F00 13, then C1.P1, SE0, AR) and U.GATES records each before its unit starts |
| E3 waits on stable signing and the privacy floor | C6.H15-H16 wait | Only those wait; their E3-only controls stay hidden until then |
| The auto-router is rejected or its gate fails | F4 has nothing to plug into | C1's two-row fallback extends `usage::route` minimally |
| Shared files (`src/server.rs`, `src/agent.rs`, `src/app.rs`, `src/mcp.rs`, `src/lib.rs`, `tests/security_invariants.rs`) edited by many units and sibling sessions | Merge conflicts, lost edits | skein never runs two nodes with overlapping blast radius at once; small PRs rebased in build order |
| X1 and X2 together | An engine escape (X1-A) can read a borrowed token held in memory (X2) | 7c is not built until C5 OQ1 is answered; option R (Rhai) has no C engine; the owner can keep X2 at Status only |
| Owner says NO-GO for both CLIs in C2.B0b | C2 units after B0b never start | Dependencies on C2 are conditional; nothing outside C2 waits on them |

## Build order

Phases follow the owner's order. skein will not run two nodes whose blast radius overlaps at the same time (`~/.claude/rules/skein.md`, Pitfalls), so shared files are serialised without extra edges; where order matters, the depends-on column says so.

1. **Phase 0, safety gaps:** U.GATES, U.G0 harness, U.G3 redaction, U.R route classes, per-bot MCP grants C3.B1-B7, Ghost safety fixes C6.H1-H6 (H1: `route_chat` keeps taint when it opens a thread). Parent session: E4, E5, E6, E7.
2. **Phase 1, keys:** C1.P0 (Anthropic endpoint check PT-1), P1-P7, P12, P13 (API fixtures), P14 (web UI).
3. **Phase 2, CLI detect:** C1.P8, P9, P11.
4. **Phase 2b, borrowed login:** C2.B0a-B0d. Then, only after the owner's `C2-REDESIGN` and per-CLI `C2-OWNER` lines: C2.B1, B3-B6, B8; the adapters C2.B2a (Codex) and B2b (Claude Code) only for a CLI marked DIRECT; C2.V last.
5. **Phase 3, routing:** C1.P10 (after `AR: approved` and `AR.R1: merged`), or C1.P10F and P10W if the auto-router is rejected or its gate fails.
6. **Phase 4, bot creator:** C3.B8-B10.
7. **Phase 5, bot calls:** C3.B11-B15.
8. **Phase 6, TEAM:** C3.B16-B19, then C3.B20.
9. **Phase 7a, MCP marketplace:** C5.M1-M8. **7b, data-only plugins** (skills, bot templates, MCP entries): C5.M9-M13. Both show in the Mac app's Plugins tab. **7c, plugin script engine:** no units until C5 OQ1 is answered.
10. **Phase 8, artifacts:** C4.A1-A9 (no dependency on phases 1-7; may run earlier if a slot is free). C4.A5 runs the WebKit prototype checks P1-P7 and commits their results.
11. **Phase 9, Ghost ladder:** C6.H7-H14 and verify-a (H13 waits for Agent Link's unit `AL-U8`), then C6.H15-H16 and verify after E3 (itself gated on A1 and the privacy floor).
12. **Close:** U.HUB, U.DOC, U.RISK-X2/X3 as their features ship, U.VERIFY. U.RISK-X1 returns only if C5 OQ1 picks A or B.

## Work units (umbrella only)

The child docs hold the rest. A unit that creates `src/<module>/` also adds its one `pub mod` line to `src/lib.rs`. A unit that ships owner-visible behaviour may also add its line under `## Unreleased` in `CHANGELOG.md`; both files are implicitly in its scope. Checks run unsandboxed with `OPENROUTER_API_KEY` unset by the skein supervisor (house rule: no `env` prefix in a check). `eval/require-tests.sh` fails unless each named test exists, so a check cannot pass with zero matching tests.

| id | what to build | scope | depends on | check | model role |
|---|---|---|---|---|---|
| U.GATES | Needs-human gate ledger. The orchestrating session records external facts after checking them: `E3: merged <sha>` (after its program gates), `E4: merged <sha>`, `AR: approved` / `AR: rejected` / `AR: gate failed`, `AR.R1: merged <sha>`, `AL-U8: merged <sha>` or `AL-U8: not approved`, `STEPS: vN reserved for C1.P1` (N from the coordinator). Only the owner writes owner lines: `OWNER: approved <date>`, `X1: <A|R|B|C> approved`, `C2-REDESIGN: approved <date> report-sha256:<hex>`, `C2-OWNER <cli>: DIRECT …` | `docs/designs/reviews/heron-model-hub/gates.md` | none | `test -s docs/designs/reviews/heron-model-hub/gates.md` (each dependent unit greps its own line, for example `grep -q '^E4: merged [0-9a-f]\{7,\}' docs/designs/reviews/heron-model-hub/gates.md`) | judgment and prose: opus high |
| U.G0 | Invariant harness: replace the literal 624 with a total computed from the tables; add `fn sweep(table: &str, rows: &[Row], decide: &dyn Fn(&Row) -> Verdict, expect: &dyn Fn(&Row) -> Verdict) -> Vec<String>`; per-feature tables are inline `mod <feature>` blocks in the same file; one test proves the helper reports a weakened decider | `tests/security_invariants.rs` | none | `cargo test --locked --test security_invariants && bash eval/require-tests.sh --test security_invariants -- harness_total_is_computed sweep_reports_a_weakened_decider && ! grep -qE 'assert_eq!\([^;]*\b624\b' tests/security_invariants.rs` | feature, refactoring: sonnet high |
| U.G3 | `redact_secrets` covers JWT-shaped tokens (three base64url segments starting `eyJ`) and these key prefixes: `sk-ant-`, `sk-or-`, `sk-proj-`, `gsk_`, `xai-` (today: `sk-`, `AIza`, bearer). Mistral keys have no prefix and are covered only where they appear after `Bearer` or `Authorization`. C1.P2 adds a test that every registry prefix is in this list | `src/util.rs` | none | `bash eval/require-tests.sh --lib -- redacts_jwt_shaped_tokens redacts_every_listed_key_prefix redacts_secrets && cargo test --locked --lib util::` | feature, refactoring: sonnet high |
| U.R | Route classes: `OWNER_ONLY_ROUTES` and `ORDINARY_ROUTES` constants seeded from the glossary; `owner_only` helper that wraps a handler with the loopback-peer check (reusing `local_connector_admin`, `src/server.rs:2129`); source-scan tests HUB-3 (a) and (b) | `src/server.rs` | none | `cargo test --locked --lib server:: && bash eval/require-tests.sh --lib -- every_route_is_classified owner_only_handlers_have_one_caller && cargo clippy --locked --all-targets -- -D warnings` | feature, refactoring: sonnet high |
| U.HUB | HUB-2 sweep and HUB-3 (c), each with a weakened twin; re-run HUB-1 | `tests/security_invariants.rs` | U.G0, U.R, C1.P4, C3.B13, C6.H6 (HUB-2 sweeps `BotCall` and `Ghost`; `PluginHost` joins only when 7c is built) | `cargo test --locked --test security_invariants && cargo test --locked --lib llm:: && bash eval/require-tests.sh --test security_invariants -- new_surfaces_never_allow_tainted_mutation hub2_weakened_surface_turns_red owner_only_routes_refuse_remote_peers && bash eval/require-tests.sh --lib -- every_provider_call_is_metered only_the_pool_builds_clients` | feature, refactoring: sonnet high |
| U.DOC | Amendments, one dated note each linking here: `heron-v1-features.md:136` (GF4 exception) and `:149` (marketplace non-goal reversed); `heron-parity.md:32`, `:153`, `:494` and the kv shape; `heron-auto-router.md` (C1's model-ref and per-bot input text, and its stale `to_v4` at `:584`); `docs/connector-platform.md:22` (C5's remote-server note); `docs/engineering/SECURITY_THREAT_MODEL.md` (one section per child doc) | `docs/designs/**`, `docs/connector-platform.md`, `docs/engineering/SECURITY_THREAT_MODEL.md` | U.GATES `OWNER: approved` | `grep -q 'heron-model-hub' docs/designs/heron-v1-features.md && grep -q 'GF4 exception' docs/designs/heron-v1-features.md && grep -q 'heron-bots.md' docs/designs/heron-parity.md && grep -q 'heron-providers.md' docs/designs/heron-auto-router.md && grep -q 'heron-marketplaces-and-plugins.md' docs/connector-platform.md && grep -q '^## .*model hub' docs/engineering/SECURITY_THREAT_MODEL.md` | judgment and prose: opus high |
| U.RISK-X2 | Same, for borrowed CLI logins; only if any CLI is not NO-GO | `docs/ACCEPTED_RISKS.md` | C2.B3, owner sign-off | `cargo test --locked --lib risk_notice:: && grep -q 'borrowed' docs/ACCEPTED_RISKS.md` | judgment and prose: opus high |
| U.RISK-X3 | Same, for artifacts; only if C4 checks P4 or P5 fail | `docs/ACCEPTED_RISKS.md` | C4.A5 (its results file shows P4 or P5 failed), owner sign-off | `cargo test --locked --lib risk_notice:: && grep -q 'artifact' docs/ACCEPTED_RISKS.md` | judgment and prose: opus high |
| U.VERIFY | Full suite, lint, Swift over the round; writes its result file | `docs/designs/reviews/heron-model-hub/umbrella/verify/**` | C1.P11, C2.V (if C2 ran past B0d), C3.B20, C4.A9, C5.M13, C6.verify (or C6.verify-a until E3), U.HUB, U.DOC | `cargo test --locked && cargo clippy --locked --all-targets -- -D warnings && swift build --package-path macos/HeronMac && swift test --package-path macos/HeronMac` | judgment and prose: opus high |

The former umbrella unit G1 (provider keys vault-only on read) is folded into C1.P3, which owns the test `provider_key_never_read_from_secrets_json`. C5.M4 (MCP secrets in the Keychain) depends on C1.P3.

## Verification

- **Mutation testing** is not a gate in this round (owner, 2026-12-18). Each child doc's named tests and weakened twins are the check.
- **genesis audit** before trusting: the auto-router tier classifier (owned by that doc), TEAM's split-and-combine step (C3), and any future model-based Ghost ranker (C6's v1 ranker is pure rules and needs table tests, not genesis).
- **EVE** (installed plugin): a persona usability study of Settings > Model and the Agents screen after F1 and F5 land; `eve_evaluate_conversation` on a TEAM transcript. Advisory only.

## Alternatives Considered

- **One design doc for everything.** Rejected: three new attack surfaces (plugin code, artifacts, borrowed tokens) would share one approval with UI work.
- **TEAM as a fan-out over model ids.** Rejected: bare models have no ceiling or scope. TEAM specialists must be bots so each is bounded.
- **A new SQL `agents` table (`heron-parity.md` §1).** Rejected by the owner (round 2, Q3): extend kv `NamedAgent` with a separate `agent_profiles` entry, no schema step.
- **Ask, instead of falling back, when a tainted task-kind route would change provider (X4).** Rejected: background and summarise steps run without the owner watching, so the ask would park every tainted schedule.

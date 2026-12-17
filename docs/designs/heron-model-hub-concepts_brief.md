# Heron model hub: concepts brief

* **Author:** EGM Synthesizer (six-lens brainstorm swarm), for fernandogarzaaa
* **Date:** 2026-12-10
* **Input:** `docs/designs/heron-model-hub-hypothesis.md` (brainstorm hypothesis, not a design)
* **Lenses:** design critic, codebase details, zoom-out, comprehension, implementation readiness, structural
* **Status:** Brainstorm output. Feeds `egm_draft`. The owner decisions dated 2026-12-10 are treated as fixed; this brief names their risks and what they reach, and does not re-open them.

## Overview

The hypothesis asks whether Heron can become a hub for many models and many bots in about 20-30 small PRs, without weakening its security model. All six reviewers reached the same answer: the direction is sound and most of the parts already exist, but it is not one feature and it is not 20-30 PRs.

- **It is four programmes, not one.** (A) Providers: keys, adapters, CLI detection, borrowed logins, usage and rate limits. (B) Bots and calls: per-bot model and tools, bot calls, TEAM, per-bot MCP grants. (C) Extensions: marketplaces and plugins. (D) Surfaces: artifacts and Ghost. Only A and B share core types. C and D each carry a threat model as large as the rest combined.
- **Four core concepts plus one primitive carry everything.** Provider, model ref, bot (with its scope), and call. Grants, TEAM, artifacts and plugins are built from those, not new trust primitives.
- **Much is already built.** `Agent::delegate` already has a depth cap, shared taint and untrusted wrapping. CLI detection, the vault-only secret path, the connector catalog, a proactivity ladder and the metered `SwappableLlm` choke point all exist. Parity §1 and §4.3 already design per-agent tools and an artifact viewer.
- **Several security gaps exist today, before any hub feature.** The biggest: a delegation never passes `Policy::decide`; MCP servers inherit Heron's whole environment unsandboxed; the API key goes to whatever `base_url` is set; one loopback token is equivalent to the owner on every route.
- **Honest size:** about 40-60 work units across one umbrella and five or six child docs, counting the auto-router and parity units this round depends on. A realistic first slice (providers + bots-as-calls) is about 12-18 units.

## Analysis

Severity: **Blocker** = must be settled before a design doc can be approved. **Major** = must be addressed in the design. **Nit** = fix when convenient.

### 1. Scope, naming and doc split

**1.1 The 11 features are never listed, and the numbering contradicts itself. Blocker.** (zoom-out, comprehension)
The doc says "11 features" but never lists them. Routing is "feature 3" (line 62), bot creator "feature 5" (line 63), bot calls and TEAM "features 4 and 8" (line 86), yet decision 6's order makes bot creator 4, bot calls 5 and TEAM 6. "Safety gaps first" is not itemised. Artifacts, plugins, borrowed logins, usage tracking and per-agent MCP grants sit outside the order.
*Recommendation:* open the umbrella doc with a numbered feature table (number, name, owner-visible outcome, owning doc, depends on, owning session) and use only those numbers afterwards. List the safety gaps by name.

**1.2 One design for everything cannot get a real security review. Blocker.** (zoom-out, structural)
Three new attack surfaces (plugin code, artifacts, borrowed credentials) would be buried among routing and UI work, and one approval would cover very different risks.
*Recommendation:* the split in "Key Decisions" below. Each child doc gets its own approval, a "Threat model" section and a "Security invariants" table.

**1.3 Actor and delegation vocabulary is overloaded. Blocker.** (comprehension)
"Bot", "named agent", "agent profile", "lead model", "specialist model", "delegate child", "caller/callee" and Hermes's "agent" are used for the same thing with no mapping. "Bot call", "TEAM", `delegate`, "@mention" and "handoff" all describe one bot giving work to another, and the doc does not say whether they are one mechanism. Two teams would build TEAM differently: one as a fan-out over model ids, one as a lead bot calling bots.
*Recommendation:* one owner word (bot) and one code type (`NamedAgent` extended, or the parity profile). Define "call" once, then define TEAM, `delegate`, @mention and handoff in terms of it. TEAM specialists must be bots, not bare models, so a ceiling always applies.

**1.4 Other terms that need one-line definitions. Major.** (comprehension)
Ghost's two scales share the word "act" (ladder suggest/observe/act vs rank none/store/prepare/inject/act); "inject" and "proactive event" are undefined. Plugin vs skill vs connector vs MCP server vs toolset are not separated. "Private MCP" assumes a remote transport that does not exist yet and says nothing about trust. Artifact vs gallery scope is open, and whether "small apps" run JavaScript is the whole security question. Rules are written per "run" while taint is per session. "Approval path" and "policy gate" are not concrete.
*Recommendation:* a glossary in the umbrella doc. Define "private MCP server" as a source (not from a registry), with trust still an explicit owner toggle. Define "approval path" as a concrete list: `/api/approve`, `/api/approvals/{id}`, `/api/mode`, `/api/settings`, `/api/mcp/{name}/accept`, and every holder of `x-heron-token`. Define turn/step/run/session nesting and which one carries taint.

**1.5 No owner-visible behaviour is described. Major.** (comprehension)
Not one screen or interaction is described: where keys are entered, what a logged-out CLI looks like, how TEAM is invoked, whether the owner sees a bot call and can stop it, what a rate-limit cooldown looks like.
*Recommendation:* each child doc carries a short "owner sees / owner does / what goes wrong" entry per feature, including error states.

**1.6 The base docs have drifted from the code. Major.** (structural, zoom-out, design)
- `heron-parity.md` is Draft ("nothing is built"), plans an `agents` SQL table and an `src/agents/` module, but main stores `NamedAgent` as a JSON blob in kv (`src/agents.rs:11`), and the Mac app already has `AgentsView.swift`. Adding a model field to the kv struct now would make a third shape.
- `heron-auto-router.md:26` deletes `usage::route` and moves its rules into `src/router/`, so "extend `usage::route`" (hypothesis line 62) aims at a function that is planned to go. Its tier map is keyed by backend and assumes one provider; its rule 1 runs a delegate child on the parent's tier.
- Decision 4 reverses two parity lines the hypothesis does not list: line 153 (agents talking on their own is a non-goal) and line 494 (named-agent delegation deferred to P2). Parity line 32's claim that delegate output is "not marked untrusted" is stale (`src/agent.rs:1100` now wraps it).
*Recommendation:* amend parity (what is built, which shape the hub extends) and auto-router (model ref = provider + model, per-bot input to the router, rule 1 = callee uses its bot's model ref, else the parent's tier) before the bots and routing docs are written. Owner approval of parity Phase 1 and auto-router R1 are hard gates.

**1.7 The PR estimate is not credible. Major.** (zoom-out)
Auto-router alone is 9 units and parity P1 is 9 (A3 lists about 50 tests). Re-estimate per child doc.

**1.8 Small accuracy fixes in the hypothesis. Nit.** (codebase details)
`Config::api_key` is at `src/config.rs:721` (not 720); `probe_status` at `src/cli_llm.rs:769`; `usage::route` at `src/usage.rs:203-221`. Codex runs `exec`, not `-p`; Pi/fx/Kiro/Muse are labelled "(ACP agent)" in `display_name` but spawned with `-p`. "@Name" enters through `agents::route_chat` (`src/agents.rs:335`). All other cited facts checked out.

### 2. Smallest set of core concepts

**2.1 Four concepts plus one primitive. Major.** (design, zoom-out, codebase details)
- **Provider:** id, adapter kind, base_url with pinned host, key handle bound to that host (vault-only).
- **Model ref:** `provider:model`. Today `ChatRequest.model` (`src/llm.rs:65`) holds a model id with no provider; `model_pin` should become the same type so jobs and bots share one override path.
- **Bot:** the agent profile plus `model: Option<ModelRef>` and a scope. A grant (including a per-bot MCP grant) is a field of the scope, computed by a pure `effective_scope`, not a separate store. Per-bot MCP grants are a filtered view of the shared `ToolRegistry` set when the agent is built (`src/mcp.rs:212`, `src/agent.rs:312`), not a second registry.
- **Call:** the one way a bot runs another. It is today's `delegate` extended with a target bot.
- **Not core:** TEAM is a lead bot that makes calls. Artifact is a run output with a render policy. Plugin is a pinned bundle of skills, bot definitions, connector manifests and MCP server configs; its "code" is an MCP-style child process (see §4).

**2.2 Per-provider clients must stay behind the metering choke point. Major.** (codebase details)
`SwappableLlm::chat` (`src/llm.rs:466-495`) is the only place that applies the risk-notice gate, records usage and writes the model egress ledger. A per-provider `HttpLlm` built outside it silently skips all three. `Agent.llm` is already a per-agent field (`src/agent.rs:311`), so a per-bot provider is a field set at construction, wrapped in the same metered wrapper.

**2.3 Usage tracking needs columns, not a subsystem. Major.** (zoom-out, codebase details, readiness)
`SwappableLlm::chat` already computes the provider via `audit_identity()` and already writes egress rows whose `agent` and `session_id` are passed as empty strings (`src/llm.rs:491`). Add a provider column and run id to `usage`, fill the egress fields, keep the last `x-ratelimit-*` snapshot and a "limited until" time per provider in memory. Leave a rate-limit history table out until Self Evolution says what it reads. Add `record_usage_for(provider, run_id, ...)` and keep the old signature as a wrapper so Self Evolution's branch keeps building.

**2.4 One OpenAI-compatible adapter first. Major.** (zoom-out)
It covers eight providers; Anthropic models are reachable through OpenRouter or the Claude CLI, Gemini through its OpenAI layer. Record native Anthropic and Gemini adapters as a non-goal with the condition that brings them back (for example, a proven loss in prompt caching or tool format).

### 3. Taint flow through bot calls and TEAM

**3.1 A call never passes `Policy::decide`, so a cross-provider call is unclassified egress. Blocker.** (design, codebase details)
`execute_call` hands `delegate` off before tool lookup, `decide` and audit (`src/agent.rs:902-904`); it is reported as `Effect::LocalRead` (`:1079`) and writes no audit row. Today the child is `self.clone()` and uses the same model, so this is harmless. Once a callee bot has a model on another provider, the conversation goes to a new third party with no Effect, no audit row and no egress-ledger entry. The 624-row invariant table cannot see it.
*Recommendation:* every call goes through `Policy::decide`. A same-provider call keeps today's treatment. A cross-provider call is `Effect::NetworkEgress`, so in a tainted run it asks every time. State the cost plainly: a tainted TEAM run across several providers asks once per specialist. Do not add a "trusted processor" exception. The call tool's schema has no model, provider, base_url or key field; the callee's provider comes only from the owner's bot record. Audit each call with caller, callee, provider, taint at start and taint at end. No new `Effect` variant this round.

**3.2 Taint must flow both ways and survive a reload. Major.** (design, codebase details)
Today the child shares the parent's `Arc<AtomicBool>` (`src/agent.rs:1086`) and reuses the parent's session id, so the persisted `tainted:{session_id}` flag covers both. If a bot call gets its own visible session, the callee's taint lands only on the callee's id and the caller forgets it after a reload. A bot-to-bot handoff through `route_chat` opens a fresh session with taint cleared (`src/agents.rs:356`).
*Rule:* a run tree has one taint cell, shared in memory and persisted to every session id in the tree. Callee taint at start is at least the caller's; caller taint after return is at least the callee's. Mid-run calls never go through `route_chat`. A tainted callee's output is wrapped untrusted (already done).

**3.3 Conversation grants leak into the callee. Major.** (design)
Grants are keyed `grants:{session_id}` (`src/agent.rs:351, 403`), and the child reuses that id, so the caller's grants cover the callee's tools. The `web_search` grant survives taint (`:389-391`) through a check in `execute_call` outside `decide`.
*Rule:* the callee's scope is the intersection of the caller's and the callee bot's, and its mode is the stricter. Grants carry only for tools in that intersection. A cross-provider callee never inherits the `web_search` taint exception. "Always" is offered only in the default agent's turns.

**3.4 Depth is capped; fan-out and spend are not. Major.** (design, codebase details)
`max_delegate_depth` is 2 (`src/config.rs:357`) and steps halve per level, but nothing caps calls per run, `token_limit` is set only for background work, and the budget's "do not hand work to a sub-agent" is prompt text, not enforcement (`src/usage.rs:130-160`).
*Rule:* per root run, cap total calls (for example 8), cap tokens across the tree, and refuse cycles (A to B to A) using the stack of bot ids. Careful/Minimal budget removes the call tool from the schema. A call from a run the owner did not start (schedule, automation, proactive) charges the background budget and never fans out in parallel.

**3.5 TEAM parallelism is safe only for read-only specialists. Major.** (design)
`delegate` runs calls one at a time today. Parallel specialists would ask approvals at the same moment (already a known collision on the phone, `src/permissions.rs:115-116`) and share one taint flag.
*Rule:* parallel calls only when every specialist is capped at ReadOnly, so the lead is the only one that acts and asks. Otherwise calls run in order.

**3.6 The invariant harness mostly tests itself. Blocker.** (readiness, codebase details, design)
`tests/security_invariants.rs` defines its own `Surface`, `ceiling()` and `effective_mode` (lines 13-85); only `Policy::decide` is production code. Adding `Surface::BotCall` rows the same way pins nothing. The total is hard-coded at 624 (line 152), so every session adding a surface edits the same line.
*Recommendation:* one tiny first PR computes the total and moves new surfaces into per-feature tables. Every new invariant calls a production pure function (for example `agents::callee_mode`, `call_scope`, `effective_scope`) and has a "weakened twin turns the harness red" test. Proposed invariants:
1. `call_scope(caller, callee)` is never wider than the caller, swept over mode x taint x effect x same/cross provider.
2. A cross-provider call is an egress Effect and is never Allow when tainted.
3. Caller taint propagates to callee and back, in memory and after reload.
4. The call schema never contains model, provider, base_url or key fields.
5. Under taint, the only conversation-grant cover is `web_search`, and never for a cross-provider callee.
6. Depth, call-count and token caps produce a deny, not prompt text.
7. A provider key is sent only to its bound host.

### 4. Plugin code reach

**4.1 In-process plugin code cannot be kept out of the approval path. Blocker.** (design, codebase details)
Code in Heron's process can read `ServerState.token` (`src/server.rs:77`), which is one bearer secret for every route: `/api/approve`, `/api/mode` (including yolo), `/api/settings` (base_url and api_key), `/api/mcp/{name}/accept`, `/api/toolchain/trust`. Pending approval ids are on the event bus. It can also read every Keychain secret Heron can, including borrowed CLI credentials, and clear the session taint flag. No policy gate can constrain code running below it.
*Recommendation (does not re-open decision 5):* decision 5's own two constraints hold only if "runs inside Heron" means a Heron-supervised child process. Ask the owner to confirm that reading. Concretely: plugin code is a stdio JSON-RPC server reusing the `mcp.rs` client (tool-list SHA-256 pin, untrusted by default), run under the CLI seatbelt profile, with a cleared environment, no access to the token, the Keychain or `~/.heron`, and the Heron API ports denied (`server::bound_ports()`, as `tools/shell.rs:229-235` already does). Core, not the plugin, classifies effects; unknown tools ask. If plugins ever need an API, give them a separate scoped token that cannot reach the approval path. Declarative plugins reuse the Harness2 §7 manifest executor. A WASM host was considered and rejected for now as a second extension model with a large dependency.

**4.2 MCP servers already run unsandboxed with Heron's full environment. Blocker.** (codebase details, design)
`McpClient::connect` spawns with Heron's inherited environment plus `cfg.env`, with no `env_clear` and no seatbelt (`src/mcp.rs:41-43`). Every MCP server, and every future marketplace install, can read `HERON_API_KEY`, the `api_key_env` variable, and any provider key the owner exports. This is a gap today, not a future one.
*Recommendation:* in the safety-gaps phase, clear the environment for MCP children using the `CHILD_ENV_ALLOWED` pattern (`src/cli_llm.rs:1694-1725`), add the seatbelt, and pin the server binary or package by hash as well as its tool list. Pin it with an invariant test. This must land before any marketplace PR.

**4.3 Plugin code needs the desktop approval binding first. Major.** (structural, readiness)
Approvals are still `{id, decision}` (`src/server.rs:1044-1063`). Make "desktop approval binding merged" a hard gate on every plugin-code unit and on bot calls, not just an ordering preference.

**4.4 Plugin code is an accepted risk and must be recorded as one. Major.** (structural)
`heron-v1-features.md` GF4 says no feature may need a new `docs/ACCEPTED_RISKS.md` entry. Plugin code does, by the owner's own words. Add the entry and note GF4's exception in the same amendment that reverses line 149.

**4.5 Marketplace listings are outside content. Major.** (zoom-out, design)
v1 marketplace: fetch the official registry `GET /v0.1/servers` about hourly into a cache, show entries as read-only catalog cards (`source = mcp-registry`) using `src/connectors.rs`'s existing catalog. Install copies into today's stdio MCP config, so it goes through the existing pin, trust and taint path, and is a desktop-only privileged action. Listings are never sent to a model. Remote Streamable HTTP is `connector-platform.md` §3's job; depend on it.

### 5. Borrowed CLI credentials

**5.1 The purpose of the borrowed token is undefined. Blocker.** (comprehension, zoom-out)
Heron already runs the CLIs with their own logins. The token could be for (a) calling the provider's HTTP API directly with a subscription token (largest terms risk, needs a native adapter), (b) only checking "is it logged in", or (c) handing it to another process. These differ completely in risk and code.
*Recommendation:* state in one sentence what the token is for, which host it is sent to, and the owner benefit over running the CLI. If no concrete use survives, leave `Effect::Refused` as it is.

**5.2 Claude Code's login is a Keychain item, not a file. Major.** (codebase details)
The registry records Claude Code as `CredentialStore::MacosKeychain` (`src/cli_llm.rs:458`); only Codex is a home folder (`~/.codex`). Reading another app's Keychain item is a different mechanism with its own OS prompt. Two code statements must be amended alongside: "Heron never reads, copies, or prints a CLI token" (`src/cli_llm.rs:32-34`) and "Heron never reads its tokens" (`src/config.rs:106`), plus any tests enforcing them.

**5.3 Keep the Refused set unchanged. Major.** (codebase details, readiness)
Refused is built from `providers().config_dirs` for both tools (`ReadRoots::refused()`) and the sandbox profile (`refused_paths()`). The borrowed read must be a dedicated core function that opens one fixed, canonicalised path, never calls into `Policy`/`ReadRoots`, and is reachable from no tool and no HTTP route. The per-CLI switch is set only through a desktop route a tainted run cannot reach. Invariants: `ReadRoots::build` output is identical with the switch on; tools on `config_dirs` still get Refused; no tainted run can trigger the read; the token never appears in audit or transcript.

**5.4 Redaction does not cover OAuth tokens. Major.** (codebase details)
`redact_secrets` (`src/util.rs:44-76`) covers `sk-`, `AIza` and bearer tokens, not JWT-shaped OAuth tokens. `HttpLlm` errors already embed 400 characters of server body (`src/llm.rs:164`). Extend the patterns before any borrowed token or new provider key can reach error text.

**5.5 Provider-terms risk belongs with the owner. Major.** (structural, zoom-out)
Give borrowed logins its own small doc with a terms-risk section and a revoke path, one PR per CLI, and record it in `ACCEPTED_RISKS.md` if the owner treats it as an accepted risk.

### 6. Artifacts panel isolation

**6.1 Same-origin artifacts would hold the owner's token. Blocker.** (codebase details, design)
`auth` accepts a request when Origin equals `http://<Host>` (`src/server.rs:154-163`); the web UI receives the token in its launch URL (`:360`) and its CSP allows `connect-src 'self'` and inline scripts (`:284`). Model-written HTML from a tainted run served on the core's origin could approve its own actions and set the mode.
*Recommendation:* serve artifacts from an opaque origin: a WKWebView custom scheme or a sandboxed iframe without `allow-same-origin`. CSP `default-src 'none'`, no `connect-src`, no forms, no top-level navigation, no JS bridge, never the token. Links open outside the panel after confirmation. Each artifact carries its origin run and a tainted-origin label. Invariant: the artifact route is never served under the API's auth layer or origin.

**6.2 Phase 1 is already designed; "small apps" is phase 2. Major.** (zoom-out)
Parity §4.3 already designs deliverables in `~/Heron/Made/` shown in a WKWebView with JavaScript off and network blocked. Phase 1 = that viewer plus a gallery (a list of `Made/` entries per run). "Small apps" need JavaScript and get their own sandbox delta later.

**6.3 Panel security lives in Swift, out of reach of the Rust sweep. Major.** (structural)
Its invariants table mixes Rust rows (store, routes, taint label) and Swift test names checked the house way (`swift test list | grep`), plus a hand-run check recorded in the PR.

### 7. Providers and keys

**7.1 The API key goes to whatever `base_url` holds. Blocker.** (codebase details, design, readiness)
`HttpLlm::post` sends the bearer to the configured URL (`src/llm.rs:138-143`); `POST /api/settings` accepts any http(s) `base_url` and keeps the saved key (`src/server.rs:453-455, 509-514`). Any token holder can repoint the endpoint and capture the key.
*Recommendation:* each key is bound to its provider's host; a host mismatch refuses to send and shows a clear message. Migration: bind the stored legacy key to the host configured at first start after upgrade; loopback hosts bind by port.

**7.2 Keys can still be read from a file and overridden by env. Major.** (codebase details, readiness)
`Config::api_key` checks `HERON_API_KEY`, then `llm.api_key_env`, then `secret()`, which itself falls back to `secrets.json` (`src/config.rs:728-729, 860`). Write-side vault-only is not enough.
*Recommendation:* provider keys use `store_vault_only_secret` and `vault_only_secret_checked` (`src/config.rs:921, 960`) keyed by provider id, with no file fallback on read and env fallback bound to one provider only.

**7.3 `api_key_vars` is an allow list, not a strip list. Major.** (codebase details, readiness)
The CLI child environment starts from `env_clear()` plus `CHILD_ENV_ALLOWED`; `api_key_vars` (`src/cli_llm.rs:1616-1624`) adds keys only when `cli_allow_api_key` is on. Adding new provider vars there would pass more keys to children. Reword the open question: assert that no registry key var reaches a child unless allowed, and do not grow `api_key_vars` by default. (One reviewer suggested adding borrowed-token vars to it; this is rejected for the same reason.)

**7.4 CLI auto-detect is mostly built. Nit.** (zoom-out)
`providers()`, `resolve_binary`, `probe_status` and the desktop preset list exist. It is a UI PR that shows detected CLIs as provider entries.

### 8. Ghost

**8.1 Ghost "act" must be the existing takeover path. Major.** (design, zoom-out)
`act_on_suggestion(takeover=true)` already builds an Ask-mode policy with a parking approver and marks the session tainted (`src/app.rs:2330-2358`); under taint every change and egress asks. An Off/Suggest/Prepare/Takeover ladder already exists (`src/bin/desktop/setup.rs:49-67`).
*Rule:* the Ghost rung is a ceiling, never a grant. The ranker reads outside content, so its label is tainted; the rung used is the stricter of the owner's setting and the ranker's label. Invariant: for proactive or Ghost origin, no rung x effect gives Allow for anything that changes or sends out. Tell the owner plainly that "act" never changes anything without approval.

**8.2 The "store" rank can poison memory. Major.** (design)
Core-written observations go into the `Outside` prompt-trust class (`src/agent.rs:412-419`) and are unconfirmed until the owner confirms them.

**8.3 The ranker is a judge and needs genesis. Major.** (readiness)
The silence-first ranker, the auto-router tier classifier and TEAM's split-and-combine pick actions from model output. Each gets a pure, injectable function (so testteeth can mutate it) and a `genesis audit` before its scores are trusted.

**8.4 Ghost waits on the observation pipeline. Nit.** (structural)
Start it as a short policy doc with no Work units until Harness2 graph 1a merges.

### 9. Shared types and migrations

**9.1 One schema version number is shared with Self Evolution, and rollback is refused. Blocker.** (readiness)
`STEPS` is append-only (`src/store.rs:273`); two sessions each adding `to_v8` conflict, and an older build refuses a newer database (`:829`). The `usage` primary key `(day, model)` cannot be altered in SQLite, so adding provider means rebuilding the table.
*Recommendation:* one schema-only PR containing everything this round needs (provider, run id), with its version number reserved with Self Evolution and the auto-router (which also edits `usage.rs`) first. Old rows get provider `"unknown"`. Release notes say a downgrade needs `heron restore`.

**9.2 A downgrade silently erases new agent fields and loosens grants. Major.** (readiness)
`NamedAgent` is one JSON blob; an older build drops unknown fields when it saves (for example via `set_voice`), giving every MCP tool back to every agent. `agents::update` (`src/agents.rs:138-147`) rebuilds the struct and keeps only `rules` and `voice`, and the Swift `editAgent` sends only instructions, ceiling and voice, so editing instructions would reset a bot's model.
*Recommendation:* keep model and grants in a separate kv entry (for example `agent_profiles`) old builds never touch, every new field `#[serde(default)]`, `update` carries new fields over, and the design states the upgrade default (explicit grant of currently attached tools, or deny). Land field additions as their own PR rebased on #189 after it merges.

**9.3 Per-bot MCP grants are dead code until #189 merges. Major.** (readiness)
`apply_rules` and `effective_mode` have no callers. The grants PR is rebased on #189 and includes a test that runs a real agent turn and checks the tool list is filtered.

**9.4 Work-unit scopes cannot be one directory for wiring. Major.** (structural)
`src/` is flat: nearly every hub feature edits `llm.rs`, `config.rs`, `permissions.rs`, `server.rs` and `agent.rs`. Put each child's pure logic in a new module (`src/providers/`, `src/calls/`, `src/artifacts/`, `src/plugins/`, `src/ghost/`) with a narrow scope and `cargo test --lib <module>::` check, and give each child exactly one `src/**` wiring unit. The umbrella holds one serialization order for every wiring unit across docs and other sessions' PRs.

**9.5 Observability gaps. Nit.** (codebase details)
A delegated child's model events are dropped (`src/agent.rs:1092`) and route choices are emitted only at depth 0 (`:778`), so nobody can see which specialist used which provider. Forward child events tagged with the callee bot id and add a `runs::note` per call.

## Goals vs. Non-Goals

**Goals (this round)**
- Close today's gaps first: key bound to host, vault-only provider key read and write, MCP child env cleared and sandboxed, invariant harness calling production code, call routed through `Policy::decide`.
- Many providers through one OpenAI-compatible adapter, with host-bound vault-only keys and per-provider usage and cooldowns that Self Evolution can read.
- Bots with a model ref and an MCP grant scope, on the parity profile once its shape is settled.
- One call primitive for bot calls and TEAM, with two-way taint, intersected scope, and depth, count, token and cycle caps.
- Read-only cached MCP registry listing; installs go through the existing stdio MCP path.
- Artifacts phase 1: static, JavaScript-off viewer on an opaque origin, plus a gallery.
- Borrowed CLI login only if a concrete use is stated, one CLI per PR, behind an owner switch.
- Ghost as policy on the existing proactivity ladder, after the observation pipeline merges.

**Non-goals (this round)**
- Native Anthropic and Gemini adapters (until a concrete loss is shown).
- A second router beside the auto-router.
- In-process plugin code, a plugin ABI or a WASM host.
- Interactive "small app" artifacts with JavaScript (separate later delta).
- Remote Streamable HTTP MCP (owned by `connector-platform.md` §3).
- A rate-limit history table.
- New `Effect` variants.
- Parallel TEAM specialists that can change anything.
- Sending marketplace or registry text to a model.
- Re-using Nous Research OAuth client ids or branding; copying anything from EVE's AGPL `mirofish/`.

## Key Decisions & Staging for Next Steps

### Decisions the owner needs to make (product or architecture calls)

1. **Plugin process boundary.** Confirm that "plugins may ship code that runs inside Heron" means a Heron-supervised, sandboxed child process (stdio MCP-style) with no token, no Keychain and no `~/.heron`. Without this reading, decision 5's own constraints cannot hold.
2. **Borrowed login purpose.** What is the token used for, sent to which host, and is it worth the terms risk? Also confirm reading Claude Code's macOS Keychain item (not a file) is in scope.
3. **Which agent shape the hub extends.** Parity §1's SQL profile table, or the kv `NamedAgent` plus a separate `agent_profiles` entry. Then approve parity Phase 1 accordingly.
4. **Cross-provider calls in tainted runs ask every time.** Accept that a tainted multi-provider TEAM asks once per specialist.
5. **Upgrade default for per-bot MCP grants:** grant all currently attached tools at upgrade, or deny by default.
6. **Artifacts phase 1 is static only.** "Small apps" with scripts become a later delta.

### Doc split

| Doc | Covers | Gate |
|---|---|---|
| `heron-model-hub.md` (umbrella) | Numbered feature table, glossary, build order across docs and other sessions, shared-type ownership (`NamedAgent`, `usage`, invariant harness), invariant id prefixes (PRV, CRD, BOT, ART, PLG, GHO), list of amendments | none |
| C1 `heron-providers.md` | Host-bound vault-only keys, one OpenAI-compatible adapter, model ref, CLI detect UI, per-provider usage and cooldowns (stable interface for Self Evolution) | auto-router amended |
| C2 `heron-borrowed-cli-login.md` | Decision 7 only: per-CLI source, core-only reader, Refused set unchanged, redaction, terms risk, revoke | decision 2 above |
| C3 `heron-bots.md` | Bot model ref, per-bot MCP grants, the call primitive, TEAM as lead bot, taint and spend rules, per-bot routing input | #189 merged, parity amended and approved, approval binding merged before calls |
| C4 `heron-artifacts.md` | Delta on parity §4.3: opaque-origin viewer, gallery, Swift and Rust invariants | none beyond C3 run ids |
| C5 `heron-marketplaces-and-plugins.md` | Cached registry listing, install path, plugin child-process runtime (split into `heron-plugin-runtime.md` if its threat section passes a third of the doc), `ACCEPTED_RISKS.md` entry | MCP env/sandbox fix and approval binding merged |
| C6 `heron-ghost.md` | Policy delta on the existing proactivity ladder; no Work units yet | observation pipeline merged |

Amendments, each as a dated note linking back: `heron-v1-features.md:149` (marketplace non-goal reversed, GF4 exception), `heron-auto-router.md` (model ref, per-bot input, rule 1), `heron-parity.md` (lines 32, 153, 494; built vs planned; A1), `connector-platform.md` §3, `docs/engineering/SECURITY_THREAT_MODEL.md` (one H2 per child), `docs/ACCEPTED_RISKS.md`, and the two "Heron never reads CLI tokens" statements in code. Each child doc uses the house heading order with "Threat model" and "Security invariants" sections and ends with a Work units table and a read-only verify unit.

### Dependency order of small PRs

External gates: E1 = PR #189 (agent ceiling), E2 = desktop approval binding, E3 = observation pipeline.

| Step | PR | Depends on |
|---|---|---|
| 0 | Invariant harness: computed total, per-feature tables, rule that new rows call production code with a weakened twin | none |
| S1 | Vault-only provider key store and read (no file fallback) | none |
| S2 | Provider registry as pure data (id, adapter, host, env var names) | none |
| S3 | Key bound to host in `HttpLlm`, with legacy-key migration | S1, S2 |
| S4 | Sweep: no registry key var reaches a CLI child unless allowed | S2 |
| S5 | MCP child env cleared, seatbelt applied, binary pinned | none |
| S6 | Call routed through `Policy::decide`, audited; cross-provider = `NetworkEgress` | 0 |
| S7 | Redaction patterns extended to OAuth/JWT and new key prefixes | none |
| F1a | Usage schema step only (provider, run id), version reserved with Self Evolution and auto-router | auto-router R2 order agreed |
| F1b | Usage/egress filled at `SwappableLlm`; rate-limit snapshot and cooldown | F1a |
| F1c | Multiple provider entries in core and API, then Swift key screen | S1-S4 |
| F2a | CLI detect shown as provider entries (UI) | F1c |
| F2b | Borrowed login, one PR per CLI | S1, S7, owner decision 2 |
| F3 | Routing: per-bot model ref input inside the amended router | auto-router R1, F1c |
| F4a | Bot fields (model, grants) in a separate kv entry, `update` carries them | E1 |
| F4b | Per-bot MCP grants enforced, tested through a real turn | E1, F4a |
| F5 | Call to a named bot: two-way taint, intersected scope, caps, cycle guard | E2, S6, F4b, F1a |
| F6 | TEAM preset (lead bot), parallel only for ReadOnly specialists | F5 |
| F7a | Artifacts phase 1 viewer on opaque origin plus gallery | C4 approved |
| F8a | Cached registry listing as catalog cards; amend v1 non-goal | S5 |
| F8b | Install from registry (desktop-only) | F8a, E2 |
| F8c | Plugin child-process runtime | S5, E2, owner decision 1 |
| F9 | Ghost policy and ranker (genesis audited) | E3 |

### Verification

- **testteeth:** run `grade_tests(base_ref=main)` on every PR that touches `permissions.rs`, `agents.rs`, `agent.rs` (call path), `llm.rs` (host binding), `usage.rs` or `mcp.rs` (spawn). A surviving mutant in those files blocks merge.
- **genesis:** `genesis audit` the Ghost silence-first ranker, the auto-router tier classifier, and TEAM's split-and-combine step before trusting their outputs.
- **Swift:** artifacts isolation tests named `test_lowerCamel` so `swift test list | grep` checks match, plus a hand-run check recorded in the PR.

### Next step

Run `egm_draft` for the umbrella `heron-model-hub.md` first (feature table, glossary, order, ownership), with owner decisions 1-6 above answered. Then draft C1 and C3, which hold most of the value and the main taint rules.

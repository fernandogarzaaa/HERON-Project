# Heron model hub: anchored hypothesis for the brainstorm

* **Author:** fernandogarzaaa (drafted with Claude)
* **Date:** 2026-12-10
* **Status:** Brainstorm input. Not a design.

## The hypothesis

Heron 0.3.3 talks to one model provider at a time: one OpenAI-compatible HTTP endpoint (default OpenRouter) or one subscription CLI run in print mode. The owner wants Heron to become a hub for many models and many bots: bring-your-own keys for many providers, detected CLIs, a model per task or per bot, bots that call each other, a lead model that delegates to specialists, MCP and plugin marketplaces, artifacts, and a "Ghost" permission ladder for proactive work. The bet is that this can ship as about 20-30 small PRs, in the order below, without loosening Heron's security model.

## Security model that must not regress

- Only the owner is trusted. Outside content (web, mail, MCP output from an untrusted server, another bot's output that read outside content) taints the run.
- A tainted run can only ask or tighten, never loosen.
- Remote approvals are bound to approval id + action hash + surface + nonce + expiry. High-risk effects are approved at the desktop only.
- Secrets go to the macOS Keychain (`Config::secret`, service "Heron"), never into config files, logs, commits, or the model's context.
- Every feature that touches effects, surfaces or taint adds invariants to `tests/security_invariants.rs` (a table sweep over surface x mode x taint x effect, no network, no model).

## Owner decisions already made (2026-12-10)

1. **Ghost mode** = GHOST-Chimera's permission ladder: suggest -> observe -> act, plus a "stay quiet unless it matters" filter that ranks each proactive event as none / store / prepare / inject / act. It reuses the observation pipeline other sessions are designing (Agent Link, Self Evolution); it adds policy only. It is not stealth or hiding.
2. **TEAM** = a lead model splits the work among specialist models and returns one combined answer.
3. **Artifacts** = rendered HTML pages and small apps shown in a side panel, plus a gallery of everything a run produced.
4. **Bot calls** may be started by a bot mid-run, not only by an owner @mention. The callee inherits the caller's taint and never gets more permissions than the caller.
5. **Plugins may ship code** that runs inside Heron (the owner accepted this is the least safe option). Plugin code must stay out of the approval path and under the policy gate; the design must state what plugin code can reach. "Private" MCP servers mean the owner's own URLs and local servers.
6. **Order**: safety gaps first, then API keys -> CLI auto-detect -> routing -> bot creator -> bot calls -> TEAM -> marketplaces -> Ghost.
7. **Borrowed CLI logins**: Heron may read Codex's and Claude Code's credential files directly, as Hermes does. Today that is `Effect::Refused`. It must be an explicit owner-enabled exception per CLI, never reachable by a tool call or a tainted run, and the secret stays out of the model and logs.

## Work owned elsewhere (depend on it, do not build it)

- Applying a named agent's instructions, permission ceiling and rules to its runs: MERGED as 114ff635 (PR #189). The tool gate narrows the owner's policy by the conversation's agent on every call, delegates included; an agent's ask rule is once-only; `apply_rules` is removed; a named agent's run asks before `schedule_add` / `save_automation`. Build on it.
- Desktop approvals: live desktop approvals are already bound to one action (random one-time id, in memory, removed on answer, timeout). The real gap, another device holding the API token approving high-risk actions, is fixed in PR #190 (`local-sync/remote-approvals`): a non-local peer can allow once only what `telegram::remote_approvable` allows. Nothing to build here; new surfaces in this round must route remote approvals through the same check.
- The observation pipeline (screen, apps, heard speech as outside content): Agent Link / Self Evolution sessions.

## Work this round owns that others depend on

- Per-provider token and rate-limit tracking. Today `src/usage.rs` has only per-day, per-model totals (table `usage(day, model, prompt, completion, calls)`), no provider column, no per-run figure, no rate-limit window; `HttpLlm` retries 429 but parses no `x-ratelimit-*`; CLI `ErrorClass::Limit` has no cooldown. The Self Evolution session will consume this layer.
- Per-agent MCP tool grants (today every attached MCP tool is global to every run).

## Facts from the code (main @ 28fa551b)

- One `Llm` per app (`SwappableLlm`, `src/llm.rs:446`); `HttpLlm` is the only HTTP client (OpenAI chat completions). `LlmConfig` at `src/config.rs:88-137`. API key: `Config::api_key` (`src/config.rs:720`) -> Keychain via `secret("api_key")`.
- Model per step: `model_pin` (schedules only) else `usage::route` fast/main (`src/usage.rs:178-221`). A Haiku/Sonnet/Opus per-turn router is designed in `docs/designs/heron-auto-router.md` (In Review), not built.
- CLIs: data table `cli_llm::providers()` (`src/cli_llm.rs:456-475`, 16 rows incl. Pi, fx, Kiro, Muse, Goose, Custom). Detection `resolve_binary` (`:516`), `probe_status` (`:766`). Not ACP: all run in `-p` print mode, sandboxed, no auto-approve flags.
- Named agents: `NamedAgent{id, name, call_names, instructions, mode_ceiling, rules, voice}` (`src/agents.rs:19-30`), no model/tools fields. `@Name` routes only at message start (`agents::address`, `:235`).
- MCP: stdio only, protocol 2024-11-05 (`src/mcp.rs`); tool-list SHA-256 pin per server; `mcp.trusted` decides whether output taints.
- Skills: `~/.heron/skills`, `name.md` or `name/SKILL.md`, `declared_tools` not granted (`src/skills.rs`). Hermes import produces proposals (`src/hermes.rs`).
- Taint: per-session `AtomicBool` (`src/agent.rs:236`). Effects: 13 variants (`src/permissions.rs:19-54`). Phone may approve only low-risk untainted effects (`src/telegram.rs:509-519`).
- Swift talks to Rust over a loopback HTTP API with a token (`macos/HeronMac/Sources/HeronCore/CoreClient.swift`, `src/server.rs`).
- A skills/plugins marketplace was a v1 non-goal (`docs/designs/heron-v1-features.md:149`).

## Outside sources

- Hermes Desktop (`NousResearch/hermes-agent/apps/desktop`): MIT (Copyright 2025 Nous Research); must not reuse Nous's OAuth client IDs or branding. Has providers with API modes (chat completions / responses / Anthropic messages), keys scoped per agent, per-task auxiliary models, agents with SOUL.md + model + skills + toolsets + MCP, @agent handoff, group chats, artifact gallery, plugin catalog pinned to commit SHAs. Its desktop plugins run unsandboxed; its secrets live in a plain-text `.env`.
- Official MCP Registry `registry.modelcontextprotocol.io`, `GET /v0.1/servers` (frozen API since 2025-10-24), data CC0, preview service; aggregators should cache about hourly. Smithery hosting shut down 2026-10-31.
- Provider APIs: one OpenAI-compatible adapter covers OpenAI, Groq, Mistral, xAI, DeepSeek, OpenRouter, LM Studio, Ollama. Anthropic (Messages API) and Gemini need their own adapters or Gemini's OpenAI layer.
- GHOST-Chimera (MIT, Python): ladder in `ghostchimera/chimera_pilot/policy.py`, silence-first ranking in `ghostchimera/stealth/stealth_policy.py`. Ideas only.
- EVE---MIRO: root MIT but `mirofish/` is AGPL-3.0 (never copy). EVE's persona UX eval and MCP conformance checks are usable through the installed EVE plugin.

## Existing designs this round extends or amends

- `docs/designs/heron-auto-router.md` (In Review): per-turn Haiku/Sonnet/Opus tiers. Its Alternative E rejects a second router beside `usage::route`. Feature 3 (routing per task type or bot) must extend that one routing function, not add a second.
- `docs/designs/heron-parity.md` §1 (Draft, not approved): agent profile table with `tools {groups, tools, skills, mcp}`, `mode_ceiling`, `rules`, `memory_scope`, `surfaces`; `effective_scope` as a pure function; tool enforcement at three points; `delegate` child keeps the parent's scope and its output is untrusted; "Always" offered only in the default agent's turns; import of agents is P3 with imported text as outside content. The bot creator (feature 5) and per-agent MCP grants should build on this, adding a model field, rather than redesign it.
- `docs/connector-platform.md` §3: remote Streamable HTTP MCP is listed as "next" runtime adapter, with protocol negotiation, OAuth discovery and allowlisted endpoints.
- `docs/designs/heron-harness2.md` (Approved 2026-11-22): self-written connectors as manifests and the observation pipeline. Graph 1a is unmerged.
- `docs/designs/heron-v1-features.md:149` lists "a skills or plugins marketplace" as a non-goal; this round reverses that and must amend the line.

## Facts checked by hand (2026-12-10)

- `Config::store_api_key` calls `store_secret` (`src/config.rs:1059`), which falls back to `~/.heron/secrets.json` (mode 0600) when the Keychain write fails. New provider keys must use the vault-only path (`store_vault_only_secret`, `src/config.rs:920+`) so a key never lands in a file.
- Every CLI registry entry's `config_dirs` is a Refused read location for tools (`src/permissions.rs:1056-1130`). Borrowing a CLI login means core code (not a tool) reads one named credential file, and that read must not open the Refused location to tools.

## Open questions for the brainstorm

- Is 11 features in one design doc one feature or several? Where should the doc split?
- What is the smallest set of new core concepts (provider registry, model ref, bot, grant, call, artifact, plugin) that carries all 11 features?
- How does taint flow through bot calls and TEAM delegation, and what new invariants pin it?
- What can plugin code reach, and how is it kept out of the approval path?
- How is a borrowed CLI credential kept out of the model, logs and tainted runs? What is the borrowed token used for, and what is the provider-terms risk?
- Artifacts panel: model-written HTML from a possibly tainted run is an exfiltration and clickjacking surface. What does the panel allow (network, loopback API token, links, forms, any bridge to effects)?
- Plugin code: the `x-heron-token` reaches `/api/approve`. Does "out of the approval path" mean plugin code never holds that token? What process, sandbox and API does plugin code get?
- Delegation is egress: a bot call or a TEAM hand-off to another provider sends the conversation to a new third party. How does taint flow back from callee to caller, which grants must not transfer, and what caps depth and spend?
- Ghost "act": observed content is outside content. Can the act rung ever do more than a tainted run may do?
- Registry and marketplace listings are outside content. Are they ever fed to a model?
- Provider keys: is each key bound to its provider's host, so a changed `base_url` can't send the key elsewhere? Are new key env var names added to the CLI strip list (`cli_llm.rs` `api_key_vars`)?
- Is TEAM just a lead bot using the bot-call mechanism, so features 4 and 8 share one concept?
- Shared types other sessions also change: `NamedAgent`, the `usage` table, the `Surface` enum in `tests/security_invariants.rs`. How is the work split to avoid clashes?

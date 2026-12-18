# Heron providers: keys, CLI detection, model routing and usage tracking (C1)

* **Author:** fernandogarzaaa (drafted with Claude)
* **Date:** 2026-12-10
* **Status:** Draft, revised after Goldfish review (`reviews/heron-model-hub/providers/goldfish_review_report.md`), refreshed 2026-12-18 (revision 2). Nothing here is built.
* **Read at:** `main` = `d6ce86d0` (v0.4.1). Line numbers were refreshed to that commit where the cited line still exists; a few that could not be matched keep their `28fa551b` numbers.
* **Revision 2 (2026-12-18):**
  * **Per-agent model** (audit Item 1) is this doc's registry and model refs (P1-P7) plus C3's bot creator (F5, `heron-bots.md` B8-B10) and bot calls (F6, B11-B15). No separate design. [heron-0.4.2-small-features.md](heron-0.4.2-small-features.md) F08 built a single-provider slice ahead of this doc (`NamedAgent.model`, a bare model on the default provider, chosen by `Agent::turn_pin`; in `integration/0.4.2`, not `main`); P2, P5 and P7 keep it as a pin source until C3.B8 moves it into `BotProfile.model`.
  * **Schema number.** `to_vN` is taken on `main` (suggestion cards, #224); `STEPS` holds 11 steps. Agent Link Phase 2 takes step 12 and 0.4.2 F00 step 13, so P1's step is assigned by the coordinator (`to_vN`, gate line `STEPS: vN reserved for C1.P1`).
  * **Already on `main`:** #236 added API-key models for OpenAI and Anthropic in Settings › Model (Mac `APIKeyModelStore`, a `src/server.rs` route). It still stores the one legacy key; P3's migration must read what #236 saves. Audit D1 suspects OpenAI chats fail because the core always sends `max_tokens` (`src/llm.rs:146-155`); PT-1 (P0) checks it per row.
  * **Install buttons** for missing CLIs are 0.4.2 F05, built on `feat/install-buttons` (not merged): `CliSpec.install_hint` is replaced by `install: InstallMethod` (`src/install.rs`). P6 rebases onto it.
  * Mutation testing is no longer a gate (owner, 2026-12-18); it is removed from every check.
* **Umbrella:** [`heron-model-hub.md`](heron-model-hub.md). Features F1 (provider keys), F2 (CLI auto-detect), F4 (model routing). Also the per-provider usage and rate-limit layer (umbrella Goals) and HUB-1 (umbrella Hub invariants), both owned here. Consumers: Self Evolution and C3.
* **Invariant prefix:** PRV.

## Overview

Heron 0.4.1 holds one model client. `SwappableLlm` (`src/llm.rs:446`) wraps it. Its `chat` method (`src/llm.rs:466-495`) is the only place that applies the risk-notice gate, records usage and writes the model egress row. The one HTTP key is `secret("api_key")`. It is read through a path that falls back to `~/.heron/secrets.json` (`src/config.rs:919-925`), and it is sent as a bearer token to whatever `base_url` holds (`src/llm.rs:138-143`).

This doc adds five things:

1. **A provider registry, held as data**, in a new module `src/providers/`. CLI rows are read from the existing `cli_llm::providers()` (`src/cli_llm.rs:456-475`), not copied.
2. **One vault-only key per provider.** The key is stored together with the host it is bound to. Every place that sends a key goes through one gate, which checks the host. The legacy single-key path is retired.
3. **A provider pool inside the metered wrapper.** Every call, for chat and embeddings and for HTTP and CLI providers, still passes through `SwappableLlm`. A grep guard fails if anything else builds a client.
4. **The provider is chosen by code, never by parsing a model string.** Routing code sets the provider in a task-local call route. `ChatRequest.model` always carries a bare model name. A job pin such as `groq:x` therefore cannot select Groq.
5. **Per-provider usage and rate-limit state**, read through `usage::provider_summary`, plus the two functions Self Evolution needs: `providers::held_for` and `providers::select_provider`.

Routing (F4) builds no router. It adds inputs to the one auto-router (`heron-auto-router.md`), and this doc gives the amended structs.

## External references

These ids are defined elsewhere. The rest of this doc uses them as listed here.

| Id | Meaning | Where |
|---|---|---|
| U.G0, U.G3, U.R, U.GATES, U.HUB, U.DOC | Umbrella units: invariant harness; redaction prefixes; route classes (`server::OWNER_ONLY_ROUTES`, `server::owner_only`); gate ledger `docs/designs/reviews/heron-model-hub/gates.md`; hub invariants; doc amendments | `heron-model-hub.md`, Work units |
| HUB-1, HUB-3 | Every model request is metered; owner-only routes | umbrella, Hub invariants |
| X4, X5 | A tainted task-kind route falls back to the run's own provider; owner routes are loopback-peer only, and any process holding the token can still act as the owner | umbrella, Owner choices |
| E6 | The Usage `/credits` call sends the key only to `https://openrouter.ai` (commit 9cd4eddb) | umbrella, Work owned elsewhere |
| AR, AR R1, AR R2, gate G, AR rule n | The auto-router doc, its units, its eval gate, and its §2 rules | `heron-auto-router.md` |
| SE | The Self Evolution design; its `select_provider` / `held_for` contract | `heron-self-evolution.md` §7 |
| C3.B8, C3.B12 | Bots: `BotProfile.model`, and the bots wiring unit | `heron-bots.md` |
| PT-1 | This doc's prototype check of each provider row | §Prototype checks |
| genesis, EVE, skein | Evaluator auditor; persona study; task runner | owner's toolchain |

## Definitions

These are terms beyond the umbrella glossary.

* **Keyed provider:** a registry row whose adapter is `openai_compat`. Heron calls it over HTTP with a key the owner saved. Loopback rows need no key.
* **CLI provider:** a row from `cli_llm::providers()`. The CLI uses its own login, and Heron never holds that key.
* **Bound key:** a vault entry `provider_key:{id}` holding `{base, key}`.
  * `base` is `scheme://host[:port]` for registry rows.
  * For the Custom row, `base` is `scheme://host[:port]/path-prefix`.

  The entry is written only by the owner-only key routes. Its `Debug` output prints `BoundKey { base, key: "[redacted]" }`. It has no `Serialize`.
* **Key gate:** `providers::key_allowed(base, url)`, the one pure function that decides whether a key may go to a URL. Every outgoing request that carries a key is built by `providers::authorized`, which calls the gate.
* **Provider pool:** the map from provider id to client, held privately by `SwappableLlm`.
* **Call route:** the task-local `llm::CALL_ROUTE`, holding `{ provider: Option<ProviderId>, session_id, bot_id, task: TaskKind }` for the model call in flight. **Only code sets `provider`**, from owner-set sources (routing decision, bot profile, `[models]`). When it is `None`, the call goes to the default provider. The run id comes from the existing task-local `agent::RUN` (`src/agent.rs:74-76`, `current_run()` at `:83`).
* **Task kind:** `chat`, `background`, `summarise` or `code`. It is defined once, in `src/providers/task.rs`.
* **Rate book:** in-memory state per provider: the last rate-limit snapshot and a "limited until" time. It is lost on restart. A **rate sink** is a rate book plus a provider id, handed to each pool member.
* **Run provider:** the provider a run's first chat step used. X4 keeps a tainted run on it.
* **Job pin and session pin:**
  * The **job pin** is `Agent.model_pin` (`src/agent.rs:355`), a job's model string from `JobOpts.model` (`src/job_opts.rs:19-20`). It is always a bare model on the default provider.
  * The **agent model** is `NamedAgent.model` (small-features F08a, until C3.B8 moves it), a bare model on the default provider. `Agent::turn_pin` picks the job pin first, then the agent model, then the default model; routing keeps that order.
  * The **session pin** is the auto-router's planned `sessions.model_pin`, a tier chosen by the owner (`heron-auto-router.md:259`).

## The Problem

* **One provider.** `build_with_store` builds exactly one client: HTTP, CLI, demo or cassette (`src/llm.rs:520-553`).
* **The key follows `base_url`.** `HttpLlm::post` attaches the bearer token to any URL (`src/llm.rs:138-143`). `POST /api/settings` accepts any http(s) `base_url` and keeps the saved key (`src/server.rs:599-607`). E6 fixes only the `/credits` call.
* **The key comes from a file or an unrelated environment variable.** `Config::api_key` reads `HERON_API_KEY`, then `llm.api_key_env`, then `secret("api_key")` (`src/config.rs:785-794`). `secret` falls back to `secrets.json` (`:919-925`). `POST /api/settings {api_key}` writes through `store_secret`, which falls back to the same file (`src/server.rs:541-543`, `src/config.rs:1123-1125`).
* **Usage has no provider and no run.** The table is `usage(day, model, …, PRIMARY KEY(day, model))` (`src/store.rs:702`).
  * Egress rows are written with an empty `agent` and `session_id` (`src/llm.rs:491`), and only for `http:` identities (`:489`).
  * Loopback hosts are skipped (`src/store.rs:1949`).
  * CLI calls write no egress row.
  * `SwappableLlm::embed` writes neither a usage row nor an egress row (`src/llm.rs:496-502`), although embeddings send memory text off the machine.
* **Rate limits are forgotten.** `HttpLlm` honours `retry-after` for one request (`src/llm.rs:162`). A CLI limit is detected in two places, the opencode error class (`src/cli_llm.rs:2548`) and the prose phrases (`:2553-2554`), and neither sets a cooldown.
* **A tool call can choose a model.** The `save_automation` schema lists only `name`, `when` and `steps` (`src/tools/personal.rs:546`). `automation_from` still calls `JobOpts::from_args` (`:263`), which reads `model` from the raw arguments (`src/job_opts.rs:48-54`). That value reaches `ChatRequest.model` unchanged (`src/app.rs:1724-1728`, `src/agent.rs:837-841`).
* **`heron doctor` calls the model unmetered** (`src/main.rs:811-812`).
* **Settings › Model shows only CLI rows and a free-text model field** (`macos/HeronMac/Sources/HeronUI/Views/SettingsView.swift:177-230`, `:233-258`).

## Goals

* **PG1 (F1).** Eleven keyed rows in Settings › Model: OpenAI, Anthropic, Google Gemini, OpenRouter, Groq, Mistral, xAI, DeepSeek, Ollama, LM Studio and one Custom endpoint. Each row shows "key saved (…a1b2) / works / limited until 14:05", with Save, Test and Remove buttons.
* **PG2.** A provider key is read and written only through the vault. It is sent only to its bound base. It never appears in `config.toml`, the egress or audit tables, error text shown to the owner or the model (and so a transcript), or `Debug` output.
* **PG3 (F2).** Installed CLIs appear in the same tab with their state. Detection runs no binary that is not installed.
* **PG4 (F4).** A model ref per task kind and per bot, passed as input to the one auto-router. When a run is tainted, X4 holds.
* **PG5.** Per-provider token, call and rate-limit state behind `usage::provider_summary`. `held_for` and `select_provider` follow SE's contract, except where X4 overrides it (OQ5).
* **PG6.** Every model request, for chat and embeddings, on HTTP and CLI providers and in `heron doctor`, goes through `SwappableLlm` (HUB-1).

## Non-Goals

* Native Anthropic Messages and Gemini adapters (umbrella Non-Goals). They come back if PT-1 or later use shows a measured loss through the compatibility layers, either in prompt caching or in tool-call format.
* An ACP client. Pi, fx, Kiro and Muse are labelled "(ACP agent)" but run in print mode (`src/cli_llm.rs:468-471`), and they stay that way. A real ACP client is a future doc.
* A second router. Switch-then-tell for attended chat is SE's feature (SE14). It calls `select_provider`, which is built here.
* A rate-limit history table.
* Borrowed CLI logins (C2). Per-bot model storage (C3 owns `BotProfile`).
* Provider-qualified job pins. Several Custom endpoints (one Custom row this round). A per-row provider env var for every registry row (OQ3).
* Keyed providers on Linux. The vault-only store refuses there (`src/config.rs:985-989`), so Linux keeps today's single legacy key.
* Slint (legacy desktop) changes. Its settings form keeps posting `api_key`, and after migration it gets the refusal message (§3).

## Open Questions

* **OQ1. Anthropic keys.** *Recommended:* the Anthropic row calls Anthropic's own OpenAI-compatible endpoint on `api.anthropic.com` (to be verified, PT-1), tagged experimental.
  * An Anthropic key works only on that host. The umbrella Non-Goals already record this.
  * If PT-1 fails, the row is hidden, and the owner uses OpenRouter or the Claude CLI.
* **OQ3. Environment keys.** *Recommended:*
  * `HERON_API_KEY` is honoured only together with `HERON_API_KEY_PROVIDER=<registry id>`, and it is bound to that registry row's fixed base. Custom is excluded, because the owner can change its base.
  * There is no per-row env var (`OPENAI_API_KEY`, …). That would be a second key source, invisible in the tab.
  * Where both exist, an env key wins over the vault key for its row, as env wins today (`src/config.rs:793`). The tab says "from environment".
  * `HERON_API_KEY` alone, after migration, is ignored, and `heron doctor` says so.
* **OQ4. Legacy key on an unknown host.** *Recommended:* a legacy key whose `base_url` host is not a registry host is **not migrated**. The owner pastes it once into the Custom row. A token holder may have repointed `base_url` before the upgrade, and no desktop confirmation is stronger than the token (X5), so a "confirm host" step would protect nothing.
* **OQ5. Switching a tainted session.** SE §7 says `select_provider` switches "any session, tainted or not". Umbrella X4 says a tainted run's task-kind route stays on the run's provider. *Recommended:* X4 governs `select_provider` too. For a tainted session it returns only the run provider, or "wait". The umbrella must reconcile SE (Umbrella fixes).
* **OQ6. Owner task refs versus `routing = "off"` and the budget.** *Recommended:*
  * `[models] background` and `summarise` apply regardless of `routing = "off"` and the budget level. They are explicit owner settings, and those tasks already run on the quick tier.
  * `[models] code` applies only through AR rule 4, so rule 3 (budget Minimal or Spent) still wins over it.
  * A bot's model behaves like a session pin.

OQ2 (schema step number) is now a gate line, `STEPS: vN reserved for C1.P1` in U.GATES, with N assigned by the coordinator after Agent Link P2 (12) and 0.4.2 F00 (13).

## Critical User Journeys

### CUJ 1: Add a Groq key
* **Owner sees:** Settings › Model, "Providers with a key". The Groq row says "No key".
* **Owner does:** pastes the key into the secure field and clicks Save. The field clears, and the row shows "Key saved (…9fQ2)". The owner clicks Test.
* **What happens:**
  * Saving writes `provider_key:groq = {base: "https://api.groq.com", key}` with `store_vault_only_secret`, and kv `provider_key_meta:groq = {last4, base, saved_at}`. The key gets a prefix check: Groq keys start with `gsk_`; a mismatch warns but still saves.
  * The pool drops its cached Groq client (`invalidate`).
  * Test calls an endpoint that requires a key (`GET /models` for Groq; for OpenRouter, `GET /key` (v), because its `/models` is public). The row shows "Works".
* **What goes wrong:**
  * 401 or 403: "Groq refused this key."
  * 429: "Works, but limited until 14:05."
  * A network error: "Couldn't reach api.groq.com."
  * A 3xx answer: "Groq redirected; Heron does not follow redirects with a key."
  * A locked Keychain: "Couldn't read the Keychain. Unlock it and try again." A vault read error is never treated as "no key".
  * A request from a non-loopback peer: 403.

### CUJ 2: A provider rate-limits Heron
* **Owner sees:** in the chat, "OpenRouter is limiting requests; trying again in 20 s" (today's retry). Afterwards the row shows "Limited until 14:05".
* **What happens:**
  * The headers go into the rate book, and `limited_until` is clamped to at most one hour ahead.
  * Owner-typed chat is never re-routed by this doc.
  * Background work whose ref is on a limited provider asks `select_provider` for the next provider in `[models] fallback_providers` that is neither held nor limited. A tainted run can only stay on its run provider (X4, OQ5). If no provider qualifies, the job **waits** and is recorded as held: "Waiting: Groq is limited until 14:05".
* **What goes wrong:** headers in an unknown format give no snapshot. Only `retry-after` counts.

### CUJ 3: Upgrade with a legacy key
* **Owner sees:** "Your saved key is now the OpenRouter key and is sent only to openrouter.ai."
* **What happens:** on the first start, and only if the kv marker `provider_keys_migrated` is absent, migration runs once (§3) and then sets the marker. Later starts read no secret for migration.
* **What goes wrong:**
  * Unknown host (OQ4): "Paste your key into the Custom row; Heron no longer sends one key to any address."
  * Verify failure: the legacy item stays, the notice says so, and the marker is still set, so nothing retries silently. The owner pastes the key.
  * Linux: no migration; today's path stays.

### CUJ 4: A CLI is installed
* **Owner sees:** "Gemini CLI: installed, version 0.9.1, untested version". CLIs that are not installed are folded under "More CLIs (not installed)". ACP-labelled rows say "Runs in print mode (no ACP session)".
* **What happens:** a fast pass resolves each registry binary on PATH and in the usual folders without running it. The probe (`src/cli_llm.rs:769`) then runs only for installed CLIs.

### CUJ 5: Cheap background model
* **Owner does:** Settings › Model › Routing (shown only once routing is wired: AR R2 or C1.P10W). Sets Background to `groq:llama-4-scout` (illustrative).
* **What happens:** proactive suggestions, ambient insights, automation `ask` steps and mail/document digestion run on that ref. The model line shows "Groq llama-4-scout: set for background work".
* **What goes wrong:**
  * In a tainted run that started on OpenRouter, the step stays on OpenRouter (X4), with the reason "kept on OpenRouter: this run read outside content".
  * Without a Groq key, the step is held with "Background model needs a Groq key". It never moves silently to a provider the owner did not list.
  * A ref to a subscription CLI is held for unattended work unless `allow_unattended_subscription` is on (`held_for`).

### CUJ 6: Self Evolution reads the summary (system journey)
* SE calls `usage::provider_summary(&store, &rates, today)` and gets, per provider: tokens and calls today and this month, `limited_until`, the last snapshot (with limits), and limit hits today. After a restart, the rate fields are `None` or 0.

## Technical Plan

### 1. Registry (`src/providers/registry.rs`)

`ProviderDef` holds `id`, `display_name`, `adapter` (`OpenAiCompat`), `base`, `env_var: None` (OQ3), `key_prefixes`, `test_path`, `models_path`, `needs_key`, `experimental`. Entries marked **(v)** are verified in PT-1, and the PT-1 artifact is a P2 dependency.

| id | display name | base | key prefix | test path | models path |
|---|---|---|---|---|---|
| `openai` | OpenAI | `https://api.openai.com/v1` | `sk-` | `/models` | `/models` |
| `anthropic` | Anthropic (experimental) | `https://api.anthropic.com/v1` (v) | `sk-ant-` | `/models` (v) | `/models` (v) |
| `gemini` | Google Gemini | `https://generativelanguage.googleapis.com/v1beta/openai` (v) | `AIza` | `/models` (v) | `/models` (v) |
| `openrouter` | OpenRouter | `https://openrouter.ai/api/v1` | `sk-or-` | `/key` (v) | `/models` |
| `groq` | Groq | `https://api.groq.com/openai/v1` (v) | `gsk_` | `/models` | `/models` |
| `mistral` | Mistral | `https://api.mistral.ai/v1` (v) | none | `/models` | `/models` |
| `xai` | xAI | `https://api.x.ai/v1` (v) | `xai-` | `/models` | `/models` |
| `deepseek` | DeepSeek | `https://api.deepseek.com/v1` (v) | `sk-` | `/models` (v) | `/models` (v) |
| `ollama` | Ollama (this Mac) | `http://localhost:11434/v1` | none | `/models` | `/models` |
| `lmstudio` | LM Studio (this Mac) | `http://localhost:1234/v1` | none | `/models` | `/models` |
| `custom` | Custom endpoint | owner-typed at the desktop, kept only in the vault entry | none | `/models` | `/models` |

* **What `openai_compat` means.** It is exactly what `HttpLlm` sends today: a bearer key and `POST {base}/chat/completions` with `stream`, `stream_options.include_usage` and `max_tokens` (`src/llm.rs:145-158`), plus `POST {base}/embeddings` (`:427`). A row that rejects `stream_options` gets `no_stream_usage`, and the meter uses today's estimate (`src/llm.rs:473-484`).
* **CLI rows** come from `providers::all_rows()`, which appends one `CliRow` per `cli_llm::providers()` entry. `gemini-cli` (`:467`) and `goose-cli` (`:472`) already exist.
* **Custom.** The base is a URL with no userinfo and https unless loopback. It is stored inside the vault entry, so `config.toml` and `POST /api/settings` cannot change it.
* **Loopback** means the host `localhost`, `127.0.0.1` or `::1`, the same set as `is_loopback_host` (`src/store.rs:869-872`) minus the unspecified addresses. Loopback keys are bound by port.
* `lib.rs` gets `pub mod providers;` in P2 (umbrella Work units preamble).

### 2. Model refs and the call route

* **`ModelRef { provider: ProviderId, model: String }`** is serialised as the text `provider:model`. This is the form C3 stores in kv `agent_profiles` and `[models]` stores in config. `ModelRef::parse(text, known)` splits at the first `:` only when the prefix is a known provider id, so OpenRouter's `deepseek/deepseek-r1:free` and Ollama's `llama3:8b` are refused as refs. Owner pickers store refs from the model list, so typing is rare.
* **`ChatRequest.model` keeps `Option<String>` and always holds a bare model.** The pool never parses it.
  * Literal `ChatRequest { … }` sites name every field: `src/agent.rs:848`, `:912`, `:1254`; `src/app.rs:2210`, `:2336`, `:2644`; `src/sources.rs:706`; `src/memory.rs:568`; `src/main.rs:812`.
  * A new field would therefore touch every one of them, even though the struct derives `Default`.
* **The provider is chosen by `CALL_ROUTE.provider`.** `llm::with_route(route, fut)` sets it, and so does `SwappableLlm::routed(ref) -> Result<Arc<dyn Llm>>`. `routed` returns a thin metered handle that sets the route and the bare model on each call, and fails with "needs a key" when the provider has no client. **This is the C3-facing API** (C3.B12): a bot call uses `pool.routed(bot_ref)`, and every call through it still passes `SwappableLlm::chat`.
* **Why this closes the job-pin hole (B2).** A stored pin `groq:x` becomes `ChatRequest.model = "groq:x"` with `CALL_ROUTE.provider = None`. It goes to the default provider as a model id and fails there. Test: `stored_pin_with_provider_prefix_never_selects_provider`. No writer of a stored workflow (tool, import, older build) can choose a provider, because no code path turns model text into a provider.

### 3. Keys, and retiring the legacy path (`src/config.rs`)

* **Storage.** Vault entry `provider_key:{id}` = `{base, key}`.
  * It is written with `store_vault_only_secret` (`src/config.rs:985`) and read with `vault_only_secret_checked` (`:1024`).
  * There is no file fallback. This was umbrella G1, now this doc's P3; test `provider_key_never_read_from_secrets_json`.
  * PUT always replaces base and key together. The Custom row's PUT requires both `base` and `key`.
* **Metadata.** kv `provider_key_meta:{id}` = `{last4, base, saved_at}`, a display copy written at save time. Sends never read it.
  * The tab, the key-presence checks (below) and `GET /api/provider-keys` read only this, so opening Settings or taking background work reads no Keychain item.
  * If a send finds the vault entry missing, it deletes the metadata, and the row says "No key".
* **Read.** `Config::provider_key(id, env: &dyn Fn(&str) -> Option<String>) -> Result<Option<BoundKey>>`.
  * Order: an env key bound by `HERON_API_KEY_PROVIDER` (OQ3) for that registry id, then the vault entry.
  * The env getter is injected, so tests never see the machine's real variables.
* **Legacy readers after migration.** `Config::api_key()` keeps its signature for existing callers. Once `[llm] default_provider` is set, it returns `provider_key(default_provider)?.key` and no longer reads `secret("api_key")` or `llm.api_key_env`. The presence-only callers move to `App::key_present(id)`, which reads kv metadata:

  | Caller | Today | After P7 |
  |---|---|---|
  | `src/llm.rs:135` (`HttpLlm::key`) | `cfg.api_key()` | pool members hold their `BoundKey`; `from_config` is `pub(crate)` and reads `provider_key(default)` |
  | `src/llm.rs:667` (`model_credential`) | presence | `key_present(default)` passed in |
  | `src/server.rs:2434` (credits) | value | `provider_key("openrouter")` through `authorized` |
  | `src/server.rs:2932` (`has_model`) | presence | `key_present(default)` |
  | `src/app.rs:1660` (`blocks_unattended_model`) | presence | `held_for` (below), from kv metadata; `taking_background_work_does_not_read_a_secret` (`src/app.rs:4117`) stays green |
  | `src/main.rs:464` (doctor hint) | presence | `provider_key(default)` (doctor may read the Keychain) |
  | `src/server.rs:480-486` (`key_source`) | env and Keychain probe | `"saved"`, `"environment"` or `"none"` from metadata and the env getter |
* **Writers.**
  * After migration, `POST /api/settings` refuses `api_key` with 400: "Save keys under Settings › Model › Providers."
  * The web UI's settings form (`assets/index.html:1086`) stops sending `api_key` and gets a key field that calls `PUT /api/provider-keys/{default}` (unit P14).
  * Slint keeps posting it and shows the 400 message (Non-Goals).
* **Migration** (`Config::migrate_legacy_key`, called once by `App` at start, under `Config::lock_file`):
  1. If kv `provider_keys_migrated` exists, return at once and read no secret.
  2. If the vault is unavailable (Linux), set the marker and return. The legacy path stays.
  3. Read `secret("api_key")`. If it is empty, set the marker and return.
  4. Take the host from `base_url` **as saved in the file**, not from `HERON_BASE_URL` (`src/config.rs:642`). A registry https host maps to its row; `localhost:11434` maps to `ollama` and `:1298` to `lmstudio`. Any other host, including `demo`: no migration (OQ4). Set the marker, show the CUJ 3 notice, and stop.
  5. If `provider_key:{row}` already exists, **never overwrite it**. Skip to step 7.
  6. Write the vault entry, read it back and compare. On mismatch, leave everything else, set the marker and notify.
  7. Write `[llm] default_provider = row`, unless `[llm] provider` names a CLI. Migration never changes a CLI default.
  8. Remove the legacy vault item and any `secrets.json` copy (`clear_legacy_secret`), then set the marker.

  Every step is idempotent, so a crash between steps leaves a state that the next start (marker still absent) completes. A legacy key written after the marker is never bound (test `legacy_key_written_after_migration_is_not_bound`).
* **Config keys.**
  * `[llm] default_provider`: empty means "derive" — `[llm] provider` if it names a CLI, else the registry row whose host matches `base_url`, else the legacy path.
  * `[models] chat, background, summarise, code`: refs, default empty.
  * `[models] fallback_providers`: an ordered list of provider ids, default empty.
  * `[llm] model`, `fast_model` and `fallback_models` stay the default provider's **bare** models. `[llm] base_url` is used only before migration or when the default is not a registry row.

### 4. The key gate (`src/providers/key_gate.rs`)

* **`key_allowed(base: &Base, url: &Url) -> bool`** is true only when all of these hold:
  * scheme, host (ASCII-lowercased; a trailing dot refused; IDNA via `url`'s punycode, compared as ASCII) and effective port are all equal;
  * the URL has no userinfo;
  * for Custom, the URL path starts with the bound path prefix.

  A non-loopback base must be https.
* **`authorized(base, url, key) -> Result<RequestBuilder>`** is the only function that attaches a provider key. It uses a client built with:
  * `redirect::Policy::none()`: any 3xx is an error, and the key never reaches a redirect target;
  * `.no_proxy()` for loopback bases, so a cleartext key never goes to `HTTP_PROXY`. Remote https bases may use a system proxy, because the CONNECT tunnel keeps TLS end to end.
* **Send sites:**
  1. `HttpLlm` chat;
  2. `HttpLlm` embeddings;
  3. the `/credits` call (`src/server.rs:2073-2076`, already host-checked by E6, now through `authorized`);
  4. Test;
  5. Model list.

  Sites 3-5 write an egress row with surface `provider_admin`.
* **A source guard enforces the single path.** `providers::tests::only_key_gate_attaches_keys` scans `src/**/*.rs` for `bearer_auth(` and for setting an `AUTHORIZATION` header, outside `src/providers/key_gate.rs`, the existing OAuth call (`src/oauth.rs:532`) and `#[cfg(test)]` modules. It fails on any other hit.
* **Error text** from these sites passes through `providers::scrub(text, key)` (exact-value removal) and then `util::redact_secrets` (`src/util.rs:66`, extended by U.G3). This covers Mistral, which has no prefix. `BoundKey`'s `Debug` redacts the key.

### 5. Provider pool inside the metered wrapper (`src/llm.rs`)

```
SwappableLlm(RwLock<Pool>, OnceLock<Store>)
Pool { default: ProviderId, rates: Arc<RateBook>,
       members: BTreeMap<ProviderId, OnceCell<Arc<dyn Llm>>>, builder: PoolBuilder }

SwappableLlm::chat(req):            // req.model is a bare model, always
  risk_notice::check
  route = CALL_ROUTE (or default route); pid = route.provider or pool.default
  inner = pool.member(pid)?          // built lazily; error (never the default) if pid has no member
  resp  = inner.chat(req)
  estimate tokens if none reported
  run = agent::current_run().run_id or ""
  store.record_usage_for(day, pid, resp.model, run, prompt, completion)
  egress::record(host = egress_host(pid, inner), agent = route.bot_id, session_id = route.session_id, ...)

SwappableLlm::embed(texts):          // default provider's embedding model
  risk_notice::check; inner = pool.member(default)
  out = inner.embed(texts)
  record_usage_for(day, default, embedding_model, run, rough_tokens(texts), 0) + egress row
```

* **The builder is the only constructor.**
  * `PoolBuilder::member(pid)` builds an `HttpLlm::for_provider(def, bound_key, sink)` for a keyed row, or a `CliLlm::for_id(cfg, id, sink)` for a CLI row.
  * When `HERON_CASSETTE` is set, every member is wrapped in `Cassette`. Replay mode builds one replay member for every pid, so replay makes no network call for any provider.
  * `HttpLlm::from_config`, `CliLlm::from_config` and `build_with_store` become `pub(crate)` and are called only from `src/llm.rs` and from tests.
  * Grep guard `llm::tests::only_the_pool_builds_clients`: outside `src/llm.rs` and `#[cfg(test)]` modules, no file names `HttpLlm::`, `CliLlm::from_config`, `CliLlm::for_id` or `build_with_store(`.
* **Fallback never changes provider.** A non-default `HttpLlm` member gets an empty `fallback_models` list, so a Groq failure never retries with OpenRouter ids (`src/llm.rs:120-121`, `:385-388`). Test `fallback_never_changes_provider`.
* **Rebuilds keep the pool (B4).**
  * `App` builds with `SwappableLlm::with_pool(PoolBuilder::from_config(cfg, store, rates))`.
  * The settings save (`src/app.rs:899`, `:915`) and `reload_llm` (`:1253-1255`) call `swap_pool(...)`, which rebuilds from the new config: same rate book, every keyed row with a vault entry, and the CLI rows the config names.
  * `swap(inner)` and `new(inner)` stay for tests and `sources.rs:947`, as a one-member pool whose id is `inner.audit_identity().0`.
  * `invalidate(pid)` drops one cached member. The key routes call it, so Replace and Remove take effect at once.
* **Identity and egress per member.**
  * `audit_identity()` returns the identity of the member for `CALL_ROUTE.provider`, or the default's. Audit rows at `src/agent.rs:875-876` then name the provider that answered.
  * The egress host is the member's host. For a CLI member it is `cli:<id>`: the pool adds the prefix to `CliLlm::audit_identity`'s bare id (`src/cli_llm.rs:2339-2342`).
  * Loopback members write a usage row but no egress row, because `record_egress` drops loopback hosts by design (`src/store.rs:1949`). HUB-1's test accepts "usage row, and an egress row unless loopback".
* **Doctor.** `heron doctor` gets its client from `llm::doctor_pool(cfg, store)`. It opens (or creates) the store, as `heron serve` would.
  * If the risk notice is not accepted, it prints "model call skipped: accept the risk notice in the app first".
  * The call is metered.
  * Doctor uses the default provider's bound key, so after migration it does not get the 401 the legacy key would cause.
* **Call route.** P7 sets `with_route` around the agent's step loop and the background sites (§9). A call with no route uses the default provider with task `background`. The task is stored in the egress row's surface (`model:<task>`). Usage rows do not split by task.
* **Rate capture.** `HttpLlm::chat_once` already reads `retry-after` on failure (`src/llm.rs:162`). It now hands every response's headers (success, 429 and 5xx) to its `RateSink` (§6). `ChatResponse` is unchanged.

### 6. Usage, rate state, and the Self Evolution interface

* **Schema (P1, `to_vN`, number reserved in U.GATES).** The table is rebuilt in the migration transaction:
  ```
  CREATE TABLE usage_new(day TEXT NOT NULL, provider TEXT NOT NULL DEFAULT 'unknown',
     model TEXT NOT NULL, run_id TEXT NOT NULL DEFAULT '', prompt INTEGER NOT NULL DEFAULT 0,
     completion INTEGER NOT NULL DEFAULT 0, calls INTEGER NOT NULL DEFAULT 0,
     PRIMARY KEY(day, provider, model, run_id));
  INSERT INTO usage_new(day, model, prompt, completion, calls) SELECT day, model, prompt, completion, calls FROM usage;
  DROP TABLE usage; ALTER TABLE usage_new RENAME TO usage;
  ```
  P1 also:
  * changes `record_usage`'s `ON CONFLICT(day, model)` (`src/store.rs:2518`);
  * re-pins `the_schema_cannot_change_without_a_new_version` (`src/store.rs:3009-3014`, today `(7, "b017f4a4575c523d")`) to version 8 and the new fingerprint.

  Release notes say a downgrade needs `heron restore`, and that writes made after the upgrade are lost (`src/store.rs:964-971`).
* **Store API.**
  * `record_usage_for(day, provider, model, run_id, prompt, completion)` is new.
  * `record_usage(day, model, prompt, completion)` (`src/store.rs:2515`) stays as a wrapper with provider `unknown` and run `''`.
  * `usage_per_day` and `usage_per_model` keep their results.
  * `usage_per_provider(since)` is new.
* **Rate state (`src/providers/rates.rs`, P2).**
  * **`RateSnapshot`** holds `limit_requests`, `remaining_requests`, `limit_tokens`, `remaining_tokens`, `reset_requests_at` and `reset_tokens_at`. All are `Option`, and every time is in Unix seconds.
  * **`parse(headers, now)`** reads three forms:
    * OpenAI-style `x-ratelimit-{limit,remaining,reset}-{requests,tokens}`, where reset is a duration such as `6m0s`, `1.5s` or `20ms`;
    * OpenRouter-style `X-RateLimit-{Limit,Remaining,Reset}`, where Reset is epoch milliseconds, divided by 1000;
    * `retry-after` in seconds or as an HTTP date.

    Per-provider header names are confirmed in PT-1. An unknown format gives `None`.
  * **`RateBook::observe(pid, snapshot, status, now)`:**
    * `limited_until` = max(retry-after, the reset whose remaining count is 0), clamped to `now + 3600`. It is set only on 429, or when a remaining count is 0.
    * A later 2xx whose snapshot shows nothing exhausted clears it.
    * `hits_today` counts 429s and CLI limits per local day.
  * **`RateSink { book, pid }`** has `observe(...)` and `limited_for(secs)`. CLI members call `sink.limited_for(900)` on **both** limit branches (`src/cli_llm.rs:2548` and `:2553-2554`).
* **Stable read interface (`src/usage.rs`, P5):**
  ```
  pub fn provider_summary(store: &Store, rates: &RateBook, today: NaiveDate) -> Result<Vec<ProviderSummary>>
  #[derive(Serialize)] pub struct ProviderSummary {
      provider: String, tokens_today: u64, tokens_month: u64, calls_today: u64, calls_month: u64,
      limited_until: Option<i64>, last_snapshot: Option<RateSnapshot>, limit_hits_today: u32 }
  ```
  * "Month" is the local calendar month, as `usage::Budget` counts it.
  * The order is `tokens_month` descending, then provider id.
  * After a restart the rate fields are `None` or 0.
  * Fields may be added but never renamed.
  * `GET /api/usage` gains `providers` in P7 (`get_usage`), because `usage::report` has no rate book.
* **`providers::held_for(cfg, pid, attended, key_present) -> Option<HoldReason>` (P2, pure).** It merges today's two holds:
  * `App::model_held` (`src/app.rs:1632-1636`): an unattended run on a subscription CLI;
  * `blocks_unattended_model` (`src/app.rs:1642-1660`): a remote HTTP provider with no key.

  It is evaluated for the target provider, not for `[llm] provider`. `App::model_held` and `blocks_unattended_model` become wrappers over it (P7).
* **`providers::select_provider(want, order, tainted, run_provider, held, limited, now) -> Selection` (P2, pure).** It returns `Use(pid)`, `Wait { until }` or `Hold(reason)`:
  * Candidates are `want`, then `[models] fallback_providers` in order.
  * Candidates that are held or limited are skipped.
  * If `tainted`, the only candidate is `run_provider` (X4, OQ5).
  * An unattended CLI run never falls through to HTTP (SE §7).

  The routing rule in §9 and SE's switch-then-tell (SE14) both call it.

### 7. Tool-originated models (PRV-5)

* `JobOpts::from_args` (the tool path) refuses any text whose prefix before `:` is a known provider id: "A job's model can't name a provider; choose providers in Settings." This is an owner-facing error. The structural guarantee is §2: no code path turns a pin into a provider.
* `apply_pin` (`src/job_opts.rs:110-118`) keeps writing `cfg.llm.model`, which is the default provider's model list (`src/llm.rs:120-121`), so a pin can never reach another provider's member.
* No tool schema gains `provider`, `base_url`, `api_key`, `key` or `endpoint` (PRV-6).

### 8. CLI detection (F2, `src/cli_llm.rs`)

* `detect_installed(cfg) -> Vec<(&'static str, PathBuf)>` calls `resolve_binary(spec.binary, override_for_provider(...))` for every spec (`src/cli_llm.rs:516`, `:770`), so the command override is respected. It runs nothing.
* `GET /api/providers` (`src/server.rs:1489-1516`) adds `detected` and `print_mode_only`, and probes only detected specs. A missing binary already returns early (`src/cli_llm.rs:779-799`), so this mostly reorders the list.
* `CliLlm::for_id(cfg, id, sink)` follows `for_probe` (`:1659-1673`): the `cli_command`, `cli_model` and `cli_config_dir` overrides apply only to the configured provider, and any other CLI runs with defaults.
* `pub fn key_vars_passed(id, allow) -> Vec<&'static str>` is pulled out of `child_env_from` (`:1721-1722`). `api_key_vars` (`:1616-1624`) does not grow.
  * The CLI child env reads only Heron's process env (`:1695`), never the vault.
  * The shell tool's `env_allowed` (`src/tools/shell.rs:306`) refuses every key variable named in `api_key_vars` and `HERON_API_KEY_PROVIDER`, as well as `HERON_*` and `api_key_env` (PRV-3).

### 9. Routing (F4): amendment to the auto-router

**Call sites tagged with a task kind (P7 sets the route, AR R2 sets the ref):**

| Task kind | Call sites |
|---|---|
| `chat` | the agent's turn steps (`src/agent.rs:848`, `:912`) |
| `summarise` | compaction (`:1170`), memory extraction (`:1195` → `src/memory.rs:568`) |
| `background` | ambient insights (`src/app.rs:2210`), suggestions (`:2336`), automation `ask` (`:2644`), mail and document digestion (`src/sources.rs:706`) |
| `code` | a chat turn that AR rule 4 sends deep with the reason "asks to change code" |

**Amended AR structs** (the text that U.DOC applies to `heron-auto-router.md` §1-§2):

```
Inputs  { ..AR fields.., job_pin: Option<String>, bot_model: Option<ModelRef>, task: TaskKind,
          task_refs: TaskRefs, tainted: bool, run_provider: Option<ProviderId>,
          select: &dyn Fn(&ModelRef) -> Selection }      // wraps providers::select_provider
Decision { tier: Tier, model: Option<ModelRef>, reason: Cow<'static, str>, may_escalate: bool, wait: Option<i64> }
```

* `Decision.model = Some(ref)` overrides `TierMap::model(tier)`. R2 turns it into `CALL_ROUTE.provider = ref.provider` and `ChatRequest.model = ref.model`.
* Tier cells stay **bare** models of the default provider (`[llm]` keys). Refs live only in `[models]` and bot profiles.

**Precedence (first match wins).** It is inserted around AR rules 1-6:

* **1.** Session pin, or delegate inheritance. AR rule 1 is unchanged.
* **1a.** Job pin. `model: None`: the pin is already the bare request model.
* **1b.** Bot model (OQ6: like a pin). Reason: "set for <bot>".
* **1c.** `task` is `background` or `summarise` with a ref set. This applies regardless of AR rules 2-3 (OQ6).
* **2-3.** AR rules 2 and 3.
* **4.** AR rule 4. When its reason is "asks to change code" and `code` is set, `model = code ref`.
* **5-6.** AR rules 5 and 6.

Every rule that yields a ref then applies `select`:
* `Use(p)` keeps or replaces the ref's provider. A replacement has the reason "Groq is limited until 14:05; using Mistral".
* `Wait` sets `Decision.wait`.
* `Hold` holds the job.

If `tainted` and the ref's provider is not `run_provider`, the decision falls back to the run provider's tier map (X4), with the reason "kept on <run provider>: this run read outside content".

**Further amendment text:**
* AR's Non-Goal "Routing between providers" (`heron-auto-router.md:77`) is reversed for owner-set refs.
* `Budget`'s `deep_left` sums today's rows whose `(provider, model)` is the deep tier's `(default provider, deep model)` (AR §4.3).
* AR's schema step (`:584`, "`to_v4`") becomes "the step reserved after C1's `to_vN` in U.GATES".
* **R2 depends on C1.P1, C1.P4, C1.P7 and C1.P10.**

**Fallback.** If U.GATES says `AR: rejected` or `AR: gate failed` (then R2 is never built, `heron-auto-router.md:24`, `:362`), C1.P10 is replaced by P10F and P10W (table rows below):
* `usage::route` (`src/usage.rs:203-221`) takes the same `Inputs` minus tiers and escalation;
* P10W does the same call-site wiring R2 would have done.

### 10. Routes and Swift

All new routes go into `server::OWNER_ONLY_ROUTES` and are wrapped with `server::owner_only` (U.R), which refuses a non-loopback peer. Under X5, any same-user local process holding `x-heron-token` can still call them, as the owner can. This is unchanged from 0.3.3 for `/api/settings`. These routes add the reach "replace or remove a provider key".

| Route | Body | Answer |
|---|---|---|
| `GET /api/provider-keys` | none | `[{id, name, kind: "key", has_key, last4, base, source: "saved"\|"environment"\|"none", local, experimental, limited_until}]` from metadata and the rate book. No Keychain read, and never the key |
| `PUT /api/provider-keys/{id}` | `{key}`, and for `custom` also `{base}` (both required) | `{id, saved: true, last4, prefix_warning}`. Audit `credential.store`, with no key or body. Calls `invalidate` |
| `DELETE /api/provider-keys/{id}` | none | `{id, saved: false}` (`delete_vault_only_secret`). Calls `invalidate` |
| `POST /api/provider-keys/{id}/test` | none | `{ok, status, message}`, mapped as in CUJ 1 and scrubbed |
| `GET /api/provider-keys/{id}/models` | none | `{models: [{id, ref}]}`, cached in memory for 10 min, keyed by provider and `saved_at` |
| `GET /api/models` | none | `{chat, background, summarise, code, fallback_providers}` (ordinary route: read-only) |
| `POST /api/models` | same shape | the saved values. Refuses unknown providers and refs that fail `ModelRef::parse` |

**Swift** (`ModelTab`, `SettingsView.swift:177`):
* A **Providers** group: one row per keyed provider, with a `SecureField` that is cleared after Save and never filled from the API, Save, Test, Remove, "Limited until HH:MM", and "from environment". The Custom row adds a URL field.
* The **CLI** group lists detected rows first and folds the rest.
* A **Routing** group with four pickers and a fallback list. It is hidden until `GET /api/models` answers with `routing_wired: true`, which P10 (or P10W) sets.
* New: `ProviderKeyStatus`, `ModelsSetting`. `ProviderStatus` (`Models.swift:635`) gains `detected` and `printModeOnly`, both defaulting to `false` when absent.

## Threat model

| Actor | Wants | Path today | Defence here | What remains |
|---|---|---|---|---|
| Same-user local process holding `x-heron-token` | capture or substitute a key | `POST /api/settings {base_url, api_key}` (`src/server.rs:541-607`) | base stored in the vault entry; `authorized` on every send; `/api/settings` refuses `api_key` after migration; key routes owner-only; migration never overwrites and never rebinds | X5: it can PUT its own key on a row (owner's prompts go to its account) or DELETE keys. It cannot learn a stored key through Heron, because no route returns one |
| Tainted run | send the conversation to another provider | `model` in `save_automation` args | provider set only by code (§2); `from_args` refuses prefixes; X4 keeps tainted task routes on the run provider | an owner-named provider for untainted background work receives untainted text, by the owner's choice |
| Hostile provider server | read the key back via logs; send Heron elsewhere; DoS background work | error bodies quoted (`src/llm.rs:164`); redirects followed | scrub plus patterns; no redirects; `limited_until` clamped to 1 h and never blocking owner turns | a false "limited" for up to 1 h delays background work only |
| Network observer | read a loopback key | env `HTTP_PROXY` | `.no_proxy()` for loopback; https elsewhere | DNS for remote names (pinning is by name, not by certificate) |
| CLI child, shell tool | read key vars | env | allow-listed CLI env; shell refuses every key var (PRV-3) | keys the owner passes on purpose via `cli_allow_api_key` |
| Eval node with real keys | make live calls in replay | cassette only on the default provider | every member wrapped; replay makes no network call | none known |
| Older build | misread `usage` | none | the newer-database refusal (`src/store.rs:964-971`) | a downgrade loses writes made after the upgrade |
| Snapshot of the disk | find an old `secrets.json` key | the file fallback | migration deletes the copy | APFS and Time Machine snapshots may keep it. The upgrade notice tells the owner to rotate keys that were ever stored in a file |

## Security invariants

PRV rows in `tests/security_invariants.rs` sit in a `mod providers` table (U.G0). PRV-4, 7, 8 and 9 are lib tests because they need private state; the table notes this. Every sweep has a weakened twin.

| Id | Invariant | Production function it calls | Test name |
|---|---|---|---|
| PRV-1 | A key goes only to its bound base. Swept over every registry row × {same URL, other host, http/https, other port, userinfo `https://api.groq.com@evil`, trailing dot, IDN look-alike, Custom path outside the prefix} | `providers::key_allowed` | `provider_key_only_to_bound_host`; twin `weakened_key_gate_turns_harness_red` |
| PRV-1b | Only `key_gate.rs` (plus `oauth.rs:532`) attaches an `Authorization` header; no key crosses a 3xx | source scan; `providers::authorized` | `only_key_gate_attaches_keys`, `key_not_sent_across_redirect` (lib, `providers::`); twin `weakened_redirect_policy_turns_red` |
| PRV-2 | A key value never appears in a saved `config.toml`, an egress or audit row, scrubbed error text, or `Debug` of `BoundKey`. The `tests/` row uses a fixed fake key and no vault | `Config::save` (`src/config.rs:1133`), `Store::record_egress`, `Store::audit`, `providers::scrub`, `BoundKey`'s `Debug` | `provider_key_never_leaves_the_vault`; twin `weakened_scrub_turns_harness_red` |
| PRV-3 | No registry key var reaches a CLI child unless allowed; the union of `api_key_vars` equals today's set; the shell tool refuses every key var | `cli_llm::key_vars_passed`, `cli_llm::api_key_vars`, `tools::shell::env_allowed` (made `pub`) | `no_provider_key_var_reaches_cli_child`, `shell_never_sees_registry_key_vars`; twin `weakened_key_vars_turn_harness_red` |
| PRV-4 (HUB-1) | Every chat and embed request, on HTTP, CLI and loopback members, leaves a usage row, and an egress row unless loopback; nothing outside the pool builds a client | `SwappableLlm::chat`, `SwappableLlm::embed`; source scan | `every_provider_call_is_metered`, `only_the_pool_builds_clients` (lib, `llm::`); twin `weakened_meter_turns_red` |
| PRV-5 | A model ref from a tool call or a stored pin never selects a provider | `job_opts::JobOpts::from_args`; `SwappableLlm::chat` with `CALL_ROUTE.provider = None` | `tool_model_ref_never_selects_provider` (sweep); `stored_pin_with_provider_prefix_never_selects_provider` (lib, `llm::`); twin `weakened_tool_ref_parse_turns_harness_red` |
| PRV-6 | No built-in tool schema has `provider`, `base_url`, `api_key`, `key` or `endpoint` at any depth | `tools::ToolRegistry::builtin` | `tool_schemas_have_no_provider_fields`; twin `weakened_schema_sweep_turns_harness_red` |
| PRV-7 | Every new route is in `OWNER_ONLY_ROUTES` (except `GET /api/models`) and refuses a non-loopback peer | `server::OWNER_ONLY_ROUTES`, `server::owner_only` | `provider_key_routes_are_owner_only` (lib, `server::`) |
| PRV-8 | A provider with no member is an error, never the default | `SwappableLlm::chat` | `unknown_provider_route_is_an_error_not_default` (lib, `llm::`) |
| PRV-9 | X4: for every task kind × tainted × (ref provider ≠ run provider), the router's provider is the run provider; `select_provider` never returns another provider for a tainted run | `providers::select_provider`; `router::decide` (P10) | `tainted_selection_stays_on_run_provider` (sweep, `tests/`); `tainted_task_route_stays_on_run_provider` (lib, `router::`); twin `weakened_taint_fallback_turns_red` |

Mechanism tests named for the threat model: `limited_until_is_clamped_to_one_hour`, `owner_chat_never_rerouted_when_limited`, `second_start_reads_no_secret`, `migration_removes_legacy_copies`, `detect_installed_runs_nothing`, `loopback_key_never_sent_through_env_proxy`.

## Prototype checks

* **PT-1 (needs-human, before P2).** For every keyed row, check:
  * the base from the provider's documentation;
  * one streamed chat with `stream_options.include_usage` and one tool call;
  * the test and model-list paths, and whether each needs a key;
  * the rate-limit header names.

  Results go to `docs/designs/reviews/heron-model-hub/providers/pt1.md`, one line per row: `<id>: PASS|FAIL <notes>`. Rows that fail are hidden in P2. PT-1 uses the owner's keys at the desktop, never in a node.

## Alternatives Considered

* **Parse the provider out of `ChatRequest.model`.** This was the first draft. Rejected: any writer of model text (a tool, an import, a stored job) could then pick a provider (B2). The task-local route keeps the choice in code.
* **One `SwappableLlm` per provider, held by each bot.** Rejected: an unmetered construction would bypass HUB-1. C3 gets `routed(ref)` handles over the one pool instead.
* **A desktop-proof secret (per-launch secret, native sheet) for key routes.** Rejected for this round: the umbrella's X5 settles route strength for every doc, and OQ4 removes the one flow that needed more than X5.
* **Bound host in `config.toml`.** Rejected: config is written by `POST /api/settings`.
* **Per-row env vars.** Rejected (OQ3): a second, invisible key source.
* **Several Custom rows.** Deferred: one row covers the umbrella's F1 list, and slugs added collision rules.
* **Parsing CLI reset times from prose.** Rejected as brittle. A fixed 15-minute cooldown is used instead.

## Risks & Mitigations

* **Compatibility layers differ** (Anthropic, Gemini). *Mitigation:* PT-1, `no_stream_usage`, the experimental tag, and hiding a row that fails.
* **Auto-router timing.** *Mitigation:* the gate lines and the P10F/P10W rows. The routing pickers stay hidden until routing is wired.
* **The `to_vN` rebuild.** *Mitigation:* a small table; the copy taken before migration (`src/store.rs:973-988`); the gate line reservation.
* **Migration edge cases.** *Mitigation:* the marker, idempotent steps, never overwriting, no migration for unknown hosts, and CLI defaults untouched. Weakness: a pre-upgrade repoint to a *registry* host binds an OpenRouter key to, say, Groq. That key fails with 401 there and is never sent elsewhere.
* **Rate headers lie or change format.** *Mitigation:* the clamp, `None` on unknown formats, and owner turns never blocked.
* **Self Evolution's contract differs on taint** (OQ5). *Mitigation:* X4 is built in, and the umbrella fix is listed.
* **Many shared files** (`llm.rs`, `config.rs`, `cli_llm.rs`, `usage.rs` are also touched by AR R2). *Mitigation:* R2 depends on P7. skein serialises overlapping blast radii.

## Non-Functional Requirements

* Start-up: no Keychain read after the migration marker exists (`second_start_reads_no_secret`). Pool members are built lazily.
* Settings tab and background-work checks: zero Keychain reads and zero network calls (`provider_key_list_reads_no_keychain`, `taking_background_work_does_not_read_a_secret`).
* CLI detection: no spawn for a missing binary.
* No new crates.
* Metering overhead: one upsert and at most one insert per call.

## Detailed Implementation Plan

| File | Change | Why | Unit |
|---|---|---|---|
| `docs/designs/reviews/heron-model-hub/providers/pt1.md` | PT-1 results | registry rows must be checked against real endpoints before they ship | P0 |
| `src/store.rs` | `to_vN`; new conflict key; fingerprint re-pin; `record_usage_for`; wrapper; `usage_per_provider` | the one shared schema step | P1 |
| `src/providers/{mod,registry,model_ref,task,key_gate,rates,select}.rs` (new), `src/lib.rs` | registry; `ModelRef` with text serde; `TaskKind`; `Base`, `BoundKey` (redacting `Debug`), `key_allowed`, `authorized` (no redirects, `no_proxy` for loopback), `scrub`, source guard; `RateSnapshot`, `RateBook`, `RateSink`, `parse`; `held_for`, `select_provider` | pure logic in its own module, so mutation testing and a narrow scope apply | P2 |
| `src/config.rs` | `provider_key` with injected env; store and delete; `api_key()` reworked; `migrate_legacy_key`; `[models]`, `default_provider`, `HERON_API_KEY_PROVIDER` | keys live with the other vault-only secrets; owns old G1 | P3 |
| `src/cli_llm.rs` | `detect_installed`; `for_id`; `key_vars_passed`; `RateSink` on both limit branches; `print_mode_only` | detection and CLI env already live here | P6 |
| `src/llm.rs` | `Pool`, `PoolBuilder`, `with_pool`, `swap_pool`, `invalidate`, `routed`; `CALL_ROUTE`, `with_route`; metered `embed`; per-member identity; cassette wrapping; `pub(crate)` constructors; `doctor_pool`; HUB-1 tests | the only metered choke point | P4 |
| `src/usage.rs` | `ProviderSummary`, `provider_summary` | the stable read interface | P5 |
| `src/job_opts.rs` | `from_args` refuses provider prefixes | owner-facing error for PRV-5 | P12 |
| `src/server.rs`, `src/app.rs`, `src/agent.rs`, `src/sources.rs`, `src/memory.rs`, `src/main.rs`, `src/tools/shell.rs` | routes in `OWNER_ONLY_ROUTES`; `/api/settings` refuses `api_key`; `key_source`; credits via `authorized`; `App` pool, `rates()`, migration call, `key_present`; `held_for` wrappers; `with_route` at the nine sites; doctor pool; `/api/usage` `providers`; `/api/providers` `detected`; shell env refusal | the one wiring unit | P7 |
| `tests/integration.rs`, `tests/fixtures/api/*.json` | re-record `providers.json`, `settings.json`; replace the `api_key` post at `:265-271` with the key route | P7 changes API shapes the fixtures pin | P13 |
| `assets/index.html` | key field posts to `PUT /api/provider-keys/{default}`; `api_key` no longer sent | the web UI posted the retired field | P14 |
| `macos/HeronMac/Sources/HeronCore/{Models,Wire,CoreClient,CoreClientProtocol,ManagedCoreClient,PreviewCoreClient,PreviewData}.swift`, `HeronUI/Stores/SettingsAndFirstRunStores.swift`, `HeronUI/Views/SettingsView.swift`, `Tests/**` (incl. `ModelDecodingTests.swift`, `CoreClientTests.swift`) | types, client calls, Providers, CLI and Routing groups, decoder tests | the owner-visible surface | P8 |
| `tests/security_invariants.rs` | PRV-1, 2, 3, 5, 6, 9 rows and twins | rows must call production code | P9 |
| `src/router/**` | amended `Inputs`/`Decision`, precedence, `select`, X4 fallback | F4 is input to the one router | P10 |
| `src/usage.rs`; `src/**` | fallback route and its wiring | only if AR is rejected or its gate fails | P10F, P10W |

## Verification Plan

* **Unit tests** are named per unit and enforced with `eval/require-tests.sh <selection>`, using the same selection the unit runs. Key reads take an injected env getter, so a developer's real `GROQ_API_KEY` or `OPENAI_API_KEY` cannot change a result.
* **Mutation testing:** not a gate in this round (owner, 2026-12-18). The named tests and PRV twins are the check; a reviewer reads `key_allowed`, `authorized`, `ModelRef::parse`, `rates::parse`, `select_provider`, `held_for` and `key_vars_passed` against their tests in each PR.
* **genesis:** not applicable. Nothing here judges outputs.
* **EVE:** after P8, a persona usability study of Settings › Model (umbrella). Advisory.
* **Hand check after P8:**
  * save, test, replace and remove a key;
  * edit `base_url` in Settings and see the refusal;
  * open Settings with the Keychain locked;
  * upgrade a copy of a 0.3.3 home with a legacy key.

## Work units

Checks run unsandboxed under the skein supervisor with `OPENROUTER_API_KEY` unset (umbrella). In the check column, `\|` stands for a shell `|`. A unit that creates `src/providers/` also adds its `pub mod` line to `src/lib.rs` (umbrella preamble). Order within Phase 1: P0 → P1, P2 → P3, P6, P12, P5 → P4 → P7 → P13, P14. Phase 2 is P8 and P9. Phase 3 is P10, or P10F and P10W.

| id | what to build | scope | depends on | check | model role |
|---|---|---|---|---|---|
| P0 | PT-1: check every keyed row against its real endpoint and record one line per row (needs-human: owner's keys, at the desktop) | `docs/designs/reviews/heron-model-hub/providers/pt1.md` | U.GATES | `test "$(grep -cE '^(openai\|anthropic\|gemini\|openrouter\|groq\|mistral\|xai\|deepseek\|ollama\|lmstudio\|custom): (PASS\|FAIL)' docs/designs/reviews/heron-model-hub/providers/pt1.md)" -eq 11` | judgment and prose: opus high |
| P1 | Usage schema step `to_vN` (provider, run_id, rebuilt PK), new conflict key, fingerprint re-pin, `record_usage_for`, old `record_usage` as wrapper, `usage_per_provider` | `src/store.rs` | U.GATES line `STEPS: vN reserved for C1.P1` | `grep -qE '^STEPS: v[0-9]+ reserved for C1.P1' docs/designs/reviews/heron-model-hub/gates.md && cargo test --locked --lib store:: && cargo clippy --locked --all-targets -- -D warnings && bash eval/require-tests.sh --lib store:: -- usage_step_rebuilds_usage_with_provider_and_run usage_step_keeps_old_rows_as_unknown_provider record_usage_keeps_old_signature record_usage_for_splits_by_provider_and_run usage_per_provider_sums_since the_schema_cannot_change_without_a_new_version` | feature, refactoring: sonnet high |
| P2 | `src/providers/`: registry (PT-1 results applied), `ModelRef` with text serde, `TaskKind`, key gate, `authorized` (no redirects, no proxy for loopback), `scrub`, redacting `BoundKey`, source guard, rate snapshot/book/sink with clamp, `held_for`, `select_provider` | `src/providers/**` | U.G3, P0 | `cargo test --locked --lib providers:: && cargo clippy --locked --all-targets -- -D warnings && bash eval/require-tests.sh --lib providers:: -- registry_ids_are_unique_and_lowercase registry_remote_bases_are_https failed_pt1_rows_are_hidden cli_rows_come_from_cli_registry model_ref_splits_known_provider_prefix model_ref_text_round_trips openrouter_free_suffix_is_not_a_ref key_goes_only_to_bound_host key_refused_on_scheme_or_port_change key_refused_on_userinfo_host custom_key_refused_outside_path_prefix loopback_binds_by_port key_not_sent_across_redirect loopback_key_never_sent_through_env_proxy only_key_gate_attaches_keys scrub_removes_exact_key bound_key_debug_is_redacted rate_headers_parse_duration_strings rate_headers_parse_epoch_millis retry_after_parses_http_date unknown_rate_headers_give_no_snapshot limited_until_is_clamped_to_one_hour success_clears_limited_until held_for_merges_both_holds select_skips_held_and_limited tainted_selection_stays_on_run_provider unattended_cli_never_falls_to_http every_key_prefix_is_redacted` | feature, refactoring: sonnet high |
| P3 | Vault-only per-provider keys (umbrella G1 folded in), `HERON_API_KEY_PROVIDER` binding, injected env, `api_key()` reworked for existing callers, one-shot idempotent migration, `[models]` and `default_provider` | `src/config.rs` | P2 | `cargo test --locked --lib config:: && cargo clippy --locked --all-targets -- -D warnings && bash eval/require-tests.sh --lib config:: -- provider_key_round_trips_with_base provider_key_never_read_from_secrets_json heron_api_key_needs_provider_var env_key_ignores_custom_row api_key_reads_default_provider_after_migration legacy_key_migrates_to_registry_row legacy_key_on_unknown_host_is_not_migrated migration_never_overwrites_provider_key migration_never_changes_cli_default migration_is_idempotent_after_partial_failure second_start_reads_no_secret legacy_key_written_after_migration_is_not_bound migration_removes_legacy_copies models_table_defaults_empty` | feature, refactoring: sonnet high |
| P6 | `detect_installed` (respects override, no spawn), `CliLlm::for_id`, `key_vars_passed`, `RateSink` on both limit branches, `print_mode_only` | `src/cli_llm.rs` | P2 | `cargo test --locked --lib cli_llm:: && cargo clippy --locked --all-targets -- -D warnings && bash eval/require-tests.sh --lib cli_llm:: -- detect_installed_runs_nothing detect_installed_respects_command_override for_id_applies_overrides_only_to_configured_cli key_vars_passed_empty_unless_allowed api_key_vars_did_not_grow opencode_limit_sets_cooldown prose_limit_sets_cooldown acp_rows_are_print_mode_only` | feature, refactoring: sonnet high |
| P12 | `JobOpts::from_args` refuses a model that names a known provider | `src/job_opts.rs` | P2 | `cargo test --locked --lib job_opts:: && cargo clippy --locked --all-targets -- -D warnings && bash eval/require-tests.sh --lib job_opts:: -- job_model_from_tool_cannot_name_provider ollama_tag_pin_still_allowed` | feature, refactoring: sonnet high |
| P5 | `usage::provider_summary` and `ProviderSummary` (Self Evolution interface) | `src/usage.rs` | P1, P2 | `cargo test --locked --lib usage:: && cargo clippy --locked --all-targets -- -D warnings && bash eval/require-tests.sh --lib usage:: -- provider_summary_groups_tokens_by_provider provider_summary_reports_limited_until provider_summary_after_restart_has_no_rate_state provider_summary_json_shape_is_stable provider_summary_orders_by_month_tokens_then_id` | feature, refactoring: sonnet high |
| P4 | Provider pool in `SwappableLlm`: lazy members via `PoolBuilder` only, `CALL_ROUTE`, metered chat and embed, per-member identity and egress (`cli:<id>`), no cross-provider fallback, cassette on every member, `with_pool`/`swap_pool`/`invalidate`/`routed`, `pub(crate)` constructors, `doctor_pool`. Fake servers use the axum-on-`127.0.0.1:0` pattern (`src/telegram.rs:2037-2042`) | `src/llm.rs` | P1, P2, P3, P6 | `cargo test --locked --lib llm:: && cargo clippy --locked --all-targets -- -D warnings && bash eval/require-tests.sh --lib llm:: -- every_provider_call_is_metered only_the_pool_builds_clients weakened_meter_turns_red embed_is_metered route_selects_member bare_request_goes_to_default_provider unknown_provider_route_is_an_error_not_default stored_pin_with_provider_prefix_never_selects_provider http_member_refuses_key_on_base_mismatch egress_row_carries_bot_and_session usage_row_carries_root_run_id cli_call_writes_cli_egress_row audit_identity_names_routed_provider fallback_never_changes_provider rate_snapshot_recorded_on_429 error_text_never_contains_key cassette_replay_makes_no_network_call_for_any_provider swap_pool_keeps_members key_replace_takes_effect_without_restart routed_handle_is_metered` | hardest tasks: opus high |
| P7 | Wiring: new routes in `OWNER_ONLY_ROUTES` via `owner_only`; `/api/settings` refuses `api_key` after migration; `key_source` from metadata; credits through `authorized`; `App` pool, `rates()`, migration call, `key_present`, `held_for` wrappers; `with_route` at the nine call sites; doctor pool; `/api/usage` `providers`; `/api/providers` `detected`; shell env refusal | `src/**` | P3, P4, P5, P6, P12, U.R | `cargo test --locked --lib --bins && cargo clippy --locked --all-targets -- -D warnings && bash eval/require-tests.sh --lib --bins -- provider_key_routes_are_owner_only every_route_is_classified provider_key_list_returns_last4_only provider_key_list_reads_no_keychain provider_key_put_never_echoes_key custom_put_requires_base_and_key test_key_maps_status_to_message test_key_calls_bound_host_only models_list_calls_bound_host_only models_route_rejects_unknown_provider credits_call_only_to_openrouter_host settings_api_key_refused_after_migration settings_base_url_change_does_not_move_key settings_change_keeps_pool_members settings_rebuild_keeps_bindings unattended_http_not_held_after_migration taking_background_work_does_not_read_a_secret background_ref_to_subscription_cli_is_held background_sites_route_background summarise_sites_route_summarise shell_never_sees_registry_key_vars doctor_model_call_records_usage usage_route_lists_providers providers_route_marks_detected` | hardest tasks: opus high |
| P13 | Integration tests and API fixtures: re-record `providers.json` and `settings.json`, move the `api_key` post (`tests/integration.rs:265-271`) to the key route, add a key-route round trip | `tests/**` | P7 | `cargo test --locked --test integration && bash eval/require-tests.sh --test integration -- api_provider_key_round_trip api_settings_refuses_api_key api_providers_marks_detected` | feature, refactoring: sonnet high |
| P14 | Web UI: the settings key field posts to `PUT /api/provider-keys/{default}`; `api_key` dropped from the settings post | `assets/**` | P7 | `grep -q '/provider-keys/' assets/index.html && ! grep -q 'api_key: \$(.#s-key' assets/index.html` | feature, refactoring: sonnet high |
| P8 | Mac Settings › Model: Providers group, detected CLIs first, Routing group (hidden until wired); decoder tests and fixtures updated | `macos/HeronMac/**` | P13 | `swift build --package-path macos/HeronMac && swift test --package-path macos/HeronMac && test "$(swift test list --package-path macos/HeronMac \| grep -oE '/test_(providerKeyStatusDecodes\|keyFieldNeverFilledFromServer\|saveKeyClearsField\|limitedUntilShowsLocalTime\|detectedCLIsListedFirst\|testKeyButtonShowsMappedMessage\|routingHiddenUntilWired\|routingPickerSavesModelRef\|providerStatusDecodesWithoutDetected)$' \| sort -u \| wc -l \| tr -d ' ')" -eq 9` | feature, refactoring: sonnet high |
| P9 | PRV-1, 2, 3, 5, 6, 9 rows and weakened twins in `mod providers` | `tests/security_invariants.rs` | U.G0, P7 | `cargo test --locked --test security_invariants && cargo clippy --locked --all-targets -- -D warnings && bash eval/require-tests.sh --test security_invariants -- provider_key_only_to_bound_host weakened_key_gate_turns_harness_red weakened_redirect_policy_turns_red provider_key_never_leaves_the_vault weakened_scrub_turns_harness_red no_provider_key_var_reaches_cli_child weakened_key_vars_turn_harness_red tool_model_ref_never_selects_provider weakened_tool_ref_parse_turns_harness_red tool_schemas_have_no_provider_fields weakened_schema_sweep_turns_harness_red tainted_selection_stays_on_run_provider weakened_taint_fallback_turns_red` | feature, refactoring: sonnet high |
| P10 | Router amendment: `Inputs` (job pin, bot model, task, task refs, taint, run provider, `select`), `Decision` (model ref, `Cow` reason, wait), precedence 1a-1c, code ref at rule 4, X4 fallback, `routing_wired` constant. AR R2 consumes it | `src/router/**` | U.GATES lines `AR: approved` and `AR.R1: merged`, P2, P7 | `grep -q '^AR: approved' docs/designs/reviews/heron-model-hub/gates.md && grep -q '^AR.R1: merged [0-9a-f]\{7,\}' docs/designs/reviews/heron-model-hub/gates.md && cargo test --locked --lib router:: && cargo clippy --locked --all-targets -- -D warnings && bash eval/require-tests.sh --lib router:: -- session_pin_beats_job_pin job_pin_beats_bot_model bot_model_is_a_pin_for_its_turns background_ref_applies_under_routing_off summarise_ref_used_for_summarise code_ref_used_when_rule_4_names_code code_ref_loses_to_spent_budget limited_ref_switches_to_next_fallback limited_ref_with_no_fallback_waits owner_chat_never_rerouted_when_limited tainted_task_route_stays_on_run_provider decision_carries_dynamic_reason router_never_returns_unnamed_provider` | feature, refactoring: sonnet high |
| P10F | Fallback only: `usage::route` takes the same inputs without tiers or escalation | `src/usage.rs` | U.GATES line `AR: rejected` or `AR: gate failed`, P2, P7 | `grep -qE '^AR: (rejected\|gate failed)' docs/designs/reviews/heron-model-hub/gates.md && cargo test --locked --lib usage:: && bash eval/require-tests.sh --lib usage:: -- route_job_pin_beats_bot_model route_background_ref_applies route_tainted_task_stays_on_run_provider route_limited_ref_waits_without_fallback` | feature, refactoring: sonnet high |
| P10W | Fallback only: call sites pass task, bot ref and taint to `usage::route` and turn its ref into `CALL_ROUTE` | `src/**` | P10F | `grep -qE '^AR: (rejected\|gate failed)' docs/designs/reviews/heron-model-hub/gates.md && cargo test --locked --lib --bins && bash eval/require-tests.sh --lib --bins -- background_call_uses_background_ref bot_turn_uses_bot_model tainted_background_call_stays_on_run_provider` | hardest tasks: opus high |
| P11 | Verify C1: full suite, invariants, desktop build, Swift; writes its result file. Routing is verified by P10's or P10W's own check and by AR's V | `docs/designs/reviews/heron-model-hub/providers/verify/**` | P8, P9, P13, P14 | `cargo clippy --locked --all-targets -- -D warnings && cargo test --locked && cargo test --locked --test security_invariants && cargo build --locked --features desktop --bins && swift build --package-path macos/HeronMac && swift test --package-path macos/HeronMac` | judgment and prose: opus high |

--------------------------------------------------------------------------------

*Drafted with EGM*

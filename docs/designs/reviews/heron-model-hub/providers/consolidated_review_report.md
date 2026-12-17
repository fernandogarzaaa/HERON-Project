# Goldfish Review Report (consolidated)

**Target:** `docs/designs/heron-providers.md` (FeatureRange `1-369`, DetailedRange `370-418`)
**Context read by reviewers:** `docs/designs/heron-model-hub.md`, `docs/designs/heron-auto-router.md`, `docs/designs/heron-self-evolution.md`, `docs/designs/heron-bots.md`, `docs/designs/agent-link.md`, and the cited code (`src/llm.rs`, `src/config.rs`, `src/server.rs`, `src/app.rs`, `src/agent.rs`, `src/job_opts.rs`, `src/cli_llm.rs`, `src/store.rs`, `src/main.rs`, `src/tools/shell.rs`, `src/sources.rs`, `src/memory.rs`, `tests/integration.rs`, `eval/require-tests.sh`, `macos/HeronMac/...`).
**Lenses (Goldfish, fresh context):** zoom-out (`zoom`, full file), comprehension (`comp`, both ranges), design critic (`design`, 1-369), structural (`struct`, 1-369), implementation readiness (`ir`, 370-end), codebase details (`code`, 370-end).
**Spot-checked by synthesizer:** `src/server.rs:154-174` (`request_is_local` checks only Host and optional Origin; `auth` already applies it), `src/agent.rs:773-777` (job pin goes straight into the request model), doc line 240.

## Severity breakdown

| Severity | Count |
|---|---|
| 🔴 Blocker | 8 |
| 🟡 Major | 26 |
| 🟢 Nit | 22 |

Verdict: **not ready for approval.** The design's shape is sound: one metered wrapper, a pure key gate, data-driven provider rows, and routing added to the single auto-router. All six lenses praised it. But one security claim, that the routes are desktop-only, is false in today's code. The doc also contradicts itself on stored job pins. The legacy key path is never retired. And several Work units cannot compile or pass in the order given.

---

## 🔴 Blockers

### B1. The "desktop-only" key routes accept any local process that holds the token, so confirm-host defeats OQ4
* **Reviewer lens:** `design`, `comp`, `code` (Blocker); `zoom` (Major); `struct` (related)
* **Affected scope:** lines 71, 82, 143, 156, 289, 294-299, 314, 339 (PRV-7), 346, 381, 408
* **Discrepancy:**
  * `provider_admin` is defined as "a copy of `local_connector_admin`". That function is `st.loopback_only && request_is_local(headers)` (`src/server.rs:1768-1775`).
  * `request_is_local` checks only that the Host header is a loopback name and that Origin is absent (`src/server.rs:154-163`). The `auth` middleware already applies the same check (`src/server.rs:165-168`).
  * So any same-user process holding `x-heron-token` passes. That holder can:
    * `POST /api/provider-keys/{id}/confirm-host`. The attacker who repointed `base_url` before the upgrade (the OQ4 scenario) can then confirm their own host, and the migrated key is sent there.
    * PUT its own key on a registry row, so the owner's prompts go to the attacker's account.
    * DELETE keys.
    * Possibly PUT a custom row's `base_url` without a key (the PUT body at line 294 is unspecified).
  * The threat-model row at line 314 and PRV-7 claim a defence that does not exist. The PRV-7 test would pass anyway.
* **Recommendation:** Pick one of these:
  * Define a real desktop proof that the token does not grant, such as a per-launch secret held only by the Swift `CoreProcess`, a native confirmation sheet, or a user-presence Keychain ACL.
  * Or drop the claim. The simplest YAGNI fix (`zoom`) is to not migrate keys on unknown hosts at all. Then `needs_confirm`, the confirm-host route and the "Confirm host" UI all go away.

  In either case:
  * State that PUT always replaces key and host together, and refuses a `base_url` that comes without a `key`.
  * Rewrite line 314 to say what the real boundary is.
  * Make PRV-7 test a token-holding, loopback, non-desktop caller.

### B2. A stored job pin with a provider prefix is routed by the pool, which contradicts §7 and bypasses PRV-5
* **Reviewer lens:** `comp`, `zoom` (Blocker); `design`, `code` (Major)
* **Affected scope:** lines 137, 188-192, 240, 260, 268, 337, 384, 411
* **Discrepancy:**
  * Line 240 says a stored `groq:x` "is sent as a model id to the default provider and fails there". That does not match the code path:
    * `app.rs:1686-1690` sets `agent.model_pin` from the stored workflow;
    * `agent.rs:773-777` and `:847` put it into `ChatRequest.model` unchanged;
    * §5 (lines 137 and 188) then has the pool run `ModelRef::parse` on every `req.model`, so the known prefix selects Groq.
  * Pins saved before P12, through `from_value` (`app.rs:1775`, `job_opts.rs:36-38`), through imports (#186), or by any future writer all bypass the refusal.
  * P12 and PRV-5 sweep only `from_args`/`tool_model_ref`, so they stay green while the bypass exists.
  * `apply_pin` also writes the pin into `cfg.llm.model`, which is the first entry of the `HttpLlm` fallback list (`llm.rs:120-121`).
  * Line 268 ("refs set only through owner routes") is also wrong for precedence 2 (the job pin).
* **Recommendation:**
  * Enforce the rule at read time: `from_stored`, `from_value` and `apply_pin` refuse or escape a known-provider prefix. Alternatively, the agent passes pins as explicitly bare refs that the pool never splits, or `to_v8` rewrites stored pins.
  * Add a pool-level test, `stored_pin_with_provider_prefix_never_selects_provider`.
  * Extend PRV-5 to the stored path.

### B3. The legacy key path is never retired: its readers break after migration and its writers still work for token holders
* **Reviewer lens:** `comp` (Blocker); `zoom`, `design`, `ir` (Blocker/Major); `code` (Major)
* **Affected scope:** lines 39-40, 91-92, 145-156, 162, 204, 301, 320, 364, 377, 381, 404, 408
* **Discrepancy:**
  * **Readers.** Callers of `cfg.api_key()` that no unit migrates:
    * `app.rs:1622` (`blocks_unattended_model`). After line 155 deletes the legacy item, every unattended job on a keyed HTTP default is held.
    * `llm.rs:135` and `:667` (`model_credential`).
    * `server.rs:2074` (credits) and `:2572` (`has_model`).
    * `main.rs:409`.
    * `server.rs:405-411` (`key_source` reads the Keychain on every `GET /api/settings`).
  * **Writers.** `POST /api/settings {api_key}` still calls `store_api_key` → `store_secret`, which falls back to `secrets.json` (`server.rs:453-455`, `config.rs:878-893`, `config.rs:1059-1061`). The web UI (`assets/index.html:1081`) and Slint (`setup_glue.rs:478`, `setup_bridge.rs:177`) still post that field.
  * **Key substitution.** Line 92 ("the next start tries again") implies that migration re-runs whenever a legacy item exists. A token holder could then post `{api_key, base_url: <registry host>}`, and the next start would overwrite `provider_key:<row>`. That is key substitution through a route that is not desktop-only, and it breaks PG2 and line 346.
  * **Retired setting.** `llm.api_key_env` is called "retired" (line 149), but the doc never says how.
* **Recommendation:**
  * List every `api_key()` caller and its replacement: answer from kv `provider_key_meta:*` with no Keychain read, so `taking_background_work_does_not_read_a_secret` (`app.rs:4033`) stays green.
  * After migration, `/api/settings` refuses `api_key`. Remove or redirect the web and Slint fields.
  * Migration runs once and never overwrites an existing `provider_key:*`.
  * Add tests: `settings_api_key_refused_after_migration`, `legacy_key_written_after_migration_is_not_bound`, `unattended_http_not_held_after_migration`.

### B4. `swap` and `reload_llm` collapse the pool into one legacy `from_config` client, a send site with no defined bound host
* **Reviewer lens:** `zoom` (Blocker); `design` (Major, Blocker if the text means what it says); `comp`, `ir`, `code` (Major)
* **Affected scope:** lines 170, 184, 201-205, 340, 378, 405
* **Discrepancy:**
  * Line 205 says `swap(inner)` "replaces the whole pool" with a one-member pool. Line 202 says `build_with_store` is unchanged.
  * Every settings change (`app.rs:886`/`:902`) and `reload_llm` (`app.rs:1240-1242`) calls `swap(build_with_store(...))`. After the first save, every non-default provider is therefore dropped, and refs fail under PRV-8.
  * The surviving client is `HttpLlm::from_config`. That client either:
    * has no key (the legacy item is gone), or
    * sends `HERON_API_KEY`/`api_key_env` to `cfg.llm.base_url`, which token holders can edit. It is guarded only by E6, whose bound-host semantics no doc defines.
  * `SwappableLlm::new(inner)` takes no cfg (`llm.rs:449`), yet line 201 says the default id is "implied by cfg".
* **Recommendation:**
  * App's rebuild sites call `with_pool`/`swap_pool`.
  * After P3, `from_config` never attaches a key: it reads `provider_key(default)` or stays keyless.
  * Define how `new(inner)` derives its id, for example from `inner.audit_identity()`.
  * Add tests: `settings_change_keeps_pool_members` and `settings_rebuild_keeps_bindings`.

### B5. P6 cannot compile: `RateSink` is created in P4, which depends on P6
* **Reviewer lens:** `ir` (Blocker); `comp` (Major)
* **Affected scope:** lines 200, 202, 228, 375, 378, 380, 405, 407; umbrella `heron-model-hub.md:144-145`
* **Discrepancy:**
  * P6 calls `CliLlm::set_rate_sink(sink)` and depends only on P2. But `RateSink` is listed under P4 in `src/llm.rs`, and P4 depends on P6.
  * Line 228 gives a second, conflicting API: `cli_llm::on_limit(rates, id)`.
  * The umbrella also puts P4 in Phase 1 and P6 in Phase 2.
* **Recommendation:**
  * Define `RateSink` in `src/providers/rates.rs` (P2) and list it at line 375.
  * Give one `on_limit` signature.
  * Align the umbrella phases.

### B6. P7 breaks the API fixtures and integration tests, and no unit is allowed to fix them, so P11's check cannot exit 0
* **Reviewer lens:** `ir` (Blocker); `code` (Major)
* **Affected scope:** lines 301, 381-382, 408-409, 413
* **Discrepancy:**
  * `tests/integration.rs:1490/1492` compares `/providers` and `/settings` against `tests/fixtures/api/*.json`, and `check_response_fixture` (`:1300-1306`) fails on any key drift.
  * `:265-271` posts `api_key` and asserts `key_source == "saved"`.
  * P7 adds `detected`/`print_mode_only` and changes `key_source`, but its check runs only `--lib --bins`.
  * No unit's scope includes `tests/**`. The first run of the integration suite is P11, which is read-only.
  * The Swift decoder tests (`ModelDecodingTests.swift:36,385`, `CoreClientTests.swift:489`) decode the same fixtures.
* **Recommendation:**
  * Give P7, or a new unit between P7 and P8, the scope `tests/**`.
  * Re-record the fixtures, update `:271`, and add `cargo test --locked --test integration` to that unit's check.
  * P8 updates the Swift decoder tests.

### B7. P10 cannot express its own precedence rules: the router's `Decision`/`Inputs` carry tiers, not model refs, and the order against AR R2 is unspecified
* **Reviewer lens:** `ir` (Blocker); `comp`, `zoom` (Major)
* **Affected scope:** lines 162, 251-265, 272-285, 385, 412-413; `heron-auto-router.md:175-189, 515-518`
* **Discrepancy:**
  * `Decision { tier, reason: &'static str, may_escalate }` and `Inputs.pin: Option<Tier>` cannot return a job pin, bot ref or task ref. They also cannot hold dynamic reasons ("Groq is limited until 14:05").
  * `Inputs` has no job-pin field and no rate state, both of which the limited-provider skip needs.
  * If AR R2 merges first, its `Inputs` construction sites in `agent.rs` stop compiling, and P10, whose scope is only `src/router/**`, cannot fix them.
  * Line 162 keeps `[llm] model/fast_model` as bare models. Lines 256 and 273 make tier cells into refs, but they are the same keys, and `HttpLlm` would send the text `groq:x` to the default host.
  * P11 depends on P10, which P10F/P10W may replace, and P10F/P10W have no table rows.
* **Recommendation:**
  * Write the amended structs, for example `Inputs { job_pin, limited }` and `Decision { model: Option<ModelRef> | Tier, reason: Cow<'static, str>, .. }`, and say how R2 consumes them.
  * Put ref-valued cells only in `[models]`.
  * Write "R2 depends on C1 P1, P7, P10" into the amendment text.
  * Add P10F/P10W rows, and make P11 depend on "P10 or P10F+P10W".

### B8. Neither doc builds the Self Evolution contract (`select_provider`, `held_for`)
* **Reviewer lens:** `zoom` (Blocker); `design` (Major)
* **Affected scope:** lines 6, 18, 60, 105-106, 226, 229-236, 270; `heron-self-evolution.md:10, 90, 361-368, 455, 478`
* **Discrepancy:**
  * Self Evolution says that "the model hub owns `select_provider`" and `held_for(provider, attended)`, where `held_for` covers both `model_held` and `blocks_unattended_model`, and that its MH-T dependency requires them.
  * C1 line 60 says switching "is designed there", and line 270 builds only `model_held_for`.
  * `RateSnapshot` has no `limit_*` fields, so Self Evolution's used/limit figures and 80%/95% warnings cannot be computed.
  * Neither doc mentions `provider_summary` as an agreed consumer shape.
* **Recommendation:**
  * Settle ownership in the umbrella before P2/P5.
  * Either C1 builds `held_for` (both holds) and a minimal `select_provider`, or self-evolution.md is amended.
  * Add `limit_requests`/`limit_tokens` to `RateSnapshot` now.

---

## 🟡 Majors

### Key binding and egress

**M1. `HERON_API_KEY` and the per-row env keys are not stored in a safe binding** (`struct`, `design`, `comp`, `zoom`)
* Lines 70, 112, 116-125, 145-149, 158-162.
* `HERON_API_KEY` "binds to the migrated default provider". Nothing records where that is, and `default_provider` in config.toml can be rewritten by the "Use" button or by a token holder. An OpenRouter key could then go to `api.x.ai`.
* The doc does not define:
  * the fresh-install case;
  * a CLI default;
  * a custom row with `needs_confirm`.
* The new read order silently reverses today's env-over-stored precedence (`config.rs:721-730`).
* `zoom` adds a YAGNI point: auto-reading nine provider env vars adds a second key source, invisible in the Settings tab.
* Fix:
  * Record the env-key target in the vault, or require `HERON_API_KEY_PROVIDER`.
  * Drop the per-row env fallback, or give a decision table for it.
  * Add the invariant "changing `default_provider` never changes an env key's host".

**M2. Embeddings are neither routed nor metered** (all six lenses)
* Lines 54, 171, 186-198, 336.
* `SwappableLlm::embed` (`llm.rs:496-502`) applies only the risk check. It writes no usage or egress row, yet it sends memory text off the machine (`memory.rs:229`).
* The doc names no pool member for embeddings. PG6 and HUB-1 say "every model call", but PRV-4 tests only chat.
* Fix: name the embed provider, run it through the gate and the egress write, and extend PRV-4 or state an exemption.

**M3. No structural guarantee that every send site uses `authorized`, and the sends outside chat write no egress row** (`struct`, `design`, `ir`)
* Lines 168-178, 297-298, 333.
* PRV-1 sweeps only the pure `key_allowed`. A new `.bearer_auth(key)` call (today's pattern at `server.rs:2076`) would pass every test.
* `key_not_sent_across_redirect` and `unconfirmed_host_key_is_never_sent` are not PRV rows and have no weakened twins.
* The Test, `/models` and credits sends write no egress row. Send site 5 has no host-binding test.
* Fix:
  * A grep invariant that `bearer_auth` and `AUTHORIZATION` appear only in `key_gate.rs` (with an allowlist entry for `oauth.rs:532`).
  * PRV rows for the 3xx and `needs_confirm` cases.
  * Egress rows for the admin sends.
  * Add `models_list_calls_bound_host_only`.

**M4. PG2's "never in logs or transcript" has no mechanism and no test** (`struct`, `ir`, `code`, `design`)
* Lines 50, 143-145, 178, 334.
* The only mechanism is `scrub()` on error text.
* The doc does not say:
  * that `BoundKey` or the vault struct gets a redacting `Debug`;
  * that either has no `Serialize`;
  * whether a captured tracing sink or the transcript is checked.
* Fix:
  * Require a redacting `Debug` (precedent: `CliLlm` at `cli_llm.rs:1606-1610`).
  * Extend PRV-2 to a captured log sink and a transcript row, or narrow PG2.

**M5. Keyed clients honour the environment proxy, so a loopback http key can go to `HTTP_PROXY` in cleartext** (`design`, `code`, `comp`)
* Lines 166-176, 323.
* `llm.rs:115-119` and `server.rs:2075` use the default reqwest builder. `tools/web.rs:48-50` already uses `.no_proxy()`.
* Fix:
  * Use `.no_proxy()` for loopback-bound keys and state the proxy policy.
  * Add the test `loopback_key_never_sent_through_env_proxy`.

**M6. Custom rows: slug grammar undefined, `custom-cli` collides, host-only binding on multi-tenant gateways** (`comp`, `design`)
* Lines 126, 130, 135, 152, 156, 333.
* A slug `cli` produces `custom-cli`, which is an existing CLI id (`cli_llm.rs:1621`).
* "Default custom row" is undefined.
* A path change passes the gate, so a tenant in the path can be swapped on a shared gateway.
* Userinfo URLs are not addressed.
* Fix:
  * Define the slug grammar and reserve CLI ids.
  * Bind the base path for custom rows, or keep the custom `base_url` only in the vault.
  * Reject userinfo in URLs.

**M7. Retiring `llm.api_key_env` removes the shell tool's model-key exclusion** (`code`, `zoom`)
* Lines 149, 317, 377, 383.
* `tools/shell.rs:95, :306-318` excludes only `HERON_*` and the `api_key_env` variable. None of the new registry env vars is excluded.
* Fix: have `env_allowed` refuse every registry `env_var`, and extend PRV-3 to cover the shell tool.

**M8. Pool clients are cached and never invalidated** (`comp`, `code`)
* Lines 144, 184, 191, 294-296.
* `HttpLlm` caches its key in a `OnceLock` (`llm.rs:106, :134-136`), and pool members are kept in `OnceCell`.
* As a result, Remove, Replace and Confirm do not take effect until a restart, and "vault entry missing removes metadata" can never trigger.
* Fix: add `invalidate(provider_id)`, called by the key routes, and the test `key_replace_takes_effect_without_restart`.

### Metering and pool behaviour

**M9. Metering can still be bypassed in code, and doctor's metered path changes behaviour** (`ir`, `code`, `zoom`)
* Lines 204, 378, 381, 405, 408.
* `build_with_store` and `HttpLlm::from_config` stay `pub` (`llm.rs:515-548`). HUB-1 tests only pool members.
* Doctor wrapped in `SwappableLlm` now hits `risk_notice::check` (`llm.rs:470-472`). When `doctor_store` is `None` (`main.rs:756`), nothing is metered, and after migration doctor gets a 401.
* Fix:
  * Make those constructors `pub(crate)`, or add a source-sweep invariant.
  * Define doctor's pool, its risk-notice handling and its no-store case.

**M10. The pool cannot build CLI members other than the configured one** (`zoom`, `design`, `comp`)
* Lines 129, 184, 191, 202, 270.
* `CliLlm::from_config` builds only `cfg.llm.provider`, with that CLI's `cli_command`, `cli_model` and `cli_config_dir` (`cli_llm.rs:1627-1653`). `for_probe` (`:1659-1673`) shows that these overrides apply only to the selected CLI.
* Fix: add `CliLlm::for_id(cfg, id)` following `for_probe`, or limit pool CLI members to the default CLI this round.

**M11. A non-default `HttpLlm`'s fallback list sends the default provider's model ids to another provider** (`design`, `zoom`, `comp`)
* Lines 162, 192, 204.
* `HttpLlm::chat` retries `self.models` (`llm.rs:120-121, :385-388`). A failing Groq call would retry Groq with OpenRouter model ids.
* Fix: non-default members get no fallback list, or their own. Fallback never changes provider. Add a test.

**M12. `audit_identity` and the egress host are undefined for a multi-provider pool** (`code`, `comp`)
* Lines 196, 206.
* `agent.rs:875-876` logs `self.llm.audit_identity()` on every audit row, `app.rs:1611` branches on it, and `llm.rs:488` takes the egress host from `current()`. Routed turns would be logged under the default provider.
* Fix:
  * Record egress against the `pid` client actually called.
  * Define the pool's identity.
  * Add the test `audit_row_names_routed_provider`.

**M13. Cassette record and replay are bypassed by non-default members** (`design`, `code`)
* Lines 184, 191, 202, 204.
* `HERON_CASSETTE` is applied only inside `build_with_store` (`llm.rs:521-553`). Replay would make live calls with real keys from eval nodes.
* Fix: wrap every member, or refuse non-default providers when a cassette is set.

**M14. The call-site lists are incomplete** (`code`, `zoom`)
* Lines 137, 207, 277, 345, 381, 408.
* `sources.rs:706-707` (mail and document digestion, a background call) and `memory.rs:568` (a `ChatRequest` literal, which should be tagged summarise) are missing. There are nine literal sites, not seven.
* `ChatRequest` derives `Default`, so the cost of a new field is overstated.
* Fix: add these sites to the P7 and R2 tagging lists and their tests.

**M15. The CLI rate-limit cooldown fires only for opencode-format errors** (`code`)
* Lines 228, 380, 407.
* `ErrorClass::Limit` comes only from opencode JSON (`cli_llm.rs:1435, :1456-1460, :2548`). The other CLIs take the prose path `names_a_provider_limit` (`:2553-2554`).
* Fix: hook both branches, and test one opencode and one non-opencode case.

### Routing and cross-doc

**M16. The limited-provider rule contradicts itself, and the precedence order overrides AR rules 2 and 3** (`struct`, `design`, `comp`, `zoom`)
* Lines 86, 101-103, 258-265, 274, 282.
* CUJ 2 says the call "waits or uses the configured fallback", but no such fallback field exists. §9 says "quick tier on the default provider", which is ill-defined once cells are refs. CUJ 5 says "never move silently to another provider". P10F has no tiers.
* The reroute target is not re-checked against the subscription hold.
* Task refs come ahead of `routing="off"` and the budget-spent rule. Rule 4 is evaluated ahead of rule 3.
* The "1a, 1b, 1c" numbering does not match the four new items in the list.
* Fix:
  * Pick one behaviour (waiting fits the line-60 non-goal).
  * Re-apply the hold and key checks to any reroute.
  * State and justify whether owner refs override routing-off and the budget rules.

**M17. The auto-router amendment is incomplete** (`design`)
* Lines 272-279.
* It does not say how `deep_left` matches usage rows once cells are `provider:model` refs (`heron-auto-router.md:283, :541`).
* AR's Non-Goal "Routing between providers" (`heron-auto-router.md:77`) is not reversed.
* Fix: add both to the amendment text.

**M18. The umbrella glossary contradicts C1 on model refs** (`struct`, `comp`)
* Lines 63, 137-139, 240; `heron-model-hub.md:59`.
* The umbrella says refs replace `ChatRequest.model` and `Agent.model_pin`. C1 keeps strings and keeps job pins bare.
* Fix: add a glossary correction to the umbrella's DOC amendments.

**M19. C3 (bots) expects an interface that C1 rejects** (`design`)
* Lines 62, 201-204, 253, 344; `heron-bots.md:268, :443`.
* C3 wants a metered `Arc<dyn Llm>` per ref. C1 keeps the pool private, and `ModelRef` has no serde form for kv `agent_profiles`.
* Fix: specify the C3-facing API and the serde text form, and note the amendment to heron-bots.md.

### Migration, schema and Work units

**M20. Migration is underspecified: no done-marker, a Keychain read at every start, Linux, CLI defaults, partial failure** (`comp`, `zoom`, `code`, `ir`)
* Lines 69-71, 91-92, 150-162, 166, 364, 377, 404.
* With no marker, "run once at start" means every start probes the Keychain. That contradicts the NFR at line 364 and the `FORBID_SECRET_READS` pattern (`config.rs:13, :857-859`; `llm.rs:102-104`).
* On Linux, `store_vault_only_secret` always bails (`config.rs:921-925, :965-967, :980-981`). Migration then retries forever, and the legacy `secrets.json` path stays live.
* A legacy key with a CLI default would silently switch the owner to metered HTTP.
* A non-loopback `http://` legacy host can never be confirmed.
* The `demo` and `HERON_BASE_URL` (`config.rs:578`) cases are undefined.
* Step order can strand state: the legacy key is deleted before the config row and `default_provider` are written. The slug rule and two-process concurrency are also undefined.
* Fix:
  * Add a kv marker `provider_keys_migrated`, checked before any secret read.
  * Order the steps: config, then vault plus verify, then delete. Make every step idempotent.
  * Define the Linux behaviour.
  * Never change a CLI default.
  * Add tests: `second_start_reads_no_secret` and `migration_is_idempotent_after_partial_failure`.

**M21. Schema-step coordination is a note, not a dependency, and P1 omits the fingerprint re-pin** (`ir`, `code`, `design`, `zoom`, `comp`)
* Lines 69, 213-222, 279, 374, 402.
* "OQ2 reservation recorded" cannot be checked by a machine.
* AR R2 still says `to_v4` (`heron-auto-router.md:584`). Self Evolution numbers its step "at merge time" (`heron-self-evolution.md:195`). `agent-link.md:629` (U7) also claims a step.
* `the_schema_cannot_change_without_a_new_version` is pinned to `(7, "b017f4a4575c523d")` (`store.rs:3009-3014`), and `ON CONFLICT(day, model)` (`store.rs:2226`) must change.
* Fix:
  * Make the sibling schema units depend on C1 P1.
  * Add a collision grep to P1's check.
  * Have P1 state the re-pin and the conflict-key change.

**M22. Scopes are not disjoint and overlapping units are unordered** (`ir`)
* Lines 375-376, 381, 385, 408, 412; `heron-auto-router.md:478, :639`.
* P7 (`src/**`) and P10 (`src/router/**`) overlap and are unordered.
* AR R2 edits `store.rs`, `llm.rs` (`ChatResponse.fell_back`, which contradicts line 200), `cli_llm.rs` and `usage.rs`, all of which C1 also edits.
* P2 edits `src/lib.rs`, which is outside its scope.
* `TaskKind` is claimed by P4, P7, P10 and R2. P7's held-subscription test needs `[models]` resolution before the router exists, which would be a second router.
* Fix:
  * Put `pub mod providers;` in a pre-step.
  * Define `TaskKind` once, in P2.
  * Order P7, P10 and R2 explicitly.

**M23. Several checks can exit 0 before the work is done** (`comp`, `ir`, `code`, `zoom`)
* Lines 389-398, 402-413; `heron-model-hub.md:165`.
* Line 390 says surviving mutants in `key_allowed`, `ModelRef::parse`, `tool_model_ref`, `rates::parse` and `key_vars_passed` block merge, but only P11's aggregate `--fail-under 70` runs. P2 has no per-unit grading.
* PT-1 results are not a checked artifact.
* DOC's check does not grep the auto-router amendment.
* The checks unset only `OPENROUTER_API_KEY`, so a real `GROQ_API_KEY` or `OPENAI_API_KEY` in the environment can change results or reach real hosts.
* `require-tests.sh` checks the whole of `--lib`, which is wider than each unit's run filter. A named test can exist without being run in its unit (for example P4's `llm::` filter).
* P9 omits clippy. P11 omits `cargo build --features desktop` (precedent `.skein/graph.json:1223`), and `bridge.rs:576` uses `api_key_env`.
* Fix:
  * Per-function testteeth gates on P2, P6 and P12.
  * Commit PT-1 as an artifact.
  * Add an amendment grep to DOC's check.
  * Inject the env getter into tests.
  * Match the require-tests filter to each unit's run filter.

**M24. Rate-book semantics are incomplete** (`comp`, `design`, `zoom`)
* Lines 106, 225-236, 293, 409.
* Not stated:
  * the unit of `limited_until` (OpenRouter sends ms, `retry-after` is in seconds);
  * whether a later success clears it;
  * when `hits_today` increments;
  * the definition of "month";
  * the tie order;
  * the HTTP-date form of `retry-after`.
* `x-ratelimit-limit-*` is parsed but never stored.
* Fix: state all of these, and add the limit fields (see B8).

**M25. The provider-key routes have contradictions and missing schemas, and Test can report "Works" for a bad key** (`comp`)
* Lines 78-80, 119, 143-144, 293-299, 306, 365.
* `GET /api/provider-keys` returns `bound_host`, but that value lives only in the vault, and the doc also promises zero Keychain reads. The kv metadata at lines 78 and 144 does not agree with itself.
* The `/models` and `POST /api/models` response shapes are missing, and no route reads `[models]` back.
* OpenRouter's `/models` is public, so a wrong key still shows "Works, N models".
* Fix:
  * Put `bound_host` in the metadata.
  * Give full schemas.
  * Use an endpoint that requires a key for Test, and give the status-to-message mapping.

**M26. Threat-model mechanisms are traced to invariants that do not test them** (`struct`)
* Lines 51, 316, 320, 334, 364, 366.
* Row 320 cites PRV-2 for "migration deletes the file copy", but PRV-2 never runs migration.
* The 1 h clamp, "never blocks owner turns", "no Keychain read at start" and PG3 (no spawn) have no named tests.
* Fix: name those tests and add them to the invariants table.

---

## 🟢 Nits

1. **Invariants preamble does not match the table** (`struct`; lines 329 vs 336, 339, 340). PRV-7 and PRV-8 are lib tests too. PRV-4, 7 and 8 have no twins and are not marked exempt.
2. **External ids used without definition** (`struct`, `comp`; lines 39, 42, 60-69, 112, 141, 259-263, 318, 389-398): E6, G0, G1, G3, HUB-n, AR rule numbers, gate G, SE D4/D7, X1, C2-C5, PT-1, kv, skein, testteeth, genesis, EVE. Add an "External references" list or a "Prototype checks" section, as the sibling docs do.
3. **CLI egress identity** (`comp`, `zoom`, `code`; lines 206, 378): `CliLlm::audit_identity` returns the bare `spec.id` (`cli_llm.rs:2339-2342`). Say that the pool adds the `cli:` prefix.
4. **`CallOrigin.task` is recorded nowhere** (`comp`; lines 31-32, 207).
5. **`BoundHost` shape is undefined** (`comp`, `struct`; lines 28, 143, 166, 168, 172). `bound.host == "openrouter.ai"` conflicts with the `scheme://host[:port]` definition. Expected outcomes for trailing-dot and IDN hosts are not given.
6. **`detect_installed(path)` ignores `command_override`** and saves no sandbox set-up (`comp`, `code`; lines 244-245, 380). Reuse `resolve_binary`.
7. **Key prefixes are not validated on Save** (`comp`; line 112).
8. **Swift file list is incomplete** (`ir`, `code`; line 382): `ManagedCoreClient.swift`, `PreviewCoreClient.swift`/`PreviewData.swift` and the test files are missing.
9. **Which `redact_secrets` is meant** (`code`; lines 375, 403): `util.rs:66` or `cli_llm.rs:1403`. The `util` patterns lack `gsk_` and `xai-`.
10. **New routes are not added to `OWNER_ONLY_ROUTES`** in P7 (`code`; lines 301, 381).
11. **P9 omits clippy** (`ir`; lines 398, 410).
12. **P10F/P10W have no table rows** (`ir`; lines 281-285). They are also covered by B7.
13. **P4 should list E6 directly** (`ir`; line 405).
14. **Wrong citation** (`ir`; line 201): `sources.rs:947` is a `swap` caller, not `new`. The only `new` caller is `app.rs:772`.
15. **P8 grep count** (`ir`; line 409): use `sort -u` before counting.
16. **No named fake HTTP server for P4's tests** (`code`; line 405). Reuse the axum-on-`127.0.0.1:0` pattern at `telegram.rs:2037-2042`.
17. **Unit order** (`comp`; lines 384, 411-412): P12 sits between P9 and P10. Line 308's decoding defaults are unspecified.
18. **YAGNI** (`zoom`; lines 61, 130, 226): rate-snapshot header parsing is ahead of need, and multiple custom rows exceed the umbrella's single "Custom".
19. **Routing pickers do nothing until R2 or P10F lands** (`design`; lines 157, 306). Hide them until then.
20. **Small consistency points:**
    * env-key providers show "No key" in the tab (line 147);
    * the meaning of `[llm] base_url` for a registry default (line 156);
    * the loopback set differs from `is_loopback_host` (`store.rs:731-734`) (line 166);
    * E6 versus `server.rs:~2073` ownership (line 39);
    * CUJ 1's JSON omits `needs_confirm` (line 78).
21. **`secrets.json` copies survive in APFS and Time Machine snapshots** (`design`; line 320). Tell owners to rotate the key. The downgrade note should say that `heron restore` loses writes made after the upgrade.
22. **Heading capitalisation** (`struct`; lines 310, 327): "Threat model" and "Security invariants" are lower-case. Fix across all sibling docs or accept it as house style.

---

## Traceability matrix

| ID | Focus area | zoom | comp | design | struct | ir | code |
|---|---|---|---|---|---|---|---|
| B1 | key to bound host; desktop-only routes | M | B | B | . | . | B |
| B2 | key/provider selection; PRV-5 | B | B | M | . | . | M |
| B3 | keys in files; legacy writers/readers | B/M | B | M | . | B | M |
| B4 | key to bound host (from_config send site); pool | B | M | M | . | M | M |
| B5 | Work units runnable (build order) | . | M | . | . | B | . |
| B6 | Work units runnable (fixtures) | . | . | . | . | B | M |
| B7 | auto-router dependency | M | M | . | . | B | . |
| B8 | cross-doc contract (Self Evolution) | B | . | M | . | . | . |
| M1 | env-key binding | M | M | M | M | . | . |
| M2 | metering never bypassed (embed) | M | M | M | M | M | M |
| M3 | every send site gated; egress | . | . | N | M | M | . |
| M4 | keys never in logs/transcript | . | . | N | M | M | N |
| M5 | key to bound host (proxy) | . | N | M | . | . | M |
| M6 | key to bound host (custom rows) | N | M | M | . | . | . |
| M7 | keys never in egress (shell env) | N | . | . | . | . | M |
| M8 | revocation takes effect | . | M | . | . | . | M |
| M9 | metering never bypassed (pub ctors, doctor) | N | B | . | . | M | M |
| M10 | pool correctness (CLI members) | M | M | M | . | . | . |
| M11 | pool correctness (fallback list) | N | M | M | . | . | . |
| M12 | metering/audit attribution | . | M | . | . | . | M |
| M13 | key egress from eval (cassette) | . | M | M | . | . | N |
| M14 | metering/routing coverage | N | . | . | . | . | M |
| M15 | rate state (CLI limits) | . | . | . | . | . | M |
| M16 | auto-router dependency (precedence) | N | M | M | M | . | . |
| M17 | auto-router dependency (amendment) | . | . | N | . | . | . |
| M18 | cross-doc (umbrella glossary) | . | N | . | M | . | . |
| M19 | cross-doc (bots) | . | . | M | . | . | . |
| M20 | migration safety; no Keychain at start | M | M | M | . | M | M |
| M21 | schema step safety and coordination | N | N | N | . | M | M |
| M22 | Work units scopes and order | . | . | . | . | M | . |
| M23 | Work units checks exit 0 only when done | N | M | . | . | M | N |
| M24 | rate-book semantics | N | M | M | . | . | . |
| M25 | route schemas; Test correctness | . | M | . | . | . | . |
| M26 | invariant traceability | . | . | . | M | . | . |

Legend: B, M and N are the severity that lens proposed. "." means not raised. The consolidated severity is the highest severity proposed by any lens with code evidence, except where noted in the finding.

## Dismissed or downgraded
* `design` #15 (no structural send-site guarantee) was proposed as a Nit. It is raised to Major in M3 because `struct` and `ir` raised the same gap as Major.
* `zoom` M2 suggested YAGNI-removing confirm-host. That is kept as one option inside B1, not as a separate finding.
* The send-site inventory is otherwise confirmed: `design` grepped `src/` and found only `llm.rs:141` and `server.rs:2076` sending provider keys today. The five send sites at lines 170-174 therefore cover the existing code. The risks are in the new paths (B4, M3, M5).

# Goldfish review ledger: heron-providers.md (C1)

Resolution of `consolidated_review_report.md` (8 Blocker, 26 Major, 22 Nit). The doc was rewritten in place. Its Status line now reads "Draft, revised after Goldfish review".

## Totals

| | Count |
|---|---|
| Fixed | 53 |
| Partly fixed | 1 |
| Contested | 2 |

New owner questions: OQ3 (env keys need `HERON_API_KEY_PROVIDER`), OQ4 (keys on unknown hosts are not migrated), OQ5 (X4 against Self Evolution's "switch any session"), OQ6 (task refs against `routing=off` and the budget).

## Ledger

| id | decision | what changed / why contested |
|---|---|---|
| B1 | PROPOSE FIX | **Routes.** All new routes go into `server::OWNER_ONLY_ROUTES` and are wrapped by `server::owner_only` (loopback peer, U.R). The X5 residual is stated in §10 and in the threat-model "What remains" column. **Confirm-host is removed** (YAGNI): a legacy key on an unknown host is no longer migrated (OQ4), so `needs_confirm`, its route and its UI are gone. **PUT** always replaces base and key together, and Custom requires both. **PRV-7** now tests route classification and refusal of a non-loopback peer. It no longer claims a desktop proof. |
| B2 | PROPOSE FIX | **Mechanism.** The provider is no longer parsed from `ChatRequest.model`. Code sets it in the task-local `CALL_ROUTE.provider`, and requests always carry a bare model (§2). A stored `groq:x` goes to the default provider. **Tests.** `stored_pin_with_provider_prefix_never_selects_provider` is in P4. PRV-5 now covers the stored path. **Text.** Line-268 wording fixed: job pins are not refs. |
| B3 | PROPOSE FIX | **Readers.** Every `api_key()` caller is listed with its replacement (§3 table). Presence checks read kv metadata, so `taking_background_work_does_not_read_a_secret` stays green. **Writers.** `/api/settings` refuses `api_key` after migration. The web UI is fixed by the new unit P14. Slint gets the refusal, because Slint is a non-goal. **Migration.** It is one-shot (kv marker), idempotent, and never overwrites an existing key. **Env.** `llm.api_key_env` is retired through `api_key()` once `default_provider` is set. **Tests** added: `settings_api_key_refused_after_migration`, `legacy_key_written_after_migration_is_not_bound`, `unattended_http_not_held_after_migration`. |
| B4 | PROPOSE FIX | `App` uses `with_pool` and `swap_pool`, so a rebuild keeps every member. `from_config` is `pub(crate)` and reads `provider_key(default)`. `new` and `swap` take their id from `audit_identity`. Tests `swap_pool_keeps_members`, `settings_change_keeps_pool_members` and `settings_rebuild_keeps_bindings` added. |
| B5 | PROPOSE FIX | `RateSink` is defined in P2 (`providers/rates.rs`). There is now one API, `sink.limited_for(900)`, called on both CLI branches. Order: P2, then P6, then P4. |
| B6 | PROPOSE FIX | New unit P13 (`tests/**`) re-records the fixtures and moves the `api_key` post. P8 now lists the Swift decoder tests and fixtures. |
| B7 | PROPOSE FIX | **Structs.** The amended `Inputs` and `Decision` are written out (model ref, `Cow` reason, `wait`, job pin, taint, `select`). **Refs.** Model refs live only in `[models]` and bot profiles; tier cells stay bare. **Order.** "R2 depends on C1.P1, P4, P7, P10" is in the amendment. **Fallback.** P10F and P10W are rows gated on U.GATES lines. P11 no longer depends on routing. |
| B8 | PROPOSE FIX | C1 now builds `providers::held_for`, which merges both existing holds, and `providers::select_provider` to SE's contract, plus X4. `RateSnapshot` gains `limit_requests` and `limit_tokens`. The taint conflict with SE §7 goes to OQ5 and the umbrella fixes. |
| M1 | PROPOSE FIX | Per-row env vars are dropped. `HERON_API_KEY` needs `HERON_API_KEY_PROVIDER` and binds to a registry row's fixed base, never to Custom (OQ3). The precedence is stated. |
| M2 | PROPOSE FIX | `embed` goes to the default provider's member and is metered with a usage row and an egress row. PRV-4 covers it (`embed_is_metered`). |
| M3 | PROPOSE FIX | Source guard `only_key_gate_attaches_keys` (PRV-1b), with allowlist `oauth.rs:532`. The redirect case is a PRV row with a twin. Admin sends write egress rows. `models_list_calls_bound_host_only` added. The `needs_confirm` case is gone (B1). |
| M4 | PROPOSE FIX | `BoundKey` gets a redacting `Debug` and no `Serialize`. PRV-2 covers `Debug`. PG2 is narrowed to the paths a key can actually reach, with transcript coverage through scrubbed error text. |
| M5 | PROPOSE FIX | `.no_proxy()` for loopback bases; the remote https proxy policy is stated. Test `loopback_key_never_sent_through_env_proxy`. |
| M6 | PROPOSE FIX | One Custom row, so no slugs and no collision with `custom-cli`. Its base path prefix is bound, userinfo is refused, and the base is held only in the vault. |
| M7 | PROPOSE FIX | `env_allowed` refuses every key variable and `HERON_API_KEY_PROVIDER`. PRV-3 is extended with `shell_never_sees_registry_key_vars`. |
| M8 | PROPOSE FIX | `invalidate(pid)` is called by the key routes. Test `key_replace_takes_effect_without_restart`. |
| M9 | PROPOSE FIX | Constructors become `pub(crate)`, enforced by the `only_the_pool_builds_clients` grep guard (umbrella HUB-1). `doctor_pool` is defined: it opens the store, respects the risk notice, and is metered. |
| M10 | PROPOSE FIX | `CliLlm::for_id`, following `for_probe`. Overrides apply only to the configured CLI. |
| M11 | PROPOSE FIX | Non-default members get no fallback list. Test `fallback_never_changes_provider`. |
| M12 | PROPOSE FIX | Per-member identity and egress host. `audit_identity` follows `CALL_ROUTE`. Test `audit_identity_names_routed_provider`. |
| M13 | PROPOSE FIX | Every member is wrapped in `Cassette`. In replay, one replay member serves every provider. Test `cassette_replay_makes_no_network_call_for_any_provider`. |
| M14 | PROPOSE FIX | Nine call sites, including `sources.rs:706` and `memory.rs:568`, are listed and tagged. The `Default` remark is corrected. |
| M15 | PROPOSE FIX | Both limit branches call the sink. Tests cover opencode and prose. |
| M16 | PROPOSE FIX | One behaviour: `select_provider` picks a fallback, or the call waits or is held. Owner chat is never re-routed. The hold check is applied to targets. Owner refs against `routing=off` and the budget is OQ6. The numbering is fixed (1a-1c). |
| M17 | PROPOSE FIX | Added to the amendment text: `deep_left` matched by (provider, model), and AR's non-goal at `:77` reversed for owner refs. |
| M18 | PROPOSE FIX (already in umbrella) | The revised umbrella glossary already says `ChatRequest.model` keeps its type and job pins stay bare. C1 now matches it. |
| M19 | PROPOSE FIX | The C3-facing API is `SwappableLlm::routed(ref) -> Result<Arc<dyn Llm>>`, metered. `ModelRef` serialises as `provider:model` text. C3's assumed ids are listed as an umbrella fix. |
| M20 | PROPOSE FIX | Kv marker read before any secret. Steps are ordered and idempotent, under `lock_file`. Linux is defined (no migration). The CLI default is never changed. `HERON_BASE_URL` and `demo` are defined. Unknown or http hosts are not migrated. Tests `second_start_reads_no_secret` and `migration_is_idempotent_after_partial_failure`. |
| M21 | PROPOSE FIX | P1 depends on the U.GATES line and greps it, plus a collision grep. The fingerprint re-pin and the new conflict key are stated. Sibling docs' dependency on C1.P1 is an umbrella or sibling fix. |
| M22 | PROPOSE FIX | `lib.rs` is implicitly in scope (umbrella preamble). `TaskKind` is defined once, in P2. Order P7 → P10 → AR R2 is stated. P7's held test uses `held_for` directly, with no routing. |
| M23 | PROPOSE FIX | Per-unit testteeth on P2, P6 and P12. PT-1 artifact (P0, greps 11 lines). Env getter injected. `require-tests` selections match each unit's run filter. P9 gets clippy, and P11 gets `cargo build --features desktop --bins`. DOC's grep for the amendment is an umbrella fix (U.DOC already greps `heron-providers.md` in the AR doc). |
| M24 | PROPOSE FIX | Units (seconds), the clear rule, when the hits counter increments, the month definition, the tie order and the `retry-after` HTTP-date form are stated. Limit fields are added. |
| M25 | PROPOSE FIX | `base` is in metadata. Full route schemas are given, plus `GET /api/models`. Test uses a key-requiring endpoint (OpenRouter `/key`, to be verified) and the status-to-message mapping. |
| M26 | PROPOSE FIX | Mechanism tests are named (the Security invariants footer). The migration file-copy deletion is traced to `migration_removes_legacy_copies`. |
| N1 | PROPOSE FIX | The preamble now says which rows are lib tests. Twins are added for PRV-4 (`weakened_meter_turns_red`) and PRV-9. PRV-7 and PRV-8 are plain checks of one function, with no sweep, so they have no twin. |
| N2 | PROPOSE FIX | "External references" and "Prototype checks" sections added. |
| N3 | PROPOSE FIX | The pool adds the `cli:` prefix. |
| N4 | PROPOSE FIX | The task is recorded in the egress `surface` (`model:<task>`). |
| N5 | PROPOSE FIX | `Base` is defined (scheme, host, port, plus path for Custom). Trailing-dot and IDN outcomes are given. The `/credits` check moved to `authorized`. |
| N6 | PROPOSE FIX | `detect_installed` uses `resolve_binary` with the override. The "saves sandbox set-up" claim is dropped. |
| N7 | PROPOSE FIX | The prefix is checked on Save as a warning only. |
| N8 | PROPOSE FIX | The Swift file list is completed. |
| N9 | PROPOSE FIX | `util::redact_secrets` (`util.rs:66`) is named. Prefix coverage is U.G3's job. |
| N10 | PROPOSE FIX | `OWNER_ONLY_ROUTES` is used in P7 (`every_route_is_classified` named). |
| N11 | PROPOSE FIX | P9 gets clippy. |
| N12 | PROPOSE FIX | P10F and P10W rows added. |
| N13 | CONTEST | The revised umbrella makes E6 the `/credits` host check only (commit 9cd4eddb). `llm.rs:138` is C1's own work, so P4 needs no E6 dependency. |
| N14 | PROPOSE FIX | Cite corrected: `sources.rs:947` is a `swap` caller. |
| N15 | PROPOSE FIX | P8 counts with `grep -oE … \| sort -u \| wc -l`. |
| N16 | PROPOSE FIX | P4 names the axum-on-`127.0.0.1:0` pattern (`telegram.rs:2037-2042`). |
| N17 | PROPOSE FIX | Unit order is stated above the table. The `ProviderStatus` decoding defaults are given (`false`). Table rows are in build order. |
| N18 | PARTLY FIXED | Several Custom rows are deferred (one row). Rate-header parsing is kept, because Self Evolution's 80%/95% warnings need limit and remaining figures (B8). |
| N19 | PROPOSE FIX | The Routing group is hidden until `routing_wired`. |
| N20 | PROPOSE FIX | **Env keys** show "from environment". **`base_url`** meaning is defined. **Loopback set** aligned with `is_loopback_host`. **E6 ownership** follows the umbrella. **CUJ 1 JSON** fixed (`needs_confirm` is gone). |
| N21 | PROPOSE FIX | The upgrade notice tells the owner to rotate keys that were ever in a file. The downgrade note says writes made after the upgrade are lost. |
| N22 | CONTEST | "Threat model" and "Security invariants" are the exact heading names the child-doc brief requires, and every sibling doc uses them. This is house style. |

## Umbrella fixes, for the umbrella owner

* **C1 unit list.** C1 now has 17 rows: P0, P1-P14, P10F and P10W (P10F and P10W only on the fallback path). Build order: Phase 1 = P0-P7, P12, P13, P14; Phase 2 = P8, P9; Phase 3 = P10, or P10F and P10W. The size count goes from "C1 12" to 15 on the main path (P0-P14).
* **`needs_confirm`.** Core concepts lists a key's `needs_confirm` as an owner switch. It no longer exists (B1 / OQ4).
* **Self Evolution §7.** It says switching applies to "any session, tainted or not", which conflicts with X4 (OQ5). It also says the model hub owns `select_provider` and `held_for`, which C1 now builds. SE14 should depend on C1.P2 and C1.P7.
* **heron-bots.md assumed ids.** `ModelRef` = C1.P2. Metered client per ref = C1.P4 (`SwappableLlm::routed`). Provider and model list route = C1.P7 (`GET /api/provider-keys/{id}/models`), not P5.
* **Sibling schema units.** AR R2's schema step and SE's failure-log step should depend on C1.P1 and on their own U.GATES lines (M21).
* **U.GATES line formats** that C1 checks: `STEPS: v8 reserved for C1.P1`, `AR: approved`, `AR.R1: merged <sha>`, `AR: rejected`, `AR: gate failed`.

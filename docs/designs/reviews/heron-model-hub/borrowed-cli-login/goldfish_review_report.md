# Resolution ledger: C2 `heron-borrowed-cli-login.md`

This ledger answers each finding in `consolidated_review_report.md`. The revised doc is `docs/designs/heron-borrowed-cli-login.md`, Status "Draft, revised after Goldfish review".

Totals: 38 findings. 36 fixed (5 of them in part). 2 contested (NI-2 and NI-7, in part). 5 product calls added as Open Questions.

## Blockers

### BL-1: Owner gate for B0 — PROPOSE FIX (fixed)

* Owner decisions are now per-CLI lines in `gates.md`: `C2-OWNER <cli>: DIRECT|STATUS|STOP <date> report-sha256:<hex>`.
* They are needs-human, and no node's blast radius includes `gates.md`. The SHA-256 binding means an approval is void if the report is edited afterwards.
* The report holds only the drafter's `Spike` recommendation.
* B1 greps for a non-STOP line. B2a and B2b grep their own CLI's DIRECT line.
* STOP covers Open Question 1's "stop after B0".
* An agent in an unrestricted session could still write the file. This is listed as residual T12.

### BL-2: Token reachable through `&App` — PROPOSE FIX (fixed)

* The holder is now a module-private static, not an `App` field.
* `OwnerGate`, the readers, `with_token` and the secret types are `pub(in crate::borrowed)`.
* Only `router`, `direct_llm`, `DIRECT_PROVIDERS`, `direct_permitted` and `BorrowedHost` are public, so the compiler enforces the boundary.
* CRD-4 is now a second line of defence. It checks the public item list, `OwnerGate` construction only in `routes.rs`, and no `pub use` outside `src/borrowed/`, with a weakened twin.

### BL-3: CRD-4 scan rules — PROPOSE FIX (fixed)

* The crate-wide name scan is removed. The scan now covers only `src/borrowed/*.rs`, with comments stripped, so `src/bin/desktop/models.rs:30` and B3's amended comments are out of its scope.
* The `crate::borrowed` matching rule is dropped.

### BL-4: Ungated spike, and the request sent before acceptance — PROPOSE FIX (fixed)

The spike now has three modes:

| Mode | What it does |
|---|---|
| `--self-test` | Fixtures only. This is all the B0a node runs. |
| `--probe` | Live read, no network. Needs a terminal and the owner typing the CLI id. |
| `--send-one-request` | One provider request. Needs a terminal, the owner-written `C2-SPIKE-CALL` gate line, and a Terms URL in the report. |

* Terms are read first: B0 step 1, drafted in B0b before the probe.
* B8 strips the example to `--self-test` once B0 is done.
* The "Allow" advice is kept.
* T8 now notes that the test request is itself one instance of the ban risk.

## Majors

### MA-1: "Desktop only" is not enforced — PROPOSE FIX (fixed)

* Added a native secret. It is generated per start in `start_native_endpoint` and given only in `endpoint_line` (`server.rs:370`), never in the web UI URL (`:360`).
* Borrowed routes require it, plus `owner_only` (loopback peer) and `OWNER_ONLY_ROUTES` (U.R).
* T2 is rewritten: the web UI, XSS, a local process holding the link, and a second core are all refused.

### MA-2: Where `token_ok` comes from — PROPOSE FIX (fixed)

* The gate re-checks `x-heron-token` and `x-heron-native` in constant time inside the handler.
* CRD-3 is now a route-level test in `server.rs` with real headers.

### MA-3: Scrub after revoke — PROPOSE FIX (fixed)

* `scrub` takes the values captured for this call, so revoke no longer empties what it scrubs against.
* The adapter order is fixed to scrub, then the state event.
* CRD-6b includes a canned 401 that echoes the token.

### MA-4: Builder and call sites — PROPOSE FIX (fixed)

* There is now one builder: `build_with_store` calls `borrowed::direct_llm`. It needs no holder argument, because the holder is module-private.
* All call sites are listed: `app.rs:740`, `:886`, `:1241` and `main.rs:756`.
* `heron doctor` and other cores get the named "Mac app only" error.
* Cassette wrapping is stated, and the cite corrected to `llm.rs:605-614`.

### MA-5: Codex account id and API key — PROPOSE FIX (fixed)

* The Codex account id may be held, as a `SecretValue`, only when B0 shows the call needs it, and only in Direct mode.
* The three never-held lists are made identical: Non-Goals, `parse.rs` and CRD-10.
* An API key is never kept or sent. Status shows "API key login: not supported for borrowing".

### MA-6: Switch state machine — PROPOSE FIX (fixed)

* Added the §2 state table, with the pure function `state::next` and the test `state_table_matches_doc`.
* Added a gate-free, downgrade-only `force_down`, guarded by CRD-14.
* The "restricted" heuristic is replaced by `ProviderRefusesThirdParty`, whose pattern comes from the B0 report.

### MA-7: Route contracts — PROPOSE FIX (fixed)

* §2.1 gives request, response, status codes, error strings and audit rows for every route, including `direct_allowed`.
* The contract is pinned by `borrowed_get_has_exact_contract_keys` and the Swift test `test_borrowedStatusDecodesExactKeys`.

### MA-8: Untested leak surfaces — PROPOSE FIX (fixed in part)

* Fixed:
  * `set_sensitive(true)` is required, with the test `header_is_sensitive`.
  * `Debug` of a built request is tested in CRD-6a.
  * The risk-notice refusal is added to CRD-12.
  * Memory and panics are moved to T3's residuals, with reasons.
* Contested: the "capture `tracing`" part. Heron has no `tracing` dependency (`Cargo.toml`, grep), and the `Debug`/sensitive tests cover the HTTP libraries' debug output.

### MA-9: `token_for_use` signature and zeroing — PROPOSE FIX (fixed)

* `with_token(cli, now, |access, account| …)` runs under the lock and releases it before any `.await`.
* Reads go through `get_secret` into `SecretBytes`, and parsing goes into fixed structs.
* What stays un-zeroed is listed in T3.

### MA-10: Test seams — PROPOSE FIX (fixed)

The doc now names these seams:

* `load_from_bytes(&OwnerGate, …, now)`;
* `classify_auth_failure(…, now, skew)`;
* `with_transport` under `#[cfg(test)]`;
* `FileFacts` instead of `Metadata`, with the directory case tested.

The private-item CRD rows are now lib tests in `src/borrowed/`, written in the same unit as the code, so B4 needs no seam. No `App` seam is needed now that the holder is module-private.

### MA-11: CRD-1 can never fail, and wording about the Refused set — PROPOSE FIX (fixed)

* CRD-1 now asserts membership: the four paths are in the set, the shell profile denies them, and each CLI profile denies every other CLI's folders.
* It builds through `ReadRoots::of(cfg)`, and has the twin `crd1_weakened_refused_set_turns_red`.
* The Problem and T1 now state that CLI profiles reopen their own folders, and that the claude-cli profile allows `~/Library/Keychains` (`sandbox.rs:521-539`).

### MA-12: The port deny depends on egress — PROPOSE FIX (fixed)

* CUJ 4 and T1 now name the real protection: the token lives only in memory, and the native secret is only in the Mac app.
* The port deny is noted as applying only when egress is not open (`shell.rs:65-72`).
* CRD-3 covers this regardless of the egress setting, so no extra egress sweep is added.

### MA-13: DAG edges — PROPOSE FIX (fixed)

* Edges are now fixed: B1 ← B0d; B3 ← B1; B2a ← B3, U.RISK-X2; B2b ← B2a; V ← B2b, B4, B5, B6, B8.
* "Skipped" is defined: if the CLI's owner line is not DIRECT, the unit changes nothing and its check passes through the `else` branch.
* The "before adapters" test is now per CLI (`direct_llm_none_for_cli_without_adapter`).
* CRD-12 and the other adapter rows are split per CLI.
* The B2 checks now run `--lib --bins` and clippy.

### MA-14: B0b check and Keychain account — PROPOSE FIX (fixed)

* Added fixed `Const` lines and a `## Terms` section with provider URLs, both grepped.
* Added email and UUID negative greps.
* The Keychain account may be resolved at runtime with `getpwuid`, and is never written into the report.
* The hand-run search now uses a unique middle substring of the token.

### MA-15: Ban-risk wording, criterion (i), Claude terms — PROPOSE FIX (fixed)

* There is now one canonical statement in the Overview. Other mentions are renamed "disclosure and consent controls".
* Criterion (i) allows only publicly documented headers, each listed with its source.
* The owner is named as the decider. Ambiguous terms mean STATUS.
* Re-check triggers are added.
* The Claude restriction is stated as unverified reviewer recollection, to confirm in B0, with "likely STATUS" if it holds.
* Added `ProviderRefusesThirdParty`, which never shows "sign in again".

### MA-16: Automated and tainted runs can use Direct — PROPOSE FIX, owner call (fixed in part)

* Open Question 5 recommends direct providers only for owner-typed Mac app root turns, with a 200 per day cap.
* C2 supplies `direct_permitted` (CRD-15) and the cap.
* Enforcement in routing belongs to C1. This is listed as an umbrella fix.

### MA-17: Token lifetime and prompt fatigue — PROPOSE FIX (fixed)

* B0 step 3 now covers token lifetime and refresh invalidation.
* Open Question 3 states the real prompt frequency and weighs it against DIRECT.
* A parse failure gets one retry.
* "Last read" is shown, because the Codex read is silent.

### MA-18: One holder per process — PROPOSE FIX (fixed)

* The rule is stated in Definitions, Non-Goals and Risks: only the Mac app's core holds tokens.
* Other cores get a named error, tested by `direct_provider_outside_mac_app_names_error`.

### MA-19: `keyring` platforms and threading — PROPOSE FIX (fixed)

* The Keychain paths are `cfg(target_os = "macos")`, with stubs on other platforms.
* Keychain calls go through `off_main`.
* The macOS-only tests are marked.

### MA-20: `ACCEPTED_RISKS` missing from the DAG — PROPOSE FIX (fixed)

B2a, B2b and B5 depend on U.RISK-X2, and their checks grep `docs/ACCEPTED_RISKS.md` for "borrowed".

### MA-21: Structured CLI status, and approving B0 only — PROPOSE FIX, owner call (fixed)

* Added B0 step 0 for structured CLI status.
* Added an Alternatives entry for it.
* Added Open Questions 1 and 2.
* Added B0d (revise §2-§5 from the report), gated by `C2-REDESIGN`.
* §2-§5 are marked provisional.

### MA-22: Statements to amend — PROPOSE FIX (fixed)

* Every statement is listed with its new text: `cli_llm.rs:21`, `:28` and `:32-34`; `config.rs:104-107`; `main.rs:544`; `cli-providers.md` lines 6, 338-339 and 350.
* `config.rs:1564`, `permissions.rs:489` and `cli-providers.md:165` are kept, each with a reason.
* B3's check no longer contradicts §4, and it now greps `main.rs`.

## Nits

| Id | Decision | What changed, or why contested |
|---|---|---|
| NI-1 | Fixed | Goals renamed to Goal 1-7. Umbrella units are written U.G0 and U.G3. |
| NI-2 | Fixed (in part) | Added a "Terms from elsewhere" list. Full definitions stay in the umbrella. |
| NI-3 | Fixed | Conventions now explain the `\|` escape. |
| NI-4 | Fixed | The mode table replaces the partial command lines. |
| NI-5 | Fixed | B0a's check greps that the spike has no `/usr/bin/security` and no `security` spawn. |
| NI-6 | Fixed | B6's check greps that the old sentence is gone. |
| NI-7 | Contested | `testteeth run --base main --fail-under 70 -q` is the umbrella's own command (U.VERIFY). The Verification Plan now names it too. |
| NI-8 | Fixed | Added `map_keychain_error` and its test. |
| NI-9 | Fixed | The reader now opens with `O_NOFOLLOW` and runs `fstat` on the open descriptor. |
| NI-10 | Fixed | The Telegram and E2 point now refers to HUB-3 and `OWNER_ONLY_ROUTES`. |
| NI-11 | Fixed | The signed-build check is now part of B5. |
| NI-12 | Fixed | Cassette cite corrected to `llm.rs:605-614`. |
| NI-13 | Fixed | `embed` refuses. The effect on remote memory embeddings is stated (`app.rs:774`), and B0d decides the fallback. |
| NI-14 | Fixed | Revoke wording aligned: the slot is emptied before the route replies, and an in-flight call finishes. The twin claim is scoped. The re-export contradiction is removed. |
| NI-15 | Fixed | Model mapping stated as 1:1 (reusing `claude_native_model`). Clock skew set to 60 s. The NFR is measured once in B0 and the B5 hand-run, not asserted in CI. |
| NI-16 | Fixed | Editorial pass: B0 is called a "prototype" throughout, §2 has a unit label, and the code fence was removed. |

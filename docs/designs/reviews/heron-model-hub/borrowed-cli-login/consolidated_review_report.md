# Goldfish Review Report (consolidated)

**Target:** `docs/designs/heron-borrowed-cli-login.md` (FeatureRange `1-274`, DetailedRange `275-364`, boundary `## Detailed Implementation Plan`)
**Context:** `docs/designs/heron-model-hub.md` (umbrella; owner choice X2 taken as settled), `src/cli_llm.rs`, `src/permissions.rs`, `src/sandbox.rs`, `src/config.rs`, `src/util.rs`, `src/server.rs`, plus code the reviewers followed from there (`src/app.rs`, `src/llm.rs`, `src/tools/shell.rs`, `src/service.rs`, `src/bin/desktop/models.rs`, `assets/index.html`, `Cargo.toml`, `.github/workflows/ci.yml`).
**Reviewers (Goldfish, one pass each):** zoom-out (ZO, full file, zoom-out-standard), comprehension (CO, both ranges, re-implementation-standard), design critic (DC, FeatureRange, feature-spec-standard), structural (ST, FeatureRange, feature-spec-standard), implementation readiness (IR, DetailedRange, implementation-readiness-standard), codebase details (CD, DetailedRange, implementation-readiness-standard).

**Verdict: not ready to approve.** 4 Blockers, 18 Majors, 16 Nits after deduplication.

The design's intent holds up. All reviewers agree on these points:
- The reader runs in-process and never goes through `Policy` or `ReadRoots` (doc:149). Shell commands are denied securityd (`sandbox.rs:128-132`, `:504-505`).
- Tools get only a `ToolCtx`, which holds no `App` (`src/tools/mod.rs:21-31`).
- Host binding (constant host, no redirects, `no_proxy`) is adequate.
- Metering and egress rows come from `SwappableLlm` (`llm.rs:485-492`).
- Never spawning `/usr/bin/security` is the right choice.

The problems are about enforcement, not intent. The name scan does not stop code from reaching the token. The owner gate checks no more than every route already checks. The B0 go/no-go can be passed by an agent. And the spike's real request, which is itself the ban-risk action, runs before the owner has accepted the risk.

## Answers to the focus questions

| Question | Answer | Findings |
|---|---|---|
| Can a tool, plugin, tainted run or remote device trigger the credential read? | Tools cannot directly: `ToolCtx` has no `App`. But anything that holds the loopback token can pass `OwnerGate`: the web UI page, a local process, a second Heron process (daemon, `heron serve`). Code holding `&App` can reach the held token without naming `borrowed`. The B0 spike reads and sends with no gate at all. | BL-2, BL-3, MA-1, MA-2 |
| Does the Refused set really stay unchanged? | In intent, yes: `ReadRoots::build` and `seatbelt_profile` take no input from the switch. But CRD-1 is vacuous as written and cannot fail. "Refused to every sandbox" (doc:42) is also inaccurate for the CLI-provider profiles. | MA-11 |
| Can the token reach logs, events, errors, the model or another host? | Another host: no, given the host constant. Errors, events and transcript: yes, possible on the 401/403 path if revoke runs before scrub. Logs: tracing and the `HeaderValue` are untested and not marked sensitive. | MA-3, MA-8, MA-9 |
| Is the B0 prototype gate enforceable? | No. The owner line is global, not per CLI. An agent can write it (B0b's model role is opus). B2a and B2b never check it. The DAG has conditional edges. | BL-1, MA-13, MA-14 |
| Is the terms and ban risk stated honestly? | Partly. The ban-risk wording contradicts itself. GO criterion (i) admits "observed" headers, which amounts to impersonation. The spike's request runs before acceptance. The likely Claude outcome under Anthropic's terms is not stated up front (reviewer recollection, to be verified in B0). Automated and tainted runs can spend the subscription. | BL-4, MA-15, MA-16 |

## Prioritized Findings (Blockers -> Major -> Nits)

### BL-1 The B0 go/no-go gate is not enforceable: one global owner line, writable by an agent, unchecked by the adapters - Severity: Blocker
* **Reviewer Lens:** `zoom-out`, `comprehension`, `design`, `structural`, `implementation-readiness`
* **Affected Scope:** doc:18, 48, 70, 139, 346, 351-354
* **Discrepancy Description:**
  - The doc promises "a go/no-go per CLI" (doc:18, 48). The owner's answer is one line, `Owner: GO|NO-GO <date>`, with no CLI named (doc:139).
  - B0b's model role is "judgment and prose: opus high" (doc:351). The same model that drafts the report and judges criterion (ii), a legal reading, can also write the `Owner:` line. Nothing ties that line to the owner.
  - B0b's own check never looks for the Owner line.
  - B2a and B2b grep only `Decision <cli>: GO`, never the owner's answer (doc:353-354). A global `Owner: GO`, given for status only, unlocks the direct adapters that carry the ban risk.
  - Open Question 1's "stop after B0" outcome has no value in the report.
* **Rationale & Recommendation:**
  - Use per-CLI, per-mode owner lines, e.g. `Owner codex-cli: DIRECT|STATUS|STOP <date>`.
  - B1 greps for any line that is not STOP. B2a and B2b grep `Owner <their cli>: DIRECT`.
  - Make the decision and owner lines owner-authored. Options: a separate commit whose author the check verifies, or a file outside `docs/**` that agents may not write. The model drafts only the evidence sections.

### BL-2 CRD-4's name scan does not protect the held token; any `&App` holder can reach it - Severity: Blocker
* **Reviewer Lens:** `zoom-out`, `design`, `implementation-readiness`, `codebase-details`
* **Affected Scope:** doc:153-154, 186-187, 232, 265; `src/app.rs:31-56` (fields mostly `pub`); `src/telegram.rs`, `src/mcp.rs`, `src/sources.rs`, `src/oauth.rs` take `&App`
* **Discrepancy Description:**
  - CRD-4 scans for files that name `borrowed`. The holder lives on `App` as `Arc<Holder>` (doc:187).
  - So `app.holder.token_for_use(cli)` and `with_header(...)` work from Telegram, MCP or channel code without the word ever appearing, because Rust method calls need no type name.
  - A `pub use` re-export from an allow-listed file defeats the scan the same way.
  - Loads are gated by `OwnerGate`, but reading and revoking the held token are not. The doc's "nothing outside `App` can reach the token" (doc:186) is not enforced.
* **Rationale & Recommendation:** Let the compiler enforce the boundary:
  - Make the `App` field private with no accessor, handed only to the direct-provider builder.
  - Make `token_for_use` and `SecretToken::with_header` `pub(in crate::borrowed)`.
  - Give `OwnerGate` a sealed constructor.
  - Keep CRD-4 as a second line of defence. Add a twin test that reaches the token through an `App` field and must turn the scan red, and reject `pub use` of `borrowed` items outside `src/borrowed/`.

### BL-3 The CRD-4 scan has no matching rule and fails on today's tree and on text B3 requires - Severity: Blocker
* **Reviewer Lens:** `comprehension`, `implementation-readiness`, `codebase-details`
* **Affected Scope:** doc:154, 189-190, 232, 265, 355; `src/bin/desktop/models.rs:30` (verified: `/// borrowed from the temporary \`ModelRc\``)
* **Discrepancy Description:**
  - "Any other file under `src/` that names `borrowed` fails" goes red on the current tree because of `models.rs:30`.
  - B3's check requires `grep -q 'src/borrowed' src/cli_llm.rs` (doc:355). `cli_llm.rs` is not on `BORROWED_ALLOWED_FILES`, so B3 and B4 (`crd4_reader_reachable_only_from_owner_routes`) cannot both pass. `config.rs` gets "the same exception" (doc:190), so it would fail too.
  - doc:265 adds a second, different rule (matching `crate::borrowed` imports).
  - The doc never says whether comments, strings or `src/bin/**` count.
* **Rationale & Recommendation:** Give the exact matcher: a regex over code tokens such as `\bborrowed::` and `crate::borrowed`, with comments excluded, plus the globs scanned. List every allowed file. Add a test that the scan passes on today's tree plus B3's amended comments.

### BL-4 The B0 spike is an ungated reader and direct caller, and its real request runs before the risk is accepted - Severity: Blocker
* **Reviewer Lens:** `zoom-out`, `comprehension`, `design`, `structural`
* **Affected Scope:** doc:22, 114-124, 119, 130, 135, 139, 266, 279-284, 326-334, 350
* **Discrepancy Description:**
  - `examples/borrow_spike.rs` reads `~/.codex/auth.json` (no OS prompt) and the Claude Keychain item. With `--send-one-request --i-read-the-terms` it makes the real direct call.
  - Nothing beyond a typed flag gates it. The flag is missing from the §1 command (doc:119 vs 283).
  - It bypasses `OwnerGate`, the switch and G2, so the B0a build node (sonnet) or any local coding agent with a shell in the repo can run it.
  - That request is the ban-risk action. It happens before the owner's GO and before the `ACCEPTED_RISKS.md` entry exists, which lands later with the umbrella DOC unit (doc:266).
  - The order inside B0b is "runs the spike, reads and quotes the terms": running comes first, despite the Overview's promise (doc:22).
  - The example stays in the repo after B0.
* **Rationale & Recommendation:**
  - Split B0b into two steps:
    1. Terms quoted (URL and date) plus the owner's written acceptance of the one spike request.
    2. `--send-one-request`, gated on that quote or acceptance existing in the report rather than on a typed flag.
  - Require an interactive TTY confirmation, or an off-by-default cargo feature, for real reads and sends.
  - Tell the B0a node to run `--self-test` only.
  - Strip the example to `--self-test` once B0b merges.
  - Tell the owner to click "Allow", not "Always Allow".
  - Add this exposure to T8.

### MA-1 "Desktop only" and the owner gate check no more than the token every route needs - Severity: Major
* **Reviewer Lens:** `zoom-out`, `comprehension`, `design`, `codebase-details`
* **Affected Scope:** doc:31, 50 (G3), 64, 72, 106-107, 212 (T2); `src/server.rs:154-163`, `:165-177`, `:284` (CSP `'unsafe-inline'`), `:358-360` (`?token=` launch URL), `:1768-1775`; `assets/index.html:497`
* **Discrepancy Description:**
  - `request_is_local` checks only Host and Origin. These all pass the gate:
    - the web UI page, which holds the token, or an XSS in it;
    - any local process with the printed link;
    - a second Heron process (the `heron daemon` LaunchAgent, `heron serve`).
  - After "Always Allow", any process running Heron's binary can read the Claude item with no prompt. That includes one exec'd in a CLI-provider child whose profile allows securityd.
  - The Codex read is silent, and with OQ3 the Mac app reloads at every launch. So a switch set once by any token holder causes silent reads on every later launch.
  - T2 dismisses this as "true of every route", but here token theft escalates to reading another app's credential.
* **Rationale & Recommendation:**
  - Add a fourth gate input only the Mac app has: a per-launch secret over the native attach channel (`attach_native_app` / `start_native_endpoint`, `server.rs:330-333`), never served to `index.html`.
  - Or drop the "desktop only" security claim, and list the web UI and other processes in T2 and T9.
  - Add `/api/borrowed/*` to the umbrella's `server::OWNER_ONLY_ROUTES` / HUB-3 sweep (heron-model-hub.md:66, 164).

### MA-2 `OwnerGate`'s `token_ok` input has no defined source - Severity: Major
* **Reviewer Lens:** `comprehension`, `implementation-readiness`, `codebase-details`, `zoom-out`
* **Affected Scope:** doc:31, 154, 179, 231 (CRD-3); `src/server.rs:165-178`, `:1768-1775`
* **Discrepancy Description:**
  - `local_connector_admin` does not check the token. The `auth` middleware does, before the handler runs.
  - A handler has nothing to compute `token_ok` from, so it would likely pass a literal `true`. CRD-3's eight-way sweep of a pure three-boolean function then proves nothing about production.
* **Rationale & Recommendation:**
  - Have the route re-run `constant_time_eq` on `x-heron-token`, or take a typed proof value from the middleware.
  - Replace or extend CRD-3 with a route-level test that sends real headers, including a request without the token.

### MA-3 Scrubbing after revoke on 401/403 loses exact-value redaction - Severity: Major
* **Reviewer Lens:** `structural`, `design`, `codebase-details`
* **Affected Scope:** doc:96, 155, 171-172, 235 (CRD-6b), 240 (CRD-9b)
* **Discrepancy Description:**
  - `scrub(text, holder)` replaces only the values the holder holds. If the adapter revokes before building the error text, only pattern-based `redact_secrets` is left.
  - The doc admits that pattern cannot be trusted before B0 (doc:155), and `util.rs:66` has no JWT handling yet.
  - CUJ 2 shows the provider body to the owner and it flows into events and the transcript.
* **Rationale & Recommendation:** Scrub with the token captured for this call, or require scrub-then-revoke. Add a canned 401 whose body echoes the fake token to CRD-6b and CRD-9b.

### MA-4 `build_with_holder` vs `build_with_store`; rebuild call sites, doctor and cassette undefined - Severity: Major
* **Reviewer Lens:** all six
* **Affected Scope:** doc:186, 221 (T11), 355 (B3); `src/app.rs:740`, `:745`, `:886`, `:1241`; `src/main.rs:756`; `src/llm.rs:531-541`, `:550-553`
* **Discrepancy Description:**
  - §4 adds `build_with_holder` and leaves `build_with_store` "unchanged". T11 and B3 say `build_with_store` builds direct providers.
  - `app.rs:740` builds the client before `App::assemble` creates the App, so no holder exists yet.
  - The settings rebuild (`:886`), the swap (`:1241`) and `heron doctor` (`main.rs:756`) would hit "unknown provider" with `provider = "claude-direct"`.
  - The doc does not say whether the cassette wraps direct adapters, yet CRD-6b checks a cassette line.
* **Rationale & Recommendation:**
  - Pick one name.
  - List every call site, and create the holder before the first build.
  - Define the doctor behaviour and the cassette wrapping.
  - Add a test that a direct provider survives a settings save and rebuild.

### MA-5 The Codex direct call likely needs an account id that CRD-10 forbids keeping; API-key mode is unhandled - Severity: Major
* **Reviewer Lens:** `zoom-out`, `comprehension`, `structural`
* **Affected Scope:** doc:59, 128, 130, 151, 241 (CRD-10)
* **Discrepancy Description:**
  - B0's candidate Codex request uses an account-id header. The parser discards the account id, and CRD-10 asserts it is never kept.
  - The three "never kept" lists (Non-Goals, parse, CRD-10) differ.
  - An OpenAI API key in `auth.json` has no defined handling: it could be parsed as `access` and sent to the ChatGPT host.
* **Rationale & Recommendation:**
  - Decide now. Either hold the account id as a second `SecretToken`-like value with the same rules, or a required account id means STATUS-ONLY.
  - Make the three lists identical.
  - State that an API key is never kept or sent (status: "API key login, not supported").

### MA-6 Switch and slot state machine undefined; failure outcomes contradict each other - Severity: Major
* **Reviewer Lens:** `comprehension`, `structural`, `design`
* **Affected Scope:** doc:30, 84, 93-96, 102, 153, 157, 181-183, 203, 212, 220 (T10), 242, 263
* **Discrepancy Description:**
  - An unknown format keeps the switch on (CUJ 1, doc:84) but drops it to Off (T10, doc:220). Deny reverts it, and a missing item drops it to Off.
  - These transitions are undefined:
    - Direct to Status: does it drop the token?
    - Status to Direct: does it force a reload?
    - Deny at a launch-time load.
    - A core restart with the switch on Direct and an empty holder.
  - The adapter turning the switch Off on "restricted account" (doc:96) has no `OwnerGate`, which contradicts "`set_switch` is the only writer" (doc:157, T2).
  - "Restricted" is an undefined heuristic.
* **Rationale & Recommendation:**
  - Add a state table: switch value x slot state x event (set, load, deny, not-found, unknown format, 401/403, expiry, revoke, core restart, app launch) → new state and message.
  - Add a gate-free, downgrade-only `force_off`, or make the adapter only revoke.
  - Fix the restricted-account rule from the B0 report.

### MA-7 HTTP route contracts between B3 and B5 are missing; `direct_allowed` is not in the GET body - Severity: Major
* **Reviewer Lens:** `comprehension`, `structural`, `implementation-readiness`
* **Affected Scope:** doc:153, 179-185, 198
* **Discrepancy Description:**
  - These are not specified: JSON field names, the `expires_at` format, CLI ids vs provider ids, the switch request body, status codes per failure, and the audit row strings.
  - B5 hides Direct unless `GET /api/borrowed` reports `direct_allowed`, but the body is "switch and `LoginStatus`", and `status_json` is built "from `LoginStatus` only".
  - Rust and Swift are separate units with different model roles, so their wire shapes will diverge.
* **Rationale & Recommendation:** Write a contract block per route (request, response, errors, audit row), including `direct_allowed`. Pin it in `borrowed_status_route_has_no_token_field` and B5's decode test.

### MA-8 Token-leak surfaces named in G5/T3 are untested; the auth header is not marked sensitive - Severity: Major
* **Reviewer Lens:** `structural`, `design`, `zoom-out`
* **Affected Scope:** doc:52 (G5), 152, 171, 213 (T3), 221 (T11), 234-235, 243 (CRD-12), 266
* **Discrepancy Description:**
  - These surfaces have no CRD row: logs/`tracing`, memory and panic messages.
  - `with_header` does not require `HeaderValue::set_sensitive(true)`, so hyper/reqwest Debug or trace output could print the bearer token.
  - T11's "skips the risk notice" has no invariant: CRD-12 checks only usage and egress rows.
* **Rationale & Recommendation:**
  - Require `set_sensitive(true)`.
  - Capture `tracing` at TRACE during a direct call in CRD-6b.
  - Move memory and panic to T3's residual with a reason.
  - Assert in CRD-12 that a direct call is refused while `risk_notice` is unaccepted.

### MA-9 `token_for_use` signature and zeroing left open; un-zeroed copies unlisted - Severity: Major
* **Reviewer Lens:** `comprehension`, `codebase-details`
* **Affected Scope:** doc:147, 151-153, 170, 213, 216 (T6)
* **Discrepancy Description:**
  - A non-`Clone` `SecretToken` in a `Mutex<Slot>` cannot be "returned". The choice between a lock held across `.await`, an `Arc`, or a closure changes revoke, zeroing and deadlock behaviour.
  - These copies are never zeroed: `serde_json::Value` in `parse.rs`, `keyring::get_password`'s `String`, and the `HeaderValue`.
* **Rationale & Recommendation:**
  - Fix the signature, e.g. `token_for_use(cli, |hv| ...)` built under the lock and released before `.await`, or `Arc<SecretToken>` with T6 updated.
  - Use `get_secret` into the zeroing type, parse into a zeroising struct, and list what remains in T3's residual.

### MA-10 No test seams for fixtures, clock, transport or a preloaded `App` - Severity: Major
* **Reviewer Lens:** `implementation-readiness`
* **Affected Scope:** doc:150, 153, 169, 235, 237-240, 244, 352, 356, 359
* **Discrepancy Description:**
  - `load(&OwnerGate, cli, mode)` reads the real source with no clock. No public constructor takes a `Transport`, and there is no way to give an `App` a loaded holder.
  - B4 and B7 can edit only `tests/security_invariants.rs`, so they cannot add these seams.
  - `check_codex_file(meta, ...)` takes `std::fs::Metadata`, which cannot be built by hand. A non-root test cannot create a file owned by another uid.
  - An ad-hoc seam could itself bypass the owner gate.
* **Rationale & Recommendation:**
  - Name the seams in B1/B3:
    - `Holder::load_from_bytes(&OwnerGate, cli, mode, bytes, now)`;
    - `classify_auth_failure(..., now)`;
    - `Adapter::with_transport`;
    - a `cfg(test)`/feature-gated `App` seam.
  - Take a plain `FileFacts { is_symlink, is_file, uid, len }` instead of `Metadata`.
  - Add a directory case to the tests.

### MA-11 CRD-1 cannot fail; "Refused to every sandbox" is inaccurate - Severity: Major
* **Reviewer Lens:** `implementation-readiness`, `codebase-details`, `design`, `comprehension`
* **Affected Scope:** doc:42, 211 (T1), 229 (CRD-1); `src/permissions.rs:1093`; `src/sandbox.rs:462`, `:499`, `:521-523`, `:531-533`, `:538-539`, `:806-828`
* **Discrepancy Description:**
  - `ReadRoots::build` and `seatbelt_profile` take no switch input. Before/after equality is therefore always true, and a direct edit to the Refused set (e.g. removing `~/.codex`) passes.
  - `sandbox.rs:499` is the shell profile only. The CLI-provider profiles re-allow the CLI's own folder, and claude-cli is allowed `~/Library/Keychains`.
  - T1's residual "None known" omits that the Claude CLI child can already reach its own Keychain item.
* **Rationale & Recommendation:**
  - Make CRD-1 assert membership: `refused_paths()` contains `~/.codex`, `~/.claude`, `~/.claude.json` and `~/Library/Keychains`, and each profile denies them, compared profile by profile.
  - Build through the production `App.cfg()` path, and add a weakened twin.
  - Correct doc:42 and T1.

### MA-12 T1/CUJ 4 cite the wrong control: the shell port deny exists only when egress is not open - Severity: Major
* **Reviewer Lens:** `codebase-details`
* **Affected Scope:** doc:106, 211; `src/tools/shell.rs:65-72`; `src/sandbox.rs:507-509`, `:1088`
* **Discrepancy Description:** With `agent.egress = "open"`, the shell can connect to the API port. The real protection is that the loopback token is held only in memory (`server.rs:358`, `:371`).
* **Rationale & Recommendation:** Restate T1 and CUJ 4 accordingly. Add a CRD row that sweeps both egress settings.

### MA-13 The DAG has conditional edges and unordered overlapping scopes; earlier tests break when adapters land - Severity: Major
* **Reviewer Lens:** `implementation-readiness`
* **Affected Scope:** doc:346, 352-360
* **Discrepancy Description:**
  - These edges are not expressible in skein: "B2a if it runs, else B1" (B2b), "B2a or B2b" (B7), "B7 if any adapter landed" (V).
  - B2a and B2b (`src/borrowed/**`) and B3 (`src/**`) all depend only on B1, with overlapping scopes. This breaks the doc's own rule at doc:346.
  - STATUS-ONLY and NO-GO outcomes for downstream units are undefined.
  - Once `DIRECT_PROVIDERS` is populated, `direct_llm_is_none_before_adapters` and `unknown_direct_provider_fails_loudly_before_adapters` become false.
  - B2a and B2b share the name `crd12_direct_calls_write_usage_and_egress`, so B2b's check can pass on the Codex test alone.
  - The B2 checks run only `borrowed::`, so a broken B3 test is not caught until V.
* **Rationale & Recommendation:**
  - Use fixed edges: B2a ← B1, B3; B2b ← B2a; B7 ← B4, B2b; V ← B7.
  - Define "skipped (no-go) counts as satisfied".
  - Make the "before adapters" tests conditional, and split CRD-12 per adapter.
  - Add `--lib --bins` and clippy to the B2 checks.

### MA-14 The B0b check does not prove the report is complete or leak-free; Keychain ACCOUNT may be per-user - Severity: Major
* **Reviewer Lens:** `implementation-readiness`, `comprehension`, `design`
* **Affected Scope:** doc:128, 148, 156, 297, 342, 351
* **Discrepancy Description:**
  - The check greps the decision lines plus `eyJ…` and `sk-ant-` only. It misses emails, UUID account ids and non-JWT refresh tokens.
  - It does not require the terms quotes or the constants B1 must hard-code, and those constants have no machine-readable format.
  - Claude's Keychain account attribute is often the macOS user name. Then it cannot be a build constant, and putting it in the report breaks the no-identifier rule.
  - The hand check "grep the token's first 12 characters" (doc:342) matches every JWT or `sk-ant-oat01-` token alike.
* **Rationale & Recommendation:**
  - Add fixed `Const <cli> <name>: …` key lines and a `## Terms` section with an `https://` line per provider, and grep them in B0b and B1.
  - Add email and UUID negative greps.
  - Record whether ACCOUNT is user-derived. If it is, resolve it at runtime from `getpwuid`.
  - Grep a unique mid/end substring, or compare hashes.

### MA-15 The ban-risk statement contradicts itself; criterion (i) admits impersonation; the likely Claude outcome is not stated - Severity: Major
* **Reviewer Lens:** `zoom-out`, `design`, `structural`, `comprehension`
* **Affected Scope:** doc:22, 65, 90, 130, 135-137, 153, 218 (T8), 261, 266
* **Discrepancy Description:**
  - "Cannot reduce it" (doc:22) conflicts with the listed "mitigations". T8 and Risks list different items: the Off default appears only in Risks.
  - Criterion (i) allows "documented or observed headers" (doc:135). Headers observed from the official client, beta flags or a required `instructions` text are exactly impersonation.
  - The GO criteria leave the judgement open: who decides on ambiguous terms, what threshold makes (iv) "acceptable", and when terms are re-checked.
  - Two reviewers independently recall that Anthropic's published Claude Code terms restrict Free/Pro/Max OAuth tokens to Claude Code and Claude.ai, and that the restriction is enforced on the server. This is unverified reviewer memory that B0 must confirm. If it holds, claude-cli is a likely NO-GO for (b), and the Overview should say so.
  - A server-side "Claude Code only" 401/403 would be shown as "sign in again", which invites repeating the flagged behaviour.
* **Rationale & Recommendation:**
  - Keep one canonical risk statement, and rename the T8 and Risks entries to "disclosure and consent controls".
  - Allow only publicly documented headers. List each header with its source in the B0 report.
  - Name the owner as decider, with "ambiguous terms → STATUS-ONLY" and a re-read trigger.
  - Order the terms reading first in B0.
  - Add `AuthFailure::ProviderRefusesThirdParty` (switch Off, never "sign in again").

### MA-16 Direct calls are available to automated, tainted and remote runs, which widens the accepted risk - Severity: Major
* **Reviewer Lens:** `zoom-out`
* **Affected Scope:** doc:107 (CUJ 4: "A tainted run that already uses `claude-direct` keeps working"); umbrella F4 routing
* **Discrepancy Description:**
  - Once Direct is on, these can all spend the subscription token: schedules, proactive passes, automations, prompt-injected tainted runs and Telegram turns.
  - High-volume, non-interactive use is the pattern most likely to trigger a ban.
* **Rationale & Recommendation:** The narrowest version limits direct providers to owner-typed interactive root turns, plus a daily cap. Otherwise state this widening in Risks and in the consent sheet.

### MA-17 Token lifetime and refresh make "one prompt per launch" false; prompt fatigue drives "Always Allow" - Severity: Major
* **Reviewer Lens:** `design`, `zoom-out`
* **Affected Scope:** doc:58, 71-72 (OQ2, OQ3), 91, 95, 153, 216, 219 (T9), 270
* **Discrepancy Description:**
  - Heron never refreshes or re-reads on its own, so each expiry (hours, per CUJ 2) means a manual Reload plus a Keychain prompt.
  - If a CLI refresh invalidates the previous access token, routine CLI use causes 401s and churn on the revoked slot.
  - B0 tests neither. That friction pushes the owner to the standing grant T9 tries to avoid.
  - A non-atomic Codex rewrite can give Heron a half-written file.
* **Rationale & Recommendation:**
  - Add the token lifetime and refresh-invalidation questions to B0.
  - Restate OQ2 and the NFRs with the real prompt frequency, and weigh it in the GO decision.
  - Retry once on a parse failure.

### MA-18 Each process has its own holder; the daemon and CLI entry points are unspecified - Severity: Major
* **Reviewer Lens:** `codebase-details`
* **Affected Scope:** doc:186-187, 203; `src/service.rs:1-10`; `src/server.rs:363`; `src/main.rs:64`
* **Discrepancy Description:** The switch lives in the shared kv, but the token lives only in the Mac-app-attached core. Scheduled jobs in `heron daemon` and `heron chat` with a direct provider configured will always fail, and the doc never states this.
* **Rationale & Recommendation:** State the rule: direct works only in the attached core, and other processes get a named error or a fallback. Add a test and a CUJ/Risk entry.

### MA-19 The `keyring` dependency is macOS/Windows-only, CI runs Linux, and threading is unstated - Severity: Major
* **Reviewer Lens:** `codebase-details`
* **Affected Scope:** doc:122, 147-148, 273, 352; `Cargo.toml:94-98`; `.github/workflows/ci.yml:22`; `src/config.rs:1411-1419` (`off_main`)
* **Discrepancy Description:**
  - `source.rs` and the spike will not compile on Linux without a cfg gate. On Windows, `keyring` resolves to Credential Manager.
  - A Security-framework prompt on the main thread blocks the process.
* **Rationale & Recommendation:**
  - Put `#[cfg(target_os = "macos")]` on the Keychain paths, with stubs elsewhere.
  - Reuse `off_main` or `spawn_blocking`.
  - Mark the macOS-only tests.

### MA-20 `ACCEPTED_RISKS` before Direct ships is not in the DAG - Severity: Major
* **Reviewer Lens:** `implementation-readiness`, `comprehension`
* **Affected Scope:** doc:266, 334, 353-357; umbrella heron-model-hub.md:165 (DOC check greps only `X1`)
* **Discrepancy Description:** A build can set `direct_allowed=true` and ship B5's UI with no X2 risk-register entry. T8's control then does not exist.
* **Rationale & Recommendation:** Make B2a, B2b or B5 depend on DOC, and grep `docs/ACCEPTED_RISKS.md` for the X2 entry in their checks.

### MA-21 Status (a) could come from the CLIs' structured output; only B0 should be approved now - Severity: Major
* **Reviewer Lens:** `zoom-out`
* **Affected Scope:** doc:40, 44, 141-158, 250; `src/cli_llm.rs:24`, `:699-704`, `:802-812`, `:819`
* **Discrepancy Description:**
  - `claude auth status` already prints JSON (the probe chooses `--text` on purpose), and `codex app-server account/read` is named as a structured status call. Alternatives Considered never weighs them.
  - With the sandbox off, Heron refuses to run the CLI at all, so the "works without sandbox" benefit is moot.
  - §2-§5 fix 11 files, signatures and 18 test names before B0 has confirmed endpoints, Keychain names or fields.
* **Rationale & Recommendation:**
  - Add a step 0 to B0: check whether structured CLI status gives plan and login state. If it does, fix the probe and drop the reader from (a).
  - Approve B0a/B0b only, keeping the invariants and threat model as constraints. Rewrite §2-§5 and the work units after the B0 report.

### MA-22 The list of statements to amend is incomplete and contradicts itself - Severity: Major
* **Reviewer Lens:** `comprehension`, `implementation-readiness`, `codebase-details`
* **Affected Scope:** doc:42 ("`config.rs:1564` ... stays true") vs doc:355 (B3 amends it); `src/cli_llm.rs:21`, `:28`; `docs/cli-providers.md:165`; `src/permissions.rs:489`; `main.rs:544` (amended but unchecked)
* **Discrepancy Description:** "Three places" omits `cli_llm.rs:21` and `:28` ("do not read credentials"). B3's check forces deletion of a sentence §4 says gets "the same exception".
* **Rationale & Recommendation:**
  - Decide on `config.rs:1564`.
  - List every statement to amend, with exact new text, or keep it with a reason. `permissions.rs:489` concerns tools, so it stays.
  - Grep `main.rs`.

### Nits

| id | Issue | Lens | Evidence | Recommendation |
|---|---|---|---|---|
| NI-1 | "G3"/"G0" mean both this doc's goals and umbrella units | CO, ST | doc:50, 155, 313, 350-352; umbrella:163 | Write "umbrella unit G3", or rename this doc's goals |
| NI-2 | Undefined external terms: skein, needs-human, testteeth, genesis, EVE, weakened twin, HUB-1, C1, E2, DOC unit | CO | doc:124, 139, 225, 339-361 | Add a "Terms from elsewhere" list with links |
| NI-3 | `\|` legend clashes with regex alternation inside `grep -E` | CO | doc:346 | Say the escape is for the markdown table only |
| NI-4 | §1 command omits `--i-read-the-terms` and `--keychain-account` | CO, IR | doc:119 vs 281-283 | Show the full commands |
| NI-5 | B0a check does not prove "never spawns `/usr/bin/security`" | IR | doc:122, 350 | `! grep -qE 'Command::new\|/usr/bin/security' examples/borrow_spike.rs` |
| NI-6 | B6 check does not confirm the old "never reads" lines are gone | IR | doc:358 | Grep the exception sentence and the absence of the old text |
| NI-7 | `testteeth run --base main --fail-under 70` CLI not shown to exist; the Verification Plan cites the MCP tool | IR | doc:339, 360 | Confirm the CLI is runnable in a check |
| NI-8 | No named Keychain error mapping (deny vs not-found) or test | IR | doc:148 | Add `map_keychain_error` with a test |
| NI-9 | TOCTOU between `symlink_metadata`, `canonicalize` and `read` | DC | doc:147 | `O_NOFOLLOW` open + `fstat` (low risk: same-user) |
| NI-10 | Telegram E2 "borrowed routes not allowed" has no CRD row; E2 status wording differs from the umbrella | DC, CO, ST | doc:108; umbrella:110 | Point to HUB-3 / `OWNER_ONLY_ROUTES`; align the wording |
| NI-11 | B0 tests an unsigned example, not the signed core (Keychain ACL and prompt may differ) | DC | doc:122, 129 | Re-run B0 Q2 on the first signed build as a named B5 check |
| NI-12 | Cassette citation points at replay, not the recorder | CD | doc:175; `llm.rs:565-580` vs `:605-614` | Cite `:605-614` |
| NI-13 | Direct adapter `embed` behaviour undefined while memory embeddings route through `SwappableLlm` | CD | doc:63; `app.rs:774` | Return a fixed error and state the effect on memory |
| NI-14 | Wording: "revocable at once" vs "next call fails"; twin claim covers only 3 rows; `OwnerGate` re-export contradiction; OQ3 trigger wording in the amended comment | ST, CO | doc:50, 170, 189, 216, 225, 231, 245-246, 265 | Align the wording |
| NI-15 | Unspecified: model-name mapping, clock-skew margin, untested 200 ms NFR | CO | doc:91, 135, 270 | State each explicitly |
| NI-16 | Heading case inconsistent; code fence at doc:116 untagged; §2 has no unit label; "the one `src/**` unit" wording; B0 called "developer flag" vs "example program" | ST | doc:18, 114, 116, 141, 177, 205, 223 | Editorial fixes |

## Traceability matrix

| Finding | ZO | CO | DC | ST | IR | CD | Severity |
|---|---|---|---|---|---|---|---|
| BL-1 Owner gate global / agent-writable | 6 | F12 | 4 | 1 | 10 | | Blocker |
| BL-2 Token reachable via `App` | 7 | | 1 | | 2 | 10 | Blocker |
| BL-3 CRD-4 scan undefined / self-failing | | F1 | | | 1 | 1 | Blocker |
| BL-4 Spike ungated; request before acceptance | 3 | F11 | 3, 5 | 6 | | | Blocker |
| MA-1 Desktop-only not enforced | 8 | F10 | 2 | | | 5, 6 | Major |
| MA-2 `token_ok` source | 8 | F2 | | | 13 | 14 | Major |
| MA-3 Scrub after revoke | | | 7 | 4 | | 7 | Major |
| MA-4 Builder naming / call sites | 11 | F5 | 8 | 7 | 14 | 2 | Major |
| MA-5 Account id vs CRD-10; API key | 5 | F3, F4 | | 11 | | | Major |
| MA-6 Switch state machine | | F7, F8, F14 | 13 | 2, 9 | | | Major |
| MA-7 HTTP contract / `direct_allowed` | | F9 | | 10 | 12 | | Major |
| MA-8 Untested leak surfaces / sensitive header | 12 | | 9 | 3, 8 | | | Major |
| MA-9 `token_for_use` signature / zeroing | | F6, F18 | | | | 8 | Major |
| MA-10 Test seams | | | | | 5, 6 | | Major |
| MA-11 CRD-1 vacuous; Refused wording | | F24 | 14 | | 7 | 5 | Major |
| MA-12 Egress-dependent port deny | | | | | | 4 | Major |
| MA-13 DAG edges / broken tests | | | | | 3, 4 | | Major |
| MA-14 B0b report check / ACCOUNT | | F20 | 10, 11 | | 8, 9 | | Major |
| MA-15 Ban-risk wording / criterion (i) / Claude terms | 3, 4 | F13 | 5 | 5 | | | Major |
| MA-16 Automated/tainted runs use Direct | 9 | | | | | | Major |
| MA-17 Token lifetime / prompt fatigue | 10 | | 6 | | | | Major |
| MA-18 Per-process holder | | | | | | 3 | Major |
| MA-19 `keyring` platform / threading | | | | | | 9 | Major |
| MA-20 `ACCEPTED_RISKS` not in DAG | | F11 | | | 11 | | Major |
| MA-21 Structured status; approve B0 only | 1, 2 | | | | | | Major |
| MA-22 Amended statements list | | F17 | | | 14 | 11, 16 | Major |
| NI-1 to NI-16 | | F15, F16, F19, F21-F24 | 10-16 | N1-N8 | 15 | 12, 13, 15 | Nit |

## Triage notes

- **Severity changes.** BL-2 was raised to Blocker: four lenses found it, and it defeats the T1/T3 boundary. BL-1 was raised to Blocker: it is the B0 gate the focus asks about, and five lenses found it. ZO's "Blocker for B2b" on Claude terms was moved into MA-15 as Major, because it rests on unverified reviewer recollection. The doc-internal parts (the criterion (i) loophole and the spike-before-acceptance order) are Blocker-relevant and covered by BL-4. CO's G3 naming collision was lowered from Major to Nit.
- **Not re-opened.** Owner choice X2 (read the credentials, call providers directly if B0 passes) was treated as settled. MA-15, MA-16 and MA-21 judge only whether the mechanism is the narrowest safe one.
- **Spot-checked by the synthesizer.** `src/bin/desktop/models.rs:30` contains "borrowed". doc:351-355 matches the cited check strings (B0b's opus role, B2a/B2b grep only `Decision`, B3 greps `src/borrowed` in `cli_llm.rs`, B3 names `build_with_store`).

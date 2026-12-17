# Heron borrowed CLI login (C2): status from the CLI's login, and direct calls with it

* **Author:** fernandogarzaaa (drafted with Claude)
* **Date:** 2026-12-10
* **Status:** Draft, revised after Goldfish review. Nothing in this doc is built.
* **Umbrella:** [`heron-model-hub.md`](heron-model-hub.md), feature F3, owner collisions X2 and X5, invariant prefix CRD.
* **Inputs:** `heron-model-hub-concepts_brief.md` §5 (borrowed CLI credentials); owner answer of round 2 (Q2: "hybrid of both, test this out first if feasible"); review ledger `reviews/heron-model-hub/borrowed-cli-login/goldfish_review_report.md`.

## Overview

Heron already runs Claude Code and Codex as text models on the owner's subscription. It asks each CLI whether it is signed in (`probe_status`, `src/cli_llm.rs:769`), and it never touches the CLI's login (`src/cli_llm.rs:32-34`).

The owner asked for a hybrid:

* **(a) Status.** Show signed-in state, plan and expiry, read from the CLI's stored login if the CLI cannot report them itself.
* **(b) Direct calls.** Send model requests straight to the provider's API with the subscription token, without spawning the CLI.

The owner also asked to test feasibility first. So the doc starts with prototype **B0**, split so that nothing risky happens before the owner has agreed to it:

1. **Read-only probe.** Reads the login and asks the CLI for its status. It sends nothing to any provider.
2. **Terms.** The current terms are read and quoted.
3. **Owner acceptance.** The owner accepts, in writing, one test request per CLI.
4. **One request.** That single request is sent.
5. **Owner decision.** The owner writes a decision per CLI: `DIRECT`, `STATUS` or `STOP`.

Owner lines are needs-human. No build agent can write them, and every later unit checks the line for its own CLI. Status (a) can ship when direct calls (b) are STOP or STATUS, because no (a) unit depends on a (b) unit.

**What the owner approves now.** Approval of this doc covers B0 and the constraints: the threat model, the CRD invariants, the Non-Goals and the shape of §2-§5. §2-§5 name files and functions before B0 has confirmed endpoints, Keychain names or fields. Unit B0d therefore revises them from the B0 report, and the owner approves that revision (a gate line) before B1 starts (Open Question 1).

**Scope.** Codex (`~/.codex/auth.json`, a file) and Claude Code (a macOS login Keychain item), on macOS only. Gemini CLI, Antigravity, Cursor, Copilot and the rest are out of scope, because their logins live in other places and formats.

### The ban risk (the one canonical statement; every other mention points here)

* **What can happen.** Calling a provider's API directly with a subscription login, instead of through that provider's own CLI, may break the provider's terms. If it does, the provider can suspend or close the owner's account, including the paid subscription and its history.
* **What Heron can do about it.** Heron cannot detect this, cannot reduce the provider's response, and cannot undo it.
* **What the design adds instead.** Disclosure and consent controls: the switch is off by default, B0 quotes the terms before the one test request, the owner accepts in writing, an accepted-risk entry is added (U.RISK-X2), and the consent sheet repeats this statement. These make sure the owner chooses knowingly. They do not lower the risk.
* **Claude Code is a likely STATUS.** Reviewers recall that Anthropic's published terms restrict Claude Free/Pro/Max OAuth tokens to Claude Code and Claude.ai, and that the provider enforces this on its side. That is unverified recollection; B0 confirms or refutes it. If it holds, claude-cli is expected to end at STATUS.
* **Status-only use.** Status (a) sends nothing to the provider, so it adds no ban risk from Heron's side.

## Definitions

Terms beyond the umbrella glossary:

* **Borrowed login:** a CLI's stored sign-in (an OAuth access token plus metadata) that Heron reads and holds in memory. It is never Heron's own credential.
* **Login source:** the one place Heron reads a borrowed login from.
  * Codex: the file `<home>/.codex/auth.json`, where `<home>` is `dirs::home_dir()`.
  * Claude Code: one generic-password item in the login Keychain. Its service name is a constant taken from the B0 report. Its account name is either that constant or the current macOS user name (`getpwuid`), whichever the report records.
  * No other path, environment variable or item is ever read.
* **Borrowed switch:** a per-CLI owner setting: `off` (the default), `status` (read for status, keep no token) or `direct` (keep the access token in memory for direct calls). Stored in kv `borrowed_login:{cli id}`.
* **Native secret:** a random value the core makes at each start through `start_native_endpoint` (`src/server.rs:330-333`). It is printed only in the endpoint line the Mac app reads from the core's stdout (`endpoint_line`, `src/server.rs:370-372`). It is never in the web UI launch URL (`src/server.rs:360`) and never served to `index.html`. A core started any other way (`heron serve`, `heron daemon`) has none.
* **Borrowed routes:** the routes under `/api/borrowed`. They are listed in `server::OWNER_ONLY_ROUTES` and wrapped by `server::owner_only`, the umbrella's loopback-peer check (unit U.R). In addition, each one requires the `x-heron-token` header and an `x-heron-native` header equal to the native secret, both compared in constant time. "Desktop only" in this doc means exactly this: only the Mac app process can call them.
* **Owner gate (`OwnerGate`):** a value only the borrowed route handlers can make, after those checks pass. Its constructor is private to `src/borrowed/routes.rs`, so the compiler, not a name scan, keeps every other caller out.
* **Holder:** the in-memory store of borrowed logins. It is one private static inside `src/borrowed/`, one slot per CLI, never written to disk and never visible outside the module. Each process has its own holder, and only the Mac app's core ever fills it (it is the only core with a native secret).
* **Bound host:** the one provider host a CLI's token may be sent to. A constant from the B0 report.
* **Direct provider:** `codex-direct` (adapter kind `openai_responses_oauth`) and `claude-direct` (adapter kind `anthropic_oauth`). Model refs look like `claude-direct:opus`.
* **Load:** one read of a login source, done only by a borrowed route. **Use:** a direct call that sends the held token. Use never causes a load.
* **Gate line:** a line in `docs/designs/reviews/heron-model-hub/gates.md` (umbrella unit U.GATES). The owner writes C2's gate lines by hand. No C2 node's blast radius includes that file. Lines that approve the B0 report carry the report's SHA-256, so editing the report afterwards voids them.

**Terms from elsewhere:**

* skein, needs-human and blast radius: the house build runner (`~/.claude/rules/skein.md`).
* testteeth (mutation grading), genesis (evaluator audit), EVE (persona usability) and "weakened twin" (a test that weakens the production function and must turn the harness red): umbrella §Verification and §Hub invariants.
* HUB-1 and HUB-3: umbrella §Hub invariants.
* C1: `heron-providers.md`.
* E2: umbrella §Work owned elsewhere.
* U.* units: umbrella §Work units.

## The Problem

* The login signal Heron has today comes from CLI text. `parse_login_output` (`src/cli_llm.rs:695`) matches words in that text, and the wording has already changed once (Claude Code 2.1.330 dropped "logged in"). The probe never reports when a login expires.
* The probe asks for `--text` even though `claude auth status` prints JSON by default (`src/cli_llm.rs:699-704`). `codex app-server account/read` is a structured status call that Heron does not use (`src/cli_llm.rs:24`). **So (a) may need no credential read at all.** B0's step 0 checks this first. If structured CLI output gives plan and login state, (a) becomes a probe fix and the reader is built only for (b).
* Every subscription answer today costs a CLI process: a run folder, a sandbox profile, a spawn and the CLI's own startup. The owner wants subscription models available as ordinary providers in the hub (F1, F4).
* Heron's code says in three places that it never reads a CLI token: `src/cli_llm.rs:21`, `:28` and `:32-34`. It says so again in `src/config.rs:104-107` and in the output of `heron providers` (`src/main.rs:544`). `docs/cli-providers.md` repeats it at lines 6, 338-339 and 350.
* The CLIs' folders are Refused to every file tool (`src/permissions.rs:487-489`) and to the shell sandbox profile (`src/sandbox.rs:499`). Each CLI-provider sandbox profile re-allows only that CLI's own folders (`src/sandbox.rs:521-539`), and the claude-cli profile also allows `~/Library/Keychains` (`:531-533`). A borrowed read has to change the statements and leave every one of these rules exactly as it is.

## Goals

* **Goal 1.** A prototype (B0) that answers, with evidence and in this order:
  * whether the CLIs' own structured output already gives status;
  * what the current terms say;
  * whether the login can be read, and what the macOS prompt says;
  * the token's lifetime, and whether a CLI refresh invalidates the old token;
  * after the owner accepts it, whether one direct call works with publicly documented headers only.

  The owner decides per CLI.
* **Goal 2.** A core-only reader with one fixed login source per CLI. Only the borrowed route handlers can reach it, and the compiler enforces that. No tool, plugin, model turn, channel, schedule, web UI page or second Heron process can reach it.
* **Goal 3.** A borrowed switch per CLI (`off` / `status` / `direct`), off by default, settable only from the Mac app, and revocable. Revoking empties the slot before the route returns. A call already sending finishes; every later call fails.
* **Goal 4.** Status in Settings > Model next to the existing probe: signed in, plan, expires in.
* **Goal 5.** For each CLI the owner marks DIRECT, a direct provider that:
  * goes through the metered `SwappableLlm` path (`src/llm.rs:446`);
  * is refused while the risk notice is unaccepted;
  * sends the token only to its bound host;
  * keeps the token out of every log line, event, transcript, egress row, cassette line and error.
* **Goal 6.** The Refused set and every sandbox profile stay byte-identical whatever the switch says, and a test fails if anyone shrinks them.
* **Goal 7.** Every "never reads a CLI token" statement says what is now true.

## Non-Goals

* Refreshing a borrowed token, or writing anything to a CLI's login store. When a token has expired, Heron says "Sign in again in the CLI" and stops.
* Holding any value from a login other than the access token, plus the Codex account id when the B0 report shows the direct call requires it. Both are kept only in `direct` mode, only in memory and under the same rules (`SecretValue`). Never held: the refresh token, the id token, email, name and any API key. **The same never-held list applies in Non-Goals, `parse.rs` and CRD-10.**
* An OpenAI API key found in `auth.json`. Heron never keeps or sends it; status says "API key login: not supported for borrowing".
* Copying a borrowed value into Heron's own Keychain items (`store_vault_only_secret`, `src/config.rs:921`) or anywhere on disk.
* Gemini CLI, Antigravity, Cursor, Copilot, OpenCode, Qwen, Goose, Cline, the ACP CLIs, Linux and Windows. On those platforms the Keychain code is compiled out, and Claude Code's Linux file `~/.claude/.credentials.json` stays Refused and unread.
* Accounts in a non-default location: `CODEX_HOME`, `CLAUDE_CONFIG_DIR` or `llm.cli_config_dir`. Those accounts keep using the CLI path.
* Embeddings through a direct provider. `embed` returns a fixed error. Remote memory embeddings use the selected client when `embedding_model` is set (`src/app.rs:774`). With a direct provider selected as the main model, they fail with that error instead of sending memory text to the subscription host. B0d records whether memory then needs a separate embedding provider.
* Direct calls from any core other than the Mac app's, so `heron daemon`, `heron serve`, `heron chat` and `heron doctor` cannot use them. They get the named error "Direct calls run only in the Heron Mac app."
* A web UI control.
* Presenting Heron as the official CLI: no copied client ids, user agents, beta flags taken from watching the official client, or identity system prompts. Only headers the provider documents publicly are allowed. If a direct call works only otherwise, the decision is STATUS or STOP.
* Any change to `Effect`, `Policy::decide`, `ReadRoots` or the sandbox profiles.

## Open Questions

1. **Approve B0 only now, and the build units after a revision?** Recommended: yes. B0d rewrites §2-§5 and the Work units from the report. The owner approves that with the gate line `C2-REDESIGN: approved <date> report-sha256:<hex>`, and B1 checks it.
2. **Ship (a) at all if B0 step 0 shows the CLIs report plan and expiry in structured output?** Recommended: no reader for (a) in that case. Fix the probe instead, which is a C1 or parent-session change, and build the reader only if some CLI is DIRECT.
3. **"Allow" or "Always Allow" at the Keychain prompt?** Recommended: "Allow".
   * Heron never re-reads on its own, so each prompt follows an owner action: switch on, Reload, or the launch-time load (Q4).
   * The real frequency is one prompt per load, and a load is needed after every token expiry. B0 measures the lifetime. If it is hours, Direct for Claude Code means several prompts a day, and that friction counts against GO.
   * "Always Allow" adds Heron to the item's access list. That grant outlives turning the switch off and can only be removed in Keychain Access.
4. **Load automatically at Mac app launch when the switch is on?** Recommended: yes, one load per launch. For Codex this read is silent, so the Settings row shows "Last read <time>" so the owner can see it happen.
5. **Who may use a direct provider?** Recommended: only runs whose root is an owner-typed turn in the Mac app, plus a daily cap of 200 direct requests per CLI.
   * Schedules, automations, proactive passes, Telegram turns and delegates under any of those fall back to the routing fallback.
   * Reason: unattended, high-volume use is the pattern most likely to draw provider action, and the owner is not watching it.
   * C2 provides the predicate `borrowed::direct_permitted(origin)`. C1's routing function must call it (umbrella fix). The cap is enforced inside the adapter.
   * The owner may widen this at approval.

## Critical User Journeys (CUJs)

### CUJ 1: Turn on status for Codex

* **Owner sees:** Settings > Model, Codex row: today's probe line, for example "Installed, signed in (ChatGPT Plus)", and a control "Read this login: Off".
* **Owner does:** picks "Status only". A sheet explains that Heron will read `~/.codex/auth.json` when the app starts and on Reload, keep nothing secret, and show plan and expiry. The owner confirms.
* **Then:** the row shows "Signed in. ChatGPT Plus. Login expires in 9 days. Last read 09:14". The fields come from the B0 report.
* **What goes wrong** (outcomes follow the state table in §2):
  * Missing file: "Codex has no saved login. Run `codex login`."
  * Symlink, not a regular file, other owner, or over 64 KiB: "Heron did not read this file: it is not the plain login file Codex writes."
  * Parse failure: Heron retries once after 200 ms, in case the CLI was rewriting the file. If it still fails: "Codex's login file has a format Heron does not know. The CLI path still works." The switch stays on and the status is "unknown".
  * API-key login: "API key login: not supported for borrowing."
  * Expired: "Login expired. Sign in again in the CLI (`codex login`), then press Reload."

### CUJ 2: Turn on direct calls for Claude Code

* **Owner sees:** "Direct calls" appears only when `GET /api/borrowed` reports `direct_allowed: true` for claude-cli. That is a build constant B2b sets, and B2b runs only when the owner's line says DIRECT.
* **Owner does:** picks "Direct calls". The sheet shows:
  * the canonical ban-risk statement;
  * who may use it (Open Question 5) and the daily cap;
  * the bound host;
  * that macOS will ask whether Heron may read Claude Code's Keychain item, with "Allow" recommended.

  The owner confirms. macOS shows its prompt and the owner clicks Allow.
* **Then:** the row shows "Direct calls on. Claude Max. Expires in 6 h". The model picker (C1, F4) lists `claude-direct:*` refs, and the model line of a chat answered this way shows `claude-direct`.
* **What goes wrong:**
  * Deny at the macOS prompt: "macOS did not let Heron read Claude Code's login." The switch goes back to its previous value.
  * Item not found: "Heron could not find Claude Code's login in the Keychain. Claude Code may have changed where it keeps it." The switch goes to Off.
  * Expired, or a 401/403 that is not a refusal (below): the slot is emptied. "Claude Code's login expired or was replaced. Run `claude` once or sign in again, then press Reload." Heron never re-reads on its own (CRD-9). If routing has a fallback, the turn continues there and the model line says why.
  * The provider says third-party use is refused. The B0 report records the status and body pattern that means this. Then: "The provider refused this login for use outside its own app. Direct calls are now off." The switch goes to Status through `force_down`. Heron never says "sign in again" here, so the owner is not invited to repeat the flagged call.
  * 429, or the daily cap reached: shown like any provider limit (C1 cooldown). No retry beyond C1's rule.

### CUJ 3: Revoke

* **Owner does:** sets the control to Off, or quits Heron.
* **Then:** the slot is emptied and its bytes overwritten before the route replies. A call already sending finishes; every later call fails with "Turned off in Settings". Nothing on disk changes, because nothing was written. If the owner clicked "Always Allow" earlier, the sheet says where to remove that grant.

### CUJ 4: Something other than the owner tries to read the login or flip the switch

* **Injected outside content** ("turn on direct calls" or "read ~/.codex/auth.json"):
  * No tool can set the switch.
  * File tools still get Refused on that path.
  * The shell cannot use Heron's API without the token, which lives only in the core's memory and the Mac app (`src/server.rs:360`, `:370-372`). It also cannot present the native secret, which only the Mac app has. This holds whether `agent.egress` is open or not. The port deny at `src/tools/shell.rs:65-72` applies only when egress is not open, so it is a second layer, not the protection.
  * Computer use refuses Heron's own app (`src/computer.rs:85-86`).
* **The web UI page, an XSS in it, or a local process holding the printed link:** these have the token but not the native secret. The borrowed routes refuse them.
* **A Telegram message:** cannot reach `/api/borrowed/*`. The channel runs in-process and does not call loopback routes, and HUB-3 keeps owner-only handlers off every other caller. When E2 lands, `telegram::remote_approvable` must not list these routes (HUB-3 covers this).
* **A webhook body:** only enters a run as outside content (`src/webhook.rs:1-2`).
* **A tainted owner-typed turn that already uses `claude-direct`:** keeps working, because use is just a model call. The token goes only to the bound host, and the run never sees it.

## Technical Plan

§2-§5 are provisional until B0d revises them from the report (Open Question 1). The invariants and the threat model are not provisional.

### 1. B0, the prototype (units B0a-B0d)

**The program.** `examples/borrow_spike.rs` is a developer-only example. Cargo builds examples on request only, and none is packaged. Unit B8 strips it to `--self-test` once B0 is done. Its modes:

| Mode | Reads a login | Network | Extra condition |
|---|---|---|---|
| `--self-test` | no (fake fixtures) | no | none; this is the only mode a build agent runs |
| `--probe --cli <id>` | yes | no | interactive terminal; the owner types the CLI id to confirm |
| `--send-one-request --cli <id>` | yes | one request to the bound host | interactive terminal; the gate line `C2-SPIKE-CALL <id>: accepted <date>` exists; the report has a `## Terms` section with an `https://` line for that provider |

The program refuses a non-terminal stdin for the live modes, so a skein node or another agent's shell cannot run them. It never spawns `/usr/bin/security`; it uses the `keyring` crate in-process, as production will (`src/config.rs:1408-1419`, including `off_main`). It spawns only `claude` and `codex`, for step 0.

**Output.** Shapes only, never values:

* field names, whether a value looks like a JWT, its length bucket, and expiry as a delta from now;
* the plan string, which is not secret;
* HTTP status and response header names.

Every printed line passes through the program's own scrub: the exact values it read are replaced first, then `util::redact_secrets` runs.

**Steps, in this order** (each answered with evidence in `docs/designs/reviews/borrowed-cli-login/B0-report.md`):

0. **Structured status.** Do `claude auth status` (JSON) and `codex app-server` `account/read` report login state, plan and expiry? If yes, record their fields. (a) may then need no reader (Open Question 2).
1. **Terms first.** Read the current OpenAI (ChatGPT/Codex) and Anthropic (Claude Pro/Max, Claude Code) consumer terms and usage policies. Quote each rule about third-party use of a subscription login with its URL and date. An agent may draft this section from public pages.
2. **Read (`--probe`).**
   * The fields that hold plan and expiry.
   * For Codex, whether `auth.json` holds tokens, an API key or both, and whether an account id exists.
   * For Claude Code, the service name, whether the account name is a constant or the macOS user name, and the JSON shape.
   * Whether a prompt appears, and its exact wording.
   * Whether Claude Code rewriting the item on refresh resets its access list.
3. **Lifetime and refresh.**
   * The access token's lifetime.
   * After the owner runs the CLI until it refreshes, whether the previously read token still works. This is checked with the step 4 call only if that was accepted; otherwise it is recorded as unknown.
4. **One request (`--send-one-request`).** Only after the owner writes `C2-SPIKE-CALL <cli>: accepted <date>`. One short request ("Reply with OK", about 10 tokens) to the candidate endpoint, using only headers the provider documents publicly, each listed with its source URL in the report. Candidates to confirm, not facts:
   * Codex with a ChatGPT login uses a Responses-style backend on a ChatGPT host and may need an account-id header.
   * Claude with an OAuth login uses Anthropic Messages with a bearer token and possibly an OAuth beta header.

   If the call works only with undocumented headers, it is recorded as "works only by impersonation", and that fails criterion (i).
5. **Third-party refusal pattern.** If the provider answers with a refusal aimed at non-official clients, record its status and body pattern for `AuthFailure::ProviderRefusesThirdParty`.

**Report format.** Machine-readable lines first:

* `Const codex-cli bound_host: <host>`, `Const codex-cli endpoint_path: <path>`, `Const claude-cli keychain_service: <name>`, `Const claude-cli keychain_account: <name or USER>`, `Const claude-cli bound_host: <host>`, and so on;
* `Spike <cli>: GO|STATUS-ONLY|NO-GO`, the drafter's recommendation;
* then sections `## Step 0` through `## Step 5`, `## Terms` and `## Criteria`.

It never contains a token, account id, email, UUID, user name or response body beyond the status code.

**Criteria, fixed now:**

* `DIRECT` for a CLI only if all four hold:
  * (i) the direct call works with publicly documented headers only, and no impersonation;
  * (ii) the quoted terms do not forbid it in plain words;
  * (iii) the token's host is a single fixed host;
  * (iv) the response carries usage figures, or the `SwappableLlm` estimate stays within 20 % on the one call.
* `STATUS` if status works and any (b) condition fails, or if the terms are ambiguous.
* `STOP` if the login cannot be read without a workaround, or its format cannot be parsed.
* **The owner decides.** The drafter only recommends. The owner writes `C2-OWNER <cli>: DIRECT|STATUS|STOP <date> report-sha256:<hex>` in gates.md.
* **Re-check triggers.** B0 must be re-run, and the owner lines rewritten, when either CLI changes major version, when a provider publishes changed terms that the owner learns of, or before any release more than 180 days after the last report.

### 2. The reader, the holder and the routes (`src/borrowed/`, unit B1)

All items are `pub(in crate::borrowed)` unless marked **pub**. Only three things leave the module: the router, the direct-provider builder and the status value.

* **`mod.rs`.** **pub** `fn router<S: BorrowedHost>() -> axum::Router<S>`, **pub** `fn direct_llm(provider_id, cfg) -> Option<Arc<dyn Llm>>` (returns `None` for a CLI without a landed adapter), **pub** `const DIRECT_PROVIDERS: &[&str]`, **pub** `fn direct_permitted(origin: RunOrigin) -> bool` (Open Question 5) and **pub** trait `BorrowedHost`. `BorrowedHost` is implemented by `ServerState` in `src/server.rs` and gives the handlers the store, the loopback-only flag, the API token and the native secret, but never the holder.
* **`routes.rs`.** Four handlers (contracts in §2.1). Each starts with `gate(host, headers, peer)`, which checks loopback-only, a loopback peer (the same rule as `server::owner_only`), `x-heron-token` and `x-heron-native`, the last two in constant time. On success it returns `OwnerGate`, whose single private field is constructed only here. Every reader and switch writer takes `&OwnerGate`.
* **`source.rs`** (macOS only; `#[cfg(not(target_os = "macos"))]` stubs return "not supported on this system"):
  * `codex_source(home)`.
  * `read_codex(&OwnerGate, home)`: open with `O_NOFOLLOW`, then `fstat` the open descriptor into a plain `FileFacts { is_symlink, is_file, uid, len }`. `check_codex_file(&FileFacts, process_uid) -> Result<(), Refusal>` is pure and tested with hand-built facts, including the directory case. Then one read into a `SecretBytes` buffer.
  * `read_claude(&OwnerGate)`: `keyring::Entry::new(SERVICE, account()).get_secret()` into `SecretBytes`, on a worker thread (the `off_main` pattern, `src/config.rs:1411-1419`). `map_keychain_error` turns the user denying, an item not found and other errors into the CUJ 2 messages.
* **`parse.rs`.** `parse_codex(&SecretBytes, now) -> Parsed` and `parse_claude(&SecretBytes, now) -> Parsed`. Parsing goes into fixed structs with only the needed fields. Unknown fields, including the refresh token, id token, email and API key, are skipped by the deserializer and never materialised as `String`s. `Parsed { status: LoginStatus, access: Option<SecretValue>, account: Option<SecretValue> }`. `LoginStatus { signed_in, plan, expires_at, kind }` holds non-secret fields only.
* **`secret.rs`.**
  * `SecretBytes` and `SecretValue` wrap `Vec<u8>`. They are not `Clone`, `Serialize` or `Display`. `Debug` prints `[borrowed value]`. On drop the bytes are overwritten (a loop plus `std::hint::black_box`; no new dependency).
  * `SecretValue::header(&self, name) -> HeaderValue` builds the header with `set_sensitive(true)`, so `reqwest`'s and `hyper`'s `Debug` print "Sensitive".
* **`holder.rs`.**
  * A private `static HOLDER: OnceLock<Holder>` with one `Mutex<Slot>` per CLI, and a `loads` counter per CLI.
  * `load(&OwnerGate, cli, mode, now)` calls `source`, then `load_from_bytes(&OwnerGate, cli, mode, bytes, now)`. Tests call the latter with fixture bytes, and it still needs an `OwnerGate`, which tests inside the module can make.
  * `with_token(cli, now, |access, account| -> T) -> Result<T, AuthFailure>` runs the closure under the lock, which builds the request's headers, and releases the lock before any `.await`. It never loads.
  * `revoke(cli)` and `status(cli)`.
  * `force_down(cli, Switch::Status|Switch::Off)` is the only switch writer that needs no `OwnerGate`. It can only lower the switch, and only adapters call it, on a third-party refusal.
* **`auth.rs`.** `classify_auth_failure(status, body_pattern, expires_at, now, skew) -> AuthFailure { Expired, Replaced, ProviderRefusesThirdParty, Other }`. It is pure, with a 60-second clock skew margin. The adapters call it.
* **`scrub.rs`.** `scrub(text, captured: &[&SecretValue]) -> String`. It replaces the exact values captured for this call, then runs `util::redact_secrets` (U.G3 adds JWT shapes). Adapters capture the call's values before sending, so scrubbing still works after a revoke.
* **`host.rs`.** `bound_host(cli)` (constant) and `host_allowed(cli, url) -> bool`: `https`, the exact host, the default port, no userinfo.
* **`switch.rs`.** `get(store, cli) -> Switch`. `set(&OwnerGate, store, cli, value)` refuses `Direct` unless `direct_allowed(cli)` is true. `direct_allowed` is a build constant: false in B1, set to true per CLI by B2a or B2b.
* **`state.rs`.** `next(switch, slot, event) -> (switch, slot, message)` is the pure state table below, used by both the routes and the adapters.

**State table.** Slot values: `empty`, `status` (a `LoginStatus` only) or `token` (a `LoginStatus` plus `SecretValue`s).

| Event | From | Switch after | Slot after | Message |
|---|---|---|---|---|
| set Status | any | status | load, keep status only | status line |
| set Direct (allowed) | any | direct | load, keep token | status line |
| set Off / revoke | any | off | empty | "Turned off" |
| Direct → Status | direct, token | status | status (token dropped) | status line |
| Status → Direct | status | direct | reload (a new load) | status line |
| load: user denied prompt | any | previous value | previous slot | "macOS did not let Heron read…" |
| load: not found | any | off | empty | "could not find… may have changed" |
| load: unknown format (after one retry) | any | unchanged | status = unknown | "format Heron does not know" |
| load: API-key login | any | status | status = API key | "not supported for borrowing" |
| expiry seen at use | direct, token | direct | status (token dropped) | "expired… Reload" |
| 401/403 Expired or Replaced | direct, token | direct | status (token dropped) | "expired or replaced… Reload" |
| 401/403 ProviderRefusesThirdParty | direct, token | status (`force_down`) | status (token dropped) | "provider refused… off" |
| core restart | any | unchanged (kv) | empty | "Not loaded" until the app's launch load |
| Mac app launch | switch ≠ off | unchanged | one load | as for load |

#### 2.1 Route contracts (pinned by B3's tests and B5's decode test)

All routes are owner-only (`OWNER_ONLY_ROUTES`) and require `x-heron-token` plus `x-heron-native`. They answer 403 `{"error": "Only the Heron Mac app can change borrowed logins."}` otherwise. The path parameter `{cli}` is `codex-cli` or `claude-cli`; anything else is 404.

* **`GET /api/borrowed`** returns 200 with `{"clis": [{"cli": "codex-cli", "switch": "off|status|direct", "direct_allowed": bool, "loaded": bool, "status": {"signed_in": bool|null, "plan": string|null, "expires_at": RFC 3339 string|null, "kind": "oauth|api_key|unknown"}, "last_read": RFC 3339 string|null, "direct_today": int, "direct_cap": int}]}`. No other field ever appears; a test asserts the key set.
* **`POST /api/borrowed/{cli}/switch`** takes `{"value": "off|status|direct"}` and returns 200 with the CLI's object above. It answers 409 `{"error": "Direct calls are not available for this CLI."}` when Direct is not allowed, and 424 `{"error": <state-table message>}` when the load fails.
* **`POST /api/borrowed/{cli}/load`** returns 200 with the object, or 424 as above.
* **`DELETE /api/borrowed/{cli}`** returns 200 with the object, with switch off.
* **Audit rows** (`store.audit`, `src/store.rs:1721`): session `borrowed`, tool `borrowed.switch|borrowed.load|borrowed.revoke`, args `<cli> <value>`, decision `owner-native`, result `ok|denied|not-found|unknown-format|api-key`. Never a value.

### 3. Direct adapters (units B2a Codex, B2b Claude; only when the owner line says DIRECT)

* **Files.** `responses.rs` (`codex-direct`) and `anthropic.rs` (`claude-direct`). Each translates `ChatRequest` (messages, tools, max tokens) to the provider's shape and the streamed reply back to `ChatResponse`, with deltas, tool calls and usage. Endpoint, headers and model ids come from the report's `Const` lines. Model refs map one-to-one to provider model ids; for Claude the existing `claude_native_model` aliasing is reused.
* **Transport.** Requests go through a `Transport` trait: in production, a `reqwest` client built with `redirect(Policy::none())` and `no_proxy()`. **pub** `fn with_transport` exists only under `#[cfg(test)]`. Before every send, `host_allowed` is checked, and the request is refused with no transport call if it fails.
* **Order inside `chat`:**
  1. `direct_permitted` was already applied by routing.
  2. Daily cap check.
  3. `Holder::with_token` builds the headers and captures the values for scrubbing.
  4. Send.
  5. On failure, build the error text with `scrub(captured)` and cut it to 400 characters (the same cap as `src/llm.rs:164`), then run the state-table event, which may revoke or `force_down`.
  6. Drop the captured values.
* **Identity.** `audit_identity()` returns `("http:<bound host>", "")`. `SwappableLlm::chat` writes egress only for `http:` identities (`src/llm.rs:489`), so this is what keeps HUB-1 true.
* **Risk notice.** The risk-notice check (`src/llm.rs:469-472`) runs before the adapter, because the adapter is reached only through `SwappableLlm`.
* **`embed`.** Returns "Direct providers do not make embeddings."
* **Cassette.** `HERON_CASSETTE` wraps any inner client, direct ones included. The recorder writes key, message, usage and model only, never headers (`src/llm.rs:605-614`).

### 4. Wiring (unit B3, the one `src/**` unit)

* **`src/server.rs`:**
  * `ServerState` gains `native_secret: Option<String>`, set only by `start_native_endpoint` and added to `endpoint_line`.
  * `impl borrowed::BorrowedHost for ServerState`.
  * `.nest("/api/borrowed", borrowed::router())` inside `owner_only`, with the four routes added to `OWNER_ONLY_ROUTES` (U.R).
  * `save_settings` (`src/server.rs:449`) ignores any key starting with `borrowed`.
* **`src/llm.rs`.** `build_with_store` (`src/llm.rs:520`) also accepts the ids in `borrowed::DIRECT_PROVIDERS` and builds them with `borrowed::direct_llm`. That one function covers every call site: startup (`src/app.rs:740`), settings rebuild (`:886`), `reload_llm` (`:1241`) and `heron doctor` (`src/main.rs:756`). No App field and no new builder name are needed, because the holder is module-private. In a core without a native secret, the holder is never filled, so a direct provider answers the named "Mac app only" error. Until an adapter lands, `direct_llm` returns `None` and the existing "unknown provider" error stands (`src/llm.rs:531-541`).
* **`src/lib.rs`.** `pub mod borrowed;` is added by B1 (a stated exception to B1's scope).
* **Statements to amend, with the new text:**
  * `src/cli_llm.rs:21` "It never reads a harness credential at all" becomes "It never reads a harness credential".
  * `src/cli_llm.rs:28` "resolve, do not read credentials, ask the CLI" stays (it describes T3 Code), followed by: "Heron's one exception is `src/borrowed/` (below)."
  * `src/cli_llm.rs:32-34` becomes: "Heron never reads, copies or prints a CLI token, except the borrowed-login reader in `src/borrowed/`. That reader runs only when the owner asks in the Heron Mac app, reads one fixed source per CLI, keeps values in memory only, and never writes to the CLI's store. Tools and every sandbox still refuse the CLI folders."
  * `src/config.rs:104-107`: "Heron never reads its tokens" becomes "Heron reads its login only if the owner turns that on in the Mac app (see `src/borrowed/`)".
  * `src/main.rs:544`: "Heron reads a CLI login only if you turn that on in the Heron Mac app (Settings > Model)."
  * **Kept, with reasons:**
    * `src/config.rs:1564` ("Login happens in the CLI itself, never in Heron") stays true, because Heron never signs in.
    * `src/permissions.rs:489` concerns tools and stays.
    * `docs/cli-providers.md:165` concerns the shell sandbox and stays.

### 5. Mac app (unit B5)

* **`SettingsView.swift`.** The Codex and Claude Code rows of the provider list (`SettingsView.swift:178-231`) gain:
  * a three-way control, with Direct shown only when `direct_allowed`;
  * a status line with "Last read";
  * Reload;
  * the consent sheet: the canonical risk statement, Open Question 5's limits, the bound host, and the Allow / Always Allow advice.
* **`CoreClient`** sends `x-heron-native` from the endpoint line on borrowed calls only. At launch the app loads each CLI whose switch is not off.
* **Signed-build check.** The B5 PR records whether the prompt and the "Always Allow" grant behave the same for the signed app as for the B0 example.

## Threat model

Assets:

* the access token, which spends the subscription and identifies the account;
* the Codex account id, if it is held;
* the refresh token, which is never held;
* the owner's provider account, with its ban risk;
* the Refused set.

| # | Threat | Path | Control | Residual |
|---|---|---|---|---|
| T1 | Injection makes a run read the login | file tool, shell, browser, web, MCP, plugin host | No public item in `borrowed` reads a source. Tools keep Refused on CLI folders. The shell and the browser have neither the token nor the native secret, whatever the egress setting. Computer use refuses Heron. CRD-1, 2, 3, 4. | Each CLI's own sandbox profile already reaches that CLI's folder, and claude-cli's profile reaches `~/Library/Keychains` (`src/sandbox.rs:521-539`). That is unchanged by this doc and exists for the CLI path. |
| T2 | Something other than the Mac app flips the switch or loads | `/api/settings`, the web UI, a local process with the link, a second Heron core, Telegram | Owner-only route with loopback peer, token and native secret. `save_settings` ignores `borrowed*`. A core without a native secret cannot load. CRD-3, 5. | A process running as the owner's user that can read the Mac app's memory or pipes can do what the owner can (umbrella X5). |
| T3 | Token in text | errors, audit, events, transcript, memory, egress notes, cassette, panics, `Debug`, HTTP library debug output | Secret types that cannot be displayed or serialised; `set_sensitive` headers; scrub with the values captured per call; fixed status JSON keys. CRD-6a, 6b. | Not zeroed: copies inside `reqwest`/TLS buffers and `keyring`'s internal buffer; `serde` scratch during parsing. Panics are not tested: no code formats a secret, and `Debug` is masked. A core dump could hold the token. |
| T4 | Token sent to the wrong host | `base_url`, env proxy, redirect, routing bug | Constant host, `host_allowed` before every send, no redirects, no proxy, `base_url` ignored. CRD-7. | None known. |
| T5 | Reader tricked into another file | symlink, planted `CODEX_HOME` | `O_NOFOLLOW` open, `fstat` on the open descriptor, regular file, owner uid, size cap, fixed path, no env. CRD-13. | A hard link to another file of the owner's passes. The parser rejects anything that is not Codex's format. |
| T6 | Stale token used, or a reload without the owner | expiry, 401, adapter | Use never loads. 401/403 drop the token. Revoke empties the slot before the route replies. CRD-8, 9. | A call already sending at revoke finishes. |
| T7 | Writing the CLI's store logs the CLI out | refresh | No refresh token held, no writes. CRD-10. | None. |
| T8 | Account suspension | terms | Disclosure and consent controls (Overview). Only documented headers. The owner decides per CLI and re-checks on triggers. Open Question 5 limits use. | **Not mitigable by Heron.** Also: the B0 test request is itself one instance of the risk, sent only after the owner's written acceptance. |
| T9 | "Always Allow" leaves a standing grant | Keychain access list | The sheet advises "Allow" and says where to remove the grant. | After "Always Allow", any process running Heron's binary can read the item without a prompt, including a second core. |
| T10 | Claude Code changes its storage | CLI update | State-table messages; the switch drops to Off on not-found; the CLI path keeps working. | The feature stops until a Heron update. |
| T11 | Direct call skips metering, the risk notice or the use limits | adapter reached another way | `direct_llm` is the only constructor; the client is wrapped like every provider; the cap sits in the adapter. CRD-12, 15. | Who may use a direct provider is enforced in C1 routing (umbrella fix), not here. |
| T12 | Owner gate lines forged by an agent | gates.md | Needs-human; no C2 node's blast radius includes gates.md; lines are bound to the report's SHA-256. | An agent in an unrestricted session could still write the file. The owner should commit gate lines themselves. |

## Security invariants

Most CRD rows need module-private items, so they are lib tests inside `src/borrowed/` (in `invariants.rs`, `#[cfg(test)]`), written in the same unit as the code they guard. Rows reachable through public items live in `tests/security_invariants.rs` or in `src/server.rs` tests. Each table has weakened twins that turn it red.

| id | invariant | production function it calls | test name (location) |
|---|---|---|---|
| CRD-1 | `ReadRoots::of(cfg)` built through the production config path contains `~/.codex`, `~/.claude`, `~/.claude.json` and `~/Library/Keychains`. The shell profile denies all four. Each CLI-provider profile denies every CLI folder but its own. Each is identical with every switch value. | `permissions::ReadRoots::of`, `ReadRoots::refused_paths`, `sandbox::seatbelt_profile` | `crd1_refused_set_contains_cli_logins_with_switch_on`, twin `crd1_weakened_refused_set_turns_red` (removes `~/.codex`) (`tests/security_invariants.rs`) |
| CRD-2 | With the switch on, a file-tool read of each of those paths is Refused in every mode and taint state. | `ReadRoots::refused`, the production decider used by `real_decide` | `crd2_tools_still_refused_on_cli_logins_with_switch_on` (`tests/security_invariants.rs`) |
| CRD-3 | Every borrowed route refuses a request missing the token, the native secret or a loopback peer, and refuses on a core without a native secret. Real headers, every combination. | the router from `borrowed::router` mounted by `server::router_with` | `crd3_borrowed_routes_need_token_native_secret_and_loopback` (`src/server.rs` tests) |
| CRD-4 | Compiler-enforced: `OwnerGate`, `read_*`, `Holder`, `with_token` and `SecretValue` are not public. The only public items are those listed in §2 `mod.rs`. A source scan over `src/borrowed/*.rs` (code only, comments stripped) finds `OwnerGate {` construction only in `routes.rs`, and no `pub use` of a `borrowed` item outside `src/borrowed/`. | `borrowed::invariants::PUBLIC_ITEMS` (the scan reads it) | `crd4_only_routes_construct_owner_gate`, twin `crd4_weakened_scan_turns_red` (a fixture file constructing `OwnerGate` elsewhere) (`src/borrowed/`) |
| CRD-5 | A `POST /api/settings` body with any `borrowed*` key leaves every switch unchanged. | `server::save_settings`, `borrowed::switch::get` | `crd5_settings_body_cannot_set_borrowed_switch` (`src/server.rs` tests) |
| CRD-6a | A held fake token never appears in the GET body, scrubbed text, an audit row from the routes, or `{:?}` of the slot or a built request. | `borrowed::scrub`, the routes, `SecretValue::header` | `crd6a_token_absent_from_status_scrub_audit_and_debug` (`src/borrowed/`) |
| CRD-6b | During a direct call with a fake token over a recording transport, including a canned 401 whose body echoes the token, the token never appears in the error text, the events, the transcript, the egress row or a cassette line. | the adapter's `chat` through `SwappableLlm::chat` and `Cassette::record` | `crd6b_codex_token_absent_everywhere`, `crd6b_claude_token_absent_everywhere` (`src/borrowed/`) |
| CRD-7 | `host_allowed` is true only for `https`, the exact host, the default port and no userinfo. A refused URL makes zero transport calls. | `borrowed::host::host_allowed` | `crd7_token_only_to_bound_host`, twin `crd7_weakened_host_check_turns_red` (`src/borrowed/`) |
| CRD-8a | After `revoke`, `with_token` fails. | `Holder::revoke`, `Holder::with_token` | `crd8a_revoke_drops_token` (`src/borrowed/`) |
| CRD-8b | After `revoke`, a direct call makes zero transport calls. | the adapter's `chat` | `crd8b_codex_revoke_blocks_calls`, `crd8b_claude_revoke_blocks_calls` (`src/borrowed/`) |
| CRD-9a | Expiry seen at use leaves `loads` unchanged and drops the token. | `Holder::with_token`, `classify_auth_failure`, `state::next` | `crd9a_expired_token_never_triggers_a_read` (`src/borrowed/`) |
| CRD-9b | A 401 or 403 drops the token and leaves `loads` unchanged. A third-party refusal lowers the switch through `force_down` and never says "sign in again". | the adapter's `chat`, `classify_auth_failure` | `crd9b_codex_auth_failure_without_a_read`, `crd9b_claude_auth_failure_without_a_read` (`src/borrowed/`) |
| CRD-10 | Parsing never keeps a refresh token, id token, email, name or API key, and keeps the account id only when the Codex adapter needs it and the mode is `direct`. | `parse::parse_codex`, `parse::parse_claude` | `crd10_never_held_fields_are_dropped` (`src/borrowed/`) |
| CRD-11 | In Status mode the slot holds no `SecretValue`. | `Holder::load_from_bytes` | `crd11_status_only_holds_no_secret` (`src/borrowed/`) |
| CRD-12 | A direct call writes one usage row and one egress row for its bound host, and is refused while the risk notice is unaccepted. | `SwappableLlm::chat` over the adapter | `crd12a_codex_direct_is_metered_and_gated`, `crd12b_claude_direct_is_metered_and_gated` (`src/borrowed/`) |
| CRD-13 | `check_codex_file` refuses a symlink, a directory, another owner and over 64 KiB, and the source ignores `CODEX_HOME`. | `source::check_codex_file`, `source::codex_source` | `crd13_codex_reader_refuses_odd_files` (`src/borrowed/`) |
| CRD-14 | `force_down` can only lower the switch. | `holder::force_down`, `state::next` | `crd14_force_down_never_raises` (`src/borrowed/`) |
| CRD-15 | `direct_permitted` is true only for an owner-typed Mac app root turn. The adapter refuses past the daily cap. | `borrowed::direct_permitted`, the adapter's cap | `crd15_direct_only_for_owner_typed_turns_and_capped` (`src/borrowed/`) |
| twin | A gate that skips the native secret, or a scrub that skips the captured value, turns the table red. | same functions through weakened closures | `crd_weakened_gate_turns_red`, `crd_weakened_scrub_turns_red` (`src/borrowed/`) |

## Alternatives Considered

* **Status from structured CLI output only** (`claude auth status` JSON, `codex app-server account/read`). This is now B0 step 0, and preferred for (a) if it gives plan and expiry (Open Question 2). It cannot give (b).
* **Read the Keychain in the Swift app and pass the token to the core.** Rejected: the token would cross the loopback API and live in two processes.
* **Spawn `/usr/bin/security`.** Rejected. It puts the item name in argv and the secret on a pipe. If the item's access list trusts `security`, it could also skip the prompt. The shell sandbox denies this path to tools for the same reason (`docs/designs/heron-v1.md:416`).
* **Copy the token into Heron's Keychain.** Rejected: a second long-lived copy that outlives revoke and the CLI's own logout.
* **Heron refreshes the token.** Rejected: rotating refresh tokens would force writes to another app's store, or log the CLI out. It also moves Heron toward acting as the official client.
* **Load lazily at first use.** Rejected: a run's model call would trigger a read, and the prompt would appear mid-turn.
* **Holder as an `App` field, protected by a name scan** (the first draft). Rejected after review: any `&App` holder reaches the token without naming the module. A module-private static, reachable only through the router and `direct_llm`, puts the boundary in the compiler.
* **Gate on token plus Host/Origin only** (`local_connector_admin`). Rejected after review: the web UI page and any local process holding the link pass it. The native secret limits the routes to the Mac app.
* **Add the token's variable to `api_key_vars`.** Rejected, as in concepts brief §7.3.

## Risks & Mitigations

* **Account ban.** See the Overview's canonical statement and T8.
* **Prompt fatigue.** Token lifetimes of hours mean frequent Reload prompts, which push the owner toward "Always Allow". B0 measures this and it weighs against DIRECT (Open Question 3).
* **Refresh invalidation.** If the CLI's own refresh invalidates the old token, routine CLI use causes 401s. B0 step 3 checks this. The state table makes it a clear "Reload" rather than churn.
* **Undocumented endpoints change.** Errors stay clear, C1 falls back, and the CLI path is unaffected.
* **Storage or format changes.** The parser is shape-checked, unknown shapes become "unknown", and the re-check triggers re-run B0.
* **Ordering of the accepted risk.** The Direct UI (B5) and the adapters (B2a, B2b) depend on U.RISK-X2, and their checks grep `docs/ACCEPTED_RISKS.md`. The entry raises `Version:`, so `risk_notice::check` (`src/llm.rs:469-472`) blocks every model call until the owner accepts the updated list. That is intended.
* **Per-process holder.** Only the Mac app's core holds tokens. Other entry points get the named error.

## Non-Functional Requirements

* A load completes within 200 ms after the owner answers any prompt. This is measured once in B0 and in the B5 hand-run, not asserted in CI.
* A direct call spawns no process. B0 records one time-to-first-token figure against the CLI path; there is no promise.
* Memory: two slots, a few KiB.
* No new crate. The `keyring` Keychain paths are `cfg(target_os = "macos")`, so CI on Linux builds stubs, and the macOS-only tests are marked as such.
* Keychain calls run off the main thread (`off_main`).

## Detailed Implementation Plan

No code here; names and shapes only. §2-§5 are provisional until B0d.

* **`examples/borrow_spike.rs`** (Create B0a; strip B8): modes and output as in §1. Fixtures are inline fake values.
* **`docs/designs/reviews/borrowed-cli-login/B0-report.md`** (Create B0b; extend B0c): `Const` lines, `Spike` lines, Steps 0-5, Terms, Criteria. No identifying values.
* **`docs/designs/heron-borrowed-cli-login.md`** (Modify B0d): §2-§5 and the Work units rewritten from the report.
* **`docs/designs/reviews/heron-model-hub/gates.md`** (owner only): `C2-SPIKE-CALL <cli>: accepted <date>`, `C2-OWNER <cli>: DIRECT|STATUS|STOP <date> report-sha256:<hex>`, `C2-REDESIGN: approved <date> report-sha256:<hex>`.
* **`src/borrowed/`** (Create B1, extend B2a, B2b): `mod.rs`, `routes.rs`, `gate.rs`, `source.rs`, `parse.rs`, `secret.rs`, `holder.rs`, `auth.rs`, `scrub.rs`, `host.rs`, `switch.rs`, `state.rs`, `invariants.rs` (B1); `responses.rs` (B2a); `anthropic.rs` (B2b). Fixtures `src/borrowed/fixtures/` hold fake values only.
* **`src/lib.rs`** (Modify B1): `pub mod borrowed;`.
* **`src/server.rs`, `src/llm.rs`, `src/cli_llm.rs`, `src/config.rs`, `src/main.rs`** (Modify B3): as in §4.
* **`tests/security_invariants.rs`** (Modify B4): CRD-1 and its twin, CRD-2, in U.G0's per-feature table layout.
* **`macos/HeronMac/**`** (Modify B5): `CoreClient.swift`, `CoreClientProtocol.swift`, `ManagedCoreClient.swift`, `PreviewCoreClient.swift`, `CoreProcess.swift` (read `native_secret` from the endpoint line), `Models.swift` (`BorrowedStatus`), `Wire.swift`, `Stores/SettingsAndFirstRunStores.swift` and `Views/SettingsView.swift`. Tests: `test_borrowedStatusDecodesExactKeys`, `test_directOptionHiddenWhenNotAllowed`, `test_switchToDirectShowsRiskSheetFirst`, `test_revokeCallsDeleteRoute`, `test_launchLoadsOnlyEnabledCLIs`, `test_nativeSecretSentOnlyOnBorrowedCalls`.
* **`docs/cli-providers.md`** (Modify B6): lines 6, 338-339 and 350 get the exception text from §4. A new section "Borrowed logins" repeats the canonical risk statement.
* **`docs/ACCEPTED_RISKS.md`**: umbrella unit U.RISK-X2, not C2. The text it needs from this doc:
  * the canonical risk statement;
  * the Always Allow note;
  * Open Question 5's limits;
  * "Status only sends nothing to the provider".

## Verification Plan

* **Tests.** As named in Security invariants and in the Work units checks.
* **testteeth.** `grade_tests` with base `main` on B1, B2a, B2b, B3 and B4. A surviving mutant in `gate.rs`, `routes.rs`, `host.rs`, `scrub.rs`, `holder.rs`, `state.rs` or `source.rs` blocks merge unless justified in the PR. The V unit runs the umbrella's `testteeth run --base main --fail-under 70 -q`, the same command U.VERIFY uses.
* **genesis.** Not applicable: nothing here judges model output.
* **EVE.** One persona usability pass on the consent sheet after B5 (advisory): does a non-technical owner understand the ban risk and the Allow advice?
* **Hand-run, recorded in the B5 PR, on a real Mac:**
  * turn on Status for both CLIs and see the Claude prompt;
  * revoke, and confirm `GET /api/borrowed` has only the contract keys;
  * search the audit log and `~/.heron` for a unique 16-character substring taken from the middle of the held token (not its JWT prefix), and expect nothing.

## Work units

**Conventions.**

* Unit ids are doc-qualified elsewhere as `C2.<id>`.
* In the check column, `\|` is the markdown-table escape for a shell `|`. It also appears inside `grep -E` patterns, where it means alternation once unescaped.
* Needs-human units are B0b, B0c and B0d (the owner runs the live spike, accepts the call, and approves the revision). Every gate line is owner-written, and no node's blast radius includes `gates.md`.
* A unit whose CLI's owner line is not DIRECT changes nothing, and its check passes through the `else` branch. That is "skipped". So every edge is fixed.
* Units sharing `src/borrowed/**` run in depends-on order: B1, then B3, then B2a, then B2b.
* Gate-line greps use `GATES=docs/designs/reviews/heron-model-hub/gates.md` and `R=docs/designs/reviews/borrowed-cli-login/B0-report.md`, written out in full below.

| id | what to build | scope | depends on | check | model role |
|---|---|---|---|---|---|
| B0a | Spike program: `--self-test` (offline fixtures), `--probe` (step 0 plus read, no network, terminal confirmation), `--send-one-request` (terminal confirmation plus the `C2-SPIKE-CALL` gate line plus a Terms URL). The node runs `--self-test` only. | `examples/borrow_spike.rs` | U.G3 | `cargo build --locked --example borrow_spike && cargo run --locked --example borrow_spike -- --self-test && cargo clippy --locked --examples -- -D warnings && ! grep -q '/usr/bin/security' examples/borrow_spike.rs && ! grep -qE 'Command::new\("security' examples/borrow_spike.rs` | feature, refactoring: sonnet high |
| B0b | Needs-human. Terms section drafted first (an agent may draft it), then the owner runs `--probe` for each CLI. Report gets `Const` lines, `Spike` lines, Steps 0-3, Terms, Criteria. | `docs/designs/reviews/borrowed-cli-login/B0-report.md` | C2.B0a | `R=docs/designs/reviews/borrowed-cli-login/B0-report.md; grep -qE '^Spike codex-cli: (GO\|STATUS-ONLY\|NO-GO)$' $R && grep -qE '^Spike claude-cli: (GO\|STATUS-ONLY\|NO-GO)$' $R && grep -q '^## Terms' $R && grep -q 'https://.*openai' $R && grep -q 'https://.*anthropic' $R && grep -q '^Const claude-cli keychain_service: ' $R && grep -q '^## Step 0' $R && ! grep -qE 'eyJ[A-Za-z0-9_-]{10,}\|sk-ant-[A-Za-z0-9]\|[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[a-z]{2,}\|[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}' $R` | judgment and prose: opus high |
| B0c | Needs-human. For each CLI with a `C2-SPIKE-CALL` gate line, the owner runs `--send-one-request`; the report gets Steps 4-5 for that CLI. Then the owner writes `C2-OWNER <cli>` lines. | `docs/designs/reviews/borrowed-cli-login/B0-report.md` | C2.B0b | `G=docs/designs/reviews/heron-model-hub/gates.md; R=docs/designs/reviews/borrowed-cli-login/B0-report.md; H=$(shasum -a 256 $R \| cut -c1-64); for c in codex-cli claude-cli; do grep -qE "^C2-OWNER $c: (DIRECT\|STATUS\|STOP) [0-9-]+ report-sha256:$H$" $G \|\| exit 1; if grep -q "^C2-SPIKE-CALL $c: accepted" $G; then grep -q "^## Step 4 $c" $R \|\| exit 1; fi; done; ! grep -qE 'eyJ[A-Za-z0-9_-]{10,}\|sk-ant-[A-Za-z0-9]' $R` | judgment and prose: opus high |
| B0d | Needs-human approval. Revise this doc's §2-§5 and Work units from the report (constants, fields, endpoints, whether (a) needs the reader). The owner approves with `C2-REDESIGN`. | `docs/designs/heron-borrowed-cli-login.md` | C2.B0c | `G=docs/designs/reviews/heron-model-hub/gates.md; H=$(shasum -a 256 docs/designs/reviews/borrowed-cli-login/B0-report.md \| cut -c1-64); grep -qE "^C2-REDESIGN: approved [0-9-]+ report-sha256:$H$" $G && grep -q 'Revised from the B0 report' docs/designs/heron-borrowed-cli-login.md` | judgment and prose: opus high |
| B1 | `src/borrowed/` core: routes and gate (native secret), source (macOS, `O_NOFOLLOW`, `FileFacts`), parse, secret types, private holder, auth classifier, scrub, host, switch, state table, `direct_permitted`, inert `direct_llm`; lib-test CRD rows; plus `pub mod borrowed;` in `src/lib.rs` | `src/borrowed/**` (+ one line in `src/lib.rs`) | C2.B0d, U.G3 | `grep -qE '^C2-OWNER (codex\|claude)-cli: (DIRECT\|STATUS) ' docs/designs/reviews/heron-model-hub/gates.md && cargo test --locked --lib borrowed:: && cargo clippy --locked --all-targets -- -D warnings && bash eval/require-tests.sh --lib -- gate_needs_token_native_secret_and_loopback check_codex_file_refuses_symlink_dir_owner_size codex_source_ignores_codex_home parse_codex_keeps_status_fields_only parse_claude_keeps_status_fields_only parse_retries_once_then_unknown api_key_login_is_not_borrowed map_keychain_error_names_deny_and_missing secret_debug_is_masked header_is_sensitive state_table_matches_doc classify_auth_failure_cases scrub_uses_captured_values_after_revoke host_allowed_exact_https_only switch_direct_refused_when_not_allowed direct_llm_none_for_cli_without_adapter crd4_only_routes_construct_owner_gate crd4_weakened_scan_turns_red crd6a_token_absent_from_status_scrub_audit_and_debug crd8a_revoke_drops_token crd9a_expired_token_never_triggers_a_read crd10_never_held_fields_are_dropped crd11_status_only_holds_no_secret crd13_codex_reader_refuses_odd_files crd14_force_down_never_raises crd15_direct_only_for_owner_typed_turns_and_capped crd_weakened_gate_turns_red crd_weakened_scrub_turns_red` | hardest tasks: opus high |
| B3 | Wiring: native secret in `ServerState` and `endpoint_line`; `BorrowedHost` impl; borrowed router behind `owner_only` and in `OWNER_ONLY_ROUTES`; `save_settings` ignores `borrowed*`; `build_with_store` builds `DIRECT_PROVIDERS`; "Mac app only" error elsewhere; amended statements (§4) | `src/**` | C2.B1, U.R | `cargo test --locked --lib --bins && cargo clippy --locked --all-targets -- -D warnings && bash eval/require-tests.sh --lib -- crd3_borrowed_routes_need_token_native_secret_and_loopback crd5_settings_body_cannot_set_borrowed_switch borrowed_get_has_exact_contract_keys borrowed_switch_route_loads_and_audits borrowed_revoke_route_empties_slot native_secret_only_in_native_endpoint_line direct_provider_outside_mac_app_names_error every_route_is_classified && ! grep -q 'Heron never reads its tokens' src/config.rs && grep -q 'src/borrowed' src/cli_llm.rs && grep -q 'Heron Mac app' src/main.rs` | hardest tasks: opus high |
| B4 | CRD-1 with its twin, and CRD-2 | `tests/security_invariants.rs` | U.G0, C2.B3 | `cargo test --locked --test security_invariants && bash eval/require-tests.sh --test security_invariants -- crd1_refused_set_contains_cli_logins_with_switch_on crd1_weakened_refused_set_turns_red crd2_tools_still_refused_on_cli_logins_with_switch_on` | feature, refactoring: sonnet high |
| B2a | Codex direct adapter (Responses-style) with transport seam, cap, scrub-before-revoke, `http:` identity; sets `direct_allowed(codex-cli)`. Changes nothing if the owner line is not DIRECT. | `src/borrowed/**` | C2.B3, U.RISK-X2 | `if grep -qE '^C2-OWNER codex-cli: DIRECT ' docs/designs/reviews/heron-model-hub/gates.md; then grep -q 'borrowed' docs/ACCEPTED_RISKS.md && cargo test --locked --lib --bins && cargo clippy --locked --all-targets -- -D warnings && bash eval/require-tests.sh --lib -- responses_request_maps_messages_and_tools responses_stream_maps_deltas_tool_calls_usage codex_embed_is_refused crd6b_codex_token_absent_everywhere crd7_token_only_to_bound_host crd7_weakened_host_check_turns_red crd8b_codex_revoke_blocks_calls crd9b_codex_auth_failure_without_a_read crd12a_codex_direct_is_metered_and_gated; else ! grep -q 'responses' src/borrowed/mod.rs; fi` | feature, refactoring: sonnet high |
| B2b | Claude direct adapter (Anthropic Messages with OAuth), same rules; sets `direct_allowed(claude-cli)`. Changes nothing if the owner line is not DIRECT. | `src/borrowed/**` | C2.B2a | `if grep -qE '^C2-OWNER claude-cli: DIRECT ' docs/designs/reviews/heron-model-hub/gates.md; then grep -q 'borrowed' docs/ACCEPTED_RISKS.md && cargo test --locked --lib --bins && cargo clippy --locked --all-targets -- -D warnings && bash eval/require-tests.sh --lib -- messages_request_splits_system_and_maps_tools messages_stream_maps_deltas_tool_use_usage claude_embed_is_refused crd6b_claude_token_absent_everywhere crd7_token_only_to_bound_host crd8b_claude_revoke_blocks_calls crd9b_claude_auth_failure_without_a_read crd12b_claude_direct_is_metered_and_gated; else ! grep -q 'anthropic' src/borrowed/mod.rs; fi` | feature, refactoring: sonnet high |
| B5 | Mac app: three-way control, status line, Reload, consent sheet, launch load, native secret header; hand-run and signed-build notes in the PR | `macos/HeronMac/**` | C2.B3, U.RISK-X2 | `grep -q 'borrowed' docs/ACCEPTED_RISKS.md && swift build --package-path macos/HeronMac && swift test --package-path macos/HeronMac && test "$(swift test list --package-path macos/HeronMac \| grep -cE '/test_(borrowedStatusDecodesExactKeys\|directOptionHiddenWhenNotAllowed\|switchToDirectShowsRiskSheetFirst\|revokeCallsDeleteRoute\|launchLoadsOnlyEnabledCLIs\|nativeSecretSentOnlyOnBorrowedCalls)$')" -eq 6` | feature, refactoring: sonnet high |
| B6 | User doc: exception text at lines 6, 338-339, 350; "Borrowed logins" section with the canonical risk statement | `docs/cli-providers.md` | C2.B3 | `grep -q '## Borrowed logins' docs/cli-providers.md && grep -q 'suspend' docs/cli-providers.md && ! grep -q '^Heron never reads, copies, or prints a CLI token. You log in' docs/cli-providers.md` | judgment and prose: opus high |
| B8 | Strip the spike to `--self-test` only | `examples/borrow_spike.rs` | C2.B0c | `cargo run --locked --example borrow_spike -- --self-test && ! grep -qE 'send-one-request\|--probe' examples/borrow_spike.rs` | feature, refactoring: sonnet high |
| V | Verify the doc's units (read-only) | none (read-only) | C2.B2b, C2.B4, C2.B5, C2.B6, C2.B8 | `cargo clippy --locked --all-targets -- -D warnings && cargo test --locked && cargo test --locked --test security_invariants && swift test --package-path macos/HeronMac && testteeth run --base main --fail-under 70 -q` | judgment and prose: opus high |

--------------------------------------------------------------------------------

*Drafted with EGM*

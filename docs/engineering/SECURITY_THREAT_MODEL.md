# Security threat model

Scope: Heron running on one person's computer, talking to a model provider they chose.

## What is protected

1. The user's files, inside and outside the working folder.
2. Secrets: model keys, mail passwords, anything in key folders or `.env` files.
3. Heron's own state: memories, tasks, reminders, automations, persona, skills.
4. What leaves the computer: nothing private should go anywhere the user did not choose.
5. The record of what happened (activity log).

## Who can act against it

| Actor | What they control | Main route |
|---|---|---|
| Author of outside content | A web page, an email, a document, a calendar entry, an MCP tool's output | Hidden instructions the model may follow (prompt injection) |
| A malicious or compromised MCP server | Its tool descriptions and outputs, and its own process | Rewriting descriptions after trust; exfiltration through arguments |
| Another local program | Requests to the local API; Heron's MCP server | Guessing the token; calling served tools |
| Someone who finds the Telegram bot | Messages to it | Guessing the pairing code |
| Someone who controls the paired Telegram account | Messages from the owner's own chat | In Auto or Yolo mode, tools run without a prompt (T12) |
| The model itself | Every tool call | Mistakes, or following an injection |

Out of scope: an attacker who already controls the user's account on the machine, and the model
provider (which sees whatever the conversation contains).

## The enforcement point

Every tool call, from every entry point, is classified into one `Effect` and decided by
`Policy::decide_in`. Entry points that reach it: the conversation loop, automation steps
(`Agent::call_tool`), approvals given later (`App::run_parked`), and tool calls from other apps
(`mcp::serve`). The decision order is fixed:

1. `Forbidden` is refused in every mode.
2. The user's deny rules beat every allow.
3. Read-only mode refuses everything that changes anything.
4. A read that may expose secrets always asks.
5. After outside content has entered the conversation, anything that changes state or sends
   model-composed text out asks, in every permission mode.
6. Only then: allow rules and the mode's conveniences.

Unrestricted mode ([docs/features/unrestricted.md](../features/unrestricted.md)) is a switch apart from
the modes. While the owner has it on, conversations they type at the computer skip steps 3 to 6, and
`Policy::decide_unbound` says what still asks or is refused.

The full table is the test `permissions::tests::the_decision_table`.

Outside content reaches the model only through tool results, which are wrapped and taint the
conversation. It is never copied into a system prompt: calendar entries in particular (ICS, Google,
Microsoft) are looked up with `upcoming_events` or `search_knowledge` rather than listed up front
(O26-1). The test is
`agent::tests::calendar_entries_stay_out_of_the_prompt_and_taint_the_turn_once_looked_up`.

## Web-fetch address and redirect boundary

HERON's `web_fetch` and `web_search` use an independent HTTP client, separate from any
external browser or model-provider HTTP calls. By default it ignores inherited
`HTTP_PROXY`, `HTTPS_PROXY`, and `ALL_PROXY` variables and resolves each origin
through `PublicOnlyResolver` at connection time. Initial and redirected requests
reject internal/literal hosts; redirects also reject credentials in the URL,
unexpected URL schemes, and HTTPS-to-HTTP downgrades. These checks reduce DNS
rebinding and redirect-based server-side request forgery (SSRF).

`HERON_ALLOW_LOCAL_FETCH` must explicitly equal `1`, `true`, or `yes` to
permit local targets; defining it as `0` or `false` does not enable it. This is
an intentional high-trust override and must not be used in ordinary operation.
`HERON_TRUST_WEB_PROXY=1` deliberately re-enables inherited system proxies.
**That is a trust transfer**: for proxied destinations the proxy resolves the
origin, so HERON cannot enforce its own connect-time origin-IP filter. Only
enable it with a proxy that reliably blocks internal/metadata destinations;
the synchronous hostname/IP checks and redirect host checks remain defense
in depth but are insufficient against DNS rebinding via a permissive proxy.

These are tool-specific transport controls, not a solution for T3 (shell
network egress) or T4 (browser subresource interception). Tests:
`web_fetch_exceptions_require_explicit_true_values`,
`redirect_cannot_escape_origin_safety_policy`, and `ssrf_guard`.

## Connected apps and plugins

How they work is in [features/plugins.md](../features/plugins.md). What an app returns, the
descriptions of its tools, and the text of a plugin HERON did not write are outside content: they
mark the conversation, so every later change or send asks.

One switch loosens this, by the owner's decision of 2026-12-22. It is per app and off at first. With
it on, a look-up runs without asking, also after outside content. A look-up is a tool on the list in
`src/connect/lookups.rs`, checked by hand to read the owner's own account and nothing else, that the
service also marks as read-only. A call with a web address the owner did not give asks. The switch is
offered only for services in HERON's own list, at the listed address, where a look-up asks the owner's
own account. It applies only to turns the owner typed and to their teams: never in a conversation from
an outside channel, a schedule, an automation, a shortcut or a turn HERON started, since an email someone else sent
can set those off, nor in a conversation or team that holds a credential. What counts as typed is held
in memory for the length of the turn (`mcp::AskedTurn`), so a new way to start one asks by default. The
switch stops when the app's tools change, until the owner has looked at them.

A sign-in is tied to the service it is for. The sign-in page, its token address and its registration
address must be one site, and that site the app's own; otherwise the owner is told where the page is
and agrees first, and another listed service's site is refused (`Hub::check_sign_in`). Which hosts
share an owner is judged from their names (`src/connect/site.rs`), so for an app HERON does not list any
other host is asked about. Tokens and keys are saved with the origin they were given for and are not
loaded for another.

What remains: a page with hidden instructions can make an agent put words from the conversation into a
search in an app that has the switch on. Those words reach that service, in the owner's account. A
listed service could change what a listed tool does without saying so. An app the owner adds by address
runs its own sign-in page and can send the browser on from there to another service, which HERON cannot
see. The page that waits tells the owner to close one that belongs to another service, and an answer that
names another issuer is refused. The owner can set any tool to
Never, or leave the switch off so that each use asks.

## Chat stream backpressure

Every event from every session, including background runs and Telegram turns, goes onto one
event bus (`App.events`, `src/events.rs`). Each event carries a `seq` that starts at 1 for each
core process. Clients read the bus through `GET /api/events?since=<seq>`, or through the
`POST /api/chat` SSE response, which is the view of one run's events.

The bus is bounded in two places, so a slow or stalled reader never makes the core allocate
without limit:

- **A ring of the last 10,000 events** (`RING_CAPACITY`) serves clients that reconnect with
  `since`. A `since` older than the ring holds, or newer than the last `seq` (after a core
  restart), gets `resync` at once.
- **A live channel of 1,024 events** (`LIVE_CAPACITY`) feeds connected readers. A reader that
  falls further behind gets `resync` and is dropped. The run carries on; nothing is aborted
  and no event is lost from the bus. After `resync` a client reloads with
  `GET /api/sessions/{id}` and `GET /api/approvals`, then continues from the newest `seq` it has.

A dropped or lagging `/api/chat` response ends only that response. Only `POST /api/cancel` stops
a run. Approvals wait on the bus, not on one stream: an approval nobody answers within the
approval timeout (900 seconds by default, `[server] approval_timeout_secs`) is denied and parked
(`park_approval`): the run carries on without that call, the bus gets `approval_parked`, and the
parked call can be approved later from the approvals list. Tests: `events::tests::lagging_subscriber_gets_resync_and_is_dropped`,
`events::tests::bus_resyncs_when_since_is_too_old`, `server::tests::run_survives_dropped_chat_stream`
and `server::tests::approval_waits_on_the_bus_then_parks_on_timeout`.

The desktop limits its network-to-UI event queue and pending native UI-thread
callbacks to **64 each**. Its incremental SSE parser rejects an individual
line larger than **4 MiB**, even across partial response chunks. This protects
against non-terminating lines and huge serialized messages. Both a broken
connection and parser failure are reported to the UI rather than leaving a
permanently busy conversation.

**Residual limits:** The ring and the live channel bound the *number* of
events, not their individual serialized byte lengths. Other application
channels and event transports require their own audits. Because a run no
longer stops when its reader goes away, a run started by a client that then
disappears keeps using the model until it ends or is cancelled; an approval
nobody answers is denied and parked after the timeout, and the run carries on.
The bounds stop a slow reader from growing memory, but do
not replace per-client rate limits or a complete denial-of-service analysis.

## Known weaknesses (not mitigated)

| # | Weakness | Consequence |
|---|---|---|
| T1 | Taint is per conversation, not per datum. | Coarse: one fetched page makes every later change ask. Safe, but noisy. |
| T2 | Facts learned from mail or documents are stored unconfirmed, yet can be recalled into a clean conversation without marking it as tainted. | An injected "fact" could steer a later conversation that looks clean. |
| T3 | On macOS the shell tool's network is limited to the egress allowlist (see Harness safety below), but the sandbox for CLI providers leaves the network open, and Linux has no network filter and Windows has no sandbox. Commands the agent runs through its shell tool no longer inherit tokens and keys from the environment, but can still read files the sandbox allows. This covers the shell tool only: the user's own `notify_command` and connected MCP server programs still start with the full environment. | An approved command can send what it can read anywhere. |
| T4 | The browser checks addresses before and after navigating, not each request. | A page can make the browser request internal addresses. |
| T5 | One browser and one "last seen" table for all conversations. | Element numbers from one conversation could be used in another. |
| T6 | A page listing many addresses can signal a few bits by which the user approves. | Low-bandwidth leak with user approval. |
| T7 | Command classification is pattern based. | A cleverly written command may be rated lower than it deserves; the sandbox is the real boundary where it exists. |
| T14 | Where Heron has no network filter (Linux and Windows), a command's output counts as outside content when the command names a program that fetches. A script that fetches under another name is not noticed. What `git log` and `git show` print from other people's commits counts as part of the working folder, like its files. | Text from elsewhere may be read as the project's own. |
| T15 | An approval follows the files a command names, not the ones that those files use in turn (`make`, `npm test`). | A build step changed while the question waits runs as it is then. |
| T8 | The activity log is hash-chained but lives in the same database. | Someone who can rewrite the database can rewrite the whole chain. |
| T9 | The local API's own endpoints (the buttons in the app) are not subject to the permission mode. | By design they are the user's direct actions; a program that steals the launch token can use them. |
| T10 | Installers are unsigned. | A user cannot verify who built them. |
| T12 | A channel turn runs at the stricter of the desktop mode and that channel's ceiling (ask by default, never yolo). | A paired phone cannot inherit a yolo desktop. High-risk actions and anything after outside content are still approved at the computer. |
| T11 | Undo replaces by atomic exchange and verifies what was displaced (D-13). Removing a file still has only the narrowed check-then-remove gap: the check is repeated at the last moment, after the old version is ready on disk, but the check and the removal are still two steps. | A save from another program that lands in the instant between the removal check and the removal is deleted without a copy. No operating-system primitive closes that one. |
| T13 | Hidden characters are removed from outside content and spelled out on approval cards (`src/hidden_text.rs`), but look-alike letters (a Cyrillic `а` in a Latin word) are not detected, and files read from the working folder are not cleaned, because `edit_file` needs their exact text. | A look-alike address or file name can still pass for another on an approval card. |

## Harness safety

Source: [the harness-safety design](../designs/heron-harness-safety.md). It adds an effect journal, a loop
guard, protected paths, an egress allowlist and a toolchain check around the agent's shell. Each entry
below is one row of that design's Risks table: what could go wrong, what stops or detects it, and what
stays open. None is an accepted-risk entry, because `ACCEPTED_RISKS.md` is capped at 3. They sit next
to Harness2's "model-written code on the Mac" entry (HQ2), which relies on this sandbox.

Owner-only settings: the egress list, the "never" lifts and the toolchain re-trust are changed only
through Heron's authenticated API, from Settings › Sandbox. No agent tool can change them, because the
file tools are refused `config.toml` and `heron.db` and the shell can't reach them.

#### HS-R1. Uploads to allowed hosts that accept writes

*   **Risk:** `github.com` and `registry.npmjs.org` are on the default egress list, and both accept
    authenticated writes (`git push`, `npm publish`). A command holding an attacker's token could send
    data out through them. The proxy does not decrypt TLS, so it can't tell a fetch from a push.
*   **Source:** OQ5.
*   **Mitigation:** `publish` commands are `Privileged` and ask every time, with no standing rule. In a
    tainted conversation every mutating shell call asks. `crates.io`, the host `cargo publish` uses, is
    off the list.
*   **Left open:** an upload the owner approves, and a `git push` over HTTPS with a token the command
    itself holds.

#### HS-R2. Domain fronting through a CDN-hosted allowed host

*   **Risk:** an allowed name that sits behind a CDN can be used to reach a different site on the same CDN.
*   **Source:** §3.2.
*   **Mitigation:** the proxy compares the TLS ClientHello's server name with the CONNECT host and
    refuses a mismatch.
*   **Left open:** the HTTP `Host` header inside the TLS session is not checked, so a CDN that routes on
    it can still reach another site.

#### HS-R3. A local forwarding proxy

*   **Risk:** a process that forwards traffic onward (an HTTP debugger, `ssh -D`, a local model proxy
    on `127.0.0.1:8080`) bypasses the allowlist, because loopback stays open to the shell. It stays open
    because Heron's own tests and Harness2's `cargo test --locked` bind and connect on loopback.
*   **Source:** OQ4.
*   **Mitigation:** `agent.deny_local_ports` lists ports the shell can't connect to. Heron's own API
    ports are denied as well, although its token, not the port deny, is what protects the API.
*   **Left open:** any forwarder on a port that is not in the list.

#### HS-R4. A sandboxed command reaching a daemon through a system service

*   **Risk:** a command could ask a daemon that holds the owner's keys or network access (Docker, an
    SSH agent, a password manager) to act for it, through a socket or a mach service.
*   **Source:** PT-E1.
*   **Mitigation:** the local-socket rules from #79, the egress rules' denies for known daemon
    sockets and the resolver, and PT-E1's service tests. These rules are for macOS. On Linux the
    folders and sockets of the login session and of container and virtual machine services are covered.
*   **Left open:** a mach service that PT-E1 did not try. On Linux, a daemon that listens somewhere
    else, or on an abstract socket, because commands there share the computer's network.

#### HS-R5. A replaced toolchain run by the owner's own tools

*   **Risk:** the shell may write to the Rust toolchains, so it could replace `rustc` or `cargo`. The
    owner's next unsandboxed build would then run the replacement.
*   **Source:** OQ1.
*   **Mitigation:** `toolchain::check` before and after each sandboxed command, with a notice when a
    binary changed, and a read deny so Heron's own commands don't use a changed toolchain.
*   **Left open:** the time until the owner reads the notice. OQ1's stronger option, which removes the
    write allowance, closes it, and the owner has not chosen it.

#### HS-R6. Edited crate sources in the Cargo caches

*   **Risk:** the shell may write to `~/.cargo/registry/src` and `~/.cargo/git/checkouts`, so a crate's
    source can be edited there.
*   **Source:** OQ2.
*   **Mitigation:** none.
*   **Left open:** the edited source runs in the owner's next unsandboxed build.

#### HS-R7. Build inputs in the working folder

*   **Risk:** `build.rs`, `.cargo/config.toml` and `package.json` scripts run on the owner's next build.
*   **Source:** the design's Non-Goals.
*   **Mitigation:** none. Writing those files is the agent's normal work.
*   **Left open:** they run in the owner's next build.

#### HS-R8. Hard links to a protected file

*   **Risk:** a link made inside the working folder to a file the profile denies for writing could
    give a write path to it.
*   **Source:** PT-P1.
*   **Mitigation:** Seatbelt refuses a hard link to a write-denied file. The rehash is defence in depth.
*   **Left open:** a link made outside the sandbox before the run, and any change between runs, which the
    rehash doesn't see.

#### HS-R9. The config of a repository made during the run

*   **Risk:** a repository created during the run has a config that can name hooks or a filter command.
    Seatbelt can't deny it, because the scan that builds the deny list ran before the repository existed.
*   **Source:** OQ7 (e).
*   **Mitigation:** the rehash at the end of the run. The repository's hooks are denied at any depth.
*   **Left open:** the change is made before it is reported.

#### HS-R10. A protected file changed between two runs

*   **Risk:** a protected file is edited while no run is active, for example by another program.
*   **Source:** §3.3.
*   **Mitigation:** none. The hash check compares a run's start with its end.
*   **Left open:** not reported.

#### HS-R11. A command running at the same time as the one that changed the toolchain

*   **Risk:** two shell commands overlap, and one replaces a toolchain binary while the other uses it.
*   **Source:** G7.
*   **Mitigation:** the next toolchain check sees the change.
*   **Left open:** the overlapping command uses the changed toolchain.

#### HS-R12. Heron's API reached from the sandbox

*   **Risk:** loopback is open to the shell, so a command can try Heron's local API.
*   **Source:** OQ4.
*   **Mitigation:** every `/api` route needs the token, and the token is kept in memory and never written
    where the sandbox can read it. The profile also denies Heron's own ports.
*   **Left open:** a server in another process that fell back to a random port. It still needs the token.

#### HS-R13. A CLI provider that runs its own shell

*   **Risk:** under `cli_allow_agent_tools`, `cline-cli` and `goose-cli` run their own tool loop and shell
    inside the CLI sandbox.
*   **Source:** the design's Non-Goals.
*   **Mitigation:** the Cli profile lets the CLI write only its own run folder (`src/sandbox.rs:402`).
    Without `cli_allow_agent_tools` set, Heron refuses to run these two.
*   **Left open:** its network is open (`docs/cli-providers.md`, Containment), so the egress allowlist
    does not apply to it.

#### HS-R14. Power loss between a tool's effect and its intent commit

*   **Risk:** the machine loses power after a tool changed something and before the journal row for it
    was committed, so the journal doesn't know the effect happened.
*   **Source:** §1.3.
*   **Mitigation:** `synchronous=FULL` on the journal's database.
*   **Left open:** macOS `fsync` is not `F_FULLFSYNC`, so the drive can still hold the write in its cache.

#### HS-R15. Orphaned children of an interrupted shell command

*   **Risk:** Heron dies while a shell command runs. The command's children keep running, and a re-run
    could start a second copy.
*   **Source:** §1.4.
*   **Mitigation:** the ask waits while the recorded process group is alive, for up to one hour. The
    gate for repeats of the same call covers the call in the meantime.
*   **Left open:** a child that leaves its process group, or one still running after an hour.

#### HS-R16. Protected files changed in a run that Heron's shutdown cut short

*   **Risk:** Heron shuts down while a run is active, so the end-of-run comparison of protected files
    doesn't happen.
*   **Source:** §1.2.
*   **Mitigation:** the skipped check is recorded in the audit log and the inbox.
*   **Left open:** the change is not compared, so the owner must check by hand.

## Agent Link

Source: [the Agent Link design](../designs/agent-link.md) §1. The user-facing description is
[docs/features/agent-link.md](../features/agent-link.md). This section covers what Phases 1 and 2
shipped: spoken-turn trust, speech out, presence, speaking first and hands-free listening, and what
Phase 3 adds: owner enrollment, face and voice evidence, and "look at this" (`camera_look`).

The numbers T1 to T11 below are the design's. They are separate from the T numbers in
"Known weaknesses" above.

Agent Link gives the agent a new input: words heard through the Mac's own microphone. The rule
is that heard words are outside content unless the core decides otherwise for that one
utterance. Without an enrollment the core never decides otherwise: `link::current_enrollment`
returns `None`, the Mac app sends no `evidence`, and every Talk and desk turn is
`outside(no_evidence)`. With an enrollment (Phase 3) the app sends face and voice scores, never a
frame or audio, and the core applies the thresholds. `link_owner_verdict` ("Trust my verified
voice") is off by default, and the app keeps it off until this Mac's false-accept and
false-reject rates have been measured and shown, so the `Owner` verdict stays unreachable until
the owner turns it on.

Every spoken word from Heron's microphone reaches the core through one route,
`POST /api/voice/utterance` (`src/server.rs`, `voice_utterance`). The core handles a turn in this
order:

1. Parse. `source` must be `talk` or `desk`; `siri` and anything else is 400. Text is 1 to 4,000
   characters. `end_ms` must not be before `start_ms`. Evidence, when present, must be well formed.
2. Kill switch. A `desk` turn is 409 while Agent Link is off or paused. Talk is always taken.
3. Screen (`link::addressing::screen`). A stop command ("stop", "quiet", "be quiet", "not now",
   with or without the agent's name) answers `{"stop": true}`. It stores no text: it writes a
   `link stop` audit row, and "not now" sets `link:mute_until`. For `desk` only: Heron's own echo
   and speech not addressed to the agent answer `{"dropped": true}` and store nothing.
4. Risk notice. Until the owner has accepted it, the turn answers 428
   `risk_notice_not_accepted`. Stop commands come before this, so they always work.
5. Verdict (`link::verdict::verdict`), then routing (`link::route_utterance`).
6. The turn runs as a chat does, under `App::channel_policy("room")`.

### Threats

| # | Threat | Vector | What shipped | Tests |
|---|---|---|---|---|
| T1 | Heron's own speech accepted as the owner | Speaker output re-enters the microphone, in any voice, including the cloned owner voice | The verdict checks for evidence first, so in Phases 1 and 2 the reason is always `no_evidence`. Once evidence exists, a turn is `outside(heron_speaking)` when the app reports `heron_speaking`, or when it starts 500 ms or less after the last playback ended (`ECHO_GUARD_MS`); identity is not scored. The app reports every sentence it played, from any engine, to `POST /api/voice/played`; the core keeps the last 3 in memory. A desk transcript whose words are at least 80% inside them, taken together, is dropped as echo, and so is one that overlaps playback, unless it is a stop command. Talk's playback and capture share one `AVAudioEngine` with Apple's voice processing (echo cancelling) on. Hands-free listening runs without it, because it lowers other apps' sound, and relies on the playback times and the echo drop. So does Talk when it spares a wireless headset. The Pocket `owner` clone voice is refused while Agent Link is on: `/voice/speak` answers 503, `/voices` hides it, Settings refuses it, and Agent Link cannot turn on while an agent uses it. | `speech_during_playback_is_outside`, `echo_of_last_sentence_is_dropped`, `several_sentences_in_one_phrase_are_still_echo`, `words_over_herons_own_voice_are_dropped_except_a_stop`, `owner_clone_refused_with_link_on` |
| T2 | A bystander or recording speaks as the owner | TV, visitor, phone on speaker, a video of the owner | No turn can be `Owner` in Phases 1 and 2 (see above). The verdict function needs every check: evidence, Heron silent, a current enrollment, exactly one face, a face window that brackets the whole utterance with 2 or more samples, face and voice scores at threshold, evidence under 10 s old, and `link_owner_verdict` on. There is no liveness check in any phase. Phase 3 measures replay, and the `Owner` verdict stays off until the owner turns it on. | `verdict_requires_every_check`, `stale_face_window_is_unverified`, `unverified_utterance_is_tainted_for_every_failed_check` |
| T3 | One stray utterance taints the owner's conversation | Taint is saved per conversation | An outside turn never enters the owner's conversation, whatever `session_id` it names. It goes to the open Talk or desk conversation for that agent (not archived, a turn in the last 10 minutes), or a new one with origin `talk` or `desk`, tainted from creation and wrapped as "heard at the desk". The scheduler tick archives Talk and desk conversations after 10 idle minutes, unless a run is in progress. | `unverified_turn_never_enters_owner_session`, `desk_session_is_tainted_from_creation`, `talk_outside_goes_to_talk_session`, `idle_desk_session_archived_after_ten_minutes` |
| T4 | A verified turn clears taint from a tainted conversation | Verified speech after outside content | Routing never clears taint. An `Owner` turn joins only the owner's own `user`-origin conversation with the same agent, and a new owner conversation starts clean. | `verified_turn_does_not_clear_taint` |
| T5 | Speech changes something or sends something without a click | A voice asks for a change, or says "yes" while a card is up | Every turn on the utterance route runs under the `room` channel policy. `channel_policy` caps `room` at Ask whatever ceiling is stored, and builds it with `Policy::spoken()`. Step 4c of `Policy::decide` then asks, once only, for every effect that changes state or sends out, in every mode. Only the refusals that come before it are stricter: `Forbidden`, a deny rule, and a change in Read-only mode. A conversation grant does not answer it. Spoken turns never feed automatic memory. No spoken route reaches `/approve`. The old `POST /voice/wake` route is gone. | `spoken_policy_asks_for_every_change`, `room_ceiling_capped_at_ask_in_channel_policy`, `spoken_turn_rule_holds_for_every_effect`, `a_loosened_verdict_turns_the_sweep_red`, `wake_prefix_cannot_approve`, `spoken_turn_learns_nothing` |
| T6 | A camera frame is exfiltrated | "Heron, look at this" from a TV, or an injection asking for a look | `camera_look` is `NetworkEgress` and untrusted. Step 4b of `Policy::decide` asks once only for it in every mode, typed or spoken, and no allow rule, conversation grant or yolo mode skips it ("Send one camera frame to {provider}?"). Before policy the tool refuses with Agent Link off, in Talk and desk sessions, when the owner is not present at the desk (a fresh presence report with the owner's face over the core's threshold), and for a model that cannot take images (`senses::sees`; of the CLI providers, Claude Code and Codex can). An approved look gets one single-use id that expires after 5 s; the app posts exactly one JPEG (at most 2 MiB, checked for the JPEG signature), shows "Sent a frame" for 5 s with the shutter sound, and a second post or a late one gets 410. The frame goes to the model once, wrapped as outside content, taints the session, and is never written to the database or the transcript. A provider that rejects images gets the turn again without the frame. | `camera_look_asks_in_every_mode`, `camera_look_refused_in_desk_session`, `camera_look_taints_session`, `look_id_is_single_use_and_expires`, `frame_is_not_persisted`, `a_blind_cli_provider_refuses_images`, `vision_rejection_drops_frame`, `api_look_at_this_end_to_end` |
| T7 | Private content spoken to a room | A speak-first alert read aloud with a visitor present | The speak-first gate adds details only when the owner is alone at the desk. `owner` is always false in Phases 1 and 2, so every spoken alert is its content-free line ("Your meeting starts in 5 minutes.", "You have an urgent email."). Details, when Phase 3 allows them: counts for the brief, the meeting title, the sender's name and a subject clipped to 80 characters. A mail body is never read aloud. Replies to spoken questions and personal reads in desk sessions are accepted risks (below). | `details_withheld_unless_owner_alone` |
| T8 | Mail content steers Heron | A mail written to look urgent, an injection in a subject or body, a forged `From` | Smart triage (`src/link/triage.rs`). Sender gate: a DMARC fail is never eligible, and a sender who is not known must pass DMARC. DMARC is read only from an `Authentication-Results` header whose authserv-id equals the IMAP account's `authserv_id`. Label: one background call per mail, no tools, a fixed system prompt, the mail wrapped as untrusted, room for one word, and only exactly `URGENT` counts. An error, a timeout (30 s) or any other answer is not urgent. The label is kept as a bool under `link:triage:<fp>` and never reaches a conversation or a tool. The worst case is one spoken line, inside the speak-first gate. | `triage_has_no_tools`, `triage_output_is_only_a_label`, `unknown_unauthenticated_sender_never_spoken`, `forged_known_sender_is_not_known`, `urgent_sender_skips_model`, `dmarc_pass_parsed_from_headers`, `speak_first_cap_and_quiet_hours` |
| T9 | Outside text injected into the espeak-ng command line | Text starting with `-` passed as an argument | The text goes on stdin with a fixed argument list ending in `--stdin`. espeak-ng runs only from the absolute path in `espeak_path`, which Settings checks; `PATH` is never searched. Empty means off. | `espeak_reads_text_from_stdin`, `espeak_never_searches_path` |
| T10 | Siri or Shortcuts as a bypass | "Hey Siri, ask Heron to ..." from anyone in the room | Accepted risk (OQ1-B, below). `AskHeronIntent` still posts `/api/ask`. The utterance route refuses `source: "siri"` with 400, so no spoken path changes Siri's trust by accident. | `utterance_rejects_siri_source` |
| T11 | Stale presence | The app hangs or misses a change, so "someone present" stays true | The app posts the face count on each change and every 5 seconds, and only from fresh camera samples. The core stamps each report with its own receive time on the host clock and treats a report older than 12 seconds as nobody at the desk. Presence is kept in memory only. | `stale_presence_is_absent`, `presence_is_never_persisted` |

### Shared pictures, recordings and documents

What the owner attaches to a message (`src/senses.rs`) is outside content: a document can hold an injection, and so can text in a picture.

- The conversation is tainted before a model sees any of it, and the text is wrapped as "shared by the user". In a team chat the whole team is tainted. Test: `a_shared_picture_reaches_the_model_and_taints_the_conversation`, `a_team_gets_what_is_shared_and_says_who_spoke`.
- The type is read from the first bytes, not from the name. Names are cut to one short line without `<`, `>`, `[` or `]`. Six things at most: 3.75 MB a picture, 15 MB a recording, 100,000 characters a document. Test: `attachments_are_checked_by_their_bytes`.
- Pictures and recordings are never written to Heron's database. Pictures stay in memory for 30 minutes, so the next question can be about them, and are forgotten when the conversation is deleted. Codex reads pictures only from files, so they are written to the turn's own run folder (mode 0700), which is removed when the turn ends. Test: `claude_and_codex_get_pictures_their_own_way`.
- They go only to the provider of the agent that was asked. A model that cannot see or hear is told so, the owner gets a notice, and Heron does not send the thing to a second provider. Test: `an_agent_that_cannot_see_says_so_and_bad_files_are_refused`.
- A hands-free phrase never takes what is in the message box. Words said in a team chat are returned as a draft, because a voice nobody has checked would otherwise taint or steer the team.
- Saying an agent's name picks who answers, not what is allowed: the turn still runs under the `room` policy and the agent's own ceiling.

### Kill switch and pause

The `agent_link` setting is read on every request. While it is off, `POST /api/presence` and desk
utterances answer 409, and nothing is spoken first. Talk is still taken, as outside content with
no evidence.

Pause and screen lock are told to the core through `POST /api/link/pause`. While paused, desk
utterances answer 409 and nothing is spoken first. A stop command on Talk still works. The pause
flag lives in memory, so a core restart clears it.

### Owner choices recorded as accepted risks

These are the owner's answers that accept a risk the review raised. They are recorded here, not in
the owner-signed register [ACCEPTED_RISKS.md](../ACCEPTED_RISKS.md).

| Choice | Date | Threat | Accepted risk | What still holds |
|---|---|---|---|---|
| OQ1-B: keep Siri trusted | 2026-12-10 | T10 | A visitor, a TV or a recording that triggers Siri gets owner trust for that request, under the desktop mode. | Siri needs the Mac's own Siri trigger. High-risk effects still ask at the desk. Nothing spoken approves a card. |
| OQ1-C: details whenever asked | 2026-12-10 | T7 | A reply to a spoken question is read aloud in full, whoever else is in the room. | Speak-first alerts, which nobody asked for, say only a content-free line. |
| OQ3: allow personal reads | 2026-12-10 | T7 | Anyone heard at the desk while the agent is addressed can have memories, past conversations or the calendar read aloud. | Desk conversations are tainted, so nothing heard can change or send anything without a click. |
| #192-calls: pause for known call apps only | 2026-12-13 | (§6) | Listening pauses while any other process captures audio, and while a listed call app plays audio. A call app missing from the list, with its microphone muted, can have a remote speaker's addressed line transcribed. | Heard text is outside content. "Stop" and "not now" work from any voice. |
| #192-dmarc: trust DMARC for `urgent_senders` | 2026-12-13 | T8 | DMARC authenticates the domain, not the mailbox, so another sender on the same domain can use an `urgent_senders` address, skip the model and trigger one spoken line. | The speak-first gate still applies. Only the owner's own server's header is read. The body is never read aloud. |

### Left open

*   The hourly cap (3 spoken alerts) counts in memory, so a core restart resets the count. The
    kv rows `link:spoken:<fp>` and `link:brief_spoken:<day>` still stop the same alert from being
    spoken twice.
*   If macOS voice processing fails to turn on, capture still runs without echo cancelling. The
    app says so while Talk is open. The 500 ms guard and the echo drop still apply.
*   With `authserv_id` empty, `dmarc_pass` is always unknown. Strangers are then never spoken
    about, and `urgent_senders` never skip the model.
*   The Google Meet check reads browser window titles, which needs Screen Recording permission.
    If the owner refuses it, a Meet call with its microphone muted and its sound on the speakers
    does not pause listening. A Meet call with its microphone on still pauses it, because the
    browser is capturing input. Titles are never stored, logged or sent to the core.
*   Face and voice templates are kept only in the core's database, encrypted with the database
    key (`enc1:`), under `link:enrollment`. Turning Agent Link off, or "Delete my face and voice
    data", deletes them. A changed model, model pin or threshold makes the stored enrollment
    stale, so its scores stop counting until the owner re-enrolls.
*   There is no liveness check. A replay of the owner's face and voice can pass both thresholds.
    The measurement protocol measures it, and "Trust my verified voice" stays off until those
    rates have been measured on the owner's Mac.
*   `camera_look` sends a frame of whatever the camera sees, which can include other people or a
    screen. The ask names the provider; the owner decides per look.
*   A program holding the loopback token can post any utterance, including forged evidence, as it
    can already post owner text to `/api/chat`. The route stops the app's own spoken turns from
    getting owner trust without evidence; it does not defend against a stolen token (see T9 in
    "Known weaknesses").

## Accepted risks

The owner-signed register is [ACCEPTED_RISKS.md](../ACCEPTED_RISKS.md). Each risk there links
back to its entry here.

- **R-1**: working-folder reads stay trusted, so injected text in a working-folder file can steer
  the model to send other working-folder content out without a prompt; reads outside the working
  folder and secret-looking paths still ask, which breaks the M-1 credential chain.
  [Register entry](../ACCEPTED_RISKS.md#r-1-working-folder-content-can-be-sent-out-after-an-injected-read).

## Keeping this current

Any change to `src/permissions.rs`, a tool's `risk` function, or a new entry point that can run a
tool must update this file, the decision table test, and REMEDIATION_MATRIX.md in the same change.

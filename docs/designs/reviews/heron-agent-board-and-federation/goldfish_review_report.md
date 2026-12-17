# Goldfish review ledger: heron-agent-board-and-federation.md

*   **Date:** 2026-12-18
*   **Reviewers:** egm-design, egm-codebase-details and egm-implementation-readiness. Each got only the doc and repository paths, with no chat history or memory.
*   **Round:** 1, on the first draft. Revision 2 of the doc applies the fixes below.

## Fixed in revision 2

| # | Finding (reviewer) | Severity | Fix |
|---|---|---|---|
| 1 | Narrowing was looked up from the session's single bound agent (`src/agent.rs:990`, `:619`, `:654`; `src/app.rs:2042`, `:2100`). The chain narrowing never reached those lookups, and parked asks re-ran at the owner's mode. (design, details) | High | §1: a `TurnIdentity` is read before the bound agent at all three agent lookups. Board, guest and peer asks are never parked (`no_park`, honoured by every approver), so the parked path never sees board rows. Alternative G records why. |
| 2 | `Narrowing::meet` does not exist; `match_name` is private and only matches at the start of text. (all) | Blocker | BD1 adds `meet`, `is_within`, `Clone`, `pub(crate) match_name` and `find_mentions`. The doc no longer depends on C3. |
| 3 | Private context leaked onto shared boards: the check was an inline `Origin::Channel` test (`src/agent.rs:679`); the summary block was always added; posts from before sharing stayed in prompts; `/api/chat` with a board id ran with full context and called `learn`. (design, details) | High | `session_is_shared` replaces the origin check and suppresses the summary. `shared_at` cuts both prompts and reads. `/api/chat` and `/api/ask` refuse board and peer sessions. `learn` is never called. BRD-4 is extended to cover all of these. |
| 4 | Signatures did not name the receiving Heron; responses were unsigned; bearer peers were described as protected; nonces did not survive a restart; task ids were not bound to the peer. (design) | High | §7.2a covers `@authority` and `heron-audience`, signs responses, keeps nonces in kv, binds tasks to peers, and states the bearer-peer limit plainly. |
| 5 | Pairing had no secret, so anyone could create pending peers; the public card listed agents. (design) | High | The invite carries a 128-bit secret and an HMAC proof. Pending peers are capped at 3. The public card is minimal; the agent list is in the extended card. |
| 6 | Scoped shares released data with no card, which made them a second gate. (design) | High | Every share read asks at the Mac (OQ-F3, BRD-12). Alternative H records the rejected standing grant. |
| 7 | Cards did not say who would see a result; peer history could re-disclose earlier approved results. (design) | Medium | `ApprovalRequest.audience` is shown on the card. Tool steps stay in each turn's ephemeral view (FT3). |
| 8 | Conversation grants and Always are per session, so one agent's grant covered another on a board. (design) | Medium | Every board and peer turn is once-only, and `can_always` checks `once_only`. |
| 9 | Turn-taking gaps: who may reset a window; posts that arrive during a turn; name collisions; per-request token overshoot; the stop semantics. (design, readiness) | Medium | The author kind is set by the door. Arriving posts are queued. Names are checked against agent names and reserved words. `token_limit` is set to what remains in the window. Stop follows `halt_all`, at the next await point. "Window", "spoken set" and "chain" are defined separately. |
| 10 | Bot admission: Slack's `bot_id` never reached `Heard`; email's `from_bot` also means unauthenticated mail; a per-thread guard can be dodged; `allowed()` was not updated. (all) | Blocker | `Heard.is_self` and `bot_id` come from each adapter. Email is excluded. The guard is per room. `allowed()` is updated. GU1's scope covers the adapters. |
| 11 | FT6's hop header is set by the sender; `input-required` invites automated replies; waking agents by default conflicts with the conservative stance. (design) | Medium | `peer_send` is absent from shared sessions. Tasks stay `working` while the owner decides, and input gets 409. Inbox-only is the default. |
| 12 | Behind a tunnel every source is loopback; the guest door had no Host or Origin check. (design) | Medium | Limits and audit are keyed by key id. The guest door checks Host and Origin and refuses `X-Forwarded-For`. The OS-level trust of local guests is stated. |
| 13 | Strings and URLs from peers reached prompts and fetches. (design) | Medium | FT10: `tidy_name`, owner rename, a public-only fetch client, and a developer flag for loopback. |
| 14 | `peer_send` "always-ask list" does not exist; a clean conversation allows `NetworkEgress` in every mode (`src/permissions.rs:625`). (details) | Blocker | `peer_send` joins `mail_draft` in `once_only_narrowed`. `remote_approvable` already refuses it, and BRD-10 keeps that as a regression test. |
| 15 | Board history: `Agent::turn` always uses `session.messages`; there was no way to build the input from posts. (details, readiness) | Blocker | `Session::turn_view(board, history)` gives an ephemeral view that shares the board's taint cell. |
| 16 | Unit scopes missed `src/server.rs`, `run_server` wiring, config keys, `src/federation/mod.rs`, Swift tests and HeronCore, fixtures and `src/main.rs`. (readiness, details) | Blocker | Scopes widened, with BD1 and FD4 as serialised `src/**` units. FD1 owns the federation module tree. Listener start and config keys are named. Mac units use `macos/HeronMac/**`. |
| 17 | Checks listed tests without running them (`require-tests.sh` only lists); the fixture test passes when a file is missing; twins were missing; Swift filters could match nothing. (readiness, details) | Blocker / Major | Every check runs its tests. Fixture files are required with `test -f`. Twins are named. The Swift checks grep for `func test_`. |
| 18 | `board_posts` text was plaintext, and `delete_session` left `board:` keys behind. (details) | Major | The text is sealed. BD0 adds the cleanup and the fingerprint update. |
| 19 | Rate-limit defaults contradicted CUJ 2; `RateBook::take` is private and keyed by `Surface`. (all) | Major | Explicit guest limits; `RateBook::take_keyed` in GU1; GU2 depends on GU1. |
| 20 | `constant_time_eq` exists in three private copies, and there is no RNG crate. (details) | Major | Moved to `util` in BD1. Tokens are made from UUIDs as `new_token` makes them. FD1 adds `getrandom`. |
| 21 | Keychain fallback to a file; no test seam. (details, readiness) | Major / Nit | Refuse when the vault is not available. A `KeySource` trait. |
| 22 | Wrong locations and names: `ApprovalRequest` is in `permissions.rs`; `egress_log` stores the host; `runs::kind_of` maps tools; `Level` ordering; the audit call shape; the A2A binding was mixed. (details, readiness) | Nit / Major | All corrected. The binding is pinned to HTTP+JSON with exact paths, and the fixtures are copied from a pinned spec commit. |
| 23 | Missing units: docs, web UI, CLI. (readiness) | Major | DOC-B, DOC-G, DOC-F and BD6 were added. The CLI is in GU4 and FD6. |
| 24 | Notices had no storage or shape; handoffs to non-agents were undefined; `heron` membership was unclear. (readiness) | Major | `author_kind = 'notice'` plus `Event::BoardNotice`, never in prompts. A handoff to the owner, a guest or a peer waits. `heron` is always a member. |
| 25 | Three switches with no stated precedence. (all) | Major | One `outside_agents` switch. The guest port is persisted in kv. |

## Dismissed or deferred

*   **Swift test name grep checks:** kept as a `func test_` grep plus `--filter`. A finer check is the unit's own job.
*   **Exact RFC 9421 serialisation and A2A JCS canonicalisation:** the doc names them and defers the byte-level details to FD1 and FD2 against the pinned spec. Restating the specs in the doc would drift.
*   **The schema step number:** left to the coordinator, as the 0.4.2 program requires. BD0 renumbers at merge if needed.

## Round 2 (egm-design on revision 3), fixed in revision 4

| # | Finding | Severity | Fix |
|---|---|---|---|
| R2-1 | A board shared while a turn ran would serve that turn's private-context post to the guest. | Blocker | Adding a guest or peer needs an idle board (409 otherwise). `Member.joined_at` is added, and prompts start at the latest join. |
| R2-2 | Interrupted calls became "Run again?" rows with the owner's policy and no chain; the forced re-ask built requests that were not once-only. | Blocker | `recover` dismisses board and peer intents, and `carry_out_parked` refuses them. The `BoardTurnFlags` cover both request sites and skip the grant shortcut. The runner opens its own `RunFrame`. |
| R2-3 | The wrong card route was named (`/api/approvals/{id}` is the phone-reachable parked route), and the Stop order was reversed. | Major | The book sits behind `/api/approve`, `/api/approvals/live` and `cancel`. Stop is now abort then withdraw, plus `withdraw_run`. |
| R2-4 | `peer_send` was hidden only from the schema. | Major | It is also refused at call time. BRD-9 and BRD-10 test through `execute_call`. |
| R2-5 | Tunnelled requests failed the loopback Host check, and `@authority` had no source. | Major | Host, Origin and `X-Forwarded-For` checks apply to the guest door only. `[federation] public_url` gives the authority. |
| R2-6 | The token cap used the app-wide counter and can overshoot. | Major | A per-turn counter. The cap is stated as "exceeded by at most one call". A turn needs at least 8,000 tokens left to start. |
| R2-7 | `chain_narrowing` sat in a later unit; the once-only plumbing was missing. | Major | `chain_narrowing` moves to `src/agents.rs` in BD1, alongside the board flags at both request sites. |
| R2-8 | GU4 and FD6 edit `config.rs` and `main.rs` outside their scope. | Major | Scopes widened. The guest port is kv-first. |
| R2-9 | Private items were reused across unit scopes; the MCP protocol version is pre-Streamable-HTTP; BRD-3 could not reach the private approvers. | Major | BD1 exposes the helpers. A protocol revision is pinned, to confirm at GU2. The all-approvers check is BD1's lib test. |
| R2-10 | Peer board membership had no unit. | Major | New unit FD3b. |
| R2-11 | `/api/ask` always makes a new session; `route_chat` runs before load; delete mid-turn. | Minor | `/api/ask` clause dropped. The origin is checked before `route_chat`. Delete is refused while the board runs. |
| R2-12 | A closed listener can't answer 503; the program had no gate formats. | Minor | The listeners stay bound and answer 503. Gate formats are added to the program. |

Revision 4 itself has not had a third review.

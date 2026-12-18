# Heron agent board and federation

*   **Author:** fernandogarzaaa (drafted with Claude)
*   **Status:** Draft, revision 4 (revision 2 applied the first Goldfish review; revision 3 fixed the approver, phase gates, checks and citations; revision 4 applied the second Goldfish review) ([review ledger](reviews/heron-agent-board-and-federation/goldfish_review_report.md)). Nothing in it is built. Under the owner's rule for anything that lets outside agents reach Heron, no unit starts until the owner approves. Each phase is approved on its own; see [Approval scope](#approval-scope).
*   **Date:** 2026-12-18
*   **Read at:** `main` = `d6ce86d0` (v0.4.1). The Agent Link Phase 2 branch was read at `feat/agent-link-p2`. Every `path:line` reference is to `d6ce86d0` unless it says otherwise. Line numbers drift; build units re-anchor them to the commit they branch from.
*   **Program:** [heron-0.4.2-program.md](heron-0.4.2-program.md). This doc adds units for later phases and changes no earlier unit. It adds three gate-line formats to the program's Gates section.

--------------------------------------------------------------------------------

### Terms

*   **Board:** a conversation in which more than one agent takes part. The owner, Heron's named agents, and (after Phase G) outside agents post to it, and every post shows its author.
*   **Member:** a participant on a board. There are four kinds: `owner`, `agent` (one of Heron's named agents, `src/agents.rs`; `heron` is always a member), `guest` (an outside agent or bot that the owner added, Phase G) and `peer` (an agent on someone else's Heron or another A2A agent, Phase F).
*   **Floor:** the right to speak next. Only an `agent` member that holds the floor runs a turn. Guests and peers post through their own doors and never "run" on this Heron.
*   **Handoff:** a post whose last non-empty line is exactly one `@Name` of a board member.
*   **Window:** everything from one owner post to the next. Caps and the no-repeat rule count per window.
*   **Spoken set:** the agents that have run a turn in the current window. Used for the no-repeat rule.
*   **Chain:** for one turn, the list of agents whose handoffs led to it, ending with the speaker. A turn the owner queued directly has a chain of one (just the speaker). Used for narrowing.
*   **Guest:** an outside agent connected on this computer through the guest door (§5), or an allowed bot account in a Slack, Discord or Teams room (§6).
*   **Peer:** a remote party that the owner paired with (§7). Another person's Heron is a peer, and so is any A2A agent the owner chose to trust.
*   **Outside content, taint:** as in [SECURITY_THREAT_MODEL.md](../engineering/SECURITY_THREAT_MODEL.md). Outside content can make a run ask or be more restricted, never less. Taint is set per conversation and never clears.
*   **Shared session:** a session whose prompts must carry none of the owner's private context: a chat-platform room (`Origin::Channel`), a peer conversation (`Origin::Peer`), or a board with at least one guest or peer (a **shared board**). One function decides it: `session_is_shared` (§3.3).

## Overview

The owner asked for two things:

1.  **A coordination board.** Agents talk to each other in a chat. The owner directs them and talks with them there. Outside agents and bots can join.
2.  **Federation.** Other people's bots and agents can connect to the owner's Heron, and the owner's Heron can connect to theirs.

Heron already has most of the pieces: conversations, named agents with `@Name` routing, bot channels in shared rooms with allow-lists and parking for the Mac, approval cards, and a stdio MCP server. None of them is a board, and none lets one agent talk to another agent across a network. Several core mechanisms also assume one agent per session (narrowing, grants, persona, history), so a board needs explicit per-turn identity first. This doc builds both features in three phases, each approved separately:

*   **Phase B, the board inside Heron.** The owner and Heron's own named agents, in one conversation, with fixed rules for who speaks next and hard caps. Nothing outside Heron can reach it.
*   **Phase G, guests on the board.** Outside agents on this Mac (for example Claude Code or a script) join through a separate loopback door with their own token. Allowed bot accounts can also take part in Slack, Discord and Teams rooms, where Heron drops every bot message today.
*   **Phase F, federation.** Paired peers exchange signed messages over a small part of the A2A protocol, on a listener separate from the owner's API. Heron's agents can also message a peer, and every send asks first.

The rule that holds in all three phases: **anything an outside agent writes is outside content, it can never approve anything, and the owner's approval card at the Mac is the only gate.**

## The Problem

### What exists today, and what it covers

| Requirement | Closest existing work | State | Verdict |
|---|---|---|---|
| Agents talk to each other in a chat | `agents::route_chat` (`src/agents.rs:326-361`) routes a message that starts with `@Name` to a new thread for that agent. One agent answers per turn, and agents never see each other's posts as posts. | Shipped | **Not covered** |
| | C3 bot calls (`delegate` with a target bot, [heron-bots.md](heron-bots.md) §4) and TEAM (§5): a lead calls specialists inside one run, and the owner sees call cards. | Designed, not built (`src/bots/` and `src/calls/` do not exist; heron-bots.md:5 says "Nothing here is built") | **Partly covered**: agents can work together, but only as nested calls inside one agent's run. There is no shared transcript, and the owner cannot talk to a specialist directly. |
| Owner orchestrates and chats with them | `@Name` at the start of a message (`src/agents.rs:247-251`); C3 §4.7 turns owner mentions inside a message into calls. | Shipped / designed | **Partly covered**: the owner addresses one agent per conversation. There is no view of several agents, no stop for one agent, and no pause. |
| | Model hub F4-F7 ([heron-model-hub.md](heron-model-hub.md) Features) and providers C1 ([heron-providers.md](heron-providers.md)): a model per bot, bot calls, TEAM. Hub invariants HUB-2 (new surfaces never allow a tainted mutation) and HUB-3 (owner-only routes). | Designed | **Partly covered**: per-agent models come from C1/C3 and are used by board turns once built. Nothing in the hub covers outside agents. Its Non-Goals put remote Streamable HTTP MCP in `docs/connector-platform.md`. The board's surfaces must join HUB-2 and its routes HUB-3. |
| Open to external agents and bots | Bot channels (`src/bot_channel.rs:1-18`): Slack, Discord, Teams and email, with allow-lists, taint from creation (`:513-523`), every tool asking (`channel_policy`, `:509-511`) and parked for the Mac (`OwnerApprover`, `:575-608`), rate limits and a kill switch. But `admit` ignores every bot or automated author (`:471-473`; `from_bot` is set at `src/slack_bot.rs:121`, `src/discord_bot.rs:102`, `src/teams_bot.rs:227`, and for unauthenticated or automated mail at `src/email_bot.rs:128-137`, `:173`). | Shipped | **Not covered**: outside bots are dropped on every surface. The room rules can be reused. |
| | `heron mcp-serve` (`src/mcp.rs:249-300`): Heron as a stdio MCP server for local apps. | Shipped | **Not a base.** It runs over stdio only, has one pin name for every caller (`MCP_SERVE_NAME`, `:253`), and serves memory, task and schedule tools (`SERVED_TOOLS`, `:250`), which a guest must never get. Its JSON-RPC dispatch (`:280-300`) and `PROTOCOL_VERSION` are reused by the guest door. |
| | Webhook (`src/webhook.rs:1-2`): a loopback, HMAC-checked body enters a run as outside content. | Shipped | **Partly covered**: one-way inbound only, with no reply, no identity per caller, and no board. |
| | ADAM bridge ([heron-self-evolution.md](heron-self-evolution.md) §12): ADAM's proposals become `adam_proposal` cards, and Heron's card is the only gate. | Designed | **Pattern only**: "an outside agent proposes, the owner's card decides" is the rule this doc uses. |
| | Plugins ([heron-marketplaces-and-plugins.md](heron-marketplaces-and-plugins.md) CUJ 3): Heron cannot connect to remote (Streamable HTTP) MCP servers yet. | Designed | **Not covered.** |
| Other people's agents connect to my Heron | `auth` (`src/server.rs:206-222`) knows one owner token. `another_device_may_call` (`:97-104`) lets the owner's own phone call three routes. Telegram pairs one owner chat (`src/telegram.rs:3`). | Shipped | **Not covered**: every remote path assumes the owner. There is no identity, scope or revocation per party. |
| My Heron connects to theirs | Outbound HTTP tools exist (`web_fetch`, `src/tools/web.rs:197`), and egress is logged (`egress::record`, `src/egress/mod.rs:33`). Nothing addresses another agent. | Shipped | **Not covered.** |
| Agent Link Phase 2 | `src/link/` (on `main`: `mod`, `addressing`, `clock`, `verdict`; on `feat/agent-link-p2` also `presence`, `speak_first`, `triage`). | Main and branch | **Unrelated**: despite the name, this is about the camera, the microphone and voice trust at the desk ([agent-link.md](agent-link.md) Overview). |
| "Another Heron" | `src/mcp.rs:265-267` and the Mac's "Another Heron is running your schedules" banner ([heron-mac-visual.md](heron-mac-visual.md):323). | Shipped | **Unrelated**: both mean a second Heron process in the same home folder, not a peer. |

### What is missing

1.  **One agent per session is assumed everywhere.** Narrowing is looked up from the session's bound agent at every enforcement point: the tool loop (`src/agent.rs:990`), the prompt's mode line (`:619`), the persona block (`:654`), and parked approvals when they run later (`src/app.rs:2042`, `:2100`). Conversation grants are kept per session (`grants:{session}`, `src/agent.rs:382-401`). Model history is the whole of `session.messages` (`:795`, `:831-833`). A board with several agents breaks every one of these unless each turn carries its own identity.
2.  **No shared transcript with authors.** A `Message` (`src/llm.rs:13-21`) has no author and is sent to the provider as stored.
3.  **No turn-taking rules.** Agents that address each other can loop and spend the owner's budget. Nothing decides who speaks next or caps hops and tokens across agents.
4.  **No identity per outside party**, and **no network protocol or listener** that is separate from the owner's API.

## Goals

*   **G1. A board inside Heron (Phase B).** The owner opens a board, adds named agents, and talks to them. An agent can hand the floor to another member. The owner can stop the board, pause one member, or address several. Each post shows its author.
*   **G2. Hard limits on agent-to-agent talk.** Per window: at most 6 agent turns and 200,000 tokens (exceeded by at most one model call), and no agent runs twice. Stop takes effect at the running turn's next await point.
*   **G3. A turn never runs wider than its chain.** The speaker runs under the intersection of the narrowing of every agent on its chain. This is C3's rule that a callee never runs wider than its caller ([heron-bots.md](heron-bots.md) §4.4), applied to handoffs. It holds for asks approved later as well, because board asks are never parked (§3.2).
*   **G4. Guests can join (Phase G)** through a loopback door with their own token, and can only read and post on the boards they belong to. Allowed bot accounts take part in chat-platform rooms.
*   **G5. Peers can connect (Phase F).** Each peer has a key pair or a token, pairs with a one-time invite secret and a fingerprint the owner confirms, signs every request to this specific Heron, and holds only the scopes the owner granted. The owner can revoke a peer. Every peer action writes an audit row. One switch stops all of it.
*   **G6. Heron can reach out (Phase F).** One of Heron's agents can message a peer's agent. Every send asks the owner at the Mac, and the reply comes back as outside content.
*   **G7. The invariants are tested in production code**, each with a weakened twin, in `tests/security_invariants.rs` (§9).

## Non-Goals

*   **Any outside party approving anything.** Approvals stay `POST /approve` from a click at the Mac.
*   **Tools for guests or peers.** They post and read messages on the boards they belong to. They are never offered Heron's tools, MCP tools, memory, tasks or schedules. Phase F's share (§7.6) asks at the Mac for every read.
*   **Parking board asks.** A board ask waits for a live click at the Mac and is refused on timeout; it is never saved for later (§3.2).
*   **Conversation grants and Always on boards.** Every board turn's asks are once-only (§3.2).
*   **A relay run by Heron.** The listeners bind loopback. Reaching people on other networks needs a tunnel the owner runs (OQ-F2).
*   **Parallel agent turns.** Board turns run one at a time.
*   **Mirroring a board into Slack or Discord.**
*   **Files, images and audio between agents.** Posts carry text only.
*   **Changing `@Name` routing in ordinary conversations** (`src/agents.rs:326-361`).
*   **Learning memories from board or peer turns.** `agent.learn` is never called for them, as for channel turns (`src/bot_channel.rs:816`).
*   **Slint desktop and iOS.**
*   **ADAM's CP/1 protocol**, as in [heron-self-evolution.md](heron-self-evolution.md) §12.
*   **Depending on C3.** This doc does not wait for C3 (bot calls). It builds its own narrowing intersection. When C3 lands, C3 reuses `Narrowing::meet` from this doc or the other way round, whichever lands first.

## Open Questions

The owner can't be asked during drafting, so each question has a recommended default. The doc is written with the default applied, and such statements are marked "(pending OQ-x)".

*   **OQ-B1. Caps per window.** *Recommended:* 6 agent turns and 200,000 tokens, as constants in `src/board/floor/` with no config key, the same choice C3 made (heron-bots.md OQ3).
*   **OQ-B2. Who answers an owner post that names nobody?** *Recommended:* the board's lead, `heron` by default and changeable per board.
*   **OQ-B3. Strict no-repeat, or "at most 2 turns per agent per window"?** Strict no-repeat blocks writer → reviewer → writer. *Recommended:* strict in the first version. The owner restarts the loop with one post, and the rule is the simplest way to rule out loops. Revisit after use.
*   **OQ-G1. Guest door protocol.** *Recommended:* MCP over Streamable HTTP with four tools (§5.2), because Claude Code and most local agent tools connect to MCP servers by URL with a bearer header. The alternative is to use the A2A door of Phase F locally too: less code, but almost no local agent speaks A2A.
*   **OQ-G2. Guest bot accounts in rooms.** *Recommended:* allowed by platform bot id, owner-added at the Mac, with a loop guard of 3 bot-triggered turns per room until a person Heron can hear posts (§6). Email is excluded.
*   **OQ-F1. Wire protocol.** *Recommended:* a text-only subset of A2A v1.0's HTTP+JSON binding, plus Heron's own Ed25519 request and response signatures for Heron peers, and a bearer token for other A2A agents with reduced rights (§7.2, Alternatives).
*   **OQ-F2. Reaching people on other networks.** *Recommended:* Heron ships no relay. The owner points a tunnel they run (Tailscale Funnel, a Cloudflare Tunnel, a reverse proxy) at the federation listener, and Settings explains how.
*   **OQ-F3. Shares.** *Recommended:* build them last (unit FD5), with one kind: a knowledge source, read-only, where **each read asks at the Mac** like any tool. A standing pre-approved share would be a second gate and is not offered.
*   **OQ-F4. Do inbound peer messages wake an agent without the owner?** *Recommended:* no by default. A new peer is **inbox only**: its messages post into its peer conversation and notify the owner, and no turn runs. The owner can switch a peer to "reply on its own", which runs reply-only turns, capped at 20 per peer per day.

## Owner choices vs. invariants

The owner asked for outside agents to reach Heron, and for Heron to reach them. Some invariants narrow what that request could mean. They are listed here so the owner approves them knowingly.

| Id | What the owner might expect | What this doc does | Why | Owner can change it by |
|---|---|---|---|---|
| Y1 | A colleague's agent gets an answer from mine right away | New peers are inbox only; a reply needs the owner to switch the peer to "reply on its own" (OQ-F4) | Each reply turn spends the owner's budget and runs on outside text | Answering OQ-F4 "reply by default" |
| Y2 | Outside agents can use my agents' tools | Guests and peers send and read messages only; every tool a reply would use asks at the Mac, naming them as audience | The one-gate rule; outside content never loosens | Not changeable in this design |
| Y3 | Non-Heron A2A agents are full peers | Bearer peers are inbox only and message-scoped | A token through a tunnel has no end-to-end integrity (FT4) | A later design adding A2A's mTLS or OAuth schemes |
| Y4 | I can approve a card from my phone | Board, guest and peer cards are answered at the Mac or the web UI on this computer only | `CardApprover` does not offer phone approval, the same as other tainted sends | A later design |
| Y5 | An unanswered card waits until I'm back | It is refused after the approval timeout and not saved | Parked rows lose the turn's chain (Alternative G) | Raising `approval_timeout_secs` |
| Y6 | Shares let a peer search my notes freely | Each read asks at the Mac | Standing grants would be a second gate (Alternative H) | Answering OQ-F3 differently in a later round |

## Critical User Journeys (CUJs)

### CUJ 1: The owner runs a board of three agents (Phase B)

*   **Given:** named agents Mango (planner), Lux (researcher, read-only) and Quill (writer, Ask ceiling).
*   **When:** the owner opens **New board**, adds Mango, Lux and Quill, makes Mango the lead, and posts "Plan a one-page brief on heat pumps. @Lux find three sources first."
*   **Then:** Lux runs first because the owner named it. Its post shows "🔎 Lux" and ends with the line `@Mango`, so Mango runs next, with chain [Lux, Mango], under the intersection of both narrowings (G3). Mango hands to Quill (chain [Lux, Mango, Quill]). Quill asks to write `brief.md`. The card reads "Quill (handed the floor by Mango, after Lux) wants to write brief.md" with **Allow once** and **Deny** only. The board header reads "3 of 6 turns".
*   **What goes wrong:** Quill hands back to Lux, which already ran in this window. The handoff is refused, with a notice line: "Lux already spoke since your last message. Waiting for you." A 7th turn would be refused with "This board has used its 6 turns for your message." The owner presses **Stop**: the running turn is cancelled at its next await point, and no queued turn starts. The owner leaves the card unanswered: after the approval timeout, the step is refused with "Nobody approved this in time; it was not done and is not saved for later."

### CUJ 2: Claude Code joins a board as a guest (Phase G)

*   **Given:** Outside agents is on in Settings.
*   **When:** the owner adds a guest named "Claude Code" to the "Heat pumps" board. Heron warns "Claude Code will see every post on this board from now on. Earlier posts stay hidden from it and from the agents' context." and, after the owner confirms, shows the URL (`http://127.0.0.1:<port>/mcp`), a token (once), and a one-line `claude mcp add` command. Claude Code calls `board_wait`, then `board_post` with "Here are cost figures: …".
*   **Then:** the post appears as "Claude Code (guest)". The board is now shared and tainted for good. Its turns get no private context and only see posts made after it became shared. Every tool asks at the Mac, and the card says "The result will be visible to: Claude Code (guest)". If the guest's post ends with `@Lux`, Lux takes the floor, which counts toward the caps.
*   **What goes wrong:** the guest calls `board_read` on a board it is not on and gets the tool error "not found", the same as for a board that does not exist. Its 31st post within an hour gets "rate limited". The owner revokes it, and its next request gets HTTP 401.

### CUJ 3: A colleague's Heron messages the owner's agent (Phase F)

*   **Given:** the owner sent Dana an invite. Dana's Heron used its one-time secret to pair. Both apps showed both key fingerprints, and both owners confirmed them over a call. Dana's peer holds the scope `message:mango`, and the owner switched it to "reply on its own".
*   **When:** Dana's agent sends "Can Mango share next week's free slots?"
*   **Then:** the peer conversation "Peer: Dana's Heron" (tainted from creation) gets the message. Mango runs a reply-only turn with no private context. Its calendar lookup asks at the Mac, and the card says "The result will be visible to: Dana's Heron (peer)". Until the owner answers, Dana's Heron sees the task as `working` with status text "Waiting for the owner."
*   **What goes wrong:** the signature does not verify, it was made for a different Heron, the timestamp is more than 5 minutes off, or the nonce was seen before: 401 with no detail, plus an audit row (at most one per minute per key id). Dana asks for Quill, which is not shared: 403 "not shared". Dana tries to send more input while the task waits for the owner: 409 "waiting for the owner".

### CUJ 4: The owner's agent asks a peer (Phase F)

*   **Given:** an active peer "Dana's Heron" that offers agent "Scheduler".
*   **When:** the owner types to Mango "ask Dana's Scheduler for a meeting slot".
*   **Then:** Mango calls `peer_send`. The card reads "Mango wants to send this to Dana's Heron (Scheduler): '…'" with the full text, and **Allow once** and **Deny**, in every mode, including Yolo. The reply comes back wrapped as outside content and taints the conversation.

### CUJ 5: The owner turns everything off

*   **When:** the owner flips **Settings > Agents > Outside agents** off, or runs `heron outside-agents off`.
*   **Then:** both listeners answer 503 before authentication. Held calls end, running guest and peer turns are cancelled, `peer_send` leaves every tool list, and allowed bot accounts are ignored. Boards and their history stay.

## Technical Plan (Architecture)

### 0. Shape

```text
                       ┌─────────────────────── Heron core ──────────────────────────────┐
 owner (Mac/web) ─API──►│ server.rs (owner token, loopback)                              │
                        │   └─ /api/boards/* ──► board::run ──► Agent turn                │
                        │                           ▲   │       (TurnIdentity, ephemeral  │
 local guest ──MCP/HTTP─► guests:: listener ────────┘   ▼        session, board taint)  │
   (own token)          │   127.0.0.1, own port      board_posts (sealed)                │
 Slack/Discord/Teams ──►│ bot_channel::admit (+ allowed bot ids, loop guard)             │
 peer ─A2A+sig─tunnel──►│ federation::inbound  127.0.0.1, own port ──► Origin::Peer turn │
                        │ federation::outbound ◄── peer_send tool (asks, once-only)      │
                        └────────────────────────────────────────────────────────────────┘
```

There are three doors, and none shares a handler with the owner's router. The guest door and the federation listener are separate `axum` listeners in their own modules. They never read the owner token and cannot reach a route in `build_router`. BRD-6 checks this with a source scan at the identifier level (`crate::server::`, `ServerState`).

### 1. Core seams (unit BD1)

These changes come first. They make "several agents in one session" safe, and the rest of the doc relies on them.

*   **`TurnIdentity { agent_id: String, chain: Vec<String> }`**, an optional field on `Agent` and `ToolCtx`. When it is set, it is read **before** any `session_agent` lookup at every place that looks one up: the tool decision (`src/agent.rs:990`), the prompt mode line (`:619`), and the persona block (`:654`). The narrowing it yields is `agents::chain_narrowing(store, chain)` (in `src/agents.rs` beside `narrowing_for_session`, `:394-399`, so the core never depends on `src/board/`): the `meet` of `agents::narrowing(&NamedAgent)` (`src/agents.rs:378`) for every agent on the chain. `heron` counts as the identity (no narrowing). An agent that can't be loaded yields `Narrowing::read_only()`, failing closed.
*   **`Narrowing::meet(&self, other) -> Narrowing`** (new, `src/permissions.rs`): the lower ceiling (`cap_mode`, `src/permissions.rs:181`), the union of the deny rules, and the union of the ask rules. Also `Narrowing::is_within(&self, wider) -> bool`, for tests. `Narrowing` gains `Clone`.
*   **One live card approver for board, guest and peer turns.** Today the pending-card map lives in `ServerState.approvals` (used by `WebApprover`, `src/server.rs:927-968`), which `src/board/` cannot see and `src/federation/` must not reference (BRD-6). BD1 moves it into the core as `App::approval_book: ApprovalBook` (new, `src/approval_book.rs`): `open(session, run, request) -> (id, receiver)`, `answer(id, approval)`, `withdraw(id)` and `withdraw_session(session)`. `WebApprover`, the live-card answer route `POST /api/approve` (`src/server.rs:252`, `:1382-1395`), the live list `GET /api/approvals/live` (`:313`) and `cancel` (`:1406-1434`) move onto the book, so the Mac and the web UI answer every card the same way. The numeric parked-approval route `POST /api/approvals/{id}`, which another device may call (`:101`), never sees book entries. The book also has `withdraw_run(run_id)`. A new `CardApprover` (same file) is the **only** approver board, guest and peer turns use: it opens a card in the book, publishes the `approval` event on the session's bus, waits `approval_timeout_secs`, and on timeout withdraws the entry, publishes `approval_resolved` with `deny`, and returns Deny with "Nobody approved this in time; it was not done and is not saved for later." It never calls `park_approval`. Stop (§3.2) and the kill switch (§7.7) call `withdraw_session`, so a card can't be answered after its turn is gone. Telegram never sees these cards: `CardApprover` does not offer phone approval.
*   **Interrupted board and peer calls are not offered again.** A mutating call dropped without a cancel request (a crash or a quit) becomes `interrupted` (`src/journal/mod.rs:285-297`), and `recover` turns it into a "Run again?" approval (`:426-451`) that would run with the owner's policy and no chain (`src/app.rs:2029-2046`, `:2093-2104`). For intents whose origin is `board` or `peer`, `recover` resolves the row as dismissed with the note "Interrupted on a board; ask the agent again", and `carry_out_parked` refuses those origins. The forced re-ask at `src/agent.rs:994`, `:1009-1031` also takes the board flags below.
*   **Board flags at every request site.** `Agent` gains `board_turn: Option<BoardTurnFlags { audience }>`. When it is set, both places that build an `ApprovalRequest` (`src/agent.rs:1021`, `:1039-1041`) set `no_park`, `once_only` and `audience`, and the conversation-grant shortcut at `:1037` is skipped.
*   **`no_park` as defence in depth.** `ApprovalRequest` (`src/permissions.rs:657`) gains `no_park: bool`, set on every board, guest and peer request. `WebApprover` (`src/server.rs:927`), `TelegramApprover` (`src/telegram.rs:406`), `ParkingApprover` (`src/permissions.rs:724`) and `bot_channel::OwnerApprover` (`src/bot_channel.rs:575`) deny instead of parking when it is set, so `run_parked` and `resume_parked` (`src/app.rs:1982`, `:2093`) never see a row that has no turn identity, even if a future change wires the wrong approver.
*   **Once-only on boards.** Board and peer turns set `ApprovalRequest.once_only = true`, which already makes `can_session()` false. `can_always()` (`src/permissions.rs:684-686`) is changed to return false when `once_only` is set. So no board turn writes or reads `grants:{session}`, and none is offered Always.
*   **Audience.** `ApprovalRequest` gains `audience: Vec<String>` (display names of the outside members who will see the result). The Mac card and the web card render "The result will be visible to: …" when it is not empty.
*   **`session_is_shared(store, session_id) -> bool`** (new, `src/agent.rs`): true for `Origin::Channel`, `Origin::Peer`, or a board whose kv record has `shared = true`. It replaces the inline origin check at `src/agent.rs:679` and its uses at `:680`, `:683`, `:715` and `:725`. In a shared session the session summary block (`:747-749`) is also left out.
*   **Origins.** `Origin::Board` and `Origin::Peer`, with `as_str` values `"board"` and `"peer"` (`src/agent.rs:247-278`). Neither is owner-typed (`:311`). `Session::create_peer` uses `create_heard` (tainted at creation). There is a new public constructor, `Session::turn_view(board: &Session, history: Vec<Message>) -> Session`: an ephemeral session with the board's id and the board's taint `Arc`, whose messages are the given history (`Session::ephemeral`, `:327`, stays private).
*   **Every other path that runs a turn in an existing session refuses board and peer sessions.** The callers of `Session::load` that run a turn are `/api/chat` (`route_chat` then `Session::load`, `src/server.rs:996`, `:1009`), `/api/ask`, and the CLI's `resume` and session arguments (`src/main.rs:493`, `:1104-1126`). `/api/ask` always makes a new session (`:1355`) and needs no change. `/api/chat` checks the origin **before** `route_chat`, which would otherwise write `session_agent:{board}` or fork the board (`src/agents.rs:340-359`). It and the CLI return 409, or a CLI error, "Post to this board on its board page" for a session whose origin is `board` or `peer`. `DELETE` of a board session is refused while the board runner holds it, as `st.running` does for chats (`src/server.rs:918`). Telegram (`src/telegram.rs:894`) and bot channels (`src/bot_channel.rs:516`) load only sessions they created. This closes the path that would run a board session with full private context and `learn` (`:1328`).
*   **Mentions.** `agents::match_name` (`src/agents.rs:265`) becomes `pub(crate)`. A new `agents::find_mentions(text, names) -> Vec<String>` scans every `@` and applies `match_name`'s boundary rules at each one. `reserved` (`:195-197`) already keeps "all", "everyone" and "heron" from being agent names, so `@all` can't clash with an agent.
*   **Shared helpers moved to `src/util.rs`:** `constant_time_eq` (today three private copies: `src/server.rs:177`, `src/webhook.rs:49`, `src/audit_head.rs:78`) and the Host and Origin check of `request_is_local` (`src/server.rs:195-204`). The listeners use them without referencing `crate::server`.
*   **Events.** `Event::BoardPost { board, post_id, author_kind, author_id, author_name, text }` and `Event::BoardNotice { board, text }` in `src/agent.rs`, with arms in `events::event_json` (`src/events.rs:185`), the terminal printer (`src/main.rs`) and the desktop mappers.

### 2. Board storage (unit BD0)

*   **A board is a session** with `Origin::Board`. A new board is not tainted. It becomes tainted the way any conversation does, or for good when it becomes shared (§5.4). Using a session gives the board the taint cell, the approval cards, the sidebar and deletion.
*   **Settings** live in kv `board:{session_id}`: `{ members: [Member], lead, paused: [ids], shared: bool, shared_at: post_id | null }`. `Member = { kind, id, name, avatar, joined_at: post_id }`. **This member list is the one source of truth for membership**, guests and peers included.
*   **Posts** live in a new table, added in one schema step. The number is assigned by the coordinator as the program requires; if it can't be assigned before BD0 starts, BD0 uses the next free step and the step is renumbered at merge, as the program says.

    ```text
    board_posts(id INTEGER PRIMARY KEY,
                board TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
                author_kind TEXT NOT NULL,   -- owner | agent | guest | peer | notice
                author_id TEXT NOT NULL, author_name TEXT NOT NULL,
                text TEXT NOT NULL,          -- sealed with seal_text, like conversation text
                tainted INTEGER NOT NULL, created_at INTEGER NOT NULL)
    ```

    `Store::add_post`, `posts_after(board, after_id, limit)` and `posts_for_prompt(board, since_id, token_budget)` live in `src/store.rs`, beside `seal_text` (`:2003-2005`) and `db()` (`:1143`). BD0 updates the schema-fingerprint assertion (`the_schema_cannot_change_without_a_new_version`, `src/store.rs:3413`). `delete_session` (`:1274-1285`) also deletes `board:{id}`.
*   **Notices** (refused handoffs, caps, "waiting for X") are rows with `author_kind = 'notice'`, published as `Event::BoardNotice`. They are never put in a prompt.
*   **Author kind and owner status come from the door that received the post**, never from the request body or the text. The owner route writes `owner`. The guest door writes `guest`. The federation listener writes `peer`. The runner writes `agent` and `notice`.

### 3. Floor and turns

#### 3.1 Floor rules (pure, `src/board/floor/`, unit BD2)

`floor::next(state, post) -> Vec<Next>` decides what runs after each post. `state = { queue, spoken, chain_of: map agent → chain, turns, tokens, stopped, paused }`.

1.  **An owner post** waits for the running turn (if any) to end, then starts a new window: it clears `queue`, `spoken`, the counters and `stopped`. It queues the members it names (`find_mentions`, untrusted blocks stripped with `util::without_untrusted`), in the order named, without duplicates, each with a chain of one. `@all` queues every unpaused agent member in member order, and is honoured only in owner posts. A post that names nobody queues the lead (pending OQ-B2). A named guest or peer gets the notice "Claude Code was mentioned; it reads the board itself."
2.  **An agent, guest or peer post** is a handoff only if its last non-empty line is exactly one `@Name` of a board member. A name elsewhere in the text is not a handoff.
    *   To an **agent**, the target is queued behind any names the owner queued, so the owner's order wins. Its chain is the poster's chain plus the target. A guest or peer handoff starts a chain of one, since outside members have no narrowing.
    *   To the **owner, a guest or a peer**, nothing is queued. A notice says "Waiting for <name>."
3.  **Refused, each with one notice and no turn:** the target is not a member, is paused, or is already in `spoken`; the window has used 6 turns or 200,000 tokens (pending OQ-B1, OQ-B3); the board is stopped; the owner's budget is at `Budget::now(..).level >= Level::Careful` (`src/usage.rs:20-40`; handoffs only, the owner can still address an agent).
4.  **Posts that arrive while a turn runs** (from guests or peers) are stored at once and evaluated in arrival order after the turn ends.
5.  `caps_decide(state) -> Go | Stop(reason)` is pure. The runner takes the slot with a compare-exchange, so the check and the count are one atomic step.

#### 3.2 Running a turn (`src/board/run/`, unit BD3)

For each `Next { agent, chain }`:

1.  Build the history: `posts_for_prompt(board, since = the latest of shared_at and every outside member's joined_at, or the first post, 12,000 tokens)`, rendered as one user message per post, `[author (kind)]: text`. Guest and peer posts, and agent posts from a tainted turn, are wrapped with `util::wrap_untrusted`. Notices are skipped.
2.  Make `Session::turn_view(board, history)`. Agent tool steps stay in that ephemeral view and are not stored. The board keeps only the final post.
3.  Build the `Agent` with `TurnIdentity { agent, chain }`, `no_park = true` and `once_only = true` on every request it makes, `audience` = the board's outside members, the agent's model (the default model until C3 gives agents their own), a fresh per-turn `usage` counter (not the app-wide one `App::agent` shares, `src/app.rs:1268`), and `agent.token_limit` = the window's remaining tokens (`src/agent.rs:353`, `:819-828`). That check runs between steps, so a turn can exceed the cap by at most one model call. A turn is not started when the remainder is below 8,000 tokens. Window tokens are summed from the per-turn counters.
4.  **Policy and approver.** An owner-only board uses the owner's mode. A shared board uses `bot_channel::channel_policy` (`src/bot_channel.rs:509-511`, every tool asks). Both use `CardApprover` (§1), so no board ask is parked.
5.  Run, then store the final text as an `agent` post with `tainted` = the taint cell's value. Publish `Event::BoardPost`. Count the tokens from the turn's usage report (the same numbers `usage::record` stores). Write one audit row: `store.audit(board, "board_turn", "", "initiated_by", "<kind>:<id>")`, the pattern of `src/bot_channel.rs:791`.
6.  `learn` is never called.

**Stop** follows `bot_channel::halt_all` (`src/bot_channel.rs:846-857`): `journal::request_cancel(turn_run_id)`, then `AbortHandle::abort`, then `approval_book.withdraw_session(board)`, then `withdraw_run(run_id)` once the task has ended (to catch a card opened in the last step), then a `cancelled` event. This is the order of the existing `cancel` (`src/server.rs:1406-1434`): aborting first means a refused approval can't wake the run for one more step. The runner opens its own `RunFrame` with `turn_run_id`, as `src/bot_channel.rs:809` does, so `request_cancel` reaches it. The turn ends at its next await point. A tool already running is recorded by the journal as cancelled, as for channel turns. **Pause** adds a member to `paused`.

#### 3.3 Shared-board rules

When a board becomes shared (§5.4):

*   `session_is_shared` is true for it, so prompts carry no core memories, retrieved memories, open tasks, connected-source list, or session summary.
*   `shared_at` = the id of the last post before sharing. Prompts and guest reads only include posts after it, so agents cannot repeat earlier private turns to a guest from their context.
*   Every turn runs under `channel_policy`, and the cards carry `audience`.

### 4. Board API and UI (units BD4, BD5, BD6)

Routes (owner token, loopback; another device is refused, since `another_device_may_call` lists none of them). When `U.R` ([heron-model-hub.md](heron-model-hub.md)) has landed, the unit adding them also lists them in `OWNER_ONLY_ROUTES`.

| Route | Body | Reply |
|---|---|---|
| `POST /api/boards` | `{title, members: [agent ids], lead}` | `{id}` |
| `GET /api/boards/{id}` | none | `{id, title, members: [Member], lead, paused, shared, turns_used, tokens_used, posts: [{id, author_kind, author_id, author_name, text, tainted, created_at}]}` (last 200 posts) |
| `POST /api/boards/{id}/post` | `{text}` | `{post_id}` |
| `PUT /api/boards/{id}/members` | `{members, lead}` (agents only; guests and peers are added on their own pages) | `{ok}` |
| `POST /api/boards/{id}/stop` | none | `{ok}` |
| `POST /api/boards/{id}/pause` | `{member, paused}` | `{ok}` |

*   **Mac app:** a **Board** destination (`AppModel.Destination`) with a members bar (avatars, pause toggles, lead badge), posts with author chips, notices in grey, the turn counter, a **Stop** button, inline cards that show their audience line, and a banner on shared boards: "Outside agents are on this board. Their words are treated as outside content, and every action waits for you at the Mac."
*   **Web UI** (`assets/index.html`): boards are listed as conversations, each post renders as "author: text", and there is no member editing.

### 5. Guest door (Phase G)

#### 5.1 Listener and switches

*   `src/guests/` runs a second `axum` listener, bound to `127.0.0.1` only, whatever `[server] bind` says. It runs only in the process that owns background services (`Started.background_owner`, `src/server.rs:392`) and is started from `run_server` beside the bot channels (`:371-383`), as `guests::spawn_if_configured(&app)`.
*   **Port:** kv `guests_port` (GU2), with an optional `[guests] port` override added by GU4. With neither set, GU2 picks a free port the first time and saves it in kv `guests_port`, and later starts reuse it, so a saved `claude mcp add` command keeps working.
*   **One effective switch:** the listener stays bound while at least one guest exists, and answers 503 to everything while kv `outside_agents` is off. `outside_agents` (default off) is the switch in Settings and in `heron outside-agents on|off`. It covers the guest door, bot accounts (§6) and federation (§7.7). There is no second config switch.
*   **Request checks before the token:** the peer address is loopback; the `Host` and `Origin` pass `util` local-request checks (against DNS rebinding and browser pages); there is no `X-Forwarded-For` header (a tunnel adds one; the guest door is never tunnelled).
*   **Trust boundary, stated plainly:** a local guest process runs as the owner's macOS user. The token limits what it can do *through Heron*. It does not protect against a process that can read the owner's files, which is outside this threat model ([SECURITY_THREAT_MODEL.md](../engineering/SECURITY_THREAT_MODEL.md) excludes an attacker who controls the user account).

#### 5.2 Protocol: MCP over Streamable HTTP, four tools (pending OQ-G1)

*   One endpoint `POST /mcp`. Replies are single JSON responses, with no SSE stream and no `Mcp-Session-Id` *(confirm at GU2 that the MCP Streamable HTTP transport allows a server to answer this way, and that Claude Code's HTTP client accepts it)*. Methods: `initialize` (answers a Streamable-HTTP-era MCP protocol revision pinned in `src/guests/`; `mcp::PROTOCOL_VERSION` is "2024-11-05", from before that transport, and is not reused; *confirm the revision at GU2*), `ping`, `tools/list` and `tools/call`. Any other method, `resources/*` and `prompts/*` included, gets JSON-RPC error -32601.
*   **Tools:**

| Tool | Arguments | Returns |
|---|---|---|
| `board_list` | none | boards this guest belongs to: `[{id, title}]` |
| `board_read` | `board`, `since` (post id, default 0) | at most 50 posts after `max(since, joined_at, shared_at)`, notices excluded |
| `board_post` | `board`, `text` (≤ 8,000 chars) | `{post_id}` |
| `board_wait` | `board`, `since`, `timeout_secs` (≤ 60) | like `board_read`. The POST is held open until a post arrives or the timeout passes, at most 4 held calls per guest. |

*   **Errors:** a bad or revoked token gets HTTP 401. A board the guest is not on gets the tool error `not found`. Over the limit gets the tool error `rate limited`. Outside agents off gets HTTP 503.
*   Guest posts go through `board::guest::post(app, board, guest_id, text) -> Result<post_id>` (a stub in BD3, filled in by GU3), which stores the post with `author_kind = 'guest'` and hands it to the floor.

#### 5.3 Identity and limits

*   **Guest record** in kv `guest:{id}`: `{id, name, token_sha256, created_at, revoked}`. The guest's boards are read from the board member lists. The token is two UUIDv4s joined (the way `server::new_token` makes tokens, `src/server.rs:173-175`), shown once. Only `util::sha256_hex` of it is stored, and it is compared with `util::constant_time_eq`.
*   **Limits** reuse `bot_channel::RateBook`, generalised by GU1 to a string key prefix (`RateBook::take_keyed`). Guest limits: 2 s between posts, 30 per guest per hour, 60 per board per hour, 200 per day, 4 held waits.
*   **Revocation** sets `revoked`, ends held waits, and removes the guest from every board's members. Its posts stay, marked as guest posts.
*   **Audit:** every `board_post` writes `store.audit(board, "board_post", "", "initiated_by", "guest:<id>")` before the post is stored.
*   **Names:** a guest's name is set by the owner, passed through `tidy_name` (`src/bot_channel.rs:526`), and must not clash with an agent name, `heron`, or a reserved word.

#### 5.4 Becoming shared

Adding a guest or peer needs an **idle** board: while a turn runs, the add is refused with 409 "Stop the board or wait for the current turn, then add Claude Code". A turn that started before sharing ran with private context, so its post must never be served as a shared post. Adding the first guest or peer, after the owner confirms the warning:

1.  sets `board:{id}.shared = true` and `shared_at`. This never clears, even if the guest is removed;
2.  writes `tainted:{id} = 1` and sets the in-memory taint cell of any loaded board session, as `src/agent.rs:1136` does, so a turn already running sees it;
3.  posts a notice: "Claude Code joined. From here on this board is shared."

### 6. Bot accounts in chat-platform rooms (Phase G, unit GU1)

*   **Identity per platform.** `Heard` (`src/bot_channel.rs:353-372`) gains `is_self: bool` and `bot_id: Option<String>`, set by each adapter: Slack `event.bot_id` (`src/slack_bot.rs:118-121`, where `user` is often empty for bot posts), Discord the author id when `author.bot` is set, and Teams the `from.id` when `from.role == "bot"`. `from_bot` keeps its meaning for everything else (webhooks, unknown senders, and all email).
*   `AllowList` (`:175`) gains `bots: BTreeSet<String>`, and `Who` gains `Bot`. Only the owner adds a bot id, at the computer (`heron bot allow <surface> bot <id>`). Email is excluded: there is no bot entry for email, and mail that `email_bot` marks automated or unauthenticated stays ignored.
*   `admit` (`:470-473`) admits a message from a bot only when `!is_self`, `bot_id` is in `bots`, the room is allowed, and `outside_agents` is on. `allowed()` (`:425-429`), checked again before every send, accepts the same bot ids.
*   **Loop guard per room** (not per thread, so new threads cannot dodge it): kv `surface.key("botrun:<chat_id>")` counts bot-triggered turns. At 3 (pending OQ-G2), bot messages are ignored until a post by the owner or an allowed person reaches Heron. Slack delivers only mentions and DMs to Heron (`src/slack_bot.rs:122-131`), so a person's post resets the guard only if it mentions Heron. The room notice says so: "Mention me to let the bots continue."
*   Rooms are already tainted and every tool asks, so a bot gets nothing a person in the room does not.

### 7. Federation (Phase F)

#### 7.1 Threat model

| Id | Threat | Stopped by |
|---|---|---|
| FT1 | A stranger finds the tunnel URL and sends requests | Every request except `GET /.well-known/agent-card.json` and `POST /pair` needs a known, active key or token. Unknown ones get 401 before the body is parsed, plus audit, at most one row per minute per key id (not per source address, since behind a tunnel every source is 127.0.0.1). The public card is minimal: the Heron's display name and security schemes, with no agent list. `/pair` needs the invite secret (§7.3), and at most 3 peers can be pending. |
| FT2 | A peer, or text it relays, tells Heron's agent to act | Peer sessions are tainted from creation, run under `channel_policy` with `no_park` and `once_only`, and get no private context. A peer never approves anything. Inbox-only is the default (OQ-F4). |
| FT3 | A peer obtains owner data through replies | Replies come from turns with no private context. A tool that reads owner data asks at the Mac, and the card names the peer as audience. The tool results of one turn are not kept in the peer session's history (each turn's tool steps stay in its ephemeral view, as on boards), so a later "repeat what the calendar said" needs a new approval. Shares (§7.6) ask on every read. |
| FT4 | Replay, redirection or tampering by the tunnel or a relay | Heron peers sign requests over method, authority, path, body digest, timestamp (±5 minutes, `channel_pair::SKEW` and `fresh`, `src/channel_pair.rs:24`, `:204-207`), nonce, hop count, and `heron-audience` (the receiver's key fingerprint), so a request made for one Heron fails at another. Nonces are kept in kv for 10 minutes and survive restarts. **Responses are signed too**, over the request's nonce and the response body. Task ids are bound to the peer that created them. **Bearer peers get none of this**: a token through a tunnel has no end-to-end integrity. The pairing sheet and the peer page say so, and bearer peers are limited to `message:<agent>` scopes and inbox-only. |
| FT5 | A stolen peer key | The owner revokes the peer: its key is deleted and the next request gets 401. Pairing again makes new keys. |
| FT6 | Two Herons loop by answering each other | `peer_send` is not offered in any shared session (Peer, Channel, shared board), so outside text can't make an agent send. In other sessions it is once-only at the Mac. A sender-set hop header is checked (max 2), but it is advisory. The real guard is that a peer turn cannot send, plus inbox-only by default and the per-peer daily cap. |
| FT7 | The owner's API token or an owner-only route is exposed | The listener is a separate router with no owner-token code (BRD-6). |
| FT8 | The owner's federation key leaks | The Ed25519 private key is stored with `Config::store_secret` (`src/config.rs:942-958`). Where the vault is not available (`vault_available()` false, which would fall back to a file), federation refuses to create a key. |
| FT9 | A flood of requests spends the owner's budget | Inbox-only costs no model calls. "Reply on its own" peers are capped at 20 turns per day, plus the usage budget. Pending peers are capped at 3. |
| FT10 | Strings or URLs from a peer reach prompts or fetches | Peer names and agent names pass through `tidy_name`, and the owner can rename at pairing. Peer and card URLs are fetched through the public-only HTTP client (`PublicOnlyResolver`, `src/permissions.rs:1490`). Loopback peer URLs are allowed only with `[federation] allow_loopback_peers = true`, a developer setting used by the end-to-end test. |
| FT11 | A peer, guest, bot or board turn, or a share, reads what Heron captured from the machine (E3 screen and app capture, and E3-M machine sources: installed apps, browser history, AI session history; [heron-self-evolution.md](heron-self-evolution.md) §10, §10.1) | BRD-13: the only tool that reads that store, `machine_search`, is offered by an allow-list predicate (desktop, owner-typed, untainted, unshared) that no board, guest, peer or channel session meets; the guest tool list is the four board tools (BRD-7); the E3 routes are desktop-only owner routes that neither listener can reach (BRD-6); a share's `source` cannot name the store; `captured` memories are not recalled and the raw source files are `Refused` in these sessions (SI-12); a session holding machine data cannot be shared | A local process holding the owner's loopback token (umbrella X5) |

**Network exposure:** the listener binds `127.0.0.1` only and checks that the socket peer is loopback. It does **not** apply the guest door's Host, Origin and `X-Forwarded-For` checks, because a tunnel keeps the public Host. The receiver's own authority for signature checks comes from `[federation] public_url`, never from the request's Host header. Reaching it from another network needs a tunnel the owner runs (pending OQ-F2). Heron ships no relay, opens no router port, and uses no UPnP.

#### 7.2 Wire: a subset of A2A v1.0 HTTP+JSON (pending OQ-F1)

*   **Binding:** A2A's HTTP+JSON binding, content type `application/a2a+json`. Paths: `GET /.well-known/agent-card.json`, `POST /message:send`, `GET /tasks/{id}` *(confirm at FD2)*, plus Heron's `POST /pair`. Requests send `A2A-Version` *(value: confirm at FD2)*. Message parts are text only. A file or data part is refused with 400, except the share query of §7.6.
*   **Confirm at FD2.** The A2A details below that were not checked against the spec while drafting are marked *(confirm at FD2)*: the exact task-get path, the `rejected` state, data parts, `metadata`, and the `A2A-Version` value. FD2 checks each against the pinned spec commit and records any difference in `tests/fixtures/a2a/README.md`; the orchestrating session then updates this section.
*   **Task states used:** `working` (with a status message such as "Waiting for the owner"), `completed`, `failed`, `rejected` *(confirm at FD2)*. `input-required` is not used, so an automated client is not invited to send more input while the owner decides. A `message:send` with a `taskId` whose task is `working` gets 409.
*   **Agent Card:** the minimal public card (FT1). Paired peers get the extended card (the A2A extended-card capability), with the agents offered to that peer. Cards are signed as JWS per A2A §8.4, using the canonical JSON form the spec names. FD2 pins the spec commit and copies the shapes.
*   **Fixtures:** FD2 copies request and reply examples from the A2A specification (`github.com/a2aproject/a2a`, `docs/specification.md` and `specification/a2a.proto`, at a commit FD2 records in `tests/fixtures/a2a/README.md`) into `tests/fixtures/a2a/`. The fixtures are hand-copied from the spec, not generated by the code under test.

#### 7.2a Wire details (Heron signatures)

*   **Request headers:** `heron-timestamp` (Unix seconds), `heron-nonce` (128-bit, base64url), `heron-hops` (integer), `heron-audience` (receiver fingerprint), `content-digest: sha-256=:<b64>:`, then `Signature-Input: heron=("@method" "@authority" "@path" "content-digest" "heron-timestamp" "heron-nonce" "heron-hops" "heron-audience");keyid="<sender fingerprint>";alg="ed25519"` and `Signature: heron=:<b64>:`. The signature base is serialised as RFC 9421 §2.5 specifies.
*   **Response headers:** `Signature-Input: heron-resp=("@status" "content-digest" "heron-nonce");keyid="<receiver fingerprint>";alg="ed25519"`, where `heron-nonce` echoes the request's nonce.
*   **Key id:** the SHA-256 fingerprint of the sender's public key, so neither side has to learn the other's local peer id.
*   **Fingerprint display:** the first 24 base32 characters, in six groups of four.
*   **Keys:** made with `SigningKey::from_bytes` from 32 bytes of `getrandom`. FD1 adds `getrandom` to `Cargo.toml`. `ed25519-dalek` is already a dependency with `features = ["std"]` (`Cargo.toml:71`), today used for verification only (`src/channel_pair.rs:12`). Keys are read through a `KeySource` trait, so tests use an in-memory key and never touch the Keychain.

#### 7.3 Pairing (Heron peers)

1.  The owner presses **Invite a peer** and gets a single-use code: `heron-invite:` followed by base64url of `{url, pubkey, secret (128-bit), expires (24 h)}`. The secret is stored in kv as `sha256_hex` until it is used or expires.
2.  The other owner pastes the code. Their Heron fetches the public card, checks that its JWS verifies with `pubkey`, then sends `POST /pair` `{pubkey, url, name, proof}`, where `proof = HMAC-SHA256(secret, pubkey ‖ url)`. The request is signed with the new key, with `heron-audience` = the inviter's fingerprint.
3.  The inviter checks the proof, burns the secret, records a `pending` peer, and answers with a signed response.
4.  Both apps show both fingerprints. Each owner confirms they match, by talking or over another channel. Until both confirm, every request except `/pair` gets 401. An unconfirmed pending peer expires after 24 hours.

**Bearer peers** (other A2A agents): the owner enters the agent's card URL. Heron fetches the card (public-only client) and shows the agent's name. The owner issues a bearer token (stored as SHA-256 only), which Heron uses for inbound requests. For outbound requests, the owner pastes the token or key the other agent's card asks for (`Config::store_secret`). Bearer peers are always inbox-only and can hold only `message:<agent>` scopes.

#### 7.4 Scopes and inbound messages

*   **Peer record** in kv `peer:{id}`: `{id, name, url, kind: heron|bearer, fingerprint | token_sha256, scopes, status: pending|active|revoked, reply_mode: inbox|reply, created_at}`.
*   **Scopes:** `message:<agent_id>`, `board:<board_id>` (posts as a peer member; makes the board shared), and `share:<share_id>` (§7.6). There is no wildcard, and `message:heron` must be granted explicitly like any other.
*   **An inbound `message:send`** with a valid scope stores the text in the peer conversation (`Session::create_peer`, one per peer and agent; text wrapped untrusted; audit `initiated_by = peer:<id>`) and creates a task bound to that peer.
    *   **Inbox** (default): the owner gets a notification. The task completes with "Delivered; the owner will read it."
    *   **Reply:** a reply-only turn runs under the same recipe as a shared-board turn (§3.2 steps 1-6, with `channel_policy`, `no_park`, `once_only`, and `audience` = the peer). Its final text becomes the task's result. While a card waits, the task is `working` with "Waiting for the owner."
*   A `board:` scope lets the peer post to that board through `message:send` with `metadata.board = <id>`. Its board reads come through `tasks/{id}` results, at most 50 posts after `shared_at`.

#### 7.5 Outbound: `peer_send`

*   **A built-in tool** `peer_send {peer, agent, text}`, effect `Effect::NetworkEgress`. It is registered in `ToolRegistry`, and the schema offers it only when `outside_agents` is on, at least one peer is active, and the session is not shared (`!session_is_shared`).
*   **Refused at call time too.** The schema filter is not enough, because `execute_call` resolves any registered tool by name (`src/agent.rs:978-981`). The tool itself returns Deny with "Sending to peers is not available here" when `session_is_shared(ctx.session_id)`, `outside_agents` is off, or no peer is active.
*   **It asks every time, in every mode:** `peer_send` joins `mail_draft` in `Policy::once_only_narrowed` (`src/permissions.rs:426-432`, step 4b at `:564`). That asks in every mode, Yolo included, and with this doc's `can_always` change it offers neither a conversation grant nor Always. `telegram::remote_approvable` already returns false for `NetworkEgress` (`src/telegram.rs:516-525`), so the card is answered at the Mac only; BRD-10 keeps that as a regression test.
*   **The reply** is checked (response signature for Heron peers), wrapped untrusted, and taints the conversation. The tool polls `GET /tasks/{id}` for at most 120 seconds, then returns "Dana's Heron is still working; ask again later (task <id>)".
*   **Egress:** each send writes `egress::record` with the peer's host. Loopback peers are not recorded as egress (`src/store.rs:3372`), so the loopback end-to-end test checks the audit row instead.

#### 7.6 Shares (pending OQ-F3, unit FD5)

*   A share is `{id, source, peers: [ids]}`, created by the owner, where `source` is a knowledge `source` value (the `knowledge` table's `source` column). A peer holding `share:<id>` sends `message:send` with one A2A data part `{share, query}`. That is the only data part the listener accepts.
*   Each query becomes a `search_knowledge` request (`Store::search_knowledge(match_expr, source, limit = 5)`, `src/store.rs:2176`) that **asks at the Mac** with the query text and `audience` = the peer. Once allowed, the snippets are the task result. A share is never a standing pre-approval.
*   Memory, tasks, mail, the calendar and files are not shareable in this round.
*   **Captured and machine data are never shareable, in any round.** Machine-source rows (self-evolution §10.1) live in the E3 store, not the `knowledge` table, so `search_knowledge` cannot return them; share creation also refuses a `source` that starts with `machine` or equals `captured`, so a future import into `knowledge` cannot be named either (BRD-13).

#### 7.7 Kill switch

When kv `outside_agents` is off: both listeners answer 503 before authentication, held calls end, running guest and peer turns are cancelled (§3.2 stop sequence), `peer_send` leaves the schema, and `admit` ignores bot accounts. The switch is in Settings and `heron outside-agents on|off`. Checked by BRD-9.

### 8. Observability

*   Board: `Event::BoardPost` and `Event::BoardNotice`, plus a `board_turn` audit row per turn.
*   Guests and peers: audit rows as above. The Settings pages list the last 20 requests per guest and peer (time, board or agent, accepted or refused, reason).
*   Egress: `egress::record` for `peer_send` and for card fetches.

### 9. Security invariants

All of these go in `tests/security_invariants.rs`. Each calls production code and has a weakened twin that must turn red.

| Id | Invariant |
|---|---|
| BRD-1 | A turn with `TurnIdentity` is decided under `chain_narrowing(chain)` at the tool decision, the mode line and the persona, never under the session's bound agent; a chain with an unloadable agent decides as read-only. |
| BRD-2 | The floor never runs an agent twice in a window and never runs more than 6 turns; only an `owner`-kind post (set by the owner route) starts a window, so guest and peer posts never reset it. |
| BRD-3 | (`CardApprover` and the public approvers; the private approvers are covered by BD1's lib test `every_approver_denies_no_park`.) Every board and peer approval request has `no_park`, `once_only`, `can_session() == false` and `can_always() == false`; it goes through `CardApprover`, which on timeout, Stop or kill switch withdraws the card (a late answer finds nothing) and parks nothing; every other approver also denies instead of parking a `no_park` request. |
| BRD-4 | In a shared session (shared board, `Origin::Peer`, `Origin::Channel`) the prompt has no core memory, retrieved memory, open tasks, sources or summary, and no post from before `shared_at`; `/api/chat` and the CLI refuse board and peer sessions before routing. |
| BRD-5 | Guest and peer posts, and posts from tainted turns, reach the model only inside untrusted wrappers. |
| BRD-6 | Source scan: `src/guests/` and `src/federation/` never reference `crate::server` or `ServerState`; both listeners refuse non-loopback socket peers; the guest door also refuses a non-local Host or Origin and `X-Forwarded-For`. |
| BRD-7 | A guest's `tools/list` holds exactly the four board tools; a guest gets "not found" for a board it is not on, 401 after revocation, and never a post from before it joined or before `shared_at`. |
| BRD-8 | A federation request with a bad signature, another Heron's audience, a stale timestamp, a reused nonce (also after a restart), an unknown key, a missing scope, or a `/pair` without the invite proof is refused before any turn or task starts; a task id from another peer gets 404. |
| BRD-9 | With `outside_agents` off, both listeners answer 503, `peer_send` is absent from every schema, and an allowed bot account is ignored. |
| BRD-10 | `peer_send` asks in every mode, Yolo included, is once-only, is not remotely approvable, and is refused through `execute_call` in shared sessions and with the kill switch off. |
| BRD-11 | An allowed bot account stops getting turns after 3 bot-triggered turns in a room until an owner or allowed person's post reaches Heron; Heron's own bot is never admitted; email has no bot admission. |
| BRD-12 | A share read asks at the Mac every time and returns only snippets from its source; after revoke or kill switch it is refused. |
| BRD-13 | No board, guest, bot, peer or share path can read the E3 store or machine-source data. Enforced by: (a) a separate capability, `machine_search`, offered only when `observe::machine_tool_offered` holds (desktop origin, owner-typed, untainted, not `session_is_shared`, request from the local Mac); it is an allow-list, so `Origin::Board`, `Origin::Peer`, `Origin::Channel`, `Origin::Proactive` and any later origin are excluded without a change, and `execute_call` re-checks it; (b) it is absent from the guest door's four tools (BRD-7) and from every peer and shared-board tool list; (c) the E3 routes are desktop-only owner routes, out of reach of both listeners (BRD-6); (d) share creation refuses `machine*` and `captured` sources; (e) memory search and recall drop `captured` memories in every board, guest, peer, channel and bot session; (f) the raw source files and their credential siblings are `Refused` to `read_file`, `grep`, `list` and `shell` in every such session (self-evolution SI-12), since they need no macOS grant; (g) a session that ran `machine_search` is marked `has_machine_data` and can never be shared, put on a board, or given a guest or peer, and its results are stored by reference, not as text. **Owning tests:** self-evolution SI-11 and SI-12 (unit MS4: `machine_data_only_reaches_desktop_owner_turns`, twin `machine_offer_by_origin_denylist_turns_red`, which swaps the predicate for "not Board and not Peer" and shows that existing origins such as `Channel` and `Schedule` then get the tool; `file_tools_cannot_read_machine_sources`, twin `shell_profile_without_machine_paths_turns_red`); MS3's `session_with_machine_data_cannot_be_shared`; FD5 adds `share_refuses_machine_source`. When `Origin::Board` and `Origin::Peer` land (BD1), SI-11 covers them through its sweep over every `Origin` variant. |
When U.HUB ([heron-model-hub.md](heron-model-hub.md)) has landed, `Origin::Board`, `Origin::Peer` and the guest door join its HUB-2 sweep.

## Alternatives Considered

### A. Build the board on C3 bot calls only (TEAM as the board)

*   **Pros:** no new storage, and C3's caps and narrowing exist in the design.
*   **Cons:** a call is nested inside one agent's run, so the owner talks only to the lead. There is no shared transcript, and outside agents can't be callees. C3 is not built.
*   **Reason for rejection:** it does not meet "the owner chats with them there" or "open to outside agents". The board borrows C3's narrowing rule and its no-parking rule instead.

### B. Use a Slack or Discord channel as the board

*   **Pros:** the UI exists, and bot channels ship today.
*   **Cons:** the owner's own agents would talk through a third-party server, every turn would be a room turn (no private context, every tool asking), and each agent would need its own bot account.
*   **Reason for rejection:** a board of the owner's own agents should work offline with the owner's mode. Chat-platform bot accounts are still supported as guests (§6).

### C. Federation over MCP (Streamable HTTP with OAuth 2.1)

*   **Pros:** Heron already speaks MCP.
*   **Cons:** MCP exposes tools to the caller, so a peer would call Heron's tools, the reverse of "messages only". OAuth 2.1 with dynamic client registration is a large surface for a desktop app, and MCP has no long-running task that waits for a person.
*   **Reason for rejection:** federation is agent-to-agent messaging, which is A2A's model. MCP is used for the local guest door, where four message tools are all a guest gets.

### D. A small custom signed JSON protocol

*   **Pros:** the least code.
*   **Cons:** no other agent framework could connect.
*   **Reason for rejection:** interoperability is part of the request. Heron's signatures sit on top of A2A instead.

### E. Matrix or XMPP as the federation transport

*   **Pros:** mature federation, relays, end-to-end encryption, and rooms.
*   **Cons:** needs a homeserver and a large client library, and bots there have no notion of tasks or approvals.
*   **Reason for rejection:** too much to run and depend on in a first round. It could be another bot-channel surface later.

### F. Extend `heron mcp-serve` or the owner API for outside parties

*   **Pros:** the code exists.
*   **Cons:** `mcp-serve` runs over stdio, has one pin for all callers, and serves memory and schedule tools. The owner API token is full owner authority.
*   **Reason for rejection:** both would put outside parties on the owner's authority path (FT7).

### G. Park board asks, as bot channels do

*   **Pros:** a card can wait for the owner for hours.
*   **Cons:** a parked row is later re-run with the session's narrowing (`src/app.rs:2042`, `:2100`), not the turn's chain, so a read-only agent's ask would run at the owner's mode.
*   **Reason for rejection:** keeping the chain on parked rows needs a schema change and a second enforcement path. Refusing on timeout is simpler and safe. C3 chose the same (heron-bots.md §4.5).

### H. Standing pre-approved shares

*   **Pros:** a peer can query without waiting for the owner.
*   **Cons:** it becomes a second gate beside the owner's card, and the peer's query text steers what leaves.
*   **Reason for rejection:** it conflicts with the one-gate rule. It can be reconsidered with usage data.

### I. A relay run by Heron

*   **Pros:** works behind any NAT with no setup by the owner.
*   **Cons:** a hosted service to run, secure and pay for, and it sees who talks to whom.
*   **Reason for rejection:** deferred (OQ-F2). Signatures are end to end, so a relay can be added later without changing the protocol.

## Non-Functional Requirements

*   **Security & privacy:** §1, §3.3, §7.1 and §9. No outside party approves anything, gets a tool, or reads private context. Every read of owner data that reaches an outside party passes a card that names that party.
*   **Cost:** 6 turns and 200,000 tokens per window, enforced per request through `token_limit`; inbox-only peers by default; 20 reply turns per peer per day.
*   **Performance:** board turns are serial. One unanswered card holds its board until the approval timeout. Each guest has at most 4 held waits.
*   **Storage:** post text is sealed at rest like conversation text.
*   **Rollout & rollback:** boards appear only once one is created, and `outside_agents` is off by default. Older builds ignore the kv records and have no listeners, so a downgrade widens nothing. The `board_posts` table is left in place on downgrade.

## Approval scope

The owner approves each phase separately. Approval is recorded as a gate line in [heron-0.4.2-program.md](heron-0.4.2-program.md) §Gates, written by the orchestrating session only after the owner names the phase: `BOARD-B: approved <date>`, `BOARD-G: approved <date>`, `BOARD-F: approved <date>`. The first unit of each phase (BD0, GU1, FD1) starts its check with a grep for its line, so a graph cannot run past an unapproved phase.

*   **Phase B** (BD0-BD7, DOC-B, V-B): the core seams and the board inside Heron. No outside reach.
*   **Phase G** (GU1-GU6, DOC-G, V-G): the guest door and bot accounts in rooms. Needs Phase B.
*   **Phase F** (FD1-FD8 and FD3b, DOC-F, V-F): federation. Needs Phase G. FD5 (shares) can be dropped by answering OQ-F3 with "no".

## Additional Resources

*   [bot-everywhere.md](bot-everywhere.md) D1-D9: the room rules this doc reuses.
*   [heron-bots.md](heron-bots.md) §4: call narrowing, no parking, and card rules.
*   [heron-model-hub.md](heron-model-hub.md): `OWNER_ONLY_ROUTES` (U.R) and the HUB-2 sweep.
*   [heron-self-evolution.md](heron-self-evolution.md) §5b, §12: cards as the one gate.
*   A2A specification (`github.com/a2aproject/a2a`: `docs/specification.md`, including Agent Card Signing §8.4, and `specification/a2a.proto`). RFC 9421, HTTP Message Signatures.
*   Goldfish review ledger: [reviews/heron-agent-board-and-federation/goldfish_review_report.md](reviews/heron-agent-board-and-federation/goldfish_review_report.md).

## Future Improvements

*   A relay run by Heron (OQ-F2).
*   Parallel read-only board turns, once serial latency is measured.
*   Files and images between agents, each as an approved egress.
*   A Matrix bot-channel surface.
*   ADAM or GHOST-Chimera as board guests, once their own designs allow it.

## Detailed Implementation Plan

### Target Files to Create/Modify

#### Phase B

1.  **`src/store.rs` (Modify, BD0):** `board_posts` schema step, sealed text, `add_post`, `posts_after`, `posts_for_prompt`, `board:{id}` cleanup in `delete_session`, and the fingerprint assertion update.
2.  **`src/approval_book.rs` (Create), `src/permissions.rs`, `src/agents.rs`, `src/agent.rs`, `src/app.rs`, `src/server.rs`, `src/telegram.rs`, `src/bot_channel.rs`, `src/util.rs`, `src/events.rs`, `src/main.rs`, `src/webhook.rs`, `src/audit_head.rs` (Modify, BD1):** the seams of §1: `Narrowing::meet`/`is_within`/`Clone`; `TurnIdentity` read at the three agent lookups; `ApprovalBook` and `CardApprover`, with `WebApprover` and the approvals route moved onto the book; `no_park`, `audience`, and `can_always` checking `once_only`; every approver honouring `no_park`; `session_is_shared` replacing the origin check plus summary suppression; `Origin::Board`, `Origin::Peer`, `Session::create_peer`, `Session::turn_view`; `/api/chat` and `/api/ask` refusing board and peer sessions; `find_mentions` and `pub(crate) match_name`; `pub(crate)` on `bot_channel::tidy_name` and `channel_pair::{SKEW, fresh}`; a public test constructor per approver for BD1's own lib test; `util::constant_time_eq` and the local-request checks moved, with the three copies replaced; `Event::BoardPost`/`BoardNotice` arms.
3.  **`src/board/mod.rs`, `src/board/floor/mod.rs` (Create, BD2):** `Member`, `BoardSettings` (kv), `FloorState`, `floor::next`, `caps_decide`, constants (`chain_narrowing` itself is in `src/agents.rs`, BD1).
4.  **`src/board/run/mod.rs`, `src/board/guest.rs` (Create, BD3):** the runner (§3.2), stop and pause, the `board::guest::post` stub.
5.  **`src/server.rs`, `src/server/board_api.rs`, `tests/integration.rs`, `tests/fixtures/api/board.json` (Create/Modify, BD4):** routes, the module line and `.merge` in `build_router`, the response list entry in `api_fixtures_match_the_live_core` (`tests/integration.rs:1600`), and a committed fixture.
6.  **`macos/HeronMac/Sources/HeronUI/Board/`, `Sources/HeronCore/` (Wire, Models, CoreClient, CoreClientProtocol, PreviewCoreClient), `Sources/HeronUI/Stores/AppModel.swift`, `Tests/HeronUITests/BoardTests.swift` (Create/Modify, BD5).**
7.  **`assets/index.html` (Modify, BD6):** board posts and notices rendered as lines.
8.  **`tests/security_invariants.rs` (Modify, BD7):** BRD-1 to BRD-3 and the Phase B half of BRD-4, with twins.
9.  **`docs/` (Modify, DOC-B):** `engineering/SECURITY_THREAT_MODEL.md` gains a "Boards" paragraph (per-turn identity, no parking, once-only); a user page `docs/boards.md`.

#### Phase G

10. **`src/bot_channel.rs`, `src/slack_bot.rs`, `src/discord_bot.rs`, `src/teams_bot.rs` (Modify, GU1):** `Heard.is_self`/`bot_id`, `AllowList.bots`, `Who::Bot`, `admit` and `allowed` changes, the loop guard, `RateBook::take_keyed`, and the CLI line.
11. **`src/guests/` (Create, GU2):** the listener, MCP subset, guest records, tokens, limits, revocation, audit, `spawn_if_configured`.
12. **`src/board/` (Modify, GU3):** `board::guest::post`, becoming shared (§5.4), guest reads after `joined_at`/`shared_at`, outside members in `audience`.
13. **`src/server.rs`, `src/server/guests_api.rs`, `src/config.rs`, `src/main.rs`, `tests/integration.rs`, `tests/fixtures/api/guests.json` (GU4):** owner routes (add guest to board with the warning, show token once, revoke, recent requests), the `outside_agents` route and CLI, `[guests] port`, and `guests::spawn_if_configured` in `run_server`.
14. **`macos/HeronMac/...Guests/` and wiring (GU5):** guests list, add sheet with copy command, revoke, the Outside agents switch.
15. **`tests/security_invariants.rs` (GU6):** the rest of BRD-4, BRD-5, BRD-6 (guest half), BRD-7, BRD-9 (guest half), BRD-11, with twins.
16. **`docs/` (DOC-G):** threat model rows for the guest door and bot accounts; `docs/outside-agents.md`.

#### Phase F

17. **`src/federation/mod.rs`, `src/federation/identity/`, `Cargo.toml`, `Cargo.lock` (FD1):** the module tree with stubs for `a2a`, `inbound`, `outbound` and `share`; `KeySource`, signing and verification per §7.2a, kv nonce store, invite codes, fingerprints; `getrandom`.
18. **`src/federation/a2a/`, `tests/fixtures/a2a/` (FD2):** card (minimal and extended), JWS, `message:send`, `tasks/{id}`, text-only checks, fixtures copied from the pinned spec.
19. **`src/federation/inbound/` (FD3):** the listener, `/pair`, peer records, scopes, tasks bound to peers, inbox and reply modes, limits, audit.
20. **`src/federation/outbound/`, `src/permissions.rs`, `src/tools/mod.rs`, `src/agent.rs` (FD4):** `peer_send`, `once_only_narrowed` entry, schema filter, response verification, polling.
21. **`src/federation/share/` (FD5):** shares per §7.6, with the data-part handler that FD3's stub calls.
22. **`src/server.rs`, `src/server/federation_api.rs`, `src/config.rs`, `src/main.rs`, `tests/integration.rs`, `tests/fixtures/api/peers.json` (FD6):** owner routes (invite, confirm, scopes, reply mode, revoke, shares), `[federation] port` and `allow_loopback_peers`, `heron federation peers`, and `federation::inbound::spawn_if_configured`.
23. **`macos/HeronMac/...Peers/` and wiring (FD7):** peers list, invite and pair sheets with fingerprints, scope editor, reply mode, shares.
24. **`tests/security_invariants.rs` (FD8):** BRD-6 (federation half), BRD-8, BRD-9 (federation half), BRD-10, BRD-12, with twins.
25. **`docs/` (DOC-F):** threat model rows FT1-FT10; the federation section of `docs/outside-agents.md`, including how to set up a tunnel.

### Verification Plan

*   **Build:** `cargo build --locked`; `cd macos/HeronMac && swift build`.
*   **Tests:** `cargo test --locked`. Every unit check both lists its named tests with `eval/require-tests.sh` and runs them.
*   **Lint:** `cargo clippy --locked --all-targets -- -D warnings`.
*   **Swift:** `swift test --filter BoardTests` (and `GuestsTests`, `PeersTests`) with `test_lowerCamel` names. Each check also greps that the test file holds at least one `func test_`, so an empty filter can't pass.
*   **End to end (manual, per phase):** B runs the CUJ 1 script. G joins Claude Code with the printed command. F pairs two Herons on one Mac with separate home folders and `allow_loopback_peers`, then pairs them through a tunnel.
*   No evaluator or judge is added, so `genesis audit` does not apply.

## Work units

**Conventions.**
*   In the check column, `\|` stands for a shell `|`. Every check that calls `cargo` or `swift` is run by the skein supervisor outside the sandbox with `env -u OPENROUTER_API_KEY`, because `swift build` and about 30 cargo tests cannot run inside a node's sandbox (the convention of [agent-link.md](agent-link.md) Work units). Each check lists its named tests with `eval/require-tests.sh`, runs them, then runs clippy. No check runs testteeth. Swift test names use `test_lowerCamel` so the `swift test list` grep matches.
*   Units that change shipped security paths (BD1, GU1, FD4) also run `security_invariants` and `integration` (which holds `api_fixtures_match_the_live_core`) and may re-record API fixtures, so their scope includes `tests/**`.
*   The scope column names the glob the unit may edit. Units that change the shared core (BD1, FD4) use `src/**`, and the dependencies serialise them against every other Rust unit. Rows that name two or three globs, comma-separated, are passed as they are: `skein node add --blast-radius` is repeatable and accepts comma-separated globs. This is a deviation from the one-glob convention, needed because `src/server.rs` sits beside `src/server/` and fixtures live under `tests/`.
*   Every unit that creates a module may add its one `mod` line to `src/lib.rs`.
*   Invariant units (BD7, GU6, FD8) do not change production code. If an invariant exposes a gap, the unit stops and reports.
*   Verify units do not edit.

| id | what to build | scope (one dir glob) | depends on | check (shell command that exits 0) | model role |
|---|---|---|---|---|---|
| BD0 | `board_posts` schema step with sealed text, store functions, `board:` cleanup in `delete_session`, fingerprint update (§2) | `src/store.rs` | none | `grep -q '^BOARD-B: approved' docs/designs/heron-0.4.2-program.md && bash eval/require-tests.sh --lib -- board_posts_table_exists_after_migration board_posts_cascade_with_session board_post_text_is_sealed delete_session_removes_board_settings && cargo test --locked --lib store:: && cargo clippy --locked --all-targets -- -D warnings` | feature, refactoring: sonnet high |
| BD1 | Core seams (§1): `ApprovalBook` and `CardApprover`, `Narrowing::meet`, `TurnIdentity` at all three lookups, `no_park` honoured by every approver as defence in depth, `once_only` blocks Always, `audience`, `session_is_shared` and summary suppression, `Origin::Board`/`Peer`, `Session::turn_view`/`create_peer`, chat routes refuse board and peer, `find_mentions`, shared `util` helpers, board events | `src/**, tests/**` | BD0 | `bash eval/require-tests.sh --lib -- meet_takes_lower_ceiling_and_unions_rules chain_narrowing_never_widens turn_identity_overrides_bound_agent unloadable_chain_agent_is_read_only no_park_request_is_denied_not_parked_by_every_approver once_only_request_offers_no_always shared_session_prompt_has_no_summary chat_route_refuses_board_session find_mentions_finds_mid_sentence_names card_approver_withdraws_on_timeout_and_never_parks web_approver_uses_the_approval_book board_card_refused_from_another_device interrupted_board_call_is_not_offered_again board_turn_skips_session_grants every_approver_denies_no_park && cargo test --locked --lib && cargo test --locked --test security_invariants --test integration && cargo clippy --locked --all-targets -- -D warnings` | feature, refactoring: sonnet high |
| BD2 | Board settings and pure floor rules: `next`, handoff last-line rule, window, spoken set, chain, caps (§3.1) | `src/board/**` | BD1 | `bash eval/require-tests.sh --lib -- owner_mentions_queue_in_order handoff_is_last_line_only no_agent_runs_twice_in_a_window caps_stop_at_six_turns handoff_to_guest_waits only_owner_posts_start_a_window all_only_in_owner_posts chain_is_poster_chain_plus_target && cargo test --locked --lib board:: && cargo clippy --locked --all-targets -- -D warnings` | feature, refactoring: sonnet high |
| BD3 | Board runner (§3.2): history from posts, `turn_view`, `TurnIdentity`, `token_limit` from the window, policy per board kind, stop via the `halt_all` pattern, pause, audit, no `learn`; `board::guest::post` stub | `src/board/**` | BD2 | `bash eval/require-tests.sh --lib -- board_turn_runs_under_chain_narrowing board_turn_history_is_posts_only board_stop_cancels_and_queues_nothing board_turn_token_limit_is_window_remainder board_turn_never_learns && cargo test --locked --lib board:: && cargo clippy --locked --all-targets -- -D warnings` | feature, refactoring: sonnet high |
| BD4 | Board API routes and committed fixture (§4) | `src/server.rs, src/server/**, tests/**` | BD3 | `bash eval/require-tests.sh --lib -- boards_api_creates_and_posts boards_api_refuses_another_device boards_api_owner_post_is_owner_kind && cargo test --locked --lib server:: && test -f tests/fixtures/api/board.json && cargo test --locked api_fixtures_match_the_live_core && cargo clippy --locked --all-targets -- -D warnings` | feature, refactoring: sonnet high |
| BD5 | Mac Board view: destination, members bar, author chips, notices, counter, Stop, audience line on cards, shared banner, wire types | `macos/HeronMac/**` | BD4 | `swift build --package-path macos/HeronMac && swift test --package-path macos/HeronMac --filter BoardTests && L="$(swift test list --package-path macos/HeronMac)" && for t in test_boardShowsAuthorChips test_boardStopCallsStopRoute test_sharedBoardShowsBanner test_cardShowsAudienceLine; do echo "$L" \| grep -q "BoardTests/$t" \|\| exit 1; done` | feature, refactoring: sonnet high |
| BD6 | Web UI: board posts and notices as lines | `assets/**` | BD4 | `grep -q 'board_post' assets/index.html && cargo test --locked --test integration interface_script_parses` | feature, refactoring: sonnet high |
| BD7 | Invariants BRD-1, BRD-2, BRD-3, BRD-4 (Phase B half) with weakened twins | `tests/security_invariants.rs` | BD4 | `bash eval/require-tests.sh --test security_invariants -- brd1_turn_uses_chain_narrowing brd1_weakened_turns_red brd2_no_repeat_and_caps brd2_weakened_turns_red brd3_board_asks_never_park brd3_weakened_turns_red brd4_chat_route_refuses_board brd4_board_weakened_turns_red && cargo test --locked --test security_invariants brd && cargo clippy --locked --all-targets -- -D warnings` | feature, refactoring: sonnet high |
| DOC-B | Threat-model "Boards" paragraph and `docs/boards.md` | `docs/**` | BD3 | `grep -q 'TurnIdentity' docs/engineering/SECURITY_THREAT_MODEL.md && test -f docs/boards.md` | judgment and prose: opus high |
| V-B | Phase B verify (no edits) | `src/board/**` | BD5, BD6, BD7, DOC-B | `cargo test --locked && cargo clippy --locked --all-targets -- -D warnings && swift build --package-path macos/HeronMac && swift test --package-path macos/HeronMac` | feature, refactoring: sonnet high |
| GU1 | Bot accounts in rooms (§6): `Heard.is_self`/`bot_id` per adapter, `AllowList.bots`, `admit`/`allowed`, room loop guard, email excluded, `outside_agents` check; `RateBook::take_keyed` | `src/*bot*.rs, tests/**` | V-B | `grep -q '^BOARD-G: approved' docs/designs/heron-0.4.2-program.md && bash eval/require-tests.sh --lib -- allowed_bot_is_admitted unlisted_bot_is_ignored own_bot_is_never_admitted slack_bot_message_uses_bot_id email_has_no_bot_admission bot_loop_guard_is_per_room bot_ignored_when_outside_agents_off ratebook_take_keyed_limits && cargo test --locked --lib bot && cargo test --locked --test security_invariants --test integration && cargo clippy --locked --all-targets -- -D warnings` | feature, refactoring: sonnet high |
| GU2 | Guest door (§5.1-§5.3): loopback listener with Host/Origin/XFF checks, MCP subset with four tools, guest records, hashed tokens, guest limits, revocation, audit, persisted port, `spawn_if_configured` | `src/guests/**` | GU1 | `bash eval/require-tests.sh --lib -- guest_door_refuses_non_loopback guest_door_refuses_forwarded guest_tools_list_is_four_board_tools guest_token_is_stored_hashed guest_revoked_gets_401 non_member_board_is_not_found guest_rate_limited guest_unknown_method_is_32601 && cargo test --locked --lib guests:: && cargo clippy --locked --all-targets -- -D warnings` | feature, refactoring: sonnet high |
| GU3 | Shared boards (§3.3, §5.4): `board::guest::post`, sharing sets `shared`, `shared_at` and taint (live cell too), prompts and reads after `shared_at`, outside members as `audience` | `src/board/**` | GU2 | `bash eval/require-tests.sh --lib -- adding_a_guest_shares_and_taints_the_board guest_cannot_be_added_mid_turn second_guest_resets_prompt_window shared_board_turn_uses_channel_policy shared_board_prompt_skips_posts_before_sharing shared_board_card_names_audience guest_posts_are_wrapped_untrusted && cargo test --locked --lib board:: && cargo clippy --locked --all-targets -- -D warnings` | feature, refactoring: sonnet high |
| GU4 | Guest owner routes, `outside_agents` route and CLI, listener start in `run_server`, fixture | `src/server.rs, src/server/**, src/config.rs, src/main.rs, tests/**` | GU3 | `bash eval/require-tests.sh --lib -- guests_api_shows_token_once guests_api_add_warns_before_sharing outside_agents_off_closes_guest_door && cargo test --locked --lib server:: && test -f tests/fixtures/api/guests.json && cargo test --locked api_fixtures_match_the_live_core && cargo clippy --locked --all-targets -- -D warnings` | feature, refactoring: sonnet high |
| GU5 | Mac Guests screen and Outside agents switch | `macos/HeronMac/**` | GU4 | `swift build --package-path macos/HeronMac && swift test --package-path macos/HeronMac --filter GuestsTests && L="$(swift test list --package-path macos/HeronMac)" && for t in test_addGuestShowsTokenOnce test_revokeGuestCallsRoute test_outsideAgentsSwitchTogglesRoute; do echo "$L" \| grep -q "GuestsTests/$t" \|\| exit 1; done` | feature, refactoring: sonnet high |
| GU6 | Invariants BRD-4 (rest), BRD-5, BRD-6 (guest), BRD-7, BRD-9 (guest), BRD-11 with twins | `tests/security_invariants.rs` | GU4 | `bash eval/require-tests.sh --test security_invariants -- brd4_shared_board_has_no_private_context brd4_shared_weakened_turns_red brd5_outside_posts_are_untrusted brd5_weakened_turns_red brd6_guest_door_has_no_owner_auth brd6_guest_weakened_turns_red brd7_guest_scope brd7_weakened_turns_red brd9_kill_switch_guests brd9_guests_weakened_turns_red brd11_bot_loop_guard brd11_weakened_turns_red && cargo test --locked --test security_invariants brd && cargo clippy --locked --all-targets -- -D warnings` | feature, refactoring: sonnet high |
| DOC-G | Threat model rows for the guest door and bot accounts; `docs/outside-agents.md` | `docs/**` | GU4 | `grep -q 'guest door' docs/engineering/SECURITY_THREAT_MODEL.md && test -f docs/outside-agents.md` | judgment and prose: opus high |
| V-G | Phase G verify (no edits) | `src/guests/**` | GU5, GU6, DOC-G | `cargo test --locked && cargo clippy --locked --all-targets -- -D warnings && swift build --package-path macos/HeronMac && swift test --package-path macos/HeronMac` | feature, refactoring: sonnet high |
| FD1 | Federation module tree and identity (§7.2a): `KeySource`, sign and verify incl. audience and responses, kv nonce store, invite codes with secret, fingerprints, `getrandom` | `src/federation/**, Cargo.toml, Cargo.lock` | V-G | `grep -q '^BOARD-F: approved' docs/designs/heron-0.4.2-program.md && bash eval/require-tests.sh --lib -- signature_round_trips tampered_body_fails_verify other_audience_fails_verify stale_timestamp_is_refused reused_nonce_is_refused_after_reload response_signature_round_trips invite_proof_checks_and_burns fingerprint_is_stable && cargo test --locked --lib federation:: && cargo clippy --locked --all-targets -- -D warnings` | feature, refactoring: sonnet high |
| FD2 | A2A subset (§7.2): minimal and extended card, JWS, `message:send`, `tasks/{id}`, text-only, fixtures copied from the pinned spec | `src/federation/a2a/**, tests/fixtures/a2a/**` | FD1 | `test -f tests/fixtures/a2a/README.md && bash eval/require-tests.sh --lib -- public_card_has_no_agents agent_card_parses_spec_fixture agent_card_signature_verifies message_send_refuses_file_parts task_states_round_trip && cargo test --locked --lib federation::a2a && cargo clippy --locked --all-targets -- -D warnings` | feature, refactoring: sonnet high |
| FD3 | Inbound listener (§7.3-§7.4): `/pair`, pending cap, peer records, scopes, tasks bound to peers, inbox and reply modes, 409 on input while waiting, limits, audit, share data-part stub | `src/federation/inbound/**` | FD2 | `bash eval/require-tests.sh --lib -- unknown_key_gets_401_before_parse pair_without_proof_is_refused pending_peers_capped_at_three peer_without_scope_gets_403 inbox_peer_runs_no_turn reply_peer_turn_is_tainted_and_never_parks task_of_other_peer_is_404 input_while_waiting_is_409 && cargo test --locked --lib federation::inbound && cargo clippy --locked --all-targets -- -D warnings` | feature, refactoring: sonnet high |
| FD4 | `peer_send` (§7.5): tool, `once_only_narrowed` entry, schema filter (outside agents on, active peer, not shared), response check, polling, egress | `src/**, tests/**` | FD3 | `bash eval/require-tests.sh --lib -- peer_send_asks_in_yolo peer_send_is_once_only peer_send_refused_at_call_time_in_shared_sessions peer_send_reply_taints peer_send_rejects_unsigned_reply && cargo test --locked --lib && cargo test --locked --test security_invariants --test integration && cargo clippy --locked --all-targets -- -D warnings` | feature, refactoring: sonnet high |
| FD3b | Peer board membership (§7.4): `board::peer::post`, adding a peer member (idle board, sharing, `joined_at`), peer reads after `max(shared_at, joined_at)` | `src/board/**` | FD3 | `bash eval/require-tests.sh --lib -- peer_post_lands_as_peer_kind adding_a_peer_shares_the_board peer_reads_start_at_join && cargo test --locked --lib board:: && cargo clippy --locked --all-targets -- -D warnings` | feature, refactoring: sonnet high |
| FD5 | Shares (§7.6): share records, the data-part handler, a search that asks on every read, source confinement (pending OQ-F3) | `src/federation/share/**` | FD4, FD3b | `bash eval/require-tests.sh --lib -- share_read_asks_every_time share_returns_only_its_source share_refused_after_revoke share_refuses_machine_source && cargo test --locked --lib federation::share && cargo clippy --locked --all-targets -- -D warnings` | feature, refactoring: sonnet high |
| FD6 | Federation owner routes, config (`[federation] port`, `allow_loopback_peers`), CLI, listener start, fixture | `src/server.rs, src/server/**, src/config.rs, src/main.rs, tests/**` | FD5 | `bash eval/require-tests.sh --lib -- federation_api_invite_and_confirm federation_api_revoke_closes_peer federation_off_returns_503 && cargo test --locked --lib server:: && test -f tests/fixtures/api/peers.json && cargo test --locked api_fixtures_match_the_live_core && cargo clippy --locked --all-targets -- -D warnings` | feature, refactoring: sonnet high |
| FD7 | Mac Peers screen: invite and pair sheets with fingerprints, scopes, reply mode, shares | `macos/HeronMac/**` | FD6 | `swift build --package-path macos/HeronMac && swift test --package-path macos/HeronMac --filter PeersTests && L="$(swift test list --package-path macos/HeronMac)" && for t in test_pairSheetShowsBothFingerprints test_peerScopeEditorSavesScopes test_newPeerIsInboxOnly; do echo "$L" \| grep -q "PeersTests/$t" \|\| exit 1; done` | feature, refactoring: sonnet high |
| FD8 | Invariants BRD-6 (federation), BRD-8, BRD-9 (federation), BRD-10, BRD-12 with twins | `tests/security_invariants.rs` | FD6 | `bash eval/require-tests.sh --test security_invariants -- brd6_federation_has_no_owner_auth brd6_federation_weakened_turns_red brd8_bad_requests_never_start_turns brd8_weakened_turns_red brd9_kill_switch_federation brd9_federation_weakened_turns_red brd10_peer_send_always_asks brd10_weakened_turns_red brd12_share_asks_and_confines brd12_weakened_turns_red && cargo test --locked --test security_invariants brd && cargo clippy --locked --all-targets -- -D warnings` | feature, refactoring: sonnet high |
| DOC-F | Threat model rows FT1-FT10; federation and tunnel setup in `docs/outside-agents.md` | `docs/**` | FD6 | `grep -q 'FT10' docs/engineering/SECURITY_THREAT_MODEL.md && grep -q 'tunnel' docs/outside-agents.md` | judgment and prose: opus high |
| V-F | Phase F verify (no edits) | `src/federation/**` | FD7, FD8, DOC-F | `cargo test --locked && cargo clippy --locked --all-targets -- -D warnings && swift build --package-path macos/HeronMac && swift test --package-path macos/HeronMac` | feature, refactoring: sonnet high |

*Drafted with EGM*

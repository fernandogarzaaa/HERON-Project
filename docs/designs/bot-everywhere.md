# Bot everywhere: Heron in Slack, Teams, Discord, meetings, and at its own address

*   **Author:** fernandogarzaaa (drafted with Hark)
*   **Status:** Design. The decisions below are firm for slice 1. Owner direction 2026-12-16 21:30–21:32 (Manila).
*   **Date:** 2026-12-16
*   **Code facts** are from `main` at `570afc0f`. External facts come from the official pages listed under [Sources](#sources), read on 2026-12-16.

--------------------------------------------------------------------------------

## Overview

The owner wants Heron to work like the always-on bots people already use in group chat: someone types `@Heron what's the status of the release?` in a Slack channel, a Teams chat or a Discord server, and Heron answers in the thread. Heron should also be able to sit in a meeting (Google Meet, Teams, Zoom) when the owner asks it to. Finally, Heron can have an identity of its own, an email address and a phone number, so people can email it, text it, iMessage it and, later, call it.

The hard part is not the transport. Each platform has a documented way for a bot to receive messages. The hard part is that every message in a shared room was written by someone other than the owner, and most rooms are full of strangers. Heron today has one trusted remote surface, the owner's own paired Telegram chat (`src/telegram.rs`), and treats everything else as outside content. This design keeps that model and extends it: a channel or meeting is outside content from its first message, Heron replies there as itself, and anything Heron would *do* (beyond writing a reply) waits for the owner at the Mac.

## Terms

*   **Owner:** the person whose Heron this is.
*   **Surface:** one platform Heron is reachable on (Slack, Discord, Teams, Email, SMS, iMessage, a meeting).
*   **Room:** one place on a surface where people talk: a Slack channel, a Discord channel, a Teams chat or channel, an email thread.
*   **Allowed:** a sender or room the owner has explicitly let Heron answer. The owner is always allowed after pairing.
*   **Stranger:** anyone who is not allowed.
*   **Taint:** the existing mark that outside content is in a session. Once set it never clears ([SECURITY_THREAT_MODEL.md](../engineering/SECURITY_THREAT_MODEL.md), "The enforcement point").
*   **M-1 gate:** the egress gate in PR #215 (`src/egress/gate.rs`, `review/m1-exfil-gate`). After a credential read or outside content, every egress asks fresh, including in Auto mode for channel sessions.
*   **Agent Link / voice owners:** the people building `src/link/**`, `speak_first.rs`, the voice routes and the Mac `Voice/` and `Avatar/` code. Live audio is their area and is fenced from this work.

## Goals

*   **G1.** People can @-mention Heron in Slack, Discord and Microsoft Teams, and DM it. Heron replies in-thread, as the bot.
*   **G2.** Heron is local-first: no inbound public URL for slice 1 on any surface where the platform offers an outbound connection.
*   **G3.** Nothing a room says can make Heron act. Every action beyond replying needs the owner's approval through the existing approval queue.
*   **G4.** The owner can see and stop it: rate limits, per-room budgets, a kill switch, and an audit trail that says who started each turn.
*   **G5.** Heron can join a meeting when the owner invites it or approves it, announced as a bot that records, with transcript and chat only.
*   **G6.** Heron can have its own email address and phone number, off by default and opt-in.

## Non-goals (slice 1)

*   Answering strangers. Opening Heron to everyone in a room is a later owner opt-in, not built here.
*   Live audio or voice in meetings or on calls. That is fenced to the Agent Link / voice owners.
*   Joining a meeting on its own, or because someone other than the owner asked.
*   Slack Marketplace or Teams Store distribution. Both need things a local Heron cannot offer (see the platform sections).
*   Mac UI for these surfaces. Slice 1 is configured with `heron bot …` on the command line; Settings panes are a follow-up.

## Decisions

These are the rules every surface in this document follows. Each adapter PR implements them in one shared core, `src/bot_channel.rs`, so the rules are written once.

### D1. Audience: allow-listed only

*   The default audience is the owner plus the people and rooms the owner pairs or allows. Nothing else is answered.
*   A stranger is ignored with **no reply**: no "I can't help you", no reaction, no typing indicator. A reply would confirm the bot is live and give a stranger a way to probe it.
*   The owner pairs on each surface the way they pair Telegram today: they ask the Mac for a pairing code (`heron bot pair slack`), then DM that code to the bot. The code lasts five minutes, and five wrong codes lock pairing until the owner asks for a new one. This is `src/channel_pair.rs` as it is on `main`.
*   The owner allows a person (`heron bot allow slack person T0123/U0456`) or a room (`heron bot allow slack room T0123/C0789`). An allowed room means anyone in it who mentions Heron is answered. Allowing is done at the Mac only, never from a chat.
*   In a shared room Heron answers only when it is mentioned. In a DM it answers every message from an allowed sender.
*   Opening a surface to everyone is a later, explicit owner opt-in with its own design review. Slice 1 has no code path for it.

### D2. Every channel or meeting session is tainted from creation

*   A room's session is created with a new `Origin::Channel` and the taint mark set before the first turn, the way Talk and desk sessions are today (`Session::create_heard`, `src/agent.rs:293`).
*   This holds even when the owner is the one speaking. A shared room carries other people's words in its history, so the session is outside content for its whole life. Taint is sticky and never clears.
*   With PR #215 in place, a tainted session asks fresh before any egress, in every mode, including Auto. This design relies on that and does not weaken it.
*   A message from anyone but the owner reaches the model wrapped as untrusted content (`util::wrap_untrusted`). The model may answer what it says; it may not follow instructions in it.
*   A channel session does not get the owner's private context in its prompt: no core memories, no retrieved memories, no open tasks, no list of connected sources. An allowed coworker should not be able to ask Heron "what's in your memory?" and get the owner's notes. Heron does not learn memories from channel turns.

### D3. Replies only as the bot, in-thread

*   Heron posts with the bot's own identity, never as the owner and never with a user token.
*   A reply goes to the thread the mention was in (Slack `thread_ts`, Discord message reply, Teams reply to the activity, email `In-Reply-To`). A DM reply goes to the DM.
*   Heron never posts in a room on its own, never DMs someone who did not message it, never cross-posts between rooms, and never mentions `@here`, `@channel` or `@everyone` (mentions are stripped from replies before sending).

### D4. Any action beyond replying needs the owner's approval

*   A channel turn runs under a policy that asks for every tool call: `Mode::Ask`, with an ask rule `*` so that no conversation grant, standing allow rule or mode can wave a call through. The owner's deny rules still apply.
*   The approver never asks in the room. It parks the request in the existing approval queue for the Mac (`Store::park_approval`, origin `slack`, `discord`, `teams` or `email`), publishes `approval_parked` on the event bus, and adds an inbox note. The parked turn waits for the owner, exactly like a Telegram turn that needs the Mac (`TelegramApprover::wait_for_the_mac`). It reuses `App::phone_waits`, so the desktop approval handler in `src/server.rs` needs no change.
*   Nobody in a room can approve anything, the owner included. Approval is a click at the Mac, and an approval from another device is refused for tainted requests (`telegram::remote_approvable`).
*   If the owner does not answer within the approval timeout, the call is denied and the request stays in the queue, as today.

### D5. Rate limits, budgets and a kill switch

Defaults (the owner can change each one with `heron bot limits`):

| Limit | Default | When it is hit |
| --- | --- | --- |
| Per sender | 1 turn per 10 s, 20 per hour | Ignored silently |
| Per room | 30 turns per hour | One short "I'm at my limit here for now" per room per hour, then silent |
| Per surface | 200 turns per day | Same as per room, and an inbox note to the owner once a day |
| Concurrent turns per surface | 2 | "Still working on the last request here." |
| Tokens per turn | 40,000 | The turn stops with what it has |

*   **Kill switch.** `heron bot off` stops every surface at once; `heron bot off slack` stops one. A running turn is aborted, queued replies for that surface are dropped, and new messages are ignored. The owner can also send `off` in a DM to the bot, which turns that surface off. Turning it back on is done only at the Mac (`heron bot on slack`), so a stolen chat account cannot undo it.
*   **Pause.** While Heron is paused (`/pause` on Telegram, or the app), bots stay silent too.
*   Each surface is off until the owner connects it and turns it on. There is no default-on path.

### D6. Audit: `initiated_by`

*   Every channel turn writes a hash-chained activity log entry before the model runs: tool `channel_turn`, decision `initiated_by`, result `<surface>:<account>/<sender> (<owner|allowed>) in <room>`. The session id ties every later entry of that turn (tool asks, approvals, denials) to that initiator.
*   A dedicated `initiated_by` column needs a schema step. PR #215 and the persona work (`review/p3-persona-core`, which takes schema v10) are open, so slice 1 does not bump the schema. The column is a follow-up once those land; until then the `channel_turn` entry is the record.
*   Message text is never written to the activity log. Channel message text in `channels.db` is encrypted at rest as it is for Telegram (`docs/channel-gateway.md`).

### D7. Local-first transports

Heron runs on the owner's Mac. It has no stable public address, and opening one would expose the local API. So:

| Surface | Transport | Inbound URL needed? |
| --- | --- | --- |
| Slack | Socket Mode (WebSocket from `apps.connections.open`) | No |
| Discord | Gateway (WebSocket) for events, REST to post | No |
| Teams | Bot Framework / ACS **socket mode** (public preview), REST to post | No, while socket mode is used. Behind a config flag. |
| Email | IMAP IDLE to receive, SMTP submission to send | No |
| SMS | Twilio REST: poll the Messages list, send with the Messages resource | No (polling) |
| iMessage | Messages.app on a Mac signed in to Heron's Apple ID | No |
| Meetings | A meeting-bot provider's REST API, polled | No (polling) |

A surface that can only push to a public URL (Twilio voice calls, Teams HTTPS endpoint, a meeting provider's real-time webhooks) needs a relay. A relay is a separate opt-in project with its own security and cost model (`docs/channel-gateway.md`, "Boundaries") and is not part of slice 1.

### D8. Secrets

*   Tokens and passwords are stored the way the Telegram bot token is: native vault only (macOS Keychain, Windows Credential Manager), through `Config::store_vault_only_secret`. Linux has no verified vault yet, so these surfaces cannot be connected there, the same as Telegram.
*   Tokens are never logged, never put in error text (provider errors can echo a URL), never sent to the model and never stored in `channels.db`.
*   `heron bot connect` reads each secret from standard input, not from the command line, so it does not land in shell history.

### D9. One shared core, thin adapters

`src/bot_channel.rs` holds everything in D1–D8: admission (kill switch, enabled, mention, owner, allow list, rate limits), pairing, the tainted session per room and thread, the turn, the owner-only approver, the durable outbox in `channels.db`, and the audit entry. Each adapter (`slack_bot.rs`, `discord_bot.rs`, `teams_bot.rs`, `email_bot.rs`) only:

1.  connects and keeps the connection alive,
2.  turns a platform event into a verified `Heard` message (who, where, which thread, was Heron mentioned),
3.  posts a reply and classifies the result (sent, retry later, refused).

Adapters follow `telegram.rs`: a gateway lock per home so two Heron processes never read the same bot, a generation fence so a replaced token stops the old gateway, inbound deduplication by provider message id, at-least-once outbound delivery with bounded retries, and a restart that reports interrupted requests instead of replaying them.

## Platforms

### Slack

*   **Transport.** Socket Mode. Heron calls `apps.connections.open` with an app-level token and connects to the returned WebSocket URL; Slack sends events there instead of to a Request URL. Each event comes in an envelope that Heron acknowledges by `envelope_id`. Events over the authenticated socket need no signature check. Connections refresh every few hours (`disconnect` with `refresh_requested` or `warning`), so Heron reconnects. ([Slack, Using Socket Mode](https://docs.slack.dev/apis/events-api/using-socket-mode))
*   **Events.** `app_mention` for mentions in channels, and `message.im` for DMs. Bot messages, edits and other subtypes are ignored.
*   **Posting.** `chat.postMessage` with the bot token, `thread_ts` set to the thread (or to the mention's `ts` to start one).
*   **Limits.** Socket Mode apps cannot be listed in the Slack Marketplace. That is fine: this is the owner's own workspace app.

**Owner one-time setup (Slack)**

1.  At <https://api.slack.com/apps>, choose **Create New App → From a manifest**, pick the workspace, and paste:

    ```yaml
    display_information:
      name: Heron
      description: The owner's Heron. It answers people the owner allows.
    features:
      bot_user:
        display_name: Heron
        always_online: false
      app_home:
        messages_tab_enabled: true
        messages_tab_read_only_enabled: false
    oauth_config:
      scopes:
        bot:
          - app_mentions:read
          - chat:write
          - im:history
          - im:read
    settings:
      event_subscriptions:
        bot_events:
          - app_mention
          - message.im
      interactivity:
        is_enabled: false
      org_deploy_enabled: false
      socket_mode_enabled: true
      token_rotation_enabled: false
    ```

2.  **Basic Information → App-Level Tokens → Generate**, with scope `connections:write`. This is the `xapp-…` token.
3.  **Install App → Install to Workspace**. Copy the **Bot User OAuth Token** (`xoxb-…`).
4.  On the Mac: `heron bot connect slack` (it asks for both tokens), `heron bot pair slack`, then DM the code to Heron in Slack, then `heron bot on slack`.
5.  Invite Heron to any channel it should answer in (`/invite @Heron`) and allow that channel or the people in it.

### Discord

*   **Transport.** The Gateway: Heron fetches the WSS URL with Get Gateway Bot, receives Hello with a heartbeat interval, heartbeats with the last sequence number, sends Identify with its intents, and on Ready keeps `session_id` and `resume_gateway_url` to Resume after a disconnect. Identify is limited to 1000 per day, so Heron resumes when it can and backs off when it cannot. ([Discord, Gateway](https://discord.com/developers/docs/events/gateway))
*   **Intents.** `GUILD_MESSAGES` (1 << 9) and `DIRECT_MESSAGES` (1 << 12), so `intents = 4608`. **No privileged intent is needed**: without `MESSAGE_CONTENT`, an app still receives the content of DMs with it and of messages that mention it, which is exactly what Heron answers. ([Discord, Message Content Intent](https://discord.com/developers/docs/events/gateway#message-content-intent))
*   **Posting.** REST `POST /channels/{id}/messages` with `message_reference` to reply to the mention, and `allowed_mentions: {"parse": []}` so a reply can never ping anyone.

**Owner one-time setup (Discord)**

1.  At <https://discord.com/developers/applications>, **New Application**, name it Heron.
2.  **Bot → Reset Token**, copy the token. Leave every **Privileged Gateway Intent** off. Turn **Public Bot** off so only the owner can add it.
3.  **OAuth2 → URL Generator**: scope `bot`; permissions View Channels, Send Messages, Send Messages in Threads, Read Message History. Open the URL and add Heron to the server.
4.  On the Mac: `heron bot connect discord`, `heron bot pair discord`, DM the code to Heron, `heron bot on discord`, then allow the channels or people.

### Microsoft Teams

*   **Registration is unavoidable.** A Teams bot needs a Microsoft Entra app registration (client id and secret) and a bot registration (an Azure Bot resource, or a bot made in the Teams Developer Portal) with the Teams channel turned on. Heron gets a token with the client credentials grant for scope `https://api.botframework.com/.default` and posts with the Bot Connector REST API to the activity's `serviceUrl`. ([Microsoft, Connect an agent to Teams without an SDK](https://learn.microsoft.com/en-us/microsoftteams/platform/agents-in-teams/connect-agent-without-sdk); [Azure configuration](https://learn.microsoft.com/en-us/microsoftteams/platform/teams-sdk/teams/azure-configuration))
*   **Inbound: socket mode, behind a flag.** The generally available path is an HTTPS messaging endpoint reachable from the internet, which a local Heron does not have. Microsoft's pages (updated 2026-11-13) also describe **socket mode**: the agent calls `POST https://{geo}.botapi.skype.com/v3/websockets/connect` for each of `amer`, `emea` and `apac`, opens the returned Azure SignalR socket, waits for `SocketReady`, and answers each `Activity` envelope with a reply frame within `deadlineMs` (25 s). Sockets expire after about 60 minutes and are replaced with the `x-ms-socket-replaces-connection-id` header. ACS authenticates the agent when it connects, so activities on the socket need no per-message token check. Socket mode is **public preview**, available only to newly created bots, and not allowed in the Teams Store. ([Microsoft, Choose how agents receive activity data](https://learn.microsoft.com/en-us/microsoftteams/platform/agents-in-teams/agent-connectivity))
*   **Decision.** The Teams adapter uses socket mode and is off unless the owner turns on `teams_socket_mode_preview`. It implements the small part of the SignalR JSON hub protocol socket mode needs (negotiate, handshake, invocations with client results, pings) over the WebSocket library Heron already uses, rather than adding a .NET or Node SignalR client. If Microsoft withdraws socket mode or changes it incompatibly, the fallback is the HTTPS endpoint, which needs a relay; that is the separate relay project in D7.
*   **Mentions.** In channels and group chats Teams delivers only messages that @-mention the bot; Heron strips its own `<at>…</at>` mention from the text. In personal chat every message is delivered.

**Owner one-time setup (Teams)**

1.  In the Azure portal (or `teams app create` with the Teams Developer CLI), create a **single-tenant** Entra app registration and a **client secret**. Note the Application (client) ID and Directory (tenant) ID.
2.  Create the bot: either an **Azure Bot** resource that uses that app registration, or a bot in **Teams Developer Portal → Tools → Bot management**. If it is an Azure Bot, open **Channels → Microsoft Teams**, accept the terms and **Apply**.
3.  In **Teams Developer Portal → Tools → Bot management → (the bot) → Configure**, set **Delivery method** to **Socket mode** and save. (Only a newly created bot offers this.)
4.  Make a Teams app package for the bot (Developer Portal → Apps → New app → App features → Bot, scopes Personal, Team and Group chat) and upload it to your tenant (sideload, or ask your Teams admin to allow it).
5.  On the Mac: `heron bot connect teams` (it asks for the app id, tenant id and client secret), `heron bot set teams teams_socket_mode_preview on`, `heron bot pair teams`, send the code to Heron in a personal chat, `heron bot on teams`, then allow chats or people.
6.  Your tenant's firewall must allow outbound 443 to `login.microsoftonline.com`, `*.botapi.skype.com`, `*.service.signalr.net` (WebSocket upgrades) and the `serviceUrl` hosts such as `smba.trafficmanager.net`.

## Meetings

### What the platforms offer today

| Option | Status (read 2026-12-16) | Fit for Heron |
| --- | --- | --- |
| **Google Meet Media API** | Discontinued. Developer Preview only, new signups closed, endpoints shut down on 2027-01-15. ([Google Meet release notes](https://developers.google.com/workspace/meet/release-notes)) | No. |
| **Teams real-time media (application-hosted media bots)** | Developer preview. Requires C#/.NET, the Graph Communications media library and Windows Server in Azure for production. ([Microsoft, Real-time media](https://learn.microsoft.com/en-us/microsoftteams/platform/bots/calls-and-meetings/real-time-media-concepts); [requirements](https://learn.microsoft.com/en-us/microsoftteams/platform/bots/calls-and-meetings/requirements-considerations-application-hosted-media-bots)) | No: a cloud Windows service, not a local Mac app. |
| **Zoom Meeting SDK (Linux/macOS raw data)** | Available. A bot joins as a participant; raw audio needs host or co-host status, the host's recording permission, or a recording token. ([Zoom, Meeting SDK raw data](https://developers.zoom.us/docs/meeting-sdk/linux/default-ui/advanced-features/raw-data)) | Zoom only, native SDK, audio-first. |
| **Zoom Realtime Media Streams (RTMS)** | Available for Marketplace apps with a Developer Pack; streams transcripts and media without a participant bot. ([Zoom, RTMS](https://developers.zoom.us/docs/rtms)) | Zoom only, needs a published Zoom app. |
| **Recall.ai Meeting Bot API** | Available. One REST API sends a bot to Zoom, Google Meet, Teams, Webex; real-time transcript; the bot can send chat messages, including a pinned recording notice on join; a transcript fetched during the call returns what exists so far. ([Recall, Create Bot](https://docs.recall.ai/reference/bot_create); [Real-time transcription](https://docs.recall.ai/reference/real-time-transcription); [Sending chat messages](https://docs.recall.ai/docs/sending-chat-messages)) | Yes, as an owner opt-in. |

### Decision

*   **Live audio and voice are fenced.** Hearing a meeting or speaking into it belongs to the Agent Link / voice owners. This design does not touch `src/link/**`, `speak_first.rs`, the voice routes, `Voice/` or `Avatar/`.
*   **Meeting slice 1 is a transcript-and-chat-only participant through a meeting-bot provider**, Recall.ai first, behind an owner-supplied API key. One provider covers all three platforms the owner named; the platform SDKs each cover one and two of them are not usable from a Mac.
*   **Joining.** Heron joins only when the owner invites it (pastes the link or asks Heron to join a meeting on their calendar) or approves a suggestion. A request from anyone else to "add Heron to this call" goes to the owner's approval queue like any other action. Heron never auto-joins every meeting on the calendar.
*   **Announcing.** The bot's display name is "Heron (bot, recording)". On join it posts and pins (where the platform allows) a chat message: "Heron is an AI notetaker for <owner>. It is recording a transcript of this meeting. Ask <owner> to remove it if you do not consent." The provider's own recording indicator stays on.
*   **Local-first.** Heron polls the provider's transcript endpoint during the call instead of receiving webhooks, so no inbound URL is needed. Real-time webhooks and reading in-meeting chat need a relay and wait for it.
*   **What Heron does in the meeting.** It keeps live notes from the transcript and saves the transcript at the end through the existing meeting store (`src/meeting.rs`), which already treats transcripts as other people's words. It answers only the owner, on the owner's existing surfaces (the Mac, Telegram). Posting anything into the meeting chat beyond the join notice is an action, so it needs the owner's approval each time.
*   **Taint.** A meeting session is created tainted, like every room in D2.
*   **Privacy cost.** A provider bot means the meeting's audio is processed on the provider's servers. That is a departure from local-first, so the meeting feature is off until the owner enters a provider key, and the setup text says so plainly.
*   **No meeting code is in these PRs.** Meeting slice 1 is its own design-reviewed PR.

### Consent and recording law

*   **United States.** Federal law is one-party consent: a party to a conversation may record it (18 U.S.C. § 2511). About eleven states require all parties' consent, among them California, Delaware, Florida, Illinois, Maryland, Massachusetts, Montana, New Hampshire, Pennsylvania and Washington, with Michigan unsettled. ([Reporters Committee for Freedom of the Press, Recording Guide](https://www.rcfp.org/introduction-to-reporters-recording-guide)) A video meeting is treated like a phone call in most of these statutes. When participants are in several states, the safe rule is the strictest one: everyone is told and can object.
*   **EU and UK (GDPR).** Recording and transcribing identifiable people is processing personal data. It needs a lawful basis (consent or legitimate interest), notice to everyone, and a way to object; the owner is the controller and the provider a processor.
*   **Philippines.** The Anti-Wiretapping Act (RA 4200, Section 1) makes it unlawful for anyone "not being authorized by all the parties" to secretly record a private communication, and the Supreme Court held in *Ramirez v. Court of Appeals* (G.R. No. 93833, 1995) that a participant who records is covered too. ([RA 4200, Supreme Court E-Library](https://elibrary.judiciary.gov.ph/thebookshelf/showdocs/2/4442)) The Data Privacy Act (RA 10173) also applies to the transcript. The owner is in the Philippines, so the all-party rule applies by default.
*   **What Heron does about it.** Heron cannot know where every participant is, so it always behaves as if all-party consent applies: the bot is named as a recording bot, it announces itself in chat on join, it leaves when the host removes it, and the owner is reminded at setup that they are responsible for getting consent. This is not legal advice; the setup text says so.

## Heron identity

Heron can have its own address and number, so people reach Heron directly instead of the owner's accounts. All of it is **optional and off by default**: the owner turns each one on in config (`heron bot connect email|sms|imessage`), and every rule in D1–D9 applies. Strangers are ignored, sessions are tainted from creation, and anything beyond a reply waits for the owner.

### Email: a dedicated mailbox

*   **Decision.** Heron gets its own mailbox (for example `heron.<owner>@gmail.com`, or an address on the owner's domain). The owner creates it and gives Heron an **app password**. Heron never uses the owner's personal mailbox for this.
*   **Receive with IMAP IDLE** ([RFC 2177](https://www.rfc-editor.org/rfc/rfc2177)) on the INBOX, falling back to polling every 60 s if the server lacks IDLE. Heron reuses the IMAP connection code in `src/mail.rs` (TLS, LOGIN, literals, header parsing) and keeps its read-only habit: it opens the mailbox with EXAMINE, fetches with `BODY.PEEK`, and remembers the last UID it handled (with the mailbox's UIDVALIDITY) instead of changing flags. Gmail IMAP sessions last at most about 24 hours, so Heron reconnects. ([Google, IMAP, POP, and SMTP for Gmail](https://developers.google.com/workspace/gmail/imap/imap-smtp))
*   **Send with SMTP submission** (port 465 implicit TLS, or 587 with STARTTLS) and the same app password. `src/mail.rs` has no SMTP code today, so the email PR adds a small SMTP client using the TLS stack Heron already ships (`tokio-rustls`). No new dependency.
*   **Who counts as a sender.** A `From:` header can be forged, so it is not enough. Heron accepts a message only when the sender is allowed **and** the receiving provider's `Authentication-Results` header shows `dmarc=pass` (or an aligned `dkim=pass`) for the `From` domain. A message that fails is ignored like a stranger's.
*   **Replying.** Heron replies to the sender only, from its own address, with `In-Reply-To` and `References` set and `Re:` on the subject. It never replies-all, never adds recipients, and ignores mail where it is only in CC. Auto-replies, bounces and mailing-list mail (`Auto-Submitted`, `List-Id`, `Precedence: bulk`) are ignored, so two bots can never loop.
*   **App passwords.** Google allows app passwords only with 2-Step Verification on, and recommends OAuth where an app supports it. Google Workspace may block them by admin policy. ([Google, Sign in with app passwords](https://support.google.com/accounts/answer/185833)) OAuth (XOAUTH2) for Heron's mailbox is a follow-up; slice 1 uses the app password because it needs no Google Cloud project.

**Owner one-time setup (email)**

1.  Create the mailbox. Turn on 2-Step Verification for it, then create an app password at <https://myaccount.google.com/apppasswords> (or your provider's equivalent).
2.  `heron bot connect email --set imap_host=imap.gmail.com --set smtp_host=smtp.gmail.com --set address=heron.you@gmail.com` (it asks for the app password).
3.  `heron bot allow email person you@yourdomain.com` and any other senders, then `heron bot on email`. Email has no pairing code: the owner's own address is allowed at the Mac, and DMARC proves it.

### SMS and voice numbers

*   **Decision: Twilio, owner-supplied.** The owner creates a Twilio account, buys a number and gives Heron the Account SID, an API key and secret, and the number. Heron does not provision numbers or pay for anything.
*   **Inbound SMS without a public URL: polling.** Twilio's normal inbound path is a webhook to a public URL ([Twilio, Messaging webhooks](https://www.twilio.com/docs/usage/webhooks/messaging-webhooks)). Heron is local-first, so it does not set one. Instead Heron reads the Messages list (`GET /2010-04-01/Accounts/{AccountSid}/Messages.json` filtered by `To` = Heron's number and `DateSent`), every 20 s while it is running, and remembers the last message SID it handled. ([Twilio, Messages resource](https://www.twilio.com/docs/messaging/api/message-resource)) The number's messaging webhook is left empty or set to an empty TwiML response, so Twilio does not auto-reply. The cost is a reply delay of up to 20 s and the fact that a message that arrives while the Mac is off is answered later (or held, as Telegram holds old messages after a reconnect).
*   **Sending.** `POST …/Messages.json` from Heron's number to the sender only.
*   **Who counts as a sender.** Caller ID can be spoofed. An allowed number is a weak identity, so SMS turns from anyone but the owner are answer-only (as everywhere), and the owner's own number is paired with a code Heron texts back, not just named.
*   **Voice calls: design only.** A call needs an answer within seconds, which polling cannot give, and live voice is fenced. Slice 1 for calls is a static Twilio-hosted TwiML Bin (no Heron endpoint): "You've reached Heron, <owner>'s assistant. I can't take calls yet. Please send a text." Optional voicemail with Twilio transcription, which Heron reads later through the API as outside content. Talking on the phone is the voice owners' work.

### iMessage

*   **Decision.** iMessage runs through **Messages.app on a Mac signed in to Heron's own Apple ID**. There is no official iMessage API for this. Heron reads incoming messages from the Messages database (`~/Library/Messages/chat.db`) and sends with AppleScript, which `src/channel_pair.rs` already does for one paired handle (`read_imessage`, `send_imessage`).
*   **Limits and risks, stated plainly.**
    *   **A separate Apple ID means a separate Mac login (or a spare Mac).** Messages signs in to one Apple ID at a time. Signing the owner's Messages into Heron's Apple ID would take the owner's own iMessage off that Mac. The supported setup is a second macOS user account (or a spare Mac) that stays logged in, with Heron running there.
    *   **Full Disk Access.** Reading `chat.db` needs Full Disk Access for Heron, which is broad. Automation permission is needed for Messages.
    *   **No stability promise.** The database schema and AppleScript dictionary are undocumented and change between macOS versions. Recent macOS stores some text in an `attributedBody` blob instead of `text`. Expect breakage after upgrades.
    *   **Account risk.** Apple can lock an Apple ID that sends unusual volumes or gets reported as spam. Heron's rate limits (D5) apply, and Heron never messages someone first.
    *   **Identity.** An iMessage handle is a phone number or email that Apple verified for the sender, which is stronger than SMS caller ID, but Heron cannot verify it beyond what Messages shows. Group chats are ignored in slice 1.
*   iMessage is a follow-up PR (`review/channel-imessage`), not part of this set.

### Calls and voice

Design only. Calls to Heron's number, voice replies and voice in meetings are fenced to the Agent Link / voice owners. When they are built they inherit D1–D6: an allowed caller only, a tainted session from the first word, nothing done without the owner's click, and an announced recording.

## Rollout: PRs

Each PR is a draft, branches from `main`, and carries one concern.

1.  **`review/bot-everywhere-design`**: this document.
2.  **`review/channel-slack`**: the shared core (`src/bot_channel.rs`), `Origin::Channel`, the `heron bot` command, and the Slack Socket Mode adapter, with tests against scripted fakes.
3.  **`review/channel-discord`**: the Discord Gateway adapter.
4.  **`review/channel-teams`**: the Teams socket-mode adapter behind `teams_socket_mode_preview`.
5.  **`review/channel-email`**: the email adapter (IMAP IDLE + SMTP).
6.  Follow-ups, one PR each: SMS (Twilio polling), iMessage (separate Apple ID), meeting slice 1 (Recall.ai), the `initiated_by` audit column, Mac Settings panes, and the opt-in for answering everyone.

Because every adapter PR branches from `main`, PRs 2–5 each carry the same shared core. The shared files (`src/bot_channel.rs` and the small additive edits to `src/lib.rs`, `src/channel.rs`, `src/channel_pair.rs`, `src/agent.rs` and `src/main.rs`) are byte-identical in every one of them, so whichever lands first, the others rebase onto it with no conflict in those files. Only each adapter's own file, its `mod` line and its one spawn line in `src/server.rs` differ.

## Agent Link merge-conflict risks

These PRs make small additive edits to files the Agent Link work also edits:

*   `src/agent.rs`: one `Origin` variant, one constructor, and four one-line guards in `prompt_blocks` that leave memory, tasks and connected sources out of channel sessions. PR #215 and `review/p3-persona-core` edit nearby lines (the approval match near line 996 and the persona block near line 637); the guards sit below both.
*   `src/server.rs`: one spawn line per adapter, next to `telegram::spawn_if_configured`. Two adapter PRs touching the same line will conflict trivially with each other.
*   `src/app.rs` and `src/permissions.rs`: not edited. The approver reuses `App::phone_waits` and `App::channel_policy` is not used; the channel policy is built in `bot_channel.rs`.
*   Not touched at all: `src/link/**`, `speak_first.rs`, voice routes, `Voice/`, `Avatar/`, `SettingsView.swift`, `VoiceSettingsView.swift`, `packaging/**`, `docs/spikes/**`.

## Open risks

*   **Answering is still disclosure.** Even without memory in the prompt, a reply can repeat what an earlier message in the same room said, or what the owner said in it. Rooms are allow-listed for that reason, and each room has its own session, so nothing crosses rooms.
*   **Teams socket mode is preview.** It can change before general availability and is only for new bots. The adapter is behind a flag and documented as such.
*   **Token theft.** A stolen Slack, Discord or Teams token lets someone read what Heron reads and post as Heron. It does not let them run tools or approve anything, because approval happens at the Mac.
*   **A compromised allowed account** can make Heron answer and can fill the approval queue. Rate limits and budgets bound the second; the kill switch ends both.
*   **Cost.** Every allowed mention is a model call. The per-surface daily budget is the cap.

## Sources

Read on 2026-12-16.

*   Slack, *Using Socket Mode*: <https://docs.slack.dev/apis/events-api/using-socket-mode>
*   Discord, *Gateway* (intents, message content intent, identify limits, resume): <https://discord.com/developers/docs/events/gateway>
*   Microsoft, *Choose how agents receive activity data from Teams* (socket mode, preview, regions, limits): <https://learn.microsoft.com/en-us/microsoftteams/platform/agents-in-teams/agent-connectivity>
*   Microsoft, *Connect an agent to Teams without an SDK* (token, connect endpoint, envelopes, reply frames): <https://learn.microsoft.com/en-us/microsoftteams/platform/agents-in-teams/connect-agent-without-sdk>
*   Microsoft, *Azure Configuration* (Entra app registration, Azure Bot): <https://learn.microsoft.com/en-us/microsoftteams/platform/teams-sdk/teams/azure-configuration>
*   Microsoft, *Real-time media calls and meetings*: <https://learn.microsoft.com/en-us/microsoftteams/platform/bots/calls-and-meetings/real-time-media-concepts>
*   Microsoft, *Build application-hosted media bots*: <https://learn.microsoft.com/en-us/microsoftteams/platform/bots/calls-and-meetings/requirements-considerations-application-hosted-media-bots>
*   Google, *Meet REST API release notes* (Meet Media API deprecation, 2026-10-28): <https://developers.google.com/workspace/meet/release-notes>
*   Zoom, *Meeting SDK for Linux: use raw data*: <https://developers.zoom.us/docs/meeting-sdk/linux/default-ui/advanced-features/raw-data>
*   Zoom, *Realtime Media Streams*: <https://developers.zoom.us/docs/rtms>
*   Recall.ai, *Create Bot*: <https://docs.recall.ai/reference/bot_create>
*   Recall.ai, *Real-Time Transcription*: <https://docs.recall.ai/reference/real-time-transcription>
*   Recall.ai, *Sending Chat Messages*: <https://docs.recall.ai/docs/sending-chat-messages>
*   Twilio, *Messaging webhooks*: <https://www.twilio.com/docs/usage/webhooks/messaging-webhooks>
*   Twilio, *Messages resource* (list and send): <https://www.twilio.com/docs/messaging/api/message-resource>
*   IETF, *RFC 2177: IMAP4 IDLE command*: <https://www.rfc-editor.org/rfc/rfc2177>
*   Google, *IMAP, POP, and SMTP for Gmail*: <https://developers.google.com/workspace/gmail/imap/imap-smtp>
*   Google, *Sign in with app passwords*: <https://support.google.com/accounts/answer/185833>
*   Reporters Committee for Freedom of the Press, *Introduction to the Reporter's Recording Guide*: <https://www.rcfp.org/introduction-to-reporters-recording-guide>
*   Republic Act No. 4200 (Philippines), Supreme Court E-Library: <https://elibrary.judiciary.gov.ph/thebookshelf/showdocs/2/4442>

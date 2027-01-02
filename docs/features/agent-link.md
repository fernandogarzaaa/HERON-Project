# Agent Link

Agent Link is one switch in Settings › Agent Link in the Mac app. When it is on, the agent uses the
Mac's camera, microphone and speakers. It notices when someone is at the desk, listens only then,
answers out loud, and speaks first for three events: the morning brief, a meeting that starts in 5
minutes, and urgent email.

This page describes what Phases 1 and 2 shipped, and Phase 3's identity and "look at this". The design is
[docs/designs/agent-link.md](../designs/agent-link.md). The threats and accepted risks are in
[SECURITY_THREAT_MODEL.md](../engineering/SECURITY_THREAT_MODEL.md#agent-link).

## What works today

*   **Talk is outside content.** Push-to-talk (⌃⌥T) posts to `POST /api/voice/utterance`, not to
    `/api/chat`. Its words go to a Talk conversation, tainted from creation. The model may answer
    and read, and every change or send asks at the desk.
*   **Heron speaks.** Replies to spoken turns are read aloud in the agent's voice. Kokoro runs in
    the core on Apple Silicon; the app falls back to the Mac's own voice and says why.
*   **Presence.** The camera counts faces at a low rate and tells the core. No frame is kept.
*   **Hands-free listening.** While someone is at the desk, the microphone listens for lines that
    start with the agent's name, or follow Heron's last reply within 8 seconds.
*   **Speaking first.** The brief, a meeting 5 minutes ahead, and urgent mail chosen by smart
    triage, at most 3 an hour.
*   **Controls.** Pause, Not now, quiet hours, screen lock and the switch itself.

## Identity and enrollment

*   **Enroll.** Settings › Agent Link › "Enroll my face and voice": about 10 seconds looking at the
    camera, then three sentences read aloud (a sentence with no sound in it is refused). The app averages the embeddings (SFace for the face,
    WeSpeaker ResNet34 for the voice, both as Core ML models in the app) and posts the two
    templates once to `POST /api/link/enrollment`. Nothing else is kept: no frame, no audio.
*   **Scores, not pictures.** For each phrase the app sends `evidence`: the face count range, the
    one-face span around the phrase, the lowest face score over that span, one voice score, and the
    enrollment version. Presence reports carry the latest one-face score. The core applies the
    thresholds (face 0.45, voice 0.55, both estimates until measured).
*   **While enrolling.** What you read aloud is not sent to an agent. Enrolling uses the camera and
    microphone Agent Link has open, so Settings offers it only while both can be used, and it stops
    with the reason when one goes away.
*   **Re-enroll and Delete.** A changed model, model pin or threshold makes the enrollment stale;
    Settings says "Heron was updated: re-enroll…" and nothing is scored until then. "Delete my face
    and voice data" removes the templates, and so does turning Agent Link off.
*   **"Trust my verified voice"** (`link_owner_verdict`) is off, and the switch can't be turned on
    until this Mac's false-accept and false-reject rates have been measured
    ([measurement protocol](../spikes/agent-link-identity.md#measurement-protocol)). Until then a
    verified turn is still outside content.
*   Without the identity models in the app, Settings says so and nothing is scored.

## Look at this

Typing "Heron, look at this", once you have enrolled your face and voice, lets the agent call `camera_look`, which sends one camera
frame to the model.

*   **It always asks.** `camera_look` asks once only in every permission mode, with "Send one camera
    frame to {provider}?". No allow rule, conversation grant or mode skips the card.
*   **It refuses** with Agent Link off, in Talk and desk conversations (anyone in the room could have
    asked, so type it instead), when the owner is not at the desk or nobody is enrolled, and when the agent's model can't take pictures
    ([which can](talk-and-share.md#which-agent-can-see-and-hear)).
*   **One frame, once.** An approved look gets a single-use id that expires after 5 seconds. The app
    takes the next camera frame, sends it as a JPEG (long edge at most 1,024 px), plays the shutter
    sound and shows "Sent a frame" in the menu bar for 5 seconds. A late or second frame is refused.
*   **Outside content.** The frame reaches the model once, labelled as outside content, and the
    conversation is tainted from then on. It is never saved in the conversation or the database.
    A provider that rejects images gets the turn again without it, and Heron says so.

## Turning it on

1.  Turn on Settings › Agent Link. A consent sheet says what is used and kept.
2.  On Continue, macOS asks for the Camera, the Microphone, Speech Recognition and Screen
    Recording. If one of the first three is refused, the switch stays off and Settings names the
    missing permission with an "Open System Settings" button. Screen Recording is used only to
    read browser window titles, to notice a Google Meet call. If it is refused, Agent Link still
    works and only the Meet check is off; Settings says so.
3.  The menu bar shows the state (Watching, Listening, Speaking) and gains **Pause Agent Link** and
    **Not now**.

The consent is kept in UserDefaults under `observe_consent:agent_link:1` and removed when the
switch goes off. At launch, Agent Link starts again only if the core has it on, the consent is
still recorded and macOS still allows all three permissions. Otherwise it is switched off, without
a prompt.

Agent Link cannot turn on while any agent speaks with the owner's cloned Pocket voice. That voice
is hidden from the picker while Agent Link is on.

## How a spoken turn is handled

Every word heard through the Mac's microphone reaches the core through `POST /api/voice/utterance`,
with `source: "talk"` or `source: "desk"`. Siri is not one of them: `AskHeronIntent` still posts
`/api/ask` (owner choice OQ1-B), and this route refuses `source: "siri"`.

The core takes these steps, in order:

1.  **Checks.** Text of 1 to 4,000 characters, a known source, an utterance that does not end
    before it starts. A desk turn answers 409 while Agent Link is off or paused.
2.  **Stop commands.** "Stop", "quiet", "be quiet" or "not now", alone or after the agent's name,
    from any voice and during playback. Playback stops. "Not now" also mutes spoken alerts for an
    hour. The answer is `{"stop": true, "muted_until_ms": ...}`. No text is stored: the core writes
    a `link stop` audit row, and "not now" sets `link:mute_until`.
3.  **Echo drop** (desk only). A transcript with at least 80% of its words in the
    sentences Heron said meanwhile or in the half second before (of the last 3), taken together, is dropped. So is one that overlaps Heron's own voice
    (`overlaps_playback`): while Heron speaks, only a stop command gets through. An agent's name in it does not change who you are
    talking with.
4.  **Addressing** (desk only). A transcript is kept when it starts with the agent's name, one of
    its call names or the `wake_phrase` setting (default "heron"), after lowercasing and removing
    punctuation; only the rest goes on. It is also kept when it starts within 8 seconds after Heron
    went quiet, by the `last_playback_end_ms` the app sends, unless another app was playing sound
    (`others_playing`). The `wake_word` switch is not
    consulted. Anything else is dropped. A dropped transcript answers `{"dropped": true}` and is
    never stored, logged as text or sent to a model.
    Any agent can be called, whichever one the app has chosen: see
    [Talk to an agent by name](talk-and-share.md#talk-to-an-agent-by-name).
    **A misheard name.** Speech recognition often writes "Karen", "Aaron", "Erin" or "Helen" for
    "Heron". Such a word counts as "Heron" only when it starts the phrase the way one calls someone
    ("Karen, ..." or "Hey Karen ...", not "Karen said ..."), the camera sees exactly one person, and
    no other app plays sound. Other agents get the same for names of five letters or more that are
    one letter off and start with the same letter. An agent's real name always wins. So "Karen, ..."
    said to a real Karen who is out of view, while you are alone in view, also reaches Heron.
5.  **Risk notice.** Until the owner has accepted it, the turn answers 428
    `risk_notice_not_accepted`. Stop commands come first, so they always work.
6.  **Verdict.** In Phases 1 and 2 it is always outside content, except on an iPhone call that
    [began with Face ID](phone.md#so-heron-knows-its-you).
7.  **Conversation.** An outside turn goes to the open Talk or desk conversation for that agent, or
    a new one. It is tainted, and its text is wrapped as "heard at the desk". The app lists these
    under "Heard at the desk" among your chats. After 10 minutes without a turn, one is archived,
    unless a run is still going.
7.  **Run.** The turn runs under the `room` policy: capped at Ask, and every change or send asks
    once, with no allow rule or conversation grant covering it. Forbidden effects, deny rules and
    Read-only mode still refuse first. Reads, including memories, past
    conversations and the calendar, are allowed (owner choice OQ3). Nothing is learned from a
    spoken turn. The event stream starts with
    `{"type": "verdict", "verdict", "reason", "session_id", "agent_id"}`.

Talk turns skip steps 3 and 4: pressing Talk is deliberate. Talk in a team chat answers
`{"draft": text}` and stores nothing: the words go in the message box for the owner to send.

## Speech out

*   `GET /api/voice/speak?text=&agent_id=` streams 16-bit mono PCM at 24 kHz, one sentence per
    chunk, for up to 2,000 characters. When the agent's engine cannot speak, it answers
    `503 {"reason"}` and the app uses the Mac's own voice.
    `engine` and `voice_id` together speak in a voice that is not saved yet.
*   `GET /api/voices` lists the engines, whether each is available and why not, and the voices, each
    with `installed`: whether its files are here and pass their checks.
*   The app plays everything, Kokoro or the system voice, through one `AVAudioEngine`. Apple's echo
    cancelling is on while Talk or a call is open. After each sentence it posts `POST /api/voice/played`. The core keeps the
    last 3 sentences in memory for the echo drop.
*   Kokoro ships in the arm64 slice of the app (`Contents/Resources/kokoro/`). Intel Macs use the
    system voice.
*   Words are turned into sounds by dictionaries built into the core
    ([Call an agent](voice-calls.md)).
*   espeak-ng is optional. It runs only from the absolute path in `espeak_path`, with the text on
    stdin.
*   Typed conversations are read aloud only when "Read replies aloud" is on. It is off by default.

## Presence

*   The app watches nothing while Agent Link is off or paused, or the screen is locked or asleep.
*   It asks the camera for 640×480 when the camera allows that preset, and counts faces with Vision.
    It samples about once a
    second, twice a second for 10 seconds after a change, and once every 5 seconds after 10 minutes
    without keyboard or mouse input.
*   It posts `{"faces": n}` to `POST /api/presence` on each change and every 5 seconds, from fresh
    samples only. `face_score` is null until Phase 3.
*   The core stamps each report with its own receive time and keeps it in memory only. A report
    older than 12 seconds counts as nobody at the desk. Changes go out as the SSE event
    `{"type": "presence", "faces", "owner"}`.
*   The microphone opens when a face appears and closes after a short grace once nobody is seen.

## Hands-free listening

*   Speech gate: the built-in sound classifier must rate speech at 0.6 or more.
*   Recognition runs on the Mac (`requiresOnDeviceRecognition`). Audio lives only in the request.
    It is given the names and call names of your agents, and adds punctuation.
*   Calls: listening pauses while any other process is capturing audio, or a known call app
    (FaceTime, Zoom, Teams, Webex, Slack, Discord, WhatsApp, Skype) is playing audio. If macOS
    cannot list audio processes, hands-free listening stays off and Settings says why.
*   Listening steps aside while Talk has the microphone.

## Keeping out of the way of other apps

The app looks every 2 seconds at what other apps do with the speakers, the microphone and the
camera, and gives way. It takes each back by itself.

*   **Speakers.** Apple's echo cancelling lowers every other app's sound while it runs, so hands-free
    listening does without it. Heron's own voice is kept out by the playback times each phrase
    carries and by the echo drop. Talk needs echo cancelling and sets it to lower other sound as
    little as macOS allows, so other sound can still dip a little while Talk is open.
*   **Wireless headsets.** Opening a Bluetooth headset's microphone drops the headset to call quality
    for every app. Hands-free listening uses the Mac's own microphone instead, and stays off, saying
    why, when there is none (a shut lid turns it off). Talk does the same while another app plays
    sound, and says so; with nothing playing, or no other microphone, it uses the headset's.
*   **Microphone.** Listening pauses while another app captures audio (see Calls above). The part of
    macOS that draws the moving bars beside a playing song (`com.apple.MediaRemoteUIService`) doesn't
    count: it reads what plays, not the microphone.
*   **A shut lid.** It turns a MacBook's own microphone off. While that one is the chosen microphone,
    hands-free listening and Talk stay off and say so, instead of listening to silence.
*   **Camera.** While another app uses the camera, or during a call, the camera closes, and with it
    hands-free listening. The menu says "Waiting for another app".
*   **In words.** Settings › Agent Link says whether Heron can see and hear you now, and if not, why.
*   **Speaking first.** While another app plays sound, or during a call, an alert is shown as a
    notification without names or details, and not said. Answers to what was asked aloud are still said.
*   **Follow-ups.** While another app plays sound, a phrase must start with an agent's name, so a
    video's words are not taken for a follow-up.

## Speaking first

Each alert passes one gate (`src/link/speak_first.rs`). It is silent when Agent Link or Heron is
paused, nobody is at the desk, it is quiet hours, "not now" is in force, the same alert was spoken
in the last 30 minutes, or 3 alerts were spoken in the last hour. Otherwise the core publishes the
SSE event `{"type": "speak", "kind", "key", "text", "line"}` and the app says `text`. `line` is the
same without the details, for the screen. A silent alert is not lost: its usual notification still
arrives.

| Trigger | Switch | When | What is said today |
|---|---|---|---|
| Morning brief | `morning_brief` | Once a day, while someone is at the desk between `morning_brief_at` and noon: when they arrive, or when the window opens if they are already there | "Good morning, your brief is on screen." |
| Meeting | `watch_next_meeting` | Up to 5 minutes before it starts | "Your meeting starts in 5 minutes.", or however many are left |
| Urgent mail | `watch_urgent_mail` | Within 2 hours of arrival, when smart triage says urgent | "You have an urgent email." |

Details (counts for the brief, the meeting title, the sender and subject of a mail) are added only
when the owner is alone at the desk, which needs Phase 3. A mail body is never read aloud.

**Smart triage.** A mail whose DMARC failed is never spoken about. A sender who is not known (3
earlier mails in 90 days, or listed in `urgent_senders`) must have passed DMARC. DMARC is read
only from the `Authentication-Results` header written by the server named in the IMAP account's
`authserv_id`. A listed sender with a DMARC pass is urgent without a model call. Otherwise one
background model call, with no tools, labels the mail; only the exact answer `URGENT` counts. When
background model use is held or its budget is spent, a known sender's subject that says urgent
counts instead. Each mail is decided once.

## Controls

| Control | Camera | Hands-free microphone | Speaks first | Talk | Lasts |
|---|---|---|---|---|---|
| Agent Link off | off | off | no | yes, as outside content | until turned on |
| Pause Agent Link | off | off | no | yes | until resumed |
| Screen locked or display asleep | off | off | no | not stopped by Agent Link | until unlocked or awake |
| Quiet hours | on | on | no (notifications instead) | yes | the window |
| Not now (menu or spoken) | on | on | no (notifications instead) | yes | 60 minutes |

Turning the switch off stops the camera and microphone before the core is told, so a failed
request cannot leave either one on. "Not now" is stored in the core (`link:mute_until`), so it
survives a restart. The menu shows "Muted until 10:42" while it holds.

## Settings

| Key | Default | Meaning |
|---|---|---|
| `agent_link` | false | The switch |
| `link_owner_verdict` | false | "Trust my verified voice". Needs an enrollment; the app keeps it off until the rates are measured |
| `urgent_senders` | empty | Addresses smart triage treats as urgent when their mail passes DMARC |
| `voice_engine`, `voice_id` | Kokoro `af_heart` when linked, else system | Heron's own voice |
| `read_replies_aloud` | false | Read typed conversations aloud too |
| `espeak_path` | empty | Absolute path to espeak-ng; empty means off |

All are on `GET` and `POST /api/settings`.

## Routes

| Route | What it does | Refusals |
|---|---|---|
| `POST /api/voice/utterance` | One spoken turn (above) | 400 malformed or `siri`; 404 unknown agent; 409 desk turn while off or paused; 428 risk notice not accepted |
| `GET /api/voice/speak` | PCM speech | 400 empty or too long; 503 with a reason |
| `GET /api/voices` | Engines and voices | none |
| `POST /api/voice/played` | One sentence Heron said | 400 malformed |
| `POST /api/presence` | Face count | 400 malformed; 409 while off |
| `POST /api/link/mute` | `{"minutes": n}`, 0 clears, at most 1,440 | 400 |
| `POST /api/link/pause` | `{"paused": bool}` | 400 |
| `GET /api/link/enrollment` | `{"enrolled": false, "owner_verdict"}` or the stored enrollment, with `stale` | none |
| `POST /api/link/enrollment` | Face and voice templates with the model ids and pins | 400 malformed; 409 while off |
| `DELETE /api/link/enrollment` | Deletes the templates | none |
| `POST /api/voice/look/{id}` | One JPEG for an approved `camera_look` | 400 not a JPEG; 404 unknown id; 410 expired or already sent; 413 over 2 MiB |

The old `POST /api/voice/wake` route and its `wake_listening` flag are removed.

## Privacy and retention

| Data | Where | How long |
|---|---|---|
| Camera frames | App memory, where Vision counts faces | Released at once. Only a face count leaves |
| Microphone audio | The on-device recognition request | Until the phrase ends. Never recorded |
| Dropped transcripts (stop, echo, not addressed) | Nowhere. Not stored, not logged as text, not sent to a model | None |
| Kept transcripts | Messages in a Talk or desk conversation, wrapped as outside content | Same as chat |
| Presence | Core memory | Until the next report. A restart forgets it |
| Pause | Core memory | Until resumed. A restart forgets it |
| Last 3 sentences Heron said | Core memory | Replaced as Heron speaks. A restart forgets them |
| "Not now" | kv `link:mute_until` | Until it passes or is cleared |
| Alerts already spoken | kv `link:spoken:<fp>` and `link:brief_spoken:<day>`; the hourly count in core memory | The kv rows have no expiry |
| Triage label | kv `link:triage:<fp>`, `1` or `0`, never text | No expiry |
| Mail sender and DMARC result | `sender` and `dmarc_pass` columns on mail rows | Same as mail |
| Consent | UserDefaults `observe_consent:agent_link:1` | Until the switch goes off |
| Audit rows | `desk utterance`, `link stop`, `link mute`, `speak first`, `mail triage`, with no text and no scores | Same as the audit log |
| Face and voice templates | kv `link:enrollment`, encrypted with the database key | Until Delete, Re-enroll or the switch goes off |
| Face and voice scores | Each utterance's `evidence` and presence reports; core memory | Not stored |
| Heard audio for voice scoring | App memory, the last 20 seconds | Overwritten as it goes; cleared when the switch goes off |
| "Look at this" frame | App memory, then one request to the model | Dropped after that turn; never in the transcript or database |

## Tests

*   Core: `src/link/*.rs`, plus `utterance_rejects_siri_source`, `desk_source_409_when_link_off`,
    `presence_is_never_persisted`, `not_now_mutes_for_an_hour`, `pause_stops_speak_first` and
    `spoken_turn_learns_nothing` in `src/server.rs`.
*   Invariants: `spoken_turn_rule_holds_for_every_effect`,
    `room_ceiling_capped_at_ask_in_channel_policy`, `unverified_utterance_is_tainted_for_every_failed_check`
    and `a_loosened_verdict_turns_the_sweep_red` in `tests/security_invariants.rs`.
*   API: `api_utterance_without_evidence_is_desk_session`, `api_desk_utterance_when_link_off_is_409`
    and `api_talk_utterance_when_link_off_is_outside` in `tests/integration.rs`.
*   Mac app: `AgentLinkTests` in `macos/HeronMac/Tests/HeronUITests`, with fake camera,
    microphone, audio and core clients.
*   Phase 3, core: `templates_are_encrypted`, `enrollment_stale_after_model_change`,
    `delete_removes_templates`, `link_off_deletes_templates`, `presence_owner_decided_by_core_threshold`,
    `camera_look_asks_in_every_mode`, `camera_look_refused_in_desk_session`, `camera_look_taints_session`,
    `look_id_is_single_use_and_expires`, `frame_is_not_persisted`, `image_part_encodes_as_data_url`,
    `a_blind_cli_provider_refuses_images`, `vision_rejection_drops_frame`, and `api_look_at_this_end_to_end`.
*   Phase 3, Mac app: the identity and look tests in `AgentLinkTests`, and `FbankTests` and
    `CoreMLIdentityTests` in `HeronCoreTests`, which check the Swift fbank and the Core ML models
    against the Python reference.

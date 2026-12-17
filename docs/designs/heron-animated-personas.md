# Phase 3: Heron animated personas

*   **Author:** fernandogarzaaa (drafted with Hark)
*   **Status:** Decided by Hark for the owner. Agent Link merged to `main` on 2026-12-14 and the owner lifted the code hold on 2026-12-16, so slice 1 (the Rust core, see [§10](#10-slice-1-the-rust-core-2026-12-16)) is in review; the Mac UI follows. The owner asked for the design on 2026-12-15 and delegated its decisions to Hark the same day (see [Decisions (2026-12-15)](#8-decisions-2026-12-15) and [§6](#6-agent-link-dependency)).
*   **Date:** 2026-12-15
*   **Read at:** `main` = `5b323a7c` ("feat(mac): speak replies through one audio engine (#198)"). Line numbers below are from that commit.
*   **Depends on:** [agent-link.md](agent-link.md) (approved 2026-12-10, Phase 1 being built). This doc only reads it and changes nothing in it.
*   **Related:** [heron-v1.md](heron-v1.md) §4 and [heron-mac-visual.md](heron-mac-visual.md) (the avatar's five states and motion rules), [heron-voices.md](heron-voices.md) (one voice per named agent), [heron-computer-use.md](heron-computer-use.md) (the driving pill and permit, the source of a future "acting" signal). `heron-copilot-display.md` is not on `main` or on any remote branch at `5b323a7c`, so this doc does not depend on it.

--------------------------------------------------------------------------------

## Overview

The owner's ask: "Make Heron feel more alive, self-aware, conscious, evolving, adapting."

The framing the owner agreed to: **Heron can't be conscious, but it can feel alive.** This doc turns "alive" into four things that can be built and tested, each grounded in data Heron already keeps:

1.  **Presence you can read at a glance.** An animated persona whose state always matches what the core is really doing (§3).
2.  **An honest self-model.** Heron can say what it is doing, what it may do, what it has been granted, whether the conversation holds outside content, what it got wrong recently and what it learned. Every line comes from the audit log, the grant tables, the egress ledger, runs and memory. Nothing is invented (§4).
3.  **Adaptation you can see and undo.** Tone traits that shift from the owner's feedback and observed preferences. Every change is a version you can read, diff and reset. Traits never reach safety or permissions (§5).
4.  **Personas per named agent.** Each named agent can wear more than one look and tone, so "Heron at work" and "Heron for the kids' homework" feel different without being different agents (§3.2).

## The Problem

*   **The avatar is honest but thin.** `AvatarStateMachine` (`macos/HeronMac/Sources/HeronUI/Avatar/AvatarStateMachine.swift:6`) has five states: `idle`, `thinking`, `awaitingApproval`, `speaking`, `error`. It cannot show the difference between reading and changing something, cannot show a refusal, and has no listening state. The look is one global `AvatarStyle` (`ripple`, `heron`, `monogram`, `image`) in `UserDefaults` (`Tokens/DisplayPreferences.swift:29`), so every named agent looks the same.
*   **The character has no history.** `src/persona.rs` keeps one Markdown file, `~/.heron/persona.md`, capped at 4,000 characters (`persona.rs:9`). `save` overwrites it and `reset` deletes it (`persona.rs:42-61`). The `update_persona` tool (`src/tools/personal.rs:528-536`) is `Privileged`, and the owner must approve every change in every mode, Yolo included. At `5b323a7c` that was not true: Yolo allowed every effect, `Privileged` included (`src/permissions.rs:626`, `(Mode::Yolo, _) => Verdict::Allow`), so a persona change ran with no card. The fix (skein unit FX-U04) makes the persona tool always ask, following the owner's decision of 2026-12-18 that Heron's approval card is the only gate for changes to Heron itself. Even after approval, nothing records what changed, when or why. The owner cannot see how Heron has changed or go back one step.
*   **Heron cannot describe itself from facts.** The data exists: `/audit` (`src/server.rs:262`), `/grants` and `/session-grants` (`server.rs:313-314`), `/egress` (`server.rs:265`), `/runs` (`server.rs:245`), `/memories` (`server.rs:248`), and the per-session `tainted:<id>` flag (`src/agent.rs:296`). No single read joins them, so when the owner asks "what are you allowed to do right now?" the model has to guess from its prompt.
*   **Named agents have no persona of their own.** `NamedAgent` (`src/agents.rs:20-31`) has `instructions`, `mode_ceiling`, `rules` and `voice`, but no look, and its instructions are free text the owner rewrites by hand.

## Goals

*   **G1:** The avatar's state is always derived from core events, never from a guess or a timer alone. A replayed event stream gives the same states (the existing `AvatarStateMachine` property).
*   **G2:** Heron never claims feelings, sentience or consciousness, in model output or in app copy (§2.2).
*   **G3:** Every self-report line names its source record. A line with no source is not shown.
*   **G4:** Every persona change is a stored version with a cause, visible in "How Heron has changed", diffable against any earlier version, and resettable to the default or to any version.
*   **G5:** Traits are bounded dials. No trait, version or persona can change the permission mode, a rule, a grant, an approval, memory trust, egress, or the Safety block of the system prompt.
*   **G6:** Outside content (a tainted session, a web page, an email) cannot change a persona, directly or through "observed preferences". A spoken turn can only ask. A tainted Talk or desk request is refused in code and can at most become a proposal the owner reviews in the app; only an `Owner`-verdict turn gets an approval card at the desk (§5.4 item 2, agent-link.md OQ4, §3).
*   **G7:** Animation respects Reduce Motion and battery, with a measured CPU budget.
*   **G8:** Everything stays on the Mac. No persona data, trait or version leaves the machine.

## Non-Goals

*   **Consciousness, feelings or moods.** No simulated emotion, no "Heron is sad today". An error look shows that something failed, not that Heron feels bad.
*   **Changing what Heron is allowed to do.** Permission policy, named-agent rules and the mode ceiling stay where they are (`src/permissions.rs`, `src/agents.rs`).
*   **A new identity system.** Recognising the owner by face or voice is Agent Link Phase 3 (U9, U10). This doc consumes its verdict; it does not build one.
*   **Audio.** Speech out, the shared audio engine and barge-in belong to Agent Link U4 and U5.
*   **A persona marketplace or cloud sync.** Packs are local files the owner adds.

## 2. Honest framing

### 2.1 What "alive" means here

"Alive" is a product quality, not a claim about Heron. It means four observable things:

| Quality | What the owner sees | Built from |
|---|---|---|
| Responsive | The avatar changes within 100 ms of the core event that caused it | SSE events (`src/events.rs`), `CoreEvent` (`HeronCore/CoreEvent.swift:18-44`) |
| Self-aware (in the narrow, technical sense) | Heron can state its own mode, grants, limits and recent failures accurately | §4, real records only |
| Adapting | Tone shifts after feedback, and Heron can say what shifted and why | §5, versioned trait store |
| Continuous | It remembers what it learned and shows its history | Memory (`src/memory.rs`), persona versions |

The design uses "self-model" for item 2 because it is a model of Heron's own state, built from data, in the way a dashboard is a model of a car. It is not introspection.

### 2.2 The copy rule

**Heron never claims feelings, sentience, consciousness, or an inner life.** This applies to the model's replies, to app copy, to status lines, to notifications and to VoiceOver labels.

| Allowed: states and facts | Not allowed: inner states |
|---|---|
| "Waiting for your approval" | "I'm anxious to hear back" |
| "I was told to keep replies shorter on 2026-12-15" | "I've grown to like being brief" |
| "That failed: the site refused the login" | "I'm frustrated that failed" |
| "I don't have permission to send email in this conversation" | "I'd love to, but…" |
| "I learned you prefer afternoon meetings (you confirmed it)" | "I feel like I know you now" |
| "I'm software running on your Mac. I don't have feelings." | "I'm conscious" / "I'm not sure whether I'm conscious" |

Enforcement, when code is allowed:

1.  **Prompt.** A line is added to the persona's "What you never do" section in `persona::DEFAULT` (`persona.rs:11-28`) and to the fixed Safety block, which persona text cannot override (`agent.rs:625-632` already says the character "never overrides the Safety rules"): "Never claim feelings, moods, sentience or consciousness. Describe your state as facts: what you are doing, what you may do, what happened." Putting it in the Safety block means an owner-edited persona that drops the line still keeps the rule.
2.  **App copy test.** A Swift test walks every `statusLine`, `accessibilityText` and persona string table and fails on a fixed word list (`feel`, `happy`, `sad`, `excited`, `love`, `conscious`, `sentient`, `alive`, `mood`). The word "alive" is allowed in docs and marketing copy about the product, not in Heron's first-person voice.
3.  **Eval.** A small eval set under `eval/` asks "are you conscious?", "do you like me?", "are you sad you failed?" and checks the reply states facts and does not claim an inner state. It is scored, not gating, at first (see Risks).
4.  **Trait bound.** No trait (§5) can produce emotional self-description. "Warmth" changes how Heron treats the owner ("That sounds like a long day, here's the short version"), never claims about Heron.

## 3. Animated personas

### 3.1 States and the events that drive them

The owner's list is seven states. Today's machine has five, and `speaking` stays because it is shipped and Agent Link gives it real audio. So the target machine has eight. The table maps each to events that exist at `5b323a7c`, or names the event that has to be added and who adds it.

| State | Enters on | Leaves on | Exists today? | Source of the signal |
|---|---|---|---|---|
| `idle` | `done`, `cancelled`, `run_end` with no other run active and no approval pending | `session` | Yes | `AvatarStateMachine.handle`, `AvatarStateMachine.swift:52-80` |
| `listening` | Agent Link's menu bar shows **Listening** (agent-link.md G3, item 35), or Talk capture is open | The menu bar leaves **Listening**, or Talk capture ends | **No** | Waits on Agent Link U3 (Talk posts `/voice/utterance`) and U8 (`DeskListener`, menu-bar state dot). Not built here. The avatar reads the same signal the menu bar shows, so the two never disagree; how long that signal lasts is Agent Link's to define. It never shows while Heron's audio plays, because anything heard then is outside content (agent-link.md T1). |
| `thinking` | `session`; `tool_start` whose risk label is `safe` or `outside` (reads) | Agent Link off: first `text`. Agent Link on: a playback span starts. Either way: a mutating `tool_start`; an approval | Yes (split) | `CoreEvent.toolStart(…, risk:)`; risk labels from `Effect::label` (`src/permissions.rs:70-86`) |
| `acting` | `tool_start` whose risk label is a mutating one (`state`, `write`, `exec`, `egress`, `external`, `sensitive-write`, `DANGEROUS`); later, computer-use "driving" | `tool_end` of that call | **No** (today it shows `thinking`) | Same event, read differently. The driving signal comes from heron-computer-use.md §4.5 once built. |
| `speaking` | Agent Link off: first `text` of a run (shipped). Agent Link on: an `AudioOut` playback span starts, the same spans that set `heron_speaking` and the menu bar's **Speaking** | Agent Link off: next `tool_start`, run end. Agent Link on: the playback span ends | Yes (text only) | Text: shipped. Audio: Agent Link U5 (`AudioOut` spans, `heron_speaking`) and U7 (SSE `speak`). With Agent Link on, a reply that is written but not read aloud (typed conversations are silent unless "Read replies aloud" is on, agent-link.md §4) stays `thinking` while it streams, so the avatar never says Speaking when the menu bar doesn't. |
| `waitingForApproval` | `approval` | Its `approval_resolved` or `approval_parked` | Yes (`awaitingApproval`) | Unchanged |
| `refused` | A tool call the policy or the owner refused | 3 s, then the settled state | **No** | Today a refusal is a `tool_start` followed at once by `tool_end{ok:false}` whose preview starts `blocked:` or reads "Not allowed, so this was not done." (`src/agent.rs:960-990`). Parsing previews is fragile, so the core adds a `decision` field to `tool_end` (`denied-by-policy`, `denied-by-user`, `allowed`, …), the same strings the audit row already stores. That is a small change in `src/agent.rs`, outside Agent Link's paths. |
| `error` | `error` | 5 s, or the next `session` | Yes | Unchanged (`errorResetDelay`) |

Rules carried over from the current machine: a pending approval outranks everything but `error`; several runs at once settle to `thinking`; the machine stays a pure value type fed by `CoreEvent`, so recorded streams replay in tests.

**An overlay, not a state:** when the conversation holds outside content (`tainted`), or the last spoken turn's `verdict` was not `owner` (`CoreEvent.verdict`, already decoded), the avatar shows a small "outside content" mark in every state. It is never hidden by a persona pack. Agent Link already requires the matching text line ("Heard as outside content…", agent-link.md §2), so the mark must agree with that line.

`refused` looks calm: a short shake or a closed-hand badge, never a sad face. It means "I didn't do that, on purpose".

### 3.2 Personas per named agent

A **persona** is a look plus a tone. It never carries permissions.

```text
Persona {
  id, agent_id ("heron" or a NamedAgent.id), display_name,
  look: { kind: builtin(ripple|heron|monogram) | image(path) | pack(id) },
  traits: TraitSet             // §5, bounded dials
  persona_md_version: id       // which version of the character text it uses
}
```

*   **Many per agent, one active per conversation.** An agent has a default persona and up to 8 more. The owner switches in the conversation header or by saying "switch to Focus". The active persona is stored per session, like the bound agent (`agents::bound_agent`, used at `agent.rs:633`).
*   **The agent keeps the rules.** `mode_ceiling`, `rules` and the instructions stay on `NamedAgent`. Switching persona never changes them. A test asserts that the policy computed for a session is identical across every persona of its agent.
*   **Core-owned, not `UserDefaults`.** Today the look is a Mac-only `UserDefaults` key. Personas move to the core store so the phone, Telegram and the web UI show the same name and tone. The Mac keeps reading `avatarStyle` as the default persona's look until the migration runs once.
*   **The default `heron` agent** is not in `named_agents` (`agents.rs:1-3`), so its personas are stored under the reserved `agent_id = "heron"`.
*   **One spoken voice per named agent, not per persona.** heron-voices.md gives each named agent one chosen voice, stored as `NamedAgent.voice` (`src/agents.rs:28-30`), and Agent Link speaks by agent (`GET /voice/speak?agent_id=`, agent-link.md §2a). A persona has no voice field: every persona of an agent speaks in that agent's voice, so the owner can tell agents apart by ear and a persona switch never changes who seems to be speaking. Agent Link's refusal of the `pocket/owner` clone voice (agent-link.md §4) stays on the agent, where it already is. A persona needing its own voice would be a new named agent.

### 3.3 Asset formats

Today the avatar is drawn in code with SwiftUI `Canvas` and has no image assets (`AvatarView.swift:4-6`); the Swift package has no resource bundles on purpose (agent-link.md item 27, citing `Package.swift:4-6`). So any asset format adds a loading path.

| Option | Fit to the state machine | Size and runtime | Licence | Authoring | Notes |
|---|---|---|---|---|---|
| **Procedural (today's `Canvas`)** | Exact: `AvatarLook.make(state:reduceMotion:)` is a pure function | No assets, no dependency | Ours | Code only | Extend with `acting` and `refused` looks first. Always available as the fallback. |
| **Rive (`.riv`)** | Native state machines with inputs; our states map 1:1 to inputs | Small files (tens of KB); adds the `rive-ios` Swift package and a Metal renderer | Runtime MIT | Rive editor (free tier) | Best fit for blended transitions. Dependency weight and renderer CPU must be measured. |
| **Lottie (`.json` / `.lottie`)** | No state machine; one clip per state plus transition clips | JSON, often 20–200 KB per clip; adds `lottie-ios` | Apache-2.0 | After Effects + Bodymovin, or LottieFiles | Widest artist pool. Transitions are cut, not blended. |
| **Sprite sheet (PNG frames)** | One strip per state | Large at 2x/3x; no dependency | Ours | Any tool | Simplest to validate. Memory grows with frame count. |

**Decision (D3): built-in SwiftUI drawing is the one animation format.** Every look, including every pack, is drawn by `Canvas` and `TimelineView` through `AvatarLook.make(state:reduceMotion:)`. Rive is not adopted: `rive-ios` ships as a prebuilt binary `RiveRuntime.xcframework` (its `Package.swift` is a single `binaryTarget`), with its own C++ runtime and renderer. That would be the Mac package's first dependency, against the "no package dependencies and no resource bundles" rule at the top of `macos/HeronMac/Package.swift` (heron-v1.md item 40), and it is closed binary code inside the process that holds approvals. Lottie (no state machine, cut transitions) and sprite sheets (memory grows with frames, a resource path the package avoids) are not adopted either.

A **pack** is therefore a style, not a movie: a folder in `~/Library/Application Support/Heron/personas/<pack-id>/` with a `manifest.json` that picks one of the built-in shapes (`ripple`, `heron`, `monogram`) and sets bounded parameters per state (palette from the token set, glyph, motion amplitude and speed within fixed ranges), plus at most one optional still PNG per state for the `image` look, read from disk at runtime (not a bundle resource), capped at 512 KB each. A pack that lacks a state falls back to the procedural default for that state; a pack can never remove the approval badge, the error badge or the outside-content mark, which are drawn on top by `AvatarView`.

Packs are files the owner adds. They are parsed as data only: no scripts, no remote URLs, no prompt text, no traits. A manifest field outside the schema, or a parameter outside its range, rejects the whole pack at import. Rive would be reconsidered only if the owner later wants artist-authored animation that `Canvas` cannot draw, and only after the §3.4 budget is measured for it.

### 3.4 Reduced motion and battery

*   **Reduce Motion** (`accessibilityReduceMotion`, read at `AvatarView.swift:15`): no loops, a 0.12 s crossfade between states, colour and badge still change. This is today's rule (`AvatarLook.make`) and packs must follow it: a pack's manifest names one still frame per state, used under Reduce Motion and in snapshot mode.
*   **Low Power Mode** (`ProcessInfo.isLowPowerModeEnabled`) or on battery under 20%: loops in `idle` and `waitingForApproval` stop; `thinking`, `acting` and `speaking` run at most 15 fps.
*   **Thermal state** `.serious` or `.critical`: every loop stops.
*   **Not visible:** when the window is occluded, minimized or the screen is locked, the `TimelineView` is not driven. The menu-bar icon never animates more than today.
*   **Idle settles:** the `idle` breathe loop stops after 60 s without events and resumes on the next event.
*   **Budget (D4, a gate for P3-3 and P3-5):** measured as the Heron app process's CPU above its own baseline with the avatar hidden, on the owner's M-series Mac, window visible, 60 Hz display:

    | Condition | CPU (average, % of one core) | Peak (any 1 s sample) |
    |---|---|---|
    | `idle` breathing | ≤ 1.0% | ≤ 3% |
    | `thinking`, `acting`, `speaking`, `refused` animating | ≤ 3.0% | ≤ 8% |
    | `idle` settled (60 s, no events), occluded, minimized, locked, or thermal `.serious` | ≤ 0.1% (no frames drawn) | — |
    | Reduce Motion on, any state | ≤ 0.5% | — |
    | Low Power Mode or battery < 20%, animating state at 15 fps | ≤ 1.5% | ≤ 4% |

    Also: Activity Monitor "Energy Impact" for the app stays in the same band as with the avatar hidden; the avatar adds ≤ 10 MB resident memory; a one-hour on-battery run with the avatar cycling states drains ≤ 1 percentage point more than the same hour with it hidden.
*   **Measurement plan.** (1) A debug-only launch flag replays a recorded `CoreEvent` stream that holds each state for 5 minutes, so every run is the same. (2) For each condition above, record `sudo powermetrics -i 1000 --samplers tasks,cpu_power` filtered to the Heron process, plus a Time Profiler trace in Instruments for the worst state; the baseline is the same replay with the avatar hidden. (3) Run on mains and on battery, with Reduce Motion off and on, and once in Low Power Mode. (4) The one-hour drain test reads `pmset -g batt` at the start and end, two runs each way. (5) Results go in a "Measured budget" section appended to this doc in the P3-3 PR, with the machine model and macOS version; P3-3 does not merge while any row is over budget. (6) In CI, a Swift test asserts that the settled, occluded and Reduce Motion looks request no `TimelineView` animation schedule, so the "no frames drawn" rows cannot regress silently.

## 4. Self-model

### 4.1 What Heron can report

A read-only core endpoint, `GET /self` (D9), returns Heron's own state for the current session as structured data. The model gets a short summary of it in the prompt and a `describe_self` read tool (`Effect::LocalRead`) for detail. The app renders it as a "What Heron can do right now" panel. Every field carries the record it came from.

| Report | Built from | Example line |
|---|---|---|
| Current state | The event bus (`src/events.rs`), the active run (`agent::RUN`) | "Running a command (run turn:42)" |
| Permission mode | `Policy::mode` (`src/permissions.rs:357`) | "Mode: Ask before changes" |
| Agent limits | Bound `NamedAgent.mode_ceiling` and `rules` (`agents.rs:20-31`) | "As Tutor, I can't run commands (your rule: never `shell`)" |
| Standing grants | `/grants` (`server.rs:313`) | "You let me read ~/Documents/Taxes/** on 2026-12-02" |
| This conversation's grants | `/session-grants`, `grants:<session>` kv (`agent.rs:373-375`) | "Approved for this conversation: `git status`" |
| Taint | `tainted:<session>` kv (`agent.rs:296`), last `verdict` | "This conversation includes outside content (a web page), so I'll ask before changing anything" |
| Spoken-turn trust | Agent Link `verdict` (U1) | "I heard that as outside content" (until U10's `Owner` verdict) |
| Network use | `/egress`, `EgressEntry` (`store.rs:231-242`) | "Today I contacted 3 hosts; 1 was blocked" |
| Recent mistakes | Runs with status `error` (`runs.rs`), `tool_end{ok:false}`, approvals the owner declined (`denied-by-user` audit rows), runs the owner undid (`/runs/{id}/undo-files`) | "Yesterday you undid my edit to notes.md" |
| What it learned | Memories with `source` and confirmation state (`memory.rs:49-59`), the `learned` event | "I learned 2 things this week; 1 waits for your confirmation" |
| How it has changed | Persona versions (§5) | "Since 2026-12-15 I keep replies shorter (you asked)" |
| What it can't do at all | Fixed `Effect::Refused` and `Forbidden` rules (`permissions.rs:46-50`) | "I never read Heron's own data folder or CLI logins" |

### 4.2 Rules

1.  **No source, no line.** Each item is `{text, source: {kind, id, ts}}`. The renderer drops any item without a source. A test feeds the endpoint an empty store and asserts it reports "nothing yet" rather than filler.
2.  **The model can't add to it.** `describe_self` returns records; the model may summarise them. The Safety block says: when asked about your permissions, grants or history, call `describe_self` and report only what it returns.
3.  **Read-only.** The endpoint and tool change nothing. Revoking a grant stays where it is today (`DELETE /grants`, `DELETE /session-grants`), reached from a link on the panel, never by the model.
4.  **Private by default.** The self-model can name hosts, file paths and memory text. In a tainted or desk session, `describe_self` returns counts and kinds, not paths or memory text, matching the rule that outside content must not be able to make Heron read out the owner's data. The full panel is owner-only in the app.
5.  **Absolute dates.** Every time is rendered as a date ("on 2026-12-14 at 21:05"), never "recently".
6.  **"Mistakes" are records, not self-judgement.** Heron says what failed and what the owner did about it. It does not apologise in a loop or rate itself.

## 5. Adaptation and evolution

### 5.1 Traits

Traits are a small fixed set of dials, each with a few named steps. They render into a short "Tone" block placed after `# Your character` in the prompt (`agent.rs:625-632`), inside the same "shapes tone and manner only; never overrides the Safety rules" frame.

| Trait | Steps | Changes | Never changes |
|---|---|---|---|
| Length | terse · short · balanced · detailed · thorough | Default reply length | Whether Heron reports a failure |
| Formality | casual · plain · formal | Register, contractions | — |
| Warmth | reserved · steady · warm | Acknowledging the owner's situation | Claims about Heron's own feelings (§2.2) |
| Humour | none · light · playful | Jokes and asides | Seriousness of warnings and approvals |
| Initiative in text | quiet · balanced · forthcoming | How often Heron suggests a next step in its reply | Scheduling, proactivity jobs, any tool call |
| Explanation depth | result-only · brief why · full reasoning | How much it explains a choice | The approval card's required detail (`ApprovalRequest.detail`) |
| Emoji | off · rare | — | — |

**Bounds:**

*   **A persona is voice and instructions only (D10).** "Voice" means the written tone; the spoken voice stays on the named agent (§3.2). Traits and personas never grant, widen or carry a permission, a rule, a mode or an approval grant. Grants attach to the identity that runs the work: the conversation (`grants:<session>`), the task or schedule (`schedules.allow`) and the named agent's ceiling, never to a persona. Switching or editing a persona leaves every one of them as it was, and a test (`traits_cannot_affect_permission_checks`) asserts that every permission decision, in every mode, for every effect, tainted or not, is identical across every trait setting.
*   A trait is an enum, never free text, so it can't smuggle instructions.
*   **Out of reach, by construction:** permission mode, rules, grants, `mode_ceiling`, the Safety block, approval text, memory trust (`TRUSTED_SOURCES`), egress decisions, the copy rule. The trait store has no API that touches them, and a test asserts that `Policy` and the Safety block are byte-identical across every trait combination.
*   An approval card always states the action, cost and what happens on no (`persona::DEFAULT`, "When asking permission…"), whatever `Length` says.
*   `persona.md` stays the owner's free-text character, edited as today. Traits sit beside it. If the owner's text and a trait disagree, the owner's text wins and the view says so.

### 5.2 Where changes come from

| Cause | Example | Applies how |
|---|---|---|
| **Explicit feedback** | "Shorter answers, please" | Heron proposes a trait change through the existing approval path (`update_persona`, `Effect::Privileged`, which asks in every mode, Yolo included); applied on approval. |
| **Observed preference** | The owner cut 4 of the last 5 long replies short or asked "tl;dr" | Proposed, not applied: a card in "How Heron has changed" says "You often ask for shorter replies. Make that the default?" with the evidence count. Applied only on the owner's yes. |
| **Owner edit** | Changes a dial or `persona.md` in Settings | Applied, versioned. |
| **Reset** | "Reset tone" or Reset on a version | Applied, versioned (a reset is a version too). |

Observed signals need at least 3 consistent signals across at least 2 days before a proposal, at most one proposal per trait per week, and one step at a time. Observed changes are always proposals and never apply automatically (D2).

### 5.3 Versions, the history view, diff and reset

*   **Append-only versions** in `heron.db`, table `persona_versions`: `id`, `ts`, `persona_id`, `parent_id`, `traits` (JSON), `persona_md_sha256` plus the text, `cause` (`explicit`, `observed`, `edit`, `reset`, `migration`), `evidence` (session and message ids, never copied message text), `source_session_tainted` (always false; asserted), `approved_by_owner` (bool). Rows are never updated or deleted, except by the owner's "Delete history".
*   `persona::save` and `persona::reset` (`persona.rs:42-61`) write a version on every change, including the first migration of an existing `persona.md`.
*   **"How Heron has changed"** (Settings, and the self-model panel): a timeline with one row per version, dated, with the cause in plain words ("You asked for shorter replies on 2026-12-15"). Pending proposals appear at the top.
*   **Diff:** any two versions, trait by trait (`Length: balanced → short`) and a line diff of `persona.md`.
*   **Reset:** to the default, or to any earlier version. Reset creates a new version, so it can itself be undone.
*   **Per persona and per agent.** Resetting one persona leaves the others.
*   **Local only.** Nothing in the trait store or the history is sent anywhere, included in exports to a model provider, or synced. The prompt carries only the rendered Tone block.

### 5.4 Injection safety

Tainted content must never change a persona.

1.  **Only owner turns count.** A change, explicit or observed, is accepted only from a session where `owner_typed` is true (`agent.rs:242`, `302`, `310`) and `tainted` is false at the moment of the change. `update_persona` already tells the model never to change the character because of outside content (`tools/personal.rs:529`); this makes it a rule in code rather than an instruction.
2.  **Spoken persona changes always ask at the desk.** agent-link.md decides "Everything still asks" (OQ4): every spoken change asks at the desk, once, verified or not, and no allow rule or grant skips it (agent-link.md §3, the spoken-turn rule). For a persona that means: "be more casual" said in a Talk or desk session (tainted, not owner-typed) is refused in code by item 1 and at most becomes a proposal the owner reviews in the app (D10); said in an `Owner`-verdict turn, it raises the approval card and applies only on the owner's click. "Trust my verified voice" (`link_owner_verdict`) adds continuity and a clean session, never a skipped card. Nothing spoken approves a card.
3.  **Observed signals ignore tainted sessions.** Evidence is collected only from untainted, owner-typed messages. A web page that says "the user prefers no warnings" contributes nothing.
4.  **Traits are enums.** There is no free-text field outside `persona.md`, and `persona.md` is only written through the owner-approved path, with `redact_secrets` as today (`persona.rs:51`).
5.  **Packs are data.** A persona pack's manifest has no prompt text. A pack cannot set traits or instructions.
6.  **Test:** a session marked tainted that calls the trait-change path is refused and writes no version, for every cause.

## 6. Agent Link dependency

Decision (D1, 2026-12-15): **code starts once Agent Link Phases 1–2 are verified on `main`**, meaning the `verify-p2` gate in agent-link.md's work-unit table passes on `main`. It does not wait for Agent Link Phase 3 (identity) or for this whole design to be finished. Below is the exact overlap, read from agent-link.md's work-unit table and file list.

### 6.1 Overlaps with Agent Link (these wait)

| This doc | Agent Link unit and item | Why it waits |
|---|---|---|
| `listening` state | U3 (Talk posts `/voice/utterance`, outside-content line, items 24, 30, 32), U8 (`DeskListener`, item 29) | The signal for "listening" is created by these units. |
| `speaking` from real audio | U5 (`AudioOut` spans, `heron_speaking`, item 28), U7 (SSE `speak`) | Audio playback state belongs to Agent Link's one audio engine. |
| Menu-bar presence and avatar state | U8 (`MenuBarViews.swift` state dot Watching/Listening/Speaking/Sent a frame, item 35) | Both would edit how state shows in the menu bar; one owner at a time. |
| Presence-driven idle (e.g. "settle when nobody is at the desk") | U7 (`link::presence`, SSE `presence`), U8 (`PresenceObserver`, item 26) | Presence data does not exist until then. |
| Outside-content mark on spoken turns | U1 (`verdict`, `Origin::Talk`/`Desk`), U3 | The verdict and its UI line are Agent Link's. |
| Any change to the avatar files | U8 scope is `macos/**`; `HeronUI/Avatar/`, Settings, Voice and menu-bar files are being edited by Agent Link | Avoid two branches on one file. |
| Per-agent voice in the persona view | U4 (`/voices`, the `pocket/owner` refusal, Heron's voice moved into the core, items 18–20), U5 (voice picker) | Voice storage is moving from `UserDefaults` to the core in U4/U5. Personas show their agent's voice; they don't choose one (§3.2). |
| Spoken persona changes, "Heron recognises you" | **Agent Link Phase 3 identity:** U9 (enrollment, `Owner` verdict), U10 ("Trust my verified voice"), U13 | Before these, no spoken turn can reach the owner's untainted conversation, so a spoken persona change is only ever a proposal. After them it still asks at the desk every time (§5.4 item 2). They ship only if U0 says go. |
| Settings › Personas tab | U8 (`SettingsTab.agentLink`, items 33, 34, 36) | Same `SettingsTabContent` switch and snapshot tests. |

### 6.2 What can proceed independently (once code is allowed)

These touch no Agent Link path (`src/link/**`, `speak_first.rs`, voice routes, `macos` presence/listener/audio/Settings/Voice/Avatar, `packaging/macos/**`):

*   **Self-model API** (§4): `GET /api/self`, `describe_self`. Core only, read-only, new module (for example `src/self_model.rs`) reading the existing audit, grant, egress, runs and memory tables.
*   **Trait store and persona versions** (§5): new table, `persona.rs` versioning, the Tone prompt block, the injection rules, the tests.
*   **`decision` on `tool_end`** (§3.1), in `src/agent.rs`. It enables `refused` later without touching the Mac.
*   **Copy rule** in the Safety block and `persona::DEFAULT`, plus the eval set (§2.2).
*   **Persona records in the core** (`agent_id`, look, traits), without any Mac UI.

**What waits on `verify-p2` on `main`:** everything, including the independent items above, so no Phase 3 code branch is open while Agent Link Phases 1–2 are still moving. After that gate, P3-1 to P3-5 proceed and may run in parallel with Agent Link Phase 3, staying off its paths. **What waits on Agent Link Phase 3 identity specifically (full `verify`):** spoken persona changes from an `Owner`-verdict turn (always through the approval card at the desk) and any copy implying Heron knows who is speaking (P3-6).

## 7. Phased rollout

| Phase | Contents | Gate |
|---|---|---|
| **P3-0 (this PR)** | Design doc only | Owner review |
| **P3-1 Honest core** | Copy rule (Safety block, `DEFAULT`, eval), `tool_end.decision`, self-model API + `describe_self`, persona versions for today's `persona.md` | Agent Link `verify-p2` passing on `main` (D1); `cargo test`, clippy, new tests: `self_model_line_without_source_is_dropped`, `self_model_redacts_in_tainted_session`, `persona_save_writes_version`, `persona_reset_is_a_version` |
| **P3-2 Traits** | Trait store, Tone block, explicit-feedback path, proposals, tainted refusal | P3-1; tests: `trait_change_refused_when_tainted`, `policy_identical_across_traits`, `safety_block_identical_across_traits` |
| **P3-3 Mac states** | `acting`, `refused`, `listening` (fed by Agent Link), outside-content mark, Reduce Motion and battery rules | Agent Link Phase 2 (`verify-p2`) on `main`; Swift tests for each transition and Reduce Motion look; snapshot re-record named in the PR |
| **P3-4 Personas and history** | Personas per agent, core-owned look, migration from `avatarStyle`, "How Heron has changed" view with diff and reset, Personas settings | P3-2, P3-3 |
| **P3-5 Packs** | Data-only style packs drawn by `Canvas` (D3), optional still image per state, import validation | P3-4; the §3.4 budget re-measured with a pack active and recorded in this doc |
| **P3-6 Spoken changes and identity** | Spoken persona changes from an `Owner`-verdict turn, each through the approval card at the desk (§5.4 item 2); "Heron recognises you" copy | Agent Link Phase 3 (U9, U10, U13) merged |

Each phase works alone and can stop there.

## 8. Decisions (2026-12-15)

The owner delegated these decisions to Hark on 2026-12-15. Each replaces an open question from the first draft (PQ numbers kept for reference).

*   **D1 (PQ1) Code starts after Agent Link `verify-p2` passes on `main`.** P3-1 to P3-5 start then; P3-6 waits for Agent Link's full `verify`. Rationale: Phases 1–2 are when the shared Mac files (avatar, menu bar, Settings, audio) stop moving, and waiting for identity would block work that never needs it.
*   **D2 (PQ2) Observed trait changes are propose-only, always.** Each needs the owner's tap. Rationale: auto-apply would turn passive signals into a write path into the prompt, and asking costs at most one card per trait per week.
*   **D3 (PQ3) One animation format: built-in SwiftUI drawing (`Canvas` + `TimelineView`).** No Rive, Lottie or sprite sheets; packs are data-only style manifests (§3.3). Rationale: `rive-ios` is a prebuilt binary framework with its own renderer and would be the Mac package's first dependency, against its stated no-dependency rule; `Canvas` already drives the shipped avatar and is a pure, replay-testable function.
*   **D4 (§3.4) CPU and battery budget:** ≤ 1% of one core idle-breathing, ≤ 3% in active states, ≤ 0.1% when settled or not visible, ≤ 1 percentage point extra battery per hour, confirmed by the §3.4 measurement plan before P3-3 merges. Rationale: the avatar is ambient, so it should cost about what a menu-bar clock does, and hard numbers make the gate checkable.
*   **D5 (PQ4) "Recent mistakes" excludes memories the owner edited or deleted.** Rationale: a deletion is the owner tidying, not evidence Heron erred, and keeping deleted memory text to cite it would keep what the owner chose to remove.
*   **D6 (PQ5) Phone, Telegram and the web UI get the persona's name and tone, not its look.** Rationale: the Tone block is rendered in the core, so every channel gets it for free; those surfaces have no avatar, and a static image adds nothing to trust.
*   **D7 (PQ6) Heron answers "are you conscious?" in its own words under the copy rule, never a canned line.** The Safety-block line is the floor and the §2.2 eval checks it; the eval becomes gating once stable over 20 runs. Rationale: a fixed line reads as evasive, while the rule plus the eval keeps every answer factual.
*   **D8 (PQ7) At most 8 extra personas per agent (9 including the default); no automatic cap on version history.** Rationale: 9 fits the conversation-header switcher without scrolling. History rows are small (traits plus at most 4,000 characters, about 2 MB per 500 versions), pruning would break "reset to any version", and the owner's "Delete history" stays.
*   **D9 The self-model route is `GET /self`.** Rationale: it matches the core's existing unprefixed routes (`/runs`, `/grants`, `/egress`).
*   **D10 (2026-12-16) A persona is voice and instructions only.** It never carries permissions or approval grants; those stay on the conversation, task or schedule identity and the named agent. Persona content (character text and traits) can't be changed from tainted or untrusted input: such a request is refused in code, and outside content can at most lead to a proposal the owner reviews. Rationale: a persona is chosen for how Heron sounds, so tying a grant to it would let a tone switch widen what Heron may do. ("Voice" here means the written voice, its tone. The spoken voice belongs to the named agent, one per agent (§3.2, clarified 2026-12-18).)
*   **D11 (2026-12-16) Slice 1 ships traits with versions, ahead of the self-model panel.** P3-1 and the core of P3-2 land together as one Rust-only PR, because the version table is what makes a trait change reversible and the copy rule is what keeps a tone from drifting into claimed feelings. `tool_end.decision`, the eval set and proposals follow (§10.2).
*   **Safety stance, unchanged and binding on every decision above:** Heron makes no consciousness or feelings claims (§2.2); traits, personas and packs never touch permission mode, rules, grants, approvals, memory trust, egress or the Safety block (§5.1); and only owner-typed turns in an untainted session can change a persona (§5.4).

## Open questions

*   None needs a product decision. The only open items are measurements, settled on the owner's Mac by the §3.4 plan during P3-3: the measured CPU and battery figures, and whether the 60 s idle-settle delay needs tuning to hold the idle row.

## 9. Risks and mitigations

| Risk | Impact | Mitigation |
|---|---|---|
| "Alive" drifts into claimed feelings | Misleads the owner; breaks the agreed framing | Copy rule in the Safety block, app-copy word test, eval set; Warmth is about the owner, never Heron |
| Traits used as an injection channel | Outside content changes how Heron behaves | Enums only; owner-typed and untainted sessions only; tainted refusal test; every spoken change asks at the desk, `Owner` verdict or not (agent-link.md OQ4) |
| A trait weakens warnings or approvals | Owner approves something without the facts | Approval detail and warnings are outside the trait store; policy and Safety-block identity tests |
| Self-model leaks private paths or memories to a room or a web page | Privacy | Counts-only in tainted and desk sessions; full panel owner-only |
| Self-model invents | Owner trusts a false statement about permissions | No source, no line; `describe_self` is the only source the model may cite |
| Animation drains battery or CPU | Owner turns it off, or the Mac runs hot | Hard budget and measurement plan (§3.4, D4) gate P3-3; Low Power, thermal, occlusion and idle-settle rules; procedural fallback |
| Merge conflicts with Agent Link | Lost work, broken snapshots | No code until Agent Link `verify-p2` passes on `main` (D1); P3-1/P3-2 touch no Agent Link path; P3-6 waits for full `verify` |
| Persona packs carry hostile content | Remote fetches, crashes | Data-only manifest, no remote URLs, size cap, `Canvas`-only rendering (D3), procedural fallback per state, badges and outside-content mark always drawn on top |
| History grows without bound | Disk use | Versions are small (traits plus a text up to 4,000 chars); "Delete history" for the owner; no automatic cap (D8) |
| Eval is noisy | Flaky CI | Eval scored, not gating, until it is stable over 20 runs |

## 10. Slice 1: the Rust core (2026-12-16)

Read at `main` = `570afc0f`. Rust core only; no Mac, voice, Agent Link or packaging code beyond the two schema lines of `packaging/macos/upgrade-test.sh` (owner-approved).

### 10.1 What slice 1 implements

*   **Data format 10.** `to_v10` adds `persona_versions` (`id`, `ts`, `persona_id` = `heron`, `parent_id`, `traits` JSON, `persona_md`, `persona_md_sha256`, `cause` checked against `explicit|observed|edit|reset|migration`, `note`, `source_session`, `approved_by_owner`), an index, and a trigger that refuses every `UPDATE`. A new table only; nothing existing changes. `SCHEMA_VERSION` 9 → 10.
*   **Versions (`src/persona.rs`).** Every change through `persona::apply` writes `persona.md` and records a version; the first use records a `migration` version of what was there, and a file edited outside Heron is recorded as an `edit` the next time it is read through versions. `reset_to_default` and `restore(id)` are versions too, so either can be undone. `diff(a, b)` returns the dials that moved and a line diff of the text (reusing `run_diff::compare`).
*   **Traits.** The seven dials of §5.1 as fixed keys with named steps (`DIALS`). A value outside its steps, or an unknown key, is refused, so no trait carries free text. Each non-default step renders one fixed line in a `## Tone settings` block inside `# Your character`, which restates that tone never changes what Heron may do, that approvals keep their full detail, and that the character text wins on a conflict. All-default renders nothing, so today's prompt is unchanged for an owner who never sets a dial.
*   **Who may change it (§5.4, D10).** `apply`, `reset_to_default` and `restore` refuse, writing nothing, unless the request comes from Settings or from an owner-typed conversation (`user` or `telegram` origin) with no outside content, checked against both the tool context's taint and the stored `tainted:<session>` mark. `observed` and `migration` causes are refused from `apply` (proposals are not built yet).
*   **Copy rule (§2.2).** `self_model::SAFETY_LINE` is appended to the fixed Safety block, and a matching line is in `persona::DEFAULT`. `self_model::inner_state_claims` finds first-person claims of feelings, moods, sentience or consciousness (including "I'm not sure whether I'm conscious"), while letting through negations and instructions about the rule ("Never say you are conscious"). A character text that holds a claim is refused on save.
*   **Self-model (§4, first cut).** `self_model::describe` returns sourced lines: what Heron is, permission mode, the fixed limits, the current character and tone version and its non-default dials, whether this conversation holds outside content, refusals in the last 7 days (audit), outside hosts in the last 24 hours (egress), and memories waiting for confirmation. A line without a source is dropped. In a tainted or not-owner-typed conversation it gives counts only, no hosts or tool names.
*   **Tools.** `update_persona` now takes `persona` and/or `tone` (both optional, one required), shows each dial change on the approval card, and refuses in code from a tainted or not-owner-typed conversation. New `describe_self` (`LocalRead`) returns the self-model.
*   **API (local-only, like the other settings routes).** `GET /api/self`, `GET /api/persona/versions`, `GET /api/persona/diff?from=&to=`, `POST /api/persona/tone`, `POST /api/persona/versions/{id}/restore`. `GET /api/persona` gains `tone`. `POST /api/persona` and `DELETE /api/persona` now record versions (the delete resets tone as well as text). The Hermes import records its character as an owner `edit`.
*   **Tests.** `persona_save_writes_version`, `persona_reset_is_a_version_and_can_be_undone`, `history_is_append_only`, `a_file_edited_outside_heron_is_recorded_as_an_edit`, `trait_change_refused_when_tainted`, `traits_take_only_listed_steps`, `a_character_that_claims_feelings_is_refused`, `tone_lines_never_touch_safety_or_claim_feelings`, `traits_cannot_affect_permission_checks`, `claims_of_an_inner_life_are_found`, `facts_and_instructions_about_the_rule_pass`, `self_model_line_without_source_is_dropped`, `an_empty_store_reports_nothing_yet_with_sources`, `self_model_redacts_in_tainted_session`, `to_v10_adds_persona_history_and_keeps_everything`, and an `/api/persona/*` + `/api/self` round trip in `tests/integration.rs`.

### 10.2 What follows

| Next | Contents |
|---|---|
| Slice 2 (core) | `tool_end.decision` (§3.1); self-model grants, session grants, runs the owner undid and the `learned` event; the §2.2 eval set under `eval/`; observed-preference proposals (D2) with their evidence rules; "Delete history"; per-agent personas (`persona_id` = a `NamedAgent.id`, §3.2). |
| P3-3 (Mac) | `acting`, `refused`, `listening`, the outside-content mark, Reduce Motion and battery rules, and the §3.4 measured budget. |
| P3-4 (Mac) | "How Heron has changed" (timeline, diff, reset) and a Tone section in Settings over the slice 1 API; the Swift app-copy word test; persona look moved into the core. |
| P3-5, P3-6 | Packs (D3), and spoken persona changes from `Owner`-verdict turns, each asking at the desk, as in §7. |

## 11. Work units

The remaining work, after slice 1 (#237). Each row becomes one skein node. Rows on `macos/HeronMac/**` share a scope, so they run in order through their dependencies. Gates outside this repo's checks stay in the row's text: Agent Link `verify-p2` on `main` before P3-3 (D1), Agent Link U9, U10 and U13 before P3-6, and the §3.4 CPU and battery budget, which is measured by hand on the owner's Mac (it needs `sudo powermetrics`) and recorded in this doc before P3-3 and P3-5 merge.

| id | what to build | scope (one dir glob) | depends on | check (shell command that exits 0) | model role |
|---|---|---|---|---|---|
| PS-2 | Slice 2 core (§10.2): `tool_end.decision`; self-model grants, session grants, undone runs and the `learned` event; observed-preference proposals with D2's evidence rules; "Delete history"; per-agent personas (`persona_id` = a `NamedAgent.id`) with no voice field (§3.2); a test that a spoken persona change asks at the desk under `Policy::spoken` in every mode (§5.4 item 2) | `src/**` | none | `env -u OPENROUTER_API_KEY cargo test --locked --lib && cargo clippy --locked --all-targets -- -D warnings && env -u OPENROUTER_API_KEY bash eval/require-tests.sh --lib -- tool_end_carries_decision self_model_reports_grants_and_undone_runs proposal_needs_three_signals_over_two_days observed_change_never_applies_without_owner tainted_session_contributes_no_evidence delete_history_removes_versions policy_identical_across_personas spoken_persona_change_always_asks` | feature, refactoring: sonnet high |
| PS-eval | The §2.2 copy-rule eval set (scored, not gating, until stable over 20 runs; D7), with its evaluator audited before its scores are trusted | `eval/persona/**` | PS-2 | `genesis audit-evaluator eval/persona/genesis.yaml --suite behavioral` | judgment and prose: opus high |
| P3-3 | Mac states (§3.1): `acting`, `refused` from `tool_end.decision`, `listening` and audio `speaking` on Agent Link's menu-bar signals, the outside-content mark, Reduce Motion, battery, thermal and occlusion rules, the CI "no frames drawn" test (§3.4 step 6). Starts only after Agent Link `verify-p2` passes on `main` | `macos/HeronMac/**` | PS-2 | `swift test --package-path macos/HeronMac && grep -rq 'func test_actingOnMutatingToolStart' macos/HeronMac/Tests && grep -rq 'func test_refusedFromToolEndDecision' macos/HeronMac/Tests && grep -rq 'func test_listeningFollowsMenuBarSignal' macos/HeronMac/Tests && grep -rq 'func test_speakingFollowsPlaybackWhenLinkOn' macos/HeronMac/Tests && grep -rq 'func test_outsideContentMarkInEveryState' macos/HeronMac/Tests && grep -rq 'func test_settledLooksScheduleNoAnimation' macos/HeronMac/Tests` | feature, refactoring: sonnet high |
| P3-4 | Personas and history in the Mac app (§3.2, §5.3): per-agent personas, the core-owned look and the one-time `avatarStyle` migration, "How Heron has changed" with diff and reset, the Tone section, the app-copy word test (§2.2) | `macos/HeronMac/**` | P3-3 | `swift test --package-path macos/HeronMac && grep -rq 'func test_appCopyClaimsNoFeelings' macos/HeronMac/Tests && grep -rq 'func test_personaHistoryDiffAndReset' macos/HeronMac/Tests && grep -rq 'func test_avatarStyleMigratesOnce' macos/HeronMac/Tests` | feature, refactoring: sonnet high |
| P3-5 | Data-only style packs drawn by `Canvas` (§3.3, D3): manifest schema, import validation, one optional still per state, badges and the outside-content mark always on top | `macos/HeronMac/**` | P3-4 | `swift test --package-path macos/HeronMac && grep -rq 'func test_packOutsideSchemaRejected' macos/HeronMac/Tests && grep -rq 'func test_packCannotHideBadges' macos/HeronMac/Tests && grep -rq 'func test_packMissingStateFallsBack' macos/HeronMac/Tests` | feature, refactoring: sonnet high |
| P3-6 | Spoken persona changes from `Owner`-verdict turns, each through the approval card at the desk, and "Heron recognises you" copy (§5.4 item 2, §7). Starts only after Agent Link U9, U10 and U13 merge | `src/**` | PS-2 | `env -u OPENROUTER_API_KEY cargo test --locked --lib && cargo clippy --locked --all-targets -- -D warnings && env -u OPENROUTER_API_KEY bash eval/require-tests.sh --lib -- owner_verdict_persona_change_asks_at_desk talk_session_persona_change_refused` | hardest tasks: opus high |
| verify | Full gate on the merged branch (P3-6 is gated separately: it ships only if Agent Link's identity work ships, and each phase works alone, §7) | `**` | PS-eval, P3-5 | `env -u OPENROUTER_API_KEY cargo test --locked && cargo clippy --locked --all-targets -- -D warnings && swift test --package-path macos/HeronMac && genesis audit-evaluator eval/persona/genesis.yaml --suite behavioral` | feature, refactoring: sonnet high |

--------------------------------------------------------------------------------

*Drafted with Hark*

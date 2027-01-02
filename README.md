# Heron

[![CI](https://github.com/fernandogarzaaa/HERON-Project/actions/workflows/ci.yml/badge.svg)](https://github.com/fernandogarzaaa/HERON-Project/actions/workflows/ci.yml)

A personal AI agent that runs on your own Mac, with a full command-line interface. Written in Rust. macOS is the only qualified platform. Windows and Linux builds exist, but they are unqualified: the security checks, risk notice and task tests cover macOS only.

![Heron asking permission before writing a file](docs/screenshots/mac-approval.png)

Heron reads and writes files, runs commands, searches and reads the web, keeps long-term memory about you, manages your tasks, and runs reminders and recurring jobs on a schedule — with every action gated by a permission system and recorded in an audit log.

**Heron is free, and you bring your own AI.** AI usage runs on your own account with a provider, through an AI tool you are signed in to, such as Claude Code or Codex, or your own API key. That provider's price, limits and terms apply. Heron includes no AI credits. A model that runs on your own computer needs no provider account.

## What makes it different

| | |
|---|---|
| **Local-first** | One process, one SQLite file in `~/.heron`. No account, no telemetry, no server. Conversations go to the AI model you choose. Web search and page fetches are on from the start and send the query or address to the search service or the site; you can turn them off by asking Heron, or under Settings › Abilities in the browser app. Things you switch on send what they need to the service involved: a remote embedding model (the text being remembered), Telegram (your messages and Heron's replies), an email or calendar account you connect (your sign-in, to your own provider), and any app you connect on the Plugins page or through MCP. |
| **Uses the CLI you already pay for** | The main way to connect a model is a CLI you are already logged in to, such as Claude Code or Codex. Heron never reads the CLI's login, and runs the CLI with its own tools off, inside a sandbox on macOS. Any OpenAI-compatible endpoint works too: OpenRouter, OpenAI, or a model running entirely on your machine (Ollama, LM Studio), with automatic retry and fallback models. |
| **Memory that works offline** | Hybrid retrieval (SQLite FTS5 keyword search + vector similarity, fused and weighted by importance and recency). Embeddings are computed locally with no API call; a remote embedding model is optional. Near-duplicates are merged, and credentials are redacted before anything is stored. |
| **Safety you can reason about** | Every tool call is classified (safe / network / write / exec / dangerous / forbidden) and checked against the permission mode and your allow/deny rules. Catastrophic commands are blocked in every mode. File writes are checkpointed and undoable. Fetches cannot reach localhost or your LAN. |
| **Outside content restricts what happens next** | Telling a model to ignore instructions hidden in a web page or email is known not to be reliable, so Heron does not rely on it. Once such content has entered a conversation, anything that changes state needs your approval, whatever the mode or your allow rules say, and so does anything that could carry your data out: fetching a web address that was not already in the conversation word for word (data can ride in the path or host name as easily as in a query), calling a connected app's tool, or scheduling a job to run later. Facts saved from then on are held as unconfirmed. Unattended runs do not do these things; they keep them for you to approve. The restriction applies in read-only mode too, follows sub-agents and survives reopening the conversation. |
| **Commands run in a sandbox** | On Linux (bubblewrap) and macOS (Seatbelt), every command the agent runs is confined by the operating system: it can change files only in your working folder and temporary folders, and cannot read Heron's own data or your `.ssh`, `.aws` and similar folders, whatever the command line says. Builds, tests, git and the network work as usual. |
| **It does not install packages that do not exist** | Before `npm install`, `pip install`, `cargo add` and their like run, Heron looks each package up in its public registry. A name that does not exist stops the command, so a package the model invented and an attacker registered later never lands. An install asks every time and names the packages. See [docs/slopguard.md](docs/slopguard.md). |
| **It cannot quietly reconfigure itself** | Writes to Heron's own folder (settings, permission rules, skills, memory, keys) always need your approval. Saving a skill always shows you the full text first. Tools from connected apps are fingerprinted when you first connect them; if an app later changes its tool descriptions, every use needs approval until you accept the change. |
| **Memory you can inspect and trust** | Facts are never overwritten: a corrected fact retires the old version, which is kept as history and no longer recalled. Facts picked up from email, calendar, documents or observation are marked unconfirmed, never become part of your profile, cannot replace something you said, and wait for your confirmation under Memory. |
| **Keys in the OS credential store** | API keys, the email app password, calendar links and the Telegram token go to the macOS Keychain or Windows Credential Manager (an owner-only file on Linux). Never the config file, database, logs, or the environment of commands it runs. |
| **Several jobs on one project at once** | A conversation can have its own copy of a git project (a worktree on its own branch), so several can work on the same project without getting in each other's way. The project does not change until you look at the changes and bring them in. You can also save them as a commit, publish the branch as a pull request, or throw the copy away and still get it back from git. `heron run --copy "..."` starts one and `heron copy` lists them. See [docs/features/project-copies.md](docs/features/project-copies.md). |
| **Claude Code or Codex in the lead** | Choose for each bot or conversation who leads the work: Heron, Claude Code or Codex, always with Heron's tools and approvals. Name a command that has to pass before the work counts as done. See [docs/features/harnesses.md](docs/features/harnesses.md). |
| **Checks its own work** | When Heron builds a web page it can start the project, open the page, click and type on it, and read the script errors and failed requests before it says it is done. The page opens in a fresh browser that reaches only that project's own servers. See [docs/features/check-own-work.md](docs/features/check-own-work.md). |
| **Watches web pages** | Tell Heron to act when a page changes, says something, or its price drops. Checks use no AI model, and what a page says never decides what Heron does. See [docs/features/page-watches.md](docs/features/page-watches.md). |
| **Looks after its pull requests** | After it opened a pull request, Heron can work on the checks that fail, the review comments and the conflicts, and merge it when everything passed. You choose for each pull request whether it may send fixes and whether it may merge. See [docs/features/pull-requests.md](docs/features/pull-requests.md). |
| **Ready-made jobs, and sharing** | Start a job from the Jobs page, or send a job or a bot to someone as a file. The file carries no accounts, permissions or memories, and one from someone else shows every step before you add it and asks before every change. See [docs/features/share.md](docs/features/share.md). |
| **Your other computers** | Add a Mac mini or a server once, and Heron can run commands and change files there over your own `ssh`. Nothing is installed on it, and each command asks first. See [docs/features/other-computers.md](docs/features/other-computers.md). |
| **Keep working while you are away** | One switch keeps a plugged-in Mac awake and Heron running after you close the window, and bot teams go on after a restart. See [docs/features/keep-working.md](docs/features/keep-working.md). |
| **Bots while your computer is off** | Put a second Heron on a Linux server of your own. It opens no port to the internet, keeps its keys encrypted, and starts again by itself. See [docs/features/cloud-bots.md](docs/features/cloud-bots.md). |
| **Moves with you** | One encrypted file carries your conversations, memory, agents and settings to another Mac ([how it works](docs/features/backup.md)) |
| **Uses websites for you** | Heron can drive a real browser already on your computer (Chrome, Edge, Chromium or Brave): open pages that need JavaScript, follow links, fill in forms and press buttons. It uses its own browser profile inside the Heron folder, never yours, so it has none of your logins unless you sign in there (set `browser_visible = true` to see and use its window). Reading and following links is treated like fetching a page; typing and pressing buttons is treated like running a command and asks first, always once a page's content is in the conversation. Passwords already in a field are never shown to the model, downloads are off, and internal addresses are refused. |
| **Knows what it costs** | A Usage page shows tokens used today and this month, what is left of the limits you set, where the month is heading at the recent pace, and a breakdown by model (plus your remaining OpenRouter credit, if that is your provider). Heron paces itself: with a quarter of the allowance left it takes fewer steps and answers briefly; near the end it uses its cheapest model and stops everything it does on its own. It never refuses to answer you. With a cheaper model configured, short simple requests go to it and anything that turns out to need real work moves to the main model part-way. No extra model call is spent deciding any of this. `heron usage` prints the same figures. AXIOM, the built-in token saver, is on by default for every provider ([how it works](docs/axiom.md)). |
| **From your phone** | Connect a Telegram bot in Settings › Phone and talk to Heron while your computer is on. It answers exactly one chat — the one that sent the pairing code shown in the app. The code lasts 5 minutes, and pairing again has to be confirmed on the Mac. See [docs/features/easy-setup.md](docs/features/easy-setup.md). A phone turn uses the stricter of the desktop mode and that channel's ceiling (ask by default, and never yolo), so a yolo desktop still asks before a shell command. High-risk actions and anything after outside content still have to be approved at the Mac. `/stop` halts a reply. `/status`, `/pending` and `/mute` do not repeat message content. Results of scheduled work are forwarded unless the chat is muted. |
| **Spending is capped** | Work Heron starts on its own (suggestions, preparing, taking over, reflection) has a daily token allowance (150,000 by default). Reminders you scheduled always run. |
| **You can see what it did** | Each action appears on a track beside the reply, and in a permanent activity log. |
| **Extensible** | Connect services such as Notion, Linear and GitHub, and add plugins, on the Plugins page ([how it works](docs/features/plugins.md)); connect any MCP server to add tools; drop Markdown files in `~/.heron/skills` to teach procedures; Heron can also *serve* its memory and tasks to other MCP apps. |
| **Aware in the background** | While it is open, Heron watches your working folder and keeps a local journal (file names and times only — never contents, never secrets). From it Heron knows what you changed recently, your focus areas this week, your git branch and your usual hours, so "pick up where I left off" just works. Optionally it reflects on what it saw a few times a day and remembers the conclusions. Everything is visible, pausable and erasable on the Awareness page. It also learns from conversations: facts about you and *how* you like recurring tasks done. |
| **Gets to know you first** | On first launch Heron walks you through onboarding: tell it about yourself, let it look around this computer, and connect your notes, calendar (any private ICS link) and email (read-only IMAP with an app password). Everything is indexed locally so the agent can look things up; a separate "Learn from it" step, which you trigger, sends excerpts to your model to extract lasting facts about people, projects and commitments. Any source can be disconnected, which also forgets everything indexed and learned from it. |
| **A personality you own** | How Heron behaves and speaks lives in one plain file, written as behaviours ("lead with the answer", "no closing offers") rather than adjectives. Edit it in Settings, or just say "be more casual" in a conversation: Heron proposes the change and you approve it. One click puts it back. |
| **Nothing is lost while you are away** | When unattended work (a reminder, a watch, a take-over) reaches a step that needs your approval, Heron does not do it and does not give up: the step waits in a "Waiting for you" list, the rest of the job carries on, and you can run exactly that step later with one click. |
| **Automations that do not need the AI every time** | Ask Heron to "automate" a recurring job and it builds a list of fixed steps — fetch a page, check a condition, loop over files, tell you — shows you the outline, and saves it once you approve. From then on the steps run as plain code through the same permission checks as everything else; the AI model is called only by steps that need judgment. A job that would otherwise cost tokens every morning costs nothing, and does the same thing every time. Each run is recorded step by step, and you can run one on demand. |
| **Reacts to events, not just the clock** | Besides times ("daily 08:00"), jobs can fire when something happens: "when notes/*.md changes", "when an email arrives from Maria". Mail that sets off a job is outside content, so such a job can prepare and report but cannot act without you. Watches can be told to speak up only when something needs you. |
| **Today at a glance** | The home screen shows what needs you today — calendar, due and overdue tasks, new mail, things waiting for approval — assembled locally with no AI model involved, with a one-click "Prep my day". |
| **Per-ability switches and a kill switch** | Each ability can be set to ask as usual, never ask, or never allow. One switch (or `/pause` from your phone) stops everything Heron does on its own. |
| **A log that cannot be quietly edited** | The activity log is append-only at the database level and every entry is hash-chained to the one before, so any alteration or removal is detected (`heron audit`). |
| **Proactive, at the level you choose** | Heron uses what it has noticed and learned to offer work it could take off your hands. Four levels: only when asked (default) · suggest · prepare ahead (read-only groundwork, waiting for you) · take over (it does the work itself, limited to creating and editing files in your folder; no commands, nothing outside the folder, nothing risky; every change undoable from its own conversation). Declined offers teach it what not to suggest, and raise the bar for the next one; it waits for a lull rather than interrupting you mid-task; staying silent is a valid outcome. |
| **Try it with no key** | Demo mode (`base_url = "demo"`, or "Try the demo first" in the app) gives canned replies but performs real actions, so you can try approvals, memory and reminders before connecting a model. |
| **Scheduling built in** | "Remind me tomorrow at 9", "every 2h", or cron. Unattended runs are read-only by default; you can grant a single job more (edit files, run commands) when you create it. The agent can never grant itself authority, and risky actions are always refused when nobody is there to approve them. |

## Install

Heron is qualified on macOS. The Windows and Linux builds are unqualified. After installing, follow [Getting started on a Mac](docs/getting-started-mac.md): it takes you from choosing an AI account to a first reply. The installers below check the download against the published checksums before installing anything.

**macOS** (Apple silicon and Intel, macOS 14 or later; the qualified platform)

To build it yourself (needs Rust and Xcode 15.3 or later), run this from the repository root, then drag `dist/Heron.app` onto Applications:

```bash
./packaging/macos/build-app.sh --unsigned
```

That build has an ad-hoc signature, not a notarized one, so macOS may ask you to allow it the first time, under System Settings › Privacy & Security. The `Heron-macos-universal.dmg` on the release page is signed and notarized and opens with a normal double-click.

The v0.4.4 files, named as the release workflow publishes them:

- [Heron-macos-universal.dmg](https://github.com/fernandogarzaaa/HERON-Project/releases/download/v0.4.4/Heron-macos-universal.dmg)
- [Heron-Setup-windows-x64.exe](https://github.com/fernandogarzaaa/HERON-Project/releases/download/v0.4.4/Heron-Setup-windows-x64.exe)
- [Heron-windows-x64.zip](https://github.com/fernandogarzaaa/HERON-Project/releases/download/v0.4.4/Heron-windows-x64.zip)
- [Heron-linux-x64.tar.gz](https://github.com/fernandogarzaaa/HERON-Project/releases/download/v0.4.4/Heron-linux-x64.tar.gz)
- [SHA256SUMS.txt](https://github.com/fernandogarzaaa/HERON-Project/releases/download/v0.4.4/SHA256SUMS.txt)

The v0.4.4 one-line installer downloads the macOS or Linux asset above and checks it:

```bash
curl -fsSL https://raw.githubusercontent.com/fernandogarzaaa/HERON-Project/v0.4.4/scripts/install.sh | sh
```

**Windows** (10 or 11, 64-bit; unqualified)

```powershell
irm https://raw.githubusercontent.com/fernandogarzaaa/HERON-Project/v0.4.4/scripts/install.ps1 | iex
```

Or download [Heron-Setup-windows-x64.exe](https://github.com/fernandogarzaaa/HERON-Project/releases/download/v0.4.4/Heron-Setup-windows-x64.exe) and run it (no administrator rights needed), or unzip [Heron-windows-x64.zip](https://github.com/fernandogarzaaa/HERON-Project/releases/download/v0.4.4/Heron-windows-x64.zip) anywhere and open `Heron.exe`.

**Linux** (x86_64; unqualified)

```bash
curl -fsSL https://raw.githubusercontent.com/fernandogarzaaa/HERON-Project/v0.4.4/scripts/install.sh | sh
```

Then connect a model. The main path is a CLI you already use: install Claude Code or Codex, log in inside the CLI itself (for example `claude auth login`), then open Heron, which looks for it (or pick it as the provider in Settings). The Tier 1 CLIs and their login commands are in [docs/cli-providers.md](docs/cli-providers.md#tier-1-clis). On first launch Heron shows the risk notice, then walks you through the rest: tell Heron about yourself, and connect what you like. An API key, or the built-in demo, which needs no key, also works.

Notes:
- On Windows and Linux, Heron keeps its earlier behaviour and shows no risk notice. Windows binaries are unsigned and SmartScreen may require More info → Run anyway; Windows also has no command sandbox.
- The window is the Mac app. Windows and Linux packages are the command-line tool.
- Your data lives in the `.heron` folder in your home folder. Uninstalling Heron leaves it in place.
- To remove Heron: on a Mac, turn off **Launch Heron at login** in Settings › General if you turned it on, then drag it out of Applications. Or use "Add or remove programs" or delete `%LOCALAPPDATA%\Programs\Heron` (Windows), or run `~/.local/share/heron/install.sh --uninstall` (Linux).

### Build from source

Needs [Rust](https://rustup.rs). On Linux install `pkg-config` and `libssl-dev`.

```bash
./packaging/macos/build-app.sh
```

```bash
powershell -ExecutionPolicy Bypass -File packaging\windows\build.ps1
```

```bash
./packaging/linux/build.sh
```

Command line only, on any system:

```bash
cargo install --path .
```

## Using it

```text
heron                     interactive chat in the current folder
heron -c                  continue the last conversation
heron run "summarize README.md"        one request, then exit (piped text is included, as outside content)
heron serve               the app in your browser + scheduler
heron daemon              scheduler only
heron init                write a commented starter config
heron doctor              check configuration, connectivity and the database
heron providers           list model providers (HTTP and CLIs) with install and login status
heron backup              save a complete copy of your data (also in Settings)
heron restore <file>      put a saved copy back; what is there now is saved first
heron eval                measure memory retrieval quality (offline, built-in test set)
heron eval --spec FILE    score a structured eval from recorded outputs
heron eval --diff A B     baseline-vs-candidate regression diff
heron eval --calibrate F  judge agreement, precision, recall and Cohen's kappa
heron memory | tasks | schedules | inbox | audit | sessions | runs
heron run --copy "..."    the same, in a new copy of this git project
heron copy                the copies: show, save, update, bring-in, publish, discard
heron dry-run <id>        what each step of a saved automation would do, with nothing done
heron undo-run <id>       put back the files one run wrote or edited
heron changes [--undo N]  what Heron changed in the last 30 days, and taking a change back
heron usage               tokens used, what is left, and where the month is heading
heron egress              recent outbound network destinations
heron crash-reports       reports of Heron's own crashes: list, show, on, off, delete; off until you turn it on, never sent
heron meeting save | list | show     keep a meeting transcript and read it back
heron channel pair | status          pair Slack, Discord or Teams with this computer
heron service install | uninstall | status   keep the scheduler running after you quit (macOS login item)
heron mcp-serve           expose memory and tasks to other apps over MCP
```

Global flags: `-C <folder>` (working folder), `--mode readonly|ask|auto|yolo`, `--model <id>`.

In chat: `/help`, `/new`, `/resume <id>`, `/memory [query]`, `/forget <id>`, `/tasks`, `/schedules`, `/mode <m>`, `/undo`, `/tokens`, `/compact`. Ctrl-C stops a running reply.

## Permission modes

| Mode | Reading in the working folder | Reading elsewhere in your files | Memories, tasks, reminders | File changes in the working folder | Commands | Acting on websites or other apps | Risky actions | Reading secrets |
|---|---|---|---|---|---|---|---|---|
| `readonly` | allowed | asks | refused | refused | refused (read-only commands allowed) | refused | refused | asks |
| `ask` (default) | allowed | asks | allowed | asks | asks (read-only commands allowed) | asks | asks | asks |
| `auto` | allowed | asks | allowed | allowed | allowed | asks | asks | asks |
| `yolo` | allowed | allowed | allowed | allowed | allowed | allowed | allowed | asks |

Reading a file outside the working folder asks first, in every mode except Yolo.

This is new in v1: earlier versions let every mode read anywhere. "Elsewhere in your files" means the rest of your home folder, other users' folders and external drives; system and temporary folders are read without asking, as before. When you approve such a read you can choose once, this conversation, or always for that folder. In Yolo, these reads ask again once outside content has entered the conversation. Some places are never read in any mode, and no approval opens them: Heron's own folder, your CLIs' login folders, the Keychain, and your browser, Mail, Messages and Safari data.

Two rules apply in every mode, `yolo` included, and no rule in the config switches them off:

- **After outside content** (a web page, an email, a document, a connected app's output) has entered a conversation, anything that changes something, and anything Heron composes and sends out (a search query, an address it built, a form, a connected app's arguments), needs your approval. Only addresses you typed yourself are opened without asking. "Allow searches for this conversation" lets research continue, and only an "Always allow" given on such a request ends the question.
- **Catastrophic commands** (wiping the disk or home folder, formatting drives) are refused outright.

The whole table, cell by cell, is a test (`permissions::tests::the_decision_table`). The threat model and what is still open are in [docs/engineering](docs/engineering/).

"Risky" means destructive or hard to undo (`rm -r`, `sudo`, `git push --force`, piping downloads into a shell…), touching credentials (`.ssh`, `.env`, key files), or writing outside the working folder. A small set of catastrophic commands (wiping the disk or home folder, formatting drives) is refused in every mode, including `yolo`.

Every request has an **Always allow** button, also for risky actions, paying and saved logins. The card says what it covers, and a risky one asks you to confirm first. See [Always allow](docs/features/always-allow.md). The rules you write in the config never cover risky actions:

```toml
[permissions]
allow = ["shell:git *", "shell:cargo *"]
deny  = ["shell:*curl*"]
```

## Automations

An automation is a job made of fixed steps. You normally get one by asking ("every morning, check this page and tell me if the tickets are back"), but the format is simple enough to read:

```json
[
  {"id": "page",  "do": "tool", "tool": "web_fetch", "args": {"url": "https://example.com/tickets"}, "retry": 1},
  {"id": "check", "do": "if", "condition": "{{ steps.page.out }} not contains \"sold out\"",
   "then": [{"id": "tell", "do": "notify", "title": "Tickets", "text": "They are back: {{ steps.page.out | lines | first }}"}]}
]
```

| Step | What it does |
|---|---|
| `tool` | Calls one of Heron's tools (files, commands, web, memory, tasks, connected apps), with optional `retry`. A step that fails, or a command that ends with an error, stops the automation |
| `ask` | One answer from the AI model, no tools |
| `agent` | A full agent run, for a step that needs both judgment and tools |
| `if` | Chooses between `then` and `else` steps |
| `for_each` | Repeats steps over a list (`{{ item }}`, `{{ index }}`), with a cap |
| `set`, `notify`, `stop` | Work out a value, tell you something, end the run |

Values pass between steps through templates such as `{{ steps.page.out | lines | limit(3) | join(", ") }}`, with `{{ trigger.event }}`, `{{ today }}`, `{{ now }}` and `{{ weekday }}` also available. Templates are deliberately not a programming language: dotted paths and a fixed list of filters (`lines`, `json`, `first`, `last`, `len`, `trim`, `lower`, `upper`, `join`, `limit`, `default`), with no code evaluation of any kind. A value that does not exist is an error, never a silent blank. Conditions support `contains`, `not contains`, `==`, `!=`, `>`, `<`, `>=`, `<=`, `is empty`, `is not empty`, joined with `and` / `or`.

Before you rely on one, use **Dry run** in Schedules (or `heron dry-run <id>`). It lists every step with its inputs filled in, says which would go ahead, which would wait for you and which would be refused under that job's own permissions, and marks the steps a run would never get to. Nothing is run, written or sent. Where a step depends on what an earlier one returns, it lists both ways it could go.

Safety is the same as everywhere else in Heron: each tool step goes through the permission checks, a step that needs approval while you are away waits in "Waiting for you", content from the web or email restricts what later steps may do, and an automation cannot change Heron's own skills, personality or automations. The design is informed by workflow tools such as n8n (steps, branching, loops, retries, run history) but shares no code with them; there is no visual editor and no code step, by choice.

## Configuration

`~/.heron/config.toml` (create a commented starter with `heron init`; the desktop app edits it from Settings). Set `HERON_HOME` to move the data folder.

```toml
[llm]
base_url = "https://openrouter.ai/api/v1"
api_key_env = "OPENROUTER_API_KEY"
model = "anthropic/claude-sonnet-5.5"
fallback_models = ["openai/gpt-5.5"]
fast_model = "anthropic/claude-haiku-5.5"   # background work: summaries, learning

[mcp.servers.files]
command = "npx"
args = ["-y", "@modelcontextprotocol/server-filesystem", "/Users/me/Documents"]
read = ["/Users/me/Documents"]
write = ["/Users/me/Documents"]
```

A stdio server runs inside the operating-system sandbox. It can read its own program, its working folder and the folders named in `read`, and it can change its working folder and the folders named in `write`. Heron's own data, private keys and other refused paths stay closed. On macOS, Heron will not start the server without that sandbox. A server that stops is started again on the next call, at most three times in ten minutes; if it comes back with different tools, they are not used until you have accepted the change and restarted Heron. `max_calls`, `max_calls_per_window` and `max_output_bytes` hold for it when you set them.

The API key is read from the environment, or from the OS credential store when saved from the app (macOS Keychain, Windows Credential Manager; an owner-only `~/.heron/secrets.json` on Linux). It is never written to the config, the database, the logs, or passed to commands the agent runs.

### Signing in with a CLI (the main setup path)

The main way to connect a model is a local CLI you are already logged in to,
billed through your own subscription. Two CLIs are Tier 1 in v1: Claude Code
(`claude-cli`) and Codex (`codex-cli`). OpenCode (`opencode-cli`) is
**not configured or tested yet in v1**: it passed the containment check, but
its task gate has not been run, so it is labelled experimental. The rest
(Antigravity, Cline, Cursor, Grok Build, Copilot, Qwen, Gemini, Pi, fx, Kiro,
Muse, Goose, or a custom CLI) are labelled experimental too. Not all of them
bill through a subscription: Gemini and Qwen take API keys.

Log in inside the CLI itself (`claude auth login`, `codex login`, ...). Then
run `heron providers` to check install and login status, and set `[llm]
provider` in the config (for example `provider = "claude-cli"`) or
`HERON_PROVIDER=codex-cli`, or pick the provider in the Mac app's Settings.
Heron never reads a CLI token. On macOS it runs the CLI with its own tools
off, in a run folder outside `~/.heron`, with an allowlisted environment,
inside its own sandbox, and keeps its own tool loop, permissions and audit on
top. Without the sandbox, Heron won't start a CLI on macOS. Cline and Goose
are the exception on tools: their headless modes can't turn their own tools
off, so they only run when you explicitly set `cli_allow_agent_tools = true`,
and then they run their own tool loop outside Heron's permissions and audit,
still inside the sandbox. Tier 1 versions, login steps, costs and the full
containment rules: [docs/cli-providers.md](docs/cli-providers.md). The
design copies the Hermes `claude-subscription-directsdk` plugin and T3
Code's provider drivers.

### Skills

Put `~/.heron/skills/<name>.md` (or `<name>/SKILL.md`) with an optional first block:

```markdown
---
description: Write my weekly status update
---
1. Read notes/week.md ...
```

Only the name and description go in the prompt; the body is loaded when needed.

> **Known risks.** Heron has known security gaps that the owner reviewed and accepted, listed in plain language in [docs/ACCEPTED_RISKS.md](docs/ACCEPTED_RISKS.md). Read them before you install. On macOS, Heron shows the same list before your first conversation and runs nothing until you accept it.

## Architecture

```text
src/
  agent.rs        agent loop: prompt assembly, streaming, tool gating, sub-agents, compaction
  llm.rs          OpenAI-compatible streaming client, retries, fallback
  memory.rs       hybrid retrieval, offline embeddings, dedupe, automatic learning
  permissions.rs  risk classification, modes, rules, path sandbox, SSRF guard, parked approvals
  sandbox.rs      operating-system sandbox for commands (bubblewrap, Seatbelt)
  persona.rs      the editable character file
  store.rs        SQLite: sessions, memory (FTS5), tasks, schedules, inbox, audit, checkpoints
  schedule.rs     cron + natural time expressions
  workflow.rs     automations: fixed steps, templates, conditions, run records
  sources.rs      onboarding and context sources: about-you, computer, documents, calendar, email, learning
  mail.rs         read-only IMAP client and message decoding
  telegram.rs     phone gateway with pairing, remote approvals and /stop
  browser.rs      drives an installed browser (Chrome DevTools Protocol): open, read, click, type
  eval.rs         built-in memory retrieval evaluation
  embed.rs        optional local neural embedder (feature `neural`)
  mcp.rs          MCP client and server (stdio)
  tools/          files, shell, web, memory/tasks/reminders/skills
  server.rs       local HTTP API + UI (loopback only, per-launch token)
  ambient.rs      background observer: activity journal and derived awareness
  app.rs          wiring, settings, scheduler, observer and reflection loops
  main.rs         command-line application
assets/index.html legacy web interface served by `heron serve`
```

## Development

```bash
cargo test
```

```bash
cargo run --example mock_llm -- 8089
```

```bash
HERON_BASE_URL=http://127.0.0.1:8089/v1 HERON_API_KEY=x HERON_HOME=/tmp/heron-dev cargo run -- run "hello"
```

The mock server is a tiny OpenAI-compatible endpoint that drives real tool calls, for working on the agent without a model account.

## Measured, not claimed

```bash
heron eval
```

runs a built-in, deterministic test of the memory retrieval layer: 30 facts, 34 questions worded differently from the facts (including misspellings), and 4 facts that later change.

| | Built-in (default) | With the neural model (`heron eval --neural`) |
|---|---|---|
| Right fact ranked first | 28 / 34 (82%) | 31 / 34 (91%) |
| Right fact in the top three | 30 / 34 (88%) | 33 / 34 (97%) |
| After a fact changed, current version ranked first | 4 / 4 | 4 / 4 |
| After a fact changed, retired version still recalled | 0 / 4 | 0 / 4 |

The built-in column is the same on every system. The neural column was also the same (31 and 33 of 34) on the Linux, macOS and Windows build machines in the latest run; the model's arithmetic is not guaranteed to be bit-identical on every processor, so a question either way is possible elsewhere.

The built-in method needs nothing and tolerates misspellings, but misses questions that share no words with the answer ("what is her job" → "landscape architect"). The neural model (all-MiniLM-L6-v2, run locally; the approach comes from the ADAM project) fixes those but is not typo-tolerant on its own, so Heron fuses both with keyword search. It is an optional build feature (`cargo build --features neural`; on Linux this needs glibc 2.38 or newer, for example Ubuntu 24.04) and a switch in Settings; the model (about 23 MB) is downloaded once, on first use. The test suite fails if the default numbers regress. This measures retrieval only — not a model's reasoning, and not Heron against other agents.

Platform verification: every pull request, and every push to the main and release branches, runs the test suite on Linux, macOS and Windows machines (see the CI badge). A pull request builds and tests the Mac and iPhone apps when it changes something they use. Only macOS is qualified for the research preview; Windows and Linux are built and tested but unqualified.

## Known limits

- Commands run in an operating-system sandbox on Linux (when bubblewrap is installed) and macOS, but not on Windows. The sandbox limits where commands can write and hides Heron's data and your key folders; it does not restrict the network. Where there is no sandbox, risk classification of commands is pattern-based and should be treated as a convenience, not a boundary: the real protections there are approvals and the outside-content rule.
- The outside-content rule is per conversation and coarse: it does not track which specific data came from where, and files you downloaded and then ask Heron to read are not treated as outside content. A page that lists many addresses could still be used to signal a few bits by which one is fetched. HERON's web-fetch/search client now disables inherited HTTP(S)/ALL_PROXY settings by default to keep the connect-time internal-address check effective, including redirects. If your network requires a **trusted proxy**, explicitly set `HERON_TRUST_WEB_PROXY=1` before starting Heron; the proxy then resolves target hosts and **must enforce its own internal-address/metadata SSRF restrictions**. `HERON_ALLOW_LOCAL_FETCH=1` is a separate, more permissive local-fetch override; `0`, `false`, or an empty value no longer enable it.
- Telegram turns are capped by a per-channel ceiling (ask by default, never yolo). Only the settings on the computer change it, in the browser app. High-risk actions and anything after outside content are still approved at the Mac, not from the phone.
- The Telegram gateway was tested against a stand-in for Telegram's API, not the real service. Messages pass through Telegram's servers. It works only while Heron is running on your computer.
- [Talking and calls](docs/features/voice-calls.md) and the [iPhone app](docs/features/phone.md) are included. The iPhone app comes through the App Store and needs a paired computer that is on. There is no Android app.
- Heron does not send email itself: it opens a filled-in draft. It writes to a calendar only on a paired iPhone, after you say yes. Connected apps were tested against a stand-in service, not yet against the real ones.
- Browser control needs Chrome, Edge, Chromium or Brave to be installed. It reads pages as text and a numbered list of controls (no screenshots or vision), sees only the top page (not embedded frames), lists at most 80 controls, and does not upload or download files. It has been tested against a local test site with a real browser, not against the public web's sign-in walls and bot checks.

- Email through IMAP is read-only with an app password (Gmail, iCloud, Fastmail, Yahoo); only the 60 most recent inbox messages are indexed, as text excerpts. Google and Microsoft 365 sign-in (read-only mail and calendar) is an OAuth beta that is still under review and needs an app registration built in; see [docs/oauth-integrations.md](docs/oauth-integrations.md).
- Calendar: repeating events are moved to their next occurrence for daily, weekly, monthly and yearly rules; multi-day patterns such as "every Tue and Thu" are approximated from the first occurrence, and other time zones are read as local time.
- Facts learned from email, calendar and documents come from content other people wrote. They are stored with lower importance than what you say directly and the extraction prompt treats the content as data, but a deliberately misleading email could still plant a wrong fact; review Memory from time to time.
- To have Heron bring you tasks to approve, choose **Bring me tasks** on Today. You pick what it may look at (email, calendar, open tasks, unfinished code, unfinished AI sessions) in Settings › Connections. With a subscription login as the model, Heron waits until you let it use that login unasked.
- Learning from conversations is on by default. It needs a real model and spends tokens on your own provider account. To turn it off, clear **Learn about me from conversations** in Settings, or set `auto_memory = false` under `[agent]` in `~/.heron/config.toml`.
- Proactive suggestions, "take over" and memory suggestions from activity also need a real model and spend tokens; they are off until you turn them on.
- How Heron compares with Hark Pro, Muse, Grok Bot, Dots and Claude Duet, including where it is behind, is in [docs/COMPARISON.md](docs/COMPARISON.md). It is a comparison from public sources, not a measured benchmark.
- Model routing decides from the request's length and wording, not its meaning, so it will sometimes send a request to the wrong model; a wrong "simple" guess is corrected after two steps, a wrong "needs the main model" guess just costs more.
- Real-model testing so far is narrow: two free models through OpenRouter, on a handful of tasks (creating and reading files, remembering something and recalling it in a later conversation, setting reminders, summarising a page that carried a hidden instruction, approving a change in the app, and routing a simple and a harder request to different models). Other providers, long conversations, the background features above and unattended jobs have not been run against a real model.

- Web search uses DuckDuckGo's HTML page, which can change or rate-limit.
- On Linux, saved keys are protected by file permissions only (no desktop keyring integration yet).
- Scheduled jobs run only while the app, `heron serve`, or `heron daemon` is running.

## License

Heron is free to use, at home and at work. Its source code is public so that anyone can read it, but it is not open source. The [license](LICENSE) lets you use Heron, read the code, and build or change it for yourself. Selling it, publishing your own version, or using its code in something you publish needs written permission.

- Versions already published under Apache 2.0, up to and including 0.4.1, stay under [Apache 2.0](LICENSE-APACHE).
- Parts made by others keep their own licenses: [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

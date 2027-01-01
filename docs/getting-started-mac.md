# Getting started on a Mac

This guide takes you from a Mac without Heron to a first reply in which Heron
used one of its tools. Plan on up to 30 minutes with a subscription, most of it
installing and logging in to a CLI, and less with an API key.

Heron v1 is a **research preview**. Read the
[accepted risks](ACCEPTED_RISKS.md) before you start; Heron shows you the same
list and won't continue until you accept it.

## What you need

Heron is free and includes no AI credits. AI usage runs on your own account with
the provider.

- A Mac with macOS 14 (Sonoma) or later.
- An AI account. You need one of the two below.

## 1. Choose your AI account

- **A subscription you already have:** Claude Pro or Max (Claude Code), or
  ChatGPT Plus, Pro or Team (Codex). Heron uses it through the provider's own
  CLI, which you install and log in to here. See [CLI providers](cli-providers.md)
  for the full list and what each costs.
- **An API key** from a provider such as OpenAI, Anthropic or OpenRouter. You pay
  for what you use. You need no CLI: go to [Install Heron](#2-install-heron) and
  paste the key during setup.
- **A model on your Mac,** with [Ollama](https://ollama.com) or
  [LM Studio](https://lmstudio.ai). Free and private, but slower and less able. See
  [Use a model that runs on your Mac](features/easy-setup.md#use-a-model-that-runs-on-your-mac).

For a subscription, you need Node.js and npm. If `npm --version` prints nothing in
Terminal, install Node first (for example `brew install node`).

This guide uses Claude Code. For Codex, use the install and login
commands from the [Tier 1 table](cli-providers.md#tier-1-clis) instead.

1. Open Terminal and install Claude Code:

   ```sh
   npm install -g @anthropic-ai/claude-code
   ```

2. Log in. This opens your browser; finish the login there.

   ```sh
   claude auth login
   ```

3. Check the version:

   ```sh
   claude --version
   ```

   Heron is tested with Claude Code `>=2.1.327, <3.0.0`. A version outside
   that range still works, but Heron asks you first (see
   [Messages you may see](#messages-you-may-see)).

## 2. Install Heron

No v1 release has been published yet, so build the app from source for now.
You need Rust and Xcode 15.3 or later.

1. From the repository root, run `./packaging/macos/build-app.sh --unsigned`.
2. Drag `dist/Heron.app` onto **Applications**.
3. Open Heron from Applications. This build has an ad-hoc signature, not a
   notarized one, so the first time macOS may ask you to allow it under
   System Settings › Privacy & Security.

When the preview is released, you'll download `Heron-macos-universal.dmg`
from the [releases page](https://github.com/fernandogarzaaa/HERON-Project/releases)
instead. That build will be signed and notarized and open with a normal
double-click.

## 3. Follow Heron to your first job

The first time Heron opens, it takes you through five short steps.

1. **Say hello.** Type what Heron should call you, and what you would like to call
   your main bot. The bot starts as "Heron", and you can pick a name or type your
   own; Continue keeps it as it is. The app itself stays Heron. You can change the
   bot's name later in Settings › Heron.
2. **Read the risks.** The research-preview risk notice lists each accepted risk
   by its ID (R-1 in this version) and tells you whether the sandbox is on. Read
   it, then accept it. Heron runs nothing until you do: no chat, no schedules,
   no phone messages. If the notice changes in a later version, Heron shows it
   again. In a terminal, `heron` shows the same notice and asks y/n.
3. **Connect an AI.** Heron finds the logged-in Claude Code or Codex on its own
   and checks its version. An app that is missing can be installed from here.
   You can also paste an API key instead: Heron checks it and picks a model.
   With Ollama or LM Studio running, its models show up here too.
   Limit what it may spend in Settings › Usage.
4. **Your first job.** Pick one, or type your own: plan your week, make sense of
   a folder, or write a first draft. Heron shows what it does and asks before it
   saves the result as a file in your working folder. You can skip this.
5. **What's next.** Connect email and calendar, pair your iPhone, dress Heron,
   or add a second bot. None is needed. What you leave stays on Today until you
   do it or put it away.

The job is an ordinary conversation, so you find it in the sidebar afterwards.
To see the steps again, open Settings › General and choose **Run setup again**.
Nothing is reset.

## Choose which features to use

At the end of setup, open **Feature tour**. You can replay it from **Help → Feature
Tour** or **Settings → General**. In the browser, use **Feature tour** in the sidebar
or in Settings. Choose a goal or use **Next** to see them in order.

- To ask about a document, start with **Search my files**. The tour explains which
  text can go to your model and where to remove a folder.
- To limit model use, open **Choose AI and costs**. Review the account and spending
  limits. AI runs on your own provider account. Heron includes no credits.
- To change what your assistant learns from chats, open **Review memories**. In
  **Settings → General**, use **Learn about me from conversations**. Turning it off
  stops automatic suggestions from new chats. Review or remove saved facts in
  **Memory**. Folder activity has its own setting.
- To review actions first, open **Control actions**. Check the current mode and what
  changes when you allow more automation.

Browsing the guide leaves your choices alone. If a setting is **Unknown**, open its
controls to check it. You can skip the tour and come back at any time.

## Check what Heron has noticed

Open **Settings → Connections → Awareness**. In the browser, open **Awareness**.
These choices work independently.

- **Awareness** records file names and change times in the working folder, plus
  the timing of saved chat activity. It does not record your screen or typing.
  Use **Refresh** to check the last folder scan, new changes and saved activity.
  A partial scan can miss changes. Files with older dates may also be missed.
- **Suggest memories from activity** lets your model review file and folder
  names, the Git branch and earlier Awareness memories, including suggestions
  awaiting review. This can use paid tokens on your own provider account.
  Heron includes no AI credits. Leave this off for local activity counts only.
  Review pending and confirmed memories in **Memory**.
- For work suggestions, select sources and turn on **Bring me tasks to approve**
  on the Mac or **Suggest work** in the browser. Selecting AI sessions also
  requires session discovery. Turning off the last source stops new suggestions.

A scan, a model attempt and a saved memory have separate counts or dates. A check
can succeed without finding anything new. If the status is paused, waiting for
background work or out of date, check it again after resuming. Turn Awareness
off to stop recording. To remove its activity and memories, including confirmed
ones, choose **Clear Awareness activity** on Mac or **Clear activity and related
memories** in the browser. Your original files and chats stay in place.

## 4. Ask for something else

Type in the box on Today or at the bottom of Chat and press Return, or press
**Talk** (Control-Option-T from any app) and say it. **Find Your Way Around** in
the Help menu shows this and what each page is for. For example, type:

> List the files in my working folder.

Heron uses its `list_dir` tool and replies with the list. The activity track
beside the reply shows the tool call, the provider and the CLI version.

Your working folder is `~/Heron` unless you choose another one in Settings.
Heron reads and changes files there; it treats the rest of your Mac more
carefully, as the next section explains.

## What Heron asks before doing

When you add a folder or turn on **Search across this Mac and connected
accounts**, you allow indexing within that scope. See [Choose the scope on
Mac](features/ask-my-files.md#choose-the-scope-on-mac) for the differences.
A direct request to open a file follows your separate action permissions.

Check your mode in **Settings → Permissions**.

- **Inside the working folder,** Heron reads without asking. Writes and
  commands ask in Ask mode, the default.
- **Elsewhere in your home folder,** and on other users' folders or external
  drives, a read asks, in every mode except Yolo. When you approve, you choose
  **once**, **this conversation**, or **always for this folder**. You can
  revoke a folder in Settings.
- **Files that look like secrets,** such as `.env` files, keys and credentials,
  ask in every mode, the working folder included.
- **Some places are never read:** Heron's own folder (`~/.heron`), your CLIs'
  login folders, the Keychain, and your browser, Mail, Messages and Safari
  data. No approval opens them.
- **After outside content enters a conversation,** such as a web page, an email
  or a calendar entry, anything that changes something or sends data out asks
  first.

Shell commands run inside macOS's sandbox. They can read the working folder,
system folders, the toolchain folders builds need, and folders you granted, but
not the rest of your home folder. A command that tries gets an error that tells
the model to use `read_file`, which can ask you.

## macOS privacy prompts

macOS protects some folders, such as Desktop, Documents and Downloads, and
asks before an app reads them. Heron's CLI and the commands it runs are child
processes of Heron, so expect macOS to show these prompts as coming from
**Heron**, even when Heron's CLI or a shell command touched the folder.

- **Allow** if you asked Heron to work with files in that folder.
- **Don't Allow** if you didn't expect it. Heron then can't read that folder,
  and the read fails with an error.
- You can change your answer later in **System Settings → Privacy & Security →
  Files and Folders**.

Which prompts appear on a given Mac hasn't been recorded yet. Your answer to a
macOS prompt doesn't replace Heron's own approvals: Heron still asks before
reading outside the working folder.

## Messages you may see

| Message | What it means | What to do |
| --- | --- | --- |
| "Claude Code (subscription) is logged out: run `claude auth login`" | The CLI's login has expired or was removed. | Run the command in Terminal, finish the login in your browser, then send your message again. |
| "claude-cli reports version 3.0.0, which Heron has not been tested with…" | The CLI updated to a version Heron hasn't been tested with. Nothing has run through it. | Continue with this version from the prompt, or install a tested version. Heron asks again when the version changes. |
| "Claude Code (subscription) is not installed…" | Heron can't find the CLI. | Install it (step 1), or set its path in Settings. |
| "the sandbox is off, so Heron won't run Claude Code (subscription)" | The macOS sandbox is turned off, so Heron refuses to start CLIs and shell commands. | Turn the sandbox back on: remove `HERON_SANDBOX=off`, or set `[agent] sandbox = "auto"`. |
| "Another Heron is running your schedules and phone connection" | A `heron serve` you started yourself is already running. | Nothing. The app works normally; the other process keeps running your schedules. |
| "the working folder is inside …, which Heron never reads" | The working folder you chose is inside a folder Heron never reads. | Choose another working folder in Settings. |
| "Waiting for you: … needs the model" in the inbox | A schedule or other unattended job waited instead of using your subscription. | Run it now from its page, or allow unattended use (`allow_unattended_subscription = true` under `[llm]`). See [Subscriptions and cost](cli-providers.md#subscriptions-and-cost). |

## Next steps

- Name the agent, pick an avatar and a theme in Settings.
- Read [Agents, model accounts and teams](features/agent-teams.md) to put
  several AI models on one task.
- Rehearse an interview, a pitch or a hard talk in the [Practice room](features/practice.md).
- Read [Agents in video calls](features/calls.md) to send an agent to a meeting.
- Read [CLI providers](cli-providers.md) to switch to Codex, or to
  use a second account.
- Read the [accepted risks](ACCEPTED_RISKS.md) again before pairing Telegram.

AI use runs on your own provider account. No credits are included.

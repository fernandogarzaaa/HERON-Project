# Sandbox choices and unrestricted mode

Heron works inside limits you set in **Settings › Permissions**. From tightest to
loosest:

| Choice | What Heron does |
|---|---|
| Read only | Looks and searches, changes nothing. |
| Ask first | Asks before it writes, sends or runs anything. |
| Auto | Works in its folder on its own and asks before anything risky. |
| Don't ask | Rarely asks: for secrets, and after it has read outside content such as a web page or an email. Commands stay in the sandbox. |
| **Unrestricted mode** | Keeps the approval checks listed below. Commands run without the sandbox. |

## Giving Heron more room, without unrestricted mode

- **Other folders Heron may work in.** Heron reads and changes files there as it
  does in its working folder, and so do its commands. Secrets such as `.env`, git
  hooks and Heron's own data stay protected. Your whole home folder or a whole disk
  can't be added; choose a folder inside it. This also counts for your phone, chat
  apps, scheduled jobs and bots. A conversation that works in its own copy of a
  project (a git worktree) has none of these folders, so it can't change the original.
- **Let Heron ask to run a command outside the sandbox.** Some builds and tools
  can't run inside it. Heron asks in every mode, and shows the command, until you press
  “Always allow” for that program on such a card.
  Once you say yes, nothing holds that command back: it can read your keys and
  passwords, and change Heron's own data and settings, even turn on unrestricted
  mode. What it prints counts as outside content. Off until you switch it on.
- **Network from the sandbox** and **Allowed hosts**: which addresses a command may
  reach.

In `config.toml` these are `work_folders`, `ask_outside_sandbox`, `egress` and
`egress_allow` under `[agent]`.

## Unrestricted mode

With it on, Heron does what a task needs almost without asking you, in conversations
you type on the computer it runs on. Its commands run without the sandbox, with your own
environment, and can do everything your account on the computer can. That includes
reading keys and passwords in files.

**The risks**

- A web page, a file or an email that Heron reads could trick it into doing harm,
  and nothing would stop to ask you. In every other mode Heron asks once it has read
  such content. This is the biggest risk.
- A task you [showed Heron once](show-once.md) runs without asking, its practice run
  too. In every other mode it asks before commands, sends and anything hard to undo.
- Undo covers files Heron changed with its own tools and in your working folder. It
  can't bring back everything a command changed, or anything that was sent.
- Turning the mode off doesn't undo what was changed while it was on. A command could
  have changed Heron's own rules and settings, or added a program that starts by
  itself.

By default the mode ends after four hours. The Mac and browser show the end time
reported by the computer. The mode you had selected takes over again when time is
up. Unrestricted mode is unavailable when Heron runs as a server.

Keep a backup of what matters, and turn the mode off when you're done.

**Turning it on.** In the Mac app, Settings › Permissions › Unrestricted mode. You
read what changes, tick a box and confirm with Touch ID or your Mac's password.
Without the Mac app, set `unrestricted = true` under `[permissions]` in `config.toml`
and start Heron again. A red line stays at the top of the Mac window
while the mode is on. A paired iPhone shows the time left. It checks again when the mode
changes and when the scheduled time arrives. If it cannot confirm the change,
retry the check or look at the Mac. The phone cannot turn this mode on or off.

**Turning it off.** Press **Turn off** in that line, or choose any permission mode.
Heron in a terminal that is already open follows with your next message.

Heron's own tools can't turn it on, nor can your phone, a chat app or another
computer. The Touch ID check is the Mac app's, though. A program that runs as you
outside Heron's sandbox can change Heron's settings, as it can change any of your
files, and so could switch this on.

### What still holds

- macOS asks for its own permissions, such as the camera, your calendar or
  controlling another app, and protects its system files.
- Commands that would wipe a disk or your whole home folder are blocked when Heron
  recognizes them.
- Your "never" rules refuse and your "ask me first" rules ask.
- A bot’s proposal to add a teammate needs your approval on the Mac. So do
  connected financial tools that place orders, transfer money or withdraw
  funds. A paired iPhone cannot approve these requests.
- Heron asks before it presses a button it recognizes as buying or paying, and before
  each use of a login you saved. This holds for its browser and for working in your
  apps, not for what a command does.
- Heron asks before it looks through the camera, changes its own character or code, or
  changes its own settings in a way that gives it more room.
- Heron's file tools don't open its own data folder. A command could, because
  nothing holds commands back.
- Installing a package that doesn't exist is refused, since someone else could
  register that name.
- Spending limits apply, and the activity log records everything.
- Your phone, chat apps, shared rooms, spoken requests, scheduled jobs, work Heron
  starts by itself, messages passed on from someone else, [jobs and bots someone else
  wrote](share.md), other programs that use Heron, and bots with limits of their own
  keep the rules of the mode you chose before. Connected tool servers and AI programs
  Heron starts keep their own sandbox.

AI use runs on your own provider account. No credits are included.

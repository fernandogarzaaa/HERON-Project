# Sandbox choices and unrestricted mode

Heron works inside limits you set in **Settings › Permissions**. From tightest to
loosest:

| Choice | What Heron does |
|---|---|
| Read only | Looks and searches, changes nothing. |
| Ask first | Asks before it writes, sends or runs anything. |
| Auto | Works in its folder on its own and asks before anything risky. |
| Don't ask | Rarely asks: for secrets, and after it has read outside content such as a web page or an email. Commands stay in the sandbox. |
| **Unrestricted mode** | Doesn't ask, and commands run without the sandbox. |

## Giving Heron more room, without unrestricted mode

- **Other folders Heron may work in.** Heron reads and changes files there as it
  does in its working folder, and so do its commands. Secrets such as `.env`, git
  hooks and Heron's own data stay protected. Your whole home folder or a whole disk
  can't be added; choose a folder inside it. This also counts for scheduled jobs
  and for bots.
- **Let Heron ask to run a command outside the sandbox.** Some builds and tools
  can't run inside it. Heron asks every time, in every mode, and shows the command.
  Off until you switch it on.
- **Network from the sandbox** and **Allowed hosts**: which addresses a command may
  reach.

In `config.toml` these are `work_folders`, `ask_outside_sandbox`, `egress` and
`egress_allow` under `[agent]`.

## Unrestricted mode

With it on, Heron does what a task needs without asking you, in conversations you
type on the computer it runs on. Its commands run without the sandbox, with your own
environment, and can do everything your account on the computer can.

**The risks**

- A web page, a file or an email that Heron reads could trick it into doing harm,
  and nothing would stop to ask you. In every other mode Heron asks once it has read
  such content. This is the biggest risk.
- Undo covers files Heron changed with its own tools and in your working folder. It
  can't bring back everything a command changed, or anything that was sent.

Keep a backup of what matters, and turn the mode off when you're done.

**Turning it on.** In the Mac app, Settings › Permissions › Unrestricted mode. You
read what changes, tick a box and confirm with Touch ID or your Mac's password.
Without the Mac app, set `unrestricted = true` under `[permissions]` in `config.toml`
and start Heron again. A red line stays at the top of the window while it is on.

**Turning it off.** Press **Turn off** in that line, or choose any permission mode.

Nothing else can turn it on: not Heron itself, not something it reads, not your
phone, a chat app or another computer.

### What still holds

- macOS asks for its own permissions, such as the camera, your calendar or
  controlling another app, and protects its system files.
- Commands that would wipe a disk or your whole home folder are blocked when Heron
  recognizes them.
- Your "never" rules refuse and your "ask me first" rules ask.
- Heron asks before it looks through the camera, changes its own character, or
  changes its own settings in a way that gives it more room.
- Heron's file tools don't open its own data folder. A command could, because
  nothing holds commands back.
- Installing a package that doesn't exist is refused, since someone else could
  register that name.
- Spending limits apply, and the activity log records everything.
- Your phone, chat apps, shared rooms, spoken requests, scheduled jobs, work Heron
  starts by itself, other programs that use Heron, and bots with limits of their own
  keep the rules of the mode you chose before. Connected tool servers and AI programs
  Heron starts keep their own sandbox.

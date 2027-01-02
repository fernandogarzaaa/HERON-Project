# Keep working while you are away

Turn on **Settings › General › Keep working while I'm away** in the Mac app, and Heron goes on with your
agents, bot teams and schedules after you close its window. It costs nothing, and everything stays on your
Mac. Use it on the Mac you work on, or on a second one that stays on at home.

While it is on:

- **The Mac stays awake** as long as it is plugged in. The screen can turn off. On battery the Mac sleeps as
  usual, and Heron says so.
- **Heron stays in the menu bar**, so closing the window does not end it.
- **Heron opens again after a restart**, once you sign in to the Mac.
- **A bot team that a restart or sleep cut off goes on by itself.** After sleep it waits for the network first. The chat says so, and the bots check what is already
  done before they repeat a step. A team you stopped stays stopped.
- **Research that Heron sent off in the background** starts again after a restart, and goes on when a
  usage limit is over. See [Agents and teams](agent-teams.md#research-in-the-background).

## What it needs

- Power, and an open lid on a MacBook. A closed MacBook sleeps, unless it is plugged in and uses an external
  display.
- Heron open. Quitting it stops agents and teams until you open it again. Schedules go on after you quit if
  **Settings › General › Keep schedules running after I quit** is on: a small helper without a window runs them. It
  can't show notifications or reach your iPhone, so look in the Inbox for what it did.
- Someone signed in. After a restart, a Mac waits at the sign-in screen, and Heron cannot start before that.
- For schedules, and for teams after a restart, on a Claude, ChatGPT or other subscription: "Let schedules use a
  subscription login" in Settings › AI accounts. Without it they wait for you, and Heron notifies you the first time a
  job waits. A one-time reminder stays under Schedules until you press "Run now". An API key needs nothing more.

## What does not change

- Steps that need your OK still wait for it. A job that stops at one notifies you that it is waiting for your yes,
  and your iPhone is asked. Once you approve a step later, what came of it is written into its conversation, where
  you and Heron both see it. A team that goes on by itself follows the mode for background work in
  Settings › Permissions, even if you left Heron in a freer one, until you write in its chat.
- "Pause Heron" still holds everything that Heron would start by itself, teams after a restart included.
- A team goes on by itself after a restart at most three times a day. After that it waits for you, so that work which brings
  Heron down cannot start over for ever.
- An ordinary conversation that a restart cut off in the middle of a reply waits for your next message.

Without the Mac app, set `keep_working = true` under `[agent]` in `config.toml`. Teams then go on after a
restart, on a [Linux server](cloud-bots.md) too. Keeping the computer awake is up to you there.

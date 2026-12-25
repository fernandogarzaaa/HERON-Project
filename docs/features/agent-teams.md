# Agents, model accounts and teams

The Agents screen (web and Mac) holds three things: the model accounts Heron can
use, your named agents, and team chats where several bots work on one task.

## Model accounts

A model account is a provider, a model, and a way to pay for it:

- **A subscription**, through the provider's own command-line app (Claude Code,
  Codex, Antigravity and the others in [CLI providers](../cli-providers.md)).
  Sign in starts the app's own login command and shows its page. Heron passes on
  the code you paste and never sees the token. "Use a separate sign-in" gives the
  account a login folder of its own, so two accounts of one provider can live
  side by side.
- **An API key**, for the listed providers or any OpenAI-compatible address. The
  key goes to the system's password store and is never shown or sent back.
  "Connect with an API key" takes the key alone: Heron asks the provider for its
  models, picks a good one for a middling price, has it answer once, and saves the
  account. A key that does not work is not saved, and a key that plainly belongs to
  another provider is not sent. If Heron had no model yet, it uses this one from
  then on (`POST /api/accounts/key`).

API keys are paid for by use. You can [limit what they may cost](spending-limits.md),
for each bot and in total.

## Agents

Each named agent has an identity of its own: who it is ("Careful code reviewer"),
a personality, what it is good at, and how it works. Write your own or start from
one of five ready-made ones and change what you like. The identity goes with the
agent into every conversation. On a team, the other bots are told who it is and
what it is good at, so the lead can hand out tasks to fit. An identity shapes how
an agent works and speaks. It never changes what the agent may do: the permission
ceiling does that.

Each named agent can run on its own account and model. With none chosen it runs
on the provider and model in Settings. An account an agent uses cannot be
removed until the agent uses another.

A new agent gets a voice no other agent has, and you can
[talk to it by its name](talk-and-share.md). The list says whether its model can
see pictures and hear recordings.

Each agent also has a look, and you can watch them all work in [the office](office.md).

## Teams

Pick two to four bots (agents, accounts, or the model in Settings), say what they
should do, and start. Heron opens a chat that all of them write in.

**Roles.** There are four: lead, builder, reviewer and researcher. Heron gives
them out from published benchmark scores (`src/team/benchmarks.json`, each with
its source and the day it was read) and from its own check, eight short questions
that code marks, which you start with "Test its skills". The screen shows the
scores behind each choice, and you can change any role. The reviewer is never the
builder. A model with no score is treated as average.

**How they work.** The lead splits the goal into tasks, each bot does its own, and
the reviewer passes or returns the builder's work. Heron, not a model, decides
whose turn it is from the task list. A bot can use sub-agents for its part. The
team works until it is done, needs you, or reaches a limit (30 turns or 1.5
million tokens).

**You are in the chat.** Write at any time and the team reads it at its next turn.
Start with `@Name` or `Name,` to ask one bot. Pictures, recordings and documents you attach
reach every bot, each in the form its model takes
([Talk and share](talk-and-share.md)). Stop halts all of them. Leaving the chat does
not stop the team. If Heron restarts, the team waits for your next message, or goes on by itself with
[Keep working while I'm away](keep-working.md) on.

**The same rules apply.** Every bot is held to the permission mode, the sandbox
and its agent's ceiling. An action that needs your OK shows in the team chat with
the bot's name. When one bot reads outside content, all of them count as having
read it. The whole run is one entry to undo.

**Limits.** When an account reaches its usage limit, another account on the
computer stands in, the chat says so, and the bot returns to its own account once
the limit is over.

**Its own copy of the project.** Tick "Work in its own copy of a project" when
you start a team, and pick the project's folder. The whole team gets one
[copy of the project](project-copies.md), so several teams can work at once and
your files stay as they are. The copy belongs to the team chat: look at the
changes there and bring them in, or use `heron copy` with the chat's id. It
starts from the last commit, and Heron says in the chat when files you have not
committed are missing.
If a copy can't be made, the team does not start and you are told why.

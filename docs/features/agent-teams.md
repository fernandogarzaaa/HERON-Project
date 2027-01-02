# Agents, model accounts and teams

The Agents page (browser and Mac) has your agents, a box to give them work, and the
AI accounts they run on.

## The page

**What do you want done?** Write it down and Heron picks who does it: your main agent, one
agent whose job fits, or a team. It says who does what before you start, and "Change" lets
you pick others. The choice comes from fixed rules about each agent's job, name and
instructions, so no model is asked and nothing starts by itself. In the menu you can also
choose the team yourself, ask several AIs the same question, or name one agent.

**Your agents.** Each card shows who it is and what it is doing now: ready, working, stopped
on a problem, or waiting for your yes. Click a card for its profile. There you choose its AI
provider and its model, which are saved at once. Below that are its name and character, how
it works, what it may do, its look and voice, who leads its work and what checks it, and its
latest conversations.

- Your main agent has a profile too. It can answer with any account you connected, except one
  with a separate sign-in. A key that was only in Settings is kept as an account first, so you
  can go back (`POST /api/accounts/main`).
- "Tell Heron what to change" takes your words, such as "be stricter about tests", and shows
  the old and the new text. Nothing changes until you press "Use it". A change made this way can
  make an agent ask more often, never less.
- When you add an agent, describe who you need and Heron fills in the form, or start from one of
  the 13 templates. It is added when you press the button.

**Recent group work** lists team chats and second opinions together.

**AI accounts** are behind "Manage": the ones you connected, the apps with a subscription found on
this computer, and a field for an API key.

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

Wherever you choose a model, the menu lists what your key or account offers, the
newest first when the provider gives dates. The button beside it asks for the list
again. Models that only make pictures or sound are left out. You can type any other
name, also when the list can't be read (`POST /api/accounts/models`). The key goes
only to the provider it belongs to. A subscription can't list its models, so Heron
offers the names it knows.

API keys are paid for by use. You can [limit what they may cost](spending-limits.md),
for each bot and in total.

### When an account can't answer

If the account a conversation runs on can't answer, Heron sends the same request to
the next account you connected, until one answers. You see the answer, not an error.
This covers a refused or expired key, no credit, a usage limit, a provider that is
down, slow or out of reach, a model that no longer exists, and a sign-in that ended.
It holds for Heron and every bot, in chats, calls, scheduled jobs and Telegram.

- The conversation keeps its own account. Heron tries it again after a minute, or
  after 15 minutes when you have to repair something, or when its limit ends. A new
  key is tried at once.
- Another company's account goes first, and a model of your own last.
- The account that answers gets the conversation and what you shared with the message,
  in the form its model takes.
- Only accounts you connected take part, each with its own key at its own address. A
  key Heron found in the environment is never switched to.
- If a model of your own can't answer, one on this computer or elsewhere on your
  network, only another model of your own may.
- [Spending limits](spending-limits.md) hold after a switch. A limit of yours that
  stops the chosen model stops the reply.
- Work nobody asked for uses a subscription only when you allowed that.
- A reply that already began is not started again by another model. You see that it
  was cut off.
- With `[inherit] on_limit = "ask"`, a usage limit is not passed over by itself.
  Teams pick the stand-in for a bot at its limit themselves.

The activity log says which account answered and why (`model.switch`), and Settings
and the Agents screen show what is wrong with an account. When none works, Heron says
in one sentence what to fix. To turn this off, use the switch in
Settings under Model, or set `switch_accounts = false` under `[llm]`. A stand-in may be paid by
use where your own choice was a subscription.

## Agents

Choose a name for your main bot during setup or change it in Settings.
You can address it with that name. Names and calling names must be distinct
even when only capitalization differs. The built-in address `@Heron` still works.
Your spending report, year in review and second opinions use the name you chose.
Team notices on the Mac and iPhone show the current name. Renaming the bot
leaves your chat history and team members’ names intact. In the browser,
Jobs, Awareness, page watches, Today, Focus and Activity use the name you chose.
So do Mac memory review, iPhone Pages and the greeting in a paired Telegram chat.
The app and its permissions still use the product name Heron.

You can answer a suggestion just once. If you approve it twice, you return to the
same conversation. Refresh Today if another window already answered it. If the
computer cannot save a rule, the card stays open. If you dismiss a card through
the API with a note and the note fails to save, the response tells you that the
dismissal took effect. Check Memory before adding the preference again.

Mac and iPhone get the same starter list. Pick a template to fill in a name,
look and identity. Your computer applies its instructions and limits. If a name
is already taken, the apps can suggest a numbered name. You can still type your own.

Each named agent has an identity of its own: who it is ("Careful code reviewer"),
a personality, what it is good at, and how it works. Write your own or start from
one of 13 templates and change what you like. The identity goes with the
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

A conversation belongs to the agent it is with. On Mac, opening it picks that agent
above the message box, so your reply stays there. Pick another one to start a new
conversation with it, or begin a new conversation with `@Name`.

Archiving an agent takes it off the list. "Archived agents" brings it back with its rules,
limits, look and character, and its conversations are its own again. If its account or its
cloned voice is gone by then, it uses the usual one. "Delete for good" can't be undone. An
agent you make again under an old name starts fresh. It doesn't get the conversations or
jobs of the one you archived.

The conversations of an agent you archived or deleted stay, and you can still ask about them.
Heron answers there, but it can't change or run anything. Start a new
conversation when you want something done.

Each agent also has a look, and you can watch them all work in [the office](office.md).

## All your agents in one chat

Every agent knows who else is on the team: the name of each one, what it is and what it is
good at. So you can command all of them from a chat with your main agent, on the Mac, the
iPhone and in the browser:

- "Ask everyone what they would change about this plan."
- "@Mango and @Lux: check the two reports."
- "@Mango water the beds" stays in this chat too, and your main agent hands it on.

Your main agent gives each one its part and tells you what each answered. Parts that only need
reading, searching or research on the web are done at the same time, up to four at once, and your
main agent gets all the reports together to check and combine. It does the same with helpers of its
own, without a name, when a big question splits into parts. Work that may change something still
goes one after another.

An agent works as itself, on its own account and model, and its use counts against its own
spending limit. It sees the part it was given and what you shared with that message (pictures,
recordings, documents), not the whole chat. It keeps no memory of the job for a chat of its own
later, unless it saved a note: the answer stays in the chat you asked in.

- Nothing gets looser. An agent is held to its own ceiling and rules, and to those of the
  agent that asked it. In a chat with a read-only agent, the ones it asks can only read.
- A permission card names the agent that asks. "For this conversation" then holds for that agent's part
  only. "Always allow" is your own rule and holds for every agent, unless that agent must always ask.
  A request you answer later, when the work is over, offers only this once in such a chat.
### Research in the background

For research that takes longer, Heron can send agents off and keep the chat free, so you can go on
talking about something else. Each works in a conversation of its own. When all of them have ended,
Heron checks the reports against each other and gives you one answer in the chat. Ask there how it is
going, or to stop one.

- It is for reading and research only, and it is started from a chat at your computer. What holds for
  agents that look things up, below, holds here too, and so do the limits of the chat that sent them.
- At most three work at once, and two on the same model account, so your own chats keep room on it.
  Up to six can be unfinished in one chat.
- With [Keep working while I'm away](keep-working.md) on, research that a restart cut off starts
  again, and research that hits a usage limit goes on when the limit is over. It is started at most
  three times. Without the setting it stops, and the report says why.
- Pictures and documents you shared with the message don't go along to the background.
- If Heron may not use a subscription on its own (the switch in Settings), you get a notification
  and the answer waits until you ask for it.

### What agents may do

- An agent that only looks something up can't change a file, run a command, use the browser or a
  connected app, or hand work on, in any permission mode. What it thinks should be changed is in its
  report.
- Agents at work at the same time ask you one after another, each in its own name. What one of them
  reads on the web counts as outside content for all of them.
- Near a [spending limit](spending-limits.md) they wait for each other, so together they go over it
  by no more than one agent would. Stopping the reply stops all of them.
- A job for a place or a call to join is the agent's own. An agent that was handed work can't split it
  into pieces, because those would run as your main agent.
- An agent never changes Heron's settings, also when your main agent hands it the work.
- A bot that someone else made works only in a chat of its own. It isn't told about your
  other agents.

To talk with one agent alone, choose it in the app or start a new chat with `@Name`. For a longer
job that agents plan and check together, start a team.

## Teams

When a teammate starts a turn from another client, the Mac shows who is working.
**Stop** applies to that run. Switching conversations while you wait for a response
doesn’t stop the conversation you open.

Pick two to four bots (agents, accounts, or the model in Settings), say what they
should do, and start. Heron opens a chat that all of them write in.

**Roles.** There are four: lead, builder, reviewer and researcher. An agent whose job
fits a role is preferred for it. Beyond that, Heron gives
them out from published benchmark scores (`src/team/benchmarks.json`, each with
its source and the day it was read) and from its own check, eight short questions
that code marks, which you start with "Test its skills". The screen shows the
scores behind each choice, and you can change any role. The reviewer is never the
builder. A model with no score is treated as average.

**How they work.** The lead splits the goal into tasks, each bot does its own, and
the reviewer passes or returns the builder's work. Heron, not a model, decides
whose turn it is from the task list. When work is sent back, the next bot is told why. A bot can use sub-agents for its part. The
team works until it is done, needs you, or reaches a limit (30 turns or 1.5
million tokens).

**You are in the chat.** Write at any time and the team reads it at its next turn.
Start with `@Name` or `Name,` to ask one bot. Pictures, recordings and documents you attach
reach every bot, each in the form its model takes
([Talk and share](talk-and-share.md)). Stop halts all of them. Leaving the chat does
not stop the team. If Heron restarts, the team waits for your next message, or goes on by itself with
[Keep working while I'm away](keep-working.md) on. A turn that was cut off is taken again,
so your request is not lost.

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

AI use runs on your own provider account. No credits are included.

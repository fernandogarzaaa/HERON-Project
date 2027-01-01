# Second opinion

Ask several AIs the same question. They answer on their own, read each other's
answers and argue, and Heron shows you where they still disagree.

## Asking

- **A new question:** Agents › Second opinion › Ask several AIs. Tick two to four.
- **An answer you already have:** press **Second opinion** under Heron's newest
  answer in a chat. One to three other AIs answer the same question without seeing
  Heron's answer first. Heron's answer takes part and is not asked for again.

You can ask your model accounts, your named agents and the model Heron is set to.
Heron suggests AIs on different models. The same model asked twice tends to make
the same mistakes, and Heron says so when you pick it twice.

## What it costs

It takes several calls to AI models, where one answer takes one. Before you start,
Heron shows how many, the likely cost and the most it should cost. It counts towards
your [spending limits](spending-limits.md): one that would probably go over a limit
does not start. If a limit is reached on the way, you keep the answers so far.

The most it should cost includes a second try at the comparison by another AI, at that
AI's price.

If one of the AIs cannot answer, Heron says why and goes on with the others. No other
account answers in its place.

You choose how long they argue: not at all, one round (the usual) or up to two. It
ends early when nobody disagrees. One second opinion runs at a time, and you can
stop it.

## What you see

- The answer that holds up best.
- Each point they disagree on, who says what, and what would settle it.
- What they agree on, and who changed their mind.
- Every answer in full.

One of the AIs writes the comparison, and Heron says which. While they argue, the
AIs see letters instead of names, so none of them defends a brand.

AIs can agree and still be wrong. Check what matters.

**Talk about it with Heron** puts the comparison into the chat it came from, or into
a new one.

## What the AIs get

The question, and in a chat the last question and Heron's answer to it, but not the
rest of the chat. They cannot search the web, open your files or use any tool, so
ask Heron itself about things that need those. A command line program that keeps tools of
its own, such as Goose or Cline, can't take part. Every AI you tick receives the text,
which means every company behind them does.

A chat in which Heron read a password or key can't be sent to other AIs. Team chats
have their own reviewer and don't offer this.

Heron keeps the newest 50, encrypted like your chats. One that belongs to a chat is
deleted with it.

## API

| | |
|---|---|
| `POST /api/opinions/plan` | who would take part and the cost; asks nobody |
| `POST /api/opinions` | starts one: `question`, `members`, `session_id`, `rounds` (0 to 2) |
| `GET /api/opinions`, `GET /api/opinions/{id}` | the list, and one with its progress |
| `POST /api/opinions/{id}/stop` | stops it |
| `POST /api/opinions/{id}/chat` | puts the comparison into a chat |
| `DELETE /api/opinions/{id}` | deletes it |

`members` are written as for [bot teams](agent-teams.md): `{"agent": "ID"}` or
`{"account": "ID"}`. A plan without members shows whom Heron suggests.

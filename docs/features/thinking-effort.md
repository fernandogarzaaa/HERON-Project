# Thinking harder on hard questions

Heron already sorts every request into quick, everyday or hard before it calls a model, from the
words alone. That choice now also sets how much the model thinks.

| The request | Effort sent |
|---|---|
| Hard (asks to debug, refactor, design, compare in depth, or carries code or a long brief), typed by you, in a conversation with no outside content | `high` |
| A short question that needs no tools, in the first messages of a conversation | `low` |
| Your token allowance is nearly used up | `low` |
| Everything else | nothing, the model's own default |

The level holds for every step of that turn.

## What it will not do

- Words from a web page, a file, a call, another bot, a schedule or a helper never raise effort.
  Only a turn you typed yourself can, the same rule that guards the deep model.
- It never raises effort when the allowance is low.
- With `routing = "off"` in `[agent]`, every request goes out as before.
- It is sent only to Claude models that take the setting (Opus 4.5 and later, Sonnet 4.6 and later,
  Haiku 5.5, Fable). If a server refuses it, Heron sends the step again without it and stops
  sending it until Heron restarts. Other providers get no effort setting yet.

## What it costs

More thinking means more output tokens and a slower answer on hard turns. Changing the level also
makes the provider read the conversation again at the full price for that turn instead of the
cached price, once when a hard turn starts and once on the turn after it. That is why `low` is used
only while a conversation is short.

## Not measured yet

Whether `high` solves more hard tasks on a given model, and what it adds to the bill, is a question
for the Heron Score (`bash eval/score.sh compare`), run once with and once without. Until that
round exists, treat this as a mechanism and not as a proven gain.

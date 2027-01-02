# Thinking harder on hard questions

This is **off by default**. To switch it on, set `thinking_effort = "auto"` under `[agent]` in
Heron's config file. There is no switch in Settings yet.

Heron already sorts every request into quick, everyday or hard before it calls a model, from the
words alone. With this on, that choice also sets how much the model thinks.

| The request | Effort sent |
|---|---|
| Hard (asks to debug, refactor, design, compare in depth, or carries code or a long brief), typed by you, in a conversation with no outside content | `high` |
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

## What it costs, and what was measured

Measured on 2 January 2027 with Claude Sonnet 5.6: eight hard tasks and 21 quick ones, three
times each, once with this switched off and once on (`eval/score/hard`).

- Right answers were the same: every run passed on both sides. Sonnet solved every hard task at
  its default already, so this round cannot show a gain from `high`.
- Hard turns at `high` cost 8% more and took 29% longer.
- An earlier rule sent quick questions at `low`. It made them 47% dearer, because a changed effort
  stops Claude reusing its cache of the prompt. That rule was removed.

So this is a mechanism without a proven gain on Sonnet 5.6. It may matter more on a smaller model
or on harder work than the eight tasks, which is why it ships switched off. For a comparison,
`HERON_EFFORT=auto` or `off` decides for one process.

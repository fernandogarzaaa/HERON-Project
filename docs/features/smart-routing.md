# Smart auto-routing

When more than one model is set, Heron picks which one takes a turn. It looks at the request, the conversation, the token allowance and the harness you chose. It does not call a model to decide, and tests of the router make no network call.

## What it looks at

| Axis | What it means |
|---|---|
| Complexity | A short question, everyday work, or a hard coding or reasoning request |
| Risk | A clean typed turn, a conversation that already holds outside content, or a job nobody is watching |
| Latency | A short answer the owner is waiting for, or work that can take the stronger model |
| Tools | Whether the request is likely to need files, commands or other tools |

## Which model runs

Set `fast_model` for short questions and `deep_model` for hard typed turns. Leave either empty and that tier is skipped. `routing = "off"` always uses the main model.

- A short typed question in a clean conversation goes to `fast_model`, and moves to the main model if it turns out to need more steps.
- A hard typed request in a clean conversation goes to `deep_model` when that is set.
- Outside content, a schedule, or a tainted conversation cannot choose the deep tier by its words, and does not start on the cheap model.
- When the allowance is nearly used up, the cheap model answers and stays there.
- A pin, or an agent's own model, outranks the router.

The fallback list is only models you already configured: the one chosen, then the main model, `fast_model`, `deep_model`, and `fallback_models`. Heron never invents a provider or a key.

The debugger keeps the requested provider on the original step. Check the reply and the activity log to see which provider answered. Two conversations can use the same account and get replies from different providers.

Saving token limits in the browser preserves routing when only a deep model is set.
The cheaper-model switch becomes available when you enter a fast model different
from the main one.

In browser chats, including team chats, a note identifies the model when a backup
provider answers. The note leaves out the provider’s connection address.
You can still use **Copy** and open file citations after a model change.
For an individual chat, **Second opinion** stays available on eligible replies.

## Harnesses

Heron's own agent stays the default. Set a conversation or Heron itself to **Auto**, and a hard clean typed turn may go to Claude Code or Codex when that harness matches the signed-in account. Outside content and jobs stay on Heron's own agent. A harness that cannot use the current account falls back to Heron, as before.

Choose **Auto** for the main bot or for one conversation. A named bot can keep a
fixed choice while a single conversation uses Auto. If a new done check is invalid,
your previous routing choice stays in place.

The activity log records the structured reasons for the choice (`model.route`).

The code is in `src/router.rs`.

AI use runs on your own provider account. No credits are included.

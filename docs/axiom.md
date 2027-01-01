# AXIOM: the built-in token saver

Heron sends fewer tokens to your model for the same work, whichever provider you use: an API key, a
local model, the Anthropic API or a command-line login. It is on by default. It is Heron's own version
of [AXIOM-AETHER](https://github.com/fernandogarzaaa/AXIOM-AETHER), built into the agent loop
(`src/axiom`), so there is no proxy to run.

## What it does

| Part | What changes |
|---|---|
| `tools` | Every model call used to describe all of Heron's tools, about 6,700 tokens before you said anything. Now 22 everyday tools are described in full and the others get one short line each in a single `load_tools` entry (a connected server with very many tools: names only past the first 3,000 bytes). A tool is described once your words call for it ("slides", "calendar", "log in"), once it has been used, or when the model asks for it. Tools from connected apps (MCP) work the same way. |
| `results` | Colour codes, progress bars and repeated lines are taken out of short terminal output. A result identical to an earlier one is replaced by a note that points at it. The preview of a long stored result ends with an outline: the shape of JSON, the declarations in code, the errors in a log, each with its line number. |
| `history` | When you send a new message, long tool results from before your last message move to Heron's sealed store and leave a preview. The model reads them back with `read_tool_output`. |

It never calls a model to decide anything. It does not change permissions, approvals, the activity log
or how outside content is marked. An automation still gets a tool's output exactly as the tool wrote it.

## What it saves

`cargo test --test axiom -- --nocapture` runs the same scripted work through the real agent loop with
AXIOM off and on. Tokens are estimated at four characters each. "Cost" weighs them with Anthropic's
prompt-cache prices (a cached token is read at a tenth of the input price and written at 1.25 times),
and assumes the cache never expires between messages.

| Work | Tokens sent, off | on | Less | Cost less, with a prompt cache |
|---|---|---|---|---|
| A greeting | 7,329 | 4,819 | 34% | 34% |
| A quick question and a reminder | 22,107 | 15,114 | 32% | 31% |
| A coding task over five messages | 126,471 | 90,841 | 28% | 15% |
| Two coding questions, then a tool AXIOM did not foresee | 68,945 | 59,352 | 14% | -7% (costs more) |

The model's turns are scripted, so this measures what is sent, not how good the answers are. The last
row is the weak case: loading a tool costs a step, and part of the provider's cache is written again.
In a longer conversation on a provider with a prompt cache, that one step can cost more than it saves.
Output tokens are not affected.

The Usage page and `heron usage` show an estimate of the tokens not sent. Steps spent only on loading
tools are taken off it. The savings of `results` and `history` are counted once, when the text is
removed, although it would have been sent again on every later call.

## Turning it off

"Use AXIOM to send fewer tokens" is on the Usage page of the browser app and in Settings › Usage in the Mac
app. In `config.toml`:

```toml
[axiom]
enabled = true     # false = send requests as if AXIOM were not there
tools = true       # each part can also be switched off alone
results = true
history = true
```

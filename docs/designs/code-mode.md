# Code mode: `run_program`

Status: implemented behind `agent.code_mode` (default **on**). Core only; a Mac Settings toggle is a follow-up.

## Why

Today the agent makes one tool call per inference step. Every result goes back into the context, and the model is asked again what to do next. For bulk or repetitive work this is slow and expensive: moving 150 Linear tickets is about 30 inference requests and about 1M tokens, almost all of it the same prompt and transcript sent again with one more tool result on the end.

In code mode the model writes one small program instead. The program loops over the items, calls the tools, and prints only what the model needs to see. Only that printed output (plus the program's final value) goes back into the context. The 150-ticket move becomes one program and about 60K tokens: the prompt once, the script, and a short summary.

| | One call per step | Code mode |
| --- | --- | --- |
| Inference requests for 150 similar calls | ~30 (several calls per step) to 150 | 1 to write the program, 1 to report |
| Tokens | ~1M (transcript re-sent each step, every result kept) | ~60K (prompt + script + printed summary) |
| What enters the context | every tool result, up to `max_tool_output_chars` each | only what the script prints, cut at 16K chars |

The figures are the owner's measured Linear example, not a benchmark in this repo. The saving grows with the number of calls and the size of each result.

## What the model sees

A tool `run_program(code)` is offered beside the normal tools, with a short system-prompt note: use it for bulk or repetitive work (more than 3 similar calls), call tools directly for one or two.

The script language is [Rhai](https://rhai.rs). Each tool the agent has is a script function that takes one object map of its arguments and returns its text output:

```rhai
let moved = 0;
for id in json(list_tickets(#{state: "todo"})).ids {
    linear_move(#{id: id, state: "in-progress"});
    moved += 1;
}
print(`moved ${moved}`);
```

Also available: `tool("tool_name", #{...})` for any tool (including names that are not identifiers), `json(text)` and `to_json(value)`. A tool error throws and can be caught with `try`/`catch`. A refused call stops the program and cannot be caught.

## Safety argument

Heron's promise is that it asks before it acts. Code mode must not loosen that, and it does not, for four reasons.

1. **The interpreter has no reach of its own.** Rhai is embedded and pure Rust (MIT OR Apache-2.0). It has no file, network, process, or environment access built in. `import` is compiled out (`no_module`), `eval` is disabled, `print` and `debug` go to a buffer. There is no Python, JS, or subprocess. The only way a script affects anything is a tool function.

2. **Every tool function is the direct-call path.** A tool function sends `(name, args)` from the script thread to the async side, which builds a `ToolCall` and runs it through `Agent::execute_call`, the same function a call from the model goes through. So each inner call gets, unchanged: the computer-use tool lock, the permission decide (mode, narrowing for named agents, deny and ask rules), conversation grants, the interrupted-call gate, approvals, the journal for mutating calls, the run frame (snapshots, protected-path checks), the egress note, the outside-content flag and wrapping, and its own audit row. Nothing in `execute_call` was changed except one early branch that routes `run_program` to the interpreter (like `delegate`). Open PR #215 (M-1 exfil gate) lives inside `execute_call` and so also covers every inner call once it lands.

3. **Approvals pause the script.** The script thread blocks on the answer to its call. When that call needs approval, `execute_call` awaits the approver exactly as for a direct call; the user sees the same request, and the script continues only after the answer. This is the in-script design, not the two-phase fallback. Time spent waiting on a call (an approval included) does not count against the script's time cap.

4. **Taint is sticky.** The outside-content flag is the session's shared flag, which `execute_call` reads before deciding and sets after a call returns outside content. So once any call inside a program returns outside content, every later call in that program, and in the conversation, is decided as tainted. A program the model wrote after reading injected content meets the same gate as a direct call would. If any inner call returned outside content, what the script prints goes back wrapped in `<untrusted_content source="run_program">`, because the script can copy that text into its output.

What a program **cannot** do:

- Call `run_program` (no nesting) or `delegate` (a sub-agent is a whole turn). Both return an error to the script.
- Continue after a refusal. A denial terminates the interpreter (Rhai's `ErrorTerminated` is not catchable), and a flag also refuses any further call, so a script cannot `try`/`catch` its way past a "no".
- Run past its limits (below), or keep running after the turn ends: dropping the turn sets a cancel flag that the interpreter checks every 512 operations and before each call.

## Limits

Fixed in code (`code_mode::Limits::default()`), so neither a model nor a page can raise them:

| Limit | Value |
| --- | --- |
| Tool calls per program | 200 |
| Interpreter operations | 2,000,000 |
| Script time (tool calls not counted) | 30 s |
| Call depth | 32 |
| Expression depth | 64 |
| String size | 2 MB |
| Array / map size | 20,000 |
| Program length | 20,000 bytes |
| Output returned to the model | 16,000 chars (middle cut) |

Each inner call keeps its own tool timeout. Hitting any limit stops the program cleanly: the model gets `Error: the program stopped after N tool calls: <which limit>`, followed by what the program had printed.

## Activity and audit

- One `run_program` row when the program starts (`program-started`, the code preview, redacted) and one when it ends (`program-finished`, `program-denied` or `program-stopped`, with the call count).
- One row per inner call, written by `execute_call` as usual, with its arguments prefixed `[run_program <id> step <n>]` so Activity links each call to its program and step.
- Inner calls emit their own `ToolStart`/`ToolEnd` events with ids `<program call id>.<n>`, and successful ones are noted on the run as usual.

## Configuration

`[agent] code_mode = true` (the default). `false` removes the tool and the prompt note; a `run_program` call is then an unknown tool. A Mac Settings toggle is a follow-up (Swift settings views were not touched).

## Not done / follow-ups

- Mac toggle for `code_mode`.
- Per-owner limits in config (deliberately fixed for now).
- Read-only inner calls run one at a time; a script cannot fan out in parallel.
- Token savings are the owner's measurement, not reproduced by a bench in this repo.

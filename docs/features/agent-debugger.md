# Inspect a run or an eval

Open **Settings › Advanced › Debugger** on the Mac, or search for it with ⌘K. On a paired iPhone, open **Settings → Heron on your Mac → Agent debugger**. The Mac keeps the recordings. Choosing another computer on the phone clears the open inspector.

## Follow a run

1. In **Runs**, search by title or ID, or filter by status. Select a run.
2. **Steps** shows the decisions, model calls and tools in order. Select a step to see its recorded details. The phone shows short model names, tools and outcomes. Open the Mac inspector for tool arguments, output previews and detailed errors. **Spans** shows how the calls fit together and how long each took. A taint marker means the run handled outside content.
3. Open **Compare runs** and choose a different baseline. Read the two columns in call order. The comparison shows the model, provider, routing reason, tool names, elapsed time and verification result. When another model or provider answers, the request appears above the answer. Repeated calls have separate rows. Older runs can lack a routing reason or a verification result. Those fields say **Not recorded**.
4. Choose **Replay** to walk the saved steps. Replay makes no model call, repeats no action and creates no run.

Use **Snapshot** for the recorded steps and spans or **OTLP** for an OpenTelemetry viewer. The debugger filters credentials, but a preview can still contain personal text. Review files before sharing them.

When comparing evaluations with similar names, use the ID in the picker to tell
them apart. VoiceOver reads the full ID.

For a new run in a managed project copy, the Mac records the starting commit when
it can verify the copy. This includes a team working in one shared copy. The
current commit is the one checked out in that copy, even if the branch points
elsewhere. The handoff shows the starting commit separately from the current
pull request. Checks on a different commit do not count as evidence for the run.
An older run without a recorded commit stays marked as unknown.

In a team run, the trace follows the team member who did the work. Pending
approval counts refer to the team chat. If the Mac cannot verify which chat owns
the approvals, the handoff shows **unknown** for those counts.

## Check a judge

Open **Evals** and select a saved result. Compare it with an earlier eval to find items that started passing or failing. Each item needs a unique ID. If an ID contains a credential, replace it with a short label before scoring the examples again. **Replay saved scores** steps through the recorded items, scores, reasons and times in order.

In **Judge calibration**, label reviewed items Pass or Fail and leave the rest on Skip. Choose **Use these labels** to copy those choices into the editor. You can also paste a set of labels directly.

```json
[
  {"item_id": "one", "human": true, "judge": true},
  {"item_id": "two", "human": false, "judge": true}
]
```

Choose **Calculate agreement**. Here the judge passed both examples and the human passed one. The second example is a false positive. An undefined rate means the sample has no examples of the kind needed to calculate it. **Export report** saves the metrics, advice and disagreement labels as JSON. It leaves out the original model output and critiques.

## Local commands and API

```sh
heron eval --spec spec.json
heron eval --diff baseline.json candidate.json
heron eval --calibrate labels.json
```

The first command scores recorded outputs using exact match, contains, regex or latency. Run it on the computer that keeps your evals. Running `heron eval` without these options still measures memory retrieval.

The Mac API requires its local token. The iPhone uses its separate paired connection. The following inspection routes are available on both. Supply each baseline as a URL-encoded query value.

| Request | Result |
|---|---|
| `GET /api/debug/runs` | Recent runs, newest first |
| `GET /api/debug/runs/{id}` | Run with steps and spans |
| `GET /api/debug/runs/{id}/spans` | Span tree |
| `GET /api/debug/runs/{id}/steps` | Ordered steps |
| `GET /api/debug/runs/{id}/steps/{step_id}` | One step |
| `GET /api/debug/runs/{id}/snapshot` | Recorded snapshot |
| `GET /api/debug/runs/{id}/replay` | Recorded steps in order |
| `GET /api/debug/runs/{id}/diff?baseline={other}` | Two runs without tool arguments or replies |
| `GET /api/traces/{id}/otlp` | OTLP JSON |
| `GET /api/evals`, `GET /api/evals/{id}` | Saved evals and item scores |
| `GET /api/evals/{id}/replay` | Recorded item results in order |
| `GET /api/evals/{id}/diff?baseline={other}` | Regressions, improvements and unchanged items |
| `POST /api/evals/calibrate` | Agreement on supplied labels, without saving an eval |

Creating a new eval with `POST /api/evals/run` and comparing uploaded summaries with `POST /api/evals/diff-summaries` require the local API.

## OpenTelemetry

Spans use `invoke_agent` for the run, `chat` for model calls, `execute_tool` for tool calls and `guardrail` for policy decisions. Token counts use `gen_ai.usage.input_tokens` and `gen_ai.usage.output_tokens`.

Automatic export is off by default. To send finished traces to a collector you control, set `HERON_OTLP_ENDPOINT` or add an endpoint to the configuration.

```toml
[trace]
otlp_endpoint = "http://127.0.0.1:4318/v1/traces"
```

AI use runs on your own provider account. No credits are included.

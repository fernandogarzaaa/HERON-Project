# Agent debugger, traces and evals

Heron records each run as a local trace: model calls, tool calls, policy and taint decisions, latency and token use. The traces stay on this computer. Nothing is sent to a collector unless you set an export address.

## Inspect a run

The local API (same token as the rest of Heron) is read-only for traces:

| Request | What it returns |
|---|---|
| `GET /api/debug/runs` | Recent runs, newest first |
| `GET /api/debug/runs/{id}` | The full run record |
| `GET /api/debug/runs/{id}/spans` | The span tree |
| `GET /api/debug/runs/{id}/steps` | Ordered steps |
| `GET /api/debug/runs/{id}/steps/{step_id}` | One step |
| `GET /api/debug/runs/{id}/snapshot` | A replayable snapshot |
| `GET /api/debug/runs/{id}/replay` | The snapshot walked in order, without running tools again |
| `GET /api/traces/{id}/otlp` | The same run as OTLP/JSON |

A paired phone cannot call these routes.

Secrets, tokens and passwords are removed before a step is stored or exported.

## OpenTelemetry

Spans use the GenAI names: `invoke_agent` for the run, `chat` for a model call, `execute_tool` for a tool, `guardrail` for a policy decision. Token counts are `gen_ai.usage.input_tokens` and `gen_ai.usage.output_tokens`.

Export is off. To send finished traces to a collector on this computer or your network:

```toml
[trace]
otlp_endpoint = "http://127.0.0.1:4318/v1/traces"
```

or `HERON_OTLP_ENDPOINT`. Leave both empty and Heron makes no export call.

## Evals

`heron eval` still measures memory retrieval. Also:

```bash
heron eval --spec spec.json
heron eval --diff baseline.json candidate.json
heron eval --calibrate labels.json
```

`--spec` scores recorded outputs (exact match, contains, regex, latency). It does not call a model. `--diff` reports items that passed before and fail now. `--calibrate` reports agreement, precision, recall and Cohen's kappa against human labels.

The same reports are available at `POST /api/evals/run`, `GET /api/evals/{id}/diff?baseline=`, and `POST /api/evals/calibrate`. Python helpers: `eval/calibrate.py` and `eval/diff_eval.py`.

# Agent debugger, tracing and evals

Wave 2A ports Crucible's debugger, tracing and eval ideas into Heron's Rust core. The Mac and iPhone apps are unchanged; they can read the JSON later.

## Capture

`agent::in_run` opens a trace when a run starts and closes it when the run ends. The agent loop records:

- a `chat` span around each model call, with latency and token use
- a `guardrail` span for the policy verdict and the conversation's taint flag
- an `execute_tool` span for each tool call

Storage is the kv table (`trace:<run id>`), last 200 runs, same pattern as `src/runs.rs`. Traces stay on this computer and are left out of a move backup.

## Redaction

Every string and JSON value is passed through `trace::redact` before it is stored or exported. Keys named like credentials lose their values. Export uses the same redacted record.

## OTLP

Local spans convert to OTLP/HTTP JSON with GenAI attributes. `GET /api/traces/{id}/otlp` returns that document. A POST to a collector happens only when `trace.otlp_endpoint` or `HERON_OTLP_ENDPOINT` is set.

## Evals

`eval_suite` scores recorded outputs, diffs two runs or two `eval/` summaries, and calibrates a judge. Live model calls stay in the existing `eval/` harness.

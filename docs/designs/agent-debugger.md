# Agent debugger, tracing and evals

The native Mac and iPhone inspectors share Swift models and selection state. Both read recordings from the Rust core. Each request belongs to its selection and its connection, so a late response cannot replace a newer selection or export.

## Capture

`agent::in_run` opens a trace when a run starts and closes it when the run ends. The agent loop records:

- a `chat` span around each model call, with latency and token use
- a `guardrail` span for the policy verdict and the conversation's taint flag
- an `execute_tool` span for each tool call

Storage is the kv table (`trace:<run id>`), last 200 runs, same pattern as `src/runs.rs`. The Mac stores the traces and leaves them out of a move backup. A paired phone can inspect them over the authenticated phone connection. Replay only reads stored records. Run comparison follows recorded call order, including repeats. Verification belongs to a single turn and remains absent on earlier recordings.

## Redaction

Every string and JSON value is passed through `trace::redact` before it is stored or exported. Keys named like credentials lose their values. Export uses the same redacted record.

## OTLP

Local spans convert to OTLP/HTTP JSON with GenAI attributes. `GET /api/traces/{id}/otlp` returns that document. A POST to a collector happens only when `trace.otlp_endpoint` or `HERON_OTLP_ENDPOINT` is set.

## Evals

`eval_suite` scores recorded outputs, diffs two runs or two `eval/` summaries, and calibrates a judge. Live model calls stay in the existing `eval/` harness.

AI use runs on your own provider account. No credits are included.

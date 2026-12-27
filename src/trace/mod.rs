//! Agent-run traces: step-by-step debugger records, OpenTelemetry GenAI spans, and local storage.
//!
//! Every write goes through [`redact`] so a key, a token or a password never lands in a span, a
//! snapshot or an OTLP export. Collectors are not contacted unless the owner names an endpoint.

pub mod otel;
pub mod redact;
mod store;

use crate::agent::current_run;
use crate::llm::Usage;
use crate::store::Store;
use anyhow::Result;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

/// Token counts as the debugger and OTel export show them.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Default)]
pub struct UsageView {
    pub prompt_tokens: u64,
    pub completion_tokens: u64,
    pub cache_read_tokens: u64,
    pub cache_creation_tokens: u64,
}

impl From<&Usage> for UsageView {
    fn from(u: &Usage) -> Self {
        Self {
            prompt_tokens: u.prompt_tokens,
            completion_tokens: u.completion_tokens,
            cache_read_tokens: u.cache_read_tokens,
            cache_creation_tokens: u.cache_creation_tokens,
        }
    }
}

/// One OpenTelemetry-aligned span.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Span {
    pub id: String,
    pub otel_span_id: String,
    pub parent_id: Option<String>,
    pub parent_otel_span_id: Option<String>,
    pub name: String,
    pub kind: String,
    pub operation: String,
    pub status: String,
    pub started_ms: i64,
    pub ended_ms: Option<i64>,
    pub model: Option<String>,
    pub provider: Option<String>,
    pub tool: Option<String>,
    pub usage: Option<UsageView>,
    pub decision: Option<String>,
    pub tainted: bool,
    pub preview: Option<String>,
    pub error: Option<String>,
    pub latency_ms: Option<i64>,
}

/// One debugger step: a model call, a tool call, a policy decision, or a run boundary.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Step {
    pub id: String,
    pub seq: u64,
    pub kind: String,
    pub name: String,
    pub started_ms: i64,
    pub ended_ms: Option<i64>,
    pub latency_ms: Option<i64>,
    pub status: String,
    pub tainted: bool,
    pub decision: Option<String>,
    pub model: Option<String>,
    pub provider: Option<String>,
    pub usage: Option<UsageView>,
    pub input: Option<Value>,
    pub output: Option<Value>,
    pub span_id: Option<String>,
    pub error: Option<String>,
}

/// A whole run, as listed and as snapshotted.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct RunTrace {
    pub id: String,
    pub otel_trace_id: String,
    pub session_id: String,
    pub title: String,
    pub status: String,
    pub started_ms: i64,
    pub ended_ms: Option<i64>,
    pub input_tokens: u64,
    pub output_tokens: u64,
    pub span_count: usize,
    pub step_count: usize,
    pub spans: Vec<Span>,
    pub steps: Vec<Step>,
}

impl RunTrace {
    pub fn fresh(id: &str) -> Self {
        let now = now_ms();
        let root_span_id = format!("{id}:root");
        let otel_trace_id = otel::trace_id_for(id);
        let otel_span_id = otel::span_id_for(id, "invoke_agent", 0);
        Self {
            id: id.to_string(),
            otel_trace_id,
            session_id: String::new(),
            title: String::new(),
            status: "running".into(),
            started_ms: now,
            ended_ms: None,
            input_tokens: 0,
            output_tokens: 0,
            span_count: 1,
            step_count: 1,
            spans: vec![Span {
                id: root_span_id.clone(),
                otel_span_id,
                parent_id: None,
                parent_otel_span_id: None,
                name: "invoke_agent".into(),
                kind: "agent".into(),
                operation: "invoke_agent".into(),
                status: "running".into(),
                started_ms: now,
                ended_ms: None,
                model: None,
                provider: None,
                tool: None,
                usage: None,
                decision: None,
                tainted: false,
                preview: None,
                error: None,
                latency_ms: None,
            }],
            steps: vec![Step {
                id: format!("{id}:start"),
                seq: 0,
                kind: "run_started".into(),
                name: "run".into(),
                started_ms: now,
                ended_ms: Some(now),
                latency_ms: Some(0),
                status: "ok".into(),
                tainted: false,
                decision: None,
                model: None,
                provider: None,
                usage: None,
                input: None,
                output: None,
                span_id: Some(root_span_id),
                error: None,
            }],
        }
    }

    pub fn summary(&self) -> Value {
        json!({
            "id": self.id,
            "session_id": self.session_id,
            "title": self.title,
            "status": self.status,
            "started_ms": self.started_ms,
            "ended_ms": self.ended_ms,
            "input_tokens": self.input_tokens,
            "output_tokens": self.output_tokens,
            "span_count": self.span_count,
            "step_count": self.step_count,
            "otel_trace_id": self.otel_trace_id,
        })
    }

    pub fn tree(&self) -> Value {
        json!({
            "id": self.id,
            "otel_trace_id": self.otel_trace_id,
            "status": self.status,
            "spans": self.spans,
        })
    }

    /// The snapshot a later inspector can walk without running the agent again.
    pub fn snapshot(&self) -> Value {
        json!({
            "schema": 1,
            "id": self.id,
            "session_id": self.session_id,
            "status": self.status,
            "started_ms": self.started_ms,
            "ended_ms": self.ended_ms,
            "input_tokens": self.input_tokens,
            "output_tokens": self.output_tokens,
            "steps": self.steps,
            "spans": self.spans,
        })
    }
}

fn now_ms() -> i64 {
    chrono::Utc::now().timestamp_millis()
}

fn with_run(f: impl FnOnce(&str)) {
    if let Some(run) = current_run() {
        f(&run.run_id);
    }
}

/// Open a trace for this run. A second start leaves the one already there.
pub fn begin_run(store: &Store, run_id: &str) {
    let rec = RunTrace::fresh(run_id);
    let _ = store::begin(store, &rec);
}

pub fn identify(store: &Store, run_id: &str, session_id: &str) {
    if session_id.is_empty() {
        return;
    }
    let title = store.session_title(session_id);
    let _ = store::update(store, run_id, |rec| {
        if rec.session_id.is_empty() {
            rec.session_id = session_id.to_string();
            rec.title = crate::trace::redact::text(&title);
        }
    });
}

pub fn end_run(store: &Store, run_id: &str, status: &str) {
    let now = now_ms();
    let status = match status {
        "cancelled" => "cancelled",
        "error" => "error",
        _ => "done",
    };
    let _ = store::update(store, run_id, |rec| {
        if rec.ended_ms.is_some() {
            return;
        }
        rec.status = status.into();
        rec.ended_ms = Some(now);
        if let Some(root) = rec.spans.iter_mut().find(|s| s.parent_id.is_none()) {
            root.status = if status == "error" { "error".into() } else { "ok".into() };
            root.ended_ms = Some(now);
            root.latency_ms = Some(now - root.started_ms);
            root.usage = Some(UsageView {
                prompt_tokens: rec.input_tokens,
                completion_tokens: rec.output_tokens,
                ..Default::default()
            });
        }
        let seq = rec.steps.len() as u64;
        rec.steps.push(Step {
            id: format!("{run_id}:end"),
            seq,
            kind: "run_finished".into(),
            name: "run".into(),
            started_ms: now,
            ended_ms: Some(now),
            latency_ms: Some(0),
            status: status.into(),
            tainted: rec.spans.iter().any(|s| s.tainted),
            decision: None,
            model: None,
            provider: None,
            usage: Some(UsageView { prompt_tokens: rec.input_tokens, completion_tokens: rec.output_tokens, ..Default::default() }),
            input: None,
            output: None,
            span_id: rec.spans.first().map(|s| s.id.clone()),
            error: None,
        });
        rec.step_count = rec.steps.len();
        rec.span_count = rec.spans.len();
    });
}

fn next_seq(rec: &RunTrace) -> u64 {
    rec.steps.len() as u64
}

fn root_ids(rec: &RunTrace) -> (Option<String>, Option<String>) {
    rec.spans.iter().find(|s| s.parent_id.is_none()).map(|s| (Some(s.id.clone()), Some(s.otel_span_id.clone()))).unwrap_or((None, None))
}

/// Record a policy or taint decision for the tool about to run.
pub fn note_policy(store: &Store, session_id: &str, tool: &str, decision: &str, tainted: bool, preview: &str) {
    with_run(|run_id| {
        identify(store, run_id, session_id);
        let now = now_ms();
        let _ = store::update(store, run_id, |rec| {
            let seq = next_seq(rec);
            let (parent_id, parent_otel) = root_ids(rec);
            let span_id = format!("{run_id}:policy:{seq}");
            let preview = redact::text(preview);
            rec.spans.push(Span {
                id: span_id.clone(),
                otel_span_id: otel::span_id_for(run_id, "guardrail", seq),
                parent_id,
                parent_otel_span_id: parent_otel,
                name: format!("policy {tool}"),
                kind: "guardrail".into(),
                operation: "guardrail".into(),
                status: "ok".into(),
                started_ms: now,
                ended_ms: Some(now),
                model: None,
                provider: None,
                tool: Some(tool.into()),
                usage: None,
                decision: Some(decision.into()),
                tainted,
                preview: Some(preview.clone()),
                error: None,
                latency_ms: Some(0),
            });
            rec.steps.push(Step {
                id: format!("{run_id}:step:{seq}"),
                seq,
                kind: "policy".into(),
                name: tool.into(),
                started_ms: now,
                ended_ms: Some(now),
                latency_ms: Some(0),
                status: "ok".into(),
                tainted,
                decision: Some(decision.into()),
                model: None,
                provider: None,
                usage: None,
                input: Some(json!({"preview": preview})),
                output: Some(json!({"decision": decision, "tainted": tainted})),
                span_id: Some(span_id),
                error: None,
            });
            rec.span_count = rec.spans.len();
            rec.step_count = rec.steps.len();
        });
    });
}

/// A model call started. Returns the span id so [`end_model`] can close it.
pub fn begin_model(store: &Store, session_id: &str, model: &str, provider: &str) -> Option<String> {
    let run = current_run()?;
    identify(store, &run.run_id, session_id);
    let now = now_ms();
    let span_id = format!("{}:llm:{}", run.run_id, now);
    let _ = store::update(store, &run.run_id, |rec| {
        let seq = next_seq(rec);
        let (parent_id, parent_otel) = root_ids(rec);
        rec.spans.push(Span {
            id: span_id.clone(),
            otel_span_id: otel::span_id_for(&run.run_id, "chat", seq),
            parent_id,
            parent_otel_span_id: parent_otel,
            name: "chat".into(),
            kind: "llm".into(),
            operation: "chat".into(),
            status: "running".into(),
            started_ms: now,
            ended_ms: None,
            model: Some(model.into()),
            provider: Some(provider.into()),
            tool: None,
            usage: None,
            decision: None,
            tainted: false,
            preview: None,
            error: None,
            latency_ms: None,
        });
        rec.steps.push(Step {
            id: format!("{}:step:{seq}", run.run_id),
            seq,
            kind: "llm_request".into(),
            name: "chat".into(),
            started_ms: now,
            ended_ms: None,
            latency_ms: None,
            status: "running".into(),
            tainted: false,
            decision: None,
            model: Some(model.into()),
            provider: Some(provider.into()),
            usage: None,
            input: Some(json!({"model": model, "provider": provider})),
            output: None,
            span_id: Some(span_id.clone()),
            error: None,
        });
        rec.span_count = rec.spans.len();
        rec.step_count = rec.steps.len();
    });
    Some(span_id)
}

pub fn end_model(store: &Store, span_id: &str, ok: bool, usage: &Usage, latency_ms: i64, error: Option<&str>) {
    let Some(run) = current_run() else { return };
    let now = now_ms();
    let usage_view = UsageView::from(usage);
    let error = error.map(redact::text);
    let _ = store::update(store, &run.run_id, |rec| {
        rec.input_tokens += usage.prompt_tokens;
        rec.output_tokens += usage.completion_tokens;
        if let Some(span) = rec.spans.iter_mut().find(|s| s.id == span_id) {
            span.status = if ok { "ok".into() } else { "error".into() };
            span.ended_ms = Some(now);
            span.latency_ms = Some(latency_ms);
            span.usage = Some(usage_view.clone());
            span.error = error.clone();
        }
        if let Some(step) = rec.steps.iter_mut().rev().find(|s| s.span_id.as_deref() == Some(span_id) && s.kind == "llm_request") {
            step.kind = "llm_response".into();
            step.status = if ok { "ok".into() } else { "error".into() };
            step.ended_ms = Some(now);
            step.latency_ms = Some(latency_ms);
            step.usage = Some(usage_view.clone());
            step.output = Some(json!({"ok": ok, "usage": usage_view}));
            step.error = error.clone();
        }
    });
}

pub fn begin_tool(store: &Store, session_id: &str, call_id: &str, name: &str, args_preview: &str, tainted: bool) {
    with_run(|run_id| {
        identify(store, run_id, session_id);
        let now = now_ms();
        let preview = redact::text(args_preview);
        let _ = store::update(store, run_id, |rec| {
            let seq = next_seq(rec);
            let (parent_id, parent_otel) = root_ids(rec);
            let span_id = format!("{run_id}:tool:{call_id}");
            rec.spans.push(Span {
                id: span_id.clone(),
                otel_span_id: otel::span_id_for(run_id, name, seq),
                parent_id,
                parent_otel_span_id: parent_otel,
                name: format!("execute_tool {name}"),
                kind: "tool".into(),
                operation: "execute_tool".into(),
                status: "running".into(),
                started_ms: now,
                ended_ms: None,
                model: None,
                provider: None,
                tool: Some(name.into()),
                usage: None,
                decision: None,
                tainted,
                preview: Some(preview.clone()),
                error: None,
                latency_ms: None,
            });
            rec.steps.push(Step {
                id: format!("{run_id}:step:{seq}"),
                seq,
                kind: "tool_call".into(),
                name: name.into(),
                started_ms: now,
                ended_ms: None,
                latency_ms: None,
                status: "running".into(),
                tainted,
                decision: None,
                model: None,
                provider: None,
                usage: None,
                input: Some(json!({"call_id": call_id, "arguments": preview})),
                output: None,
                span_id: Some(span_id),
                error: None,
            });
            rec.span_count = rec.spans.len();
            rec.step_count = rec.steps.len();
        });
    });
}

pub fn end_tool(store: &Store, call_id: &str, name: &str, ok: bool, preview: &str, tainted: bool) {
    let Some(run) = current_run() else { return };
    let now = now_ms();
    let preview = redact::text(preview);
    let span_id = format!("{}:tool:{call_id}", run.run_id);
    let _ = store::update(store, &run.run_id, |rec| {
        if let Some(span) = rec.spans.iter_mut().find(|s| s.id == span_id) {
            span.status = if ok { "ok".into() } else { "error".into() };
            span.ended_ms = Some(now);
            span.latency_ms = Some(now - span.started_ms);
            span.tainted = tainted;
            span.preview = Some(preview.clone());
            if !ok {
                span.error = Some(preview.clone());
            }
        }
        if let Some(step) = rec.steps.iter_mut().rev().find(|s| s.span_id.as_deref() == Some(span_id.as_str())) {
            step.kind = "tool_result".into();
            step.status = if ok { "ok".into() } else { "error".into() };
            step.ended_ms = Some(now);
            step.latency_ms = step.ended_ms.zip(Some(step.started_ms)).map(|(e, s)| e - s);
            step.tainted = tainted;
            step.output = Some(json!({"ok": ok, "preview": preview, "tool": name}));
            if !ok {
                step.error = Some(preview.clone());
            }
        }
    });
}

pub fn list(store: &Store) -> Result<Vec<Value>> {
    let mut out = Vec::new();
    for id in store::list_ids(store) {
        if let Some(rec) = store::load(store, &id)? {
            out.push(rec.summary());
        }
    }
    Ok(out)
}

pub fn get(store: &Store, id: &str) -> Result<Option<RunTrace>> {
    store::load(store, id)
}

/// Walk a stored snapshot in order. Nothing is executed; the steps are the recording.
pub fn replay(trace: &RunTrace) -> Value {
    let mut seen = Vec::new();
    for step in &trace.steps {
        seen.push(json!({
            "seq": step.seq,
            "kind": step.kind,
            "name": step.name,
            "status": step.status,
            "latency_ms": step.latency_ms,
            "tainted": step.tainted,
            "decision": step.decision,
        }));
    }
    json!({"id": trace.id, "steps": seen, "replayed": true})
}

static EXPORT_ENDPOINT: std::sync::Mutex<String> = std::sync::Mutex::new(String::new());

/// Remember the collector URL from settings. Empty keeps export off.
pub fn configure_export(endpoint: &str) {
    *EXPORT_ENDPOINT.lock().unwrap_or_else(|e| e.into_inner()) = endpoint.trim().to_string();
}

fn configured_endpoint() -> String {
    EXPORT_ENDPOINT.lock().unwrap_or_else(|e| e.into_inner()).clone()
}

/// After a run ends, export only when an endpoint is named.
pub async fn export_if_opted_in(store: &Store, run_id: &str) {
    let Some(endpoint) = otel::export_endpoint(&configured_endpoint()) else { return };
    let Ok(Some(trace)) = store::load(store, run_id) else { return };
    if let Err(e) = otel::export(&endpoint, &trace).await {
        eprintln!("heron: trace export failed: {}", crate::util::redact_secrets(&format!("{e:#}")));
    }
}

pub fn otlp_json(store: &Store, id: &str) -> Result<Option<Value>> {
    Ok(store::load(store, id)?.map(|t| otel::to_otlp(&t)))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::agent::{in_run, null_sink, RunFrame};
    use crate::llm::Usage;

    #[tokio::test]
    async fn a_run_records_model_tool_and_policy_without_secrets() {
        let store = Store::in_memory().unwrap();
        let dir = tempfile::tempdir().unwrap();
        let frame = RunFrame::new("turn:trace-1".into(), dir.path().to_path_buf(), store.clone(), null_sink());
        in_run(frame, async {
            note_policy(&store, "sess", "shell", "allowed", false, "password=hunter2secret");
            let span = begin_model(&store, "sess", "demo", "demo").unwrap();
            end_model(&store, &span, true, &Usage { prompt_tokens: 9, completion_tokens: 3, ..Default::default() }, 12, None);
            begin_tool(&store, "sess", "c1", "read_file", r#"{"path":"notes.md","api_key":"sk-abcdefghijklmnopqrstuvwxyz"}"#, false);
            end_tool(&store, "c1", "read_file", true, "the notes", false);
        })
        .await;
        let rec = get(&store, "turn:trace-1").unwrap().unwrap();
        assert_eq!(rec.status, "done");
        assert!(rec.steps.iter().any(|s| s.kind == "policy"));
        assert!(rec.steps.iter().any(|s| s.kind == "llm_response"));
        assert!(rec.steps.iter().any(|s| s.kind == "tool_result"));
        assert_eq!(rec.input_tokens, 9);
        let dumped = serde_json::to_string(&rec).unwrap();
        assert!(!dumped.contains("hunter2secret"), "{dumped}");
        assert!(!dumped.contains("sk-abcdefghijklmnopqrstuvwxyz"), "{dumped}");
        let replayed = replay(&rec);
        assert_eq!(replayed["replayed"], true);
        assert!(replayed["steps"].as_array().unwrap().len() >= 4);
        let otlp = otel::to_otlp(&rec).to_string();
        assert!(otlp.contains("invoke_agent") || otlp.contains("gen_ai.operation.name"));
        assert!(!otlp.contains("sk-abcdefghijklmnopqrstuvwxyz"));
    }

    #[test]
    fn listing_is_newest_first() {
        let store = Store::in_memory().unwrap();
        begin_run(&store, "turn:a");
        begin_run(&store, "turn:b");
        let ids: Vec<String> = list(&store).unwrap().into_iter().map(|v| v["id"].as_str().unwrap().to_string()).collect();
        assert_eq!(ids, ["turn:b", "turn:a"]);
    }
}

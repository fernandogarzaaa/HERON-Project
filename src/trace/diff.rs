//! A comparison contains the recorded choices and durations, never tool arguments or replies.

use super::{redact, RunTrace};
use serde::Serialize;

#[derive(Serialize)]
pub struct RunDiff<'a> {
    baseline: RunSide<'a>,
    candidate: RunSide<'a>,
}

#[derive(Serialize)]
struct RunSide<'a> {
    id: &'a str,
    status: &'a str,
    latency_ms: Option<i64>,
    verification: Option<&'a str>,
    calls: Vec<Call<'a>>,
}

#[derive(Serialize)]
struct Call<'a> {
    seq: u64,
    kind: &'static str,
    name: String,
    requested_model: Option<String>,
    requested_provider: Option<String>,
    model: Option<String>,
    provider: Option<String>,
    decision: Option<String>,
    status: &'a str,
    latency_ms: Option<i64>,
    tainted: bool,
}

fn side(trace: &RunTrace) -> RunSide<'_> {
    let calls = trace.steps.iter().filter_map(|step| {
        let kind = match step.kind.as_str() {
            "llm_request" | "llm_response" => "model",
            "tool_call" | "tool_result" => "tool",
            _ => return None,
        };
        let request = step.input.as_ref().filter(|_| kind == "model");
        Some(Call {
            seq: step.seq,
            kind,
            name: redact::text(&step.name),
            requested_model: request.and_then(|v| v.get("model")?.as_str()).map(redact::text),
            requested_provider: request.and_then(|v| v.get("provider")?.as_str()).map(redact::text),
            model: step.model.as_deref().map(redact::text),
            provider: step.provider.as_deref().map(redact::text),
            decision: step.decision.as_deref().map(redact::text),
            status: &step.status,
            latency_ms: step.latency_ms.filter(|ms| *ms >= 0),
            tainted: step.tainted,
        })
    }).collect();
    RunSide {
        id: &trace.id,
        status: &trace.status,
        latency_ms: trace.ended_ms.and_then(|end| end.checked_sub(trace.started_ms)).filter(|ms| *ms >= 0),
        verification: trace.verification.as_deref(),
        calls,
    }
}

pub fn compare<'a>(baseline: &'a RunTrace, candidate: &'a RunTrace) -> RunDiff<'a> {
    RunDiff { baseline: side(baseline), candidate: side(candidate) }
}

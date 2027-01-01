//! OpenTelemetry GenAI spans and OTLP/JSON. Export to a collector is off until the owner names one.

use super::{redact, RunTrace, Span};
use anyhow::{bail, Result};
use serde_json::{json, Value};

/// Schema URL stored on exported spans so later convention renames stay readable.
pub const SCHEMA_URL: &str = "https://opentelemetry.io/schemas/1.27.0";

pub fn hex_id(seed: &str, bytes: usize) -> String {
    let hash = crate::util::sha256_hex(seed.as_bytes());
    hash.chars().take(bytes * 2).collect()
}

pub fn trace_id_for(run_id: &str) -> String {
    hex_id(&format!("trace:{run_id}"), 16)
}

pub fn span_id_for(run_id: &str, name: &str, seq: u64) -> String {
    hex_id(&format!("span:{run_id}:{name}:{seq}"), 8)
}

fn attr_str(key: &str, value: &str) -> Value {
    json!({"key": key, "value": {"stringValue": value}})
}

fn attr_int(key: &str, value: i64) -> Value {
    json!({"key": key, "value": {"intValue": value.to_string()}})
}

fn unix_nano(ms: i64) -> String {
    (ms.max(0) as u128 * 1_000_000).to_string()
}

fn otlp_span(trace: &RunTrace, span: &Span, requested: Option<&str>) -> Value {
    let mut attributes = vec![
        attr_str("gen_ai.operation.name", &span.operation),
        attr_str("heron.span.kind", &span.kind),
    ];
    if let Some(model) = &span.model {
        attributes.push(attr_str("gen_ai.request.model", requested.unwrap_or(model)));
        if span.status == "ok" {
            attributes.push(attr_str("gen_ai.response.model", model));
        }
    }
    if let Some(provider) = &span.provider {
        attributes.push(attr_str("gen_ai.provider.name", provider));
        attributes.push(attr_str("gen_ai.system", provider));
    }
    if let Some(tool) = &span.tool {
        attributes.push(attr_str("gen_ai.tool.name", tool));
    }
    if let Some(usage) = &span.usage {
        attributes.push(attr_int("gen_ai.usage.input_tokens", usage.prompt_tokens as i64));
        attributes.push(attr_int("gen_ai.usage.output_tokens", usage.completion_tokens as i64));
        if usage.cache_read_tokens > 0 {
            attributes.push(attr_int("gen_ai.usage.cache_read.input_tokens", usage.cache_read_tokens as i64));
        }
    }
    if !trace.session_id.is_empty() {
        attributes.push(attr_str("gen_ai.conversation.id", &trace.session_id));
        attributes.push(attr_str("session.id", &trace.session_id));
    }
    if span.tainted {
        attributes.push(json!({"key": "heron.tainted", "value": {"boolValue": true}}));
    }
    if let Some(decision) = &span.decision {
        let key = if span.kind == "llm" { "heron.routing.reason" } else { "heron.policy.decision" };
        attributes.push(attr_str(key, decision));
    }
    if span.parent_id.is_none() {
        if let Some(kind) = &trace.verification {
            attributes.push(attr_str("heron.verification", kind));
        }
    }
    // Message content is opt-in in the OTel spec. Heron stores a redacted preview on the local
    // span and never puts raw prompts on the exported attributes.
    if let Some(preview) = &span.preview {
        attributes.push(attr_str("heron.preview", preview));
    }
    let status_code = match span.status.as_str() {
        "error" => 2,
        "ok" => 1,
        _ => 0,
    };
    json!({
        "traceId": trace.otel_trace_id,
        "spanId": span.otel_span_id,
        "parentSpanId": span.parent_otel_span_id,
        "name": span.name,
        "kind": 1,
        "startTimeUnixNano": unix_nano(span.started_ms),
        "endTimeUnixNano": span.ended_ms.map(unix_nano),
        "attributes": attributes,
        "status": {"code": status_code, "message": span.error.clone().unwrap_or_default()},
    })
}

/// One trace as an OTLP/HTTP JSON ExportTraceServiceRequest.
pub fn to_otlp(trace: &RunTrace) -> Value {
    let requests: std::collections::HashMap<_, _> = trace.steps.iter().filter_map(|step| {
        Some((step.span_id.as_deref()?, step.input.as_ref()?.get("model")?.as_str()?))
    }).collect();
    let spans: Vec<Value> = trace.spans.iter().map(|s| otlp_span(trace, s, requests.get(s.id.as_str()).copied())).collect();
    let body = json!({
        "resourceSpans": [{
            "resource": {
                "attributes": [
                    attr_str("service.name", "heron"),
                    attr_str("service.version", env!("CARGO_PKG_VERSION")),
                ]
            },
            "scopeSpans": [{
                "scope": {"name": "heron.trace", "version": env!("CARGO_PKG_VERSION")},
                "schemaUrl": SCHEMA_URL,
                "spans": spans,
            }]
        }]
    });
    redact::value(&body)
}

/// Where a collector lives, if the owner opted in. Empty means traces stay here.
pub fn export_endpoint(cfg_endpoint: &str) -> Option<String> {
    let from_env = std::env::var("HERON_OTLP_ENDPOINT").ok();
    let raw = from_env.as_deref().unwrap_or(cfg_endpoint).trim();
    if raw.is_empty() {
        None
    } else {
        Some(raw.to_string())
    }
}

/// POST the OTLP JSON to `endpoint`. Never called unless [`export_endpoint`] returned a URL.
pub async fn export(endpoint: &str, trace: &RunTrace) -> Result<()> {
    if endpoint.trim().is_empty() {
        bail!("no OTLP endpoint");
    }
    let body = to_otlp(trace);
    let client = reqwest::Client::builder().timeout(std::time::Duration::from_secs(5)).build()?;
    let response = client.post(endpoint).header("content-type", "application/json").json(&body).send().await?;
    if !response.status().is_success() {
        bail!("OTLP collector answered {}", response.status());
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::trace::{RunTrace, Span, UsageView};

    #[test]
    fn otlp_json_uses_genai_attributes_and_redacts() {
        let mut trace = RunTrace::fresh("turn:abc");
        trace.session_id = "sess".into();
        trace.spans.push(Span {
            id: "s1".into(),
            otel_span_id: span_id_for("turn:abc", "chat", 1),
            parent_id: None,
            parent_otel_span_id: None,
            name: "chat".into(),
            kind: "llm".into(),
            operation: "chat".into(),
            status: "ok".into(),
            started_ms: 1_000,
            ended_ms: Some(1_040),
            model: Some("demo".into()),
            provider: Some("demo".into()),
            tool: None,
            usage: Some(UsageView { prompt_tokens: 11, completion_tokens: 7, cache_read_tokens: 0, cache_creation_tokens: 0 }),
            decision: None,
            tainted: false,
            preview: Some("token=supersecret99".into()),
            error: None,
            latency_ms: Some(40),
        });
        let body = to_otlp(&trace);
        let dumped = body.to_string();
        assert!(dumped.contains("gen_ai.operation.name"), "{dumped}");
        assert!(dumped.contains("gen_ai.usage.input_tokens"), "{dumped}");
        assert!(dumped.contains("gen_ai.request.model"), "{dumped}");
        assert!(!dumped.contains("supersecret99"), "{dumped}");
        assert_eq!(export_endpoint(""), None);
    }

    #[test]
    fn an_unfinished_or_cancelled_span_is_not_a_success() {
        let mut trace = RunTrace::fresh("turn:status");
        for (state, code) in [("running", 0), ("cancelled", 0), ("ok", 1), ("error", 2)] {
            trace.spans[0].status = state.into();
            let body = to_otlp(&trace);
            let root = &body["resourceSpans"][0]["scopeSpans"][0]["spans"][0];
            assert_eq!(root["status"]["code"], code, "{state}");
        }
    }

    #[test]
    fn export_stays_off_without_an_endpoint() {
        assert!(export_endpoint("").is_none());
        assert!(export_endpoint("   ").is_none());
    }
}

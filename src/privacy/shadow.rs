//! Shadow-mode wrapper around every outgoing `Llm` client.
//!
//! In `PrivacyMode::Shadow`:
//! - Scans every text field of outgoing `ChatRequest` and `embed` calls.
//! - Logs counts, PII kinds, scanned byte size, provider identity, and latency in microseconds
//!   to Heron's append-only audit log (`tool = "privacy.shadow"`).
//! - NEVER logs raw PII values.
//! - Passes requests byte-identically to the wrapped provider client.
//! - Records detector errors without crashing or altering the outgoing call.

use crate::llm::{ChatRequest, ChatResponse, DeltaFn, Llm};
use crate::privacy::detector::{count_by_kind, detect_with_limit, DetectorError, PiiKind};
use crate::privacy::{PrivacyConfig, PrivacyMode};
use crate::store::{AuditRow, Store};
use anyhow::Result;
use async_trait::async_trait;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::collections::BTreeMap;
use std::sync::Arc;
use std::time::Instant;

/// Counts-and-types-only telemetry for one outgoing model call.
/// Never stores raw matched strings.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ShadowSummary {
    pub call_kind: String,
    pub provider: String,
    pub total_spans: usize,
    pub counts: BTreeMap<PiiKind, usize>,
    pub scanned_fields: usize,
    pub scanned_bytes: usize,
    pub latency_us: u64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub detector_error: Option<String>,
}

impl ShadowSummary {
    pub fn has_pii(&self) -> bool {
        self.total_spans > 0
    }
}

fn scan_json_strings(
    v: &Value,
    max_bytes: usize,
    counts: &mut BTreeMap<PiiKind, usize>,
    scanned_fields: &mut usize,
    scanned_bytes: &mut usize,
) -> std::result::Result<(), DetectorError> {
    match v {
        Value::String(s) => {
            *scanned_fields += 1;
            *scanned_bytes += s.len();
            let spans = detect_with_limit(s, max_bytes)?;
            for (k, n) in count_by_kind(&spans) {
                *counts.entry(k).or_insert(0) += n;
            }
            Ok(())
        }
        Value::Array(items) => {
            for item in items {
                scan_json_strings(item, max_bytes, counts, scanned_fields, scanned_bytes)?;
            }
            Ok(())
        }
        Value::Object(map) => {
            for val in map.values() {
                scan_json_strings(val, max_bytes, counts, scanned_fields, scanned_bytes)?;
            }
            Ok(())
        }
        _ => Ok(()),
    }
}

/// Scan every text surface in a `ChatRequest` without mutating it.
pub fn scan_chat_request(req: &ChatRequest, provider: &str, max_bytes: usize) -> ShadowSummary {
    let start = Instant::now();
    let mut counts: BTreeMap<PiiKind, usize> = BTreeMap::new();
    let mut scanned_fields = 0usize;
    let mut scanned_bytes = 0usize;
    let mut detector_error: Option<String> = None;

    let mut scan_str = |s: &str| -> std::result::Result<(), DetectorError> {
        if s.is_empty() {
            return Ok(());
        }
        scanned_fields += 1;
        scanned_bytes += s.len();
        let spans = detect_with_limit(s, max_bytes)?;
        for (k, n) in count_by_kind(&spans) {
            *counts.entry(k).or_insert(0) += n;
        }
        Ok(())
    };

    'scan: {
        for msg in &req.messages {
            if let Some(content) = msg.content.as_deref() {
                if let Err(err) = scan_str(content) {
                    detector_error = Some(err.to_string());
                    break 'scan;
                }
            }
            for tc in &msg.tool_calls {
                if let Err(err) = scan_str(&tc.function.arguments) {
                    detector_error = Some(err.to_string());
                    break 'scan;
                }
            }
            for tb in &msg.thinking {
                if let Err(err) = scan_str(&tb.thinking) {
                    detector_error = Some(err.to_string());
                    break 'scan;
                }
            }
        }
        for tool_def in &req.tools {
            if let Err(err) = scan_json_strings(
                tool_def,
                max_bytes,
                &mut counts,
                &mut scanned_fields,
                &mut scanned_bytes,
            ) {
                detector_error = Some(err.to_string());
                break 'scan;
            }
        }
    }

    let total_spans: usize = counts.values().sum();
    ShadowSummary {
        call_kind: "chat".to_string(),
        provider: provider.to_string(),
        total_spans,
        counts,
        scanned_fields,
        scanned_bytes,
        latency_us: start.elapsed().as_micros() as u64,
        detector_error,
    }
}

/// Scan every string in an `embed` call without mutating it.
pub fn scan_texts(texts: &[String], provider: &str, max_bytes: usize) -> ShadowSummary {
    let start = Instant::now();
    let mut counts: BTreeMap<PiiKind, usize> = BTreeMap::new();
    let mut scanned_fields = 0usize;
    let mut scanned_bytes = 0usize;
    let mut detector_error: Option<String> = None;

    for s in texts {
        if s.is_empty() {
            continue;
        }
        scanned_fields += 1;
        scanned_bytes += s.len();
        match detect_with_limit(s, max_bytes) {
            Ok(spans) => {
                for (k, n) in count_by_kind(&spans) {
                    *counts.entry(k).or_insert(0) += n;
                }
            }
            Err(err) => {
                detector_error = Some(err.to_string());
                break;
            }
        }
    }

    let total_spans: usize = counts.values().sum();
    ShadowSummary {
        call_kind: "embed".to_string(),
        provider: provider.to_string(),
        total_spans,
        counts,
        scanned_fields,
        scanned_bytes,
        latency_us: start.elapsed().as_micros() as u64,
        detector_error,
    }
}

/// Decorator around any `Llm` implementation that runs Phase 1 shadow-mode PII telemetry.
pub struct PrivacyLlm {
    inner: Arc<dyn Llm>,
    config: PrivacyConfig,
    store: Option<Store>,
}

impl PrivacyLlm {
    pub fn new(inner: Arc<dyn Llm>, config: PrivacyConfig, store: Option<Store>) -> Self {
        Self { inner, config, store }
    }

    fn record_summary(&self, summary: &ShadowSummary) {
        let Some(store) = self.store.as_ref() else {
            return;
        };
        let args = serde_json::to_string(summary).unwrap_or_else(|_| "{}".to_string());
        let decision = if summary.detector_error.is_some() {
            "shadow_error"
        } else {
            "shadow"
        };
        let result = if let Some(err) = &summary.detector_error {
            format!("error: {err}")
        } else {
            format!("spans={} latency_us={}", summary.total_spans, summary.latency_us)
        };
        store.audit_row(&AuditRow {
            session_id: "",
            tool: "privacy.shadow",
            args: &args,
            decision,
            result: &result,
            provider: &summary.provider,
            cli_version: "",
            tainted: false,
        });
    }
}

#[async_trait]
impl Llm for PrivacyLlm {
    async fn chat(&self, req: ChatRequest, on_delta: DeltaFn<'_>) -> Result<ChatResponse> {
        if self.config.mode == PrivacyMode::Shadow {
            let provider = self.inner.requested_provider();
            let summary = scan_chat_request(&req, &provider, self.config.max_scan_bytes);
            self.record_summary(&summary);
        }
        // Phase 1 shadow mode: pass `req` through byte-identically without mutation.
        self.inner.chat(req, on_delta).await
    }

    async fn embed(&self, texts: &[String]) -> Result<Vec<Vec<f32>>> {
        if self.config.mode == PrivacyMode::Shadow {
            let provider = self.inner.requested_provider();
            let summary = scan_texts(texts, &provider, self.config.max_scan_bytes);
            self.record_summary(&summary);
        }
        self.inner.embed(texts).await
    }

    fn requested_provider(&self) -> String {
        self.inner.requested_provider()
    }

    fn audit_identity(&self) -> (String, String) {
        self.inner.audit_identity()
    }

    fn billed_model(&self) -> Option<&str> {
        self.inner.billed_model()
    }
}

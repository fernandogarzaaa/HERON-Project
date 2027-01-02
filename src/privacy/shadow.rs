//! Model-egress privacy wrapper around every outgoing Llm client.
//!
//! - PrivacyMode::Off: direct passthrough.
//! - PrivacyMode::Shadow (default): scans outgoing ChatRequest and embed calls, logs counts,
//!   PII kinds, scanned bytes, provider, and latency to Heron's append-only audit log
//!   (tool = "privacy.shadow"), never logs raw PII, and passes requests byte-identically.
//! - PrivacyMode::Enforce: masks detected PII in outgoing provider requests with run-scoped
//!   tokens (⟦EMAIL_1⟧, etc.), fails closed on detector errors (routing to LocalOnly or
//!   refusing the cloud call), restores tokens safely in streaming deltas, final replies, and
//!   tool-call arguments (so local tools and owner approval cards see real values), and marks
//!   any run that handles restored real values as T2-tainted.

use crate::llm::{ChatRequest, ChatResponse, DeltaFn, Llm};
use crate::privacy::detector::{count_by_kind, detect_with_limit, DetectorError, PiiKind};
use crate::privacy::tokenizer::{StreamingDetokenizer, TokenMap};
use crate::privacy::{evaluate_phase2_policy, Phase2Action, PrivacyConfig, PrivacyMode};
use crate::store::{AuditRow, Store};
use anyhow::{bail, Result};
use async_trait::async_trait;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::collections::BTreeMap;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Instant;

tokio::task_local! {
    /// Active run's T2 taint flag, scoped around Llm::chat calls by Agent::traced_chat.
    static ACTIVE_RUN_TAINT: Arc<AtomicBool>;
}

/// Scope a session's taint flag across an async model call so PrivacyLlm can mark the run
/// T2-tainted whenever restored real values enter the run.
pub async fn scope_taint<F: std::future::Future>(flag: Arc<AtomicBool>, fut: F) -> F::Output {
    ACTIVE_RUN_TAINT.scope(flag, fut).await
}

/// Mark the currently scoped run (if any) as T2-tainted.
pub fn mark_active_run_tainted() {
    let _ = ACTIVE_RUN_TAINT.try_with(|flag| {
        flag.store(true, Ordering::SeqCst);
    });
}

/// Mark a session T2-tainted both in memory and persistently in Store kv ("tainted:<session_id>").
pub fn mark_t2_tainted(store: &Store, session_id: &str, tainted_flag: &AtomicBool) {
    tainted_flag.store(true, Ordering::SeqCst);
    if !session_id.is_empty() {
        let _ = store.kv_set(&format!("tainted:{session_id}"), "1");
    }
}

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

fn tokenize_json_strings(
    v: &mut Value,
    map: &mut TokenMap,
    max_bytes: usize,
    counts: &mut BTreeMap<PiiKind, usize>,
    scanned_fields: &mut usize,
    scanned_bytes: &mut usize,
) -> std::result::Result<(), DetectorError> {
    match v {
        Value::String(s) => {
            if s.is_empty() {
                return Ok(());
            }
            *scanned_fields += 1;
            *scanned_bytes += s.len();
            let (masked, spans) = map.tokenize_with_limit(s, max_bytes)?;
            for (k, n) in count_by_kind(&spans) {
                *counts.entry(k).or_insert(0) += n;
            }
            *s = masked;
            Ok(())
        }
        Value::Array(items) => {
            for item in items {
                tokenize_json_strings(item, map, max_bytes, counts, scanned_fields, scanned_bytes)?;
            }
            Ok(())
        }
        Value::Object(obj) => {
            for val in obj.values_mut() {
                tokenize_json_strings(val, map, max_bytes, counts, scanned_fields, scanned_bytes)?;
            }
            Ok(())
        }
        _ => Ok(()),
    }
}

/// Scan every text surface in a ChatRequest without mutating it.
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

/// Tokenize every text surface in a ChatRequest in place using a run-scoped TokenMap.
fn tokenize_chat_request(
    req: &mut ChatRequest,
    map: &mut TokenMap,
    provider: &str,
    max_bytes: usize,
) -> std::result::Result<ShadowSummary, Box<(ShadowSummary, DetectorError)>> {
    let start = Instant::now();
    let mut counts: BTreeMap<PiiKind, usize> = BTreeMap::new();
    let mut scanned_fields = 0usize;
    let mut scanned_bytes = 0usize;

    let fail = |err: DetectorError,
                counts: BTreeMap<PiiKind, usize>,
                scanned_fields: usize,
                scanned_bytes: usize| {
        let total_spans: usize = counts.values().sum();
        let summary = ShadowSummary {
            call_kind: "chat".to_string(),
            provider: provider.to_string(),
            total_spans,
            counts,
            scanned_fields,
            scanned_bytes,
            latency_us: start.elapsed().as_micros() as u64,
            detector_error: Some(err.to_string()),
        };
        Box::new((summary, err))
    };

    for msg in &mut req.messages {
        if let Some(content) = msg.content.as_mut() {
            if !content.is_empty() {
                scanned_fields += 1;
                scanned_bytes += content.len();
                match map.tokenize_with_limit(content, max_bytes) {
                    Ok((masked, spans)) => {
                        for (k, n) in count_by_kind(&spans) {
                            *counts.entry(k).or_insert(0) += n;
                        }
                        *content = masked;
                    }
                    Err(err) => return Err(fail(err, counts, scanned_fields, scanned_bytes)),
                }
            }
        }
        for tc in &mut msg.tool_calls {
            if !tc.function.arguments.is_empty() {
                scanned_fields += 1;
                scanned_bytes += tc.function.arguments.len();
                match map.tokenize_with_limit(&tc.function.arguments, max_bytes) {
                    Ok((masked, spans)) => {
                        for (k, n) in count_by_kind(&spans) {
                            *counts.entry(k).or_insert(0) += n;
                        }
                        tc.function.arguments = masked;
                    }
                    Err(err) => return Err(fail(err, counts, scanned_fields, scanned_bytes)),
                }
            }
        }
        for tb in &mut msg.thinking {
            if !tb.thinking.is_empty() {
                scanned_fields += 1;
                scanned_bytes += tb.thinking.len();
                match map.tokenize_with_limit(&tb.thinking, max_bytes) {
                    Ok((masked, spans)) => {
                        for (k, n) in count_by_kind(&spans) {
                            *counts.entry(k).or_insert(0) += n;
                        }
                        tb.thinking = masked;
                    }
                    Err(err) => return Err(fail(err, counts, scanned_fields, scanned_bytes)),
                }
            }
        }
    }
    for tool_def in &mut req.tools {
        if let Err(err) = tokenize_json_strings(
            tool_def,
            map,
            max_bytes,
            &mut counts,
            &mut scanned_fields,
            &mut scanned_bytes,
        ) {
            return Err(fail(err, counts, scanned_fields, scanned_bytes));
        }
    }

    let total_spans: usize = counts.values().sum();
    Ok(ShadowSummary {
        call_kind: "chat".to_string(),
        provider: provider.to_string(),
        total_spans,
        counts,
        scanned_fields,
        scanned_bytes,
        latency_us: start.elapsed().as_micros() as u64,
        detector_error: None,
    })
}

/// Restore run-scoped tokens in a ChatResponse (content, tool_calls arguments, thinking)
/// before any local tool or approval card sees it. Returns total number of restored placeholders.
fn restore_chat_response(resp: &mut ChatResponse, map: &TokenMap) -> usize {
    if map.is_empty() {
        return 0;
    }
    let mut restored = 0usize;
    if let Some(content) = resp.message.content.as_mut() {
        let (plain, n) = map.detokenize_strict(content);
        *content = plain;
        restored += n;
    }
    for tc in &mut resp.message.tool_calls {
        let (plain, n) = map.detokenize_strict(&tc.function.arguments);
        tc.function.arguments = plain;
        restored += n;
    }
    for tb in &mut resp.message.thinking {
        let (plain, n) = map.detokenize_strict(&tb.thinking);
        tb.thinking = plain;
        restored += n;
    }
    restored
}

/// Scan every string in an embed call without mutating it.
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

fn provider_is_local(provider: &str) -> bool {
    let host = provider
        .strip_prefix("http:")
        .or_else(|| provider.strip_prefix("anthropic:"))
        .unwrap_or(provider);
    crate::llm::host_is_loopback(host)
}

/// Decorator around any Llm implementation that runs Phase 1 shadow telemetry or Phase 2 enforcement.
pub struct PrivacyLlm {
    inner: Arc<dyn Llm>,
    config: PrivacyConfig,
    store: Option<Store>,
}

impl PrivacyLlm {
    pub fn new(inner: Arc<dyn Llm>, config: PrivacyConfig, store: Option<Store>) -> Self {
        Self { inner, config, store }
    }

    fn record_audit(&self, tool: &str, decision: &str, summary: &ShadowSummary) {
        let Some(store) = self.store.as_ref() else {
            return;
        };
        let args = serde_json::to_string(summary).unwrap_or_else(|_| "{}".to_string());
        let result = if let Some(err) = &summary.detector_error {
            format!("error: {err}")
        } else {
            format!("spans={} latency_us={}", summary.total_spans, summary.latency_us)
        };
        store.audit_row(&AuditRow {
            session_id: "",
            tool,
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
    async fn chat(&self, mut req: ChatRequest, on_delta: DeltaFn<'_>) -> Result<ChatResponse> {
        match self.config.mode {
            PrivacyMode::Off => self.inner.chat(req, on_delta).await,
            PrivacyMode::Shadow => {
                let provider = self.inner.requested_provider();
                let summary = scan_chat_request(&req, &provider, self.config.max_scan_bytes);
                let decision = if summary.detector_error.is_some() {
                    "shadow_error"
                } else {
                    "shadow"
                };
                self.record_audit("privacy.shadow", decision, &summary);
                // Shadow mode: pass req through byte-identically without mutation.
                self.inner.chat(req, on_delta).await
            }
            PrivacyMode::Enforce => {
                let provider = self.inner.requested_provider();
                let mut map = TokenMap::new();
                let summary = match tokenize_chat_request(&mut req, &mut map, &provider, self.config.max_scan_bytes) {
                    Ok(summary) => summary,
                    Err(failure) => {
                        let (summary, err) = *failure;
                        self.record_audit("privacy.enforce", "enforce_error", &summary);
                        let action = evaluate_phase2_policy::<()>(&Err(err), provider_is_local(&provider));
                        match action {
                            Phase2Action::Proceed => unreachable!(),
                            Phase2Action::FallbackLocalOnly { reason } => {
                                bail!("privacy detector failed closed (requires LocalOnly fallback): {reason}");
                            }
                            Phase2Action::FailClosedBlock { reason } => {
                                bail!("privacy detector failed closed (cloud call blocked): {reason}");
                            }
                        }
                    }
                };

                // Seal the run-scoped token map at rest with fieldcrypt if the store has a database key.
                if !map.is_empty() {
                    if let Some(store) = self.store.as_ref() {
                        let scope = map.scope_id().to_string();
                        let _ = map.seal_to_store_auto(store, &scope);
                    }
                }
                self.record_audit("privacy.enforce", "enforce", &summary);

                // Wrap streaming delta callback with StreamingDetokenizer so split tokens restore cleanly.
                let stream_detok = Mutex::new(StreamingDetokenizer::new(&map));
                let forward = |chunk: &str| {
                    let emitted = stream_detok.lock().unwrap().push(chunk);
                    if !emitted.is_empty() {
                        on_delta(&emitted);
                    }
                };

                let mut resp = self.inner.chat(req, &forward).await?;

                let (tail, stream_restored) = {
                    let mut detok = stream_detok.lock().unwrap();
                    let tail = detok.finish();
                    (tail, detok.restored_count())
                };
                if !tail.is_empty() {
                    on_delta(&tail);
                }

                // Restore tokens in final response content & tool-call arguments before local tools or approvals see them.
                let resp_restored = restore_chat_response(&mut resp, &map);

                // Phase 3 T2 taint: any run that handles restored real values is marked T2-tainted.
                if stream_restored > 0 || resp_restored > 0 {
                    mark_active_run_tainted();
                }

                Ok(resp)
            }
        }
    }

    async fn embed(&self, texts: &[String]) -> Result<Vec<Vec<f32>>> {
        match self.config.mode {
            PrivacyMode::Off => self.inner.embed(texts).await,
            PrivacyMode::Shadow => {
                let provider = self.inner.requested_provider();
                let summary = scan_texts(texts, &provider, self.config.max_scan_bytes);
                let decision = if summary.detector_error.is_some() {
                    "shadow_error"
                } else {
                    "shadow"
                };
                self.record_audit("privacy.shadow", decision, &summary);
                self.inner.embed(texts).await
            }
            PrivacyMode::Enforce => {
                let provider = self.inner.requested_provider();
                let start = Instant::now();
                let mut map = TokenMap::new();
                let mut counts: BTreeMap<PiiKind, usize> = BTreeMap::new();
                let mut scanned_fields = 0usize;
                let mut scanned_bytes = 0usize;
                let mut masked_texts = Vec::with_capacity(texts.len());

                for s in texts {
                    if s.is_empty() {
                        masked_texts.push(String::new());
                        continue;
                    }
                    scanned_fields += 1;
                    scanned_bytes += s.len();
                    match map.tokenize_with_limit(s, self.config.max_scan_bytes) {
                        Ok((masked, spans)) => {
                            for (k, n) in count_by_kind(&spans) {
                                *counts.entry(k).or_insert(0) += n;
                            }
                            masked_texts.push(masked);
                        }
                        Err(err) => {
                            let summary = ShadowSummary {
                                call_kind: "embed".to_string(),
                                provider: provider.clone(),
                                total_spans: counts.values().sum(),
                                counts,
                                scanned_fields,
                                scanned_bytes,
                                latency_us: start.elapsed().as_micros() as u64,
                                detector_error: Some(err.to_string()),
                            };
                            self.record_audit("privacy.enforce", "enforce_error", &summary);
                            let action = evaluate_phase2_policy::<()>(&Err(err), provider_is_local(&provider));
                            match action {
                                Phase2Action::Proceed => unreachable!(),
                                Phase2Action::FallbackLocalOnly { reason } => {
                                    bail!("privacy detector failed closed on embed (requires LocalOnly): {reason}");
                                }
                                Phase2Action::FailClosedBlock { reason } => {
                                    bail!("privacy detector failed closed on embed (cloud call blocked): {reason}");
                                }
                            }
                        }
                    }
                }
                let summary = ShadowSummary {
                    call_kind: "embed".to_string(),
                    provider,
                    total_spans: counts.values().sum(),
                    counts,
                    scanned_fields,
                    scanned_bytes,
                    latency_us: start.elapsed().as_micros() as u64,
                    detector_error: None,
                };
                self.record_audit("privacy.enforce", "enforce", &summary);
                self.inner.embed(&masked_texts).await
            }
        }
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

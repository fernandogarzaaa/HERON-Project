//! Native Rust privacy layer for Heron (Phase 1: shadow mode).
//!
//! Sits in front of every outgoing model provider call (`OpenAI`, `Anthropic`, `Gemini`,
//! `OpenRouter`, and CLI providers) via [`PrivacyLlm`]. In Phase 1 (`PrivacyMode::Shadow`),
//! outgoing requests remain byte-identical while the deterministic PII detector logs
//! counts, types, and latency (never raw values) to Heron's append-only audit log.
//!
//! Tokenization and detokenization are owner-only primitives sealed at rest with
//! [`crate::fieldcrypt`]; they are never exposed through MCP, agent tools, or the phone router.

pub mod detector;
pub mod shadow;
pub mod tokenizer;

pub use detector::{detect, detect_with_limit, DetectorError, PiiKind, Span};
pub use shadow::{scan_chat_request, scan_texts, PrivacyLlm, ShadowSummary};
pub use tokenizer::{TokenMap, TOKEN_CLOSE, TOKEN_OPEN};

use serde::{Deserialize, Serialize};

/// Operating mode for the model-egress privacy layer.
///
/// Phase 1 ships `Off` and `Shadow` only. Enforcement (`Enforce`) waits for owner review
/// of the Phase 1 shadow report.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum PrivacyMode {
    /// Bypass PII scanning completely.
    Off,
    /// Scan outgoing model calls and log counts/types/latency only; requests stay byte-identical.
    /// Safe default: zero behavioral impact on prompts, zero raw values logged, detector errors
    /// are recorded without crashing or altering the call.
    #[default]
    Shadow,
}

/// Privacy layer settings under `[privacy]` in `config.toml`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct PrivacyConfig {
    pub mode: PrivacyMode,
    /// Maximum UTF-8 bytes scanned per single text field before the detector returns
    /// [`DetectorError::InputTooLarge`]. Default: 4 MiB.
    pub max_scan_bytes: usize,
}

impl Default for PrivacyConfig {
    fn default() -> Self {
        Self {
            mode: PrivacyMode::Shadow,
            max_scan_bytes: 4 * 1024 * 1024,
        }
    }
}

impl PrivacyConfig {
    pub fn is_default(&self) -> bool {
        *self == Self::default()
    }
}

/// Fail-closed policy decision for Phase 2 enforcement.
///
/// In Phase 1 (`Shadow`), detector errors are logged and never block the call.
/// In Phase 2 (`Enforce`), any detector error MUST fail closed: either fall back to
/// `ModelPolicy::LocalOnly` (when a local model is available) or block the cloud call.
/// A call with a detector error is NEVER sent unmasked to a cloud provider.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Phase2Action {
    /// Detector succeeded; mask spans before sending and detokenize on reply.
    Proceed,
    /// Detector failed and a local model is available; route to `LocalOnly`.
    FallbackLocalOnly { reason: String },
    /// Detector failed and no local fallback is available; refuse the outgoing cloud call.
    FailClosedBlock { reason: String },
}

/// Evaluate the Phase 2 fail-closed contract for a detector outcome.
pub fn evaluate_phase2_policy<T>(
    detector_result: &Result<T, DetectorError>,
    local_fallback_available: bool,
) -> Phase2Action {
    match detector_result {
        Ok(_) => Phase2Action::Proceed,
        Err(err) => {
            let reason = err.to_string();
            if local_fallback_available {
                Phase2Action::FallbackLocalOnly { reason }
            } else {
                Phase2Action::FailClosedBlock { reason }
            }
        }
    }
}

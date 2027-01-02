//! Native Rust privacy layer for Heron (Phase 1 shadow, Phase 2 enforce, Phase 3 at-rest encryption & in-memory FTS5).
//!
//! Sits in front of every outgoing model provider call (OpenAI, Anthropic, Gemini,
//! OpenRouter, and CLI providers) via PrivacyLlm.
//! - Off: bypass scanning.
//! - Shadow (default): outgoing requests remain byte-identical; counts, types, and latency are logged.
//! - Enforce: replaces detected PII in outgoing provider requests with typed reversible tokens
//!   (⟦EMAIL_1⟧, etc.), fails closed on detector errors, restores tokens safely in streaming deltas,
//!   responses, and tool-call arguments (so local tools and owner approval cards see real values),
//!   and marks any run that handles restored real values as T2-tainted.
//!
//! Tokenization, detokenization, sealed persistence, and policy edits are owner-only primitives
//! never exposed through MCP, agent tools, or the phone router.

pub mod detector;
pub mod search;
pub mod shadow;
pub mod tokenizer;

pub use detector::{detect, detect_with_limit, DetectorError, PiiKind, Span};
pub use search::{SealedFtsIndex, SearchHit};
pub use shadow::{
    mark_active_run_tainted, mark_t2_tainted, scan_chat_request, scan_texts, scope_taint,
    PrivacyLlm, ShadowSummary,
};
pub use tokenizer::{StreamingDetokenizer, TokenMap, TOKEN_CLOSE, TOKEN_OPEN};

use serde::{Deserialize, Serialize};

/// Operating mode for the model-egress privacy layer.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum PrivacyMode {
    /// Bypass PII scanning completely.
    Off,
    /// Scan outgoing model calls and log counts/types/latency only; requests stay byte-identical.
    #[default]
    Shadow,
    /// Mask detected PII in outgoing provider requests with run-scoped tokens and restore safely
    /// in responses, streaming deltas, and tool-call arguments. Fails closed on detector errors.
    Enforce,
}

impl PrivacyMode {
    pub fn as_str(self) -> &'static str {
        match self {
            PrivacyMode::Off => "off",
            PrivacyMode::Shadow => "shadow",
            PrivacyMode::Enforce => "enforce",
        }
    }

    pub fn parse(s: &str) -> Option<Self> {
        match s.trim().to_ascii_lowercase().as_str() {
            "off" => Some(PrivacyMode::Off),
            "shadow" => Some(PrivacyMode::Shadow),
            "enforce" => Some(PrivacyMode::Enforce),
            _ => None,
        }
    }
}

/// Privacy layer settings under [privacy] in config.toml.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct PrivacyConfig {
    pub mode: PrivacyMode,
    /// Maximum UTF-8 bytes scanned per single text field before the detector returns
    /// DetectorError::InputTooLarge. Default: 4 MiB.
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
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Phase2Action {
    /// Detector succeeded; mask spans before sending and detokenize on reply.
    Proceed,
    /// Detector failed and a local model is available; route to LocalOnly.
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

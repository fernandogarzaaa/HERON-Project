//! Shared retry and stream-size limits for provider transports.

use std::time::Duration;

pub(super) fn model_client(timeout_secs: u64) -> crate::http_client::LazyClient {
    crate::http_client::LazyClient::new(move || {
        reqwest::Client::builder()
            .connect_timeout(Duration::from_secs(20))
            .timeout(Duration::from_secs(timeout_secs))
            .user_agent(concat!("heron/", env!("CARGO_PKG_VERSION")))
            .build()
    })
}

/// Smallest reply allowance ever sent to a model.
pub(super) const MIN_REPLY_TOKENS: u32 = 2048;
/// Longest single event line accepted from a model server, and largest non-streamed reply.
pub(super) const MAX_EVENT_LINE: usize = 8 * 1024 * 1024;
pub(super) const MAX_PLAIN_BODY: usize = 32 * 1024 * 1024;
/// More parallel tool calls than this in one reply is a malformed stream, not a plan.
pub(super) const MAX_TOOL_CALLS: usize = 64;
/// Anthropic content blocks in one reply, same bound as tool calls.
pub(super) const MAX_BLOCKS: usize = 64;

#[derive(Debug)]
pub(super) struct CallError {
    pub msg: String,
    pub retryable: bool,
    pub status: u16,
    /// How long the provider asked us to wait before trying again.
    pub retry_after: Option<Duration>,
}

impl CallError {
    pub fn retryable(msg: String) -> Self {
        CallError { msg, retryable: true, status: 0, retry_after: None }
    }
    pub fn fatal(msg: String, status: u16) -> Self {
        CallError { msg, retryable: false, status, retry_after: None }
    }
}

/// How long to wait before retry number `attempt` (0-based). A provider's own Retry-After wins over
/// our backoff, within reason: hammering a rate-limited service only makes the limit last longer.
pub(super) fn retry_delay(attempt: u32, retry_after: Option<Duration>) -> Duration {
    match retry_after {
        Some(asked) => asked.clamp(Duration::from_millis(200), Duration::from_secs(60)),
        None => Duration::from_millis(500 * 2u64.pow(attempt.min(6))),
    }
}

pub(super) fn retry_after_header(headers: &reqwest::header::HeaderMap) -> Option<Duration> {
    headers
        .get("retry-after")
        .and_then(|v| v.to_str().ok())
        .and_then(|v| v.trim().parse::<f64>().ok())
        .filter(|s| *s >= 0.0)
        .map(Duration::from_secs_f64)
}

/// 429, 408, 5xx, and Anthropic's 529 overloaded are worth another try.
pub(super) fn status_is_retryable(status: reqwest::StatusCode) -> bool {
    status.as_u16() == 429 || status.as_u16() == 408 || status.as_u16() == 529 || status.is_server_error()
}

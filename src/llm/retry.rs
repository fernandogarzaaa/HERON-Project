//! Shared retry and stream-size limits for provider transports.

use std::time::Duration;

#[derive(Clone, Copy, PartialEq, Eq)]
pub(super) enum ModelUse {
    Standard,
    Comparison,
}

impl ModelUse {
    pub(super) fn check_usage(self, complete: bool) -> Result<(), CallError> {
        if self == Self::Comparison && !complete {
            return Err(CallError::fatal("The comparison needs both token counters.".into(), 0));
        }
        Ok(())
    }

    pub(super) fn missing_identity(self, requested: &str) -> &str {
        match self {
            Self::Standard => requested,
            Self::Comparison => "[unrecognized model]",
        }
    }
}

pub(super) fn model_client(timeout_secs: u64, base_url: &str) -> crate::http_client::LazyClient {
    let local = super::endpoint_is_local(base_url);
    crate::http_client::LazyClient::new(move || {
        let mut builder = reqwest::Client::builder();
        if local {
            builder = builder.no_proxy();
        }
        builder.redirect(reqwest::redirect::Policy::none())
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
        .and_then(|s| Duration::try_from_secs_f64(s).ok())
}

/// 429, 408, 5xx, and Anthropic's 529 overloaded are worth another try.
pub(super) fn status_is_retryable(status: reqwest::StatusCode) -> bool {
    status.as_u16() == 429 || status.as_u16() == 408 || status.as_u16() == 529 || status.is_server_error()
}

#[cfg(test)]
mod tests {
    use super::*;
    use axum::{http::StatusCode, response::Redirect, routing::{any, post}, Router};
    use std::sync::{Arc, atomic::{AtomicUsize, Ordering}};

    #[test]
    fn a_wait_no_clock_can_hold_is_left_out() {
        let after = |value: &str| {
            let mut headers = reqwest::header::HeaderMap::new();
            headers.insert("retry-after", value.parse().unwrap());
            retry_after_header(&headers)
        };
        assert_eq!(after("1.5"), Some(Duration::from_millis(1500)));
        for value in ["inf", "1e400", "1e30", "-1", "NaN", "soon"] {
            assert_eq!(after(value), None, "{value}");
        }
    }

    #[test]
    fn both_trial_adapters_require_the_approved_key_at_dispatch() -> anyhow::Result<()> {
        use crate::{config::Config, llm::comparison_client, util::sha256_hex};

        let home = tempfile::tempdir()?;
        let mut cfg = Config { home: home.path().to_owned(), ..Default::default() };
        cfg.enroll_test_vault();
        cfg.llm.base_url = "https://trial.invalid/v1".into();
        cfg.llm.key_saved_for = crate::accounts::origin(&cfg.llm.base_url).unwrap();
        cfg.llm.api_key_env = "HERON_TRIAL_FIXTURE_UNUSED".into();
        cfg.llm.model = "trial".into();
        cfg.llm.switch_accounts = false;
        cfg.llm.fallback_models.clear();
        cfg.llm.max_retries = 0;
        let approved = sha256_hex(b"fixture-first");
        for provider in ["http", "anthropic"] {
            cfg.llm.provider = provider.into();
            cfg.store_api_key("fixture-first")?;
            assert!(comparison_client(&cfg, Some(&approved)).is_ok());
            cfg.store_api_key("fixture-new")?;
            assert!(comparison_client(&cfg, Some(&approved)).is_err());
            assert!(comparison_client(&cfg, None).is_err());
        }
        Ok(())
    }

    #[tokio::test]
    async fn both_trial_adapters_refuse_redirects_and_require_reported_identity() -> anyhow::Result<()> {
        use crate::{config::Config, llm::{comparison_client, ChatRequest, Message}};
        use axum::{extract::Path, http::HeaderMap, response::IntoResponse, Json};
        use serde_json::{json, Value};

        async fn reply(
            Path(variant): Path<String>,
            headers: HeaderMap,
            Json(input): Json<Value>,
        ) -> axum::response::Response {
            assert!(!headers.contains_key("authorization") && !headers.contains_key("x-api-key"));
            assert_eq!(input["model"], "trial");
            if variant == "temporary" {
                return Redirect::temporary("/other").into_response();
            }
            if variant == "permanent" {
                return Redirect::permanent("/other").into_response();
            }
            let mut response = if headers.contains_key("anthropic-version") {
                json!({"type":"message","role":"assistant","content":[{"type":"text","text":"ok"}],
                       "stop_reason":"end_turn","usage":{"input_tokens":3,"output_tokens":1}})
            } else {
                json!({"choices":[{"message":{"role":"assistant","content":"ok"},"finish_reason":"stop"}],
                       "usage":{"prompt_tokens":3,"completion_tokens":1}})
            };
            match variant.as_str() {
                "absent" | "input" | "output" => {
                    response["model"] = json!("trial");
                    let usage = response["usage"].as_object_mut().unwrap();
                    usage.retain(|name, _| match variant.as_str() {
                        "input" => matches!(name.as_str(), "input_tokens" | "prompt_tokens"),
                        "output" => matches!(name.as_str(), "output_tokens" | "completion_tokens"),
                        _ => false,
                    });
                }
                "missing" => {}
                _ => response["model"] = json!(variant),
            }
            Json(response).into_response()
        }

        let home = tempfile::tempdir()?;
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await?;
        let endpoint = format!("http://{}", listener.local_addr()?);
        let forwarded = Arc::new(AtomicUsize::new(0));
        let attempts = forwarded.clone();
        let router = Router::new()
            .route("/{variant}/v1/chat/completions", post(reply))
            .route("/{variant}/v1/messages", post(reply))
            .route("/other", any(move || async move {
                attempts.fetch_add(1, Ordering::SeqCst);
                StatusCode::OK
            }));
        let serving = tokio::spawn(async move { axum::serve(listener, router).await });
        for provider in ["http", "anthropic"] {
            let mut cfg = Config { home: home.path().to_owned(), ..Default::default() };
            cfg.enroll_test_vault();
            cfg.llm.provider = provider.into();
            cfg.llm.model = "trial".into();
            cfg.llm.api_key_env = "HERON_TRIAL_FIXTURE_UNUSED".into();
            cfg.llm.switch_accounts = false;
            cfg.llm.fallback_models.clear();
            cfg.llm.max_retries = 0;
            cfg.llm.request_timeout_secs = 5;
            for mode in ["trial", "missing", "changed", "absent", "input", "output", "temporary", "permanent"] {
                cfg.llm.base_url = format!("{endpoint}/{mode}/v1");
                assert!(cfg.api_key().is_none());
                let client = comparison_client(&cfg, None)?;
                let request = ChatRequest {
                    messages: vec![Message::user("synthetic")],
                    model: Some("trial".into()),
                    ..Default::default()
                };
                let answer = client.chat(request, &|_| {}).await;
                match mode {
                    "absent" | "input" | "output" | "temporary" | "permanent" => assert!(answer.is_err()),
                    "missing" => assert_eq!(answer?.model, "[unrecognized model]"),
                    other => assert_eq!(answer?.model, other),
                }
            }
            cfg.llm.fallback_models.push("other".into());
            assert!(comparison_client(&cfg, None).is_err());
        }
        assert_eq!(forwarded.load(Ordering::SeqCst), 0);
        serving.abort();
        Ok(())
    }

    #[tokio::test]
    async fn streamed_comparisons_require_the_final_output_count() -> anyhow::Result<()> {
        use crate::{config::Config, llm::{comparison_client, ChatRequest, Message}};
        use axum::{extract::Path, http::header::CONTENT_TYPE};
        use serde_json::json;

        async fn compatible(Path(mode): Path<String>) -> impl axum::response::IntoResponse {
            let mut answer = json!({"model":"trial","choices":[{"delta":{"content":"ok"}}]});
            let mut finish = json!({"choices":[{"delta":{},"finish_reason":"stop"}]});
            let usage = json!({"prompt_tokens":7,"completion_tokens":12});
            if mode == "early" || mode == "split" {
                answer["usage"] = json!({"prompt_tokens":7,"completion_tokens":1});
            }
            if mode.starts_with("cache-") {
                answer["usage"] = json!({"prompt_tokens":7,"completion_tokens":1,"prompt_tokens_details":{"cached_tokens":6}});
            }
            if mode == "finish" {
                finish["usage"] = usage.clone();
            }
            let mut frames = vec![answer];
            if mode != "done" {
                frames.push(finish);
            }
            if mode == "split" {
                frames.push(json!({"choices":[],"usage":{"completion_tokens":12}}));
            }
            if matches!(mode.as_str(), "complete" | "done" | "late") {
                frames.push(json!({"choices":[],"usage":usage}));
            }
            if mode == "cache-reset" {
                frames.push(json!({"choices":[],"usage":usage}));
            }
            if mode == "cache-write" || mode == "cache-excess" {
                let written = if mode == "cache-write" { 4 } else { 8 };
                frames.push(json!({"choices":[],"usage":{"prompt_tokens":7,"completion_tokens":12,
                    "prompt_tokens_details":{"cache_write_tokens":written}}}));
            }
            if mode == "late" {
                frames.push(json!({"choices":[{"delta":{"content":"!"}}]}));
            }
            let mut stream: String = frames.iter().map(|frame| format!("data: {frame}\n\n")).collect();
            stream.push_str("data: [DONE]\n\n");
            ([(CONTENT_TYPE, "text/event-stream")], stream)
        }

        async fn events(Path(mode): Path<String>) -> impl axum::response::IntoResponse {
            let mut frames = vec![
                json!({"type":"message_start","message":{"model":"trial","usage":{"input_tokens":7,"output_tokens":1}}}),
                json!({"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}),
                json!({"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"ok"}}),
                json!({"type":"content_block_stop","index":0}),
            ];
            if mode == "partial" {
                frames.push(json!({"type":"message_delta","delta":{},"usage":{"output_tokens":4}}));
            }
            if mode != "stop" {
                let mut last = json!({"type":"message_delta","delta":{"stop_reason":"end_turn"}});
                if mode == "complete" || mode == "late" {
                    last["usage"] = json!({"output_tokens":12});
                }
                frames.push(last);
            }
            if mode == "late" {
                frames.push(json!({"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"!"}}));
            }
            frames.push(json!({"type":"message_stop"}));
            let stream: String = frames.iter().map(|frame| format!("data: {frame}\n\n")).collect();
            ([(CONTENT_TYPE, "text/event-stream")], stream)
        }

        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await?;
        let origin = listener.local_addr()?;
        let router = Router::new()
            .route("/{mode}/v1/messages", post(events))
            .route("/{mode}/v1/chat/completions", post(compatible));
        let server = tokio::spawn(async move { axum::serve(listener, router).await });
        let home = tempfile::tempdir()?;
        let mut cfg = Config { home: home.path().to_owned(), ..Default::default() };
        cfg.enroll_test_vault();
        cfg.llm.model = "trial".into();
        cfg.llm.api_key_env = "HERON_TRIAL_FIXTURE_UNUSED".into();
        cfg.llm.switch_accounts = false;
        cfg.llm.fallback_models.clear();
        cfg.llm.max_retries = 0;
        cfg.llm.request_timeout_secs = 5;
        let mut unexpected = Vec::new();
        for (provider, modes) in [
            ("anthropic", &["complete", "missing", "partial", "stop", "late"][..]),
            ("http", &["finish", "complete", "done", "early", "split", "late", "cache-reset", "cache-write", "cache-excess"][..]),
        ] {
            cfg.llm.provider = provider.into();
            for &mode in modes {
                cfg.llm.base_url = format!("http://{origin}/{mode}/v1");
                assert!(cfg.api_key().is_none());
                let client = comparison_client(&cfg, None)?;
                let request = ChatRequest { messages: vec![Message::user("sample")], ..Default::default() };
                let reply = client.chat(request, &|_| {}).await;
                if matches!(mode, "finish" | "complete" | "done" | "cache-reset" | "cache-write") {
                    let usage = reply?.usage;
                    assert_eq!((usage.prompt_tokens, usage.completion_tokens), (7, 12));
                    assert_eq!((usage.cache_read_tokens, usage.cache_creation_tokens),
                               (0, if mode == "cache-write" { 4 } else { 0 }), "{mode}");
                } else if let Err(error) = reply {
                    assert!(error.to_string().contains("both token counters"), "{provider} {mode}: {error}");
                } else {
                    unexpected.push((provider, mode));
                }
            }
        }
        server.abort();
        assert!(unexpected.is_empty(), "accepted incomplete usage for {unexpected:?}");
        Ok(())
    }

    #[tokio::test]
    async fn comparison_does_not_replay_a_request_at_a_redirect() -> anyhow::Result<()> {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await?;
        let endpoint = format!("http://{}/compare", listener.local_addr()?);
        let forwarded = Arc::new(AtomicUsize::new(0));
        let attempts = forwarded.clone();
        let router = Router::new()
            .route("/compare", post(|| async { Redirect::temporary("/other") }))
            .route("/other", any(move || async move {
                attempts.fetch_add(1, Ordering::SeqCst);
                StatusCode::OK
            }));
        let serving = tokio::spawn(async move { axum::serve(listener, router).await });
        for origin in ["https://fixture.invalid", "http://127.0.0.1"] {
            let client = model_client(5, origin);
            let response = client.get().await?.post(&endpoint).body("synthetic input").send().await?;
            assert_eq!(response.status(), StatusCode::TEMPORARY_REDIRECT);
        }
        assert_eq!(forwarded.load(Ordering::SeqCst), 0);
        serving.abort();
        Ok(())
    }
}

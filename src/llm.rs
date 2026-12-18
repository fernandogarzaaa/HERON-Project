//! Provider-agnostic LLM client for any OpenAI-compatible chat-completions endpoint.
//! Streaming, tool calls, retries with backoff, and model fallback.

use crate::config::Config;
use anyhow::{anyhow, bail, Result};
use async_trait::async_trait;
use futures_util::StreamExt;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::time::Duration;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Message {
    pub role: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub content: Option<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub tool_calls: Vec<ToolCall>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub tool_call_id: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct ToolCall {
    pub id: String,
    #[serde(rename = "type", default = "function_kind")]
    pub kind: String,
    pub function: FunctionCall,
}

fn function_kind() -> String {
    "function".into()
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct FunctionCall {
    pub name: String,
    pub arguments: String,
}

impl Message {
    pub fn system(s: impl Into<String>) -> Self {
        Message { role: "system".into(), content: Some(s.into()), tool_calls: vec![], tool_call_id: None }
    }
    pub fn user(s: impl Into<String>) -> Self {
        Message { role: "user".into(), content: Some(s.into()), tool_calls: vec![], tool_call_id: None }
    }
    pub fn assistant(s: impl Into<String>) -> Self {
        Message { role: "assistant".into(), content: Some(s.into()), tool_calls: vec![], tool_call_id: None }
    }
    pub fn tool(id: impl Into<String>, s: impl Into<String>) -> Self {
        Message { role: "tool".into(), content: Some(s.into()), tool_calls: vec![], tool_call_id: Some(id.into()) }
    }
    pub fn text(&self) -> &str {
        self.content.as_deref().unwrap_or("")
    }
}

#[derive(Debug, Clone, Default)]
pub struct ChatRequest {
    pub messages: Vec<Message>,
    /// OpenAI-format tool definitions.
    pub tools: Vec<Value>,
    /// Override the configured model (e.g. the fast model for background work).
    pub model: Option<String>,
    pub max_tokens: Option<u32>,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq)]
pub struct Usage {
    pub prompt_tokens: u64,
    pub completion_tokens: u64,
}

#[derive(Debug, Clone)]
pub struct ChatResponse {
    pub message: Message,
    pub usage: Usage,
    pub model: String,
}

pub type DeltaFn<'a> = &'a (dyn Fn(&str) + Send + Sync);

#[async_trait]
pub trait Llm: Send + Sync {
    /// Run one chat completion. `on_delta` receives assistant text as it streams.
    async fn chat(&self, req: ChatRequest, on_delta: DeltaFn<'_>) -> Result<ChatResponse>;

    async fn embed(&self, _texts: &[String]) -> Result<Vec<Vec<f32>>> {
        bail!("embeddings not supported by this provider")
    }

    /// Which model acts, for the activity log: `(provider, cli_version)`.
    fn audit_identity(&self) -> (String, String) {
        ("unknown".into(), String::new())
    }
}

pub struct HttpLlm {
    client: reqwest::Client,
    base_url: String,
    /// The settings the key is read from, on the first request. Reading it in
    /// `from_config` asked the macOS Keychain during startup, on the main thread,
    /// and a prompt there held up `heron serve --print-endpoint`.
    cfg: Config,
    api_key: std::sync::OnceLock<Option<String>>,
    models: Vec<String>,
    embedding_model: String,
    max_tokens: u32,
    max_retries: u32,
}

impl HttpLlm {
    pub fn from_config(cfg: &Config) -> Result<Self> {
        let client = reqwest::Client::builder()
            .connect_timeout(Duration::from_secs(20))
            .timeout(Duration::from_secs(cfg.llm.request_timeout_secs))
            .user_agent(concat!("heron/", env!("CARGO_PKG_VERSION")))
            .build()?;
        let mut models = vec![cfg.llm.model.clone()];
        models.extend(cfg.llm.fallback_models.iter().cloned());
        Ok(HttpLlm {
            client,
            base_url: cfg.llm.base_url.trim_end_matches('/').to_string(),
            cfg: cfg.clone(),
            api_key: std::sync::OnceLock::new(),
            models,
            embedding_model: cfg.llm.embedding_model.clone(),
            max_tokens: cfg.llm.max_tokens,
            max_retries: cfg.llm.max_retries,
        })
    }

    fn key(&self) -> Option<&str> {
        self.api_key.get_or_init(|| self.cfg.api_key()).as_deref()
    }

    fn post(&self, path: &str) -> reqwest::RequestBuilder {
        let mut rb = self.client.post(format!("{}{}", self.base_url, path));
        if let Some(k) = self.key() {
            rb = rb.bearer_auth(k);
        }
        rb
    }

    fn chat_body(&self, model: &str, req: &ChatRequest) -> Value {
        let mut body = json!({
            "model": model,
            "messages": req.messages,
            "stream": true,
            "stream_options": {"include_usage": true},
        });
        // Models that think before answering spend this allowance on the thinking too, so a small
        // cap meant for a short answer would leave no room for the answer itself.
        // OpenAI's newer models refuse `max_tokens`; other servers (Ollama, vLLM) may know only that one.
        let key = if url::Url::parse(&self.base_url).ok().and_then(|u| u.host_str().map(|h| h.eq_ignore_ascii_case("api.openai.com"))) == Some(true) { "max_completion_tokens" } else { "max_tokens" };
        body[key] = json!(req.max_tokens.unwrap_or(self.max_tokens).max(MIN_REPLY_TOKENS));
        if !req.tools.is_empty() {
            body["tools"] = Value::Array(req.tools.clone());
        }
        body
    }

    async fn chat_once(&self, model: &str, req: &ChatRequest, on_delta: DeltaFn<'_>) -> Result<ChatResponse, CallError> {
        let body = self.chat_body(model, req);
        let resp = self.post("/chat/completions").json(&body).send().await.map_err(|e| CallError::retryable(format!("network error: {e}")))?;
        let status = resp.status();
        if !status.is_success() {
            let retry_after = resp.headers().get("retry-after").and_then(|v| v.to_str().ok()).and_then(|v| v.trim().parse::<f64>().ok()).filter(|s| *s >= 0.0).map(Duration::from_secs_f64);
            let text = resp.text().await.unwrap_or_default();
            let msg = format!("{} from {}: {}", status, self.base_url, crate::util::preview(&text, 400));
            return Err(if status.as_u16() == 429 || status.is_server_error() || status.as_u16() == 408 {
                CallError { retry_after, ..CallError::retryable(msg) }
            } else {
                CallError::fatal(msg, status.as_u16())
            });
        }

        // Some servers ignore `stream` and answer with one plain JSON document instead of events.
        let plain_json = resp.headers().get("content-type").and_then(|v| v.to_str().ok()).map(|c| c.to_lowercase().contains("application/json")).unwrap_or(false);
        let mut acc = StreamAccumulator::default();
        let mut stream = resp.bytes_stream();
        let mut buf: Vec<u8> = Vec::new();
        let cut_off = |acc: &StreamAccumulator, what: String| {
            // A dropped stream after partial output is not safely retryable (text already shown).
            if acc.is_empty() { CallError::retryable(what) } else { CallError::fatal(what, 0) }
        };
        while let Some(chunk) = stream.next().await {
            let chunk = chunk.map_err(|e| cut_off(&acc, format!("stream interrupted: {e}")))?;
            buf.extend_from_slice(&chunk);
            if plain_json {
                if buf.len() > MAX_PLAIN_BODY {
                    return Err(CallError::fatal("the model's reply was too large to read".into(), 0));
                }
                continue;
            }
            while let Some(pos) = buf.iter().position(|b| *b == b'\n') {
                let line: Vec<u8> = buf.drain(..=pos).collect();
                let line = String::from_utf8_lossy(&line);
                acc.feed_line(line.trim_end(), on_delta).map_err(|e| CallError::fatal(e.to_string(), 0))?;
            }
            // A "line" that never ends is a broken or hostile server, not a reply: stop reading it.
            if buf.len() > MAX_EVENT_LINE {
                return Err(cut_off(&acc, "the model's server sent a line too long to be a reply".into()));
            }
        }
        if plain_json {
            let v: Value = serde_json::from_slice(&buf).map_err(|e| CallError::retryable(format!("unreadable reply from model: {e}")))?;
            acc.feed_value(&v, on_delta).map_err(|e| CallError::fatal(e.to_string(), 0))?;
        } else if !buf.is_empty() {
            let line = String::from_utf8_lossy(&buf).to_string();
            acc.feed_line(line.trim_end(), on_delta).map_err(|e| CallError::fatal(e.to_string(), 0))?;
        }
        if acc.is_empty() {
            // Thinking arrived but no answer: asking again the same way would end the same way.
            if acc.thought() {
                return Err(CallError::fatal("the model used its whole reply allowance on thinking and gave no answer. Raise max_tokens in Settings, or choose a model that thinks less".into(), 0));
            }
            return Err(CallError::retryable("empty response from model".into()));
        }
        // The connection closing is not the same as the reply being finished. Without the end marker,
        // a tool call may be missing half its arguments, so it must not be carried out.
        if !acc.is_complete() {
            return Err(CallError::fatal("the model's reply was cut off before it finished".into(), 0));
        }
        Ok(acc.finish(model))
    }
}

/// Smallest reply allowance ever sent to a model.
const MIN_REPLY_TOKENS: u32 = 2048;
/// Longest single event line accepted from a model server, and largest non-streamed reply.
const MAX_EVENT_LINE: usize = 8 * 1024 * 1024;
const MAX_PLAIN_BODY: usize = 32 * 1024 * 1024;
/// More parallel tool calls than this in one reply is a malformed stream, not a plan.
const MAX_TOOL_CALLS: usize = 64;

#[derive(Debug)]
struct CallError {
    msg: String,
    retryable: bool,
    status: u16,
    /// How long the provider asked us to wait before trying again.
    retry_after: Option<Duration>,
}

impl CallError {
    fn retryable(msg: String) -> Self {
        CallError { msg, retryable: true, status: 0, retry_after: None }
    }
    fn fatal(msg: String, status: u16) -> Self {
        CallError { msg, retryable: false, status, retry_after: None }
    }
}

/// How long to wait before retry number `attempt` (0-based). A provider's own Retry-After wins over
/// our backoff, within reason: hammering a rate-limited service only makes the limit last longer.
fn retry_delay(attempt: u32, retry_after: Option<Duration>) -> Duration {
    match retry_after {
        Some(asked) => asked.clamp(Duration::from_millis(200), Duration::from_secs(60)),
        None => Duration::from_millis(500 * 2u64.pow(attempt.min(6))),
    }
}

/// Assembles a streamed chat completion (SSE `data:` lines) into a single message.
#[derive(Default)]
pub struct StreamAccumulator {
    content: String,
    calls: Vec<ToolCall>,
    usage: Usage,
    saw_any: bool,
    /// The provider said the reply is finished (`[DONE]`, a finish reason, or a whole non-streamed message).
    done: bool,
    /// The model sent its thinking (which is not shown or kept).
    reasoned: bool,
}

impl StreamAccumulator {
    pub fn is_empty(&self) -> bool {
        !self.saw_any
    }

    pub fn thought(&self) -> bool {
        self.reasoned
    }

    pub fn is_complete(&self) -> bool {
        self.done
    }

    pub fn feed_line(&mut self, line: &str, on_delta: DeltaFn<'_>) -> Result<()> {
        let Some(data) = line.strip_prefix("data:") else { return Ok(()) };
        let data = data.trim();
        if data == "[DONE]" {
            self.done = true;
        }
        if data.is_empty() || data == "[DONE]" {
            return Ok(());
        }
        match serde_json::from_str::<Value>(data) {
            Ok(v) => self.feed_value(&v, on_delta),
            Err(_) => Ok(()), // tolerate keep-alives / provider comments
        }
    }

    /// Take in one decoded event (or a whole non-streamed reply).
    pub fn feed_value(&mut self, v: &Value, on_delta: DeltaFn<'_>) -> Result<()> {
        if let Some(err) = v.get("error").filter(|e| !e.is_null()) {
            let text = err.get("message").and_then(|m| m.as_str()).map(|m| m.to_string()).unwrap_or_else(|| err.to_string());
            bail!("provider error: {}", crate::util::preview(&text, 400));
        }
        if let Some(u) = v.get("usage").filter(|u| u.is_object()) {
            self.usage.prompt_tokens = u["prompt_tokens"].as_u64().unwrap_or(0);
            self.usage.completion_tokens = u["completion_tokens"].as_u64().unwrap_or(0);
        }
        let Some(choice) = v.get("choices").and_then(|c| c.get(0)) else { return Ok(()) };
        // Non-streaming shape (some servers ignore `stream`): choices[0].message
        if choice.get("finish_reason").map(|f| !f.is_null()).unwrap_or(false) || choice.get("message").is_some() {
            self.done = true;
        }
        let delta = choice.get("delta").or_else(|| choice.get("message"));
        let Some(delta) = delta else { return Ok(()) };
        if ["reasoning", "reasoning_content"].iter().any(|k| delta.get(*k).and_then(|r| r.as_str()).map(|r| !r.is_empty()).unwrap_or(false)) {
            self.reasoned = true;
        }
        if let Some(text) = delta.get("content").and_then(|c| c.as_str()) {
            if !text.is_empty() {
                self.saw_any = true;
                self.content.push_str(text);
                on_delta(text);
            }
        }
        if let Some(tcs) = delta.get("tool_calls").and_then(|t| t.as_array()) {
            for (pos, tc) in tcs.iter().enumerate() {
                self.saw_any = true;
                // The position comes from the server: never let it decide how much memory to set aside.
                let idx = tc.get("index").and_then(|i| i.as_u64()).unwrap_or(pos as u64);
                if idx >= MAX_TOOL_CALLS as u64 {
                    bail!("the model's server sent a malformed tool call (position {idx})");
                }
                let idx = idx as usize;
                while self.calls.len() <= idx {
                    self.calls.push(ToolCall { id: String::new(), kind: "function".into(), function: FunctionCall { name: String::new(), arguments: String::new() } });
                }
                let call = &mut self.calls[idx];
                if let Some(id) = tc.get("id").and_then(|i| i.as_str()) {
                    if !id.is_empty() {
                        call.id = id.to_string();
                    }
                }
                if let Some(f) = tc.get("function") {
                    if let Some(n) = f.get("name").and_then(|n| n.as_str()) {
                        call.function.name.push_str(n);
                    }
                    match f.get("arguments") {
                        Some(Value::String(a)) => call.function.arguments.push_str(a),
                        Some(obj @ Value::Object(_)) => call.function.arguments = obj.to_string(),
                        _ => {}
                    }
                }
            }
        }
        Ok(())
    }

    pub fn finish(mut self, model: &str) -> ChatResponse {
        self.calls.retain(|c| !c.function.name.is_empty());
        for (i, c) in self.calls.iter_mut().enumerate() {
            if c.id.is_empty() {
                c.id = format!("call_{}_{}", i, uuid::Uuid::new_v4().simple());
            }
            if c.function.arguments.trim().is_empty() {
                c.function.arguments = "{}".into();
            }
        }
        ChatResponse {
            message: Message {
                role: "assistant".into(),
                content: if self.content.is_empty() { None } else { Some(self.content) },
                tool_calls: self.calls,
                tool_call_id: None,
            },
            usage: self.usage,
            model: model.to_string(),
        }
    }
}

#[async_trait]
impl Llm for HttpLlm {
    async fn chat(&self, req: ChatRequest, on_delta: DeltaFn<'_>) -> Result<ChatResponse> {
        let models: Vec<String> = match &req.model {
            Some(m) => std::iter::once(m.clone()).chain(self.models.iter().filter(|x| *x != m).cloned()).collect(),
            None => self.models.clone(),
        };
        let mut last_err = String::new();
        // Once any of the reply has been shown, starting again (or on another model) would put a second,
        // different answer after the first half of this one. Report the failure instead.
        let shown = std::sync::atomic::AtomicBool::new(false);
        let forward = |text: &str| {
            shown.store(true, std::sync::atomic::Ordering::Relaxed);
            on_delta(text);
        };
        for model in &models {
            for attempt in 0..=self.max_retries {
                match self.chat_once(model, &req, &forward).await {
                    Ok(r) => return Ok(r),
                    Err(e) => {
                        last_err = format!("[{model}] {}", e.msg);
                        // Auth errors will fail identically on every model: stop immediately.
                        if e.status == 401 || e.status == 403 {
                            return Err(anyhow!("{last_err}\nCheck your API key (see `heron doctor`)."));
                        }
                        if shown.load(std::sync::atomic::Ordering::Relaxed) {
                            return Err(anyhow!("{last_err}"));
                        }
                        if !e.retryable {
                            break; // try the next fallback model
                        }
                        if attempt < self.max_retries {
                            tokio::time::sleep(retry_delay(attempt, e.retry_after)).await;
                        }
                    }
                }
            }
        }
        Err(anyhow!("all models failed; last error: {last_err}"))
    }

    async fn embed(&self, texts: &[String]) -> Result<Vec<Vec<f32>>> {
        if self.embedding_model.is_empty() {
            bail!("no embedding model configured");
        }
        let resp = self.post("/embeddings").json(&json!({"model": self.embedding_model, "input": texts})).send().await?;
        if !resp.status().is_success() {
            bail!("embedding request failed: {}", resp.status());
        }
        let v: Value = resp.json().await?;
        let data = v["data"].as_array().ok_or_else(|| anyhow!("malformed embedding response"))?;
        Ok(data
            .iter()
            .map(|d| d["embedding"].as_array().map(|a| a.iter().filter_map(|x| x.as_f64()).map(|x| x as f32).collect()).unwrap_or_default())
            .collect())
    }

    fn audit_identity(&self) -> (String, String) {
        let host = url::Url::parse(&self.base_url).ok().and_then(|u| u.host_str().map(str::to_string)).unwrap_or_default();
        (format!("http:{host}"), String::new())
    }
}

/// Lets the app replace the model client at runtime (e.g. after the user changes settings).
pub struct SwappableLlm(std::sync::RwLock<std::sync::Arc<dyn Llm>>, std::sync::OnceLock<crate::store::Store>);

impl SwappableLlm {
    pub fn new(inner: std::sync::Arc<dyn Llm>) -> Self {
        SwappableLlm(std::sync::RwLock::new(inner), std::sync::OnceLock::new())
    }
    /// Keep a record of every call (tokens per day and model) in this store.
    pub fn meter(&self, store: crate::store::Store) {
        let _ = self.1.set(store);
    }
    pub fn swap(&self, inner: std::sync::Arc<dyn Llm>) {
        *self.0.write().unwrap() = inner;
    }
    fn current(&self) -> std::sync::Arc<dyn Llm> {
        self.0.read().unwrap().clone()
    }
}

#[async_trait]
impl Llm for SwappableLlm {
    async fn chat(&self, req: ChatRequest, on_delta: DeltaFn<'_>) -> Result<ChatResponse> {
        // Every model call an App makes comes through here, including the ones that are not turns
        // (reflection, proactive passes, automation `ask` steps): none runs before the risk notice
        // is accepted (M14).
        if let Some(store) = self.1.get() {
            crate::risk_notice::check(store)?;
        }
        // Some servers do not report usage. An estimate from the text keeps the record meaningful.
        let rough_prompt: usize = req.messages.iter().map(|m| crate::util::estimate_tokens(m.text()) + m.tool_calls.iter().map(|c| crate::util::estimate_tokens(&c.function.arguments)).sum::<usize>() + 4).sum::<usize>()
            // The tool descriptions and their parameter schemas are part of what is sent.
            + req.tools.iter().map(|t| crate::util::estimate_tokens(&t.to_string())).sum::<usize>();
        let mut resp = self.current().chat(req, on_delta).await?;
        // Callers enforce their own limits from the figures on the reply, so an estimate has to be
        // put there as well as in the record; otherwise a provider that reports nothing is never
        // counted against the background allowance.
        if resp.usage.prompt_tokens + resp.usage.completion_tokens == 0 && resp.model != "demo" {
            resp.usage.prompt_tokens = rough_prompt as u64;
            resp.usage.completion_tokens = (crate::util::estimate_tokens(resp.message.text()) + resp.message.tool_calls.iter().map(|c| crate::util::estimate_tokens(&c.function.arguments)).sum::<usize>()) as u64;
        }
        if let Some(store) = self.1.get().filter(|_| resp.model != "demo") {
            let (prompt, completion) = (resp.usage.prompt_tokens, resp.usage.completion_tokens);
            let _ = store.record_usage(&crate::usage::day_key(chrono::Local::now().date_naive()), &resp.model, prompt, completion);
            let (provider, _) = self.current().audit_identity();
            if let Some(host) = provider.strip_prefix("http:") {
                let bytes = (rough_prompt.saturating_mul(4) + resp.message.text().len()) as i64;
                crate::egress::record(store, crate::egress::Note { host, surface: "model", agent: "", session_id: "", bytes, allowed: true, approval_id: "" });
            }
        }
        Ok(resp)
    }
    async fn embed(&self, texts: &[String]) -> Result<Vec<Vec<f32>>> {
        // Embeddings send memory text to the provider: gated like chat.
        if let Some(store) = self.1.get() {
            crate::risk_notice::check(store)?;
        }
        self.current().embed(texts).await
    }
    fn audit_identity(&self) -> (String, String) {
        self.current().audit_identity()
    }
}

/// Build the model client for a configuration. `base_url = "demo"` selects the built-in demo model,
/// unless a subscription CLI provider is explicitly selected: the provider
/// choice wins over the demo sentinel, so picking a provider in Settings
/// (or via HERON_PROVIDER) never silently returns canned answers.
/// `[llm] provider` selects a subscription CLI instead of the HTTP endpoint
/// (see `cli_llm`); "http" is the default. With HERON_CASSETTE set, model calls
/// are recorded to (or replayed from) that file.
pub fn build(cfg: &Config) -> Result<std::sync::Arc<dyn Llm>> {
    build_with_store(cfg, None)
}

/// [`build`], with the store a CLI provider reads accepted versions from.
pub fn build_with_store(cfg: &Config, store: Option<&crate::store::Store>) -> Result<std::sync::Arc<dyn Llm>> {
    let cassette = std::env::var("HERON_CASSETTE").ok().filter(|p| !p.is_empty()).map(std::path::PathBuf::from);
    let replay = std::env::var("HERON_CASSETTE_MODE").map(|m| m.eq_ignore_ascii_case("replay")).unwrap_or(false);
    if let (Some(path), true) = (&cassette, replay) {
        return Ok(std::sync::Arc::new(Cassette::replay(path)?));
    }
    // A misspelled provider must fail loudly here, not fall through to
    // HTTP: the user asked for a subscription CLI and would otherwise
    // be charged on the previous endpoint, or get canned demo answers
    // when the demo sentinel is set. This runs before the demo check
    // for exactly that reason.
    let provider = cfg.llm.provider.trim();
    if !provider.is_empty() && provider != "http" && !crate::cli_llm::is_cli_provider(provider) {
        let mut ids = crate::cli_llm::providers()
            .into_iter()
            .map(|s| s.id)
            .collect::<Vec<_>>();
        ids.insert(0, "http");
        bail!(
            "unknown [llm] provider \"{provider}\". Set provider to one of: {}.",
            ids.join(", ")
        );
    }
    let inner: std::sync::Arc<dyn Llm> = if is_demo(cfg) {
        std::sync::Arc::new(DemoLlm)
    } else if crate::cli_llm::is_cli_provider(cfg.llm.provider.trim()) {
        std::sync::Arc::new(crate::cli_llm::CliLlm::from_config(std::sync::Arc::new(cfg.clone()), store.cloned())?)
    } else {
        std::sync::Arc::new(HttpLlm::from_config(cfg)?)
    };
    Ok(match cassette {
        Some(path) => std::sync::Arc::new(Cassette::record(inner, &path)),
        None => inner,
    })
}

/// Record-and-replay of model calls, so a run made once against a real model can be repeated exactly
/// (and for free) in tests. Each call is keyed by a hash of the conversation so far and the tools on
/// offer; the system prompt is left out because it contains the date and local paths.
pub struct Cassette {
    inner: Option<std::sync::Arc<dyn Llm>>,
    path: std::path::PathBuf,
    recorded: std::sync::Mutex<std::collections::HashMap<String, std::collections::VecDeque<(Message, Usage)>>>,
}

impl Cassette {
    pub fn record(inner: std::sync::Arc<dyn Llm>, path: &std::path::Path) -> Self {
        Cassette { inner: Some(inner), path: path.to_path_buf(), recorded: Default::default() }
    }

    pub fn replay(path: &std::path::Path) -> Result<Self> {
        let text = std::fs::read_to_string(path).map_err(|e| anyhow!("cannot read the recording {}: {e}", path.display()))?;
        let mut recorded: std::collections::HashMap<String, std::collections::VecDeque<(Message, Usage)>> = Default::default();
        for line in text.lines().filter(|l| !l.trim().is_empty()) {
            let v: Value = serde_json::from_str(line)?;
            let message: Message = serde_json::from_value(v["message"].clone())?;
            let usage: Usage = serde_json::from_value(v["usage"].clone()).unwrap_or_default();
            recorded.entry(v["key"].as_str().unwrap_or("").to_string()).or_default().push_back((message, usage));
        }
        Ok(Cassette { inner: None, path: path.to_path_buf(), recorded: std::sync::Mutex::new(recorded) })
    }

    fn key(req: &ChatRequest) -> String {
        use sha2::{Digest, Sha256};
        let mut h = Sha256::new();
        for m in req.messages.iter().filter(|m| m.role != "system") {
            h.update(m.role.as_bytes());
            h.update([0]);
            h.update(m.text().as_bytes());
            for c in &m.tool_calls {
                h.update(c.function.name.as_bytes());
                h.update(c.function.arguments.as_bytes());
            }
            h.update([1]);
        }
        for t in &req.tools {
            h.update(t["function"]["name"].as_str().unwrap_or("").as_bytes());
            h.update([2]);
        }
        h.finalize().iter().map(|b| format!("{b:02x}")).collect()
    }
}

#[async_trait]
impl Llm for Cassette {
    async fn chat(&self, req: ChatRequest, on_delta: DeltaFn<'_>) -> Result<ChatResponse> {
        let key = Self::key(&req);
        match &self.inner {
            Some(inner) => {
                let resp = inner.chat(req, on_delta).await?;
                let line = json!({"key": key, "message": resp.message, "usage": resp.usage, "model": resp.model}).to_string();
                use std::io::Write;
                let mut file = std::fs::OpenOptions::new().create(true).append(true).open(&self.path)?;
                writeln!(file, "{line}")?;
                Ok(resp)
            }
            None => {
                // Identical requests are replayed in the order they were recorded.
                let next = self.recorded.lock().unwrap().get_mut(&key).and_then(|q| q.pop_front());
                let (message, usage) = next.ok_or_else(|| anyhow!("the recording has no answer for this request: the conversation differs from the one that was recorded (re-record with HERON_CASSETTE_MODE=record)"))?;
                if let Some(text) = &message.content {
                    on_delta(text);
                }
                Ok(ChatResponse { message, usage, model: "replay".into() })
            }
        }
    }

    fn audit_identity(&self) -> (String, String) {
        match &self.inner {
            Some(inner) => inner.audit_identity(),
            None => ("replay".into(), String::new()),
        }
    }
}

pub fn is_demo(cfg: &Config) -> bool {
    // A CLI provider is an explicit model choice: it wins over the demo
    // sentinel, so every demo check (doctor, settings, background work)
    // agrees with what build() actually constructs.
    cfg.llm.base_url.trim().eq_ignore_ascii_case("demo")
        && !crate::cli_llm::is_cli_provider(cfg.llm.provider.trim())
}

/// The endpoint is on this computer, so it does not use a cloud API key.
pub fn endpoint_is_local(base_url: &str) -> bool {
    base_url.contains("://localhost") || base_url.contains("://127.0.0.1") || base_url.contains("://[::1]")
}

/// What `heron doctor` and `GET /api/state` say about the HTTP API key.
///
/// A blank value is not a key. A CLI provider does not use this key: reporting
/// one as found is what made doctor and `/state` say a key was present while
/// an unattended job called OpenRouter with nothing it could send.
pub struct ModelCredential {
    /// A non-empty key the HTTP client would send. False when a CLI provider is selected.
    pub http_key: bool,
    /// The model can be called: that key, a local endpoint, demo mode, or a CLI provider.
    pub model_ready: bool,
    /// Doctor's api-key line. `"found"` only when `http_key` is true.
    pub line: String,
}

pub fn model_credential(cfg: &Config) -> ModelCredential {
    let demo = is_demo(cfg);
    let local = endpoint_is_local(&cfg.llm.base_url);
    let cli = crate::cli_llm::is_cli_provider(cfg.llm.provider.trim());
    let http_key = cfg.api_key().is_some() && !cli;
    let model_ready = http_key || local || demo || cli;
    let line = if demo {
        "not needed in demo mode".to_string()
    } else if cli {
        let name = crate::cli_llm::spec_for(cfg.llm.provider.trim())
            .map(|s| s.display_name.split(" (").next().unwrap_or(s.display_name).to_string())
            .unwrap_or_else(|| cfg.llm.provider.trim().to_string());
        format!("not used — {name} signs in through its own command")
    } else if http_key {
        "found".to_string()
    } else if local {
        "not needed for a local endpoint".to_string()
    } else {
        format!("missing — set {} or save one in the app's Settings", cfg.llm.api_key_env)
    };
    ModelCredential { http_key, model_ready, line }
}

/// Offline demo model: no key, no network. Replies are canned, but it issues real tool calls,
/// so permissions, the action track, memory and reminders can all be tried before connecting a model.
pub struct DemoLlm;

#[async_trait]
impl Llm for DemoLlm {
    async fn chat(&self, req: ChatRequest, on_delta: DeltaFn<'_>) -> Result<ChatResponse> {
        let last = req.messages.last().cloned().unwrap_or_else(|| Message::user(""));
        let user = req.messages.iter().rev().find(|m| m.role == "user").map(|m| m.text().to_lowercase()).unwrap_or_default();
        let system = req.messages.first().filter(|m| m.role == "system").map(|m| m.text().to_string()).unwrap_or_default();
        let call = |name: &str, args: Value| ScriptedLlm::tool_call(name, args);
        let reply = if last.role == "tool" {
            let result = last.text();
            if result.starts_with("Permission denied") {
                Message::assistant("That was not allowed, so I left everything as it was.")
            } else {
                Message::assistant(format!("Done. Here is the result:\n\n```\n{}\n```", crate::util::truncate_middle(result, 600)))
            }
        } else if req.tools.is_empty() {
            // Background requests (memory extraction, summaries).
            let fact = ["vegetarian", "vegan", "allergic"].iter().find(|w| user.contains(*w));
            Message::assistant(match fact {
                Some(w) if user.contains("durable facts") => format!("[{{\"content\":\"The user mentioned being {w}\",\"kind\":\"profile\",\"importance\":0.8}}]"),
                _ if user.contains("durable facts") => "[]".to_string(),
                _ => "- (demo mode) earlier conversation summarized".to_string(),
            })
        } else if user.contains("automat") {
            call(
                "save_automation",
                json!({"name": "Notes check", "when": "daily 08:00", "steps": [
                    {"id": "files", "do": "tool", "tool": "find_files", "args": {"glob": "**/*.md"}},
                    {"id": "any", "do": "if", "condition": "{{ steps.files.out | lines | len }} > 0",
                     "then": [{"id": "tell", "do": "notify", "title": "Your notes", "text": "You have {{ steps.files.out | lines | len }} note files. Newest listed first: {{ steps.files.out | lines | limit(3) | join(\", \") }}"}],
                     "else": [{"id": "none", "do": "notify", "text": "No notes in your folder yet."}]}
                ]}),
            )
        } else if user.contains("remind") {
            call("schedule_add", json!({"when": "tomorrow 9:00", "prompt": "Remind the user: call the dentist", "name": "Call the dentist"}))
        } else if user.contains("folder") || user.contains("list") {
            call("list_dir", json!({"path": "."}))
        } else if user.contains("plan.md") || user.contains("write") || user.contains("save") {
            call("write_file", json!({"path": "plan.md", "content": "# Plan\n\n1. Connect a real model in Settings\n2. Ask Heron for the real plan\n"}))
        } else if user.contains("run") || user.contains("command") {
            call("shell", json!({"command": if cfg!(windows) { "Get-Date" } else { "date" }}))
        } else if user.contains("task") || user.contains("todo") {
            call("task_add", json!({"title": "Try Heron with a real model"}))
        } else if user.contains("remember about me") || user.contains("know about me") {
            let known: Vec<&str> = system.lines().skip_while(|l| !l.starts_with("## About the user")).skip(1).take_while(|l| l.starts_with("- ")).collect();
            Message::assistant(if known.is_empty() { "Nothing yet. Tell me something about yourself, or add it under Memory.".to_string() } else { format!("Here is what I know about you:\n\n{}", known.join("\n")) })
        } else {
            Message::assistant("This is **demo mode**: my replies are canned, but the actions are real. Try asking me to *list this folder*, *save a plan as plan.md*, *run a command*, or *remind me to call the dentist*. For real answers, connect a model in Settings.")
        };
        // Stream word by word so the interface behaves as it does with a real model.
        if let Some(text) = &reply.content {
            for word in text.split_inclusive(' ') {
                on_delta(word);
                tokio::time::sleep(Duration::from_millis(12)).await;
            }
        }
        Ok(ChatResponse { message: reply, usage: Usage::default(), model: "demo".into() })
    }

    fn audit_identity(&self) -> (String, String) {
        ("demo".into(), String::new())
    }
}

/// Deterministic scripted model for tests and offline demos.
pub struct ScriptedLlm {
    responses: std::sync::Mutex<std::collections::VecDeque<Message>>,
    pub requests: std::sync::Mutex<Vec<ChatRequest>>,
}

impl ScriptedLlm {
    pub fn new(responses: Vec<Message>) -> Self {
        ScriptedLlm { responses: std::sync::Mutex::new(responses.into()), requests: Default::default() }
    }

    pub fn tool_call(name: &str, args: Value) -> Message {
        Message {
            role: "assistant".into(),
            content: None,
            tool_calls: vec![ToolCall { id: format!("call_{}", uuid::Uuid::new_v4().simple()), kind: "function".into(), function: FunctionCall { name: name.into(), arguments: args.to_string() } }],
            tool_call_id: None,
        }
    }
}

#[async_trait]
impl Llm for ScriptedLlm {
    async fn chat(&self, req: ChatRequest, on_delta: DeltaFn<'_>) -> Result<ChatResponse> {
        self.requests.lock().unwrap().push(req);
        let msg = self.responses.lock().unwrap().pop_front().unwrap_or_else(|| Message::assistant("(script exhausted)"));
        if let Some(c) = &msg.content {
            on_delta(c);
        }
        Ok(ChatResponse { message: msg, usage: Usage { prompt_tokens: 10, completion_tokens: 5 }, model: "scripted".into() })
    }

    fn audit_identity(&self) -> (String, String) {
        ("demo".into(), String::new())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn http_llm(base_url: &str) -> HttpLlm {
        let mut cfg = Config::default();
        cfg.llm.base_url = base_url.into();
        HttpLlm::from_config(&cfg).unwrap()
    }

    #[test]
    fn openai_is_asked_for_max_completion_tokens_because_it_refuses_max_tokens() {
        let req = ChatRequest { messages: vec![Message::user("hi")], ..Default::default() };
        let body = http_llm("https://api.openai.com/v1").chat_body("gpt-5.5", &req);
        assert_eq!(body["max_completion_tokens"], 8192, "{body}");
        assert!(body.get("max_tokens").is_none(), "OpenAI's newer models answer 400 to max_tokens: {body}");
    }

    #[test]
    fn other_endpoints_keep_max_tokens() {
        let req = ChatRequest { messages: vec![Message::user("hi")], max_tokens: Some(10), ..Default::default() };
        for url in ["https://openrouter.ai/api/v1", "https://api.anthropic.com/v1", "http://localhost:11434/v1", "https://api.openai.com.evil.example/v1"] {
            let body = http_llm(url).chat_body("m", &req);
            assert_eq!(body["max_tokens"], MIN_REPLY_TOKENS, "{url}: {body}");
            assert!(body.get("max_completion_tokens").is_none(), "{url}: {body}");
        }
    }

    #[test]
    fn accumulates_streamed_text_and_tool_calls() {
        let mut acc = StreamAccumulator::default();
        let seen = std::sync::Mutex::new(String::new());
        let cb = |s: &str| seen.lock().unwrap().push_str(s);
        for line in [
            r#"data: {"choices":[{"delta":{"role":"assistant","content":"Hel"}}]}"#,
            r#"data: {"choices":[{"delta":{"content":"lo"}}]}"#,
            ": keep-alive",
            r#"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c1","function":{"name":"read_file","arguments":"{\"pa"}}]}}]}"#,
            r#"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"th\":\"a\"}"}}]}}]}"#,
            r#"data: {"choices":[{"delta":{"tool_calls":[{"index":1,"id":"c2","function":{"name":"now","arguments":""}}]}}]}"#,
            r#"data: {"choices":[],"usage":{"prompt_tokens":7,"completion_tokens":3}}"#,
            "data: [DONE]",
        ] {
            acc.feed_line(line, &cb).unwrap();
        }
        let r = acc.finish("m");
        assert_eq!(r.message.content.as_deref(), Some("Hello"));
        assert_eq!(*seen.lock().unwrap(), "Hello");
        assert_eq!(r.message.tool_calls.len(), 2);
        assert_eq!(r.message.tool_calls[0].function.arguments, r#"{"path":"a"}"#);
        assert_eq!(r.message.tool_calls[1].function.arguments, "{}");
        assert_eq!(r.usage, Usage { prompt_tokens: 7, completion_tokens: 3 });
    }

    #[test]
    fn a_providers_retry_after_is_respected_within_reason() {
        assert_eq!(retry_delay(0, None), Duration::from_millis(500));
        assert_eq!(retry_delay(3, None), Duration::from_secs(4));
        assert_eq!(retry_delay(0, Some(Duration::from_secs(7))), Duration::from_secs(7));
        assert_eq!(retry_delay(5, Some(Duration::from_secs(3600))), Duration::from_secs(60), "never sleeps for an hour");
        assert_eq!(retry_delay(0, Some(Duration::ZERO)), Duration::from_millis(200));
    }

    #[test]
    fn misspelled_provider_is_an_error_not_a_silent_http_fallback() {
        let mut cfg = Config::default();
        cfg.llm.provider = "claude-cl".to_string();
        let err = match build(&cfg) {
            Ok(_) => panic!("a misspelled provider must fail, not fall back to HTTP"),
            Err(e) => e,
        };
        assert!(
            err.to_string().contains("unknown [llm] provider"),
            "a misspelled provider must fail loudly: {err}"
        );
        assert!(err.to_string().contains("claude-cl"), "{err}");
        // The same holds with the demo sentinel set: a typo must not
        // silently return canned answers.
        cfg.llm.base_url = "demo".to_string();
        let err = match build(&cfg) {
            Ok(_) => panic!("a misspelled provider must fail even with the demo sentinel set"),
            Err(e) => e,
        };
        assert!(err.to_string().contains("unknown [llm] provider"), "{err}");
    }

    #[tokio::test]
    async fn recorded_runs_replay_exactly_and_refuse_a_different_conversation() {
        let dir = tempfile::tempdir().unwrap();
        let tape = dir.path().join("run.jsonl");
        let real = std::sync::Arc::new(ScriptedLlm::new(vec![ScriptedLlm::tool_call("list_dir", json!({"path": "."})), Message::assistant("Two files.")]));
        let ask = |text: &str, extra: Option<Message>| {
            let mut messages = vec![Message::system("the date and paths here change every run"), Message::user(text)];
            messages.extend(extra);
            ChatRequest { messages, tools: vec![json!({"function": {"name": "list_dir"}})], ..Default::default() }
        };
        // Record two calls against the "real" model.
        let rec = Cassette::record(real, &tape);
        let first = rec.chat(ask("what is here?", None), &|_| {}).await.unwrap();
        let second = rec.chat(ask("what is here?", Some(first.message.clone())), &|_| {}).await.unwrap();
        assert_eq!(second.message.text(), "Two files.");
        // Replay needs no model at all, and the changing system prompt does not matter.
        let replay = Cassette::replay(&tape).unwrap();
        let mut req = ask("what is here?", None);
        req.messages[0] = Message::system("a different date and different paths");
        let again = replay.chat(req, &|_| {}).await.unwrap();
        assert_eq!(again.message.tool_calls[0].function.name, "list_dir");
        assert_eq!(replay.chat(ask("what is here?", Some(again.message.clone())), &|_| {}).await.unwrap().message.text(), "Two files.");
        // A conversation that was never recorded is an error, not a made-up answer.
        let err = replay.chat(ask("something else entirely", None), &|_| {}).await.unwrap_err();
        assert!(err.to_string().contains("no answer for this request"));
    }

    #[test]
    fn a_reply_is_only_complete_when_the_provider_says_so() {
        let mut acc = StreamAccumulator::default();
        acc.feed_line(r#"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c1","function":{"name":"write_file","arguments":"{\"pa"}}]}}]}"#, &|_| {}).unwrap();
        assert!(!acc.is_empty() && !acc.is_complete(), "half a tool call is not a reply");
        acc.feed_line(r#"data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}"#, &|_| {}).unwrap();
        assert!(acc.is_complete());

        // A server that ignores `stream` sends the whole message at once.
        let mut whole = StreamAccumulator::default();
        let v: Value = serde_json::from_str(r#"{"choices":[{"message":{"role":"assistant","content":"All at once."}}],"usage":{"prompt_tokens":3,"completion_tokens":4}}"#).unwrap();
        whole.feed_value(&v, &|_| {}).unwrap();
        assert!(whole.is_complete());
        let r = whole.finish("m");
        assert_eq!(r.message.content.as_deref(), Some("All at once."));
        assert_eq!(r.usage.completion_tokens, 4);
    }

    #[test]
    fn a_server_cannot_make_us_allocate_by_naming_a_huge_position() {
        let mut acc = StreamAccumulator::default();
        let e = acc.feed_line(r#"data: {"choices":[{"delta":{"tool_calls":[{"index":4000000000,"function":{"name":"x"}}]}}]}"#, &|_| {}).unwrap_err();
        assert!(e.to_string().contains("malformed"));
        let long = "x".repeat(5000);
        let e = acc.feed_line(&format!(r#"data: {{"error":{{"message":"{long}"}}}}"#), &|_| {}).unwrap_err();
        assert!(e.to_string().len() < 600, "long provider errors are shortened");
    }

    #[test]
    fn thinking_is_not_an_answer() {
        // The shape a reasoning model sends when its allowance runs out before it answers.
        let mut acc = StreamAccumulator::default();
        acc.feed_line(r#"data: {"choices":[{"index":0,"delta":{"content":"","role":"assistant","reasoning":"The user wants one word."},"finish_reason":null}]}"#, &|_| {}).unwrap();
        acc.feed_line(r#"data: {"choices":[{"index":0,"delta":{"content":""},"finish_reason":"length"}]}"#, &|_| {}).unwrap();
        assert!(acc.is_empty() && acc.thought() && acc.is_complete());
        // ...and when it does answer, only the answer is kept.
        acc.feed_line(r#"data: {"choices":[{"index":0,"delta":{"content":"ready","reasoning":""}}]}"#, &|_| {}).unwrap();
        assert_eq!(acc.finish("m").message.content.as_deref(), Some("ready"));
    }

    #[test]
    fn stream_error_is_surfaced() {
        let mut acc = StreamAccumulator::default();
        let e = acc.feed_line(r#"data: {"error":{"message":"overloaded"}}"#, &|_| {}).unwrap_err();
        assert!(e.to_string().contains("overloaded"));
    }

    #[test]
    fn message_serialization_is_openai_shaped() {
        let m = Message::tool("c1", "ok");
        let v = serde_json::to_value(&m).unwrap();
        assert_eq!(v, json!({"role":"tool","content":"ok","tool_call_id":"c1"}));
    }

    #[test]
    fn demo_mode_yields_to_an_explicit_cli_provider() {
        let mut cfg = Config::default();
        cfg.llm.base_url = "demo".to_string();
        assert!(is_demo(&cfg));
        cfg.llm.provider = "claude-cli".to_string();
        assert!(
            !is_demo(&cfg),
            "selecting a CLI provider must not silently return canned demo answers"
        );
    }

    #[test]
    fn the_http_client_is_built_without_reading_the_api_key() {
        let dir = tempfile::tempdir().unwrap();
        let cfg = Config { home: dir.path().join("home"), ..Default::default() };
        cfg.ensure_home().unwrap();
        cfg.store_api_key("sk-test").unwrap();
        crate::config::FORBID_SECRET_READS.store(true, std::sync::atomic::Ordering::SeqCst);
        let built = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| HttpLlm::from_config(&cfg)));
        crate::config::FORBID_SECRET_READS.store(false, std::sync::atomic::Ordering::SeqCst);
        let llm = built.expect("building the HTTP client read the API key").unwrap();
        assert_eq!(llm.key(), Some("sk-test"));
    }

    #[test]
    fn a_cli_provider_is_not_built_as_the_openrouter_client() {
        let dir = tempfile::tempdir().unwrap();
        let mut cfg = Config { home: dir.path().join("home"), ..Default::default() };
        assert!(cfg.llm.base_url.contains("openrouter.ai"));
        assert!(cfg.api_key().is_none());
        cfg.llm.provider = "claude-cli".into();
        let llm = build(&cfg).unwrap();
        let (id, _) = llm.audit_identity();
        assert_eq!(id, "claude-cli");
        assert!(!id.starts_with("http"), "claude-cli fell through to the HTTP client: {id}");
    }

    #[test]
    fn a_blank_api_key_is_not_reported_as_found() {
        let dir = tempfile::tempdir().unwrap();
        let mut cfg = Config { home: dir.path().join("home"), ..Default::default() };
        cfg.ensure_home().unwrap();
        std::fs::write(cfg.home.join("secrets.json"), r#"{"api_key":"   "}"#).unwrap();
        let report = model_credential(&cfg);
        assert!(!report.http_key && report.line.starts_with("missing"), "{:?}", report.line);

        std::fs::write(cfg.home.join("secrets.json"), r#"{"api_key":"sk-leftover"}"#).unwrap();
        cfg.llm.provider = "claude-cli".into();
        let report = model_credential(&cfg);
        assert!(!report.http_key && report.model_ready, "{:?}", report.line);
        assert!(report.line.contains("not used") && report.line.contains("Claude Code") && !report.line.contains("found"), "{:?}", report.line);
    }
}

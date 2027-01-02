//! LLM client: shared chat types, plus one transport per protocol.
//!
//! [`openai::HttpLlm`] speaks OpenAI-compatible chat completions. [`anthropic::AnthropicLlm`]
//! speaks the native Anthropic Messages API, with prompt-cache breakpoints and adaptive thinking.
//! Streaming, tool calls, retries with backoff, and model fallback are shared.

pub mod cut;
pub(crate) mod resumption;
pub mod explain;
mod anthropic;
mod openai;
mod retry;
mod meter;
pub(crate) use meter::price_retries;
pub mod standby;

pub use anthropic::{request_json, AnthropicLlm};
pub(crate) use anthropic::anthropic_model_id;
pub use openai::{HttpLlm, StreamAccumulator};

use crate::config::Config;
use anyhow::{anyhow, bail, Result};
use async_trait::async_trait;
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
    /// Anthropic thinking blocks. Kept so a tool loop can send them back. Empty for other providers.
    /// Serialized with the transcript, so field encryption seals them with the rest of the message.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub thinking: Vec<ThinkingBlock>,
    /// Byte length of this message that is stable enough to cache. The Anthropic transport reads it.
    /// Not stored and not sent on the OpenAI wire.
    #[serde(skip)]
    pub cache_prefix: Option<usize>,
    /// Images sent with this message (one camera frame, [`crate::link::look`]). Never serialized, so
    /// a frame is never written to `heron.db`, a backup or a compaction summary.
    #[serde(skip)]
    pub images: Vec<ImagePart>,
}

/// One picture, or recording ([`crate::senses`]), for the model, in memory only.
#[derive(Clone, PartialEq, Default)]
pub struct ImagePart {
    pub mime: String,
    pub data: Vec<u8>,
}

impl std::fmt::Debug for ImagePart {
    /// The bytes are never printed, so a frame cannot reach a log through `{:?}`.
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "ImagePart({}, {} bytes)", self.mime, self.data.len())
    }
}

impl ImagePart {
    /// `data:<mime>;base64,...`, as the OpenAI-compatible wire takes it.
    pub fn data_url(&self) -> String {
        format!("data:{};base64,{}", self.mime, self.base64())
    }

    pub fn base64(&self) -> String {
        use base64::Engine;
        base64::engine::general_purpose::STANDARD.encode(&self.data)
    }
}

/// One Anthropic thinking block, either plain (with the signature required to replay it) or redacted.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct ThinkingBlock {
    #[serde(default = "thinking_kind")]
    pub kind: String,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub thinking: String,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub signature: String,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub data: String,
}

/// The kind of a [`ThinkingBlock`] that holds the signature Gemini put on a tool call. `data` is the
/// tool call's id. Gemini refuses the next step of a tool loop when the signature is missing.
pub(crate) const GEMINI_SIGNATURE: &str = "gemini_signature";

fn thinking_kind() -> String {
    "thinking".into()
}

impl ThinkingBlock {
    pub fn thinking(text: impl Into<String>, signature: impl Into<String>) -> Self {
        ThinkingBlock { kind: "thinking".into(), thinking: text.into(), signature: signature.into(), data: String::new() }
    }

    pub(crate) fn gemini(call_id: impl Into<String>, signature: impl Into<String>) -> Self {
        ThinkingBlock { kind: GEMINI_SIGNATURE.into(), thinking: String::new(), signature: signature.into(), data: call_id.into() }
    }

    pub fn redacted(data: impl Into<String>) -> Self {
        ThinkingBlock { kind: "redacted_thinking".into(), thinking: String::new(), signature: String::new(), data: data.into() }
    }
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
        Message { role: "system".into(), content: Some(s.into()), tool_calls: vec![], tool_call_id: None, thinking: vec![], cache_prefix: None, images: vec![] }
    }
    pub fn user(s: impl Into<String>) -> Self {
        Message { role: "user".into(), content: Some(s.into()), tool_calls: vec![], tool_call_id: None, thinking: vec![], cache_prefix: None, images: vec![] }
    }
    pub fn assistant(s: impl Into<String>) -> Self {
        Message { role: "assistant".into(), content: Some(s.into()), tool_calls: vec![], tool_call_id: None, thinking: vec![], cache_prefix: None, images: vec![] }
    }
    pub fn tool(id: impl Into<String>, s: impl Into<String>) -> Self {
        Message { role: "tool".into(), content: Some(s.into()), tool_calls: vec![], tool_call_id: Some(id.into()), thinking: vec![], cache_prefix: None, images: vec![] }
    }
    pub fn text(&self) -> &str {
        self.content.as_deref().unwrap_or("")
    }

    /// Session JSON for clients. What the owner shared or said is shown without the marks the model needs. Reasoning stays in the sealed transcript and is not copied out.
    pub fn client_json(&self) -> Value {
        let mut value = serde_json::to_value(self).unwrap_or_else(|_| json!({}));
        if let Some(obj) = value.as_object_mut() {
            obj.remove("thinking");
            if self.role == "user" {
                if let Some(text) = &self.content {
                    obj.insert("content".into(), Value::String(crate::senses::shown(text)));
                }
            }
        }
        value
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
    /// Tokens written into the provider prompt cache on this call. Omitted when zero so older
    /// recordings of a turn that did not use a prompt cache still match.
    #[serde(default, skip_serializing_if = "u64_is_zero")]
    pub cache_creation_tokens: u64,
    /// Tokens read from the provider prompt cache on this call.
    #[serde(default, skip_serializing_if = "u64_is_zero")]
    pub cache_read_tokens: u64,
}

fn u64_is_zero(n: &u64) -> bool {
    *n == 0
}

#[derive(Debug, Clone)]
pub struct ChatResponse {
    pub message: Message,
    pub usage: Usage,
    pub model: String,
}

impl Message {
    fn estimated_tokens(&self) -> usize {
        crate::util::estimate_tokens(self.text())
            + self.tool_calls.iter().map(|c| crate::util::estimate_tokens(&c.function.arguments)).sum::<usize>()
            + self.thinking.iter().map(|t| crate::util::estimate_tokens(&t.thinking)).sum::<usize>()
    }
}

impl ChatRequest {
    pub(crate) fn estimated_prompt_tokens(&self) -> usize {
        self.messages.iter().map(|m| m.estimated_tokens() + 4).sum::<usize>()
            + self.tools.iter().map(|t| crate::util::estimate_tokens(&t.to_string())).sum::<usize>()
    }
}

impl ChatResponse {
    pub(crate) fn estimate_usage_if_missing(&mut self, reported: Option<meter::ReportedTokens>, prompt: impl FnOnce() -> usize) {
        let any = self.usage.prompt_tokens != 0 || self.usage.completion_tokens != 0;
        let fields = reported.unwrap_or(meter::ReportedTokens { input: any, output: any });
        if !fields.input {
            self.usage.prompt_tokens = self.usage.prompt_tokens.max(prompt() as u64);
        }
        if !fields.output {
            self.usage.completion_tokens = self.usage.completion_tokens.max(self.message.estimated_tokens() as u64);
        }
    }
}

pub type DeltaFn<'a> = &'a (dyn Fn(&str) + Send + Sync);

#[async_trait]
pub trait Llm: Send + Sync {
    /// Run one chat completion. `on_delta` receives assistant text as it streams.
    async fn chat(&self, req: ChatRequest, on_delta: DeltaFn<'_>) -> Result<ChatResponse>;

    async fn embed(&self, _texts: &[String]) -> Result<Vec<Vec<f32>>> {
        bail!("embeddings not supported by this provider")
    }

    /// The provider selected before any account has to stand in for it.
    fn requested_provider(&self) -> String {
        self.audit_identity().0
    }

    /// Which model acts, for the activity log: `(provider, cli_version)`.
    fn audit_identity(&self) -> (String, String) {
        ("unknown".into(), String::new())
    }

    /// The model a call goes to when it names none, for a provider that bills each call. None: a
    /// subscription, or a model on this computer.
    fn billed_model(&self) -> Option<&str> {
        None
    }
}

tokio::task_local! {
    /// The answering `(provider, cli_version)` of the turn or call on this task.
    static ANSWERED: std::cell::RefCell<Option<standby::Answer>>;
}

/// Run `work` with its own answering identity, so overlapping turns cannot share one slot.
pub async fn answering<F: std::future::Future>(work: F) -> F::Output {
    ANSWERED.scope(Default::default(), work).await
}

fn answered() -> Option<standby::Answer> {
    ANSWERED.try_with(|slot| slot.borrow().clone()).ok().flatten()
}

fn note_answered(now: Option<standby::Answer>) {
    let _ = ANSWERED.try_with(|slot| *slot.borrow_mut() = now);
}

/// Lets the app replace the model client at runtime (e.g. after the user changes settings).
pub struct SwappableLlm(
    std::sync::RwLock<std::sync::Arc<dyn Llm>>,
    std::sync::OnceLock<crate::store::Store>,
    std::sync::OnceLock<LiveSettings>,
);

/// The owner's settings as they are at any moment.
pub type LiveSettings = std::sync::Arc<std::sync::RwLock<std::sync::Arc<Config>>>;

impl SwappableLlm {
    pub fn new(inner: std::sync::Arc<dyn Llm>) -> Self {
        SwappableLlm(std::sync::RwLock::new(inner), std::sync::OnceLock::new(), std::sync::OnceLock::new())
    }
    /// Keep a record of every call (tokens per day and model) in this store.
    pub fn meter(&self, store: crate::store::Store) {
        let _ = self.1.set(store);
    }
    /// This is the model in Settings: when it can't answer, the owner's other accounts do ([`standby`]).
    pub fn stand_by(&self, settings: LiveSettings) {
        let _ = self.2.set(settings);
    }
    /// Meter calls and attach live failover settings, the same path the app uses for Settings.
    pub fn meter_and_stand_by(&self, store: crate::store::Store, cfg: crate::config::Config) {
        self.meter(store);
        self.stand_by(std::sync::Arc::new(std::sync::RwLock::new(std::sync::Arc::new(cfg))));
    }
    pub fn swap(&self, inner: std::sync::Arc<dyn Llm>) {
        *self.0.write().unwrap() = inner;
    }
    fn current(&self) -> std::sync::Arc<dyn Llm> {
        self.0.read().unwrap().clone()
    }
}

/// The metered client itself, without the accounts behind it.
struct Alone<'a>(&'a SwappableLlm);

#[async_trait]
impl Llm for Alone<'_> {
    async fn chat(&self, req: ChatRequest, on_delta: DeltaFn<'_>) -> Result<ChatResponse> {
        self.0.chat_alone(req, on_delta).await
    }
}

#[async_trait]
impl Llm for SwappableLlm {
    async fn chat(&self, req: ChatRequest, on_delta: DeltaFn<'_>) -> Result<ChatResponse> {
        let (Some(store), Some(settings)) = (self.1.get(), self.2.get()) else {
            note_answered(None);
            return self.chat_alone(req, on_delta).await;
        };
        let cfg = settings.read().unwrap().clone();
        let chosen = standby::Chosen { id: crate::accounts::SETTINGS, cfg: &cfg, settings: &cfg, main: None, store };
        standby::chat(&Alone(self), chosen, req, on_delta).await
    }
    async fn embed(&self, texts: &[String]) -> Result<Vec<Vec<f32>>> {
        // Embeddings send memory text to the provider: gated like chat.
        if let Some(store) = self.1.get() {
            crate::risk_notice::check(store)?;
        }
        let current = self.current();
        crate::model_policy::check_client(current.as_ref())?;
        current.embed(texts).await
    }
    fn requested_provider(&self) -> String {
        self.current().requested_provider()
    }
    fn audit_identity(&self) -> (String, String) {
        standby::identity().unwrap_or_else(|| self.current().audit_identity())
    }
}

impl SwappableLlm {
    async fn chat_alone(&self, req: ChatRequest, on_delta: DeltaFn<'_>) -> Result<ChatResponse> {
        // Every model call an App makes comes through here, including the ones that are not turns
        // (reflection, proactive passes, automation `ask` steps): none runs before the risk notice
        // is accepted (M14).
        if let Some(store) = self.1.get() {
            crate::risk_notice::check(store)?;
        }
        // Some servers do not report usage. An estimate from the text keeps the record meaningful.
        let rough_prompt = req.estimated_prompt_tokens();
            // The tool descriptions and their parameter schemas are part of what is sent.
        let current = self.current();
        let provider = current.requested_provider();
        crate::model_policy::check(&provider)?;
        let mut billed = current.billed_model().map(|own| req.model.clone().unwrap_or_else(|| own.to_string()));
        if let (Some(store), Some(model)) = (self.1.get(), &billed) {
            crate::spending::routes::before(store, &provider, model)?;
        }
        let shown = std::sync::atomic::AtomicBool::new(false);
        let forward = |text: &str| {
            shown.store(true, std::sync::atomic::Ordering::Relaxed);
            on_delta(text);
        };
        // A named model, or a second opinion, stays on the client the owner picked.
        let pinned = req.model.as_deref().is_some_and(|m| !m.trim().is_empty()) || standby::stays_on_chosen();
        let (mut resp, reported, fallback) = match (pinned, self.1.get(), self.2.get()) {
            (false, Some(store), Some(settings)) => {
                let cfg = settings.read().unwrap().clone();
                let ended = |error: &anyhow::Error| crate::spending::is_stop(error) || shown.load(std::sync::atomic::Ordering::Relaxed);
                let instead = crate::provider_failover::try_skip_cooling_primary(store, &cfg, &provider, req.clone(), &forward).await;
                let backups_failed = instead.is_some();
                match instead {
                    Some(Ok((response, identity))) => (response, None, Some(identity)),
                    Some(Err(error)) if ended(&error) => return Err(error),
                    // No backup could answer, so the model the owner chose is asked after all.
                    _ => match price_retries(Some(store), &provider, &mut billed, current.chat(req.clone(), &forward)).await {
                        Ok((response, counts)) => {
                            crate::provider_failover::answered_again(&provider);
                            (response, counts, None)
                        }
                        Err(error) if backups_failed || ended(&error) => return Err(error),
                        Err(error) => match crate::provider_failover::try_after_failure(store, &cfg, &provider, req, &forward, &error).await {
                            Some(Ok((response, identity))) => (response, None, Some(identity)),
                            Some(Err(backup)) if ended(&backup) => return Err(backup),
                            // The owner can do something about their own choice, so its error is the one shown.
                            Some(Err(backup)) => {
                                eprintln!("heron: no fallback provider answered either: {}", crate::util::redact_secrets(&format!("{backup:#}")));
                                return Err(error);
                            }
                            None => return Err(error),
                        },
                    },
                }
            }
            _ => {
                let (reply, counts) = price_retries(self.1.get(), &provider, &mut billed, current.chat(req, on_delta)).await?;
                (reply, counts, None)
            }
        };
        // CLI clients fill in their version during the call. Read it again after a primary answer.
        let charge_primary = fallback.is_none();
        let (answered_by, answered_cli) = fallback.unwrap_or_else(|| current.audit_identity());
        // Callers enforce their own limits from the figures on the reply, so an estimate has to be
        // put there as well as in the record; otherwise a provider that reports nothing is never
        // counted against the background allowance.
        if charge_primary && answered_by != "demo" {
            resp.estimate_usage_if_missing(reported, || rough_prompt);
        }
        if let Some(store) = self.1.get().filter(|_| answered_by != "demo") {
            let (prompt, completion) = (resp.usage.prompt_tokens, resp.usage.completion_tokens);
            let _ = store.record_usage(&crate::usage::day_key(chrono::Local::now().date_naive()), &resp.model, prompt, completion);
            if charge_primary {
                crate::spend_guardrails::note_reply(store, &answered_by, billed.as_deref(), &resp);
            }
            record_model_egress(store, &answered_by, rough_prompt, &resp);
        }
        let identity = (answered_by, answered_cli);
        note_answered(Some(if charge_primary { standby::Answer::Provider(identity) } else { standby::Answer::Fallback(identity) }));
        Ok(resp)
    }
}

/// Build the model client for a configuration. `base_url = "demo"` selects the built-in demo model,
/// unless a subscription CLI provider is explicitly selected: the provider
/// choice wins over the demo sentinel, so picking a provider in Settings
/// (or via HERON_PROVIDER) never silently returns canned answers.
/// `[llm] provider` selects a subscription CLI instead of the HTTP endpoint
/// (see `cli_llm`); "http" is the default. With HERON_CASSETTE set, model calls
/// are recorded to (or replayed from) that file.
pub(crate) fn record_model_egress(store: &crate::store::Store, provider: &str, rough_prompt: usize, resp: &ChatResponse) {
    if let Some(host) = provider.strip_prefix("http:").or_else(|| provider.strip_prefix("anthropic:")) {
        let bytes = (rough_prompt.saturating_mul(4) + resp.message.text().len()) as i64;
        crate::egress::record(store, crate::egress::Note { host, surface: "model", agent: "", session_id: "", bytes, allowed: true, approval_id: "" });
    }
}

tokio::task_local! {
    static CONFIRMED_EMPTY: std::cell::Cell<bool>;
}

pub(crate) async fn watch_comparison<F: std::future::Future>(call: F) -> (F::Output, bool, bool) {
    CONFIRMED_EMPTY.scope(Default::default(), async {
        let (result, truncated) = cut::watch(call).await;
        (result, truncated, CONFIRMED_EMPTY.with(std::cell::Cell::get))
    }).await
}

pub(crate) fn comparison_client(cfg: &Config, approved: Option<&str>) -> Result<std::sync::Arc<dyn Llm>> {
    let usage = retry::ModelUse::Comparison;
    if !matches!(cfg.llm.provider.trim(), "" | "http" | "anthropic") || is_demo(cfg)
        || !cfg.llm.fallback_models.is_empty() || cfg.llm.switch_accounts || cfg.llm.max_retries != 0
    {
        bail!("Choose a single available HTTP model before running a comparison.");
    }
    let verify = |key: Option<&str>| -> Result<()> {
        if key.map(|k| crate::util::sha256_hex(k.as_bytes())).as_deref() != approved {
            bail!("The approved account changed. Preview a fresh comparison.");
        }
        Ok(())
    };
    let inner: std::sync::Arc<dyn Llm> = if uses_anthropic(cfg) {
        let client = AnthropicLlm::configured(cfg, usage)?;
        verify(client.key())?;
        std::sync::Arc::new(client)
    } else {
        let client = HttpLlm::configured(cfg, usage)?;
        verify(client.key())?;
        std::sync::Arc::new(client)
    };
    Ok(std::sync::Arc::new(crate::privacy::PrivacyLlm::new(inner, cfg.privacy.clone(), None)))
}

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
    if !provider.is_empty() && provider != "http" && !provider.eq_ignore_ascii_case("anthropic") && !crate::cli_llm::is_cli_provider(provider) {
        let mut ids = crate::cli_llm::providers()
            .into_iter()
            .map(|s| s.id)
            .collect::<Vec<_>>();
        ids.insert(0, "http");
        ids.insert(1, "anthropic");
        bail!(
            "unknown [llm] provider \"{provider}\". Set provider to one of: {}.",
            ids.join(", ")
        );
    }
    let inner: std::sync::Arc<dyn Llm> = if is_demo(cfg) {
        std::sync::Arc::new(DemoLlm)
    } else {
        let raw: std::sync::Arc<dyn Llm> = if crate::cli_llm::is_cli_provider(cfg.llm.provider.trim()) {
            std::sync::Arc::new(crate::cli_llm::CliLlm::from_config(std::sync::Arc::new(cfg.clone()), store.cloned())?)
        } else if uses_anthropic(cfg) {
            std::sync::Arc::new(AnthropicLlm::from_config(cfg)?)
        } else {
            std::sync::Arc::new(HttpLlm::from_config(cfg)?)
        };
        std::sync::Arc::new(crate::privacy::PrivacyLlm::new(raw, cfg.privacy.clone(), store.cloned()))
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
            for block in &m.thinking {
                h.update(block.kind.as_bytes());
                h.update(block.thinking.as_bytes());
                h.update(block.signature.as_bytes());
                h.update(block.data.as_bytes());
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

    fn billed_model(&self) -> Option<&str> {
        self.inner.as_ref()?.billed_model()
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
        && !cfg.llm.provider.trim().eq_ignore_ascii_case("anthropic")
}

pub(crate) fn uses_anthropic(cfg: &Config) -> bool {
    let provider = cfg.llm.provider.trim();
    if provider.eq_ignore_ascii_case("anthropic") {
        return true;
    }
    (provider.is_empty() || provider == "http") && anthropic::host_is_anthropic(&cfg.llm.base_url)
}

/// The endpoint is on this computer, so it does not use a cloud API key.
pub fn endpoint_is_local(base_url: &str) -> bool {
    url::Url::parse(base_url.trim()).is_ok_and(|url| {
        matches!(url.scheme(), "http" | "https") && url.host_str().is_some_and(host_is_loopback)
    })
}

pub(crate) fn host_is_loopback(host: &str) -> bool {
    let host = host.trim().trim_end_matches('.');
    let host = host.strip_prefix('[').and_then(|s| s.strip_suffix(']')).unwrap_or(host);
    host.eq_ignore_ascii_case("localhost") || host.parse::<std::net::IpAddr>().is_ok_and(|ip| ip.is_loopback())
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
    } else if let Some(why) = cfg.unused_key_note() {
        format!("missing — {why}")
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

/// Said when a part of a streamed reply is broken: words would be missing, or half a tool call.
pub(crate) const DAMAGED: &str = "a part of the model's reply could not be read, so the reply is not complete";

/// Whether stream data that is not JSON was meant to be a part of the reply.
pub(crate) fn looks_damaged(data: &str) -> bool {
    data.contains(['{', '}', '"'])
}

/// Deterministic scripted model for tests and offline demos.
pub struct ScriptedLlm {
    pub(crate) responses: std::sync::Mutex<std::collections::VecDeque<Message>>,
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
            thinking: vec![],
            cache_prefix: None,
            images: vec![],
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
        Ok(ChatResponse { message: msg, usage: Usage { prompt_tokens: 10, completion_tokens: 5, ..Default::default() }, model: "scripted".into() })
    }

    fn audit_identity(&self) -> (String, String) {
        ("demo".into(), String::new())
    }
}


#[cfg(test)]
mod tests {
    use super::*;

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
        cfg.llm.provider = "anthropic".into();
        assert!(!is_demo(&cfg), "the native Anthropic provider is not the canned demo model");
    }

    #[test]
    fn anthropic_hosts_and_the_anthropic_provider_use_the_messages_api() {
        let mut cfg = Config::default();
        let (id, _) = build(&cfg).unwrap().audit_identity();
        assert!(id.starts_with("http:openrouter.ai"), "{id}");
        cfg.llm.base_url = "https://api.anthropic.com/v1".into();
        assert_eq!(build(&cfg).unwrap().audit_identity().0, "anthropic:api.anthropic.com");
        cfg.llm.base_url = "https://openrouter.ai/api/v1".into();
        cfg.llm.provider = "anthropic".into();
        assert_eq!(build(&cfg).unwrap().audit_identity().0, "anthropic:api.anthropic.com");
        cfg.llm.provider = "Anthropic".into();
        assert_eq!(build(&cfg).unwrap().audit_identity().0, "anthropic:api.anthropic.com");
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

    struct LazyCli {
        version: std::sync::Mutex<String>,
    }

    #[async_trait]
    impl Llm for LazyCli {
        async fn chat(&self, _req: ChatRequest, on_delta: DeltaFn<'_>) -> Result<ChatResponse> {
            *self.version.lock().unwrap() = "2.2.0".into();
            on_delta("ok");
            Ok(ChatResponse { message: Message::assistant("ok"), usage: Usage { prompt_tokens: 2, completion_tokens: 1, ..Default::default() }, model: "cli".into() })
        }
        fn audit_identity(&self) -> (String, String) {
            ("codex-cli".into(), self.version.lock().unwrap().clone())
        }
    }

    #[tokio::test]
    async fn the_first_cli_call_records_the_version_read_during_that_call() {
        let store = crate::store::Store::in_memory().unwrap();
        crate::risk_notice::accept_current(&store).unwrap();
        let llm = SwappableLlm::new(std::sync::Arc::new(LazyCli { version: std::sync::Mutex::new(String::new()) }));
        llm.meter(store);
        answering(async {
            llm.chat(ChatRequest { messages: vec![Message::user("hi")], ..Default::default() }, &|_| {}).await.unwrap();
            assert_eq!(llm.audit_identity(), ("codex-cli".into(), "2.2.0".into()));
        })
        .await;
    }
}

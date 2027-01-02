//! Native Anthropic Messages API (`POST /v1/messages`).
//!
//! OpenAI-compatible providers stay on [`super::openai::HttpLlm`]. This transport is selected for
//! `provider = "anthropic"`, and for an `http` provider whose endpoint host is `api.anthropic.com`.
//!
//! Prompt caching is prefix-based. Breakpoints (`cache_control: {type: ephemeral}`) sit on the
//! stable system text, the last tool definition, and the conversation positions a multi-step tool
//! loop actually re-sends. The clock, retrieved memories, and the newest tool result stay after
//! those breakpoints.
//!
//! Adaptive thinking (`thinking: {type: adaptive}`) keeps `thinking` and `redacted_thinking` blocks
//! on the assistant message. The agent sends them back on the next step. They are serialized with
//! the transcript, so [`crate::fieldcrypt`] seals them with the rest of the conversation, and the
//! owner-facing session JSON drops them.

use super::retry::{retry_after_header, retry_delay, status_is_retryable, CallError, MAX_BLOCKS, MAX_EVENT_LINE, MAX_PLAIN_BODY, MIN_REPLY_TOKENS};
use super::{ChatRequest, ChatResponse, DeltaFn, FunctionCall, Message, ThinkingBlock, ToolCall, Usage};
use crate::config::Config;
use crate::http_client::LazyClient;
use anyhow::{anyhow, bail, Result};
use async_trait::async_trait;
use futures_util::StreamExt;
use serde_json::{json, Value};

const ANTHROPIC_VERSION: &str = "2023-06-01";
const EPHEMERAL: &str = "ephemeral";

pub fn host_is_anthropic(base_url: &str) -> bool {
    host_of(base_url).eq_ignore_ascii_case("api.anthropic.com")
}

pub fn host_of(base_url: &str) -> String {
    url::Url::parse(base_url.trim()).ok().and_then(|u| u.host_str().map(|h| h.to_ascii_lowercase())).unwrap_or_default()
}

/// `https://api.anthropic.com/v1` and `https://api.anthropic.com` both become `/v1/messages`.
pub fn messages_endpoint(base: &str) -> String {
    let base = base.trim().trim_end_matches('/');
    if base.ends_with("/v1") {
        format!("{base}/messages")
    } else {
        format!("{base}/v1/messages")
    }
}

pub fn anthropic_model_id(model: &str) -> String {
    model.trim().strip_prefix("anthropic/").unwrap_or(model.trim()).to_string()
}

fn thinking_on(mode: &str) -> bool {
    !mode.trim().eq_ignore_ascii_case("off")
}

fn char_floor(text: &str, mut n: usize) -> usize {
    if n >= text.len() {
        return text.len();
    }
    while n > 0 && !text.is_char_boundary(n) {
        n -= 1;
    }
    n
}

fn text_block(text: &str, cache: bool) -> Value {
    let mut block = json!({"type": "text", "text": text});
    if cache {
        block["cache_control"] = json!({"type": EPHEMERAL});
    }
    block
}

fn system_blocks(messages: &[Message]) -> Vec<Value> {
    let mut blocks = Vec::new();
    let mut cached = false;
    for message in messages.iter().filter(|m| m.role == "system") {
        let text = message.text();
        if text.is_empty() {
            continue;
        }
        match message.cache_prefix {
            Some(n) => {
                let (head, tail) = text.split_at(char_floor(text, n));
                if !head.is_empty() {
                    blocks.push(text_block(head, !cached));
                    cached = true;
                }
                if !tail.is_empty() {
                    blocks.push(text_block(tail, false));
                }
            }
            None => {
                blocks.push(text_block(text, !cached));
                cached = true;
            }
        }
    }
    blocks
}

fn anthropic_tool(tool: &Value, cache: bool) -> Value {
    let function = tool.get("function").filter(|f| f.is_object()).unwrap_or(tool);
    let schema = function.get("parameters").filter(|p| p.is_object()).cloned().unwrap_or_else(|| json!({"type": "object", "properties": {}}));
    let mut out = json!({
        "name": function.get("name").and_then(|n| n.as_str()).unwrap_or(""),
        "description": function.get("description").and_then(|d| d.as_str()).unwrap_or(""),
        "input_schema": schema,
    });
    if cache {
        out["cache_control"] = json!({"type": EPHEMERAL});
    }
    out
}

fn assistant_content(message: &Message, include_thinking: bool) -> Vec<Value> {
    let mut content = Vec::new();
    if include_thinking {
        // A Gemini signature belongs to another provider's reply and is not Anthropic thinking.
        for block in message.thinking.iter().filter(|b| b.kind != super::GEMINI_SIGNATURE) {
            if block.kind == "redacted_thinking" {
                content.push(json!({"type": "redacted_thinking", "data": block.data}));
            } else {
                content.push(json!({"type": "thinking", "thinking": block.thinking, "signature": block.signature}));
            }
        }
    }
    if let Some(text) = message.content.as_deref().filter(|t| !t.is_empty()) {
        content.push(json!({"type": "text", "text": text}));
    }
    for call in &message.tool_calls {
        let parsed = serde_json::from_str::<Value>(&call.function.arguments).unwrap_or(Value::Null);
        let input = if parsed.is_object() { parsed } else { json!({"raw": call.function.arguments}) };
        content.push(json!({"type": "tool_use", "id": call.id, "name": call.function.name, "input": input}));
    }
    content
}

fn append_user(out: &mut Vec<Value>, blocks: Vec<Value>) {
    if blocks.is_empty() {
        return;
    }
    if let Some(last) = out.last_mut() {
        if last.get("role").and_then(|r| r.as_str()) == Some("user") {
            if let Some(content) = last.get_mut("content").and_then(|c| c.as_array_mut()) {
                content.extend(blocks);
                return;
            }
        }
    }
    out.push(json!({"role": "user", "content": blocks}));
}

/// Indexes that receive a conversation breakpoint.
///
/// A tool step appends an assistant message and a tool-result message. The breakpoint written on
/// the previous tail therefore sits two messages behind the new tail (`len - 3`), and that is the
/// one the next request must repeat in order to read the cache. The new tail is marked as well so
/// the following step can read it. A one-message follow-up is covered when there are only two
/// messages (both are marked).
pub fn conversation_cache_indexes(len: usize) -> Vec<usize> {
    match len {
        0 => Vec::new(),
        1 => vec![0],
        2 => vec![0, 1],
        _ => vec![len - 3, len - 1],
    }
}

fn mark_last_block(message: &mut Value) {
    let Some(blocks) = message.get_mut("content").and_then(|c| c.as_array_mut()) else { return };
    if let Some(last) = blocks.last_mut() {
        last["cache_control"] = json!({"type": EPHEMERAL});
    }
}

fn conversation(messages: &[Message], include_thinking: bool) -> Vec<Value> {
    let mut out = Vec::new();
    for message in messages {
        if message.role == "system" {
            continue;
        }
        if message.role == "assistant" {
            let content = assistant_content(message, include_thinking);
            if content.is_empty() {
                continue;
            }
            out.push(json!({"role": "assistant", "content": content}));
            continue;
        }
        let blocks = if message.role == "tool" {
            vec![json!({"type": "tool_result", "tool_use_id": message.tool_call_id.clone().unwrap_or_default(), "content": message.text()})]
        } else {
            let text = message.text();
            let mut blocks = if text.is_empty() { Vec::new() } else { vec![json!({"type": "text", "text": text})] };
            // A camera frame rides as a base64 image block after its text.
            for image in &message.images {
                use base64::Engine;
                blocks.push(json!({"type": "image", "source": {"type": "base64", "media_type": image.mime, "data": base64::engine::general_purpose::STANDARD.encode(&image.data)}}));
            }
            blocks
        };
        append_user(&mut out, blocks);
    }
    let indexes = conversation_cache_indexes(out.len());
    for index in indexes {
        if let Some(message) = out.get_mut(index) {
            mark_last_block(message);
        }
    }
    out
}

/// The server refused the request because of the effort setting, not for another reason.
fn is_effort_refusal(status: u16, text: &str) -> bool {
    status == 400 && (text.contains("output_config") || text.contains("effort"))
}

/// The JSON body of `POST /v1/messages`, with no network and no API key.
pub fn request_json(model: &str, req: &ChatRequest, max_tokens: u32, thinking: bool) -> Value {
    request_json_bound(model, req, max_tokens, thinking, Replay::Checked)
}

/// How earlier thinking blocks are sent back. The API ties a thinking block to the conversation that
/// produced it, the tool list included, and refuses a request whose earlier part has changed since.
/// Heron's tool list grows when a tool is loaded on demand, so a refused turn is sent again with
/// `Drop`, and with `Leave` where the server does not know that setting.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
#[repr(u8)]
pub enum Replay {
    /// Send the blocks back and let the API refuse a mismatch.
    Checked = 0,
    /// Send them back and ask the API to drop the ones that no longer fit.
    Drop = 1,
    /// Send none back. The model still thinks on this step.
    Leave = 2,
}

impl Replay {
    fn of(n: u8) -> Replay {
        match n {
            0 => Replay::Checked,
            1 => Replay::Drop,
            _ => Replay::Leave,
        }
    }
}

const BINDING_BETA: &str = "thinking-binding-controls-2026-08-01";

/// Whether a refused request was refused for a thinking block that no longer fits its conversation.
fn is_binding_refusal(status: u16, text: &str) -> bool {
    status == 400 && text.contains("thinking") && text.contains("signature") && (text.contains("bound to a different conversation") || text.contains("prefix_mismatch_behavior"))
}

pub fn request_json_bound(model: &str, req: &ChatRequest, max_tokens: u32, thinking: bool, replay: Replay) -> Value {
    let mut body = json!({
        "model": anthropic_model_id(model),
        "max_tokens": max_tokens.max(MIN_REPLY_TOKENS),
        "stream": true,
    });
    let system = system_blocks(&req.messages);
    if !system.is_empty() {
        body["system"] = Value::Array(system);
    }
    if !req.tools.is_empty() {
        let last = req.tools.len() - 1;
        body["tools"] = Value::Array(req.tools.iter().enumerate().map(|(i, tool)| anthropic_tool(tool, i == last)).collect());
    }
    body["messages"] = Value::Array(conversation(&req.messages, thinking && replay != Replay::Leave));
    if thinking {
        body["thinking"] = json!({"type": "adaptive"});
        if replay == Replay::Drop {
            body["thinking"]["block_binding"] = json!({"prefix_mismatch_behavior": "drop_block"});
        }
    }
    body
}

#[cfg(test)]
fn cache_count(value: &Value) -> usize {
    let mut n = 0;
    match value {
        Value::Array(items) => {
            for item in items {
                n += cache_count(item);
            }
        }
        Value::Object(map) => {
            if map.get("cache_control").and_then(|c| c.get("type")).and_then(|t| t.as_str()) == Some(EPHEMERAL) {
                n += 1;
            }
            for item in map.values() {
                n += cache_count(item);
            }
        }
        _ => {}
    }
    n
}

pub struct AnthropicLlm {
    client: LazyClient,
    use_for: super::retry::ModelUse,
    base_url: String,
    cfg: Config,
    api_key: std::sync::OnceLock<Option<String>>,
    models: Vec<String>,
    max_tokens: u32,
    max_retries: u32,
    thinking: bool,
    /// A [`Replay`], raised once a request was refused for a thinking block and kept for later requests,
    /// so a conversation that hit the refusal does not pay for it on every step.
    replay: std::sync::atomic::AtomicU8,
    /// Set once a server refused the effort setting, so it is not sent again.
    no_effort: std::sync::atomic::AtomicBool,
}

impl AnthropicLlm {
    pub fn from_config(cfg: &Config) -> Result<Self> {
        Self::configured(cfg, super::retry::ModelUse::Standard)
    }

    pub(super) fn configured(cfg: &Config, use_for: super::retry::ModelUse) -> Result<Self> {
        let cfg = prepare(cfg);
        let client = super::retry::model_client(cfg.llm.request_timeout_secs, &cfg.llm.base_url);
        let mut models = vec![cfg.llm.model.clone()];
        models.extend(cfg.llm.fallback_models.iter().cloned());
        let thinking = thinking_on(&cfg.llm.thinking);
        let max_tokens = cfg.llm.max_tokens;
        let max_retries = cfg.llm.max_retries;
        let base_url = cfg.llm.base_url.clone();
        Ok(AnthropicLlm { client, use_for, base_url, cfg, api_key: std::sync::OnceLock::new(), models, max_tokens, max_retries, thinking, replay: Default::default(), no_effort: Default::default() })
    }

    pub(super) fn key(&self) -> Option<&str> {
        self.api_key.get_or_init(|| self.cfg.api_key()).as_deref()
    }

    fn endpoint(&self) -> String {
        messages_endpoint(&self.base_url)
    }

    pub fn request_body(&self, model: &str, req: &ChatRequest) -> Value {
        request_json(model, req, req.max_tokens.unwrap_or(self.max_tokens), self.thinking)
    }

    async fn post(&self) -> Result<reqwest::RequestBuilder> {
        let mut rb = self.client.get().await?.post(self.endpoint()).header("anthropic-version", ANTHROPIC_VERSION);
        if let Some(k) = self.key() {
            rb = rb.header("x-api-key", k);
        }
        Ok(rb)
    }

    async fn chat_once(&self, model: &str, req: &ChatRequest, on_delta: DeltaFn<'_>, acc: &mut AnthropicAccumulator) -> Result<(), CallError> {
        super::cut::clear();
        use std::sync::atomic::Ordering::SeqCst;
        let resp = loop {
            let replay = Replay::of(self.replay.load(SeqCst));
            let mut body = request_json_bound(model, req, req.max_tokens.unwrap_or(self.max_tokens), self.thinking, replay);
            // The turn may ask for more or less thinking than the model's default ([`super::effort`]).
            let effort = super::effort::current().filter(|_| !self.no_effort.load(SeqCst) && super::effort::anthropic_takes_it(model));
            if let Some(effort) = effort {
                body["output_config"]["effort"] = json!(effort.as_str());
                if std::env::var_os("HERON_EFFORT_LOG").is_some() {
                    eprintln!("effort sent: {} to {model}", effort.as_str());
                }
            }
            let mut request = self.post().await.map_err(|e| CallError::retryable(e.to_string()))?;
            if self.thinking && replay == Replay::Drop {
                request = request.header("anthropic-beta", BINDING_BETA);
            }
            let resp = request.json(&body).send().await.map_err(|e| CallError::retryable(format!("network error: {e}")))?;
            let status = resp.status();
            if status.is_success() {
                if std::env::var_os("HERON_EFFORT_LOG").is_some() {
                    eprintln!("answered, effort in request: {}", body.get("output_config").is_some());
                }
                break resp;
            }
            let retry_after = retry_after_header(resp.headers());
            let text = resp.text().await.unwrap_or_default();
            // Nothing was shown or run yet, so the same step can be sent again. Dropping is tried first
            // because it keeps the thinking that still fits; a server that refuses the setting itself
            // gets the step without earlier thinking.
            let next = match replay {
                Replay::Checked if is_binding_refusal(status.as_u16(), &text) => Some(Replay::Drop),
                Replay::Drop if status.as_u16() == 400 && (is_binding_refusal(400, &text) || text.contains("block_binding") || text.contains("anthropic-beta")) => Some(Replay::Leave),
                _ => None,
            };
            if let (true, Some(next)) = (self.thinking, next) {
                self.replay.store(next as u8, SeqCst);
                continue;
            }
            // A server that does not take the effort setting gets the same step without it, from now on.
            if effort.is_some() && is_effort_refusal(status.as_u16(), &text) {
                if std::env::var_os("HERON_EFFORT_LOG").is_some() {
                    eprintln!("effort refused: {}", crate::util::preview(&text, 200));
                }
                self.no_effort.store(true, SeqCst);
                continue;
            }
            let msg = format!("{} from {}: {}", status, self.base_url, crate::util::preview(&text, 400));
            return Err(if status_is_retryable(status) { CallError { retry_after, ..CallError::retryable(msg) } } else { CallError::fatal(msg, status.as_u16()) });
        };
        let plain_json = resp.headers().get("content-type").and_then(|v| v.to_str().ok()).map(|c| c.to_lowercase().contains("application/json") && !c.to_lowercase().contains("event-stream")).unwrap_or(false);
        let mut stream = resp.bytes_stream();
        let mut buf: Vec<u8> = Vec::new();
        let cut_off = |acc: &AnthropicAccumulator, what: String| {
            if acc.is_empty() {
                CallError::retryable(what)
            } else {
                CallError::fatal(what, 0)
            }
        };
        while let Some(chunk) = stream.next().await {
            let chunk = chunk.map_err(|e| cut_off(acc, format!("stream interrupted: {e}")))?;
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
            if buf.len() > MAX_EVENT_LINE {
                return Err(cut_off(acc, "the model's server sent a line too long to be a reply".into()));
            }
        }
        if plain_json {
            let v: Value = serde_json::from_slice(&buf).map_err(|e| CallError::retryable(format!("unreadable reply from model: {e}")))?;
            acc.feed_value(&v, on_delta).map_err(|e| CallError::fatal(e.to_string(), 0))?;
        } else if !buf.is_empty() {
            let line = String::from_utf8_lossy(&buf).to_string();
            acc.feed_line(line.trim_end(), on_delta).map_err(|e| CallError::fatal(e.to_string(), 0))?;
        }
        if acc.is_empty() && !(self.use_for == super::retry::ModelUse::Comparison && acc.explicit_stop) {
            if acc.thought() {
                return Err(CallError::fatal("the model used its whole reply allowance on thinking and gave no answer. Choose a model that thinks less, or ask for less at once".into(), 0));
            }
            return Err(CallError::retryable("empty response from model".into()));
        }
        if !acc.is_complete() {
            return Err(CallError::fatal("the model's reply was cut off before it finished".into(), 0));
        }
        self.use_for.check_usage(acc.usage.have_input && acc.usage.final_output)?;
        if acc.comparison && acc.usage.output == 0 && acc.explicit_stop && (plain_json || acc.stream_end)
            && acc.is_empty() && !acc.thought() && !acc.uncertain_zero
            && acc.blocks.iter().all(|block| block.kind == "text" && block.text.is_empty())
        {
            let _ = super::CONFIRMED_EMPTY.try_with(|flag| flag.set(true));
        }
        Ok(())
    }
}

fn prepare(cfg: &Config) -> Config {
    let mut cfg = cfg.clone();
    if cfg.llm.provider.trim().eq_ignore_ascii_case("anthropic") {
        let host = host_of(&cfg.llm.base_url);
        if host.eq_ignore_ascii_case("openrouter.ai") || host.is_empty() {
            cfg.llm.base_url = "https://api.anthropic.com".into();
            cfg.llm.align_key_env();
        }
    }
    cfg.llm.base_url = cfg.llm.base_url.trim().trim_end_matches('/').to_string();
    cfg
}

#[derive(Default)]
struct Block {
    kind: String,
    text: String,
    signature: String,
    data: String,
    id: String,
    name: String,
    input_json: String,
}

#[derive(Default)]
struct RawUsage {
    have_input: bool,
    final_output: bool,
    input: u64,
    output: u64,
    cache_creation: u64,
    cache_read: u64,
}

impl RawUsage {
    fn apply(&mut self, u: &Value, final_counts: bool) {
        if let Some(n) = u.get("input_tokens").and_then(|n| n.as_u64()) {
            self.input = n;
            self.have_input = true;
        } else if let Some(n) = u.get("prompt_tokens").and_then(|n| n.as_u64()) {
            self.input = n;
            self.have_input = true;
        }
        let output = u.get("output_tokens").and_then(Value::as_u64)
            .or_else(|| u.get("completion_tokens").and_then(Value::as_u64));
        self.final_output = final_counts && output.is_some();
        if let Some(n) = output {
            self.output = n;
        }
        if let Some(n) = u.get("cache_creation_input_tokens").and_then(|n| n.as_u64()) {
            self.cache_creation = n;
        }
        if let Some(n) = u.get("cache_read_input_tokens").and_then(|n| n.as_u64()) {
            self.cache_read = n;
        }
    }

    fn finish(self) -> Usage {
        Usage {
            // `input_tokens` does not include the cache. The sum is the whole prompt, which is what
            // a context limit has to see. The cache split stays on its own fields.
            prompt_tokens: self.input.saturating_add(self.cache_creation).saturating_add(self.cache_read),
            completion_tokens: self.output,
            cache_creation_tokens: self.cache_creation,
            cache_read_tokens: self.cache_read,
        }
    }
}

/// Assembles an Anthropic SSE stream (or one non-streamed message) into a [`ChatResponse`].
#[derive(Default)]
pub struct AnthropicAccumulator {
    comparison: bool,
    stream_end: bool,
    uncertain_zero: bool,
    blocks: Vec<Block>,
    usage: RawUsage,
    final_counts: super::meter::FinalCounts,
    saw_any: bool,
    reasoned: bool,
    explicit_stop: bool,
    done: bool,
    model: String,
}

impl AnthropicAccumulator {
    fn consistent_with_empty(&self, v: &Value, kind: Option<&str>) -> bool {
        if self.stream_end || self.usage.output != 0 || (self.explicit_stop && !matches!(kind, Some("message_stop" | "ping"))) {
            return false;
        }
        let usage = if kind == Some("message_start") {
            let nested = &v["message"]["usage"];
            if !v["usage"].is_null() && !v["usage"].as_object().is_some_and(|outer| {
                outer.iter().all(|(key, n)| nested.get(key) == Some(n))
            }) {
                return false;
            }
            nested
        } else {
            &v["usage"]
        };
        if !usage.is_null() && !usage.is_object() {
            return false;
        }
        if ["output_tokens", "completion_tokens"].iter().any(|key| usage.get(*key).is_some_and(|n| n.as_u64() != Some(0))) {
            return false;
        }
        let mut input = self.usage.have_input.then_some(self.usage.input);
        for value in ["input_tokens", "prompt_tokens"].iter().filter_map(|key| usage.get(*key)) {
            let Some(tokens) = value.as_u64() else { return false };
            if input.replace(tokens).is_some_and(|prior| prior != tokens) {
                return false;
            }
        }
        let mut total = input;
        for (key, previous) in [("cache_creation_input_tokens", self.usage.cache_creation), ("cache_read_input_tokens", self.usage.cache_read)] {
            let count = match usage.get(key) {
                None => previous,
                Some(n) => {
                    let Some(tokens) = n.as_u64() else { return false };
                    if self.usage.have_input && previous != tokens {
                        return false;
                    }
                    tokens
                }
            };
            if key == "cache_creation_input_tokens" && !usage["cache_creation"].is_null() {
                let Some(parts) = usage["cache_creation"].as_object() else { return false };
                if parts.values().try_fold(0_u64, |sum, n| sum.checked_add(n.as_u64()?)) != Some(count) {
                    return false;
                }
            }
            total = total.and_then(|t| t.checked_add(count));
        }
        if input.is_some() && total.is_none() || usage.get("total_tokens").is_some_and(|n| n.as_u64() != total) {
            return false;
        }
        match kind {
            Some("message_start") => !self.usage.have_input && input.is_some()
                && v["message"].get("role").is_none_or(|role| role == "assistant")
                && v["message"].get("content").is_none_or(|c| c.as_array().is_some_and(Vec::is_empty)),
            Some("message_delta") => self.usage.have_input && v["delta"]["stop_reason"] == "end_turn",
            Some("message") => !self.usage.have_input && v["stop_reason"] == "end_turn" && v["role"] == "assistant"
                && v["content"].as_array().is_some_and(|blocks| blocks.iter().all(|b| b["type"] == "text" && b["text"] == "")),
            Some("content_block_start") => v["content_block"]["type"] == "text" && v["content_block"]["text"] == "",
            Some("content_block_delta") => v["delta"]["type"] == "text_delta" && v["delta"]["text"] == "",
            Some("content_block_stop" | "ping") => true,
            Some("message_stop") => self.explicit_stop,
            _ => false,
        }
    }

    fn observe_model(&mut self, model: &str) {
        let id = crate::spending::routes::identifier(model);
        if self.model.is_empty() {
            self.model = id;
        } else if self.model != id {
            self.model = "[unrecognized model]".into();
        }
    }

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
            return Ok(());
        }
        if data.is_empty() {
            return Ok(());
        }
        match serde_json::from_str::<Value>(data) {
            Ok(v) => self.feed_value(&v, on_delta),
            Err(_) if !super::looks_damaged(data) => {
                self.uncertain_zero = true;
                Ok(())
            }
            Err(_) => bail!(super::DAMAGED),
        }
    }

    pub fn feed_value(&mut self, v: &Value, on_delta: DeltaFn<'_>) -> Result<()> {
        if let Some(text) = provider_error(v) {
            bail!("provider error: {}", crate::util::preview(&text, 400));
        }
        let kind = v.get("type").and_then(Value::as_str);
        if self.comparison && !self.consistent_with_empty(v, kind) {
            self.uncertain_zero = true;
        }
        if matches!(kind, Some("content_block_start" | "content_block_delta")) {
            self.usage.final_output = false;
            self.explicit_stop = false;
        }
        match kind {
            Some("message_start") => {
                if let Some(message) = v.get("message") {
                    if let Some(model) = message.get("model").and_then(|m| m.as_str()) {
                        if !model.is_empty() {
                            self.observe_model(model);
                        }
                    }
                    self.usage.apply(&message["usage"], false);
                }
                Ok(())
            }
            Some("content_block_start") => self.start_block(v),
            Some("content_block_delta") => self.delta_block(v, on_delta),
            Some("content_block_stop") | Some("ping") => Ok(()),
            Some("message_delta") => {
                let reason = v["delta"]["stop_reason"].as_str();
                self.explicit_stop = reason.is_some_and(|value| !value.is_empty());
                self.usage.apply(&v["usage"], self.explicit_stop);
                self.done |= reason.is_some();
                if reason == Some("max_tokens") {
                    super::cut::mark();
                }
                Ok(())
            }
            Some("message_stop") => {
                self.stream_end = true;
                self.done = true;
                Ok(())
            }
            Some("message") => self.whole_message(v, on_delta),
            _ => Ok(()),
        }?;
        if self.comparison && self.usage.have_input && self.usage.final_output {
            self.final_counts.observe(self.usage.input, self.usage.output)?;
        }
        Ok(())
    }

    fn block_mut(&mut self, idx: u64) -> Result<&mut Block> {
        if idx >= MAX_BLOCKS as u64 {
            bail!("the model's server sent a malformed content block (position {idx})");
        }
        let idx = idx as usize;
        while self.blocks.len() <= idx {
            self.blocks.push(Block::default());
        }
        Ok(&mut self.blocks[idx])
    }

    fn start_block(&mut self, v: &Value) -> Result<()> {
        let idx = v.get("index").and_then(|i| i.as_u64()).unwrap_or(0);
        let block = v.get("content_block").cloned().unwrap_or(Value::Null);
        let kind = block.get("type").and_then(|t| t.as_str()).unwrap_or("").to_string();
        let text = block.get("text").or_else(|| block.get("thinking")).and_then(|t| t.as_str()).unwrap_or("").to_string();
        let signature = block.get("signature").and_then(|t| t.as_str()).unwrap_or("").to_string();
        let data = block.get("data").and_then(|t| t.as_str()).unwrap_or("").to_string();
        let id = block.get("id").and_then(|t| t.as_str()).unwrap_or("").to_string();
        let name = block.get("name").and_then(|t| t.as_str()).unwrap_or("").to_string();
        let input_json = block.get("input").filter(|i| i.is_object() && !i.as_object().is_some_and(|o| o.is_empty())).map(|i| i.to_string()).unwrap_or_default();
        if kind == "tool_use" {
            self.saw_any = true;
        }
        if kind == "redacted_thinking" || (kind == "thinking" && (!text.is_empty() || !signature.is_empty())) {
            self.reasoned = true;
        }
        let slot = self.block_mut(idx)?;
        slot.kind = kind.clone();
        match kind.as_str() {
            "text" => slot.text = text,
            "thinking" => {
                slot.text = text;
                slot.signature = signature;
            }
            "redacted_thinking" => slot.data = data,
            "tool_use" => {
                slot.id = id;
                slot.name = name;
                slot.input_json = input_json;
            }
            _ => {}
        }
        Ok(())
    }

    fn delta_block(&mut self, v: &Value, on_delta: DeltaFn<'_>) -> Result<()> {
        let idx = v.get("index").and_then(|i| i.as_u64()).unwrap_or(0);
        let delta = v.get("delta").cloned().unwrap_or(Value::Null);
        let kind = delta.get("type").and_then(|t| t.as_str()).unwrap_or("");
        let text = match kind {
            "text_delta" => delta.get("text").and_then(|t| t.as_str()).unwrap_or(""),
            "thinking_delta" => delta.get("thinking").and_then(|t| t.as_str()).unwrap_or(""),
            "signature_delta" => delta.get("signature").and_then(|t| t.as_str()).unwrap_or(""),
            "input_json_delta" => delta.get("partial_json").and_then(|t| t.as_str()).unwrap_or(""),
            _ => "",
        };
        if text.is_empty() {
            return Ok(());
        }
        let text = text.to_string();
        match kind {
            "text_delta" | "input_json_delta" => self.saw_any = true,
            "thinking_delta" | "signature_delta" => self.reasoned = true,
            _ => {}
        }
        let slot = self.block_mut(idx)?;
        match kind {
            "text_delta" => {
                slot.kind = "text".into();
                slot.text.push_str(&text);
                on_delta(&text);
            }
            "thinking_delta" => {
                slot.kind = "thinking".into();
                slot.text.push_str(&text);
            }
            "signature_delta" => {
                if slot.kind.is_empty() {
                    slot.kind = "thinking".into();
                }
                slot.signature.push_str(&text);
            }
            "input_json_delta" => {
                if slot.kind.is_empty() {
                    slot.kind = "tool_use".into();
                }
                slot.input_json.push_str(&text);
            }
            _ => {}
        }
        Ok(())
    }

    fn whole_message(&mut self, v: &Value, on_delta: DeltaFn<'_>) -> Result<()> {
        if let Some(model) = v.get("model").and_then(|m| m.as_str()) {
            if !model.is_empty() {
                self.observe_model(model);
            }
        }
        self.explicit_stop = v["stop_reason"].as_str().is_some_and(|value| !value.is_empty());
        self.usage.apply(&v["usage"], true);
        if v.get("stop_reason").and_then(|s| s.as_str()).is_some() || v.get("content").is_some() {
            self.done = true;
        }
        if v.get("stop_reason").and_then(|s| s.as_str()) == Some("max_tokens") {
            super::cut::mark();
        }
        let Some(content) = v.get("content").and_then(|c| c.as_array()) else { return Ok(()) };
        for (i, block) in content.iter().enumerate() {
            let start = json!({"index": i, "content_block": block});
            self.start_block(&start)?;
            if block.get("type").and_then(|t| t.as_str()) == Some("text") {
                if let Some(text) = block.get("text").and_then(|t| t.as_str()) {
                    if !text.is_empty() {
                        self.saw_any = true;
                        on_delta(text);
                    }
                }
            }
        }
        Ok(())
    }

    pub fn finish(self, requested_model: &str) -> ChatResponse {
        let mut content = String::new();
        let mut thinking = Vec::new();
        let mut calls = Vec::new();
        for block in self.blocks {
            match block.kind.as_str() {
                "text" => content.push_str(&block.text),
                "thinking" => {
                    if block.text.is_empty() && block.signature.is_empty() {
                        continue;
                    }
                    thinking.push(ThinkingBlock::thinking(block.text, block.signature));
                }
                "redacted_thinking" => {
                    if block.data.is_empty() {
                        continue;
                    }
                    thinking.push(ThinkingBlock::redacted(block.data));
                }
                "tool_use" => {
                    if block.name.is_empty() {
                        continue;
                    }
                    // What can't be read stays as it is, so that the agent sees a call that was cut off.
                    let arguments = if block.input_json.trim().is_empty() { "{}".to_string() } else { block.input_json };
                    let id = if block.id.is_empty() { format!("toolu_{}", uuid::Uuid::new_v4().simple()) } else { block.id };
                    calls.push(ToolCall { id, kind: "function".into(), function: FunctionCall { name: block.name, arguments } });
                }
                _ => {}
            }
        }
        let tokens = super::meter::ReportedTokens { input: self.usage.have_input, output: self.usage.final_output };
        super::meter::received(&self.model, tokens, tokens.input && tokens.output);
        let model = if self.model.is_empty() { requested_model.to_string() } else { crate::spending::routes::identifier(&self.model) };
        ChatResponse {
            message: Message { role: "assistant".into(), content: if content.is_empty() { None } else { Some(content) }, tool_calls: calls, tool_call_id: None, thinking, cache_prefix: None, images: vec![] },
            usage: self.usage.finish(),
            model,
        }
    }
}

fn provider_error(v: &Value) -> Option<String> {
    if v.get("type").and_then(|t| t.as_str()) == Some("error") {
        let err = v.get("error").unwrap_or(v);
        return Some(err.get("message").and_then(|m| m.as_str()).map(str::to_string).unwrap_or_else(|| err.to_string()));
    }
    v.get("error").filter(|e| !e.is_null()).map(|err| err.get("message").and_then(|m| m.as_str()).map(str::to_string).unwrap_or_else(|| err.to_string()))
}

#[async_trait]
impl super::Llm for AnthropicLlm {
    async fn chat(&self, req: ChatRequest, on_delta: DeltaFn<'_>) -> Result<ChatResponse> {
        // With no key this provider can only refuse: say so now, not after the retries.
        crate::model_policy::check_client(self)?;
        if self.key().is_none() {
            if let Some(said) = super::explain::no_key(&self.base_url) {
                return Err(anyhow!(said));
            }
        }
        let models: Vec<String> = match &req.model {
            Some(m) => std::iter::once(m.clone()).chain(self.models.iter().filter(|x| *x != m).cloned()).collect(),
            None => self.models.clone(),
        };
        let mut last_err = String::new();
        let shown = std::sync::atomic::AtomicBool::new(false);
        let forward = |text: &str| {
            shown.store(true, std::sync::atomic::Ordering::Relaxed);
            on_delta(text);
        };
        for (index, model) in models.iter().enumerate() {
            let max_retries = super::standby::retries(self.max_retries);
            for attempt in 0..=max_retries {
                super::meter::starting(model, index != 0 || attempt != 0)?;
                let mut acc = AnthropicAccumulator {
                    comparison: self.use_for == super::retry::ModelUse::Comparison,
                    ..Default::default()
                };
                match self.chat_once(model, &req, &forward, &mut acc).await {
                    Ok(()) => return Ok(acc.finish(self.use_for.missing_identity(model))),
                    Err(e) => {
                        let terminal = self.use_for == super::retry::ModelUse::Standard && acc.explicit_stop;
                        super::meter::failed(terminal.then(|| acc.finish(model)))?;
                        last_err = format!("[{model}] {}", e.msg);
                        if e.status == 401 || e.status == 403 {
                            return Err(anyhow!("{last_err}\nCheck your API key (see `heron doctor`).{}", super::explain::found_key_line(&self.cfg)));
                        }
                        if shown.load(std::sync::atomic::Ordering::Relaxed) {
                            return Err(anyhow!("{last_err}"));
                        }
                        if !e.retryable {
                            break;
                        }
                        if attempt < max_retries {
                            tokio::time::sleep(super::standby::wait(retry_delay(attempt, e.retry_after))).await;
                        }
                    }
                }
            }
        }
        Err(anyhow!("all models failed; last error: {last_err}"))
    }

    fn billed_model(&self) -> Option<&str> {
        self.models.first().map(String::as_str).filter(|_| !crate::llm::endpoint_is_local(&self.base_url))
    }

    fn audit_identity(&self) -> (String, String) {
        (format!("anthropic:{}", host_of(&self.base_url)), String::new())
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn comparison_never_substitutes_the_request_for_a_missing_or_conflicting_identity() {
        let fallback = crate::llm::retry::ModelUse::Comparison.missing_identity("trial");
        for (ids, expected) in [
            (vec![], "[unrecognized model]"),
            (vec!["trial"], "trial"),
            (vec!["shift"], "shift"),
            (vec!["trial", "shift", "trial"], "[unrecognized model]"),
        ] {
            let mut stream = AnthropicAccumulator::default();
            for id in ids {
                stream.feed_value(&json!({"type":"message_start","message":{"model":id}}), &|_| {}).unwrap();
            }
            assert_eq!(stream.finish(fallback).model, expected);
        }
    }

    use super::*;
    use crate::config::Config;
    use crate::llm::Llm;
    use serde_json::json;

    fn user(text: &str) -> Message {
        Message::user(text)
    }

    #[test]
    fn deferred_client_stays_idle_while_preparing_a_request() {
        let llm = AnthropicLlm::from_config(&Config::default()).unwrap();
        let body = llm.request_body("model", &ChatRequest { messages: vec![user("hello")], ..Default::default() });
        assert_eq!(body["model"], "model");
        assert!(!llm.client.initialized());
    }

    #[test]
    fn a_camera_frame_is_an_image_block_after_its_text() {
        let frame = crate::llm::ImagePart { mime: "image/jpeg".into(), data: vec![0xff, 0xd8, 0xff, 0xe0] };
        let out = conversation(&[user("look"), crate::link::look::frame_message("anthropic", frame)], false);
        // Both user turns merge into one, as Anthropic requires; the image follows the frame's label.
        let blocks = out[0]["content"].as_array().unwrap();
        assert_eq!(blocks.last().unwrap()["type"], "image");
        assert_eq!(blocks.last().unwrap()["source"], json!({"type": "base64", "media_type": "image/jpeg", "data": "/9j/4A=="}));
        assert!(blocks.iter().any(|b| b["text"].as_str().is_some_and(|t| t.contains("[camera frame sent to anthropic]"))));
    }

    fn tool_result(id: &str, text: &str) -> Message {
        Message::tool(id, text)
    }

    fn assistant_with_tool(thinking: &str, signature: &str) -> Message {
        Message {
            role: "assistant".into(),
            content: Some("I'll look.".into()),
            tool_calls: vec![ToolCall { id: "toolu_1".into(), kind: "function".into(), function: FunctionCall { name: "read_file".into(), arguments: r#"{"path":"a.txt"}"#.into() } }],
            tool_call_id: None,
            thinking: vec![ThinkingBlock::thinking(thinking, signature)],
            cache_prefix: None,
            images: vec![],
        }
    }

    fn sample_request() -> ChatRequest {
        let mut system = Message::system("You are Heron.\n# How to work\nAct.\n# Safety\nBe careful.\n# Current context\n# Environment\n- Now: Thursday\n");
        // Stable instructions end at the current-context heading. The clock is the tail.
        let split = system.text().find("\n# Current context\n").unwrap();
        system.cache_prefix = Some(split);
        ChatRequest {
            messages: vec![system, user("list the folder"), assistant_with_tool("Need the listing first.", "sig-keep"), tool_result("toolu_1", "notes.md")],
            tools: vec![json!({"type": "function", "function": {"name": "read_file", "description": "Read a file", "parameters": {"type": "object", "properties": {"path": {"type": "string"}}}}}), json!({"type": "function", "function": {"name": "list_dir", "description": "List a directory", "parameters": {"type": "object"}}})],
            ..Default::default()
        }
    }

    #[test]
    fn endpoint_accepts_a_base_with_or_without_v1() {
        assert_eq!(messages_endpoint("https://api.anthropic.com/v1"), "https://api.anthropic.com/v1/messages");
        assert_eq!(messages_endpoint("https://api.anthropic.com/"), "https://api.anthropic.com/v1/messages");
        assert_eq!(messages_endpoint("https://proxy.example/anthropic/v1"), "https://proxy.example/anthropic/v1/messages");
    }

    #[test]
    fn openrouter_style_model_ids_drop_the_vendor_prefix() {
        assert_eq!(anthropic_model_id("anthropic/claude-sonnet-5.5"), "claude-sonnet-5.5");
        assert_eq!(anthropic_model_id("claude-sonnet-5.5"), "claude-sonnet-5.5");
    }

    #[test]
    fn cache_breakpoints_sit_on_the_stable_prefix_the_last_tool_and_the_tool_loop() {
        let body = request_json("anthropic/claude-sonnet-5.5", &sample_request(), 100, true);
        assert_eq!(body["model"], "claude-sonnet-5.5");
        assert_eq!(body["max_tokens"], MIN_REPLY_TOKENS, "a tiny cap would be spent on thinking");
        assert_eq!(body["thinking"], json!({"type": "adaptive"}));
        assert_eq!(body["stream"], true);

        let system = body["system"].as_array().unwrap();
        assert_eq!(system.len(), 2, "stable instructions and the volatile tail are separate blocks");
        assert_eq!(system[0]["cache_control"]["type"], EPHEMERAL);
        assert!(system[0]["text"].as_str().unwrap().contains("# Safety"));
        assert!(!system[0]["text"].as_str().unwrap().contains("Thursday"), "the clock is not in the cached prefix");
        assert!(system[1].get("cache_control").is_none(), "the tail must not be a breakpoint: {system:?}");
        assert!(system[1]["text"].as_str().unwrap().contains("Thursday"));

        let tools = body["tools"].as_array().unwrap();
        assert!(tools[0].get("cache_control").is_none(), "only the last tool is a breakpoint");
        assert_eq!(tools[1]["cache_control"]["type"], EPHEMERAL);
        assert_eq!(tools[1]["name"], "list_dir");
        assert_eq!(tools[0]["input_schema"]["type"], "object");

        // user, assistant, tool result -> 3 messages. The first user message is where the previous
        // one-message request wrote its breakpoint (len - 3 == 0), and the tool result is the new tail.
        let messages = body["messages"].as_array().unwrap();
        assert_eq!(messages.len(), 3);
        assert_eq!(messages[0]["content"][0]["cache_control"]["type"], EPHEMERAL);
        assert!(messages[1]["content"].as_array().unwrap().iter().all(|b| b.get("cache_control").is_none()), "the assistant between the two breakpoints is not itself one");
        let tool_blocks = messages[2]["content"].as_array().unwrap();
        assert_eq!(tool_blocks.last().unwrap()["cache_control"]["type"], EPHEMERAL);
        assert_eq!(cache_count(&body), 4, "system + last tool + two conversation breakpoints is the API maximum: {body}");
    }

    #[test]
    fn thinking_off_omits_the_field_and_does_not_replay_reasoning() {
        let body = request_json("claude-sonnet-5.5", &sample_request(), 8000, false);
        assert!(body.get("thinking").is_none(), "{body}");
        let assistant = &body["messages"][1]["content"];
        assert!(assistant.as_array().unwrap().iter().all(|b| b["type"] != "thinking"), "{assistant}");
    }

    /// A stand-in for the API that refuses replayed thinking the way the real one does once the tool
    /// list has changed. `knows_drop` false is a server that does not know the setting.
    async fn binding_server(knows_drop: bool) -> (String, std::sync::Arc<std::sync::Mutex<Vec<(bool, Value)>>>) {
        use axum::{http::{HeaderMap, StatusCode}, response::IntoResponse, routing::post, Json, Router};
        let seen = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        let log = seen.clone();
        let reply = move |headers: HeaderMap, Json(body): Json<Value>| {
            let log = log.clone();
            async move {
                let beta = headers.get("anthropic-beta").and_then(|v| v.to_str().ok()) == Some(BINDING_BETA);
                log.lock().unwrap().push((beta, body.clone()));
                let replays = body["messages"].to_string().contains("\"type\":\"thinking\"");
                let drops = body["thinking"]["block_binding"]["prefix_mismatch_behavior"] == "drop_block";
                if drops && !(beta && knows_drop) {
                    return (StatusCode::BAD_REQUEST, Json(json!({"type":"error","error":{"type":"invalid_request_error","message":"thinking.adaptive.block_binding: Extra inputs are not permitted"}}))).into_response();
                }
                if replays && !drops {
                    return (StatusCode::BAD_REQUEST, Json(json!({"type":"error","error":{"type":"invalid_request_error","message":"messages.1.content.0: Invalid `signature` in `thinking` block. The block is bound to a different conversation. Remove the block, or set `thinking.block_binding.prefix_mismatch_behavior` to \"drop_block\". The `tools` list differs"}}))).into_response();
                }
                Json(json!({"type":"message","model":"m","stop_reason":"end_turn","usage":{"input_tokens":3,"output_tokens":4},"content":[{"type":"text","text":"Done."}]})).into_response()
            }
        };
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let endpoint = format!("http://{}", listener.local_addr().unwrap());
        tokio::spawn(async move { axum::serve(listener, Router::new().route("/v1/messages", post(reply))).await });
        (endpoint, seen)
    }

    /// A stand-in that records each request. `takes_effort` false refuses the setting like an older server.
    async fn effort_server(takes_effort: bool) -> (String, std::sync::Arc<std::sync::Mutex<Vec<Value>>>) {
        use axum::{http::StatusCode, response::IntoResponse, routing::post, Json, Router};
        let seen = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        let log = seen.clone();
        let reply = move |Json(body): Json<Value>| {
            let log = log.clone();
            async move {
                log.lock().unwrap().push(body.clone());
                if body.get("output_config").is_some() && !takes_effort {
                    return (StatusCode::BAD_REQUEST, Json(json!({"type":"error","error":{"type":"invalid_request_error","message":"output_config.effort: this model does not support the effort parameter"}}))).into_response();
                }
                Json(json!({"type":"message","model":"m","stop_reason":"end_turn","usage":{"input_tokens":3,"output_tokens":4},"content":[{"type":"text","text":"Done."}]})).into_response()
            }
        };
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let endpoint = format!("http://{}", listener.local_addr().unwrap());
        tokio::spawn(async move { axum::serve(listener, Router::new().route("/v1/messages", post(reply))).await });
        (endpoint, seen)
    }

    fn ask(model: &str) -> ChatRequest {
        ChatRequest { messages: vec![Message::user("Why does this deadlock?")], model: Some(model.into()), ..Default::default() }
    }

    #[tokio::test]
    async fn a_hard_turn_asks_for_high_effort_and_an_everyday_turn_sends_none() {
        use crate::llm::effort::{with, Effort};
        let (endpoint, seen) = effort_server(true).await;
        let (llm, _home) = llm_at(&endpoint);
        with(Some(Effort::High), llm.chat(ask("claude-sonnet-5-6"), &|_| {})).await.unwrap();
        llm.chat(ask("claude-sonnet-5-6"), &|_| {}).await.unwrap();
        with(Some(Effort::High), llm.chat(ask("claude-haiku-4-5"), &|_| {})).await.unwrap();
        let seen = seen.lock().unwrap();
        assert_eq!(seen[0]["output_config"]["effort"], "high");
        assert!(seen[1].get("output_config").is_none(), "no turn effort, so the model's default: {}", seen[1]);
        assert!(seen[2].get("output_config").is_none(), "a model that would refuse the setting is not sent it: {}", seen[2]);
    }

    #[tokio::test]
    async fn a_server_that_refuses_effort_is_answered_without_it_and_not_asked_again() {
        use crate::llm::effort::{with, Effort};
        let (endpoint, seen) = effort_server(false).await;
        let (llm, _home) = llm_at(&endpoint);
        let reply = with(Some(Effort::High), llm.chat(ask("claude-sonnet-5-6"), &|_| {})).await.unwrap();
        assert_eq!(reply.message.content.as_deref(), Some("Done."));
        with(Some(Effort::High), llm.chat(ask("claude-sonnet-5-6"), &|_| {})).await.unwrap();
        let seen = seen.lock().unwrap();
        assert_eq!(seen.len(), 3, "one refusal, one answer, then one answer");
        assert!(seen[0].get("output_config").is_some() && seen[1].get("output_config").is_none() && seen[2].get("output_config").is_none());
    }

    fn step_after_a_tool_was_loaded() -> ChatRequest {
        let mut result = Message::user("");
        result.role = "tool".into();
        result.content = Some("a.txt: hello".into());
        result.tool_call_id = Some("toolu_1".into());
        // The tool list at this step is not the one the thinking block was made under.
        let tools = vec![json!({"type":"function","function":{"name":"read_file","description":"Read a file.","parameters":{"type":"object"}}}), json!({"type":"function","function":{"name":"forget","description":"Loaded on demand.","parameters":{"type":"object"}}})];
        ChatRequest { messages: vec![user("Forget my old address."), assistant_with_tool("Load the tool first.", "sig-old-tools"), result], tools, ..Default::default() }
    }

    fn llm_at(endpoint: &str) -> (AnthropicLlm, tempfile::TempDir) {
        let home = tempfile::tempdir().unwrap();
        let mut cfg = Config { home: home.path().to_owned(), ..Default::default() };
        cfg.enroll_test_vault();
        cfg.llm.provider = "anthropic".into();
        cfg.llm.api_key_env = "HERON_TRIAL_FIXTURE_UNUSED".into();
        cfg.llm.base_url = endpoint.into();
        (AnthropicLlm::from_config(&cfg).unwrap(), home)
    }

    #[tokio::test]
    async fn a_step_refused_for_old_thinking_is_sent_again_and_answered() {
        let (endpoint, seen) = binding_server(true).await;
        let (llm, _home) = llm_at(&endpoint);
        let req = step_after_a_tool_was_loaded();
        let mut acc = AnthropicAccumulator::default();
        llm.chat_once("m", &req, &|_| {}, &mut acc).await.expect("the refused step must be sent again");
        assert_eq!(acc.finish("m").message.content.as_deref(), Some("Done."));
        {
            let seen = seen.lock().unwrap();
            assert_eq!(seen.len(), 2, "one refusal, one answer");
            assert!(!seen[0].0 && seen[0].1["thinking"].get("block_binding").is_none(), "the first try is the ordinary request");
            assert!(seen[1].0, "the second try names the beta");
            assert_eq!(seen[1].1["thinking"], json!({"type": "adaptive", "block_binding": {"prefix_mismatch_behavior": "drop_block"}}));
            assert_eq!(seen[1].1["messages"][1]["content"][0]["signature"], "sig-old-tools", "the block is still sent, the API drops what no longer fits");
        }
        // The next step of that conversation does not pay for the refusal again.
        let mut acc = AnthropicAccumulator::default();
        llm.chat_once("m", &req, &|_| {}, &mut acc).await.unwrap();
        assert_eq!(seen.lock().unwrap().len(), 3);
    }

    #[tokio::test]
    async fn a_server_without_the_setting_gets_the_step_without_old_thinking() {
        let (endpoint, seen) = binding_server(false).await;
        let (llm, _home) = llm_at(&endpoint);
        let mut acc = AnthropicAccumulator::default();
        llm.chat_once("m", &step_after_a_tool_was_loaded(), &|_| {}, &mut acc).await.expect("the step must still be answered");
        let seen = seen.lock().unwrap();
        assert_eq!(seen.len(), 3);
        let last = &seen[2].1;
        assert!(!seen[2].0 && last["thinking"] == json!({"type": "adaptive"}), "thinking stays on, without the setting: {last}");
        assert!(!last["messages"].to_string().contains("sig-old-tools"), "the old block is left out: {last}");
        assert_eq!(last["messages"][1]["content"][1]["type"], "tool_use", "the tool call is still there: {last}");
    }

    #[tokio::test]
    async fn another_refusal_is_not_sent_again() {
        use axum::{http::StatusCode, routing::post, Json, Router};
        let calls = std::sync::Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let n = calls.clone();
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let endpoint = format!("http://{}", listener.local_addr().unwrap());
        let reply = move || {
            n.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
            async { (StatusCode::BAD_REQUEST, Json(json!({"type":"error","error":{"type":"invalid_request_error","message":"max_tokens: too large"}}))) }
        };
        tokio::spawn(async move { axum::serve(listener, Router::new().route("/v1/messages", post(reply))).await });
        let (llm, _home) = llm_at(&endpoint);
        let mut acc = AnthropicAccumulator::default();
        let Err(err) = llm.chat_once("m", &step_after_a_tool_was_loaded(), &|_| {}, &mut acc).await else { panic!("a refusal was answered") };
        assert!(err.msg.contains("max_tokens"), "{}", err.msg);
        assert_eq!(calls.load(std::sync::atomic::Ordering::SeqCst), 1);
    }

    #[test]
    fn thinking_and_tool_use_round_trip_in_order() {
        let body = request_json("claude-sonnet-5.5", &sample_request(), 8000, true);
        let content = body["messages"][1]["content"].as_array().unwrap();
        assert_eq!(content[0]["type"], "thinking");
        assert_eq!(content[0]["thinking"], "Need the listing first.");
        assert_eq!(content[0]["signature"], "sig-keep");
        assert_eq!(content[1]["type"], "text");
        assert_eq!(content[2]["type"], "tool_use");
        assert_eq!(content[2]["id"], "toolu_1");
        assert_eq!(content[2]["name"], "read_file");
        assert_eq!(content[2]["input"]["path"], "a.txt");
        assert_eq!(body["messages"][2]["content"][0]["type"], "tool_result");
        assert_eq!(body["messages"][2]["content"][0]["tool_use_id"], "toolu_1");
        assert_eq!(body["messages"][2]["content"][0]["content"], "notes.md");
    }

    #[test]
    fn a_later_tool_step_repeats_the_breakpoint_the_previous_step_wrote() {
        // Five messages: the tail written when there were three is index 2.
        let mut req = sample_request();
        req.messages.push(Message::assistant("Next."));
        req.messages.push(tool_result("toolu_2", "more"));
        let body = request_json("m", &req, 8000, true);
        let messages = body["messages"].as_array().unwrap();
        assert_eq!(messages.len(), 5);
        let marked: Vec<usize> = messages.iter().enumerate().filter(|(_, m)| m["content"].as_array().unwrap().iter().any(|b| b.get("cache_control").is_some())).map(|(i, _)| i).collect();
        assert_eq!(marked, vec![2, 4], "{messages:?}");
    }

    #[test]
    fn consecutive_tool_results_share_one_user_message() {
        let mut assistant = Message {
            role: "assistant".into(),
            content: None,
            tool_calls: vec![
                ToolCall { id: "a".into(), kind: "function".into(), function: FunctionCall { name: "read_file".into(), arguments: "{}".into() } },
                ToolCall { id: "b".into(), kind: "function".into(), function: FunctionCall { name: "list_dir".into(), arguments: "{}".into() } },
            ],
            tool_call_id: None,
            thinking: vec![],
            cache_prefix: None,
            images: vec![],
        };
        assistant.tool_calls[0].id = "a".into();
        let req = ChatRequest { messages: vec![user("go"), assistant, tool_result("a", "one"), tool_result("b", "two")], ..Default::default() };
        let body = request_json("m", &req, 8000, true);
        let messages = body["messages"].as_array().unwrap();
        assert_eq!(messages.len(), 3);
        assert_eq!(messages[2]["role"], "user");
        assert_eq!(messages[2]["content"].as_array().unwrap().len(), 2);
        assert_eq!(messages[2]["content"][0]["tool_use_id"], "a");
        assert_eq!(messages[2]["content"][1]["tool_use_id"], "b");
    }

    #[test]
    fn a_tool_call_that_was_cut_off_is_not_made_whole() {
        let mut acc = AnthropicAccumulator::default();
        for line in [
            r#"data: {"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"toolu_9","name":"write_file","input":{}}}"#,
            r#"data: {"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"{\"path\":\"a.txt\",\"content\":\"half"}}"#,
        ] {
            acc.feed_line(line, &|_| {}).unwrap();
        }
        let reply = acc.finish("m").message;
        assert!(serde_json::from_str::<Value>(&reply.tool_calls[0].function.arguments).is_err(), "{:?}", reply.tool_calls);
        // Sent back with the next request it is still an object, as the API asks.
        let body = request_json("m", &ChatRequest { messages: vec![user("go"), reply, tool_result("toolu_9", "Error: cut")], ..Default::default() }, 8000, true);
        assert!(body["messages"][1]["content"][0]["input"].is_object());
    }

    #[test]
    fn a_part_that_cannot_be_read_ends_the_reply() {
        let mut acc = AnthropicAccumulator::default();
        for line in [r#"data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":"do "}}"#, "data: ping", r#"data: {"type":"ping"}"#] {
            acc.feed_line(line, &|_| {}).unwrap();
        }
        let damaged = r#"data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"not "#;
        assert!(acc.feed_line(damaged, &|_| {}).unwrap_err().to_string().contains("could not be read"));
    }

    #[test]
    fn sse_stream_keeps_thinking_text_and_a_split_tool_call() {
        let mut acc = AnthropicAccumulator::default();
        let seen = std::sync::Mutex::new(String::new());
        let cb = |s: &str| seen.lock().unwrap().push_str(s);
        for line in [
            r#"event: message_start"#,
            r#"data: {"type":"message_start","message":{"model":"claude-sonnet-5.5","usage":{"input_tokens":20,"output_tokens":1,"cache_creation_input_tokens":100,"cache_read_input_tokens":80}}}"#,
            r#"data: {"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":"","signature":""}}"#,
            r#"data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"Check the file."}}"#,
            r#"data: {"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"sig-xyz"}}"#,
            r#"data: {"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}}"#,
            r#"data: {"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"On it."}}"#,
            r#"data: {"type":"content_block_start","index":2,"content_block":{"type":"tool_use","id":"toolu_9","name":"read_file","input":{}}}"#,
            r#"data: {"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"{\"pa"}}"#,
            r#"data: {"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"th\":\"a.txt\"}"}}"#,
            r#"data: {"type":"message_delta","delta":{"stop_reason":"tool_use"},"usage":{"output_tokens":12}}"#,
            r#"data: {"type":"message_stop"}"#,
        ] {
            acc.feed_line(line, &cb).unwrap();
        }
        assert!(acc.is_complete() && !acc.is_empty() && acc.thought());
        let response = acc.finish("fallback");
        assert_eq!(response.model, "claude-sonnet-5.5");
        assert_eq!(response.message.content.as_deref(), Some("On it."));
        assert_eq!(*seen.lock().unwrap(), "On it.", "thinking is not streamed to the user");
        assert_eq!(response.message.thinking.len(), 1);
        assert_eq!(response.message.thinking[0].thinking, "Check the file.");
        assert_eq!(response.message.thinking[0].signature, "sig-xyz");
        assert_eq!(response.message.tool_calls.len(), 1);
        assert_eq!(response.message.tool_calls[0].id, "toolu_9");
        assert_eq!(response.message.tool_calls[0].function.arguments, r#"{"path":"a.txt"}"#);
        assert_eq!(
            response.usage,
            Usage { prompt_tokens: 20 + 100 + 80, completion_tokens: 12, cache_creation_tokens: 100, cache_read_tokens: 80 }
        );

        // The parsed message is what the next tool step sends back, signature included.
        let next = ChatRequest { messages: vec![user("go"), response.message], ..Default::default() };
        let again = request_json("m", &next, 8000, true);
        let replayed = &again["messages"][1]["content"][0];
        assert_eq!(replayed["type"], "thinking");
        assert_eq!(replayed["signature"], "sig-xyz");
        assert_eq!(replayed["thinking"], "Check the file.");
    }

    #[test]
    fn a_redacted_thinking_block_is_replayed_as_opaque_data() {
        let mut acc = AnthropicAccumulator::default();
        let v = json!({
            "type": "message",
            "model": "claude-sonnet-5.5",
            "stop_reason": "end_turn",
            "usage": {"input_tokens": 3, "output_tokens": 4, "cache_creation_input_tokens": 0, "cache_read_input_tokens": 5},
            "content": [
                {"type": "redacted_thinking", "data": "enc-blob"},
                {"type": "text", "text": "Done."}
            ]
        });
        acc.feed_value(&v, &|_| {}).unwrap();
        let response = acc.finish("m");
        assert_eq!(response.message.thinking, vec![ThinkingBlock::redacted("enc-blob")]);
        assert_eq!(response.message.content.as_deref(), Some("Done."));
        assert_eq!(response.usage.cache_read_tokens, 5);
        assert_eq!(response.usage.prompt_tokens, 8);
        let next = request_json("m", &ChatRequest { messages: vec![response.message], ..Default::default() }, 8000, true);
        assert_eq!(next["messages"][0]["content"][0], json!({"type": "redacted_thinking", "data": "enc-blob"}));
    }

    #[test]
    fn thinking_alone_is_not_an_answer() {
        let mut acc = AnthropicAccumulator::default();
        acc.feed_line(r#"data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"still working"}}"#, &|_| {}).unwrap();
        acc.feed_line(r#"data: {"type":"message_delta","delta":{"stop_reason":"max_tokens"},"usage":{"output_tokens":9}}"#, &|_| {}).unwrap();
        assert!(acc.is_empty() && acc.thought() && acc.is_complete());
    }

    #[test]
    fn a_huge_block_index_is_rejected() {
        let mut acc = AnthropicAccumulator::default();
        let err = acc.feed_line(r#"data: {"type":"content_block_start","index":4000000000,"content_block":{"type":"text","text":"x"}}"#, &|_| {}).unwrap_err();
        assert!(err.to_string().contains("malformed"), "{err}");
    }

    #[test]
    fn stream_errors_are_surfaced_and_shortened() {
        let mut acc = AnthropicAccumulator::default();
        let err = acc.feed_line(r#"data: {"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#, &|_| {}).unwrap_err();
        assert!(err.to_string().contains("Overloaded"));
        let long = "x".repeat(5000);
        let err = acc.feed_line(&format!(r#"data: {{"type":"error","error":{{"message":"{long}"}}}}"#), &|_| {}).unwrap_err();
        assert!(err.to_string().len() < 600, "long provider errors are shortened");
    }

    #[test]
    fn reasoning_is_sealed_at_rest_and_absent_from_the_client_view() {
        let message = assistant_with_tool("the secret chain of thought", "sig-secret");
        let stored = serde_json::to_string(&message).unwrap();
        assert!(stored.contains("the secret chain of thought"), "the transcript keeps the block so the next call can replay it");
        let key = "ab".repeat(32);
        let sealed = crate::fieldcrypt::seal(&key, &stored).unwrap();
        assert!(!sealed.contains("the secret chain of thought"), "fieldcrypt seals reasoning with the rest of the message");
        assert!(!sealed.contains("sig-secret"));
        let opened: Message = serde_json::from_str(&crate::fieldcrypt::open(&key, &sealed)).unwrap();
        assert_eq!(opened.thinking[0].signature, "sig-secret");
        let view = message.client_json();
        assert!(view.get("thinking").is_none(), "the session API does not hand reasoning to clients: {view}");
        assert_eq!(view["content"], "I'll look.");
        assert!(view.get("cache_prefix").is_none());
    }

    #[test]
    fn provider_anthropic_points_at_the_messages_api_without_reading_the_key() {
        let dir = tempfile::tempdir().unwrap();
        let mut cfg = Config { home: dir.path().join("home"), ..Default::default() };
        cfg.ensure_home().unwrap();
        cfg.store_api_key("sk-ant-test").unwrap();
        cfg.llm.provider = "anthropic".into();
        crate::config::FORBID_SECRET_READS.set(true);
        let built = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| AnthropicLlm::from_config(&cfg)));
        crate::config::FORBID_SECRET_READS.set(false);
        let llm = built.expect("building the Anthropic client read the API key").unwrap();
        assert_eq!(llm.endpoint(), "https://api.anthropic.com/v1/messages");
        assert_eq!(llm.audit_identity().0, "anthropic:api.anthropic.com");
        assert_eq!(llm.key(), Some("sk-ant-test"));
        assert!(llm.thinking);
    }

    #[test]
    fn thinking_off_is_a_config_switch() {
        let mut cfg = Config::default();
        cfg.llm.provider = "anthropic".into();
        cfg.llm.thinking = "off".into();
        cfg.llm.base_url = "https://api.anthropic.com/v1".into();
        let llm = AnthropicLlm::from_config(&cfg).unwrap();
        assert!(!llm.thinking);
        assert_eq!(llm.endpoint(), "https://api.anthropic.com/v1/messages");
        let body = llm.request_body("m", &ChatRequest { messages: vec![user("hi")], ..Default::default() });
        assert!(body.get("thinking").is_none(), "{body}");
    }
}

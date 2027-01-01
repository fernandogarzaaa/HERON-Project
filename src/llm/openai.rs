//! OpenAI-compatible chat-completions transport.
//!
//! Any endpoint that speaks `/chat/completions` (OpenAI, OpenRouter, Ollama, vLLM, LM Studio)
//! stays on this path, including the host-specific `max_tokens` / `max_completion_tokens` choice.
//! Reasoning text is not the answer. A thinking block kept for the Anthropic transport is removed
//! from this body so a strict server never sees it.

use super::retry::{retry_delay, CallError, MAX_EVENT_LINE, MAX_PLAIN_BODY, MAX_TOOL_CALLS, MIN_REPLY_TOKENS};
use super::{ChatRequest, ChatResponse, DeltaFn, FunctionCall, Llm, Message, ToolCall, Usage};
use crate::config::Config;
use crate::http_client::LazyClient;
use anyhow::{anyhow, bail, Result};
use async_trait::async_trait;
use futures_util::StreamExt;
use serde_json::{json, Value};

pub struct HttpLlm {
    client: LazyClient,
    use_for: super::retry::ModelUse,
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

/// What Google documents for a tool call its API did not make.
const UNSIGNED_CALL: &str = "skip_thought_signature_validator";

fn host_is_gemini(base_url: &str) -> bool {
    url::Url::parse(base_url).ok().and_then(|u| u.host_str().map(|h| h.eq_ignore_ascii_case("generativelanguage.googleapis.com"))) == Some(true)
}

impl HttpLlm {
    pub fn from_config(cfg: &Config) -> Result<Self> {
        Self::configured(cfg, super::retry::ModelUse::Standard)
    }

    pub(super) fn configured(cfg: &Config, use_for: super::retry::ModelUse) -> Result<Self> {
        let client = super::retry::model_client(cfg.llm.request_timeout_secs, &cfg.llm.base_url);
        let mut models = vec![cfg.llm.model.clone()];
        models.extend(cfg.llm.fallback_models.iter().cloned());
        Ok(HttpLlm {
            client,
            use_for,
            base_url: cfg.llm.base_url.trim_end_matches('/').to_string(),
            cfg: cfg.clone(),
            api_key: std::sync::OnceLock::new(),
            models,
            embedding_model: cfg.llm.embedding_model.clone(),
            max_tokens: cfg.llm.max_tokens,
            max_retries: cfg.llm.max_retries,
        })
    }

    pub(super) fn key(&self) -> Option<&str> {
        self.api_key.get_or_init(|| self.cfg.api_key()).as_deref()
    }

    async fn post(&self, path: &str) -> Result<reqwest::RequestBuilder> {
        let mut rb = self.client.get().await?.post(format!("{}{}", self.base_url, path));
        if let Some(k) = self.key() {
            rb = rb.bearer_auth(k);
        }
        Ok(rb)
    }

    /// `gemini`: the endpoint is Google's, so each tool call goes back with the signature it came
    /// with. A call another model made (an earlier turn of the conversation) has none; Google
    /// documents a fixed value for that case.
    fn wire_messages(messages: &[Message], gemini: bool) -> Vec<Value> {
        messages.iter().map(|m| {
            let mut value = serde_json::to_value(m).unwrap_or_else(|_| json!({}));
            if let Some(obj) = value.as_object_mut() {
                obj.remove("thinking");
                // A message carrying a camera frame is sent as a content array: its text, then the image.
                // A recording the owner shared goes the same way.
                if !m.images.is_empty() {
                    let mut parts = vec![json!({"type": "text", "text": m.text()})];
                    parts.extend(m.images.iter().map(|i| match i.mime.strip_prefix("audio/") {
                        Some(format) => json!({"type": "input_audio", "input_audio": {"data": i.base64(), "format": format}}),
                        None => json!({"type": "image_url", "image_url": {"url": i.data_url()}}),
                    }));
                    obj.insert("content".into(), Value::Array(parts));
                }
            }
            if gemini && !m.tool_calls.is_empty() {
                let signed = |id: &str| m.thinking.iter().find(|b| b.kind == super::GEMINI_SIGNATURE && b.data == id).map(|b| b.signature.clone());
                let any = m.tool_calls.iter().any(|c| signed(&c.id).is_some());
                for (i, call) in m.tool_calls.iter().enumerate() {
                    let signature = signed(&call.id).or_else(|| (i == 0 && !any).then(|| UNSIGNED_CALL.to_string()));
                    if let Some(signature) = signature {
                        value["tool_calls"][i]["extra_content"] = json!({"google": {"thought_signature": signature}});
                    }
                }
            }
            value
        }).collect()
    }

    fn chat_body(&self, model: &str, req: &ChatRequest) -> Value {
        let mut body = json!({
            "model": model,
            "messages": Self::wire_messages(&req.messages, host_is_gemini(&self.base_url)),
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

    async fn chat_once(&self, model: &str, req: &ChatRequest, on_delta: DeltaFn<'_>, acc: &mut StreamAccumulator) -> Result<(), CallError> {
        super::cut::clear();
        let body = self.chat_body(model, req);
        let request = self.post("/chat/completions").await.map_err(|e| CallError::retryable(e.to_string()))?;
        let resp = request.json(&body).send().await.map_err(|e| CallError::retryable(format!("network error: {e}")))?;
        let status = resp.status();
        if !status.is_success() {
            let retry_after = super::retry::retry_after_header(resp.headers());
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
        let mut stream = resp.bytes_stream();
        let mut buf: Vec<u8> = Vec::new();
        let cut_off = |acc: &StreamAccumulator, what: String| {
            // A dropped stream after partial output is not safely retryable (text already shown).
            if acc.is_empty() { CallError::retryable(what) } else { CallError::fatal(what, 0) }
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
                acc.feed_line(line.trim_end(), on_delta).map_err(|e| refused(acc, e))?;
            }
            // A "line" that never ends is a broken or hostile server, not a reply: stop reading it.
            if buf.len() > MAX_EVENT_LINE {
                return Err(cut_off(acc, "the model's server sent a line too long to be a reply".into()));
            }
        }
        if plain_json {
            let v: Value = serde_json::from_slice(&buf).map_err(|e| CallError::retryable(format!("unreadable reply from model: {e}")))?;
            if acc.comparison && (v["choices"][0]["message"]["role"] != "assistant" || v["object"] == "chat.completion.chunk") {
                acc.uncertain_zero = true;
            }
            acc.feed_value(&v, on_delta).map_err(|e| refused(acc, e))?;
        } else if !buf.is_empty() {
            let line = String::from_utf8_lossy(&buf).to_string();
            acc.feed_line(line.trim_end(), on_delta).map_err(|e| refused(acc, e))?;
        }
        if acc.is_empty() && !(self.use_for == super::retry::ModelUse::Comparison && acc.explicit_stop) {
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
        self.use_for.check_usage(acc.complete_usage())?;
        if acc.comparison && acc.usage.completion_tokens == 0 && acc.explicit_stop && (plain_json || acc.stream_end)
            && acc.is_empty() && !acc.thought() && !acc.uncertain_zero
        {
            let _ = super::CONFIRMED_EMPTY.try_with(|flag| flag.set(true));
        }
        Ok(())
    }
}

/// An error the server reported inside a reply, with the status it named (0: none).
#[derive(Debug)]
struct StreamError {
    status: u16,
    msg: String,
}

impl std::fmt::Display for StreamError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.msg)
    }
}

impl std::error::Error for StreamError {}

/// Treat an error inside the stream like the same HTTP status, while nothing has been shown.
fn refused(acc: &StreamAccumulator, e: anyhow::Error) -> CallError {
    let status = e.downcast_ref::<StreamError>().map_or(0, |e| e.status);
    if acc.is_empty() && reqwest::StatusCode::from_u16(status).is_ok_and(super::retry::status_is_retryable) {
        CallError::retryable(e.to_string())
    } else {
        CallError::fatal(e.to_string(), status)
    }
}

/// Assembles a streamed chat completion (SSE `data:` lines) into a single message.
#[derive(Default)]
pub struct StreamAccumulator {
    reported: String,
    have_input: bool,
    have_output: bool,
    final_counts: super::meter::FinalCounts,
    comparison: bool,
    stream_end: bool,
    uncertain_zero: bool,
    content: String,
    calls: Vec<ToolCall>,
    /// Gemini's signature for the call at each position.
    signatures: std::collections::BTreeMap<usize, String>,
    usage: Usage,
    saw_any: bool,
    /// The provider said the reply is finished (`[DONE]`, a finish reason, or a whole non-streamed message).
    done: bool,
    /// The model sent its thinking (which is not shown or kept).
    reasoned: bool,
    explicit_stop: bool,
}

impl StreamAccumulator {
    fn consistent_with_empty(&self, v: &Value) -> bool {
        if self.stream_end || self.have_output {
            return false;
        }
        let Some(choices) = v["choices"].as_array() else { return false };
        let usage = &v["usage"];
        if !usage.is_null() {
            if usage.get("output_tokens").is_some_and(|n| n.as_u64() != Some(0))
                || usage.get("input_tokens").is_some_and(|n| n != &usage["prompt_tokens"]) {
                return false;
            }
            let Some(input) = usage["prompt_tokens"].as_u64() else { return false };
            if usage["completion_tokens"].as_u64() != Some(0)
                || usage.get("total_tokens").is_some_and(|n| n.as_u64() != Some(input)) {
                return false;
            }
            let prompt = &usage["prompt_tokens_details"];
            let other = &usage["input_tokens_details"];
            if [prompt, other].iter().any(|d| !d.is_null() && !d.is_object()) {
                return false;
            }
            let mut remaining = input;
            for key in ["cached_tokens", "cache_write_tokens"] {
                let Some(count) = prompt.get(key).map_or(Some(0), Value::as_u64) else { return false };
                if other.get(key).is_some_and(|n| n.as_u64() != Some(count)) || count > remaining {
                    return false;
                }
                remaining -= count;
            }
            for key in ["completion_tokens_details", "output_tokens_details"] {
                let details = &usage[key];
                if !details.is_null() && !details.as_object().is_some_and(|d| d.values().all(|n| n.as_u64() == Some(0))) {
                    return false;
                }
            }
        }
        let [choice] = choices.as_slice() else {
            return choices.is_empty() && self.explicit_stop && !usage.is_null();
        };
        let reason = &choice["finish_reason"];
        if self.explicit_stop || (reason != "stop" && (!reason.is_null() || !usage.is_null())) {
            return false;
        }
        let part = match (choice.get("message"), choice.get("delta")) {
            (Some(part), None) | (None, Some(part)) => part,
            _ => return false,
        };
        part.as_object().is_some_and(|fields| fields.iter().all(|(key, value)| {
            match key.as_str() {
                "role" => value == "assistant",
                "content" => value.is_null() || value == "",
                "tool_calls" | "annotations" => value.is_null() || value.as_array().is_some_and(Vec::is_empty),
                _ => value.is_null(),
            }
        }))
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
            self.uncertain_zero |= self.stream_end;
            self.stream_end = true;
            self.done = true;
        }
        if data.is_empty() || data == "[DONE]" {
            return Ok(());
        }
        match serde_json::from_str::<Value>(data) {
            Ok(v) => self.feed_value(&v, on_delta),
            // Words between the parts, like "ping", are not part of the reply.
            Err(_) if !super::looks_damaged(data) => {
                self.uncertain_zero = true;
                Ok(())
            }
            Err(_) => bail!(super::DAMAGED),
        }
    }

    /// Take in one decoded event (or a whole non-streamed reply).
    pub fn feed_value(&mut self, v: &Value, on_delta: DeltaFn<'_>) -> Result<()> {
        if let Some(err) = v.get("error").filter(|e| !e.is_null()) {
            let text = err.get("message").and_then(|m| m.as_str()).map(|m| m.to_string()).unwrap_or_else(|| err.to_string());
            let code = err.get("code").and_then(|c| c.as_u64().or_else(|| c.as_str()?.parse().ok()));
            let kind = err.get("type").and_then(|t| t.as_str()).unwrap_or_default();
            let status = code.and_then(|c| u16::try_from(c).ok()).unwrap_or(match kind {
                "overloaded_error" => 529,
                "server_error" => 500,
                "rate_limit_error" | "rate_limit_exceeded" => 429,
                _ => 0,
            });
            return Err(StreamError { status, msg: format!("provider error: {}", crate::util::preview(&text, 400)) }.into());
        }
        if let Some(reported) = v.get("model").and_then(|m| m.as_str()).filter(|m| !m.trim().is_empty()) {
            let name = crate::spending::routes::identifier(reported);
            if !self.reported.is_empty() && self.reported != name {
                self.reported = "[unrecognized model]".into();
            } else {
                self.reported = name;
            }
        }
        let choice = v.get("choices").and_then(|c| c.get(0));
        let mut usage = v.get("usage").filter(|u| u.is_object());
        if self.comparison && !self.consistent_with_empty(v) {
            self.uncertain_zero = true;
        }
        let terminal = choice.is_some_and(|c| c["finish_reason"].is_string() || c["message"].is_object());
        let trailing_usage = choice.is_none() && (self.saw_any || self.explicit_stop);
        if choice.is_some() && !terminal {
            self.have_output = false;
        }
        if let Some(choice) = choice {
            self.explicit_stop = choice["finish_reason"].as_str().is_some_and(|reason| !reason.is_empty());
        }
        if self.comparison && (choice.is_some() || usage.is_some()) {
            self.usage = Usage::default();
            self.have_input = false;
            self.have_output = false;
            let trailer = (self.saw_any || self.explicit_stop) && v["choices"].as_array().is_some_and(Vec::is_empty);
            if !terminal && !trailer {
                usage = None;
            }
        }
        if let Some(u) = usage {
            if let Some(input) = u["prompt_tokens"].as_u64() {
                self.usage.prompt_tokens = input;
                self.have_input = true;
            }
            if let Some(output) = u["completion_tokens"].as_u64() {
                self.usage.completion_tokens = output;
                self.have_output = terminal || trailing_usage;
            }
            // Part of the prompt that was charged at the lower cache price.
            if self.comparison && self.have_input && self.have_output {
                self.final_counts.observe(self.usage.prompt_tokens, self.usage.completion_tokens)?;
            }
            let details = &u["prompt_tokens_details"];
            if let Some(read) = details["cached_tokens"].as_u64() {
                self.usage.cache_read_tokens = read;
            }
            if let Some(written) = details["cache_write_tokens"].as_u64() {
                self.usage.cache_creation_tokens = written;
            }
        }
        let Some(choice) = choice else { return Ok(()) };
        // Non-streaming shape (some servers ignore `stream`): choices[0].message
        if choice.get("finish_reason").map(|f| !f.is_null()).unwrap_or(false) || choice.get("message").is_some() {
            self.done = true;
        }
        if choice.get("finish_reason").and_then(|f| f.as_str()) == Some("length") {
            super::cut::mark();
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
                if let Some(signature) = tc.pointer("/extra_content/google/thought_signature").and_then(|s| s.as_str()).filter(|s| !s.is_empty()) {
                    self.signatures.insert(idx, signature.to_string());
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

    fn valid_cache(&self) -> bool {
        self.usage.cache_read_tokens.checked_add(self.usage.cache_creation_tokens).is_some_and(|total| total <= self.usage.prompt_tokens)
    }

    fn complete_usage(&self) -> bool {
        self.have_input && self.have_output && self.valid_cache()
    }

    pub fn finish(mut self, model: &str) -> ChatResponse {
        let complete = self.complete_usage();
        if !self.valid_cache() {
            self.usage.cache_read_tokens = 0;
            self.usage.cache_creation_tokens = 0;
        }
        // Ids first: a signature is kept by its call's id, and dropping a nameless call moves positions.
        for (i, c) in self.calls.iter_mut().enumerate() {
            if c.id.is_empty() {
                c.id = format!("call_{}_{}", i, uuid::Uuid::new_v4().simple());
            }
            if c.function.arguments.trim().is_empty() {
                c.function.arguments = "{}".into();
            }
        }
        let thinking = self.signatures.into_iter().filter_map(|(i, s)| self.calls.get(i).map(|c| super::ThinkingBlock::gemini(c.id.clone(), s))).collect();
        self.calls.retain(|c| !c.function.name.is_empty());
        let tokens = super::meter::ReportedTokens { input: self.have_input, output: self.have_output };
        super::meter::received(&self.reported, tokens, complete);
        ChatResponse {
            message: Message {
                role: "assistant".into(),
                content: if self.content.is_empty() { None } else { Some(self.content) },
                tool_calls: self.calls,
                tool_call_id: None,
                thinking,
                cache_prefix: None,
                images: vec![],
            },
            usage: self.usage,
            model: if self.reported.is_empty() { model.to_string() } else { self.reported },
        }
    }
}

#[async_trait]
impl Llm for HttpLlm {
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
        // Once any of the reply has been shown, starting again (or on another model) would put a second,
        // different answer after the first half of this one. Report the failure instead.
        let shown = std::sync::atomic::AtomicBool::new(false);
        let forward = |text: &str| {
            shown.store(true, std::sync::atomic::Ordering::Relaxed);
            on_delta(text);
        };
        for (index, model) in models.iter().enumerate() {
            let max_retries = super::standby::retries(self.max_retries);
            for attempt in 0..=max_retries {
                super::meter::starting(model, index != 0 || attempt != 0)?;
                let mut acc = StreamAccumulator {
                    comparison: self.use_for == super::retry::ModelUse::Comparison,
                    ..Default::default()
                };
                match self.chat_once(model, &req, &forward, &mut acc).await {
                    Ok(()) => return Ok(acc.finish(self.use_for.missing_identity(model))),
                    Err(e) => {
                        let terminal = self.use_for == super::retry::ModelUse::Standard && acc.explicit_stop;
                        super::meter::failed(terminal.then(|| acc.finish(model)))?;
                        last_err = format!("[{model}] {}", e.msg);
                        // Auth errors will fail identically on every model: stop immediately.
                        if e.status == 401 || e.status == 403 {
                            return Err(anyhow!("{last_err}\nCheck your API key (see `heron doctor`).{}", super::explain::found_key_line(&self.cfg)));
                        }
                        if shown.load(std::sync::atomic::Ordering::Relaxed) {
                            return Err(anyhow!("{last_err}"));
                        }
                        if !e.retryable {
                            break; // try the next fallback model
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

    async fn embed(&self, texts: &[String]) -> Result<Vec<Vec<f32>>> {
        crate::model_policy::check_client(self)?;
        if self.embedding_model.is_empty() {
            bail!("no embedding model configured");
        }
        let resp = self.post("/embeddings").await?.json(&json!({"model": self.embedding_model, "input": texts})).send().await?;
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

    fn billed_model(&self) -> Option<&str> {
        self.models.first().map(String::as_str).filter(|_| !crate::llm::endpoint_is_local(&self.base_url))
    }

    fn audit_identity(&self) -> (String, String) {
        let host = url::Url::parse(&self.base_url).ok().and_then(|u| u.host_str().map(str::to_string)).unwrap_or_default();
        (format!("http:{host}"), String::new())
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
            let mut stream = StreamAccumulator::default();
            for id in ids {
                stream.feed_value(&json!({"model":id,"choices":[{"delta":{"content":"ok"}}]}), &|_| {}).unwrap();
            }
            assert_eq!(stream.finish(fallback).model, expected);
        }
    }

    use super::*;
    use std::time::Duration;
    use crate::llm::ThinkingBlock;

    fn http_llm(base_url: &str) -> HttpLlm {
        let mut cfg = Config::default();
        cfg.llm.base_url = base_url.into();
        HttpLlm::from_config(&cfg).unwrap()
    }

    #[tokio::test]
    async fn deferred_client_stays_idle_without_a_remote_embedding_model() {
        let llm = http_llm("https://model.example.com/v1");
        assert!(!llm.client.initialized());
        assert!(llm.embed(&["offline".into()]).await.is_err());
        assert!(!llm.client.initialized());
    }

    #[tokio::test]
    async fn normal_paid_transport_does_not_forward_a_request_after_a_redirect() -> Result<()> {
        use axum::{http::StatusCode, response::Redirect, routing::{any, post}, Router};
        use std::sync::{Arc, atomic::{AtomicUsize, Ordering}};

        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await?;
        let endpoint = format!("http://{}", listener.local_addr()?);
        let forwarded = Arc::new(AtomicUsize::new(0));
        let calls = forwarded.clone();
        let router = Router::new()
            .route("/temporary", post(|| async { Redirect::temporary("/other") }))
            .route("/permanent", post(|| async { Redirect::permanent("/other") }))
            .route("/other", any(move || async move {
                calls.fetch_add(1, Ordering::SeqCst);
                StatusCode::OK
            }));
        let serving = tokio::spawn(async move { axum::serve(listener, router).await });
        let model = http_llm("https://models.invalid/v1");
        let client = model.client.get().await?;
        for (path, status) in [("temporary", StatusCode::TEMPORARY_REDIRECT), ("permanent", StatusCode::PERMANENT_REDIRECT)] {
            let response = client.post(format!("{endpoint}/{path}")).body("synthetic input").send().await?;
            assert_eq!(response.status(), status);
        }
        assert_eq!(forwarded.load(Ordering::SeqCst), 0);
        serving.abort();
        Ok(())
    }

    #[tokio::test]
    async fn an_overload_reported_inside_the_stream_is_tried_again() -> Result<()> {
        use axum::{routing::post, Router};
        use std::sync::{Arc, atomic::{AtomicUsize, Ordering}};

        for (error, tries) in [
            (r#"{"message":"overloaded","code":503}"#, 2),
            (r#"{"message":"slow down","code":"429"}"#, 2),
            (r#"{"message":"overloaded","type":"overloaded_error"}"#, 2),
            (r#"{"message":"bad request","code":400}"#, 1),
        ] {
            let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await?;
            let mut cfg = Config::default();
            cfg.llm.base_url = format!("http://{}", listener.local_addr()?);
            cfg.llm.model = "fixture".into();
            cfg.llm.max_retries = 1;
            cfg.llm.fallback_models.clear();
            let calls = Arc::new(AtomicUsize::new(0));
            let seen = calls.clone();
            let router = Router::new().route("/chat/completions", post(move || async move {
                let answer = if seen.fetch_add(1, Ordering::SeqCst) == 0 {
                    format!("data: {{\"error\":{error}}}\n\n")
                } else {
                    "data: {\"choices\":[{\"delta\":{\"content\":\"fine\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n".to_string()
                };
                ([("content-type", "text/event-stream")], answer)
            }));
            let serving = tokio::spawn(async move { axum::serve(listener, router).await });
            let model = HttpLlm::from_config(&cfg)?;
            assert!(model.api_key.set(None).is_ok());
            let request = ChatRequest { messages: vec![Message::user("hi")], ..Default::default() };
            let reply = model.chat(request, &|_| {}).await;
            assert_eq!((calls.load(Ordering::SeqCst), reply.is_ok()), (tries, tries == 2), "{error}");
            serving.abort();
        }
        Ok(())
    }

    #[tokio::test]
    async fn first_and_next_reply_from_a_local_model() -> Result<()> {
        use axum::{routing::post, Json, Router};
        use std::time::Instant;

        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await?;
        let mut cfg = Config::default();
        cfg.llm.base_url = format!("http://{}", listener.local_addr()?);
        cfg.llm.model = "fixture".into();
        cfg.llm.max_retries = 0;
        cfg.llm.fallback_models.clear();
        let router = Router::new().route("/chat/completions", post(|Json(body): Json<Value>| async move {
            assert_eq!(body["model"], "fixture");
            let answer = body["messages"][0]["content"].as_str().unwrap();
            Json(json!({"choices":[{"message":{"role":"assistant","content":answer},"finish_reason":"stop"}]}))
        }));
        let serving = tokio::spawn(async move { axum::serve(listener, router).await });
        let start = Instant::now();
        let model = HttpLlm::from_config(&cfg)?;
        assert!(model.api_key.set(None).is_ok());
        let setup = start.elapsed();
        let mut latencies = [Duration::ZERO; 2];
        for (text, latency) in ["first", "second"].into_iter().zip(&mut latencies) {
            let request = ChatRequest { messages: vec![Message::user(text)], ..Default::default() };
            let request_start = Instant::now();
            let response = model.chat(request, &|_| {}).await?;
            *latency = request_start.elapsed();
            assert_eq!(response.message.text(), text);
        }
        serving.abort();
        println!("MODEL_REPLY setup_us={} first_us={} next_us={}",
                 setup.as_micros(), latencies[0].as_micros(), latencies[1].as_micros());
        Ok(())
    }

    #[test]
    fn pictures_and_recordings_go_as_their_own_parts() {
        let part = |mime: &str| crate::llm::ImagePart { mime: mime.into(), data: vec![1, 2, 3] };
        let message = Message { images: vec![part("image/png"), part("audio/wav")], ..Message::user("hi") };
        let sent = HttpLlm::wire_messages(&[message], true);
        assert_eq!(sent[0]["content"], json!([
            {"type": "text", "text": "hi"},
            {"type": "image_url", "image_url": {"url": "data:image/png;base64,AQID"}},
            {"type": "input_audio", "input_audio": {"data": "AQID", "format": "wav"}},
        ]));
    }

    #[test]
    fn a_gemini_signature_goes_back_with_its_call_and_only_to_google() {
        let mut acc = StreamAccumulator::default();
        let reply = json!({"choices": [{"finish_reason": "tool_calls", "delta": {"tool_calls": [
            {"index": 0, "id": "a", "function": {"name": "read_file", "arguments": "{}"}, "extra_content": {"google": {"thought_signature": "SIG"}}},
            {"index": 1, "id": "b", "function": {"name": "list_dir", "arguments": "{}"}}]}}]});
        acc.feed_value(&reply, &|_| {}).unwrap();
        let message = acc.finish("gemini-4-carbon").message;
        let google = HttpLlm::wire_messages(std::slice::from_ref(&message), true);
        assert_eq!(google[0]["tool_calls"][0]["extra_content"]["google"]["thought_signature"], "SIG");
        assert!(google[0]["tool_calls"][1].get("extra_content").is_none());
        assert!(google[0].get("thinking").is_none());
        assert!(!HttpLlm::wire_messages(std::slice::from_ref(&message), false)[0].to_string().contains("SIG"));
        // Another model's call has no signature: Google's documented stand-in, on the first call only.
        let foreign = Message { thinking: vec![], ..message };
        let sent = HttpLlm::wire_messages(&[foreign], true);
        assert_eq!(sent[0]["tool_calls"][0]["extra_content"]["google"]["thought_signature"], UNSIGNED_CALL);
        assert!(sent[0]["tool_calls"][1].get("extra_content").is_none());
        assert!(host_is_gemini("https://generativelanguage.googleapis.com/v1beta/openai") && !host_is_gemini("https://generativelanguage.googleapis.com.evil.example/v1"));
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
    fn a_part_that_cannot_be_read_ends_the_reply() {
        let mut acc = StreamAccumulator::default();
        for line in [r#"data: {"choices":[{"delta":{"content":"do "}}]}"#, "data: ping", "data: OPENROUTER PROCESSING"] {
            acc.feed_line(line, &|_| {}).unwrap();
        }
        for damaged in [r#"data: {"choices":[{"delta":{"content":"not "#, r#"data: :[{"delta":{"content":"not "}}]}"#] {
            assert!(acc.feed_line(damaged, &|_| {}).unwrap_err().to_string().contains("could not be read"));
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
        assert_eq!(r.usage, Usage { prompt_tokens: 7, completion_tokens: 3, ..Default::default() });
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
    fn cached_reads_and_writes_are_subsets_of_prompt_usage_even_across_repeated_chunks() {
        let mut acc = StreamAccumulator::default();
        let data = json!({"usage": {"prompt_tokens": 800, "completion_tokens": 100,
            "prompt_tokens_details": {"cached_tokens": 300, "cache_write_tokens": 400}}});
        acc.feed_value(&data, &|_| {}).unwrap();
        acc.feed_value(&data, &|_| {}).unwrap();
        let usage = acc.finish("m").usage;
        assert_eq!(usage, Usage { prompt_tokens: 800, completion_tokens: 100, cache_read_tokens: 300, cache_creation_tokens: 400 });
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
    fn the_http_client_is_built_without_reading_the_api_key() {
        let dir = tempfile::tempdir().unwrap();
        let cfg = Config { home: dir.path().join("home"), ..Default::default() };
        cfg.ensure_home().unwrap();
        cfg.store_api_key("sk-test").unwrap();
        crate::config::FORBID_SECRET_READS.set(true);
        let built = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| HttpLlm::from_config(&cfg)));
        crate::config::FORBID_SECRET_READS.set(false);
        let llm = built.expect("building the HTTP client read the API key").unwrap();
        assert_eq!(llm.key(), Some("sk-test"));
    }

    #[test]
    fn thinking_blocks_are_not_sent_to_an_openai_compatible_server() {
        let mut message = Message::assistant("ready");
        message.thinking.push(ThinkingBlock::thinking("hidden chain of thought", "sig-hide"));
        let req = ChatRequest { messages: vec![message], ..Default::default() };
        let body = http_llm("https://api.openai.com/v1").chat_body("gpt-5.5", &req);
        let raw = body.to_string();
        assert!(!raw.contains("hidden chain of thought"), "{body}");
        assert!(!raw.contains("sig-hide"), "{body}");
        assert_eq!(body["messages"][0]["content"], "ready");
        assert!(body["messages"][0].get("thinking").is_none(), "{body}");
    }

    #[test]
    fn image_part_encodes_as_data_url() {
        let llm = http_llm("https://api.openai.com/v1");
        let frame = crate::llm::ImagePart { mime: "image/jpeg".into(), data: vec![0xff, 0xd8, 0xff, 0xe0] };
        let message = crate::link::look::frame_message("openrouter", frame.clone());
        let req = ChatRequest { messages: vec![Message::user("look"), message.clone()], ..Default::default() };
        let body = llm.chat_body("m", &req);
        assert_eq!(body["messages"][0]["content"], "look", "a message without images stays a string");
        let parts = body["messages"][1]["content"].as_array().expect("a content array");
        assert_eq!(parts[0]["type"], "text");
        assert!(parts[0]["text"].as_str().unwrap().contains("[camera frame sent to openrouter]"));
        assert_eq!(parts[1], json!({"type": "image_url", "image_url": {"url": "data:image/jpeg;base64,/9j/4A=="}}));
        assert_eq!(frame.data_url(), "data:image/jpeg;base64,/9j/4A==");
        // Stored, the message keeps only its text: the frame is never serialized.
        let stored = serde_json::to_string(&message).unwrap();
        assert!(!stored.contains("/9j/") && !stored.contains("images"), "{stored}");
        let back: Message = serde_json::from_str(&stored).unwrap();
        assert!(back.images.is_empty());
        assert_eq!(format!("{frame:?}"), "ImagePart(image/jpeg, 4 bytes)");
    }
}

#[cfg(test)]
#[path = "../bug_props/llm.rs"]
mod bug_properties;

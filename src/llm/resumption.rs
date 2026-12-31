use super::{ChatRequest, ChatResponse, Message, Usage};
use crate::config::Config;
use anyhow::{anyhow, ensure, Result};
use serde_json::{json, Value};
use std::time::{Duration, Instant};

const BETA: &str = "resumption-2026-10-08";
const LIMIT: usize = 8 * 1024 * 1024;

pub(crate) struct Request {
    body: Value,
    pub(crate) model: String,
    key_id: String,
    pub(crate) text: String,
    partial: String,
    pub(crate) next_input: u64,
    pub(crate) output_limit: u64,
    pub(crate) expires: i64,
    issued: Instant,
}

pub(crate) fn eligible(cfg: &Config) -> bool {
    cfg.llm.account.is_empty() && super::uses_anthropic(cfg)
        && super::anthropic::messages_endpoint(&cfg.llm.base_url) == "https://api.anthropic.com/v1/messages"
        && matches!(cfg.llm.model.as_str(),
            "claude-opus-5-6" | "claude-sonnet-5-6" | "claude-opus-5-5" | "claude-sonnet-5-5" |
            "claude-haiku-5-5" | "claude-opus-5" | "claude-opus-4-8" | "claude-fable-5-2")
}

pub(crate) fn plain(message: &Message) -> bool {
    matches!(message.role.as_str(), "user" | "assistant") && message.thinking.is_empty() && !message.text().is_empty()
        && message.images.is_empty() && message.tool_calls.is_empty() && message.tool_call_id.is_none()
}

fn invalid() -> anyhow::Error {
    anyhow!("Claude did not return a matching text answer. No tool ran. Heron will not retry this request.")
}

pub(crate) fn usage(response: &Value) -> Result<Usage> {
    let usage = &response["usage"];
    let read = |field: &str, optional: bool| match usage.get(field) {
        None | Some(Value::Null) if optional => Ok(0),
        Some(value) => value.as_u64().filter(|n| *n <= 10_000_000).ok_or_else(invalid),
        None => Err(invalid()),
    };
    let cache_creation_tokens = read("cache_creation_input_tokens", true)?;
    let cache_read_tokens = read("cache_read_input_tokens", true)?;
    let prompt_tokens = read("input_tokens", false)? + cache_read_tokens + cache_creation_tokens;
    let completion_tokens = read("output_tokens", false)?;
    if prompt_tokens == 0 || completion_tokens == 0 {
        return Err(invalid());
    }
    Ok(Usage { prompt_tokens, completion_tokens, cache_creation_tokens, cache_read_tokens })
}

impl Request {
    pub(crate) fn new(cfg: &Config, req: &ChatRequest, key: &str) -> Result<Self> {
        ensure!(eligible(cfg) && req.model.as_ref().is_none_or(|m| m == &cfg.llm.model) && req.tools.is_empty()
            && req.messages.iter().all(plain) && req.messages.last().is_some_and(|m| m.role == "user"),
            "Continue requires a text-only conversation on the selected Claude API model.");
        let model = cfg.llm.model.clone();
        let max = req.max_tokens.unwrap_or(cfg.llm.max_tokens).min(4096);
        let mut body = super::anthropic::request_json(&model, req, max, !cfg.llm.thinking.eq_ignore_ascii_case("off"));
        for message in body["messages"].as_array_mut().ok_or_else(invalid)? {
            for block in message["content"].as_array_mut().ok_or_else(invalid)? {
                block.as_object_mut().ok_or_else(invalid)?.remove("cache_control");
            }
        }
        body["stream"] = json!(false);
        body["resumption"] = json!({"type":"enabled"});
        let output_limit = body["max_tokens"].as_u64().ok_or_else(invalid)?;
        let next_input = serde_json::to_vec(&body)?.len() as u64 + 256;
        Ok(Self {
            body, model, output_limit, key_id: crate::util::sha256_hex(key.as_bytes()), next_input,
            text: String::new(), partial: String::new(), expires: crate::util::now_ts() + 300, issued: Instant::now(),
        })
    }

    pub(crate) fn valid_at(&self, key: &str, now: i64) -> bool {
        now < self.expires && self.issued.elapsed() < Duration::from_secs(86400)
            && self.key_id == crate::util::sha256_hex(key.as_bytes())
    }

    pub(crate) fn prepare(&self, client: &reqwest::Client, key: &str) -> Result<reqwest::Request> {
        let bytes = serde_json::to_vec(&self.body)?;
        ensure!(bytes.len() <= LIMIT, "That answer is too large to continue safely.");
        client.post("https://api.anthropic.com/v1/messages")
            .header("anthropic-version", "2026-10-21").header("anthropic-beta", BETA)
            .header("x-api-key", key).header("content-type", "application/json")
            .body(bytes).build().map_err(|_| anyhow!("Check the Claude account. No request was sent."))
    }

    pub(crate) fn finish(mut self, raw: &Value) -> Result<(ChatResponse, Option<Box<Self>>)> {
        let usage = usage(raw)?;
        let reason = raw["stop_reason"].as_str().ok_or_else(invalid)?;
        if raw["type"] != "message" || raw["role"] != "assistant" || raw["model"] != self.model
            || !raw["container"].is_null() || !matches!(reason, "max_tokens" | "pause_turn" | "server_timeout" | "end_turn") {
            return Err(invalid());
        }
        let blocks = raw["content"].as_array().ok_or_else(invalid)?;
        let mut replay = String::new();
        for block in blocks {
            match block["type"].as_str() {
                Some("text") => replay.push_str(block["text"].as_str().ok_or_else(invalid)?),
                Some("thinking") if block["signature"].is_string() && block["thinking"].is_string() => {}
                Some("redacted_thinking") if block["data"].is_string() => {}
                _ => return Err(invalid()),
            }
        }
        let partial = match raw.get("incomplete_content") {
            None | Some(Value::Null) => "",
            Some(Value::Array(parts)) if parts.is_empty() => "",
            Some(Value::Array(parts)) if parts.len() == 1 && parts[0]["type"] == "incomplete_text" && reason != "end_turn" => {
                parts[0]["text"].as_str().ok_or_else(invalid)?
            }
            _ => return Err(invalid()),
        };
        replay.push_str(partial);
        let fresh = replay.strip_prefix(&self.partial).ok_or_else(invalid)?;
        if fresh.is_empty() || self.text.len() + fresh.len() > LIMIT {
            return Err(invalid());
        }
        self.text.push_str(fresh);
        let reply = ChatResponse { message: Message::assistant(self.text.clone()), model: self.model.clone(), usage };
        let details = &raw["stop_details"];
        let available = &details["resumption"];
        let token = available["token"].as_str().filter(|s| !s.is_empty());
        let Some(token) = token.filter(|_| reason != "end_turn" && details["type"] == reason && available["type"] == "available") else {
            return Ok((reply, None));
        };
        if !blocks.is_empty() {
            let messages = self.body["messages"].as_array_mut().ok_or_else(invalid)?;
            if !messages.last().is_some_and(|m| m["role"] == "assistant") {
                messages.push(json!({"role":"assistant","content":[]}));
            }
            messages.last_mut().ok_or_else(invalid)?["content"].as_array_mut().ok_or_else(invalid)?.extend(blocks.iter().cloned());
        }
        self.body["resumption"]["token"] = json!(token);
        self.partial = partial.to_string();
        self.next_input = reply.usage.prompt_tokens + reply.usage.completion_tokens + 256;
        self.expires = crate::util::now_ts() + 86400;
        self.issued = Instant::now();
        Ok((reply, Some(Box::new(self))))
    }
}

/// The request never reached the provider, or the provider turned it down before doing any work.
#[derive(Debug)]
pub(crate) struct NotCharged(String);

impl std::fmt::Display for NotCharged {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.0)
    }
}

impl std::error::Error for NotCharged {}

/// Send a paid request once. A refusal that is certain to cost nothing comes back as [`NotCharged`].
pub(crate) async fn send_once(client: &reqwest::Client, request: reqwest::Request, provider: &str, unknown: &str) -> Result<reqwest::Response> {
    let reply = match client.execute(request).await {
        Ok(reply) => reply,
        Err(e) if e.is_connect() || e.is_builder() => {
            return Err(NotCharged(format!("{provider} could not be reached. Nothing was sent or charged.")).into());
        }
        Err(_) => return Err(anyhow!("{unknown}")),
    };
    match reply.status().as_u16() {
        200..=299 => Ok(reply),
        code @ (400..=405 | 413 | 415 | 422 | 429) => {
            Err(NotCharged(format!("{provider} declined the request ({code}). Nothing was charged.")).into())
        }
        _ => Err(anyhow!("{unknown}")),
    }
}

pub(crate) async fn send(client: &reqwest::Client, request: reqwest::Request) -> Result<Value> {
    const UNKNOWN: &str = "The Claude request could not be confirmed. Charges may apply. Heron will not retry.";
    let failed = || anyhow!(UNKNOWN);
    let mut reply = send_once(client, request, "Claude", UNKNOWN).await?;
    let mut data = vec![];
    while let Some(chunk) = reply.chunk().await.map_err(|_| failed())? {
        ensure!(data.len() + chunk.len() <= LIMIT, "Claude returned an oversized reply.");
        data.extend_from_slice(&chunk);
    }
    serde_json::from_slice(&data).map_err(|_| failed())
}

#[cfg(test)]
mod tests;

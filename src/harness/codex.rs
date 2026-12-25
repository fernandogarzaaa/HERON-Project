//! Codex, through `codex app-server`: JSON-RPC messages on stdin and stdout. The thread is one with
//! `isolatedDynamicTools`, which has only the tools the caller gives it (Codex 0.179 and later).

use super::{Act, Ask, Message, Opening, Usage, Wire};
use serde_json::{json, Value};
use std::collections::HashMap;

const INTRO: &str = "You are Codex, working inside Heron on the user's computer. Heron runs your tools for you and asks the user where that is needed. Work on the user's request until it is done: look before you change something, make the change, and check the result with a tool before you say it works. When a tool is refused, do not work around it. Your own working directory is an empty folder that has nothing to do with the user's work; Heron's tools work in the user's folder.";

const INITIALIZE: u64 = 1;
const THREAD: u64 = 2;
const TURN: u64 = 3;
const STEER: u64 = 4;

pub(super) fn args() -> Vec<String> {
    vec!["app-server".into()]
}

pub(super) struct Codex {
    thread: Value,
    input: Vec<Value>,
    thread_id: String,
    turn_id: String,
    /// The message being written, to keep two apart.
    message: String,
    /// Something was said in this step.
    spoke: bool,
    counted: Usage,
    open: HashMap<String, Value>,
}

impl Codex {
    pub(super) fn new(opening: Opening) -> Self {
        let tools: Vec<Value> = opening.tools.iter().map(|t| json!({"type": "function", "name": t.name, "description": t.description, "inputSchema": t.schema})).collect();
        let mut thread = json!({
            "ephemeral": true, "isolatedDynamicTools": true, "environments": [], "approvalPolicy": "never", "sandbox": "read-only", "cwd": opening.folder,
            "baseInstructions": INTRO, "developerInstructions": opening.instructions, "dynamicTools": tools,
        });
        if let Some(model) = &opening.model {
            thread["model"] = json!(model);
        }
        let mut input = vec![text(&opening.prompt)];
        input.extend(opening.images.iter().map(|i| picture(i)));
        Codex { thread, input, thread_id: String::new(), turn_id: String::new(), message: String::new(), spoke: false, counted: Usage::default(), open: HashMap::new() }
    }

    fn says(&mut self, message: &str, words: &str) -> Act {
        let gap = if self.spoke && self.message != message { "\n\n" } else { "" };
        self.message = message.into();
        self.spoke = true;
        Act::Text(format!("{gap}{words}"))
    }
}

fn text(text: &str) -> Value {
    json!({"type": "text", "text": text})
}

fn picture(i: &crate::llm::ImagePart) -> Value {
    json!({"type": "image", "url": i.data_url()})
}

impl Wire for Codex {
    fn open(&mut self) -> Vec<Value> {
        vec![json!({"id": INITIALIZE, "method": "initialize", "params": {"clientInfo": {"name": "heron", "title": "Heron", "version": env!("CARGO_PKG_VERSION")}, "capabilities": {"experimentalApi": true}}})]
    }

    fn line(&mut self, v: &Value) -> Vec<Act> {
        let p = &v["params"];
        let Some(method) = v["method"].as_str() else {
            if let Some(why) = v.get("error") {
                return vec![Act::Failed(why["message"].as_str().unwrap_or("it did not start").into())];
            }
            let r = &v["result"];
            return match v["id"].as_u64() {
                Some(INITIALIZE) => vec![Act::Send(json!({"method": "initialized"})), Act::Send(json!({"id": THREAD, "method": "thread/start", "params": self.thread.take()}))],
                // An older Codex ignores the word it does not know, and would bring its own tools.
                Some(THREAD) if r["isolatedDynamicTools"] != true => vec![Act::Failed("this version of Codex can't work with Heron's tools alone. Update Codex to 0.179 or later".into())],
                Some(THREAD) => {
                    self.thread_id = r["thread"]["id"].as_str().unwrap_or("").into();
                    let input = std::mem::take(&mut self.input);
                    vec![Act::Send(json!({"id": TURN, "method": "turn/start", "params": {"threadId": self.thread_id, "input": input}}))]
                }
                Some(TURN) => {
                    self.turn_id = r["turn"]["id"].as_str().unwrap_or("").into();
                    vec![]
                }
                _ => vec![],
            };
        };
        match method {
            "item/tool/call" => {
                let id = p["callId"].as_str().unwrap_or("").to_string();
                self.open.insert(id.clone(), v["id"].clone());
                vec![Act::Ask(Ask { id, name: p["tool"].as_str().unwrap_or("").into(), arguments: p["arguments"].clone() })]
            }
            // Any other request is for something of its own: a command, a file, a permission.
            _ if v.get("id").is_some() => vec![Act::Send(json!({"id": v["id"], "error": {"code": -32601, "message": "Only Heron's tools may be used."}}))],
            // Words, thoughts and Heron's own tools. Anything else, also a kind that is new, is not Heron's.
            "item/started" | "item/completed" if !matches!(p["item"]["type"].as_str(), Some("userMessage" | "agentMessage" | "reasoning" | "plan" | "dynamicToolCall" | "functionCallOutput" | "contextCompaction")) => vec![Act::Failed("it used a tool that is not Heron's, so Heron stopped it".into())],
            "item/agentMessage/delta" => vec![self.says(p["itemId"].as_str().unwrap_or(""), p["delta"].as_str().unwrap_or(""))],
            // A message that did not come in pieces.
            "item/completed" if p["item"]["type"] == "agentMessage" && p["item"]["id"] != self.message => vec![self.says(p["item"]["id"].as_str().unwrap_or(""), p["item"]["text"].as_str().unwrap_or(""))],
            "thread/tokenUsage/updated" => {
                let n = |k: &str| p["tokenUsage"]["total"][k].as_u64().unwrap_or(0);
                let now = Usage { prompt_tokens: n("inputTokens"), completion_tokens: n("outputTokens"), cache_creation_tokens: n("cacheWriteInputTokens"), cache_read_tokens: n("cachedInputTokens") };
                let was = std::mem::replace(&mut self.counted, now.clone());
                vec![Act::Usage(Usage {
                    prompt_tokens: now.prompt_tokens.saturating_sub(was.prompt_tokens),
                    completion_tokens: now.completion_tokens.saturating_sub(was.completion_tokens),
                    cache_creation_tokens: now.cache_creation_tokens.saturating_sub(was.cache_creation_tokens),
                    cache_read_tokens: now.cache_read_tokens.saturating_sub(was.cache_read_tokens),
                })]
            }
            "turn/completed" if p["turn"]["status"] == "completed" => vec![Act::Done],
            "turn/completed" => {
                let e = &p["turn"]["error"];
                vec![Act::Failed(e["message"].as_str().unwrap_or("it stopped before it was finished").into())]
            }
            _ => vec![],
        }
    }

    fn carry_on(&mut self, results: Vec<(String, String)>, said: &[&Message]) -> Vec<Value> {
        self.spoke = false;
        let mut lines = vec![];
        if !said.is_empty() {
            let input: Vec<Value> = said.iter().flat_map(|m| std::iter::once(text(m.text())).chain(m.images.iter().map(picture))).collect();
            lines.push(json!({"id": STEER, "method": "turn/steer", "params": {"threadId": self.thread_id, "expectedTurnId": self.turn_id, "input": input}}));
        }
        for (call, result) in results {
            if let Some(id) = self.open.remove(&call) {
                lines.push(json!({"id": id, "result": {"contentItems": [{"type": "inputText", "text": result}], "success": true}}));
            }
        }
        lines
    }

    fn mid_reply(&self) -> bool {
        false
    }
}

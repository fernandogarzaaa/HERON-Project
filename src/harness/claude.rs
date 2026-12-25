//! Claude Code, run the way Anthropic's Agent SDK runs it: `claude -p` with JSON messages on stdin and
//! stdout, and the tools of a server that lives in the calling program (`"type": "sdk"`), which it
//! reaches through `control_request` messages on the same pipe. No port is opened and no file is shared.

use super::{Act, Ask, Message, Opening, Usage, Wire};
use anyhow::Result;
use serde_json::{json, Value};
use std::collections::{HashMap, HashSet};
use std::path::Path;

const SERVER: &str = "heron";
const PREFIX: &str = "mcp__heron__";

/// Beside what every run of the CLI gets. A call may wait for hours for the owner's yes, and Heron has
/// its own limit for how long each tool may take and how much it may return.
pub(super) const ENV: &[(&str, &str)] = &[
    ("CLAUDE_CODE_DISABLE_BACKGROUND_TASKS", "1"),
    ("CLAUDE_CODE_MCP_AUTO_BACKGROUND_MS", "0"),
    ("MCP_TOOL_TIMEOUT", "86400000"),
    ("MAX_MCP_OUTPUT_TOKENS", "250000"),
    ("CLAUDE_CODE_MAX_MCP_DESCRIPTION_LENGTH", "16384"),
    ("ENABLE_TOOL_SEARCH", "false"),
    ("CLAUDE_CODE_DISABLE_ARTIFACT", "1"),
    ("CLAUDE_CODE_DISABLE_AUTO_MEMORY", "1"),
];

const NOTE: &str = "You work inside Heron, on the user's computer. All your tools are Heron's, so their names start with mcp__heron__: where these instructions name a tool such as read_file, call mcp__heron__read_file. Your own working directory is an empty folder that has nothing to do with the user's work; Heron's tools work in the user's folder.";

pub(super) fn args(opening: &Opening, dir: &Path) -> Result<Vec<String>> {
    // In a file: a command line can be read by every program on the computer, and has a size limit.
    let file = dir.join("instructions.md");
    std::fs::write(&file, format!("{NOTE}\n\n{}", opening.instructions))?;
    let server = json!({"mcpServers": {SERVER: {"type": "sdk", "name": SERVER}}}).to_string();
    let file = file.to_string_lossy().into_owned();
    let allowed = format!("{PREFIX}*");
    let mut args: Vec<String> = [
        "-p",
        "--input-format",
        "stream-json",
        "--output-format",
        "stream-json",
        "--verbose",
        "--include-partial-messages",
        "--tools",
        "",
        "--strict-mcp-config",
        "--mcp-config",
        &server,
        "--allowedTools",
        &allowed,
        "--permission-mode",
        "dontAsk",
        "--setting-sources",
        "",
        "--disable-slash-commands",
        "--no-session-persistence",
        "--append-system-prompt-file",
        &file,
    ]
    .map(String::from)
    .to_vec();
    let model = opening.model.as_deref().unwrap_or("sonnet");
    args.extend(["--model".into(), crate::cli_llm::claude_native_model(model)]);
    Ok(args)
}

pub(super) struct Claude {
    /// It has said which tools it has, and they are Heron's.
    checked: bool,
    tools: Value,
    first: Option<Value>,
    /// The reply being written: its tool calls by place, and what their arguments are so far.
    writing: Option<HashMap<u64, (String, String, String)>>,
    order: Vec<u64>,
    /// Replies that came in pieces, so their complete copy is not taken for new text.
    streamed: HashSet<String>,
    /// Calls handed out already.
    seen: HashSet<String>,
    results: HashMap<String, String>,
    /// Requests for a result that is not there yet: the call, and where the answer goes.
    open: HashMap<String, (Value, Value)>,
}

impl Claude {
    pub(super) fn new(opening: Opening) -> Self {
        let tools = opening.tools.iter().map(|t| json!({"name": t.name, "description": t.description, "inputSchema": t.schema})).collect();
        let mut content = vec![json!({"type": "text", "text": opening.prompt})];
        content.extend(opening.images.iter().map(|i| picture(i)));
        Claude { checked: false, tools, first: Some(user(content)), writing: None, order: vec![], streamed: HashSet::new(), seen: HashSet::new(), results: HashMap::new(), open: HashMap::new() }
    }

    fn ask(&mut self, id: &str, name: &str, arguments: Value) -> Option<Act> {
        self.seen.insert(id.to_string()).then(|| Act::Ask(Ask { id: id.into(), name: name.into(), arguments }))
    }

    /// One piece of a reply as it is written.
    fn piece(&mut self, e: &Value) -> Vec<Act> {
        match e["type"].as_str().unwrap_or("") {
            "message_start" => {
                self.writing = Some(HashMap::new());
                self.order.clear();
                self.streamed.extend(e["message"]["id"].as_str().map(str::to_string));
                let u = &e["message"]["usage"];
                let n = |k: &str| u[k].as_u64().unwrap_or(0);
                let (read, made) = (n("cache_read_input_tokens"), n("cache_creation_input_tokens"));
                vec![Act::Usage(Usage { prompt_tokens: n("input_tokens") + read + made, completion_tokens: 0, cache_creation_tokens: made, cache_read_tokens: read })]
            }
            "content_block_start" if e["content_block"]["type"] == "tool_use" => {
                let (Some(at), Some(writing)) = (e["index"].as_u64(), &mut self.writing) else { return vec![] };
                let word = |k: &str| e["content_block"][k].as_str().unwrap_or("").to_string();
                writing.insert(at, (word("id"), word("name"), String::new()));
                self.order.push(at);
                vec![]
            }
            "content_block_delta" => {
                if let Some(text) = e["delta"]["text"].as_str() {
                    return vec![Act::Text(text.into())];
                }
                if let (Some(more), Some(call)) = (e["delta"]["partial_json"].as_str(), e["index"].as_u64().and_then(|at| self.writing.as_mut()?.get_mut(&at))) {
                    call.2.push_str(more);
                }
                vec![]
            }
            "message_delta" => {
                let mut acts = vec![Act::Usage(Usage { completion_tokens: e["usage"]["output_tokens"].as_u64().unwrap_or(0), ..Default::default() })];
                let calls = self.writing.take().unwrap_or_default();
                // A reply cut short may hold half a call, which Claude Code does not make either.
                if e["delta"]["stop_reason"] == "tool_use" {
                    for at in std::mem::take(&mut self.order) {
                        let Some((id, name, args)) = calls.get(&at) else { continue };
                        let Some(name) = name.strip_prefix(PREFIX) else { continue };
                        let args = if args.trim().is_empty() { json!({}) } else { serde_json::from_str(args).unwrap_or(Value::Null) };
                        acts.extend(self.ask(id, name, args));
                    }
                    acts.push(Act::Asked);
                }
                acts
            }
            _ => vec![],
        }
    }

    /// A request to Heron's tool server.
    fn serve(&mut self, v: &Value) -> Vec<Act> {
        let (request, asked) = (&v["request_id"], &v["request"]);
        let refuse = |why: &str| vec![Act::Send(json!({"type": "control_response", "response": {"subtype": "error", "request_id": request, "error": why}}))];
        if asked["subtype"] != "mcp_message" || asked["server_name"] != SERVER {
            return refuse("Heron does not answer this.");
        }
        let (m, id) = (&asked["message"], &asked["message"]["id"]);
        let result = match m["method"].as_str().unwrap_or("") {
            "initialize" => json!({"protocolVersion": m["params"]["protocolVersion"], "capabilities": {"tools": {}}, "serverInfo": {"name": SERVER, "version": env!("CARGO_PKG_VERSION")}}),
            "tools/list" => json!({"tools": self.tools}),
            "tools/call" => {
                let p = &m["params"];
                let Some(call) = p["_meta"]["claudecode/toolUseId"].as_str() else { return refuse("The call has no id.") };
                if let Some(result) = self.results.get(call) {
                    return vec![reply(request, id, output(result))];
                }
                self.open.insert(call.into(), (request.clone(), id.clone()));
                return self.ask(call, p["name"].as_str().unwrap_or(""), p["arguments"].clone()).into_iter().collect();
            }
            _ => json!({}),
        };
        vec![reply(request, id, result)]
    }
}

fn output(text: &str) -> Value {
    json!({"content": [{"type": "text", "text": text}]})
}

fn reply(request: &Value, id: &Value, result: Value) -> Act {
    Act::Send(json!({"type": "control_response", "response": {"subtype": "success", "request_id": request, "response": {"mcp_response": {"jsonrpc": "2.0", "id": id, "result": result}}}}))
}

fn picture(i: &crate::llm::ImagePart) -> Value {
    json!({"type": "image", "source": {"type": "base64", "media_type": i.mime, "data": i.base64()}})
}

fn user(content: Vec<Value>) -> Value {
    json!({"type": "user", "message": {"role": "user", "content": content}, "parent_tool_use_id": null, "session_id": ""})
}

impl Wire for Claude {
    fn open(&mut self) -> Vec<Value> {
        let hello = json!({"type": "control_request", "request_id": "heron-1", "request": {"subtype": "initialize", "hooks": null}});
        std::iter::once(hello).chain(self.first.take()).collect()
    }

    fn line(&mut self, v: &Value) -> Vec<Act> {
        let kind = v["type"].as_str().unwrap_or("");
        let works = matches!(kind, "stream_event" | "assistant") || v["request"]["message"]["method"] == "tools/call" || kind == "result" && v["is_error"] != true;
        if works && !self.checked {
            return vec![Act::Failed("it began before it said which tools it has, so Heron stopped it".into())];
        }
        match kind {
            "control_request" => self.serve(v),
            "control_response" if v["response"]["subtype"] == "error" => vec![Act::Failed(v["response"]["error"].as_str().unwrap_or("it did not start").into())],
            "system" if v["subtype"] == "init" => {
                // Heron's tools and no others. `EndConversation` only lets it stop talking.
                let own: Vec<&str> = v["tools"].as_array().into_iter().flatten().filter_map(Value::as_str).filter(|t| !t.starts_with(PREFIX) && *t != "EndConversation").collect();
                let servers = v["mcp_servers"].as_array().is_some_and(|s| s.iter().any(|s| s["name"] != SERVER));
                if v["tools"].is_array() && own.is_empty() && !servers {
                    self.checked = true;
                    return vec![];
                }
                vec![Act::Failed(format!("it started with tools that are not Heron's ({}), so Heron stopped it", own.join(", ")))]
            }
            "stream_event" if v["parent_tool_use_id"].is_null() => self.piece(&v["event"]),
            // A reply that did not come in pieces. Its calls arrive as requests.
            "assistant" if v["parent_tool_use_id"].is_null() && !v["message"]["id"].as_str().is_some_and(|id| self.streamed.contains(id)) && v["message"]["model"] != "<synthetic>" => {
                v["message"]["content"].as_array().into_iter().flatten().filter_map(|b| b["text"].as_str()).map(|t| Act::Text(t.into())).collect()
            }
            "result" if v["is_error"] == true || v["subtype"] != "success" => {
                let said = v["result"].as_str().or(v["errors"][0].as_str()).or(v["subtype"].as_str()).unwrap_or("it gave no reason");
                vec![Act::Failed(said.into())]
            }
            "result" => vec![Act::Done],
            _ => vec![],
        }
    }

    fn carry_on(&mut self, results: Vec<(String, String)>, said: &[&Message]) -> Vec<Value> {
        // First what the owner said: it is then read together with the results.
        let mut lines: Vec<Value> = said
            .iter()
            .map(|m| {
                let mut content = vec![json!({"type": "text", "text": m.text()})];
                content.extend(m.images.iter().map(picture));
                user(content)
            })
            .collect();
        for (call, result) in results {
            if let Some((request, id)) = self.open.remove(&call) {
                if let Act::Send(line) = reply(&request, &id, output(&result)) {
                    lines.push(line);
                }
            }
            // It asks for the calls of one reply one after another, so most are asked for later.
            self.results.insert(call, result);
        }
        lines
    }

    fn mid_reply(&self) -> bool {
        self.writing.is_some()
    }
}

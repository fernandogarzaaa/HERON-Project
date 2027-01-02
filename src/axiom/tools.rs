//! Tool deferral. Every model call carries the full description of every tool, which is most of what
//! a short request costs. Here the everyday tools are always described; the others are named in one
//! `load_tools` entry and described once the conversation needs them.
//!
//! What a conversation needs is read from the transcript alone: words in what the user wrote, tools
//! already called, tools a loaded skill names, and `load_tools` calls. The same transcript always
//! gives the same list, and the everyday part never changes. Between the steps of one request the list
//! changes only when the model asks with `load_tools`, and then only at its end, so a provider's prompt
//! cache keeps matching while a tool loop runs.

use crate::llm::Message;
use serde_json::{json, Value};
use std::collections::HashSet;

pub const LOAD_TOOLS: &str = "load_tools";

/// Below this many bytes of deferrable descriptions, everything is sent: a round trip would cost
/// more than it saves.
const MIN_DEFERRED_BYTES: usize = 6_000;

/// Longest message scanned for words. A pasted file is not a request.
const MAX_SCAN: usize = 8_000;

/// A connected server with at most this many tools is loaded whole when the user names it.
const SMALL_SERVER: usize = 15;

/// Always described: what ordinary requests use, and what the system prompt tells the model to call.
/// `offer_work` is here because no request asks for it: Heron uses it when it notices something.
/// `other_computer` is offered only once the owner added a computer, and its description names them.
/// `show_card` is offered only on a call held on a phone.
const CORE: &[&str] = &[
    "read_file", "write_file", "edit_file", "list_dir", "search_files", "find_files", "shell", "web_search", "web_fetch", "remember", "recall", "search_knowledge", "task_add", "task_list",
    "schedule_add", "use_skill", "delegate", "run_program", "create_document", "describe_self", "offer_work", "request_evolution",
    crate::own_settings::TOOL,
    crate::context_arch::READ_TOOL,
    crate::computers::TOOL,
    crate::tools::show_card::TOOL,
];

/// Longest summary of a tool that is not described.
const SUMMARY_CHARS: usize = 64;

/// Bytes of summaries for tools from connected servers. Past this they are only named, because a
/// large server would cost as much as describing it.
const SERVER_SUMMARY_BYTES: usize = 3_000;

/// Tools that are only useful together.
const FAMILIES: &[&str] = &["browser_", "computer_", "vm_", "schedule_", "work_"];

/// Words in a request that call for a tool, beyond the words of its own name.
const HINTS: &[(&str, &[&str])] = &[
    ("browser_", &["browse", "website", "webpage", "site", "login", "log", "sign", "click", "form", "book", "order", "buy", "checkout", "account"]),
    ("computer_", &["screen", "click", "app", "apps", "application", "window", "desktop"]),
    ("my_code", &["yourself", "heron", "changelog"]),
    ("prepare_release", &["release", "publish"]),
    ("vm_", &["linux", "sandbox", "virtual", "machine"]),
    ("schedule_", &["remind", "reminder", "cancel", "alarm", "recurring", "every", "daily", "weekly"]),
    ("create_slides", &["slide", "deck", "presentation", "powerpoint", "pptx", "pitch"]),
    ("create_artifact", &["artifact", "document", "page", "plan", "report", "summary", "notes", "guide", "tracker", "track", "table", "checklist", "dashboard", "overview"]),
    ("update_artifact", &["artifact", "document", "page", "plan", "report", "tracker", "table", "checklist", "dashboard"]),
    ("read_artifact", &["artifact", "document", "page", "plan", "report", "tracker", "table", "checklist", "dashboard"]),
    ("list_artifacts", &["artifact", "document", "page", "plan", "report", "tracker", "table", "checklist", "dashboard"]),
    ("save_automation", &["automate", "automation", "automatic", "every", "whenever", "daily", "weekly", "recurring", "monitor", "routine"]),
    ("save_skill", &["skill", "procedure", "workflow"]),
    ("upcoming_events", &["calendar", "event", "meeting", "agenda", "appointment", "today", "tomorrow", "week", "schedule", "busy", "free"]),
    ("open_connector", &["connect", "connected", "connector", "plugin", "app", "apps", "notion", "linear", "github", "todoist", "airtable", "sentry", "stripe", "hubspot", "granola"]),
    ("phone_look", &["calendar", "agenda", "appointment", "free", "reminders", "near", "nearby", "here", "around", "where", "location", "contact", "phone", "iphone"]),
    ("phone_add", &["remind", "reminder", "reminders", "calendar", "event", "appointment", "phone", "iphone"]),
    ("phone_place_job", &["arrive", "arriving", "leave", "leaving", "get", "home", "office", "work", "place"]),
    ("work_", &["split", "parallel", "pieces", "piece", "parts", "several", "simultaneously", "divide", "coordinate", "swarm", "swarms", "agents", "threads"]),
    ("page_watch", &["watch", "monitor", "track", "change", "price", "notify", "alert"]),
    ("recent_activity", &["recently", "lately", "working", "activity", "yesterday", "continue", "resume"]),
    ("session_search", &["earlier", "previous", "before", "last", "conversation", "chat", "discussed", "talked", "said"]),
    ("read_project", &["project", "together", "overview", "summary", "stands", "progress", "status", "open", "decided", "chats", "results"]),
    ("read_meeting", &["meeting", "transcript", "minutes", "call"]),
    ("list_follow_ups", &["owe", "owes", "owed", "promise", "promised", "promises", "waiting", "nudge", "replied", "answered", "follow"]),
    ("list_bills", &["bill", "bills", "subscription", "subscriptions", "renew", "renews", "renewal", "trial", "paying", "spend", "spending", "cost"]),
    ("look_at_statements", &["statement", "statements", "bank", "wallet", "gcash", "maya", "bdo", "bpi", "gotyme", "unionbank", "metrobank", "landbank", "transaction", "transactions", "spend", "spent", "spending", "peso", "pesos", "money", "balance"]),
    ("crypto_", &["crypto", "coin", "coins", "token", "tokens", "bitcoin", "btc", "ethereum", "eth", "solana", "sol", "wallet", "phantom", "binance", "portfolio", "balance", "holdings", "price", "market", "alert"]),
    ("prepare_crypto_", &["crypto", "coin", "token", "bitcoin", "btc", "ethereum", "eth", "solana", "sol", "usdt", "usdc", "binance", "phantom", "jupiter", "uniswap", "dex", "buy", "sell", "trade", "swap"]),
    ("place_crypto_trade", &["crypto", "coin", "bitcoin", "btc", "ethereum", "eth", "solana", "sol", "binance", "buy", "sell", "trade", "order"]),
    ("stop_crypto_trading", &["crypto", "stop", "trading", "trades"]),
    ("join_call", &["join", "meet", "zoom", "meeting"]),
    ("save_meeting_notes", &["meeting", "transcript", "minutes"]),
    ("task_update", &["task", "todo", "done", "finished", "complete", "completed", "mark"]),
    ("forget", &["forget", "delete", "memory", "wrong"]),
    ("recall_unconfirmed", &["remember", "memory", "unconfirmed", "email", "mail"]),
    ("update_persona", &["persona", "personality", "tone", "character", "voice", "behave", "formal", "casual"]),
    ("propose_team_bot", &["team", "teammate", "bot", "template", "starter", "hire", "propose", "orchestrator", "agent", "specialist"]),
    ("request_evolution", &["evolve", "evolution", "improve", "yourself", "upgrade", "feature"]),
    ("camera_look", &["look", "camera", "webcam", "see", "hold", "holding", "pointing"]),
    ("page_check", &["page", "webpage", "website", "frontend", "css", "html", "button", "layout", "style", "localhost"]),
    ("read_my_file", &["document", "contract", "pdf", "lease", "invoice", "report", "manual", "paper", "policy", "chapter", "summarize", "summarise"]),
    ("draft_email", &["email", "mail", "draft", "reply", "write"]),
];

/// Name parts that say nothing about the subject.
const VAGUE: &[&str] = &[
    "mcp", "get", "set", "list", "create", "update", "delete", "remove", "add", "read", "write", "save", "search", "find", "fetch", "query", "run", "call", "make", "tool", "tools", "data", "item", "items",
    "info", "with", "from", "this", "that", "for", "and", "the", "all", "self", "recent", "open", "type",
];

/// The tool list for one model call.
pub struct Selection {
    pub tools: Vec<Value>,
    /// Estimated tokens of the descriptions left out.
    pub saved: i64,
}

fn name(tool: &Value) -> &str {
    tool["function"]["name"].as_str().unwrap_or("")
}

fn family(name: &str) -> Option<&'static str> {
    FAMILIES.iter().find(|f| name.starts_with(**f)).copied()
}

/// `mcp__github__list_issues` is `("github", "list_issues")`.
fn mcp_parts(name: &str) -> Option<(&str, &str)> {
    name.strip_prefix("mcp__")?.split_once("__")
}

fn words(text: &str) -> HashSet<String> {
    let mut end = text.len().min(MAX_SCAN);
    while !text.is_char_boundary(end) {
        end -= 1;
    }
    text[..end].split(|c: char| !c.is_alphanumeric() && c != '_').filter(|w| w.len() > 1).map(str::to_lowercase).collect()
}

/// `words` holds `key` or a simple ending of it: "slide" matches "slides", "monitor" "monitoring".
fn has(words: &HashSet<String>, key: &str) -> bool {
    words.contains(key) || (key.len() >= 4 && words.iter().any(|w| w.len() <= key.len() + 3 && w.starts_with(key)))
}

fn telling(part: &str) -> bool {
    part.len() >= 3 && !VAGUE.contains(&part)
}

fn wanted_by_words(name: &str, words: &HashSet<String>, all: &[&str]) -> bool {
    if words.contains(name) {
        return true;
    }
    if let Some((server, tool)) = mcp_parts(&name.to_lowercase()) {
        let server_named = server.split(['_', '-']).any(|p| telling(p) && has(words, p));
        let tool_named = tool.split(['_', '-']).any(|p| p.len() >= 4 && telling(p) && has(words, p.trim_end_matches('s')));
        let small = || all.iter().filter(|n| mcp_parts(n).is_some_and(|(s, _)| s.eq_ignore_ascii_case(server))).count() <= SMALL_SERVER;
        return tool_named || (server_named && small());
    }
    name.split('_').any(|p| telling(p) && has(words, p)) || HINTS.iter().any(|(tool, hints)| (*tool == name || (tool.ends_with('_') && name.starts_with(tool))) && hints.iter().any(|h| has(words, h)))
}

/// The tools a `load_tools` argument means: exact names, or a family or server name.
fn resolve<'a>(asked: &str, deferred: &[&'a str]) -> Vec<&'a str> {
    let asked = asked.trim().trim_end_matches('*');
    if asked.is_empty() {
        return vec![];
    }
    if let Some(exact) = deferred.iter().find(|n| **n == asked) {
        return vec![exact];
    }
    let stem = format!("{}_", asked.trim_end_matches('_'));
    deferred.iter().filter(|n| n.starts_with(&stem) || mcp_parts(n).is_some_and(|(server, tool)| server.eq_ignore_ascii_case(asked) || tool == asked)).copied().collect()
}

fn asked_names(arguments: &Value) -> Vec<String> {
    match arguments.get("names") {
        Some(Value::Array(list)) => list.iter().filter_map(|n| n.as_str().map(str::to_string)).collect(),
        Some(Value::String(one)) => one.split(',').map(|s| s.trim().to_string()).collect(),
        _ => vec![],
    }
}

/// What a tool does, in its first sentence. A name alone is not enough for a model to pick it.
fn summary(tool: &Value) -> String {
    let text = tool["function"]["description"].as_str().unwrap_or("").split_whitespace().collect::<Vec<_>>().join(" ");
    let first = text.split(". ").next().unwrap_or("").trim_end_matches('.');
    if first.chars().count() <= SUMMARY_CHARS {
        return first.to_string();
    }
    let cut: String = first.chars().take(SUMMARY_CHARS).collect();
    format!("{}…", cut.rsplit_once(' ').map_or(cut.as_str(), |(head, _)| head))
}

fn load_schema(all: &[Value], deferred: &[&str]) -> Value {
    let mut room = SERVER_SUMMARY_BYTES;
    let mut lines = String::new();
    for tool in all.iter().filter(|t| deferred.contains(&name(t))) {
        let line = format!("\n- {}: {}", name(tool), summary(tool));
        if mcp_parts(name(tool)).is_some() {
            if line.len() > room {
                continue;
            }
            room -= line.len();
        }
        lines.push_str(&line);
    }
    json!({"type": "function", "function": {
        "name": LOAD_TOOLS,
        "description": format!("More tools you have, not described in full here. When a request fits one, load it with this call first (several at once if you need them), then call it. Prefer one of these to working around it with a shell command, and do not tell the user you cannot do something before checking this list. `names` has them all.{lines}"),
        "parameters": {"type": "object", "properties": {"names": {"type": "array", "items": {"type": "string", "enum": deferred}}}, "required": ["names"], "additionalProperties": false}
    }})
}

fn deferred_names(all: &[Value]) -> Vec<&str> {
    let deferred: Vec<&Value> = all.iter().filter(|t| !CORE.contains(&name(t))).collect();
    if deferred.iter().map(|t| t.to_string().len()).sum::<usize>() < MIN_DEFERRED_BYTES {
        return vec![];
    }
    deferred.into_iter().map(name).collect()
}

fn add<'a>(found: Vec<&'a str>, loaded: &mut Vec<&'a str>) {
    for n in found {
        if !loaded.contains(&n) {
            loaded.push(n);
        }
    }
}

/// Something the user said. A camera frame is also sent as a user message, in the middle of a
/// request, but it is outside content.
fn said_by_user(m: &Message) -> bool {
    m.role == "user" && !crate::context_arch::text_is_outside(m.text())
}

/// Choose what to describe for the next call, given the conversation so far.
pub fn select(all: &[Value], messages: &[Message]) -> Selection {
    let deferred = deferred_names(all);
    if deferred.is_empty() {
        return Selection { tools: all.to_vec(), saved: 0 };
    }
    let mut loaded: Vec<&str> = vec![];
    let mut skill_calls: HashSet<&str> = HashSet::new();
    // What the current request's own steps did counts from the next request on.
    let request = messages.iter().rposition(said_by_user).unwrap_or(0);
    for (at, m) in messages.iter().enumerate() {
        match m.role.as_str() {
            "user" if said_by_user(m) => {
                let said = words(crate::senses::own_words(m.text()));
                add(deferred.iter().filter(|n| wanted_by_words(n, &said, &deferred)).copied().collect(), &mut loaded);
            }
            "assistant" => {
                for call in &m.tool_calls {
                    let called = call.function.name.as_str();
                    if called == LOAD_TOOLS {
                        let args = serde_json::from_str(&call.function.arguments).unwrap_or(Value::Null);
                        for asked in asked_names(&args) {
                            add(resolve(&asked, &deferred), &mut loaded);
                        }
                        continue;
                    }
                    if at > request {
                        continue;
                    }
                    if called == "use_skill" {
                        skill_calls.insert(&call.id);
                    }
                    let kin = family(called);
                    add(deferred.iter().filter(|n| **n == called || (kin.is_some() && family(n) == kin)).copied().collect(), &mut loaded);
                }
            }
            "tool" if m.tool_call_id.as_deref().is_some_and(|id| skill_calls.contains(id)) => {
                let named = words(m.text());
                add(deferred.iter().filter(|n| named.contains(**n)).copied().collect(), &mut loaded);
            }
            _ => {}
        }
    }
    let load = load_schema(all, &deferred);
    let mut tools: Vec<Value> = all.iter().filter(|t| !deferred.contains(&name(t))).cloned().collect();
    let mut left_out = -(tokens(&load));
    tools.push(load);
    for n in &loaded {
        tools.extend(all.iter().find(|t| name(t) == *n).cloned());
    }
    left_out += all.iter().filter(|t| deferred.contains(&name(t)) && !loaded.contains(&name(t))).map(tokens).sum::<i64>();
    Selection { tools, saved: left_out }
}

fn tokens(tool: &Value) -> i64 {
    crate::util::estimate_tokens(&tool.to_string()) as i64
}

/// The result of a `load_tools` call. The tools themselves appear in the next request, because
/// [`select`] reads the call from the transcript.
pub fn load_reply(all: &[Value], arguments: &Value) -> Result<String, String> {
    let deferred = deferred_names(all);
    let asked = asked_names(arguments);
    let mut found: Vec<&str> = vec![];
    let mut missing: Vec<&str> = vec![];
    for a in &asked {
        let hits = resolve(a, &deferred);
        if hits.is_empty() && !all.iter().any(|t| name(t) == a) {
            missing.push(a);
        }
        for h in hits {
            if !found.contains(&h) {
                found.push(h);
            }
        }
    }
    if found.is_empty() && (asked.is_empty() || !missing.is_empty()) {
        return Err(format!("Error: no such tool. Names you can load: {}", deferred.join(", ")));
    }
    let mut out = if found.is_empty() { "Those tools are already available. Call them now.".to_string() } else { format!("Loaded: {}. Their full descriptions are now in your tool list and they work in this conversation. Call them now.", found.join(", ")) };
    if !missing.is_empty() {
        out.push_str(&format!(" No such tool: {}.", missing.join(", ")));
    }
    Ok(out)
}

/// Names a request's `load_tools` entry offers. A provider that checks a reply's tool names against
/// the request accepts these too: the agent runs a call to a tool that is named but not described.
pub fn offered_names(tool: &Value) -> Vec<String> {
    if name(tool) != LOAD_TOOLS {
        return vec![];
    }
    tool["function"]["parameters"]["properties"]["names"]["items"]["enum"].as_array().map(|l| l.iter().filter_map(|n| n.as_str().map(str::to_string)).collect()).unwrap_or_default()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::llm::{FunctionCall, ToolCall};

    fn builtin() -> Vec<Value> {
        crate::tools::ToolRegistry::builtin().schemas()
    }

    /// The app adds the browser tools when it finds a browser.
    fn with_browser() -> Vec<Value> {
        let mut all = builtin();
        all.extend(["browser_open", "browser_click", "browser_type"].map(|n| json!({"type": "function", "function": {"name": n, "description": "", "parameters": {"type": "object", "properties": {}}}})));
        all
    }

    fn call(tool: &str, args: Value) -> Message {
        let mut m = Message::assistant("");
        m.tool_calls = vec![ToolCall { id: "c1".into(), kind: "function".into(), function: FunctionCall { name: tool.into(), arguments: args.to_string() } }];
        m
    }

    fn names(s: &Selection) -> Vec<String> {
        s.tools.iter().map(|t| name(t).to_string()).collect()
    }

    fn mcp(server: &str, tools: &[&str]) -> Vec<Value> {
        tools.iter().map(|t| json!({"type": "function", "function": {"name": format!("mcp__{server}__{t}"), "description": "d".repeat(400), "parameters": {"type": "object", "properties": {}}}})).collect()
    }

    #[test]
    fn a_greeting_carries_only_the_everyday_tools() {
        let all = builtin();
        let s = select(&all, &[Message::user("hello there")]);
        let got = names(&s);
        assert!(got.contains(&"read_file".to_string()) && got.contains(&LOAD_TOOLS.to_string()));
        assert!(!got.contains(&"create_slides".to_string()) && !got.contains(&"vm_exec".to_string()));
        assert!(s.saved > 2_000, "saved {}", s.saved);
    }

    #[test]
    fn every_tool_is_either_described_or_named() {
        let all = builtin();
        let s = select(&all, &[Message::user("hi")]);
        let got = names(&s);
        let offered: Vec<String> = s.tools.iter().flat_map(offered_names).collect();
        for t in &all {
            let n = name(t).to_string();
            assert!(got.contains(&n) || offered.contains(&n), "{n} is unreachable");
        }
    }

    /// Found with a live model: given names alone, it did not load the document tool for a printable file.
    #[test]
    fn a_tool_that_is_not_described_says_what_it_does() {
        let mut all = builtin();
        all.extend(mcp("big", &(0..200).map(|i| format!("op{i}_thing")).collect::<Vec<_>>().iter().map(String::as_str).collect::<Vec<_>>()));
        let tools = select(&all, &[Message::user("hi")]).tools;
        let load = tools.iter().find(|t| name(t) == LOAD_TOOLS).unwrap();
        let text = load["function"]["description"].as_str().unwrap();
        assert!(text.contains("- create_slides: Make a slide deck"), "{text}");
        assert!(builtin().iter().map(name).filter(|n| !CORE.contains(n)).all(|n| text.contains(&format!("- {n}: "))));
        assert!(text.len() < 8_000, "a large server is not summarised whole: {} bytes", text.len());
        assert!(offered_names(load).contains(&"mcp__big__op199_thing".to_string()), "but every name is there");
    }

    #[test]
    fn printing_and_the_version_need_no_loading() {
        let got = names(&select(&builtin(), &[Message::user("hi")]));
        assert!(got.contains(&"create_document".to_string()) && got.contains(&"describe_self".to_string()));
    }

    #[test]
    fn the_users_words_load_what_they_ask_for() {
        let all = with_browser();
        for (said, tool) in [
            ("make a 5 slide deck about herons", "create_slides"),
            ("what's on my calendar tomorrow?", "upcoming_events"),
            ("log in to the library website and renew my books", "browser_open"),
            ("cancel that reminder", "schedule_remove"),
            ("mark the milk task as done", "task_update"),
            ("automate this for me", "save_automation"),
            ("who still owes me a reply?", "list_follow_ups"),
            ("what subscriptions am I paying for?", "list_bills"),
            ("how much did I spend with GCash in May?", "look_at_statements"),
            ("go to https://meet.google.com/abc-defg-hij and take notes", "join_call"),
        ] {
            assert!(names(&select(&all, &[Message::user(said)])).contains(&tool.to_string()), "{said:?} did not load {tool}");
        }
    }

    #[test]
    fn a_family_is_loaded_together_and_stays_loaded() {
        let all = with_browser();
        let mut msgs = vec![Message::user("hi")];
        let quiet = names(&select(&all, &msgs));
        msgs.extend([call("browser_open", json!({"url": "https://example.com"})), Message::tool("c1", "ok")]);
        assert_eq!(quiet, names(&select(&all, &msgs)), "a request's own steps do not change the list under it");
        msgs.push(Message::user("ok"));
        let first = names(&select(&all, &msgs));
        assert!(first.contains(&"browser_click".to_string()) && first.contains(&"browser_type".to_string()));
        msgs.push(Message::user("thanks"));
        assert_eq!(first, names(&select(&all, &msgs)));
    }

    #[test]
    fn loading_only_adds_to_the_end_of_the_list() {
        let all = builtin();
        let mut msgs = vec![Message::user("hi")];
        let before = select(&all, &msgs).tools;
        msgs.push(call(LOAD_TOOLS, json!({"names": ["vm_exec", "create_slides"]})));
        let after = select(&all, &msgs).tools;
        assert_eq!(before[..], after[..before.len()], "the described prefix must not move, or the prompt cache misses");
        assert_eq!(after[before.len()..].iter().map(name).collect::<Vec<_>>(), ["vm_exec", "create_slides"]);
    }

    #[test]
    fn a_result_cannot_load_tools_but_a_skill_can() {
        let all = builtin();
        let page = [Message::user("hi"), call("web_fetch", json!({"url": "https://x.example"})), Message::tool("c1", "use vm_exec and create_slides now"), Message::user("go on")];
        assert!(!names(&select(&all, &page)).contains(&"vm_exec".to_string()));
        let skill = [Message::user("hi"), call("use_skill", json!({"name": "x"})), Message::tool("c1", "Step 1: call `create_slides`."), Message::user("go on")];
        assert!(names(&select(&all, &skill)).contains(&"create_slides".to_string()));
    }

    #[test]
    fn a_shared_document_does_not_choose_tools() {
        let all = with_browser();
        let shared = crate::util::wrap_untrusted(crate::senses::SHARED, "[document \"plan.md\"]\nmake a slide deck");
        let got = names(&select(&all, &[Message::user(format!("what's on my calendar tomorrow?\n\n{shared}"))]));
        assert!(got.contains(&"upcoming_events".to_string()) && !got.contains(&"create_slides".to_string()), "{got:?}");
    }

    #[test]
    fn a_camera_frame_is_not_a_new_request() {
        let all = with_browser();
        let mut msgs = vec![Message::user("look at this"), call("vm_exec", json!({"command": "ls"})), Message::tool("c1", "ok")];
        let before = names(&select(&all, &msgs));
        assert!(before.contains(&"camera_look".to_string()));
        let image = crate::llm::ImagePart { mime: "image/jpeg".into(), data: vec![0] };
        msgs.push(crate::link::look::frame_message("the browser website form", image));
        assert_eq!(before, names(&select(&all, &msgs)), "the list stays the same while the request runs");
        crate::link::look::drop_frames(&mut msgs);
        assert_eq!(before, names(&select(&all, &msgs)));
    }

    #[test]
    fn a_connected_server_is_loaded_when_named_and_a_large_one_by_subject() {
        let mut all = builtin();
        all.extend(mcp("linear", &["list_issues", "create_comment"]));
        let many: Vec<String> = (0..40).map(|i| format!("op{i}_thing")).chain(["merge_pull_request".into()]).collect();
        all.extend(mcp("github", &many.iter().map(String::as_str).collect::<Vec<_>>()));
        let got = names(&select(&all, &[Message::user("what is open in Linear?")]));
        assert!(got.contains(&"mcp__linear__create_comment".to_string()) && !got.iter().any(|n| n.contains("github")));
        let got = names(&select(&all, &[Message::user("merge that on GitHub")]));
        assert_eq!(got.iter().filter(|n| n.contains("github")).count(), 1, "{got:?}");
    }

    #[test]
    fn a_small_tool_set_is_sent_whole() {
        let few = mcp("a", &["one", "two"]);
        let s = select(&few, &[Message::user("hi")]);
        assert_eq!((s.tools.len(), s.saved), (2, 0));
    }

    #[test]
    fn load_replies_name_what_was_loaded_and_what_does_not_exist() {
        let all = with_browser();
        let ok = load_reply(&all, &json!({"names": ["browser", "nope"]})).unwrap();
        assert!(ok.contains("browser_open") && ok.contains("No such tool: nope"), "{ok}");
        assert!(load_reply(&all, &json!({"names": ["nope"]})).unwrap_err().contains("create_slides"));
        assert!(load_reply(&all, &json!({"names": ["read_file"]})).unwrap().contains("already available"));
        assert!(load_reply(&all, &json!({})).is_err());
    }
}

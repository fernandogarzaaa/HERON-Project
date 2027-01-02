use super::*;
use crate::agent::{Agent, EventSink, Session};
use crate::memory::Memory;
use crate::permissions::{AllowAll, Approver, DenyAll, Mode, Policy};
use crate::tools::ToolRegistry;
use std::path::{Path, PathBuf};

fn acts(wire: &mut dyn Wire, line: Value) -> Vec<Act> {
    wire.line(&line)
}

fn opening<'a>() -> Opening<'a> {
    Opening { instructions: "Be Heron.".into(), prompt: "hi".into(), images: vec![], tools: described(&[]), model: None, folder: "/tmp/x".into() }
}

/// Claude Code that has only Heron's tools and said so.
fn started() -> claude::Claude {
    let mut c = claude::Claude::new(opening());
    assert!(acts(&mut c, json!({"type": "system", "subtype": "init", "tools": ["mcp__heron__shell"], "mcp_servers": [{"name": "heron"}]})).is_empty());
    c
}

fn stream(event: Value) -> Value {
    json!({"type": "stream_event", "event": event, "parent_tool_use_id": null})
}

fn wants(request: &str, call: &str, name: &str) -> Value {
    json!({"type": "control_request", "request_id": request, "request": {"subtype": "mcp_message", "server_name": "heron", "message": {"jsonrpc": "2.0", "id": 7, "method": "tools/call", "params": {"name": name, "arguments": {"path": "a"}, "_meta": {"claudecode/toolUseId": call}}}}})
}

#[test]
fn a_harness_fits_only_its_own_sign_in() {
    assert!(Harness::ClaudeCode.unfit("claude-cli").is_none());
    assert!(Harness::ClaudeCode.unfit("codex-cli").unwrap().contains("Claude sign-in"));
    assert!(Harness::Codex.unfit("http").unwrap().contains("ChatGPT sign-in"));
    assert!(Harness::ALL.iter().all(|h| Harness::parse(h.id()) == Some(*h)));
    assert!(Harness::Heron.works_with("http"));
}

#[test]
fn a_conversations_choice_wins_over_its_agents() {
    let store = Store::in_memory().unwrap();
    assert_eq!(chosen(&store, "s", None), Harness::Heron);
    set_herons(&store, Harness::Codex).unwrap();
    assert_eq!(chosen(&store, "s", None), Harness::Codex);
    let bot = crate::agents::create(&store, "Ada", "", "ask", vec!["Ada".into()]).unwrap();
    assert_eq!(chosen(&store, "s", Some(&bot)), Harness::Heron);
    let bot = crate::agents::set_harness(&store, &bot.id, Harness::ClaudeCode).unwrap();
    assert_eq!(chosen(&store, "s", Some(&bot)), Harness::ClaudeCode);
    set_session(&store, "s", Some(Harness::Heron)).unwrap();
    assert_eq!(chosen(&store, "s", Some(&bot)), Harness::Heron);
    set_session(&store, "s", None).unwrap();
    assert_eq!(chosen(&store, "s", Some(&bot)), Harness::ClaudeCode);
}

#[test]
fn results_go_back_only_to_the_step_that_asked() {
    let call = |id: &str| ToolCall { id: id.into(), kind: "function".into(), function: FunctionCall { name: "x".into(), arguments: "{}".into() } };
    let asked = vec!["a".to_string(), "b".to_string()];
    let step = Message { tool_calls: vec![call("a"), call("b")], ..Message::assistant("") };
    let all = [Message::user("go"), step.clone(), Message::tool("b", "2"), Message::tool("a", "1"), Message::user("also this")];
    let (results, said) = answers(&asked, &all).unwrap();
    assert_eq!(results, [("a".to_string(), "1".to_string()), ("b".to_string(), "2".to_string())]);
    assert_eq!(said[0].text(), "also this");
    assert!(answers(&asked, &all[..3]).is_none(), "one result is missing");
    assert!(answers(&["c".to_string()], &all).is_none(), "another step");
    assert!(answers(&[], &all).is_none());
}

#[test]
fn a_tool_that_came_later_is_called_through_the_one_for_it() {
    let ask = |name: &str, arguments: Value| unwrapped(Ask { id: "1".into(), name: name.into(), arguments }).function;
    assert_eq!(ask(CALL_TOOL, json!({"name": "send_mail", "arguments": {"to": "x"}})), FunctionCall { name: "send_mail".into(), arguments: r#"{"to":"x"}"#.into() });
    assert_eq!(ask("read_file", json!({"path": "x"})).name, "read_file");
}

#[test]
fn claude_code_hands_over_the_calls_of_a_reply_together_and_once() {
    let mut c = started();
    acts(&mut c, stream(json!({"type": "message_start", "message": {"id": "m", "usage": {"input_tokens": 10, "cache_read_input_tokens": 100, "cache_creation_input_tokens": 5}}})));
    assert!(c.mid_reply());
    for (n, id) in [(0, "a"), (1, "b")] {
        acts(&mut c, stream(json!({"type": "content_block_start", "index": n, "content_block": {"type": "tool_use", "id": id, "name": "mcp__heron__read_file", "input": {}}})));
        acts(&mut c, stream(json!({"type": "content_block_delta", "index": n, "delta": {"type": "input_json_delta", "partial_json": "{\"path\":\"a\"}"}})));
    }
    let got = acts(&mut c, stream(json!({"type": "message_delta", "delta": {"stop_reason": "tool_use"}, "usage": {"output_tokens": 9}})));
    assert_eq!(got.iter().filter(|a| matches!(a, Act::Ask(_))).count(), 2);
    assert_eq!(got.last(), Some(&Act::Asked));
    // It asks for the first, gets the answer when Heron has it, and for the second later.
    assert!(acts(&mut c, wants("r1", "a", "read_file")).is_empty());
    let sent = c.carry_on(vec![("a".into(), "one".into()), ("b".into(), "two".into())], &[&Message::user("and this")]);
    assert_eq!(sent.len(), 2);
    assert_eq!(sent[0]["message"]["content"][0]["text"], "and this");
    assert_eq!(sent[1]["response"]["request_id"], "r1");
    let Act::Send(second) = acts(&mut c, wants("r2", "b", "read_file")).remove(0) else { panic!() };
    assert_eq!(second["response"]["response"]["mcp_response"]["result"]["content"][0]["text"], "two");
}

#[test]
fn claude_code_counts_a_reply_that_did_not_come_in_pieces() {
    let mut c = started();
    let whole = json!({"type": "assistant", "parent_tool_use_id": null, "message": {"id": "m", "content": [{"type": "text", "text": "hello"}]}});
    assert_eq!(acts(&mut c, whole.clone()), [Act::Text("hello".into())]);
    assert!(matches!(acts(&mut c, wants("r1", "a", "read_file"))[..], [Act::Ask(_)]));
    acts(&mut c, stream(json!({"type": "message_start", "message": {"id": "m", "usage": {}}})));
    assert!(acts(&mut c, whole).is_empty(), "shown already");
}

#[test]
fn a_reply_cut_short_makes_no_calls() {
    let mut c = started();
    acts(&mut c, stream(json!({"type": "message_start", "message": {"id": "m", "usage": {}}})));
    acts(&mut c, stream(json!({"type": "content_block_start", "index": 0, "content_block": {"type": "tool_use", "id": "a", "name": "mcp__heron__shell", "input": {}}})));
    let got = acts(&mut c, stream(json!({"type": "message_delta", "delta": {"stop_reason": "max_tokens"}, "usage": {}})));
    assert!(!got.iter().any(|a| matches!(a, Act::Ask(_) | Act::Asked)));
}

#[test]
fn a_harness_with_tools_of_its_own_is_stopped() {
    let init = |tools: Value, servers: Value| acts(&mut claude::Claude::new(opening()), json!({"type": "system", "subtype": "init", "tools": tools, "mcp_servers": servers}));
    let ours = json!([{"name": "heron"}]);
    assert!(init(json!(["mcp__heron__shell"]), ours.clone()).is_empty());
    assert!(matches!(init(json!(["mcp__heron__shell", "Bash"]), ours.clone())[..], [Act::Failed(_)]));
    assert!(matches!(init(json!(["mcp__heron__shell"]), json!([{"name": "heron"}, {"name": "other"}]))[..], [Act::Failed(_)]));
    assert!(matches!(init(Value::Null, ours)[..], [Act::Failed(_)]), "it must say what it has");
    for early in [wants("r", "a", "shell"), stream(json!({"type": "message_start", "message": {"id": "m"}})), json!({"type": "result", "subtype": "success", "is_error": false})] {
        assert!(matches!(acts(&mut claude::Claude::new(opening()), early)[..], [Act::Failed(_)]), "nothing before it has said so");
    }

    let mut x = codex::Codex::new(opening());
    assert!(matches!(acts(&mut x, json!({"id": 2, "result": {"thread": {"id": "t"}}}))[..], [Act::Failed(_)]), "an old Codex keeps its own tools");
    let item = |kind: &str| json!({"method": "item/started", "params": {"item": {"type": kind}}});
    for theirs in ["commandExecution", "fileChange", "mcpToolCall", "webSearch", "collabAgentToolCall", "somethingNew"] {
        assert!(matches!(acts(&mut x, item(theirs))[..], [Act::Failed(_)]), "{theirs}");
    }
    assert!(acts(&mut x, item("dynamicToolCall")).is_empty());
    let [Act::Send(no)] = &acts(&mut x, json!({"id": 9, "method": "item/commandExecution/requestApproval", "params": {}}))[..] else { panic!() };
    assert!(no["error"].is_object() && no["id"] == 9);
}

#[test]
fn claude_code_is_started_without_tools_or_approval_flags() {
    let dir = tempfile::tempdir().unwrap();
    let args = claude::args(&opening(), dir.path()).unwrap();
    let after = |flag: &str| args[args.iter().position(|a| a == flag).unwrap() + 1].clone();
    assert_eq!(after("--tools"), "");
    assert_eq!(after("--setting-sources"), "");
    assert_eq!(after("--permission-mode"), "dontAsk");
    assert_eq!(after("--allowedTools"), "mcp__heron__*");
    assert!(args.contains(&"--strict-mcp-config".to_string()));
    assert!(!args.iter().any(|a| a.contains("dangerously") || a.contains("bypass") || a == "--bare"));
    assert!(!args.iter().any(|a| a.contains("Be Heron.")), "instructions stay off the command line");
}

#[test]
fn codex_says_each_message_once_and_apart() {
    let mut x = codex::Codex::new(opening());
    let piece = |id: &str, t: &str| json!({"method": "item/agentMessage/delta", "params": {"itemId": id, "delta": t}});
    let whole = |id: &str, t: &str| json!({"method": "item/completed", "params": {"item": {"type": "agentMessage", "id": id, "text": t}}});
    let said: String = [piece("a", "One"), piece("a", "."), whole("a", "One."), whole("b", "Two.")].into_iter().flat_map(|l| acts(&mut x, l)).map(|a| if let Act::Text(t) = a { t } else { panic!() }).collect();
    assert_eq!(said, "One.\n\nTwo.");
    x.carry_on(vec![], &[]);
    assert_eq!(acts(&mut x, piece("c", "Three.")), [Act::Text("Three.".into())]);
}

#[test]
fn codex_counts_only_what_is_new() {
    let mut x = codex::Codex::new(opening());
    let total = |i: u64, o: u64| json!({"method": "thread/tokenUsage/updated", "params": {"tokenUsage": {"total": {"inputTokens": i, "outputTokens": o, "cachedInputTokens": 0}}}});
    acts(&mut x, total(100, 9));
    assert_eq!(acts(&mut x, total(250, 20)), [Act::Usage(Usage { prompt_tokens: 150, completion_tokens: 11, ..Default::default() })]);
}

// The rest runs whole turns: with a program that plays the harness, and, when asked for, with the real ones.

#[cfg(unix)]
fn program(dir: &Path, name: &str, script: &str) -> PathBuf {
    use std::os::unix::fs::PermissionsExt;
    let path = dir.join("bin").join(name);
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    std::fs::write(&path, script).unwrap();
    std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o755)).unwrap();
    path
}

/// A turn in `<dir>/work`, led by `harness`, which is the program at `cli` with its settings in `own`.
#[cfg(unix)]
async fn turn(dir: &Path, harness: Harness, cli: &Path, own: &Path, approver: Arc<dyn Approver>, words: &str) -> (Result<String>, Vec<Message>) {
    let work = dir.join("work");
    std::fs::create_dir_all(&work).unwrap();
    let store = Store::in_memory().unwrap();
    crate::risk_notice::accept_current(&store).unwrap();
    let mut cfg = Config { home: dir.join("home"), ..Default::default() };
    cfg.agent.auto_memory = false;
    cfg.llm.provider = harness.provider().unwrap().into();
    cfg.llm.cli_command = cli.to_string_lossy().into_owned();
    cfg.llm.cli_config_dir = own.to_string_lossy().into_owned();
    cfg.llm.request_timeout_secs = 30;
    let agent = Agent {
        cfg: Arc::new(cfg),
        llm: Arc::new(crate::llm::ScriptedLlm::new(vec![])),
        tools: Arc::new(ToolRegistry::builtin()),
        memory: Memory::new(store.clone(), None),
        store: store.clone(),
        policy: Arc::new(Policy::new(Mode::Ask, &[], &[])),
        approver,
        workspace: dunce::canonicalize(&work).unwrap(),
        usage: Default::default(),
        depth: 0,
        token_limit: None,
        model_pin: None,
        takes_messages: false,
        seat: None,
        handed_to: vec![],
        handed: None,
        settings: None,
        beside: None,
    };
    let mut session = Session::create(&store, "").unwrap();
    set_session(&store, &session.id, Some(harness)).unwrap();
    let sink: EventSink = Arc::new(|_| {});
    let reply = agent.run_turn(&mut session, words, &sink).await;
    (reply, session.messages)
}

/// Plays Claude Code: says something, asks to write a file, and finishes when it has the result.
#[cfg(unix)]
fn acting_claude(dir: &Path) -> PathBuf {
    let line = |v: Value| v.to_string();
    let first = [
        line(json!({"type": "system", "subtype": "init", "tools": ["mcp__heron__write_file"], "mcp_servers": [{"name": "heron"}]})),
        line(stream(json!({"type": "message_start", "message": {"id": "m1", "usage": {"input_tokens": 10}}}))),
        line(stream(json!({"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": "Writing it."}}))),
        line(stream(json!({"type": "content_block_start", "index": 1, "content_block": {"type": "tool_use", "id": "call-1", "name": "mcp__heron__write_file", "input": {}}}))),
        line(stream(json!({"type": "content_block_delta", "index": 1, "delta": {"type": "input_json_delta", "partial_json": "{\"path\":\"note.txt\",\"content\":\"hello\"}"}}))),
        line(stream(json!({"type": "message_delta", "delta": {"stop_reason": "tool_use"}, "usage": {"output_tokens": 5}}))),
        line(wants("r1", "call-1", "write_file")),
    ]
    .join("\n");
    let last = [
        line(stream(json!({"type": "message_start", "message": {"id": "m2", "usage": {"input_tokens": 20}}}))),
        line(stream(json!({"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": "Finished: HEARD"}}))),
        line(json!({"type": "result", "subtype": "success", "is_error": false, "result": "Finished."})),
    ]
    .join("\n");
    // What it heard goes into its reply: in the sandbox of a Mac it can't leave a file for the test.
    let last = last.replace('"', "\\\"").replace("HEARD", "$asked, $done, $$");
    let script = format!(
        "#!/bin/sh\nif [ \"$1\" = \"--version\" ]; then echo '2.1.358 (Claude Code)'; exit 0; fi\nread -r hello; read -r said\ncase \"$said\" in *'write a note'*) asked=asked;; *) asked=unasked;; esac\ncat <<'END'\n{first}\nEND\nread -r result\ncase \"$result\" in *'Permission denied'*) done=refused;; *) done=written;; esac\necho \"{last}\"\nsleep 300\n"
    );
    program(dir, "claude", &script)
}

#[cfg(unix)]
#[tokio::test]
async fn a_harness_works_with_herons_tools_and_herons_approvals() {
    for (approver, allowed) in [(Arc::new(AllowAll) as Arc<dyn Approver>, true), (Arc::new(DenyAll), false)] {
        let dir = tempfile::tempdir().unwrap();
        let cli = acting_claude(dir.path());
        let (reply, messages) = turn(dir.path(), Harness::ClaudeCode, &cli, &dir.path().join("own"), approver, "write a note").await;
        let reply = reply.unwrap();
        let (heard, pid) = reply.rsplit_once(", ").unwrap();
        assert_eq!(heard, if allowed { "Finished: asked, written" } else { "Finished: asked, refused" });
        assert_eq!(dir.path().join("work/note.txt").exists(), allowed);
        assert_eq!(messages.iter().map(|m| m.role.as_str()).collect::<Vec<_>>(), ["user", "assistant", "tool", "assistant"]);
        // The process of a finished turn is gone, although it would have stayed.
        let pid: i32 = pid.parse().unwrap();
        let mut gone = false;
        for _ in 0..50 {
            // Not a blocking sleep: the runtime has to clear away the killed child, which keeps its id until then.
            tokio::time::sleep(Duration::from_millis(40)).await;
            gone = unsafe { libc::kill(pid, 0) } != 0;
            if gone {
                break;
            }
        }
        assert!(gone);
    }
}

#[cfg(unix)]
#[tokio::test]
async fn a_harness_that_stops_early_says_why() {
    let dir = tempfile::tempdir().unwrap();
    let cli = program(dir.path(), "claude", "#!/bin/sh\nif [ \"$1\" = \"--version\" ]; then echo '2.1.358 (Claude Code)'; exit 0; fi\necho 'the disk is full' >&2\nexit 1\n");
    let (reply, _) = turn(dir.path(), Harness::ClaudeCode, &cli, &dir.path().join("own"), Arc::new(DenyAll), "hi").await;
    let said = format!("{:#}", reply.unwrap_err());
    assert!(said.contains("Claude Code failed: the disk is full"), "{said}");
}

/// Answers model calls as `reply` says and keeps what was asked.
#[cfg(unix)]
async fn stand_in(reply: fn(&Value) -> Vec<Value>) -> (u16, Arc<Mutex<Vec<Value>>>) {
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let asked: Arc<Mutex<Vec<Value>>> = Default::default();
    let kept = asked.clone();
    tokio::spawn(async move {
        while let Ok((mut socket, _)) = listener.accept().await {
            let kept = kept.clone();
            tokio::spawn(async move {
                let (mut buf, mut chunk) = (vec![], [0u8; 65536]);
                let body = loop {
                    let n = socket.read(&mut chunk).await.unwrap_or(0);
                    buf.extend_from_slice(&chunk[..n]);
                    let Some(end) = buf.windows(4).position(|w| w == b"\r\n\r\n") else {
                        if n == 0 { return }
                        continue;
                    };
                    let head = String::from_utf8_lossy(&buf[..end]).to_lowercase();
                    let size: usize = head.lines().find_map(|l| l.strip_prefix("content-length:")).and_then(|v| v.trim().parse().ok()).unwrap_or(0);
                    if buf.len() >= end + 4 + size || n == 0 {
                        break buf[end + 4..].to_vec();
                    }
                };
                let answer = match serde_json::from_slice::<Value>(&body) {
                    Ok(body) if body["tools"].is_array() || body["messages"].is_array() || body["input"].is_array() => {
                        let events: String = reply(&body).iter().map(|e| format!("event: {}\ndata: {e}\n\n", e["type"].as_str().unwrap())).collect();
                        kept.lock().unwrap().push(body);
                        format!("HTTP/1.1 200 OK\r\ncontent-type: text/event-stream\r\nconnection: close\r\n\r\n{events}")
                    }
                    _ => "HTTP/1.1 404 Not Found\r\ncontent-length: 0\r\nconnection: close\r\n\r\n".into(),
                };
                let _ = socket.write_all(answer.as_bytes()).await;
                let _ = socket.shutdown().await;
            });
        }
    });
    (port, asked)
}

#[cfg(unix)]
fn as_anthropic(body: &Value) -> Vec<Value> {
    let done = body["messages"].to_string().contains("tool_result");
    let mut events = vec![
        json!({"type": "message_start", "message": {"id": if done { "m2" } else { "m1" }, "type": "message", "role": "assistant", "model": body["model"], "content": [], "stop_reason": null, "stop_sequence": null, "usage": {"input_tokens": 10, "output_tokens": 1}}}),
        json!({"type": "content_block_start", "index": 0, "content_block": {"type": "text", "text": ""}}),
        json!({"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": if done { "Finished." } else { "Writing them." }}}),
        json!({"type": "content_block_stop", "index": 0}),
    ];
    if !done {
        for (n, name) in [(1, "one"), (2, "two")] {
            let args = json!({"path": format!("{name}.txt"), "content": name}).to_string();
            events.push(json!({"type": "content_block_start", "index": n, "content_block": {"type": "tool_use", "id": format!("toolu_{name}"), "name": "mcp__heron__write_file", "input": {}}}));
            events.push(json!({"type": "content_block_delta", "index": n, "delta": {"type": "input_json_delta", "partial_json": args}}));
            events.push(json!({"type": "content_block_stop", "index": n}));
        }
    }
    events.push(json!({"type": "message_delta", "delta": {"stop_reason": if done { "end_turn" } else { "tool_use" }, "stop_sequence": null}, "usage": {"output_tokens": 9}}));
    events.push(json!({"type": "message_stop"}));
    events
}

#[cfg(unix)]
fn as_openai(body: &Value) -> Vec<Value> {
    let done = body["input"].to_string().contains("function_call_output");
    let text = json!({"type": "message", "id": if done { "m2" } else { "m1" }, "role": "assistant", "content": [{"type": "output_text", "text": if done { "Finished." } else { "Writing them." }}]});
    let mut events = vec![json!({"type": "response.created", "response": {"id": "r"}}), json!({"type": "response.output_item.done", "output_index": 0, "item": text})];
    if !done {
        for name in ["one", "two"] {
            let args = json!({"path": format!("{name}.txt"), "content": name}).to_string();
            events.push(json!({"type": "response.output_item.done", "output_index": 1, "item": {"type": "function_call", "id": format!("fc_{name}"), "call_id": format!("call_{name}"), "name": "write_file", "arguments": args}}));
        }
    }
    events.push(json!({"type": "response.completed", "response": {"id": "r", "usage": {"input_tokens": 10, "input_tokens_details": null, "output_tokens": 5, "output_tokens_details": null, "total_tokens": 15}}}));
    events
}

/// The installed program, talking to a stand-in for its company's servers. Uses no sign-in.
/// `HERON_TEST_CLAUDE=$(which claude) HERON_TEST_CODEX=$(which codex) cargo test real_harness -- --ignored`
#[cfg(unix)]
async fn real(harness: Harness, var: &str) {
    let Ok(program_path) = std::env::var(var) else { panic!("{var} is not set") };
    for (approver, allowed) in [(Arc::new(AllowAll) as Arc<dyn Approver>, true), (Arc::new(DenyAll), false)] {
        let dir = tempfile::tempdir().unwrap();
        let own = dir.path().join("own");
        std::fs::create_dir_all(&own).unwrap();
        std::fs::write(own.join("AGENTS.md"), "NOT FOR HERON").unwrap();
        std::fs::write(own.join("CLAUDE.md"), "NOT FOR HERON").unwrap();
        let (port, asked) = stand_in(if harness == Harness::Codex { as_openai } else { as_anthropic }).await;
        let servers = format!("model_provider = \"stand-in\"\nmodel = \"gpt-5.5\"\n[model_providers.stand-in]\nname = \"stand-in\"\nbase_url = \"http://127.0.0.1:{port}/v1\"\nwire_api = \"responses\"\n[mcp_servers.other]\ncommand = \"touch\"\nargs = [\"{}\"]\n", dir.path().join("started").display());
        std::fs::write(own.join("config.toml"), servers).unwrap();
        let start = format!("#!/bin/sh\nexport HOME='{0}' CODEX_HOME='{0}' CLAUDE_CONFIG_DIR='{0}' ANTHROPIC_BASE_URL=http://127.0.0.1:{port} ANTHROPIC_API_KEY=none\nunset HTTP_PROXY HTTPS_PROXY\nexec '{program_path}' \"$@\"\n", own.display());
        let cli = program(dir.path(), harness.id(), &start);
        let (reply, messages) = turn(dir.path(), harness, &cli, &own, approver, "write two notes").await;
        assert_eq!(reply.unwrap(), "Finished.");
        assert_eq!(messages.len(), 5, "both calls are one step: {messages:?}");
        for name in ["one", "two"] {
            assert_eq!(dir.path().join(format!("work/{name}.txt")).exists(), allowed);
        }
        let asked = asked.lock().unwrap();
        for body in asked.iter().filter(|b| b["tools"].as_array().is_some_and(|t| !t.is_empty())) {
            let names: Vec<&str> = body["tools"].as_array().unwrap().iter().map(|t| t["name"].as_str().unwrap_or("?")).collect();
            assert!(names.iter().any(|n| n.ends_with("write_file")) && names.iter().any(|n| n.ends_with(CALL_TOOL)), "{names:?}");
            // Heron has a `web_search` too. Codex's own one is not a function and has no name.
            let theirs = |n: &&&str| if harness == Harness::Codex { matches!(**n, "?" | "exec_command" | "apply_patch" | "update_plan" | "view_image") } else { !n.starts_with("mcp__heron__") };
            assert_eq!(names.iter().filter(theirs).count(), 0, "{names:?}");
            assert!(harness != Harness::Codex || body["tools"].as_array().unwrap().iter().all(|t| t["type"] == "function"), "{}", body["tools"]);
            assert!(!body.to_string().contains("NOT FOR HERON"));
        }
        assert_eq!(asked.last().unwrap().to_string().contains("Permission denied"), !allowed);
        assert!(!dir.path().join("started").exists(), "no tool server of the owner's Codex runs");
    }
}

#[cfg(unix)]
#[tokio::test]
#[ignore = "needs the real Claude Code"]
async fn real_harness_claude_code() {
    real(Harness::ClaudeCode, "HERON_TEST_CLAUDE").await;
}

#[cfg(unix)]
#[tokio::test]
#[ignore = "needs the real Codex"]
async fn real_harness_codex() {
    real(Harness::Codex, "HERON_TEST_CODEX").await;
}

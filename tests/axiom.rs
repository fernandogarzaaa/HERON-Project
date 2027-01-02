//! AXIOM in the real agent loop: what is sent with it on, compared with the same work with it off.
//!
//! Model turns are scripted, so no key and no network. Requests, tools, the store and the
//! permission gate are the real ones. `cargo test --test axiom -- --nocapture` prints the figures
//! quoted in docs/axiom.md.

use heron::agent::{null_sink, Agent, Session};
use heron::axiom::{ledger, tools::LOAD_TOOLS, AxiomConfig};
use heron::config::Config;
use heron::context_arch::PREVIEW_HEADER;
use heron::llm::{request_json, ChatRequest, ChatResponse, DeltaFn, FunctionCall, Llm, Message, ToolCall, Usage};
use heron::memory::Memory;
use heron::permissions::{AllowAll, Mode, Policy};
use heron::store::Store;
use heron::tools::ToolRegistry;
use serde_json::{json, Value};
use std::collections::VecDeque;
use std::path::Path;
use std::sync::{Arc, Mutex};

#[derive(Clone)]
enum Step {
    Call(&'static str, Value),
    /// A tool AXIOM did not describe: with it on, the model loads it first.
    Load(&'static str),
    Say(&'static str),
}
use Step::{Call, Load, Say};

#[derive(Default)]
struct Script {
    steps: Mutex<VecDeque<Step>>,
    sent: Mutex<Vec<ChatRequest>>,
}

#[async_trait::async_trait]
impl Llm for Script {
    async fn chat(&self, req: ChatRequest, _: DeltaFn<'_>) -> anyhow::Result<ChatResponse> {
        let step = self.steps.lock().unwrap().pop_front().expect("the script has a step for every call");
        let mut sent = self.sent.lock().unwrap();
        sent.push(req);
        let mut message = Message::assistant("");
        let (name, args) = match step {
            Say(text) => return Ok(ChatResponse { message: Message::assistant(text), usage: Usage::default(), model: "scripted".into() }),
            Load(tool) => (LOAD_TOOLS, json!({"names": [tool]})),
            Call(name, args) => (name, args),
        };
        message.tool_calls = vec![ToolCall { id: format!("call_{}", sent.len()), kind: "function".into(), function: FunctionCall { name: name.into(), arguments: args.to_string() } }];
        Ok(ChatResponse { message, usage: Usage::default(), model: "scripted".into() })
    }
}

struct Run {
    sent: Vec<ChatRequest>,
    session: Session,
    agent: Agent,
}

async fn run(dir: &Path, axiom: AxiomConfig, turns: &[(&str, Vec<Step>)]) -> Run {
    let ws = dir.join("ws");
    std::fs::create_dir_all(&ws).unwrap();
    let on = axiom.tools_on();
    let steps = turns.iter().flat_map(|(_, s)| s.clone()).filter(|s| on || !matches!(s, Load(_))).collect();
    let llm = Arc::new(Script { steps: Mutex::new(steps), ..Default::default() });
    let store = Store::in_memory().unwrap();
    heron::risk_notice::accept_current(&store).unwrap();
    let mut cfg = Config { home: dir.join("home"), axiom, ..Default::default() };
    cfg.agent.auto_memory = false;
    // macOS refuses to run a shell command without its sandbox.
    if !cfg!(target_os = "macos") {
        cfg.agent.sandbox = "off".into();
    }
    cfg.ensure_home().unwrap();
    let agent = Agent {
        cfg: Arc::new(cfg),
        llm: llm.clone(),
        tools: Arc::new(ToolRegistry::builtin()),
        policy: Arc::new(Policy::new(Mode::Yolo, &[], &[])),
        approver: Arc::new(AllowAll),
        memory: Memory::new(store.clone(), None),
        store,
        workspace: ws,
        depth: 0,
        usage: Default::default(),
        token_limit: None,
        model_pin: None,
        takes_messages: false,
        seat: None,
        handed_to: vec![],
        handed: None,
        settings: None,
        beside: None,
    };
    let mut session = Session::create(&agent.store, "").unwrap();
    for (said, _) in turns {
        agent.run_turn(&mut session, said, &null_sink()).await.unwrap();
    }
    assert!(llm.steps.lock().unwrap().is_empty(), "the script was not finished");
    let sent = llm.sent.lock().unwrap().clone();
    Run { sent, session, agent }
}

fn off() -> AxiomConfig {
    AxiomConfig { enabled: false, ..Default::default() }
}

/// The request as the parts a prompt cache compares, in its order (tools, system, messages), each
/// with whether it is a breakpoint.
fn parts(req: &ChatRequest) -> Vec<(String, bool)> {
    let body = request_json("claude-sonnet-5.5", req, 1000, false);
    let mut blocks: Vec<Value> = vec![];
    for section in ["tools", "system"] {
        blocks.extend(body[section].as_array().into_iter().flatten().cloned());
    }
    for m in body["messages"].as_array().unwrap() {
        blocks.extend(m["content"].as_array().unwrap().iter().cloned());
    }
    let clock = regex::Regex::new(r"\d{4}-\d{2}-\d{2} \d{2}:\d{2}").unwrap();
    blocks
        .into_iter()
        .map(|mut b| {
            let mark = b.as_object_mut().unwrap().remove("cache_control").is_some();
            // The prompt says the time to the minute. A minute that starts in the middle of a run would
            // count as a cache miss for whichever of the two runs it falls in.
            (clock.replace_all(&b.to_string(), "2026-01-01 09:00").into_owned(), mark)
        })
        .collect()
}

/// (tokens sent, cost in full-price input tokens). The cost uses Anthropic's prompt-cache prices:
/// a cached token is read at a tenth and written at 1.25 times the input price.
fn cost(sent: &[ChatRequest]) -> (f64, f64) {
    let mut written: Vec<Vec<String>> = vec![];
    let (mut total, mut paid) = (0.0, 0.0);
    for req in sent {
        let parts = parts(req);
        let size = |r: std::ops::Range<usize>| parts[r].iter().map(|(t, _)| t.len()).sum::<usize>() as f64 / 4.0;
        let texts: Vec<String> = parts.iter().map(|(t, _)| t.clone()).collect();
        let read = written.iter().filter(|w| texts.starts_with(w)).map(Vec::len).max().unwrap_or(0);
        let marked = parts.iter().rposition(|(_, m)| *m).map_or(0, |i| i + 1).max(read);
        total += size(0..parts.len());
        paid += size(0..read) * 0.1 + size(read..marked) * 1.25 + size(marked..parts.len());
        written.extend(parts.iter().enumerate().filter(|(_, (_, m))| *m).map(|(i, _)| texts[..=i].to_vec()));
    }
    (total, paid)
}

fn source_files(ws: &Path) {
    std::fs::create_dir_all(ws).unwrap();
    let repo = Path::new(env!("CARGO_MANIFEST_DIR"));
    std::fs::copy(repo.join("src/store/tasks.rs"), ws.join("tasks.rs")).unwrap();
    std::fs::copy(repo.join("src/usage.rs"), ws.join("usage.rs")).unwrap();
}

fn read(path: &str, offset: u32, limit: u32) -> Step {
    Call("read_file", json!({"path": path, "offset": offset, "limit": limit}))
}

/// What the user says, and what the model then does.
type Turn = (&'static str, Vec<Step>);

fn work() -> Vec<(&'static str, Vec<Turn>)> {
    let noisy = "for i in $(seq 1 60); do printf '\\033[32mCompiling\\033[0m part %d\\r' $i; done; echo; for i in 1 2 3 4 5 6 7 8 9; do echo 'waiting for lock'; done; echo 'test result: ok. 12 passed'";
    vec![
        ("A greeting", vec![("hello", vec![Say("Hello.")])]),
        ("A quick question and a reminder", vec![
            ("remind me to call mum at 6", vec![Call("task_add", json!({"title": "Call mum"})), Say("Done.")]),
            ("thanks", vec![Say("You're welcome.")]),
        ]),
        ("A coding task over five messages", vec![
            ("how does the tasks file store a task?", vec![Call("list_dir", json!({"path": "."})), read("tasks.rs", 1, 60), Say("Like this.")]),
            ("and the usage figures?", vec![read("usage.rs", 1, 70), read("usage.rs", 90, 70), Say("Like this.")]),
            ("change the label of Economy", vec![read("usage.rs", 1, 70), Call("edit_file", json!({"path": "usage.rs", "old_string": "=> \"Economy\"", "new_string": "=> \"Saving\""})), Call("shell", json!({"command": noisy})), Say("Changed.")]),
            ("run it again", vec![Call("shell", json!({"command": noisy})), Say("Still passes.")]),
            ("good, what did you change?", vec![Say("The label.")]),
        ]),
        ("The same task, then a tool AXIOM did not foresee", vec![
            ("how does the tasks file store a task?", vec![Call("list_dir", json!({"path": "."})), read("tasks.rs", 1, 60), Say("Like this.")]),
            ("and the usage figures?", vec![read("usage.rs", 1, 70), read("usage.rs", 90, 70), Say("Like this.")]),
            ("put that somewhere I can project it", vec![Load("create_slides"), Call("create_slides", json!({"path": "a.pptx", "title": "A", "markdown": "# A\n\ntext"})), Say("Made it.")]),
        ]),
    ]
}

#[tokio::test]
async fn axiom_sends_fewer_tokens_for_the_same_work() {
    println!("{:<52} {:>9} {:>9} {:>6}   {:>9} {:>9} {:>6}", "", "off", "on", "less", "off, paid", "on, paid", "less");
    for (label, turns) in work() {
        let mut figures = vec![];
        for axiom in [off(), AxiomConfig::default()] {
            let dir = tempfile::tempdir().unwrap();
            source_files(&dir.path().join("ws"));
            figures.push(cost(&run(dir.path(), axiom, &turns).await.sent));
        }
        let (off, on) = (figures[0], figures[1]);
        let less = |a: f64, b: f64| 100.0 * (1.0 - b / a);
        println!("{label:<52} {:>9.0} {:>9.0} {:>5.0}%   {:>9.0} {:>9.0} {:>5.0}%", off.0, on.0, less(off.0, on.0), off.1, on.1, less(off.1, on.1));
        // An unforeseen tool costs a step of its own. It may cost more than it saves in that one case.
        if !label.contains("did not foresee") {
            assert!(on.0 < off.0 * 0.75, "{label}: {on:?} against {off:?}");
            assert!(on.1 < off.1, "{label} costs more with a prompt cache: {on:?} against {off:?}");
        }
    }
}

#[tokio::test]
async fn a_tool_that_was_only_named_can_be_loaded_and_used() {
    let dir = tempfile::tempdir().unwrap();
    let r = run(dir.path(), AxiomConfig::default(), &[("put that somewhere I can project it", vec![Load("create_slides"), Call("create_slides", json!({"path": "a.pptx", "title": "A", "markdown": "# A\n\ntext"})), Say("ok")])]).await;
    let described = |i: usize| r.sent[i].tools.iter().any(|t| t["function"]["name"] == "create_slides");
    assert!(!described(0) && described(1) && described(2));
    assert!(dir.path().join("ws/a.pptx").exists());
}

#[tokio::test]
async fn an_unloaded_tool_still_runs_through_the_same_gate() {
    let dir = tempfile::tempdir().unwrap();
    let r = run(dir.path(), AxiomConfig::default(), &[("hi", vec![Call("save_skill", json!({"name": "x", "description": "d", "instructions": "c"})), Say("ok")])]).await;
    let log = r.agent.store.audit_log(10).unwrap();
    let log = serde_json::to_string(&log).unwrap();
    assert!(log.contains("save_skill"), "the call is in the activity log: {log}");
    // It was decided by the gate, not turned away as an incomplete call.
    assert!(log.contains(r#""decision":"allowed""#) && !log.contains("not-run"), "the call reached the gate: {log}");
}

#[tokio::test]
async fn older_results_move_to_the_store_and_can_be_read_back() {
    let dir = tempfile::tempdir().unwrap();
    source_files(&dir.path().join("ws"));
    let turns = [
        ("look", vec![read("usage.rs", 1, 50), read("usage.rs", 60, 50), read("tasks.rs", 1, 50), read("tasks.rs", 51, 40), Say("a")]),
        ("next", vec![Say("b")]),
        ("and", vec![Say("c")]),
    ];
    let r = run(dir.path(), AxiomConfig::default(), &turns).await;
    let results = |i: usize| r.sent[i].messages.iter().filter(|m| m.role == "tool").map(|m| m.text().to_string()).collect::<Vec<_>>();
    let full = results(4);
    assert!(full.iter().all(|t| !t.contains(PREVIEW_HEADER)), "nothing moves while the request runs");
    assert_eq!(results(5), full, "nor for the follow-up right after it");
    let later = results(6);
    let moved = later.iter().position(|t| t.contains(PREVIEW_HEADER)).expect("the third request sends previews");
    let handle = heron::context_arch::preview_handle(&later[moved]).unwrap();
    assert_eq!(heron::context_arch::read_body(&r.agent.cfg.home, &r.session.id, handle).unwrap(), full[moved], "the store holds every byte");
    assert_eq!(r.agent.store.load_messages(&r.session.id).unwrap(), r.session.messages, "the saved conversation is the one in use");
    assert!(ledger::on(&r.agent.store, &heron::usage::day_key(chrono::Local::now().date_naive())).history > 0);
}

#[tokio::test]
async fn switched_off_every_tool_is_described_and_results_are_left_alone() {
    let dir = tempfile::tempdir().unwrap();
    let noisy = json!({"command": "printf 'a\\na\\na\\na\\na\\n'"});
    let turns = [("hi", vec![Call("shell", noisy), Say("ok")])];
    let r = run(dir.path(), off(), &turns).await;
    let names: Vec<_> = r.sent[0].tools.iter().map(|t| t["function"]["name"].as_str().unwrap().to_string()).collect();
    // Offered only when there is another computer, and on a call held on a phone.
    let elsewhere = [heron::computers::TOOL, heron::tools::show_card::TOOL];
    assert!(r.agent.tools.names().iter().all(|n| names.contains(n) || elsewhere.contains(&n.as_str())) && !names.contains(&LOAD_TOOLS.to_string()));
    assert!(r.session.messages.iter().any(|m| m.role == "tool" && m.text().contains("a\na\na\na\na")));
    assert_eq!(ledger::on(&r.agent.store, &heron::usage::day_key(chrono::Local::now().date_naive())), Default::default());
}

#[tokio::test]
async fn an_automation_gets_the_output_as_the_tool_wrote_it() {
    let dir = tempfile::tempdir().unwrap();
    let r = run(dir.path(), AxiomConfig::default(), &[("hi", vec![Say("ok")])]).await;
    let ctx = r.agent.tool_ctx(&r.session.id);
    let out = r.agent.call_tool(&ctx, "shell", &json!({"command": "printf 'a\\na\\na\\na\\na\\n'"})).await;
    assert!(matches!(&out, Ok(t) if t.contains("a\na\na\na\na")), "the repeated lines are kept");
}

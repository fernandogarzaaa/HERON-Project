use super::*;
use crate::agent::tests::agent_with;
use crate::agent::{null_sink, Agent, Session};
use crate::llm::{ChatResponse, DeltaFn, Llm, Message, ScriptedLlm};
use crate::permissions::{AllowAll, Approval, ApprovalRequest, Approver, Mode, Policy};
use crate::tools::{Tool, ToolCtx, ToolRegistry};
use anyhow::Result;
use serde_json::json;
use std::sync::atomic::{AtomicUsize, Ordering::SeqCst};
use std::time::Duration;

type Answer = Box<dyn Fn(&str, usize) -> Result<Message> + Send + Sync>;

/// Answers by what is asked: the task, and how many results are in. Each call takes a while, so that
/// calls made at the same time overlap.
struct Model {
    answer: Answer,
    now: AtomicUsize,
    most: AtomicUsize,
    requests: Mutex<Vec<ChatRequest>>,
    usage: fn(&str) -> Usage,
}

fn model(answer: impl Fn(&str, usize) -> Result<Message> + Send + Sync + 'static) -> Arc<Model> {
    Arc::new(Model { answer: Box::new(answer), now: AtomicUsize::new(0), most: AtomicUsize::new(0), requests: Default::default(), usage: |_| Usage { prompt_tokens: 1, completion_tokens: 1, ..Default::default() } })
}

impl Model {
    fn most(&self) -> usize {
        self.most.load(SeqCst)
    }
}

#[async_trait::async_trait]
impl Llm for Model {
    async fn chat(&self, req: ChatRequest, _: DeltaFn<'_>) -> Result<ChatResponse> {
        let task = req.messages.iter().find(|m| m.role == "user").unwrap().text().to_string();
        let results = req.messages.iter().filter(|m| m.role == "tool").count();
        self.requests.lock().unwrap().push(req);
        self.most.fetch_max(self.now.fetch_add(1, SeqCst) + 1, SeqCst);
        tokio::time::sleep(Duration::from_millis(50)).await;
        self.now.fetch_sub(1, SeqCst);
        // The turn's own words come first, and the task is in them.
        Ok(ChatResponse { message: (self.answer)(&task, results)?, usage: (self.usage)(&task), model: "m".into() })
    }
    fn billed_model(&self) -> Option<&str> {
        Some("m")
    }
}

fn calls(all: &[(&str, Value)]) -> Message {
    let mut out = Message::assistant("");
    for (i, (name, args)) in all.iter().enumerate() {
        let mut call = ScriptedLlm::tool_call(name, args.clone()).tool_calls.remove(0);
        call.id = format!("call{i}");
        out.tool_calls.push(call);
    }
    out
}

fn look(task: &str) -> (&'static str, Value) {
    (DELEGATE, json!({"task": task, "look_only": true}))
}

fn agent_on(model: &Arc<Model>, mode: Mode, approver: Arc<dyn Approver>, ws: &std::path::Path) -> Agent {
    let (mut agent, _) = agent_with(ScriptedLlm::new(vec![]), mode, approver, ws);
    agent.llm = model.clone();
    agent
}

async fn go(agent: &Agent) -> (Result<String>, Session) {
    let mut s = Session::create(&agent.store, "").unwrap();
    (agent.run_turn(&mut s, "go", &null_sink()).await, s)
}

fn results(s: &Session) -> Vec<String> {
    s.messages.iter().filter(|m| m.role == "tool").map(|m| m.text().to_string()).collect()
}

#[tokio::test]
async fn helpers_that_only_look_work_at_the_same_time_and_report_together() {
    let ws = tempfile::tempdir().unwrap();
    let model = model(|task, results| match (task, results) {
        (t, 0) if t.contains("go") => Ok(calls(&[look("part 1"), look("part 2"), look("part 3"), look("part 4"), look("part 5"), look("part 6")])),
        (t, _) if t.contains("go") => Ok(Message::assistant("all in")),
        (t, _) if t.contains("part 3") => anyhow::bail!("the line went dead"),
        (t, _) => Ok(Message::assistant(format!("found {t}"))),
    });
    let agent = agent_on(&model, Mode::Ask, Arc::new(AllowAll), ws.path());
    let (reply, s) = go(&agent).await;
    assert_eq!(reply.unwrap(), "all in");
    assert_eq!(model.most(), AT_ONCE, "four at once, and the others when a place is free");
    let got = results(&s);
    assert_eq!(got.len(), 6);
    for (i, text) in got.iter().enumerate() {
        let n = i + 1;
        if n == 3 {
            assert!(text.contains("failed") && text.contains("the line went dead"), "one that fails says so and stops no other: {text}");
        } else {
            assert!(text.contains(&format!("part {n}")), "each report belongs to its own task: {text}");
        }
    }
}

#[tokio::test]
async fn work_that_may_change_something_still_goes_one_after_another() {
    let ws = tempfile::tempdir().unwrap();
    for (sent, unwatched) in [(vec![(DELEGATE, json!({"task": "a"})), (DELEGATE, json!({"task": "b"}))], false), (vec![look("a"), (DELEGATE, json!({"task": "b"})), look("c")], false), (vec![look("a"), look("b")], true)] {
        let model = model(move |task, results| Ok(if task.contains("go") && results == 0 { calls(&sent) } else { Message::assistant("done") }));
        let mut agent = agent_on(&model, Mode::Ask, Arc::new(AllowAll), ws.path());
        agent.token_limit = unwatched.then_some(1_000_000);
        assert_eq!(go(&agent).await.0.unwrap(), "done");
        assert_eq!(model.most(), 1, "unwatched: {unwatched}");
    }
}

#[tokio::test]
async fn a_helper_that_only_looks_can_change_and_run_nothing() {
    let ws = tempfile::tempdir().unwrap();
    std::fs::write(ws.path().join("notes.txt"), "the notes").unwrap();
    let tried = [
        ("write_file", json!({"path": "new.txt", "content": "x"})),
        ("shell", json!({"command": "echo hi > new.txt"})),
        ("remember", json!({"content": "x"})),
        (crate::code_mode::RUN_PROGRAM, json!({"program": "return 1"})),
        (DELEGATE, json!({"task": "write new.txt"})),
        ("browser_read", json!({})),
        ("read_file", json!({"path": "notes.txt"})),
    ];
    let count = tried.len();
    let model = model(move |task, results| {
        Ok(match (task.contains("go"), results) {
            (true, 0) => calls(&[look("try it")]),
            (false, n) if n < count => calls(&tried[n..=n]),
            _ => Message::assistant("done"),
        })
    });
    // Nothing else would stop it: every mode's limits are off, and every question gets a yes.
    let mut agent = agent_on(&model, Mode::Yolo, Arc::new(AllowAll), ws.path());
    let mut cfg = (*agent.cfg).clone();
    cfg.agent.code_mode = true;
    cfg.axiom.enabled = false;
    agent.cfg = Arc::new(cfg);
    go(&agent).await.0.unwrap();
    assert!(!ws.path().join("new.txt").exists());
    let requests = model.requests.lock().unwrap();
    let helper: Vec<&ChatRequest> = requests.iter().filter(|r| r.messages[0].text().contains("look-only work")).collect();
    assert_eq!(helper.len(), count + 1);
    let offered: Vec<&str> = helper[0].tools.iter().map(|t| t["function"]["name"].as_str().unwrap()).collect();
    assert!(offered.contains(&"read_file") && offered.iter().all(|name| may_use(name)), "{offered:?}");
    let last: Vec<String> = helper[count].messages.iter().filter(|m| m.role == "tool").map(|m| m.text().to_string()).collect();
    assert!(last[..count - 1].iter().all(|text| text.contains("Permission denied") && text.contains("look-only")), "{last:?}");
    assert!(last[count - 1].contains("the notes"), "reading works: {last:?}");
}

#[test]
fn every_tool_on_the_list_exists() {
    let known = ToolRegistry::builtin().names();
    // These two are added by the app.
    let missing: Vec<&str> = TOOLS.into_iter().filter(|t| !known.iter().any(|k| k == t) && ![crate::my_files::READ_TOOL, crate::context_arch::READ_TOOL].contains(t)).collect();
    assert!(missing.is_empty(), "{missing:?}");
}

/// A search that sends words out and brings a page back.
struct Search;

#[async_trait::async_trait]
impl Tool for Search {
    fn name(&self) -> &str {
        "web_search"
    }
    fn description(&self) -> &str {
        "Search."
    }
    fn parameters(&self) -> Value {
        json!({"type": "object", "properties": {"query": {"type": "string"}}})
    }
    fn summary(&self, args: &Value) -> String {
        args["query"].as_str().unwrap_or_default().into()
    }
    fn risk(&self, _: &Value, _: &ToolCtx) -> Effect {
        Effect::NetworkEgress
    }
    fn untrusted_output(&self) -> bool {
        true
    }
    async fn call(&self, _: &Value, _: &ToolCtx) -> Result<String> {
        Ok("a page".into())
    }
}

/// Who the card names, what it asks, whether it says outside content is present, and who the office
/// shows asking.
type Card = (String, String, bool, Option<String>);

#[derive(Default)]
struct Asked {
    open: AtomicUsize,
    most: AtomicUsize,
    cards: Mutex<Vec<Card>>,
}

/// An owner who takes a moment to answer.
struct Owner(Arc<Asked>, String);

#[async_trait::async_trait]
impl Approver for Owner {
    fn live(&self) -> bool {
        true
    }
    fn for_bot(&self, name: &str) -> Option<Arc<dyn Approver>> {
        Some(Arc::new(Owner(self.0.clone(), name.into())))
    }
    async fn approve(&self, req: &ApprovalRequest) -> Approval {
        self.0.most.fetch_max(self.0.open.fetch_add(1, SeqCst) + 1, SeqCst);
        self.0.cards.lock().unwrap().push((self.1.clone(), req.summary.clone(), req.tainted, crate::agents::who_asks(&req.session_id)));
        tokio::time::sleep(Duration::from_millis(60)).await;
        self.0.open.fetch_sub(1, SeqCst);
        if req.summary.contains("Lux") { Approval::Deny(None) } else { Approval::Once }
    }
}

#[tokio::test]
async fn helpers_ask_one_after_another_each_in_its_own_name() {
    let ws = tempfile::tempdir().unwrap();
    let names = ["Mango", "Lux", "Pip"];
    let model = model(move |task, results| {
        Ok(match (names.iter().find(|n| task.contains(&format!("for {n}"))), results) {
            (None, 0) => calls(&names.map(|n| (DELEGATE, json!({"agent": n, "task": format!("for {n}"), "look_only": true})))),
            (Some(n), 0) => calls(&[("web_search", json!({"query": format!("{n} asks")}))]),
            _ => Message::assistant("done"),
        })
    });
    let asked = Arc::new(Asked::default());
    let mut agent = agent_on(&model, Mode::Ask, Arc::new(Owner(asked.clone(), "Heron".into())), ws.path());
    agent.policy = Arc::new(Policy::new(Mode::Ask, &[], &[]).with_ask(&["web_search:*".into()]));
    let mut tools = ToolRegistry::builtin();
    tools.register(Arc::new(Search));
    agent.tools = Arc::new(tools);
    for name in names {
        crate::agents::create(&agent.store, name, "You look things up.", "auto", vec![]).unwrap();
    }
    let (reply, s) = go(&agent).await;
    assert_eq!(reply.unwrap(), "done");
    assert_eq!(model.most(), 3, "they work at the same time");
    assert_eq!(asked.most.load(SeqCst), 1, "but one question is open at a time");
    let cards = asked.cards.lock().unwrap().clone();
    let card = |name: &str, outside| (name.to_string(), format!("{name} asks"), outside, Some(name.to_lowercase()));
    assert_eq!(cards, [card("Mango", false), card("Lux", true), card("Pip", true)], "a later card knows what an earlier search brought in");
    let searches: Vec<(String, String)> = agent.store.audit_log(50).unwrap().into_iter().filter(|a| a.tool == "web_search").map(|a| (a.args, a.decision)).collect();
    let decided = |name: &str| searches.iter().find(|(args, _)| args.contains(name)).unwrap().1.clone();
    assert_eq!(names.map(decided), ["approved", "denied-by-user", "approved"], "an answer counts for the one who asked");
    assert!(s.tainted.load(SeqCst) && results(&s).iter().all(|r| r.contains("untrusted_content")), "every report is marked once one of them read outside content");
    assert!(crate::agents::at_work(&s.id).is_empty() && crate::agents::who_asks(&s.id).is_none());
}

/// An agent on a paid model whose every answer to a helper costs a dollar, under a limit for the day.
fn paid(model: &Arc<Model>, limit: Option<f64>, ws: &std::path::Path) -> Agent {
    let mut agent = agent_on(model, Mode::Ask, Arc::new(AllowAll), ws);
    let mut cfg = (*agent.cfg).clone();
    (cfg.llm.provider, cfg.llm.base_url, cfg.llm.model, cfg.llm.max_tokens) = ("http".into(), "https://models.invalid/v1".into(), "m".into(), 1_000_000);
    agent.cfg = Arc::new(cfg);
    crate::spending::change(&agent.store, serde_json::from_value(json!({"day": limit, "prices": {"m": {"input": 0.0, "output": 1.0}}})).unwrap()).unwrap();
    let metered = crate::llm::SwappableLlm::new(model.clone());
    metered.meter(agent.store.clone());
    agent.llm = Arc::new(metered);
    agent
}

#[tokio::test]
async fn helpers_together_pass_a_spending_limit_by_no_more_than_one_would() {
    let ws = tempfile::tempdir().unwrap();
    for (limit, at_once, answered) in [(None, 3, 3), (Some(10.0), 3, 3), (Some(2.5), 2, 3), (Some(1.0), 1, 1)] {
        let model = Arc::new(Model {
            usage: |task| Usage { prompt_tokens: 1, completion_tokens: if task.contains("go") { 1 } else { 1_000_000 }, ..Default::default() },
            ..Arc::into_inner(model(|task, results| Ok(if task.contains("go") && results == 0 { calls(&[look("a"), look("b"), look("c")]) } else { Message::assistant("done") }))).unwrap()
        });
        let agent = paid(&model, limit, ws.path());
        let (_, s) = go(&agent).await;
        assert_eq!(model.most(), at_once, "limit {limit:?}");
        let helped = model.requests.lock().unwrap().iter().filter(|r| r.messages[0].text().contains("look-only work")).count();
        assert_eq!(helped, answered, "limit {limit:?}: {:?}", results(&s));
        if answered < 3 {
            assert_eq!(results(&s).iter().filter(|r| r.contains("spending limit")).count(), 3 - answered, "{:?}", results(&s));
        }
    }
}

#[tokio::test]
async fn stopping_the_turn_stops_every_helper() {
    let ws = tempfile::tempdir().unwrap();
    let model = model(|task, results| {
        Ok(match (task.contains("go"), results) {
            (true, 0) => calls(&[look("a"), look("b"), look("c")]),
            _ => calls(&[("list_dir", json!({"path": "."}))]),
        })
    });
    let agent = agent_on(&model, Mode::Ask, Arc::new(AllowAll), ws.path());
    let turn = tokio::time::timeout(Duration::from_millis(80), go(&agent)).await;
    assert!(turn.is_err() && model.now.load(SeqCst) == 3, "stopped while all three were at work");
    let before = model.requests.lock().unwrap().len();
    tokio::time::sleep(Duration::from_millis(200)).await;
    assert_eq!(model.requests.lock().unwrap().len(), before);
}

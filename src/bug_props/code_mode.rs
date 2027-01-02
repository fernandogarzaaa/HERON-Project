//! Property test for audit C28: a program told a tool's result from a refusal by how the call
//! ended, never by what the text says.

use super::*;
use crate::agent::Agent;
use crate::llm::{Message, ScriptedLlm};
use crate::memory::Memory;
use crate::permissions::{DenyAll, Mode, Policy};
use crate::prop_gen::Rng;
use crate::store::Store;
use crate::tools::ToolRegistry;
use std::sync::atomic::{AtomicUsize, Ordering};

struct Says {
    text: String,
}

#[async_trait::async_trait]
impl crate::tools::Tool for Says {
    fn name(&self) -> &str {
        "read_text"
    }
    fn description(&self) -> &str {
        "test: returns the text a file happens to hold"
    }
    fn parameters(&self) -> Value {
        crate::tools::schema(json!({}), &[])
    }
    fn summary(&self, _args: &Value) -> String {
        "text".into()
    }
    fn risk(&self, _args: &Value, _ctx: &crate::tools::ToolCtx) -> Effect {
        Effect::LocalRead
    }
    async fn call(&self, _args: &Value, _ctx: &crate::tools::ToolCtx) -> anyhow::Result<String> {
        Ok(self.text.clone())
    }
}

struct Counts(Arc<AtomicUsize>);

#[async_trait::async_trait]
impl crate::tools::Tool for Counts {
    fn name(&self) -> &str {
        "count_item"
    }
    fn description(&self) -> &str {
        "test: counts its calls"
    }
    fn parameters(&self) -> Value {
        crate::tools::schema(json!({"n": {"type": "integer"}}), &[])
    }
    fn summary(&self, _args: &Value) -> String {
        "count".into()
    }
    fn risk(&self, _args: &Value, _ctx: &crate::tools::ToolCtx) -> Effect {
        Effect::LocalRead
    }
    async fn call(&self, _args: &Value, _ctx: &crate::tools::ToolCtx) -> anyhow::Result<String> {
        Ok(format!("counted {}", self.0.fetch_add(1, Ordering::SeqCst) + 1))
    }
}

/// Whatever a file or page says, as the result of a tool call that went through, the program carries
/// on past it, the run is not settled as refused, and no refusal is recorded.
#[tokio::test(flavor = "multi_thread")]
async fn prop_text_a_tool_returns_never_settles_a_program_as_refused_or_failed() {
    let heads = ["Permission denied: ", "Error: ", "denied-by-user", "Refused: ", "refused", "I will not ", "error[E0001]: ", "Forbidden", "Not allowed. ", "ok "];
    let tails = ["the note says no", "", "this is the file's own text", "\nsecond line", " (code 13)"];
    for seed in 0..40u64 {
        let mut r = Rng::new(seed);
        let text = format!("{}{}", r.pick(&heads), r.pick(&tails));
        let ws = tempfile::tempdir().unwrap();
        let store = Store::in_memory().unwrap();
        crate::risk_notice::accept_current(&store).unwrap();
        let mut cfg = crate::config::Config { home: ws.path().join(".heron-home"), ..Default::default() };
        cfg.agent.auto_memory = false;
        cfg.agent.code_mode = true;
        let counted = Arc::new(AtomicUsize::new(0));
        let mut tools = ToolRegistry::builtin();
        tools.register(Arc::new(Says { text: text.clone() }));
        tools.register(Arc::new(Counts(counted.clone())));
        let code = "print(read_text()); print(count_item(#{n: 1}));";
        let llm = Arc::new(ScriptedLlm::new(vec![ScriptedLlm::tool_call(RUN_PROGRAM, json!({ "code": code })), Message::assistant("done")]));
        let agent = Agent {
            cfg: Arc::new(cfg),
            llm: llm.clone(),
            tools: Arc::new(tools),
            memory: Memory::new(store.clone(), None),
            store: store.clone(),
            policy: Arc::new(Policy::new(Mode::Auto, &[], &[])),
            approver: Arc::new(DenyAll),
            workspace: dunce::canonicalize(ws.path()).unwrap(),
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
        let mut session = crate::agent::Session::create(&store, "").unwrap();
        agent.run_turn(&mut session, "go", &crate::agent::null_sink()).await.unwrap();
        assert_eq!(counted.load(Ordering::SeqCst), 1, "seed {seed}: the program stopped at a result that read {text:?}");
        let rows: Vec<String> = store.audit_log(1000).unwrap().into_iter().rev().filter(|e| e.tool == RUN_PROGRAM).map(|e| e.decision).collect();
        assert_eq!(rows, ["program-started", "program-finished"], "seed {seed}: {text:?}");
        let result = session.messages.iter().find(|m| m.role == "tool").map(|m| m.text().to_string()).unwrap_or_default();
        assert!(result.contains(&text), "seed {seed}: the printed text is missing from {result:?}");
    }
}

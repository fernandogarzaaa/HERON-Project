//! Trace capture from a real agent turn, with secrets kept out of the recording.

use heron::agent::{Agent, Session};
use heron::config::Config;
use heron::llm::{Message, ScriptedLlm};
use heron::memory::Memory;
use heron::permissions::{Approval, ApprovalRequest, Approver, Mode, Policy};
use heron::store::Store;
use heron::tools::ToolRegistry;
use std::sync::Arc;

struct AllowAll;

#[async_trait::async_trait]
impl Approver for AllowAll {
    async fn approve(&self, _req: &ApprovalRequest) -> Approval {
        Approval::Once
    }
    fn live(&self) -> bool {
        true
    }
}

#[tokio::test]
async fn a_scripted_turn_leaves_a_redacted_trace() {
    let dir = tempfile::tempdir().unwrap();
    let ws = dir.path().join("ws");
    std::fs::create_dir_all(&ws).unwrap();
    std::fs::write(ws.join("note.txt"), "hello").unwrap();
    let store = Store::in_memory().unwrap();
    heron::risk_notice::accept_current(&store).unwrap();
    let mut cfg = Config { home: dir.path().join("home"), ..Default::default() };
    cfg.agent.auto_memory = false;
    cfg.ensure_home().unwrap();
    let llm = Arc::new(ScriptedLlm::new(vec![
        ScriptedLlm::tool_call("read_file", serde_json::json!({"path": "note.txt", "api_key": "sk-abcdefghijklmnopqrstuvwxyz1234"})),
        Message::assistant("done"),
    ]));
    let agent = Agent {
        cfg: Arc::new(cfg),
        llm,
        tools: Arc::new(ToolRegistry::builtin()),
        memory: Memory::new(store.clone(), None),
        store: store.clone(),
        policy: Arc::new(Policy::new(Mode::Yolo, &[], &[])),
        approver: Arc::new(AllowAll),
        workspace: dunce::canonicalize(&ws).unwrap(),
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
    let mut session = Session::create(&store, "debug").unwrap();
    agent.run_turn(&mut session, "read the note", &heron::agent::null_sink()).await.unwrap();

    let listed = heron::trace::list(&store).unwrap();
    assert!(!listed.is_empty(), "the turn should open a trace");
    let id = listed[0]["id"].as_str().unwrap();
    let rec = heron::trace::get(&store, id).unwrap().expect("trace");
    assert_eq!(rec.status, "done");
    assert!(rec.steps.iter().any(|s| s.kind == "llm_response"), "{:?}", rec.steps.iter().map(|s| &s.kind).collect::<Vec<_>>());
    assert!(rec.steps.iter().any(|s| s.kind == "tool_result" || s.kind == "policy"), "{:?}", rec.steps);
    let dumped = serde_json::to_string(&rec).unwrap();
    assert!(!dumped.contains("sk-abcdefghijklmnopqrstuvwxyz1234"), "{dumped}");
    let otlp = heron::trace::otel::to_otlp(&rec).to_string();
    assert!(otlp.contains("gen_ai.operation.name"));
    assert!(!otlp.contains("sk-abcdefghijklmnopqrstuvwxyz1234"));
}

#[test]
fn default_export_endpoint_is_off() {
    assert!(heron::trace::otel::export_endpoint("").is_none());
}

fn agent_for(store: Store, ws: std::path::PathBuf, cfg: Config, llm: Arc<dyn heron::llm::Llm>) -> Agent {
    Agent {
        cfg: Arc::new(cfg),
        llm,
        tools: Arc::new(ToolRegistry::builtin()),
        memory: Memory::new(store.clone(), None),
        store,
        policy: Arc::new(Policy::new(Mode::Yolo, &[], &[])),
        approver: Arc::new(AllowAll),
        workspace: dunce::canonicalize(&ws).unwrap(),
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
    }
}

fn assert_absent(hay: &str, secret: &str) {
    assert!(!hay.contains(secret), "{secret} leaked into {hay}");
}

#[tokio::test]
async fn traces_and_otlp_previews_keep_secrets_out() {
    let dir = tempfile::tempdir().unwrap();
    let ws = dir.path().join("ws");
    std::fs::create_dir_all(&ws).unwrap();
    std::fs::write(ws.join("creds.json"), r#"{"password": "correcthorsebattery"}"#).unwrap();
    std::fs::write(ws.join(".env"), "DB_PASSWORD: hunter2hunter2\nDB_PASSWORD=hunter2hunter2\n").unwrap();
    let store = Store::in_memory().unwrap();
    heron::risk_notice::accept_current(&store).unwrap();
    let mut cfg = Config { home: dir.path().join("home"), ..Default::default() };
    cfg.agent.auto_memory = false;
    cfg.ensure_home().unwrap();
    let llm = Arc::new(ScriptedLlm::new(vec![
        ScriptedLlm::tool_call("read_file", serde_json::json!({"path": "creds.json", "password": "argsecretvalue"})),
        ScriptedLlm::tool_call("read_file", serde_json::json!({"path": ".env"})),
        Message::assistant("done"),
    ]));
    let agent = agent_for(store.clone(), ws, cfg, llm);
    let mut session = Session::create(&store, "debug").unwrap();
    agent.run_turn(&mut session, "read the files", &heron::agent::null_sink()).await.unwrap();

    let listed = heron::trace::list(&store).unwrap();
    let id = listed[0]["id"].as_str().unwrap();
    let rec = heron::trace::get(&store, id).unwrap().expect("trace");
    let dumped = serde_json::to_string(&rec).unwrap();
    let otlp = heron::trace::otel::to_otlp(&rec).to_string();
    for secret in ["correcthorsebattery", "hunter2hunter2", "argsecretvalue"] {
        assert_absent(&dumped, secret);
        assert_absent(&otlp, secret);
    }
    assert!(dumped.contains("[not recorded:"), "sensitive .env read should be withheld: {dumped}");
    let kv = store.kv_get(&format!("trace:{id}")).unwrap();
    for secret in ["correcthorsebattery", "hunter2hunter2", "argsecretvalue"] {
        assert_absent(&kv, secret);
    }
}

#[tokio::test]
async fn large_tool_output_is_redacted_before_any_preview_clip() {
    let dir = tempfile::tempdir().unwrap();
    let ws = dir.path().join("ws");
    std::fs::create_dir_all(&ws).unwrap();
    let mut body = String::from("notes before the secrets\n");
    body.push_str("DB_PASSWORD=\"correct horse battery\"\n");
    body.push_str("Authorization: Bearer abcdefghijklmnopqrstuvwxyz\n");
    body.push_str("{'token': 'errorsecretvalue'}\n");
    body.push_str("{\"cookie\": \"sid=abc def ghi\"}\n");
    body.push_str("-----BEGIN RSA PRIVATE KEY-----\nMIIEowIBAAKCAQEA0secretpemmaterial\n");
    body.push_str(&"padding line to push this file over four kibibytes\n".repeat(120));
    assert!(body.len() > 4096, "{}", body.len());
    std::fs::write(ws.join("bulk.txt"), &body).unwrap();
    let store = Store::in_memory().unwrap();
    heron::risk_notice::accept_current(&store).unwrap();
    let mut cfg = Config { home: dir.path().join("home"), ..Default::default() };
    cfg.agent.auto_memory = false;
    cfg.ensure_home().unwrap();
    let llm = Arc::new(ScriptedLlm::new(vec![
        ScriptedLlm::tool_call("read_file", serde_json::json!({"path": "bulk.txt"})),
        Message::assistant("done"),
    ]));
    let agent = agent_for(store.clone(), ws, cfg, llm);
    let mut session = Session::create(&store, "debug").unwrap();
    agent.run_turn(&mut session, "read the bulk file", &heron::agent::null_sink()).await.unwrap();

    let listed = heron::trace::list(&store).unwrap();
    let id = listed[0]["id"].as_str().unwrap();
    let rec = heron::trace::get(&store, id).unwrap().expect("trace");
    let dumped = serde_json::to_string(&rec).unwrap();
    let otlp = heron::trace::otel::to_otlp(&rec).to_string();
    let kv = store.kv_get(&format!("trace:{id}")).unwrap();
    for secret in ["correct horse battery", "abcdefghijklmnopqrstuvwxyz", "errorsecretvalue", "sid=abc def ghi", "secretpemmaterial"] {
        assert_absent(&dumped, secret);
        assert_absent(&otlp, secret);
        assert_absent(&kv, secret);
    }
}


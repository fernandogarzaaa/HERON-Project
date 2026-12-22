//! Audit D4: a slow model proposal must not leave the client with a timeout and no draft. The
//! route answers within its bound; the proposal finishes on its own and the draft is listed.

use async_trait::async_trait;
use heron::app::App;
use heron::config::Config;
use heron::llm::{ChatRequest, ChatResponse, DeltaFn, Llm, Message, ScriptedLlm};
use heron::store::Store;
use serde_json::{json, Value};
use std::sync::Arc;
use std::time::{Duration, Instant};

struct Slow(ScriptedLlm, Duration);

#[async_trait]
impl Llm for Slow {
    async fn chat(&self, req: ChatRequest, on_delta: DeltaFn<'_>) -> anyhow::Result<ChatResponse> {
        tokio::time::sleep(self.1).await;
        self.0.chat(req, on_delta).await
    }
}

async fn call(http: &reqwest::Client, base: &str, method: &str, path: &str, body: Option<Value>) -> (u16, Value) {
    let url = format!("{base}/api{path}");
    let req = if method == "GET" { http.get(&url) } else { http.post(&url) }.header("x-heron-token", "t");
    let req = match body { Some(b) => req.json(&b), None => req };
    let resp = req.send().await.unwrap();
    (resp.status().as_u16(), resp.json().await.unwrap_or(Value::Null))
}

#[tokio::test]
async fn a_slow_proposal_answers_in_time_and_the_draft_is_not_lost() {
    std::env::set_var("HERON_PLAN_WAIT_MS", "200");
    let dir = tempfile::tempdir().unwrap();
    let mut cfg = Config { home: dir.path().join("home"), ..Default::default() };
    cfg.llm.api_key_env = "HERON_TEST_NO_SUCH_KEY".into();
    cfg.agent.auto_memory = false;
    cfg.agent.ambient_context = false;
    std::fs::create_dir_all(dir.path().join("ws")).unwrap();
    let store = Store::open(&dir.path().join("home/heron.db")).unwrap();
    let plan = json!({"steps": [{"id": "read", "do": "tool", "tool": "read_file", "args": {"path": "a.txt"}}], "criteria": []});
    let llm = Arc::new(Slow(ScriptedLlm::new(vec![Message::assistant(plan.to_string())]), Duration::from_millis(1500)));
    let app = Arc::new(App::assemble(cfg, dir.path().join("ws"), store, llm).await.unwrap());
    heron::risk_notice::accept_current(&app.store).unwrap();
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let base = format!("http://{}", listener.local_addr().unwrap());
    let router = heron::server::router(app, "t".into());
    tokio::spawn(async move { axum::serve(listener, router).await.unwrap() });
    let http = reqwest::Client::new();

    let (_, task) = call(&http, &base, "POST", "/tasks", Some(json!({"title": "Slow plan"}))).await;
    let task = task["id"].as_i64().unwrap();
    let started = Instant::now();
    let (status, body) = call(&http, &base, "POST", &format!("/tasks/{task}/plan"), Some(json!({"project_id": null, "instruction": "read a.txt"}))).await;
    assert!(started.elapsed() < Duration::from_millis(1200), "the route answers within its bound, took {:?}", started.elapsed());
    assert_eq!(status, 202, "{body}");
    assert_eq!(body["status"], "proposing");
    assert_eq!(body["task_id"], task);

    let mut found = None;
    for _ in 0..100 {
        let (_, list) = call(&http, &base, "GET", &format!("/executions?task_id={task}"), None).await;
        if let Some(d) = list["executions"].as_array().and_then(|a| a.first()) {
            found = Some(d.clone());
            break;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    let draft = found.expect("the draft appears even though the client stopped waiting");
    assert_eq!(draft["phase"], "draft");
}

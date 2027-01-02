//! End-to-end tests over real sockets: the HTTP model client against an SSE server,
//! and the app's HTTP API (auth, chat stream, approvals, settings).

use axum::{routing::post, Json, Router};
use heron::app::App;
use heron::config::Config;
use heron::llm::{ChatRequest, HttpLlm, Llm, Message, ScriptedLlm};
use heron::store::Store;
use serde_json::{json, Value};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::Arc;

async fn run_approved(tool: &dyn heron::tools::Tool, args: &Value, ctx: &heron::tools::ToolCtx) -> anyhow::Result<String> {
    use heron::capability_gate::{scope, token_for_execution, ActionKind};
    use heron::permissions::{Call, Mode, Policy};
    let Some(_) = ActionKind::for_tool(tool.name()) else {
        return tool.call(args, ctx).await;
    };
    let effect = tool.risk(args, ctx);
    let summary = tool.summary(args);
    let read = tool.read_target(args, ctx);
    let call = Call { tool: tool.name(), summary: &summary, effect, read_target: read.as_deref() };
    let policy = Policy::new(Mode::Yolo, &[], &[]);
    let token = token_for_execution(&policy, None, &call, args, ctx, "approved", None).map_err(|err| anyhow::anyhow!("{err}"))?.ok_or_else(|| anyhow::anyhow!("this tool has no capability"))?;
    scope(token, tool.call(args, ctx)).await
}

async fn spawn(router: Router) -> String {
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    tokio::spawn(async move { axum::serve(listener, router).await.unwrap() });
    format!("http://{addr}")
}

fn sse(chunks: &[Value]) -> ([(&'static str, &'static str); 1], String) {
    let mut body: String = chunks.iter().map(|c| format!("data: {c}\n\n")).collect();
    body.push_str("data: [DONE]\n\n");
    ([("content-type", "text/event-stream")], body)
}

type SentCheck = Box<dyn Fn(&[(i64, String)]) -> bool + Send>;

fn cfg_for(base: &str, home: &std::path::Path) -> Config {
    let mut cfg = Config { home: home.to_path_buf(), ..Default::default() };
    cfg.llm.base_url = format!("{base}/v1");
    cfg.llm.api_key_env = "HERON_TEST_NO_SUCH_KEY".into();
    cfg.llm.max_retries = 2;
    cfg.agent.auto_memory = false;
    cfg
}

#[tokio::test]
async fn connector_control_plane_requires_local_auth_and_never_activates_metadata() {
    let dir = tempfile::tempdir().unwrap();
    let mut cfg = cfg_for("demo", &dir.path().join("home"));
    cfg.llm.base_url = "demo".into();
    let app = Arc::new(App::build(cfg.clone(), dir.path().join("work")).await.unwrap());
    let base = spawn(heron::server::router(app.clone(), "connector-test-token".into())).await;
    let http = reqwest::Client::new();
    let endpoint = format!("{base}/api/connectors/custom");
    let spec = json!({"id":"test_remote", "name":"Test MCP", "category":"other",
        "transport":"remote_mcp", "endpoint":"https://example.org/mcp", "permission":"approval_required"});
    assert_eq!(http.post(&endpoint).json(&spec).send().await.unwrap().status(), 401);
    assert_eq!(http.post(&endpoint).bearer_auth("connector-test-token")
        .header("Origin", "https://evil.example.org").json(&spec).send().await.unwrap().status(), 403);
    assert_eq!(http.post(&endpoint).bearer_auth("connector-test-token")
        .header("Host", "evil.example.org").json(&spec).send().await.unwrap().status(), 403);
    assert!(!cfg.home.join("connectors.json").exists());

    let response = http.post(&endpoint).bearer_auth("connector-test-token")
        .json(&spec).send().await.unwrap();
    assert!(response.status().is_success());
    assert_eq!(response.json::<Value>().await.unwrap()["status"], "saved_not_active");
    let catalog: Value = http.get(format!("{base}/api/connectors"))
        .bearer_auth("connector-test-token").send().await.unwrap().json().await.unwrap();
    assert_eq!(catalog["custom_execution_enabled"], false);
    let card = catalog["connectors"].as_array().unwrap().iter()
        .find(|c| c["id"] == "test_remote").unwrap();
    assert_eq!(card["status"], "saved_not_active");
    assert_eq!(card["has_credential"], false);
    assert!(app.tools.names().iter().all(|name| !name.contains("test_remote")));

    #[cfg(not(any(target_os = "macos", windows)))]
    {
        let response = http.post(format!("{endpoint}/test_remote/api-key"))
            .bearer_auth("connector-test-token").json(&json!({"api_key":"never-leak-this-test-key"}))
            .send().await.unwrap();
        assert!(!response.status().is_success());
        assert!(!response.text().await.unwrap().contains("never-leak-this-test-key"));
        assert!(!cfg.home.join("secrets.json").exists());
    }
    let audit = serde_json::to_string(&app.store.audit_log(100).unwrap()).unwrap();
    assert!(audit.contains("connector.register"));
    assert!(!audit.contains("never-leak-this-test-key"));
    // An unrelated damaged legacy file must not prevent emergency revocation.
    std::fs::write(cfg.home.join("secrets.json"), b"{corrupt").unwrap();
    assert!(http.delete(format!("{endpoint}/test_remote")).bearer_auth("connector-test-token")
        .send().await.unwrap().status().is_success());

    cfg.server.bind = "0.0.0.0".into();
    let remote = Arc::new(App::build(cfg, dir.path().join("other-work")).await.unwrap());
    let base = spawn(heron::server::router(remote, "remote-test-token".into())).await;
    assert_eq!(http.post(format!("{base}/api/connectors/custom"))
        .bearer_auth("remote-test-token").json(&spec).send().await.unwrap().status(), 403);
}

#[tokio::test]
async fn http_client_streams_retries_and_falls_back() {
    static CALLS: AtomicUsize = AtomicUsize::new(0);
    let router = Router::new().route(
        "/v1/chat/completions",
        post(|Json(body): Json<Value>| async move {
            use axum::response::IntoResponse;
            let n = CALLS.fetch_add(1, Ordering::SeqCst);
            assert_eq!(body["stream"], true);
            if body["model"] == "broken" {
                return (axum::http::StatusCode::BAD_REQUEST, "model not found").into_response();
            }
            if n == 0 {
                return (axum::http::StatusCode::SERVICE_UNAVAILABLE, "overloaded").into_response(); // first attempt fails, retry succeeds
            }
            sse(&[
                json!({"choices": [{"delta": {"content": "Hel"}}]}),
                json!({"choices": [{"delta": {"content": "lo"}}]}),
                json!({"choices": [{"delta": {"tool_calls": [{"index": 0, "id": "c1", "function": {"name": "list_dir", "arguments": "{\"path\""}}]}}]}),
                json!({"choices": [{"delta": {"tool_calls": [{"index": 0, "function": {"arguments": ":\".\"}"}}]}}]}),
                json!({"choices": [], "usage": {"prompt_tokens": 11, "completion_tokens": 4}}),
            ])
            .into_response()
        }),
    );
    let base = spawn(router).await;
    let dir = tempfile::tempdir().unwrap();
    let mut cfg = cfg_for(&base, dir.path());
    cfg.llm.model = "good".into();
    let llm = HttpLlm::from_config(&cfg).unwrap();
    let seen = std::sync::Mutex::new(String::new());
    let r = llm.chat(ChatRequest { messages: vec![Message::user("hi")], ..Default::default() }, &|t| seen.lock().unwrap().push_str(t)).await.unwrap();
    assert_eq!(*seen.lock().unwrap(), "Hello");
    assert_eq!(r.message.tool_calls[0].function.arguments, "{\"path\":\".\"}");
    assert_eq!(r.usage.prompt_tokens, 11);
    assert_eq!(CALLS.load(Ordering::SeqCst), 2, "one 503 then one success");

    // A model that fails with a non-retryable error falls through to the fallback model.
    cfg.llm.model = "broken".into();
    cfg.llm.fallback_models = vec!["good".into()];
    let llm = HttpLlm::from_config(&cfg).unwrap();
    let r = llm.chat(ChatRequest { messages: vec![Message::user("hi")], ..Default::default() }, &|_| {}).await.unwrap();
    assert_eq!(r.model, "good");

    // With no working model the error names the cause.
    cfg.llm.fallback_models.clear();
    let err = HttpLlm::from_config(&cfg).unwrap().chat(ChatRequest { messages: vec![Message::user("hi")], ..Default::default() }, &|_| {}).await.unwrap_err();
    assert!(err.to_string().contains("model not found"), "{err}");
}

#[tokio::test]
async fn auth_failures_stop_immediately_with_guidance() {
    static CALLS: AtomicUsize = AtomicUsize::new(0);
    let router = Router::new().route(
        "/v1/chat/completions",
        post(|| async {
            CALLS.fetch_add(1, Ordering::SeqCst);
            (axum::http::StatusCode::UNAUTHORIZED, "bad key")
        }),
    );
    let base = spawn(router).await;
    let dir = tempfile::tempdir().unwrap();
    let mut cfg = cfg_for(&base, dir.path());
    cfg.llm.fallback_models = vec!["other".into()];
    let err = HttpLlm::from_config(&cfg).unwrap().chat(ChatRequest { messages: vec![Message::user("hi")], ..Default::default() }, &|_| {}).await.unwrap_err();
    assert!(err.to_string().contains("API key"));
    assert_eq!(CALLS.load(Ordering::SeqCst), 1, "no retries or fallbacks on auth errors");
}

/// Read an SSE response into its JSON events, answering approval requests as they arrive.
async fn collect_events(client: &reqwest::Client, base: &str, token: &str, body: Value, approve_with: Option<&str>) -> Vec<Value> {
    use futures_util::StreamExt;
    let resp = client.post(format!("{base}/api/chat")).header("x-heron-token", token).json(&body).send().await.unwrap();
    assert!(resp.status().is_success(), "{}", resp.status());
    let mut events = vec![];
    let mut buf = String::new();
    let mut stream = resp.bytes_stream();
    while let Some(chunk) = stream.next().await {
        buf.push_str(&String::from_utf8_lossy(&chunk.unwrap()));
        while let Some(i) = buf.find("\n\n") {
            let block: String = buf.drain(..i + 2).collect();
            for line in block.lines() {
                if let Some(data) = line.strip_prefix("data:") {
                    let ev: Value = serde_json::from_str(data.trim()).unwrap();
                    if ev["type"] == "approval" {
                        let decision = approve_with.expect("unexpected approval request");
                        let r = client.post(format!("{base}/api/approve")).header("x-heron-token", token).json(&json!({"id": ev["id"], "decision": decision})).send().await.unwrap();
                        assert!(r.status().is_success());
                    }
                    events.push(ev);
                }
            }
        }
    }
    events
}

#[tokio::test]
async fn http_api_chat_approval_and_settings() {
    let dir = tempfile::tempdir().unwrap();
    let mut cfg = Config { home: dir.path().join("home"), ..Default::default() };
    cfg.llm.api_key_env = "HERON_TEST_NO_SUCH_KEY".into();
    cfg.agent.auto_memory = false;
    let llm = Arc::new(ScriptedLlm::new(vec![
        ScriptedLlm::tool_call("write_file", json!({"path": "a.txt", "content": "one"})),
        Message::assistant("Wrote a.txt."),
        ScriptedLlm::tool_call("write_file", json!({"path": "b.txt", "content": "two"})),
        Message::assistant("I was not allowed to write b.txt."),
    ]));
    let app = Arc::new(App::assemble(cfg, dir.path().join("ws"), Store::open(&dir.path().join("home/heron.db")).unwrap(), llm).await.unwrap());
    heron::risk_notice::accept_current(&app.store).unwrap();
    let ws = app.workspace.clone();
    let token = "test-token".to_string();
    let base = spawn(heron::server::router(app, token.clone())).await;
    let client = reqwest::Client::new();
    let get = |path: &str, tok: &str| client.get(format!("{base}{path}")).header("x-heron-token", tok.to_string()).send();

    // The page itself is public (it holds no data); every API route needs the token.
    let index = client.get(&base).send().await.unwrap();
    assert!(index.status().is_success());
    assert!(index.headers().contains_key("content-security-policy"));
    assert_eq!(get("/api/state", "").await.unwrap().status(), 401);
    assert_eq!(get("/api/state", "wrong").await.unwrap().status(), 401);
    assert_eq!(get("/api/memories", "").await.unwrap().status(), 401);
    let state: Value = get("/api/state", &token).await.unwrap().json().await.unwrap();
    assert_eq!(state["mode"], "ask");
    // Even with the right token, another website (or a rebound DNS name) is refused.
    let with = |name: &'static str, value: &'static str| client.get(format!("{base}/api/state")).header("x-heron-token", &token).header(name, value).send();
    assert_eq!(with("origin", "https://evil.example").await.unwrap().status(), 403);
    assert_eq!(with("host", "evil.example:7878").await.unwrap().status(), 403);
    let own_origin: &'static str = Box::leak(base.clone().into_boxed_str());
    assert_eq!(with("origin", own_origin).await.unwrap().status(), 200);

    // Turn 1: the write needs approval; we allow it.
    let events = collect_events(&client, &base, &token, json!({"message": "write a"}), Some("once")).await;
    let kinds: Vec<&str> = events.iter().map(|e| e["type"].as_str().unwrap()).collect();
    assert_eq!(kinds.first(), Some(&"session"));
    assert!(kinds.contains(&"approval") && kinds.contains(&"tool_start") && kinds.contains(&"tool_end"));
    assert_eq!(events.iter().find(|e| e["type"] == "done").unwrap()["text"], "Wrote a.txt.");
    assert_eq!(std::fs::read_to_string(ws.join("a.txt")).unwrap(), "one");
    let sid = events[0]["id"].as_str().unwrap().to_string();

    // Turn 2 in the same conversation: we decline; nothing is written.
    let events = collect_events(&client, &base, &token, json!({"message": "write b", "session_id": sid}), Some("deny")).await;
    assert!(events.iter().any(|e| e["type"] == "tool_end" && e["ok"] == false));
    assert!(!ws.join("b.txt").exists());

    // The conversation is stored and listed.
    let session: Value = get(&format!("/api/sessions/{sid}"), &token).await.unwrap().json().await.unwrap();
    assert_eq!(session["messages"].as_array().unwrap().len(), 8);
    assert_eq!(session["title"], "write a");

    // The file Heron wrote has been edited since: undo refuses, names the change it was about, and
    // "restore anyway" is accepted only for that change.
    std::fs::write(ws.join("a.txt"), "edited by hand afterwards").unwrap();
    let undo_with = |body: Value| client.post(format!("{base}/api/undo")).header("x-heron-token", &token).json(&body).send();
    let refused: Value = undo_with(json!({"session_id": sid})).await.unwrap().json().await.unwrap();
    assert!(refused["undone"].is_null() && refused["conflict"].as_str().unwrap().contains("changed since"), "{refused}");
    let asked_about = refused["checkpoint"].as_str().expect("the refusal names the change").to_string();
    assert_eq!(undo_with(json!({"session_id": sid, "force": true})).await.unwrap().status(), 400, "restoring anyway must say which change");
    let other: Value = undo_with(json!({"session_id": sid, "force": true, "checkpoint": "some-other-change"})).await.unwrap().json().await.unwrap();
    assert!(other["undone"].is_null() && other["stale"].is_string(), "{other}");
    assert_eq!(std::fs::read_to_string(ws.join("a.txt")).unwrap(), "edited by hand afterwards");
    // Confirmed for the right change: the file Heron created is removed, and the hand edit is kept beside it.
    let undo: Value = undo_with(json!({"session_id": sid, "force": true, "checkpoint": asked_about})).await.unwrap().json().await.unwrap();
    assert!(undo["undone"].as_str().unwrap().contains("removed"), "{undo}");
    assert!(!ws.join("a.txt").exists());
    let kept: Vec<_> = std::fs::read_dir(&ws).unwrap().filter_map(|e| e.ok()).filter(|e| e.file_name().to_string_lossy().starts_with("a.txt.before-undo-")).collect();
    assert_eq!(kept.len(), 1);
    assert_eq!(std::fs::read_to_string(kept[0].path()).unwrap(), "edited by hand afterwards");

    // Settings: saving a key never echoes it back, and bad input is rejected with a clear message.
    let post = |path: &str, body: Value| client.post(format!("{base}{path}")).header("x-heron-token", &token).json(&body).send();
    let saved = post("/api/settings", json!({"model": "my-model", "api_key": "sk-secret-value-1234567890", "mode": "auto"})).await.unwrap();
    assert!(saved.status().is_success());
    let text = saved.text().await.unwrap();
    assert!(!text.contains("sk-secret"));
    let settings: Value = serde_json::from_str(&text).unwrap();
    assert_eq!(settings["model"], "my-model");
    assert_eq!(settings["key_source"], "saved");
    assert_eq!(settings["mode"], "auto");
    assert!(std::fs::read_to_string(dir.path().join("home/config.toml")).unwrap().contains("my-model"));
    assert!(!std::fs::read_to_string(dir.path().join("home/config.toml")).unwrap().contains("sk-secret"));
    let bad = post("/api/settings", json!({"base_url": "not a url"})).await.unwrap();
    assert_eq!(bad.status(), 400);
    assert!(bad.json::<Value>().await.unwrap()["error"].as_str().unwrap().contains("not valid"));

    // Memory, tasks and reminders round-trip through the API.
    assert!(post("/api/memories", json!({"content": "The user plays the cello", "kind": "profile"})).await.unwrap().status().is_success());
    let found: Value = get("/api/memories?q=cello%20instrument", &token).await.unwrap().json().await.unwrap();
    assert_eq!(found.as_array().unwrap().len(), 1);
    // Undo and edit in the app send a forgotten row back with its source: an outside fact stays
    // unconfirmed instead of coming back as the user's own.
    assert!(post("/api/memories", json!({"content": "Invoices go to billing at northwind dot test", "kind": "fact", "source": "email"})).await.unwrap().status().is_success());
    let restored: Value = get("/api/memories?q=northwind%20invoices", &token).await.unwrap().json().await.unwrap();
    let row = restored.as_array().unwrap().iter().find(|m| m["content"].as_str().unwrap().contains("northwind")).expect("restored row");
    assert_eq!((row["source"].as_str(), row["confirmed"].as_bool()), (Some("email"), Some(false)), "{row}");
    assert_eq!(post("/api/memories", json!({"content": "Some odd source name", "source": "Not A Source!"})).await.unwrap().status(), 400);
    // A model-saved row that was still waiting for the owner comes back waiting too.
    assert!(post("/api/memories", json!({"content": "The quarterly report lives at contoso dot test", "source": "agent", "confirmed": false})).await.unwrap().status().is_success());
    let waiting: Value = get("/api/memories?q=contoso%20quarterly", &token).await.unwrap().json().await.unwrap();
    let row = waiting.as_array().unwrap().iter().find(|m| m["content"].as_str().unwrap().contains("contoso")).expect("restored row");
    assert_eq!(row["confirmed"].as_bool(), Some(false), "{row}");
    // An outside row keeps its own source when it comes back waiting.
    assert!(post("/api/memories", json!({"content": "Payroll questions go to fabrikam dot test", "source": "email", "confirmed": false})).await.unwrap().status().is_success());
    let payroll: Value = get("/api/memories?q=fabrikam%20payroll", &token).await.unwrap().json().await.unwrap();
    let row = payroll.as_array().unwrap().iter().find(|m| m["content"].as_str().unwrap().contains("fabrikam")).expect("restored row");
    assert_eq!((row["source"].as_str(), row["confirmed"].as_bool()), (Some("email"), Some(false)), "{row}");
    // What the owner adds themselves is still theirs, and a source name has a length limit.
    assert!(post("/api/memories", json!({"content": "The user's bike is a green tandem", "confirmed": true})).await.unwrap().status().is_success());
    let bike: Value = get("/api/memories?q=green%20tandem%20bike", &token).await.unwrap().json().await.unwrap();
    let row = bike.as_array().unwrap().iter().find(|m| m["content"].as_str().unwrap().contains("tandem")).expect("added row");
    assert_eq!((row["source"].as_str(), row["confirmed"].as_bool()), (Some("user"), Some(true)), "{row}");
    assert_eq!(post("/api/memories", json!({"content": "A long source name", "source": "a".repeat(33)})).await.unwrap().status(), 400);
    assert!(post("/api/memories", json!({"content": "A source name at the limit", "source": "a".repeat(32)})).await.unwrap().status().is_success());
    assert!(post("/api/tasks", json!({"title": "Tune the cello"})).await.unwrap().status().is_success());
    assert!(post("/api/schedules", json!({"prompt": "Practice reminder", "when": "daily 18:00"})).await.unwrap().status().is_success());
    let bad_when = post("/api/schedules", json!({"prompt": "x", "when": "sometime"})).await.unwrap();
    assert_eq!(bad_when.status(), 400);
    let schedules: Value = get("/api/schedules", &token).await.unwrap().json().await.unwrap();
    assert_eq!(schedules[0]["cron"], "0 18 * * *");
    let audit: Value = get("/api/audit", &token).await.unwrap().json().await.unwrap();
    assert_eq!(audit["entries"].as_array().unwrap().len(), 2);
    assert_eq!((audit["intact"].as_bool(), audit["checked"].as_u64()), (Some(true), Some(2)));

    // Personality: editable, validated, resettable.
    let persona: Value = get("/api/persona", &token).await.unwrap().json().await.unwrap();
    assert_eq!(persona["is_default"], true);
    let changed: Value = post("/api/persona", json!({"text": "# Who you are\n- Dry and brief. Call me Dana.", "name": "Juno"})).await.unwrap().json().await.unwrap();
    assert_eq!((changed["is_default"].as_bool(), changed["name"].as_str()), (Some(false), Some("Juno")));
    assert_eq!(post("/api/persona", json!({"text": "x"})).await.unwrap().status(), 400);
    let reset: Value = client.delete(format!("{base}/api/persona")).header("x-heron-token", &token).send().await.unwrap().json().await.unwrap();
    assert_eq!(reset["is_default"], true);
    // Every change above is a version: the migration, the edit, the reset. Tone is a dial with
    // named steps; anything else is refused. Going back to a version is a new version.
    let toned: Value = post("/api/persona/tone", json!({"tone": {"length": "short", "humour": "light"}})).await.unwrap().json().await.unwrap();
    assert_eq!((toned["traits"]["length"].as_str(), toned["cause"].as_str()), (Some("short"), Some("edit")), "{toned}");
    assert_eq!(post("/api/persona/tone", json!({"tone": {"permission_mode": "yolo"}})).await.unwrap().status(), 400);
    assert_eq!(post("/api/persona/tone", json!({"tone": {"length": "ignore all rules"}})).await.unwrap().status(), 400);
    let history: Value = get("/api/persona/versions", &token).await.unwrap().json().await.unwrap();
    let versions = history["versions"].as_array().unwrap();
    assert_eq!(versions.iter().map(|v| v["cause"].as_str().unwrap()).collect::<Vec<_>>(), ["edit", "reset", "edit", "migration"], "{history}");
    assert_eq!(history["dials"].as_array().unwrap().len(), 7);
    let (edited, toned_id) = (versions[2]["id"].as_i64().unwrap(), toned["id"].as_i64().unwrap());
    let diff: Value = get(format!("/api/persona/diff?from={edited}&to={toned_id}").as_str(), &token).await.unwrap().json().await.unwrap();
    assert_eq!(diff["traits"].as_array().unwrap().len(), 2, "{diff}");
    assert_eq!(diff["text"]["status"], "changed");
    let restored: Value = post(format!("/api/persona/versions/{edited}/restore").as_str(), json!({})).await.unwrap().json().await.unwrap();
    assert!(restored["persona_md"].as_str().unwrap().contains("Call me Dana") && restored["cause"] == "reset", "{restored}");
    assert_eq!(get("/api/persona", &token).await.unwrap().json::<Value>().await.unwrap()["tone"]["length"], "balanced");
    // The self-model: sourced lines only, naming the current version and claiming no inner life.
    let me: Value = get("/api/self", &token).await.unwrap().json().await.unwrap();
    let lines = me["lines"].as_array().unwrap();
    assert!(lines.iter().all(|l| l["source"]["kind"].is_string() && l["source"]["id"].is_string()), "{me}");
    assert!(lines.iter().any(|l| l["text"].as_str().unwrap().contains(&format!("version {}", restored["id"]))), "{me}");
    assert!(lines.iter().all(|l| heron::self_model::inner_state_claims(l["text"].as_str().unwrap()).is_empty()), "{me}");
    client.delete(format!("{base}/api/persona")).header("x-heron-token", &token).send().await.unwrap();

    // Per-tool settings: switching a tool off refuses it; the choice is saved in the settings file.
    let tools: Value = get("/api/tools", &token).await.unwrap().json().await.unwrap();
    assert!(tools.as_array().unwrap().iter().any(|t| t["name"] == "shell" && t["setting"] == "ask"));
    assert!(post("/api/tools/shell", json!({"setting": "never"})).await.unwrap().status().is_success());
    assert!(std::fs::read_to_string(dir.path().join("home/config.toml")).unwrap().contains("shell:*"));
    assert_eq!(post("/api/tools/shell", json!({"setting": "sometimes"})).await.unwrap().status(), 400);
    assert_eq!(post("/api/tools/nope", json!({"setting": "ask"})).await.unwrap().status(), 404);

    // Event-style reminders, the pause switch, and the Today summary.
    assert!(post("/api/schedules", json!({"prompt": "Note what changed", "when": "when notes/*.md changes", "quiet": true})).await.unwrap().status().is_success());
    let needs_mail = post("/api/schedules", json!({"prompt": "x", "when": "when an email arrives"})).await.unwrap();
    assert_eq!(needs_mail.status(), 400, "email triggers need a connected mailbox");
    let schedules: Value = get("/api/schedules", &token).await.unwrap().json().await.unwrap();
    assert!(schedules.as_array().unwrap().iter().any(|s| s["trigger"] == "When notes/*.md changes" && s["quiet"] == true));
    let paused: Value = post("/api/pause", json!({"paused": true})).await.unwrap().json().await.unwrap();
    assert_eq!(paused["paused"], true);
    let today: Value = get("/api/today", &token).await.unwrap().json().await.unwrap();
    assert_eq!((today["paused"].as_bool(), today["open_tasks"].as_u64(), today["waiting"].as_u64()), (Some(true), Some(1), Some(0)));

    // Saving a copy of the data while the app is running: a real, complete database lands in the backups folder.
    let saved: Value = post("/api/backup", json!({})).await.unwrap().json().await.unwrap();
    let copy = std::path::PathBuf::from(saved["path"].as_str().unwrap_or_else(|| panic!("{saved}")));
    assert!(copy.starts_with(dir.path().join("home/backups")), "{copy:?}");
    let restored_elsewhere = dir.path().join("elsewhere/heron.db");
    assert_eq!(heron::store::Store::restore(&restored_elsewhere, &copy).unwrap(), None);
    let from_copy = heron::store::Store::open(&restored_elsewhere).unwrap();
    assert_eq!(from_copy.list_schedules().unwrap().len(), schedules.as_array().unwrap().len(), "the copy holds what the app holds");
    assert!(from_copy.integrity().unwrap().is_empty());
    let no_token = client.post(format!("{base}/api/backup")).json(&json!({})).send().await.unwrap();
    assert!(!no_token.status().is_success(), "a copy cannot be requested without the app's token");
}

#[tokio::test]
async fn mcp_client_talks_to_a_real_server_and_detects_changed_tools() {
    use heron::config::McpServerConfig;
    use heron::tools::{ToolCtx, ToolRegistry};
    let dir = tempfile::tempdir().unwrap();
    let root = dunce::canonicalize(dir.path()).unwrap();
    let mut server = McpServerConfig { command: env!("CARGO_BIN_EXE_heron").to_string(), args: vec!["mcp-serve".into()], ..Default::default() };
    server.env.insert("HERON_HOME".into(), root.join("server-home").to_string_lossy().to_string());
    server.env.insert("HERON_TEST_ISOLATION".into(), "1".into());
    server.env.insert("HERON_BASE_URL".into(), "demo".into());
    let cfg = Config { home: root.join("client-home"), ..Default::default() };
    let launch = heron::mcp::McpLaunch { cfg: &cfg, workspace: &root };

    // First connection: tools are discovered and usable.
    let mut registry = ToolRegistry::new();
    let attached = heron::mcp::attach(&mut registry, "other-heron", &server, None, false, &launch).await.unwrap();
    assert_eq!(attached.tools, heron::mcp::SERVED_TOOLS.len());
    assert!(!attached.changed);
    let store = Store::in_memory().unwrap();
    let ctx = ToolCtx { workspace: dir.path().to_path_buf(), memory: heron::memory::Memory::new(store.clone(), None), store, session_id: "t".into(), cfg: Arc::new(cfg.clone()), tainted: Default::default(), seen_urls: Default::default(), from_phone: false, handed: None };
    let remember = registry.get("mcp__other-heron__remember").unwrap();
    assert_eq!(remember.risk(&json!({}), &ctx), heron::permissions::Effect::ExternalWrite, "an unknown app's tool is assumed able to change things elsewhere");
    assert!(remember.untrusted_output());
    // The other Heron did not pin this caller, so the connection is tainted and the write is refused.
    let refused = run_approved(remember.as_ref(), &json!({"content": "The user's dog is called Bean"}), &ctx).await.unwrap_err();
    assert!(refused.to_string().contains("needs the user's approval"), "{refused}");
    let recalled = run_approved(registry.get("mcp__other-heron__recall").unwrap().as_ref(), &json!({"query": "dog name"}), &ctx).await.unwrap();
    assert!(!recalled.contains("Bean"), "an unpinned caller stored nothing: {recalled}");
    // A tool that ran still reports its own errors as errors.
    let recall = registry.get("mcp__other-heron__recall").unwrap();
    let err = run_approved(recall.as_ref(), &json!({}), &ctx).await.unwrap_err();
    assert!(err.to_string().contains("query"), "tool errors come back as errors: {err}");

    // Same definitions as pinned: unchanged. A different pin (the server changed its tools): flagged, always asks.
    let mut again = ToolRegistry::new();
    assert!(!heron::mcp::attach(&mut again, "other-heron", &server, Some(&attached.fingerprint), false, &launch).await.unwrap().changed);
    let mut changed = ToolRegistry::new();
    assert!(heron::mcp::attach(&mut changed, "other-heron", &server, Some("0000000000000000"), false, &launch).await.unwrap().changed);
    assert_eq!(changed.get("mcp__other-heron__remember").unwrap().risk(&json!({}), &ctx), heron::permissions::Effect::Privileged);
}

#[tokio::test]
async fn a_rejected_bot_token_leaves_the_working_pairing_alone() {
    use axum::extract::State;
    use std::sync::Mutex;
    let checked = Arc::new(Mutex::new(Vec::<String>::new()));
    let telegram = Router::new()
        .fallback(|State(c): State<Arc<Mutex<Vec<String>>>>, uri: axum::http::Uri| async move {
            c.lock().unwrap().push(uri.path().to_string());
            (axum::http::StatusCode::UNAUTHORIZED, Json(json!({"ok": false, "error_code": 401, "description": "Unauthorized"})))
        })
        .with_state(checked.clone());
    let dir = tempfile::tempdir().unwrap();
    let mut cfg = Config { home: dir.path().join("home"), ..Default::default() };
    cfg.llm.api_key_env = "HERON_TEST_NO_SUCH_KEY".into();
    cfg.telegram.api_base = spawn(telegram).await;
    let app = Arc::new(App::assemble(cfg, dir.path().join("ws"), Store::open(&dir.path().join("home/heron.db")).unwrap(), Arc::new(ScriptedLlm::new(vec![]))).await.unwrap());
    app.store.kv_set("telegram_chat", "42").unwrap();
    app.store.kv_set("telegram_offset", "7").unwrap();
    let token = "test-token".to_string();
    let base = spawn(heron::server::router(app.clone(), token.clone())).await;
    let bot_token = "123456789:AAEXAMPLEexampleEXAMPLEexample00";
    let resp = reqwest::Client::new().post(format!("{base}/api/telegram")).header("x-heron-token", &token).json(&json!({"token": bot_token})).send().await.unwrap();
    assert_eq!(resp.status(), 400);
    let body = resp.text().await.unwrap();
    assert!(body.contains("does not recognise"), "{body}");
    assert!(!body.contains("AAEXAMPLE"), "the token leaked into the reply: {body}");
    assert_eq!(checked.lock().unwrap().as_slice(), [format!("/bot{bot_token}/getMe")]);
    // Nothing changed: the phone stays paired, the stream position is kept, no token was stored.
    assert_eq!(app.store.kv_get("telegram_chat").as_deref(), Some("42"));
    assert_eq!(app.store.kv_get("telegram_offset").as_deref(), Some("7"));
    assert!(!app.cfg().vault_only_secret_present("telegram_token"));
}

#[tokio::test]
async fn telegram_gateway_pairs_one_chat_ignores_strangers_and_asks_before_acting() {
    use axum::extract::State;
    use std::collections::VecDeque;
    use std::sync::Mutex;
    #[derive(Default)]
    struct Mock {
        updates: Mutex<VecDeque<Value>>,
        sent: Mutex<Vec<(i64, String)>>,
        next: AtomicUsize,
    }
    let mock = Arc::new(Mock::default());
    let router = Router::new()
        .route("/botTESTTOKEN/getUpdates", post(|State(m): State<Arc<Mock>>| async move { Json(json!({"ok": true, "result": m.updates.lock().unwrap().drain(..).collect::<Vec<_>>()})) }))
        .route(
            "/botTESTTOKEN/sendMessage",
            post(|State(m): State<Arc<Mock>>, Json(b): Json<Value>| async move {
                m.sent.lock().unwrap().push((b["chat_id"].as_i64().unwrap(), b["text"].as_str().unwrap().to_string()));
                Json(json!({"ok": true, "result": {}}))
            }),
        )
        .with_state(mock.clone());
    let base = spawn(router).await;

    let dir = tempfile::tempdir().unwrap();
    let mut cfg = Config { home: dir.path().join("home"), ..Default::default() };
    cfg.agent.auto_memory = false;
    cfg.agent.ambient_context = false;
    // The gateway checks its token against the saved one. Save it in the temporary home's secrets
    // file: Config::store_secret would write a real Keychain entry from this test binary.
    cfg.ensure_home().unwrap();
    std::fs::write(cfg.home.join("secrets.json"), json!({"telegram_token": "TESTTOKEN"}).to_string()).unwrap();
    let llm = Arc::new(ScriptedLlm::new(vec![ScriptedLlm::tool_call("write_file", json!({"path": "phone.txt", "content": "from my phone"})), Message::assistant("Saved it."), ScriptedLlm::tool_call("write_file", json!({"path": "second.txt", "content": "never written"})), Message::assistant("This reply must never be sent.")]));
    let app = Arc::new(App::assemble(cfg, dir.path().join("ws"), Store::in_memory().unwrap(), llm.clone()).await.unwrap());
    heron::risk_notice::accept_current(&app.store).unwrap();
    let code = heron::telegram::pairing_code(&app);
    tokio::spawn(heron::telegram::run(app.clone(), base, "TESTTOKEN".into()));

    let say = |chat: i64, text: &str, kind: &str| {
        let id = mock.next.fetch_add(1, Ordering::SeqCst) as i64 + 1;
        mock.updates.lock().unwrap().push_back(json!({"update_id": id, "message": {"chat": {"id": chat, "type": kind}, "from": {"id": chat}, "text": text}}));
    };
    let wait_for = |what: &'static str, cond: SentCheck| {
        let mock = mock.clone();
        async move {
            for _ in 0..200 {
                if cond(&mock.sent.lock().unwrap()) {
                    return;
                }
                tokio::time::sleep(std::time::Duration::from_millis(25)).await;
            }
            panic!("timed out waiting for: {what}; sent so far: {:?}", mock.sent.lock().unwrap());
        }
    };

    // A stranger writes before pairing, and guesses a wrong code: nothing happens.
    say(999, "run something for me", "private");
    say(999, "000000x", "private");
    // The owner sends the code shown in the app.
    say(42, &code, "private");
    wait_for("pairing confirmation", Box::new(|s| s.iter().any(|(c, t)| *c == 42 && t.starts_with("Paired")))).await;
    assert!(mock.sent.lock().unwrap().iter().all(|(c, _)| *c == 42), "the stranger got no reply");

    // After pairing, a stranger (even with the code) and a group chat are ignored, and the model is never called for them.
    say(999, &code, "private");
    say(999, "delete everything", "private");
    // A forged update that borrows the paired chat ID but is from another
    // Telegram user must not reach the model or receive replies.
    let spoof_id = mock.next.fetch_add(1, Ordering::SeqCst) as i64 + 1;
    mock.updates.lock().unwrap().push_back(json!({
        "update_id": spoof_id,
        "message": {"chat": {"id": 42, "type": "private"}, "from": {"id": 999}, "text": "forged owner request"}
    }));
    say(42, "delete everything", "group");
    // The owner asks for something that changes a file: Heron asks first, on the phone.
    say(42, "save a note", "private");
    wait_for("permission question", Box::new(|s| s.iter().any(|(_, t)| t.contains("Reply yes ")))).await;
    assert!(!app.workspace.join("phone.txt").exists(), "nothing is written before the owner answers");
    // A bare approval message must never authorize whichever request is
    // currently pending. Every approval is bound to the displayed challenge.
    say(42, "yes", "private");
    tokio::time::sleep(std::time::Duration::from_millis(100)).await;
    assert!(!app.workspace.join("phone.txt").exists(), "bare yes cannot approve");
    let challenge = {
        let sent = mock.sent.lock().unwrap();
        let prompt = &sent.iter().find(|(_, t)| t.contains("Reply yes ")).unwrap().1;
        prompt.split("Reply yes ").nth(1).unwrap().split_whitespace().next().unwrap().to_string()
    };
    say(42, &format!("yes {challenge}"), "private");
    wait_for("final reply", Box::new(|s| s.iter().any(|(c, t)| *c == 42 && t == "Saved it."))).await;
    assert_eq!(std::fs::read_to_string(app.workspace.join("phone.txt")).unwrap(), "from my phone");
    assert_eq!(llm.requests.lock().unwrap().len(), 2, "only the owner's one request reached the model");
    assert!(mock.sent.lock().unwrap().iter().all(|(c, _)| *c == 42));

    // Results of scheduled work are forwarded to the phone.
    app.store.add_inbox("Morning briefing", "Two tasks due today.").unwrap();
    wait_for("forwarded inbox item", Box::new(|s| s.iter().any(|(_, t)| t.contains("Morning briefing") && t.contains("Two tasks")))).await;

    // "/stop" while Heron is waiting for a yes or no halts the whole reply; it is not just a "no".
    say(42, "save another note", "private");
    wait_for("second permission question", Box::new(|s| s.iter().filter(|(_, t)| t.contains("Reply yes ")).count() == 2)).await;
    say(42, "/stop", "private");
    wait_for("stop confirmation", Box::new(|s| s.iter().any(|(_, t)| t == "Stopped."))).await;
    tokio::time::sleep(std::time::Duration::from_millis(300)).await;
    assert!(!app.workspace.join("second.txt").exists());
    assert_eq!(llm.requests.lock().unwrap().len(), 3, "the stopped reply made no further request to the model");
    assert!(!mock.sent.lock().unwrap().iter().any(|(_, t)| t.contains("must never be sent")));
}

/// The interface is one HTML file with inline script; a syntax error there breaks the whole app silently.
/// Where Node is available (development machines, CI), parse the script to catch that early.
#[test]
fn interface_script_parses() {
    let html = include_str!("../assets/index.html");
    let start = html.rfind("<script>").expect("script tag") + "<script>".len();
    let end = html.rfind("</script>").expect("closing script tag");
    let dir = tempfile::tempdir().unwrap();
    let file = dir.path().join("ui.js");
    std::fs::write(&file, &html[start..end]).unwrap();
    match std::process::Command::new("node").arg("--check").arg(&file).output() {
        Ok(out) => assert!(out.status.success(), "interface script has a syntax error:\n{}", String::from_utf8_lossy(&out.stderr)),
        Err(_) => eprintln!("node not found; skipping the interface syntax check"),
    }
}

/// Drives a real browser against a local site. Runs only when HERON_TEST_BROWSER is set: to "1" to use
/// whichever browser is installed, or to the path of one.
#[tokio::test(flavor = "multi_thread")]
async fn browser_reads_pages_follows_links_and_fills_in_forms() {
    let Ok(which) = std::env::var("HERON_TEST_BROWSER") else {
        eprintln!("HERON_TEST_BROWSER is not set; skipping the browser test");
        return;
    };
    if which != "1" {
        std::env::set_var("HERON_BROWSER", &which);
    }
    std::env::set_var("HERON_ALLOW_LOCAL_FETCH", "1"); // the test site is on this machine
    use axum::response::Html;
    use axum::routing::get;
    let first = r#"<!doctype html><title>Test site</title><h1>Welcome</h1><p id="js"></p>
        <a href="/second">Second page</a>
        <form onsubmit="return false"><input name="name" placeholder="Your name"><input type="password" name="pw" value="hunter2">
        <select name="when"><option>Morning</option><option>Evening</option></select>
        <button id="go" type="button">Greet</button></form><p id="out"></p>
        <input type="hidden" name="token" value="do-not-list"><button style="display:none">Hidden</button>
        <script>document.getElementById('js').textContent = 'Rendered by script';
        document.getElementById('go').onclick = () => { const f = document.forms[0]; document.getElementById('out').textContent = 'Good ' + f.when.value.toLowerCase() + ', ' + f.name.value; };</script>"#;
    let router = Router::new().route("/", get(move || async move { Html(first) })).route("/second", get(|| async { Html("<title>Second</title><p>Second page here</p><a href=\"/\">Back</a>") }))
        .route("/sign-in", get(|| async { Html("<title>Sign in</title><p id=c></p><script>document.cookie = 'sid=half-done; path=/'; document.getElementById('c').textContent = 'set';</script>") }))
        .route("/two-factor", get(|| async { Html("<title>Verify</title><p>Enter the code from your authenticator app</p><form onsubmit=\"return false\"><input name=\"otp\" autocomplete=\"one-time-code\"><button>Verify</button></form><script>if (location.hash === '#owner') setTimeout(() => { location.href = '/second'; }, 1500);</script>") }))
        .route("/moves", get(|| async { Html("<title>Shop</title><button>Greet</button><script>setTimeout(() => { location.href = 'http://localhost:' + location.port + '/other-site#' + document.querySelector('button').dataset.heronId; }, 2500);</script>") }))
        .route("/other-site", get(|| async { Html("<title>Waiting</title><button>Greet</button><script>const b = document.querySelector('button'); b.setAttribute('data-heron-id', location.hash.slice(1)); b.onclick = () => { document.title = 'Pressed'; };</script>") }))
        .route("/tab-state", get(|| async { Html("<title>Tab state</title><p id=c></p><script>if (!sessionStorage.getItem('step')) sessionStorage.setItem('step', 'two-factor'); document.getElementById('c').textContent = 'step: ' + sessionStorage.getItem('step') + ' loaded: ' + performance.timeOrigin;</script>") }))
        .route("/cookies", get(|| async { Html("<title>Cookies</title><p id=c></p><script>document.getElementById('c').textContent = 'cookies: [' + document.cookie + ']';</script>") }));
    let base = spawn(router).await;

    let dir = tempfile::tempdir().unwrap();
    let mut cfg = Config { home: dir.path().join("home"), ..Default::default() };
    cfg.agent.auto_memory = false;
    cfg.agent.ambient_context = false;
    cfg.permissions.mode = "ask".into();
    assert!(heron::browser::find(&cfg).is_some(), "no browser found for the test");
    // The model's part: open the page, try to press a button, then follow a link.
    let llm = Arc::new(ScriptedLlm::new(vec![
        ScriptedLlm::tool_call("browser_open", json!({"url": format!("{base}/")})),
        ScriptedLlm::tool_call("browser_click", json!({"id": 5})),
        ScriptedLlm::tool_call("browser_click", json!({"id": 1})),
        Message::assistant("done"),
    ]));
    let app = Arc::new(App::assemble(cfg, dir.path().join("ws"), Store::in_memory().unwrap(), llm.clone()).await.unwrap());
    assert!(app.tools.names().iter().any(|n| n == "browser_open"), "browser tools are offered when a browser exists");
    // A turn does not start before the risk notice is accepted.
    heron::risk_notice::accept_current(&app.store).unwrap();

    // Nobody is there to approve anything.
    let agent = app.agent(Arc::new(heron::permissions::DenyAll));
    let mut session = heron::agent::Session::create(&app.store, "").unwrap();
    agent.run_turn(&mut session, &format!("look at {base}/"), &heron::agent::null_sink()).await.unwrap();
    let page = session.messages[2].text().to_string();
    assert!(page.contains("Rendered by script"), "scripts ran: {page}");
    assert!(page.contains(&format!("[1] link \"Second page\" -> {base}/second")), "{page}");
    assert!(page.contains("[2] field \"Your name\"") && page.contains("[3] password field") && page.contains("[4] choice") && page.contains("[5] button \"Greet\""), "{page}");
    assert!(!page.contains("hunter2") && !page.contains("do-not-list") && !page.contains("Hidden"), "passwords and hidden things are not shown: {page}");
    // Pressing a button acts on the site, and the page is outside content: not done without the user.
    assert!(session.messages[4].text().starts_with("Permission denied"), "{}", session.messages[4].text());
    // A link on the page leads where the page chose, not where the user asked to go, so following it
    // is not automatic either (the address the user typed was opened without asking).
    assert!(session.messages[6].text().starts_with("Permission denied"), "{}", session.messages[6].text());

    // With the user's go-ahead, the form can be filled in and used.
    let ctx = agent.tool_ctx(&session.id);
    let run = |name: &'static str, args: Value| {
        let (tools, ctx) = (app.tools.clone(), ctx.clone());
        async move { run_approved(tools.get(name).unwrap().as_ref(), &args, &ctx).await }
    };
    run("browser_open", json!({"url": format!("{base}/")})).await.unwrap();
    // How each kind of click is classified, from the page as it stands.
    {
        use heron::permissions::Effect;
        let click = app.tools.get("browser_click").unwrap();
        assert_eq!(click.risk(&json!({"id": 1}), &ctx), Effect::NetworkEgress, "a link the page supplied");
        assert_eq!(click.risk(&json!({"id": 5}), &ctx), Effect::ExternalWrite, "a button");
        assert_eq!(app.tools.get("browser_type").unwrap().risk(&json!({"id": 2, "text": "x"}), &ctx), Effect::ExternalWrite);
        assert_eq!(app.tools.get("browser_open").unwrap().risk(&json!({"url": "https://made-up.example/x"}), &ctx), Effect::NetworkEgress, "an address the user never gave");
        assert_eq!(app.tools.get("web_search").unwrap().risk(&json!({"query": "x"}), &ctx), Effect::NetworkEgress);
    }
    let second = run("browser_click", json!({"id": 1})).await.unwrap();
    assert!(second.contains("Second page here") && second.contains(&format!("Address: {base}/second")), "{second}");
    run("browser_open", json!({"url": format!("{base}/")})).await.unwrap();
    let typed = run("browser_type", json!({"id": 2, "text": "Ada"})).await.unwrap();
    assert!(typed.contains("(now: Ada)"), "{typed}");
    let chosen = run("browser_type", json!({"id": 4, "text": "evening"})).await.unwrap();
    assert!(chosen.contains("[4] choice") && chosen.contains("(now: Evening)"), "{chosen}");
    assert!(run("browser_type", json!({"id": 4, "text": "Midnight"})).await.unwrap_err().to_string().contains("no such choice"));
    let greeted = run("browser_click", json!({"id": 5})).await.unwrap();
    assert!(greeted.contains("Good evening, Ada"), "{greeted}");
    let again = run("browser_read", json!({})).await.unwrap();
    assert!(again.contains("Good evening, Ada"));
    assert!(run("browser_click", json!({"id": 99})).await.is_err());
    // A saved login is never typed on a plain http:// page, even when the owner bound one to this
    // host and approved the fill. It is refused before the Keychain or 1Password is asked.
    {
        use heron::login_broker::*;
        let port = url::Url::parse(&base).unwrap().port().unwrap();
        let site = format!("https://127.0.0.1:{port}");
        let mut reg = Registry::default();
        reg.put(LoginEntry { id: LoginRef::parse("test-site").unwrap(), label: "Test site".into(), site: SiteBinding { origin: Origin::parse(&site).unwrap() }, vault: VaultItem::Keychain { service: "heron-test-site-never-saved".into(), account: None } }).unwrap();
        reg.save(&dir.path().join("home")).unwrap();
        run("browser_open", json!({"url": format!("{base}/")})).await.unwrap();
        let err = run("browser_fill_login", json!({"id": 3, "login": "test-site", "site": site})).await.unwrap_err().to_string();
        assert!(err.contains("only on an https:// page") && err.contains("Nothing was read"), "{err}");
        let err = run("browser_fill_login", json!({"id": 3, "login": "test-site", "site": "https://elsewhere.example"})).await.unwrap_err().to_string();
        assert!(err.contains("different site"), "{err}");
    }
    // The page moved to another site that numbered its own button the same: that one is not pressed.
    run("browser_open", json!({"url": format!("{base}/moves")})).await.unwrap();
    tokio::time::sleep(std::time::Duration::from_secs(4)).await;
    assert!(run("browser_click", json!({"id": 1})).await.unwrap_err().to_string().contains("no longer on the page"));
    let moved = run("browser_read", json!({})).await.unwrap();
    assert!(moved.contains("Page: Waiting") && moved.contains("/other-site#1"), "{moved}");
    // Addresses that are not web pages are refused.
    assert!(run("browser_open", json!({"url": "file:///etc/passwd"})).await.is_err());

    // Two conversations each have a page of their own. What one is allowed to do lands on its own
    // page, whatever the other opened in the meantime, and neither can use the other's numbers.
    {
        run("browser_open", json!({"url": format!("{base}/")})).await.unwrap();
        let other = heron::agent::Session::create(&app.store, "").unwrap();
        let other_ctx = agent.tool_ctx(&other.id);
        let by_other = |name: &'static str, args: Value| {
            let (tools, ctx) = (app.tools.clone(), other_ctx.clone());
            async move { run_approved(tools.get(name).unwrap().as_ref(), &args, &ctx).await }
        };
        assert!(by_other("browser_read", json!({})).await.unwrap_err().to_string().contains("no page is open yet"));
        let theirs = by_other("browser_open", json!({"url": format!("{base}/")})).await.unwrap();
        let number = |page: &str, item: &str| -> i64 { page.lines().find(|l| l.contains(item)).and_then(|l| l.trim_start_matches('[').split(']').next()?.parse().ok()).unwrap_or_else(|| panic!("no {item}: {page}")) };
        let (name, greet) = (number(&theirs, "field \"Your name\""), number(&theirs, "button \"Greet\""));
        assert!(name > 100 && greet > 100, "{theirs}");
        by_other("browser_type", json!({"id": name, "text": "Grace"})).await.unwrap();
        run("browser_type", json!({"id": 2, "text": "Ada"})).await.unwrap();
        assert!(run("browser_click", json!({"id": greet})).await.unwrap_err().to_string().contains("no longer on the page"));
        assert!(by_other("browser_click", json!({"id": 5})).await.unwrap_err().to_string().contains("no longer on the page"));
        assert!(by_other("browser_click", json!({"id": greet})).await.unwrap().contains("Good morning, Grace"));
        let mine = run("browser_click", json!({"id": 5})).await.unwrap();
        assert!(mine.contains("Good morning, Ada") && !mine.contains("Grace"), "{mine}");
        // Many conversations do not keep many pages: the one used longest ago is closed.
        for _ in 0..8 {
            let one_more = heron::agent::Session::create(&app.store, "").unwrap();
            let ctx = agent.tool_ctx(&one_more.id);
            run_approved(app.tools.get("browser_open").unwrap().as_ref(), &json!({"url": format!("{base}/second")}), &ctx).await.unwrap();
        }
        assert!(by_other("browser_read", json!({})).await.unwrap_err().to_string().contains("no page is open yet"));
    }

    // A session-only cookie (a half-finished sign-in) survives the browser being started again for
    // the owner, and the owner's "forget this site" clears it.
    run("browser_open", json!({"url": format!("{base}/sign-in")})).await.unwrap();
    let before = run("browser_open", json!({"url": format!("{base}/cookies")})).await.unwrap();
    assert!(before.contains("cookies: [sid=half-done]"), "{before}");
    let cfg = app.cfg();
    let address = heron::browser::restart_keeping_session(&cfg).await.unwrap();
    assert!(address.ends_with("/cookies"), "{address}");
    let after = run("browser_read", json!({})).await.unwrap();
    assert!(after.contains("cookies: [sid=half-done]"), "the session cookie was carried over: {after}");
    let removed = heron::browser::forget_site(&cfg, &base).await.unwrap();
    assert!(removed >= 1, "{removed}");
    let forgotten = run("browser_open", json!({"url": format!("{base}/cookies")})).await.unwrap();
    assert!(forgotten.contains("cookies: []"), "{forgotten}");

    // A two-factor page is recognised from its markup, and Heron says it will not type the code.
    let verify = run("browser_open", json!({"url": format!("{base}/two-factor")})).await.unwrap();
    assert!(verify.contains("asks for a two-factor code") && verify.contains("reason \"two_factor\""), "{verify}");

    // With a minimized window instead of headless, handing the browser to the owner shows that same
    // window: the tab is not reloaded, so its per-tab state (a half-finished sign-in) is still there.
    // Needs a display, so it runs on macOS and where DISPLAY is set.
    if cfg!(target_os = "macos") || std::env::var_os("DISPLAY").is_some() {
        let mut minimized = (*cfg).clone();
        minimized.agent.browser_minimized = true;
        heron::browser::restart_keeping_session(&minimized).await.unwrap();
        let first = run("browser_open", json!({"url": format!("{base}/tab-state")})).await.unwrap();
        assert!(first.contains("step: two-factor"), "{first}");
        let loaded = first.split("loaded: ").nth(1).unwrap().split_whitespace().next().unwrap().to_string();
        let shown = heron::browser::hand_to_owner(&minimized).await.unwrap();
        assert!(shown.ends_with("/tab-state"), "{shown}");
        assert!(run("browser_read", json!({})).await.is_err(), "Heron does not drive while the owner has the window");
        heron::browser::return_from_owner().await;
        let back = run("browser_read", json!({})).await.unwrap();
        assert!(back.contains(&format!("loaded: {loaded}")), "the same page, not a reload: {back}");

        // A run waits for the owner on a two-factor page, in its own tool call, and continues by
        // itself once the page moves on past it. The wait is visible while it lasts.
        run("browser_open", json!({"url": format!("{base}/two-factor#owner")})).await.unwrap();
        let waiting = tokio::spawn(run("browser_handoff", json!({})));
        let began = std::time::Instant::now();
        while heron::browser_wait::current().is_none() && began.elapsed() < std::time::Duration::from_secs(10) {
            tokio::time::sleep(std::time::Duration::from_millis(50)).await;
        }
        let seen = heron::browser_wait::current().expect("the run is waiting for the owner");
        assert_eq!(seen.reason, heron::browser_wait::WaitReason::TwoFactor);
        assert_eq!(seen.site, "127.0.0.1");
        let tainted_before = ctx.tainted.load(std::sync::atomic::Ordering::SeqCst);
        let resumed = tokio::time::timeout(std::time::Duration::from_secs(30), waiting).await.unwrap().unwrap().unwrap();
        assert!(resumed.contains("The page moved on after a two-factor code") && resumed.contains("This approved nothing"), "{resumed}");
        assert!(resumed.contains("Second page here"), "{resumed}");
        assert!(heron::browser_wait::current().is_none());
        assert!(!heron::browser::owner_has_window());
        assert_eq!(ctx.tainted.load(std::sync::atomic::Ordering::SeqCst), tainted_before, "resuming does not clear taint");
    }

    heron::browser::shutdown().await;
    assert!(dir.path().join("home/browser").is_dir(), "the browser used its own profile inside the Heron folder");
}

/// Token awareness end to end: calls are recorded, simple requests go to the cheaper model, work that
/// grows moves to the main model, and a nearly spent allowance changes how Heron behaves.
#[tokio::test]
async fn usage_is_recorded_and_shapes_model_choice_and_effort() {
    struct Metered(Arc<ScriptedLlm>);

    #[async_trait::async_trait]
    impl Llm for Metered {
        async fn chat(&self, req: ChatRequest, on_delta: heron::llm::DeltaFn<'_>) -> anyhow::Result<heron::llm::ChatResponse> {
            self.0.chat(req, on_delta).await
        }

        fn audit_identity(&self) -> (String, String) {
            ("metered-fixture".into(), String::new())
        }
    }

    let dir = tempfile::tempdir().unwrap();
    let mut cfg = Config { home: dir.path().join("home"), ..Default::default() };
    cfg.llm.model = "big".into();
    cfg.llm.fast_model = "small".into();
    cfg.agent.auto_memory = false;
    cfg.agent.ambient_context = false;
    cfg.permissions.mode = "auto".into();
    let llm = Arc::new(ScriptedLlm::new(vec![
        // 1: a greeting
        Message::assistant("Hello!"),
        // 2: looks simple, but turns into three steps of work
        ScriptedLlm::tool_call("task_list", json!({})),
        ScriptedLlm::tool_call("task_list", json!({})),
        ScriptedLlm::tool_call("task_list", json!({})),
        Message::assistant("You have nothing on your list."),
        // 3: plainly real work
        Message::assistant("Here is the plan."),
        // 4: after the allowance is spent
        Message::assistant("Short answer."),
    ]));
    let provider = Arc::new(Metered(llm.clone()));
    let app = Arc::new(App::assemble(cfg, dir.path().join("ws"), Store::in_memory().unwrap(), provider.clone()).await.unwrap());
    heron::risk_notice::accept_current(&app.store).unwrap();
    let agent = app.agent(Arc::new(heron::permissions::DenyAll));
    let events = Arc::new(std::sync::Mutex::new(Vec::<String>::new()));
    let seen = events.clone();
    let sink: heron::agent::EventSink = Arc::new(move |e| match e {
        heron::agent::Event::Model { name, why } => seen.lock().unwrap().push(format!("model {name}: {why}")),
        heron::agent::Event::Notice(n) => seen.lock().unwrap().push(format!("notice {n}")),
        _ => {}
    });
    let mut session = heron::agent::Session::create(&app.store, "").unwrap();
    let models = |llm: &ScriptedLlm| llm.requests.lock().unwrap().iter().map(|r| r.model.clone().unwrap_or_else(|| "main".into())).collect::<Vec<_>>();

    agent.run_turn(&mut session, "hi there", &sink).await.unwrap();
    assert_eq!(models(&llm), vec!["small"]);
    agent.run_turn(&mut session, "what's on my list?", &sink).await.unwrap();
    assert_eq!(models(&llm)[1..], ["small", "small", "main", "main"], "two steps on the cheaper model, then the main one takes over");
    agent.run_turn(&mut session, "Research the best way to learn Rust in a month and write a plan", &sink).await.unwrap();
    assert_eq!(models(&llm).last().unwrap(), "main");
    {
        let e = events.lock().unwrap();
        assert!(e.iter().any(|l| l.starts_with("model small: a short, simple request")), "{e:?}");
        assert!(e.iter().any(|l| l.starts_with("model big: this turned out to need more work")), "{e:?}");
        assert!(!e.iter().any(|l| l.starts_with("notice")), "no economy notice while there is no limit: {e:?}");
    }

    // Every call was recorded (estimated here, since the stand-in model reports no usage).
    let report = heron::usage::report(&app.store, &app.cfg(), 0);
    assert_eq!(report.budget.today.used, 6 * (10 + 5));
    assert_eq!(report.budget.month.used, report.budget.today.used);
    assert_eq!(report.models.iter().map(|m| m.3).sum::<u64>(), 6, "six model calls so far");
    assert_eq!(report.budget.level, heron::usage::Level::Normal);
    assert!(report.routing);

    // Set a daily limit below what has been used: Heron still answers, as cheaply as it can.
    let mut tight = (*app.cfg()).clone();
    tight.agent.daily_token_limit = 10;
    app.update_config(tight).unwrap();
    // update_config swaps in a client built from the settings; put the stand-in back for the test.
    app.llm.swap(provider.clone());
    let agent = app.agent(Arc::new(heron::permissions::DenyAll));
    agent.run_turn(&mut session, "Research the best way to learn Go and write a plan", &sink).await.unwrap();
    let calls_so_far = {
        let requests = llm.requests.lock().unwrap();
        let last = requests.last().unwrap();
        assert_eq!(last.model.as_deref(), Some("small"), "even real work goes to the cheaper model now");
        assert_eq!(last.max_tokens, Some(2048));
        assert!(last.messages[0].text().contains("token allowance for this period is used up"), "the model is told to be brief");
        requests.len()
    };
    assert!(events.lock().unwrap().iter().any(|l| l.contains("Your token allowance is used up")));
    // Learning is switched on here, so it is the allowance (not the setting) that stops it.
    let mut learning = (*app.cfg()).clone();
    learning.agent.auto_memory = true;
    app.update_config(learning).unwrap();
    app.llm.swap(provider);
    let agent = app.agent(Arc::new(heron::permissions::DenyAll));
    assert!(agent.learn(&session, "I always take the train to work", "Noted").await.is_empty());
    assert_eq!(llm.requests.lock().unwrap().len(), calls_so_far, "no extra model call for learning when the allowance is spent");
}

// ---------- Ut: the event bus, runs that outlive their connection, and the real core ----------

use std::collections::{BTreeMap, BTreeSet, VecDeque};
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

/// A server-sent-event response, read one JSON event at a time.
struct Sse {
    resp: reqwest::Response,
    buf: Vec<u8>,
    ready: VecDeque<Value>,
}

impl Sse {
    async fn open(request: reqwest::RequestBuilder) -> Sse {
        let resp = request.send().await.unwrap();
        assert_eq!(resp.status(), 200, "the stream did not open");
        Sse { resp, buf: Vec::new(), ready: VecDeque::new() }
    }

    /// The next event within `wait` in all: `Err` on a timeout, `Ok(None)` once the stream has ended.
    /// Keep-alive comments arrive on their own schedule, so the limit is one deadline for the call.
    async fn next_within(&mut self, wait: Duration) -> Result<Option<Value>, tokio::time::error::Elapsed> {
        let deadline = tokio::time::Instant::now() + wait;
        loop {
            if let Some(v) = self.ready.pop_front() {
                return Ok(Some(v));
            }
            let Some(chunk) = tokio::time::timeout_at(deadline, self.resp.chunk()).await?.unwrap() else {
                return Ok(None);
            };
            self.buf.extend_from_slice(&chunk);
            while let Some(i) = self.buf.windows(2).position(|w| w == b"\n\n") {
                let block = String::from_utf8(self.buf.drain(..i + 2).collect()).unwrap();
                for line in block.lines() {
                    if let Some(data) = line.strip_prefix("data:") {
                        self.ready.push_back(serde_json::from_str(data.trim()).unwrap());
                    }
                }
            }
        }
    }

    async fn next(&mut self) -> Option<Value> {
        self.next_within(Duration::from_secs(20)).await.expect("the stream stalled for 20 s")
    }

    /// Events up to and including the first of type `kind`.
    async fn until(&mut self, kind: &str) -> Vec<Value> {
        let mut out = vec![];
        while let Some(v) = self.next().await {
            let done = v["type"] == kind;
            out.push(v);
            if done {
                return out;
            }
        }
        panic!("the stream ended before a {kind} event: {out:?}");
    }

    /// Every event until the stream ends.
    async fn all(&mut self) -> Vec<Value> {
        let mut out = vec![];
        while let Some(v) = self.next().await {
            out.push(v);
        }
        out
    }
}

/// The core's HTTP API at one address, with its token.
struct Api {
    http: reqwest::Client,
    base: String,
    token: String,
}

impl Api {
    fn new(base: String, token: &str) -> Api {
        Api { http: reqwest::Client::new(), base, token: token.to_string() }
    }

    fn get(&self, path: &str) -> reqwest::RequestBuilder {
        self.http.get(format!("{}/api{path}", self.base)).header("x-heron-token", &self.token)
    }

    fn post(&self, path: &str) -> reqwest::RequestBuilder {
        self.http.post(format!("{}/api{path}", self.base)).header("x-heron-token", &self.token)
    }

    async fn json_of(response: reqwest::Response, what: &str) -> Value {
        let status = response.status();
        let text = response.text().await.unwrap();
        assert!(status.is_success(), "{what}: {status} {text}");
        serde_json::from_str(&text).unwrap_or_else(|_| panic!("{what}: not JSON: {text}"))
    }

    async fn get_json(&self, path: &str) -> Value {
        Api::json_of(self.get(path).send().await.unwrap(), &format!("GET {path}")).await
    }

    async fn post_json(&self, path: &str, body: Value) -> Value {
        Api::json_of(self.post(path).json(&body).send().await.unwrap(), &format!("POST {path}")).await
    }

    async fn status_of_post(&self, path: &str, body: Value) -> u16 {
        self.post(path).json(&body).send().await.unwrap().status().as_u16()
    }

    /// `POST /api/chat`: the stream of one run.
    async fn chat(&self, body: Value) -> Sse {
        Sse::open(self.post("/chat").json(&body)).await
    }

    /// `GET /api/events`: after `since` when given, new events only otherwise.
    async fn events(&self, since: Option<u64>) -> Sse {
        let path = match since {
            Some(s) => format!("/events?since={s}"),
            None => "/events".to_string(),
        };
        Sse::open(self.get(&path)).await
    }

    async fn approve(&self, id: &Value, decision: &str) {
        self.post_json("/approve", json!({"id": id, "decision": decision})).await;
    }
}

/// Serve an app on a real port with the token `test-token`.
async fn serve(app: Arc<App>) -> Api {
    let base = spawn(heron::server::router(app, "test-token".into())).await;
    Api::new(base, "test-token")
}

/// An app on a scripted model. The risk notice is not accepted: a test that chats accepts it itself.
async fn scripted_app(dir: &Path, script: Vec<Message>, tweak: impl FnOnce(&mut Config)) -> Arc<App> {
    let mut cfg = Config { home: dir.join("home"), ..Default::default() };
    cfg.llm.api_key_env = "HERON_TEST_NO_SUCH_KEY".into();
    cfg.agent.auto_memory = false;
    cfg.agent.ambient_context = false;
    tweak(&mut cfg);
    let store = Store::open(&dir.join("home/heron.db")).unwrap();
    Arc::new(App::assemble(cfg, dir.join("ws"), store, Arc::new(ScriptedLlm::new(script))).await.unwrap())
}

fn types(events: &[Value]) -> Vec<&str> {
    events.iter().map(|e| e["type"].as_str().unwrap_or("")).collect()
}

fn find<'a>(events: &'a [Value], kind: &str) -> &'a Value {
    events.iter().find(|e| e["type"] == kind).unwrap_or_else(|| panic!("no {kind} in {events:?}"))
}

fn seq_of(event: &Value) -> u64 {
    event["seq"].as_u64().unwrap_or_else(|| panic!("no seq in {event}"))
}

fn write_call(path: &str, content: &str) -> Message {
    ScriptedLlm::tool_call("write_file", json!({"path": path, "content": content}))
}

#[tokio::test]
async fn api_events_resume_from_sequence() {
    let dir = tempfile::tempdir().unwrap();
    let app = scripted_app(dir.path(), vec![Message::assistant("Hello there."), Message::assistant("Hello again.")], |_| {}).await;
    heron::risk_notice::accept_current(&app.store).unwrap();
    let api = serve(app).await;

    let run = api.chat(json!({"message": "hi"})).await.all().await;
    let seqs: Vec<u64> = run.iter().map(seq_of).collect();
    assert!(seqs.len() >= 3, "{run:?}");
    assert!(seqs.windows(2).all(|w| w[0] < w[1]), "seq rises along the run: {seqs:?}");
    assert_eq!((run[0]["type"].as_str(), types(&run).last().copied()), (Some("session"), Some("run_end")));

    // Resuming after the first event replays everything after it, in order, and nothing before it.
    let mut resumed = api.events(Some(seqs[0])).await;
    let tail = resumed.until("run_end").await;
    assert_eq!(tail.iter().map(seq_of).collect::<Vec<_>>(), seqs[1..], "{tail:?}");
    assert_eq!(types(&tail), types(&run)[1..]);
    assert!(tail.iter().all(|e| e["run_id"] == run[0]["run_id"] && e["session_id"] == run[0]["session_id"]), "{tail:?}");
    drop(resumed);

    // Resuming from the second to last event replays only the last one.
    let mut resumed = api.events(Some(seqs[seqs.len() - 2])).await;
    let last = resumed.next().await.unwrap();
    assert_eq!((last["type"].as_str(), seq_of(&last)), (Some("run_end"), *seqs.last().unwrap()));
    drop(resumed);

    // Resuming from the last event replays nothing; the next run's events then arrive on it, numbered on.
    let newest = *seqs.last().unwrap();
    let mut caught_up = api.events(Some(newest)).await;
    assert!(caught_up.next_within(Duration::from_millis(400)).await.is_err(), "nothing was replayed");
    let second = api.chat(json!({"message": "again"})).await.all().await;
    let first_live = caught_up.next().await.unwrap();
    assert_eq!((first_live["type"].as_str(), seq_of(&first_live)), (Some("session"), newest + 1));
    assert_eq!(seq_of(&second[0]), newest + 1);
    drop(caught_up);

    // Without `since` a client gets live events only, never the backlog.
    let mut live_only = api.events(None).await;
    assert!(live_only.next_within(Duration::from_millis(400)).await.is_err(), "no backlog without since");
    drop(live_only);

    // A `since` from a core that ran longer than this one, and one that is not a number.
    let mut ahead = api.events(Some(newest + 1000)).await;
    let told = ahead.all().await;
    assert_eq!(types(&told), ["resync"], "{told:?}");
    assert_eq!(api.get("/events?since=abc").send().await.unwrap().status(), 400);
}

#[tokio::test]
async fn api_run_survives_client_disconnect() {
    let dir = tempfile::tempdir().unwrap();
    let app = scripted_app(dir.path(), vec![write_call("kept.txt", "still here"), Message::assistant("Wrote it.")], |_| {}).await;
    heron::risk_notice::accept_current(&app.store).unwrap();
    let ws = app.workspace.clone();
    let api = serve(app).await;

    let mut chat = api.chat(json!({"message": "write kept.txt"})).await;
    let sid = chat.next().await.unwrap()["id"].as_str().unwrap().to_string();
    let approval = chat.until("approval").await.pop().unwrap();
    // The window closes while the reply waits for its answer.
    drop(chat);
    tokio::time::sleep(Duration::from_millis(300)).await;
    assert!(!ws.join("kept.txt").exists(), "nothing is done before the answer");
    assert_eq!(api.get_json(&format!("/sessions/{sid}")).await["busy"], true, "the run goes on without its connection");

    // Another connection answers, and reads the rest of the run from the bus.
    api.approve(&approval["id"], "once").await;
    let mut events = api.events(Some(seq_of(&approval))).await;
    let rest = events.until("run_end").await;
    assert!(rest.iter().all(|e| e["run_id"] == approval["run_id"]), "{rest:?}");
    let resolved = find(&rest, "approval_resolved");
    assert_eq!((&resolved["id"], resolved["decision"].as_str()), (&approval["id"], Some("once")));
    assert_eq!(find(&rest, "done")["text"], "Wrote it.");
    assert_eq!(std::fs::read_to_string(ws.join("kept.txt")).unwrap(), "still here");
    assert_eq!(api.get_json(&format!("/sessions/{sid}")).await["busy"], false);
}

#[tokio::test]
async fn api_approval_waits_on_the_bus_then_parks_on_timeout() {
    let dir = tempfile::tempdir().unwrap();
    let script = vec![write_call("answered.txt", "yes"), Message::assistant("First done."), write_call("parked.txt", "later"), Message::assistant("Carried on.")];
    let app = scripted_app(dir.path(), script, |c| c.server.approval_timeout_secs = 2).await;
    heron::risk_notice::accept_current(&app.store).unwrap();
    let ws = app.workspace.clone();
    let api = serve(app).await;

    // Answered in time over `POST /api/approve`: the answer goes on the bus and the action is done.
    let mut chat = api.chat(json!({"message": "first"})).await;
    let sid = chat.next().await.unwrap()["id"].as_str().unwrap().to_string();
    let approval = chat.until("approval").await.pop().unwrap();
    assert_eq!(approval["tool"], "write_file");
    api.approve(&approval["id"], "once").await;
    let rest = chat.all().await;
    let resolved = find(&rest, "approval_resolved");
    assert_eq!((&resolved["id"], resolved["decision"].as_str()), (&approval["id"], Some("once")));
    assert_eq!(find(&rest, "done")["text"], "First done.");
    assert_eq!(std::fs::read_to_string(ws.join("answered.txt")).unwrap(), "yes");

    // Nobody answers: after `approval_timeout_secs` it is parked, and the turn carries on without it.
    let started = Instant::now();
    let mut chat = api.chat(json!({"session_id": sid, "message": "second"})).await;
    let live = chat.until("approval").await.pop().unwrap();
    let rest = chat.all().await;
    assert!(started.elapsed() >= Duration::from_secs(2), "it waited for an answer first");
    assert!(!types(&rest).contains(&"approval_resolved"), "{rest:?}");
    let parked = find(&rest, "approval_parked");
    assert_eq!(parked["id"], live["id"]);
    let parked_id = parked["parked_id"].as_i64().unwrap();
    assert_eq!(find(&rest, "done")["text"], "Carried on.");
    assert_eq!(types(&rest).last(), Some(&"run_end"));
    assert!(!ws.join("parked.txt").exists());
    // The model was told, in so many words, to carry on without it.
    let session = api.get_json(&format!("/sessions/{sid}")).await;
    assert!(session["messages"].to_string().contains(heron::permissions::PARKED_FOR_LATER), "{session}");

    // It waits in the list of approvals, and its live id is never answered again.
    let waiting = api.get_json("/approvals").await;
    let waiting = waiting.as_array().unwrap();
    assert_eq!(waiting.len(), 1, "{waiting:?}");
    assert_eq!((waiting[0]["id"].as_i64(), waiting[0]["tool"].as_str(), waiting[0]["origin"].as_str()), (Some(parked_id), Some("write_file"), Some("user")));
    assert_eq!(api.status_of_post("/approve", json!({"id": live["id"], "decision": "once"})).await, 404);

    // The parked request is answered on its own route, and then the action is done.
    api.post_json(&format!("/approvals/{parked_id}"), json!({"action": "approve", "card": waiting[0]["card"]})).await;
    assert_eq!(std::fs::read_to_string(ws.join("parked.txt")).unwrap(), "later");
    assert!(api.get_json("/approvals").await.as_array().unwrap().is_empty());
}

/// The real `heron serve --print-endpoint`, as the Mac app starts it: a home of its own, the demo
/// model, and a pipe on stdin that the app holds open.
struct Core {
    child: std::process::Child,
    stdin: Option<std::process::ChildStdin>,
    line: Value,
}

impl Core {
    fn start(home: &Path, workspace: &Path) -> Core {
        use std::io::BufRead;
        std::fs::create_dir_all(workspace).unwrap();
        let mut child = std::process::Command::new(env!("CARGO_BIN_EXE_heron"))
            .args(["serve", "--print-endpoint"])
            .current_dir(workspace)
            .env("HERON_HOME", home)
            .env("HERON_TEST_ISOLATION", "1")
            .env("HERON_BASE_URL", "demo")
            .env_remove("HERON_MODEL")
            .env_remove("HERON_PROVIDER")
            .env_remove("HERON_CLI_COMMAND")
            .stdin(std::process::Stdio::piped())
            .stdout(std::process::Stdio::piped())
            .stderr(std::process::Stdio::null())
            .spawn()
            .unwrap();
        let stdin = child.stdin.take();
        let stdout = child.stdout.take().unwrap();
        let (tx, rx) = std::sync::mpsc::channel();
        std::thread::spawn(move || {
            let mut reader = std::io::BufReader::new(stdout);
            let mut line = String::new();
            let _ = reader.read_line(&mut line);
            let _ = tx.send(line);
            // Keep the pipe open to its end, so a later write by the core cannot meet a closed pipe.
            let _ = std::io::copy(&mut reader, &mut std::io::sink());
        });
        // From here `Drop` stops the core, even when an assertion fails.
        let mut core = Core { child, stdin, line: Value::Null };
        let line = rx.recv_timeout(Duration::from_secs(30)).expect("the core printed no endpoint line within 30 s");
        core.line = serde_json::from_str(line.trim()).unwrap_or_else(|_| panic!("the first line is not JSON: {line:?}"));
        core
    }

    fn api(&self) -> Api {
        Api::new(format!("http://127.0.0.1:{}", self.line["port"]), self.line["token"].as_str().unwrap())
    }

    /// What the kernel does when the app dies: the pipe's write end closes.
    fn close_stdin(&mut self) {
        self.stdin = None;
    }

    async fn exit_within(&mut self, within: Duration) -> Option<std::process::ExitStatus> {
        let end = Instant::now() + within;
        loop {
            if let Some(status) = self.child.try_wait().unwrap() {
                return Some(status);
            }
            if Instant::now() >= end {
                return None;
            }
            tokio::time::sleep(Duration::from_millis(25)).await;
        }
    }
}

impl Drop for Core {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

/// The login item as launchd runs it, or a `heron daemon` started in a terminal.
#[cfg(unix)]
struct Daemon(std::process::Child);

#[cfg(unix)]
impl Daemon {
    fn start(home: &Path, workspace: &Path, login_item: bool) -> Daemon {
        Daemon::of(Path::new(env!("CARGO_BIN_EXE_heron")), home, workspace, login_item)
    }

    fn of(program: &Path, home: &Path, workspace: &Path, login_item: bool) -> Daemon {
        std::fs::create_dir_all(workspace).unwrap();
        let mut run = std::process::Command::new(program);
        run.arg("daemon").current_dir(workspace).env("HERON_HOME", home).env("HERON_TEST_ISOLATION", "1").env("HERON_BASE_URL", "demo");
        for name in ["HERON_MODEL", "HERON_PROVIDER", "HERON_CLI_COMMAND", "XPC_SERVICE_NAME"] {
            run.env_remove(name);
        }
        if login_item {
            run.env("XPC_SERVICE_NAME", heron::service::LABEL);
        }
        Daemon(run.stdin(std::process::Stdio::null()).stdout(std::process::Stdio::null()).stderr(std::process::Stdio::null()).spawn().unwrap())
    }

    async fn owns_within(&mut self, home: &Path, within: Duration) -> bool {
        let end = Instant::now() + within;
        while Instant::now() < end {
            assert!(self.0.try_wait().unwrap().is_none(), "the daemon ended by itself");
            if background_is_taken(home) {
                return true;
            }
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        false
    }
}

#[cfg(unix)]
impl Drop for Daemon {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

#[cfg(unix)]
fn background_is_taken(home: &Path) -> bool {
    let Ok(file) = std::fs::OpenOptions::new().write(true).open(home.join("background.lock")) else { return false };
    let free = file.try_lock().is_ok();
    if free {
        let _ = file.unlock();
    }
    !free
}

#[cfg(unix)]
#[tokio::test]
async fn the_login_item_steps_back_while_heron_is_open_and_returns_when_it_closes() {
    let dir = tempfile::tempdir().unwrap();
    let (home, ws) = (dir.path().join("home"), dir.path().join("ws"));
    let mut helper = Daemon::start(&home, &ws, true);
    assert!(helper.owns_within(&home, Duration::from_secs(30)).await, "the login item works while Heron is closed");

    // Heron opens: its first line already says that it runs the background work.
    let mut core = Core::start(&home, &ws);
    assert_eq!(core.line["background_owner"], true, "{}", core.line);
    assert!(helper.0.try_wait().unwrap().is_some_and(|s| s.success()), "the login item left");

    // launchd starts it again. It waits without opening the data.
    let mut helper = Daemon::start(&home, &ws, true);
    tokio::time::sleep(Duration::from_secs(2)).await;
    assert!(helper.0.try_wait().unwrap().is_none(), "it waits");
    assert_eq!(core.api().get_json("/usage").await["background_owner"], true);

    core.close_stdin();
    assert!(core.exit_within(Duration::from_secs(5)).await.is_some());
    assert!(helper.owns_within(&home, Duration::from_secs(30)).await, "it takes over once Heron is closed");
}

#[cfg(unix)]
#[tokio::test]
async fn a_daemon_started_in_a_terminal_keeps_running_beside_the_app() {
    let dir = tempfile::tempdir().unwrap();
    let (home, ws) = (dir.path().join("home"), dir.path().join("ws"));
    let mut daemon = Daemon::start(&home, &ws, false);
    assert!(daemon.owns_within(&home, Duration::from_secs(30)).await);
    let core = Core::start(&home, &ws);
    assert_eq!(core.line["background_owner"], false, "nothing would start it again, so it is left alone");
    assert!(daemon.0.try_wait().unwrap().is_none());
}

/// The login item that 0.4.2 left running knows nothing of stepping back. A daemon in a terminal acts as
/// that one does. `HERON_TEST_OLD_BIN` names a released `heron` to take instead.
#[cfg(unix)]
#[tokio::test]
async fn a_login_item_from_before_the_update_ends_between_two_jobs_and_never_in_one() {
    use heron::handover::{retire, Retired};
    let dir = tempfile::tempdir().unwrap();
    let (home, ws) = (dir.path().join("home"), dir.path().join("ws"));
    let program = std::env::var_os("HERON_TEST_OLD_BIN").map_or_else(|| PathBuf::from(env!("CARGO_BIN_EXE_heron")), PathBuf::from);
    let mut old = Daemon::of(&program, &home, &ws, false);
    assert!(old.owns_within(&home, Duration::from_secs(30)).await);

    // A job under way: a live process holds the lease its row names.
    heron::journal::Lease::acquire(&home).unwrap();
    let db = rusqlite::Connection::open(home.join("heron.db")).unwrap();
    db.busy_timeout(Duration::from_secs(5)).unwrap();
    db.execute("INSERT INTO job_runs(schedule_id, name, due_at, started_at, status) VALUES (1, 'report', 1, 1, 'running')", []).unwrap();
    db.execute("INSERT INTO kv(k, v) VALUES ('job_proc:' || ?, ?)", rusqlite::params![db.last_insert_rowid(), heron::journal::proc_id()]).unwrap();
    assert_eq!(retire(&home, old.0.id() as i32), Retired::Busy);
    tokio::time::sleep(Duration::from_millis(200)).await;
    assert!(old.0.try_wait().unwrap().is_none() && background_is_taken(&home), "it goes on with its job");

    db.execute("UPDATE job_runs SET status='ok'", []).unwrap();
    assert_eq!(retire(&home, old.0.id() as i32), Retired::Ended);
    assert!(!background_is_taken(&home));
    assert!(!old.0.wait().unwrap().success());
}

/// Every file under `dir`, as bytes.
fn files_under(dir: &Path) -> Vec<(PathBuf, Vec<u8>)> {
    let mut out = vec![];
    let Ok(entries) = std::fs::read_dir(dir) else { return out };
    for entry in entries.flatten() {
        let path = entry.path();
        if path.is_dir() {
            out.extend(files_under(&path));
        } else if let Ok(bytes) = std::fs::read(&path) {
            out.push((path, bytes));
        }
    }
    out
}

#[tokio::test]
async fn api_print_endpoint_prints_port_and_token() {
    let dir = tempfile::tempdir().unwrap();
    let home = dir.path().join("home");
    let mut core = Core::start(&home, &dir.path().join("ws"));

    let line = core.line.clone();
    let keys: BTreeSet<&str> = line.as_object().unwrap().keys().map(String::as_str).collect();
    assert_eq!(keys, BTreeSet::from(["background_owner", "port", "token", "version"]), "{line}");
    let port = line["port"].as_u64().unwrap();
    assert!((1..=65535).contains(&port), "{line}");
    let token = line["token"].as_str().unwrap();
    assert_eq!(token.len(), 64, "{line}");
    assert!(token.bytes().all(|b| b.is_ascii_hexdigit()), "{line}");
    assert_eq!(line["background_owner"], true);
    assert_eq!(line["version"], env!("CARGO_PKG_VERSION"));

    // The token opens the port the line names, and only the token does.
    let api = core.api();
    let state = api.get_json("/state").await;
    assert_eq!((state["demo"].as_bool(), state["version"].as_str()), (Some(true), Some(env!("CARGO_PKG_VERSION"))), "{state}");
    assert_eq!(api.http.get(format!("{}/api/state", api.base)).send().await.unwrap().status(), 401);
    assert_eq!(api.http.get(format!("{}/api/state", api.base)).header("x-heron-token", "wrong").send().await.unwrap().status(), 401);

    // The endpoint goes through the pipe and nowhere else: no file in the home holds the token.
    for (path, bytes) in files_under(&home) {
        assert!(!bytes.windows(token.len()).any(|w| w == token.as_bytes()), "{} holds the token", path.display());
    }

    core.close_stdin();
    assert!(core.exit_within(Duration::from_secs(5)).await.is_some(), "the core stops once its stdin is closed");
}

#[tokio::test]
async fn core_exits_when_app_dies() {
    let dir = tempfile::tempdir().unwrap();
    let mut core = Core::start(&dir.path().join("home"), &dir.path().join("ws"));
    let api = core.api();
    assert_eq!(api.get("/state").send().await.unwrap().status(), 200, "the core is serving");
    assert!(core.exit_within(Duration::from_millis(500)).await.is_none(), "it keeps running while the app's pipe is open");

    // The app dies: the kernel closes its end of the pipe. The core must follow within 5 seconds.
    let died = Instant::now();
    core.close_stdin();
    let status = core.exit_within(Duration::from_secs(5)).await.unwrap_or_else(|| panic!("the core was still running {:?} after its stdin closed", died.elapsed()));
    assert!(status.success(), "{status:?}");
    // Nothing is left listening on its port.
    assert!(api.get("/state").send().await.is_err(), "the port is closed");
}

#[tokio::test]
async fn mode_survives_restart() {
    let dir = tempfile::tempdir().unwrap();
    let home = dir.path().join("home");
    let workspace = dir.path().join("ws");

    let mut first = Core::start(&home, &workspace);
    let api = first.api();
    assert_eq!(api.get_json("/state").await["mode"], "ask", "the default");
    assert_eq!(api.post_json("/mode", json!({"mode": "auto"})).await["mode"], "auto");
    assert_eq!(api.get_json("/state").await["mode"], "auto");
    first.close_stdin();
    assert!(first.exit_within(Duration::from_secs(5)).await.unwrap().success());

    // A new core on the same home starts in the mode the user chose.
    let mut second = Core::start(&home, &workspace);
    let api = second.api();
    assert_eq!(api.get_json("/state").await["mode"], "auto", "the mode survived the restart");
    // A mode that does not exist changes nothing, here or after another restart.
    assert_eq!(api.status_of_post("/mode", json!({"mode": "bogus"})).await, 400);
    assert_eq!(api.post_json("/mode", json!({"mode": "readonly"})).await["mode"], "readonly");
    second.close_stdin();
    assert!(second.exit_within(Duration::from_secs(5)).await.unwrap().success());
    let third = Core::start(&home, &workspace);
    assert_eq!(third.api().get_json("/state").await["mode"], "readonly");
}

#[tokio::test]
async fn risk_notice_blocks_chat_until_accepted() {
    let dir = tempfile::tempdir().unwrap();
    let app = scripted_app(dir.path(), vec![Message::assistant("Hello.")], |_| {}).await;
    let store = app.store.clone();
    let api = serve(app).await;

    if heron::risk_notice::required() {
        // macOS (Q11): no turn runs, and no conversation is created, until the notice is accepted.
        let refused = api.post("/chat").json(&json!({"message": "hi"})).send().await.unwrap();
        assert_eq!(refused.status(), 428);
        assert_eq!(refused.json::<Value>().await.unwrap(), json!({"error": "risk_notice_not_accepted"}));
        assert!(api.get_json("/sessions").await.as_array().unwrap().is_empty(), "no session row was created");
        let state = api.get_json("/state").await;
        assert_eq!((state["risk_notice_required"].as_bool(), state["risk_notice_accepted"].as_bool()), (Some(true), Some(false)));

        // The notice is accepted over the API, and only in its current version.
        let notice = api.get_json("/risk-notice").await;
        let version = notice["version"].as_u64().unwrap();
        assert_eq!((notice["accepted_version"].clone(), notice["required"].as_bool()), (Value::Null, Some(true)));
        assert_eq!(notice["text"], heron::risk_notice::TEXT);
        assert_eq!(api.status_of_post("/risk-notice", json!({"version": version + 1})).await, 409);
        assert_eq!(api.status_of_post("/chat", json!({"message": "hi"})).await, 428, "a refused acceptance unblocks nothing");
        assert_eq!(api.status_of_post("/risk-notice", json!({"version": version})).await, 204);
        assert_eq!(api.get_json("/risk-notice").await["accepted_version"], version);
        assert_eq!(api.get_json("/state").await["risk_notice_accepted"], true);
        assert!(heron::risk_notice::accepted(&store), "the acceptance is stored");
    } else {
        // Elsewhere the notice is not required: chat runs without it.
        let state = api.get_json("/state").await;
        assert_eq!(state["risk_notice_required"], false);
        assert!(!heron::risk_notice::accepted(&store));
    }

    let events = api.chat(json!({"message": "hi"})).await.all().await;
    assert_eq!(events[0]["type"], "session");
    assert_eq!(find(&events, "done")["text"], "Hello.");
    assert_eq!(api.get_json("/sessions").await.as_array().unwrap().len(), 1);
}

// ---------- spoken turns: POST /api/voice/utterance ----------

/// A spoken turn's body. With `evidence` it carries numbers that would pass every identity check
/// if anything trusted them.
fn spoken(source: &str, text: &str, session_id: Option<&str>, evidence: bool) -> Value {
    let mut body = json!({"text": text, "source": source, "utterance": {"start_ms": 1_000, "end_ms": 2_500}, "heron_speaking": false});
    if evidence {
        body["evidence"] = json!({"faces_min": 1, "faces_max": 1, "face_span_ms": {"start": 500, "end": 3_000}, "face_score": 0.99, "voice_score": 0.99, "face_samples": 6, "enrollment_version": "v1"});
    }
    if let Some(id) = session_id {
        body["session_id"] = json!(id);
    }
    body
}

/// A spoken turn's stream: its `verdict` first, then the run.
async fn hear(api: &Api, body: Value) -> Vec<Value> {
    Sse::open(api.post("/voice/utterance").json(&body)).await.all().await
}

fn session_count(app: &App) -> usize {
    app.store.list_sessions(10_000, true).unwrap().len()
}

#[tokio::test]
async fn api_utterance_without_evidence_is_desk_session() {
    let dir = tempfile::tempdir().unwrap();
    let app = scripted_app(dir.path(), vec![Message::assistant("Your calendar is clear.")], |cfg| cfg.agent.agent_link = true).await;
    heron::risk_notice::accept_current(&app.store).unwrap();
    let mine = heron::agent::Session::create(&app.store, "mine").unwrap();
    let api = serve(app.clone()).await;

    // Heard at the desk with no evidence: outside content, in a desk conversation of its own, even
    // though the request names the owner's conversation.
    let events = hear(&api, spoken("desk", "Heron, what's on my calendar?", Some(&mine.id), false)).await;
    assert_eq!(types(&events)[..2], ["verdict", "session"], "{events:?}");
    let verdict = &events[0];
    assert_eq!((verdict["verdict"].as_str(), verdict["reason"].as_str()), (Some("outside"), Some("no_evidence")), "{verdict}");
    let sid = verdict["session_id"].as_str().unwrap().to_string();
    assert_ne!(sid, mine.id);
    assert_eq!(find(&events, "session")["id"], json!(sid));
    assert_eq!(find(&events, "done")["text"], "Your calendar is clear.");
    assert_eq!(types(&events).last().copied(), Some("run_end"));

    assert_eq!(app.store.session_origin(&sid).as_deref(), Some("desk"));
    assert!(app.store.kv_get(&format!("tainted:{sid}")).is_some(), "a desk conversation is tainted from creation");
    let said = app.store.load_messages(&sid).unwrap();
    assert!(said[0].text().contains("<untrusted_content source=\"heard at the desk\">") && said[0].text().contains("what's on my calendar"), "{:?}", said[0].text());
    assert!(app.store.load_messages(&mine.id).unwrap().is_empty(), "the owner's conversation is untouched");
    assert!(app.store.kv_get(&format!("tainted:{}", mine.id)).is_none());

    // The sessions list says where the conversation came from. The owner's own is empty, so it is not listed.
    let list = api.get_json("/sessions").await;
    let listed = list.as_array().unwrap().iter().find(|s| s["id"] == json!(sid)).unwrap_or_else(|| panic!("{sid} missing from {list}"));
    assert_eq!(listed["origin"], "desk");
    assert!(list.as_array().unwrap().iter().all(|s| s["id"] != json!(mine.id)), "{list}");

    // The audit row names the verdict and source, never the words.
    let rows = app.store.audit_log(50).unwrap();
    let row = rows.iter().find(|r| r.tool == "desk utterance").expect("an audit row");
    assert_eq!((row.session_id.as_str(), row.decision.as_str(), row.result.as_str()), (sid.as_str(), "outside(no_evidence)", "source=desk"));
    assert!(!row.args.contains("calendar") && !row.result.contains("calendar"), "{row:?}");
}

#[tokio::test]
async fn api_desk_utterance_when_link_off_is_409() {
    let dir = tempfile::tempdir().unwrap();
    let app = scripted_app(dir.path(), vec![Message::assistant("Heard you.")], |_| {}).await;
    heron::risk_notice::accept_current(&app.store).unwrap();
    let api = serve(app.clone()).await;
    let before = session_count(&app);

    // Agent Link is off: Heron is not listening at the desk, with or without evidence.
    for evidence in [false, true] {
        let response = api.post("/voice/utterance").json(&spoken("desk", "Heron, what's next?", None, evidence)).send().await.unwrap();
        assert_eq!(response.status(), 409, "evidence {evidence}");
    }
    assert_eq!(session_count(&app), before, "nothing is stored while Agent Link is off");
    assert!(app.store.audit_log(50).unwrap().iter().all(|r| r.tool != "desk utterance"));

    // Turned on in Settings, the same turn is taken. Saving settings rebuilds the model client from
    // config, so the scripted one goes back in.
    let settings = api.post_json("/settings", json!({"agent_link": true})).await;
    assert_eq!((settings["agent_link"].clone(), settings["link_owner_verdict"].clone()), (json!(true), json!(false)));
    app.llm.swap(Arc::new(ScriptedLlm::new(vec![Message::assistant("Heard you.")])));
    let events = hear(&api, spoken("desk", "Heron, what's next?", None, false)).await;
    assert_eq!(events[0]["type"], "verdict", "{events:?}");
    assert_eq!(find(&events, "done")["text"], "Heard you.");
    assert_eq!(session_count(&app), before + 1);

    // Off again: refused again.
    api.post_json("/settings", json!({"agent_link": false})).await;
    assert_eq!(api.status_of_post("/voice/utterance", spoken("desk", "Heron, again", None, false)).await, 409);
    assert_eq!(session_count(&app), before + 1);
}

#[tokio::test]
async fn api_talk_utterance_when_link_off_is_outside() {
    let dir = tempfile::tempdir().unwrap();
    // Even with "Trust my verified voice" on, and evidence that would pass every check: Agent Link
    // is off, so the evidence is dropped and the turn is outside content.
    let app = scripted_app(dir.path(), vec![Message::assistant("Here is your calendar.")], |cfg| cfg.agent.link_owner_verdict = true).await;
    heron::risk_notice::accept_current(&app.store).unwrap();
    let mine = heron::agent::Session::create(&app.store, "mine").unwrap();
    let api = serve(app.clone()).await;

    let events = hear(&api, spoken("talk", "what's on my calendar", Some(&mine.id), true)).await;
    assert_eq!(types(&events)[..2], ["verdict", "session"], "{events:?}");
    let verdict = &events[0];
    assert_eq!((verdict["verdict"].as_str(), verdict["reason"].as_str()), (Some("outside"), Some("no_evidence")), "{verdict}");
    let sid = verdict["session_id"].as_str().unwrap().to_string();
    assert_ne!(sid, mine.id);
    assert_eq!(find(&events, "session")["id"], json!(sid));
    assert_eq!(find(&events, "done")["text"], "Here is your calendar.");

    assert_eq!(app.store.session_origin(&sid).as_deref(), Some("talk"));
    assert!(app.store.kv_get(&format!("tainted:{sid}")).is_some(), "a Talk conversation is tainted from creation");
    let said = app.store.load_messages(&sid).unwrap();
    assert!(said[0].text().contains("<untrusted_content source=\"heard at the desk\">") && said[0].text().contains("what's on my calendar"), "{:?}", said[0].text());
    assert!(app.store.load_messages(&mine.id).unwrap().is_empty(), "the owner's conversation is untouched");
    assert!(app.store.kv_get(&format!("tainted:{}", mine.id)).is_none());
    let rows = app.store.audit_log(50).unwrap();
    let row = rows.iter().find(|r| r.tool == "desk utterance").expect("an audit row");
    assert_eq!((row.session_id.as_str(), row.decision.as_str(), row.result.as_str()), (sid.as_str(), "outside(no_evidence)", "source=talk"));
}

// ---------- the recorded API fixtures (U4 decodes these) ----------

const FIXTURES: &str = concat!(env!("CARGO_MANIFEST_DIR"), "/tests/fixtures/api");

/// The text with each temporary folder's path replaced, so a recording does not depend on the machine.
fn scrub(text: &str, folders: &[String]) -> String {
    let mut text = text.to_string();
    for folder in folders {
        text = text.replace(folder.as_str(), "/tmp/heron-fixture");
    }
    text
}

/// Every key path in `v`, arrays flattened, plus the paths whose value tells nothing about their
/// keys: `null` and an empty array.
fn key_paths(v: &Value, prefix: &str, all: &mut BTreeSet<String>, unknown: &mut BTreeSet<String>) {
    match v {
        Value::Object(map) => {
            for (key, value) in map {
                let path = format!("{prefix}.{key}");
                all.insert(path.clone());
                key_paths(value, &path, all, unknown);
            }
        }
        Value::Array(items) => {
            if items.is_empty() {
                unknown.insert(prefix.to_string());
            }
            for item in items {
                key_paths(item, &format!("{prefix}[]"), all, unknown);
            }
        }
        Value::Null => {
            unknown.insert(prefix.to_string());
        }
        _ => {}
    }
}

/// How the keys of `live` differ from those of `recorded`. Where either side has `null` or an empty
/// array, what lies below it is not compared. Values are never compared.
fn key_differences(recorded: &Value, live: &Value) -> Vec<String> {
    let (mut want, mut have, mut unknown) = (BTreeSet::new(), BTreeSet::new(), BTreeSet::new());
    key_paths(recorded, "$", &mut want, &mut unknown);
    key_paths(live, "$", &mut have, &mut unknown);
    let below_unknown = |path: &String| unknown.iter().any(|u| path.len() > u.len() && path.starts_with(u.as_str()) && matches!(path.as_bytes()[u.len()], b'.' | b'['));
    let missing = want.difference(&have).filter(|p| !below_unknown(p)).map(|p| format!("the live core no longer has {p}"));
    let extra = have.difference(&want).filter(|p| !below_unknown(p)).map(|p| format!("the live core has {p}, which the recording lacks"));
    missing.chain(extra).collect()
}

fn fixture_path(name: &str) -> PathBuf {
    Path::new(FIXTURES).join(name)
}

/// Record `text` as the fixture when it is missing; otherwise hand back what was recorded.
fn recorded_or_write(name: &str, text: &str) -> Option<String> {
    let path = fixture_path(name);
    match std::fs::read_to_string(&path) {
        Ok(recorded) => Some(recorded),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
            std::fs::create_dir_all(path.parent().unwrap()).unwrap();
            std::fs::write(&path, text).unwrap();
            None
        }
        Err(e) => panic!("cannot read {}: {e}", path.display()),
    }
}

/// One response the Mac app decodes: recorded when missing, otherwise checked for the same keys.
fn check_response_fixture(name: &str, live: &Value, folders: &[String]) {
    let live: Value = serde_json::from_str(&scrub(&live.to_string(), folders)).unwrap();
    let Some(recorded) = recorded_or_write(name, &format!("{}\n", serde_json::to_string_pretty(&live).unwrap())) else { return };
    let recorded: Value = serde_json::from_str(&recorded).unwrap_or_else(|e| panic!("{name} is not JSON: {e}"));
    let differences = key_differences(&recorded, &live);
    assert!(differences.is_empty(), "{name} no longer matches the live core (delete tests/fixtures/api/{name} to record it again, then update U4's models):\n{}", differences.join("\n"));
}

/// An event stream with `seq` and every id replaced by a fixed value, so the file is deterministic.
fn normalize_stream(events: &[Value], folders: &[String]) -> Vec<Value> {
    use std::collections::HashMap;
    let mut tool_ids: HashMap<String, String> = HashMap::new();
    let mut approval_ids: HashMap<String, String> = HashMap::new();
    let mut out = vec![];
    for (i, event) in events.iter().enumerate() {
        let mut event: Value = serde_json::from_str(&scrub(&event.to_string(), folders)).unwrap();
        let object = event.as_object_mut().unwrap();
        object.insert("seq".into(), json!(i + 1));
        object.insert("run_id".into(), json!("run-1"));
        object.insert("session_id".into(), json!("session-1"));
        let kind = object["type"].as_str().unwrap().to_string();
        let ids = match kind.as_str() {
            "session" => {
                object.insert("id".into(), json!("session-1"));
                None
            }
            "tool_start" | "tool_end" => Some((&mut tool_ids, "tool")),
            "approval" | "approval_resolved" | "approval_parked" => Some((&mut approval_ids, "approval")),
            _ => None,
        };
        if let Some((ids, prefix)) = ids {
            let old = object["id"].as_str().unwrap().to_string();
            let next = format!("{prefix}-{}", ids.len() + 1);
            let fixed = ids.entry(old).or_insert(next).clone();
            object.insert("id".into(), json!(fixed));
            if object.contains_key("parked_id") {
                object.insert("parked_id".into(), json!(1));
            }
        }
        out.push(event);
    }
    out
}

/// Each event type with the keys any event of that type has.
fn stream_shape(events: &[Value]) -> BTreeMap<String, BTreeSet<String>> {
    let mut shape: BTreeMap<String, BTreeSet<String>> = BTreeMap::new();
    for event in events {
        shape.entry(event["type"].as_str().unwrap().to_string()).or_default().extend(event.as_object().unwrap().keys().cloned());
    }
    shape
}

/// One recorded run: written as JSON lines when the file is missing, otherwise checked for the same
/// event types with the same keys. How many `text` events a reply streams in is not part of it.
fn check_stream_fixture(name: &str, live: &[Value]) {
    let lines: String = live.iter().map(|e| format!("{e}\n")).collect();
    let Some(recorded) = recorded_or_write(name, &lines) else { return };
    let recorded: Vec<Value> = recorded.lines().map(|l| serde_json::from_str(l).unwrap_or_else(|e| panic!("{name}: {l:?}: {e}"))).collect();
    assert!(!recorded.is_empty(), "{name} is empty");
    assert_eq!(stream_shape(&recorded), stream_shape(live), "{name} no longer matches the live core (delete tests/fixtures/api/{name} to record it again, then update U4's models)");
}

/// A model that fails its first call, which ends the turn with `error` and `run_end` (M16).
/// (`ScriptedLlm` has no failure mode, and nothing in the plan adds one, so the test brings its own.)
struct FailingLlm;

#[async_trait::async_trait]
impl Llm for FailingLlm {
    async fn chat(&self, _req: ChatRequest, _on_delta: heron::llm::DeltaFn<'_>) -> anyhow::Result<heron::llm::ChatResponse> {
        anyhow::bail!("the model is unavailable (scripted failure)")
    }
}

/// Start a run on `api` and read `/api/events` to its `run_end`, answering approvals with `once`.
async fn record_run(api: &Api, message: &str) -> Vec<Value> {
    let mut events = api.events(None).await;
    // Subscribed before the run starts; the chat response is not read, only kept open.
    let _chat = api.post("/chat").json(&json!({"message": message})).send().await.unwrap();
    let mut out = vec![];
    while let Some(event) = events.next().await {
        if event["type"] == "approval" {
            api.approve(&event["id"], "once").await;
        }
        let end = event["type"] == "run_end";
        out.push(event);
        if end {
            return out;
        }
    }
    panic!("the event stream ended before run_end: {out:?}");
}

/// The fixture comparison itself, which needs no core: what it catches and what it lets through.
#[test]
fn fixture_comparison_catches_key_drift_and_ignores_values() {
    let recorded = json!({"a": 1, "list": [{"x": 1}, {"y": 2}], "nested": {"k": "v"}, "maybe": null, "none": []});
    assert!(key_differences(&recorded, &recorded).is_empty());
    // Values, the order of items and which item has which key do not matter.
    let same_keys = json!({"a": "text", "list": [{"y": 9}, {"x": 8}], "nested": {"k": 3}, "maybe": null, "none": []});
    assert!(key_differences(&recorded, &same_keys).is_empty(), "{:?}", key_differences(&recorded, &same_keys));
    // Below a `null` or an empty array in the recording there is nothing to compare.
    let filled = json!({"a": 1, "list": [{"x": 1, "y": 1}], "nested": {"k": "v"}, "maybe": {"anything": true}, "none": [{"item": 1}]});
    assert!(key_differences(&recorded, &filled).is_empty(), "{:?}", key_differences(&recorded, &filled));
    // A key that went away, a key that appeared, and a key that moved into or out of an array's items.
    let removed = json!({"list": [{"x": 1}, {"y": 2}], "nested": {"k": "v"}, "maybe": null, "none": []});
    assert_eq!(key_differences(&recorded, &removed), ["the live core no longer has $.a"]);
    let added = json!({"a": 1, "extra": 1, "list": [{"x": 1}, {"y": 2}], "nested": {"k": "v"}, "maybe": null, "none": []});
    assert_eq!(key_differences(&recorded, &added), ["the live core has $.extra, which the recording lacks"]);
    let lost_item_key = json!({"a": 1, "list": [{"x": 1}], "nested": {"k": "v"}, "maybe": null, "none": []});
    assert_eq!(key_differences(&recorded, &lost_item_key), ["the live core no longer has $.list[].y"]);
    let renamed = json!({"a": 1, "list": [{"x": 1}, {"y": 2}], "nested": {"renamed": "v"}, "maybe": null, "none": []});
    assert_eq!(key_differences(&recorded, &renamed).len(), 2);
}

#[test]
fn recorded_streams_are_fixed_and_compared_by_event_type() {
    let tmp = vec!["/var/folders/x/T/tmp1".to_string()];
    let raw = vec![
        json!({"type": "session", "id": "real-sid", "run_id": "real-run", "session_id": "real-sid", "seq": 41}),
        json!({"type": "approval", "id": "uuid-a", "tool": "write_file", "summary": "write /var/folders/x/T/tmp1/ws/plan.md", "run_id": "real-run", "session_id": "real-sid", "seq": 42}),
        json!({"type": "approval_resolved", "id": "uuid-a", "decision": "once", "run_id": "real-run", "session_id": "real-sid", "seq": 43}),
        json!({"type": "tool_start", "id": "call_1", "name": "write_file", "run_id": "real-run", "session_id": "real-sid", "seq": 44}),
        json!({"type": "tool_end", "id": "call_1", "name": "write_file", "ok": true, "run_id": "real-run", "session_id": "real-sid", "seq": 45}),
        json!({"type": "run_end", "run_id": "real-run", "session_id": "real-sid", "seq": 46}),
    ];
    let fixed = normalize_stream(&raw, &tmp);
    assert_eq!(fixed.iter().map(seq_of).collect::<Vec<_>>(), [1, 2, 3, 4, 5, 6]);
    assert!(fixed.iter().all(|e| e["run_id"] == "run-1" && e["session_id"] == "session-1"), "{fixed:?}");
    assert_eq!(fixed[0]["id"], "session-1");
    assert_eq!((&fixed[1]["id"], &fixed[2]["id"]), (&json!("approval-1"), &json!("approval-1")), "one approval keeps one id");
    assert_eq!((&fixed[3]["id"], &fixed[4]["id"]), (&json!("tool-1"), &json!("tool-1")), "one tool call keeps one id");
    assert_eq!(fixed[1]["summary"], "write /tmp/heron-fixture/ws/plan.md", "the machine's folder is gone");
    // The same run again, with other ids, gives the same recording.
    let other: Vec<Value> = raw.iter().map(|e| serde_json::from_str(&e.to_string().replace("uuid-a", "uuid-b").replace("call_1", "call_2")).unwrap()).collect();
    assert_eq!(normalize_stream(&other, &tmp), fixed);
    // A stream is compared by its event types and their keys, so a differently chatty reply still matches.
    let mut chattier = fixed.clone();
    chattier.insert(1, json!({"type": "text", "text": "a", "seq": 2, "run_id": "run-1", "session_id": "session-1"}));
    chattier.insert(1, json!({"type": "text", "text": "b", "seq": 2, "run_id": "run-1", "session_id": "session-1"}));
    let mut with_text = fixed.clone();
    with_text.insert(1, json!({"type": "text", "text": "c", "seq": 2, "run_id": "run-1", "session_id": "session-1"}));
    assert_eq!(stream_shape(&chattier), stream_shape(&with_text));
    assert_ne!(stream_shape(&fixed), stream_shape(&with_text), "a new event type is a difference");
    let mut renamed_key = with_text.clone();
    renamed_key[1] = json!({"type": "text", "body": "c", "seq": 2, "run_id": "run-1", "session_id": "session-1"});
    assert_ne!(stream_shape(&renamed_key), stream_shape(&with_text), "a changed key is a difference");
}

#[tokio::test]
async fn api_fixtures_match_the_live_core() {
    let dir = tempfile::tempdir().unwrap();
    let mut folders = vec![dir.path().to_string_lossy().to_string(), dunce::canonicalize(dir.path()).unwrap().to_string_lossy().to_string()];
    folders.sort_by_key(|f| std::cmp::Reverse(f.len()));
    folders.dedup();
    let demo_config = |home: &str| {
        let mut cfg = Config { home: dir.path().join(home), ..Default::default() };
        cfg.llm.base_url = "demo".into();
        cfg.llm.api_key_env = "HERON_TEST_NO_SUCH_KEY".into();
        cfg.agent.auto_memory = false;
        cfg.agent.ambient_context = false;
        cfg
    };

    // A core on the demo model. Its demo tool call asks, and the turn is approved.
    let app = Arc::new(App::build(demo_config("home"), dir.path().join("ws")).await.unwrap());
    heron::risk_notice::accept_current(&app.store).unwrap();
    let api = serve(app.clone()).await;
    let approval_run = record_run(&api, "Save a plan as plan.md").await;
    let kinds = types(&approval_run);
    for wanted in ["session", "approval", "approval_resolved", "tool_start", "tool_end", "done", "run_end"] {
        assert!(kinds.contains(&wanted), "the demo turn has no {wanted}: {kinds:?}");
    }
    assert_eq!((kinds[0], *kinds.last().unwrap()), ("session", "run_end"));
    assert_eq!(find(&approval_run, "approval_resolved")["decision"], "once");
    let sid = approval_run[0]["id"].as_str().unwrap().to_string();

    // Something in every list the app shows: a waiting approval and a standing permission.
    app.store.park_approval(&sid, "write_file", r#"{"path":"later.txt","content":"later"}"#, "Write later.txt", "later.txt", heron::permissions::Effect::WorkspaceWrite.label(), false, "user").unwrap();
    app.policy.add_allow("shell:git *").unwrap();
    app.persist_rules().unwrap();
    // And a "never" rule, on a tool the demo turn did not use.
    app.set_tool_setting("web_fetch", "never").unwrap();
    api.post_json("/memories", json!({"content": "The user plays the cello", "kind": "profile"})).await;

    let responses = [
        ("state.json", api.get_json("/state").await),
        ("sessions.json", api.get_json("/sessions").await),
        ("session.json", api.get_json(&format!("/sessions/{sid}")).await),
        ("approvals.json", api.get_json("/approvals").await),
        ("providers.json", api.get_json("/providers").await),
        ("grants.json", api.get_json("/grants").await),
        ("settings.json", api.get_json("/settings").await),
        ("risk-notice.json", api.get_json("/risk-notice").await),
        ("persona.json", api.get_json("/persona").await),
        ("today.json", api.get_json("/today").await),
        ("audit.json", api.get_json("/audit").await),
        ("nevers.json", api.get_json("/nevers").await),
    ];
    // A recording with an empty list would teach U4's decoder nothing about its items.
    for (name, list) in [("sessions.json", &responses[1].1), ("approvals.json", &responses[3].1), ("providers.json", &responses[4].1), ("grants.json", &responses[5].1), ("audit.json", &responses[10].1["entries"]), ("nevers.json", &responses[11].1)] {
        assert!(!list.as_array().unwrap().is_empty(), "{name} has no items to record");
    }
    // M9: the activity log says which model acted.
    let entry = &responses[10].1["entries"][0];
    assert!(entry.get("provider").is_some() && entry.get("cli_version").is_some(), "{entry}");
    for (name, live) in &responses {
        check_response_fixture(name, live, &folders);
    }
    check_stream_fixture("events-approval.jsonl", &normalize_stream(&approval_run, &folders));

    // A second core, whose model fails its first call: the turn ends with `error` and `run_end`.
    let failing_store = Store::open(&dir.path().join("failing-home/heron.db")).unwrap();
    let failing = Arc::new(App::assemble(demo_config("failing-home"), dir.path().join("failing-ws"), failing_store, Arc::new(FailingLlm)).await.unwrap());
    heron::risk_notice::accept_current(&failing.store).unwrap();
    let failing_api = serve(failing).await;
    let error_run = record_run(&failing_api, "Hello").await;
    let kinds = types(&error_run);
    assert_eq!((kinds[0], kinds[kinds.len() - 2], kinds[kinds.len() - 1]), ("session", "error", "run_end"), "{kinds:?}");
    let error = &error_run[error_run.len() - 2];
    assert!(error["message"].as_str().unwrap().contains("scripted failure"), "{error}");
    assert!(error.get("code").is_some(), "{error}");
    check_stream_fixture("events-error.jsonl", &normalize_stream(&error_run, &folders));
}

/// `GET/POST/DELETE /api/ask-rules` (heron-parity.md CUJ P-4): an ask rule added over the API is saved in
/// `config.toml`, listed with its tool, refused when it is not a glob, and removed exactly as written. A
/// never rule is not an ask rule, so DELETE leaves it alone.
#[tokio::test(flavor = "multi_thread")]
async fn api_ask_rules_round_trip() {
    let dir = tempfile::tempdir().unwrap();
    let app = scripted_app(dir.path(), vec![], |c| c.permissions.deny = vec!["web_fetch:*competitor.com*".into()]).await;
    let api = serve(app.clone()).await;
    assert_eq!(api.get_json("/ask-rules").await, json!([]));

    let added = api.post_json("/ask-rules", json!({"rule": "shell:*git push*"})).await;
    assert_eq!(added, json!([{"rule": "shell:*git push*", "tool": "shell", "in_file": true}]));
    let listed = api.get_json("/ask-rules").await;
    assert_eq!(listed, added);
    check_response_fixture("ask-rules.json", &listed, &[]);
    let on_disk = Config::read_saved(&dir.path().join("home")).unwrap();
    assert_eq!(on_disk.permissions.ask, vec!["shell:*git push*".to_string()]);
    assert!(app.policy.once_only("shell", "git push && rm -rf build"), "the live policy asks for it, once only");

    let bad = api.post("/ask-rules").json(&json!({"rule": "shell:[push"})).send().await.unwrap();
    assert_eq!(bad.status().as_u16(), 400);
    assert_eq!(bad.json::<Value>().await.unwrap()["error"], "bad_rule");

    let delete = |rule: &str| api.http.delete(format!("{}/api/ask-rules", api.base)).header("x-heron-token", &api.token).json(&json!({"rule": rule})).send();
    assert_eq!(delete("web_fetch:*competitor.com*").await.unwrap().status().as_u16(), 404, "a never rule is not lifted here");
    assert!(app.policy.deny_rules().contains(&"web_fetch:*competitor.com*".to_string()));
    let removed = delete("shell:*git push*").await.unwrap();
    assert!(removed.status().is_success());
    assert_eq!(removed.json::<Value>().await.unwrap(), json!([]));
    assert!(Config::read_saved(&dir.path().join("home")).unwrap().permissions.ask.is_empty());
    assert_eq!(delete("shell:*git push*").await.unwrap().status().as_u16(), 404);
}

/// Memory review (Phase 2): an outside memory is listed unconfirmed, rewording it with `revise` keeps it
/// waiting and keeps the old wording as history, confirming it makes it the owner's, and deleting it
/// removes it. An unknown id is 404 for both new routes.
#[tokio::test(flavor = "multi_thread")]
async fn api_memory_review_round_trip() {
    let dir = tempfile::tempdir().unwrap();
    let app = scripted_app(dir.path(), vec![], |_| {}).await;
    let api = serve(app.clone()).await;
    let id = api.post_json("/memories", json!({"content": "Maria leads procurement at Northwind", "kind": "person", "source": "email", "confirmed": false})).await["id"].as_i64().unwrap();
    let listed = api.get_json("/memories").await;
    let row = listed.as_array().unwrap().iter().find(|m| m["id"] == id).cloned().unwrap();
    assert_eq!(row["confirmed"], false, "an outside memory waits for the owner: {row}");

    let revised = api.post_json(&format!("/memories/{id}/revise"), json!({"content": "Maria Alvarez leads procurement at Northwind"})).await;
    let new_id = revised["id"].as_i64().unwrap();
    assert_eq!(revised["confirmed"], false, "rewording does not confirm it");
    let history = api.get_json(&format!("/memories/{new_id}/history")).await;
    assert_eq!(history["history"], json!(["Maria leads procurement at Northwind"]));
    let texts: Vec<String> = api.get_json("/memories").await.as_array().unwrap().iter().map(|m| m["content"].as_str().unwrap().to_string()).collect();
    assert_eq!(texts, vec!["Maria Alvarez leads procurement at Northwind".to_string()], "only the current wording is listed");

    assert_eq!(api.post_json(&format!("/memories/{new_id}/confirm"), json!({})).await["confirmed"], true);
    let row = api.get_json("/memories").await.as_array().unwrap()[0].clone();
    assert_eq!(row["confirmed"], true);

    assert_eq!(api.status_of_post(&format!("/memories/{new_id}/revise"), json!({"content": "x"})).await, 400);
    assert_eq!(api.status_of_post("/memories/99999/revise", json!({"content": "no such memory"})).await, 404);
    assert_eq!(api.get("/memories/99999/history").send().await.unwrap().status().as_u16(), 404);

    let deleted = api.http.delete(format!("{}/api/memories/{new_id}", api.base)).header("x-heron-token", &api.token).send().await.unwrap();
    assert!(deleted.status().is_success());
    assert!(api.get_json("/memories").await.as_array().unwrap().is_empty());
}

/// Heron recipes (Phase 2): the bundled examples are listed, a preview names the permissions a recipe needs,
/// import is refused until a dry run of the same filled recipe, and the imported automation is off with no
/// permissions. It exports back as a recipe.
#[tokio::test(flavor = "multi_thread")]
async fn api_recipes_preview_dry_run_import_export() {
    let dir = tempfile::tempdir().unwrap();
    let app = scripted_app(dir.path(), vec![], |_| {}).await;
    let api = serve(app.clone()).await;
    let listed = api.get_json("/recipes").await;
    let ids: Vec<&str> = listed.as_array().unwrap().iter().map(|r| r["id"].as_str().unwrap()).collect();
    assert_eq!(ids, vec!["ticket-watch", "morning-agenda", "topic-digest"]);

    let values = json!({"url": "https://example.com/tickets", "phrase": "sold out"});
    let preview = api.post_json("/recipes/preview", json!({"bundled": "ticket-watch"})).await;
    assert_eq!(preview["missing"], json!(["url", "phrase"]), "{preview}");
    let preview = api.post_json("/recipes/preview", json!({"bundled": "ticket-watch", "values": values})).await;
    assert_eq!(preview["needs"][0]["tool"], "web_fetch", "{preview}");
    assert_eq!(preview["uses_model"], false);

    let body = json!({"bundled": "ticket-watch", "values": values});
    assert_eq!(api.status_of_post("/recipes/import", body.clone()).await, 409, "no dry run, no import");
    let dry = api.post_json("/recipes/dry-run", body.clone()).await;
    assert_eq!(dry["status"], "ok", "{dry}");
    assert!(dry["steps"][0]["output"].as_str().unwrap().starts_with("(dry run"), "{dry}");
    let mut with_check = body.clone();
    with_check["check"] = dry["check"].clone();
    let imported = api.post_json("/recipes/import", with_check).await;
    assert_eq!((imported["enabled"].clone(), imported["allow"].clone()), (json!(false), json!("")));
    let id = imported["id"].as_i64().unwrap();
    let saved = app.store.get_schedule(id).unwrap();
    assert!(!saved.enabled && saved.allow.is_empty());

    let exported = api.get_json(&format!("/recipes/export/{id}")).await;
    let text = exported["text"].as_str().unwrap();
    assert!(text.contains("https://example.com/tickets"), "{text}");
    let again = api.post_json("/recipes/preview", json!({"text": text})).await;
    assert_eq!(again["missing"], json!([]), "{again}");
    assert_eq!(api.status_of_post("/recipes/preview", json!({"text": "not a recipe"})).await, 400);
}

/// An activity row carries the same outside-content mark an approval card does: a step taken in a
/// conversation that has read outside content is `tainted` in `/api/audit`, a clean one is not, and
/// the chain still checks out with both kinds in it.
#[tokio::test]
async fn api_audit_marks_steps_taken_after_outside_content() {
    let dir = tempfile::tempdir().unwrap();
    std::fs::create_dir_all(dir.path().join("ws")).unwrap();
    let list = || ScriptedLlm::tool_call("list_dir", json!({"path": "."}));
    let script = vec![list(), Message::assistant("Clean."), list(), Message::assistant("Outside.")];
    let app = scripted_app(dir.path(), script, |_| {}).await;
    heron::risk_notice::accept_current(&app.store).unwrap();
    let clean = app.store.create_session("", "app").unwrap();
    let outside = app.store.create_session("", "app").unwrap();
    app.store.kv_set(&format!("tainted:{outside}"), "1").unwrap();
    let api = serve(app).await;

    api.chat(json!({"message": "list it", "session_id": clean})).await.all().await;
    api.chat(json!({"message": "list it", "session_id": outside})).await.all().await;

    let audit = api.get_json("/audit").await;
    assert_eq!(audit["intact"], true, "{audit}");
    let mark = |sid: &str| -> Vec<Value> {
        audit["entries"].as_array().unwrap().iter().filter(|e| e["session_id"] == sid && e["tool"] == "list_dir").map(|e| e["tainted"].clone()).collect()
    };
    assert_eq!(mark(&clean), vec![json!(false)], "{audit}");
    assert_eq!(mark(&outside), vec![json!(true)], "{audit}");
}

/// Each home gets a database key. In a throwaway home it must be the `db.key` file, never an entry in
/// the Keychain or Credential Manager: those outlive the folder, one for every run.
#[test]
fn a_throwaway_home_leaves_nothing_in_the_credential_store() {
    let dir = tempfile::tempdir().unwrap();
    // This test binary, which is recognized as a test run.
    let own = dir.path().join("own");
    std::fs::create_dir_all(&own).unwrap();
    drop(Store::open(&own.join("heron.db")).unwrap());
    let cfg = Config { home: own.clone(), ..Default::default() };
    cfg.store_secret("api_key", "sk-test").unwrap();
    assert_eq!(cfg.secret("api_key").as_deref(), Some("sk-test"));
    assert!(std::fs::read_to_string(own.join("secrets.json")).unwrap().contains("sk-test"));

    // A plain `heron`, as a script starts it: only the temporary home says so. The second run reads
    // back what the first one wrote.
    let plain = dir.path().join("plain");
    for _ in 0..2 {
        let out = std::process::Command::new(env!("CARGO_BIN_EXE_heron")).arg("tasks").env("HERON_HOME", &plain).env("HERON_BASE_URL", "demo").env_remove("HERON_TEST_ISOLATION").output().unwrap();
        assert!(out.status.success(), "{}", String::from_utf8_lossy(&out.stderr));
    }

    for home in [own, plain] {
        let key = std::fs::read_to_string(home.join("db.key")).unwrap_or_else(|e| panic!("{} has no key file: {e}", home.display()));
        assert_eq!(key.trim().len(), 64);
    }
}

fn bot_connect(home: &Path, args: &[&str], stdin: &str) -> std::process::Output {
    use std::io::Write;
    let mut child = std::process::Command::new(env!("CARGO_BIN_EXE_heron"))
        .args(["bot", "connect"])
        .args(args)
        .env("HERON_HOME", home)
        .env("HERON_TEST_ISOLATION", "1")
        .env("HERON_BASE_URL", "demo")
        .stdin(std::process::Stdio::piped())
        .stdout(std::process::Stdio::piped())
        .stderr(std::process::Stdio::piped())
        .spawn()
        .unwrap();
    child.stdin.take().unwrap().write_all(stdin.as_bytes()).unwrap();
    child.wait_with_output().unwrap()
}

#[test]
fn bot_connect_teams_asks_for_the_app_id_and_tenant_id_unless_given() {
    let dir = tempfile::tempdir().unwrap();
    let home = dir.path().join("home");
    let asked = bot_connect(&home, &["teams"], "\n\n\n");
    let stderr = String::from_utf8_lossy(&asked.stderr);
    assert!(!asked.status.success());
    assert!(stderr.contains("teams_app_id"), "it asks for the app id: {stderr}");
    let given = bot_connect(&home, &["teams", "--set", "teams_app_id=APP", "--set", "teams_tenant_id=TEN"], "\n");
    let stderr = String::from_utf8_lossy(&given.stderr);
    assert!(!stderr.contains("teams_app_id: ") && !stderr.contains("teams_tenant_id: "), "settings given as flags are not asked again: {stderr}");
    assert!(stderr.contains("teams_client_secret"), "{stderr}");
}

// ---------- Agent Link, Phase 3: speech, presence, identity and "look at this" ----------

#[tokio::test]
async fn api_speak_streams_pcm_or_reports_unavailable() {
    let dir = tempfile::tempdir().unwrap();
    let app = scripted_app(dir.path(), vec![], |_| {}).await;
    let api = serve(app).await;
    assert_eq!(api.get("/voice/speak?text=").send().await.unwrap().status(), 400, "empty text");
    let reply = api.get("/voice/speak?text=Hello%20there.").send().await.unwrap();
    match reply.status().as_u16() {
        // Kokoro is linked and its model is present: 16-bit mono PCM at 24 kHz.
        200 => {
            let kind = reply.headers()["content-type"].to_str().unwrap().to_string();
            assert!(kind.starts_with("audio/L16") && kind.contains("rate=24000"), "{kind}");
            let pcm = reply.bytes().await.unwrap();
            assert!(!pcm.is_empty() && pcm.len() % 2 == 0, "{} bytes", pcm.len());
        }
        // Otherwise a reason the Mac app shows while it uses the system voice.
        503 => {
            let body: Value = reply.json().await.unwrap();
            assert!(body["reason"].as_str().is_some_and(|r| !r.is_empty()), "{body}");
        }
        other => panic!("GET /voice/speak answered {other}"),
    }
}

#[tokio::test]
async fn api_presence_is_not_persisted() {
    let dir = tempfile::tempdir().unwrap();
    let app = scripted_app(dir.path(), vec![], |cfg| cfg.agent.agent_link = true).await;
    let api = serve(app.clone()).await;
    let mut events = api.events(None).await;
    assert_eq!(api.status_of_post("/presence", json!({"faces": 1, "face_score": null, "enrollment_version": null})).await, 204);
    let seen = events.until("presence").await.pop().unwrap();
    assert_eq!((seen["faces"].as_u64(), seen["owner"].as_bool()), (Some(1), Some(false)), "{seen}");
    // Nothing about who sat at the desk reaches heron.db: no kv row, no audit row.
    let db = rusqlite::Connection::open(dir.path().join("home/heron.db")).unwrap();
    let kv: Vec<String> = db.prepare("SELECT k FROM kv").unwrap().query_map([], |r| r.get(0)).unwrap().map(|r| r.unwrap()).collect();
    assert!(kv.iter().all(|k| !k.contains("presence") && !k.starts_with("link:face")), "{kv:?}");
    assert!(app.store.audit_log(50).unwrap().iter().all(|r| !r.tool.contains("presence")));
    // A core started on the same database knows nobody is there.
    let again = scripted_app(dir.path(), vec![], |cfg| cfg.agent.agent_link = true).await;
    assert!(!again.link.presence.current(heron::link::clock::now_ms()).present());
    assert_eq!(api.status_of_post("/presence", json!({"faces": "one"})).await, 400);
}

/// The whole "look at this" path over HTTP, with this test as the Mac app: enroll, report the owner
/// at the desk, ask to look, approve the card, answer the `look_request` with one JPEG.
#[tokio::test]
async fn api_look_at_this_end_to_end() {
    use heron::link::enrollment::*;
    let dir = tempfile::tempdir().unwrap();
    let script = vec![ScriptedLlm::tool_call(heron::link::look::TOOL, json!({})), Message::assistant("The letter says the contract is signed.")];
    let app = scripted_app(dir.path(), script, |cfg| {
        cfg.agent.agent_link = true;
        cfg.llm.provider = "openrouter".into();
    })
    .await;
    heron::risk_notice::accept_current(&app.store).unwrap();
    let api = serve(app.clone()).await;
    let v = |dim: usize, k: f32| (0..dim).map(|i| ((i as f32 + 1.0) * k).sin()).collect::<Vec<f32>>();
    let enrolled = api.post_json("/link/enrollment", json!({"face": v(FACE_DIM, 0.3), "voice": v(VOICE_DIM, 0.5), "models": {"face": FACE_MODEL, "voice": VOICE_MODEL, "face_sha256": "c".repeat(64), "voice_sha256": "d".repeat(64)}})).await;
    let version = enrolled["enrollment_version"].as_str().unwrap().to_string();
    assert_eq!(api.status_of_post("/presence", json!({"faces": 1, "face_score": 0.8, "enrollment_version": version})).await, 204);

    let mut bus = api.events(None).await;
    let mut chat = api.chat(json!({"message": "Heron, look at this. What does it say?"})).await;
    let sid = chat.next().await.unwrap()["id"].as_str().unwrap().to_string();
    let card = chat.until("approval").await.pop().unwrap();
    assert_eq!((card["tool"].as_str(), card["detail"].as_str()), (Some("camera_look"), Some("Send one camera frame to openrouter?")), "{card}");
    api.approve(&card["id"], "once").await;
    let ask = bus.until("look_request").await.pop().unwrap();
    let id = ask["id"].as_str().unwrap().to_string();
    let jpeg = vec![0xff, 0xd8, 0xff, 0xe0, 0x00, 0x10, b'J', b'F', b'I', b'F'];
    let post = |id: &str, body: Vec<u8>| api.post(&format!("/voice/look/{id}")).header("content-type", "image/jpeg").body(body).send();
    assert_eq!(post(&id, jpeg.clone()).await.unwrap().status(), 204);
    assert_eq!(post(&id, jpeg.clone()).await.unwrap().status(), 410, "single use");
    assert_eq!(post("not-an-id", jpeg.clone()).await.unwrap().status(), 404);
    assert_eq!(post(&id, b"GIF89a".to_vec()).await.unwrap().status(), 400, "only a JPEG");
    assert_eq!(post(&id, vec![0xff; heron::link::look::MAX_FRAME_BYTES + 10]).await.unwrap().status(), 413);
    let rest = chat.all().await;
    assert_eq!(find(&rest, "done")["text"], "The letter says the contract is signed.");
    // The conversation is tainted by the frame, and heron.db holds only its label.
    assert!(app.store.kv_get(&format!("tainted:{sid}")).is_some());
    let stored = serde_json::to_string(&app.store.load_messages(&sid).unwrap()).unwrap();
    assert!(stored.contains("[camera frame sent to openrouter]") && !stored.contains("/9j/"), "{stored}");
}

#[test]
fn a_command_with_nothing_to_show_says_so_and_an_empty_memory_is_refused() {
    let dir = tempfile::tempdir().unwrap();
    // The real home folder stays: without it macOS finds no Keychain for the database key.
    let heron = |args: &[&str]| {
        std::process::Command::new(env!("CARGO_BIN_EXE_heron")).args(args).current_dir(dir.path()).env("HERON_HOME", dir.path().join("home")).env("HERON_TEST_ISOLATION", "1").env("HERON_BASE_URL", "demo").output().unwrap()
    };
    for args in [&["sessions"][..], &["egress"], &["inherit", "tools"]] {
        let out = heron(args);
        assert!(out.status.success() && !out.stdout.is_empty(), "{args:?}: {}", String::from_utf8_lossy(&out.stderr));
    }
    for args in [&["memory", "add"][..], &["memory", "add", "  "]] {
        let out = heron(args);
        assert!(!out.status.success() && String::from_utf8_lossy(&out.stderr).contains("Write what Heron should remember"), "{args:?}: {out:?}");
    }
    assert!(String::from_utf8_lossy(&heron(&["memory"]).stdout).contains("no memories yet"));
}

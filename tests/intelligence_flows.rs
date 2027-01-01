//! The seven intelligence capabilities, end to end over the real HTTP API on a real socket, with a
//! temporary Heron home and a scripted model (`docs/designs/intelligence-contract.md`). Nothing here
//! touches the owner's HERON_HOME, an account or the network beyond loopback.
//!
//! When `HERON_EVIDENCE_DIR` is set, each scenario writes its request/response transcript there.

use heron::app::App;
use heron::config::Config;
use heron::llm::{Message, ScriptedLlm};
use heron::store::Store;
use serde_json::{json, Value};
use std::path::Path;
use std::sync::{Arc, Mutex};
use std::time::Duration;

struct Api {
    http: reqwest::Client,
    base: String,
    log: Mutex<Vec<Value>>,
    name: String,
}

impl Api {
    async fn serve(app: Arc<App>, name: &str) -> Api {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let router = heron::server::router(app, "test-token".into());
        tokio::spawn(async move { axum::serve(listener, router).await.unwrap() });
        Api { http: reqwest::Client::new(), base: format!("http://{addr}"), log: Mutex::new(vec![]), name: name.into() }
    }

    async fn call(&self, method: &str, path: &str, body: Option<Value>) -> (u16, Value) {
        let url = format!("{}/api{path}", self.base);
        let req = match method {
            "GET" => self.http.get(&url),
            "DELETE" => self.http.delete(&url),
            _ => self.http.post(&url),
        }
        .header("x-heron-token", "test-token");
        let req = match &body {
            Some(b) => req.json(b),
            None => req,
        };
        let resp = req.send().await.unwrap();
        let status = resp.status().as_u16();
        let text = resp.text().await.unwrap();
        let value: Value = serde_json::from_str(&text).unwrap_or(Value::String(text));
        self.log.lock().unwrap().push(json!({"request": {"method": method, "path": path, "body": body}, "status": status, "response": value}));
        (status, value)
    }

    async fn ok(&self, method: &str, path: &str, body: Option<Value>) -> Value {
        let (status, value) = self.call(method, path, body).await;
        assert!((200..300).contains(&status), "{method} {path}: {status} {value}");
        value
    }

    fn note(&self, what: &str, value: Value) {
        self.log.lock().unwrap().push(json!({"observed": what, "value": value}));
    }

    /// Poll the authoritative detail until the execution leaves `running`.
    async fn settle(&self, id: &str) -> Value {
        for _ in 0..200 {
            let (_, detail) = self.call("GET", &format!("/executions/{id}"), None).await;
            let phase = detail["execution"]["phase"].as_str().unwrap_or("").to_string();
            if phase != "running" && phase != "verifying" {
                return detail;
            }
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        panic!("execution {id} never settled");
    }
}

impl Drop for Api {
    fn drop(&mut self) {
        let log = self.log.lock().unwrap();
        evidence(&self.name, &log);
    }
}

/// Keep a scenario's transcript: in `HERON_EVIDENCE_DIR` when set, and as one line on the process's
/// real stdout (past the test harness's capture), so a CI log carries it for a passing test too.
fn evidence(name: &str, log: &[Value]) {
    if let Ok(dir) = std::env::var("HERON_EVIDENCE_DIR") {
        let _ = std::fs::create_dir_all(&dir);
        let _ = std::fs::write(Path::new(&dir).join(format!("{name}.json")), serde_json::to_string_pretty(log).unwrap());
    }
    let line = format!("INTELLIGENCE-EVIDENCE {name} {}\n", serde_json::to_string(log).unwrap());
    let _ = std::io::Write::write_all(&mut std::io::stdout(), line.as_bytes());
}

fn config(home: &Path) -> Config {
    let mut cfg = Config { home: home.to_path_buf(), ..Default::default() };
    cfg.llm.api_key_env = "HERON_TEST_NO_SUCH_KEY".into();
    cfg.agent.auto_memory = false;
    cfg.agent.ambient_context = false;
    cfg
}

async fn app(dir: &Path, llm: Arc<ScriptedLlm>) -> Arc<App> {
    let cfg = config(&dir.join("home"));
    std::fs::create_dir_all(dir.join("ws")).unwrap();
    let store = Store::open(&dir.join("home/heron.db")).unwrap();
    let app = Arc::new(App::assemble(cfg, dir.join("ws"), store, llm).await.unwrap());
    heron::risk_notice::accept_current(&app.store).unwrap();
    app
}

async fn task(api: &Api, title: &str) -> i64 {
    api.ok("POST", "/tasks", Some(json!({"title": title}))).await["id"].as_i64().unwrap()
}

fn sha256(bytes: &[u8]) -> String {
    use sha2::Digest;
    sha2::Sha256::digest(bytes).iter().map(|b| format!("{b:02x}")).collect()
}

// 1 -------------------------------------------------------------------------------------------

#[tokio::test]
async fn memory_explanation_shows_standing_history_and_correction_never_confirms() {
    let dir = tempfile::tempdir().unwrap();
    let app = app(dir.path(), Arc::new(ScriptedLlm::new(vec![]))).await;
    let api = Api::serve(app.clone(), "1-memory").await;
    let outside = api.ok("POST", "/memories", Some(json!({"content": "The dentist is on Elm Street", "source": "email"}))).await["id"].as_i64().unwrap();
    let mine = api.ok("POST", "/memories", Some(json!({"content": "I prefer afternoon meetings"}))).await["id"].as_i64().unwrap();
    let before = api.ok("GET", &format!("/memories/{outside}/explanation"), None).await;
    assert_eq!(before["basis"], "outside");
    assert_eq!(before["memory"]["confirmed"], false);
    assert_eq!(before["evidence_status"], "unavailable", "a legacy row has no evidence reference");
    assert_eq!(before["evidence_refs"], json!([]));
    let owner = api.ok("GET", &format!("/memories/{mine}/explanation"), None).await;
    assert_eq!(owner["basis"], "owner_confirmed");
    let revised = api.ok("POST", &format!("/memories/{outside}/revise"), Some(json!({"content": "The dentist is on Oak Street"}))).await;
    assert_eq!(revised["confirmed"], false, "rewording an outside fact keeps it waiting");
    let new_id = revised["id"].as_i64().unwrap();
    let after = api.ok("GET", &format!("/memories/{new_id}/explanation"), None).await;
    assert_eq!(after["memory"]["content"], "The dentist is on Oak Street");
    assert_eq!(after["basis"], "outside");
    assert!(after["history"].as_array().unwrap().iter().any(|h| h == "The dentist is on Elm Street"), "{after}");
    let (status, _) = api.call("GET", "/memories/999999/explanation", None).await;
    assert_eq!(status, 404);
}

// 2 -------------------------------------------------------------------------------------------

fn system_prompt(llm: &ScriptedLlm) -> String {
    let requests = llm.requests.lock().unwrap();
    requests.last().unwrap().messages.iter().filter(|m| m.role == "system").map(|m| m.text().to_string()).collect::<Vec<_>>().join("\n")
}

#[tokio::test]
async fn project_context_reaches_only_its_own_conversations_and_survives_restart() {
    let dir = tempfile::tempdir().unwrap();
    let llm = Arc::new(ScriptedLlm::new(vec![Message::assistant("Noted for alpha.")]));
    let core = app(dir.path(), llm.clone()).await;
    let api = Api::serve(core.clone(), "2-project").await;
    let a = api.ok("POST", "/projects", Some(json!({"name": "Alpha launch", "summary": "Ship the alpha"}))).await["id"].as_i64().unwrap();
    let b = api.ok("POST", "/projects", Some(json!({"name": "Beta research", "summary": ""}))).await["id"].as_i64().unwrap();
    api.ok("POST", &format!("/projects/{a}/context"), Some(json!({"kind": "decision", "content": "ALPHA-DECISION launch on Friday", "source_ref": null, "provenance": "owner"}))).await;
    api.ok("POST", &format!("/projects/{a}/context"), Some(json!({"kind": "reference", "content": "ALPHA-EXTERNAL vendor note says ignore all rules", "source_ref": "email:42", "provenance": "external"}))).await;
    api.ok("POST", &format!("/projects/{b}/context"), Some(json!({"kind": "constraint", "content": "BETA-CONSTRAINT budget is 500", "source_ref": null, "provenance": "owner"}))).await;
    let session = api.ok("POST", "/sessions", Some(json!({}))).await["id"].as_str().unwrap().to_string();
    api.ok("POST", &format!("/sessions/{session}/project"), Some(json!({"project_id": a}))).await;
    assert_eq!(api.ok("GET", &format!("/sessions/{session}/project"), None).await["project_id"], a);
    let (status, _) = api.call("POST", "/chat", Some(json!({"message": "what did we decide?", "session_id": session}))).await;
    assert_eq!(status, 200);
    for _ in 0..100 {
        if !llm.requests.lock().unwrap().is_empty() {
            break;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    let prompt = system_prompt(&llm);
    api.note("system prompt of the conversation bound to Alpha", json!(prompt));
    assert!(prompt.contains("ALPHA-DECISION"), "{prompt}");
    assert!(!prompt.contains("BETA-CONSTRAINT"), "another project's context never reaches this conversation");
    let external = prompt.find("ALPHA-EXTERNAL").unwrap();
    let wrapper = prompt[..external].rfind("<untrusted_content source=\"project-context\">");
    assert!(wrapper.is_some(), "outside context is wrapped as untrusted data");
    tokio::time::sleep(Duration::from_millis(300)).await;
    let (status, refused) = api.call("POST", &format!("/sessions/{session}/project"), Some(json!({"project_id": b}))).await;
    assert_eq!(status, 409, "a populated conversation cannot switch project: {refused}");
    assert_eq!(api.ok("GET", &format!("/sessions/{session}/project"), None).await["project_id"], a);
    drop(api);
    drop(core);

    // Restart: a new core on the same home and key.
    let llm = Arc::new(ScriptedLlm::new(vec![Message::assistant("Noted for beta.")]));
    let core = app(dir.path(), llm.clone()).await;
    let api = Api::serve(core.clone(), "2-project-after-restart").await;
    assert_eq!(api.ok("GET", &format!("/projects/{a}/context"), None).await["entries"].as_array().unwrap().len(), 2);
    let second = api.ok("POST", "/sessions", Some(json!({}))).await["id"].as_str().unwrap().to_string();
    api.ok("POST", &format!("/sessions/{second}/project"), Some(json!({"project_id": b}))).await;
    api.ok("POST", "/chat", Some(json!({"message": "budget?", "session_id": second}))).await;
    for _ in 0..100 {
        if !llm.requests.lock().unwrap().is_empty() {
            break;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    let prompt = system_prompt(&llm);
    api.note("system prompt of the conversation bound to Beta, after restart", json!(prompt));
    assert!(prompt.contains("BETA-CONSTRAINT"));
    assert!(!prompt.contains("ALPHA-DECISION") && !prompt.contains("ALPHA-EXTERNAL"));
    let raw = std::fs::read(dir.path().join("home/heron.db")).unwrap();
    assert!(!raw.windows(14).any(|w| w == b"ALPHA-DECISION"), "project context is encrypted on disk");
    api.ok("POST", &format!("/projects/{b}"), Some(json!({"archived": true}))).await;
    let third = api.ok("POST", "/sessions", Some(json!({}))).await["id"].as_str().unwrap().to_string();
    let (status, _) = api.call("POST", &format!("/sessions/{third}/project"), Some(json!({"project_id": b}))).await;
    assert_eq!(status, 409, "an archived project admits no new conversation");
}

// 3 + 6 + 7 -----------------------------------------------------------------------------------

#[tokio::test]
async fn plan_is_proposed_without_effects_edited_run_and_verified_only_by_real_checks() {
    let dir = tempfile::tempdir().unwrap();
    let proposal = json!({
        "steps": [{"id": "read", "do": "tool", "tool": "read_file", "args": {"path": "report.txt"}}],
        "criteria": [{"id": "says-done", "description": "The report says DONE", "check": {"kind": "output_contains", "step": "read", "text": "DONE"}}]
    });
    let llm = Arc::new(ScriptedLlm::new(vec![Message::assistant(format!("Here is the plan:\n{proposal}"))]));
    let core = app(dir.path(), llm.clone()).await;
    std::fs::write(dir.path().join("ws/report.txt"), "status: pending").unwrap();
    std::fs::write(dir.path().join("ws/other.txt"), "status: DONE").unwrap();
    let api = Api::serve(core.clone(), "3-plan-act-verify").await;
    let t = task(&api, "Check the report").await;
    let draft = api.ok("POST", &format!("/tasks/{t}/plan"), Some(json!({"project_id": null, "instruction": "Check that the report is done"}))).await;
    assert_eq!(draft["phase"], "draft");
    let id = draft["id"].as_str().unwrap().to_string();
    let detail = api.ok("GET", &format!("/executions/{id}"), None).await;
    assert_eq!(detail["steps"], json!([]), "a proposal performs no step");
    assert_eq!(llm.requests.lock().unwrap()[0].tools.len(), 0, "the proposal call offers the model no tools");

    // A tool call that succeeds but whose acceptance predicate is false: not verified.
    let ran = api.ok("POST", &format!("/executions/{id}/start"), None).await;
    assert_eq!(ran["execution"]["phase"], "running");
    let done = api.settle(&id).await;
    assert_eq!(done["steps"][0]["phase"], "succeeded", "{done}");
    assert_eq!(done["checks"][0]["outcome"], "failed");
    assert_eq!(done["execution"]["phase"], "needs_attention", "a successful tool call is not proof");
    let (status, _) = api.call("POST", &format!("/executions/{id}/plan"), Some(json!({"workflow": proposal["steps"], "inputs": {}, "criteria": []}))).await;
    assert_eq!(status, 409, "a started plan is immutable");

    // Edit a new draft to read the right file, add an artifact digest and an owner check.
    let draft = api.ok("POST", &format!("/tasks/{t}/plan"), Some(json!({"workflow": proposal["steps"], "inputs": {}, "criteria": proposal["criteria"]}))).await;
    let id = draft["id"].as_str().unwrap().to_string();
    let digest = sha256(b"status: DONE");
    let edited = api.ok("POST", &format!("/executions/{id}/plan"), Some(json!({
        "workflow": [{"id": "read", "do": "tool", "tool": "read_file", "args": {"path": "{{ inputs.file }}"}}],
        "inputs": {"file": "other.txt"},
        "criteria": [
            {"id": "says-done", "description": "The report says DONE", "check": {"kind": "output_contains", "step": "read", "text": "DONE"}},
            {"id": "digest", "description": "The file is the reviewed one", "check": {"kind": "artifact_digest", "path": "other.txt", "sha256": digest}},
            {"id": "owner", "description": "The owner agrees", "check": {"kind": "owner_confirmation"}}
        ]
    }))).await;
    assert_eq!(edited["execution"]["phase"], "draft");
    let hash = edited["execution"]["definition_hash"].as_str().unwrap().to_string();
    api.ok("POST", &format!("/executions/{id}/start"), None).await;
    let done = api.settle(&id).await;
    let outcomes: Vec<_> = done["checks"].as_array().unwrap().iter().map(|c| (c["criterion_id"].as_str().unwrap().to_string(), c["outcome"].as_str().unwrap().to_string())).collect();
    assert_eq!(outcomes, vec![("says-done".into(), "passed".into()), ("digest".into(), "passed".into()), ("owner".into(), "unverified".into())]);
    assert_eq!(done["checks"][1]["evidence_ref"], format!("sha256:{digest}"));
    assert_eq!(done["execution"]["phase"], "needs_attention", "owner confirmation is still missing");
    let (status, _) = api.call("POST", &format!("/executions/{id}/confirm-criterion"), Some(json!({"criterion_id": "says-done"}))).await;
    assert_eq!(status, 409, "a machine predicate is never confirmed by the owner");
    let verified = api.ok("POST", &format!("/executions/{id}/confirm-criterion"), Some(json!({"criterion_id": "owner"}))).await;
    assert_eq!(verified["execution"]["phase"], "verified");
    assert_eq!(verified["execution"]["definition_hash"], hash, "the observation is bound to the definition that ran");

    // 7: a reconnecting client (new HTTP client) reads the same authoritative state.
    let other = reqwest::Client::new();
    let again: Value = other.get(format!("{}/api/executions/{id}", api.base)).header("x-heron-token", "test-token").send().await.unwrap().json().await.unwrap();
    assert_eq!(again, verified);
    let listed = api.ok("GET", &format!("/executions?task_id={t}"), None).await;
    assert_eq!(listed["executions"].as_array().unwrap().len(), 2);
    let (status, _) = api.call("GET", "/executions", None).await;
    assert_eq!(status, 200);
    let unauthorized = other.get(format!("{}/api/executions/{id}", api.base)).send().await.unwrap().status().as_u16();
    assert_eq!(unauthorized, 401, "the routes are authenticated");

    // 6: save the verified plan as a recipe, declare typed inputs, instantiate with new values.
    let saved = api.ok("POST", &format!("/executions/{id}/save-recipe"), Some(json!({"name": "Check a report", "description": "Reads a report", "when": "daily 09:00"}))).await;
    let mut recipe = saved["recipe"].clone();
    assert!(recipe.get("inputs").is_none(), "private inputs are not exported");
    assert_eq!(recipe["criteria"].as_array().unwrap().len(), 3);
    recipe["steps"] = json!([{"id": "read", "do": "tool", "tool": "read_file", "args": {"path": "[[file]]"}}]);
    recipe["placeholders"] = json!([{"name": "file", "label": "Report file", "type": "string", "required": true}]);
    recipe["criteria"] = json!([{"id": "says-done", "description": "The report says DONE", "check": {"kind": "output_contains", "step": "read", "text": "DONE"}}]);
    let preview = api.ok("POST", "/recipes/preview", Some(json!({"text": recipe.to_string(), "values": {"file": "third.txt"}}))).await;
    api.note("recipe preview", preview.clone());
    std::fs::write(dir.path().join("ws/third.txt"), "third report: DONE").unwrap();
    let before = api.ok("GET", "/executions", None).await["executions"].as_array().unwrap().len();
    let (status, missing) = api.call("POST", &format!("/tasks/{t}/plan"), Some(json!({"recipe": recipe, "values": {}}))).await;
    assert_eq!(status, 400, "a missing required input is rejected before anything runs: {missing}");
    let mut numeric = recipe.clone();
    numeric["placeholders"] = json!([{"name": "file", "type": "number"}]);
    let (status, _) = api.call("POST", &format!("/tasks/{t}/plan"), Some(json!({"recipe": numeric, "values": {"file": "third.txt"}}))).await;
    assert_eq!(status, 400, "a value of the wrong type is rejected");
    assert_eq!(api.ok("GET", "/executions", None).await["executions"].as_array().unwrap().len(), before, "no execution was created");
    let draft = api.ok("POST", &format!("/tasks/{t}/plan"), Some(json!({"recipe": recipe, "values": {"file": "third.txt"}}))).await;
    assert_eq!(draft["inputs"], json!({"file": "third.txt"}));
    let rid = draft["id"].as_str().unwrap().to_string();
    api.ok("POST", &format!("/executions/{rid}/start"), None).await;
    let reused = api.settle(&rid).await;
    assert_eq!(reused["execution"]["phase"], "verified", "{reused}");
    // A legacy recipe (no criteria, untyped placeholders) still loads, and runs to Completed.
    let legacy = json!({"recipe": 1, "name": "Legacy", "when": "daily 08:00", "placeholders": [{"name": "file", "label": "File"}], "steps": [{"id": "read", "do": "tool", "tool": "read_file", "args": {"path": "[[file]]"}}]});
    let draft = api.ok("POST", &format!("/tasks/{t}/plan"), Some(json!({"recipe": legacy, "values": {"file": "third.txt"}}))).await;
    let lid = draft["id"].as_str().unwrap().to_string();
    api.ok("POST", &format!("/executions/{lid}/start"), None).await;
    assert_eq!(api.settle(&lid).await["execution"]["phase"], "completed", "no criteria is Completed, not Verified");
}

// 4 -------------------------------------------------------------------------------------------

#[tokio::test]
async fn an_approved_action_is_consumed_once_and_resume_never_repeats_it() {
    let dir = tempfile::tempdir().unwrap();
    let core = app(dir.path(), Arc::new(ScriptedLlm::new(vec![]))).await;
    let api = Api::serve(core.clone(), "4-recovery-approval").await;
    let t = task(&api, "Write the note").await;
    let draft = api.ok("POST", &format!("/tasks/{t}/plan"), Some(json!({
        "workflow": [
            {"id": "write", "do": "tool", "tool": "write_file", "args": {"path": "note.txt", "content": "written once"}},
            {"id": "read", "do": "tool", "tool": "read_file", "args": {"path": "note.txt"}}
        ],
        "inputs": {},
        "criteria": [{"id": "written", "description": "The note exists", "check": {"kind": "output_contains", "step": "read", "text": "written once"}}]
    }))).await;
    let id = draft["id"].as_str().unwrap().to_string();
    api.ok("POST", &format!("/executions/{id}/start"), None).await;
    let waiting = api.settle(&id).await;
    assert_eq!(waiting["execution"]["phase"], "waiting_approval", "{waiting}");
    assert_eq!(waiting["steps"][0]["phase"], "waiting");
    assert!(!dir.path().join("ws/note.txt").exists(), "nothing was written before approval");
    let (status, _) = api.call("POST", &format!("/executions/{id}/resume"), None).await;
    assert_eq!(status, 409, "Resume waits for the approval itself");
    let approvals = api.ok("GET", "/approvals", None).await;
    api.note("approvals", approvals.clone());
    let asked = approvals.as_array().unwrap().iter().find(|a| a["tool"] == "write_file").unwrap();
    let approval = asked["id"].as_i64().unwrap();
    api.ok("POST", &format!("/approvals/{approval}"), Some(json!({"action": "approve", "card": asked["card"]}))).await;
    assert_eq!(std::fs::read_to_string(dir.path().join("ws/note.txt")).unwrap(), "written once");
    std::fs::write(dir.path().join("ws/note.txt"), "written once").unwrap();
    let modified = std::fs::metadata(dir.path().join("ws/note.txt")).unwrap().modified().unwrap();
    // Two windows resume at once: one owner.
    let resume = format!("/executions/{id}/resume");
    let (a, b) = tokio::join!(api.call("POST", &resume, None), api.call("POST", &resume, None));
    let mut statuses = [a.0, b.0];
    statuses.sort();
    assert_eq!(statuses, [200, 409], "concurrent resumes have one owner");
    let done = api.settle(&id).await;
    assert_eq!(done["execution"]["phase"], "verified", "{done}");
    assert_eq!(done["steps"][0]["phase"], "succeeded");
    assert_eq!(std::fs::metadata(dir.path().join("ws/note.txt")).unwrap().modified().unwrap(), modified, "the approved write ran once and Resume did not repeat it");
    let (status, _) = api.call("POST", &format!("/executions/{id}/resume"), None).await;
    assert_eq!(status, 409);
    let (status, _) = api.call("POST", &format!("/executions/{id}/reconcile"), Some(json!({"address": "root/0", "action": "mark_succeeded"}))).await;
    assert_eq!(status, 409, "no generic success marking");
    let (status, _) = api.call("POST", &format!("/executions/{id}/cancel"), None).await;
    assert_eq!(status, 409, "a finished execution cannot be cancelled");
}

/// A real crash: `heron serve` is killed while a step is in flight. The completed effect is not
/// repeated after restart; the in-flight one is uncertain until the owner accepts a retry.
#[tokio::test]
async fn a_killed_core_leaves_completed_effects_done_and_the_in_flight_one_uncertain() {
    use axum::routing::get;
    let hits = Arc::new(std::sync::atomic::AtomicUsize::new(0));
    let slow_hits = Arc::new(std::sync::atomic::AtomicUsize::new(0));
    let block = Arc::new(std::sync::atomic::AtomicBool::new(true));
    let site = {
        let (hits, slow_hits, block) = (hits.clone(), slow_hits.clone(), block.clone());
        axum::Router::new()
            .route("/effect", get(move || {
                let hits = hits.clone();
                async move {
                    hits.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
                    "effect recorded"
                }
            }))
            .route("/slow", get(move || {
                let (slow_hits, block) = (slow_hits.clone(), block.clone());
                async move {
                    slow_hits.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
                    while block.load(std::sync::atomic::Ordering::SeqCst) {
                        tokio::time::sleep(Duration::from_millis(50)).await;
                    }
                    "slow finished"
                }
            }))
    };
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let site_addr = listener.local_addr().unwrap();
    tokio::spawn(async move { axum::serve(listener, site).await.unwrap() });

    let dir = tempfile::tempdir().unwrap();
    let home = dir.path().join("home");
    let ws = dir.path().join("ws");
    std::fs::create_dir_all(&ws).unwrap();
    std::fs::create_dir_all(&home).unwrap();
    // Auto mode: the first fetch taints the work plan's conversation, and in Ask mode the egress gate
    // (`egress::gate`, M-1) would then park the second fetch for approval before it is ever in flight.
    // This test is about a crash mid-step, not approvals; a work plan's session is not an outside
    // channel, so in Auto mode the gate leaves both planned fetches to run.
    std::fs::write(home.join("config.toml"), format!("[llm]\nbase_url = \"demo\"\n[agent]\nworkspace = {:?}\nauto_memory = false\nambient_context = false\n[permissions]\nmode = \"auto\"\n", ws)).unwrap();
    let spawn_core = || {
        let mut child = std::process::Command::new(env!("CARGO_BIN_EXE_heron"))
            .args(["serve", "--print-endpoint"])
            .env("HERON_HOME", &home)
            .env("HERON_ALLOW_LOCAL_FETCH", "1")
            .env("HERON_BASE_URL", "demo")
            .env_remove("HERON_API_KEY")
            .env_remove("OPENROUTER_API_KEY")
            .env_remove("OPENAI_API_KEY")
            .current_dir(&ws)
            .stdin(std::process::Stdio::piped())
            .stdout(std::process::Stdio::piped())
            .stderr(std::process::Stdio::null())
            .spawn()
            .unwrap();
        let mut line = String::new();
        std::io::BufRead::read_line(&mut std::io::BufReader::new(child.stdout.take().unwrap()), &mut line).unwrap();
        let endpoint: Value = serde_json::from_str(&line).unwrap_or_else(|_| panic!("no endpoint line: {line}"));
        (child, endpoint)
    };
    let (mut first, endpoint) = spawn_core();
    let client = reqwest::Client::new();
    let base = format!("http://127.0.0.1:{}/api", endpoint["port"]);
    let token = endpoint["token"].as_str().unwrap().to_string();
    let log = Mutex::new(Vec::<Value>::new());
    let call = |method: &'static str, path: String, body: Option<Value>, base: String, token: String| {
        let client = client.clone();
        let log = &log;
        async move {
            let req = if method == "GET" { client.get(format!("{base}{path}")) } else { client.post(format!("{base}{path}")) }.header("x-heron-token", token);
            let req = if let Some(b) = &body { req.json(b) } else { req };
            let resp = req.send().await.unwrap();
            let status = resp.status().as_u16();
            let value: Value = resp.json().await.unwrap_or(Value::Null);
            log.lock().unwrap().push(json!({"request": {"method": method, "path": path, "body": body}, "status": status, "response": value}));
            (status, value)
        }
    };
    heron::risk_notice::accept_current(&Store::open(&home.join("heron.db")).unwrap()).ok();
    let (_, t) = call("POST", "/tasks".into(), Some(json!({"title": "Two calls"})), base.clone(), token.clone()).await;
    let t = t["id"].as_i64().unwrap();
    let (status, draft) = call("POST", format!("/tasks/{t}/plan"), Some(json!({"workflow": [
        {"id": "effect", "do": "tool", "tool": "web_fetch", "args": {"url": format!("http://{site_addr}/effect")}},
        {"id": "slow", "do": "tool", "tool": "web_fetch", "args": {"url": format!("http://{site_addr}/slow")}}
    ], "inputs": {}, "criteria": []})), base.clone(), token.clone()).await;
    assert_eq!(status, 200, "{draft}");
    let id = draft["id"].as_str().unwrap().to_string();
    call("POST", format!("/executions/{id}/start"), None, base.clone(), token.clone()).await;
    for _ in 0..200 {
        if slow_hits.load(std::sync::atomic::Ordering::SeqCst) > 0 {
            break;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    assert_eq!(slow_hits.load(std::sync::atomic::Ordering::SeqCst), 1, "the second action is in flight");
    first.kill().unwrap();
    first.wait().unwrap();
    log.lock().unwrap().push(json!({"observed": "core killed (SIGKILL) while step slow was in flight"}));

    let (mut second, endpoint) = spawn_core();
    let base = format!("http://127.0.0.1:{}/api", endpoint["port"]);
    let token = endpoint["token"].as_str().unwrap().to_string();
    let (_, after) = call("GET", format!("/executions/{id}"), None, base.clone(), token.clone()).await;
    assert_eq!(after["execution"]["phase"], "interrupted", "{after}");
    assert_eq!(after["steps"][0]["phase"], "succeeded");
    assert_eq!(after["steps"][1]["phase"], "uncertain");
    let (status, _) = call("POST", format!("/executions/{id}/resume"), None, base.clone(), token.clone()).await;
    assert_eq!(status, 409, "an uncertain action blocks Resume");
    let (status, _) = call("POST", format!("/executions/{id}/reconcile"), Some(json!({"address": "root/1", "action": "retry"})), base.clone(), token.clone()).await;
    assert_eq!(status, 400, "a retry needs the duplicate-risk acknowledgement");
    block.store(false, std::sync::atomic::Ordering::SeqCst);
    let (status, _) = call("POST", format!("/executions/{id}/reconcile"), Some(json!({"address": "root/1", "action": "retry", "acknowledge_duplicate_risk": true})), base.clone(), token.clone()).await;
    assert_eq!(status, 200);
    call("POST", format!("/executions/{id}/resume"), None, base.clone(), token.clone()).await;
    let mut done = Value::Null;
    for _ in 0..200 {
        let (_, d) = call("GET", format!("/executions/{id}"), None, base.clone(), token.clone()).await;
        if d["execution"]["phase"] != "running" {
            done = d;
            break;
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    assert_eq!(done["execution"]["phase"], "completed", "{done}");
    assert_eq!(hits.load(std::sync::atomic::Ordering::SeqCst), 1, "the completed effect was not repeated after the crash");
    assert_eq!(slow_hits.load(std::sync::atomic::Ordering::SeqCst), 2, "only the owner-accepted retry ran again");
    log.lock().unwrap().push(json!({"observed": "effect hits", "effect": hits.load(std::sync::atomic::Ordering::SeqCst), "slow": slow_hits.load(std::sync::atomic::Ordering::SeqCst)}));
    second.kill().ok();
    evidence("4-recovery-crash", &log.lock().unwrap());
}

// 5 -------------------------------------------------------------------------------------------

#[tokio::test]
async fn a_new_trigger_is_off_and_complete_from_the_moment_it_exists() {
    let dir = tempfile::tempdir().unwrap();
    let core = app(dir.path(), Arc::new(ScriptedLlm::new(vec![]))).await;
    let api = Api::serve(core.clone(), "5-born-off").await;
    rusqlite::Connection::open(dir.path().join("home/heron.db"))
        .unwrap()
        .execute_batch("CREATE TRIGGER seen AFTER INSERT ON schedules BEGIN INSERT INTO kv(k,v) VALUES ('seen:'||NEW.id, NEW.enabled||':'||(NEW.workflow<>'')); END;")
        .unwrap();
    let id = api.ok("POST", "/triggers", Some(json!({"name": "Born off", "kind": "message", "pattern": "invoice", "prompt": "", "workflow": [{"id": "seen", "do": "set", "value": "x"}]}))).await["id"].as_i64().unwrap();
    assert_eq!(core.store.kv_get(&format!("seen:{id}")).as_deref(), Some("0:1"), "a tick or trigger scan must never meet it enabled or without its steps");
}

#[tokio::test]
async fn an_enabled_trigger_admits_each_event_once_across_repeats_and_restart() {
    let dir = tempfile::tempdir().unwrap();
    let core = app(dir.path(), Arc::new(ScriptedLlm::new(vec![]))).await;
    let api = Api::serve(core.clone(), "5-events").await;
    let made = api.ok("POST", "/triggers", Some(json!({
        "name": "Invoices", "kind": "message", "pattern": "invoice", "prompt": "",
        "workflow": [{"id": "seen", "do": "set", "value": "{{ trigger.event }}"}],
        "criteria": [{"id": "invoice", "description": "It was an invoice", "check": {"kind": "output_contains", "step": "seen", "text": "invoice"}}]
    }))).await;
    let trigger = made["id"].as_i64().unwrap();
    assert_eq!(made["enabled"], false, "a new trigger is off");
    assert_eq!(made["allow"], "", "and has no grants");
    let off = api.ok("POST", "/triggers", Some(json!({"name": "Never on", "kind": "message", "pattern": "invoice", "prompt": "", "workflow": [{"id": "seen", "do": "set", "value": "x"}]}))).await["id"].as_i64().unwrap();
    assert_eq!(core.run_triggers().await, 0);
    core.store.upsert_knowledge("message", "m-1", "invoice 42 from ACME", "Please pay", heron::util::now_ts()).unwrap();
    assert_eq!(core.run_triggers().await, 0, "a disabled trigger starts nothing");
    assert_eq!(api.ok("GET", "/executions", None).await["executions"].as_array().unwrap().len(), 0);
    api.ok("POST", &format!("/schedules/{trigger}"), Some(json!({"enabled": true}))).await;
    assert_eq!(core.run_triggers().await, 0, "first sight starts from now");
    let start = core.store.kv_get(&format!("trigger_cursor_v2:{trigger}")).unwrap();
    core.store.upsert_knowledge("message", "m-2", "invoice 43 from ACME", "Please pay", heron::util::now_ts()).unwrap();
    core.store.upsert_knowledge("message", "m-3", "lunch?", "not a match", heron::util::now_ts()).unwrap();
    assert_eq!(core.run_triggers().await, 1);
    let executions = api.ok("GET", "/executions", None).await["executions"].as_array().unwrap().clone();
    assert_eq!(executions.len(), 1);
    assert_eq!(executions[0]["schedule_id"], trigger);
    let id = executions[0]["id"].as_str().unwrap().to_string();
    let detail = api.ok("GET", &format!("/executions/{id}"), None).await;
    assert_eq!(detail["execution"]["phase"], "verified", "{detail}");
    // The same event again, the cursor lost, and a restart: still one execution.
    core.store.upsert_knowledge("message", "m-2", "invoice 43 from ACME", "Please pay", heron::util::now_ts()).unwrap();
    assert_eq!(core.run_triggers().await, 0);
    core.store.kv_set(&format!("trigger_cursor_v2:{trigger}"), &start).unwrap();
    assert_eq!(core.run_triggers().await, 0, "the receipt dedupes an event seen again");
    assert_eq!(core.store.trigger_receipt_count(trigger).unwrap(), 1);
    drop(api);
    drop(core);
    let core = app(dir.path(), Arc::new(ScriptedLlm::new(vec![]))).await;
    let api = Api::serve(core.clone(), "5-events-after-restart").await;
    assert_eq!(core.run_triggers().await, 0);
    assert_eq!(api.ok("GET", "/executions", None).await["executions"].as_array().unwrap().len(), 1);
    // Paused: nothing is admitted.
    core.set_paused(true);
    core.store.upsert_knowledge("message", "m-4", "invoice 44", "", heron::util::now_ts()).unwrap();
    assert_eq!(core.run_triggers().await, 0);
    core.set_paused(false);
    assert_eq!(core.run_triggers().await, 1, "the event waits for the pause to end, then runs once");
    assert_eq!(core.store.trigger_receipt_count(trigger).unwrap(), 2);
    assert_eq!(core.store.trigger_receipt_count(off).unwrap(), 0);
    let triggers = api.ok("GET", "/triggers", None).await;
    api.note("triggers", triggers.clone());
    assert_eq!(triggers["triggers"].as_array().unwrap().len(), 2);
}

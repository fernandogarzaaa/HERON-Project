//! One synthetic home, one event stream per client, and the same daemon for both clients.
use super::*;
use crate::server::phones::tests::{mac_and_router, Paired};
use crate::server::signed::tests::{trusted, Hand};

#[tokio::test]
async fn from_first_run_to_a_shared_visit() {
    // SSE keepalives cannot extend the budget of a missing event.
    tokio::time::timeout(std::time::Duration::from_secs(120), journey()).await.expect("the desktop and phone stopped making progress");
}

async fn journey() {
    let (mac, router) = mac_and_router(scripted(vec![]), "test-token", |cfg| {
        cfg.inherit.enabled = true;
        cfg.permissions.mode = "ask".into();
        cfg.agent.max_steps = 1;
        cfg.llm.model = "main".into();
        cfg.llm.fast_model = "small".into();
        cfg.llm.deep_model = "deep".into();
    }).await;
    let h = serve_router(tempfile::tempdir().unwrap(), mac.st.app.clone(), router);
    write_unfinished_session(&h, at_the_limit());
    let (phone, hand) = trusted(&mac).await;
    let mut events = PhoneEvents::open(&phone).await;
    let started = std::time::Instant::now();
    let persona = h.json("POST", "/persona", json!({"name": "  Kestrel  "})).await;
    assert_eq!(persona["name"], "Kestrel");
    let changed = events.until("office_changed").await;
    assert!(!changed.to_string().contains("Kestrel"));
    let office = phone.json("GET", "/office", Value::Null).await;
    let main = office["agents"].as_array().unwrap().iter().find(|row| row["id"] == "heron").unwrap();
    assert_eq!(main["name"], "Kestrel");
    drop(events);

    h.app.llm.swap(scripted(vec![]));
    starters(&h, &phone).await;
    approvals(&h, &phone, &hand).await;
    inherit(&h, &phone).await;
    evolution(&h, &phone).await;
    work(&h, &phone).await;
    verification(&h, &phone).await;
    shared_visit(&h, &phone).await;
    eprintln!("Paired journey including HTTPS requests after pair, milliseconds: {}", started.elapsed().as_millis());
}

struct PhoneEvents {
    response: reqwest::Response,
    bytes: Vec<u8>,
}

impl PhoneEvents {
    async fn open(phone: &Paired<'_>) -> Self {
        let response = phone.send("GET", "/events", Value::Null).await;
        assert_eq!(response.status(), 200);
        Self { response, bytes: Vec::new() }
    }

    async fn until(&mut self, kind: &str) -> Value {
        loop {
            while let Some(end) = self.bytes.iter().position(|&b| b == b'\n') {
                let line: Vec<_> = self.bytes.drain(..=end).collect();
                if let Some(body) = line.strip_prefix(b"data:") {
                    let event: Value = serde_json::from_slice(body).unwrap();
                    if event["type"] == kind {
                        return event;
                    }
                }
            }
            let chunk = self.response.chunk().await.unwrap().expect("phone event stream ended");
            self.bytes.extend_from_slice(&chunk);
        }
    }
}

#[tokio::test]
async fn a_paired_notice_follows_the_computer_without_receiving_its_settings() {
    let (mac, _router) = mac_and_router(scripted(vec![]), "test-token", |_| {}).await;
    let (phone, _hand) = trusted(&mac).await;
    let since = phone.json("GET", "/phone", Value::Null).await["events_since"].as_u64().unwrap();
    for id in ["a different phone", phone.id.as_str()] {
        mac.st.app.events.publish("", "", json!({"type": "phone_approving", "id": id, "approving": "off"}));
    }
    let response = phone.send("GET", &format!("/events?since={since}"), Value::Null).await;
    assert_eq!(response.status(), 200);
    let mut events = PhoneEvents { response, bytes: Vec::new() };
    let mine = tokio::time::timeout(std::time::Duration::from_secs(10), events.until("phone_approving"))
        .await.expect("the matching change between handshake and subscription");
    assert_eq!(mine["id"], phone.id);
    for active in [true, false] {
        mac.st.app.set_unrestricted(active).unwrap();
        let hint = tokio::time::timeout(std::time::Duration::from_secs(10), events.until("unrestricted_changed"))
            .await.expect("a connected phone should hear about the change");
        assert!(hint.get("unrestricted").is_none());
        assert!(hint.get("unrestricted_until").is_none());
        assert!(hint.get("unrestricted_mode").is_none());
        let status = phone.json("GET", "/phone", Value::Null).await;
        assert_eq!(status["unrestricted"], active);
        assert_eq!(status["unrestricted_mode"]["expires_at"].as_i64().is_some_and(|t| t > crate::util::now_ts()), active);
    }
}

#[tokio::test]
async fn choosing_a_name_before_the_notice_keeps_consent_separate() {
    let h = harness(scripted(vec![]), false, |_| {}).await;
    let notice = h.json("GET", "/risk-notice", Value::Null).await;
    assert_eq!(notice["accepted_version"], Value::Null);
    assert_eq!(h.json("GET", "/persona", Value::Null).await["name"], "Heron");
    let name = h.json("POST", "/persona", json!({"name": "  Skylark  "})).await;
    assert_eq!(name["name"], "Skylark");
    assert_eq!(h.json("GET", "/state", Value::Null).await["risk_notice_accepted"], false);
    if crate::risk_notice::required() {
        assert_eq!(h.send("POST", "/chat", json!({"message": "Hello"})).await.status, 428);
    }
    let accept = json!({"version": notice["version"]});
    assert_eq!(h.send("POST", "/risk-notice", accept).await.status, 204);
    assert_eq!(h.json("GET", "/state", Value::Null).await["risk_notice_accepted"], true);
    assert_eq!(h.json("GET", "/persona", Value::Null).await["name"], "Skylark");
    assert_eq!(h.json("GET", "/agents", Value::Null).await[0]["name"], "Skylark");
}

async fn starters(h: &Harness, phone: &Paired<'_>) {
    let catalog = h.json("GET", "/agent-starters", Value::Null).await;
    assert_eq!(phone.json("GET", "/team/starters", Value::Null).await, catalog);
    let starters = catalog.as_array().unwrap();
    let mut ids: Vec<_> = starters.iter().map(|s| s["id"].as_str().unwrap()).collect();
    ids.sort_unstable();
    assert_eq!(ids, ["buddy", "builder", "community", "designer", "finance", "health", "orchestrator", "planner", "researcher", "reviewer", "socials", "trader", "writer"]);

    // The phone may create up to 24 bots. Create its set before adding the 13 Mac variants.
    let mut desktop = h.send("GET", "/events", Value::Null).await.events();
    for s in starters {
        let made = phone.json("POST", "/team/bots", json!({"starter": s["id"], "mode_ceiling": "yolo"})).await;
        assert_eq!(made["name"], s["default_name"]);
        assert_eq!(made["mode_ceiling"], s["suggested_ceiling"]);
        desktop.until("office_changed").await;
    }
    drop(desktop);
    for s in starters {
        let name = format!("Desk {}", s["default_name"].as_str().unwrap());
        let made = h.json("POST", "/agents", json!({"name": name, "starter": s["id"]})).await;
        assert_eq!(made["name"], name);
        assert_eq!(made["mode_ceiling"], s["suggested_ceiling"]);
    }
    let saved = h.json("GET", "/agents", Value::Null).await;
    let saved = saved.as_array().unwrap();
    assert_eq!(saved.len(), 27);
    let agents = crate::agents::list(&h.app.store).unwrap();
    for s in starters {
        let name = s["default_name"].as_str().unwrap();
        let bot = |name: &str| saved.iter().find(|a| a["name"] == name).unwrap();
        let (a, b) = (bot(name), bot(&format!("Desk {name}")));
        for field in ["identity", "look", "instructions", "mode_ceiling"] {
            assert_eq!(a[field], b[field], "{name} {field}");
        }
        assert_eq!(a["identity"]["title"], s["title"]);
        assert_eq!(a["look"]["body"], s["look"]["body"]);
        for row in [a, b] {
            let stored = agents.iter().find(|bot| row["id"] == bot.id).unwrap();
            assert_eq!(json!(stored.rules), s["suggested_rules"], "{name}");
            assert_eq!(json!(stored.harness), s["suggested_harness"], "{name}");
        }
    }
}

async fn approvals(h: &Harness, phone: &Paired<'_>, hand: &Hand) {
    use crate::permissions::{ApprovalRequest, Approver, Effect};
    let sid = h.app.store.create_session("review", "web").unwrap();
    let approver = crate::server::chat::WebApprover {
        state: phone.mac.st.clone(), session_id: sid.clone(), run_id: "confirm".into(), bot: None, allowed_at: Mutex::default(), own_work: false,
    };
    let mut calls = vec![("propose_team_bot".into(), json!({"name": "Finch", "starter": "trader"}))];
    for (server, action) in [("coinbase", "place_order"), ("binance", "withdraw"), ("stripe", "create_transfer")] {
        let tool = crate::mcp::mcp_wire_name(server, action);
        crate::mcp::remember_mcp_tool(server, action, &tool);
        calls.push((tool, json!({"amount": "10"})));
    }
    // A long, harmless string takes the high-risk approval path. No command is executed.
    calls.push(("shell".into(), json!({"command": format!("printf {}", "x".repeat(1_600))})));
    calls.push(("computer_stop".into(), json!({})));
    for (i, (tool, args)) in calls.into_iter().enumerate() {
        let desktop_only = !matches!(tool.as_str(), "shell" | "computer_stop");
        let id = format!("request-{i}");
        let risk = h.app.call_now(&sid, &tool, &args, false).unwrap().map_or(Effect::ExternalWrite, |now| now.effect);
        if tool == "shell" {
            assert_eq!(risk, Effect::Privileged);
            assert!(risk.high());
        }
        if tool == "computer_stop" {
            assert!(crate::capability_gate::desktop_only(&tool, Effect::LocalRead));
        }
        assert_eq!(crate::capability_gate::requires_mac_desktop_approval(&tool), desktop_only);
        let ask = ApprovalRequest {
            summary: tool.clone(), tool, args, session_id: sid.clone(), risk, detail: String::new(),
            tainted: false, always_rule: None, always_site: None, once_only: true,
        };
        let mut bus = h.app.events.subscribe(None);
        let respond = async {
            assert_eq!(next_of(&mut bus, "approval").await["id"], id);
            let live = phone.json("GET", "/approvals/live", Value::Null).await;
            assert_eq!(live[0]["id"], id);
            assert_eq!(live[0]["phone_may_sign"], !desktop_only);
            assert_eq!(live[0]["phone_may_allow"], false);
            let once = json!({"id": id, "decision": "once"});
            assert_eq!(phone.send("POST", "/approve", once.clone()).await.status(), 403);
            let attempt = phone.send("POST", "/approvals/ask-yes", json!({"kind": "live", "id": id})).await;
            if desktop_only {
                assert_eq!(attempt.status(), 403);
                assert_eq!(h.json("GET", "/approvals/live", Value::Null).await[0]["id"], id);
                h.json("POST", "/approve", once).await;
            } else {
                assert_eq!(attempt.status(), 200);
                hand.approve_once(phone, &attempt.json().await.unwrap(), "Kestrel").await;
            }
        };
        let (answer, ()) = tokio::join!(approver.wait(&id, &ask), respond);
        assert_eq!(answer, Some(Approval::Once));
        let surface = if desktop_only { crate::capability_gate::DESKTOP } else { crate::capability_gate::signed_on_phone(false) };
        assert_eq!(approver.approval_surface(), Some(surface));
        assert_eq!(phone.json("GET", "/approvals/live", Value::Null).await, json!([]));
    }
}

async fn approve_starter_in_chat(starter: &str) -> (Value, Value) {
    let replies = scripted(vec![
        ScriptedLlm::tool_call("propose_team_bot", json!({"name": "Otter", "starter": starter, "mode_ceiling": "ask"})),
        Message::assistant("Request complete."),
    ]);
    let (mac, router) = mac_and_router(replies, "test-token", |cfg| cfg.permissions.mode = "ask".into()).await;
    let h = serve_router(tempfile::tempdir().unwrap(), mac.st.app.clone(), router);
    let (phone, _hand) = trusted(&mac).await;
    let mut events = PhoneEvents::open(&phone).await;
    let mut chat = h.chat(json!({"message": format!("Add Otter using the {starter} template")})).await;
    let ask = chat.until("approval").await.pop().unwrap();
    assert_eq!(ask["tool"], "propose_team_bot");
    let once = json!({"id": ask["id"], "decision": "once"});
    assert_eq!(phone.send("POST", "/approve", once.clone()).await.status(), 403);
    assert_eq!(phone.send("POST", "/approvals/ask-yes", json!({"kind": "live", "id": ask["id"]})).await.status(), 403);
    assert_eq!(h.json("GET", "/agents", Value::Null).await.as_array().unwrap().len(), 1);
    h.json("POST", "/approve", once.clone()).await;
    chat.until("run_end").await;
    assert_eq!(h.send("POST", "/approve", once).await.status, 404);
    let saved = h.json("GET", "/agents", Value::Null).await;
    assert_eq!(saved.as_array().unwrap().len(), 2);
    let bot = saved.as_array().unwrap().iter().find(|row| row["name"] == "Otter").unwrap();
    let office = phone.json("GET", "/office", Value::Null).await;
    let seen = office["agents"].as_array().unwrap().iter().find(|row| row["id"] == bot["id"]).unwrap();
    assert_eq!(seen["name"], "Otter");
    assert_eq!(seen["look"]["body"], bot["look"]["body"]);
    let event = tokio::time::timeout(std::time::Duration::from_secs(5), events.until("office_changed"))
        .await.expect("The phone should learn it needs to reload the roster.");
    assert!(!event.to_string().contains("Otter"));
    (ask, bot.clone())
}

#[tokio::test]
async fn the_approved_reviewer_keeps_the_same_ceiling_as_the_starter() {
    let (ask, bot) = approve_starter_in_chat("reviewer").await;
    assert_eq!(bot["mode_ceiling"], "readonly");
    assert!(ask["detail"].as_str().unwrap().contains("readonly"));
    assert_eq!(bot["look"]["body"], "rabbit");
}

#[tokio::test]
async fn a_trader_proposal_shows_and_saves_the_recommended_skill() {
    let (ask, bot) = approve_starter_in_chat("trader").await;
    assert_eq!(bot["mode_ceiling"], "ask");
    assert_eq!(bot["look"]["body"], "fox");
    for text in [&ask["detail"], &bot["instructions"]] {
        assert!(text.as_str().unwrap().contains("research/brief"));
    }
}

async fn inherit(h: &Harness, phone: &Paired<'_>) {
    let off = phone.json("POST", "/inherit", json!({"enabled": false})).await;
    assert_eq!(off["enabled"], false);
    for view in [phone.json("GET", "/inherit?all=true", Value::Null).await, h.json("GET", "/inherit", Value::Null).await] {
        assert_eq!(view["enabled"], false);
        assert_eq!(view["sessions"], json!([]));
    }
    let enabled = h.json("POST", "/inherit", json!({"enabled": true, "on_limit": "ask"})).await;
    assert_eq!(enabled["on_limit"], "ask");
    let sessions = phone.json("GET", "/inherit?all=true", Value::Null).await;
    assert_eq!(sessions["on_limit"], "ask");
    let key = sessions["sessions"][0]["key"].as_str().unwrap();
    assert_eq!(key, "codex:s1");
    let listed = h.json("GET", "/inherit", Value::Null).await;
    assert_eq!(listed["sessions"][0]["key"], key);
    assert_eq!(listed["sessions"][0]["stop"]["why"], "limited");
    let responder = Arc::new(ScriptedLlm::new(vec![Message::assistant("Two steps remain.")]));
    team_accounts(h, scripted(vec![]), responder.clone()).await;
    let mut mobile = PhoneEvents::open(phone).await;
    let first = h.json("POST", "/inherit/continue", json!({"key": key})).await;
    let sid = first["session_id"].as_str().unwrap();
    assert!(first["run_id"].is_string());
    assert!(h.app.session_tainted(sid));
    let retry = phone.json("POST", "/inherit/continue", json!({"key": key})).await;
    assert_eq!(retry["session_id"], sid);
    assert!(retry["run_id"].is_null());
    let end = mobile.until("run_end").await;
    assert_eq!(end["session_id"], sid);
    assert_eq!(end["run_id"], first["run_id"]);
    let url = format!("/sessions/{sid}");
    for transcript in [h.json("GET", &url, Value::Null).await, phone.json("GET", &url, Value::Null).await] {
        let reply = transcript["messages"].as_array().unwrap().last().unwrap();
        assert_eq!(reply["role"], "assistant");
        assert_eq!(reply["content"], "Two steps remain.");
    }
    let requests = responder.requests.lock().unwrap();
    assert_eq!(requests.len(), 1);
    assert!(requests[0].messages.iter().any(|message| message.text().contains("Add a cart page")));
}

#[tokio::test]
async fn the_phone_can_start_a_tainted_handoff_and_the_mac_reopens_it_once() {
    let (mac, router) = mac_and_router(scripted(vec![]), "test-token", |cfg| cfg.inherit.enabled = true).await;
    let h = serve_router(tempfile::tempdir().unwrap(), mac.st.app.clone(), router);
    write_unfinished_session(&h, at_the_limit());
    let phone = mac.pair().await;
    let answer = Arc::new(ScriptedLlm::new(vec![Message::assistant("The cart is next.")]));
    team_accounts(&h, scripted(vec![]), answer.clone()).await;
    let session = phone.json("GET", "/inherit?all=true", Value::Null).await;
    let key = &session["sessions"][0]["key"];
    assert_eq!(key, "codex:s1");
    let mut desktop = h.send("GET", "/events", Value::Null).await.events();
    let first = phone.json("POST", "/inherit/continue", json!({"key": key})).await;
    let sid = first["session_id"].as_str().unwrap();
    let run = first["run_id"].as_str().unwrap();
    let end = desktop.until("run_end").await.pop().unwrap();
    assert_eq!(end["session_id"], sid);
    assert_eq!(end["run_id"], run);
    let opened = h.json("POST", "/inherit/continue", json!({"key": key})).await;
    assert_eq!(opened["session_id"], sid);
    assert_eq!(opened.get("run_id"), Some(&Value::Null));
    let transcript = h.json("GET", &format!("/sessions/{sid}"), Value::Null).await;
    let last = transcript["messages"].as_array().unwrap().last().unwrap();
    assert_eq!(last["role"], "assistant");
    assert_eq!(last["content"], "The cart is next.");
    let id = crate::agent::turn_run_id(run);
    let trace = phone.json("GET", &format!("/debug/runs/{id}/snapshot"), Value::Null).await;
    assert_eq!(trace["session_id"], sid);
    assert!(trace["spans"].as_array().unwrap().iter().any(|span| span["operation"] == "chat" && span["tainted"] == true));
    assert_eq!(answer.requests.lock().unwrap().len(), 1);
}

async fn evolution(h: &Harness, phone: &Paired<'_>) {
    let outside = |fact: &str| h.app.store.insert_memory("fact", fact, "", 0.5, "outside", None, false, "hash").unwrap();
    let keep = outside("The user lives in Lisbon near the river");
    let retire = outside("The user lives in Lisbon near the river bank");
    let report = h.json("POST", "/evolution/idle-pass", json!({})).await;
    let proposal = &report["memory_proposals"][0];
    let id = proposal["id"].as_str().unwrap();
    let route = format!("/evolution/proposals/{id}");
    let listed = phone.json("GET", &route, Value::Null).await;
    assert_eq!(listed["proposal"]["status"], "pending");
    let approve = format!("{route}/approve");
    let choice = json!({"keep_id": keep});
    assert_eq!(phone.send("POST", &approve, choice.clone()).await.status(), 404);
    assert_eq!(h.json("GET", &route, Value::Null).await["proposal"]["status"], "pending");
    assert_eq!(h.json("POST", &approve, choice).await["proposal"]["status"], "approved");
    let desktop = h.json("GET", "/evolution/timeline", Value::Null).await;
    let paired = phone.json("GET", "/memory/timeline", Value::Null).await;
    let proposal_id = format!("memory_proposal:{id}");
    for timeline in [desktop, paired] {
        let item = timeline["items"].as_array().unwrap().iter().find(|e| e["id"] == proposal_id).unwrap();
        assert_eq!(item["status"], "approved");
        assert_eq!(item["tainted"], true);
    }
    let memories = h.json("GET", "/memories", Value::Null).await;
    let rows = memories.as_array().unwrap();
    assert!(!rows.iter().any(|m| m["id"] == retire));
    assert_eq!(rows.iter().find(|m| m["id"] == keep).unwrap()["confirmed"], false);
    let confirmed = h.json("POST", &format!("/memories/{keep}/confirm"), json!({})).await;
    assert_eq!(confirmed["confirmed"], true);

    let imported = |row: &&Value| row["tags"].as_str().is_some_and(|t| t.starts_with("inherit,codex,"));
    let imported_rows: Vec<_> = rows.iter().filter(imported).collect();
    assert_eq!(imported_rows.len(), 1);
    let session = imported_rows[0];
    assert!(session["content"].as_str().unwrap().contains("Add a cart page"));
    assert_eq!(session["source"], "outside");
    assert_eq!(session["outside"], true);
    assert_eq!(session["confirmed"], false);
    let memory_id = format!("memory:{}", session["id"]);
    let timeline = phone.json("GET", "/memory/timeline", Value::Null).await;
    let waiting = timeline["items"].as_array().unwrap().iter().find(|row| row["id"] == memory_id).unwrap();
    assert_eq!(waiting["status"], "waiting");
    assert_eq!(waiting["tainted"], true);

    h.json("POST", "/evolution/idle-pass", json!({})).await;
    let again = h.json("GET", "/memories", Value::Null).await;
    let ids: Vec<_> = again.as_array().unwrap().iter().filter(imported).map(|row| &row["id"]).collect();
    assert_eq!(ids, [&session["id"]]);
}

#[tokio::test]
async fn outside_requests_do_not_choose_the_deep_model_or_count_toward_a_habit() {
    let model = Arc::new(ScriptedLlm::new(vec![Message::assistant("I can review that."); 6]));
    let h = harness(model.clone(), true, |cfg| {
        cfg.llm.model = "main".into();
        cfg.llm.fast_model = "small".into();
        cfg.llm.deep_model = "deep".into();
    }).await;
    let request = "refactor the parser module so errors carry line numbers";
    for turn in 1..=6 {
        let outside = turn <= 3;
        let events = h.chat(json!({"message": request, "outside": outside})).await.all().await;
        assert_eq!(find(&events, "done")["text"], "I can review that.");
        assert_eq!(find(&events, "model")["name"], if outside { "main" } else { "deep" });
        let offers = h.json("GET", "/habits", Value::Null).await;
        assert_eq!(offers["all"].as_array().unwrap().len(), usize::from(turn == 6));
        if turn == 6 {
            assert_eq!(offers["open"][0]["prompt"], request);
            assert_eq!(offers["open"][0]["count"], 3);
        }
    }
    assert!(h.app.store.list_schedules().unwrap().is_empty());
    let requests = model.requests.lock().unwrap();
    assert_eq!(requests.len(), 6);
    for (index, call) in requests.iter().enumerate() {
        assert_eq!(call.model.as_deref().unwrap_or("main"), if index < 3 { "main" } else { "deep" });
    }
}

async fn work(h: &Harness, phone: &Paired<'_>) {
    let endpoint = "/agents/heron/work";
    let before = h.json("GET", endpoint, Value::Null).await;
    assert!(before["harnesses"].as_array().unwrap().iter().any(|choice| choice["id"] == "auto"));
    assert_eq!(h.send("POST", endpoint, json!({"harness": "auto", "check": {"command": "sample", "tries": 0}})).await.status, 400);
    assert_eq!(h.json("GET", endpoint, Value::Null).await, before);

    let request = "Plan my week from the calendar";
    let trace = Arc::new(ScriptedLlm::new(vec![
        Message::assistant("Hello!"), Message::assistant("I would check the parser first."),
        Message::assistant("Monday"), Message::assistant("Tuesday"), Message::assistant("Wednesday"),
    ]));
    h.app.llm.swap(trace.clone());
    for (question, tier) in [("hi", "small"), ("refactor the parser module so errors carry line numbers", "deep")] {
        let events = h.chat(json!({"message": question})).await.all().await;
        let session = find(&events, "session");
        let id = crate::agent::turn_run_id(session["run_id"].as_str().unwrap());
        assert!(find(&events, "done")["text"].is_string());
        assert_eq!(trace.requests.lock().unwrap().last().unwrap().model.as_deref(), Some(tier));
        let run = h.json("GET", &format!("/debug/runs/{id}"), Value::Null).await;
        assert_eq!(run["session_id"], session["id"]);
        assert_eq!(run["status"], "done");
        let spans = h.json("GET", &format!("/debug/runs/{id}/spans"), Value::Null).await;
        assert!(spans["spans"].as_array().unwrap().iter().any(|span| span["operation"] == "chat"));
        let otlp = h.json("GET", &format!("/traces/{id}/otlp"), Value::Null).await;
        let exported = otlp["resourceSpans"][0]["scopeSpans"][0]["spans"].as_array().unwrap();
        assert!(!exported.is_empty());
        assert!(exported.iter().all(|s| s["traceId"] == run["otel_trace_id"]));
        let attribute = |span: &Value, key: &str| {
            span["attributes"].as_array().unwrap().iter().find(|a| a["key"] == key)
                .and_then(|a| a["value"]["stringValue"].as_str()).map(str::to_owned)
        };
        let chat = exported.iter().find(|span| attribute(span, "gen_ai.operation.name").as_deref() == Some("chat")).unwrap();
        assert_eq!(attribute(chat, "gen_ai.request.model").as_deref(), Some(tier));
        assert_eq!(attribute(chat, "gen_ai.response.model").as_deref(), Some("scripted"));
        let reason = if tier == "small" { "a short, simple request" } else { "asks to change code" };
        assert_eq!(attribute(chat, "heron.routing.reason").as_deref(), Some(reason));
        let state = h.json("GET", &format!("/debug/runs/{id}/snapshot"), Value::Null).await;
        assert_eq!(state["id"], id);
        let remote = phone.json("GET", &format!("/debug/runs/{id}/snapshot"), Value::Null).await;
        assert_eq!(remote["id"], id);
        assert_eq!(remote["verification"], "ok");
    }

    let auto = h.json("POST", endpoint, json!({"harness": "auto"})).await;
    assert_eq!(auto["harness"], "auto");
    for i in 1..=3 {
        let events = h.chat(json!({"message": request})).await.all().await;
        assert!(find(&events, "done")["text"].is_string());
        let habits = h.json("GET", "/habits", Value::Null).await;
        assert_eq!(habits["open"].as_array().unwrap().len(), usize::from(i == 3));
    }
    let habits = h.json("GET", "/habits", Value::Null).await;
    let proposal = &habits["open"][0];
    assert_eq!(proposal["count"], 3);
    let inbox = h.app.store.inbox(false, 100).unwrap();
    let offers: Vec<_> = inbox.iter().filter(|row| row.body.contains(request)).collect();
    assert_eq!(offers.len(), 1);
    assert!(offers[0].body.starts_with("Kestrel "));
    let confirm = format!("/habits/{}/confirm", proposal["id"].as_str().unwrap());
    let saved = h.json("POST", &confirm, json!({})).await;
    assert_eq!(h.json("POST", &confirm, json!({})).await, saved);
    let jobs = h.app.store.list_schedules().unwrap();
    assert_eq!(jobs.len(), 1);
    assert_eq!(jobs[0].prompt, request);
    assert!(!jobs[0].enabled);
    assert_eq!(trace.requests.lock().unwrap().len(), 5);
}

async fn verification(h: &Harness, phone: &Paired<'_>) {
    let created = h.json("POST", "/sessions", Value::Null).await;
    let sid = created["id"].as_str().unwrap();
    let url = format!("/sessions/{sid}");
    h.json("POST", &format!("{url}/work"), json!({"check": {"command": "private-local-check"}})).await;

    // Simulate the persisted marker left by a write just before the agent reached its step budget.
    h.app.llm.swap(scripted(vec![write("draft.txt", "sample"), Message::assistant("Finished.")]));
    let mut chat = h.chat(json!({"message": "Write a draft.", "session_id": sid})).await;
    let mut events = chat.until("approval").await;
    let ask = find(&events, "approval");
    assert_eq!(ask["tool"], "write_file");
    h.json("POST", "/approve", json!({"id": ask["id"], "decision": "once"})).await;
    events.extend(chat.all().await);
    assert_eq!(std::fs::read_to_string(h.app.workspace.join("draft.txt")).unwrap(), "sample");
    assert!(crate::done_check::last(&h.app.store, sid).is_none());
    let streamed: String = events.iter().filter(|e| e["type"] == "text").filter_map(|e| e["text"].as_str()).collect();
    let reply = find(&events, "done")["text"].as_str().unwrap();
    assert_eq!(streamed, reply);
    assert!(reply.starts_with("Finished."));
    assert_eq!(reply.matches("Not verified").count(), 1);
    assert!(!reply.contains("private-local-check"));
    for session in [h.json("GET", &url, Value::Null).await, phone.json("GET", &url, Value::Null).await] {
        let last = session["messages"].as_array().unwrap().last().unwrap();
        assert_eq!(last["role"], "assistant");
        assert_eq!(last["content"], reply);
    }
    let id = crate::agent::turn_run_id(find(&events, "session")["run_id"].as_str().unwrap());
    let trace = phone.json("GET", &format!("/debug/runs/{id}/snapshot"), Value::Null).await;
    assert_eq!(trace["verification"], "unverified");
    assert!(!trace.to_string().contains("private-local-check"));
    let store = &h.app.store;
    let cfg = h.app.cfg();
    let (_, voice) = crate::opinion::last_answer(&cfg, store, sid).unwrap();
    assert_eq!(voice.name, "Kestrel");
    assert_eq!(voice.said[0].text, reply);
    let budget = crate::spending::report(store, &cfg).unwrap();
    assert_eq!(budget.bots.iter().find(|b| b.id == "heron").unwrap().name, "Kestrel");
    assert!(store.finish_job("sample-job", sid, "heron").unwrap());
    let report = crate::recap::year(store, chrono::Datelike::year(&chrono::Local::now())).unwrap();
    let bots = report["agents"].as_array().unwrap();
    assert_eq!(bots.iter().find(|b| b["id"] == "heron").unwrap()["name"], "Kestrel");
}

#[tokio::test]
async fn unreadable_habits_report_a_problem_on_load_and_at_the_end_of_the_turn() {
    let h = harness(scripted(vec![Message::assistant("Here is your week.")]), true, |_| {}).await;
    h.app.store.kv_set("habits", "broken").unwrap();
    assert_eq!(h.send("GET", "/habits", Value::Null).await.status, 500);
    let events = h.chat(json!({"message": "Plan my week from the calendar"})).await.all().await;
    assert_eq!(find(&events, "done")["text"], "Here is your week.");
    assert!(events.iter().any(|e| e["type"] == "notice" && e.to_string().contains("Habits")));
    assert_eq!(h.app.store.kv_read("habits").unwrap().as_deref(), Some("broken"));
}

#[tokio::test]
async fn proposal_decisions_refresh_the_paired_timeline_once_without_sending_content() {
    for action in ["approve", "reject"] {
        let (mac, router) = mac_and_router(scripted(vec![]), "test-token", |_| {}).await;
        let h = serve_router(tempfile::tempdir().unwrap(), mac.st.app.clone(), router);
        let phone = mac.pair().await;
        for text in ["The studio opens every weekday morning", "The studio opens every weekday morning early"] {
            h.app.store.insert_memory("fact", text, "", 0.5, "outside", None, false, "hash").unwrap();
            h.json("POST", "/evolution/signals", json!({
                "kind": "UserReported", "location": "calendar", "summary": "Always offer a 15 minute buffer before meetings"
            })).await;
        }
        let groups = h.json("POST", "/evolution/consolidate", json!({})).await;
        let skills = h.json("POST", "/evolution/distill", json!({})).await;
        let mut stream = PhoneEvents::open(&phone).await;
        let mut desktop = h.send("GET", "/events", Value::Null).await.events();
        for (kind, proposals, accepted) in [("memory", &groups, "approved"), ("skill", &skills, "applied")] {
            let id = proposals["proposals"][0]["id"].as_str().unwrap();
            let path = format!("/evolution/proposals/{id}");
            let change = format!("{path}/{action}");
            let since = h.app.events.last_seq();
            assert_eq!(phone.json("GET", &path, Value::Null).await["proposal"]["status"], "pending");
            assert_eq!(phone.send("POST", &change, json!({})).await.status(), 404);
            let web = h.request("POST", &format!("/api{change}"), json!({}), "x-heron-token: test-token\r\nsec-fetch-site: same-origin\r\n").await;
            assert_eq!(web.status, 403);
            assert_eq!(h.app.events.last_seq(), since);
            #[cfg(windows)]
            if kind == "skill" && action == "approve" {
                assert_eq!(h.send("POST", &change, json!({})).await.status, 400);
                assert_eq!(h.app.events.last_seq(), since);
                continue;
            }
            let expected = if action == "approve" { accepted } else { "rejected" };
            assert_eq!(h.json("POST", &change, json!({})).await["proposal"]["status"], expected);
            assert_eq!(h.app.events.last_seq(), since + 1, "{kind} {action}");
            let notice = tokio::time::timeout(std::time::Duration::from_secs(3), stream.until("memory_changed"))
                .await.expect("paired timeline missed the proposal decision");
            assert_eq!(notice, json!({"type":"memory_changed","seq":since + 1,"session_id":"","run_id":""}));
            assert_eq!(desktop.next().await, Some(notice));
            let timeline = phone.json("GET", "/memory/timeline", Value::Null).await;
            let item = format!("{kind}_proposal:{id}");
            assert!(timeline["items"].as_array().unwrap().iter().any(|v| v["id"] == item && v["status"] == expected));
            assert_eq!(h.send("POST", &change, json!({})).await.status, 400);
            assert_eq!(h.app.events.last_seq(), since + 1);
        }
    }
}

#[tokio::test]
async fn forgetting_a_fact_invalidates_the_phone_timeline_without_sending_its_text() {
    let (mac, router) = mac_and_router(scripted(vec![]), "test-token", |_| {}).await;
    let h = serve_router(tempfile::tempdir().unwrap(), mac.st.app.clone(), router);
    let phone = mac.pair().await;
    let fact = "The local rehearsal is on Thursday";
    let memory = h.json("POST", "/memories", json!({"content":fact})).await;
    let id = memory["id"].as_i64().unwrap();
    let before = phone.json("GET", "/memory/timeline", Value::Null).await;
    assert!(before["items"].as_array().unwrap().iter().any(|v| v["title"] == fact));
    let since = phone.json("GET", "/phone", Value::Null).await["events_since"].as_u64().unwrap();
    let path = format!("/memories/{id}");
    assert_eq!(h.json("DELETE", &path, Value::Null).await["deleted"], true);
    let response = phone.send("GET", &format!("/events?since={since}"), Value::Null).await;
    assert_eq!(response.status(), 200);
    let mut stream = PhoneEvents { response, bytes: Vec::new() };
    let notice = tokio::time::timeout(std::time::Duration::from_secs(3), stream.until("memory_changed"))
        .await.expect("paired timeline missed the change");
    let seq = notice["seq"].as_u64().unwrap();
    assert!(seq > since);
    assert_eq!(notice, json!({"type":"memory_changed","seq":seq,"session_id":"","run_id":""}));
    let after = phone.json("GET", "/memory/timeline", Value::Null).await;
    assert!(!after.to_string().contains(fact));
    let cursor = h.app.events.last_seq();
    assert_eq!(h.json("DELETE", &path, Value::Null).await["deleted"], false);
    assert_eq!(h.app.events.last_seq(), cursor);
}

#[tokio::test]
async fn reconnecting_replays_room_outfit_and_treat_after_the_phone_cursor() {
    let (mac, router) = mac_and_router(scripted(vec![]), "test-token", |_| {}).await;
    let h = serve_router(tempfile::tempdir().unwrap(), mac.st.app.clone(), router);
    let phone = mac.pair().await;
    h.json("POST", "/visit/feed", json!({"treat": "golden-fish", "at": 10})).await;
    let since = phone.json("GET", "/phone", Value::Null).await["events_since"].as_u64().unwrap();
    let room = h.json("POST", "/visit", json!({"change": "travel", "visit": {"visit": {"kind": "office", "id": "loft"}}})).await;
    let look = h.json("POST", "/looks/heron", json!({"look": {"body": "fox", "hat": "crown"}})).await;
    let finish = h.json("POST", "/visit", json!({"change": "finish", "visit": {"finish": "wood"}})).await;
    let feed = h.json("POST", "/visit/feed", json!({"treat": "berry-tart", "at": 20})).await;
    let response = phone.send("GET", &format!("/events?since={since}"), Value::Null).await;
    assert_eq!(response.status(), 200);
    let mut stream = PhoneEvents { response, bytes: Vec::new() };
    let mut previous = since;
    for state in [&room, &room, &finish, &feed] {
        let event = stream.until("visit_changed").await;
        let seq = event["seq"].as_u64().unwrap();
        assert!(seq > previous);
        previous = seq;
        assert_eq!(event["visit"], state["visit"]);
    }
    let seen = phone.json("GET", "/visit", Value::Null).await;
    assert_eq!(seen["visit"]["visit"]["id"], "loft");
    assert_eq!(seen["visit"]["finish"], "wood");
    assert_eq!(seen["visit"]["fedCount"], 2);
    assert_eq!(seen["visit"]["favoriteTreat"], "berry-tart");
    assert_eq!(phone.json("GET", "/looks", Value::Null).await["looks"][0], look);
}

#[tokio::test]
async fn simultaneous_finish_saves_keep_one_winner_and_publish_one_refresh() {
    tokio::time::timeout(std::time::Duration::from_secs(30), async {
        let (mac, router) = mac_and_router(scripted(vec![]), "test-token", |_| {}).await;
        let h = serve_router(tempfile::tempdir().unwrap(), mac.st.app.clone(), router);
        let phone = mac.pair().await;
        h.json("POST", "/visit", json!({
            "visit": {"visit": {"kind": "office", "id": "loft"}}, "change": "travel"
        })).await;
        let fed = h.json("POST", "/visit/feed", json!({"treat": "golden-fish", "at": 10})).await;
        let mut mobile = PhoneEvents::open(&phone).await;
        let mut desktop = h.send("GET", "/events", Value::Null).await.events();
        let change = |next: &str| json!({"replaceFinish": {"expected": "satin", "next": next}});
        let (a, b) = tokio::join!(
            h.send("POST", "/visit", change("glass")),
            phone.send("POST", "/visit", change("matte")),
        );
        let mut status = [a.status, b.status().as_u16()];
        status.sort_unstable();
        assert_eq!(status, [200, 409]);
        let mut wanted = fed;
        wanted["visit"]["finish"] = json!(if a.status == 200 { "glass" } else { "matte" });
        let winner = if a.status == 200 { a.json().await } else { b.json::<Value>().await.unwrap() };
        assert_eq!(winner, wanted);
        assert_eq!(phone.send("POST", "/visit", change("wood")).await.status(), 409);
        for malformed in [
            json!({"replaceFinish": {"next": "glass"}}),
            json!({"replaceFinish": {"expected": "neon", "next": "glass"}}),
            change("neon"),
            json!({"replaceFinish": null, "visit": {"finish": "glass"}}),
            json!({"replaceFinish": {"expected": "satin", "next": "wood"}, "visit": {"finish": "wood"}}),
        ] {
            assert_eq!(phone.send("POST", "/visit", malformed).await.status(), 400);
        }
        assert_eq!(h.json("GET", "/visit", Value::Null).await, winner);
        let marker = h.json("POST", "/visit/feed", json!({"treat": "berry-tart", "at": 20})).await;
        for state in [&winner, &marker] {
            assert_eq!(mobile.until("visit_changed").await["visit"], state["visit"]);
            assert_eq!(desktop.until("visit_changed").await.last().unwrap()["visit"], state["visit"]);
        }
    }).await.expect("a paired finish edit stalled");
}

#[tokio::test]
async fn simultaneous_character_saves_accept_one_writer_and_publish_one_refresh() {
    tokio::time::timeout(std::time::Duration::from_secs(30), async {
        let (mac, router) = mac_and_router(scripted(vec![]), "test-token", |_| {}).await;
        let h = serve_router(tempfile::tempdir().unwrap(), mac.st.app.clone(), router);
        let phone = mac.pair().await;
        let teammate = h.json("POST", "/agents", json!({"name": "Linden"})).await;
        let mut previous = h.json("POST", "/visit/feed", json!({"treat": "golden-fish", "at": 10})).await;
        let mut mobile = PhoneEvents::open(&phone).await;
        let mut desktop = h.send("GET", "/events", Value::Null).await.events();
        for (index, id) in ["heron", teammate["id"].as_str().unwrap()].into_iter().enumerate() {
            let path = format!("/looks/{id}");
            let before = phone.json("GET", "/looks", Value::Null).await;
            let original = before["looks"].as_array().unwrap().iter().find(|row| row["id"] == id).unwrap();
            let expected = &original["look"];
            let mut first = expected.clone();
            first["hat"] = json!("chef");
            let mut second = expected.clone();
            second["hat"] = json!("graduate");
            let (a, b) = tokio::join!(
                h.send("POST", &path, json!({"expected": expected, "next": first})),
                phone.send("POST", &path, json!({"expected": expected, "next": second})),
            );
            let mut status = [a.status, b.status().as_u16()];
            status.sort_unstable();
            assert_eq!(status, [200, 409], "{path}");
            let mac_won = a.status == 200;
            let winner = if mac_won { a.json().await } else { b.json::<Value>().await.unwrap() };
            assert_eq!(winner["id"], id);
            assert_eq!(winner["look"], if mac_won { first } else { second });
            let stale = json!({"expected": expected, "next": null});
            assert_eq!(phone.send("POST", &path, stale).await.status(), 409);
            let rows = h.json("GET", "/looks", Value::Null).await;
            assert!(rows["looks"].as_array().unwrap().contains(&winner));
            let marker = h.json("POST", "/visit/feed", json!({"treat": "berry-tart", "at": 20 + index})).await;
            for state in [&previous, &marker] {
                assert_eq!(mobile.until("visit_changed").await["visit"], state["visit"]);
                assert_eq!(desktop.until("visit_changed").await.last().unwrap()["visit"], state["visit"]);
            }
            let reset = phone.json("POST", &path, json!({"expected": winner["look"], "next": null})).await;
            assert_eq!(reset, *original);
            assert_eq!(phone.json("GET", "/looks", Value::Null).await, before);
            assert_eq!(mobile.until("visit_changed").await["visit"], marker["visit"]);
            assert_eq!(desktop.until("visit_changed").await.last().unwrap()["visit"], marker["visit"]);
            previous = marker;
        }
    }).await.expect("a paired character edit stalled");
}

#[tokio::test]
async fn malformed_character_replacements_never_fall_back_to_an_unchecked_save() {
    let (mac, router) = mac_and_router(scripted(vec![]), "test-token", |_| {}).await;
    let h = serve_router(tempfile::tempdir().unwrap(), mac.st.app.clone(), router);
    let phone = mac.pair().await;
    let before = h.json("GET", "/looks", Value::Null).await;
    let expected = &before["looks"][0]["look"];
    for invalid in [
        json!({"expected": {}, "look": {"hat": "chef"}}),
        json!({"expected": null, "next": expected}),
        json!({"expected": {"body": "heron"}, "next": expected}),
        json!({"expected": expected, "next": {"hat": "chef"}}),
        json!({"expected": expected, "next": null, "look": null}),
        json!({"next": expected}),
        json!({"expected": expected}),
    ] {
        assert_eq!(h.send("POST", "/looks/heron", invalid.clone()).await.status, 400, "{invalid}");
        assert_eq!(phone.json("GET", "/looks", Value::Null).await, before);
    }
    let dressed = phone.json("POST", "/looks/heron", json!({"look": {"body": "cat", "hat": "beanie"}})).await;
    assert_eq!(dressed["look"]["hat"], "beanie");
    assert_eq!(h.json("GET", "/looks", Value::Null).await["looks"][0], dressed);
}

#[tokio::test]
async fn editing_a_look_in_the_roster_refreshes_both_visits_once() {
    tokio::time::timeout(std::time::Duration::from_secs(30), async {
        let (mac, router) = mac_and_router(scripted(vec![]), "test-token", |_| {}).await;
        let h = serve_router(tempfile::tempdir().unwrap(), mac.st.app.clone(), router);
        let phone = mac.pair().await;
        let teammate = h.json("POST", "/agents", json!({"name": "Mango"})).await;
        let id = teammate["id"].as_str().unwrap();
        let mut previous = h.json("POST", "/visit/feed", json!({"treat": "golden-fish", "at": 10})).await;
        let mut mobile = PhoneEvents::open(&phone).await;
        let mut desktop = h.send("GET", "/events", Value::Null).await.events();

        for (index, (who, edit)) in [
            ("heron", json!({"look": {"body": "fox"}})),
            (id, json!({"look": {"hat": "crown"}})),
            (id, json!({"instructions": "Review the draft.", "look": {"body": "cat"}})),
            (id, json!({"look": null})),
            ("heron", json!({"look": null})),
        ].into_iter().enumerate() {
            let path = format!("/agents/{who}");
            let saved = h.json("POST", &path, edit).await;
            let next = h.json("POST", "/visit/feed", json!({"treat": "berry-tart", "at": 20 + index})).await;
            for expected in [&previous, &next] {
                assert_eq!(mobile.until("visit_changed").await["visit"], expected["visit"], "{path}");
                assert_eq!(desktop.until("visit_changed").await.last().unwrap()["visit"], expected["visit"], "{path}");
            }
            let looks = phone.json("GET", "/looks", Value::Null).await;
            let seen = looks["looks"].as_array().unwrap().iter().find(|v| v["id"] == who).unwrap();
            assert_eq!(seen["look"], saved["look"]);
            previous = next;
        }

        assert_eq!(h.send("POST", "/agents/heron", json!({"look": 12})).await.status, 400);
        h.json("POST", &format!("/agents/{id}"), json!({"instructions": "Review the next draft."})).await;
        let marker = h.json("POST", "/visit/feed", json!({"treat": "golden-fish", "at": 30})).await;
        assert_eq!(mobile.until("visit_changed").await["visit"], marker["visit"]);
        assert_eq!(desktop.until("visit_changed").await.last().unwrap()["visit"], marker["visit"]);
    }).await.expect("both clients must see every saved look");
}

async fn shared_visit(h: &Harness, phone: &Paired<'_>) {
    let mut mobile = PhoneEvents::open(phone).await;
    let mut desktop = h.send("GET", "/events", Value::Null).await.events();
    let mut stale = phone.json("GET", "/visit", Value::Null).await;
    let fed = h.json("POST", "/visit/feed", json!({"treat": "golden-fish", "at": 15})).await;
    assert_eq!(mobile.until("visit_changed").await["visit"], fed["visit"]);
    assert_eq!(desktop.until("visit_changed").await.last().unwrap()["visit"], fed["visit"]);
    assert_eq!(phone.json("GET", "/visit", Value::Null).await, fed);

    stale["visit"]["visit"] = json!({"kind": "outdoor", "id": "terrace"});
    stale["visit"]["finish"] = json!("wood");
    let travel = phone.json("POST", "/visit", stale).await;
    assert_eq!(travel["visit"]["fedCount"], 1);
    assert_eq!(travel["visit"]["favoriteTreat"], "golden-fish");
    assert_eq!(travel["visit"]["visit"]["id"], "terrace");
    assert_eq!(travel["visit"]["finish"], "wood");
    assert_eq!(desktop.until("visit_changed").await.last().unwrap()["visit"], travel["visit"]);
    assert_eq!(mobile.until("visit_changed").await["visit"], travel["visit"]);
    assert_eq!(h.json("GET", "/visit", Value::Null).await, travel);

    let look = h.json("POST", "/looks/heron", json!({"look": {"hat": "crown", "body": "fox"}})).await;
    assert_eq!(mobile.until("visit_changed").await["visit"], travel["visit"]);
    desktop.until("visit_changed").await;
    assert_eq!(phone.json("GET", "/looks", Value::Null).await["looks"][0], look);
    assert_eq!(look["name"], "Kestrel");
    assert_eq!(look["look"]["body"], "fox");
    assert_eq!(look["look"]["hat"], "crown");
    let look = phone.json("POST", "/looks/heron", json!({"look": {"body": "cat", "wear": "bowtie"}})).await;
    assert_eq!(desktop.until("visit_changed").await.last().unwrap()["visit"], travel["visit"]);
    assert_eq!(h.json("GET", "/looks", Value::Null).await["looks"][0], look);
    assert_eq!(look["look"]["body"], "cat");
    assert_eq!(look["look"]["wear"], "bowtie");
    let again = phone.json("POST", "/visit/feed", json!({"treat": "berry-tart", "at": 17})).await;
    let seen = desktop.until("visit_changed").await;
    assert_eq!(seen.last().unwrap()["visit"], again["visit"]);
    assert_eq!(again["visit"]["fedCount"], 2);
    assert_eq!(again["visit"]["visit"]["id"], "terrace");
    assert_eq!(again["visit"]["finish"], "wood");
    assert_eq!(h.json("GET", "/visit", Value::Null).await, again);
    let changed = json!({"change": "finish", "visit": {"visit": {"kind": "lake"}, "finish": "ceramic"}});
    let finish = phone.json("POST", "/visit", changed).await;
    assert_eq!(finish["visit"]["visit"]["id"], "terrace");
    assert_eq!(finish["visit"]["finish"], "ceramic");
    let change_room = json!({"change": "travel", "visit": {"visit": {"kind": "office", "id": "loft"}, "finish": "satin"}});
    let final_state = h.json("POST", "/visit", change_room).await;
    assert_eq!(final_state["visit"]["visit"]["id"], "loft");
    assert_eq!(final_state["visit"]["finish"], "ceramic");
    assert_eq!(final_state["visit"]["fedCount"], 2);
    assert_eq!(phone.json("GET", "/visit", Value::Null).await, final_state);
}


#[tokio::test]
async fn a_plan_check_rejects_empty_work_and_checks_only_the_supplied_text() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    for body in [json!({"goal": "Review a sample"}), json!({"goal": "Review a sample", "steps": []})] {
        assert_eq!(h.send("POST", "/organism/runs", body).await.status, 400);
    }
    assert_eq!(h.json("GET", "/organism/runs", Value::Null).await["runs"], json!([]));
    for (phrase, status) in [("sky", "completed"), ("SKY", "budget_exhausted")] {
        let request = json!({
            "goal": "Review a sample",
            "tainted": true, "taint_sources": ["sample_text"],
            "steps": [{"id": "sample", "tool": "check_text", "effect": "local_read",
                "summary": "Check supplied text", "output": "The sky is blue.", "max_attempts": 1}],
            "acceptance": [{"id": "phrase", "description": "Sample contains the expected phrase",
                "check": {"kind": "output_contains", "step": "sample", "text": phrase}}]
        });
        let run = h.json("POST", "/organism/runs", request).await;
        let id = run["id"].as_str().unwrap();
        let result = h.json("POST", &format!("/organism/runs/{id}/tick"), json!({})).await;
        assert_eq!(result["status"], status, "{result}");
        assert_eq!(result["iteration"], 1);
        assert_eq!(result["tainted"], true);
    }
    assert!(h.app.store.list_memories(None, 20).unwrap().iter().all(|row| !row.confirmed));
}

#[tokio::test]
async fn auto_is_scoped_to_the_main_bot_or_one_conversation_and_validates_before_saving() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let bot = h.json("POST", "/agents", json!({"name": "Sample"})).await;
    let sid = Session::create(&h.app.store, "sample").unwrap().id;
    let bot_work = format!("/agents/{}/work", bot["id"].as_str().unwrap());
    let set_auto = json!({"harness": "auto"});
    assert_eq!(h.send("POST", &bot_work, set_auto.clone()).await.status, 400);
    let named = h.json("GET", &bot_work, Value::Null).await;
    assert!(!named["harnesses"].as_array().unwrap().iter().any(|choice| choice["id"] == "auto"));
    assert_eq!(named["session_auto"]["id"], "auto");
    for path in ["/agents/heron/work", &format!("/sessions/{sid}/work")] {
        let old = h.json("GET", path, Value::Null).await;
        let invalid = json!({"harness": "auto", "check": {"command": "check", "tries": 0}});
        assert_eq!(h.send("POST", path, invalid).await.status, 400);
        assert_eq!(h.json("GET", path, Value::Null).await, old);
        let chosen = h.json("POST", path, set_auto.clone()).await;
        assert_eq!(chosen["harness"], "auto");
        assert!(chosen["harnesses"].as_array().unwrap().iter().any(|choice| choice["id"] == "auto" && choice["blocked"].is_null()));
        let fixed = h.json("POST", path, json!({"harness": "heron"})).await;
        assert_eq!(fixed["harness"], "heron");
    }
}

use super::*;

const FIRST: &str = "BD9D0CE9-02E7-4887-8347-A43375DD9062";
const NEXT: &str = "AE8D0C99-33E7-4312-825A-FBD574CC4612";

fn setup() -> Value {
    json!({"kind": "interview", "person": "quill", "about": "A design job", "minutes": 10})
}

#[tokio::test]
async fn a_practice_is_played_kept_and_judged_by_what_was_said() {
    let feedback = |quote: &str| json!({"summary": "A clear start.", "good": [{"quote": quote, "note": "A number."}], "better": [], "next": "Give an example."}).to_string();
    let llm = Arc::new(ScriptedLlm::new(vec![
        Message::assistant("Hi, I'm Quill. Why this job?"),
        Message::assistant("How many people?"),
        Message::assistant("And who paid for that?"),
        Message::assistant(feedback("I led a team of ninety")),
        Message::assistant(feedback("a team of nine")),
        Message::assistant(""),
    ]));
    let h = harness(llm.clone(), true, |_| {}).await;
    h.json("POST", "/agents", json!({"name": "Mango", "instructions": "A separate agent plan"})).await;
    let room = h.json("GET", "/practice", Value::Null).await;
    assert_eq!((room["kinds"].as_array().unwrap().len(), room["people"].as_array().unwrap().len(), &room["practices"]), (3, 6, &json!([])));

    let setup = setup();
    let begun = h.json("POST", "/practice", setup.clone()).await;
    let id = begun["id"].as_str().unwrap().to_string();
    assert_eq!(begun["lines"], json!([{"you": false, "text": "Hi, I'm Quill. Why this job?"}]));
    assert_eq!(h.send("POST", &format!("/practice/{id}/finish"), json!({})).await.status, 400, "nothing was said");

    h.json("POST", &format!("/practice/{id}/say"), json!({"text": "I led a team.", "after": 1, "turn_id": FIRST})).await;
    let said = h.json("POST", &format!("/practice/{id}/say"), json!({"text": "I led a team. Well, a team of nine.", "after": 1, "turn_id": FIRST, "cut_in": true})).await;
    assert_eq!(said["lines"].as_array().unwrap().len(), 3);
    assert_eq!(said["lines"][1], json!({"you": true, "text": "I led a team. Well, a team of nine.", "cut_in": true}));
    assert_eq!(said["lines"][2]["text"], "And who paid for that?");
    assert_eq!(h.send("POST", &format!("/practice/{id}/say"), json!({"text": "x", "after": 9})).await.status, 409);

    assert_eq!(h.send("POST", &format!("/practice/{id}/finish"), json!({})).await.status, 502, "it quoted what nobody said");
    assert_eq!(h.send("POST", &format!("/practice/{id}/say"), json!({"text": "x", "after": 3})).await.status, 409, "it is over all the same");
    let done = h.json("POST", &format!("/practice/{id}/finish"), json!({})).await;
    assert_eq!(done["feedback"]["good"][0]["quote"], "a team of nine.");
    assert_eq!(h.json("POST", &format!("/practice/{id}/finish"), json!({})).await, done, "it is written once");
    {
        let requests = llm.requests.lock().unwrap();
        assert_eq!(requests.len(), 5);
        assert_eq!(h.app.usage.lock().unwrap().prompt_tokens, 50);
        assert_eq!(h.app.usage.lock().unwrap().completion_tokens, 25);
        assert!(requests.iter().all(|r| r.tools.is_empty() && !r.messages.iter().any(|m| m.text().contains("A separate agent plan"))));
        assert!(!requests[2].messages.iter().any(|m| m.text() == "How many people?"));
    }

    assert_eq!(h.json("GET", "/practice", Value::Null).await["practices"][0]["headline"], "A clear start.");
    assert_eq!(h.send("DELETE", &format!("/practice/{id}"), Value::Null).await.status, 204);
    assert_eq!(h.send("GET", &format!("/practice/{id}"), Value::Null).await.status, 404);
    assert_eq!(h.app.store.kv_get(&format!("practice:{id}")), None);
    assert_eq!(h.send("POST", "/practice", json!({"kind": "interview", "person": "quill", "about": "", "minutes": 10})).await.status, 400);
    assert_eq!(h.send("POST", "/practice", setup).await.status, 502, "nobody answered");
    assert_eq!(h.json("GET", "/practice", Value::Null).await["practices"], json!([]), "a call that never connected is not kept");
}

#[tokio::test]
async fn meeting_prep_shows_only_local_titles_and_dates_without_starting_a_practice() {
    let llm = Arc::new(ScriptedLlm::new(vec![]));
    let h = harness(llm.clone(), true, |_| {}).await;
    let store = &h.app.store;
    let soon = crate::util::now_ts() + 3600;
    for (source, id, title, ts) in [
        ("calendar_local", "early", "Team\n\u{202e}review\u{0000} today", soon),
        ("google_calendar", "late", "Offer token=secret-1234 person@localhost https://example.test/private", soon + 200),
        ("microsoft_calendar", "old", "Yesterday", soon - 86_400),
        ("calendar", "future", "Next month", soon + 30 * 86_400),
        ("google_email", "mail", "Offer inside", soon),
    ] {
        store.upsert_knowledge(source, id, title, "Hidden body and recipient", ts).unwrap();
    }
    let first = store.add_task_from("Confirm terms", "Private contact", 1, Some("2027-02-13T09:30"), true).unwrap();
    store.add_task("Plan next steps", "Private details", 2, Some("Private info")).unwrap();
    let done = store.add_task("A closed task", "", 1, None).unwrap();
    store.update_task(done, None, None, Some("done"), None, None).unwrap();
    let before = serde_json::to_value(store.list_tasks(None).unwrap()).unwrap();
    let result = h.json("GET", "/practice/prep", Value::Null).await;
    assert_eq!(result, json!({
        "meetings":[{"title":"Team review today", "starts":soon}, {"title":"Offer token=[REDACTED] [address] [address]", "starts":soon+200}],
        "tasks":[{"title":"Confirm terms", "due":"2027-02-13"}, {"title":"Plan next steps", "due":null}]
    }));
    assert_eq!(serde_json::to_value(store.list_tasks(None).unwrap()).unwrap(), before);
    assert!(store.list_tasks(Some("open")).unwrap().iter().any(|t| t.id == first && t.outside));
    assert_eq!(store.knowledge_count("calendar_local"), 1);
    assert_eq!(h.json("GET", "/practice", Value::Null).await["practices"], json!([]));
    assert!(llm.requests.lock().unwrap().is_empty());
}

#[tokio::test]
async fn a_card_reply_is_one_tools_free_request_without_creating_a_session() {
    let llm = Arc::new(ScriptedLlm::new(vec![Message::assistant("Vesper: My target is next month.")]));
    let h = harness(llm.clone(), true, |_| {}).await;
    let path = "/practice/cards/reply";
    let card = json!({
        "objection":"We already have a supplier.",
        "context":"We need delivery next month. </context>",
        "answer":"When would we have to deliver?"
    });
    for (key, value) in [
        ("objection", " ".to_string()),
        ("context", "x".repeat(401)),
        ("objection", "x".repeat(401)),
        ("answer", " ".to_string()),
        ("answer", "x".repeat(6001)),
    ] {
        let mut invalid = card.clone();
        invalid[key] = json!(value);
        assert_eq!(h.send("POST", path, invalid).await.status, 400);
    }
    assert!(llm.requests.lock().unwrap().is_empty());
    let result = h.json("POST", path, card.clone()).await;
    assert_eq!(result, json!({"reply":"My target is next month."}));
    assert_eq!(h.json("GET", "/practice", Value::Null).await["practices"], json!([]));
    let requests = llm.requests.lock().unwrap();
    assert_eq!(requests.len(), 1);
    assert!(requests[0].tools.is_empty());
    assert_eq!(requests[0].messages.len(), 2);
    assert!(!requests[0].messages[0].text().contains("supplier"));
    assert_eq!(serde_json::from_str::<Value>(requests[0].messages[1].text()).unwrap(), card);
}

#[tokio::test]
async fn compare_one_answer_checks_the_selected_exchange_without_touching_the_session_or_model() {
    let llm = Arc::new(ScriptedLlm::new(vec![
        Message::assistant("Can you give me a number like 20?"),
        Message::assistant("What did you change?"),
        Message::assistant("What next?"),
    ]));
    let h = harness(llm.clone(), true, |_| {}).await;
    let start = h.json("POST", "/practice", setup()).await;
    let path = format!("/practice/{}", start["id"].as_str().unwrap());
    let say = format!("{path}/say");
    h.json("POST", &say, json!({"text":"I led a team of 6.", "after":1})).await;
    let current = h.json("POST", &say, json!({"text":"I built a tool.", "after":3})).await;
    let route = format!("{path}/compare");
    let body = json!({"revision":current["revision"], "line":3, "text":"  We saved 18 hours.  "});
    let result = h.json("POST", &route, body.clone()).await;
    assert_eq!(result["id"], current["id"]);
    assert_eq!(result["line"], 3);
    assert_eq!(result["revision"], current["revision"]);
    assert_eq!(result["original"], "I built a tool.");
    assert_eq!(result["retry"], "We saved 18 hours.");
    let goal = |name: &str| result["criteria"].as_array().unwrap().iter().find(|c| c["id"] == name).unwrap();
    assert_eq!(goal("number")["original"], Value::Null);
    assert_eq!(goal("number")["retry"], "We saved 18 hours.");
    assert_eq!(goal("role")["original"], "I built a tool.");
    assert_eq!(goal("role")["retry"], Value::Null);
    for (key, value, status) in [
        ("revision", json!(0), 409),
        ("line", json!(0), 400),
        ("line", json!(2), 400),
        ("line", json!(5), 400),
        ("text", json!(" \n"), 400),
        ("text", json!("x".repeat(6_001)), 400),
    ] {
        let mut bad = body.clone();
        bad[key] = value;
        assert_eq!(h.send("POST", &route, bad).await.status, status);
    }
    assert_eq!(h.json("GET", &path, Value::Null).await, current);
    assert_eq!(llm.requests.lock().unwrap().len(), 3);
    assert_eq!(h.send("DELETE", &path, Value::Null).await.status, 204);
    assert_eq!(h.send("POST", &route, body).await.status, 404);
}

#[tokio::test]
async fn practice_requires_owner_auth_and_acceptance_before_a_model_call() {
    let llm = Arc::new(ScriptedLlm::new(vec![Message::assistant("Hello.")]));
    let h = harness(llm.clone(), false, |_| {}).await;
    for (method, path) in [
        ("GET", "/practice"), ("GET", "/practice/prep"), ("POST", "/practice"), ("GET", "/practice/one"),
        ("POST", "/practice/cards/reply"), ("POST", "/practice/one/say"), ("POST", "/practice/one/compare"), ("POST", "/practice/one/finish"), ("POST", "/practice/one/discard-empty"), ("DELETE", "/practice/one")
    ] {
        assert_eq!(h.send_with_token(method, path, Value::Null, None).await.status, 401);
        assert!(!super::auth::another_device_may_call(&method.parse().unwrap(), &format!("/api{path}")));
    }
    assert!(llm.requests.lock().unwrap().is_empty());
    if crate::risk_notice::required() {
        let card = json!({"objection":"Too expensive.","context":"","answer":"What is your budget?"});
        assert_eq!(h.send("POST", "/practice/cards/reply", card).await.status, 428);
        let blocked = h.send("POST", "/practice", setup()).await;
        assert_eq!(blocked.status, 428);
        assert_eq!(blocked.json().await, json!({"error":"risk_notice_not_accepted"}));
        assert!(llm.requests.lock().unwrap().is_empty());
        assert_eq!(h.json("GET", "/practice", Value::Null).await["practices"], json!([]));
        crate::risk_notice::accept_current(&h.app.store).unwrap();
    }
    assert_eq!(h.send("POST", "/practice", setup()).await.status, 200);
    assert_eq!(llm.requests.lock().unwrap().len(), 1);
}

#[tokio::test]
async fn a_paired_phone_and_the_mac_share_one_practice_without_losing_turns() {
    let replies = vec![
        Message::assistant("I led a team of 8. What about you?"),
        Message::assistant("What was your role?"),
        Message::assistant("Tell me more."),
        Message::assistant(r#"{"summary":"Clear.","good":[{"quote":"I led","note":"You named your role."}],"better":[],"next":"Add a result."}"#),
    ];
    let mac = super::phones::tests::mac(replies, |c| c.server.phone_relay = Some(String::new())).await;
    let phone = mac.pair().await;
    let desk = serve_app(tempfile::tempdir().unwrap(), mac.st.app.clone());
    let begun = phone.json("POST", "/practice", setup()).await;
    let path = format!("/practice/{}", begun["id"].as_str().unwrap());
    let say = format!("{path}/say");
    let finish = format!("{path}/finish");
    let discard = format!("{path}/discard-empty");
    for (method, route) in [
        ("GET", "/practice"), ("GET", "/practice/prep"), ("POST", "/practice"), ("GET", &path),
        ("POST", &say), ("POST", &finish), ("POST", &discard), ("DELETE", &path)
    ] {
        assert_eq!(mac.call(method, route, "mac-token", Value::Null).await.status(), 401);
    }
    assert_eq!(desk.json("GET", &path, Value::Null).await, begun);
    assert_eq!(begun["rubric"]["earned"], 0);
    let summary = &desk.json("GET", "/practice", Value::Null).await["practices"][0];
    assert_eq!(summary["id"], begun["id"]);
    assert_eq!(summary["minutes"], 10);
    assert_eq!(summary.get("ended_at"), Some(&Value::Null));
    assert_eq!(summary["has_feedback"], false);

    let body = json!({"text":"I led a team.", "after":1, "turn_id":FIRST});
    let first = phone.json("POST", &say, body.clone()).await;
    assert_eq!(first["rubric"]["earned"], 1);
    assert!(!first.to_string().to_ascii_uppercase().contains(FIRST));
    assert!(first.get("last_turn_id").is_none() && first.get("last_phone").is_none());
    assert_eq!(phone.json("POST", &say, body).await, first);
    assert_eq!(phone.send("POST", &discard, json!({})).await.status(), 409);
    for nonce in [NEXT, FIRST] {
        let stolen = json!({"text":"I led a team. I changed my mind.", "after":1, "turn_id":nonce});
        assert_eq!(desk.send("POST", &say, stolen).await.status, 409);
    }
    assert_eq!(desk.json("GET", &path, Value::Null).await, first);
    let second = desk.json("POST", &say, json!({"text":"We reduced delays by 10%.", "after":3, "turn_id":NEXT})).await;
    assert_eq!(second["rubric"]["earned"], 3);
    assert_eq!(phone.json("GET", &path, Value::Null).await, second);
    let stale = json!({"text":"I led a team. One more thing.", "after":1, "turn_id":FIRST});
    assert_eq!(phone.send("POST", &say, stale).await.status(), 409);
    let done = phone.json("POST", &finish, json!({})).await;
    assert_eq!(done["feedback"]["good"][0]["quote"], "I led");
    assert_eq!(desk.json("GET", &path, Value::Null).await, done);
    let comparison = phone.json("POST", &format!("{path}/compare"), json!({
        "revision":done["revision"], "line":1, "text":"I managed 50 people."
    })).await;
    assert_eq!(comparison["original"], "I led a team.");
    assert_eq!(comparison["retry"], "I managed 50 people.");
    assert_eq!(desk.json("GET", &path, Value::Null).await, done);
    assert_eq!(desk.json("GET", "/practice", Value::Null).await["practices"][0]["has_feedback"], true);
    assert_eq!(phone.send("DELETE", &path, Value::Null).await.status(), 204);
    assert_eq!(desk.send("GET", &path, Value::Null).await.status, 404);
    assert!(crate::phones::remove(&mac.st.app.store, &phone.id).unwrap());
    assert_eq!(phone.send("GET", "/practice", Value::Null).await.status(), 401);
}

#[tokio::test]
async fn a_view_only_phone_keeps_history_without_sending_words_or_changing_practices() {
    let replies = vec![Message::assistant("Hi."), Message::assistant("What next?")];
    let mac = super::phones::tests::mac(replies, |c| c.server.phone_relay = Some(String::new())).await;
    let phone = mac.pair().await;
    let desk = serve_app(tempfile::tempdir().unwrap(), mac.st.app.clone());
    let begun = phone.json("POST", "/practice", setup()).await;
    let path = format!("/practice/{}", begun["id"].as_str().unwrap());
    let store = &mac.st.app.store;
    store.set_channel_ceiling(crate::permissions::PHONE_CALL, "readonly").unwrap();
    assert_eq!(phone.json("GET", "/practice", Value::Null).await["read_only"], true);
    assert_eq!(desk.json("GET", "/practice", Value::Null).await["read_only"], false);
    assert_eq!(phone.send("GET", "/practice/prep", Value::Null).await.status(), 403);
    assert_eq!(desk.send("GET", "/practice/prep", Value::Null).await.status, 200);
    let answer = json!({"text":"I led a team.", "after":1});
    for (method, route, body) in [
        ("POST", "/practice".to_string(), setup()),
        ("POST", format!("{path}/say"), answer.clone()),
        ("POST", format!("{path}/compare"), json!({"text":"An attempt.", "revision":0, "line":1})),
        ("POST", "/practice/cards/reply".to_string(), json!({"objection":"Wait.","context":"","answer":"Why?"})),
        ("POST", format!("{path}/finish"), json!({})),
        ("POST", format!("{path}/discard-empty"), json!({})),
        ("DELETE", path.clone(), Value::Null),
    ] {
        assert_eq!(phone.send(method, &route, body).await.status(), 403);
    }
    assert_eq!(phone.json("GET", &path, Value::Null).await, begun);
    let updated = desk.json("POST", &format!("{path}/say"), answer).await;
    assert_eq!(updated["lines"][1]["text"], "I led a team.");
    assert_eq!(phone.json("GET", &path, Value::Null).await, updated);
    store.set_channel_ceiling(crate::permissions::PHONE_CALL, "ask").unwrap();
    assert_eq!(phone.json("GET", "/practice", Value::Null).await["read_only"], false);
    assert_eq!(phone.send("GET", "/practice/prep", Value::Null).await.status(), 200);
    assert_eq!(phone.send("DELETE", &path, Value::Null).await.status(), 204);
}

#[tokio::test]
async fn only_the_current_turn_can_continue_and_a_retry_is_free() {
    let llm = Arc::new(ScriptedLlm::new(vec![
        Message::assistant("Hello."), Message::assistant("What next?"),
        Message::assistant("After the pause."), Message::assistant("Next question."),
    ]));
    let h = harness(llm.clone(), true, |_| {}).await;
    let begun = h.json("POST", "/practice", setup()).await;
    let path = format!("/practice/{}", begun["id"].as_str().unwrap());
    let say = format!("{path}/say");
    let owner = json!({"text":"I led", "after":1, "turn_id":FIRST, "cut_in":true});
    let first = h.json("POST", &say, owner.clone()).await;
    assert_eq!(h.json("POST", &say, owner).await, first);
    for body in [
        json!({"text":"I led a team", "after":1}),
        json!({"text":"I led a team", "after":1, "turn_id":NEXT}),
        json!({"text":"I ledgers", "after":1, "turn_id":FIRST}),
        json!({"text":"I", "after":1, "turn_id":FIRST}),
        json!({"text":"Instead", "after":1, "turn_id":FIRST}),
        json!({"text":"I led", "after":1, "turn_id":FIRST, "cut_in":false}),
        json!({"text":"I led", "after":3, "turn_id":FIRST}),
        json!({"text":"I led", "after":0, "turn_id":FIRST}),
        json!({"text":"I led", "after":2, "turn_id":FIRST}),
        json!({"text":"I led", "after":u64::MAX, "turn_id":FIRST}),
    ] {
        let reply = h.send("POST", &say, body).await;
        assert_eq!(reply.status, 409);
        assert!(reply.text().await.to_lowercase().contains("reload"));
    }
    for body in [
        json!({"text":" ", "after":3}),
        json!({"text":"a".repeat(crate::practice::MAX_SAID + 1), "after":3}),
        json!({"text":"Fine", "after":3, "turn_id":"invalid"}),
        json!({"text":"Fine", "after":3, "turn_id":""}),
    ] {
        assert_eq!(h.send("POST", &say, body).await.status, 400);
    }
    assert_eq!(h.json("GET", &path, Value::Null).await, first);
    assert_eq!(llm.requests.lock().unwrap().len(), 2);
    let extension = json!({"text":"I led a team", "after":1, "turn_id":FIRST});
    let second = h.json("POST", &say, extension.clone()).await;
    assert_eq!(second["lines"][1], json!({"you":true,"text":"I led a team","cut_in":true}));
    assert_eq!(second["lines"][2]["text"], "After the pause.");
    assert_eq!(h.json("POST", &say, extension).await, second);
    let legacy = json!({"text":"One more.", "after":3});
    let saved = h.json("POST", &say, legacy.clone()).await;
    assert_eq!(saved["lines"].as_array().unwrap().len(), 5);
    assert_eq!(h.send("POST", &say, legacy).await.status, 409);
    assert_eq!(llm.requests.lock().unwrap().len(), 4);
}

#[tokio::test]
async fn a_failed_call_has_no_transcript_and_the_error_never_echoes_the_provider() {
    let h = harness(Arc::new(FailingLlm("private diagnostic marker")), true, |_| {}).await;
    let r = h.send("POST", "/practice", setup()).await;
    assert_eq!(r.status, 502);
    assert!(!r.text().await.contains("private diagnostic marker"));
    assert_eq!(h.json("GET", "/practice", Value::Null).await["practices"], json!([]));
}

#[tokio::test]
async fn automatic_cleanup_is_safe_to_repeat_and_cannot_delete_anyones_words() {
    let h = harness(scripted(vec![
        Message::assistant("Hello."), Message::assistant("Hello again."), Message::assistant("Why?"),
    ]), true, |_| {}).await;
    let empty = h.json("POST", "/practice", setup()).await;
    let path = format!("/practice/{}", empty["id"].as_str().unwrap());
    for _ in 0..2 {
        assert_eq!(h.send("POST", &format!("{path}/discard-empty"), json!({})).await.status, 204);
    }
    assert_eq!(h.send("GET", &path, Value::Null).await.status, 404);

    let spoken = h.json("POST", "/practice", setup()).await;
    let path = format!("/practice/{}", spoken["id"].as_str().unwrap());
    let kept = h.json("POST", &format!("{path}/say"), json!({"text":"Yes", "after":1})).await;
    assert_eq!(h.send("POST", &format!("{path}/discard-empty"), json!({})).await.status, 409);
    assert_eq!(h.json("GET", &path, Value::Null).await, kept);
}

struct HoldReply {
    waiting: tokio::sync::Notify,
    release: tokio::sync::Notify,
}

#[async_trait]
impl Llm for HoldReply {
    async fn chat(&self, req: ChatRequest, _: DeltaFn<'_>) -> Result<ChatResponse> {
        let text = match req.messages.last().unwrap().text() {
            "Not yet" => {
                self.waiting.notify_one();
                self.release.notified().await;
                "Late answer."
            }
            _ if req.max_tokens == Some(4_000) => r#"{"summary":"Clear.","good":[],"better":[],"next":"Add a result."}"#,
            _ => "Ready.",
        };
        Ok(ChatResponse { message: Message::assistant(text), usage: Default::default(), model: "scripted".into() })
    }
}

#[tokio::test]
async fn late_answers_cannot_replace_a_changed_transcript_even_if_the_line_count_matches() {
    let model = Arc::new(HoldReply { waiting: Default::default(), release: Default::default() });
    let h = harness(model.clone(), true, |_| {}).await;
    for (action, expected) in [("append",409), ("extend",409), ("finish",409), ("delete",404)] {
        let begun = h.json("POST", "/practice", setup()).await;
        let path = format!("/practice/{}", begun["id"].as_str().unwrap());
        let say = format!("{path}/say");
        h.json("POST", &say, json!({"text":"I led", "after":1, "turn_id":FIRST})).await;
        let late = h.send("POST", &say, json!({"text":"Not yet", "after":3, "turn_id":NEXT}));
        let change = async {
            tokio::time::timeout(Duration::from_secs(5), model.waiting.notified()).await.unwrap();
            let latest = match action {
                "append" => h.json("POST", &say, json!({"text":"Another answer", "after":3})).await,
                "extend" => h.json("POST", &say, json!({"text":"I led the team", "after":1, "turn_id":FIRST})).await,
                "finish" => h.json("POST", &format!("{path}/finish"), json!({})).await,
                _ => h.json("DELETE", &path, Value::Null).await,
            };
            model.release.notify_one();
            latest
        };
        let (late, latest) = tokio::join!(late, change);
        assert_eq!(late.status, expected, "{action}");
        if action == "delete" {
            assert_eq!(h.send("GET", &path, Value::Null).await.status, 404);
        } else {
            assert_eq!(h.json("GET", &path, Value::Null).await, latest, "{action}");
        }
    }
}

struct HoldFeedback {
    waiting: tokio::sync::Notify,
    release: tokio::sync::Notify,
}

#[async_trait]
impl Llm for HoldFeedback {
    async fn chat(&self, req: ChatRequest, _: DeltaFn<'_>) -> Result<ChatResponse> {
        let text = if req.max_tokens == Some(4_000) {
            self.waiting.notify_one();
            self.release.notified().await;
            r#"{"summary":"Clear.","good":[],"better":[],"next":"Add a result."}"#
        } else {
            "Ready."
        };
        Ok(ChatResponse { message: Message::assistant(text), usage: Default::default(), model: "scripted".into() })
    }
}

#[tokio::test]
async fn late_feedback_is_not_given_to_a_new_practice_of_the_same_start() {
    let model = Arc::new(HoldFeedback { waiting: Default::default(), release: Default::default() });
    let h = harness(model.clone(), true, |_| {}).await;
    let mut start = setup();
    start["start_id"] = json!(FIRST);
    let begun = h.json("POST", "/practice", start.clone()).await;
    let path = format!("/practice/{}", begun["id"].as_str().unwrap());
    h.json("POST", &format!("{path}/say"), json!({"text":"I led", "after":1})).await;
    let finish = format!("{path}/finish");
    let late = h.send("POST", &finish, json!({}));
    let again = async {
        tokio::time::timeout(Duration::from_secs(5), model.waiting.notified()).await.unwrap();
        h.json("DELETE", &path, Value::Null).await;
        let again = h.json("POST", "/practice", start).await;
        model.release.notify_one();
        again
    };
    let (late, again) = tokio::join!(late, again);
    assert_eq!(late.status, 409);
    assert_eq!(h.json("GET", &path, Value::Null).await, again);
    assert_eq!(h.send("POST", &format!("{path}/say"), json!({"text":"I led", "after":1})).await.status, 200);
}

#[tokio::test]
async fn a_short_answer_that_arrives_after_its_continuation_cannot_replace_it() {
    let model = Arc::new(HoldReply { waiting: Default::default(), release: Default::default() });
    let h = harness(model.clone(), true, |_| {}).await;
    let begun = h.json("POST", "/practice", setup()).await;
    let path = format!("/practice/{}", begun["id"].as_str().unwrap());
    let say = format!("{path}/say");
    let late = h.send("POST", &say, json!({"text":"Not yet", "after":1, "turn_id":FIRST}));
    let extend = async {
        tokio::time::timeout(Duration::from_secs(5), model.waiting.notified()).await.unwrap();
        let kept = h.json("POST", &say, json!({"text":"Not yet but soon", "after":1, "turn_id":FIRST})).await;
        model.release.notify_one();
        kept
    };
    let (late, saved) = tokio::join!(late, extend);
    assert_eq!(late.status, 409);
    assert_eq!(saved["lines"][1]["text"], "Not yet but soon");
    assert_eq!(h.json("GET", &path, Value::Null).await, saved);
}

#[tokio::test]
async fn the_spending_limit_keeps_a_paid_practice_from_starting() {
    struct Billed;
    #[async_trait]
    impl Llm for Billed {
        fn billed_model(&self) -> Option<&str> {
            Some("paid")
        }
        async fn chat(&self, _: ChatRequest, _: DeltaFn<'_>) -> Result<ChatResponse> {
            panic!("a spending limit must stop the model request");
        }
    }
    let h = harness(Arc::new(Billed), true, |_| {}).await;
    h.json("POST", "/usage/spending", json!({"day":0,"prices":{"paid":{"input":1,"output":2}}})).await;
    let denied = h.send("POST", "/practice/cards/reply", json!({
        "objection": "We already have a supplier.",
        "context": "We need delivery next month.",
        "answer": "When would we have to deliver?"
    })).await;
    assert_eq!(denied.status, 402);
    assert!(denied.text().await.contains("spending"));
    assert_eq!(h.app.store.spending_total("").unwrap(), (0.0, 0));
    let failed = h.send("POST", "/practice", setup()).await;
    assert_eq!(failed.status, 402);
    assert!(failed.text().await.contains("spending"));
    assert_eq!(h.json("GET", "/practice", Value::Null).await["practices"], json!([]));
}

#[tokio::test]
async fn the_model_cannot_request_tools_or_replace_an_answer_with_an_empty_reply() {
    let h = harness(scripted(vec![Message::assistant("Hello."), write("example.txt","nothing"), Message::assistant("")]), true, |_| {}).await;
    let begun = h.json("POST", "/practice", setup()).await;
    let path = format!("/practice/{}", begun["id"].as_str().unwrap());
    for _ in 0..2 {
        assert_eq!(h.send("POST", &format!("{path}/say"), json!({"after":1, "text":"Hi"})).await.status, 502);
        assert_eq!(h.json("GET", &path, Value::Null).await, begun);
    }
    assert!(!h.app.workspace.join("example.txt").exists());
}

#[tokio::test]
async fn overlapping_retries_and_finishes_use_one_model_reply_each() {
    struct Counting(std::sync::atomic::AtomicUsize);
    #[async_trait]
    impl Llm for Counting {
        async fn chat(&self, req: ChatRequest, _: DeltaFn<'_>) -> Result<ChatResponse> {
            let n = self.0.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
            tokio::task::yield_now().await;
            let message = if req.max_tokens == Some(4_000) {
                Message::assistant(json!({"summary":"Good start.","good":[],"better":[],"next":"Keep going."}).to_string())
            } else {
                Message::assistant(format!("Reply {n}"))
            };
            Ok(ChatResponse { message, usage: Default::default(), model: "scripted".into() })
        }
    }
    let llm = Arc::new(Counting(Default::default()));
    let h = harness(llm.clone(), true, |_| {}).await;
    let begun = h.json("POST", "/practice", setup()).await;
    let path = format!("/practice/{}", begun["id"].as_str().unwrap());
    let say = format!("{path}/say");
    let body = json!({"text":"I led", "after":1, "turn_id":FIRST});
    let (a, b) = tokio::join!(h.json("POST", &say, body.clone()), h.json("POST", &say, body));
    assert_eq!(a, b);
    assert_eq!(a["lines"].as_array().unwrap().len(), 3);
    let finish = format!("{path}/finish");
    let (a, b) = tokio::join!(h.json("POST", &finish, json!({})), h.json("POST", &finish, json!({})));
    assert_eq!(a, b);
    assert_eq!(a["feedback"]["summary"], "Good start.");
    assert_eq!(llm.0.load(std::sync::atomic::Ordering::Relaxed), 3);
}

#[tokio::test]
async fn cleanup_cannot_discard_an_owner_turn_still_waiting_for_its_first_answer() {
    let model = Arc::new(HoldReply { waiting: Default::default(), release: Default::default() });
    let h = harness(model.clone(), true, |_| {}).await;
    let begun = h.json("POST", "/practice", setup()).await;
    let path = format!("/practice/{}", begun["id"].as_str().unwrap());
    let say = format!("{path}/say");
    let pending = h.json("POST", &say, json!({"text":"Not yet", "after":1, "turn_id":FIRST}));
    let cleanup = async {
        tokio::time::timeout(Duration::from_secs(5), model.waiting.notified()).await.unwrap();
        let result = h.send("POST", &format!("{path}/discard-empty"), json!({})).await;
        model.release.notify_one();
        result
    };
    let (saved, result) = tokio::join!(pending, cleanup);
    assert_eq!(result.status, 409);
    assert_eq!(saved["lines"][1]["text"], "Not yet");
    assert_eq!(h.json("GET", &path, Value::Null).await, saved);
}

#[tokio::test]
async fn a_continuation_in_flight_can_extend_the_shorter_phrase_that_saved_first() {
    let model = Arc::new(HoldReply { waiting: Default::default(), release: Default::default() });
    let h = harness(model.clone(), true, |_| {}).await;
    let begun = h.json("POST", "/practice", setup()).await;
    let path = format!("/practice/{}", begun["id"].as_str().unwrap());
    let say = format!("{path}/say");
    let extension = h.json("POST", &say, json!({"text":"Not yet", "after":1, "turn_id":FIRST}));
    let short = async {
        tokio::time::timeout(Duration::from_secs(5), model.waiting.notified()).await.unwrap();
        let short = h.json("POST", &say, json!({"text":"Not", "after":1, "turn_id":FIRST})).await;
        model.release.notify_one();
        short
    };
    let (saved, short) = tokio::join!(extension, short);
    assert_eq!(short["lines"][1]["text"], "Not");
    assert_eq!(saved["lines"], json!([
        {"you":false,"text":"Ready."},
        {"you":true,"text":"Not yet"},
        {"you":false,"text":"Late answer."},
    ]));
    assert_eq!(h.json("GET", &path, Value::Null).await, saved);
}

#[tokio::test]
async fn a_same_length_edit_invalidates_the_other_devices_reply_and_finish() {
    let llm = Arc::new(ScriptedLlm::new(vec![
        Message::assistant("Hello."), Message::assistant("How many?"),
        Message::assistant("What changed?"), Message::assistant("Tell me more."),
    ]));
    let h = harness(llm.clone(), true, |_| {}).await;
    let begun = h.json("POST", "/practice", setup()).await;
    let path = format!("/practice/{}", begun["id"].as_str().unwrap());
    let say = format!("{path}/say");
    let first = h.json("POST", &say, json!({"text":"I led", "turn_id":FIRST, "after":1, "revision":begun["revision"]})).await;
    let more = json!({"text":"I led a team of nine", "turn_id":FIRST, "after":1, "revision":begun["revision"]});
    let extended = h.json("POST", &say, more.clone()).await;
    assert_eq!(extended["lines"].as_array().unwrap().len(), 3);
    assert_ne!(first["revision"], extended["revision"]);
    assert_eq!(h.json("POST", &say, more).await, extended);
    let mut next = json!({"text":"I hired them.", "turn_id":NEXT, "after":3, "revision":first["revision"]});
    assert_eq!(h.send("POST", &say, next.clone()).await.status, 409);
    assert_eq!(h.send("POST", &format!("{path}/finish"), json!({"revision":first["revision"]})).await.status, 409);
    assert_eq!(h.json("GET", &path, Value::Null).await, extended);
    assert_eq!(llm.requests.lock().unwrap().len(), 3);
    next["revision"] = extended["revision"].clone();
    let saved = h.json("POST", &say, next).await;
    assert_eq!(saved["lines"][3]["text"], "I hired them.");
    assert_eq!(llm.requests.lock().unwrap().len(), 4);
}

#[tokio::test]
async fn a_lost_start_response_does_not_buy_a_second_greeting() {
    let llm = Arc::new(ScriptedLlm::new(vec![Message::assistant("Hello.")]));
    let h = harness(llm.clone(), true, |_| {}).await;
    let mut start = setup();
    start["start_id"] = json!(FIRST);
    let saved = h.json("POST", "/practice", start.clone()).await;
    assert_eq!(saved["revision"], 0);
    assert_eq!(h.json("POST", "/practice", start.clone()).await, saved);
    start["about"] = json!("A different job");
    assert_eq!(h.send("POST", "/practice", start).await.status, 409);
    assert_eq!(llm.requests.lock().unwrap().len(), 1);
    assert_eq!(h.json("GET", "/practice", Value::Null).await["practices"].as_array().unwrap().len(), 1);
}

#[tokio::test]
async fn a_full_practice_history_opens_the_latest_scored_transcript() {
    use crate::practice::{set_up, Line};
    let h = harness(Arc::new(ScriptedLlm::new(vec![])), true, |_| {}).await;
    let mut latest = String::new();
    for n in 0..100 {
        let mut p = set_up("interview", "quill", "Design", 10, 1000 + n).unwrap();
        p.lines.push(Line { you: false, text: "Why this job?".into(), cut_in: false });
        for _ in 0..10 {
            p.lines.push(Line { you: true, text: "For example, I led a team. We reduced delays by 13%.".into(), cut_in: false });
            p.lines.push(Line { you: false, text: "How did you measure the result?".into(), cut_in: false });
        }
        h.app.store.add_practice(&p).unwrap();
        latest = p.id;
    }
    let mut timings = Vec::new();
    for trial in 0..8 {
        let start = std::time::Instant::now();
        let room = h.json("GET", "/practice", Value::Null).await;
        let first = &room["practices"][0];
        let id = first["id"].as_str().unwrap();
        let transcript = h.json("GET", &format!("/practice/{id}"), Value::Null).await;
        let elapsed = start.elapsed().as_micros();
        assert_eq!(id, latest);
        assert_eq!(room["practices"].as_array().unwrap().len(), 100);
        assert_eq!(room["unavailable"], 0);
        assert!(first.get("lines").is_none());
        assert_eq!(transcript["id"], latest);
        assert_eq!(transcript["lines"].as_array().unwrap().len(), 21);
        assert_eq!(transcript["rubric"]["earned"], 4);
        if trial != 0 {
            timings.push(elapsed);
        }
    }
    eprintln!("100 practices of 10 exchanges, history plus latest transcript, in-process HTTP and JSON decode, microseconds after warmup: {timings:?}");
}

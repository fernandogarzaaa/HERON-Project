use super::*;
use serde_json::json;

#[tokio::test]
async fn unpriced_calls_qualify_only_applicable_dollar_caps() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    h.json("POST", "/spend/caps", json!({
        "global": {"tokens": 50}, "bots": {"scout": {"usd": 1.0}, "other": {"usd": 1.0}}
    })).await;
    crate::spending::as_bot("scout".into(), async {
        crate::spend_guardrails::note_call(&h.app.store, "http:provider.example", "missing-rate", 40, 10, "ok");
    }).await;
    let r = h.json("GET", "/spend", Value::Null).await;
    assert_eq!(r["report"]["utc"]["usd"], 0.0);
    assert_eq!(r["report"]["utc"]["unpriced_calls"], 1);
    assert_eq!(r["report"]["usd_cap_incomplete"], true);
    for (bot, incomplete) in [("scout", true), ("other", false)] {
        let result = h.json("POST", "/spend/evaluate", json!({"bot_id": bot})).await;
        assert_eq!(result["usd_cap_incomplete"], incomplete);
        assert_eq!(result["state"], "SoftCapReached");
        assert_eq!(result["allows_owner_call"], true);
    }
}

#[tokio::test]
async fn usage_distinguishes_unpriced_calls_from_zero_cost_by_bot() {
    let h = harness(scripted(vec![]), true, |cfg| cfg.llm.base_url = "https://provider.example/v1".into()).await;
    let day = crate::usage::day_key(chrono::Local::now().date_naive());
    h.app.store.record_spending(&day, "unknown", None).unwrap();
    h.app.store.record_spending(&day, "free", Some(0)).unwrap();
    let unknown = h.json("GET", "/usage", Value::Null).await;
    assert_eq!(unknown["spending"]["today"], 0.0);
    assert_eq!(unknown["spending"]["today_unpriced_calls"], 1);
    h.app.store.record_spending(&day, "paid", Some(2_000_000)).unwrap();
    let mixed = h.json("GET", "/usage", Value::Null).await;
    let totals = &mixed["spending"];
    assert_eq!(totals["today"], 2.0);
    assert_eq!(totals["month"], 2.0);
    assert_eq!(totals["unpriced_calls"], 1);
    let bots = totals["bots"].as_array().unwrap();
    for (id, count) in [("unknown", 1), ("free", 0), ("paid", 0)] {
        assert_eq!(bots.iter().find(|bot| bot["id"] == id).unwrap()["unpriced_calls"], count);
    }
}

#[tokio::test]
async fn spend_caps_and_failover_round_trip() {
    let h = harness(scripted(vec![]), true, |_| {}).await;

    let empty = h.json("GET", "/spend", Value::Null).await;
    assert_eq!(empty["report"]["state"], "Ok");
    assert_eq!(empty["allows_owner_call"], true);

    let saved = h
        .json(
            "POST",
            "/spend/caps",
            json!({
                "global": {"usd": 1.0, "tokens": 10000},
                "bots": {"scout": {"usd": 0.5}},
                "routines": {"digest": {"tokens": 500}},
                "warn_percent": 80.0
            }),
        )
        .await;
    assert_eq!(saved["global"]["usd"], 1.0);

    crate::spend_guardrails::record(
        &h.app.store,
        crate::spend_guardrails::UsageEvent {
            bot_id: "scout".into(),
            routine_id: Some("digest".into()),
            provider: "openai".into(),
            model: "gpt-4o-mini".into(),
            input_tokens: 400,
            output_tokens: 200,
            estimated_cost_usd: 0.9,
            status: "ok".into(),
            ts: crate::util::now_ts(),
        },
    )
    .unwrap();

    let after = h.json("GET", "/spend", Value::Null).await;
    assert_eq!(after["report"]["state"], "SoftCapReached");
    assert_eq!(after["allows_owner_call"], true);
    assert!(after["report"]["utc"]["usd"].as_f64().unwrap() >= 0.9);

    let eval = h.json("POST", "/spend/evaluate", json!({"bot_id": "scout", "routine_id": "digest"})).await;
    assert_eq!(eval["allows_owner_call"], true);

    let chain = h
        .json(
            "POST",
            "/spend/failover",
            json!({
                "enabled": true,
                "chain": [
                    {"provider": "anthropic", "model": "claude-haiku-5-5"},
                    {"provider": "ollama", "model": "llama3"}
                ],
                "max_attempts": 3,
                "cooldown_secs": 20
            }),
        )
        .await;
    assert_eq!(chain["enabled"], true);

    crate::provider_failover::record_event(
        &h.app.store,
        &crate::provider_failover::FailoverEvent {
            from_provider: "openai".into(),
            to_provider: "ollama".into(),
            reason_code: "http_429".into(),
            ts: crate::util::now_ts(),
        },
    )
    .unwrap();
    let events = h.json("GET", "/spend/failovers", Value::Null).await;
    assert_eq!(events["events"][0]["reason_code"], "http_429");
    let dumped = events.to_string();
    assert!(!dumped.contains("sk-"));
    assert!(!dumped.contains("Bearer"));

    let no_token = h.send_with_token("GET", "/spend", Value::Null, None).await;
    assert_eq!(no_token.status, 401);
}

#[tokio::test]
async fn save_run_as_skill_and_export_round_trip() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let sid = h.app.store.create_session("Plan the week", "user").unwrap();
    crate::runs::begin(&h.app.store, "turn:skill").unwrap();
    crate::runs::identify(&h.app.store, "turn:skill", &sid).unwrap();
    crate::runs::note(&h.app.store, "turn:skill", &sid, "write_file", "notes.md").unwrap();
    crate::runs::finish(&h.app.store, "turn:skill", "done").unwrap();

    let card = h.json("POST", "/skill-cards/from-run", json!({"run_id": "turn:skill"})).await;
    assert_eq!(card["editable"], true);
    assert_eq!(card["source_run_id"], "turn:skill");
    let id = card["id"].as_str().unwrap().to_string();

    let listed = h.json("GET", "/skill-cards", Value::Null).await;
    assert!(listed["cards"].as_array().unwrap().iter().any(|c| c["id"] == id));

    let got = h.json("GET", &format!("/skill-cards/{id}"), Value::Null).await;
    assert_eq!(got["slug"], card["slug"]);

    // Deleting the skill takes its card along, and saving the run again brings both back.
    assert_eq!(h.send("DELETE", &format!("/skills/{id}"), Value::Null).await.status, 200);
    assert_eq!(h.json("GET", "/skill-cards", Value::Null).await["cards"], json!([]));
    assert_eq!(h.json("POST", "/skill-cards/from-run", json!({"run_id": "turn:skill"})).await["id"], card["id"]);

    let mut edited = got.clone();
    edited["steps"] = json!("1. Open the calendar\n2. Keep the Monday review as written.\n3. sk-abcdefghijklmnopqrstuvwxyz1234 and owner@example.com at /Users/fernando/notes.md");
    edited["prompt_body"] = json!("Follow the Monday review.");
    let updated = h.json("POST", &format!("/skill-cards/{id}"), edited).await;
    assert_eq!(updated["id"], id);

    let pack = h.json("GET", &format!("/skill-cards/{id}/export"), Value::Null).await;
    assert_eq!(pack["manifest"]["version"], 1);
    assert_eq!(pack["manifest"]["sha256"].as_str().unwrap().len(), 64);
    let dumped = pack.to_string();
    assert!(!dumped.contains("sk-abcdefghijklmnopqrstuvwxyz1234"));
    assert!(!dumped.contains("owner@example.com"));
    assert!(!dumped.contains("/Users/fernando/notes.md"));
    assert!(dumped.contains("Monday review"));
    assert!(pack["redaction"]["total"].as_u64().unwrap() > 0);
    let report = pack["redaction"].to_string();
    assert!(!report.contains("sk-"));
    assert!(!report.contains("owner@example.com"));

    crate::runs::begin(&h.app.store, "turn:fail").unwrap();
    crate::runs::identify(&h.app.store, "turn:fail", &sid).unwrap();
    crate::runs::finish(&h.app.store, "turn:fail", "error").unwrap();
    let failed = h.send("POST", "/skill-cards/from-run", json!({"run_id": "turn:fail"})).await;
    assert_eq!(failed.status, 400);

    let tainted_sid = h.app.store.create_session("From the web", "user").unwrap();
    crate::runs::begin(&h.app.store, "turn:taint").unwrap();
    crate::runs::identify(&h.app.store, "turn:taint", &tainted_sid).unwrap();
    crate::runs::finish(&h.app.store, "turn:taint", "done").unwrap();
    h.app.store.kv_set(&format!("tainted:{tainted_sid}"), "1").unwrap();
    let tainted = h.send("POST", "/skill-cards/from-run", json!({"run_id": "turn:taint"})).await;
    assert_eq!(tainted.status, 400);

    let forged = h
        .send(
            "POST",
            "/skill-cards/from-run",
            json!({"run": {"id": "turn:fail", "title": "Plan the week", "status": "done", "origin": "user", "session_id": sid}}),
        )
        .await;
    assert_eq!(forged.status, 400);

    let before = crate::skill_export::list_cards(&h.app.store).unwrap().len();
    let mismatch = h
        .send(
            "POST",
            "/skill-cards/from-run",
            json!({"run_id": "turn:skill", "run": {"id": "turn:other", "title": "Plan the week", "status": "done", "origin": "user", "session_id": sid}}),
        )
        .await;
    assert_eq!(mismatch.status, 400);
    let body = mismatch.json().await;
    assert!(body["error"].as_str().unwrap_or("").contains("do not match"), "{body}");
    assert_eq!(crate::skill_export::list_cards(&h.app.store).unwrap().len(), before);
}

#[tokio::test]
async fn demo_routines_never_record_a_paid_event() {
    let h = harness(scripted(vec![Message::assistant("Reminder: stretch.")]), true, |_| {}).await;
    h.app.store.add_schedule("stretch", "", "remind me to stretch", 1, "").unwrap();
    assert_eq!(h.app.run_due_schedules().await, 1);
    assert_eq!(crate::spend_guardrails::report(&h.app.store).unwrap().utc.calls, 0);
    assert_eq!(h.app.store.spending_total("").unwrap(), (0.0, 0));
}

#[tokio::test]
async fn a_live_routine_run_records_spend_against_that_routine() {
    struct MeteredReminder;
    #[async_trait]
    impl Llm for MeteredReminder {
        async fn chat(&self, _: ChatRequest, _: DeltaFn<'_>) -> anyhow::Result<ChatResponse> {
            Ok(ChatResponse {
                message: Message::assistant("Reminder: stretch."),
                model: "reminder".into(),
                usage: crate::llm::Usage { prompt_tokens: 100, completion_tokens: 50, ..Default::default() },
            })
        }
        fn audit_identity(&self) -> (String, String) {
            ("anthropic:reminder.invalid".into(), String::new())
        }
        fn billed_model(&self) -> Option<&str> { Some("reminder") }
    }
    let h = harness(Arc::new(MeteredReminder), true, |cfg| cfg.llm.model = "reminder".into()).await;
    let prices = json!({"prices":{"reminder":{"input":1,"output":2}}});
    crate::spending::change(&h.app.store, serde_json::from_value(prices).unwrap()).unwrap();
    let id = h.app.store.add_schedule("stretch", "", "remind me to stretch", 1, "").unwrap();
    assert_eq!(h.app.run_due_schedules().await, 1);
    let report = crate::spend_guardrails::report(&h.app.store).unwrap();
    let routine = format!("schedule:{id}");
    let usage = report.by_routine.iter().find(|row| row.id == routine).expect("scheduled usage");
    assert_eq!((usage.calls, usage.tokens, usage.unpriced_calls, usage.usd), (1, 150, 0, 0.0002));
    assert_eq!(h.app.store.spending_total("").unwrap(), (0.0002, 0));
    let stored: i64 = h
        .app
        .store
        .with_conn(|conn| Ok(conn.query_row("SELECT COUNT(*) FROM spend_events WHERE routine_id=?", [&routine], |r| r.get(0))? ))
        .unwrap();
    assert_eq!(stored, 1, "routine_id {routine} must be charged exactly once");
}

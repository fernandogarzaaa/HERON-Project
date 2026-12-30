use super::*;
use serde_json::json;

#[tokio::test]
async fn debugger_routes_list_a_recorded_run_and_hide_secrets() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    crate::trace::begin_run(&h.app.store, "turn:dbg");
    crate::trace::identify(&h.app.store, "turn:dbg", "sess");
    crate::trace::end_run(&h.app.store, "turn:dbg", "done");

    let listed = h.json("GET", "/debug/runs", Value::Null).await;
    assert!(listed["runs"].as_array().unwrap().iter().any(|r| r["id"] == "turn:dbg"), "{listed}");

    let run = h.json("GET", "/debug/runs/turn:dbg", Value::Null).await;
    assert_eq!(run["id"], "turn:dbg");
    assert_eq!(run["status"], "done");

    let spans = h.json("GET", "/debug/runs/turn:dbg/spans", Value::Null).await;
    assert!(spans["spans"].as_array().unwrap().iter().any(|s| s["operation"] == "invoke_agent"), "{spans}");

    let snap = h.json("GET", "/debug/runs/turn:dbg/snapshot", Value::Null).await;
    assert_eq!(snap["schema"], 1);
    let replay = h.json("GET", "/debug/runs/turn:dbg/replay", Value::Null).await;
    assert_eq!(replay["replayed"], true);

    let otlp = h.json("GET", "/traces/turn:dbg/otlp", Value::Null).await;
    let dumped = otlp.to_string();
    assert!(dumped.contains("resourceSpans"), "{dumped}");
    assert!(dumped.contains("gen_ai.operation.name"), "{dumped}");

    let missing = h.send("GET", "/debug/runs/no-such", Value::Null).await;
    assert_eq!(missing.status, 404);

    let no_token = h.send_with_token("GET", "/debug/runs", Value::Null, None).await;
    assert_eq!(no_token.status, 401);

    assert!(!super::auth::another_device_may_call(&axum::http::Method::GET, "/api/debug/runs"));
}

#[tokio::test]
async fn debugger_approval_owner_requires_a_matching_run_and_session() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let store = &h.app.store;
    let session = store.create_session("Review", "user").unwrap();
    let picks = team_accounts(&h, scripted(vec![]), scripted(vec![])).await.map(|account| crate::team::Pick { agent: None, account: Some(account) });
    let other = crate::team::create(&h.app.cfg(), store, "Unrelated", &picks, None, crate::agent::Origin::User).unwrap();
    for (id, owner) in [("own", Some(&session)), ("other", Some(&other.session)), ("missing", None)] {
        crate::trace::begin_run(store, id);
        crate::trace::identify(store, id, &session);
        crate::trace::end_run(store, id, "done");
        if let Some(owner) = owner {
            crate::runs::identify(store, id, owner).unwrap();
        }
        let run = h.json("GET", &format!("/debug/runs/{id}"), Value::Null).await;
        assert_eq!(run["session_id"], session);
        assert_eq!(run["approval_session_id"].as_str(), (id == "own").then_some(session.as_str()));
    }
    store.kv_set(&format!("{}{session}", crate::team::MEMBER_KEY), &other.session).unwrap();
    let stale = h.json("GET", "/debug/runs/other", Value::Null).await;
    assert!(stale["approval_session_id"].is_null());
}

#[tokio::test]
async fn eval_routes_score_diff_and_calibrate() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let baseline = h.json("POST", "/evals/run", json!({
        "name": "base",
        "items": [{"id": "a", "expected": "yes", "output": "yes"}],
        "scorers": [{"type": "exact_match"}]
    })).await;
    let candidate = h.json("POST", "/evals/run", json!({
        "name": "cand",
        "items": [{"id": "a", "expected": "yes", "output": "no"}],
        "scorers": [{"type": "exact_match"}]
    })).await;
    let base_id = baseline["id"].as_str().unwrap();
    let cand_id = candidate["id"].as_str().unwrap();
    let diff = h.json("GET", &format!("/evals/{cand_id}/diff?baseline={base_id}"), Value::Null).await;
    assert_eq!(diff["regressions"].as_array().unwrap().len(), 1);

    let report = h.json("POST", "/evals/calibrate", json!([
        {"item_id": "1", "human": true, "judge": true},
        {"item_id": "2", "human": false, "judge": false},
        {"item_id": "3", "human": true, "judge": false}
    ])).await;
    assert_eq!(report["n"], 3);
    assert!(report["kappa"].as_f64().is_some());
    assert!(report["precision"].as_f64().is_some() || report["precision"].is_null());
    assert_eq!(report["confusion"]["fn"], 1);
}

#[tokio::test]
async fn calibration_requires_labels_and_keeps_private_values_out_of_reports() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let empty = h.send("POST", "/evals/calibrate", json!({"items": []})).await;
    assert_eq!(empty.status, 400);
    let invalid = h.send("POST", "/evals/calibrate", json!([{"item_id": "password=private-marker", "human": true}])).await;
    assert_eq!(invalid.status, 400);
    assert!(!invalid.text().await.contains("private-marker"));

    let labels = json!({"items": [{
        "item_id": "password=private-marker", "human": true, "judge": false,
        "reason": "secret=private-marker", "output": {"password":"private-marker"}
    }]});
    let report = h.json("POST", "/evals/calibrate", labels).await;
    assert!(!report.to_string().contains("private-marker"));
    assert_eq!(report["confusion"]["fn"], 1);
    assert!(report["precision"].is_null());
    assert_eq!(report["recall"], 0.0);
}

#[tokio::test]
async fn eval_records_redact_labels_and_reasons_for_inspection() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let recorded = h.json("POST", "/evals/run", json!({
        "name": "safe",
        "items": [{"id":"password=private-marker", "output":"no"}],
        "scorers": [{"type":"contains","value":"token=private-marker"}]
    })).await;
    let id = recorded["id"].as_str().unwrap();
    assert_eq!(recorded["failed"], 1);
    assert!(!recorded.to_string().contains("private-marker"));
    let displayed = h.json("GET", &format!("/evals/{id}"), Value::Null).await;
    assert_eq!(displayed, recorded);
}

#[tokio::test]
async fn comparing_runs_keeps_every_recorded_call_and_unknown_verdict() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let store = &h.app.store;
    let mut previous = serde_json::to_value(crate::trace::RunTrace::fresh("old+1")).unwrap();
    previous.as_object_mut().unwrap().remove("verification");
    previous["started_ms"] = json!(5);
    previous["ended_ms"] = json!(25);
    previous["status"] = json!("done");
    store.kv_set("trace:old+1", &previous.to_string()).unwrap();
    let mut next = previous.clone();
    next["id"] = json!("turn:next");
    next["ended_ms"] = json!(55);
    next["verification"] = json!("unverified");
    let mut call = next["steps"][0].clone();
    call["kind"] = json!("llm_response");
    call["model"] = json!("small");
    call["provider"] = json!("local");
    call["decision"] = json!("short question");
    call["input"] = json!({"model":"quick", "provider":"chosen", "body":"never include this"});
    call["seq"] = json!(1);
    next["steps"].as_array_mut().unwrap().push(call.clone());
    for (seq, latency) in [(2, 9), (3, 12)] {
        call["kind"] = json!("tool_result");
        call["input"] = json!({"provider":"never include this", "model":"never include this"});
        call["name"] = json!("read_file");
        call["latency_ms"] = json!(latency);
        call["tainted"] = json!(true);
        call["seq"] = json!(seq);
        next["steps"].as_array_mut().unwrap().push(call.clone());
    }
    store.kv_set("trace:turn:next", &next.to_string()).unwrap();
    let diff = h.json("GET", "/debug/runs/turn:next/diff?baseline=old%2B1", Value::Null).await;
    assert_eq!(diff["baseline"]["id"], "old+1");
    assert!(diff["baseline"]["verification"].is_null());
    assert_eq!(diff["baseline"]["latency_ms"], 20);
    assert_eq!(diff["candidate"]["verification"], "unverified");
    assert_eq!(diff["candidate"]["latency_ms"], 50);
    let calls = diff["candidate"]["calls"].as_array().unwrap();
    assert_eq!(calls.len(), 3);
    assert_eq!(calls[0]["requested_model"], "quick");
    assert!(calls[1]["requested_model"].is_null());
    assert_eq!(calls[0]["requested_provider"], "chosen");
    assert_eq!(calls[0]["model"], "small");
    assert_eq!(calls[0]["provider"], "local");
    assert!(calls[1]["requested_provider"].is_null());
    assert_eq!(calls[0]["decision"], "short question");
    assert_eq!(calls[1]["kind"], "tool");
    assert_eq!(calls[1]["name"], "read_file");
    assert_eq!(calls[1]["latency_ms"], 9);
    assert_eq!(calls[2]["latency_ms"], 12);
    assert_eq!(calls[2]["tainted"], true);
    assert!(!diff.to_string().contains("never include this"));
    assert_eq!(h.send("GET", "/debug/runs/turn:next/diff?baseline=turn:next", Value::Null).await.status, 400);
    assert_eq!(h.send("GET", "/debug/runs/turn:next/diff?baseline=missing", Value::Null).await.status, 404);
    assert_eq!(store.kv_get("trace:turn:next"), Some(next.to_string()));
}

#[tokio::test]
async fn paired_inspection_replays_recordings_without_running_a_new_eval() {
    let mac = crate::server::phones::tests::mac(vec![], |_| {}).await;
    let store = &mac.st.app.store;
    for id in ["turn:a", "turn:b"] {
        crate::trace::begin_run(store, id);
        crate::trace::end_run(store, id, "done");
    }
    let spec = json!({
        "name": "Scoring",
        "items": [
            {"id":"first", "expected":"one", "output":"one", "latency_ms": 7},
            {"id":"second", "expected":"two", "output":"one", "latency_ms": 13}
        ]
    });
    let spec = serde_json::from_value(spec).unwrap();
    let base = crate::eval_suite::run_spec(store, &spec).unwrap();
    let candidate = crate::eval_suite::run_spec(store, &spec).unwrap();
    let path = format!("/evals/{}/replay", candidate.id);
    assert_eq!(mac.call("GET", &path, "", Value::Null).await.status(), 401);
    let phone = mac.pair().await;
    for route in [
        "/debug/runs", "/debug/runs/turn:a", "/debug/runs/turn:a/replay",
        "/debug/runs/turn:a/snapshot", "/traces/turn:b/otlp", "/evals",
        "/debug/runs/turn:b/diff?baseline=turn:a",
        &format!("/evals/{}", candidate.id),
        &format!("/evals/{}/diff?baseline={}", candidate.id, base.id),
    ] {
        assert_eq!(mac.call("GET", route, "no-such-key", Value::Null).await.status(), 401, "{route}");
        assert_eq!(phone.send("GET", route, Value::Null).await.status(), 200, "{route}");
        assert!(!super::auth::another_device_may_call(&axum::http::Method::GET, &format!("/api{route}")));
    }
    let replay = phone.json("GET", &path, Value::Null).await;
    assert_eq!(replay["id"], candidate.id);
    assert_eq!(replay["replayed"], true);
    assert_eq!(replay["results"], json!(candidate.results));
    assert_eq!(replay["results"][1]["passed"], false);
    let labels = json!({"items":[{"human": true, "judge": false}]});
    assert_eq!(mac.call("POST", "/evals/calibrate", "", labels.clone()).await.status(), 401);
    assert_eq!(phone.json("POST", "/evals/calibrate", labels).await["confusion"]["fn"], 1);
    for route in ["/evals/run", "/evals/diff-summaries", "/debug/runs/turn:a/replay"] {
        assert!(matches!(phone.send("POST", route, json!({})).await.status().as_u16(), 404 | 405), "{route}");
    }
    assert_eq!(crate::eval_suite::list_runs(store).unwrap().len(), 2);
    assert_eq!(crate::trace::list(store).unwrap().len(), 2);
}

#[tokio::test]
async fn a_hundred_calls_per_run_survive_the_comparison_round_trip() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    for id in ["earlier", "later"] {
        let mut trace = crate::trace::RunTrace::fresh(id);
        for n in 1..=100 {
            let mut step = trace.steps[0].clone();
            step.id = format!("{id}:{n}");
            step.seq = n;
            step.kind = "tool_result".into();
            step.name = "read_file".into();
            step.input = Some(json!({"path": "example.txt"}));
            step.output = Some(json!({"preview": "sample".repeat(80)}));
            step.latency_ms = Some(n as i64);
            trace.steps.push(step);
        }
        trace.step_count = trace.steps.len();
        h.app.store.kv_set(&format!("trace:{id}"), &serde_json::to_string(&trace).unwrap()).unwrap();
        crate::trace::end_run(&h.app.store, id, "done");
    }
    let mut timings = Vec::new();
    for trial in 0..8 {
        let start = std::time::Instant::now();
        let diff = h.json("GET", "/debug/runs/later/diff?baseline=earlier", Value::Null).await;
        let elapsed = start.elapsed().as_micros();
        for (side, id) in [("baseline", "earlier"), ("candidate", "later")] {
            assert_eq!(diff[side]["id"], id);
            let calls = diff[side]["calls"].as_array().unwrap();
            assert_eq!(calls.len(), 100);
            for (index, call) in calls.iter().enumerate() {
                assert_eq!(call["seq"], index + 1);
                assert_eq!(call["latency_ms"], index + 1);
                assert_eq!(call["name"], "read_file");
                assert!(call.get("input").is_none() && call.get("output").is_none());
            }
        }
        if trial != 0 {
            timings.push(elapsed);
        }
    }
    eprintln!("Two 100-call traces, in-process HTTP and JSON decode, microseconds after warmup: {timings:?}");
}

#[tokio::test]
async fn quoted_values_are_removed_before_recorded_labels_or_titles_are_read() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let input = r#"password="firstword hidden-tail""#;
    let result = h.json("POST", "/evals/run", json!({
        "name": input, "items": [{"id": input, "output": "ok"}]
    })).await;
    assert!(!result.to_string().contains("hidden-tail"));
    let mut trace = crate::trace::RunTrace::fresh("previous");
    trace.title = input.into();
    h.app.store.kv_set("trace:previous", &serde_json::to_string(&trace).unwrap()).unwrap();
    let trace = h.json("GET", "/debug/runs/previous", Value::Null).await;
    assert!(!trace.to_string().contains("hidden-tail"));
}

#[tokio::test]
async fn ambiguous_eval_ids_do_not_report_false_improvements() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let spec = json!({"name":"repeated", "items":[
        {"id":"token=firstcase","expected":"a","output":"a"},
        {"id":"token=secondcase","expected":"a","output":"b"}
    ]});
    let base = h.json("POST", "/evals/run", spec.clone()).await;
    let next = h.json("POST", "/evals/run", spec).await;
    let path = format!("/evals/{}/diff?baseline={}", next["id"].as_str().unwrap(), base["id"].as_str().unwrap());
    let reply = h.send("GET", &path, Value::Null).await;
    assert_eq!(reply.status, 400);
    let message = reply.text().await;
    assert!(!message.contains("firstcase") && !message.contains("secondcase"));
}

#[tokio::test]
async fn rejected_model_calls_reach_paired_regression_checks_without_private_details() {
    let mut write = ScriptedLlm::tool_call("write_file", json!({}));
    write.tool_calls[0].function.arguments = r#"{"path":"private-target","content":"unfinished"#.into();
    let mut second = write.clone();
    second.tool_calls[0].id = "second".into();
    second.tool_calls[0].function.arguments = "invalid".into();
    let unknown = ScriptedLlm::tool_call("private-customer-tool", json!({"value":"private-argument"}));
    let mac = crate::server::phones::tests::mac(vec![write, second, unknown, Message::assistant("Ready.")], |_| {}).await;
    let phone = mac.pair().await;
    let app = &mac.st.app;
    let agent = app.agent(std::sync::Arc::new(crate::permissions::DenyAll));
    let mut session = crate::agent::Session::create(&app.store, "Review").unwrap();
    let sink = crate::agent::null_sink();
    let frame = crate::agent::RunFrame::new("turn:attempts".into(), mac._dir.path().into(), app.store.clone(), sink.clone());
    let answer = crate::agent::in_run(frame, agent.run_turn(&mut session, "Check this.", &sink)).await.unwrap();
    assert_eq!(answer, "Ready.");

    let local = crate::trace::get(&app.store, "turn:attempts").unwrap().unwrap();
    assert!(!local.steps.iter().any(|step| matches!(step.kind.as_str(), "policy" | "tool_result")));
    let paired = phone.json("GET", "/debug/runs/turn:attempts", Value::Null).await;
    assert!(paired.get("approval_session_id").is_none());
    for view in [local.snapshot(), paired] {
        let end = view["steps"].as_array().unwrap().last().unwrap();
        assert_eq!(end["actions"], json!({"attempted":["write_file","other"],"replies":4,"answered":true}));
        let encoded = view.to_string();
        for hidden in ["private-customer-tool", "private-target", "private-argument"] {
            assert!(!encoded.contains(hidden));
        }
    }
}

#[tokio::test]
async fn the_phone_sees_short_model_names_across_all_trace_views() {
    let mac = crate::server::phones::tests::mac(vec![], |_| {}).await;
    let phone = mac.pair().await;
    let store = &mac.st.app.store;
    let frame = crate::agent::RunFrame::new("turn:private".into(), mac._dir.path().into(), store.clone(), crate::agent::null_sink());
    crate::agent::in_run(frame, async {
        crate::trace::note_attempt(store, "turn:private", crate::trace::ModelAttempt {
            provider: "http:service.invalid".into(),
            requested: Some("org/compact".into()),
            reported: Some("https://service.invalid/private".into()),
            billable: Some("org/compact".into()),
            usage: None,
            elapsed_ms: 7,
            status: "missing_usage".into(),
            estimate_micros: None,
        });
        let span = crate::trace::begin_model(store, "test", "/home/fixture/models/local.gguf", "http:service.invalid").unwrap();
        crate::trace::end_model(store, &span, false, &crate::llm::Usage::default(), 7, Some("request to https://service.invalid failed"));
        crate::trace::begin_tool(store, "test", "abc", "read_file", "file-arguments", false);
        crate::trace::end_tool(store, "abc", "read_file", true, "private-file-contents", false);
        let public = crate::trace::begin_model(store, "test", "answer", "http:api.openai.com").unwrap();
        crate::trace::end_model(store, &public, true, &crate::llm::Usage::default(), 5, None);
    }).await;
    crate::trace::begin_run(store, "before");
    crate::trace::end_run(store, "before", "done");
    for route in [
        "/debug/runs/turn:private", "/debug/runs/turn:private/steps",
        "/debug/runs/turn:private/steps/turn:private:step:1", "/debug/runs/turn:private/spans",
        "/debug/runs/turn:private/snapshot", "/debug/runs/turn:private/diff?baseline=before",
        "/traces/turn:private/otlp",
    ] {
        let view = phone.json("GET", route, Value::Null).await.to_string();
        assert!(view.contains("local.gguf"), "{route}");
        for hidden in ["fixture/models", "service.invalid", "private-file-contents", "file-arguments"] {
            assert!(!view.contains(hidden), "{route}");
        }
    }
    let paired = phone.json("GET", "/debug/runs/turn:private", Value::Null).await;
    assert_eq!(paired["steps"][1]["provider"], "a service you set up");
    assert_eq!(paired["steps"][3]["provider"], "OpenAI");
    assert_eq!(paired["steps"][3]["input"]["provider"], "OpenAI");
    assert!(!paired.to_string().contains("api.openai.com"));
    let local = crate::trace::get(store, "turn:private").unwrap().unwrap();
    assert_eq!(local.steps[1].provider.as_deref(), Some("http:service.invalid"));
    assert_eq!(local.steps[1].model.as_deref(), Some("/home/fixture/models/local.gguf"));
}

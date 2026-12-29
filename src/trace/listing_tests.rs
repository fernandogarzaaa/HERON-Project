use super::*;

#[test]
fn listing_matches_details_without_showing_the_recording() {
    let db = Store::in_memory().unwrap();
    assert!(list(&db).unwrap().is_empty());

    let old = RunTrace::fresh("earlier");
    store::begin(&db, &old).unwrap();
    let mut saved = serde_json::to_value(&old).unwrap();
    saved.as_object_mut().unwrap().remove("verification");
    saved["future_field"] = json!("private metadata");
    db.kv_set("trace:earlier", &saved.to_string()).unwrap();
    begin_run(&db, "removed");
    db.kv_delete("trace:removed").unwrap();

    let session = db.create_session("Review token=title-marker", "user").unwrap();
    begin_run(&db, "latest");
    identify(&db, "latest", &session);
    store::update(&db, "latest", |run| {
        run.input_tokens = 37;
        run.output_tokens = 11;
        run.steps[0].input = Some(json!({"arguments": "private input"}));
        run.steps[0].output = Some(json!({"preview": "private result"}));
        run.spans[0].preview = Some("private preview".into());
    }).unwrap();
    finish_run(&db, "latest", "done", Some("unverified".into()), false, None);

    let latest = get(&db, "latest").unwrap().unwrap();
    let rows = list(&db).unwrap();
    assert_eq!(rows, [latest.summary(), old.summary()]);
    assert_eq!(rows[0]["title"], "Review token=[REDACTED]");
    assert_eq!(rows[0]["verification"], "unverified");
    assert_eq!(rows[1].get("verification"), Some(&Value::Null));
    assert!(!serde_json::to_string(&rows).unwrap().contains("private"));
    assert_eq!(get(&db, "earlier").unwrap(), Some(old));
    assert_eq!(get(&db, "latest").unwrap().unwrap().steps[0].output, Some(json!({"preview": "private result"})));
}

#[test]
fn listing_reports_a_bad_index_without_echoing_it() {
    let db = Store::in_memory().unwrap();
    for index in [r#"["unfinished""#, r#""private index""#, r#"["valid", 4]"#] {
        db.kv_set("traces:order", index).unwrap();
        let err = list(&db).unwrap_err();
        assert!(!format!("{err:#}").contains("private"));
    }
}

#[test]
fn listing_reports_an_unreadable_index() {
    let db = Store::in_memory().unwrap();
    db.execute_batch_for_test("INSERT INTO kv(k,v) VALUES ('traces:order', x'ff')");
    assert!(list(&db).is_err());
}

#[test]
fn listing_rejects_malformed_recordings() {
    let db = Store::in_memory().unwrap();
    begin_run(&db, "broken");
    begin_run(&db, "valid");
    let run = RunTrace::fresh("broken");
    let text = serde_json::to_string(&run).unwrap();
    let broken = text.replace(r#""steps":["#, r#""steps":[{"output":},"#);
    db.kv_set("trace:broken", &broken).unwrap();
    assert!(list(&db).is_err());
    for field in ["step_count", "spans", "steps"] {
        let mut bad = serde_json::to_value(&run).unwrap();
        bad[field] = json!("private marker");
        db.kv_set("trace:broken", &bad.to_string()).unwrap();
        let err = list(&db).unwrap_err();
        assert!(!format!("{err:#}").contains("private"));
    }
}

#[test]
fn list_200_runs_with_100_steps() -> Result<()> {
    if std::env::var("HERON_MEASURE_TRACE").as_deref() != Ok("1") {
        return Ok(());
    }
    assert_eq!(std::env::var("HERON_TEST_ISOLATION").as_deref(), Ok("1"));
    let dir = tempfile::tempdir()?;
    let path = dir.path().join("traces.db");
    let db = Store::open(&path)?;
    let mut expected = Vec::new();
    for i in 0..200 {
        let id = format!("bench:{i:03}");
        let mut run = RunTrace::fresh(&id);
        run.title = format!("Inspect report {i}");
        run.input_tokens = 300 + i;
        run.output_tokens = 100 + i;
        run.started_ms = 1_700_000_000_000 + i as i64 * 1000;
        run.steps[0].started_ms = run.started_ms;
        run.steps[0].ended_ms = Some(run.started_ms);
        run.spans[0].started_ms = run.started_ms;
        for seq in 1..100 {
            let span_id = format!("{id}:tool:{seq}");
            let preview = format!("Report {i}, result {seq}. {}", "sample ".repeat(20));
            let started_ms = run.started_ms + seq as i64;
            run.spans.push(Span {
                id: span_id.clone(), otel_span_id: otel::span_id_for(&id, "read_file", seq),
                parent_id: Some(run.spans[0].id.clone()), parent_otel_span_id: Some(run.spans[0].otel_span_id.clone()),
                name: "execute_tool read_file".into(), kind: "tool".into(), operation: "execute_tool".into(),
                status: "ok".into(), started_ms, ended_ms: Some(started_ms + 1), latency_ms: Some(1),
                preview: Some(preview.clone()), ..run.spans[0].clone()
            });
            run.steps.push(Step {
                id: format!("{id}:step:{seq}"), seq, kind: "tool_result".into(), name: "read_file".into(),
                span_id: Some(span_id), started_ms, ended_ms: Some(started_ms + 1), latency_ms: Some(1),
                output: Some(json!({"ok": true, "preview": preview})), ..run.steps[0].clone()
            });
        }
        run.step_count = run.steps.len();
        run.span_count = run.spans.len();
        store::begin(&db, &run)?;
        expected.push(run.summary());
    }
    expected.reverse();
    drop(db);
    let db = Store::open(&path)?;
    let last = get(&db, "bench:199")?.unwrap();
    assert_eq!(last.steps.len(), 100);
    assert_eq!(last.spans.len(), 100);
    assert!(last.steps[99].output.as_ref().unwrap()["preview"].as_str().unwrap().starts_with("Report 199, result 99."));
    for _ in 0..3 {
        assert_eq!(list(&db)?, expected);
    }
    let mut ns = [0; 21];
    for elapsed in &mut ns {
        let start = std::time::Instant::now();
        let rows = list(&db)?;
        *elapsed = start.elapsed().as_nanos();
        assert_eq!(rows, expected);
    }
    ns.sort_unstable();
    println!("\n{}", json!({
        "metric": "trace.list_100_steps", "warmups": 3, "samples": ns.len(), "rows": expected.len(), "errors": 0,
        "min_ns": ns[0], "median_ns": ns[10], "p95_ns": ns[19], "max_ns": ns[20], "samples_ns": ns,
        "schema": db.schema_version()?, "sqlite": rusqlite::version(), "bytes": path.metadata()?.len(), "debug": cfg!(debug_assertions),
    }));
    Ok(())
}

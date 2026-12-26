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

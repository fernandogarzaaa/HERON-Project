//! HTTP routes for organism runs, consolidation, distillation, scorecards, and the timeline.

use super::*;

async fn desk() -> Harness {
    harness(Arc::new(ScriptedLlm::new(vec![])), true, |_| {}).await
}

#[tokio::test]
async fn organism_runs_start_and_tick_over_http() {
    let h = desk().await;
    let created = h.json("POST", "/organism/runs", json!({
        "goal": "Ship the marker",
        "acceptance": [{"id": "write-check", "description": "marker", "check": {"kind": "output_contains", "step": "write", "text": "marker"}}],
        "steps": [{"id": "write", "tool": "read_file", "summary": "write", "effect": "local_read", "output": "marker is present"}]
    })).await;
    let id = created["id"].as_str().unwrap();
    assert_eq!(created["status"], "active");
    let ticked = h.json("POST", &format!("/organism/runs/{id}/tick"), json!({})).await;
    assert_eq!(ticked["status"], "completed");
    let listed = h.json("GET", "/organism/runs", Value::Null).await;
    assert!(listed["runs"].as_array().unwrap().iter().any(|run| run["id"] == id));
}

#[tokio::test]
async fn caller_supplied_organism_output_is_never_verified_memory() {
    let h = desk().await;
    let body = json!({
        "goal": "Ship the marker",
        "acceptance": [{"id": "write-check", "description": "marker", "check": {"kind": "output_contains", "step": "write", "text": "marker"}}],
        "steps": [{"id": "write", "tool": "read_file", "summary": "write", "effect": "local_read", "output": "marker is present"}]
    });
    let created = h.json("POST", "/organism/runs", body.clone()).await;
    let id = created["id"].as_str().unwrap().to_string();
    h.json("POST", &format!("/organism/runs/{id}/tick"), json!({})).await;
    let driven = h.json("POST", "/organism/runs", body).await;
    let drive_id = driven["id"].as_str().unwrap();
    h.json("POST", &format!("/organism/runs/{drive_id}/drive"), json!({})).await;
    crate::self_evolution::drive_active_runs(&h.app).await;
    let held = h.json("POST", "/organism/runs", json!({
        "goal": "Hand off the marker",
        "acceptance": [
            {"id": "write-check", "description": "marker", "check": {"kind": "output_contains", "step": "write", "text": "marker"}},
            {"id": "next-check", "description": "next", "check": {"kind": "output_contains", "step": "next", "text": "second"}}
        ],
        "steps": [
            {"id": "write", "tool": "read_file", "summary": "write", "effect": "local_read", "output": "marker is present"},
            {"id": "next", "tool": "read_file", "summary": "next", "effect": "local_read", "output": "second marker"}
        ]
    })).await;
    let held_id = held["id"].as_str().unwrap();
    h.json("POST", &format!("/organism/runs/{held_id}/tick"), json!({})).await;
    h.json("POST", &format!("/organism/runs/{held_id}/handoff"), json!({"reason": "manual"})).await;
    let memories = h.app.store.list_memories(None, 50).unwrap();
    assert!(
        memories.iter().all(|memory| !memory.content.contains("Verified for") && !memory.content.contains("Verified step") && !memory.tags.contains("organism,verified")),
        "caller-supplied output must not become verified memory: {memories:?}"
    );
    assert!(memories.iter().all(|memory| !memory.confirmed || memory.source == "user"));
}

#[tokio::test]
async fn organism_mutations_refuse_a_web_page() {
    let h = desk().await;
    let created = h.json("POST", "/organism/runs", json!({
        "goal": "Hold",
        "steps": [{"id": "write", "tool": "read_file", "summary": "write", "effect": "local_read", "output": "x"}]
    })).await;
    let id = created["id"].as_str().unwrap();
    for (path, body) in [
        ("/api/organism/runs", json!({"goal": "from a page"})),
        (&format!("/api/organism/runs/{id}/tick"), json!({})),
        (&format!("/api/organism/runs/{id}/drive"), json!({})),
        (&format!("/api/organism/runs/{id}/pause"), json!({})),
    ] {
        let origin = h.request("POST", path, body.clone(), "x-heron-token: test-token\r\norigin: http://127.0.0.1:8080\r\n").await;
        assert_eq!(origin.status, 403, "{path} with Origin");
        let fetch = h.request("POST", path, body, "x-heron-token: test-token\r\nsec-fetch-site: same-origin\r\n").await;
        assert_eq!(fetch.status, 403, "{path} with sec-fetch-site");
    }
}

#[tokio::test]
async fn consolidation_http_never_confirms_outside_memories() {
    let h = desk().await;
    let a = h.app.store.insert_memory("fact", "The user lives in Lisbon near the river", "", 0.5, "outside", None, false, "hash").unwrap();
    let b = h.app.store.insert_memory("fact", "The user lives in Lisbon near the river bank", "", 0.5, "outside", None, false, "hash").unwrap();
    let report = h.json("POST", "/evolution/idle-pass", json!({})).await;
    assert!(!report["memory_proposals"].as_array().unwrap().is_empty(), "{report}");
    assert!(!h.app.store.get_memory(a).unwrap().unwrap().confirmed);
    assert!(!h.app.store.get_memory(b).unwrap().unwrap().confirmed);

    let id = report["memory_proposals"][0]["id"].as_str().unwrap().to_string();
    let approved = h.json("POST", &format!("/evolution/proposals/{id}/approve"), json!({"keep_id": a})).await;
    assert_eq!(approved["proposal"]["status"], "approved");
    assert!(!h.app.store.get_memory(a).unwrap().unwrap().confirmed, "owner grouping is not a confirmation of outside content");
}

#[tokio::test]
async fn distillation_scorecards_rollback_and_timeline_over_http() {
    let h = desk().await;
    for _ in 0..2 {
        h.json("POST", "/evolution/signals", json!({
            "kind": "UserReported",
            "location": "calendar",
            "summary": "Always offer a 15 minute buffer before meetings"
        })).await;
    }
    let distilled = h.json("POST", "/evolution/distill", json!({})).await;
    let proposal = &distilled["proposals"][0];
    let id = proposal["id"].as_str().unwrap().to_string();
    let name = proposal["name"].as_str().unwrap().to_string();
    assert_eq!(proposal["status"], "pending");
    assert!(crate::skills::find(&h.app.cfg().skills_dir(), &name).is_none());

    // Heron does not write skills on Windows.
    #[cfg(windows)]
    {
        let refused = h.send("POST", &format!("/evolution/proposals/{id}/approve"), json!({})).await;
        assert_eq!(refused.status, 400);
    }
    #[cfg(unix)]
    {
        let approved = h.json("POST", &format!("/evolution/proposals/{id}/approve"), json!({})).await;
        assert_eq!(approved["proposal"]["status"], "applied");
        assert!(crate::skills::find(&h.app.cfg().skills_dir(), &name).is_some());

        let revisions = h.json("GET", "/evolution/revisions", Value::Null).await;
        let revision_id = revisions["revisions"][0]["id"].as_str().unwrap().to_string();
        let rolled = h.json("POST", &format!("/evolution/revisions/{revision_id}/rollback"), json!({})).await;
        assert!(rolled["revision"]["rolled_back_at"].as_i64().unwrap() > 0);
        assert!(crate::skills::find(&h.app.cfg().skills_dir(), &name).is_none());
    }

    crate::self_evolution::scorecard::note_use(&h.app.store, "s1", &name).unwrap();
    crate::self_evolution::scorecard::note_done_check(&h.app.store, "s1", crate::done_check::Outcome::Passed);
    let card = h.json("GET", &format!("/evolution/scorecards/{name}"), Value::Null).await;
    assert_eq!(card["uses"], 1);
    assert_eq!(card["done_check_pass"], 1);

    let timeline = h.json("GET", "/evolution/timeline", Value::Null).await;
    assert!(timeline["items"].as_array().unwrap().iter().any(|item| item["kind"] == "skill_proposal" || item["kind"] == "evolution_signal"));
    let memory_timeline = h.json("GET", "/memory/timeline", Value::Null).await;
    assert!(memory_timeline["items"].is_array());
}

#[tokio::test]
async fn a_web_page_cannot_approve_a_proposal() {
    let h = desk().await;
    h.app.store.insert_memory("fact", "The user lives in Lisbon near the river", "", 0.5, "outside", None, false, "hash").unwrap();
    h.app.store.insert_memory("fact", "The user lives in Lisbon near the river bank", "", 0.5, "outside", None, false, "hash").unwrap();
    let report = h.json("POST", "/evolution/consolidate", json!({})).await;
    let id = report["proposals"][0]["id"].as_str().unwrap();
    let refused = h.request("POST", &format!("/api/evolution/proposals/{id}/approve"), json!({}), "x-heron-token: test-token\r\norigin: http://127.0.0.1:8080\r\n").await;
    assert_eq!(refused.status, 403);
}

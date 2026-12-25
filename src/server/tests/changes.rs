//! The timeline of what Heron changed over the API, with real turns.

use super::*;

/// A turn that writes a file, adds a task and answers.
async fn worked() -> (Harness, String) {
    let h = harness(
        scripted(vec![
            ScriptedLlm::tool_call("write_file", json!({"path": "plan.md", "content": "one\n"})),
            ScriptedLlm::tool_call("task_add", json!({"title": "Call the bank"})),
            Message::assistant("Done."),
        ]),
        true,
        |c| c.permissions.mode = "auto".into(),
    )
    .await;
    let said = h.send("POST", "/chat", json!({"message": "Plan the week"})).await.text().await;
    assert!(said.contains("Done."), "{said}");
    let file = h.app.workspace.join("plan.md");
    assert_eq!(std::fs::read_to_string(&file).unwrap(), "one\n");
    (h, file.display().to_string())
}

#[tokio::test]
async fn the_timeline_shows_a_turns_changes_and_takes_them_back() {
    let (h, file) = worked().await;
    let page = h.json("GET", "/changes", Value::Null).await;
    let seen: Vec<_> = page["changes"].as_array().unwrap().iter().map(|c| (c["kind"].as_str().unwrap(), c["undo"].as_str().unwrap())).collect();
    assert_eq!(seen, [("task", "available"), ("file", "available")], "{page}");
    let (task, wrote) = (&page["changes"][0], &page["changes"][1]);
    assert_eq!(task["run_id"], wrote["run_id"], "one job");

    let run = wrote["run_id"].as_str().unwrap();
    assert_eq!(h.json("GET", &format!("/changes?run={run}"), Value::Null).await["changes"].as_array().unwrap().len(), 2);
    assert!(h.json("GET", "/changes?run=another", Value::Null).await["changes"].as_array().unwrap().is_empty());

    let preview = h.json("GET", &format!("/changes/{}/preview", wrote["id"]), Value::Null).await;
    assert_eq!(preview["files"][0]["lines"].as_array().unwrap().last().unwrap(), "-one", "{preview}");
    assert!(std::path::Path::new(&file).exists(), "looking changes nothing");

    let done = h.json("POST", "/changes/undo", json!({"ids": [wrote["id"], task["id"]]})).await;
    assert!(done["results"].as_array().unwrap().iter().all(|r| r["undone"] == true), "{done}");
    assert!(!std::path::Path::new(&file).exists());
    let after = h.json("GET", "/changes", Value::Null).await;
    assert!(after["changes"].as_array().unwrap().iter().all(|c| c["undo"] == "undone"), "{after}");
    assert!(h.json("GET", "/changes?undoable=true", Value::Null).await["changes"].as_array().unwrap().is_empty());
    assert_eq!(h.send("GET", &format!("/changes/{}/preview", wrote["id"]), Value::Null).await.status, 404);
}

#[tokio::test]
async fn an_undo_never_overwrites_what_the_owner_wrote_since() {
    let (h, file) = worked().await;
    std::fs::write(&file, "mine\n").unwrap();
    let page = h.json("GET", "/changes", Value::Null).await;
    let wrote = &page["changes"][1];
    assert_eq!(wrote["undo"], "blocked", "{page}");
    let done = h.json("POST", "/changes/undo", json!({"ids": [wrote["id"]]})).await;
    assert_eq!(done["results"][0]["undone"], false);
    assert!(!done["results"][0]["why"].as_str().unwrap().is_empty());
    assert_eq!(std::fs::read_to_string(&file).unwrap(), "mine\n");
}

#[tokio::test]
async fn bad_requests_and_other_devices_are_refused() {
    let (h, _) = worked().await;
    assert_eq!(h.send("POST", "/changes/undo", json!({"ids": []})).await.status, 400);
    assert_eq!(h.send("POST", "/changes/undo", json!({"ids": vec![1; crate::changes::MAX_PAGE + 1]})).await.status, 400);
    for (method, path) in [("GET", "/api/changes"), ("GET", "/api/changes/1/preview"), ("POST", "/api/changes/undo")] {
        assert!(!super::auth::another_device_may_call(&method.parse().unwrap(), path), "{method} {path}");
    }
}

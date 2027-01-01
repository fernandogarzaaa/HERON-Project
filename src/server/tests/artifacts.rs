//! Artifacts over HTTP, and through a whole conversation.

use super::*;

#[tokio::test]
async fn a_bots_artifact_is_listed_changed_pinned_exported_and_deleted() {
    let make = ScriptedLlm::tool_call("create_artifact", json!({"kind": "tracker", "title": "Repairs", "content": {"columns": ["Item", {"name": "Done", "type": "check"}], "rows": [["Paint", false]]}}));
    let page = ScriptedLlm::tool_call("create_artifact", json!({"kind": "page", "title": "Week", "content": "<h1>Week</h1><a href=\"https://example.com/a\">a</a>"}));
    let h = harness(scripted(vec![make, page, Message::assistant("Done.")]), true, |_| {}).await;
    let ran = h.send("POST", "/chat", json!({"message": "track the repairs"})).await;
    assert_eq!(ran.status, 200);
    let _ = ran.text().await;
    let all = h.json("GET", "/artifacts", Value::Null).await;
    let (week, repairs) = (&all["artifacts"][0], &all["artifacts"][1]);
    assert_eq!((week["title"].as_str(), repairs["title"].as_str(), repairs["agent"].as_str(), repairs["outside"].as_bool()), (Some("Week"), Some("Repairs"), Some("Heron"), Some(false)), "{all}");
    assert!(repairs["session_id"].as_str().is_some_and(|s| !s.is_empty()));

    let shown = h.json("GET", "/artifacts/2", Value::Null).await;
    assert!(shown["content"].as_str().unwrap().contains("Content-Security-Policy") && !shown["content"].as_str().unwrap().contains("example.com"));
    assert_eq!(shown["links"], json!(["https://example.com/a"]));

    let ticked = json!({"base": 1, "content": "{\"columns\":[\"Item\",{\"name\":\"Done\",\"type\":\"check\"}],\"rows\":[[\"Paint\",\"true\"]]}"});
    assert_eq!(h.json("POST", "/artifacts/1", ticked.clone()).await["version"], 2);
    assert_eq!(h.send("POST", "/artifacts/1", ticked).await.status, 409, "over a version that is no longer current");
    let now = h.json("GET", "/artifacts/1", Value::Null).await;
    assert_eq!((now["shown_version"].as_i64(), now["versions"].as_array().unwrap().len(), now["versions"][0]["by_owner"].as_bool()), (Some(2), 2, Some(true)));
    assert_eq!(h.json("POST", "/artifacts/1/restore", json!({"base": 2, "version": 1})).await["version"], 3);
    assert_eq!(h.json("POST", "/artifacts/1/pin", json!({"pinned": true})).await["pinned"], true);
    let csv = h.json("GET", "/artifacts/1/export?format=csv", Value::Null).await;
    assert_eq!(csv["data"], "SXRlbSxEb25lDQpQYWludCxmYWxzZQ0K");
    assert_eq!(h.send("GET", "/artifacts/1/export?format=exe", Value::Null).await.status, 400);
    assert_eq!(h.json("DELETE", "/artifacts/1", Value::Null).await["deleted"], true);
    for (method, path, body) in [("GET", "/artifacts/1", Value::Null), ("DELETE", "/artifacts/1", Value::Null), ("POST", "/artifacts/1/pin", json!({"pinned": true})), ("POST", "/artifacts/1", json!({"base": 1}))] {
        assert_eq!(h.send(method, path, body).await.status, 404, "{method} {path}");
    }
}

/// Reading one made with outside content marks the new conversation, and one made after a credential was
/// read brings that mark along.
#[tokio::test]
async fn an_artifacts_marks_follow_it_into_another_conversation() {
    let read = |id: i64| ScriptedLlm::tool_call("read_artifact", json!({"id": id}));
    let h = harness(scripted(vec![read(1), Message::assistant("a"), read(2), Message::assistant("b"), read(3), Message::assistant("c")]), true, |_| {}).await;
    let draft = |outside, secret| crate::store::artifacts::Draft { title: "t", content: "x", preview: "x", outside, secret, by_owner: false, run_id: "" };
    for (outside, secret) in [(false, false), (true, false), (false, true)] {
        h.app.store.create_artifact("document", "s", None, &draft(outside, secret)).unwrap();
    }
    for (outside, secret) in [(false, false), (true, false), (false, true)] {
        let _ = h.send("POST", "/chat", json!({"message": "read it"})).await.text().await;
        let sid = h.app.store.list_sessions(1, true).unwrap()[0].id.clone();
        let mark = |key: String| h.app.store.kv_get(&key).is_some();
        assert_eq!((mark(format!("tainted:{sid}")), mark(format!("egress-gate:secret-read:{sid}"))), (outside, secret));
        h.app.store.delete_session(&sid).unwrap();
    }
}

#[tokio::test]
async fn an_outside_artifact_a_helper_reads_marks_the_conversation_that_sent_it() {
    let script = vec![
        ScriptedLlm::tool_call("delegate", json!({"task": "read artifact 1"})),
        ScriptedLlm::tool_call("read_artifact", json!({"id": 1})),
        Message::assistant("It says x."),
        Message::assistant("Done."),
    ];
    let h = harness(scripted(script), true, |_| {}).await;
    let draft = crate::store::artifacts::Draft { title: "t", content: "x", preview: "x", outside: true, secret: false, by_owner: false, run_id: "" };
    h.app.store.create_artifact("document", "s", None, &draft).unwrap();
    let ran = h.send("POST", "/chat", json!({"message": "have a helper read it"})).await.text().await;
    let session = h.app.store.list_sessions(10, true).unwrap().into_iter().find(|s| s.title.contains("have a helper")).expect("the owner's conversation");
    assert!(h.app.store.kv_get(&format!("tainted:{}", session.id)).is_some(), "{ran}");
}

#[tokio::test(flavor = "multi_thread")]
async fn an_artifact_changed_while_it_is_read_keeps_its_own_version_number() {
    let dir = tempfile::tempdir().unwrap();
    let cfg = Config { home: dir.path().join("home"), ..Default::default() };
    cfg.ensure_home().unwrap();
    // On disk, where a reader does not wait for the writer.
    let store = Store::open(&cfg.db_path()).unwrap();
    let app = Arc::new(App::assemble(cfg, dir.path().join("ws"), store, scripted(vec![])).await.unwrap());
    let h = serve_app(dir, app);
    let first = crate::artifacts::check(crate::artifacts::Kind::Document, "t", "version 1").unwrap();
    let id = h.app.store.create_artifact("document", "s", None, &crate::store::artifacts::Draft { title: &first.title, content: &first.content, preview: &first.preview, outside: false, secret: false, by_owner: true, run_id: "" }).unwrap();
    let store = h.app.store.clone();
    let writer = std::thread::spawn(move || {
        for base in 1..600 {
            crate::artifacts::owner_edit(&store, id, base, None, Some(&format!("version {}", base + 1))).unwrap().unwrap();
        }
    });
    while !writer.is_finished() {
        let shown = h.json("GET", &format!("/artifacts/{id}"), Value::Null).await;
        assert_eq!(shown["content"], format!("version {}", shown["shown_version"]));
        assert_eq!((&shown["artifact"]["version"], &shown["versions"][0]["version"]), (&shown["shown_version"], &shown["shown_version"]));
    }
    writer.join().unwrap();
}

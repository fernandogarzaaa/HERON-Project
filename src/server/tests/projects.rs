//! Projects as the owner sees them, and putting a conversation that has begun into one.

use super::*;

#[tokio::test]
async fn a_project_shows_its_chats_what_waits_and_what_was_made() {
    let make = ScriptedLlm::tool_call("create_artifact", json!({"kind": "document", "title": "Three places", "content": "# Places"}));
    let file = ScriptedLlm::tool_call("write_file", json!({"path": "lease.md", "content": "x"}));
    let h = harness(scripted(vec![make, file, Message::assistant("Done.")]), true, |c| c.permissions.mode = "yolo".into()).await;
    let store = &h.app.store;
    let cafe = h.json("POST", "/projects", json!({"name": "Café", "summary": "Open in June"})).await["id"].as_i64().unwrap();
    let quiet = store.create_project("Taxes", "").unwrap().id;
    let _ = h.send("POST", "/chat", json!({"message": "Find a place"})).await.text().await;
    let place = store.list_sessions(1, false).unwrap()[0].id.clone();

    // It has begun, so only a clear wish to move it does.
    let path = format!("/sessions/{place}/project");
    assert_eq!(h.send("POST", &path, json!({"project_id": cafe})).await.status, 409);
    assert_eq!(h.json("POST", &path, json!({"project_id": cafe, "move": true})).await["project_id"], cafe);

    let cut = store.create_session("Budget", "user").unwrap();
    store.append_message(&cut, &Message::user("Work out the budget")).unwrap();
    let asks = store.create_session("Landlord", "user").unwrap();
    store.append_message(&asks, &Message::user("Write to the landlord")).unwrap();
    let empty = store.create_session("", "user").unwrap();
    for id in [&cut, &asks, &empty] {
        store.move_session_to_project(id, Some(cafe)).unwrap();
    }
    store.park_approval(&asks, "mail_send", "{}", "To the landlord", "", "high", true, "").unwrap();

    let one = h.json("GET", &format!("/projects/{cafe}/overview"), Value::Null).await;
    let states: Vec<_> = one["chats"].as_array().unwrap().iter().map(|c| (c["id"].as_str().unwrap(), c["state"].as_str().unwrap())).collect();
    assert_eq!(states, [(asks.as_str(), "waiting"), (cut.as_str(), "stopped"), (place.as_str(), "finished")], "{one}");
    assert_eq!((one["waiting"][0]["kind"].as_str(), one["waiting"][0]["session_id"].as_str(), one["waiting"][0]["agent"]["name"].as_str()), (Some("parked"), Some(asks.as_str()), Some("Heron")));
    assert_eq!((one["results"][0]["title"].as_str(), one["results"].as_array().unwrap().len()), (Some("Three places"), 1));
    assert!(one["files"][0]["path"].as_str().unwrap().ends_with("lease.md"), "{one}");

    let all = h.json("GET", "/projects/overview", Value::Null).await;
    let row = |id: i64| all["projects"].as_array().unwrap().iter().find(|p| p["project"]["id"] == id).unwrap().clone();
    assert_eq!((row(cafe)["state"].as_str(), row(cafe)["state_chat"].as_str(), row(cafe)["chats"].as_i64(), row(cafe)["results"].as_i64()), (Some("waiting"), Some("Landlord"), Some(3), Some(1)));
    assert_eq!((row(quiet)["state"].is_null(), row(quiet)["chats"].as_i64()), (true, Some(0)));
    assert_eq!(h.send("GET", "/projects/999/overview", Value::Null).await.status, 404);

    // Out again, and its results with it.
    h.json("POST", &path, json!({"project_id": null, "move": true})).await;
    assert_eq!(h.json("GET", &format!("/projects/{cafe}/overview"), Value::Null).await["results"], json!([]));
}

#[tokio::test]
async fn a_shared_room_and_a_running_chat_are_not_moved() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let store = &h.app.store;
    let project = store.create_project("Café", "").unwrap().id;
    let go = |id: &str| (format!("/sessions/{id}/project"), json!({"project_id": project, "move": true}));
    let room = store.create_session("Team room", "channel").unwrap();
    let (path, body) = go(&room);
    assert_eq!(h.send("POST", &path, body).await.status, 400);
    let busy = store.create_session("Busy", "user").unwrap();
    let held = h.app.runs.hold(&busy);
    let (path, body) = go(&busy);
    assert_eq!(h.send("POST", &path, body.clone()).await.status, 409);
    drop(held);
    store.update_project(project, "Café", "", true).unwrap();
    assert_eq!(h.send("POST", &path, body).await.status, 409, "archived");
    assert_eq!(store.session_project(&busy).unwrap(), None);
}

/// Looking through a project brings along what its conversations had read.
#[tokio::test]
async fn reading_a_project_marks_the_conversation_like_the_ones_it_read() {
    let look = ScriptedLlm::tool_call("read_project", json!({"include_outside": true}));
    let h = harness(scripted(vec![look, Message::assistant("Here it is.")]), true, |_| {}).await;
    let store = &h.app.store;
    let project = store.create_project("Café", "").unwrap().id;
    let mail = store.create_session("Mail", "user").unwrap();
    store.append_message(&mail, &Message::user("What does it say")).unwrap();
    store.append_message(&mail, &Message::assistant("LANDLORD-WORDS")).unwrap();
    store.kv_set(&format!("tainted:{mail}"), "1").unwrap();
    store.move_session_to_project(&mail, Some(project)).unwrap();
    let id = h.json("POST", "/sessions", json!({"project_id": project})).await["id"].as_str().unwrap().to_string();
    let _ = h.send("POST", "/chat", json!({"session_id": id, "message": "Put it together"})).await.text().await;
    let read = store.load_messages(&id).unwrap().into_iter().find(|m| m.role == "tool").unwrap();
    assert!(read.text().contains("<untrusted_content") && read.text().contains("LANDLORD-WORDS"), "{}", read.text());
    assert!(store.kv_get(&format!("tainted:{id}")).is_some());
}

#[tokio::test]
async fn one_page_is_kept_for_a_project() {
    let make = ScriptedLlm::tool_call("create_artifact", json!({"kind": "document", "title": "Café", "content": "# In short"}));
    let h = harness(scripted(vec![make, Message::assistant("Here.")]), true, |c| c.permissions.mode = "yolo".into()).await;
    let id = h.app.store.create_project("Café", "").unwrap().id;
    let first = h.json("POST", &format!("/projects/{id}/together"), Value::Null).await;
    let _ = h.send("POST", "/chat", json!({"session_id": first["session_id"], "message": first["message"]})).await.text().await;
    let one = h.json("GET", &format!("/projects/{id}/overview"), Value::Null).await;
    assert_eq!((&one["together"]["session_id"], &one["together"]["artifact_id"]), (&first["session_id"], &one["results"][0]["id"]));
    assert_eq!(h.json("POST", &format!("/projects/{id}/together"), Value::Null).await["session_id"], first["session_id"], "the same page again");
}

/// A second session in the folder of the first. On Windows a whole path starts with a drive.
fn second_session(dir: &std::path::Path) {
    let day = dir.join("codex/sessions/2026/12/22");
    let first = day.join("rollout-2026-12-22T09-00-00-s1.jsonl");
    let mut text = std::fs::read_to_string(&first).unwrap();
    if cfg!(windows) {
        text = text.replace("\"/work/shop\"", "\"C:/work/shop\"");
        std::fs::write(&first, &text).unwrap();
    }
    std::fs::write(day.join("rollout-2026-12-22T10-00-00-s2.jsonl"), text.replace("\"s1\"", "\"s2\"")).unwrap();
}

/// Sessions of another tool become a project by themselves, their titles stay outside content, and
/// one that goes on in Heron goes on in the project.
#[tokio::test]
async fn sessions_of_other_tools_make_a_project() {
    let h = inherit_harness(scripted(vec![Message::assistant("Carrying on.")]), at_the_limit()).await;
    let all = h.json("GET", "/projects/overview", Value::Null).await;
    assert_eq!((&all["projects"], &all["finding"]["loose"]), (&json!([]), &json!(1)), "one session in a plain folder is no project yet");
    second_session(h.dir.path());
    let all = h.json("GET", "/projects/overview", Value::Null).await;
    let row = &all["projects"][0];
    assert_eq!((row["project"]["name"].as_str(), &row["found"]["made"], &row["found"]["sessions"], &row["found"]["tools"]), (Some("shop"), &json!(true), &json!(2), &json!(["Codex"])), "{all}");
    let id = row["project"]["id"].as_i64().unwrap();
    assert_eq!(h.json("POST", "/projects/find/judge", Value::Null).await["looked"], false, "no title goes to a model before the owner says so");

    team_accounts(&h, scripted(vec![]), scripted(vec![Message::assistant("Carrying on.")])).await;
    let went = h.json("POST", "/inherit/continue", json!({"key": "codex:s1"})).await;
    let sid = went["session_id"].as_str().unwrap();
    assert_eq!(h.app.store.session_project(sid).unwrap(), Some(id));
    let one = h.json("GET", &format!("/projects/{id}/overview"), Value::Null).await;
    let continued: Vec<_> = one["found"]["sessions"].as_array().unwrap().iter().filter_map(|s| s["continued_in"].as_str()).collect();
    assert_eq!(continued, [sid], "{one}");

    // Switched off, nothing new is made and nothing is shown.
    h.json("POST", "/projects/find", json!({"on": false})).await;
    assert_eq!(h.json("GET", "/projects/overview", Value::Null).await["projects"][0]["found"]["sessions"], 0);
}

#[tokio::test]
async fn the_owners_ai_names_what_was_found_once_they_let_it() {
    let say = Message::assistant(r#"{"names":[{"n":0,"name":"Ana's Shop","about":"An online shop."}]}"#);
    let h = inherit_harness(scripted(vec![say]), at_the_limit()).await;
    second_session(h.dir.path());
    h.json("POST", "/projects/find", json!({"ai": true})).await;
    assert_eq!(h.json("POST", "/projects/find/judge", Value::Null).await["looked"], true);
    let row = h.json("GET", "/projects/overview", Value::Null).await["projects"][0].clone();
    assert_eq!((row["project"]["name"].as_str(), row["found"]["about"].as_str()), (Some("Ana's Shop"), Some("An online shop.")));
    assert_eq!(h.json("POST", "/projects/find/judge", Value::Null).await["looked"], false, "nothing new, so no second call");
}

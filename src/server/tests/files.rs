//! My files over HTTP: picking folders, and a reply with its sources.

use super::*;

fn papers(h: &Harness) -> String {
    let folder = dunce::canonicalize(h.dir.path()).unwrap().join("Papers");
    std::fs::create_dir_all(&folder).unwrap();
    std::fs::write(folder.join("lease.md"), "# Deposit\nThe deposit is 1,800 euros.\n").unwrap();
    std::fs::write(folder.join("passwords.txt"), "hunter").unwrap();
    folder.to_string_lossy().into()
}

#[tokio::test]
async fn folders_are_picked_listed_and_removed() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let empty = h.json("GET", "/files", Value::Null).await;
    assert_eq!((&empty["folders"], &empty["reading"]), (&json!([]), &Value::Null));
    assert_eq!(h.send("POST", "/files/folders", json!({"path": "/"})).await.status, 400);

    let folder = papers(&h);
    h.json("POST", "/files/folders", json!({"path": folder})).await;
    super::super::files::read_folders(&h.app).await.unwrap().unwrap();
    let page = h.json("GET", "/files", Value::Null).await;
    assert_eq!(page["folders"], json!([{"path": folder, "name": "Papers", "files": 1, "left_out": 1, "found": true}]));
    assert_eq!(page["left_out_files"][0]["name"], "passwords.txt");

    assert_eq!(h.send("POST", "/files/folders/remove", json!({"path": "/elsewhere"})).await.status, 404);
    let page = h.json("POST", "/files/folders/remove", json!({"path": folder})).await;
    assert_eq!((&page["folders"], &page["files"], &page["left_out"]), (&json!([]), &json!(0), &json!(0)));
}

#[tokio::test]
async fn source_card_uses_the_selected_index_during_scans_and_cleanup() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let folder = papers(&h);
    assert!(super::super::files::add_folder(&h.app, &folder).is_ok());
    h.app.store.upsert_knowledge("documents", "old", "Old folder", "Old text", 1).unwrap();

    let queued = h.json("GET", "/sources", Value::Null).await;
    assert_eq!(queued["documents"]["indexed"], 0);
    assert_eq!(queued["documents"]["scan"], "incomplete");

    super::super::files::read_folders(&h.app).await.unwrap().unwrap();
    h.app.store.clear_knowledge("documents").unwrap();
    let ready = h.json("GET", "/sources", Value::Null).await;
    assert_eq!(ready["documents"]["indexed"], 1);
    assert_eq!(ready["documents"]["left_out"], 1);
    assert_eq!(ready["documents"]["scan"], "complete");
    assert!(!ready["documents"].to_string().contains("passwords.txt"));

    h.app.update_config(crate::app::ConfigChange::edit(|cfg| cfg.sources.folders.clear())).unwrap();
    let hidden = h.json("GET", "/sources", Value::Null).await;
    assert_eq!(hidden["documents"]["connected"], false);
    assert_eq!(hidden["documents"]["folders"], json!([]));
    assert_eq!(hidden["documents"]["indexed"], 0);
    assert_eq!(hidden["documents"]["left_out"], 0);
}

#[tokio::test]
async fn source_card_reports_an_unavailable_index_without_creating_one() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let folder = papers(&h);
    h.app.update_config(crate::app::ConfigChange::edit(|cfg| cfg.sources.folders.push(folder.clone()))).unwrap();
    let page = h.json("GET", "/sources", Value::Null).await;
    assert_eq!(page["documents"]["scan"], "unavailable");
    assert_eq!(page["documents"]["indexed"], Value::Null);
    assert!(!crate::my_files::Index::is_there(&h.app.cfg().home));
}

#[tokio::test]
async fn a_new_folder_waiting_for_its_first_scan_is_not_marked_complete() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let folder = papers(&h);
    assert!(super::super::files::add_folder(&h.app, &folder).is_ok());
    let status = h.json("GET", "/files", Value::Null).await;
    assert_eq!(status["files"], 0);
    assert_eq!(status["folders"][0]["incomplete"], true);
    super::super::files::read_folders(&h.app).await.unwrap().unwrap();
    assert!(super::super::files::add_folder(&h.app, &folder).is_ok());
    let finished = h.json("GET", "/files", Value::Null).await;
    assert_eq!(finished["files"], 1);
    assert!(finished["folders"][0].get("incomplete").is_none());
}

#[tokio::test]
async fn the_first_sync_after_restart_retries_a_queued_folder_even_when_sources_are_current() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let folder = papers(&h);
    assert!(super::super::files::add_folder(&h.app, &folder).is_ok());
    let now = crate::util::now_ts().to_string();
    h.app.store.kv_set("sources_last", &now).unwrap();
    crate::sources::sync_due(&h.app).await;
    let status = h.json("GET", "/files", Value::Null).await;
    assert_eq!(status["files"], 1);
    assert!(status["folders"][0].get("incomplete").is_none());
    std::fs::write(std::path::Path::new(&folder).join("extra.md"), "Another note").unwrap();
    crate::sources::sync_due(&h.app).await;
    assert_eq!(h.json("GET", "/files", Value::Null).await["files"], 1);
    assert_eq!(h.app.store.kv_get("sources_last").as_ref(), Some(&now));
}

#[tokio::test]
async fn an_interrupted_folder_scan_stays_visible_until_a_successful_retry() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let folder = papers(&h);
    assert!(super::super::files::add_folder(&h.app, &folder).is_ok());
    super::super::files::read_folders(&h.app).await.unwrap().unwrap();
    let away = h.dir.path().join("away");
    std::fs::rename(&folder, &away).unwrap();
    super::super::files::read_folders(&h.app).await.unwrap().unwrap();
    let page = h.json("GET", "/files", Value::Null).await;
    assert_eq!(page["folders"][0]["found"], false);
    std::fs::rename(&away, &folder).unwrap();
    let page = h.json("GET", "/files", Value::Null).await;
    assert_eq!(page["folders"][0]["found"], true);
    assert_eq!(page["folders"][0]["incomplete"], true);
    assert_eq!(page["files"], 1);
    super::super::files::read_folders(&h.app).await.unwrap().unwrap();
    let page = h.json("GET", "/files", Value::Null).await;
    assert!(page["folders"][0].get("incomplete").is_none());
    assert_eq!(page["files"], 1);
}

#[tokio::test]
async fn removing_a_folder_hides_omitted_names_even_before_cleanup_finishes() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let folder = papers(&h);
    assert!(super::super::files::add_folder(&h.app, &folder).is_ok());
    super::super::files::read_folders(&h.app).await.unwrap().unwrap();
    let page = h.json("GET", "/files", Value::Null).await;
    assert_eq!(page["left_out_files"][0]["name"], "passwords.txt");
    h.app.update_config(crate::app::ConfigChange::edit(|cfg| cfg.sources.folders.clear())).unwrap();
    let after = h.json("GET", "/files", Value::Null).await;
    assert_eq!(after["left_out"], 0);
    assert_eq!(after["left_out_files"], json!([]));
}

#[tokio::test]
async fn a_reply_comes_with_the_passages_it_cites() {
    let llm = Arc::new(ScriptedLlm::new(vec![
        ScriptedLlm::tool_call("search_knowledge", json!({"query": "deposit"})),
        Message::assistant("The deposit is 1,800 euros [f1], as far as I can see [f8]."),
    ]));
    let h = harness(llm.clone(), true, |_| {}).await;
    let folder = papers(&h);
    h.json("POST", "/files/folders", json!({"path": folder})).await;
    super::super::files::read_folders(&h.app).await.unwrap().unwrap();
    // Saving settings makes the model client anew.
    h.app.llm.swap(llm.clone());

    let events = h.send("POST", "/chat", json!({"message": "How much is my deposit?"})).await.events().until("done").await;
    let done = events.last().unwrap();
    let written: String = events.iter().filter(|e| e["type"] == "text").filter_map(|e| e["text"].as_str()).collect();
    assert!(written.ends_with("euros [1], as far as I can see."), "the numbers are there while it is written: {written}");
    assert_eq!(done["text"], "The deposit is 1,800 euros [1], as far as I can see.");
    let source = &done["sources"][0];
    assert_eq!((&source["number"], &source["name"], &source["place"]), (&json!(1), &json!("lease.md"), &json!("lines 1–2")));
    assert!(source["quote"].as_str().unwrap().contains("1,800"));

    // The model is told what the passages are, and gets them as outside content.
    let asked = std::mem::take(&mut *llm.requests.lock().unwrap());
    let seen = serde_json::to_string(&asked.last().unwrap().messages).unwrap();
    assert!(seen.contains("[f1] lease.md, lines 1–2") && seen.contains("mark such as [f3]"), "{seen}");
    drop(asked);

    // The saved conversation shows the same, and the file can be shown in its folder.
    let sid = h.app.store.last_conversation().unwrap();
    let saved = h.json("GET", &format!("/sessions/{sid}"), Value::Null).await;
    let reply = saved["messages"].as_array().unwrap().iter().rfind(|m| m["role"] == "assistant").unwrap().clone();
    assert_eq!((&reply["content"], &reply["sources"]), (&done["text"], &done["sources"]));
    let shown = h.json("POST", "/files/reveal", json!({"session_id": sid, "mark": 1})).await;
    assert!(shown["shown"].as_str().unwrap().ends_with("lease.md"));
    assert_eq!(h.send("POST", "/files/reveal", json!({"session_id": sid, "mark": 2})).await.status, 404);

    // The folders are this computer's, not a paired phone's.
    assert!(!super::super::auth::another_device_may_call(&axum::http::Method::GET, "/api/files"));
}

const VERIFY: &str = "/files/citation";

async fn cited_lease(app: &Arc<App>) -> (std::path::PathBuf, String) {
    let dir = dunce::canonicalize(app.cfg().home.parent().unwrap()).unwrap().join("Letters");
    std::fs::create_dir(&dir).unwrap();
    std::fs::write(dir.join("terms.txt"), "Deposit 1800").unwrap();
    assert!(super::super::files::add_folder(app, dir.to_str().unwrap()).is_ok());
    super::super::files::read_folders(app).await.unwrap().unwrap();
    let id = app.store.create_session("", "user").unwrap();
    let hits = crate::my_files::search(&app.store, &app.cfg(), &id, "deposit", 1).unwrap().unwrap();
    assert!(hits.contains("[f1]"));
    app.store.append_message(&id, &Message::assistant("See the deposit [f1].")).unwrap();
    (dir, id)
}

#[tokio::test]
async fn memory_context_uses_the_citations_shown_across_one_assistant_reply() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let (_, id) = cited_lease(&h.app).await;
    let store = &h.app.store;
    let memory = store.insert_memory("profile", "Use euros", "", 1.0, "user", None, true, "").unwrap();
    let fact = store.get_memory(memory).unwrap().unwrap();
    let mut step = ScriptedLlm::tool_call("search_knowledge", json!({"query":"deposit"}));
    step.content = Some("First check [f1].".into());
    let result = Message::tool(step.tool_calls[0].id.clone(), "Deposit 1800");
    for message in [Message::user("How much?"), step, result, Message::assistant("The amount is 1,800 [f1].")] {
        store.append_message(&id, &message).unwrap();
    }
    let reply = store.load_messages(&id).unwrap();
    store.record_answer(&id, &reply, None, vec![(&fact).into()]).unwrap();
    for message in [Message::user("Next?"), Message::assistant("Check the terms [f1].")] {
        store.append_message(&id, &message).unwrap();
    }
    let route = format!("/sessions/{id}/answer-context");
    let inspect = |answer: &str| json!({"action":"inspect","position":2,"answer":answer});
    let shown = "First check [1].\n\nThe amount is 1,800 [2].";
    let view = h.json("POST", &route, inspect(shown)).await;
    assert_eq!(view["supplied"][0]["id"], memory);
    assert_eq!(h.send("POST", &route, inspect("The amount is 1,800 [1].")).await.status, 409);
    assert_eq!(h.send("POST", &route, inspect("Check the terms [1].")).await.status, 409);
}

#[tokio::test]
async fn a_reindexed_change_keeps_the_original_quote_out_of_phone_history() {
    let mac = crate::server::phones::tests::mac(vec![], |_| {}).await;
    let app = &mac.st.app;
    let (dir, id) = cited_lease(app).await;
    let phone = mac.pair().await;
    let history = format!("/sessions/{id}");
    let original = phone.json("GET", &history, Value::Null).await;
    assert_eq!(original["messages"][0]["sources"][0]["quote"], "Deposit 1800");

    std::fs::write(dir.join("terms.txt"), "Deposit 18000").unwrap();
    super::super::files::read_folders(app).await.unwrap().unwrap();
    assert_eq!(phone.json("POST", VERIFY, json!({"session_id":id,"mark":1})).await, json!({"status":"changed"}));
    let saved = phone.json("GET", &history, Value::Null).await;
    let source = &saved["messages"][0]["sources"][0];
    assert_eq!(source["mark"], 1);
    for field in ["quote", "heading", "path"] {
        assert_eq!(source[field], "", "{field}");
    }

    std::fs::write(dir.join("terms.txt"), "Deposit 1800").unwrap();
    super::super::files::read_folders(app).await.unwrap().unwrap();
    let restored = phone.json("GET", &history, Value::Null).await;
    assert_eq!(restored["messages"][0]["sources"], original["messages"][0]["sources"]);
}

#[tokio::test]
async fn a_moved_passage_gets_a_new_mark_without_rewriting_the_old_one() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let (dir, id) = cited_lease(&h.app).await;
    std::fs::write(dir.join("terms.txt"), "\nDeposit 1800").unwrap();
    super::super::files::read_folders(&h.app).await.unwrap().unwrap();
    let hits = crate::my_files::search(&h.app.store, &h.app.cfg(), &id, "deposit", 1).unwrap().unwrap();
    assert!(hits.contains("[f2] terms.txt, line 2"), "{hits}");
    assert_eq!(crate::my_files::search(&h.app.store, &h.app.cfg(), &id, "deposit", 1).unwrap().unwrap(), hits);
    h.app.store.append_message(&id, &Message::assistant("Look again [f2].")).unwrap();
    for (mark, status) in [(1, "moved"), (2, "current")] {
        let result = h.json("POST", VERIFY, json!({"session_id":id, "mark":mark})).await;
        assert_eq!(result, json!({"status":status,"place":"line 2","quote":"Deposit 1800"}));
    }
    let saved = h.json("GET", &format!("/sessions/{id}"), Value::Null).await;
    assert_eq!(saved["messages"][0]["sources"][0]["quote"], "");
    assert_eq!(saved["messages"][1]["sources"][0]["quote"], "Deposit 1800");
}

#[tokio::test]
async fn a_citation_follows_an_inserted_paragraph_but_distrusts_a_changed_number() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let (dir, id) = cited_lease(&h.app).await;
    let body = json!({"session_id":id, "mark":1});
    let file = dir.join("terms.txt");
    assert_eq!(h.json("POST", VERIFY, body.clone()).await, json!({"status":"current","place":"line 1","quote":"Deposit 1800"}));
    std::fs::write(&file, "Title\n\nDeposit 1800\nOther terms").unwrap();
    assert_eq!(h.json("POST", VERIFY, body.clone()).await, json!({"status":"moved","place":"line 3","quote":"Deposit 1800"}));
    for text in ["Title\n\nDeposit 1801\nOther terms", "Deposit 18000", "Deposit 1800\nDeposit 1800"] {
        std::fs::write(&file, text).unwrap();
        assert_eq!(h.json("POST", VERIFY, body.clone()).await, json!({"status":"changed"}));
    }
    std::fs::remove_file(&file).unwrap();
    assert_eq!(h.json("POST", VERIFY, body.clone()).await, json!({"status":"missing"}));
    std::fs::rename(&dir, dir.with_file_name("Offline")).unwrap();
    assert_eq!(h.json("POST", VERIFY, body).await, json!({"status":"unavailable"}));
    let stored = h.json("GET", &format!("/sessions/{id}"), Value::Null).await;
    assert_eq!(stored["messages"][0]["sources"][0]["quote"], "");
    assert_eq!(stored["messages"][0]["sources"][0]["path"], "");
    assert_eq!(h.app.store.load_messages(&id).unwrap()[0].text(), "See the deposit [f1].");
}

#[tokio::test]
async fn a_paired_citation_is_bound_to_a_real_reply_and_an_active_folder() {
    let mac = crate::server::phones::tests::mac(vec![], |_| {}).await;
    let app = &mac.st.app;
    let (dir, id) = cited_lease(app).await;
    let body = json!({"session_id":id,"mark":1});
    assert_eq!(mac.call("POST", VERIFY, "no-such-key", body.clone()).await.status(), 401);
    let phone = mac.pair().await;
    assert_eq!(phone.json("POST", VERIFY, body.clone()).await, json!({"status":"current","place":"line 1","quote":"Deposit 1800"}));
    let other = app.store.create_session("", "user").unwrap();
    crate::my_files::search(&app.store, &app.cfg(), &other, "deposit", 1).unwrap().unwrap();
    app.store.append_message(&other, &Message::user("See [f1]")).unwrap();
    app.store.append_message(&other, &Message::assistant("Example code only: '[f9]' and `[f1]`.")).unwrap();
    assert_eq!(phone.json("POST", VERIFY, json!({"session_id":other,"mark":1})).await, json!({"status":"unavailable"}));
    assert_eq!(phone.json("POST", VERIFY, json!({"session_id":id,"mark":2})).await, json!({"status":"unavailable"}));
    assert_eq!(phone.send("POST", "/files/reveal", body.clone()).await.status(), 404);
    let path = dir.join("terms.txt");
    std::fs::write(&path, "Deposit 1800\nDetails to follow").unwrap();
    assert_eq!(phone.json("POST", VERIFY, body.clone()).await["quote"], "Deposit 1800");
    app.update_config(crate::app::ConfigChange::edit(|cfg| cfg.sources.folders.clear())).unwrap();
    assert_eq!(phone.json("POST", VERIFY, body).await, json!({"status":"unavailable"}));
    let saved = phone.json("GET", &format!("/sessions/{id}"), Value::Null).await;
    assert_eq!(saved["messages"][0]["sources"][0]["quote"], "");
}

#[tokio::test]
async fn source_card_counts_only_reachable_folders_before_the_next_scan() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let folder = papers(&h);
    let notes = dunce::canonicalize(h.dir.path()).unwrap().join("Notes");
    std::fs::create_dir(&notes).unwrap();
    std::fs::write(notes.join("Agenda.txt"), "Orchard meeting").unwrap();
    assert!(super::super::files::add_folder(&h.app, &folder).is_ok());
    assert!(super::super::files::add_folder(&h.app, notes.to_str().unwrap()).is_ok());
    super::super::files::read_folders(&h.app).await.unwrap().unwrap();
    let before = h.json("GET", "/sources", Value::Null).await;
    assert_eq!(before["documents"]["indexed"], 2);
    assert_eq!(before["documents"]["left_out"], 1);
    assert_eq!(before["documents"]["scan"], "complete");

    let away = h.dir.path().join("Away");
    std::fs::rename(&folder, &away).unwrap();
    let library = h.json("GET", "/library", Value::Null).await;
    let selected = library["sources"].as_array().unwrap().iter().find(|s| s["id"] == "documents").unwrap();
    assert_eq!(selected["status"], "partial");
    assert_eq!(selected["count"], 1);
    let page = h.json("GET", "/sources", Value::Null).await;
    assert_eq!(page["documents"]["folders"], before["documents"]["folders"]);
    assert_eq!(page["documents"]["scan"], "incomplete");
    assert_eq!(page["documents"]["indexed"], 1);
    assert_eq!(page["documents"]["left_out"], 0);

    std::fs::rename(&away, &folder).unwrap();
    let restored = h.json("GET", "/sources", Value::Null).await;
    assert_eq!(restored["documents"]["scan"], "complete");
    assert_eq!(restored["documents"]["indexed"], 2);
    assert_eq!(restored["documents"]["left_out"], 1);
}

#[tokio::test]
async fn an_unavailable_folder_stays_listed_without_stale_files_or_omitted_names() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let folder = papers(&h);
    assert!(super::super::files::add_folder(&h.app, &folder).is_ok());
    super::super::files::read_folders(&h.app).await.unwrap().unwrap();
    let before = h.json("GET", "/files", Value::Null).await;
    assert_eq!(before["files"], 1);
    assert_eq!(before["left_out_files"][0]["name"], "passwords.txt");

    let away = h.dir.path().join("Away");
    std::fs::rename(&folder, &away).unwrap();
    let page = h.json("GET", "/files", Value::Null).await;
    let row = &page["folders"][0];
    assert_eq!(row["path"], folder);
    assert_eq!(row["found"], false);
    assert_eq!(row["files"], 0);
    assert_eq!(row["left_out"], 0);
    assert_eq!(page["files"], 0);
    assert_eq!(page["left_out"], 0);
    assert_eq!(page["left_out_files"], json!([]));
    let source = h.json("GET", "/sources", Value::Null).await;
    assert_eq!(source["documents"]["connected"], true);
    assert_eq!(source["documents"]["scan"], "incomplete");
    assert_eq!(source["documents"]["indexed"], 0);

    std::fs::rename(&away, &folder).unwrap();
    let restored = h.json("GET", "/files", Value::Null).await;
    assert_eq!(restored["folders"][0]["found"], true);
    assert_eq!(restored["files"], 1);
    assert_eq!(restored["left_out_files"][0]["name"], "passwords.txt");
}

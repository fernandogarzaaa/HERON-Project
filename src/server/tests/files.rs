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

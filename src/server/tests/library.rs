use super::*;

mod evidence;

#[tokio::test]
async fn mac_library_explicit_off_sources_explain_what_to_connect() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    std::fs::write(mac(&h).join("Manual.md"), "Summer schedule").unwrap();
    finish(&h, "enable").await;
    for source in ["email", "calendar", "documents"] {
        let page = h.json("POST", "/library/search", json!({"query":"summer", "source":source})).await;
        assert_eq!(page["matches"], json!([]));
        let issues = page["issues"].as_array().unwrap();
        assert_eq!(issues.len(), 1, "{source}");
        assert!(issues[0].as_str().unwrap().contains("Connections"), "{source}");
    }
    let all = h.json("POST", "/library/search", json!({"query":"summer","source":"all"})).await;
    assert_eq!(all["issues"], json!([]));
    assert_eq!(all["matches"][0]["title"], "Manual.md");
    assert!(h.app.cfg().sources.folders.is_empty());
    for (source, local) in [("email", "mail_local"), ("calendar", "calendar_local")] {
        assert!(h.app.store.kv_get(local).is_none());
        h.app.store.kv_set(local, "1").unwrap();
        h.app.store.upsert_knowledge(local, "test", "Winter", "December", 42).unwrap();
        let page = h.json("POST", "/library/search", json!({"query":"summer", "source":source})).await;
        assert_eq!(page["matches"], json!([]));
        assert_eq!(page["issues"], json!([]));
    }
}

#[tokio::test]
async fn mac_library_checks_the_access_revision_before_reading_a_query() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    assert!(status(&h).await["scope_revision"].is_null());
    std::fs::write(mac(&h).join("Reserve.md"), "Tamarind").unwrap();
    let saved = finish(&h, "enable").await;
    let scope = saved["scope_revision"].as_str().unwrap();
    assert!(!scope.is_empty());
    let request = json!({"query":"Tamarind","source":"mac","scope_revision":scope});
    let page = h.json("POST", "/library/search", request.clone()).await;
    assert_eq!(page["scope_revision"], scope);
    assert_eq!(page["matches"][0]["title"], "Reserve.md");
    h.app.store.kv_set("mail_local", "1").unwrap();
    let current = status(&h).await;
    assert_ne!(current["scope_revision"], scope);
    assert_eq!(h.send("POST", "/library/search", request.clone()).await.status, 403);
    h.app
        .store
        .upsert_knowledge("mail_local", "b", "Tamarind", "A new line", 92)
        .unwrap();
    assert_eq!(current["scope_revision"], status(&h).await["scope_revision"]);
    h.app.update_config(ConfigChange::edit(|cfg| cfg.inherit.days += 1)).unwrap();
    let adjusted = status(&h).await;
    assert_ne!(current["scope_revision"], adjusted["scope_revision"]);
    assert_eq!(finish(&h, "disable").await["state"], "off");
    assert!(status(&h).await["scope_revision"].is_null());
    let again = finish(&h, "enable").await;
    assert_ne!(again["scope_revision"], adjusted["scope_revision"]);
    assert_eq!(h.send("POST", "/library/search", request).await.status, 403);
}

#[tokio::test]
async fn mac_library_follow_up_search_keeps_current_grants_without_broadening_file_access() {
    for source in ["all", "email", "calendar"] {
        let llm = Arc::new(ScriptedLlm::new(vec![
            ScriptedLlm::tool_call("search_knowledge", json!({"query":"hazelnut","source":"email"})),
            Message::assistant("Found the first note."),
            ScriptedLlm::tool_call("search_knowledge", json!({"query":"walnut","source":source})),
            Message::assistant("Checked the follow-up."),
        ]));
        let h = harness(llm.clone(), true, |_| {}).await;
        std::fs::write(mac(&h).join("walnut.md"), "Outside the follow-up scope").unwrap();
        let store = &h.app.store;
        store.kv_set("mail_local", "1").unwrap();
        store.kv_set("calendar_local", "1").unwrap();
        store.upsert_knowledge("mail_local", "first", "Hazelnut", "First meeting", 100).unwrap();
        for (base, body) in [
            ("mail_local", "Available mail"),
            ("calendar_local", "Available calendar"),
            ("google_email", "Former mail"),
            ("microsoft_calendar", "Former calendar"),
        ] {
            store.upsert_knowledge(base, "second", "Walnut", body, 101).unwrap();
        }
        assert_eq!(finish(&h, "enable").await["content"], 1);
        h.app.llm.swap(llm.clone());
        let id = store.create_session("Follow up", "user").unwrap();
        for message in ["Find my hazelnut note.", "Now check walnut."] {
            let body = json!({"session_id":id, "message":message});
            let reply = h.send("POST", "/chat", body).await;
            assert_eq!(reply.status, 200);
            let _ = reply.text().await;
            assert_eq!(store.kv_get(&format!("tainted:{id}")).as_deref(), Some("1"));
        }
        let requests = std::mem::take(&mut *llm.requests.lock().unwrap());
        assert!(requests.len() >= 4);
        let text = serde_json::to_string(&requests.last().unwrap().messages).unwrap();
        assert!(text.contains("First meeting"));
        assert_eq!(text.contains("Available mail"), source != "calendar");
        assert_eq!(text.contains("Available calendar"), source != "email");
        assert!(!text.contains("Former calendar") && !text.contains("Former mail"));
        assert!(!text.contains("Outside the follow-up scope") && !text.contains("walnut.md"));
    }
}

#[tokio::test]
async fn mac_library_desktop_chat_respects_current_mail_grants_for_all_and_email() {
    for selection in ["all", "email"] {
        let llm = Arc::new(ScriptedLlm::new(vec![
            ScriptedLlm::tool_call("search_knowledge", json!({"query":"walnut","source":selection})),
            Message::assistant("Found the saved note."),
        ]));
        let h = harness(llm.clone(), true, |_| {}).await;
        mac(&h);
        h.app.store.kv_set("mail_local", "1").unwrap();
        h.app
            .store
            .upsert_knowledge("mail_local", "a", "Walnut", "Available meeting", 103)
            .unwrap();
        h.app
            .store
            .upsert_knowledge("google_email", "b", "Walnut", "Former meeting", 105)
            .unwrap();
        finish(&h, "enable").await;
        h.app.llm.swap(llm.clone());
        h.send("POST", "/chat", json!({"message":"What came in about walnut?"}))
            .await
            .events()
            .until("done")
            .await;
        let asked = std::mem::take(&mut *llm.requests.lock().unwrap());
        assert!(asked.len() >= 2);
        let text = serde_json::to_string(&asked.last().unwrap().messages).unwrap();
        assert!(text.contains("Available meeting"));
        assert!(!text.contains("Former meeting"));
    }
}

fn mac(h: &Harness) -> std::path::PathBuf {
    let root = h.dir.path().join("test-mac");
    std::fs::create_dir_all(&root).unwrap();
    dunce::canonicalize(root).unwrap()
}

async fn status(h: &Harness) -> Value {
    h.json("GET", "/library", Value::Null).await
}

async fn finish(h: &Harness, action: &str) -> Value {
    let body = if action == "enable" {
        json!({"action": action, "consent": true})
    } else {
        json!({"action": action})
    };
    let mut page = h.json("POST", "/library", body).await;
    for _ in 0..300 {
        if page["state"] != "scanning" {
            return page;
        }
        tokio::time::sleep(std::time::Duration::from_millis(20)).await;
        page = status(h).await;
    }
    panic!("The isolated scan never finished");
}

async fn find(h: &Harness, query: &str, source: &str) -> Vec<Value> {
    let page = h
        .json("POST", "/library/search", json!({"source": source, "query": query, "limit": 20}))
        .await;
    page["matches"].as_array().unwrap().clone()
}

#[tokio::test]
async fn mac_library_requires_explicit_desktop_consent_and_never_takes_a_remote_path() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let initial = status(&h).await;
    assert_eq!(initial["enabled"], false);
    assert_eq!(initial["state"], "off");
    let yes = json!({"action": "enable", "consent": true});
    for bad in [
        json!({"action":"enable"}),
        json!({"action":"enable","consent":false}),
        json!({"action":"refresh"}),
    ] {
        assert!(matches!(h.send("POST", "/library", bad).await.status, 400 | 403 | 409 | 422));
    }
    assert_eq!(h.send("POST", "/library/search", json!({"query":"records"})).await.status, 403);
    let invalid = json!({"action":"enable","consent":true,"folder":mac(&h)});
    assert!(matches!(h.send("POST", "/library", invalid).await.status, 400 | 422));
    let headers = "x-heron-token: test-token\r\nsec-fetch-site: same-origin\r\n";
    for (method, path, data) in [
        ("POST", "/api/library", yes.clone()),
        ("GET", "/api/library", Value::Null),
        ("POST", "/api/library/search", json!({"query":"paper"})),
    ] {
        assert_eq!(h.request(method, path, data, headers).await.status, 403);
    }
    let remote = harness(scripted(vec![]), true, |cfg| cfg.server.bind = "0.0.0.0".into()).await;
    assert_eq!(remote.send("POST", "/library", yes).await.status, 403);
    assert_eq!(status(&h).await["state"], "off");
}

#[tokio::test]
async fn mac_library_finds_deep_folders_filenames_code_and_file_contents_without_changing_selected_folders() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let root = mac(&h);
    let deep = (0..19).fold(root.join("Tamarind"), |dir, n| dir.join(n.to_string()));
    std::fs::create_dir_all(&deep).unwrap();
    std::fs::write(deep.join("notes.md"), "The transport plan is codenamed oxcart.").unwrap();
    std::fs::write(root.join("Música Festival.jpg"), [0, 1, 2, 3]).unwrap();
    std::fs::write(root.join("parser.rs"), "fn main() { let starboard = 7; }").unwrap();
    let before = h.json("GET", "/files", Value::Null).await;
    let page = finish(&h, "enable").await;
    assert_eq!(page["state"], "complete", "{page}");
    assert_eq!(page["files"], 3);
    assert_eq!(page["content"], 2);
    assert!(page["folders"].as_i64().unwrap() >= 20);
    let after = h.json("GET", "/files", Value::Null).await;
    assert_eq!(before["folders"], after["folders"]);
    let found = find(&h, "Tamarind", "mac").await;
    assert_eq!(found[0]["kind"], "folder");
    assert_eq!(found[0]["title"], "Tamarind");
    assert_eq!(find(&h, "stival", "mac").await[0]["title"], "Música Festival.jpg");
    assert_eq!(find(&h, "musica", "mac").await[0]["title"], "Música Festival.jpg");
    let hits = find(&h, "oxcart", "all").await;
    assert!(hits[0]["location"].as_str().unwrap().ends_with("notes.md"));
    assert!(hits[0]["excerpt"].as_str().unwrap().contains("transport plan"));
    assert_eq!(find(&h, "starboard", "mac").await[0]["title"], "parser.rs");
    assert!(find(&h, "transport plan", "email").await.is_empty());
    assert!(!status(&h).await.to_string().contains("oxcart"));
}

#[tokio::test]
async fn mac_library_separates_readable_documents_from_locked_and_image_only_files() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let root = mac(&h);
    let samples = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/documents");
    for file in [
        "manual.pdf", "lease.docx", "lease.odt", "plan.pptx", "budget.xls", "budget.xlsx",
        "budget.ods", "scan.pdf", "locked.pdf",
    ] {
        std::fs::copy(samples.join(file), root.join(file)).unwrap();
    }
    std::fs::write(root.join("sales.tsv"), "Item\tUnits\nClementines\t10\n").unwrap();
    std::fs::write(root.join("agenda.html"), "<p>Plenary meeting</p><script>concealedKeyword()</script>").unwrap();
    let report = finish(&h, "enable").await;
    assert_eq!(report["state"], "complete", "{report}");
    assert_eq!(report["files"], 11);
    assert_eq!(report["content"], 9);
    assert_eq!(report["unreadable"], 0, "a locked document is no missing location");
    for (query, expected) in [
        ("eight seconds", vec!["manual.pdf"]),
        ("deposit", vec!["lease.docx", "lease.odt"]),
        ("boiler", vec!["budget.ods", "budget.xls", "budget.xlsx", "manual.pdf"]),
        ("boiler service", vec!["budget.ods", "budget.xls", "budget.xlsx"]),
        ("willow", vec!["plan.pptx"]),
        ("clementines", vec!["sales.tsv"]),
        ("plenary", vec!["agenda.html"]),
        ("concealedKeyword", vec![]),
        ("scan.pdf", vec!["scan.pdf"]),
        ("locked.pdf", vec!["locked.pdf"]),
    ] {
        let hits = find(&h, query, "mac").await;
        let mut files: Vec<_> = hits.iter().map(|hit| hit["title"].as_str().unwrap()).collect();
        files.sort_unstable();
        assert_eq!(files, expected, "{query}");
    }

    std::fs::remove_file(root.join("locked.pdf")).unwrap();
    let recovered = finish(&h, "refresh").await;
    assert_eq!(recovered["state"], "complete", "{recovered}");
    assert_eq!(recovered["files"], 10);
    assert_eq!(recovered["content"], 9);
    assert!(find(&h, "locked.pdf", "mac").await.is_empty());
}

#[tokio::test]
async fn mac_library_keeps_results_across_batches_and_drops_replaced_files() {
    use std::time::Instant;

    async fn scan(h: &Harness, action: &str, expected: usize) -> u128 {
        let started = Instant::now();
        let request = if action == "enable" { json!({"action":"enable","consent":true}) } else { json!({"action":action}) };
        let mut result = h.json("POST", "/library", request).await;
        while result["state"] == "scanning" {
            assert!(started.elapsed() < std::time::Duration::from_secs(180), "Scan did not finish");
            tokio::time::sleep(std::time::Duration::from_millis(25)).await;
            result = status(h).await;
        }
        assert_eq!(result["state"], "complete", "{result}");
        assert_eq!(result["files"], expected);
        assert_eq!(result["content"], expected);
        assert_eq!(result["unreadable"], 0);
        started.elapsed().as_millis()
    }

    let h = harness(scripted(vec![]), true, |_| {}).await;
    let root = mac(&h);
    let total = if cfg!(debug_assertions) { 541 } else { 20_001 };
    let folder = |n: usize| root.join(format!("Project-{:03}", n / 100));
    let file = |n| folder(n).join(format!("Notes-{n:05}.md"));
    let mut bytes = 0;
    for n in 0..total {
        if n % 100 == 0 {
            std::fs::create_dir(folder(n)).unwrap();
        }
        let text = format!("# Minutes\n\nReview ticket juniper{n:05} with the product team.\n\n{}\n", "Check the shipping dates. ".repeat(9));
        std::fs::write(file(n), &text).unwrap();
        bytes += text.len();
    }
    let initial = scan(&h, "enable", total).await;
    let mut times = vec![];
    for n in [0, 99, 100, total / 2, total - 1] {
        let query = format!("juniper{n:05}");
        let start = Instant::now();
        let hits = find(&h, &query, "mac").await;
        times.push(start.elapsed().as_micros());
        assert_eq!(hits.len(), 1);
        assert_eq!(hits[0]["location"], file(n).to_str().unwrap());
        assert!(hits[0]["excerpt"].as_str().unwrap().contains(&query));
    }
    assert_eq!(find(&h, "shipping", "mac").await.len(), 20);
    assert!(find(&h, "juniper80000", "mac").await.is_empty());
    let unchanged = scan(&h, "refresh", total).await;
    std::fs::write(file(99), "The revised milestone is Ponderosa.").unwrap();
    std::fs::remove_file(file(100)).unwrap();
    let changed = scan(&h, "refresh", total - 1).await;
    for obsolete in ["juniper00099", "juniper00100"] {
        assert!(find(&h, obsolete, "mac").await.is_empty());
    }
    let hits = find(&h, "Ponderosa", "mac").await;
    assert_eq!(hits.len(), 1);
    assert_eq!(hits[0]["location"], file(99).to_str().unwrap());
    assert_eq!(finish(&h, "disable").await["enabled"], false);
    eprintln!("scan batches {}", json!({
        "files": total, "bytes": bytes, "first_ms": initial, "unchanged_ms": unchanged,
        "changed_ms": changed, "query_us": times
    }));
}

#[tokio::test]
async fn mac_library_refreshes_changed_and_removed_paths_and_clears_only_its_own_index() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let root = mac(&h);
    let note = root.join("Ledger.txt");
    std::fs::write(&note, "Indigo freight").unwrap();
    h.app
        .store
        .upsert_knowledge("mail_local", "parcel", "Delivery", "Indigo shipment", 10)
        .unwrap();
    h.app.store.kv_set("mail_local", "1").unwrap();
    finish(&h, "enable").await;
    assert_eq!(find(&h, "Indigo", "all").await.len(), 2);
    std::fs::write(&note, "Saffron supplies revised").unwrap();
    assert!(find(&h, "Indigo", "mac").await.is_empty());
    finish(&h, "refresh").await;
    assert_eq!(find(&h, "Saffron", "mac").await.len(), 1);
    std::fs::remove_file(&note).unwrap();
    assert!(find(&h, "Saffron", "mac").await.is_empty());
    assert_eq!(finish(&h, "refresh").await["files"], 0);
    let off = finish(&h, "disable").await;
    assert_eq!(off["enabled"], false);
    assert_eq!(off["content"], 0);
    assert_eq!(h.app.store.knowledge_count("mail_local"), 1);
    assert_eq!(h.send("POST", "/library/search", json!({"query":"Ledger"})).await.status, 403);
}

#[tokio::test]
async fn mac_library_skips_protected_items_and_does_not_follow_aliases() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let root = mac(&h);
    std::fs::write(root.join("passwords.md"), "mulberry must stay outside").unwrap();
    std::fs::write(root.join("report.txt"), "password: example99! mulberry").unwrap();
    std::fs::write(root.join("allowed.txt"), "quince materials").unwrap();
    #[cfg(unix)]
    {
        let outside = h.dir.path().join("separate");
        std::fs::create_dir_all(&outside).unwrap();
        std::fs::write(outside.join("other.txt"), "mulberry").unwrap();
        std::os::unix::fs::symlink(&outside, root.join("link")).unwrap();
        std::os::unix::fs::symlink(root.join("passwords.md"), root.join("alias.md")).unwrap();
    }
    let page = finish(&h, "enable").await;
    assert!(page["omitted"].as_i64().unwrap() >= 2);
    assert_eq!(find(&h, "quince", "all").await.len(), 1);
    assert!(find(&h, "mulberry", "all").await.is_empty());
    assert!(find(&h, "passwords", "mac").await.is_empty());
    assert!(find(&h, "alias.md", "mac").await.is_empty());
}

#[tokio::test]
async fn mac_library_groups_authorized_sources_honestly_without_activating_history() {
    let h = harness(scripted(vec![]), true, |cfg| cfg.inherit.enabled = false).await;
    let root = mac(&h);
    let paper = root.join("Seville.txt");
    std::fs::write(&paper, "The next Seville workshop").unwrap();
    let db = &h.app.store;
    db.kv_set("mail_local", "1").unwrap();
    db.kv_set("calendar_local", "1").unwrap();
    db.upsert_knowledge("mail_local", "a", "Invitation", "Seville workshop", 15)
        .unwrap();
    db.upsert_knowledge("calendar_local", "b", "Meet in Seville", "Studio", 20).unwrap();
    let page = finish(&h, "enable").await;
    let sources = page["sources"].as_array().unwrap();
    let source = |id: &str| sources.iter().find(|s| s["id"] == id).unwrap();
    assert_eq!(source("email")["count"], 1);
    assert_eq!(source("calendar")["count"], 1);
    assert_eq!(source("history")["status"], "off");
    assert!(!h.app.cfg().inherit.enabled);
    let rows = find(&h, "Seville", "all").await;
    for kind in ["email", "calendar", "file"] {
        assert!(rows.iter().any(|item| item["kind"] == kind), "{kind} missing");
    }
    assert_eq!(find(&h, "Seville", "email").await[0]["title"], "Invitation");
    assert_eq!(find(&h, "Seville", "calendar").await[0]["title"], "Meet in Seville");
    let page = h
        .json("POST", "/library/search", json!({"query":"Seville", "source":"history"}))
        .await;
    assert_eq!(page["matches"], json!([]));
    assert!(!page["issues"].as_array().unwrap().is_empty());
    for query in [
        json!({"query":""}),
        json!({"query":"ok","source":"unlisted"}),
        json!({"query":"ok","limit":0}),
    ] {
        assert!(matches!(h.send("POST", "/library/search", query).await.status, 400 | 422));
    }
}

async fn search_in_new_chat(h: &Harness, message: &str, args: Value) -> String {
    let llm = Arc::new(ScriptedLlm::new(vec![
        ScriptedLlm::tool_call("search_knowledge", args),
        Message::assistant("Checked the results."),
    ]));
    h.app.llm.swap(llm.clone());
    h.send("POST", "/chat", json!({"message":message})).await.events().until("done").await;
    let requests = std::mem::take(&mut *llm.requests.lock().unwrap());
    assert!(requests[0].tools.iter().any(|tool| tool["function"]["name"] == "search_knowledge"));
    requests.last().unwrap().messages.iter().rev().find(|m| m.role == "tool").unwrap().text().to_owned()
}

#[tokio::test]
async fn mac_library_default_chat_search_keeps_short_names_skipped_by_profile_search() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    std::fs::write(mac(&h).join("IT notes.md"), "IT inventory at Juniper Hall").unwrap();
    assert_eq!(finish(&h, "enable").await["content"], 1);
    assert_eq!(find(&h, "IT", "mac").await[0]["title"], "IT notes.md");
    let result = search_in_new_chat(&h, "Find my IT notes.", json!({"query":"IT"})).await;
    assert!(result.contains("IT notes.md") && result.contains("Juniper Hall"), "{result}");
}

#[tokio::test]
async fn mac_library_chat_shows_when_the_matching_ai_session_was_active() {
    let h = harness(scripted(vec![]), true, |cfg| cfg.inherit.enabled = true).await;
    write_unfinished_session(&h, at_the_limit());
    mac(&h);
    finish(&h, "enable").await;
    let session = &find(&h, "cart", "history").await[0];
    let activity = crate::util::fmt_ts(session["updated_at"].as_i64().unwrap());
    let result = search_in_new_chat(&h, "When did I work on the cart in Codex?", json!({"source":"history","query":"cart"})).await;
    assert!(result.contains("Add a cart page") && result.contains("Codex") && result.contains("shop"), "{result}");
    assert!(result.contains(&activity), "{result}");
}

#[tokio::test]
async fn mac_library_disabled_keeps_selected_passages_and_mail_in_new_chat() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let root = mac(&h);
    let selected = root.join("Selected");
    std::fs::create_dir(&selected).unwrap();
    std::fs::write(selected.join("Map.md"), "Linden meeting room").unwrap();
    std::fs::write(root.join("Other.md"), "Linden garden shed").unwrap();
    let folder = selected.to_string_lossy().into_owned();
    h.app.update_config(ConfigChange::edit(|cfg| cfg.sources.folders = vec![folder.clone()])).unwrap();
    crate::my_files::sync::run(&h.app.store, &h.app.cfg(), &|| vec![folder.clone()]).unwrap();
    h.app.store.kv_set("mail_local", "1").unwrap();
    h.app.store.upsert_knowledge("mail_local", "a", "Linden", "Agenda received", 100).unwrap();
    assert_eq!(finish(&h, "enable").await["content"], 2);
    assert_eq!(finish(&h, "disable").await["enabled"], false);
    let result = search_in_new_chat(&h, "Where is the Linden meeting?", json!({"query":"Linden"})).await;
    assert!(result.contains("[f1] Map.md") && result.contains("Linden meeting room") && result.contains("Agenda received"), "{result}");
    assert!(!result.contains("garden shed") && !result.contains("Other.md"), "{result}");
}

#[tokio::test]
async fn mac_library_owner_chat_can_locate_a_file_after_consent() {
    let llm = Arc::new(ScriptedLlm::new(vec![
        ScriptedLlm::tool_call("search_knowledge", json!({"query": "copperleaf"})),
        Message::assistant("The file is Board Notes."),
    ]));
    let h = harness(llm.clone(), true, |_| {}).await;
    std::fs::write(mac(&h).join("Board Notes.md"), "Meeting at copperleaf park.").unwrap();
    finish(&h, "enable").await;
    h.app.llm.swap(llm.clone());
    h.send("POST", "/chat", json!({"message":"Find my file about copperleaf."}))
        .await
        .events()
        .until("done")
        .await;
    let asked = std::mem::take(&mut *llm.requests.lock().unwrap());
    let seen = serde_json::to_string(&asked.last().unwrap().messages).unwrap();
    assert!(
        seen.contains("Board Notes.md") && seen.contains("Meeting at copperleaf park."),
        "missing local match"
    );
}

#[tokio::test]
async fn mac_library_does_not_expand_web_or_outside_turns() {
    for outside in [true, false] {
        let llm = Arc::new(ScriptedLlm::new(vec![
            ScriptedLlm::tool_call("search_knowledge", json!({"query":"coleus","source":"mac"})),
            Message::assistant("No matching result here."),
        ]));
        let h = harness(llm.clone(), true, |_| {}).await;
        std::fs::write(mac(&h).join("Kitchen Notes.md"), "The coleus is red-and-gold.").unwrap();
        assert_eq!(finish(&h, "enable").await["content"], 1);
        h.app.llm.swap(llm.clone());
        let body = json!({"message":"Find my file about coleus.","outside":outside});
        let reply = if outside {
            h.send("POST", "/chat", body).await
        } else {
            h.request(
                "POST",
                "/api/chat",
                body,
                "x-heron-token: test-token\r\nsec-fetch-site: same-origin\r\n",
            )
            .await
        };
        reply.events().until("done").await;
        let asked = std::mem::take(&mut *llm.requests.lock().unwrap());
        assert!(asked.len() >= 2);
        let seen = serde_json::to_string(&asked.last().unwrap().messages).unwrap();
        assert!(!seen.contains("Kitchen Notes.md") && !seen.contains("red-and-gold"));
    }
}

#[tokio::test]
async fn mac_library_refresh_while_paused_keeps_completed_results_until_resumed() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let root = mac(&h);
    std::fs::write(root.join("Morning.txt"), "Orchid inventory").unwrap();
    let ready = finish(&h, "enable").await;
    assert_eq!(ready["content"], 1);
    h.app.set_paused(true);
    std::fs::write(root.join("Evening.txt"), "Orchid collection").unwrap();
    let held = finish(&h, "refresh").await;
    assert_eq!(held["content"], 1);
    assert_eq!(held["background_paused"], true);
    assert_eq!(held["scope_revision"], ready["scope_revision"]);
    assert_eq!(find(&h, "orchid", "mac").await.len(), 1);
    h.app.set_paused(false);
    assert_eq!(finish(&h, "refresh").await["content"], 2);
    assert_eq!(find(&h, "orchid", "mac").await.len(), 2);
}

#[tokio::test]
async fn mac_library_removing_a_selected_folder_keeps_only_independent_mac_results() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let root = mac(&h);
    std::fs::write(root.join("Morning.txt"), "Orchid inventory").unwrap();
    let folder = root.to_string_lossy().into_owned();
    h.app.update_config(ConfigChange::edit(|cfg| cfg.sources.folders = vec![folder.clone()])).unwrap();
    let cfg = h.app.cfg();
    crate::my_files::sync::run(&h.app.store, &cfg, &|| vec![folder.clone()]).unwrap();
    let combined = finish(&h, "enable").await;
    assert_eq!(find(&h, "orchid", "documents").await.len(), 1);
    h.app.update_config(ConfigChange::edit(|cfg| cfg.sources.folders.clear())).unwrap();
    assert_ne!(status(&h).await["scope_revision"], combined["scope_revision"]);
    assert!(find(&h, "orchid", "documents").await.is_empty());
    assert_eq!(find(&h, "orchid", "mac").await.len(), 1);
    assert_eq!(finish(&h, "disable").await["enabled"], false);
    assert!(root.join("Morning.txt").is_file());
}

#[tokio::test]
async fn mac_library_paused_then_rescanned_does_not_return_an_old_generation() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let root = mac(&h);
    std::fs::write(root.join("Morning.txt"), "Orchid inventory").unwrap();
    h.app.set_paused(true);
    let paused = finish(&h, "enable").await;
    assert_eq!(paused["state"], "paused");
    assert_eq!(paused["content"], 0);
    h.app.set_paused(false);
    assert_eq!(finish(&h, "refresh").await["content"], 1);
    assert_eq!(find(&h, "orchid", "mac").await.len(), 1);
    for i in 0..190 {
        std::fs::write(root.join(format!("leaf{i}.txt")), "Orchid inventory").unwrap();
    }
    let _ = h.json("POST", "/library", json!({"action":"refresh"})).await;
    let _ = finish(&h, "stop").await;
    assert_eq!(finish(&h, "disable").await["state"], "off");
    assert_eq!(finish(&h, "enable").await["files"], 191);
    let small = h
        .json("POST", "/library/search", json!({"source":"mac","query":"orchid","limit":2}))
        .await;
    assert_eq!(small["matches"].as_array().unwrap().len(), 2);
    assert_eq!(small["limited"], true);
    assert_eq!(finish(&h, "disable").await["enabled"], false);
    let db = crate::test_isolation::open_connection(h.app.cfg().home.join("mac-search.db")).unwrap();
    let saved: i64 = db.query_row("SELECT COUNT(*) FROM scan", [], |r| r.get(0)).unwrap();
    assert_eq!(saved, 0);
    let tables: i64 = db
        .query_row(
            "SELECT COUNT(*) FROM sqlite_schema WHERE name='entries' OR name LIKE 'terms%'",
            [],
            |r| r.get(0),
        )
        .unwrap();
    assert_eq!(tables, 0);
}

#[tokio::test]
async fn mac_library_disconnected_sources_do_not_return_saved_items_and_duplicates_are_suppressed() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let root = mac(&h);
    std::fs::write(root.join("Inventory.md"), "Morello cherry trees").unwrap();
    let cfg = h.app.cfg();
    let folder = root.to_string_lossy().into_owned();
    let db = &h.app.store;
    crate::my_files::sync::run(db, &cfg, &|| vec![folder.clone()]).unwrap();
    h.app
        .update_config(ConfigChange::edit(|cfg| cfg.sources.folders = vec![folder.clone()]))
        .unwrap();
    db.upsert_knowledge("mail_local", "gone", "Cherry", "Morello blossom", 100).unwrap();
    db.upsert_knowledge("calendar_local", "gone", "Morello", "Outing", 100).unwrap();
    assert_eq!(finish(&h, "enable").await["files"], 1);
    assert_eq!(find(&h, "morello", "documents").await.len(), 1);
    assert_eq!(find(&h, "morello", "all").await.len(), 1);
    assert!(find(&h, "morello", "calendar").await.is_empty());
    assert!(find(&h, "morello", "email").await.is_empty());
    assert_eq!(finish(&h, "disable").await["state"], "off");
    assert_eq!(h.app.cfg().sources.folders, vec![folder.clone()]);
    assert_eq!(
        crate::my_files::Index::existing(&cfg.home)
            .unwrap()
            .unwrap()
            .counts(&folder)
            .unwrap()
            .files,
        1
    );
}

#[tokio::test]
async fn mac_library_search_honors_words_after_the_first_32_in_synced_and_local_text() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let root = mac(&h);
    let first = (0..32).map(|i| format!("plan{i}")).collect::<Vec<_>>().join(" ");
    let query = format!("{first} orchard");
    std::fs::write(root.join("Draft.txt"), &first).unwrap();
    std::fs::write(root.join("Final.txt"), &query).unwrap();
    let db = &h.app.store;
    for source in ["mail_local", "calendar_local"] {
        db.kv_set(source, "1").unwrap();
        db.upsert_knowledge(source, "draft", "Draft", &first, 1).unwrap();
        db.upsert_knowledge(source, "final", "Final", &query, 2).unwrap();
    }
    finish(&h, "enable").await;
    for source in ["email", "calendar", "mac"] {
        assert_eq!(find(&h, &first, source).await.len(), 2, "{source}");
        let hits = find(&h, &query, source).await;
        assert_eq!(hits.len(), 1, "{source}");
        assert_eq!(hits[0]["title"], if source == "mac" { "Final.txt" } else { "Final" });
    }
}

#[tokio::test]
async fn mac_library_selected_coverage_checks_folder_access_even_without_a_matching_file() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let root = mac(&h);
    let first = root.join("Notes");
    let second = root.join("Reports");
    let away = root.join("Moved");
    for folder in [&first, &second] {
        std::fs::create_dir(folder).unwrap();
        std::fs::write(folder.join("Agenda.txt"), "Orchard meeting").unwrap();
    }
    let folders = [first.clone(), second].map(|p| p.to_string_lossy().into_owned()).to_vec();
    h.app.update_config(ConfigChange::edit(|cfg| cfg.sources.folders.clone_from(&folders))).unwrap();
    crate::my_files::sync::run(&h.app.store, &h.app.cfg(), &|| folders.clone()).unwrap();
    finish(&h, "enable").await;
    let coverage = |status: Value| {
        let row = status["sources"].as_array().unwrap().iter().find(|row| row["id"] == "documents").unwrap();
        (row["status"].clone(), row["count"].clone())
    };
    assert_eq!(coverage(status(&h).await), (json!("indexed"), json!(2)));
    std::fs::rename(&first, &away).unwrap();
    assert_eq!(h.json("GET", "/files", Value::Null).await["folders"][0]["found"], false);
    assert_eq!(coverage(status(&h).await), (json!("partial"), json!(1)));
    let page = h.json("POST", "/library/search", json!({"source":"documents", "query":"missing"})).await;
    assert_eq!(page["matches"], json!([]));
    assert_eq!(page["limited"], true);
    assert!(!page["issues"].as_array().unwrap().is_empty());
    assert_eq!(find(&h, "orchard", "documents").await.len(), 1);
    std::fs::rename(&away, &first).unwrap();
    assert_eq!(coverage(status(&h).await), (json!("indexed"), json!(2)));
    assert_eq!(find(&h, "orchard", "documents").await.len(), 2);
}

#[tokio::test]
async fn mac_library_continue_matches_the_reviewed_export_even_when_its_name_differs() {
    let h = harness(scripted(vec![]), true, |cfg| cfg.inherit.enabled = true).await;
    let path = write_unfinished_session(&h, json!({"type":"task_complete"}));
    let export = path.with_file_name("rollout-2026-12-22T09-00-00-export.jsonl");
    std::fs::rename(path, &export).unwrap();
    let rows = h.json("GET", "/inherit?all=true", Value::Null).await;
    let session = &rows["sessions"][0];
    assert_eq!(session["key"], "codex:s1");
    let selection = json!({"key":session["key"],"session_ref":session["session_ref"]});
    let llm = Arc::new(ScriptedLlm::new(vec![Message::assistant("Ready.")]));
    h.app.llm.swap(llm.clone());
    let resumed = h.json("POST", "/inherit/continue", selection).await;
    assert!(resumed["session_id"].is_string());
    asked(&llm, 1).await;
    let request = serde_json::to_string(&llm.requests.lock().unwrap()[0].messages).unwrap();
    assert!(request.contains("Add a cart page"));
    assert!(!request.contains("export.jsonl"));
}

#[tokio::test]
async fn mac_library_distinguishes_identical_history_rows_without_exposing_session_keys() {
    let h = harness(scripted(vec![]), true, |cfg| cfg.inherit.enabled = true).await;
    let first = write_unfinished_session(&h, json!({"type":"task_complete"}));
    let second = first.with_file_name("rollout-2026-12-22T09-00-00-s2.jsonl");
    let text = std::fs::read_to_string(&first).unwrap();
    std::fs::write(&second, text.replace("\"s1\"", "\"s2\"")).unwrap();
    let stamp = std::fs::metadata(&first).unwrap().modified().unwrap();
    std::fs::File::options().write(true).open(&second).unwrap().set_modified(stamp).unwrap();
    std::fs::write(mac(&h).join("Apricot.md"), "Weekly planning").unwrap();
    finish(&h, "enable").await;

    let hits = find(&h, "cart page", "history").await;
    assert_eq!(hits.len(), 2);
    for field in ["title", "location", "updated_at", "excerpt"] {
        assert_eq!(hits[0][field], hits[1][field]);
    }
    let rows = h.json("GET", "/inherit?all=true", Value::Null).await;
    let sessions = rows["sessions"].as_array().unwrap();
    assert_eq!(sessions.len(), 2);
    assert_ne!(hits[0]["session_ref"], hits[1]["session_ref"]);
    for hit in &hits {
        assert!(hit["session_ref"].as_str().is_some_and(|r| !r.is_empty()));
        assert_eq!(sessions.iter().filter(|s| s["session_ref"] == hit["session_ref"]).count(), 1);
        let json = hit.to_string();
        assert!(!json.contains("codex:s") && !json.contains("rollout-") && !json.contains("/work/"));
    }
    assert!(find(&h, "Apricot", "mac").await[0].get("session_ref").is_none());

    let llm = Arc::new(ScriptedLlm::new(vec![Message::assistant("Ready.")]));
    h.app.llm.swap(llm.clone());
    let wrong = json!({"key":sessions[0]["key"],"session_ref":sessions[1]["session_ref"]});
    assert_eq!(h.send("POST", "/inherit/continue", wrong).await.status, 409);
    assert!(llm.requests.lock().unwrap().is_empty());
    let right = json!({"key":sessions[0]["key"],"session_ref":sessions[0]["session_ref"]});
    let resumed = h.json("POST", "/inherit/continue", right).await;
    assert!(resumed["session_id"].is_string());
    asked(&llm, 1).await;
    let request = serde_json::to_string(&llm.requests.lock().unwrap()[0].messages).unwrap();
    assert!(request.contains("Add a cart page"));
    assert!(!request.contains(sessions[0]["session_ref"].as_str().unwrap()));
}

#[tokio::test]
async fn mac_library_uses_one_reference_for_the_same_muse_log_seen_via_a_newer_index() {
    let h = inherit_harness(scripted(vec![]), at_the_limit()).await;
    let root = h.dir.path().join("muse");
    let folder = root.join("sessions/2026/12/25/m1");
    std::fs::create_dir_all(&folder).unwrap();
    let file = folder.join("session.jsonl");
    let row = json!({"stream":{"kind":"session","id":"m1"},"payload_type":"runtime.session","payload":{"kind":"run","event":{"kind":"started","prompt":"Apricot in Muse"}}});
    std::fs::write(&file, row.to_string()).unwrap();
    let changed = std::time::SystemTime::now() - std::time::Duration::from_secs(3600);
    std::fs::File::options().write(true).open(&file).unwrap().set_modified(changed).unwrap();
    {
        let db = rusqlite::Connection::open(root.join("session-index.db")).unwrap();
        db.execute_batch("CREATE TABLE sessions (id TEXT PRIMARY KEY, updated_at INTEGER NOT NULL);").unwrap();
        db.execute("INSERT INTO sessions VALUES ('m1', ?1)", [crate::util::now_ts()]).unwrap();
    }
    let path = h.app.cfg().home.join(crate::inherit::directive::OVERRIDE_FILE);
    let mut config = std::fs::read_to_string(&path).unwrap();
    for id in ["muse", "muse-index"] {
        config.push_str(&format!("[[source]]\nid = {id:?}\nroots = [{:?}]\n", root.to_string_lossy()));
    }
    std::fs::write(path, config).unwrap();
    mac(&h);
    finish(&h, "enable").await;
    let hits = find(&h, "Apricot", "history").await;
    assert_eq!(hits.len(), 1);
    let all = h.json("GET", "/inherit?all=true", Value::Null).await;
    let listed = all["sessions"].as_array().unwrap().iter().find(|s| s["key"] == "muse:m1").unwrap();
    assert!(hits[0]["session_ref"].is_string());
    assert_eq!(hits[0]["session_ref"], listed["session_ref"]);
}

#[tokio::test]
async fn mac_library_session_counts_report_an_incomplete_source_until_a_clean_retry() {
    let h = harness(scripted(vec![]), true, |cfg| cfg.inherit.enabled = true).await;
    let first = write_unfinished_session(&h, json!({"type":"task_complete"}));
    let broken = first.with_file_name("rollout-2026-12-22T09-00-00-s2.jsonl");
    std::fs::write(&broken, "{broken\n").unwrap();
    for _ in 0..2 {
        let listing = h.json("GET", "/inherit?all=true", Value::Null).await;
        let tools = listing["tools"].as_array().unwrap();
        assert_eq!(listing["sessions"].as_array().unwrap().len(), 1);
        assert_eq!(tools.iter().find(|t| t["id"] == "codex").unwrap()["partial"], true);
        assert!(tools.iter().filter(|t| t["id"] != "codex").all(|t| t["partial"] != true));
    }
    let text = std::fs::read_to_string(&first).unwrap();
    std::fs::write(&broken, text.replace("\"s1\"", "\"s2\"")).unwrap();
    let listing = h.json("GET", "/inherit?all=true", Value::Null).await;
    assert_eq!(listing["sessions"].as_array().unwrap().len(), 2);
    assert!(listing["tools"].as_array().unwrap().iter().all(|t| t["partial"] != true));
}

#[tokio::test]
async fn mac_library_session_counts_mark_an_older_in_window_session_outside_the_list() {
    let h = harness(scripted(vec![]), true, |cfg| cfg.inherit.enabled = true).await;
    let first = write_unfinished_session(&h, json!({"type":"task_complete"}));
    let text = std::fs::read_to_string(&first).unwrap();
    for index in 2..=crate::inherit::MAX_FILES + 1 {
        let next = first.with_file_name(format!("rollout-2026-12-22T09-00-00-s{index}.jsonl"));
        std::fs::write(&next, text.replace("\"s1\"", &format!("\"s{index}\""))).unwrap();
    }
    let file = std::fs::File::options().write(true).open(&first).unwrap();
    file.set_modified(std::time::SystemTime::now() - std::time::Duration::from_secs(3600)).unwrap();
    let listing = h.json("GET", "/inherit?all=true", Value::Null).await;
    let sessions = listing["sessions"].as_array().unwrap();
    assert_eq!(sessions.len(), crate::inherit::MAX_FILES);
    assert!(!sessions.iter().any(|s| s["key"] == "codex:s1"));
    assert_eq!(listing["tools"].as_array().unwrap().iter().find(|t| t["id"] == "codex").unwrap()["partial"], true);
    let unfinished = h.json("GET", "/inherit", Value::Null).await;
    assert_eq!(unfinished["sessions"], json!([]));
    assert_eq!(unfinished["tools"], listing["tools"]);
}

#[cfg(unix)]
#[tokio::test]
async fn mac_library_session_search_reports_unread_roots_and_the_configured_window() {
    let h = harness(scripted(vec![]), true, |cfg| {
        cfg.inherit.enabled = true;
        cfg.inherit.days = 27;
    }).await;
    write_unfinished_session(&h, json!({"type":"task_complete"}));
    let sessions = h.dir.path().join("codex/sessions");
    let moved = h.dir.path().join("saved-history");
    std::fs::rename(&sessions, &moved).unwrap();
    std::os::unix::fs::symlink(&moved, &sessions).unwrap();
    mac(&h);
    let status = finish(&h, "enable").await;
    let history = status["sources"].as_array().unwrap().iter().find(|s| s["id"] == "history").unwrap();
    assert!(history["detail"].as_str().unwrap().contains("27 days"));
    let search = h.json("POST", "/library/search", json!({"source":"history","query":"cart"})).await;
    assert_eq!(search["matches"], json!([]));
    assert_eq!(search["limited"], true);
    assert!(!search["issues"].as_array().unwrap().is_empty());
    let listing = h.json("GET", "/inherit?all=true", Value::Null).await;
    assert_eq!(listing["sessions"], json!([]));
    assert_eq!(listing["tools"].as_array().unwrap().iter().find(|s| s["id"] == "codex").unwrap()["partial"], true);
}

#[tokio::test]
async fn chat_results_say_there_are_more_only_when_there_are() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    mac(&h);
    finish(&h, "enable").await;
    for (n, more) in (1..=21).map(|n| (n, n > 20)) {
        let chat = h.app.store.create_session(&format!("Chat {n}"), "user").unwrap();
        h.app.store.set_session_summary(&chat, "Watering the marigolds").unwrap();
        if n >= 20 {
            let page = h.json("POST", "/library/search", json!({"source": "chats", "query": "marigolds", "limit": 20})).await;
            assert_eq!((page["matches"].as_array().unwrap().len(), &page["limited"]), (20, &json!(more)), "{n}");
        }
    }
}

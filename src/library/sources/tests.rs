use super::*;
use crate::{llm::ScriptedLlm, store::Store};
use serde_json::{json, Value};
use std::sync::Arc;

async fn setup() -> (tempfile::TempDir, App) {
    let dir = tempfile::tempdir().unwrap();
    let cfg = Config {
        home: dir.path().join("home"),
        ..Default::default()
    };
    cfg.ensure_home().unwrap();
    cfg.enroll_test_vault();
    let app = App::assemble(
        cfg,
        dir.path().join("work"),
        Store::in_memory().unwrap(),
        Arc::new(ScriptedLlm::new(vec![])),
    )
    .await
    .unwrap();
    (dir, app)
}

fn titles(app: &App, source: Source) -> Vec<String> {
    search(app, &app.cfg(), source, "Orchard", "\"Orchard\"", 10)
        .unwrap()
        .matches
        .into_iter()
        .map(|item| item.title)
        .collect()
}

fn identity(app: &App) -> Value {
    access_identity(app, &app.cfg()).unwrap()
}

fn fixture_app(app: &App, pin: &str, lookups: bool, enabled: bool) {
    let data = json!({"version":1,"apps":[{
        "id":"airtable","name":"Airtable","endpoint":"https://mcp.airtable.com/mcp","client_id":"private-client",
        "pin":pin,"enabled":enabled,"lookups":lookups,"tools":[{
            "name":"search_records","full_name":"airtable_search_records","looks_only":true,"title":"Search","about":"Read a table"
        }]
    }]});
    crate::connectors::write_own_file(&app.cfg().home.join("connections.json"), &serde_json::to_vec(&data).unwrap()).unwrap();
}

#[tokio::test]
async fn mac_library_mail_and_calendar_excerpts_show_late_matches_and_separate_accounts() {
    let (_dir, app) = setup().await;
    let text = format!("{}Near the orchard, meet at noon. {}", "🔍 Review notes. ".repeat(90), "Forecast. ".repeat(80));
    for key in ["a", "b"] {
        let account = crate::oauth::AccountRef::new(crate::oauth::Provider::Google, key.repeat(32));
        app.search_access.confirm(&account, format!("grant-{key}"));
        for source in [account.mail_source(), account.calendar_source()] {
            app.store.upsert_knowledge(&source, key, "Planning", &text, 1).unwrap();
        }
    }
    for kind in [Source::Email, Source::Calendar] {
        let page = search(&app, &app.cfg(), kind, "Orchard", "\"Orchard\"", 10).unwrap();
        assert_eq!(page.matches.len(), 2);
        for hit in &page.matches {
            assert!(hit.excerpt.contains("orchard, meet at noon"));
            assert!(hit.excerpt.chars().count() <= 400);
            assert!(hit.location.starts_with("Google"));
            assert!(!hit.location.contains("grant-") && !hit.location.contains("aaaaaaaa") && !hit.location.contains("bbbbbbbb"));
        }
        assert_ne!(page.matches[0].location, page.matches[1].location);
    }
}

#[tokio::test]
async fn mac_library_status_and_search_never_read_credentials() {
    let (_dir, app) = setup().await;
    let account = crate::oauth::AccountRef::new(crate::oauth::Provider::Google, "a".repeat(32));
    app.search_access.confirm(&account, "authorization-fingerprint".to_string());
    app.store
        .upsert_knowledge(&account.mail_source(), "a", "Inbox", "Orchard", 1)
        .unwrap();
    app.store.kv_set("calendar_local", "1").unwrap();
    app.store.upsert_knowledge("calendar_local", "b", "Meeting", "Orchard", 2).unwrap();
    fixture_app(&app, &"9".repeat(64), true, true);
    struct Reset;
    impl Drop for Reset {
        fn drop(&mut self) {
            crate::config::FORBID_SECRET_READS.set(false);
        }
    }
    let _reset = Reset;
    crate::config::FORBID_SECRET_READS.set(true);
    let page = crate::library::status(&app).unwrap();
    assert!(!page.to_string().contains("Orchard"));
    assert!(!page.to_string().contains("authorization-fingerprint"));
    assert_eq!(titles(&app, Source::Email), ["Inbox"]);
    assert_eq!(titles(&app, Source::Calendar), ["Meeting"]);
    let first = identity(&app);
    assert!(!first.to_string().contains("private-client"));
    assert!(!first.to_string().contains("mcp.airtable.com"));
    assert_eq!(first["apps"]["airtable"], "9".repeat(64));
    app.store
        .upsert_knowledge(&account.mail_source(), "c", "Another", "Orchard", 3)
        .unwrap();
    assert_eq!(first, identity(&app));
    app.search_access.revoke(&account);
    assert!(titles(&app, Source::Email).is_empty());
    assert_ne!(first, identity(&app));
}

#[tokio::test]
async fn mac_library_revision_tracks_only_approved_app_pins_and_enabled_lookup_access() {
    let (_dir, app) = setup().await;
    let without = identity(&app);
    let visible = || {
        status(&app, &app.cfg())
            .into_iter()
            .any(|app| app.id == "app:airtable" && app.status == "on_request")
    };
    fixture_app(&app, &"a".repeat(64), false, true);
    assert_eq!(identity(&app), without);
    assert!(!visible());
    fixture_app(&app, &"a".repeat(64), true, true);
    let approved = identity(&app);
    assert_ne!(approved, without);
    assert!(visible());
    fixture_app(&app, &"b".repeat(64), true, true);
    assert_ne!(identity(&app), approved);
    fixture_app(&app, "invalid", true, true);
    assert!(!visible());
    assert_eq!(identity(&app), without);
    fixture_app(&app, &"a".repeat(64), true, false);
    assert!(!visible());
    assert_eq!(identity(&app), without);
}

#[tokio::test]
async fn mac_library_drafts_follow_individual_lookup_permissions() {
    let (_dir, app) = setup().await;
    let available = || {
        status(&app, &app.cfg())
            .into_iter()
            .any(|app| app.id == "app:airtable" && app.status == "on_request")
    };
    let off = identity(&app);
    let data = json!({"version":1,"apps":[{
        "id":"airtable","name":"Airtable","endpoint":"https://mcp.airtable.com/mcp","client_id":"fixture",
        "pin":"a".repeat(64),"enabled":true,"lookups":true,"tools":[
            {"name":"search_records","full_name":"airtable_search_records","looks_only":true,"title":"Search","about":"Read a table"},
            {"name":"list_bases","full_name":"airtable_list_bases","looks_only":true,"title":"Bases","about":"List bases"}
        ]
    }]});
    crate::connectors::write_own_file(&app.cfg().home.join("connections.json"), &serde_json::to_vec(&data).unwrap()).unwrap();
    let both = identity(&app);
    assert!(available());
    app.policy.set_tool_setting("airtable_list_bases", "never").unwrap();
    let one = identity(&app);
    assert_ne!(one, both);
    assert!(available());
    app.policy.set_tool_setting("airtable_search_records", "never").unwrap();
    assert!(!available());
    assert_eq!(identity(&app), off);
    app.policy.set_tool_setting("airtable_search_records", "ask").unwrap();
    assert!(available());
    assert_eq!(identity(&app), one);
    app.policy.set_tool_setting("airtable_list_bases", "ask").unwrap();
    assert_eq!(identity(&app), both);
}

#[tokio::test]
async fn mac_library_incomplete_selected_folder_stays_partial_until_scanned() {
    let (dir, app) = setup().await;
    let folder = dir.path().join("selected");
    app.set_cfg_for_test(|cfg| cfg.sources.folders = vec![folder.to_string_lossy().into_owned()]);
    let cfg = app.cfg();
    let refresh = || crate::my_files::sync::run(&app.store, &cfg, &|| cfg.sources.folders.clone()).unwrap();
    let find = || search(&app, &cfg, Source::Documents, "Delivery", "\"Delivery\"", 2).unwrap();
    refresh();
    let pending = documents(&cfg).unwrap();
    assert_eq!(pending.status, "partial");
    let page = find();
    assert!(page.limited && !page.issues.is_empty());
    assert!(page.matches.is_empty());
    std::fs::create_dir(&folder).unwrap();
    std::fs::write(folder.join("Order.txt"), "Delivery scheduled").unwrap();
    refresh();
    let done = documents(&cfg).unwrap();
    assert_eq!((done.status, done.count), ("indexed", Some(1)));
    let page = find();
    assert!(!page.limited && page.issues.is_empty());
    assert_eq!(page.matches.len(), 1);
}

#[tokio::test]
async fn mac_library_document_queries_require_each_word_in_the_project_or_passage() {
    let (dir, app) = setup().await;
    let selected = dir.path().join("selected");
    for (folder, file, contents) in [
        ("Orchard", "Invoice.txt", "Payment plan for PeñaVerde"),
        ("Harbor", "Minutes.txt", "A different meeting"),
        ("Harbor", "Invoice.md", "Another invoice"),
        ("Orchard", "Team.md", "IT renewals"),
    ] {
        let root = selected.join(folder);
        std::fs::create_dir_all(&root).unwrap();
        std::fs::write(root.join(file), contents).unwrap();
    }
    app.set_cfg_for_test(|cfg| cfg.sources.folders = vec![selected.to_string_lossy().into_owned()]);
    let cfg = app.cfg();
    assert_eq!(crate::my_files::sync::run(&app.store, &cfg, &|| cfg.sources.folders.clone()).unwrap(), 4);
    let _scan = crate::library::index::scan_fixture(&cfg);
    for (query, expected) in [
        ("Invoice.txt", "Invoice.txt"), ("orchard invoice", "Invoice.txt"), ("harbor invoice", "Invoice.md"),
        ("IT", "Team.md"), ("penaverde ORCHARD", "Invoice.txt"), ("harbor payment", ""),
    ] {
        for source in [Source::Documents, Source::All] {
            let found = crate::library::find(&app, crate::library::Query {
                query: query.into(), source, limit: Some(4), scope_revision: None,
            }).unwrap().unwrap();
            let rows = found["matches"].as_array().unwrap();
            assert_eq!(rows.len(), usize::from(!expected.is_empty()), "{query}: {found}");
            if let Some(hit) = rows.first() {
                assert_eq!(hit["kind"], "document");
                assert!(hit["location"].as_str().unwrap().ends_with(expected));
            }
        }
    }
}

#[tokio::test]
async fn mac_library_distinct_documents_survive_a_long_markdown_match() {
    let (dir, app) = setup().await;
    let selected = dir.path().join("selected");
    let retired = dir.path().join("retired");
    std::fs::create_dir(&selected).unwrap();
    std::fs::create_dir(&retired).unwrap();
    let sections: String = (1..=90).map(|n| format!("# Plot {n}\nTrees.\n")).collect();
    let book = selected.join("orchard.md");
    let report = selected.join("report.txt");
    std::fs::write(&book, sections).unwrap();
    std::fs::write(&report, format!("The orchard is open. {}", "Field notes. ".repeat(35))).unwrap();
    std::fs::write(retired.join("private.txt"), "Orchard rcha").unwrap();
    app.set_cfg_for_test(|cfg| {
        cfg.sources.folders = vec![selected.to_string_lossy().into_owned(), retired.to_string_lossy().into_owned()]
    });
    let cfg = app.cfg();
    assert_eq!(crate::my_files::sync::run(&app.store, &cfg, &|| cfg.sources.folders.clone()).unwrap(), 3);
    app.set_cfg_for_test(|cfg| cfg.sources.folders.truncate(1));
    let find = |query: &str| search(&app, &app.cfg(), Source::Documents, query, &format!("\"{query}\""), 20).unwrap();
    let page = find("orchard");
    assert_eq!(page.matches.len(), 2);
    assert!(page.matches[0].title.starts_with("orchard.md"));
    assert!(page.matches[1].excerpt.contains("The orchard is open."));
    assert!(!page.limited && page.issues.is_empty());
    let partial = find("rcha");
    assert_eq!(partial.matches.len(), 2);
    assert!(partial.matches.iter().all(|hit| hit.location.starts_with(selected.to_str().unwrap())));
    assert!(!partial.limited && partial.issues.is_empty());
    std::fs::rename(&book, dir.path().join("moved.md")).unwrap();
    let page = find("orchard");
    assert_eq!(page.matches.len(), 1);
    assert!(page.matches[0].title.starts_with("report.txt"));
    assert!(page.limited && !page.issues.is_empty());
}

#[tokio::test]
async fn mac_library_warns_when_a_selected_match_went_stale_after_a_complete_scan() {
    let (dir, app) = setup().await;
    let folder = dir.path().join("selected");
    std::fs::create_dir(&folder).unwrap();
    let file = folder.join("Record.md");
    std::fs::write(&file, "Saffron delivery").unwrap();
    app.set_cfg_for_test(|cfg| cfg.sources.folders = vec![folder.to_string_lossy().into_owned()]);
    let cfg = app.cfg();
    crate::my_files::sync::run(&app.store, &cfg, &|| cfg.sources.folders.clone()).unwrap();
    let find = || search(&app, &cfg, Source::Documents, "Saffron", "\"Saffron\"", 3).unwrap();
    assert_eq!(find().matches.len(), 1);
    std::fs::write(&file, "Different delivery now scheduled").unwrap();
    let page = find();
    assert!(page.matches.is_empty());
    assert!(page.limited && !page.issues.is_empty());
    assert!(!page.issues.join(" ").contains("Record.md"));
}

#[tokio::test]
async fn mac_library_scope_follows_the_verified_sync_subset_without_reordering_churn() {
    let (dir, app) = setup().await;
    std::fs::create_dir(dir.path().join("test-mac")).unwrap();
    app.set_cfg_for_test(|cfg| {
        cfg.sources.email = Some(crate::config::EmailConfig {
            host: "inbox.example".into(),
            username: "studio".into(),
            ..Default::default()
        });
        cfg.sources.calendars = vec!["https://events.example/first.ics".into()];
    });
    let cfg = app.cfg();
    crate::library::index::scan_fixture(&cfg);
    let revision = || crate::library::status(&app).unwrap()["scope_revision"].as_str().unwrap().to_owned();
    let check = |source: &str, prior: &str| {
        let request = serde_json::from_value(json!({"source": source, "query": "Orchard", "scope_revision": prior})).unwrap();
        crate::library::find(&app, request).unwrap()
    };
    for source in ["email", "calendar"] {
        app.store.upsert_knowledge(source, "past", "Old", "Orchard", 7).unwrap();
        app.store.upsert_knowledge(source, "current", "New", "Orchard", 22).unwrap();
        let sync = |refs: &[&str]| {
            if source == "email" {
                let feed = &app.search_access.email;
                feed.commit(feed.generation()).unwrap().email(&cfg, refs).unwrap();
            } else {
                let feed = &app.search_access.calendar;
                let links = vec![("first".to_string(), refs.iter().map(|r| r.to_string()).collect())];
                feed.commit(feed.generation()).unwrap().calendar(&cfg, &links).unwrap();
            }
        };
        sync(&["past", "current"]);
        let first = revision();
        sync(&["current", "past", "current"]);
        assert_eq!(first, revision());
        assert_eq!(check(source, &first).unwrap()["matches"].as_array().unwrap().len(), 2);
        sync(&["current"]);
        assert!(check(source, &first).is_none());
        assert_ne!(first, revision());
        assert_eq!(titles(&app, if source == "email" { Source::Email } else { Source::Calendar }), ["New"]);
    }
}

#[tokio::test]
async fn mac_library_limits_shared_indexes_to_current_accounts_and_rejects_late_commits() {
    let (_dir, app) = setup().await;
    app.set_cfg_for_test(|cfg| {
        cfg.sources.email = Some(crate::config::EmailConfig {
            host: "inbox.example".into(),
            username: "studio".into(),
            ..Default::default()
        });
        cfg.sources.calendars = vec!["https://events.example/first.ics".into()];
    });
    let cfg = app.cfg();
    for source in ["email", "calendar"] {
        app.store.upsert_knowledge(source, "past", "Stale", "Orchard", 22).unwrap();
        app.store.upsert_knowledge(source, "current", "Current", "Orchard", 7).unwrap();
    }
    let email = &app.search_access.email;
    let calendar = &app.search_access.calendar;
    let first = email.generation();
    email.commit(first).unwrap().email(&cfg, &["current"]).unwrap();
    let links = vec![("calendar_link:fingerprint".to_string(), vec!["current".to_string()])];
    calendar.commit(calendar.generation()).unwrap().calendar(&cfg, &links).unwrap();
    let grants = identity(&app);
    for private in ["inbox.example", "studio", "events.example", "fingerprint", "current"] {
        assert!(!grants.to_string().contains(private));
    }
    for kind in [Source::Email, Source::Calendar] {
        assert_eq!(titles(&app, kind), ["Current"]);
        let summary = SavedSources::read(&app, &cfg).unwrap().status(&app, &cfg, kind).unwrap();
        assert_eq!(summary.count, Some(1));
        assert_eq!(summary.status, "partial");
    }
    app.set_cfg_for_test(|new| {
        new.sources.email.as_mut().unwrap().username = "second".into();
        new.sources.calendars = vec!["https://events.example/second.ics".into()];
    });
    assert!(titles(&app, Source::Email).is_empty());
    assert!(titles(&app, Source::Calendar).is_empty());
    assert_ne!(identity(&app), grants);
    app.search_access.reset("email");
    assert!(email.commit(first).is_err());
    let generation = email.generation();
    email.commit(generation).unwrap().email(&app.cfg(), &["current"]).unwrap();
    email.failed(first);
    assert_eq!(titles(&app, Source::Email), ["Current"]);
    email.failed(generation);
    assert!(titles(&app, Source::Email).is_empty());
}

#[tokio::test]
async fn mac_library_reconnecting_local_mail_changes_its_revision_without_changing_calendar() {
    let (_dir, app) = setup().await;
    app.store.kv_set("mail_local", "1").unwrap();
    app.store.kv_set("calendar_local", "1").unwrap();
    let old = identity(&app);
    app.store.kv_delete("mail_local").unwrap();
    app.search_access.reset("mail_local");
    app.store.kv_set("mail_local", "1").unwrap();
    let after = identity(&app);
    assert_ne!(old["accounts"]["mail_local"], after["accounts"]["mail_local"]);
    assert_eq!(old["accounts"]["calendar_local"], after["accounts"]["calendar_local"]);
}

#[tokio::test]
async fn mac_library_email_reports_pending_and_stale_checkpoints_without_affecting_calendar() {
    let (_dir, app) = setup().await;
    let account = crate::oauth::AccountRef::new(crate::oauth::Provider::Google, "b".repeat(32));
    app.search_access.confirm(&account, "test-epoch".into());
    let mail = account.mail_source();
    app.store.upsert_knowledge(&mail, "a", "Orchard", "Market", 8).unwrap();
    app.store.upsert_knowledge(&account.calendar_source(), "b", "Orchard", "Open day", 9).unwrap();
    let now = crate::util::now_ts();
    for (step, completed, current) in [(Some("Start"), now, false), (None, 0, false), (None, now, true)] {
        let checkpoint = json!({
            "generation":"test-epoch", "step":step, "confirmed":null, "pages":1, "changes":1,
            "completed_at":completed, "stalled":false, "retry_at":0, "strikes":0
        });
        app.store.update_checkpoint::<Value>(&mail, None, |_| Some(checkpoint)).unwrap();
        let cfg = app.cfg();
        let saved = SavedSources::read(&app, &cfg).unwrap();
        let email = saved.status(&app, &cfg, Source::Email).unwrap();
        assert_eq!(email.status, if current { "indexed" } else { "partial" });
        assert_eq!(email.count, Some(1));
        assert_eq!(saved.status(&app, &cfg, Source::Calendar).unwrap().status, "indexed");
        let page = search(&app, &cfg, Source::Email, "Orchard", "\"Orchard\"", 3).unwrap();
        assert_eq!(page.matches.len(), 1);
        assert_eq!(page.limited, !current);
        assert_eq!(page.issues.is_empty(), current);
        assert!(!page.issues.join(" ").contains(&account.id));
    }
}

#[tokio::test]
async fn mac_library_cancelled_source_reads_stop_before_returning_saved_or_selected_hits() {
    let (dir, app) = setup().await;
    let folder = dir.path().join("selected");
    std::fs::create_dir(&folder).unwrap();
    std::fs::write(folder.join("Orchard.md"), "Orchard market").unwrap();
    app.set_cfg_for_test(|cfg| cfg.sources.folders = vec![folder.to_string_lossy().into_owned()]);
    let cfg = app.cfg();
    crate::my_files::sync::run(&app.store, &cfg, &|| cfg.sources.folders.clone()).unwrap();
    app.store.kv_set("mail_local", "1").unwrap();
    app.store.upsert_knowledge("mail_local", "a", "Orchard", "Market", 1).unwrap();
    for source in [Source::Documents, Source::Email] {
        let find = || search(&app, &cfg, source, "Orchard", "\"Orchard\"", 2);
        assert_eq!(find().unwrap().matches.len(), 1);
        let cancelled = crate::library::SEARCH_OWNER.sync_scope(std::sync::Weak::new(), find);
        assert!(cancelled.is_err());
        assert_eq!(find().unwrap().matches.len(), 1);
    }
}

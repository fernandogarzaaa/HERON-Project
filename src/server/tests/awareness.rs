use super::*;
use tokio::sync::Notify;

const STATUS: &str = "/awareness?evidence=true";

#[tokio::test]
async fn awareness_two_windows_cannot_restore_removed_sources() {
    let h = harness(scripted(vec![]), true, |c| {
        c.agent.ambient_context = true;
        c.agent.proactive = "suggest".into();
        c.agent.proactive_sources = vec!["tasks".into()];
    }).await;
    let original = h.json("GET", "/awareness", Value::Null).await;
    let token = &original["settings_revision"];
    let removal = json!({"proactive":"off", "sources":[], "expected_revision":token});
    let update = json!({"proactive":"suggest", "sources":["tasks", "calendar"], "expected_revision":token});
    let (a, b) = tokio::join!(h.send("POST", "/awareness", removal), h.send("POST", "/awareness", update));
    assert!(matches!((a.status, b.status), (200, 409) | (409, 200)));
    let saved = h.json("GET", "/awareness", Value::Null).await;
    assert_ne!(saved["settings_revision"], *token);
    assert_eq!(saved["sources"], if a.status == 200 { json!([]) } else { json!(["tasks", "calendar"]) });
    assert_eq!(saved["proactive"], if a.status == 200 { "off" } else { "suggest" });
    for stale in [token.clone(), Value::Null, json!(false)] {
        let rejected = h.send("POST", "/awareness", json!({"enabled":false, "expected_revision":stale})).await;
        assert_eq!(rejected.status, 409);
    }
    assert!(h.app.cfg().agent.ambient_context);
    let latest = h.json("GET", "/awareness?evidence=true", Value::Null).await;
    assert_eq!(latest["settings_revision"], saved["settings_revision"]);
    let off = h.json("POST", "/awareness", json!({"enabled":false, "expected_revision":latest["settings_revision"]})).await;
    assert_eq!(off["enabled"], false);
    assert_eq!(off["sources"], saved["sources"]);
}

#[tokio::test]
async fn awareness_reenabling_folder_checks_leaves_dormant_legacy_work_off() {
    let h = harness(scripted(vec![]), true, |c| {
        c.agent.ambient_context = false;
        c.agent.proactive = "takeover".into();
        c.agent.proactive_sources.clear();
    }).await;
    let saved = h.json("POST", "/awareness", json!({"enabled":true})).await;
    assert_eq!(saved["enabled"], true);
    assert_eq!(saved["proactive"], "off");
}

#[tokio::test]
async fn awareness_off_or_paused_keeps_history_without_reading_new_activity() {
    let h = harness(scripted(vec![]), true, |c| c.agent.ambient_context = true).await;
    let ws = &h.app.workspace;
    std::fs::create_dir_all(ws.join(".git")).unwrap();
    std::fs::write(ws.join(".git/HEAD"), "ref: refs/heads/test-branch\n").unwrap();
    assert_eq!(h.json("GET", "/awareness", Value::Null).await["branch"], "test-branch");
    assert!(h.app.store.observe("file", "kept.md", crate::util::now_ts()));
    std::fs::write(ws.join("new.md"), "fixture").unwrap();
    for paused in [false, true] {
        h.app.set_paused(paused);
        h.app.set_cfg_for_test(|c| c.agent.ambient_context = paused);
        let status = h.json("GET", "/awareness", Value::Null).await;
        assert!(status["branch"].is_null());
        assert_eq!(status["journal"][0]["path"], "kept.md");
        assert_eq!(crate::ambient::observe(&h.app.store, ws, h.app.cfg()), 0);
        assert_eq!(h.app.store.observations_since(0, 10).unwrap().len(), 1);
    }
    h.app.set_paused(false);
    assert_eq!(crate::ambient::observe(&h.app.store, ws, h.app.cfg()), 1);
}

#[tokio::test]
async fn awareness_off_or_paused_prevents_reflecting_on_retained_files() {
    let model = Arc::new(ScriptedLlm::new(vec![Message::assistant("[]")]));
    let h = harness(model.clone(), true, |c| {
        c.agent.ambient_context = false;
        c.agent.reflect = true;
    }).await;
    for i in 0..20 {
        assert!(h.app.store.observe("file", &format!("draft-{i}"), crate::util::now_ts()));
    }
    assert!(h.app.reflect_if_due().await.unwrap().is_empty());
    assert!(model.requests.lock().unwrap().is_empty());
    h.app.set_paused(true);
    h.app.set_cfg_for_test(|c| c.agent.ambient_context = true);
    assert!(h.app.reflect_if_due().await.unwrap().is_empty());
    assert!(model.requests.lock().unwrap().is_empty());
    assert!(h.app.store.kv_get("reflect_last").is_none());
    h.app.set_paused(false);
    h.app.reflect_if_due().await.unwrap();
    assert_eq!(model.requests.lock().unwrap().len(), 1);
}

#[derive(Default)]
struct DelayedSuggestion {
    entered: Notify,
    release: Notify,
}

#[async_trait]
impl Llm for DelayedSuggestion {
    async fn chat(&self, _: ChatRequest, _: DeltaFn<'_>) -> Result<ChatResponse> {
        self.entered.notify_one();
        self.release.notified().await;
        let item = json!({
            "kind": "prep_meeting", "evidence": ["E1"], "title": "Prepare for 'Budget review'",
            "why": "It starts within the hour.", "prompt": "Summarize the agenda for the next review.", "confidence": 0.9
        });
        Ok(ChatResponse { message: Message::assistant(json!([item]).to_string()), usage: Default::default(), model: "fixture".into() })
    }
}

#[tokio::test]
async fn stopping_suggestions_discards_pending_calendar_and_legacy_replies() {
    for legacy in [false, true] {
        for stop in [true, false] {
            let model = Arc::new(DelayedSuggestion::default());
            let h = harness(model.clone(), true, |c| {
                c.agent.ambient_context = true;
                c.agent.proactive_quiet_secs = 0;
                c.agent.proactive = "suggest".into();
                c.agent.proactive_sources = if legacy { vec![] } else { vec!["calendar".into()] };
            }).await;
            let now = crate::util::now_ts();
            h.app.store.upsert_knowledge("calendar_local", "evt-1@1", "Budget review", "When: soon\nWhere: Room 2", now + 3000).unwrap();
            h.app.store.add_task("Budget review", "", 2, None).unwrap();
            let app = h.app.clone();
            let request = tokio::spawn(async move {
                if legacy { app.proactive_tick().await } else { app.card_tick().await }
            });
            tokio::time::timeout(Duration::from_secs(5), model.entered.notified()).await.unwrap();
            if stop {
                h.app.set_cfg_for_test(|c| {
                    c.agent.proactive = "off".into();
                    c.agent.proactive_sources.clear();
                });
            }
            model.release.notify_one();
            let ids = request.await.unwrap().unwrap();
            assert_eq!(ids.len(), usize::from(!stop), "legacy={legacy}, stop={stop}");
            if stop {
                assert!(h.app.store.list_cards(true, 10).unwrap().is_empty());
                assert!(h.app.store.list_suggestions(true, 10).unwrap().is_empty());
            }
        }
    }
}

#[tokio::test]
async fn awareness_off_prevents_file_jobs_from_processing_retained_activity() {
    let model = Arc::new(ScriptedLlm::new(vec![Message::assistant("Done.")]));
    let h = harness(model.clone(), true, |c| c.agent.ambient_context = false).await;
    let store = &h.app.store;
    let job = store.add_trigger("Watcher", "@file:notes/**", "Summarize what changed", "").unwrap();
    let cursor = format!("trigger_cursor:{job}");
    let now = crate::util::now_ts();
    let before = (now - 5).to_string();
    store.kv_set(&cursor, &before).unwrap();
    assert!(store.observe("file", "notes/plan.md", now - 1));
    add_busy_chat_activity(store, now);
    assert_eq!(h.app.run_triggers().await, 0);
    assert!(model.requests.lock().unwrap().is_empty());
    assert_eq!(store.kv_get(&cursor), Some(before));
    h.app.set_cfg_for_test(|c| c.agent.ambient_context = true);
    assert_eq!(h.app.run_triggers().await, 1);
    assert_eq!(h.app.run_triggers().await, 0);
}

#[tokio::test]
async fn awareness_evidence_is_private_uncapped_and_distinguishes_attempts_from_learning() {
    let h = harness(scripted(vec![]), true, |c| {
        c.agent.ambient_context = true;
        c.agent.reflect = true;
    }).await;
    let store = &h.app.store;
    let now = crate::util::now_ts();
    for i in 0..80 {
        assert!(store.observe("file", &format!("private-file-{i}"), now - i));
    }
    assert!(store.observe("chat", "private-chat", now - 100));
    assert!(store.observe("other", "unrelated", now));
    let add = |source, confirmed| store.insert_memory("project", "private insight", "", 0.4, source, None, confirmed, "").unwrap();
    for _ in 0..25 {
        add("observed", false);
    }
    store.with_conn(|db| {
        db.execute("UPDATE memories SET created_at=? WHERE source='observed'", [now - 200])?;
        Ok(())
    }).unwrap();
    add("observed", true);
    add("email", false);
    let expired = add("observed", false);
    store.kv_set(&format!("memory_until:{expired}"), "1").unwrap();
    store.retire_memory(add("observed", false)).unwrap();
    store.kv_set("reflect_last", &(now - 10).to_string()).unwrap();
    store.kv_set("observer_last", &(now - 20).to_string()).unwrap();
    let reply = h.json("GET", STATUS, Value::Null).await;
    assert_eq!(reply.as_object().unwrap().len(), 3);
    assert_eq!(reply["settings_revision"].as_str().unwrap().len(), 64);
    assert_eq!(reply["enabled"], true);
    assert!(!reply.to_string().contains("private"));
    let evidence = &reply["evidence"];
    assert_eq!(evidence["files"], json!({"count":80,"last_at":now}));
    assert_eq!(evidence["chats"], json!({"count":1,"last_at":now - 100}));
    assert_eq!(evidence["pending_memories"], json!({"count":25,"last_at":now - 200}));
    assert_eq!(evidence["confirmed_memories"], 1);
    assert_eq!(evidence["reflection_enabled"], true);
    assert_eq!(evidence["reflection_attempted_at"], now - 10);
    assert_eq!(evidence["scan"], json!({"attempted_at":now - 20,"result":"unknown","recorded":null}));
    assert_eq!(evidence["background_owner"], false);
    assert_eq!(evidence["background_eligible"], false);
    assert!(!h.app.holds_background_work());
    assert!(h.app.own_background_work());
    let full = h.json("GET", "/awareness", Value::Null).await;
    assert_eq!(full["evidence"]["background_eligible"], true);
    assert_eq!(full["evidence"]["files"], evidence["files"]);
    assert_eq!(full["journal"].as_array().unwrap().len(), 60);
    assert_eq!(full["insights"].as_array().unwrap().len(), 20);
    h.app.set_paused(true);
    let paused = h.json("GET", STATUS, Value::Null).await;
    assert_eq!(paused["evidence"]["paused"], true);
    assert_eq!(paused["evidence"]["background_eligible"], false);
    assert_eq!(paused["evidence"]["files"]["count"], 80);
    assert!(h.app.paused());
}

fn add_busy_chat_activity(store: &crate::store::Store, now: i64) {
    store.with_conn(|db| {
        db.execute(
            "WITH RECURSIVE chats(n) AS (SELECT 1 UNION ALL SELECT n+1 FROM chats WHERE n<5001)
             INSERT INTO observations(ts, kind, subject, bucket) SELECT ?1, 'chat', 'chat-'||n, ?1/1800 FROM chats",
            [now],
        )?;
        Ok(())
    }).unwrap();
}

#[tokio::test]
async fn awareness_keeps_the_file_journal_and_weekly_focus_when_chats_are_busy() {
    let h = harness(scripted(vec![]), true, |c| c.agent.ambient_context = true).await;
    let now = crate::util::now_ts();
    assert!(h.app.store.observe("file", "drafts/outline.md", now - 60));
    h.app.store.with_conn(|db| {
        db.execute(
            "WITH RECURSIVE chats(n) AS (SELECT 1 UNION ALL SELECT n+1 FROM chats WHERE n<5001)
             INSERT INTO observations(ts, kind, subject, bucket) SELECT ?1, 'chat', 'chat-'||n, ?1/1800 FROM chats",
            [now],
        )?;
        Ok(())
    }).unwrap();
    let activity = h.json("GET", "/awareness", Value::Null).await;
    assert_eq!(activity["evidence"]["chats"]["count"], 5001);
    assert_eq!(activity["journal"], json!([{"ts":now-60,"path":"drafts/outline.md"}]));
    assert_eq!(activity["focus"], json!([["drafts", 1]]));
}

#[tokio::test]
async fn awareness_evidence_failure_keeps_existing_settings_and_never_returns_private_errors() {
    let h = harness(scripted(vec![]), true, |c| c.agent.ambient_context = false).await;
    h.app.store.kv_set("awareness:scan", r#"{"result":"private-file-name"}"#).unwrap();
    let failed = h.send("GET", STATUS, Value::Null).await;
    assert!(failed.status >= 400);
    assert!(!failed.json().await.to_string().contains("private-file-name"));
    let settings = h.json("GET", "/awareness", Value::Null).await;
    assert_eq!(settings["enabled"], false);
    assert!(settings["evidence"].is_null());
    assert!(settings["sources"].is_array());
}

#[tokio::test]
async fn awareness_scan_reports_empty_success_partial_and_errors_without_inventing_counts() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let first = h.json("GET", STATUS, Value::Null).await;
    assert_eq!(first["evidence"]["scan"], json!({"result":"never","attempted_at":null,"recorded":null}));
    assert_eq!(first["evidence"]["files"], json!({"count":0,"last_at":null}));
    let folder = h.dir.path().join("scan");
    let scan = || crate::ambient::observe(&h.app.store, &folder, h.app.cfg());
    assert_eq!(scan(), 0);
    let failed = h.json("GET", STATUS, Value::Null).await;
    assert_eq!(failed["evidence"]["scan"]["result"], "error");
    assert!(failed["evidence"]["scan"]["attempted_at"].is_i64());
    assert!(failed["evidence"]["scan"]["recorded"].is_null());
    std::fs::create_dir(&folder).unwrap();
    assert_eq!(scan(), 0);
    let empty = h.json("GET", STATUS, Value::Null).await;
    assert_eq!(empty["evidence"]["scan"]["result"], "success");
    assert_eq!(empty["evidence"]["scan"]["recorded"], 0);
    for i in 0..401 {
        std::fs::write(folder.join(format!("{i}.md")), "private").unwrap();
    }
    assert_eq!(scan(), 401, "a busy half hour is kept whole: the next look starts after it");
    let whole = h.json("GET", STATUS, Value::Null).await;
    assert_eq!(whole["evidence"]["scan"]["result"], "success");
    // Below this depth nothing is read, so the look was partial.
    std::fs::create_dir_all(folder.join("1/2/3/4/5/6")).unwrap();
    std::fs::write(folder.join("1/new.md"), "private").unwrap();
    assert_eq!(scan(), 1);
    let partial = h.json("GET", STATUS, Value::Null).await;
    assert_eq!(partial["evidence"]["scan"]["result"], "partial");
    assert_eq!(partial["evidence"]["scan"]["recorded"], 1);
    assert_eq!(partial["evidence"]["files"]["count"], 402);
    assert_eq!(partial["evidence"]["pending_memories"], json!({"count":0,"last_at":null}));
}

#[tokio::test]
async fn awareness_forget_is_atomic_uncapped_and_does_not_reimport_old_files() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let store = &h.app.store;
    let folder = h.dir.path().join("scan");
    std::fs::create_dir(&folder).unwrap();
    std::fs::write(folder.join("old.md"), "private").unwrap();
    let scan = || crate::ambient::observe(store, &folder, h.app.cfg());
    assert_eq!(scan(), 1);
    let now = crate::util::now_ts();
    assert!(store.observe("chat", "session", now));
    assert!(store.observe("other", "keep", now));
    let kept = store.insert_memory("preference", "kept", "", 0.8, "user", None, true, "").unwrap();
    for i in 0..503 {
        store.insert_memory("project", &format!("observed-{i}"), "", 0.4, "observed", None, i == 0, "").unwrap();
    }
    store.with_conn(|db| {
        db.execute_batch("CREATE TRIGGER block_forget BEFORE DELETE ON memories BEGIN SELECT RAISE(ABORT, 'blocked'); END;")?;
        Ok(())
    }).unwrap();
    assert!(h.send("DELETE", "/awareness", Value::Null).await.status >= 400);
    assert_eq!(store.observations_since(0, 10).unwrap().len(), 3);
    assert_eq!(store.memory_count(), 504);
    store.with_conn(|db| { db.execute_batch("DROP TRIGGER block_forget")?; Ok(()) }).unwrap();
    let cleared = h.json("DELETE", "/awareness", Value::Null).await;
    assert_eq!(cleared["removed"], 2);
    assert_eq!(cleared["memories_removed"], 503);
    assert_eq!(store.memory_count(), 1);
    assert_eq!(store.get_memory(kept).unwrap().unwrap().content, "kept");
    assert_eq!(store.observations_since(0, 10).unwrap(), vec![(now, "other".to_string(), "keep".to_string())]);
    let again = h.json("DELETE", "/awareness", Value::Null).await;
    assert_eq!(again["removed"], 0);
    assert_eq!(again["memories_removed"], 0);
    let after = h.json("GET", STATUS, Value::Null).await;
    assert_eq!(after["evidence"]["scan"]["result"], "never");
    assert_eq!(after["evidence"]["pending_memories"]["count"], 0);
    assert_eq!(scan(), 0);
    assert!(h.app.cfg().agent.ambient_context);
}

#[tokio::test]
async fn awareness_forget_refreshes_memory_views_only_when_memories_changed() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    h.app.store.insert_memory("project", "private", "", 0.4, "observed", None, true, "").unwrap();
    let mut events = h.app.events.subscribe(None);
    let before = h.app.events.last_seq();
    let deleted = h.json("DELETE", "/awareness", Value::Null).await;
    assert_eq!(deleted["memories_removed"], 1);
    assert_eq!(h.app.events.last_seq(), before + 1);
    let Some(crate::events::Item::Event(notice)) = events.next().await else { panic!("memory update missing") };
    assert_eq!(notice.json, json!({"type":"memory_changed"}));
    h.json("DELETE", "/awareness", Value::Null).await;
    assert_eq!(h.app.events.last_seq(), before + 1);
}

#[derive(Default)]
struct DelayedReflection {
    entered: Notify,
    release: Notify,
    wait_for_embedding: bool,
}

#[async_trait]
impl Llm for DelayedReflection {
    async fn chat(&self, _: ChatRequest, _: DeltaFn<'_>) -> Result<ChatResponse> {
        if !self.wait_for_embedding {
            self.entered.notify_one();
            self.release.notified().await;
        }
        Ok(ChatResponse {
            message: Message::assistant(r#"[{"content":"The user is drafting a chapter about birds","kind":"project"}]"#),
            usage: Default::default(),
            model: "fixture".into(),
        })
    }

    async fn embed(&self, _: &[String]) -> Result<Vec<Vec<f32>>> {
        self.entered.notify_one();
        self.release.notified().await;
        Ok(vec![vec![1.0, 0.0]])
    }
}

#[tokio::test]
async fn awareness_busy_chats_do_not_prevent_reflection_on_recent_files() {
    let model = Arc::new(ScriptedLlm::new(vec![Message::assistant("[]")]));
    let h = harness(model.clone(), true, |c| {
        c.agent.ambient_context = true;
        c.agent.reflect = true;
    }).await;
    let now = crate::util::now_ts();
    for i in 0..15 {
        assert!(h.app.store.observe("file", &format!("note-{i}"), now - 60));
    }
    add_busy_chat_activity(&h.app.store, now);
    h.app.reflect_if_due().await.unwrap();
    assert_eq!(model.requests.lock().unwrap().len(), 1);
}

#[tokio::test]
async fn awareness_revoking_reflection_discards_the_pending_reply_even_after_reenabling() {
    for wait_for_embedding in [false, true] {
        let model = Arc::new(DelayedReflection { wait_for_embedding, ..Default::default() });
        let h = harness(model.clone(), true, |c| {
            c.agent.ambient_context = true;
            c.agent.reflect = true;
            c.agent.neural_memory = false;
            c.llm.embedding_model = if wait_for_embedding { "fixture".into() } else { String::new() };
        }).await;
        for i in 0..15 {
            assert!(h.app.store.observe("file", &format!("note-{i}"), crate::util::now_ts()));
        }
        let pending = {
            let app = h.app.clone();
            tokio::spawn(async move { app.reflect_if_due().await })
        };
        tokio::time::timeout(Duration::from_secs(5), model.entered.notified()).await.unwrap();
        let epoch = h.app.store.active_awareness_epoch().unwrap().unwrap();
        for value in [false, true] {
            let saved = h.json("POST", STATUS, json!({"reflect": value})).await;
            assert_eq!(saved["evidence"]["reflection_enabled"], value);
        }
        h.app.store.observe_chat(epoch, "still-active").unwrap();
        model.release.notify_one();
        assert!(pending.await.unwrap().unwrap().is_empty());
        assert_eq!(h.app.store.memory_count(), 0);
    }
}

#[tokio::test]
async fn awareness_forget_rejects_a_reflection_already_in_flight() {
    check_delayed_reflection(false, true).await;
    check_delayed_reflection(true, true).await;
}

#[tokio::test]
async fn awareness_off_discards_late_reflection_without_erasing_saved_history() {
    check_delayed_reflection(false, false).await;
    check_delayed_reflection(true, false).await;
}

async fn check_delayed_reflection(wait_for_embedding: bool, clear: bool) {
    let model = Arc::new(DelayedReflection { wait_for_embedding, ..Default::default() });
    let h = harness(model.clone(), true, |c| {
        c.agent.ambient_context = true;
        c.agent.reflect = true;
        c.agent.neural_memory = false;
        c.llm.embedding_model = if wait_for_embedding { "fixture".into() } else { String::new() };
    }).await;
    for i in 0..20 {
        assert!(h.app.store.observe("file", &format!("draft-{i}"), crate::util::now_ts()));
    }
    let app = h.app.clone();
    let pending = tokio::spawn(async move { app.reflect_if_due().await });
    tokio::time::timeout(Duration::from_secs(5), model.entered.notified()).await.unwrap();
    let before = h.json("GET", STATUS, Value::Null).await;
    assert!(before["evidence"]["reflection_attempted_at"].is_i64());
    assert_eq!(before["evidence"]["pending_memories"]["count"], 0);
    if clear {
        h.json("DELETE", "/awareness", Value::Null).await;
    } else {
        h.app.set_cfg_for_test(|c| c.agent.ambient_context = false);
    }
    model.release.notify_one();
    assert!(pending.await.unwrap().unwrap().is_empty());
    assert_eq!(h.app.store.memory_count(), 0);
    let after = h.json("GET", STATUS, Value::Null).await;
    if clear {
        assert!(after["evidence"]["reflection_attempted_at"].is_null());
        assert_eq!(after["evidence"]["files"]["count"], 0);
    } else {
        assert_eq!(after["enabled"], false);
        assert_eq!(after["evidence"]["reflection_attempted_at"], before["evidence"]["reflection_attempted_at"]);
        assert_eq!(after["evidence"]["files"]["count"], 20);
    }
}

#[tokio::test]
async fn awareness_off_and_pause_block_late_folder_and_chat_activity() {
    use crate::store::awareness::ScanResult;
    let h = harness(scripted(vec![]), true, |c| c.agent.ambient_context = true).await;
    let store = &h.app.store;
    let now = crate::util::now_ts();
    for pause in [false, true] {
        let (epoch, _) = store.begin_scan(now).unwrap();
        h.app.set_paused(pause);
        h.app.set_cfg_for_test(|c| c.agent.ambient_context = pause);
        assert!(store.finish_scan(epoch, now, ScanResult::Success, &[("late.md".into(), now)]).is_err());
        assert!(store.observe_chat(epoch, "late-session").is_err());
        assert!(store.observations_since(0, 10).unwrap().is_empty());
        h.app.set_paused(false);
        h.app.set_cfg_for_test(|c| c.agent.ambient_context = true);
    }
    let (epoch, _) = store.begin_scan(now).unwrap();
    store.observe_chat(epoch, "new-session").unwrap();
    assert_eq!(store.finish_scan(epoch, now, ScanResult::Success, &[("new.md".into(), now)]).unwrap(), 1);
    assert_eq!(store.observations_since(0, 10).unwrap().len(), 2);
}

#[tokio::test]
async fn awareness_forget_fences_late_folder_and_chat_writes_but_accepts_new_activity() {
    use crate::store::awareness::ScanResult;
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let store = &h.app.store;
    let now = crate::util::now_ts();
    let (epoch, _) = store.begin_scan(now).unwrap();
    h.json("DELETE", "/awareness", Value::Null).await;
    assert!(store.finish_scan(epoch, now, ScanResult::Success, &[("old".into(), now)]).is_err());
    assert!(store.observe_chat(epoch, "old chat").is_err());
    assert!(!store.begin_reflection(epoch, now).unwrap());
    let empty = h.json("GET", STATUS, Value::Null).await;
    assert_eq!(empty["evidence"]["scan"]["result"], "never");
    assert!(empty["evidence"]["reflection_attempted_at"].is_null());
    assert!(store.observations_since(0, 10).unwrap().is_empty());
    let (next, _) = store.begin_scan(now).unwrap();
    assert_eq!(store.finish_scan(next, now, ScanResult::Success, &[("new".into(), now)]).unwrap(), 1);
    store.observe_chat(next, "new chat").unwrap();
    let fresh = h.json("GET", STATUS, Value::Null).await;
    assert_eq!(fresh["evidence"]["files"]["count"], 1);
    assert_eq!(fresh["evidence"]["chats"]["count"], 1);
}

#[tokio::test]
async fn suggestion_receipts_only_report_checks_for_the_current_selection() {
    let h = harness(scripted(vec![]), true, |c| {
        c.agent.proactive = "suggest".into();
        c.agent.proactive_sources = vec!["tasks".into()];
    }).await;
    h.app.store.kv_set("proactive_cards_last_pass", &json!({
        "status": "held_subscription", "ts": 12, "items": 0, "cards": 0
    }).to_string()).unwrap();
    assert!(h.json("GET", "/awareness", Value::Null).await["cards_last_pass"].is_null());
    h.app.card_tick().await.unwrap();
    let first = h.json("GET", "/awareness", Value::Null).await;
    assert_eq!(first["cards_last_pass"]["status"], "no_new_evidence");
    assert_eq!(first["cards_last_pass"]["settings_revision"], first["settings_revision"]);
    let changed = h.json("POST", "/awareness", json!({"sources":["calendar"]})).await;
    assert!(changed["cards_last_pass"].is_null());
    assert!(h.json("GET", "/awareness", Value::Null).await["cards_last_pass"].is_null());
    h.app.card_tick().await.unwrap();
    let current = h.json("GET", "/awareness", Value::Null).await;
    assert_eq!(current["cards_last_pass"]["settings_revision"], changed["settings_revision"]);
    assert!(current["sessions_last_pass"].is_null());
    let off = h.json("POST", "/awareness", json!({"proactive":"off"})).await;
    assert!(off["cards_last_pass"].is_null());
}

#[tokio::test]
async fn suggestion_receipts_keep_session_only_work_local_and_respect_revocation() {
    let (h, _, model) = offered_session().await;
    let first = h.json("GET", "/awareness", Value::Null).await;
    assert!(first["cards_last_pass"].is_null());
    let local = &first["sessions_last_pass"];
    assert_eq!(local["settings_revision"], first["settings_revision"]);
    assert_eq!(local["status"], "suggestions_created");
    assert_eq!(local["items"], 1);
    assert_eq!(local["cards"], 1);
    assert!(!local.to_string().contains("cart page"));
    assert!(h.app.card_tick().await.unwrap().is_empty());
    let next = h.json("GET", "/awareness", Value::Null).await;
    assert_eq!(next["sessions_last_pass"]["status"], "scanned_no_proposals");
    assert_eq!(next["sessions_last_pass"]["cards"], 0);
    assert!(next["cards_last_pass"].is_null());
    assert!(model.requests.lock().unwrap().is_empty());
    h.app.set_cfg_for_test(|c| c.inherit.enabled = false);
    assert!(h.json("GET", "/awareness", Value::Null).await["sessions_last_pass"].is_null());
    assert!(h.app.card_tick().await.unwrap().is_empty());
    let blocked = h.json("GET", "/awareness", Value::Null).await;
    assert!(blocked["sessions_last_pass"].is_null());
    assert!(blocked["cards_last_pass"].is_null());
}

#[tokio::test]
async fn suggestion_receipts_keep_a_local_offer_when_the_provider_is_held_or_fails() {
    for held in [true, false] {
        let model = Arc::new(FailingLlm("fixture failure"));
        let h = inherit_harness(model.clone(), at_the_limit()).await;
        h.json("POST", "/inherit", json!({"on_limit":"ask"})).await;
        h.json("POST", "/awareness", json!({"proactive":"suggest","sources":["sessions","calendar"]})).await;
        team_accounts(&h, scripted(vec![]), scripted(vec![])).await;
        h.app.llm.swap(model);
        assert_eq!(h.app.llm.audit_identity().0, "test");
        if held {
            h.app.set_cfg_for_test(|c| {
                c.llm.provider = "codex-cli".into();
                c.llm.allow_unattended_subscription = false;
            });
        }
        h.app.store.upsert_knowledge("calendar_local", "evt-1@1", "Budget review", "When: soon\nWhere: Room 2", crate::util::now_ts() + 3000).unwrap();
        let result = h.app.card_tick().await;
        if held {
            assert_eq!(result.unwrap().len(), 1);
        } else {
            assert!(result.is_err());
        }
        let checks = h.json("GET", "/awareness", Value::Null).await;
        assert_eq!(checks["cards_last_pass"]["status"], if held { "held_subscription" } else { "model_error" });
        assert_eq!(checks["cards_last_pass"]["cards"], 0);
        assert_eq!(checks["sessions_last_pass"]["status"], "suggestions_created");
        assert_eq!(checks["sessions_last_pass"]["cards"], 1);
        let changed = h.json("POST", "/awareness", json!({"sources":["calendar"]})).await;
        assert!(changed["sessions_last_pass"].is_null());
        assert!(changed["cards_last_pass"].is_null());
    }
}

#[tokio::test]
async fn suggestion_receipts_distinguish_failed_local_discovery_from_no_proposals() {
    let h = harness(scripted(vec![]), true, |c| {
        c.inherit.enabled = true;
        c.agent.proactive = "suggest".into();
        c.agent.proactive_sources = vec!["sessions".into(), "tasks".into()];
    }).await;
    std::fs::write(h.app.cfg().home.join(crate::inherit::directive::OVERRIDE_FILE), "[[invalid fixture").unwrap();
    assert!(h.app.card_tick().await.unwrap().is_empty());
    let result = h.json("GET", "/awareness", Value::Null).await;
    assert_eq!(result["sessions_last_pass"]["status"], "session_error");
    assert!(result["sessions_last_pass"]["items"].is_null());
    assert!(!result["sessions_last_pass"].to_string().contains("fixture"));
    assert_eq!(result["cards_last_pass"]["status"], "no_new_evidence");
}

#[tokio::test]
async fn awareness_resume_skips_only_files_written_during_each_opt_out() {
    for pause in [false, true] {
        let h = harness(scripted(vec![]), true, |c| c.agent.ambient_context = true).await;
        let store = &h.app.store;
        let folder = h.dir.path().join("activity");
        std::fs::create_dir(&folder).unwrap();
        let write = |path: &str| {
            let file = std::fs::File::create(folder.join(path)).unwrap();
            file.set_modified(std::time::SystemTime::now()).unwrap();
        };
        let scan = || crate::ambient::observe(store, &folder, h.app.cfg());
        write("kept.md");
        assert_eq!(scan(), 1);
        for i in 0..2 {
            write(&format!("before-{i}.md"));
            if pause {
                h.json("POST", "/pause", json!({"paused":true})).await;
            } else {
                h.json("POST", "/awareness", json!({"enabled":false})).await;
            }
            write(&format!("ignored-{i}.md"));
            assert_eq!(scan(), 0);
            if pause {
                h.json("POST", "/pause", json!({"paused":false})).await;
            } else {
                h.json("POST", "/awareness", json!({"enabled":true})).await;
            }
        }
        write("after.md");
        assert_eq!(scan(), 3);
        assert_eq!(scan(), 0);
        let mut paths: Vec<_> = store.observations_since(0, 20).unwrap().into_iter().map(|(_, _, path)| path).collect();
        paths.sort();
        assert_eq!(paths, ["after.md", "before-0.md", "before-1.md", "kept.md"]);
    }
}

#[tokio::test]
async fn awareness_resume_still_rejects_pre_toggle_work() {
    use crate::store::awareness::ScanResult;
    for pause in [false, true] {
        let h = harness(scripted(vec![]), true, |c| {
            c.agent.ambient_context = true;
            c.agent.reflect = true;
        }).await;
        let store = &h.app.store;
        let now = crate::util::now_ts();
        let (old, _) = store.begin_scan(now).unwrap();
        store.observe_chat(old, "retained").unwrap();
        for off in [true, false] {
            if pause {
                h.json("POST", "/pause", json!({"paused":off})).await;
            } else {
                h.json("POST", "/awareness", json!({"enabled":!off})).await;
            }
        }
        assert!(store.finish_scan(old, now, ScanResult::Success, &[("late.md".into(), now)]).is_err());
        assert!(store.observe_chat(old, "late").is_err());
        assert!(!store.begin_reflection(old, now).unwrap());
        let (new, _) = store.begin_scan(now).unwrap();
        assert_eq!(store.finish_scan(new, now, ScanResult::Success, &[("fresh.md".into(), now)]).unwrap(), 1);
        assert_eq!(store.observations_since(0, 10).unwrap().len(), 2);
    }
}

#[tokio::test]
async fn awareness_resume_honors_overlapping_pause_and_disable() {
    let h = harness(scripted(vec![]), true, |c| c.agent.ambient_context = true).await;
    let folder = h.dir.path().join("overlap");
    std::fs::create_dir(&folder).unwrap();
    let write = |name: &str| std::fs::File::create(folder.join(name)).unwrap().set_modified(std::time::SystemTime::now()).unwrap();
    let scan = || crate::ambient::observe(&h.app.store, &folder, h.app.cfg());
    h.json("POST", "/pause", json!({"paused":true})).await;
    write("paused.md");
    h.json("POST", "/awareness", json!({"enabled":false})).await;
    write("both.md");
    h.json("POST", "/pause", json!({"paused":false})).await;
    write("disabled.md");
    assert_eq!(scan(), 0);
    h.json("POST", "/awareness", json!({"enabled":true})).await;
    assert_eq!(scan(), 0);
    write("allowed.md");
    assert_eq!(scan(), 1);
}

#[tokio::test]
async fn awareness_global_resume_rechecks_the_sharing_choice_without_blocking_pause() {
    let h = harness(scripted(vec![]), true, |c| {
        c.agent.ambient_context = true;
        c.agent.reflect = false;
    }).await;
    let first = h.json("GET", STATUS, Value::Null).await;
    let original = &first["settings_revision"];
    let stopped = h.json("POST", "/pause", json!({"paused":true})).await;
    assert_eq!(stopped["paused"], true);
    let latest = h.json("POST", STATUS, json!({"reflect":true})).await;
    assert_ne!(latest["settings_revision"], *original);
    let stale = h.send("POST", "/pause", json!({"paused":false, "expected_revision":original})).await;
    assert_eq!(stale.status, 409);
    assert!(h.app.paused());
    let invalid = h.send("POST", "/pause", json!({"paused":false, "expected_revision":null})).await;
    assert!(invalid.status >= 400);
    assert!(h.app.paused());
    let resumed = h.json("POST", "/pause", json!({"paused":false, "expected_revision":latest["settings_revision"]})).await;
    assert_eq!(resumed["paused"], false);
    let stopped = h.json("POST", "/pause", json!({"paused":true, "expected_revision":original})).await;
    assert_eq!(stopped["paused"], true);
}

#[tokio::test]
async fn awareness_resume_does_not_report_success_when_storage_rejects_the_change() {
    let h = harness(scripted(vec![]), true, |c| c.agent.ambient_context = true).await;
    h.json("POST", "/awareness", json!({"enabled":false})).await;
    h.json("POST", "/pause", json!({"paused":true})).await;
    h.app.store.with_conn(|db| {
        db.execute_batch("CREATE TRIGGER block_resume BEFORE INSERT ON kv
            WHEN NEW.k='paused' OR NEW.k LIKE 'awareness:%'
            BEGIN SELECT RAISE(ABORT, 'blocked'); END;")?;
        Ok(())
    }).unwrap();
    assert!(h.send("POST", "/pause", json!({"paused":false})).await.status >= 400);
    assert!(h.app.paused());
    assert!(h.send("POST", "/awareness", json!({"enabled":true})).await.status >= 400);
    assert!(!h.app.cfg().agent.ambient_context);
    assert!(!Config::read_saved(&h.app.cfg().home).unwrap().agent.ambient_context);
}

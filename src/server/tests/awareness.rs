use super::*;
use tokio::sync::Notify;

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
    assert!(store.observe("file", "notes/plan.md", now));
    assert_eq!(h.app.run_triggers().await, 0);
    assert!(model.requests.lock().unwrap().is_empty());
    assert_eq!(store.kv_get(&cursor), Some(before));
    h.app.set_cfg_for_test(|c| c.agent.ambient_context = true);
    assert_eq!(h.app.run_triggers().await, 1);
    assert_eq!(h.app.run_triggers().await, 0);
}

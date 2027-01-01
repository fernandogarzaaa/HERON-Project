use super::*;
use crate::model_policy::ModelPolicy;
use std::sync::atomic::{AtomicUsize, Ordering};

#[derive(Default)]
struct Probe(AtomicUsize);

#[async_trait]
impl Llm for Probe {
    async fn chat(&self, _: ChatRequest, _: DeltaFn<'_>) -> Result<ChatResponse> {
        self.0.fetch_add(1, Ordering::SeqCst);
        Ok(ChatResponse { model: "fixture".into(), message: Message::assistant("Receipt"), usage: Default::default() })
    }

    fn audit_identity(&self) -> (String, String) {
        ("http:external.invalid".into(), String::new())
    }
}

#[tokio::test]
async fn owner_sees_the_configured_price_change_and_unknown_retention_before_a_job() {
    let h = harness(scripted(vec![]), true, |cfg| {
        cfg.llm.provider = "http".into();
        cfg.llm.base_url = "https://generativelanguage.googleapis.com/v1beta/openai".into();
        cfg.llm.model = "gemini-4-argon".into();
    }).await;
    let preview = h.json("GET", "/model-policy", Value::Null).await;
    let first = &preview["destinations"][0];
    assert_eq!(first["model"], "gemini-4-argon");
    assert_eq!(first["change"]["billable"], "gemini-4-carbon");
    assert_eq!(first["retention"], "unknown");
    assert_eq!(first["local_only"], false);
    assert_eq!(first["zero_retention"], false);
    assert!(!preview.to_string().contains("googleapis.com"));
}

#[tokio::test]
async fn a_saved_job_refuses_stale_updates_and_never_sends_to_an_unverified_account() {
    let client = Arc::new(Probe::default());
    let h = harness(client.clone(), true, |_| {}).await;
    let store = &h.app.store;
    let id = store.add_schedule("Receipts", "0 9 * * *", "Sum receipts", i64::MAX - 1, "").unwrap();
    let path = format!("/schedules/{id}/model-policy");
    let preview = format!("/model-policy?schedule={id}");
    assert_eq!(h.json("GET", &preview, Value::Null).await["policy"], "configured");
    let saved = h.json("POST", &path, json!({"expected":"configured", "policy":"zero_retention"})).await;
    assert_eq!(saved["policy"], "zero_retention");
    assert_eq!(h.send("POST", &path, json!({"expected":"configured", "policy":"configured"})).await.status, 409);
    assert_eq!(h.json("GET", &preview, Value::Null).await["policy"], "zero_retention");
    h.app.run_now(id).await.unwrap();
    assert_eq!(client.0.load(Ordering::SeqCst), 0);
    let runs = store.schedule_job_runs(id, 1).unwrap();
    assert_eq!(runs[0].2, "failed");
    let sid = runs[0].4.as_ref().unwrap();
    assert_eq!(ModelPolicy::session(store, sid), ModelPolicy::ZeroRetention);
    assert!(store.remove_schedule(id).unwrap());
    assert_eq!(ModelPolicy::schedule(store, id), ModelPolicy::Configured);
    assert_eq!(ModelPolicy::session(store, sid), ModelPolicy::ZeroRetention);
}

#[tokio::test]
async fn a_shared_job_keeps_its_constraint_for_older_follow_up_clients() {
    let client = Arc::new(Probe::default());
    let h = harness(client.clone(), true, |_| {}).await;
    let mut body = json!({"key":"ready:tidy-folder","values":{"folder to tidy":"Desktop"}});
    assert_eq!(h.send("POST", "/shared/run-with-policy", body.clone()).await.status, 400);
    body["model_policy"] = json!("made_up");
    assert_eq!(h.send("POST", "/shared/run-with-policy", body.clone()).await.status, 400);
    body["model_policy"] = json!("local_only");
    let run = h.json("POST", "/shared/run-with-policy", body).await;
    let sid = run["session_id"].as_str().unwrap();
    idle(&h, sid).await;
    let mut session = Session::load(&h.app.store, sid).unwrap();
    let agent = h.app.agent(Arc::new(crate::permissions::DenyAll));
    let result = agent.run_turn(&mut session, "Try again", &crate::agent::null_sink()).await;
    assert!(result.is_err());
    assert_eq!(client.0.load(Ordering::SeqCst), 0);
    assert_eq!(ModelPolicy::session(&h.app.store, sid), ModelPolicy::LocalOnly);
    h.app.store.kv_set(&format!("session_model_policy:{sid}"), "invalid").unwrap();
    assert!(agent.run_turn(&mut session, "One more time", &crate::agent::null_sink()).await.is_err());
    assert_eq!(client.0.load(Ordering::SeqCst), 0);
}

#[tokio::test]
async fn forwarding_a_previous_result_preserves_its_privacy_after_settings_change() {
    let client = Arc::new(Probe::default());
    let h = harness(client.clone(), true, |_| {}).await;
    let store = &h.app.store;
    let source = store.add_schedule("Source", "0 9 * * *", "Private", i64::MAX - 1, "").unwrap();
    let target = store.add_schedule("Target", "0 10 * * *", "Use prior result", i64::MAX - 1, "").unwrap();
    store.set_schedule_workflow(target, &json!({"context_from": source}).to_string()).unwrap();
    ModelPolicy::LocalOnly.scope(async { store.record_schedule_run(source, "Private result", 1).unwrap() }).await;
    let path = format!("/model-policy?schedule={target}");
    let preview = h.json("GET", &path, Value::Null).await;
    assert_eq!(preview["policy"], "configured");
    assert_eq!(preview["inherited"], "local_only");
    assert!(!preview.to_string().contains("Private result"));
    h.app.run_now(target).await.unwrap();
    assert_eq!(client.0.load(Ordering::SeqCst), 0);
    assert_eq!(store.get_schedule(target).unwrap().result_model_policy, ModelPolicy::LocalOnly);
    store.record_schedule_run(source, "New public result", 1).unwrap();
    assert_eq!(h.json("GET", &path, Value::Null).await["inherited"], "configured");
}

#[tokio::test]
async fn a_queued_trigger_keeps_its_original_policy_when_the_job_changes() {
    use crate::intelligence::runner;
    let client = Arc::new(Probe::default());
    let h = harness(client.clone(), true, |_| {}).await;
    let store = &h.app.store;
    let task = store.add_task("Receipt", "", 1, None).unwrap();
    let schedule = store.add_trigger("Invoices", "@email:invoice", "", "").unwrap();
    let workflow = crate::workflow::Workflow::parse(&json!([{"id":"review","do":"ask","prompt":"Check the invoice"}])).unwrap();
    assert!(store.set_job_model_policy(schedule, ModelPolicy::Configured, ModelPolicy::LocalOnly).unwrap());
    let key = format!("trigger_cursor_v2:{schedule}");
    let event = store.admit_trigger_event(schedule, "one", &key, "1", task, &workflow, json!({}), &[]).unwrap().unwrap();
    assert!(store.set_job_model_policy(schedule, ModelPolicy::LocalOnly, ModelPolicy::Configured).unwrap());
    assert_eq!(ModelPolicy::session(store, &event.session_id), ModelPolicy::LocalOnly);
    runner::claim(&h.app, &event.id).unwrap();
    let result = runner::drive(&h.app, &event.id, true).await.unwrap();
    assert_eq!(result, crate::intelligence::ExecutionPhase::Failed);
    assert_eq!(client.0.load(Ordering::SeqCst), 0);
}

#[test]
fn delegated_work_cannot_downgrade_an_existing_session() {
    let store = Store::in_memory().unwrap();
    let parent = store.create_session("owner", "user").unwrap();
    let child = store.create_session("piece", "proactive").unwrap();
    ModelPolicy::LocalOnly.attach(&store, &parent).unwrap();
    crate::show::carry(&store, &parent, &child).unwrap();
    assert_eq!(ModelPolicy::session(&store, &child), ModelPolicy::LocalOnly);
    ModelPolicy::ZeroRetention.attach(&store, &child).unwrap();
    crate::show::carry(&store, &parent, &child).unwrap();
    assert_eq!(ModelPolicy::session(&store, &child), ModelPolicy::ZeroRetention);
    crate::show::share(&store, &[parent.clone(), child]).unwrap();
    assert_eq!(ModelPolicy::session(&store, &parent), ModelPolicy::ZeroRetention);
}

#[tokio::test]
async fn another_device_cannot_inspect_or_change_ai_policy() {
    let h = harness(scripted(vec![]), true, |cfg| cfg.server.bind = "0.0.0.0".into()).await;
    assert_eq!(h.send("GET", "/model-policy", Value::Null).await.status, 403);
    let body = json!({"expected":"zero_retention", "policy":"configured"});
    assert_eq!(h.send("POST", "/schedules/1/model-policy", body).await.status, 403);
}

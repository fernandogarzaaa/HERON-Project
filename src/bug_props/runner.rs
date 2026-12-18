//! Property test for audit C11 and C15: an event trigger sees every event of its family, once.

use super::*;
use crate::app::App;
use crate::prop_gen::Rng;
use crate::store::Store;
use std::sync::Arc;

/// Whatever mix of sources, titles and bursts arrives between runs (more than a page from one
/// source included), every new matching event of the trigger's own family is received exactly once
/// and no event of another family or before the trigger existed is.
#[tokio::test(flavor = "multi_thread")]
async fn prop_a_trigger_receives_every_new_matching_event_of_its_family_once() {
    let dir = tempfile::tempdir().unwrap();
    let mut cfg = crate::config::Config { home: dir.path().join("home"), ..Default::default() };
    cfg.agent.auto_memory = false;
    cfg.agent.ambient_context = false;
    cfg.ensure_home().unwrap();
    std::fs::create_dir_all(dir.path().join("ws")).unwrap();
    let store = Store::open(&dir.path().join("home/heron.db")).unwrap();
    let app = Arc::new(App::assemble(cfg, dir.path().join("ws"), store, Arc::new(crate::llm::ScriptedLlm::new(vec![]))).await.unwrap());
    crate::risk_notice::accept_current(&app.store).unwrap();

    let mail = ["google_email:abc", "microsoft_email:xyz", "mail_local", "email", "google_email:def"];
    let calendar = ["google_calendar:abc", "calendar_local", "microsoft_calendar:x", "calendar"];
    let message = ["telegram", "slack:T1", "discord", "imessage", "whatsapp:w", "message"];
    let mut counter = 0u64;
    for seed in 0..40u64 {
        let mut r = Rng::new(seed);
        let (kind, family): (&str, &[&str]) = *r.pick(&[("email", &mail[..]), ("calendar", &calendar[..]), ("message", &message[..])]);
        let pattern = *r.pick(&["", "invoice"]);
        let task = app.store.add_task("Trigger", "", 1, None).unwrap();
        let id = app.store.add_trigger("t", &format!("@{kind}:{pattern}"), "", "").unwrap();
        let workflow = serde_json::json!({ "steps": [{"id": "seen", "do": "set", "value": "{{ trigger.event }}"}], "criteria": [], "execution_task": task });
        app.store.set_schedule_workflow(id, &workflow.to_string()).unwrap();
        let job = app.store.get_schedule(id).unwrap();
        for _ in 0..r.below(3) {
            counter += 1;
            app.store.upsert_knowledge(r.pick(&family), &format!("before{counter}"), "invoice earlier", "", crate::util::now_ts()).unwrap();
        }
        assert_eq!(run_trigger(&app, &job).await, 0, "seed {seed}: first sight starts from now");
        let mut expected = 0;
        for _round in 0..(1 + r.below(4)) {
            let burst = if r.chance(5) { 40 + r.below(40) } else { r.below(6) };
            let pool: &[&str] = if r.chance(2) { family } else { &mail[..] };
            let source = *r.pick(pool);
            for _ in 0..burst {
                counter += 1;
                let source = if r.chance(3) { *r.pick(&family) } else { source };
                let title = if r.chance(2) { "invoice due" } else { "lunch" };
                app.store.upsert_knowledge(source, &format!("e{counter}"), title, "", crate::util::now_ts()).unwrap();
                if family.contains(&source) && (pattern.is_empty() || title.contains(pattern)) {
                    expected += 1;
                }
            }
            for _ in 0..r.below(3) {
                run_trigger(&app, &job).await;
            }
        }
        for _ in 0..12 {
            run_trigger(&app, &job).await;
        }
        let got = app.store.trigger_receipt_count(job.id).unwrap();
        assert_eq!(got, expected, "seed {seed}: @{kind}:{pattern} received {got} of {expected} events");
    }
}

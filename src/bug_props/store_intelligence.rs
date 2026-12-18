//! Property test for audit B2: deleting things fails with "FOREIGN KEY constraint failed".

use super::*;
use crate::prop_gen::Rng;

fn dangling(store: &Store) -> i64 {
    store.db().query_row("SELECT COUNT(*) FROM pragma_foreign_key_check", [], |r| r.get(0)).unwrap()
}

/// For every order of creating and deleting conversations, projects, tasks, plans and triggers: no
/// delete ever fails on a foreign key, no row is left pointing at a deleted one, and a task is
/// refused only while a plan of it is live or a trigger still holds a receipt for it.
#[test]
fn prop_no_delete_order_hits_a_foreign_key_or_leaves_a_dangling_row() {
    let phases = ["draft", "ready", "running", "waiting_approval", "interrupted", "verifying", "verified", "completed", "needs_attention", "failed", "cancelled"];
    for seed in 0..300u64 {
        let mut r = Rng::new(seed);
        let store = Store::in_memory().unwrap();
        let wf = || crate::workflow::Workflow { steps: vec![] };
        let mut sessions: Vec<String> = vec![];
        let mut projects: Vec<i64> = vec![];
        let mut tasks: Vec<i64> = vec![];
        let mut triggers: Vec<i64> = vec![];
        let mut plans: Vec<(String, i64)> = vec![];
        let mut log: Vec<String> = vec![];
        for step in 0..(2 + r.below(14)) {
            let ctx = |log: &Vec<String>| format!("seed {seed} step {step}: {log:?}");
            match r.below(10) {
                0 => {
                    projects.push(store.create_project(&format!("P{step}"), "").unwrap().id);
                    log.push("project".into());
                }
                1 | 2 => {
                    let s = store.create_session("c", "user").unwrap();
                    if !projects.is_empty() && r.chance(2) {
                        store.bind_session_project(&s, Some(*r.pick(&projects))).unwrap();
                    }
                    sessions.push(s);
                    log.push("session".into());
                }
                3 => {
                    tasks.push(store.add_task("t", "", 1, None).unwrap());
                    log.push("task".into());
                }
                4 if !tasks.is_empty() => {
                    let t = *r.pick(&tasks);
                    let project = (!projects.is_empty() && r.chance(2)).then(|| *r.pick(&projects));
                    let e = store.create_execution(t, project, wf(), serde_json::json!({}), vec![]).unwrap();
                    store.db().execute("UPDATE executions SET phase=? WHERE id=?", params![r.pick(&phases), e.id]).unwrap();
                    if r.chance(2) {
                        store.db().execute("INSERT INTO execution_steps(execution_id,address,payload) VALUES (?,'a','{}')", [&e.id]).unwrap();
                        store.db().execute("INSERT INTO execution_checks(execution_id,criterion_id,payload) VALUES (?,'c','{}')", [&e.id]).unwrap();
                    }
                    plans.push((e.id, t));
                    log.push(format!("plan of {t}"));
                }
                5 => {
                    triggers.push(store.add_schedule("w", "@inbox", "automation", 0, "").unwrap());
                    log.push("trigger".into());
                }
                6 if !tasks.is_empty() && !triggers.is_empty() => {
                    let (tr, t) = (*r.pick(&triggers), *r.pick(&tasks));
                    if let Some(e) = store.admit_trigger_event(tr, &format!("ev{step}"), "c", "1", t, &wf(), serde_json::json!({}), &[]).unwrap() {
                        plans.push((e.id, t));
                    }
                    log.push(format!("event of {tr} for {t}"));
                }
                7 if !sessions.is_empty() => {
                    let s = sessions.swap_remove(r.below(sessions.len()));
                    store.delete_session(&s).unwrap_or_else(|e| panic!("{}: delete_session: {e:#}", ctx(&log)));
                    assert!(!store.list_sessions(1000, true).unwrap().iter().any(|x| x.id == s), "{}: a deleted conversation is still listed", ctx(&log));
                    log.push("delete session".into());
                }
                8 if !tasks.is_empty() => {
                    let t = tasks.swap_remove(r.below(tasks.len()));
                    let busy: i64 = store.db().query_row("SELECT COUNT(*) FROM executions WHERE task_id=? AND phase IN ('ready','running','waiting_approval','interrupted','verifying')", [t], |x| x.get(0)).unwrap();
                    let held: i64 = store.db().query_row("SELECT COUNT(*) FROM trigger_receipts WHERE execution_id IN (SELECT id FROM executions WHERE task_id=?)", [t], |x| x.get(0)).unwrap();
                    match store.delete_task(t) {
                        Ok(removed) => {
                            assert!(busy == 0 && held == 0, "{}: deleted a task with {busy} live plans and {held} receipts", ctx(&log));
                            assert_eq!(removed, Some(plans.iter().filter(|p| p.1 == t).count()), "{}", ctx(&log));
                            plans.retain(|p| p.1 != t);
                        }
                        Err(e) => {
                            assert!(!format!("{e:#}").contains("FOREIGN KEY"), "{}: {e:#}", ctx(&log));
                            assert!(busy > 0 || held > 0, "{}: refused a task with nothing holding it: {e:#}", ctx(&log));
                            tasks.push(t);
                        }
                    }
                    log.push(format!("delete task {t}"));
                }
                9 if !triggers.is_empty() => {
                    let tr = triggers.swap_remove(r.below(triggers.len()));
                    assert!(store.remove_schedule(tr).unwrap_or_else(|e| panic!("{}: remove_schedule: {e:#}", ctx(&log))), "{}", ctx(&log));
                    assert_eq!(store.trigger_receipt_count(tr).unwrap(), 0, "{}: receipts outlived their trigger", ctx(&log));
                    log.push(format!("remove trigger {tr}"));
                }
                _ => {}
            }
            assert_eq!(dangling(&store), 0, "{}: rows point at rows that are gone", ctx(&log));
        }
    }
}

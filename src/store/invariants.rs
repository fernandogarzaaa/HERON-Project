//! Implicit invariants of the store that need its private connection or migration steps. The
//! inventory is orchestrate/heron-fixall/invariants.md.

use super::*;
use crate::intelligence::ExecutionPhase;
use crate::invariants::Rng;

fn count(store: &Store, sql: &str) -> i64 {
    store.db().query_row(sql, [], |r| r.get(0)).unwrap()
}

fn shape(conn: &Connection) -> Vec<String> {
    let mut st = conn.prepare("SELECT type || ' ' || name || ': ' || COALESCE(sql, '') FROM sqlite_master WHERE name NOT LIKE 'sqlite\\_%' ESCAPE '\\' ORDER BY type, name").unwrap();
    let rows = st.query_map([], |r| r.get::<_, String>(0)).unwrap().collect::<rusqlite::Result<Vec<_>>>().unwrap();
    rows
}

fn fresh(k: usize) -> Connection {
    let mut conn = Connection::open_in_memory().unwrap();
    conn.execute_batch(PRAGMAS).unwrap();
    migrate(&mut conn, &STEPS[..k]).unwrap();
    conn
}

/// INV-47: every earlier format upgrades to exactly the shape a new database has, and each prefix
/// of the steps records its own length as the format. Exhaustive over the 13 starting formats 0..=12.
#[test]
fn inv47_every_format_upgrades_to_the_same_shape() {
    let target = shape(&fresh(STEPS.len()));
    for k in 0..=STEPS.len() {
        let mut conn = fresh(k);
        assert_eq!(user_version(&conn).unwrap(), k as i64);
        migrate(&mut conn, STEPS).unwrap();
        assert_eq!(user_version(&conn).unwrap(), SCHEMA_VERSION);
        assert_eq!(shape(&conn), target, "upgrading from format {k}");
    }
}

/// INV-48: `migrate` is idempotent: a second (and third) run changes neither the format nor the
/// shape, from every starting format.
#[test]
fn inv48_migrate_is_idempotent() {
    for k in 0..=STEPS.len() {
        let mut conn = fresh(k);
        migrate(&mut conn, STEPS).unwrap();
        let once = shape(&conn);
        for _ in 0..2 {
            migrate(&mut conn, STEPS).unwrap();
            assert_eq!(shape(&conn), once, "from format {k}");
            assert_eq!(user_version(&conn).unwrap(), SCHEMA_VERSION);
        }
    }
}

/// INV-49 (counterexample to the literal statement): each step can be run again on a database it
/// already upgraded. Nothing reachable relies on this, because `migrate` runs only the steps above
/// `user_version`, inside one IMMEDIATE transaction; see invariants.md#INV-49 for which steps fail.
#[test]
fn inv49_each_step_can_run_twice() {
    let mut failing = vec![];
    for (i, step) in STEPS.iter().enumerate() {
        let conn = fresh(i + 1);
        if let Err(e) = step(&conn) {
            failing.push(format!("step to format {}: {e}", i + 1));
        }
    }
    assert!(failing.is_empty(), "{}", failing.join("\n"));
}

/// The phases `delete_task` treats as live.
const LIVE: [ExecutionPhase; 5] = [ExecutionPhase::Ready, ExecutionPhase::Running, ExecutionPhase::WaitingApproval, ExecutionPhase::Interrupted, ExecutionPhase::Verifying];
const PHASES: [ExecutionPhase; 11] = [
    ExecutionPhase::Draft,
    ExecutionPhase::Ready,
    ExecutionPhase::Running,
    ExecutionPhase::WaitingApproval,
    ExecutionPhase::Interrupted,
    ExecutionPhase::Verifying,
    ExecutionPhase::Verified,
    ExecutionPhase::Completed,
    ExecutionPhase::NeedsAttention,
    ExecutionPhase::Failed,
    ExecutionPhase::Cancelled,
];

fn totals(store: &Store) -> Vec<i64> {
    ["tasks", "executions", "execution_steps", "execution_checks", "sessions", "session_projects", "trigger_receipts"].iter().map(|t| count(store, &format!("SELECT COUNT(*) FROM {t}"))).collect()
}

/// INV-36: deleting a task either refuses and changes nothing, or removes the task and every row
/// that hangs off it, leaving no foreign-key violation. Exhaustive over all 11 execution phases x
/// with or without a step, a check and a project binding.
#[test]
fn inv36_delete_task_is_all_or_nothing_for_every_phase() {
    for phase in PHASES {
        for extras in [false, true] {
            let store = Store::in_memory().unwrap();
            let project = store.create_project("P", "").unwrap();
            let task = store.add_task("T", "", 1, None).unwrap();
            let e = store.create_execution(task, extras.then_some(project.id), crate::workflow::Workflow { steps: vec![] }, serde_json::json!({}), vec![]).unwrap();
            if extras {
                store.db().execute("INSERT INTO execution_steps(execution_id,address,payload) VALUES (?,'a','{}')", [&e.id]).unwrap();
                store.db().execute("INSERT INTO execution_checks(execution_id,criterion_id,payload) VALUES (?,'c','{}')", [&e.id]).unwrap();
            }
            store.db().execute("UPDATE executions SET phase=? WHERE id=?", params![intelligence::phase_name(phase), e.id]).unwrap();
            let before = totals(&store);
            match store.delete_task(task) {
                Ok(Some(1)) => {
                    assert!(!LIVE.contains(&phase), "{phase:?} was deleted while live");
                    assert_eq!(count(&store, "SELECT COUNT(*) FROM executions"), 0);
                    assert_eq!(count(&store, "SELECT COUNT(*) FROM execution_steps"), 0);
                    assert_eq!(count(&store, "SELECT COUNT(*) FROM execution_checks"), 0);
                    assert_eq!(count(&store, "SELECT COUNT(*) FROM tasks"), 0);
                }
                Err(err) => {
                    assert!(LIVE.contains(&phase), "{phase:?} refused: {err:#}");
                    assert!(err.chain().any(|c| c.downcast_ref::<TaskBusy>().is_some()));
                    assert_eq!(totals(&store), before, "{phase:?}: a refusal changed nothing");
                }
                other => panic!("{phase:?}: {other:?}"),
            }
            let violations: i64 = store.db().prepare("PRAGMA foreign_key_check").unwrap().query_map([], |_| Ok(())).unwrap().count() as i64;
            assert_eq!(violations, 0, "{phase:?}");
        }
    }
}

/// INV-37 (counterexample): deleting a conversation (DELETE /api/sessions/{id} calls only
/// `delete_session`) leaves nothing of it behind except the append-only activity log. Left today:
/// four `kv` keys (its folder grants, which `session_grants` still lists in Settings, its
/// credential-read mark, `session_from`, `script_only`) and its rows in `approvals`, `checkpoints`
/// (earlier file contents), `suggestions` and `egress_log`. The egress ledger is append-only in the
/// database (a trigger refuses deletes), so it stays with the activity log and is not counted.
#[test]
fn inv37_deleting_a_conversation_leaves_nothing_behind() {
    let store = Store::in_memory().unwrap();
    let id = store.create_session("t", "user").unwrap();
    for key in [format!("pinned:{id}"), format!("tainted:{id}"), format!("session_agent:{id}"), format!("egress-gate:secret-read:{id}"), format!("session_from:{id}"), format!("script_only:{id}"), format!("words_outside:{id}"), crate::always::rang_key(&id), crate::agents::handed_out_key(&id)] {
        store.kv_set(&key, "1").unwrap();
    }
    store.kv_set(&format!("grants:{id}"), &serde_json::to_string(&["shell:ls *"]).unwrap()).unwrap();
    assert!(store.session_grants().unwrap().iter().any(|(s, _)| *s == id));
    store.park_approval(&id, "shell", "{}", "ls", "ls", "exec", false, "user").unwrap();
    store.db().execute("INSERT INTO checkpoints(ts,session_id,path,existed,prev) VALUES (0,?,'/w/a.txt',1,x'73656372657421')", [&id]).unwrap();
    store.db().execute("INSERT INTO suggestions(ts,title,prompt,session_id) VALUES (0,'t','p',?)", [&id]).unwrap();
    store.db().execute("INSERT INTO egress_log(ts,host,surface,session_id,decision) VALUES (0,'example.com','web',?,'allow')", [&id]).unwrap();
    store.db().execute("INSERT INTO persistent_runs(id,status,session_id,updated_at,body) VALUES ('r','completed',?,0,'secret')", [&id]).unwrap();
    // A run that has gone on in another conversation keeps going, without what came from this one.
    store.db().execute("INSERT INTO persistent_runs(id,status,session_id,updated_at,body) VALUES ('on','active','next',0,'{}')", []).unwrap();
    store.db().execute("INSERT INTO session_handoffs(run_id,from_session_id,to_session_id,generation,reason,capsule,tainted,taint_sources,created_at) VALUES ('on',?,'next',1,'full','secret',0,'[]',0)", [&id]).unwrap();
    for run in ["r", "on"] {
        store.db().execute("INSERT INTO feedback_iterations(run_id,session_id,n,action,observation,verdict,created_at) VALUES (?,?,1,'secret','secret','ok',0)", [run, &id]).unwrap();
    }
    store.delete_session(&id).unwrap();
    let mut left: Vec<String> = store.db().prepare("SELECT k FROM kv WHERE k LIKE ?").unwrap().query_map([format!("%{id}%")], |r| r.get(0)).unwrap().collect::<rusqlite::Result<_>>().unwrap();
    for table in ["messages", "approvals", "checkpoints", "suggestions", "session_projects", "persistent_runs", "feedback_iterations"] {
        let n: i64 = store.db().query_row(&format!("SELECT COUNT(*) FROM {table} WHERE session_id=?"), [&id], |r| r.get(0)).unwrap();
        if n > 0 {
            left.push(format!("{table}: {n} row(s)"));
        }
    }
    let handoffs: i64 = store.db().query_row("SELECT COUNT(*) FROM session_handoffs", [], |r| r.get(0)).unwrap();
    let runs: i64 = store.db().query_row("SELECT COUNT(*) FROM persistent_runs", [], |r| r.get(0)).unwrap();
    assert_eq!((handoffs, runs), (0, 1));
    if store.session_grants().unwrap().iter().any(|(s, _)| *s == id) {
        left.push("session_grants() still lists its grant".into());
    }
    assert!(left.is_empty(), "left behind: {left:?}");
}

/// INV-38 (counterexample): a trigger bound to a task (`execution_task`) never runs for a different
/// task. `delete_task` checks only receipts, so a trigger that has not fired yet does not stop the
/// delete; `tasks.id` is a rowid without AUTOINCREMENT, so the next task takes the same id and the
/// trigger now runs for it.
#[test]
fn inv38_a_trigger_never_moves_to_another_task() {
    let store = Store::in_memory().unwrap();
    let task = store.add_task("Pay the rent", "", 1, None).unwrap();
    let trigger = store.add_schedule("watch", "@inbox:rent", "automation", 0, "").unwrap();
    store.set_schedule_workflow(trigger, &serde_json::json!({"execution_task": task, "steps": []}).to_string()).unwrap();
    let deleted = store.delete_task(task);
    let other = store.add_task("Unrelated", "", 1, None).unwrap();
    let bound = crate::intelligence::runner::trigger_task(&store.get_schedule(trigger).unwrap());
    assert!(deleted.is_err() || bound != Some(other), "delete {deleted:?}, then task #{other} took the id and the trigger is bound to it");
}

/// INV-39: trigger receipts deduplicate. Over every sequence of up to 4 admissions drawn from
/// 2 triggers x 2 event keys (341 sequences), an admission creates an execution exactly when its
/// (trigger, event) pair is new, and receipts, executions and conversations count the distinct pairs.
#[test]
fn inv39_trigger_receipts_deduplicate() {
    let pairs: Vec<(usize, &str)> = vec![(0, "e1"), (0, "e2"), (1, "e1"), (1, "e2")];
    let mut seqs: Vec<Vec<usize>> = vec![vec![]];
    let mut frontier: Vec<Vec<usize>> = vec![vec![]];
    for _ in 0..4 {
        let mut next = vec![];
        for s in &frontier {
            for p in 0..pairs.len() {
                let mut t = s.clone();
                t.push(p);
                next.push(t);
            }
        }
        seqs.extend(next.iter().cloned());
        frontier = next;
    }
    let workflow = crate::workflow::Workflow { steps: vec![] };
    for seq in &seqs {
        let store = Store::in_memory().unwrap();
        let task = store.add_task("T", "", 1, None).unwrap();
        let triggers = [store.add_schedule("a", "@inbox", "automation", 0, "").unwrap(), store.add_schedule("b", "@inbox", "automation", 0, "").unwrap()];
        let mut seen = std::collections::HashSet::new();
        for &p in seq {
            let (t, event) = pairs[p];
            let admitted = store.admit_trigger_event(triggers[t], event, "cursor", "1", task, &workflow, serde_json::json!({}), &[]).unwrap();
            assert_eq!(admitted.is_some(), seen.insert(p), "{seq:?}");
        }
        let distinct = seen.len() as i64;
        assert_eq!(count(&store, "SELECT COUNT(*) FROM trigger_receipts"), distinct, "{seq:?}");
        assert_eq!(count(&store, "SELECT COUNT(*) FROM executions"), distinct, "{seq:?}");
        assert_eq!(count(&store, "SELECT COUNT(*) FROM sessions WHERE origin='automation'"), distinct, "{seq:?}");
        assert_eq!(count(&store, "SELECT COUNT(*) FROM kv WHERE k LIKE 'tainted:%'"), distinct, "every admitted run starts tainted: {seq:?}");
    }
}

fn chain_report(store: &Store) -> Result<(), String> {
    let rows: Vec<(i64, Option<i64>, Option<i64>)> = store.db().prepare("SELECT id, superseded_by, invalid_at FROM memories").unwrap().query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?))).unwrap().collect::<rusqlite::Result<_>>().unwrap();
    let ids: std::collections::HashSet<i64> = rows.iter().map(|r| r.0).collect();
    for (id, by, invalid) in &rows {
        if by.is_some() && invalid.is_none() {
            return Err(format!("#{id} is current but superseded by {by:?}"));
        }
        if let Some(b) = by {
            if !ids.contains(b) {
                return Err(format!("#{id} is superseded by #{b}, which does not exist"));
            }
        }
    }
    // Components joined by superseded_by: at most one current row in each.
    let mut parent: std::collections::HashMap<i64, i64> = ids.iter().map(|i| (*i, *i)).collect();
    fn find(p: &mut std::collections::HashMap<i64, i64>, x: i64) -> i64 {
        let up = p[&x];
        if up == x {
            x
        } else {
            let r = find(p, up);
            p.insert(x, r);
            r
        }
    }
    for (id, by, _) in &rows {
        if let Some(b) = by {
            if ids.contains(b) {
                let (a, c) = (find(&mut parent, *id), find(&mut parent, *b));
                parent.insert(a, c);
            }
        }
    }
    let mut current: std::collections::HashMap<i64, usize> = Default::default();
    for (id, _, invalid) in &rows {
        if invalid.is_none() {
            *current.entry(find(&mut parent, *id)).or_default() += 1;
        }
    }
    if let Some((root, n)) = current.iter().find(|(_, n)| **n > 1) {
        return Err(format!("chain of #{root} has {n} current rows"));
    }
    Ok(())
}

const WORDS: [&str; 6] = ["The user lives in Lisbon", "The user lives in Porto", "The user is vegetarian", "The user lives in Lisbon!", "The user likes tea", "The user likes green tea"];
const SOURCES: [&str; 8] = ["user", "onboarding", "agent", "auto", "about", "outside", "google_email:a@x.test", "mail_local"];

/// INV-51: memory chains stay well formed under the save paths: at most one current row per chain
/// (rows joined by `superseded_by`), no current row with a successor, and every successor exists.
/// Property loop (seed 51): 150 sequences of 8 operations over saves from 8 sources, confirms and
/// retires. `delete_memory` is left out here; INV-53 covers it.
#[tokio::test]
async fn inv51_memory_chains_have_one_current_row() {
    let mut rng = Rng::new(51);
    for case in 0..150 {
        let store = Store::in_memory().unwrap();
        let m = crate::memory::Memory::new(store.clone(), None);
        let mut log = vec![];
        for _ in 0..8 {
            let ids: Vec<i64> = store.db().prepare("SELECT id FROM memories WHERE invalid_at IS NULL").unwrap().query_map([], |r| r.get(0)).unwrap().collect::<rusqlite::Result<_>>().unwrap();
            match rng.below(10) {
                0 if !ids.is_empty() => {
                    let id = *rng.pick(&ids);
                    store.confirm_memory(id).unwrap();
                    log.push(format!("confirm #{id}"));
                }
                1 if !ids.is_empty() => {
                    let id = *rng.pick(&ids);
                    store.retire_memory(id).unwrap();
                    log.push(format!("retire #{id}"));
                }
                _ => {
                    let (w, s) = (*rng.pick(&WORDS), *rng.pick(&SOURCES));
                    let replaces = if rng.below(4) == 0 && !ids.is_empty() { Some(*rng.pick(&ids)) } else { None };
                    m.save_detailed(w, "fact", "", 0.5, s, replaces).await.unwrap();
                    log.push(format!("save {w:?} from {s} replacing {replaces:?}"));
                }
            }
            if let Err(e) = chain_report(&store) {
                panic!("case {case}: {e}\n{}", log.join("\n"));
            }
        }
    }
}

/// INV-52: a save from a source that does not vouch never confirms an existing row, and a save
/// from an untrusted source (outside, mail, `auto`) never changes a confirmed row's text. Property
/// loop (seed 52): 150 sequences of 8 saves; after each save from a source other than
/// `user`/`onboarding`, every row confirmed now was confirmed before (with the same text unless
/// the source is `agent`/`about`), or is that trusted source's own new row.
#[tokio::test]
async fn inv52_outside_sources_never_confirm_by_themselves() {
    let mut rng = Rng::new(52);
    let confirmed = |store: &Store| -> std::collections::HashMap<i64, String> {
        store.db().prepare("SELECT id, content FROM memories WHERE confirmed=1 AND invalid_at IS NULL").unwrap().query_map([], |r| Ok((r.get(0)?, r.get(1)?))).unwrap().collect::<rusqlite::Result<_>>().unwrap()
    };
    for case in 0..150 {
        let store = Store::in_memory().unwrap();
        let m = crate::memory::Memory::new(store.clone(), None);
        let mut log = vec![];
        for _ in 0..8 {
            let (w, s) = (*rng.pick(&WORDS), *rng.pick(&SOURCES));
            let before = confirmed(&store);
            let saved = m.save_detailed(w, "fact", "", 0.5, s, None).await.unwrap();
            log.push(format!("save {w:?} from {s}: {:?}", saved.outcome));
            if matches!(s, "user" | "onboarding") {
                continue;
            }
            let trusted = matches!(s, "agent" | "about");
            for (id, text) in confirmed(&store) {
                let ok = match before.get(&id) {
                    Some(was) => *was == text || trusted,
                    None => trusted && saved.outcome.id() == id,
                };
                assert!(ok, "case {case}: #{id} {text:?} became confirmed or changed\n{}", log.join("\n"));
            }
        }
    }
}

/// INV-53 (counterexample): a forgotten memory leaves nothing that resurfaces. `delete_memory`
/// removes one row; the versions it superseded keep pointing at its id, and `memories.id` is a
/// rowid without AUTOINCREMENT, so the next memory saved takes the id and `memory_history` (served
/// at `/memories/{id}/history`) shows the forgotten fact's earlier versions as its own.
#[test]
fn inv53_a_forgotten_memorys_history_never_resurfaces() {
    let store = Store::in_memory().unwrap();
    let old = store.insert_memory("fact", "The user's therapist is Dr. Lee", "", 0.5, "user", None, true, "hash-v1").unwrap();
    let new = store.insert_memory("fact", "The user's therapist is Dr. Kim", "", 0.5, "user", None, true, "hash-v1").unwrap();
    store.supersede_memory(old, new).unwrap();
    assert!(store.delete_memory(new).unwrap());
    let unrelated = store.insert_memory("fact", "The user likes tea", "", 0.5, "user", None, true, "hash-v1").unwrap();
    let history = store.memory_history(unrelated).unwrap();
    assert!(history.is_empty(), "#{unrelated} (reused id {new}: {}) shows {history:?}", unrelated == new);
}

/// A waiting correction retires the fact it corrects once the user confirms it, also after a rewording, and
/// a later memory that takes a forgotten one's id is never retired in its place.
#[test]
fn a_confirmed_correction_replaces_the_old_fact() {
    let store = Store::in_memory().unwrap();
    let add = |text: &str, confirmed: bool| store.insert_memory("fact", text, "", 0.5, if confirmed { "user" } else { "email" }, None, confirmed, "hash-v1").unwrap();
    let texts = || store.list_memories_filtered(None, Some(true), None).unwrap().into_iter().map(|m| m.content).collect::<Vec<_>>();
    let lisbon = add("Lives in Lisbon", true);
    let porto = add("Lives in Porto", false);
    store.set_correction(porto, lisbon).unwrap();
    assert_eq!(store.correction_of(porto).unwrap().unwrap().content, "Lives in Lisbon");
    assert_eq!(texts(), ["Lives in Lisbon"], "nothing is retired while it waits");
    let reworded = store.replace_memory(porto, "fact", "Lives in Porto now", "", 0.5, "email", None, false, "hash-v1").unwrap();
    assert!(store.correction_of(reworded).unwrap().is_some(), "the link goes with the new wording");
    assert!(store.confirm_memory(reworded).unwrap());
    assert_eq!(texts(), ["Lives in Porto now"]);
    assert_eq!(store.with_conn(|c| Ok(c.query_row("SELECT COUNT(*) FROM kv WHERE k GLOB 'corrects:*'", [], |r| r.get::<_, i64>(0))?)).unwrap(), 0);

    let tea = add("Likes tea", true);
    let coffee = add("Likes coffee", false);
    store.set_correction(coffee, tea).unwrap();
    store.with_conn(|c| Ok(c.execute("UPDATE memories SET created_at=created_at-5 WHERE id=?", [tea])?)).unwrap();
    assert!(store.correction_of(coffee).unwrap().is_none(), "another memory under that id is not the one meant");
    store.confirm_memory(coffee).unwrap();
    assert!(texts().contains(&"Likes tea".to_string()));
}

/// A row put into the activity log without a hash is a break, unless it comes before the first hashed one.
#[test]
fn an_unhashed_row_after_hashed_ones_breaks_the_log() {
    let store = Store::in_memory().unwrap();
    let plain = || store.with_conn(|c| Ok(c.execute("INSERT INTO audit(ts, session_id, tool, args, decision, result) VALUES (1,'s','t','a','allow','r')", [])?)).unwrap();
    plain();
    store.audit("s", "read_file", "{}", "allow", "ok");
    assert_eq!(store.audit_chain().unwrap().broken_at, None);
    plain();
    assert_eq!(store.audit_chain().unwrap().broken_at, Some(3));
}

/// Of two requests that both read a card as open, one starts it.
#[test]
fn a_card_is_claimed_once() {
    let store = Store::in_memory().unwrap();
    let card = crate::store::NewCard { title: "t".into(), why: "w".into(), prompt: "p".into(), kind: "bot_offer".into(), class: "run".into(), evidence: serde_json::json!([]), params: serde_json::json!({}), expires_at: None };
    let id = store.add_card(&card).unwrap();
    assert!(store.claim_card(id, "first").unwrap());
    assert!(!store.claim_card(id, "second").unwrap());
    assert_eq!(store.get_card(id).unwrap().session_id.as_deref(), Some("first"));
}

#[test]
fn a_request_that_still_waits_is_asked_once_however_many_others_wait() {
    let s = Store::in_memory().unwrap();
    let ask = |n: usize| s.park_approval("s", "task_add", &format!("{{\"n\":{n}}}"), "a task", "", "state", false, "a job").unwrap();
    let first = ask(0);
    (1..=60).for_each(|n| { ask(n); });
    assert_eq!(ask(0), first);
}

#[test]
fn a_deleted_tasks_number_is_not_given_to_another_task() {
    let s = Store::in_memory().unwrap();
    let old = s.add_task("Plan the trip", "", 2, None).unwrap();
    s.delete_task(old).unwrap().unwrap();
    let new = s.add_task("Call the bank", "", 2, None).unwrap();
    assert_ne!(old, new);
    let plan = |task| s.create_execution(task, None, crate::workflow::Workflow { steps: vec![] }, serde_json::json!({}), vec![]);
    assert!(plan(old).unwrap_err().to_string().contains("deleted"), "a plan that was on its way finds its task gone");
    assert!(s.executions(None, None).unwrap().is_empty());
    assert_eq!(plan(new).unwrap().task_id, new);
}

/// Changing a task keeps its priority in range, and an empty due date takes the date away.
#[test]
fn a_due_date_can_be_taken_away() {
    let store = Store::in_memory().unwrap();
    let id = store.add_task("t", "", 2, Some("2027-01-02")).unwrap();
    let due = || store.list_tasks(None).unwrap()[0].due.clone();
    store.update_task(id, None, None, None, None, None).unwrap();
    assert_eq!(due().as_deref(), Some("2027-01-02"));
    store.update_task(id, None, None, None, None, Some("")).unwrap();
    assert_eq!(due(), None);
    assert_eq!(store.list_tasks(None).unwrap()[0].done_at, None);
    store.update_task(id, None, None, Some("done"), None, None).unwrap();
    assert!(store.list_tasks(None).unwrap()[0].done_at.is_some());
    store.update_task(id, Some("Renamed"), None, None, None, None).unwrap();
    assert!(store.list_tasks(None).unwrap()[0].done_at.is_some());
    store.update_task(id, None, None, Some("open"), None, None).unwrap();
    assert_eq!(store.list_tasks(None).unwrap()[0].done_at, None, "an open task is not done");
}

use super::*;
use crate::journal::{Guarded, Intent, Kind};
use crate::memory::Memory;
use crate::tools::{ToolCtx, ToolRegistry};
use std::path::PathBuf;
use std::sync::Arc;
use std::time::Duration;

struct Bench {
    _dir: tempfile::TempDir,
    ctx: ToolCtx,
}

fn bench() -> Bench {
    let dir = tempfile::tempdir().unwrap();
    let ws = dir.path().join("ws");
    std::fs::create_dir_all(&ws).unwrap();
    let cfg = Config { home: dir.path().join("home"), ..Default::default() };
    cfg.ensure_home().unwrap();
    let store = Store::in_memory().unwrap();
    let session = store.create_session("Tidy the budget", "user").unwrap();
    let ctx = ToolCtx { workspace: dunce::canonicalize(ws).unwrap(), memory: Memory::new(store.clone(), None), store, session_id: session, cfg: Arc::new(cfg), tainted: Default::default(), seen_urls: Default::default(), from_phone: false, own_grants: None };
    Bench { _dir: dir, ctx }
}

impl Bench {
    /// One call as the agent makes it: through the journal.
    async fn call(&self, tool: &str, args: Value) -> Result<String> {
        self.call_in("turn:1", tool, args).await
    }

    async fn call_in(&self, run: &str, tool: &str, args: Value) -> Result<String> {
        let c = &self.ctx;
        let tools = ToolRegistry::builtin();
        let t = tools.get(tool).unwrap();
        let intent = Intent {
            kind: Kind::Tool,
            name: tool.into(),
            args: args.to_string(),
            args_hash: crate::journal::args_hash(&args),
            summary: t.summary(&args),
            risk: "write".into(),
            tainted: false,
            session_id: c.session_id.clone(),
            run_id: run.into(),
            origin: "user".into(),
            workspace: c.workspace.clone(),
            label: None,
        };
        match crate::journal::guarded(&c.store, &c.cfg.home, intent, Duration::from_secs(60), crate::capability_gate::harness_call(t.as_ref(), &args, c)).await {
            Guarded::Ran(r) => r,
            Guarded::NotRun(why) => panic!("{why}"),
        }
    }

    /// A finished call of a tool that is not run here.
    fn journalled(&self, tool: &str, summary: &str) {
        let (s, t, m) = (self.ctx.session_id.clone(), tool.to_string(), summary.to_string());
        self.ctx.store.with_conn(|c| Ok(c.execute("INSERT INTO effects(started_at, finished_at, proc, session_id, run_id, workspace, kind, name, args_hash, summary, risk, state) VALUES (1,1,'p',?,'turn:1','/',\'tool\',?,'h',?,'send','done')", rusqlite::params![s, t, m])?)).unwrap();
    }

    fn all(&self) -> Vec<Change> {
        list(&self.ctx.cfg, &self.ctx.store, &Ask { limit: 100, ..Default::default() }).unwrap().changes
    }

    fn undo(&self, id: i64) -> Taken {
        undo(&self.ctx.cfg, &self.ctx.store, &[id]).unwrap().remove(0)
    }

    fn file(&self, name: &str) -> PathBuf {
        self.ctx.workspace.join(name)
    }

    fn read(&self, name: &str) -> String {
        std::fs::read_to_string(self.file(name)).unwrap()
    }
}

#[tokio::test]
async fn a_file_change_is_listed_previewed_and_taken_back() {
    let b = bench();
    std::fs::write(b.file("budget.md"), "rent 900\n").unwrap();
    b.call("edit_file", json!({"path": "budget.md", "old_string": "900", "new_string": "950"})).await.unwrap();
    let c = b.all().remove(0);
    assert_eq!((c.title.as_str(), c.kind, c.job.as_str()), ("Changed budget.md", "file", "Tidy the budget"));
    assert_eq!(c.state, State::Available);
    let p = preview(&b.ctx.cfg, &b.ctx.store, c.row.id).unwrap().unwrap();
    assert!(p.files[0].lines.contains(&"-rent 950".to_string()) && p.files[0].lines.contains(&"+rent 900".to_string()), "{p:?}");
    assert_eq!(b.read("budget.md"), "rent 950\n", "a preview writes nothing");
    assert!(b.undo(c.row.id).undone);
    assert_eq!(b.read("budget.md"), "rent 900\n");
    assert!(matches!(b.all()[0].state, State::Undone(Some(_))));
    let again = b.undo(c.row.id);
    assert!(!again.undone && again.why.unwrap().contains("already"));
    let row = &b.ctx.store.audit_log(5).unwrap()[0];
    assert_eq!((row.tool.as_str(), row.decision.as_str(), row.result.as_str()), ("undo_change", "user", "taken back"));
}

#[tokio::test]
async fn a_file_the_owner_changed_since_is_never_overwritten() {
    let b = bench();
    b.call("write_file", json!({"path": "a.md", "content": "Heron's"})).await.unwrap();
    b.call("write_file", json!({"path": "b.md", "content": "Heron's"})).await.unwrap();
    std::fs::write(b.file("a.md"), "mine").unwrap();
    std::fs::rename(b.file("b.md"), b.file("moved.md")).unwrap();
    for c in b.all() {
        assert!(matches!(c.state, State::Blocked(_)), "{c:?}");
        assert!(preview(&b.ctx.cfg, &b.ctx.store, c.row.id).unwrap().is_none());
        assert!(!b.undo(c.row.id).undone);
    }
    assert_eq!(b.read("a.md"), "mine");
    assert_eq!(b.read("moved.md"), "Heron's");
    assert!(!b.file("b.md").exists());
}

#[tokio::test]
async fn the_newer_change_to_a_file_goes_first_and_a_whole_job_goes_at_once() {
    let b = bench();
    std::fs::write(b.file("a.md"), "one").unwrap();
    b.call("write_file", json!({"path": "a.md", "content": "two"})).await.unwrap();
    b.call("write_file", json!({"path": "a.md", "content": "three"})).await.unwrap();
    b.call("write_file", json!({"path": "new.md", "content": "x"})).await.unwrap();
    let ids: Vec<i64> = b.all().iter().rev().map(|c| c.row.id).collect();
    let blocked = b.undo(ids[0]);
    assert!(blocked.why.unwrap().contains("newer change first"));
    assert_eq!(b.read("a.md"), "three");
    // Asked for oldest first, done newest first.
    let taken = undo(&b.ctx.cfg, &b.ctx.store, &ids).unwrap();
    assert!(taken.iter().all(|t| t.undone), "{taken:?}");
    assert_eq!(b.read("a.md"), "one");
    assert!(!b.file("new.md").exists(), "Heron made it, so taking that back removes it");
}

#[tokio::test]
async fn one_blocked_change_does_not_stop_the_others() {
    let b = bench();
    b.call("write_file", json!({"path": "a.md", "content": "Heron's a"})).await.unwrap();
    b.call("write_file", json!({"path": "b.md", "content": "Heron's b"})).await.unwrap();
    std::fs::write(b.file("b.md"), "mine").unwrap();
    let ids: Vec<i64> = b.all().iter().map(|c| c.row.id).collect();
    let taken = undo(&b.ctx.cfg, &b.ctx.store, &ids).unwrap();
    assert_eq!(taken.iter().map(|t| t.undone).collect::<Vec<_>>(), [false, true]);
    assert!(!b.file("a.md").exists());
    assert_eq!(b.read("b.md"), "mine");
}

#[tokio::test]
async fn an_undo_made_elsewhere_shows_here() {
    let b = bench();
    b.call("write_file", json!({"path": "a.md", "content": "x"})).await.unwrap();
    fs::undo_last(&b.ctx).unwrap().unwrap();
    assert_eq!(b.all()[0].state, State::Undone(None));
}

#[tokio::test]
async fn a_job_still_going_is_left_alone() {
    let b = bench();
    b.call_in("turn:live", "write_file", json!({"path": "a.md", "content": "x"})).await.unwrap();
    let id = b.all()[0].row.id;
    let going = crate::run_undo::hold(&b.ctx.store, "turn:live").unwrap();
    assert!(b.undo(id).why.unwrap().contains("still working"));
    drop(going);
    assert!(b.undo(id).undone);
}

#[tokio::test]
async fn tasks_added_changed_finished_and_deleted_are_taken_back() {
    let b = bench();
    let s = &b.ctx.store;
    b.call("task_add", json!({"title": "Pay rent", "due": "2026-12-31"})).await.unwrap();
    let id = s.list_tasks(None).unwrap()[0].id;
    b.call("task_update", json!({"id": id, "status": "done"})).await.unwrap();
    b.call("task_update", json!({"id": id, "status": "deleted"})).await.unwrap();
    let list = b.all();
    assert_eq!(list.iter().map(|c| c.title.as_str()).collect::<Vec<_>>(), ["Deleted the task “Pay rent”", "Finished the task “Pay rent”", "Added the task “Pay rent”"]);
    assert!(b.undo(list[0].row.id).undone);
    assert_eq!(s.list_tasks(None).unwrap()[0].status, "done");
    assert!(b.undo(list[1].row.id).undone);
    let t = s.list_tasks(None).unwrap().remove(0);
    assert_eq!((t.id, t.status.as_str(), t.due.as_deref()), (id, "open", Some("2026-12-31")));
    // The owner edits it: Heron's addition is no longer Heron's to remove.
    s.update_task(id, Some("Pay the rent"), None, None, None, None).unwrap();
    assert!(!b.undo(list[2].row.id).undone);
    assert_eq!(s.list_tasks(None).unwrap().len(), 1);
}

#[tokio::test]
async fn the_number_of_a_task_that_was_taken_back_is_not_given_again() {
    let b = bench();
    let s = &b.ctx.store;
    b.call("task_add", json!({"title": "Pay rent"})).await.unwrap();
    let id = s.list_tasks(None).unwrap()[0].id;
    assert!(b.undo(b.all()[0].row.id).undone);
    assert!(s.add_task("Another", "", 2, None).unwrap() > id);
}

#[tokio::test]
async fn a_deleted_task_whose_number_was_reused_comes_back_beside_the_new_one() {
    let b = bench();
    let s = &b.ctx.store;
    let id = s.add_task("Old", "", 2, None).unwrap();
    b.call("task_update", json!({"id": id, "status": "deleted"})).await.unwrap();
    // Older versions gave the number of a deleted task to the next one, so a database can hold that.
    let new = s.add_task("The owner's new one", "", 2, None).unwrap();
    s.with_conn(|c| Ok(c.execute("UPDATE tasks SET id=? WHERE id=?", [id, new])?)).unwrap();
    assert!(b.undo(b.all()[0].row.id).undone);
    let mut titles: Vec<String> = s.list_tasks(None).unwrap().into_iter().map(|t| t.title).collect();
    titles.sort();
    assert_eq!(titles, ["Old", "The owner's new one"]);
}

#[tokio::test]
async fn a_task_heron_already_works_on_stays() {
    let b = bench();
    b.call("task_add", json!({"title": "Plan the trip"})).await.unwrap();
    let id = b.ctx.store.list_tasks(None).unwrap()[0].id;
    b.ctx.store.with_conn(|c| Ok(c.execute_batch("PRAGMA foreign_keys=OFF; PRAGMA ignore_check_constraints=ON;")?)).unwrap();
    let cols: Vec<(String, String, i64, Option<String>)> = b.ctx.store.with_conn(|c| Ok(c.prepare("SELECT name, type, \"notnull\", dflt_value FROM pragma_table_info('executions')")?.query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)))?.collect::<rusqlite::Result<_>>()?)).unwrap();
    let needed: Vec<&(String, String, i64, Option<String>)> = cols.iter().filter(|c| c.0 == "task_id" || c.0 == "id" || (c.2 != 0 && c.3.is_none())).collect();
    let names = needed.iter().map(|c| c.0.as_str()).collect::<Vec<_>>().join(",");
    let values = needed.iter().map(|c| if c.0 == "task_id" { id.to_string() } else if c.1.starts_with("INT") { "1".into() } else { "'x'".into() }).collect::<Vec<_>>().join(",");
    b.ctx.store.with_conn(|c| Ok(c.execute(&format!("INSERT INTO executions({names}) VALUES ({values})"), [])?)).unwrap();
    assert!(b.undo(b.all()[0].row.id).why.unwrap().contains("already started"));
}

#[tokio::test]
async fn reminders_come_and_go_and_a_restored_one_does_not_run_late() {
    let b = bench();
    let s = &b.ctx.store;
    b.call("schedule_add", json!({"when": "every day at 9:00", "prompt": "Check the weather for me", "name": "Weather"})).await.unwrap();
    let added = b.all().remove(0);
    assert_eq!((added.title.as_str(), added.state.clone()), ("Set up the reminder “Weather”", State::Available));
    let id = s.list_schedules().unwrap()[0].id;
    // Having run is not an edit; a repeating reminder can still be taken back.
    s.record_schedule_run(id, "sunny", 10).unwrap();
    assert_eq!(b.all()[0].state, State::Available);
    s.set_schedule_allow(id, "write_file").unwrap();
    assert!(matches!(b.all()[0].state, State::Blocked(_)), "the owner changed its permissions");

    b.call("schedule_remove", json!({"id": id})).await.unwrap();
    let past = crate::util::now_ts() - 60;
    let once = s.add_schedule("Call mum", "", "Remind me to call mum", past, "").unwrap();
    b.call("schedule_remove", json!({"id": once})).await.unwrap();
    let list = b.all();
    assert!(b.undo(list[0].row.id).undone && b.undo(list[1].row.id).undone);
    let weather = s.list_schedules().unwrap().into_iter().find(|x| x.name == "Weather").unwrap();
    assert_eq!((weather.allow.as_str(), weather.enabled), ("write_file", true));
    assert!(weather.next_run.unwrap() > crate::util::now_ts());
    let mum = s.list_schedules().unwrap().into_iter().find(|x| x.name == "Call mum").unwrap();
    assert!(!mum.enabled);
    assert!(s.due_schedules(crate::util::now_ts()).unwrap().is_empty(), "nothing runs just because it came back");
}

#[tokio::test]
async fn a_memory_is_taken_back_and_the_one_it_replaced_returns() {
    let b = bench();
    let s = &b.ctx.store;
    let old = s.insert_memory("fact", "The office is in Cebu", "", 0.6, "user", None, true, "hash-v1").unwrap();
    b.call("remember", json!({"content": "The company moved its office to Manila in March", "replaces": old})).await.unwrap();
    assert!(s.get_memory(old).unwrap().is_none());
    let c = b.all().remove(0);
    assert!(c.title.starts_with("Remembered “The company moved"), "{}", c.title);
    let stored = s.kv_get(&key(c.row.id)).unwrap();
    assert!(!stored.contains("Manila"), "the note keeps a hash, not the text: {stored}");
    assert!(b.undo(c.row.id).undone);
    assert_eq!(s.get_memory(old).unwrap().unwrap().content, "The office is in Cebu");
    assert_eq!(s.list_memories(None, 10).unwrap().len(), 1);
}

#[tokio::test]
async fn a_memory_confirmed_or_forgotten_since_is_left_alone() {
    let b = bench();
    let s = &b.ctx.store;
    b.ctx.tainted.store(true, std::sync::atomic::Ordering::SeqCst);
    b.call("remember", json!({"content": "The invoice number is 4471"})).await.unwrap();
    let c = b.all().remove(0);
    let id = s.list_memories(None, 10).unwrap()[0].id;
    s.confirm_memory(id).unwrap();
    assert!(!b.undo(c.row.id).undone);
    assert!(s.get_memory(id).unwrap().is_some());
    b.call("forget", json!({"id": id})).await.unwrap();
    let list = b.all();
    assert_eq!(list[0].title, "Forgot a memory");
    assert!(matches!(&list[0].state, State::Never(why) if why.contains("no copy")));
    assert_eq!(list[1].title, "Remembered something", "a forgotten memory is not quoted");
}

#[tokio::test]
async fn repeating_a_known_fact_is_not_a_change() {
    let b = bench();
    b.call("task_update", json!({"id": 99, "status": "done"})).await.unwrap();
    b.call("schedule_remove", json!({"id": 99})).await.unwrap();
    assert!(b.call("write_file", json!({"path": "", "content": "x"})).await.is_err());
    assert!(b.all().is_empty(), "{:?}", b.all());
}

// Heron does not write skills on Windows.
#[cfg(unix)]
#[tokio::test]
async fn skills_are_taken_back() {
    let b = bench();
    let cfg = &b.ctx.cfg;
    let skill = |body: &str| json!({"name": "weekly-report", "description": "Write it", "instructions": body});
    b.call("save_skill", skill("Collect the numbers, then write one page.")).await.unwrap();
    b.call("save_skill", skill("Collect the numbers, then write two pages.")).await.unwrap();
    let list = b.all();
    assert_eq!(list[0].title, "Changed the skill “weekly-report”");
    assert!(list[0].path.is_none());
    let undos = || crate::self_evolution::persist::scorecard(&b.ctx.store, "weekly-report").unwrap().undo_count;
    assert_eq!(undos(), 0);
    assert!(b.undo(list[0].row.id).undone);
    assert_eq!(undos(), 1);
    assert!(!b.undo(list[0].row.id).undone);
    assert_eq!(undos(), 1);
    assert!(crate::skills::find(&cfg.skills_dir(), "weekly-report").unwrap().body.contains("one page"));
    assert!(b.undo(list[1].row.id).undone);
    assert_eq!(undos(), 2);
    assert!(crate::skills::find(&cfg.skills_dir(), "weekly-report").is_none());
}

#[tokio::test]
async fn character_and_meeting_notes_are_taken_back() {
    let mut b = bench();
    Arc::make_mut(&mut b.ctx.cfg).agent.name = "Finch".into();
    let (cfg, s) = (&b.ctx.cfg, &b.ctx.store);
    let was = crate::persona::load(cfg);
    b.call("update_persona", json!({"persona": "You are Heron, a calm helper who answers in one sentence and likes ferries.", "what_changed": "shorter"})).await.unwrap();
    assert_ne!(crate::persona::load(cfg), was);
    let change = b.all().remove(0);
    assert_eq!(change.title, "Changed Finch's character or tone");
    assert!(preview(cfg, s, change.row.id).unwrap().unwrap().text.starts_with("Finch's character"));
    assert!(b.undo(change.row.id).undone);
    assert_eq!(crate::persona::load(cfg), was);

    let m = crate::meeting::save(s, "Kickoff", "Ana: hello").unwrap();
    b.call("save_meeting_notes", json!({"id": m.id, "notes": "Ana says hello"})).await.unwrap();
    let c = b.all().remove(0);
    assert!(b.undo(c.row.id).undone);
    let now = crate::meeting::get(s, &m.id).unwrap().unwrap();
    assert_eq!((now.notes.as_str(), now.transcript.as_str()), ("", "Ana: hello"));
}

#[tokio::test]
async fn what_cannot_be_taken_back_says_why() {
    let b = bench();
    b.journalled("mcp__gmail__send_email", "to ana@example.com");
    b.journalled("shell", "rm -r build");
    b.journalled("browser_click", "Place order");
    let list = b.all();
    let why = |c: &Change| match &c.state { State::Never(w) => w.clone(), other => panic!("{other:?}") };
    assert!(why(&list[0]).contains("website"));
    assert!(why(&list[1]).contains("no copy"));
    assert_eq!(why(&list[2]), "Already sent. Heron can't unsend it.");
    assert!(!b.undo(list[2].row.id).undone);
    assert!(!b.undo(12345).undone);
}

#[tokio::test]
async fn pages_filters_and_runs() {
    let b = bench();
    for i in 0..5 {
        b.call_in(if i < 2 { "turn:a" } else { "turn:b" }, "write_file", json!({"path": format!("{i}.md"), "content": "x"})).await.unwrap();
        b.journalled("shell", "make");
    }
    let page = |ask: Ask| list(&b.ctx.cfg, &b.ctx.store, &ask).unwrap();
    let first = page(Ask { limit: 4, ..Default::default() });
    assert_eq!(first.changes.len(), 4);
    let rest = page(Ask { limit: 100, before: first.next, ..Default::default() });
    assert_eq!((rest.changes.len(), rest.next), (6, None));
    assert_eq!(page(Ask { limit: 100, undoable: true, ..Default::default() }).changes.len(), 5);
    assert_eq!(page(Ask { limit: 100, run: Some("turn:a".into()), ..Default::default() }).changes.len(), 2);
}

#[tokio::test]
async fn the_undo_note_goes_with_its_journal_row() {
    let b = bench();
    b.call("task_add", json!({"title": "Old"})).await.unwrap();
    b.call("task_add", json!({"title": "New"})).await.unwrap();
    let list = b.all();
    let (new, old) = (list[0].row.id, list[1].row.id);
    b.ctx.store.with_conn(|c| Ok(c.execute("UPDATE effects SET finished_at=1 WHERE id=?", [old])?)).unwrap();
    b.ctx.store.maintain().unwrap();
    assert!(b.ctx.store.kv_get(&key(old)).is_none());
    assert!(b.ctx.store.kv_get(&key(new)).is_some());
    assert_eq!(b.all().len(), 1);
}

#[test]
fn the_model_has_no_undo_tool() {
    assert!(!ToolRegistry::builtin().names().iter().any(|n| n.contains("undo") || n.contains("change")));
}

fn kept(b: &Bench) -> String {
    b.ctx.store.kv_with_prefix("change:").unwrap().into_iter().map(|(_, v)| v).collect()
}

#[tokio::test]
async fn what_the_owner_deletes_leaves_no_text_in_the_undo_notes() {
    let b = bench();
    let s = &b.ctx.store;
    b.call("task_add", json!({"title": "Secret surprise"})).await.unwrap();
    b.call("task_add", json!({"title": "Pay rent"})).await.unwrap();
    let id = s.list_tasks(None).unwrap().into_iter().find(|t| t.title == "Secret surprise").unwrap().id;
    b.call("task_update", json!({"id": id, "priority": 1})).await.unwrap();
    assert!(kept(&b).contains("Secret surprise"));
    s.delete_task(id).unwrap().unwrap();
    assert!(!kept(&b).contains("Secret surprise"));
    let list = b.all();
    assert_eq!(list.iter().map(|c| c.title.as_str()).collect::<Vec<_>>(), ["Added or changed a task", "Added the task “Pay rent”", "Added or changed a task"]);
    assert!(matches!(list[0].state, State::Never(_)));
    assert!(b.undo(list[1].row.id).undone, "another task is not touched");

    b.call("schedule_add", json!({"name": "Quiet plan", "when": "every monday at 8am", "prompt": "Plan"})).await.unwrap();
    assert!(kept(&b).contains("Quiet plan"));
    let job = s.list_schedules().unwrap()[0].id;
    assert!(s.remove_schedule(job).unwrap());
    assert!(!kept(&b).contains("Quiet plan"));
}

#[tokio::test]
async fn deleting_a_conversation_clears_its_undo_notes_but_a_memory_can_still_go_back() {
    let b = bench();
    let s = &b.ctx.store;
    b.call("write_file", json!({"path": "a.md", "content": "one"})).await.unwrap();
    b.call("task_add", json!({"title": "Secret surprise"})).await.unwrap();
    let m = crate::meeting::save(s, "Kickoff", "Ana: hello").unwrap();
    b.call("save_meeting_notes", json!({"id": m.id, "notes": "Ana says hello"})).await.unwrap();
    b.call("remember", json!({"content": "Likes ferries"})).await.unwrap();
    s.delete_session(&b.ctx.session_id).unwrap();
    let text = kept(&b);
    assert!(!text.contains("Secret surprise") && !text.contains("Ana says hello") && !text.contains("a.md"), "{text}");
    let list = b.all();
    assert_eq!(list[0].state, State::Available);
    for c in &list[1..] {
        assert_eq!(c.state, State::Never(NO_COPY.into()), "{}: its copy went with the conversation, it was not undone", c.title);
    }
}

#[test]
fn meeting_notes_edited_in_between_are_kept() {
    let b = bench();
    let s = &b.ctx.store;
    let m = crate::meeting::save(s, "Kickoff", "Ana: hello").unwrap();
    crate::meeting::save_notes(s, &m.id, "the owner's").unwrap();
    assert!(!crate::meeting::put_notes_back(s, &m.id, "Heron's", "").unwrap());
    assert_eq!(crate::meeting::get(s, &m.id).unwrap().unwrap().notes, "the owner's");
    assert!(crate::meeting::put_notes_back(s, &m.id, "the owner's", "").unwrap());
}

#[tokio::test]
async fn a_task_from_outside_content_comes_back_with_its_mark() {
    let b = bench();
    let s = &b.ctx.store;
    let outside = || s.list_tasks(None).unwrap().into_iter().map(|t| t.outside).collect::<Vec<_>>();
    let id = s.add_task_from("Wire the money", "", 2, None, true).unwrap();
    b.call("task_update", json!({"id": id, "status": "deleted"})).await.unwrap();
    assert!(b.undo(b.all()[0].row.id).undone);
    assert_eq!(outside(), [true], "putting it back must not make its words Heron's own");

    // Its number went to another task: the mark follows the task, not the number.
    b.call("task_update", json!({"id": id, "status": "deleted"})).await.unwrap();
    let new = s.add_task("The owner's own", "", 2, None).unwrap();
    s.with_conn(|c| Ok(c.execute("UPDATE tasks SET id=? WHERE id=?", [id, new])?)).unwrap();
    assert!(b.undo(b.all()[0].row.id).undone);
    for t in s.list_tasks(None).unwrap() {
        assert_eq!(t.outside, t.title == "Wire the money", "{}", t.title);
        s.delete_task(t.id).unwrap();
    }

    // Heron added one while reading outside content; taking it back leaves no mark for the next.
    b.ctx.tainted.store(true, std::sync::atomic::Ordering::SeqCst);
    b.call("task_add", json!({"title": "From a page"})).await.unwrap();
    assert_eq!(outside(), [true]);
    assert!(b.undo(b.all()[0].row.id).undone);
    s.add_task("Mine", "", 2, None).unwrap();
    assert_eq!(outside(), [false]);
}

#[tokio::test]
async fn a_deleted_meeting_leaves_no_notes_behind() {
    let b = bench();
    let s = &b.ctx.store;
    let m = crate::meeting::save(s, "Kickoff", "Ana: hello").unwrap();
    b.call("save_meeting_notes", json!({"id": m.id, "notes": "Ana says hello"})).await.unwrap();
    assert!(kept(&b).contains("Ana says hello"));
    crate::meeting::remove(s, &m.id).unwrap();
    assert!(!kept(&b).contains("Ana says hello"));
}

#[tokio::test]
async fn taking_back_a_new_job_leaves_nothing_for_the_next_one_with_its_number() {
    let b = bench();
    let s = &b.ctx.store;
    b.call("schedule_add", json!({"name": "Plan", "when": "every day at 9am", "prompt": "Plan the day"})).await.unwrap();
    let id = s.list_schedules().unwrap()[0].id;
    s.kv_set("hook:deploy:job", &id.to_string()).unwrap();
    assert_eq!(s.hooks().unwrap().len(), 1);
    assert!(b.undo(b.all()[0].row.id).undone);
    assert!(s.list_schedules().unwrap().is_empty());
    assert!(s.hooks().unwrap().is_empty());
}

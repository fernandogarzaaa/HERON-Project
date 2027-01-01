use super::*;
use crate::app::App;
use crate::config::Config;
use crate::llm::{Message, ScriptedLlm};
use crate::store::Store;
use std::sync::Arc;

fn wf(v: Value) -> Workflow {
    Workflow::parse(&v).unwrap()
}

/// web_fetch and list_dir go ahead, write_file asks, shell is refused.
struct Fixed;

impl Checks for Fixed {
    fn tool(&self, name: &str, args: &Value) -> ToolCheck {
        let decision = match name {
            "web_fetch" | "list_dir" => Decision::Allowed,
            "write_file" => Decision::Asks,
            _ => Decision::Refused,
        };
        ToolCheck { decision, summary: args.to_string(), effect: "x".into(), reason: None }
    }
    fn agent_ran(&self) {}
    fn model_held(&self) -> Option<String> {
        None
    }
}

fn dry(v: Value) -> DryRun {
    walk(&wf(v), &Fixed, chrono::Local::now(), false).unwrap()
}

fn ids(r: &DryRun) -> Vec<&str> {
    r.steps.iter().map(|s| s.id.as_str()).collect()
}

fn step<'a>(r: &'a DryRun, id: &str) -> &'a DryStep {
    r.steps.iter().find(|s| s.id == id).unwrap_or_else(|| panic!("{id} is not listed: {r:?}"))
}

#[test]
fn the_run_ends_at_the_first_wait_and_the_rest_is_listed_as_not_reached() {
    let r = dry(json!([
        {"id": "page", "do": "tool", "tool": "web_fetch", "args": {"url": "https://example.com"}},
        {"id": "save", "do": "tool", "tool": "write_file", "args": {"path": "a.md", "content": "{{ steps.page.out }}"}},
        {"id": "run", "do": "tool", "tool": "shell", "args": {"command": "ls"}},
        {"id": "tell", "do": "notify", "text": "Done"},
    ]));
    assert_eq!(ids(&r), ["page", "save", "run", "tell"]);
    assert_eq!(r.steps.iter().map(|s| s.reached).collect::<Vec<_>>(), [true, true, false, false]);
    assert_eq!((r.ends_at.as_deref(), r.would_ask, r.would_refuse), (Some("save"), 1, 1));
    assert!(step(&r, "save").input.as_deref().unwrap().contains("«output of step page»"));
}

#[test]
fn an_undecided_condition_lists_both_branches_and_what_the_rest_depends_on() {
    let r = dry(json!([
        {"id": "page", "do": "tool", "tool": "web_fetch", "args": {"url": "https://example.com"}},
        {"id": "check", "do": "if", "condition": "{{ steps.page.out }} contains \"sold out\"",
         "then": [{"id": "wait", "do": "stop"}], "else": [{"id": "found", "do": "notify", "text": "Go"}]},
        {"id": "after", "do": "notify", "text": "Bye"},
    ]));
    assert_eq!(ids(&r), ["page", "check", "wait", "found", "after"]);
    assert_eq!(step(&r, "wait").only_if.as_deref(), Some("\"check\" is yes"));
    assert_eq!(step(&r, "found").only_if.as_deref(), Some("\"check\" is no"), "a stop in the other branch says nothing about this one");
    assert_eq!(step(&r, "after").only_if.as_deref(), Some("the run did not end at \"wait\""));
    assert_eq!(r.ends_at, None);
}

#[test]
fn a_run_that_ends_in_both_branches_ends() {
    let page = json!({"id": "page", "do": "tool", "tool": "web_fetch", "args": {"url": "https://example.com"}});
    let after = json!({"id": "after", "do": "notify", "text": "Bye"});
    let stop = |id: &str| json!([{"id": id, "do": "stop"}]);
    let save = json!([{"id": "save", "do": "tool", "tool": "write_file", "args": {"path": "a"}}]);
    let check = |then: Value, otherwise: Value| json!({"id": "check", "do": "if", "condition": "{{ steps.page.out }}", "then": then, "else": otherwise});

    let r = dry(json!([page, check(stop("a"), stop("b")), after]));
    assert_eq!((ids(&r), r.ends_at.as_deref()), (vec!["page", "check", "a", "b"], Some("check")));
    let r = dry(json!([page, check(save, stop("b")), after]));
    assert!(!step(&r, "after").reached, "{r:?}");
    assert_eq!(r.ends_at.as_deref(), Some("check"));
}

#[test]
fn a_known_condition_follows_its_answer() {
    let r = dry(json!([
        {"id": "n", "do": "set", "value": 12},
        {"id": "big", "do": "if", "condition": "{{ steps.n.out }} > 10", "then": [{"id": "yes", "do": "notify", "text": "big"}], "else": [{"id": "no", "do": "notify", "text": "small"}]},
        {"id": "end", "do": "stop"},
        {"id": "never", "do": "notify", "text": "x"},
    ]));
    assert_eq!(ids(&r), ["n", "big", "yes", "end"]);
    assert_eq!((step(&r, "yes").only_if.clone(), r.ends_at.as_deref()), (None, Some("end")));
}

#[test]
fn loops_over_known_and_unknown_lists() {
    let r = dry(json!([
        {"id": "l", "do": "set", "value": ["a.md", "b.md"]},
        {"id": "each", "do": "for_each", "items": "{{ steps.l.out }}", "steps": [{"id": "look", "do": "tool", "tool": "list_dir", "args": {"path": "{{ item }}"}}]},
        {"id": "files", "do": "tool", "tool": "list_dir", "args": {"path": "."}},
        {"id": "every", "do": "for_each", "items": "{{ steps.files.out | lines }}", "steps": [
            {"id": "one", "do": "if", "condition": "{{ item }} contains \"draft\"", "then": [{"id": "w", "do": "tool", "tool": "write_file", "args": {"path": "{{ item }}"}}]}]},
        {"id": "after", "do": "notify", "text": "{{ steps.every.out }} files"},
    ]));
    assert_eq!(ids(&r), ["l", "each", "look", "look", "files", "every", "one", "w", "after"]);
    assert!(r.steps[2].input.as_deref().unwrap().contains("a.md") && r.steps[3].input.as_deref().unwrap().contains("b.md"));
    assert!(step(&r, "w").input.as_deref().unwrap().contains("«each item»"));
    assert!(step(&r, "after").reached, "the list may be empty, so the write may never come up");
    assert_eq!(step(&r, "after").only_if.as_deref(), Some("the run did not end at \"w\""));
    assert_eq!(step(&r, "after").input.as_deref(), Some("«output of step every» files"));
}

/// A filter that needs the real value (`json`) must not read as a failure, and a path that can't exist must.
#[test]
fn only_errors_a_real_run_would_hit_are_reported() {
    let page = json!({"id": "page", "do": "tool", "tool": "web_fetch", "args": {"url": "https://example.com"}});
    let r = dry(json!([page, {"id": "j", "do": "set", "value": "{{ steps.page.out | json }}"}, {"id": "t", "do": "notify", "text": "{{ steps.j.out.title }}"}]));
    assert_eq!((r.ends_at.clone(), step(&r, "t").input.as_deref()), (None, Some("«output of step j»")));

    for (text, bad) in [("{{ steps.nope.out }}", true), ("{{ steps.page.output }}", true), ("{{ steps.page.out.title }}", true), ("{{ steps.page.out.title | default(\"x\") }}", false)] {
        let r = dry(json!([page, {"id": "t", "do": "notify", "text": text}]));
        assert_eq!(r.ends_at.is_some(), bad, "{text}: {r:?}");
        assert_eq!(step(&r, "t").what.contains("Would fail here"), bad, "{text}");
    }
}

#[test]
fn a_loop_too_long_for_a_real_run_says_so() {
    let many: Vec<u32> = (0..150).collect();
    let r = dry(json!([{"id": "l", "do": "set", "value": many},
        {"id": "each", "do": "for_each", "items": "{{ steps.l.out }}", "max": 150, "steps": [{"id": "a", "do": "set", "value": 1}, {"id": "b", "do": "set", "value": 1}]}]));
    assert!(r.ends.unwrap().contains("allows 200 steps"));
}

// ---- against a real job ----

async fn app(dir: &std::path::Path) -> App {
    let mut cfg = Config { home: dir.join("home"), ..Default::default() };
    cfg.agent.auto_memory = false;
    let ws = dir.join("ws");
    std::fs::create_dir_all(&ws).unwrap();
    std::fs::write(ws.join("notes.md"), "hello").unwrap();
    let app = App::assemble(cfg, ws, Store::in_memory().unwrap(), Arc::new(ScriptedLlm::new(vec![Message::assistant("ok")]))).await.unwrap();
    crate::risk_notice::accept_current(&app.store).unwrap();
    app
}

fn job(app: &App, cron: &str, steps: Value, allow: &str) -> crate::store::Schedule {
    let id = app.store.add_automation_off("t", cron, None, &steps.to_string(), allow).unwrap();
    app.store.get_schedule(id).unwrap()
}

/// The dry run's answer for the last step is what a real run of the same job does with it.
#[tokio::test]
async fn it_agrees_with_a_real_run_of_the_same_job() {
    let write = |path: &str| json!({"id": "last", "do": "tool", "tool": "write_file", "args": {"path": path, "content": "x"}});
    let read = json!({"id": "last", "do": "tool", "tool": "read_file", "args": {"path": "notes.md"}});
    let task = json!({"id": "last", "do": "tool", "tool": "task_add", "args": {"title": "x"}});
    let secret = json!({"id": "last", "do": "tool", "tool": "read_file", "args": {"path": ".env"}});
    let missing = json!({"id": "last", "do": "tool", "tool": "teleport", "args": {}});
    let cases = [
        (json!([read]), "", Decision::Allowed),
        (json!([task]), "", Decision::Allowed),
        (json!([write("a.md")]), "", Decision::Asks),
        (json!([write("a.md")]), "write_file:*", Decision::Allowed),
        (json!([secret]), "read_file:*", Decision::Asks),
        (json!([missing]), "", Decision::Refused),
    ];
    for (steps, allow, expected) in cases {
        for cron in ["0 9 * * *", "@file:notes.md"] {
            let dir = tempfile::tempdir().unwrap();
            let app = app(dir.path()).await;
            std::fs::write(app.workspace.join(".env"), "K=1").unwrap();
            let job = job(&app, cron, steps.clone(), allow);
            let report = schedule(&app, &job).unwrap();
            let said = step(&report, "last").check.clone().unwrap();
            // Neither asks anyone: attended or not, an automation's approvals are saved for later.
            if cron.starts_with('@') {
                app.run_hook(job.id, "notes.md changed".into()).await.unwrap();
            } else {
                app.run_now(job.id).await.unwrap();
            }
            let record: Value = serde_json::from_str(&app.store.list_runs(job.id, 1).unwrap()[0].3).unwrap();
            let did = match record["steps"][0]["status"].as_str().unwrap() {
                "ok" => Decision::Allowed,
                "waiting" => Decision::Asks,
                _ => Decision::Refused,
            };
            assert_eq!(said.decision, did, "{steps} allow={allow:?} {cron}: {said:?} but the run said {record}");
            if cron.starts_with('0') {
                assert_eq!(did, expected, "{steps} allow={allow:?}");
            }
        }
    }
}

/// Reading a credential marks the conversation in the store. A dry run must leave no such mark, or the
/// next one would say every later step asks.
#[tokio::test]
async fn it_leaves_nothing_behind_and_says_the_same_twice() {
    let dir = tempfile::tempdir().unwrap();
    let app = app(dir.path()).await;
    std::fs::write(app.workspace.join(".env"), "K=1").unwrap();
    let fetch = |id: &str| json!({"id": id, "do": "tool", "tool": "web_fetch", "args": {"url": "https://example.com/a"}});
    let job = job(&app, "0 9 * * *", json!([fetch("before"), {"id": "env", "do": "tool", "tool": "read_file", "args": {"path": ".env"}}, fetch("after")]), "");
    let rows = || app.store.with_conn(|c| Ok((c.query_row("SELECT count(*) FROM kv", [], |r| r.get::<_, i64>(0))?, c.query_row("SELECT count(*) FROM sessions", [], |r| r.get::<_, i64>(0))?))).unwrap();
    let audit = app.store.audit_log(50).unwrap().len();
    app.job_policy(&job); // saves the settings' "never" rules, as any run does
    let before = rows();
    let first = schedule(&app, &job).unwrap();
    assert_eq!(schedule(&app, &job).unwrap(), first);
    assert_eq!((rows(), app.store.audit_log(50).unwrap().len()), (before, audit));
    assert_eq!(step(&first, "before").check.as_ref().unwrap().decision, Decision::Allowed);
    assert_eq!(first.ends_at.as_deref(), Some("env"));
    let after = step(&first, "after").check.clone().unwrap();
    assert_eq!(after.decision, Decision::Asks, "the page and the secret came first");
    assert!(after.reason.unwrap().contains("outside content"));
}

#[tokio::test]
async fn a_plain_request_has_no_steps_to_list() {
    let dir = tempfile::tempdir().unwrap();
    let app = app(dir.path()).await;
    let id = app.store.add_schedule("ask", "0 9 * * *", "summarize my day", i64::MAX - 1, "").unwrap();
    assert!(schedule(&app, &app.store.get_schedule(id).unwrap()).is_err());
}

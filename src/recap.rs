//! "While you were away", and the year in numbers.
//!
//! Everything here is read from what Heron already keeps: the runs that ended, the activity log and
//! the count of finished jobs. No model writes it. What a bot says about its own work is its last
//! message, and it is marked as the bot's words.
//!
//! A run that ends leaves one line in [`LOG`]: ids and times, never a title or a text, so deleting a
//! conversation takes it out of the recap too. The year's numbers hold only counts, times and the
//! names the owner gave the bots, because the owner may share them.

use crate::store::{AuditEntry, Store};
use crate::util::{now_ts, preview, redact_secrets};
use anyhow::{bail, Result};
use chrono::{DateTime, Datelike, Local, TimeZone};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::{BTreeMap, BTreeSet};

/// The runs that ended last, newest last.
const LOG: &str = "recap:log";
const LOG_KEEP: usize = 400;
/// The last moment the owner was using Heron.
const SEEN: &str = "recap:seen";
/// Seconds each bot worked on finished jobs, by month: `recap:worked:2026-12`.
const WORKED: &str = "recap:worked:";
/// Minutes a bot's usual job took the owner before, as the owner said.
const ESTIMATES: &str = "recap:estimates";

/// A shorter absence is not worth a recap.
const AWAY_SECS: i64 = 30 * 60;
/// How far back a recap goes, however long the owner was gone.
const LONGEST_SECS: i64 = 7 * 86_400;
/// The most pieces of work one recap shows. It says how many more there were.
const MAX_ITEMS: usize = 12;
/// The most activity-log lines read for one recap, and shown for one piece of work.
const MAX_ROWS: usize = 20_000;
const MAX_STEPS: usize = 40;
/// A day: no usual job takes longer.
const MAX_ESTIMATE_MINUTES: i64 = 24 * 60;

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
struct Ended {
    session: String,
    run: String,
    started: i64,
    ended: i64,
    worked: u64,
    ok: bool,
}

/// Remember that `run` of `session` ended. `time` is when it started and the seconds it worked.
pub fn note(store: &Store, session: &str, run: &str, time: Option<(i64, u64)>, ok: bool) {
    let now = now_ts();
    let (started, worked) = time.unwrap_or((now, 0));
    add(store, Ended { session: session.into(), run: run.into(), started, ended: now, worked, ok });
}

fn add(store: &Store, run: Ended) {
    let saved = store.kv_update(LOG, |old| {
        let mut log = parse_log(old);
        log.push(run);
        let extra = log.len().saturating_sub(LOG_KEEP);
        log.drain(..extra);
        serde_json::to_string(&log).unwrap_or_else(|_| "[]".into())
    });
    if let Err(e) = saved {
        eprintln!("heron: could not note a run for the recap: {e:#}");
    }
}

fn parse_log(text: Option<String>) -> Vec<Ended> {
    text.and_then(|t| serde_json::from_str(&t).ok()).unwrap_or_default()
}

/// Add the time a bot worked on a job that counted as finished.
pub fn count_time(store: &Store, agent: &str, seconds: u64) {
    let key = format!("{WORKED}{}", Local::now().format("%Y-%m"));
    let saved = store.kv_update(&key, |old| {
        let mut by_agent: BTreeMap<String, u64> = old.and_then(|t| serde_json::from_str(&t).ok()).unwrap_or_default();
        *by_agent.entry(agent.to_string()).or_default() += seconds;
        serde_json::to_string(&by_agent).unwrap_or_else(|_| "{}".into())
    });
    if let Err(e) = saved {
        eprintln!("heron: could not count the time of a finished job: {e:#}");
    }
}

fn seen_at(store: &Store) -> Option<i64> {
    store.kv_get(SEEN).and_then(|t| t.parse().ok())
}

/// The owner used Heron, or closed the recap, at `until`. It never goes back or into the future.
pub fn seen(store: &Store, until: i64) -> Result<i64> {
    let now = now_ts();
    let kept = store.kv_update(SEEN, |old| old.and_then(|t| t.parse::<i64>().ok()).unwrap_or(0).max(until.min(now)).to_string())?;
    Ok(kept.parse().unwrap_or(now))
}

/// What happened since the owner last used Heron, oldest first. `show` says whether it is worth
/// opening on its own: the owner was gone for a while and something ended.
pub fn since_seen(store: &Store) -> Result<Value> {
    let now = now_ts();
    // The first time there is nothing to compare with, so the recap starts counting here.
    let Some(seen) = seen_at(store) else {
        seen(store, now)?;
        return Ok(json!({"since": now, "until": now, "show": false, "items": [], "more": 0, "finished": 0, "failed": 0}));
    };
    let since = seen.max(now - LONGEST_SECS);
    let mut by_session: BTreeMap<String, Vec<Ended>> = BTreeMap::new();
    for run in parse_log(store.kv_get(LOG)).into_iter().filter(|r| r.ended > since && r.ended <= now) {
        by_session.entry(run.session.clone()).or_default().push(run);
    }
    // A deleted conversation is gone from here too.
    let mut work: Vec<Vec<Ended>> = by_session.into_values().filter(|runs| store.session_exists(&runs[0].session)).collect();
    work.sort_by_key(|runs| runs.last().map(|r| r.ended));
    let failed = work.iter().filter(|runs| !ended_well(runs)).count();
    let finished = work.len() - failed;
    let more = work.len().saturating_sub(MAX_ITEMS);
    work.drain(..more);

    let from = work.iter().flatten().map(|r| r.started).min().unwrap_or(now);
    let rows = if work.is_empty() { Vec::new() } else { store.audit_rows(from, now, MAX_ROWS)? };
    let items: Vec<Value> = work.iter().map(|runs| item(store, runs, &rows)).collect();
    Ok(json!({
        "since": since, "until": now, "show": !items.is_empty() && now - seen >= AWAY_SECS,
        "items": items, "more": more, "finished": finished, "failed": failed,
    }))
}

/// How a piece of work ended is how its last run ended.
fn ended_well(runs: &[Ended]) -> bool {
    runs.last().is_some_and(|r| r.ok)
}

fn item(store: &Store, runs: &[Ended], rows: &[AuditEntry]) -> Value {
    let session = &runs[0].session;
    let agent = crate::agents::session_agent(store, session);
    let inside = |ts: i64| runs.iter().any(|r| (r.started..=r.ended).contains(&ts));
    // The log is newest first, and a recap is told in order.
    let steps: Vec<&AuditEntry> = rows.iter().rev().filter(|r| r.session_id == *session && inside(r.ts)).collect();
    let said = runs.last().and_then(|last| last_words(store, last));
    json!({
        "session_id": session,
        // Oldest first, to look up what each one changed.
        "runs": runs.iter().map(|r| &r.run).collect::<Vec<_>>(),
        "agent": {"id": agent, "name": crate::agents::agent_label(store, &agent)},
        "title": store.session_title(session).trim_start_matches(['⏰', '✦', '⚙', ' ']),
        "origin": store.session_origin(session),
        "started": runs.iter().map(|r| r.started).min(),
        "ended": runs.last().map(|r| r.ended),
        "worked_seconds": runs.iter().map(|r| r.worked).sum::<u64>(),
        "ok": ended_well(runs),
        "facts": facts(&steps),
        // Refused, or waiting for the owner. A run can end well without them.
        "not_done": steps.iter().filter(|r| !allowed(r)).count(),
        "said": said,
        "outside": store.kv_get(&format!("tainted:{session}")).is_some(),
        "steps": steps.iter().take(MAX_STEPS).map(|r| json!({"ts": r.ts, "tool": r.tool, "args": preview(&r.args, 200), "decision": r.decision, "ok": worked(r)})).collect::<Vec<_>>(),
        "more_steps": steps.len().saturating_sub(MAX_STEPS),
    })
}

/// What the bot said last in this run, shortened, without secrets or characters that can't be seen.
/// None when it said nothing, or that there was nothing to say: words from another turn would be
/// about other work.
fn last_words(store: &Store, run: &Ended) -> Option<String> {
    let mut messages = store.messages_between(&run.session, run.started, run.ended).ok()?;
    store.memory_mask(&run.session).ok()?.filter_history(&mut messages);
    let text = messages.iter().rev().find(|m| m.role == "assistant" && !m.text().trim().is_empty())?.text();
    // Before it is cut, so that no half of a secret is left at the end.
    let (text, _) = crate::hidden_text::strip(text);
    let text = preview(&redact_secrets(&text), 280);
    (text.trim_matches(['.', '`', '"', ' ']) != "NOTHING_TO_REPORT").then_some(text)
}

fn allowed(row: &AuditEntry) -> bool {
    row.decision.starts_with("allowed") || row.decision.starts_with("approved")
}

/// Whether a logged step was allowed and did not fail.
fn worked(row: &AuditEntry) -> bool {
    allowed(row) && !row.result.starts_with("Error")
}

/// What the steps add up to, in words. Only steps that worked count, and each number is a count of
/// log lines or of different files, so it can be checked against the log.
fn facts(steps: &[&AuditEntry]) -> Vec<String> {
    let mut files = BTreeSet::new();
    let (mut edits, mut commands, mut pages, mut others) = (0, 0, 0, 0);
    for row in steps.iter().filter(|r| worked(r)) {
        match row.tool.as_str() {
            "write_file" | "edit_file" | "create_document" | "create_slides" => {
                edits += 1;
                if let Some(path) = serde_json::from_str::<Value>(&row.args).ok().and_then(|a| a["path"].as_str().map(str::to_string)) {
                    files.insert(path);
                }
            }
            "shell" => commands += 1,
            "web_search" | "web_fetch" | "browser_open" => pages += 1,
            _ => others += 1,
        }
    }
    let count = |n: usize, one: &str, many: &str| format!("{n} {}", if n == 1 { one } else { many });
    let mut out = Vec::new();
    if edits > 0 {
        // An edit whose path was not logged is still an edit.
        out.push(if files.is_empty() { count(edits, "file change", "file changes") } else { count(files.len(), "file changed", "files changed") });
    }
    if commands > 0 {
        out.push(count(commands, "command run", "commands run"));
    }
    if pages > 0 {
        out.push(count(pages, "web look-up", "web look-ups"));
    }
    if others > 0 {
        out.push(count(others, "other step", "other steps"));
    }
    out
}

// ---------- the year ----------

fn month_start(year: i32, month: u32) -> Result<i64> {
    match Local.with_ymd_and_hms(year, month, 1, 0, 0, 0).earliest() {
        Some(t) => Ok(t.timestamp()),
        None => bail!("That is not a year Heron can count."),
    }
}

fn estimates(store: &Store) -> BTreeMap<String, i64> {
    store.kv_get(ESTIMATES).and_then(|t| serde_json::from_str(&t).ok()).unwrap_or_default()
}

/// Keep how many minutes `agent`'s usual job took the owner before. 0 takes the answer back.
pub fn estimate(store: &Store, agent: &str, minutes: i64) -> Result<()> {
    if !(0..=MAX_ESTIMATE_MINUTES).contains(&minutes) {
        bail!("Give a time between 0 minutes and a day.");
    }
    if agent != "heron" && !crate::agents::list(store)?.iter().any(|a| a.id == agent) {
        bail!("That agent is not on this computer.");
    }
    store.kv_update(ESTIMATES, |old| {
        let mut all: BTreeMap<String, i64> = old.and_then(|t| serde_json::from_str(&t).ok()).unwrap_or_default();
        if minutes == 0 {
            all.remove(agent);
        } else {
            all.insert(agent.to_string(), minutes);
        }
        serde_json::to_string(&all).unwrap_or_else(|_| "{}".into())
    })?;
    Ok(())
}

/// The year in counts. It holds no title, file, message or person, so that nothing private can end
/// up in a picture made from it. `saved_minutes` rests on the owner's own estimates alone and is
/// null without one: Heron can't know how long a job would have taken a person.
pub fn year(store: &Store, year: i32) -> Result<Value> {
    let jobs = store.finished_between(month_start(year, 1)?, month_start(year.saturating_add(1), 1)?)?;
    let mut months = [0i64; 12];
    let mut by_agent: BTreeMap<&str, i64> = BTreeMap::new();
    for (agent, ts) in &jobs {
        if let Some(at) = DateTime::from_timestamp(*ts, 0) {
            months[at.with_timezone(&Local).month0() as usize] += 1;
        }
        *by_agent.entry(agent.as_str()).or_default() += 1;
    }
    let mut worked: BTreeMap<String, u64> = BTreeMap::new();
    for (_, text) in store.kv_with_prefix(&format!("{WORKED}{year}-"))? {
        for (agent, seconds) in serde_json::from_str::<BTreeMap<String, u64>>(&text).unwrap_or_default() {
            *worked.entry(agent).or_default() += seconds;
        }
    }
    let saved = crate::agents::list(store)?;
    let told = estimates(store);
    let mut agents: Vec<Value> = by_agent
        .iter()
        .map(|(id, jobs)| {
            // A removed bot's jobs still count, without a name.
            let name = if *id == "heron" { Some(crate::agents::main_agent_name(store)) } else { saved.iter().find(|a| a.id == *id).map(|a| a.name.clone()) };
            json!({"id": id, "name": name, "jobs": jobs, "worked_seconds": worked.get(*id).copied().unwrap_or(0), "estimate_minutes": told.get(*id)})
        })
        .collect();
    agents.sort_by_key(|a| std::cmp::Reverse(a["jobs"].as_i64()));
    let minutes: Vec<i64> = by_agent.iter().filter_map(|(id, jobs)| told.get(*id).map(|m| m * jobs)).collect();
    Ok(json!({
        "year": year,
        "jobs": jobs.len(),
        // When counting began this year. Earlier months are unknown, not zero.
        "since": jobs.first().map(|(_, ts)| ts),
        "months": months,
        "worked_seconds": worked.values().sum::<u64>(),
        "agents": agents,
        "saved_minutes": (!minutes.is_empty()).then(|| minutes.iter().sum::<i64>()),
    }))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::llm::Message;

    fn store() -> Store {
        Store::in_memory().unwrap()
    }

    fn run(session: &str, started: i64, ended: i64, worked: u64, ok: bool) -> Ended {
        Ended { session: session.into(), run: format!("run-{ended}"), started, ended, worked, ok }
    }

    /// The owner left `secs` ago.
    fn gone(s: &Store, secs: i64) -> i64 {
        let left = now_ts() - secs;
        seen(s, left).unwrap();
        left
    }

    #[test]
    fn the_first_look_starts_the_clock_and_shows_nothing() {
        let s = store();
        let sid = s.create_session("Old work", "user").unwrap();
        note(&s, &sid, "r", None, true);
        assert_eq!(since_seen(&s).unwrap()["show"], false);
        assert!(seen_at(&s).is_some());
    }

    #[test]
    fn work_that_ended_while_the_owner_was_gone_is_told_in_order_with_failures() {
        let s = store();
        let left = gone(&s, 3 * 3600);
        let before = s.create_session("Before", "user").unwrap();
        let menu = s.create_session("Fix the menu", "user").unwrap();
        let prices = s.create_session("⏰ Price list", "schedule").unwrap();
        s.append_message(&menu, &Message::assistant("The menu opens on phones again.")).unwrap();
        add(&s, run(&before, left - 100, left - 50, 50, true));
        add(&s, run(&prices, left + 200, left + 300, 90, false));
        add(&s, run(&menu, left + 400, left + 500, 80, false));
        add(&s, run(&menu, left + 600, now_ts(), 70, true));
        let recap = since_seen(&s).unwrap();
        assert_eq!(recap["show"], true);
        assert_eq!((recap["finished"].as_i64(), recap["failed"].as_i64()), (Some(1), Some(1)));
        let items = recap["items"].as_array().unwrap();
        assert_eq!(items.iter().map(|i| i["title"].as_str().unwrap()).collect::<Vec<_>>(), ["Price list", "Fix the menu"]);
        assert_eq!((items[0]["ok"].as_bool(), items[1]["ok"].as_bool()), (Some(false), Some(true)));
        assert_eq!(items[1]["worked_seconds"], 150);
        assert_eq!(items[1]["runs"].as_array().unwrap().len(), 2, "both of its runs can be looked up");
        assert_eq!(items[1]["said"], "The menu opens on phones again.");
        assert!(items[0]["said"].is_null());

        s.delete_session(&menu).unwrap();
        assert_eq!(since_seen(&s).unwrap()["items"].as_array().unwrap().len(), 1, "a deleted conversation leaves the recap");
        seen(&s, now_ts()).unwrap();
        assert!(since_seen(&s).unwrap()["items"].as_array().unwrap().is_empty());
    }

    #[test]
    fn the_quoted_words_are_from_the_run_and_hold_no_secret_or_hidden_character() {
        let s = store();
        let left = gone(&s, 3600);
        let sid = s.create_session("Set up the key", "user").unwrap();
        let key = format!("sk-{}", "a1B2c3D4".repeat(5));
        s.append_message(&sid, &Message::assistant(format!("Saved\u{202E} the\u{200B} key {key}."))).unwrap();
        add(&s, run(&sid, left + 10, now_ts(), 5, true));
        let said = since_seen(&s).unwrap()["items"][0]["said"].as_str().unwrap().to_string();
        assert!(said.starts_with("Saved the key ") && !said.contains("a1B2"), "{said}");

        let other = s.create_session("Earlier job", "user").unwrap();
        s.append_message(&other, &Message::assistant("About something later.")).unwrap();
        add(&s, run(&other, left + 10, left + 20, 5, true));
        let recap = since_seen(&s).unwrap();
        let item = recap["items"].as_array().unwrap().iter().find(|i| i["title"] == "Earlier job").unwrap();
        assert!(item["said"].is_null(), "words from a later turn are not about this work");
    }

    #[test]
    fn steps_that_were_not_done_are_counted() {
        let s = store();
        gone(&s, 3600);
        let sid = s.create_session("Send it", "user").unwrap();
        s.audit(&sid, "shell", "{}", "allowed", "Error: no");
        s.audit(&sid, "send_email", "{}", "denied-by-user", "");
        add(&s, run(&sid, now_ts() - 5, now_ts(), 5, true));
        assert_eq!(since_seen(&s).unwrap()["items"][0]["not_done"], 1, "a step that ran and failed was not refused");
    }

    #[test]
    fn a_short_absence_has_a_recap_that_does_not_open_on_its_own() {
        let s = store();
        gone(&s, 60);
        let sid = s.create_session("Quick", "user").unwrap();
        note(&s, &sid, "r", None, true);
        let recap = since_seen(&s).unwrap();
        assert_eq!((recap["show"].as_bool(), recap["items"].as_array().unwrap().len()), (Some(false), 1));
    }

    #[test]
    fn being_seen_never_goes_back_or_ahead() {
        let s = store();
        let now = now_ts();
        assert!(seen(&s, now + 9_999).unwrap() <= now_ts());
        assert!(seen(&s, 5).unwrap() >= now);
    }

    #[test]
    fn a_long_list_says_how_much_is_left_out() {
        let s = store();
        let left = gone(&s, 7200);
        for n in 0..(MAX_ITEMS as i64 + 3) {
            let sid = s.create_session(&format!("Job {n}"), "user").unwrap();
            add(&s, run(&sid, left + n, left + n + 1, 1, true));
        }
        let recap = since_seen(&s).unwrap();
        assert_eq!((recap["items"].as_array().unwrap().len(), recap["more"].as_i64(), recap["finished"].as_i64()), (MAX_ITEMS, Some(3), Some(MAX_ITEMS as i64 + 3)));
        assert_eq!(recap["items"][0]["title"], "Job 3");
    }

    #[test]
    fn the_log_stays_short() {
        let s = store();
        for n in 0..(LOG_KEEP as i64 + 5) {
            add(&s, run("s", n, n, 0, true));
        }
        let log = parse_log(s.kv_get(LOG));
        assert_eq!((log.len(), log[0].ended), (LOG_KEEP, 5));
    }

    #[test]
    fn facts_count_only_what_was_allowed_and_worked() {
        let row = |tool: &str, args: &str, decision: &str, result: &str| AuditEntry { ts: 1, session_id: "s".into(), tool: tool.into(), args: args.into(), decision: decision.into(), result: result.into(), provider: String::new(), cli_version: String::new(), tainted: false };
        let rows = [
            row("write_file", r#"{"path":"a.md"}"#, "allowed", "ok"),
            row("edit_file", r#"{"path":"a.md"}"#, "approved", "ok"),
            row("edit_file", r#"{"path":"b.md"}"#, "denied-by-user", ""),
            row("shell", r#"{"command":"ls"}"#, "approved-always", "Error: no"),
            row("web_fetch", "{}", "allowed", "page"),
            row("web_search", "{}", "allowed", "page"),
        ];
        assert_eq!(facts(&rows.iter().collect::<Vec<_>>()), ["1 file changed", "2 web look-ups"]);
        assert!(facts(&[]).is_empty());
    }

    #[test]
    fn a_step_belongs_to_the_work_it_was_part_of() {
        let s = store();
        gone(&s, 3600);
        let (a, b) = (s.create_session("A", "user").unwrap(), s.create_session("B", "user").unwrap());
        s.audit(&a, "shell", r#"{"command":"ls"}"#, "allowed", "x");
        s.audit(&b, "write_file", r#"{"path":"b.md"}"#, "allowed", "x");
        let now = now_ts();
        add(&s, run(&a, now - 5, now, 5, true));
        let recap = since_seen(&s).unwrap();
        assert_eq!(recap["items"][0]["facts"], json!(["1 command run"]));
        assert_eq!(recap["items"][0]["steps"].as_array().unwrap().len(), 1);
    }

    #[test]
    fn the_year_has_counts_and_nothing_private() {
        let s = store();
        let sid = s.create_session("Letter to Dr Osei about the biopsy", "user").unwrap();
        s.append_message(&sid, &Message::assistant("Wrote ~/Private/osei.md")).unwrap();
        assert!(s.finish_job("r1", &sid, "heron").unwrap());
        assert!(!s.finish_job("r1", &sid, "heron").unwrap(), "a run counts once");
        assert!(s.finish_job("r2", &sid, "gone-bot").unwrap());
        count_time(&s, "heron", 300);
        count_time(&s, "heron", 60);
        let this = Local::now().year();
        let got = year(&s, this).unwrap();
        assert_eq!((got["jobs"].as_i64(), got["worked_seconds"].as_i64()), (Some(2), Some(360)));
        assert_eq!(got["months"][Local::now().month0() as usize], 2);
        assert!(got["agents"].as_array().unwrap().iter().any(|a| a["id"] == "gone-bot" && a["name"].is_null()));
        let text = got.to_string();
        for private in ["Osei", "osei", "biopsy", "Private", sid.as_str()] {
            assert!(!text.contains(private), "{private} is in {text}");
        }
        let keys: Vec<&str> = got.as_object().unwrap().keys().map(String::as_str).collect();
        assert_eq!(keys.iter().copied().collect::<BTreeSet<_>>(), BTreeSet::from(["agents", "jobs", "months", "saved_minutes", "since", "worked_seconds", "year"]));
        assert_eq!(year(&s, this - 1).unwrap()["jobs"], 0);
    }

    #[test]
    fn saved_time_comes_only_from_the_owners_estimate() {
        let s = store();
        let sid = s.create_session("Job", "user").unwrap();
        for run in ["r1", "r2", "r3"] {
            s.finish_job(run, &sid, "heron").unwrap();
        }
        let this = Local::now().year();
        assert!(year(&s, this).unwrap()["saved_minutes"].is_null());
        estimate(&s, "heron", 20).unwrap();
        assert_eq!(year(&s, this).unwrap()["saved_minutes"], 60);
        estimate(&s, "heron", 0).unwrap();
        assert!(year(&s, this).unwrap()["saved_minutes"].is_null());
        assert!(estimate(&s, "heron", -1).is_err());
        assert!(estimate(&s, "heron", MAX_ESTIMATE_MINUTES + 1).is_err());
        assert!(estimate(&s, "nobody", 5).is_err());
    }
}

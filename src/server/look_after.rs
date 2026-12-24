//! Looking after the pull requests the owner asked Heron to: a look every minute or few, a reply in
//! the copy's conversation when there is something to fix, and what follows when that reply ends.
//! What it does and why it is safe: docs/features/pull-requests.md.

use super::chat::Turn;
use super::{copies, ServerState};
use crate::agent::Session;
use crate::project_copy as pc;
use crate::pull_request::{self as pr, Check, Method, Remark, Stage, Step, Watch};
use anyhow::Result;
use axum::extract::{Path, State};
use axum::response::Response;
use axum::Json;
use serde::Deserialize;
use serde_json::{json, Value};
use std::sync::{Arc, Weak};
use std::time::Duration;

const TICK: Duration = Duration::from_secs(15);
/// Seconds to the next look: while something is going on, and while only the owner or a reviewer can
/// move it on.
const SOON: i64 = 60;
const LATER: i64 = 5 * 60;
/// Looks that may fail in a row before the owner hears about it.
const MISSES: u32 = 3;

/// Look for as long as the server is there. Only the Heron that runs background work does.
pub(super) fn start(st: &Arc<ServerState>) {
    let st: Weak<ServerState> = Arc::downgrade(st);
    let Ok(runtime) = tokio::runtime::Handle::try_current() else { return };
    runtime.spawn(async move {
        loop {
            tokio::time::sleep(TICK).await;
            let Some(st) = st.upgrade() else { return };
            if st.app.holds_background_work() && !st.app.paused() {
                look_at_all(&st).await;
            }
        }
    });
}

async fn look_at_all(st: &Arc<ServerState>) {
    let now = crate::util::now_ts();
    for copy in pc::all(&st.app.store).unwrap_or_default() {
        let due = pr::of(&st.app.store, &copy.session_id).ok().flatten().is_some_and(|w| w.on && !w.ended() && w.next_look <= now);
        if due && copy.state == pc::State::Open {
            take_a_look(st, copy).await;
        }
    }
}

/// One look at one pull request, with its own errors.
async fn take_a_look(st: &Arc<ServerState>, copy: pc::ProjectCopy) {
    let (state, sid) = (st.clone(), copy.session_id.clone());
    let done = tokio::task::spawn_blocking(move || one_look(&state, &copy)).await.unwrap_or_else(|e| Err(anyhow::anyhow!("{e}")));
    if let Err(e) = done {
        let mut tell = false;
        let note = format!("Heron could not look at the pull request: {e:#}");
        let _ = pr::change(&st.app.store, &sid, |w| {
            w.misses += 1;
            w.next_look = crate::util::now_ts() + LATER;
            tell = w.misses == MISSES;
            w.note = note.clone();
        });
        if tell {
            inform(st, &sid, &note);
        }
    }
}

fn one_look(st: &Arc<ServerState>, copy: &pc::ProjectCopy) -> Result<()> {
    let (store, sid) = (&st.app.store, copy.session_id.as_str());
    let Some(w) = pr::of(store, sid)? else { return Ok(()) };
    if w.stage == Stage::Fixing {
        // The reply settles this itself before its conversation is free, so read it again once free.
        if !copies::busy(st, sid) && pr::of(store, sid)?.is_some_and(|w| w.stage == Stage::Fixing) {
            settle(st, sid, Stage::Ready, "Heron's work on the pull request was stopped. Look at what is in the copy, then publish it or turn looking after it on again.")?;
        }
        return Ok(());
    }
    let seen = pr::look(&copy.project, &w.url)?;
    let now = crate::util::now_ts();
    let mut step = Step::Wait(String::new());
    let w = pr::change(store, sid, |w| {
        w.misses = 0;
        w.outsiders = seen.outsiders;
        step = pr::next(w, &seen, now);
        w.next_look = now + if matches!(step, Step::Tell(_)) || w.stage == Stage::Ready { LATER } else { SOON };
    })?;
    if !w.on {
        return Ok(());
    }
    match step {
        Step::End(stage) => settle(st, sid, stage, if stage == Stage::Merged { "The pull request was merged." } else { "The pull request was closed without merging." }),
        Step::Wait(note) => note_down(st, sid, &note, false),
        Step::Tell(note) => note_down(st, sid, &note, true),
        Step::Merge(_) if !pc::unpublished(store, sid, &w.published)?.nothing => note_down(st, sid, "Everything passed, but the copy has changes that are not published, so Heron did not merge it.", true),
        Step::Merge(method) => match pr::merge(&copy.project, &w, method) {
            Ok(()) => settle(st, sid, Stage::Merged, "Everything passed, so Heron merged the pull request."),
            Err(e) => note_down(st, sid, &format!("Everything passed, but it could not be merged: {e:#}"), true),
        },
        Step::Fix { failed, remarks, conflict } => fix(st, copy, &w, &seen.base, failed, remarks, conflict),
    }
}

/// Start the reply that works on it, unless something is in the way.
fn fix(st: &Arc<ServerState>, copy: &pc::ProjectCopy, w: &Watch, base: &str, failed: Vec<Check>, remarks: Vec<Remark>, conflict: bool) -> Result<()> {
    let (store, sid) = (&st.app.store, copy.session_id.as_str());
    if copies::busy(st, sid) {
        return note_down(st, sid, "There is something to fix. Heron starts when this conversation is free.", false);
    }
    if crate::license::blocks(store) {
        return note_down(st, sid, "There is something to fix. Heron starts once it is bought.", true);
    }
    if crate::risk_notice::blocks(store) || st.app.blocks_unattended_model(false) {
        return note_down(st, sid, "There is something to fix, but Heron may not use your model on its own. Settings has the switch for that.", true);
    }
    if !pc::unpublished(store, sid, &w.published)?.nothing {
        return note_down(st, sid, "There is something to fix, but the copy has changes that are not published. Publish them, or take them back, so Heron does not mix them up.", true);
    }
    let mut conflicts = vec![];
    if conflict {
        conflicts = pc::update_from_remote(store, sid, base)?;
        if conflicts.is_empty() && failed.is_empty() && remarks.is_empty() {
            pr::change(store, sid, |w| pr::taken_up(w, &[], &[], true))?;
            return send_or_ask(st, sid);
        }
    }
    let message = pr::brief(&copy.project, &w.url, &failed, &remarks, &conflicts)?;
    // Marked before the conversation is read, so the reply runs under the rules for outside content.
    store.kv_set(&format!("tainted:{sid}"), "1")?;
    let mut running = st.running.lock().unwrap_or_else(|e| e.into_inner());
    if running.contains_key(sid) {
        return Ok(());
    }
    let session = Session::load(store, sid)?;
    pr::change(store, sid, |w| {
        pr::taken_up(w, &failed, &remarks, conflict);
        w.stage = Stage::Fixing;
    })?;
    super::chat::begin(st, &mut running, session, message, Turn::PullRequest, None);
    drop(running);
    // The fix may already be done, and then its own note stands.
    if pr::of(store, sid)?.is_some_and(|w| w.stage == Stage::Fixing) {
        note_down(st, sid, "Heron is working on what the checks and reviewers found. It asks you before it changes something.", true)?;
    }
    Ok(())
}

/// The reply has ended and its conversation is not free yet.
pub(super) async fn after_fix(st: &Arc<ServerState>, sid: &str, finished: bool) {
    let (state, id) = (st.clone(), sid.to_string());
    let done = tokio::task::spawn_blocking(move || {
        if finished {
            send_or_ask(&state, &id)
        } else {
            settle(&state, &id, Stage::Ready, "Heron could not finish its work on the pull request. The conversation says why. Look at what is in the copy, then publish it or turn looking after it on again.")
        }
    })
    .await;
    if let Err(e) = done.unwrap_or_else(|e| Err(anyhow::anyhow!("{e}"))) {
        let _ = settle(st, sid, Stage::Ready, &format!("Heron's fix is in the copy but was not sent: {e:#}"));
    }
}

/// Send what is in the copy, or tell the owner why it waits for them.
fn send_or_ask(st: &Arc<ServerState>, sid: &str) -> Result<()> {
    let store = &st.app.store;
    let Some(w) = pr::of(store, sid)? else { return Ok(()) };
    // An approval nobody gave in time is parked and the reply goes on without it: half a fix.
    if store.pending_approvals()?.iter().any(|p| p.session_id == sid) {
        return settle(st, sid, Stage::Ready, "Part of Heron's fix for the pull request still waits for your approval. Answer it, look at the changes, then save and publish them.");
    }
    let new = pc::unpublished(store, sid, &w.published)?;
    if new.nothing {
        pr::change(store, sid, |w| w.unanswered = true)?;
        return settle(st, sid, Stage::Watching, "Heron looked into it and changed nothing. Its reasons are in the conversation.");
    }
    let held = if !w.on || !w.push { Some(String::new()) } else { pr::must_be_seen(&new.files, &new.patch).map(|why| format!(" It was not sent on its own because {why}.")) };
    if let Some(why) = held {
        return settle(st, sid, Stage::Ready, &format!("Heron prepared a fix for the pull request.{why} Look at the changes, then save and publish them."));
    }
    pc::commit(store, sid, &new.tree, "Fix what the checks and reviewers found")?;
    let head = pc::push(store, sid, &new.tree)?;
    pr::change(store, sid, |w| {
        w.published = head;
        w.published_at = crate::util::now_ts();
    })?;
    settle(st, sid, Stage::Watching, "Heron sent a fix to the pull request.")
}

fn settle(st: &ServerState, sid: &str, stage: Stage, note: &str) -> Result<()> {
    pr::change(&st.app.store, sid, |w| {
        w.stage = stage;
        w.next_look = crate::util::now_ts() + SOON;
    })?;
    note_down(st, sid, note, true)
}

/// Keep where it stands, and tell the owner when it is news to them.
fn note_down(st: &ServerState, sid: &str, note: &str, tell: bool) -> Result<()> {
    let mut news = false;
    pr::change(&st.app.store, sid, |w| {
        w.note = note.into();
        if tell && w.told != note {
            w.told = note.into();
            news = true;
        }
    })?;
    if news {
        inform(st, sid, note);
    }
    Ok(())
}

fn inform(st: &ServerState, sid: &str, note: &str) {
    let title = format!("Pull request: {}", crate::util::preview(&st.app.store.session_title(sid), 80));
    let _ = st.app.store.add_inbox(&title, note);
    st.app.notify(&st.app.cfg(), &title, note, crate::brief::NoticeKind::Other, crate::alerts::priority_of(&title));
}

pub(super) fn describe(w: &Watch) -> Value {
    json!({"url": w.url, "on": w.on, "push": w.push, "merge": w.merge, "stage": w.stage, "note": w.note, "tries": w.tries, "outsiders": w.outsiders})
}

#[derive(Deserialize)]
pub(super) struct Set {
    on: bool,
    #[serde(default)]
    push: bool,
    #[serde(default)]
    merge: Option<Method>,
}

pub(super) async fn set(State(st): super::S, Path(id): Path<String>, Json(b): Json<Set>) -> Response {
    copies::git(st, move |st| Ok(describe(&pr::look_after(&st.app.store, &id, b.on, b.push, b.merge)?))).await
}

/// Look right now instead of at the next turn. Only for one that is looked after.
pub(super) async fn look_now(State(st): super::S, Path(id): Path<String>) -> Response {
    if let Ok(Some(copy)) = pc::of(&st.app.store, &id) {
        let on = pr::of(&st.app.store, &id).ok().flatten().is_some_and(|w| w.on && !w.ended());
        if on && copy.state == pc::State::Open {
            take_a_look(&st, copy).await;
        }
    }
    copies::git(st, move |st| Ok(describe(&pr::change(&st.app.store, &id, |_| {})?))).await
}

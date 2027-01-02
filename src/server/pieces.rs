//! Starts the pieces of split work ([`crate::pieces`]) as room comes free, and tells the
//! conversation that split them when all of them have ended.

use super::chat::Turn;
use super::{copies, ServerState};
use crate::agent::Session;
use crate::pieces::{self, Piece, Stage};
use anyhow::Result;
use std::collections::BTreeMap;
use std::sync::{Arc, Weak};
use std::time::Duration;

const TICK: Duration = Duration::from_secs(3);

/// Look for as long as the server is there. Only the Heron that runs background work does.
pub(super) fn start(st: &Arc<ServerState>) {
    let Ok(runtime) = tokio::runtime::Handle::try_current() else { return };
    let wake = st.app.idle_wake.clone();
    let st = Arc::downgrade(st);
    runtime.spawn(async move {
        tokio::time::sleep(TICK).await;
        watch(st, wake).await;
    });
}

async fn watch(st: Weak<ServerState>, wake: Arc<tokio::sync::Notify>) {
    loop {
        crate::idle::wait_while_idle(&wake, TICK, || {
            st.upgrade().is_some_and(|st| !st.app.holds_background_work() || st.app.paused())
        }).await;
        let Some(state) = st.upgrade() else { return };
        look(&state).await;
        drop(state);
        tokio::time::sleep(TICK).await;
    }
}

pub(super) async fn look(st: &Arc<ServerState>) {
    let all = match pieces::all(&st.app.store) {
        Ok(all) if !all.is_empty() => all,
        Ok(_) => return,
        Err(e) => return eprintln!("the pieces of split work could not be read: {e:#}"),
    };
    let mut working = 0;
    for p in &all {
        let busy = copies::busy(st, &p.session_id);
        match p.stage {
            Stage::Working if busy => working += 1,
            // `ended` settles a reply before its conversation is free, so read it again once free.
            Stage::Working => {
                let _ = pieces::change(&st.app.store, &p.session_id, |p| {
                    if p.stage == Stage::Working {
                        p.stage = Stage::Stopped;
                        p.note = "It was stopped before it finished.".into();
                    }
                });
            }
            // Only a reply that began as a piece's own is stopped, never what the owner asks there later.
            Stage::Stopped if busy && st.pieces.lock().unwrap_or_else(|e| e.into_inner()).contains(&p.session_id) => {
                super::chat::stop_run(st, &p.session_id, false).await;
                st.pieces.lock().unwrap_or_else(|e| e.into_inner()).remove(&p.session_id);
            }
            _ => {}
        }
    }
    if crate::risk_notice::blocks(&st.app.store) {
        return;
    }
    // The next try needs a fresh copy first. It starts at the next look.
    let (again, waiting): (Vec<&Piece>, Vec<&Piece>) = all.iter().filter(|p| p.stage == Stage::Waiting).partition(|p| p.tries.as_ref().is_some_and(|t| t.again));
    for p in again {
        if !copies::busy(st, &p.session_id) {
            try_again(st, &p.session_id).await;
        }
    }
    for p in waiting {
        if working >= pieces::AT_ONCE {
            break;
        }
        match begin(st, p) {
            Ok(started) => working += usize::from(started),
            Err(e) => {
                let _ = pieces::change(&st.app.store, &p.session_id, |p| {
                    p.stage = Stage::Stopped;
                    p.note = format!("It could not start: {e:#}");
                });
            }
        }
    }
    let mut by_parent: BTreeMap<String, Vec<Piece>> = BTreeMap::new();
    for p in pieces::all(&st.app.store).unwrap_or_default() {
        by_parent.entry(p.parent.clone()).or_default().push(p);
    }
    for (parent, pieces) in by_parent {
        if pieces.iter().all(Piece::ended) && pieces.iter().any(|p| !p.reported) && st.app.store.session_exists(&parent) {
            clear_failed(st, &pieces).await;
            if let Err(e) = report(st, &parent, pieces.into_iter().filter(|p| !p.reported).collect()).await {
                eprintln!("the end of split work could not be reported: {e:#}");
            }
        }
    }
}

/// git can take seconds on a large project.
async fn try_again(st: &Arc<ServerState>, sid: &str) {
    let (store, cfg, id) = (st.app.store.clone(), st.app.cfg(), sid.to_string());
    let made = tokio::task::spawn_blocking(move || pieces::tries::start_over(&store, &cfg, &id)).await.map_err(anyhow::Error::from).and_then(|made| made);
    if let Err(e) = made {
        if let Err(e) = pieces::tries::give_up(&st.app.store, sid, &format!("{e:#}")) {
            eprintln!("a try that could not start was not recorded: {e:#}");
        }
    }
}

async fn clear_failed(st: &Arc<ServerState>, ended: &[Piece]) {
    let (st, ended) = (st.clone(), ended.iter().filter(|p| !p.reported && p.tries.is_some()).cloned().collect::<Vec<_>>());
    if !ended.is_empty() {
        let _ = tokio::task::spawn_blocking(move || ended.iter().for_each(|p| pieces::tries::clear_failed(&st.app.store, p, |id| copies::busy(&st, id)))).await;
    }
}

/// False when its conversation is busy, or the piece is not waiting any more.
fn begin(st: &Arc<ServerState>, p: &Piece) -> Result<bool> {
    let store = &st.app.store;
    let mut running = st.running.lock().unwrap_or_else(|e| e.into_inner());
    if running.contains_key(&p.session_id) {
        return Ok(false);
    }
    let session = Session::load(store, &p.session_id)?;
    let mut message = None;
    pieces::change(store, &p.session_id, |p| {
        if p.stage == Stage::Waiting {
            p.stage = Stage::Working;
            p.rounds += 1;
            message = Some(std::mem::take(&mut p.next));
        }
    })?;
    let Some(message) = message else { return Ok(false) };
    st.pieces.lock().unwrap_or_else(|e| e.into_inner()).insert(p.session_id.clone());
    super::chat::begin(st, &mut running, session, message, Turn::Piece, None);
    Ok(true)
}

/// The piece's reply has ended and its conversation is not free yet.
pub(super) fn ended(st: &ServerState, sid: &str, outcome: std::result::Result<(), String>) {
    st.pieces.lock().unwrap_or_else(|e| e.into_inner()).remove(sid);
    // An approval nobody gave in time is parked, and the reply goes on without it.
    let parked = st.app.store.pending_approvals().unwrap_or_default().iter().any(|a| a.session_id == sid);
    let done = pieces::change(&st.app.store, sid, |p| {
        if p.stage != Stage::Working {
            return;
        }
        match outcome {
            Ok(()) if !parked && pieces::tries::wants_another(&st.app.store, p) => {
                p.stage = Stage::Waiting;
                if let Some(tries) = p.tries.as_mut() {
                    tries.again = true;
                }
            }
            Ok(()) => p.stage = Stage::Done,
            Err(e) => {
                p.stage = Stage::Stopped;
                p.note = format!("Its reply failed: {}", crate::util::preview(&e, 300));
            }
        }
        if parked {
            p.note = format!("{} A step in it still waits for the user's approval.", p.note).trim().into();
        }
    });
    if let Err(e) = done {
        eprintln!("the end of a piece of work was not saved: {e:#}");
    }
}

/// Tell the owner, and give the conversation its turn. While it is busy, the next look tries again.
async fn report(st: &Arc<ServerState>, parent: &str, ended: Vec<Piece>) -> Result<()> {
    if copies::busy(st, parent) {
        return Ok(());
    }
    let (store, these) = (st.app.store.clone(), ended.clone());
    let (text, outside) = tokio::task::spawn_blocking(move || pieces::report(&store, &these)).await??;
    let store = &st.app.store;
    // With a model Heron may not use on its own, the owner's next message there finds it all.
    let held = st.app.blocks_unattended_model(false);
    if !held {
        let mut running = st.running.lock().unwrap_or_else(|e| e.into_inner());
        if running.contains_key(parent) {
            return Ok(());
        }
        if outside {
            // Marked before the conversation is read, so the reply runs under the rules for outside content.
            store.kv_set(&format!("tainted:{parent}"), "1")?;
        }
        let session = Session::load(store, parent)?;
        mark_reported(st, &ended)?;
        let message = format!(
            "[system notice] The pieces of work you split off have ended. This is not from the user. Tell the user in a few lines where the whole job stands: what is ready to look at, what failed or needs a decision, and in which order to bring the pieces in. Their changes are in their own copies, which the user reviews and brings in under Copies. If a piece needs more work, use work_message.\n\n{text}"
        );
        super::chat::begin(st, &mut running, session, message, Turn::Report, None);
    } else {
        mark_reported(st, &ended)?;
    }
    let title = format!("Work ended: {}", crate::util::preview(&st.app.store.session_title(parent), 80));
    let count = |stage| ended.iter().filter(|p| p.stage == stage).count();
    let note = match (count(Stage::Done), count(Stage::Stopped)) {
        (done, 0) => format!("{done} finished. Look at the changes under Copies."),
        (done, stopped) => format!("{done} finished and {stopped} stopped. The conversation says why."),
    };
    let failing = ended.iter().filter(|p| p.stage == Stage::Done && p.tries.is_some() && !pieces::tries::passed(store, p)).count();
    let note = if failing > 0 { format!("{note} {failing} did not pass your check.") } else { note };
    let note = if held { format!("{note} Ask there how it went: Heron may not use your model on its own.") } else { note };
    let _ = store.add_inbox(&title, &note);
    st.app.notify(&st.app.cfg(), &title, &note, crate::brief::NoticeKind::Other, crate::alerts::priority_of(&title));
    Ok(())
}

fn mark_reported(st: &ServerState, ended: &[Piece]) -> Result<()> {
    for p in ended {
        pieces::change(&st.app.store, &p.session_id, |p| p.reported = true)?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use futures_util::FutureExt;

    #[tokio::test]
    async fn split_work_waits_for_ownership_and_resume_then_checks_at_once() {
        for resume in [true, false] {
            let (_dir, app, _) = crate::bot_channel::tests::app_with(vec![]).await;
            let st = ServerState::new(app.clone(), String::new(), true, crate::oauth::ProviderHttp::Live);
            if resume {
                assert!(app.own_background_work());
                app.set_paused(true);
            }
            app.store.kv_set("piece:old", r#"{"session_id":"old","parent":"gone","n":1,"title":"Old","stage":"working"}"#).unwrap();
            let stage = || pieces::of(&app.store, "old").unwrap().unwrap().stage;
            let weak = Arc::downgrade(&st);
            let task = watch(weak.clone(), app.idle_wake.clone());
            tokio::pin!(task);
            assert!(task.as_mut().now_or_never().is_none());
            assert_eq!(stage(), Stage::Working);
            if resume {
                app.set_paused(false);
            } else {
                assert!(app.own_background_work());
            }
            assert!(task.as_mut().now_or_never().is_none());
            assert_eq!(stage(), Stage::Stopped);
            drop(st);
            assert!(weak.upgrade().is_none(), "sleep must not keep the server alive");
        }
    }
}

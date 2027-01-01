//! Follow-ups: the list, a drafted nudge, and starting on something the owner promised. Nothing here sends.

use super::*;
use crate::followups::{self, FollowUp, Settings, Side, State as Standing};

fn failed(e: anyhow::Error) -> super::ApiError {
    if e.downcast_ref::<crate::risk_notice::RiskNoticeNotAccepted>().is_some() {
        return super::ApiError(StatusCode::PRECONDITION_REQUIRED, "risk_notice_not_accepted".into());
    }
    let msg = format!("{e:#}");
    if msg == "unknown_follow_up" {
        return super::ApiError(StatusCode::NOT_FOUND, "That follow-up is gone.".into());
    }
    super::bad(&msg)
}

fn row(f: &FollowUp, wait_days: u8, now: i64) -> Value {
    json!({
        "id": f.id, "side": f.side, "maybe_me": f.maybe_me, "kind": f.kind, "who": f.who, "address": f.address, "what": f.what, "quote": f.quote, "due": f.due,
        "place": f.place, "call": f.from_call().then_some(&f.reference), "at": f.at, "state": f.state, "is_due": f.state == Standing::Open && f.due_at(wait_days) <= now,
        "quiet_until": f.quiet_until.filter(|t| *t > now), "draft": f.draft, "session_id": (!f.session.is_empty()).then_some(&f.session),
    })
}

fn one(st: &super::ServerState, f: &FollowUp) -> super::ApiResult {
    Ok(Json(row(f, followups::settings(&st.app.store).wait_days, crate::util::now_ts())))
}

/// Open rows, what closed lately, the settings, and whether there is sent mail to read.
async fn list(State(st): super::S) -> super::ApiResult {
    let (store, cfg, now) = (&st.app.store, st.app.cfg(), crate::util::now_ts());
    let s = followups::settings(store);
    let all = followups::list(store);
    let open: Vec<Value> = all.iter().filter(|f| f.state == Standing::Open).map(|f| row(f, s.wait_days, now)).collect();
    let closed: Vec<Value> = all.iter().filter(|f| matches!(f.state, Standing::Answered | Standing::Done)).take(20).map(|f| row(f, s.wait_days, now)).collect();
    let can_read = cfg.sources.email.is_some() || crate::oauth::Provider::ALL.into_iter().any(|p| crate::oauth::connected_accounts(&cfg, p).is_ok_and(|a| !a.is_empty()));
    let (looked_at, note) = followups::run::status(store);
    Ok(Json(json!({"open": open, "closed": closed, "me": followups::my_names(store), "mail": s.mail, "wait_days": s.wait_days, "can_read_mail": can_read, "has_mail": followups::has_mail(store), "looked_at": looked_at, "note": note})))
}

#[derive(Deserialize)]
struct Change {
    /// Remove what came from mail. Only with the switch off.
    #[serde(default)]
    forget_mail: bool,
    mail: Option<bool>,
    wait_days: Option<u8>,
}

async fn set(State(st): super::S, Json(b): Json<Change>) -> super::ApiResult {
    let store = &st.app.store;
    let was = followups::settings(store);
    let now = Settings { mail: b.mail.unwrap_or(was.mail), wait_days: b.wait_days.unwrap_or(was.wait_days) };
    if b.forget_mail && now.mail {
        return Err(super::bad("Turn off the mail switch first."));
    }
    followups::save_settings(store, &now).map_err(failed)?;
    if now.mail != was.mail {
        store.audit("follow_ups", "follow_ups.mail", if now.mail { "on" } else { "off" }, "user-local", "");
        followups::run::look_soon(store)?;
    }
    if b.forget_mail {
        followups::forget_mail(store)?;
        store.audit("follow_ups", "follow_ups.forget_mail", "", "user-local", "");
    }
    list(State(st)).await
}

#[derive(Deserialize)]
struct Me {
    /// The call it is about.
    call: String,
    name: String,
    me: bool,
}

async fn set_me(State(st): super::S, Json(b): Json<Me>) -> super::ApiResult {
    followups::set_me(&st.app.store, &b.call, &b.name, b.me).map_err(failed)?;
    list(State(st)).await
}

#[derive(Deserialize)]
struct Close {
    /// `done`, or `dropped` when it never was one.
    state: Standing,
}

async fn close(State(st): super::S, Path(id): Path<String>, Json(b): Json<Close>) -> super::ApiResult {
    if b.state == Standing::Answered {
        return Err(super::bad("Only Heron marks a mail as answered."));
    }
    one(&st, &followups::close(&st.app.store, &id, b.state).map_err(failed)?)
}

#[derive(Deserialize)]
struct Later {
    days: u8,
}

async fn later(State(st): super::S, Path(id): Path<String>, Json(b): Json<Later>) -> super::ApiResult {
    one(&st, &followups::later(&st.app.store, &id, b.days, crate::util::now_ts()).map_err(failed)?)
}

async fn draft(State(st): super::S, Path(id): Path<String>) -> super::ApiResult {
    one(&st, &st.app.draft_nudge(&id).await.map_err(failed)?)
}

/// The owner's yes to start. Pressed twice, it opens the conversation that is already there.
async fn start(State(st): super::S, Path(id): Path<String>) -> super::ApiResult {
    let store = &st.app.store;
    crate::risk_notice::check(store).map_err(|e| failed(e.into()))?;
    let f = followups::get(store, &id).map_err(failed)?;
    if !f.session.is_empty() && store.session_origin(&f.session).is_some() {
        return Ok(Json(json!({"session_id": f.session, "run_id": Value::Null})));
    }
    if f.side != Side::Mine || f.state != Standing::Open {
        return Err(super::bad("Heron starts only on what you promised yourself."));
    }
    // The card for the same promise is answered by this press.
    let card = store.list_cards(true, 200)?.into_iter().find(|c| followups::card_for(c) == Some(id.as_str()));
    let item = followups::run::evidence(&f);
    let session = super::cards::outside_session(store, &followups::run::card_title(&f))?;
    let sid = session.id.clone();
    // Two presses at once: the first one's conversation is the one that works on it.
    let claimed = followups::change(store, &id, |now| {
        if now.session == f.session {
            now.session = sid.clone();
        }
    })
    .map_err(failed)?;
    if claimed.session != sid {
        store.delete_session(&sid)?;
        return Ok(Json(json!({"session_id": claimed.session, "run_id": Value::Null})));
    }
    if let Some(card) = card {
        store.answer_card(card.id, "approved", None, Some(&sid))?;
    }
    store.audit(&sid, "follow_ups.start", &id, "user-local", "");
    let run_id = super::cards::start_run(&st, session, crate::proactive::Kind::KeepPromise.run_prompt(&[&item]));
    Ok(Json(json!({"session_id": sid, "run_id": run_id})))
}

pub(super) fn routes() -> Router<Arc<super::ServerState>> {
    Router::new()
        .route("/follow-ups", get(list).post(set))
        .route("/follow-ups/me", post(set_me))
        .route("/follow-ups/{id}/close", post(close))
        .route("/follow-ups/{id}/later", post(later))
        .route("/follow-ups/{id}/draft", post(draft))
        .route("/follow-ups/{id}/start", post(start))
}

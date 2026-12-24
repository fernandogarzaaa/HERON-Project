//! Second opinions ([`crate::opinion`]): what one would cost, starting and watching it, and taking the
//! comparison into a conversation.

use super::*;
use crate::llm::Message;
use crate::opinion::{Ask, Opinion, Runner, Stage};

/// The one that is running. Several at once would add up to costs nobody was shown.
#[derive(Default)]
pub(super) struct Running(Mutex<Option<(String, tokio::task::JoinHandle<()>)>>);

impl Running {
    fn is(&self, id: &str) -> bool {
        self.0.lock().unwrap().as_ref().is_some_and(|(running, task)| running == id && !task.is_finished())
    }
}

fn failed(e: anyhow::Error) -> super::ApiError {
    match e.to_string().as_str() {
        "unknown_agent" => super::ApiError(StatusCode::NOT_FOUND, "That agent is not on this computer.".into()),
        "unknown_account" => super::ApiError(StatusCode::NOT_FOUND, "That account is not on this computer.".into()),
        other => super::bad(other),
    }
}

fn find(st: &super::ServerState, id: &str) -> std::result::Result<Opinion, super::ApiError> {
    let mut o = crate::opinion::get(&st.app.store, id)?.ok_or_else(|| super::ApiError(StatusCode::NOT_FOUND, "That second opinion is not here any more.".into()))?;
    // A Heron that quit leaves it half done.
    if !o.stage.is_over() && !st.opinions.is(id) {
        // It may have ended between the two looks.
        o = crate::opinion::get(&st.app.store, id)?.unwrap_or(o);
        if !o.stage.is_over() {
            o.stage = Stage::Stopped;
        }
    }
    Ok(o)
}

/// Who would take part (Heron's choice when the owner named nobody), and what it would cost at most, before anything is asked.
async fn plan(State(st): super::S, Json(ask): Json<Ask>) -> super::ApiResult {
    let (cfg, store) = (st.app.cfg(), &st.app.store);
    let o = crate::opinion::prepare(&cfg, store, &ask, false).map_err(failed)?;
    let forecast = crate::opinion::forecast(&cfg, store, &o, o.rounds)?;
    let voices: Vec<Value> = o.voices.iter().map(|v| json!({"name": v.name, "agent": v.agent, "account": v.account, "model": v.model, "given": v.given})).collect();
    Ok(Json(json!({"question": o.question, "voices": voices, "rounds": o.rounds, "forecast": forecast, "same_model": crate::opinion::same_model(&o)})))
}

async fn start(State(st): super::S, Json(ask): Json<Ask>) -> std::result::Result<(StatusCode, Json<Value>), super::ApiError> {
    if crate::risk_notice::blocks(&st.app.store) {
        return Err(super::ApiError(StatusCode::PRECONDITION_REQUIRED, "risk_notice_not_accepted".into()));
    }
    let (cfg, store) = (st.app.cfg(), &st.app.store);
    let mut o = crate::opinion::prepare(&cfg, store, &ask, true).map_err(failed)?;
    if let Some(why) = crate::opinion::forecast(&cfg, store, &o, o.rounds)?.blocked {
        return Err(super::bad(&why));
    }
    let mut running = st.opinions.0.lock().unwrap();
    if running.as_ref().is_some_and(|(_, task)| !task.is_finished()) {
        return Err(super::ApiError(StatusCode::CONFLICT, "Another second opinion is still going. Wait for it, or stop it.".into()));
    }
    crate::opinion::begin(store, &o)?;
    store.audit(o.session.as_deref().unwrap_or_default(), "opinion.start", &o.voices.iter().map(|v| v.name.as_str()).collect::<Vec<_>>().join(", "), "user-local", "");
    let shown = json!(o.shown());
    let (id, app) = (o.id.clone(), st.app.clone());
    let task = tokio::spawn(async move {
        let runner = Runner { cfg: &cfg, store: &app.store, main: app.llm.clone() };
        if let Err(e) = runner.run(&mut o).await {
            eprintln!("a second opinion could not be saved: {e:#}");
        }
    });
    *running = Some((id, task));
    Ok((StatusCode::CREATED, Json(shown)))
}

async fn all(State(st): super::S) -> super::ApiResult {
    let mut out = vec![];
    for o in crate::opinion::list(&st.app.store)? {
        let stage = if o.stage.is_over() || st.opinions.is(&o.id) { o.stage } else { Stage::Stopped };
        let differ = o.comparison.as_ref().map(|c| c.differ.len());
        out.push(json!({"id": o.id, "at": o.at, "question": crate::util::preview(&o.question, 200), "session": o.session, "stage": stage, "voices": o.voices.iter().map(|v| &v.name).collect::<Vec<_>>(), "differ": differ}));
    }
    Ok(Json(json!({"opinions": out})))
}

async fn one(State(st): super::S, Path(id): Path<String>) -> super::ApiResult {
    Ok(Json(json!(find(&st, &id)?.shown())))
}

/// Stop it. What was said so far stays.
async fn stop(State(st): super::S, Path(id): Path<String>) -> super::ApiResult {
    halt(&st, &id).await?;
    one(State(st), Path(id)).await
}

async fn halt(st: &super::ServerState, id: &str) -> Result<()> {
    let task = st.opinions.0.lock().unwrap().take_if(|(running, _)| running == id);
    let Some((_, task)) = task else { return Ok(()) };
    task.abort();
    let _ = task.await;
    if let Some(mut o) = crate::opinion::get(&st.app.store, id)?.filter(|o| !o.stage.is_over()) {
        o.stage = Stage::Stopped;
        o.save(&st.app.store)?;
    }
    Ok(())
}

async fn remove(State(st): super::S, Path(id): Path<String>) -> super::ApiResult {
    halt(&st, &id).await?;
    Ok(Json(json!({"ok": st.app.store.delete_opinion(&id)?})))
}

/// Put the comparison into the conversation it is about, or a new one, so the owner can go on from it
/// with Heron. Once: asking again only says where it is.
async fn to_chat(State(st): super::S, Path(id): Path<String>) -> super::ApiResult {
    let mut o = find(&st, &id)?;
    let Some(text) = o.as_message() else { return Err(super::bad("There is no comparison to talk about yet.")) };
    let store = &st.app.store;
    if let Some(chat) = o.chat.as_deref().filter(|c| store.session_exists(c)) {
        return Ok(Json(json!({"session_id": chat})));
    }
    // Under the lock, so no reply starts in the conversation between looking and writing.
    let running = st.running.lock().unwrap();
    let chat = match &o.session {
        Some(chat) if running.contains_key(chat) => return Err(super::ApiError(StatusCode::CONFLICT, "Heron is still replying in that conversation. Try again when it is done.".into())),
        Some(chat) => chat.clone(),
        None => {
            let chat = crate::agent::Session::create(store, &crate::util::preview(&o.question, 60))?.id;
            store.append_message(&chat, &Message::user(&o.question))?;
            chat
        }
    };
    store.append_message(&chat, &Message::assistant(text))?;
    o.chat = Some(chat.clone());
    o.save(store)?;
    Ok(Json(json!({"session_id": chat})))
}

pub(super) fn routes() -> Router<Arc<super::ServerState>> {
    Router::new()
        .route("/opinions", get(all).post(start))
        .route("/opinions/plan", post(plan))
        .route("/opinions/{id}", get(one).delete(remove))
        .route("/opinions/{id}/stop", post(stop))
        .route("/opinions/{id}/chat", post(to_chat))
}

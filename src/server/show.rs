//! Show Heron once (`crate::show`): the recording, the steps, the practice run and what was learned.
//! A phone can't reach these routes (`auth.rs`).

use super::cards::start_run;
use super::*;
use crate::agent::Origin;
use crate::llm::{ChatRequest, Llm as _, Message};
use crate::show::{self, Action, Draft, Plan};
use std::collections::{BTreeMap, BTreeSet};

/// One change to the recording at a time. Never held across the model call.
static CHANGE: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());

fn conflict(why: &str) -> ApiError {
    ApiError(StatusCode::CONFLICT, why.into())
}

fn draft(st: &ServerState) -> std::result::Result<Draft, ApiError> {
    Draft::load(&st.app.cfg().home, crate::util::now_ts())?.ok_or_else(|| ApiError(StatusCode::NOT_FOUND, "That recording is no longer here.".into()))
}

/// Refuse what was decided about another recording, or about this one as it was before. An app that
/// does not say what it showed is taken at its word.
fn reviewed(d: &Draft, seen: &Value) -> std::result::Result<(), ApiError> {
    if !seen.is_null() && seen.as_str() != Some(d.revision()?.as_str()) {
        return Err(conflict("The recording has changed since you looked at it. Check it again."));
    }
    Ok(())
}

fn allowed(st: &ServerState) -> std::result::Result<(), ApiError> {
    if crate::risk_notice::blocks(&st.app.store) {
        return Err(ApiError(StatusCode::PRECONDITION_REQUIRED, "risk_notice_not_accepted".into()));
    }
    Ok(())
}

/// How the practice run stands: none, running, or done once Heron has answered.
fn practice(st: &ServerState, d: &Draft) -> &'static str {
    let Some(sid) = d.practice.as_deref() else { return "none" };
    if st.running.lock().unwrap().contains_key(sid) {
        return "running";
    }
    let answered = st.app.store.load_messages(sid).is_ok_and(|all| all.iter().any(|m| m.role == "assistant"));
    if answered { "done" } else { "none" }
}

fn view(st: &ServerState) -> ApiResult {
    let cfg = st.app.cfg();
    let d = Draft::load(&cfg.home, crate::util::now_ts())?;
    let recording = d.map(|d| anyhow::Ok(json!({
        "id": d.id, "revision": d.revision()?, "name": d.name, "at": d.at, "until": d.at + show::KEEP_SECS, "lines": d.lines, "plan": d.plan,
        "practice": practice(st, &d), "practice_session": d.practice,
    }))).transpose()?;
    // A skill deleted in Settings is a task forgotten.
    let here: BTreeSet<String> = crate::skills::load_all(&cfg.skills_dir()).into_iter().map(|s| s.name).collect();
    let learned: Vec<_> = show::learned(&st.app.store).into_iter().filter(|t| here.contains(&t.skill)).collect();
    Ok(Json(json!({"recording": recording, "learned": learned, "max_minutes": show::MAX_MINUTES})))
}

async fn get_show(State(st): super::S) -> ApiResult {
    view(&st)
}

/// The recording, sent once when the owner pressed Stop. It replaces one that was never saved.
async fn record(State(st): super::S, Json(b): Json<Value>) -> ApiResult {
    let actions: Vec<Action> = serde_json::from_value(b["actions"].clone()).map_err(|_| bad("actions must be a list of actions."))?;
    if actions.len() > show::MAX_ACTIONS {
        return Err(bad("That was too long for one task. Show a shorter part of it."));
    }
    let _one = CHANGE.lock().await;
    let lines = show::lines(&super::observe::exclusions(&st.app.store)?, &actions);
    let d = Draft::new(b["name"].as_str().unwrap_or(""), lines, crate::util::now_ts()).map_err(|e| bad(&e.to_string()))?;
    d.save(&st.app.cfg().home)?;
    view(&st)
}

async fn discard(State(st): super::S, Query(q): Query<BTreeMap<String, String>>) -> ApiResult {
    let _one = CHANGE.lock().await;
    let home = st.app.cfg().home.clone();
    if let (Some(seen), Some(d)) = (q.get("revision"), Draft::load(&home, crate::util::now_ts())?) {
        reviewed(&d, &json!(seen))?;
    }
    show::discard(&home)?;
    view(&st)
}

/// The owner checked the lines: the ones left out are deleted, and the model writes the steps from the rest.
async fn steps(State(st): super::S, Json(b): Json<Value>) -> ApiResult {
    allowed(&st)?;
    let keep: BTreeSet<usize> = serde_json::from_value(b["keep"].clone()).map_err(|_| bad("keep must be a list of line numbers."))?;
    let home = st.app.cfg().home.clone();
    let kept = {
        let _one = CHANGE.lock().await;
        let mut d = draft(&st)?;
        reviewed(&d, &b["revision"])?;
        d.keep(&keep).map_err(|e| bad(&e.to_string()))?;
        d.save(&home)?;
        d
    };
    let req = ChatRequest { messages: vec![Message::user(show::prompt(&kept))], tools: vec![], model: None, max_tokens: Some(4_000) };
    let reply = st.app.llm.chat(req, &|_| {}).await?;
    let plan = show::read_plan(reply.message.text(), &kept).map_err(|e| ApiError(StatusCode::BAD_GATEWAY, e.to_string()))?;
    let _one = CHANGE.lock().await;
    // Discarded, or shown again, while the model was writing.
    if draft(&st)? != kept {
        return Err(conflict("The recording changed while the steps were being written."));
    }
    Draft { plan: Some(plan), ..kept }.save(&home)?;
    view(&st)
}

/// Do the steps once, as the owner left them. The conversation counts as outside content, so every change in it asks.
async fn practise(State(st): super::S, Json(b): Json<Value>) -> ApiResult {
    allowed(&st)?;
    let seen = b["revision"].clone();
    let plan: Plan = serde_json::from_value(b).map_err(|_| bad("These steps can't be read."))?;
    let plan = show::checked(plan).map_err(|e| bad(&e.to_string()))?;
    let _one = CHANGE.lock().await;
    let mut d = draft(&st)?;
    reviewed(&d, &seen)?;
    if d.plan.is_none() {
        return Err(conflict("Write the steps first."));
    }
    if practice(&st, &d) == "running" {
        return Err(conflict("The practice run is still going."));
    }
    let store = &st.app.store;
    let session = Session::create_with_origin(store, &format!("Practice: {}", d.name), Origin::User)?;
    store.kv_set(&format!("tainted:{}", session.id), "1")?;
    session.tainted.store(true, std::sync::atomic::Ordering::SeqCst);
    let sid = session.id.clone();
    let brief = show::practice_prompt(&d, &plan);
    d.plan = Some(plan);
    d.practice = Some(sid.clone());
    d.save(&st.app.cfg().home)?;
    let run_id = start_run(&st, session, brief);
    Ok(Json(json!({"session_id": sid, "run_id": run_id, "revision": d.revision()?})))
}

/// The owner says the practice run worked.
async fn save(State(st): super::S, body: axum::body::Bytes) -> ApiResult {
    // An older app sends nothing here.
    let seen: Value = if body.is_empty() { Value::Null } else { serde_json::from_slice(&body).map_err(|_| bad("This request can't be read."))? };
    let _one = CHANGE.lock().await;
    let d = draft(&st)?;
    reviewed(&d, &seen["revision"])?;
    match practice(&st, &d) {
        "done" => {}
        "running" => return Err(conflict("The practice run is still going.")),
        _ => return Err(conflict("Do a practice run first.")),
    }
    show::save(&st.app.store, &st.app.cfg(), &d, crate::util::now_ts())?;
    view(&st)
}

async fn repeat(State(st): super::S, Path(skill): Path<String>, Json(b): Json<Value>) -> ApiResult {
    allowed(&st)?;
    let values: BTreeMap<String, String> = match b.get("values") {
        None | Some(Value::Null) => BTreeMap::new(),
        Some(v) => serde_json::from_value(v.clone()).map_err(|_| bad("values must be words by name."))?,
    };
    let task = show::learned(&st.app.store).into_iter().find(|t| t.skill == skill).ok_or_else(unknown)?;
    let session = Session::create_with_origin(&st.app.store, &task.name, Origin::User)?;
    show::ask_first(&st.app.store, &session.id)?;
    let sid = session.id.clone();
    let run_id = start_run(&st, session, show::repeat_prompt(&task, &values));
    Ok(Json(json!({"session_id": sid, "run_id": run_id})))
}

async fn forget(State(st): super::S, Path(skill): Path<String>) -> ApiResult {
    if !show::forget(&st.app.store, &st.app.cfg(), &skill)? {
        return Err(unknown());
    }
    view(&st)
}

fn unknown() -> ApiError {
    ApiError(StatusCode::NOT_FOUND, "Heron hasn't learned that task.".into())
}

pub(super) fn routes() -> Router<Arc<ServerState>> {
    Router::new()
        .route("/show", get(get_show).post(record).delete(discard))
        .route("/show/steps", post(steps))
        .route("/show/practice", post(practise))
        .route("/show/save", post(save))
        .route("/show/learned/{skill}", axum::routing::delete(forget))
        .route("/show/learned/{skill}/run", post(repeat))
}

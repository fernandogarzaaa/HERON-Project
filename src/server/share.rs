//! Ready-made jobs, and jobs and bots as files (`crate::share`). For this computer only: another device can't reach these
//! routes (`auth.rs`).
//!
//! * `GET /api/shared`: the jobs here, `{ready, files, shown}`, each `{key, job}`.
//! * `POST /api/shared/run {key, values}`: start one in its own conversation, `{session_id, run_id, said, since}`. `since` is where its events start.
//! * `POST /api/shared/draft {job}` or `{bot, jobs}`: what would go in a file, `{file, removed}`. Nothing is written.
//! * `POST /api/shared/pack {file}`: the file from what the owner left of it, `{name, text, file, removed}`.
//! * `POST /api/shared/read {text}`: everything in a file, `{file, check, addresses, hidden}`, or `{automation}`.
//! * `POST /api/shared/add {text, check, name?}`: keep it, `{job}` or `{bot}`.
//! * `DELETE /api/shared/jobs/{id}`: remove a job that came from a file.

use super::chat::Turn;
use super::*;
use crate::agent::Origin;
use crate::share::{self, Kept};
use crate::show;
use std::collections::BTreeMap;

fn refused(e: anyhow::Error) -> ApiError {
    let said = e.to_string();
    let mut letters = said.chars();
    let said = letters.next().map(|c| c.to_uppercase().collect::<String>() + letters.as_str()).unwrap_or_default();
    bad(&if said.ends_with('.') { said } else { said + "." })
}

fn text<'a>(b: &'a Value, name: &str) -> &'a str {
    b[name].as_str().unwrap_or_default()
}

async fn list(State(st): super::S) -> ApiResult {
    Ok(Json(share::list(&st.app.store, &st.app.cfg())?))
}

async fn protected_run(
    State(st): super::S,
    peer: Option<axum::Extension<ConnectInfo<std::net::SocketAddr>>>,
    headers: HeaderMap,
    Json(body): Json<Value>,
) -> ApiResult {
    super::auth::owner_at_the_computer(&st, peer.map(|p| p.0), &headers)?;
    if body.get("model_policy").is_none() {
        return Err(bad("Choose an AI privacy setting for this run."));
    }
    run(State(st), Json(body)).await
}

async fn run(State(st): super::S, Json(b): Json<Value>) -> ApiResult {
    let store = &st.app.store;
    if crate::risk_notice::blocks(store) {
        return Err(ApiError(StatusCode::PRECONDITION_REQUIRED, "risk_notice_not_accepted".into()));
    }
    let values: BTreeMap<String, String> = if b["values"].is_null() { BTreeMap::new() } else { serde_json::from_value(b["values"].clone()).map_err(|_| bad("values must be words by name."))? };
    let policy = b.get("model_policy")
        .map(|value| serde_json::from_value::<crate::model_policy::ModelPolicy>(value.clone()))
        .transpose().map_err(|_| bad("Choose a valid AI privacy setting."))?.unwrap_or_default();
    let key = text(&b, "key");
    let found = share::find(store, &st.app.cfg(), key).map_err(refused)?;
    // A task the owner showed runs from its skill, as it does on its own page.
    let shown = found.skill.as_ref().and_then(|skill| show::learned(store).into_iter().find(|t| t.skill == *skill));
    let brief = match &shown {
        Some(task) => show::repeat_prompt(task, &values),
        None => share::brief(store, key, &found, &values).map_err(refused)?,
    };
    let session = Session::create_with_origin(store, &found.job.name, Origin::User)?;
    let sid = session.id.clone();
    policy.attach(store, &sid)?;
    show::ask_first(store, &sid)?;
    if found.borrowed {
        show::mark_borrowed(store, &sid)?;
        session.tainted.store(true, std::sync::atomic::Ordering::SeqCst);
    }
    if let Some(bot) = &found.bot {
        store.kv_set(&format!("session_agent:{sid}"), bot)?;
    }
    let said = brief.strip_prefix(share::MARK).unwrap_or(&brief).trim_start().to_string();
    let since = st.app.events.last_seq();
    let run_id = super::cards::start_run_as(&st, session, brief, if found.borrowed { Turn::Borrowed } else { Turn::Typed });
    Ok(Json(json!({"session_id": sid, "run_id": run_id, "said": said, "since": since})))
}

async fn draft(State(st): super::S, Json(b): Json<Value>) -> ApiResult {
    let with: Vec<String> = if b["jobs"].is_null() { vec![] } else { serde_json::from_value(b["jobs"].clone()).map_err(|_| bad("jobs must be a list of keys."))? };
    share::draft(&st.app.store, &st.app.cfg(), b["job"].as_str(), b["bot"].as_str(), &with).map(Json).map_err(refused)
}

async fn pack(Json(b): Json<Value>) -> ApiResult {
    share::pack(b["file"].clone()).map(Json).map_err(refused)
}

async fn read(State(st): super::S, Json(b): Json<Value>) -> ApiResult {
    share::review(&st.app.store, text(&b, "text")).map(Json).map_err(refused)
}

async fn add(State(st): super::S, Json(b): Json<Value>) -> ApiResult {
    match share::add(&st.app.store, text(&b, "text"), text(&b, "check"), b["name"].as_str(), crate::util::now_ts()) {
        Ok(Kept::Job(id)) => Ok(Json(json!({"job": format!("file:{id}")}))),
        Ok(Kept::Bot(agent)) => Ok(Json(json!({"bot": super::agents::agent_json(&st, &agent)}))),
        Err(e) if e.to_string() == "name_taken" => Err(ApiError(StatusCode::CONFLICT, "You already have a bot with that name. Give this one another name.".into())),
        Err(e) if e.to_string().starts_with("bad_agent") || e.to_string().starts_with("heron is") => Err(ApiError(StatusCode::CONFLICT, "This bot's name can't be used here. Give it another name.".into())),
        Err(e) => Err(refused(e)),
    }
}

async fn remove(State(st): super::S, Path(id): Path<String>) -> ApiResult {
    if !share::remove(&st.app.store, &id)? {
        return Err(ApiError(StatusCode::NOT_FOUND, "That job is not here any more.".into()));
    }
    list(State(st)).await
}

pub(super) fn routes() -> Router<Arc<ServerState>> {
    Router::new()
        .route("/shared", get(list))
        .route("/shared/run", post(run))
        .route("/shared/run-with-policy", post(protected_run))
        .route("/shared/draft", post(draft))
        .route("/shared/pack", post(pack))
        .route("/shared/read", post(read))
        .route("/shared/add", post(add))
        .route("/shared/jobs/{id}", axum::routing::delete(remove))
}

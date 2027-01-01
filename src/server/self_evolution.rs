//! Evolution and Memory timeline, consolidation and distillation proposals.
//! Listing is available to the Mac. Approving, rejecting, or rolling back is only at this computer.

use super::*;
use crate::self_evolution::{self, persist};

pub(super) fn routes() -> Router<Arc<super::ServerState>> {
    Router::new()
        .route("/evolution/timeline", get(timeline))
        .route("/memory/timeline", get(timeline))
        .route("/evolution/proposals", get(list_proposals))
        .route("/evolution/proposals/{id}", get(get_proposal))
        .route("/evolution/proposals/{id}/approve", post(approve_proposal))
        .route("/evolution/proposals/{id}/reject", post(reject_proposal))
        .route("/evolution/revisions", get(list_revisions))
        .route("/evolution/revisions/{id}", get(get_revision))
        .route("/evolution/revisions/{id}/rollback", post(rollback_revision))
        .route("/evolution/scorecards", get(list_scorecards))
        .route("/evolution/scorecards/{name}", get(get_scorecard))
        .route("/evolution/idle-pass", post(run_idle_pass))
        .route("/evolution/consolidate", post(run_consolidate))
        .route("/evolution/distill", post(run_distill))
}

pub(super) fn phone_routes() -> Router<Arc<super::ServerState>> {
    Router::new()
        .route("/evolution/timeline", get(timeline))
        .route("/memory/timeline", get(timeline))
        .route("/evolution/proposals", get(list_proposals))
        .route("/evolution/proposals/{id}", get(get_proposal))
        .route("/evolution/revisions", get(list_revisions))
        .route("/evolution/revisions/{id}", get(get_revision))
        .route("/evolution/scorecards", get(list_scorecards))
        .route("/evolution/scorecards/{name}", get(get_scorecard))
}

async fn timeline(State(st): super::S) -> super::ApiResult {
    Ok(Json(json!({ "items": self_evolution::timeline::list(&st.app.store)? })))
}

async fn list_proposals(State(st): super::S) -> super::ApiResult {
    Ok(Json(json!({
        "memory": persist::list_memory_proposals(&st.app.store)?,
        "skills": persist::list_skill_proposals(&st.app.store)?,
    })))
}

async fn get_proposal(State(st): super::S, Path(id): Path<String>) -> super::ApiResult {
    if let Some(proposal) = persist::get_memory_proposal(&st.app.store, &id)? {
        return Ok(Json(json!({ "kind": "memory", "proposal": proposal })));
    }
    if let Some(proposal) = persist::get_skill_proposal(&st.app.store, &id)? {
        return Ok(Json(json!({ "kind": "skill", "proposal": proposal })));
    }
    Err(super::ApiError(StatusCode::NOT_FOUND, "That proposal does not exist.".into()))
}

async fn approve_proposal(
    State(st): super::S,
    peer: Option<axum::Extension<ConnectInfo<std::net::SocketAddr>>>,
    headers: HeaderMap,
    Path(id): Path<String>,
    Json(body): Json<Value>,
) -> super::ApiResult {
    owner_at_the_computer(&st, peer, &headers)?;
    if persist::get_memory_proposal(&st.app.store, &id)?.is_some() {
        let keep = match body.get("keep_id") {
            None | Some(Value::Null) => None,
            Some(value) => Some(value.as_i64().ok_or_else(|| super::bad("Choose a memory from this proposal."))?),
        };
        let proposal = self_evolution::approve_memory(&st.app.store, &id, keep)?;
        super::memory::memory_changed(&st);
        return Ok(Json(json!({ "kind": "memory", "proposal": proposal })));
    }
    if persist::get_skill_proposal(&st.app.store, &id)?.is_some() {
        let proposal = self_evolution::approve_skill(&st.app.store, st.app.cfg().as_ref(), &id)?;
        super::memory::memory_changed(&st);
        return Ok(Json(json!({ "kind": "skill", "proposal": proposal })));
    }
    Err(super::ApiError(StatusCode::NOT_FOUND, "That proposal does not exist.".into()))
}

async fn reject_proposal(
    State(st): super::S,
    peer: Option<axum::Extension<ConnectInfo<std::net::SocketAddr>>>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> super::ApiResult {
    owner_at_the_computer(&st, peer, &headers)?;
    if persist::get_memory_proposal(&st.app.store, &id)?.is_some() {
        let proposal = self_evolution::reject_memory(&st.app.store, &id)?;
        super::memory::memory_changed(&st);
        return Ok(Json(json!({ "kind": "memory", "proposal": proposal })));
    }
    if persist::get_skill_proposal(&st.app.store, &id)?.is_some() {
        let proposal = self_evolution::reject_skill(&st.app.store, &id)?;
        super::memory::memory_changed(&st);
        return Ok(Json(json!({ "kind": "skill", "proposal": proposal })));
    }
    Err(super::ApiError(StatusCode::NOT_FOUND, "That proposal does not exist.".into()))
}

async fn list_revisions(State(st): super::S) -> super::ApiResult {
    Ok(Json(json!({ "revisions": persist::list_revisions(&st.app.store)? })))
}

async fn get_revision(State(st): super::S, Path(id): Path<String>) -> super::ApiResult {
    match persist::get_revision(&st.app.store, &id)? {
        Some(revision) => Ok(Json(json!({ "revision": revision }))),
        None => Err(super::ApiError(StatusCode::NOT_FOUND, "That skill revision does not exist.".into())),
    }
}

async fn rollback_revision(
    State(st): super::S,
    peer: Option<axum::Extension<ConnectInfo<std::net::SocketAddr>>>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> super::ApiResult {
    owner_at_the_computer(&st, peer, &headers)?;
    match self_evolution::rollback_revision(&st.app.store, st.app.cfg().as_ref(), &id) {
        Ok(revision) => Ok(Json(json!({ "revision": revision }))),
        Err(err) if err.to_string().contains("newer revision") => Err(super::ApiError(StatusCode::CONFLICT, err.to_string())),
        Err(err) => Err(err.into()),
    }
}

async fn list_scorecards(State(st): super::S) -> super::ApiResult {
    let cards: Vec<Value> = persist::list_scorecards(&st.app.store)?
        .into_iter()
        .map(|card| {
            let rate = card.done_check_pass_rate();
            let mut value = serde_json::to_value(&card).unwrap_or(Value::Null);
            value["done_check_pass_rate"] = json!(rate);
            value
        })
        .collect();
    Ok(Json(json!({ "scorecards": cards })))
}

async fn get_scorecard(State(st): super::S, Path(name): Path<String>) -> super::ApiResult {
    let card = persist::scorecard(&st.app.store, &name)?;
    let rate = card.done_check_pass_rate();
    let mut value = serde_json::to_value(&card).map_err(anyhow::Error::from)?;
    value["done_check_pass_rate"] = json!(rate);
    Ok(Json(value))
}

async fn run_idle_pass(
    State(st): super::S,
    peer: Option<axum::Extension<ConnectInfo<std::net::SocketAddr>>>,
    headers: HeaderMap,
) -> super::ApiResult {
    owner_at_the_computer(&st, peer, &headers)?;
    let report = self_evolution::idle_pass(&st.app.store, st.app.cfg().as_ref())?;
    Ok(Json(json!(report)))
}

async fn run_consolidate(
    State(st): super::S,
    peer: Option<axum::Extension<ConnectInfo<std::net::SocketAddr>>>,
    headers: HeaderMap,
) -> super::ApiResult {
    owner_at_the_computer(&st, peer, &headers)?;
    let proposals = self_evolution::consolidate::run(&st.app.store)?;
    Ok(Json(json!({ "proposals": proposals })))
}

async fn run_distill(
    State(st): super::S,
    peer: Option<axum::Extension<ConnectInfo<std::net::SocketAddr>>>,
    headers: HeaderMap,
) -> super::ApiResult {
    owner_at_the_computer(&st, peer, &headers)?;
    let proposals = self_evolution::distill::run(&st.app.store, st.app.cfg().as_ref())?;
    Ok(Json(json!({ "proposals": proposals })))
}

fn owner_at_the_computer(
    st: &super::ServerState,
    peer: Option<axum::Extension<ConnectInfo<std::net::SocketAddr>>>,
    headers: &HeaderMap,
) -> std::result::Result<(), super::ApiError> {
    super::auth::owner_at_the_computer(st, peer.map(|p| p.0), headers)
}

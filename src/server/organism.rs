//! Persistent organism runs.

use super::*;

pub(super) fn organism_of(app: &App) -> crate::organism::Organism {
    crate::organism::Organism::from_app(app)
}

pub(super) fn organism_result(result: std::result::Result<Value, crate::organism::OrganismError>) -> super::ApiResult {
    match result {
        Ok(value) => Ok(Json(value)),
        Err(crate::organism::OrganismError::NotFound) => Err(super::ApiError(StatusCode::NOT_FOUND, "That persistent run does not exist.".into())),
        Err(crate::organism::OrganismError::Conflict(message)) => Err(super::ApiError(StatusCode::CONFLICT, message)),
        Err(crate::organism::OrganismError::Invalid(message)) => Err(super::ApiError(StatusCode::BAD_REQUEST, message)),
        Err(crate::organism::OrganismError::Store(error)) => Err(super::ApiError(StatusCode::BAD_REQUEST, format!("{error:#}"))),
    }
}

fn owner_mutation(
    st: &super::ServerState,
    peer: Option<axum::Extension<ConnectInfo<std::net::SocketAddr>>>,
    headers: &HeaderMap,
) -> std::result::Result<(), super::ApiError> {
    super::auth::owner_at_the_computer(st, peer.map(|p| p.0), headers)
}

pub(super) async fn create_organism_run(
    State(st): super::S,
    peer: Option<axum::Extension<ConnectInfo<std::net::SocketAddr>>>,
    headers: HeaderMap,
    Json(body): Json<Value>,
) -> super::ApiResult {
    owner_mutation(&st, peer, &headers)?;
    organism_result(crate::organism::routes::create_run(&organism_of(&st.app), &body))
}

pub(super) async fn tick_organism_run(
    State(st): super::S,
    peer: Option<axum::Extension<ConnectInfo<std::net::SocketAddr>>>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> super::ApiResult {
    owner_mutation(&st, peer, &headers)?;
    organism_result(crate::organism::routes::tick(&organism_of(&st.app), &id).await)
}

pub(super) async fn drive_organism_run(
    State(st): super::S,
    peer: Option<axum::Extension<ConnectInfo<std::net::SocketAddr>>>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> super::ApiResult {
    owner_mutation(&st, peer, &headers)?;
    match crate::self_evolution::drive_run(&st.app, &id).await {
        Ok(run) => Ok(Json(json!(run))),
        Err(error) => organism_result(Err(error)),
    }
}

pub(super) async fn list_organism_runs(State(st): super::S) -> super::ApiResult {
    organism_result(crate::organism::routes::list_runs(&organism_of(&st.app)))
}

pub(super) async fn get_organism_run(State(st): super::S, Path(id): Path<String>) -> super::ApiResult {
    organism_result(crate::organism::routes::get_run(&organism_of(&st.app), &id))
}

pub(super) async fn pause_organism_run(
    State(st): super::S,
    peer: Option<axum::Extension<ConnectInfo<std::net::SocketAddr>>>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> super::ApiResult {
    owner_mutation(&st, peer, &headers)?;
    organism_result(crate::organism::routes::pause(&organism_of(&st.app), &id))
}

pub(super) async fn resume_organism_run(
    State(st): super::S,
    peer: Option<axum::Extension<ConnectInfo<std::net::SocketAddr>>>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> super::ApiResult {
    owner_mutation(&st, peer, &headers)?;
    organism_result(crate::organism::routes::resume(&organism_of(&st.app), &id))
}

pub(super) async fn cancel_organism_run(
    State(st): super::S,
    peer: Option<axum::Extension<ConnectInfo<std::net::SocketAddr>>>,
    headers: HeaderMap,
    Path(id): Path<String>,
) -> super::ApiResult {
    owner_mutation(&st, peer, &headers)?;
    organism_result(crate::organism::routes::cancel(&organism_of(&st.app), &id))
}

pub(super) async fn organism_iterations(State(st): super::S, Path(id): Path<String>) -> super::ApiResult {
    organism_result(crate::organism::routes::iterations(&organism_of(&st.app), &id))
}

pub(super) async fn handoff_organism_run(
    State(st): super::S,
    peer: Option<axum::Extension<ConnectInfo<std::net::SocketAddr>>>,
    headers: HeaderMap,
    Path(id): Path<String>,
    Json(body): Json<Value>,
) -> super::ApiResult {
    owner_mutation(&st, peer, &headers)?;
    organism_result(crate::organism::routes::handoff(&organism_of(&st.app), &id, &body).await)
}

pub(super) async fn organism_handoffs(State(st): super::S, Path(id): Path<String>) -> super::ApiResult {
    organism_result(crate::organism::routes::handoffs(&organism_of(&st.app), &id))
}

pub(super) async fn organism_pressure(State(st): super::S, Path(id): Path<String>) -> super::ApiResult {
    organism_result(crate::organism::routes::pressure(&organism_of(&st.app), &id))
}

pub(super) async fn organism_usage(
    State(st): super::S,
    peer: Option<axum::Extension<ConnectInfo<std::net::SocketAddr>>>,
    headers: HeaderMap,
    Path(id): Path<String>,
    Json(body): Json<Value>,
) -> super::ApiResult {
    owner_mutation(&st, peer, &headers)?;
    organism_result(crate::organism::routes::note_usage(&organism_of(&st.app), &id, &body).await)
}

/// Persistent runs can be started, advanced, looked at, and stopped. A tick still goes through the
/// organism's permission gate: a plan cannot approve itself, and verification decides what counts.
/// Caller-supplied step output is never written as a verified memory.
pub(super) fn routes() -> Router<Arc<super::ServerState>> {
    Router::new()
        .route("/organism/runs", get(list_organism_runs).post(create_organism_run))
        .route("/organism/runs/{id}", get(get_organism_run))
        .route("/organism/runs/{id}/tick", post(tick_organism_run))
        .route("/organism/runs/{id}/drive", post(drive_organism_run))
        .route("/organism/runs/{id}/pause", post(pause_organism_run))
        .route("/organism/runs/{id}/resume", post(resume_organism_run))
        .route("/organism/runs/{id}/cancel", post(cancel_organism_run))
        .route("/organism/runs/{id}/iterations", get(organism_iterations))
        .route("/organism/runs/{id}/handoff", post(handoff_organism_run))
        .route("/organism/runs/{id}/handoffs", get(organism_handoffs))
        .route("/organism/runs/{id}/pressure", get(organism_pressure))
        .route("/organism/runs/{id}/usage", post(organism_usage))
}

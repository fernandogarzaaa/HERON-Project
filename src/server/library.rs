use super::{ApiError, ApiResult, ServerState, S};
use crate::library::{self, Action, Query};
use axum::{
    extract::{ConnectInfo, State},
    http::{HeaderMap, StatusCode},
    routing::{get, post},
    Extension, Json, Router,
};
use std::{net::SocketAddr, sync::Arc};

type Peer = Option<Extension<ConnectInfo<SocketAddr>>>;

fn available(_: impl std::fmt::Debug) -> ApiError {
    ApiError(
        StatusCode::SERVICE_UNAVAILABLE,
        "Could not check the search index on this Mac. Check available storage and try again.".into(),
    )
}

async fn status(State(st): S, peer: Peer, headers: HeaderMap) -> ApiResult {
    super::auth::owner_at_the_computer(&st, peer.map(|p| p.0), &headers)?;
    let value = tokio::task::spawn_blocking(move || library::status(&st.app))
        .await
        .map_err(available)?
        .map_err(available)?;
    Ok(Json(value))
}

async fn change(State(st): S, peer: Peer, headers: HeaderMap, Json(action): Json<Action>) -> ApiResult {
    super::auth::owner_at_the_computer(&st, peer.map(|p| p.0), &headers)?;
    if matches!(action, Action::Enable { consent: false }) {
        return Err(super::bad("Review the search scope before turning it on."));
    }
    let page = tokio::task::spawn_blocking(move || {
        library::change(&st.app, action).map_err(|_| super::bad("Could not change Mac search. Check its current status and try again."))?;
        library::status(&st.app).map_err(available)
    })
    .await
    .map_err(available)??;
    Ok(Json(page))
}

async fn search(State(st): S, peer: Peer, headers: HeaderMap, Json(query): Json<Query>) -> ApiResult {
    super::auth::owner_at_the_computer(&st, peer.map(|p| p.0), &headers)?;
    if !query.valid() {
        return Err(super::bad("Enter up to 256 characters and ask for 1 to 40 results."));
    }
    let page = library::lookup(move || library::find(&st.app, query)).await.map_err(available)?;
    page.map(Json).ok_or_else(|| {
        ApiError(
            StatusCode::FORBIDDEN,
            "Search is off or access changed. Check Connections and try again.".into(),
        )
    })
}

pub(super) fn routes() -> Router<Arc<ServerState>> {
    Router::new()
        .route("/library", get(status).post(change))
        .route("/library/search", post(search))
}

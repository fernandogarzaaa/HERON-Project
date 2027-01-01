//! Plugins over the API (see [`crate::plugins`]). Every route is local-only.
//!
//! * `GET /api/plugins`: `{installed, offered, suggested}`.
//! * `POST /api/plugins/inspect {source, plugin?}`: a collection to choose from, or one plugin with
//!   everything it says and its `check`.
//! * `POST /api/plugins/install {source, plugin?, check}`: add exactly what was inspected.
//! * `POST /api/plugins/{id}/enabled {enabled}`, `DELETE /api/plugins/{id}`.

use super::connectors::local_connector_admin;
use super::{ApiResult, ServerState, S};
use crate::plugins;
use axum::extract::{Path, State};
use axum::http::HeaderMap;
use axum::routing::{delete, get, post};
use axum::{Json, Router};
use serde::Deserialize;
use serde_json::json;
use std::sync::Arc;

#[derive(Default, Deserialize)]
#[serde(default)]
struct Wanted {
    source: String,
    plugin: String,
    check: String,
}

async fn list(State(st): S, headers: HeaderMap) -> ApiResult {
    local_connector_admin(&st, &headers)?;
    let home = &st.app.cfg().home;
    let cards = |plugins: Vec<plugins::Plugin>| plugins.iter().map(plugins::Plugin::card).collect::<Vec<_>>();
    let (name, source) = plugins::SUGGESTED;
    Ok(Json(json!({"installed": cards(plugins::installed(home)), "offered": cards(plugins::offered(home)), "suggested": [{"name": name, "source": source}]})))
}

async fn inspect(State(st): S, headers: HeaderMap, Json(b): Json<Wanted>) -> ApiResult {
    local_connector_admin(&st, &headers)?;
    Ok(Json(plugins::inspect(&st.app.cfg().home, &b.source, &b.plugin).await?))
}

async fn install(State(st): S, headers: HeaderMap, Json(b): Json<Wanted>) -> ApiResult {
    local_connector_admin(&st, &headers)?;
    let plugin = plugins::install(&st.app.cfg().home, &b.source, &b.plugin, &b.check).await?;
    st.app.store.audit("plugins", "plugin.install", &plugin.id, "user-local", &format!("{} {}", plugin.source, plugin.commit));
    Ok(Json(plugin.card()))
}

#[derive(Deserialize)]
struct Enabled {
    enabled: bool,
}

async fn set_enabled(State(st): S, Path(id): Path<String>, headers: HeaderMap, Json(b): Json<Enabled>) -> ApiResult {
    local_connector_admin(&st, &headers)?;
    let plugin = plugins::set_enabled(&st.app.cfg().home, &id, b.enabled)?;
    st.app.store.audit("plugins", "plugin.enabled", &id, "user-local", if b.enabled { "on" } else { "off" });
    Ok(Json(plugin.card()))
}

async fn remove(State(st): S, Path(id): Path<String>, headers: HeaderMap) -> ApiResult {
    local_connector_admin(&st, &headers)?;
    plugins::remove(&st.app.cfg().home, &id)?;
    st.app.store.audit("plugins", "plugin.remove", &id, "user-local", "removed");
    Ok(Json(json!({"id": id, "removed": true})))
}

pub(super) fn routes() -> Router<Arc<ServerState>> {
    Router::new()
        .route("/plugins", get(list))
        .route("/plugins/inspect", post(inspect))
        .route("/plugins/install", post(install))
        .route("/plugins/{id}/enabled", post(set_enabled))
        .route("/plugins/{id}", delete(remove))
}

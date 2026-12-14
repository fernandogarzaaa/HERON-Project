//! The Mac app's driver routes (heron-computer-use.md §2.1), mounted under `/api` behind the
//! token check. Another device can't call them: `another_device_may_call` lists none of them.

use super::bridge::{self, ActResult, ComputerBridge};
use crate::server::ServerState;
use axum::extract::State;
use axum::http::StatusCode;
use axum::Json;
use serde::Deserialize;
use serde_json::{json, Value};
use std::sync::Arc;

type S = State<Arc<ServerState>>;

fn bridge_of(st: &ServerState) -> Option<Arc<ComputerBridge>> {
    bridge::for_home(&st.app.cfg().home)
}

/// `GET /api/computer/status`: whether the tools are on, and whether the app's driver is bound.
pub async fn status(State(st): S) -> Json<Value> {
    let cfg = st.app.cfg();
    let ready = bridge_of(&st).is_some_and(|b| b.driver_ready());
    Json(json!({"enabled": cfg.computer.enabled, "supported": cfg!(target_os = "macos"), "registered": super::tools::registered(&cfg), "driver_ready": ready}))
}

#[derive(Deserialize)]
pub struct ReadyBody {
    driver: String,
}

/// `POST /api/computer/ready {driver}`: accepted only while `/api/events?driver=<id>` is open.
pub async fn ready(State(st): S, Json(b): Json<ReadyBody>) -> StatusCode {
    match bridge_of(&st) {
        Some(bridge) if bridge.ready(&b.driver) => StatusCode::NO_CONTENT,
        Some(_) => StatusCode::CONFLICT,
        None => StatusCode::SERVICE_UNAVAILABLE,
    }
}

/// `POST /api/computer/result`: an answer for an id nobody waits on is ignored.
pub async fn result(State(st): S, Json(r): Json<ActResult>) -> StatusCode {
    if let Some(bridge) = bridge_of(&st) {
        bridge.complete(r);
    }
    StatusCode::NO_CONTENT
}

#[derive(Deserialize)]
pub struct EndBody {
    permit: String,
    #[serde(default)]
    reason: Option<String>,
}

/// `POST /api/computer/end {permit, reason}`: the owner stopped driving in the app (or any client).
pub async fn end(State(st): S, Json(b): Json<EndBody>) -> StatusCode {
    // Only `owner_stopped` may come from a client; anything else is recorded as that.
    let _ = b.reason;
    if let Some(bridge) = bridge_of(&st) {
        bridge.end_by_id(&b.permit, "owner_stopped");
    }
    StatusCode::NO_CONTENT
}

/// `GET /api/computer/pending`: requests still waiting, for an app that reconnected.
pub async fn pending(State(st): S) -> Json<Value> {
    Json(Value::Array(bridge_of(&st).map(|b| b.pending_requests()).unwrap_or_default()))
}

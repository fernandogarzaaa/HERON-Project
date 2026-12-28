//! Daily spend, soft caps, and failover telemetry for the Mac and iPhone screens.
//!
//! Reads need the launch token. Changes to caps or the failover chain stay on this computer.

use super::{bad, ApiResult, S};
use crate::provider_failover::{self, FailoverConfig};
use crate::spend_guardrails::{self, GuardrailConfig, TokenPrice};
use axum::extract::{Query, State};
use axum::http::HeaderMap;
use axum::routing::{get, post};
use axum::{Json, Router};
use serde::Deserialize;
use serde_json::json;
use std::sync::Arc;

#[derive(Deserialize)]
pub(super) struct Limit {
    #[serde(default)]
    limit: Option<usize>,
}

#[derive(Deserialize)]
pub(super) struct PriceBody {
    model: String,
    price: Option<TokenPrice>,
}

pub(super) async fn get_spend(State(st): S) -> ApiResult {
    let report = spend_guardrails::report(&st.app.store).map_err(|e| bad(&format!("{e:#}")))?;
    let cfg = spend_guardrails::config(&st.app.store).map_err(|e| bad(&format!("{e:#}")))?;
    let failover = provider_failover::config(&st.app.store).map_err(|e| bad(&format!("{e:#}")))?;
    Ok(Json(json!({
        "report": report,
        "config": cfg,
        "failover": failover,
        "allows_owner_call": spend_guardrails::allows_owner_call(report.state),
    })))
}

pub(super) async fn set_caps(State(st): S, headers: HeaderMap, Json(cfg): Json<GuardrailConfig>) -> ApiResult {
    super::connectors::local_connector_admin(&st, &headers)?;
    let saved = spend_guardrails::save_config(&st.app.store, cfg).map_err(|e| bad(&format!("{e:#}")))?;
    st.app.store.audit("spend", "spend.caps", "", "user-local", "soft caps saved");
    Ok(Json(json!(saved)))
}

pub(super) async fn set_price(State(st): S, headers: HeaderMap, Json(body): Json<PriceBody>) -> ApiResult {
    super::connectors::local_connector_admin(&st, &headers)?;
    spend_guardrails::save_price(&st.app.store, &body.model, body.price).map_err(|e| bad(&format!("{e:#}")))?;
    Ok(Json(json!({"saved": true})))
}

pub(super) async fn get_failovers(State(st): S, Query(q): Query<Limit>) -> ApiResult {
    let events = provider_failover::recent_events(&st.app.store, q.limit.unwrap_or(20)).map_err(|e| bad(&format!("{e:#}")))?;
    Ok(Json(json!({ "events": events })))
}

pub(super) async fn set_failover(State(st): S, headers: HeaderMap, Json(cfg): Json<FailoverConfig>) -> ApiResult {
    super::connectors::local_connector_admin(&st, &headers)?;
    let saved = provider_failover::save_config(&st.app.store, cfg).map_err(|e| bad(&format!("{e:#}")))?;
    st.app.store.audit("spend", "spend.failover", "", "user-local", "failover chain saved");
    Ok(Json(json!(saved)))
}

pub(super) async fn evaluate_spend(State(st): S, Json(body): Json<serde_json::Value>) -> ApiResult {
    let bot = body.get("bot_id").and_then(|v| v.as_str()).unwrap_or(crate::spending::HERON);
    let routine = body.get("routine_id").and_then(|v| v.as_str());
    let (state, usd_cap_incomplete) = spend_guardrails::evaluate_with_coverage(&st.app.store, bot, routine).map_err(|e| bad(&format!("{e:#}")))?;
    Ok(Json(json!({
        "state": state,
        "usd_cap_incomplete": usd_cap_incomplete,
        "allows_owner_call": spend_guardrails::allows_owner_call(state),
    })))
}

pub(super) fn routes() -> Router<Arc<super::ServerState>> {
    Router::new()
        .route("/spend", get(get_spend))
        .route("/spend/caps", post(set_caps))
        .route("/spend/prices", post(set_price))
        .route("/spend/evaluate", post(evaluate_spend))
        .route("/spend/failovers", get(get_failovers))
        .route("/spend/failover", post(set_failover))
}

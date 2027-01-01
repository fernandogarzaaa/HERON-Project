//! Daily spend, soft caps, and failover telemetry for the Mac and iPhone screens.
//!
//! Reads need the launch token. Changes to caps or the failover chain stay on this computer.

use super::{bad, ApiResult, S};
use crate::provider_failover::{self, FailoverConfig};
use crate::spend_guardrails::{self, GuardrailConfig, TokenPrice};
use axum::extract::{ConnectInfo, Path, Query, State};
use axum::http::HeaderMap;
use axum::routing::{get, post};
use axum::{Extension, Json, Router};
use serde::Deserialize;
use serde_json::json;
use std::net::SocketAddr;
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

/// Paid requests whose cost the provider never confirmed. Only these stay on the estimate for good.
async fn unconfirmed(State(st): S) -> ApiResult {
    Ok(Json(json!({"requests": super::paid_text::unconfirmed(&st.app.store, crate::util::now_ts())?})))
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Settled {
    at: i64,
    charged: bool,
}

/// The owner looked at the provider's bill and says whether such a request was charged.
async fn confirm(State(st): S, Path(id): Path<i64>, peer: Option<Extension<ConnectInfo<SocketAddr>>>, headers: HeaderMap, Json(b): Json<Settled>) -> ApiResult {
    super::auth::owner_at_the_computer(&st, peer.map(|p| p.0), &headers)?;
    let store = &st.app.store;
    let _idle = store.unpriced_activity.try_lock().map_err(|_| bad("Wait for the current comparison or live rehearsal to finish."))?;
    if !super::paid_text::unconfirmed(store, crate::util::now_ts())?.iter().any(|row| row["id"] == id && row["at"] == b.at) {
        return Err(bad("This request is no longer open. Check Usage."));
    }
    store.with_conn(|db| {
        let tx = db.transaction()?;
        super::paid_text::resolve(&tx, id, Some(b.at), None, b.charged)?;
        Ok(tx.commit()?)
    })?;
    store.audit("spend", "spend.confirm", &id.to_string(), "user-local", if b.charged { "charged" } else { "not charged" });
    Ok(Json(json!({"saved": true})))
}

pub(super) fn routes() -> Router<Arc<super::ServerState>> {
    Router::new()
        .route("/spend", get(get_spend))
        .route("/spend/unconfirmed", get(unconfirmed))
        .route("/spend/unconfirmed/{id}", post(confirm))
        .route("/spend/caps", post(set_caps))
        .route("/spend/prices", post(set_price))
        .route("/spend/evaluate", post(evaluate_spend))
        .route("/spend/failovers", get(get_failovers))
        .route("/spend/failover", post(set_failover))
}

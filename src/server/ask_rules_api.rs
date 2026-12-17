//! `GET/POST/DELETE /api/ask-rules` (heron-parity.md §1.10, "Ask rules"): the owner's "always ask"
//! rules, built the way `GET/DELETE /api/nevers` is. Entries are `{rule, tool, in_file}`.
//!
//! A child of `server` so it shares the router's auth layer and error type without adding to
//! `server.rs` beyond one route line.

use super::{ApiError, S};
use axum::extract::State;
use axum::http::StatusCode;
use axum::response::{IntoResponse, Response};
use axum::Json;
use serde::Deserialize;
use serde_json::json;

#[derive(Deserialize)]
pub(super) struct RuleBody {
    rule: String,
}

/// Every ask rule in force, `[{"rule", "tool", "in_file"}]`.
pub(super) async fn list_ask_rules(State(st): S) -> Json<serde_json::Value> {
    Json(json!(st.app.ask_rules_now()))
}

/// Add one ask rule. `400 {"error": "bad_rule", "message"}` for a rule that is not a valid
/// `tool:pattern` glob. Returns the list as it is now.
pub(super) async fn add_ask_rule(State(st): S, Json(b): Json<RuleBody>) -> Response {
    if let Err(why) = crate::ask_rules::check_rule(&b.rule) {
        return (StatusCode::BAD_REQUEST, Json(json!({"error": "bad_rule", "message": format!("{why:#}")}))).into_response();
    }
    if let Err(e) = st.app.add_ask_rule(&b.rule) {
        return ApiError(StatusCode::INTERNAL_SERVER_ERROR, format!("{e:#}")).into_response();
    }
    st.app.store.audit("", "ask_rule", &b.rule, "allowed", "added an ask rule");
    Json(json!(st.app.ask_rules_now())).into_response()
}

/// Remove one ask rule, exactly as written. 404 when it is not an ask rule; a never rule is never
/// lifted here. Returns the list as it is now.
pub(super) async fn remove_ask_rule(State(st): S, Json(b): Json<RuleBody>) -> Response {
    match st.app.remove_ask_rule(&b.rule) {
        Ok(true) => {
            st.app.store.audit("", "ask_rule", &b.rule, "allowed", "removed an ask rule");
            Json(json!(st.app.ask_rules_now())).into_response()
        }
        Ok(false) => ApiError(StatusCode::NOT_FOUND, "That is not an ask rule.".into()).into_response(),
        Err(e) => ApiError(StatusCode::INTERNAL_SERVER_ERROR, format!("{e:#}")).into_response(),
    }
}

//! The apps on the Plugins page (see [`crate::connect`]). Every route is local-only: another device
//! can neither see nor change what is connected.
//!
//! * `GET /api/apps`: every app HERON lists or the owner added, connected ones first.
//! * `GET /api/apps/{id}`: one app and what its tools may do.
//! * `POST /api/apps/connect {id | name, url, key?, client_id?, sign_in_at?}`: `status` is `connected`,
//!   `sign_in` (open `url` in the browser, then poll `attempt`), `needs_key` (ask for a key or a client
//!   id) or `other_site` (show `message`; to go on, send the same again with `site` as `sign_in_at`).
//! * `GET /api/apps/sign-ins/{attempt}`: `{status: waiting|connected|failed|expired, id, message}`.
//! * `POST /api/apps/{id}/settings {enabled?, lookups?}`, `POST /api/apps/{id}/tools {tool, setting}`.
//! * `POST /api/apps/{id}/accept {pin}`: the owner has seen the tools an app changed.
//! * `DELETE /api/apps/{id}`: disconnect, and forget the sign-in.
//! * `GET /api/apps/directory?q=`: the public registry, for apps HERON does not list.

use super::connectors::local_connector_admin;
use super::{bad, ApiError, ApiResult, ServerState, S};
use crate::connect::{catalog, Connection, Hub, Started};
use axum::extract::{Path, Query, RawQuery, State};
use axum::http::{header, HeaderMap, StatusCode};
use axum::response::Response;
use axum::routing::{get, post};
use axum::{Json, Router};
use serde::Deserialize;
use serde_json::{json, Value};
use std::collections::HashMap;
use std::sync::Arc;

fn hub(st: &ServerState) -> std::result::Result<Arc<Hub>, ApiError> {
    st.app.tools.apps().cloned().ok_or_else(|| ApiError(StatusCode::NOT_IMPLEMENTED, "This Heron cannot connect apps.".into()))
}

fn connected(hub: &Hub, policy: &crate::permissions::Policy, app: &Connection) -> Value {
    connected_card(hub, policy, app, &hub.operations(&app.id))
}

fn connected_card(hub: &Hub, policy: &crate::permissions::Policy, app: &Connection, operations: &[Value]) -> Value {
    let entry = app.listed();
    let mut supported = 0;
    let mut permitted = 0;
    for tool in app.tools.iter().filter(|tool| app.looks_only(tool)) {
        supported += 1;
        if policy.tool_setting(&tool.full_name) != "never" {
            permitted += 1;
        }
    }
    let state = if !app.enabled {
        "off"
    } else if hub.is_signed_out(&app.id) {
        "sign_in"
    } else {
        "connected"
    };
    json!({
        "id": app.id, "name": app.name, "about": entry.map_or_else(|| app.host(), |e| e.about.into()), "category": entry.map_or("Yours", |e| e.category), "url": app.endpoint,
        "sign_in": entry.map_or(json!("browser"), |e| json!(e.sign_in)), "key_url": entry.map_or("", |e| e.key_url), "state": state,
        "lookups_offered": app.may_offer_lookups(), "lookups": app.lookups && app.may_offer_lookups(),
        "tool_count": app.tools.len(), "lookup_count": supported, "permitted_lookup_count": permitted, "changed": hub.changed(&app.id).is_some(),
        "operation_count": operations.len(), "needs_month": operations.iter().any(|item| item["state"] == "month"),
    })
}

fn listed(entry: &catalog::Entry) -> Value {
    json!({
        "id": entry.id, "name": entry.name, "about": entry.about, "category": entry.category, "url": entry.url,
        "sign_in": entry.sign_in, "key_url": entry.key_url, "state": "not_added",
        "lookups_offered": entry.offers_lookups(), "lookups": false, "tool_count": 0, "lookup_count": 0, "permitted_lookup_count": 0, "changed": false, "operation_count": 0, "needs_month": false,
    })
}

async fn list(State(st): S, headers: HeaderMap) -> ApiResult {
    local_connector_admin(&st, &headers)?;
    let hub = hub(&st)?;
    let have = hub.list()?;
    let mut apps: Vec<Value> = have.iter().map(|app| connected(&hub, &st.app.policy, app)).collect();
    apps.extend(catalog::CATALOG.iter().filter(|e| !have.iter().any(|app| app.id == e.id)).map(listed));
    Ok(Json(json!({"apps": apps, "vault": st.app.cfg().vault_available()})))
}

async fn detail(State(st): S, Path(id): Path<String>, headers: HeaderMap) -> ApiResult {
    local_connector_admin(&st, &headers)?;
    let hub = hub(&st)?;
    let app = hub.get(&id).map_err(|e| ApiError(StatusCode::NOT_FOUND, format!("{e:#}")))?;
    // After a change, the owner is shown what the service offers now, not what they accepted before.
    let (pin, notes) = hub.review(&id).unwrap_or_else(|| (String::new(), app.tools.clone()));
    let changes = if pin.is_empty() { vec![] } else { crate::mcp::ToolNote::changes(&app.tools, &notes) };
    let tools: Vec<Value> = notes
        .iter()
        .map(|t| {
            let new = !pin.is_empty() && !app.tools.contains(t);
            json!({"name": t.name, "title": if t.title.is_empty() { &t.name } else { &t.title }, "about": t.about, "looks_only": app.looks_only(t),
                "setting": if st.app.policy.tool_setting(&t.full_name) == "never" { "never" } else { "ask" }, "changed": new})
        })
        .collect();
    let operations = hub.operations(&id);
    Ok(Json(json!({"app": connected_card(&hub, &st.app.policy, &app, &operations), "tools": tools, "pin": pin, "changes": changes, "operations": operations})))
}

async fn operation(State(st): S, Path(id): Path<String>, headers: HeaderMap, Json(request): Json<crate::mcp::OperationRequest>) -> ApiResult {
    local_connector_admin(&st, &headers)?;
    if request.supplies_input() && (!st.app.has_native_app() || headers.contains_key(header::ORIGIN)) {
        return Err(ApiError(StatusCode::FORBIDDEN, "Only the local Mac app can answer this request.".into()));
    }
    hub(&st)?.advance(&id, request).await
        .map_err(|_| ApiError(StatusCode::CONFLICT, "This lookup could not continue. Open the app again to check its status.".into()))?;
    st.app.store.audit("connectors", "app.lookup", &id, "user-local", "checked a read-only lookup");
    Ok(Json(json!({"ok":true})))
}

/// This server's own address, for the service to send the browser back to.
fn callback_address(headers: &HeaderMap) -> std::result::Result<String, ApiError> {
    let host = headers.get(header::HOST).and_then(|v| v.to_str().ok()).unwrap_or_default();
    let port = host.rsplit_once(':').and_then(|(_, p)| p.parse::<u16>().ok()).ok_or_else(|| bad("Heron cannot find its own address for the sign-in to come back to."))?;
    Ok(format!("http://127.0.0.1:{port}/oauth/callback/connector"))
}

async fn connect(State(st): S, headers: HeaderMap, Json(request): Json<crate::connect::Request>) -> ApiResult {
    local_connector_admin(&st, &headers)?;
    let hub = hub(&st)?;
    let answer = |status: &str, app: Value, url: &str, attempt: &str, message: String| Ok(Json(json!({"status": status, "app": app, "url": url, "attempt": attempt, "message": message, "site": ""})));
    match hub.connect(&request, &callback_address(&headers)?).await {
        Ok(Started::Connected(app)) => {
            st.app.store.audit("connectors", "app.connect", &app.id, "user-local", "connected");
            answer("connected", connected(&hub, &st.app.policy, &app), "", "", String::new())
        }
        Ok(Started::SignIn { url, attempt }) => answer("sign_in", Value::Null, &url, &attempt, String::new()),
        Ok(Started::OtherSite { site, message }) => Ok(Json(json!({"status": "other_site", "app": Value::Null, "url": "", "attempt": "", "message": message, "site": site}))),
        Err(err) if crate::mcp::needs_client_id(&err) => answer("needs_key", Value::Null, "", "", format!("{err:#}")),
        Err(err) => Err(bad(&format!("{err:#}"))),
    }
}

async fn sign_in(State(st): S, Path(attempt): Path<String>, headers: HeaderMap) -> ApiResult {
    local_connector_admin(&st, &headers)?;
    Ok(Json(hub(&st)?.attempt(&attempt)))
}

/// The service sends the browser back here. Like the mail and calendar sign-ins, it is trusted only
/// for its single-use state, only from this computer, and nothing it says is shown.
pub(super) async fn callback(State(st): S, headers: HeaderMap, RawQuery(raw): RawQuery) -> Response {
    use super::oauth::callback_page;
    if local_connector_admin(&st, &headers).is_err() {
        return callback_page(StatusCode::FORBIDDEN, "Sign-in not completed", "Sign in from the computer Heron runs on.");
    }
    let Ok(hub) = hub(&st) else { return callback_page(StatusCode::NOT_FOUND, "Sign-in not completed", "This Heron cannot connect apps.") };
    let mut query = HashMap::new();
    for (name, value) in url::form_urlencoded::parse(raw.as_deref().unwrap_or_default().as_bytes()) {
        if matches!(name.as_ref(), "state" | "code" | "iss" | "error")
            && query.insert(name.into_owned(), value.into_owned()).is_some()
        {
            return callback_page(StatusCode::BAD_REQUEST, "Sign-in not completed", "The sign-in response was ambiguous. Try again.");
        }
    }
    match hub.callback(&query).await {
        Ok(name) => {
            st.app.store.audit("connectors", "app.connect", &name, "user-local", "signed in");
            callback_page(StatusCode::OK, &format!("{name} is connected"), "You can close this tab and return to Heron.")
        }
        Err(message) => callback_page(StatusCode::BAD_REQUEST, "Sign-in not completed", &message),
    }
}

#[derive(Deserialize)]
struct Settings {
    enabled: Option<bool>,
    lookups: Option<bool>,
}

async fn settings(State(st): S, Path(id): Path<String>, headers: HeaderMap, Json(b): Json<Settings>) -> ApiResult {
    local_connector_admin(&st, &headers)?;
    let hub = hub(&st)?;
    let mut app = hub.get(&id)?;
    if let Some(on) = b.lookups {
        app = hub.set_lookups(&id, on)?;
        st.app.store.audit("connectors", "app.lookups", &id, "user-local", if on { "look-ups run without asking" } else { "look-ups ask" });
    }
    if let Some(on) = b.enabled {
        app = hub.set_enabled(&id, on)?;
        st.app.store.audit("connectors", "app.enabled", &id, "user-local", if on { "on" } else { "off" });
    }
    Ok(Json(connected(&hub, &st.app.policy, &app)))
}

#[derive(Deserialize)]
struct ToolChoice {
    tool: String,
    setting: String,
}

async fn set_tool(State(st): S, Path(id): Path<String>, headers: HeaderMap, Json(b): Json<ToolChoice>) -> ApiResult {
    local_connector_admin(&st, &headers)?;
    // Only stricter or back to normal here. What may run without asking is the look-ups switch.
    if !matches!(b.setting.as_str(), "ask" | "never") {
        return Err(bad("Choose Ask or Never."));
    }
    let hub = hub(&st)?;
    let app = hub.get(&id)?;
    let notes = hub.notes_of(&id).unwrap_or(app.tools);
    let note = notes.iter().find(|t| t.name == b.tool).ok_or_else(|| ApiError(StatusCode::NOT_FOUND, "That app has no such tool.".into()))?;
    st.app.set_tool_setting(&note.full_name, &b.setting)?;
    Ok(Json(json!({"tool": b.tool, "setting": b.setting})))
}

#[derive(Deserialize)]
struct Accept {
    pin: String,
}

async fn accept(State(st): S, Path(id): Path<String>, headers: HeaderMap, Json(b): Json<Accept>) -> ApiResult {
    local_connector_admin(&st, &headers)?;
    let hub = hub(&st)?;
    let app = hub.accept(&id, &b.pin).await.map_err(|e| ApiError(StatusCode::CONFLICT, format!("{e:#}")))?;
    st.app.store.audit("connectors", "app.accept_tools", &id, "user-local", "changed tools accepted");
    Ok(Json(connected(&hub, &st.app.policy, &app)))
}

async fn disconnect(State(st): S, Path(id): Path<String>, headers: HeaderMap) -> ApiResult {
    local_connector_admin(&st, &headers)?;
    let app = hub(&st)?.disconnect(&id).await?;
    st.app.store.audit("connectors", "app.disconnect", &id, "user-local", "sign-in forgotten");
    Ok(Json(json!({"id": app.id, "disconnected": true})))
}

#[derive(Deserialize)]
struct Search {
    #[serde(default)]
    q: String,
}

async fn directory(State(st): S, headers: HeaderMap, Query(b): Query<Search>) -> ApiResult {
    local_connector_admin(&st, &headers)?;
    Ok(Json(json!({"found": crate::connect::directory::search(&b.q).await?})))
}

pub(super) fn routes() -> Router<Arc<ServerState>> {
    Router::new()
        .route("/apps", get(list))
        .route("/apps/connect", post(connect))
        .route("/apps/directory", get(directory))
        .route("/apps/sign-ins/{attempt}", get(sign_in))
        .route("/apps/{id}", get(detail).delete(disconnect))
        .route("/apps/{id}/settings", post(settings))
        .route("/apps/{id}/tools", post(set_tool))
        .route("/apps/{id}/accept", post(accept))
        .route("/apps/{id}/operations", post(operation))
}

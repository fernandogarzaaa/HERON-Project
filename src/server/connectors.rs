//! Connectors, MCP apps, and Hermes import.

use super::*;

/// The user reviewed a connected app whose tools changed and accepts the new definitions.
pub(super) async fn accept_mcp(State(st): super::S, Path(name): Path<String>) -> super::ApiResult {
    let fingerprint = st.app.mcp_changes().remove(&name).ok_or_else(|| super::ApiError(StatusCode::NOT_FOUND, "Nothing to accept for that app.".into()))?;
    st.app.store.kv_set(&format!("mcp_pin:{name}"), &fingerprint)?;
    Ok(Json(json!({"accepted": true, "note": "Restart Heron for the change to take effect."})))
}

/// Turn one connected app's tools off or back on. The change applies after a restart.
/// Off means Heron does not register those tools. It does not delete the app from settings.
pub(super) async fn set_mcp_enabled(State(st): super::S, Path(name): Path<String>, Json(b): Json<Value>) -> super::ApiResult {
    let enabled = b.get("enabled").and_then(|v| v.as_bool()).ok_or_else(|| super::bad("Say whether this app should be on."))?;
    if !mcp_name_ok(&name) || !st.app.cfg().mcp.servers.contains_key(&name) {
        return Err(super::ApiError(StatusCode::NOT_FOUND, "That connected app is not in settings.".into()));
    }
    let key = format!("mcp_off:{name}");
    if enabled {
        st.app.store.kv_delete(&key)?;
    } else {
        st.app.store.kv_set(&key, "1")?;
    }
    Ok(Json(json!({"enabled": enabled, "note": "Restart Heron for this to take effect."})))
}

pub(super) fn mcp_name_ok(name: &str) -> bool {
    !name.is_empty()
        && name.len() <= 80
        && name.chars().all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_')
}

// ---------- character, pause, waiting approvals, per-tool settings, today ----------

// ---------- Connector directory + isolated credential vault ----------

pub(super) async fn list_connectors(State(st): super::S) -> super::ApiResult {
    let cfg = st.app.cfg();
    Ok(Json(json!({
        "connectors": crate::connectors::list(&cfg)?,
        "vault": {
            "backend": cfg.secret_storage(),
            "os_keychain_supported": cfg!(any(target_os = "macos", windows)),
            "credentials_readable_by_agent": false
        },
        "custom_execution_enabled": false,
    })))
}

pub(super) fn local_connector_admin(st: &super::ServerState, headers: &HeaderMap) -> std::result::Result<(), super::ApiError> {
    if st.loopback_only && super::auth::request_is_local(headers) {
        Ok(())
    } else {
        Err(super::ApiError(StatusCode::FORBIDDEN,
            "Connector and credential changes require HERON's authenticated local desktop server.".into()))
    }
}

pub(super) async fn add_custom_connector(
    State(st): super::S, headers: HeaderMap,
    Json(spec): Json<crate::connectors::CustomConnector>
) -> super::ApiResult {
    local_connector_admin(&st, &headers)?;
    let id = spec.id.clone();
    crate::connectors::register(&st.app.cfg(), spec)?;
    st.app.store.audit("connectors", "connector.register", &id, "user-local", "metadata saved; not activated");
    Ok(Json(json!({"id": id, "status": "saved_not_active"})))
}

pub(super) async fn delete_custom_connector(State(st): super::S, Path(id): Path<String>, headers: HeaderMap) -> super::ApiResult {
    local_connector_admin(&st, &headers)?;
    crate::connectors::remove_custom(&st.app.cfg(), &id)?;
    st.app.store.audit("connectors", "connector.delete", &id, "user-local", "credential removed");
    Ok(Json(json!({"id": id, "deleted": true})))
}

pub(super) async fn set_connector_api_key(
    State(st): super::S, Path(id): Path<String>, headers: HeaderMap, Json(body): Json<Value>
) -> super::ApiResult {
    local_connector_admin(&st, &headers)?;
    let key = body.get("api_key").and_then(Value::as_str)
        .ok_or_else(|| super::bad("Supply the connector API key."))?;
    // There must be no audit entry containing an input key or HTTP body.
    crate::connectors::put_api_key(&st.app.cfg(), &id, key)?;
    st.app.store.audit("connectors", "credential.store", &id, "user-local", "stored in OS vault");
    Ok(Json(json!({"id": id, "has_credential": true})))
}

pub(super) async fn delete_connector_api_key(State(st): super::S, Path(id): Path<String>, headers: HeaderMap) -> super::ApiResult {
    local_connector_admin(&st, &headers)?;
    crate::connectors::remove_api_key(&st.app.cfg(), &id)?;
    st.app.store.audit("connectors", "credential.delete", &id, "user-local", "removed");
    Ok(Json(json!({"id": id, "has_credential": false})))
}


pub(super) fn hermes_dir(b: &Value) -> std::result::Result<std::path::PathBuf, super::ApiError> {
    let raw = b.get("path").and_then(|p| p.as_str()).unwrap_or("").trim();
    let path = std::path::PathBuf::from(raw);
    if raw.is_empty() || !path.is_absolute() {
        return Err(super::bad("the Hermes folder must be an absolute path"));
    }
    Ok(path)
}

pub(super) async fn list_hermes(State(st): super::S) -> super::ApiResult {
    Ok(Json(json!(crate::hermes::load(&st.app.store)?)))
}

pub(super) async fn import_hermes(State(st): super::S, Json(b): Json<Value>) -> super::ApiResult {
    let dir = hermes_dir(&b)?;
    let proposals = crate::hermes::import(&st.app.store, &dir)?;
    st.app.store.audit("", "hermes_import", "", "allowed", &format!("{} proposals", proposals.len()));
    Ok(Json(json!({"proposals": proposals})))
}

pub(super) async fn accept_hermes(State(st): super::S, Json(b): Json<Value>) -> super::ApiResult {
    let id = b.get("id").and_then(|v| v.as_str()).unwrap_or("").trim();
    if id.is_empty() {
        return Err(super::bad("name the proposal to accept"));
    }
    let note = crate::hermes::accept(&st.app.store, &st.app.cfg(), id).map_err(|e| super::bad(&e.to_string()))?;
    st.app.store.audit("", "hermes_accept", "", "allowed", id);
    Ok(Json(json!({"ok": true, "note": note})))
}

pub(super) async fn dismiss_hermes(State(st): super::S, Json(b): Json<Value>) -> super::ApiResult {
    let id = b.get("id").and_then(|v| v.as_str()).unwrap_or("").trim();
    if id.is_empty() {
        return Err(super::bad("name the proposal to dismiss"));
    }
    crate::hermes::dismiss(&st.app.store, id).map_err(|e| super::bad(&e.to_string()))?;
    Ok(Json(json!({"ok": true})))
}

pub(super) fn routes() -> Router<Arc<super::ServerState>> {
    Router::new()
        .route("/mcp/{name}/accept", post(accept_mcp))
        .route("/mcp/{name}/enabled", post(set_mcp_enabled))
        .route("/connectors", get(list_connectors))
        .route("/connectors/custom", post(add_custom_connector))
        .route("/connectors/custom/{id}", delete(delete_custom_connector))
        .route("/connectors/custom/{id}/api-key", post(set_connector_api_key).delete(delete_connector_api_key))
        .route("/hermes", get(list_hermes).post(import_hermes))
        .route("/hermes/accept", post(accept_hermes))
        .route("/hermes/dismiss", post(dismiss_hermes))
}

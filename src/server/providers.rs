//! Model providers and CLI installs.

use super::*;

/// Every CLI provider: installed, its version against the tested range, and the login.
pub(super) async fn list_providers(State(st): super::S) -> super::ApiResult {
    let cfg = st.app.cfg();
    let specs = crate::cli_llm::providers();
    let probed = futures_util::future::join_all(specs.iter().map(|spec| crate::cli_llm::probe_status(&cfg, spec))).await;
    let items: Vec<Value> = specs
        .iter()
        .zip(probed)
        .map(|(spec, status)| {
            let output = status.version.clone().unwrap_or_default();
            let parsed = crate::cli_llm::extract_version(&output);
            let version = status.version.as_ref().map(|_| match parsed {
                Some((a, b, c)) => format!("{a}.{b}.{c}"),
                None => output.lines().map(str::trim).find(|l| !l.is_empty()).unwrap_or("").to_string(),
            });
            let accepted = st.app.store.kv_get(&crate::cli_llm::version_ok_key(spec.id));
            let in_range = match (spec.supported, status.version.as_ref()) {
                (Some(range), Some(_)) => Some(parsed.is_some_and(|v| range.contains(v))),
                _ => None,
            };
            json!({
                "id": spec.id, "display_name": spec.display_name, "installed": status.installed, "version": version,
                "supported": spec.supported.map(|r| format!(">={}.{}.{} <{}.{}.{}", r.min.0, r.min.1, r.min.2, r.below.0, r.below.1, r.below.2)),
                "in_range": in_range, "logged_in": status.logged_in, "experimental": spec.experimental,
                "version_accepted": version.is_some() && accepted.is_some() && accepted == version,
                "install": install_json(spec),
            })
        })
        .collect();
    Ok(Json(json!(items)))
}

/// What the Settings screen shows for a missing CLI: the exact command (npm or Homebrew), or the
/// vendor's page. Built from the table only.
pub(super) fn install_json(spec: &crate::cli_llm::CliSpec) -> Value {
    use crate::install::InstallMethod;
    let command = crate::install::install_command(&spec.install).map(|c| c.join(" "));
    let scripts = crate::install::install_runs_scripts(&spec.install);
    match spec.install {
        InstallMethod::Npm { .. } => json!({"kind": "npm", "command": command, "url": null, "scripts": scripts}),
        InstallMethod::Brew { .. } => json!({"kind": "brew", "command": command, "url": null, "scripts": false}),
        InstallMethod::Page { url } => json!({"kind": "page", "command": null, "url": url, "scripts": false}),
        InstallMethod::NoInstaller => json!({"kind": "none", "command": null, "url": null, "scripts": false}),
    }
}

/// Owner only. Installs the provider's CLI with the command in Heron's own table. No tool calls
/// this route, so a model never starts an install.
pub(super) async fn start_install(State(st): super::S, Path(id): Path<String>, headers: HeaderMap) -> std::result::Result<(StatusCode, Json<Value>), super::ApiError> {
    use crate::install::StartError;
    super::connectors::local_connector_admin(&st, &headers)?;
    let Some(spec) = crate::cli_llm::spec_for(&id) else { return Err(super::ApiError(StatusCode::NOT_FOUND, "Unknown provider.".into())) };
    match st.installs.start(&spec) {
        Ok(job) => {
            st.app.store.audit("providers", "provider.install", &id, "user-local", &crate::install::install_command(&spec.install).map(|c| c.join(" ")).unwrap_or_default());
            Ok((StatusCode::ACCEPTED, Json(json!({"job": job}))))
        }
        Err(StartError::PageOnly(Some(url))) => Err(super::bad(&format!("Heron does not run an installer for {}. Install it from {url}.", spec.display_name))),
        Err(StartError::PageOnly(None)) => Err(super::bad(&format!("There is nothing for Heron to install for {}.", spec.display_name))),
        Err(StartError::Busy) => Err(super::ApiError(StatusCode::CONFLICT, "Another install is running. Wait for it or cancel it.".into())),
        Err(StartError::Needs { need: "node", url }) => Err(super::ApiError(StatusCode::CONFLICT, format!("Installing needs Node.js and npm, which Heron could not find. Install Node.js from {url}, then try again."))),
        Err(StartError::Needs { url, .. }) => Err(super::ApiError(StatusCode::CONFLICT, format!("Installing needs Homebrew, which Heron could not find. Install it from {url}, then try again."))),
        Err(StartError::Spawn(e)) => Err(super::ApiError(StatusCode::INTERNAL_SERVER_ERROR, format!("The install could not start: {e}"))),
    }
}

#[derive(Deserialize)]
pub(super) struct InstallPoll {
    #[serde(default)]
    from: usize,
}

pub(super) async fn get_install(State(st): super::S, Path(id): Path<String>, headers: HeaderMap, axum::extract::Query(q): axum::extract::Query<InstallPoll>) -> super::ApiResult {
    super::connectors::local_connector_admin(&st, &headers)?;
    if crate::cli_llm::spec_for(&id).is_none() {
        return Err(super::ApiError(StatusCode::NOT_FOUND, "Unknown provider.".into()));
    }
    st.installs.status(&id, q.from).map(Json).ok_or_else(|| super::ApiError(StatusCode::NOT_FOUND, "No install for this provider.".into()))
}

pub(super) async fn cancel_install(State(st): super::S, Path(id): Path<String>, headers: HeaderMap) -> std::result::Result<StatusCode, super::ApiError> {
    super::connectors::local_connector_admin(&st, &headers)?;
    if crate::cli_llm::spec_for(&id).is_none() {
        return Err(super::ApiError(StatusCode::NOT_FOUND, "Unknown provider.".into()));
    }
    if st.installs.cancel(&id) {
        st.app.store.audit("providers", "provider.install_cancel", &id, "user-local", "");
        Ok(StatusCode::NO_CONTENT)
    } else {
        Err(super::ApiError(StatusCode::NOT_FOUND, "No install is running for this provider.".into()))
    }
}

#[derive(Deserialize)]
pub(super) struct AcceptVersionBody {
    version: String,
}

/// The user accepts one untested version of a CLI (CUJ 5).
pub(super) async fn accept_provider_version(State(st): super::S, Path(id): Path<String>, Json(b): Json<AcceptVersionBody>) -> super::ApiResult {
    if crate::cli_llm::spec_for(&id).is_none() {
        return Err(super::ApiError(StatusCode::NOT_FOUND, "Unknown provider.".into()));
    }
    let version = b.version.trim();
    if version.is_empty() {
        return Err(super::bad("Say which version to accept."));
    }
    st.app.store.kv_set(&crate::cli_llm::version_ok_key(&id), version)?;
    Ok(Json(json!({"id": id, "version_accepted": version})))
}

/// A provider whose sign-in Settings may start, and what that sign-in is filed under.
fn signs_in(id: &str) -> std::result::Result<String, super::ApiError> {
    if crate::cli_llm::spec_for(id).is_none() {
        return Err(super::ApiError(StatusCode::NOT_FOUND, "Unknown provider.".into()));
    }
    if !crate::cli_login::IN_SETTINGS.contains(&id) {
        return Err(super::accounts::login_refused(crate::cli_login::StartError::NoMethod));
    }
    Ok(crate::cli_login::settings_id(id))
}

/// Owner only. Starts the provider's own sign-in when its CLI says that nobody is signed in. A login
/// that exists, or that the CLI can't tell about, stays as it is.
async fn start_login(State(st): super::S, Path(id): Path<String>, headers: HeaderMap) -> std::result::Result<(StatusCode, Json<Value>), super::ApiError> {
    super::connectors::local_connector_admin(&st, &headers)?;
    let job = signs_in(&id)?;
    let cfg = st.app.cfg();
    if let Some(spec) = crate::cli_llm::spec_for(&id) {
        let now = crate::cli_llm::probe_status(&cfg, &spec).await;
        match now.logged_in {
            _ if !now.installed => {}
            Some(false) => {}
            Some(true) => return Err(super::ApiError(StatusCode::CONFLICT, format!("{} is already signed in. Heron leaves that login as it is.", spec.display_name))),
            None => return Err(super::ApiError(StatusCode::CONFLICT, format!("Heron can't tell if {} is signed in, so it leaves the login as it is. Run `{}` in Terminal to sign in.", spec.display_name, spec.login_command))),
        }
    }
    st.logins.start_in_settings(cfg, &id).map_err(super::accounts::login_refused)?;
    st.app.store.audit("providers", "provider.sign_in", &id, "user-local", "");
    Ok((StatusCode::ACCEPTED, Json(json!(st.logins.status(&job)))))
}

async fn login_status(State(st): super::S, Path(id): Path<String>, headers: HeaderMap) -> super::ApiResult {
    super::connectors::local_connector_admin(&st, &headers)?;
    st.logins.status(&signs_in(&id)?).map(|s| Json(json!(s))).ok_or_else(|| super::ApiError(StatusCode::NOT_FOUND, "No sign-in for this provider.".into()))
}

async fn login_code(State(st): super::S, Path(id): Path<String>, headers: HeaderMap, Json(b): Json<super::accounts::CodeBody>) -> super::ApiResult {
    super::connectors::local_connector_admin(&st, &headers)?;
    st.logins.submit(&signs_in(&id)?, &b.code).map_err(super::bad)?;
    Ok(Json(json!({"ok": true})))
}

async fn cancel_login(State(st): super::S, Path(id): Path<String>, headers: HeaderMap) -> super::ApiResult {
    super::connectors::local_connector_admin(&st, &headers)?;
    Ok(Json(json!({"cancelled": st.logins.cancel(&signs_in(&id)?)})))
}

pub(super) fn routes() -> Router<Arc<super::ServerState>> {
    Router::new()
        .route("/providers", get(list_providers))
        .route("/providers/{id}/accept-version", post(accept_provider_version))
        .route("/providers/{id}/install", post(start_install).get(get_install).delete(cancel_install))
        .route("/providers/{id}/login", post(start_login).get(login_status).delete(cancel_login))
        .route("/providers/{id}/login/code", post(login_code))
}

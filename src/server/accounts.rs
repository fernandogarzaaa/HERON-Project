//! Model accounts, and signing in to the CLIs behind them. Owner only: every change needs Heron's own
//! local server, and no tool calls these routes. A key goes in and never comes back out.

use super::*;
use crate::accounts::{Account, Draft};

fn failed(e: anyhow::Error) -> super::ApiError {
    let msg = format!("{e:#}");
    if msg == "unknown_account" {
        super::ApiError(StatusCode::NOT_FOUND, "That account is not on this computer.".into())
    } else if msg == "name_taken" {
        super::ApiError(StatusCode::CONFLICT, "Another account already uses that name.".into())
    } else if let Some(names) = msg.strip_prefix("in_use: ") {
        super::ApiError(StatusCode::CONFLICT, format!("Still used by {names}. Give them another account first."))
    } else {
        super::bad(&msg)
    }
}

pub(super) fn account_json(st: &super::ServerState, a: &Account) -> Value {
    let spec = crate::cli_llm::spec_for(&a.provider);
    let kind = match (&spec, a.provider.as_str()) {
        (Some(s), _) => s.display_name.to_string(),
        (None, _) => crate::accounts::PRESETS.iter().find(|p| p.base_url == a.base_url).map_or_else(|| a.base_url.clone(), |p| p.name.to_string()),
    };
    json!({
        "id": a.id, "name": a.name, "provider": a.provider, "provider_name": kind, "model": a.model, "base_url": a.base_url,
        "separate_login": a.separate_login, "has_key": a.has_key, "cli": spec.is_some(),
        "blocked": crate::accounts::blocker(a), "limited_until": crate::accounts::limited_until(&st.app.store, &a.id),
        "trouble": crate::llm::standby::trouble_now(&st.app.store, &a.id, &crate::accounts::config_for(&st.app.cfg(), a, None)),
    })
}

/// The accounts, and what a new one can be: API-key providers, and CLIs with their ways to sign in.
pub(super) async fn list_accounts(State(st): super::S) -> super::ApiResult {
    let accounts: Vec<Value> = crate::accounts::list(&st.app.store)?.iter().map(|a| account_json(&st, a)).collect();
    let presets: Vec<Value> = crate::accounts::PRESETS.iter().map(|p| json!({"id": p.id, "name": p.name, "provider": p.provider, "base_url": p.base_url, "key_page": p.key_page, "key_starts": p.key_starts})).collect();
    let clis: Vec<Value> = crate::cli_llm::providers()
        .iter()
        .filter(|s| s.id != "custom-cli" && !s.needs_allow_agent_tools)
        .map(|s| {
            let methods: Vec<Value> = crate::cli_login::methods(s.id).iter().map(|m| json!({"id": m.id, "label": m.label})).collect();
            json!({"id": s.id, "name": s.display_name, "installed": crate::cli_llm::resolve_binary(s.binary, "").is_some(), "experimental": s.experimental,
                "separate_login": s.config_dir_env.is_some(), "sign_in": methods, "login_command": s.login_command, "models": crate::accounts::suggested_models(s.id)})
        })
        .collect();
    Ok(Json(json!({"accounts": accounts, "presets": presets, "clis": clis, "main": main_ai(&st)?})))
}

/// What the main agent answers with, and which account that is, when it is one of them.
fn main_ai(st: &super::ServerState) -> Result<Value> {
    let cfg = st.app.cfg();
    let same = |a: &crate::accounts::Account| a.provider == cfg.llm.provider.trim() && !a.separate_login && (a.is_cli() || a.base_url.trim_end_matches('/') == cfg.llm.base_url.trim_end_matches('/'));
    let account = crate::accounts::list(&st.app.store)?.into_iter().find(same).map(|a| a.id);
    Ok(json!({"account": account, "name": crate::accounts::maker(&cfg.llm.provider, &cfg.llm.base_url), "model": crate::accounts::settings_model(&cfg)}))
}

#[derive(Deserialize)]
struct MainAi {
    /// An account on this computer. Empty: the provider stays, only the model changes.
    #[serde(default)]
    account: String,
    /// Empty: the account's own model.
    #[serde(default)]
    model: String,
}

/// Let the main agent answer with one of the connected accounts. It changes the provider and model in Settings,
/// never a sign-in. A key that is only in Settings is kept as an account first, so going back is one choice.
async fn choose_main(State(st): super::S, headers: HeaderMap, Json(b): Json<MainAi>) -> super::ApiResult {
    super::connectors::local_connector_admin(&st, &headers)?;
    let (cfg, store) = (st.app.cfg(), &st.app.store);
    let model = b.model.trim();
    if b.account.is_empty() {
        let field = if crate::cli_llm::is_cli_provider(cfg.llm.provider.trim()) { "cli_model" } else { "model" };
        if field == "model" && model.is_empty() {
            return Err(super::bad("Choose a model."));
        }
        super::settings::save_settings(&st.app, &json!({field: model}))?;
        return Ok(Json(main_ai(&st)?));
    }
    let a = crate::accounts::get(store, &b.account).map_err(failed)?;
    if let Some(why) = crate::accounts::blocker(&a) {
        return Err(super::ApiError(StatusCode::CONFLICT, why));
    }
    if a.separate_login {
        return Err(super::ApiError(StatusCode::CONFLICT, format!("{} has a sign-in of its own, which only your other agents can use. Choose another account.", a.name)));
    }
    let model = if model.is_empty() { a.model.as_str() } else { model };
    let body = if a.is_cli() {
        json!({"provider": a.provider, "cli_model": model})
    } else {
        let key = crate::accounts::key_for(&crate::accounts::config_for(&cfg, &a, None)).unwrap_or_default();
        keep_settings_key(&st)?;
        json!({"provider": a.provider, "base_url": a.base_url, "model": model, "fast_model": "", "fallback_models": "", "api_key": key})
    };
    super::settings::save_settings(&st.app, &body)?;
    store.audit("accounts", "account.main", &a.id, "user-local", &format!("{} ({})", a.name, a.provider));
    Ok(Json(main_ai(&st)?))
}

/// The key in Settings is about to be replaced. When no account has it, it becomes one.
fn keep_settings_key(st: &super::ServerState) -> std::result::Result<(), super::ApiError> {
    let (cfg, store) = (st.app.cfg(), &st.app.store);
    let Some(key) = cfg.stored_api_key().filter(|k| !k.trim().is_empty()) else { return Ok(()) };
    let has = |a: &crate::accounts::Account| !a.is_cli() && a.has_key && crate::accounts::key_for(&crate::accounts::config_for(&cfg, a, None)).as_deref() == Some(key.trim());
    let all = crate::accounts::list(store)?;
    // A key that was entered for another address is not sent to this one.
    if all.iter().any(has) || !cfg.llm.saved_key_fits() || crate::llm::is_demo(&cfg) {
        return Ok(());
    }
    // With a subscription chosen, the key still belongs to the address it was entered for.
    let provider = if crate::cli_llm::is_cli_provider(cfg.llm.provider.trim()) {
        crate::accounts::PRESETS.iter().find(|p| p.base_url == cfg.llm.base_url).map_or("http", |p| p.provider).to_string()
    } else {
        cfg.llm.provider.clone()
    };
    let made = crate::accounts::maker(&provider, &cfg.llm.base_url);
    let free = |n: &String| !all.iter().any(|a| a.name.eq_ignore_ascii_case(n));
    let name = std::iter::once(made.clone()).chain((2..).map(|n| format!("{made} {n}"))).find(free).unwrap_or(made.clone());
    let draft = Draft { name, provider, model: cfg.llm.model.clone(), base_url: cfg.llm.base_url.clone(), key: Some(key), ..Default::default() };
    let kept = crate::accounts::create(&cfg, store, &draft).map_err(failed)?;
    store.audit("accounts", "account.add", &kept.id, "user-local", &format!("{} ({})", kept.name, kept.provider));
    Ok(())
}

async fn add(State(st): super::S, headers: HeaderMap, Json(d): Json<Draft>) -> super::ApiResult {
    super::connectors::local_connector_admin(&st, &headers)?;
    let a = crate::accounts::create(&st.app.cfg(), &st.app.store, &d).map_err(failed)?;
    st.app.store.audit("accounts", "account.add", &a.id, "user-local", &format!("{} ({})", a.name, a.provider));
    Ok(Json(account_json(&st, &a)))
}

/// Demo mode, or a provider in Settings that the owner never gave a key. A key Heron only found in
/// the environment is not one the owner chose here, so the first key they enter takes its place.
pub(super) fn has_no_model(cfg: &Config) -> bool {
    // A key saved in the app is the owner's choice whenever it was saved, and whichever key a call uses.
    let chosen = !cfg.llm.account.is_empty() || cfg.stored_api_key().is_some_and(|k| !k.trim().is_empty());
    crate::llm::is_demo(cfg) || (!crate::cli_llm::is_cli_provider(cfg.llm.provider.trim()) && !crate::llm::endpoint_is_local(&cfg.llm.base_url) && !chosen)
}

#[derive(Deserialize)]
struct KeyBody {
    key: String,
    /// A preset's id. Left out, the key itself says whose it is.
    #[serde(default)]
    provider: String,
    #[serde(default)]
    model: String,
}

/// One step: a key in, a working account out. `account` is null when the owner has to choose one of
/// `models` first. Heron itself starts to use the account when it had no model yet.
async fn add_key(State(st): super::S, headers: HeaderMap, Json(b): Json<KeyBody>) -> super::ApiResult {
    super::connectors::local_connector_admin(&st, &headers)?;
    let preset = crate::accounts::preset_for(&b.key, b.provider.trim()).map_err(failed)?;
    let made = crate::accounts::connect(&st.app.cfg(), &st.app.store, preset, &b.key, &b.model).await.map_err(failed)?;
    let Some(a) = made.account else {
        return Ok(Json(json!({"account": null, "provider": preset.id, "models": made.models, "main": false})));
    };
    st.app.store.audit("accounts", "account.add", &a.id, "user-local", &format!("{} ({})", a.name, a.provider));
    let main = has_no_model(&st.app.cfg());
    if main {
        super::settings::save_settings(&st.app, &json!({"provider": a.provider, "base_url": a.base_url, "model": a.model, "fast_model": "", "fallback_models": "", "api_key": b.key.trim()}))?;
    }
    Ok(Json(json!({"account": account_json(&st, &a), "provider": preset.id, "models": made.models, "main": main})))
}

#[derive(Deserialize)]
struct LocalBody {
    /// `ollama` or `lmstudio`.
    id: String,
    model: String,
}

/// The apps for local models that run on this computer, and what they have.
async fn local(State(st): super::S, headers: HeaderMap) -> super::ApiResult {
    super::connectors::local_connector_admin(&st, &headers)?;
    Ok(Json(json!({"servers": crate::local_models::look(&st.app.cfg()).await})))
}

/// Heron itself uses a model on this computer from now on, once it has answered.
async fn use_local(State(st): super::S, headers: HeaderMap, Json(b): Json<LocalBody>) -> super::ApiResult {
    super::connectors::local_connector_admin(&st, &headers)?;
    let a = crate::local_models::connect(&st.app.cfg(), &st.app.store, b.id.trim(), &b.model).await.map_err(failed)?;
    st.app.store.audit("accounts", "account.local", &a.id, "user-local", &format!("{} ({})", a.name, a.provider));
    super::settings::save_settings(&st.app, &json!({"provider": a.provider, "base_url": a.base_url, "model": a.model, "fast_model": "", "deep_model": "", "fallback_models": ""}))?;
    Ok(Json(json!({"account": account_json(&st, &a), "note": crate::local_models::short_of_room(&st.app.store, &a)})))
}

/// The models to choose from, for the address and key being typed or the model in Settings. Asked anew every time.
async fn menu(State(st): super::S, headers: HeaderMap, Json(ask): Json<crate::accounts::Menu>) -> super::ApiResult {
    super::connectors::local_connector_admin(&st, &headers)?;
    Ok(Json(json!({"models": crate::accounts::menu(&st.app.cfg(), &ask).await.map_err(failed)?})))
}

async fn edit(State(st): super::S, Path(id): Path<String>, headers: HeaderMap, Json(d): Json<Draft>) -> super::ApiResult {
    super::connectors::local_connector_admin(&st, &headers)?;
    let a = crate::accounts::update(&st.app.cfg(), &st.app.store, &id, &d).map_err(failed)?;
    let _ = crate::accounts::clear_limit(&st.app.store, &id);
    st.app.store.audit("accounts", "account.change", &a.id, "user-local", &format!("{} ({})", a.name, a.provider));
    Ok(Json(account_json(&st, &a)))
}

async fn drop_account(State(st): super::S, Path(id): Path<String>, headers: HeaderMap) -> super::ApiResult {
    super::connectors::local_connector_admin(&st, &headers)?;
    st.logins.cancel(&id);
    crate::accounts::remove(&st.app.cfg(), &st.app.store, &id).map_err(failed)?;
    st.app.store.audit("accounts", "account.remove", &id, "user-local", "");
    Ok(Json(json!({"deleted": true})))
}

/// Is the account ready? A CLI is asked whether it is signed in; a key account is asked for its models.
async fn check(State(st): super::S, Path(id): Path<String>, headers: HeaderMap) -> super::ApiResult {
    super::connectors::local_connector_admin(&st, &headers)?;
    let a = crate::accounts::get(&st.app.store, &id).map_err(failed)?;
    let cfg = st.app.cfg();
    if let Some(s) = crate::accounts::probe(&cfg, &a).await {
        if s.logged_in == Some(true) {
            let _ = crate::accounts::clear_limit(&st.app.store, &id);
        }
        return Ok(Json(json!({"ready": s.installed && s.logged_in != Some(false), "installed": s.installed, "signed_in": s.logged_in, "plan": s.plan, "models": [], "note": s.hint})));
    }
    Ok(Json(match crate::accounts::models(&cfg, &a).await {
        Ok(models) => json!({"ready": true, "installed": true, "signed_in": true, "plan": null, "models": models, "note": ""}),
        Err(e) => json!({"ready": false, "installed": true, "signed_in": false, "plan": null, "models": [], "note": format!("{e:#}")}),
    }))
}

#[derive(Deserialize, Default)]
#[serde(default)]
struct LoginBody {
    method: String,
}

async fn start_login(State(st): super::S, Path(id): Path<String>, headers: HeaderMap, Json(b): Json<LoginBody>) -> std::result::Result<(StatusCode, Json<Value>), super::ApiError> {
    super::connectors::local_connector_admin(&st, &headers)?;
    let a = crate::accounts::get(&st.app.store, &id).map_err(failed)?;
    match st.logins.start(st.app.cfg(), a, &b.method) {
        Ok(()) => {
            st.app.store.audit("accounts", "account.sign_in", &id, "user-local", &b.method);
            Ok((StatusCode::ACCEPTED, Json(json!(st.logins.status(&id)))))
        }
        Err(e) => Err(login_refused(e)),
    }
}

/// Why a sign-in did not start, for an account and for a provider in Settings.
pub(super) fn login_refused(e: crate::cli_login::StartError) -> super::ApiError {
    use crate::cli_login::StartError;
    match e {
        StartError::NoMethod => super::bad("Heron cannot start this sign-in. Use the provider's own login command in Terminal."),
        StartError::NotInstalled(why) => super::ApiError(StatusCode::CONFLICT, why),
        StartError::Busy => super::ApiError(StatusCode::CONFLICT, "Another sign-in is open. Finish or cancel it first.".into()),
        StartError::Spawn(e) => super::ApiError(StatusCode::INTERNAL_SERVER_ERROR, format!("The sign-in could not start: {e}")),
    }
}

async fn login_status(State(st): super::S, Path(id): Path<String>, headers: HeaderMap) -> super::ApiResult {
    super::connectors::local_connector_admin(&st, &headers)?;
    st.logins.status(&id).map(|s| Json(json!(s))).ok_or_else(|| super::ApiError(StatusCode::NOT_FOUND, "No sign-in for this account.".into()))
}

#[derive(Deserialize)]
pub(super) struct CodeBody {
    pub(super) code: String,
}

async fn login_code(State(st): super::S, Path(id): Path<String>, headers: HeaderMap, Json(b): Json<CodeBody>) -> super::ApiResult {
    super::connectors::local_connector_admin(&st, &headers)?;
    st.logins.submit(&id, &b.code).map_err(super::bad)?;
    Ok(Json(json!({"ok": true})))
}

async fn cancel_login(State(st): super::S, Path(id): Path<String>, headers: HeaderMap) -> super::ApiResult {
    super::connectors::local_connector_admin(&st, &headers)?;
    Ok(Json(json!({"cancelled": st.logins.cancel(&id)})))
}

pub(super) fn routes() -> Router<Arc<super::ServerState>> {
    Router::new()
        .route("/accounts", get(list_accounts).post(add))
        .route("/accounts/key", post(add_key))
        .route("/accounts/models", post(menu))
        .route("/accounts/main", post(choose_main))
        .route("/accounts/local", get(local).post(use_local))
        .route("/accounts/{id}", post(edit).delete(drop_account))
        .route("/accounts/{id}/check", post(check))
        .route("/accounts/{id}/login", post(start_login).get(login_status).delete(cancel_login))
        .route("/accounts/{id}/login/code", post(login_code))
}

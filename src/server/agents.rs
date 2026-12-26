//! Named agents.

use super::*;

/// Which senses the agent's model has, `{"see","hear"}`: each "yes", "no" or "maybe". Null when its
/// account is gone.
fn senses_json(st: &super::ServerState, agent: &crate::agents::NamedAgent) -> Value {
    let mut cfg = Config::clone(&st.app.cfg());
    match &agent.account {
        Some(id) => match crate::accounts::get(&st.app.store, id) {
            Ok(account) => cfg = crate::accounts::config_for(&cfg, &account, agent.model.as_deref()),
            Err(_) => return Value::Null,
        },
        None => {
            if let Some(model) = &agent.model {
                cfg.llm.model = model.clone();
            }
        }
    }
    crate::senses::json(&cfg)
}

pub(super) fn agent_json(st: &super::ServerState, agent: &crate::agents::NamedAgent) -> Value {
    json!({"senses": senses_json(st, agent), "id": agent.id, "name": agent.name, "call_names": agent.call_names, "instructions": agent.instructions, "mode_ceiling": agent.mode_ceiling, "voice": {"engine": agent.voice.engine, "voice_id": agent.voice.voice_id}, "model": agent.model, "account": agent.account, "identity": agent.identity, "look": agent.look(), "borrowed": agent.borrowed})
}

/// The `model` a request sets, checked before anything is saved. None: not mentioned. Some(""): clear it.
pub(super) fn agent_model_field(b: &Value) -> std::result::Result<Option<String>, super::ApiError> {
    let Some(model) = b.get("model") else { return Ok(None) };
    let Some(model) = model.as_str().or(if model.is_null() { Some("") } else { None }) else { return Err(super::bad("The model is a name, such as claude-haiku.")) };
    let model = model.trim();
    if !model.is_empty() {
        crate::job_opts::check_model_pin(model).map_err(|_| super::bad("That is not a model name: no spaces, no leading dash, at most 80 characters."))?;
    }
    Ok(Some(model.to_string()))
}

/// The `account` a request sets. None: not mentioned. Some(""): back to the model in Settings.
fn agent_account_field(st: &super::ServerState, b: &Value) -> std::result::Result<Option<String>, super::ApiError> {
    let Some(account) = b.get("account") else { return Ok(None) };
    let Some(id) = account.as_str().or(if account.is_null() { Some("") } else { None }) else { return Err(super::bad("The account is an id.")) };
    if !id.is_empty() && crate::accounts::get(&st.app.store, id).is_err() {
        return Err(super::ApiError(StatusCode::NOT_FOUND, "That account is not on this computer.".into()));
    }
    Ok(Some(id.to_string()))
}

/// The whole `identity` a request sets. None: not mentioned. Null clears it.
fn agent_identity_field(b: &Value) -> std::result::Result<Option<crate::agents::Identity>, super::ApiError> {
    let Some(identity) = b.get("identity") else { return Ok(None) };
    if identity.is_null() {
        return Ok(Some(Default::default()));
    }
    let identity = serde_json::from_value(identity.clone()).map_err(|_| super::bad("An identity has a title, a personality and a list of what the agent is good at."))?;
    crate::agents::checked_identity(identity).map(Some).map_err(|_| super::bad("That is too long: a title takes 80 characters, a personality 1,000, and expertise up to 8 phrases of 60."))
}

/// The `look` a request sets. None: not mentioned. Some(None): back to the first one.
pub(super) fn agent_look_field(b: &Value) -> std::result::Result<Option<Option<crate::looks::Look>>, super::ApiError> {
    let Some(look) = b.get("look") else { return Ok(None) };
    if look.is_null() {
        return Ok(Some(None));
    }
    let look = serde_json::from_value::<crate::looks::Look>(look.clone()).ok().filter(|_| look.is_object()).and_then(|l| l.checked().ok());
    look.map(|l| Some(Some(l))).ok_or_else(|| super::bad("That look is not one Heron can draw."))
}

/// Save the account first, then the model: changing the account clears the old one's model.
fn save_choices(st: &super::ServerState, agent: crate::agents::NamedAgent, identity: Option<crate::agents::Identity>, account: Option<String>, model: Option<String>, look: Option<Option<crate::looks::Look>>) -> super::ApiResult {
    let mut agent = agent;
    if let Some(identity) = identity {
        agent = crate::agents::set_identity(&st.app.store, &agent.id, identity)?;
    }
    if let Some(account) = account {
        agent = crate::agents::set_account(&st.app.store, &agent.id, &account)?;
    }
    if let Some(model) = model {
        agent = crate::agents::set_model(&st.app.store, &agent.id, &model).map_err(|_| super::bad("That agent could not be saved."))?;
    }
    if let Some(look) = look {
        agent = crate::agents::set_look(&st.app.store, &agent.id, look)?;
    }
    Ok(Json(agent_json(st, &agent)))
}

pub(super) async fn list_named_agents(State(st): super::S) -> super::ApiResult {
    let mut rows = vec![json!({"id": "heron", "name": crate::agents::main_agent_name(&st.app.store), "call_names": ["heron"], "instructions": "", "mode_ceiling": st.app.policy.mode().name(), "model": null, "account": null, "senses": crate::senses::json(&st.app.cfg()), "identity": crate::agents::Identity::default(), "look": crate::looks::heron(&st.app.store)})];
    for agent in crate::agents::list(&st.app.store)? {
        rows.push(agent_json(&st, &agent));
    }
    Ok(Json(json!(rows)))
}

/// Ready-made identities for a new agent.
pub(super) async fn list_starters() -> super::ApiResult {
    Ok(Json(json!(crate::agents::STARTERS)))
}

pub(super) async fn add_named_agent(State(st): super::S, Json(b): Json<Value>) -> super::ApiResult {
    let model = agent_model_field(&b)?;
    let account = agent_account_field(&st, &b)?;
    let identity = agent_identity_field(&b)?;
    let look = agent_look_field(&b)?;
    let name = b.get("name").and_then(|v| v.as_str()).unwrap_or("");
    let instructions = b.get("instructions").and_then(|v| v.as_str()).unwrap_or("");
    let ceiling = b.get("mode_ceiling").and_then(|v| v.as_str()).filter(|s| !s.is_empty()).unwrap_or("ask");
    let call_names = b.get("call_names").and_then(|v| v.as_array()).map(|a| a.iter().filter_map(|v| v.as_str().map(str::to_string)).collect()).unwrap_or_else(|| vec![name.trim().to_string()]);
    match crate::agents::create(&st.app.store, name, instructions, ceiling, call_names) {
        Ok(agent) => save_choices(&st, agent, identity, account, model, look),
        Err(e) => {
            let msg = e.to_string();
            if msg.contains("name_taken") {
                Err(super::ApiError(StatusCode::CONFLICT, "An agent already uses that name.".into()))
            } else {
                Err(super::bad("Give the agent a name that is not reserved."))
            }
        }
    }
}

pub(super) fn voice_error(msg: &str) -> super::ApiError {
    if msg.contains("default_agent") {
        super::ApiError(StatusCode::CONFLICT, "Heron is edited in Settings.".into())
    } else if msg.contains("unknown_agent") {
        super::ApiError(StatusCode::NOT_FOUND, "That agent is not on this computer.".into())
    } else {
        super::bad(msg)
    }
}

pub(super) async fn edit_named_agent(State(st): super::S, Path(id): Path<String>, Json(b): Json<Value>) -> super::ApiResult {
    let model = agent_model_field(&b)?;
    let account = agent_account_field(&st, &b)?;
    let identity = agent_identity_field(&b)?;
    let look = agent_look_field(&b)?;
    // Heron's look is the one thing about it that is edited here. The rest is in Settings.
    if id == "heron" {
        if let (Some(look), Some(1)) = (&look, b.as_object().map(|o| o.len())) {
            crate::looks::set_heron(&st.app.store, look.as_ref())?;
            return Ok(Json(json!({"id": "heron", "name": crate::agents::main_agent_name(&st.app.store), "look": crate::looks::heron(&st.app.store)})));
        }
    }
    let name = b.get("name").and_then(|v| v.as_str()).unwrap_or("");
    let instructions = b.get("instructions").and_then(|v| v.as_str());
    let ceiling = b.get("mode_ceiling").and_then(|v| v.as_str()).filter(|s| !s.is_empty());
    let call_names = b.get("call_names").and_then(|v| v.as_array()).map(|names| names.iter().filter_map(|v| v.as_str().map(str::to_string)).collect()).unwrap_or_default();
    if let (Some(engine), Some(voice_id)) = (b.get("voice_engine").and_then(|v| v.as_str()), b.get("voice_id").and_then(|v| v.as_str())) {
        let voice = crate::voices::AgentVoice { engine: engine.to_string(), voice_id: voice_id.to_string() };
        // Saved under the config lock, against Agent Link as it is now: a settings change turning
        // Agent Link on cannot pass its check between this one's check and its save.
        st.app.with_settings_locked(|cfg| crate::agents::set_voice(&st.app.store, &id, voice, cfg.agent.agent_link)).map_err(|e| voice_error(&e.to_string()))?;
    }
    match crate::agents::update(&st.app.store, &id, name, instructions, ceiling, call_names) {
        Ok(agent) => save_choices(&st, agent, identity, account, model, look),
        Err(e) => {
            let msg = e.to_string();
            if msg.contains("unknown_agent") {
                Err(super::ApiError(StatusCode::NOT_FOUND, "That agent is not on this computer.".into()))
            } else if msg.contains("default_agent") {
                Err(super::ApiError(StatusCode::CONFLICT, "Heron is edited in Settings.".into()))
            } else if msg.contains("name_taken") {
                Err(super::ApiError(StatusCode::CONFLICT, "An agent already uses that name.".into()))
            } else {
                Err(super::bad("That agent could not be saved."))
            }
        }
    }
}

pub(super) async fn archive_named_agent(State(st): super::S, Path(id): Path<String>) -> super::ApiResult {
    match crate::agents::remove(&st.app.store, &id) {
        Ok(true) => Ok(Json(json!({"deleted": true}))),
        Ok(false) => Err(super::ApiError(StatusCode::NOT_FOUND, "That agent is not on this computer.".into())),
        Err(_) => Err(super::ApiError(StatusCode::CONFLICT, "Heron is the default agent and stays.".into())),
    }
}

pub(super) fn routes() -> Router<Arc<super::ServerState>> {
    Router::new()
        .route("/agents", get(list_named_agents).post(add_named_agent))
        .route("/agent-starters", get(list_starters))
        .route("/agents/{id}", post(edit_named_agent).delete(archive_named_agent))
}

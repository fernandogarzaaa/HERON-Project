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

/// The ID selects a local template. No policy or harness in a request can replace its defaults.
pub(super) fn starter_field(body: &mut Value) -> Result<Option<&'static crate::agents::Starter>, ApiError> {
    let Some(id) = body.get("starter") else { return Ok(None) };
    let starter = id.as_str().and_then(crate::agents::find_starter).ok_or_else(|| bad("That ready-made helper is not on this computer."))?;
    if body.get("name").is_none_or(|name| name.as_str().is_some_and(|s| s.trim().is_empty())) {
        if let Some(name) = starter.default_name {
            body["name"] = json!(name);
        }
    }
    if body["look"].is_null() {
        if let Some(look) = starter.look {
            body["look"] = json!(look);
        }
    }
    Ok(Some(starter))
}

pub(super) fn office_changed(st: &super::ServerState) {
    st.app.events.publish("", "", json!({"type": "office_changed"}));
}

pub(super) async fn add_named_agent(State(st): super::S, Json(mut b): Json<Value>) -> super::ApiResult {
    let starter = starter_field(&mut b)?;
    let model = agent_model_field(&b)?;
    let account = agent_account_field(&st, &b)?;
    let identity = agent_identity_field(&b)?;
    let look = agent_look_field(&b)?;
    let name = b.get("name").and_then(|v| v.as_str()).unwrap_or("");
    let instructions = match b.get("instructions").and_then(Value::as_str) {
        Some(text) => text.to_string(),
        None => starter.map(|s| s.instructions_with_skills()).unwrap_or_default(),
    };
    let ceiling = b.get("mode_ceiling").and_then(|v| v.as_str()).filter(|s| !s.is_empty()).unwrap_or("ask");
    let call_names = b.get("call_names").and_then(|v| v.as_array()).map(|a| a.iter().filter_map(|v| v.as_str().map(str::to_string)).collect()).unwrap_or_else(|| vec![name.trim().to_string()]);
    let agent = crate::agents::create_with(&st.app.store, name, &instructions, ceiling, call_names, |agent, _| {
        agent.identity = identity.unwrap_or_default();
        agent.look = look.flatten();
        agent.account = account.filter(|id| !id.is_empty());
        agent.model = model.filter(|id| !id.is_empty());
        if let Some(starter) = starter {
            starter.apply(agent)?;
        }
        Ok(())
    }).map_err(|e| match e.to_string().as_str() {
        "name_taken" => ApiError(StatusCode::CONFLICT, "An agent already uses that name.".into()),
        "bad_agent name" | "bad_agent call_names" | "bad_agent reserved" => bad("Choose a visible name and call names that are not reserved."),
        _ => bad("That agent could not be saved."),
    })?;
    office_changed(&st);
    Ok(Json(agent_json(&st, &agent)))
}

pub(super) fn voice_error(msg: &str) -> super::ApiError {
    if msg.contains("default_agent") {
        super::ApiError(StatusCode::CONFLICT, "Edit the main bot in Settings.".into())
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
            super::looks::notify_look(&st);
            return Ok(Json(json!({"id": "heron", "name": crate::agents::main_agent_name(&st.app.store), "look": crate::looks::heron(&st.app.store)})));
        }
    }
    let name = b.get("name").and_then(|v| v.as_str()).unwrap_or("");
    let instructions = b.get("instructions").and_then(|v| v.as_str());
    let ceiling = b.get("mode_ceiling").and_then(|v| v.as_str()).filter(|s| !s.is_empty());
    let call_names = b.get("call_names").map(|v| serde_json::from_value(v.clone())).transpose()
        .map_err(|_| bad("Call names must be a list of names."))?;
    let voice = match (b.get("voice_engine"), b.get("voice_id")) {
        (None, None) => None,
        (Some(Value::String(engine)), Some(Value::String(voice_id))) => {
            Some(crate::voices::AgentVoice { engine: engine.clone(), voice_id: voice_id.clone() })
        }
        _ => return Err(bad("Choose a voice and its engine together.")),
    };
    let fields = crate::agents::AgentEdit { name, instructions, mode_ceiling: ceiling, call_names, voice, identity, account, model, look };
    let saved = crate::agents::update_fields(&st.app.store, &id, fields).map_err(|e| match e.to_string().as_str() {
        msg @ ("unknown_agent" | "default_agent") => voice_error(msg),
        "bad_agent voice" => voice_error(&e.root_cause().to_string()),
        "name_taken" => ApiError(StatusCode::CONFLICT, "An agent already uses that name.".into()),
        _ => bad("That agent could not be saved."),
    })?;
    if b.get("look").is_some() {
        super::looks::notify_look(&st);
    }
    if b.as_object().is_some_and(|body| body.keys().any(|key| key != "look")) {
        office_changed(&st);
    }
    Ok(Json(agent_json(&st, &saved)))
}

/// The names a new or renamed agent can't have.
fn taken_names(st: &super::ServerState, but: &str) -> Result<Vec<String>, ApiError> {
    let mut taken = vec![crate::agents::main_agent_name(&st.app.store)];
    for agent in crate::agents::list(&st.app.store)?.into_iter().filter(|a| a.id != but) {
        taken.push(agent.name);
        taken.extend(agent.call_names);
    }
    Ok(taken)
}

/// Fill in a new agent from the owner's words. Plain code finds the ready-made helper that fits, which brings
/// the instructions and the limits. The model makes the character. Nothing is saved.
async fn draft_agent(State(st): super::S, Json(b): Json<Value>) -> super::ApiResult {
    let words = looks::words(&b)?;
    let model = looks::describer(&st)?;
    let (starter, taken) = (crate::agent_setup::starter_for(words), taken_names(&st, "")?);
    let made = looks::answered(crate::new_bot::describe(&*st.app.llm, &model, None, words, &taken)).await;
    let (draft, note) = match (made, starter) {
        (Ok(made), _) => {
            looks::count(&st, &made.usage);
            (made.draft, made.note)
        }
        // A model that is away is no reason to stop when a ready-made helper fits.
        (Err(_), Some(s)) => {
            let identity = crate::agents::Identity { title: s.title.into(), personality: s.personality.into(), expertise: s.expertise.iter().map(|e| (*e).into()).collect() };
            let look = s.look.map_or_else(|| crate::looks::Look::from_seed(words), crate::agents::StarterLook::to_look);
            let name = crate::new_bot::free_name(s.default_name.unwrap_or(s.title), &taken);
            (crate::new_bot::Draft { name, identity, look }, "Your AI model didn't answer, so this is a ready-made helper. You can change it.".into())
        }
        (Err(e), None) => return Err(e),
    };
    let desktop = st.app.policy.mode();
    let ceiling = match starter {
        Some(s) => s.capped_mode(desktop.name())?,
        None => crate::permissions::cap_mode(desktop, crate::permissions::Mode::Ask).name().into(),
    };
    let asked = format!("What the user wants from you: {words}");
    let instructions = starter.map_or_else(|| asked.clone(), |s| format!("{}\n\n{asked}", s.instructions_with_skills()));
    Ok(Json(json!({"name": draft.name, "identity": draft.identity, "look": draft.look, "instructions": instructions, "mode_ceiling": ceiling, "starter": starter.map(|s| s.id), "note": note})))
}

/// What the owner's words would change about an agent, to look at first. Nothing is saved.
async fn suggest_change(State(st): super::S, Path(id): Path<String>, Json(b): Json<Value>) -> super::ApiResult {
    let words = looks::words(&b)?;
    let agent = crate::agents::list(&st.app.store)?.into_iter().find(|a| a.id == id).ok_or_else(|| voice_error("unknown_agent"))?;
    let model = looks::describer(&st)?;
    let made = looks::answered(crate::agent_setup::suggest(&*st.app.llm, &model, &agent, words, &taken_names(&st, &id)?)).await?;
    looks::count(&st, &made.usage);
    let note = if made.note.is_empty() && made.change.is_empty() { "Nothing would change. Say it another way.".into() } else { made.note };
    Ok(Json(json!({"change": made.change, "note": note})))
}

/// Who Heron would give a piece of work to: the main agent, one agent, or a team. Plain code; nothing starts.
async fn pick_for(State(st): super::S, Json(b): Json<Value>) -> super::ApiResult {
    use crate::team::{assign, candidate, Pick};
    let goal = b["goal"].as_str().unwrap_or("").trim();
    let (cfg, store) = (st.app.cfg(), &st.app.store);
    let pick = |a: &crate::agents::NamedAgent| Pick { agent: Some(a.id.clone()), account: None };
    // An agent whose account can't work now is passed over.
    let able: Vec<_> = crate::agents::list(store)?.into_iter().filter(|a| candidate(&cfg, store, &pick(a)).is_ok()).collect();
    let chosen = crate::agent_setup::who_fits(goal, &able);
    let members: Vec<Pick> = chosen.iter().map(|a| pick(a)).collect();
    let names: Vec<String> = chosen.iter().map(|a| a.name.clone()).collect();
    let (kind, roles, line) = match &chosen[..] {
        [] => ("main", None, format!("{} does it, and asks your other agents when that helps.", crate::agents::main_agent_name(store))),
        [one] => ("agent", None, format!("{} does it.", one.name)),
        _ => {
            let bots = members.iter().map(|p| candidate(&cfg, store, p)).collect::<Result<Vec<_>>>()?;
            let roles = assign(&bots)?;
            let [lead, builder, reviewer, researcher] = roles;
            ("team", Some(json!({"lead": lead, "builder": builder, "reviewer": reviewer, "researcher": researcher})), crate::agent_setup::who_does_what(&names, roles))
        }
    };
    Ok(Json(json!({"kind": kind, "members": members, "names": names, "roles": roles, "line": line})))
}

/// Put an agent away. It can come back ([`restore_agent`]).
pub(super) async fn archive_named_agent(State(st): super::S, Path(id): Path<String>) -> super::ApiResult {
    match crate::agents::archive(&st.app.store, &id) {
        Ok(true) => {
            office_changed(&st);
            Ok(Json(json!({"archived": true})))
        }
        Ok(false) => Err(super::ApiError(StatusCode::NOT_FOUND, "That agent is not on this computer.".into())),
        Err(_) if id == "heron" => Err(super::ApiError(StatusCode::CONFLICT, "The main bot cannot be archived.".into())),
        Err(e) => Err(e.into()),
    }
}

async fn list_archived(State(st): super::S) -> super::ApiResult {
    let rows: Vec<Value> = crate::agents::archived(&st.app.store)?.iter().map(|a| json!({"id": a.agent.id, "name": a.agent.name, "title": a.agent.identity.title, "look": a.agent.look(), "at": a.at})).collect();
    Ok(Json(json!({"agents": rows})))
}

fn not_archived() -> ApiError {
    ApiError(StatusCode::NOT_FOUND, "That agent is not in the archive.".into())
}

async fn restore_agent(State(st): super::S, Path(id): Path<String>) -> super::ApiResult {
    let agent = crate::agents::restore(&st.app.store, &id).map_err(|e| match e.to_string().as_str() {
        "unknown_agent" => not_archived(),
        "name_taken" => ApiError(StatusCode::CONFLICT, "Another agent uses this name now. Rename that one first.".into()),
        _ => e.into(),
    })?;
    office_changed(&st);
    Ok(Json(agent_json(&st, &agent)))
}

async fn delete_archived(State(st): super::S, Path(id): Path<String>) -> super::ApiResult {
    if !crate::agents::delete_archived(&st.app.store, &id)? {
        return Err(not_archived());
    }
    Ok(Json(json!({"deleted": true})))
}

/// The latest conversations an agent leads, scheduled ones included, newest first.
async fn recent_work(State(st): super::S, Path(id): Path<String>) -> super::ApiResult {
    let store = &st.app.store;
    if id != "heron" && !crate::agents::list(store)?.iter().any(|a| a.id == id) {
        return Err(super::ApiError(StatusCode::NOT_FOUND, "That agent is not here.".into()));
    }
    let mut chats: Vec<_> = store.chats(500, true, false)?.into_iter().map(|(s, _)| s).filter(|s| crate::agents::session_agent(store, &s.id) == id).collect();
    chats.sort_by_key(|s| std::cmp::Reverse(s.updated_at));
    let running = st.running.lock().unwrap();
    let recent: Vec<Value> = chats.iter().take(5).map(|s| json!({"id": s.id, "title": s.title, "at": s.updated_at, "busy": running.contains_key(&s.id) || st.app.runs.contains(&s.id)})).collect();
    Ok(Json(json!({"sessions": recent})))
}

pub(super) fn routes() -> Router<Arc<super::ServerState>> {
    Router::new()
        .route("/agents", get(list_named_agents).post(add_named_agent))
        .route("/agent-starters", get(list_starters))
        .route("/agent-drafts", post(draft_agent))
        .route("/agent-picks", post(pick_for))
        .route("/agents/{id}", post(edit_named_agent).delete(archive_named_agent))
        .route("/agents/{id}/recent", get(recent_work))
        .route("/agents/{id}/suggest", post(suggest_change))
        .route("/archived-agents", get(list_archived))
        .route("/archived-agents/{id}", delete(delete_archived))
        .route("/archived-agents/{id}/restore", post(restore_agent))
}

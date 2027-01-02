//! State, settings, mode, toolchain, persona, usage, tools, and the risk notice.

use super::*;

/// The endpoint is OpenRouter itself over https, not an address that only mentions it
/// (`https://openrouter.ai.example`), so the key goes to the credits call only there.
pub(super) fn is_openrouter(base_url: &str) -> bool {
    url::Url::parse(base_url).is_ok_and(|u| u.scheme() == "https" && u.host_str() == Some("openrouter.ai"))
}

// ---------- state & settings ----------

pub(super) async fn get_state(State(st): super::S) -> super::ApiResult {
    let cfg = st.app.cfg();
    let unread = st.app.store.inbox(true, 100)?.len();
    let usage = st.app.usage.lock().unwrap().clone();
    let cred = crate::llm::model_credential(&cfg);
    let unrestricted = st.app.unrestricted_status();
    Ok(Json(json!({
        "name": cfg.agent.name, "version": env!("CARGO_PKG_VERSION"), "model": cfg.llm.model, "model_label": model_label(&cfg), "mode": st.app.policy.mode().name(), "unrestricted": unrestricted["active"],
        "unrestricted_mode": unrestricted,
        "workspace": st.app.workspace.display().to_string(), "has_key": cred.http_key, "model_ready": cred.model_ready, "provider": cfg.llm.provider, "demo": crate::llm::is_demo(&cfg),
        "memories": st.app.store.memory_count(), "unread": unread, "paused": st.app.paused(), "waiting": st.app.store.pending_approvals()?.len(), "onboarded": st.app.store.kv_get("onboarded").is_some(), "suggestions": st.app.store.list_suggestions(true, 50)?.len() + st.app.store.list_cards(true, 100)?.len(), "mcp": st.app.mcp_lines(), "usage": usage,
        "tools": st.app.tools.names().len(), "os": std::env::consts::OS, "sandbox": crate::sandbox::active(&cfg).name(),
        "risk_notice_accepted": crate::risk_notice::accepted(&st.app.store), "risk_notice_required": crate::risk_notice::required(),
    })))
}

/// What the app shows as "the model": the CLI provider's short name ("Claude Code") when a CLI
/// provider is in use, since `llm.model` is then unused, and the model name otherwise.
pub(super) fn model_label(cfg: &Config) -> String {
    match crate::cli_llm::spec_for(&cfg.llm.provider) {
        Some(spec) => spec.display_name.split(" (").next().unwrap_or(spec.display_name).to_string(),
        None => cfg.llm.model.clone(),
    }
}

pub(super) fn is_local(base_url: &str) -> bool {
    base_url.contains("://localhost") || base_url.contains("://127.0.0.1") || base_url.contains("://[::1]")
}

pub(super) async fn get_settings(State(st): super::S) -> super::ApiResult {
    let cfg = st.app.cfg();
    // Which key a call would really use: one entered here comes ahead of one found in the environment.
    let key_source = match cfg.api_key_from() {
        Some((_, crate::config::KeyFrom::Environment(_))) => "environment",
        Some(_) => "saved",
        None => "none",
    };
    let providers: Vec<Value> = crate::cli_llm::providers().iter().map(|s| json!({"id": s.id, "name": s.display_name, "auth": s.auth_kind, "cost": s.cost_note, "login": s.login_command, "experimental": s.experimental})).collect();
    let mut settings = json!({
        "name": cfg.agent.name, "base_url": cfg.llm.base_url, "model": cfg.llm.model, "fast_model": cfg.llm.fast_model,
        "fallback_models": cfg.llm.fallback_models.join(", "), "key_source": key_source,
        "provider": cfg.llm.provider, "cli_command": cfg.llm.cli_command, "cli_model": cfg.llm.cli_model,
        "cli_config_dir": cfg.llm.cli_config_dir, "cli_allow_agent_tools": cfg.llm.cli_allow_agent_tools,
        "cli_allow_api_key": cfg.llm.cli_allow_api_key, "cli_subscription": cfg.llm.cli_subscription,
        "allow_unattended_subscription": cfg.llm.allow_unattended_subscription, "providers": providers,
        "mode": st.app.policy.mode().name(), "daemon_mode": cfg.permissions.daemon_mode,
        "channel_ceilings": channel_ceilings_json(&st.app),
        "auto_memory": cfg.agent.auto_memory,
        "neural_memory": cfg.agent.neural_memory, "neural_available": crate::embed::neural_built_in(),
        "browser": crate::browser::find(&cfg).map(|p| p.file_stem().map(|n| n.to_string_lossy().to_string()).unwrap_or_default()), "browser_visible": cfg.agent.browser_visible,
        "workspace": st.app.workspace.display().to_string(), "home": cfg.home.display().to_string(), "max_repeats": cfg.agent.max_repeats,
        "egress": cfg.agent.egress, "egress_allow": cfg.agent.egress_allow, "deny_local_ports": cfg.agent.deny_local_ports,
        "morning_brief": cfg.agent.morning_brief, "morning_brief_at": cfg.agent.morning_brief_at,
        "watch_next_meeting": cfg.agent.watch_next_meeting, "watch_calendar_conflicts": cfg.agent.watch_calendar_conflicts,
        "watch_urgent_mail": cfg.agent.watch_urgent_mail, "quiet_hours": cfg.agent.quiet_hours,
        "allow_rules": st.app.policy.allow_rules(), "secret_storage": cfg.secret_storage(),
        "rule_notices": st.app.policy.rule_notices().into_iter().map(|(rule, notice)| json!({"rule": rule, "notice": notice})).collect::<Vec<_>>(),
        "mcp": st.app.mcp_lines(), "mcp_changed": st.app.mcp_changes().keys().collect::<Vec<_>>(),
    });
    for (key, value) in [("call_morning", json!(cfg.agent.call_morning)), ("call_morning_at", json!(cfg.agent.call_morning_at)), ("call_weekends", json!(cfg.agent.call_weekends)), ("call_waiting", json!(cfg.agent.call_waiting)), ("call_mail", json!(cfg.agent.call_mail))] {
        settings[key] = value;
    }
    let unrestricted = st.app.unrestricted_status();
    settings["unrestricted"] = unrestricted["active"].clone();
    settings["unrestricted_mode"] = unrestricted;
    settings["work_folders"] = json!(cfg.agent.work_folders);
    settings["ask_outside_sandbox"] = json!(cfg.agent.ask_outside_sandbox);
    settings["switch_accounts"] = json!(cfg.llm.switch_accounts);
    settings["deep_model"] = json!(cfg.llm.deep_model);
    settings["model_trouble"] = json!(crate::llm::standby::trouble_now(&st.app.store, crate::accounts::SETTINGS, &cfg));
    settings["browser_minimized"] = json!(cfg.agent.browser_minimized);
    settings["model_context_limit"] = json!(cfg.agent.model_context_limit);
    settings["handoff_threshold"] = json!(cfg.agent.handoff_threshold);
    settings["organism_max_iterations"] = json!(cfg.agent.organism_max_iterations);
    settings["keep_working"] = json!(cfg.agent.keep_working);
    settings["local_reviewer"] = json!(cfg.agent.local_reviewer);
    settings["wake_word"] = json!(cfg.agent.wake_word);
    settings["wake_phrase"] = json!(cfg.agent.wake_phrase);
    settings["run_snapshots"] = json!(cfg.agent.run_snapshots);
    settings["agent_link"] = json!(cfg.agent.agent_link);
    settings["link_owner_verdict"] = json!(cfg.agent.link_owner_verdict);
    settings["voice_engine"] = json!(cfg.agent.voice_engine);
    settings["voice_id"] = json!(cfg.agent.voice_id);
    settings["espeak_path"] = json!(cfg.agent.espeak_path);
    settings["read_replies_aloud"] = json!(cfg.agent.read_replies_aloud);
    settings["urgent_senders"] = json!(cfg.agent.urgent_senders);
    settings["conversations_expire_after_days"] = json!(cfg.conversations.expire_after_days);
    settings["privacy_mode"] = json!(cfg.privacy.mode.as_str());
    Ok(Json(settings))
}

pub(super) async fn set_settings(State(st): super::S, Json(body): Json<Value>) -> super::ApiResult {
    if save_settings(&st.app, &body)? {
        crate::browser::shutdown().await; // the next use starts it the new way
    }
    get_settings(State(st)).await
}

/// Save what a `POST /api/settings` body asks for. True when the browser must be restarted for it.
pub(crate) fn save_settings(app: &App, body: &Value) -> std::result::Result<bool, super::ApiError> {
    // Every value is checked first, on a copy, so a bad one changes nothing, the API key included.
    let name = main_name_field(body)?;
    if let Some(name) = name {
        crate::agents::check_main_name(&app.store, name).map_err(name_error)?;
    }
    let mut preview = (*app.cfg()).clone();
    apply_settings(body, &mut preview)?;
    let workspace = workspace_from(body, app)?;
    super::voice::check_voice_settings(app, body, &preview.agent)?;
    let text = |k: &str| body.get(k).and_then(|v| v.as_str()).map(|s| s.trim().to_string());
    // Read before the key is touched, so a bad value here changes nothing.
    let ceilings = channel_ceilings_from(body)?;
    let mode = text("mode").map(|v| Mode::parse(&v)).transpose()?;
    // `"remove_api_key": true` deletes the saved key (the Mac's Settings › Model › Remove). An empty
    // `api_key` still keeps it, so a form that never touched the field cannot clear it by accident.
    // The key as it was, so that a save that fails leaves it with the address it was entered for.
    let new_key = text("api_key").filter(|k| !k.is_empty());
    let removes = body.get("remove_api_key").and_then(Value::as_bool) == Some(true);
    let key_before = (new_key.is_some() || removes).then(|| app.cfg().stored_api_key().unwrap_or_default());
    if removes {
        app.cfg().store_api_key("")?;
    }
    if let Some(key) = new_key {
        app.cfg().store_api_key(&key)?;
        // A new key starts with a clean record: whatever the last one was refused for is over.
        let _ = crate::accounts::clear_limit(&app.store, crate::accounts::SETTINGS);
    }
    // Applied to the settings as they are when they are saved, never to a copy held across an await.
    // A mode chosen here is made live under the save's lock, so it ends as the file says, and it is
    // the user's explicit choice, so it is written even when `--mode` already set the same one.
    // Channel ceilings are stored for the desktop settings screen only. A channel turn
    // cannot raise its own ceiling; it reads the row this endpoint writes.
    let chosen: &[&str] = if mode.is_some() { &["permissions.mode"] } else { &[] };
    let mut restart_browser = false;
    let before = app.cfg().agent.clone();
    let saved = app.update_config_choosing(ConfigChange::try_edit(|cfg| {
        if let Some(name) = name {
            crate::agents::check_main_name(&app.store, name)?;
        }
        restart_browser = body.get("browser_visible").and_then(|v| v.as_bool()).is_some_and(|v| v != cfg.agent.browser_visible)
            || body.get("browser_minimized").and_then(|v| v.as_bool()).is_some_and(|v| v != cfg.agent.browser_minimized);
        apply_settings(body, cfg).map_err(|e| anyhow::anyhow!(e.1))?;
        if let Some(folder) = &workspace {
            cfg.agent.workspace = folder.clone();
        }
        // A key entered here belongs to the service it was entered for, and from now on comes ahead
        // of any key in the environment. Removing it forgets that too.
        if body.get("api_key").and_then(Value::as_str).is_some_and(|k| !k.trim().is_empty()) {
            cfg.llm.key_saved_for = crate::accounts::origin(&cfg.llm.base_url).unwrap_or_default();
        } else if body.get("remove_api_key").and_then(Value::as_bool) == Some(true) {
            cfg.llm.key_saved_for.clear();
        }
        // Checked again under the config lock, against the settings as they are now: two requests
        // that each passed on their own copy (one picking the cloned voice, one turning Agent Link
        // on) cannot both be saved.
        super::voice::check_voice_settings(app, body, &cfg.agent).map_err(|e| anyhow::anyhow!(e.1))
    }).setting_mode(mode), chosen);
    if let (Err(_), Some(before)) = (&saved, &key_before) {
        if let Err(e) = app.cfg().store_api_key(before) {
            eprintln!("heron: the settings were not saved, and the earlier API key could not be put back: {e:#}");
        }
    }
    saved.map_err(name_error)?;
    crate::owner_call::settings_changed(&app.store, &before, &app.cfg().agent, &crate::brief::Clock::local_now())?;
    app.policy.set_local_review(app.cfg().agent.local_reviewer);
    // Turning Agent Link off deletes the face and voice templates, so turning it on again starts
    // with enrollment.
    if body.get("agent_link").and_then(Value::as_bool) == Some(false) {
        crate::link::enrollment::delete(&app.store).map_err(|e| super::ApiError(StatusCode::INTERNAL_SERVER_ERROR, format!("{e:#}")))?;
    }
    for (channel, ceiling) in ceilings {
        app.store.set_channel_ceiling(&channel, &ceiling).map_err(|e| super::bad(&e.to_string()))?;
    }
    Ok(restart_browser)
}

/// Save what Heron changes about itself when its owner asks ([`crate::own_settings`]): the parts of a
/// `POST /api/settings`, a `/api/usage` and a `/api/awareness` body. Each is checked as those are.
pub(crate) async fn save_own(app: &App, settings: &Value, usage: &Value, awareness: &Value) -> anyhow::Result<()> {
    let sets = |body: &Value| body.as_object().is_some_and(|b| !b.is_empty());
    if sets(settings) && save_settings(app, settings).map_err(|e| anyhow::anyhow!(e.1))? {
        crate::browser::shutdown().await;
    }
    if sets(usage) || sets(awareness) {
        app.update_config(ConfigChange::edit(|cfg| {
            apply_usage(usage, cfg);
            super::watchers::apply_awareness(awareness, cfg);
        }))?;
    }
    Ok(())
}

/// Saved ceilings for the desktop settings screen. A channel with no row is ask.
pub(super) fn channel_ceilings_json(app: &App) -> Value {
    let mut map = serde_json::Map::new();
    for channel in crate::permissions::CHANNELS {
        let stored = app.store.channel_ceiling(channel).ok().flatten();
        map.insert(channel.to_string(), json!(crate::permissions::channel_ceiling_or_default(stored.as_deref()).name()));
    }
    Value::Object(map)
}

pub(super) fn channel_ceilings_from(body: &Value) -> std::result::Result<Vec<(String, String)>, super::ApiError> {
    let Some(value) = body.get("channel_ceilings") else { return Ok(vec![]) };
    let map = value.as_object().ok_or_else(|| super::bad("channel_ceilings must be an object of channel names to readonly, ask, or auto."))?;
    let mut parsed = Vec::new();
    for (channel, ceiling) in map {
        if !crate::permissions::CHANNELS.contains(&channel.as_str()) {
            return Err(super::bad(&format!("Unknown channel '{channel}'.")));
        }
        let ceiling = ceiling.as_str().ok_or_else(|| super::bad("A channel ceiling must be readonly, ask, or auto."))?;
        let mode = crate::permissions::parse_channel_ceiling(ceiling).map_err(|e| super::bad(&e.to_string()))?;
        parsed.push((channel.clone(), mode.name().to_string()));
    }
    Ok(parsed)
}

/// Set in `cfg` what a `POST /api/settings` body asks for, or say what in it is wrong.
pub(super) fn apply_settings(body: &Value, cfg: &mut Config) -> std::result::Result<(), super::ApiError> {
    let text = |k: &str| body.get(k).and_then(|v| v.as_str()).map(|s| s.trim().to_string());
    if let Some(v) = text("name").filter(|v| !v.is_empty()) {
        cfg.agent.name = v;
    }
    if let Some(v) = text("base_url").filter(|v| v.eq_ignore_ascii_case("demo")) {
        cfg.llm.move_to(v);
    } else if let Some(v) = text("base_url").filter(|v| !v.is_empty()) {
        let u = url::Url::parse(&v).map_err(|_| super::bad("The endpoint URL is not valid. It should look like https://openrouter.ai/api/v1"))?;
        if !matches!(u.scheme(), "http" | "https") {
            return Err(super::bad("The endpoint URL must start with http:// or https://"));
        }
        cfg.llm.move_to(v);
    }
    if text("api_key").is_some_and(|k| !k.is_empty()) && !cfg.llm.endpoint_takes_a_key() {
        return Err(super::bad("This address starts with http://, so the key would travel unprotected. Use an https:// address."));
    }
    if let Some(v) = text("model").filter(|v| !v.is_empty()) {
        cfg.llm.model = v;
    }
    if let Some(v) = text("fast_model") {
        cfg.llm.fast_model = v;
    }
    if let Some(v) = text("deep_model") {
        cfg.llm.deep_model = v;
    }
    if let Some(v) = text("fallback_models") {
        cfg.llm.fallback_models = v.split(',').map(|s| s.trim().to_string()).filter(|s| !s.is_empty()).collect();
    }
    if let Some(v) = text("provider") {
        if v != "http" && !v.eq_ignore_ascii_case("anthropic") && crate::cli_llm::spec_for(&v).is_none() {
            return Err(super::bad(
                "Unknown provider. Pick \"http\", \"anthropic\", or one of the ids listed by `heron providers`.",
            ));
        }
        let v = if v.eq_ignore_ascii_case("anthropic") { "anthropic".to_string() } else { v };
        // A model name belongs to one CLI: switching drops it, so Claude Code is never started with
        // an OpenCode model. A cli_model in the same body is applied below.
        if v != cfg.llm.provider {
            cfg.llm.cli_model.clear();
        }
        cfg.llm.provider = v;
    }
    if let Some(v) = text("cli_command") {
        cfg.llm.cli_command = v;
    }
    if let Some(v) = text("cli_model") {
        crate::cli_llm::check_cli_model(&v).map_err(|_| super::bad("The model name can't start with - or hold control characters."))?;
        cfg.llm.cli_model = v;
    }
    if let Some(v) = text("cli_config_dir") {
        cfg.llm.cli_config_dir = v;
    }
    if let Some(v) = body.get("cli_allow_agent_tools").and_then(|v| v.as_bool()) {
        cfg.llm.cli_allow_agent_tools = v;
    }
    if let Some(v) = body.get("cli_allow_api_key") {
        cfg.llm.cli_allow_api_key = match v {
            Value::Bool(b) => crate::config::ApiKeyAllow::Bool(*b),
            Value::Array(ids) => crate::config::ApiKeyAllow::List(
                ids.iter().map(|id| id.as_str().map(|s| s.trim().to_string()).ok_or_else(|| super::bad("cli_allow_api_key must be true, false or a list of provider ids."))).collect::<std::result::Result<Vec<_>, _>>()?,
            ),
            _ => return Err(super::bad("cli_allow_api_key must be true, false or a list of provider ids.")),
        };
    }
    if let Some(v) = body.get("cli_subscription") {
        let Some(map) = v.as_object() else { return Err(super::bad("cli_subscription must be an object of {\"<provider id>\": true or false}.")) };
        let mut subs = std::collections::BTreeMap::new();
        for (id, flag) in map {
            let Some(flag) = flag.as_bool() else { return Err(super::bad("cli_subscription must be an object of {\"<provider id>\": true or false}.")) };
            subs.insert(id.clone(), flag);
        }
        cfg.llm.cli_subscription = subs;
    }
    if let Some(v) = body.get("switch_accounts").and_then(|v| v.as_bool()) {
        cfg.llm.switch_accounts = v;
    }
    if let Some(v) = body.get("allow_unattended_subscription").and_then(|v| v.as_bool()) {
        cfg.llm.allow_unattended_subscription = v;
    }
    if let Some(v) = text("daemon_mode") {
        Mode::parse(&v)?;
        cfg.permissions.daemon_mode = v;
    }
    if let Some(v) = text("mode") {
        Mode::parse(&v)?;
        cfg.permissions.mode = v;
    }
    if let Some(v) = body.get("auto_memory").and_then(|v| v.as_bool()) {
        cfg.agent.auto_memory = v;
    }
    if let Some(v) = body.get("browser_visible").and_then(|v| v.as_bool()) {
        cfg.agent.browser_visible = v;
    }
    if let Some(v) = body.get("browser_minimized").and_then(|v| v.as_bool()) {
        cfg.agent.browser_minimized = v;
    }
    if let Some(v) = body.get("neural_memory").and_then(|v| v.as_bool()) {
        cfg.agent.neural_memory = v && crate::embed::neural_built_in();
    }
    if let Some(v) = body.get("max_repeats") {
        let n = v.as_u64().and_then(|n| u32::try_from(n).ok()).ok_or_else(|| super::bad("max_repeats must be 0 or at least 2."))?;
        if n == 1 {
            return Err(super::bad("max_repeats must be 0 or at least 2."));
        }
        cfg.agent.max_repeats = n;
    }
    if let Some(v) = body.get("model_context_limit") {
        cfg.agent.model_context_limit = v.as_u64().ok_or_else(|| super::bad("model_context_limit must be a number of tokens."))?;
    }
    if let Some(v) = body.get("handoff_threshold") {
        cfg.agent.handoff_threshold = v.as_f64().filter(|n| n.is_finite() && *n > 0.0 && *n <= 1.0).ok_or_else(|| super::bad("handoff_threshold must be greater than 0 and at most 1."))?;
    }
    if let Some(v) = body.get("organism_max_iterations") {
        cfg.agent.organism_max_iterations = v.as_u64().and_then(|n| u32::try_from(n).ok()).filter(|n| *n >= 1).ok_or_else(|| super::bad("organism_max_iterations must be at least 1."))?;
    }
    if let Some(v) = body.get("egress") {
        let v = v.as_str().map(str::trim).filter(|v| matches!(*v, "allowlist" | "open")).ok_or_else(|| super::bad("egress must be \"allowlist\" or \"open\"."))?;
        cfg.agent.egress = v.to_string();
    }
    if let Some(v) = body.get("egress_allow") {
        let entries = v.as_array().ok_or_else(|| super::bad("egress_allow must be a list of host names."))?;
        let mut hosts = vec![];
        for entry in entries {
            let host = entry.as_str().map(|s| s.trim().to_string()).ok_or_else(|| super::bad(&format!("Not a host name: {entry}.")))?;
            crate::egress::validate_host(&host).map_err(|e| super::bad(&e.to_string()))?;
            hosts.push(host);
        }
        cfg.agent.egress_allow = hosts;
    }
    if let Some(v) = body.get("deny_local_ports") {
        let entries = v.as_array().ok_or_else(|| super::bad("deny_local_ports must be a list of port numbers."))?;
        let mut ports = vec![];
        for entry in entries {
            let port = entry.as_u64().and_then(|p| u16::try_from(p).ok()).ok_or_else(|| super::bad("deny_local_ports must be a list of port numbers."))?;
            if port == 0 {
                return Err(super::bad("Port 0 can't be denied."));
            }
            ports.push(port);
        }
        cfg.agent.deny_local_ports = ports;
    }
    if let Some(v) = body.get("work_folders") {
        cfg.agent.work_folders = work_folders_from(v, cfg)?;
    }
    if let Some(v) = body.get("ask_outside_sandbox") {
        cfg.agent.ask_outside_sandbox = v.as_bool().ok_or_else(|| super::bad("ask_outside_sandbox must be true or false."))?;
    }
    if let Some(v) = body.get("morning_brief").and_then(|v| v.as_bool()) {
        cfg.agent.morning_brief = v;
    }
    if let Some(v) = text("morning_brief_at") {
        if crate::brief::parse_hm(&v).is_none() {
            return Err(super::bad("morning_brief_at must be HH:MM in 24-hour form, such as 08:00."));
        }
        cfg.agent.morning_brief_at = v;
    }
    if let Some(v) = body.get("watch_next_meeting").and_then(|v| v.as_bool()) {
        cfg.agent.watch_next_meeting = v;
    }
    if let Some(v) = body.get("watch_calendar_conflicts").and_then(|v| v.as_bool()) {
        cfg.agent.watch_calendar_conflicts = v;
    }
    if let Some(v) = body.get("watch_urgent_mail").and_then(|v| v.as_bool()) {
        cfg.agent.watch_urgent_mail = v;
    }
    if let Some(v) = text("call_morning_at") {
        if crate::brief::parse_hm(&v).is_none() {
            return Err(super::bad("call_morning_at must be HH:MM in 24-hour form, such as 08:00."));
        }
        cfg.agent.call_morning_at = v;
    }
    let on = |k: &str, now: bool| body.get(k).and_then(Value::as_bool).unwrap_or(now);
    cfg.agent.call_morning = on("call_morning", cfg.agent.call_morning);
    cfg.agent.call_weekends = on("call_weekends", cfg.agent.call_weekends);
    cfg.agent.call_waiting = on("call_waiting", cfg.agent.call_waiting);
    cfg.agent.call_mail = on("call_mail", cfg.agent.call_mail);
    if let Some(v) = text("quiet_hours") {
        if !v.is_empty() && crate::alerts::parse_quiet(&v).is_none() {
            return Err(super::bad("quiet_hours must be empty or HH:MM-HH:MM, such as 22:00-07:00."));
        }
        cfg.agent.quiet_hours = v;
    }
    if let Some(v) = body.get("keep_working").and_then(|v| v.as_bool()) {
        cfg.agent.keep_working = v;
    }
    if let Some(v) = body.get("local_reviewer").and_then(|v| v.as_bool()) {
        cfg.agent.local_reviewer = v;
    }
    if let Some(v) = body.get("wake_word").and_then(|v| v.as_bool()) {
        cfg.agent.wake_word = v;
    }
    if let Some(v) = text("wake_phrase") {
        crate::wake::check_phrase(&v).map_err(|e| super::bad(&e.to_string()))?;
        cfg.agent.wake_phrase = crate::wake::normalize(&v);
    }
    if let Some(v) = body.get("run_snapshots").and_then(|v| v.as_bool()) {
        cfg.agent.run_snapshots = v;
    }
    if let Some(v) = body.get("conversations_expire_after_days") {
        match v.as_u64() {
            Some(days @ (0 | 7 | 30 | 90)) => cfg.conversations.expire_after_days = days as u32,
            _ => return Err(super::bad("conversations_expire_after_days must be 0 (never), 7, 30 or 90.")),
        }
    }
    if let Some(v) = body.get("privacy_mode") {
        match v.as_str().and_then(crate::privacy::PrivacyMode::parse) {
            Some(mode) => cfg.privacy.mode = mode,
            None => return Err(super::bad("privacy_mode must be off, shadow, or enforce.")),
        }
    }
    if let Some(v) = body.get("agent_link").and_then(|v| v.as_bool()) {
        cfg.agent.agent_link = v;
    }
    if let Some(v) = body.get("link_owner_verdict").and_then(|v| v.as_bool()) {
        cfg.agent.link_owner_verdict = v;
    }
    if let Some(v) = text("espeak_path") {
        // The owner confirms one absolute path; PATH is never searched. A name or a path that is
        // not a program is refused here, not found to be dead at the first sentence.
        if !v.is_empty() && crate::kokoro::espeak_program(&v).is_none() {
            return Err(super::bad("espeak_path must be empty or the absolute path to the espeak-ng program."));
        }
        cfg.agent.espeak_path = v;
    }
    if let Some(v) = text("voice_engine") {
        cfg.agent.voice_engine = v;
    }
    if let Some(v) = text("voice_id") {
        cfg.agent.voice_id = v;
    }
    if let Some(v) = body.get("read_replies_aloud").and_then(|v| v.as_bool()) {
        cfg.agent.read_replies_aloud = v;
    }
    if let Some(v) = body.get("urgent_senders") {
        cfg.agent.urgent_senders = crate::link::triage::parse_urgent_senders(v).map_err(|e| super::bad(&e))?;
    }
    Ok(())
}

/// What the toolchain check found, for `GET /api/toolchain` and the trust that follows it.
pub(super) fn toolchain_json(state: &crate::toolchain::ToolchainState) -> Value {
    match state {
        crate::toolchain::ToolchainState::Trusted => json!({"state": "trusted"}),
        crate::toolchain::ToolchainState::NoBaseline => json!({"state": "no_baseline"}),
        crate::toolchain::ToolchainState::Changed { toolchains, files, since, during } => {
            let files: Vec<String> = files.iter().map(|f| if toolchains.len() > 1 { format!("{}:{}", f.toolchain, f.path) } else { f.path.clone() }).collect();
            json!({"state": "changed", "toolchains": toolchains, "files": files, "since": since, "during": during})
        }
    }
}

pub(super) async fn get_toolchain(State(st): super::S) -> super::ApiResult {
    let (store, home) = (st.app.store.clone(), crate::toolchain::user_home());
    let state = tokio::task::spawn_blocking(move || crate::toolchain::check(&store, &home)).await.map_err(|e| anyhow::anyhow!("the toolchain check stopped: {e}"))?;
    Ok(Json(toolchain_json(&state)))
}

#[derive(Deserialize)]
pub(super) struct TrustBody {
    since: Option<i64>,
}

/// The owner trusts the toolchain as it is now. Only this authenticated route re-trusts it.
pub(super) async fn trust_toolchain(State(st): super::S, Json(b): Json<TrustBody>) -> super::ApiResult {
    let (store, home) = (st.app.store.clone(), crate::toolchain::user_home());
    let trusted = tokio::task::spawn_blocking(move || crate::toolchain::trust_current(&store, &home, b.since)).await.map_err(|e| anyhow::anyhow!("the toolchain check stopped: {e}"))?;
    match trusted {
        Ok(state) => Ok(Json(toolchain_json(&state))),
        Err(e) if e.downcast_ref::<crate::toolchain::StaleSince>().is_some() => Err(super::ApiError(StatusCode::CONFLICT, e.to_string())),
        Err(e) => Err(e.into()),
    }
}

#[derive(Deserialize)]
pub(super) struct ModeBody {
    mode: String,
}

pub(super) async fn set_mode(State(st): super::S, Json(b): Json<ModeBody>) -> super::ApiResult {
    let mode = Mode::parse(&b.mode)?;
    // The config file stays the one source of truth, so the mode survives a restart. It is the
    // user's explicit choice, so it is written even when `--mode` already set the same mode, and
    // made live under the save's lock.
    st.app.set_mode(mode)?;
    Ok(Json(json!({"mode": st.app.policy.mode().name(), "unrestricted": st.app.policy.unrestricted(), "unrestricted_mode": st.app.unrestricted_status()})))
}

#[derive(Deserialize)]
pub(super) struct UnrestrictedBody {
    on: bool,
    /// The owner was shown what the mode does and agreed. Needed to turn it on.
    #[serde(default)]
    understood: bool,
}

/// Turn unrestricted mode on or off. Only from this computer: a phone has no such request, and
/// another device is refused before it gets here and again here.
pub(super) async fn set_unrestricted(State(st): super::S, peer: Option<axum::Extension<ConnectInfo<std::net::SocketAddr>>>, Json(b): Json<UnrestrictedBody>) -> super::ApiResult {
    if super::auth::from_another_device(&st, peer.map(|p| p.0).as_ref()) {
        return Err(super::ApiError(StatusCode::FORBIDDEN, "Unrestricted mode is turned on and off at the computer Heron runs on.".into()));
    }
    if b.on && !b.understood {
        return Err(super::bad("Unrestricted mode is turned on in Settings › Permissions, after reading what it does."));
    }
    st.app.set_unrestricted(b.on)?;
    Ok(Json(json!({"mode": st.app.policy.mode().name(), "unrestricted": st.app.policy.unrestricted(), "unrestricted_mode": st.app.unrestricted_status()})))
}

/// The working folder of a settings request: one that exists and that Heron may open.
fn workspace_from(body: &Value, app: &App) -> std::result::Result<Option<String>, super::ApiError> {
    let Some(raw) = body.get("workspace").and_then(Value::as_str).map(str::trim).filter(|v| !v.is_empty()) else { return Ok(None) };
    let cfg = app.cfg();
    // The one in use comes back with every save, also while its disk is away.
    if raw == cfg.agent.workspace || raw == app.workspace.display().to_string() {
        return Ok(Some(raw.to_string()));
    }
    let folder = crate::permissions::expand_tilde(raw);
    if !folder.is_absolute() {
        return Err(super::bad(&format!("Give the full path of the working folder, not {raw}.")));
    }
    openable(raw, &folder, &cfg)?;
    Ok(Some(folder.display().to_string()))
}

/// Where the folder the owner typed as `raw` really is, if it exists and Heron may open it.
fn openable(raw: &str, folder: &std::path::Path, cfg: &Config) -> std::result::Result<std::path::PathBuf, super::ApiError> {
    if !folder.is_dir() {
        return Err(super::bad(&format!("There is no folder at {raw}.")));
    }
    let real = dunce::canonicalize(folder).map_err(|e| super::bad(&format!("{raw} can't be opened: {e}.")))?;
    for path in [folder, &real] {
        crate::permissions::check_workspace(path, cfg).map_err(|_| super::bad(&format!("{raw} is in a place Heron never opens, such as its own data or another app's sign-in.")))?;
    }
    Ok(real)
}

/// The work folders of a settings request: each a folder that exists and that Heron may open.
fn work_folders_from(v: &Value, cfg: &Config) -> std::result::Result<Vec<String>, super::ApiError> {
    let entries = v.as_array().ok_or_else(|| super::bad("work_folders must be a list of folders."))?;
    let mut out: Vec<String> = vec![];
    for entry in entries {
        let raw = entry.as_str().map(str::trim).filter(|s| !s.is_empty()).ok_or_else(|| super::bad(&format!("Not a folder: {entry}.")))?;
        // One already saved stays, also while its disk is away.
        if !cfg.agent.work_folders.iter().any(|f| f == raw) {
            crate::config::validate_work_folder(raw).map_err(|e| super::bad(&e.to_string()))?;
            let real = openable(raw, &crate::permissions::expand_tilde(raw), cfg)?;
            crate::config::validate_work_folder(&real.to_string_lossy()).map_err(|e| super::bad(&e.to_string()))?;
        }
        if !out.iter().any(|f| f == raw) {
            out.push(raw.to_string());
        }
    }
    Ok(out)
}

pub(super) async fn get_risk_notice(State(st): super::S) -> super::ApiResult {
    Ok(Json(json!({"version": crate::risk_notice::version(), "text": crate::risk_notice::TEXT, "accepted_version": crate::risk_notice::accepted_version(&st.app.store), "required": crate::risk_notice::required()})))
}

#[derive(Deserialize)]
pub(super) struct RiskNoticeBody {
    version: u32,
}

pub(super) async fn accept_risk_notice(State(st): super::S, Json(b): Json<RiskNoticeBody>) -> std::result::Result<StatusCode, super::ApiError> {
    if b.version != crate::risk_notice::version() {
        return Err(super::ApiError(StatusCode::CONFLICT, format!("Version {} is not the current risk notice ({}). Reload it and read it again.", b.version, crate::risk_notice::version())));
    }
    crate::risk_notice::accept(&st.app.store, b.version)?;
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Deserialize)]
pub(super) struct ServiceBody {
    on: bool,
}

/// Whether the macOS login item is installed. It is never installed on other systems.
pub(super) async fn get_service() -> super::ApiResult {
    Ok(Json(json!({"installed": crate::service::login_item_installed()})))
}

/// Install or remove the login item. The scheduler it starts is the same `heron daemon`.
pub(super) async fn set_service(State(st): super::S, Json(b): Json<ServiceBody>) -> super::ApiResult {
    st.app.cfg().ensure_home()?;
    let installed = crate::service::set_login_item(b.on, &st.app.cfg().home.join("daemon.log"))?;
    Ok(Json(json!({"installed": installed})))
}

pub(super) async fn get_profile(State(st): super::S) -> super::ApiResult {
    Ok(Json(json!({"text": crate::profile_card::load(&st.app.store)?})))
}

pub(super) async fn set_profile(State(st): super::S, Json(b): Json<Value>) -> super::ApiResult {
    let part = |key: &str| b.get(key).and_then(Value::as_str);
    let (Some(text), Some(was)) = (part("text"), part("was")) else {
        return Err(super::bad("Send the card as `text`, and the card it was made from as `was`."));
    };
    let saved = crate::profile_card::save(&st.app.store, was, text)?;
    st.app.store.audit("", "profile_card", "", "allowed", "owner edited the confirmed profile");
    Ok(Json(json!({"text": saved})))
}

pub(super) async fn get_persona(State(st): super::S) -> super::ApiResult {
    let cfg = st.app.cfg();
    let tone = crate::persona::current_traits(&st.app.store).unwrap_or_default();
    Ok(Json(json!({"text": crate::persona::load(&cfg), "is_default": crate::persona::is_default(&cfg), "name": cfg.agent.name, "max": crate::persona::MAX_CHARS, "tone": tone.to_json()})))
}

fn main_name_field(body: &Value) -> Result<Option<&str>, ApiError> {
    body.get("name").map(|name| name.as_str().ok_or_else(|| bad("The bot's name must be text."))).transpose()
}

fn name_error(error: anyhow::Error) -> ApiError {
    if error.to_string() == "name_taken" {
        ApiError(StatusCode::CONFLICT, "An agent already uses that name or call name.".into())
    } else {
        error.into()
    }
}

/// Check the name under the same lock as adding a team member, before writing a personality.
pub(super) fn save_persona(
    app: &App, name: Option<&str>, settings: Option<&dyn Fn(&mut Config)>,
    edit: impl FnOnce(&Config) -> Result<()>,
) -> Result<(), ApiError> {
    if name.is_none() && settings.is_none() {
        return app.with_settings_locked(edit).map_err(Into::into);
    }
    app.update_config(ConfigChange::try_edit(|cfg| {
        if let Some(name) = name {
            crate::agents::check_main_name(&app.store, name)?;
            cfg.agent.name = name.trim().to_string();
        }
        edit(cfg)?;
        if let Some(settings) = settings {
            settings(cfg);
        }
        Ok(())
    })).map_err(name_error)
}

pub(super) async fn set_persona(State(st): super::S, Json(b): Json<Value>) -> super::ApiResult {
    let name = main_name_field(&b)?;
    let text = b.get("text").map(|v| v.as_str().ok_or_else(|| bad("The personality must be text."))).transpose()?;
    save_persona(&st.app, name, None, |cfg| {
        if let Some(text) = text {
            let change = crate::persona::Change { text: Some(text.to_string()), note: "edited in Settings".into(), ..Default::default() };
            crate::persona::apply(cfg, &st.app.store, &change, crate::persona::Cause::Edit, crate::persona::Requester::settings())?;
        }
        Ok(())
    })?;
    get_persona(State(st)).await
}

pub(super) async fn reset_persona(State(st): super::S) -> super::ApiResult {
    crate::persona::reset_to_default(&st.app.cfg(), &st.app.store, crate::persona::Requester::settings())?;
    get_persona(State(st)).await
}

pub(super) async fn set_pause(State(st): super::S, Json(b): Json<Value>) -> super::ApiResult {
    let paused = b.get("paused").and_then(|p| p.as_bool()).unwrap_or(true);
    let failed = |_| super::bad("The pause setting could not be saved.");
    if let (false, Some(expected)) = (paused, b.get("expected_revision")) {
        let revision = expected.as_str().ok_or_else(|| super::bad("Refresh the current choices before resuming."))?;
        if !st.app.resume_if_unchanged(revision).map_err(failed)? {
            return Err(ApiError(StatusCode::CONFLICT, "Settings changed. Review them before resuming.".into()));
        }
    } else {
        st.app.try_set_paused(paused).map_err(failed)?;
    }
    Ok(Json(json!({"paused": st.app.paused()})))
}

/// Save a complete copy of the database beside it. The app keeps running while it is made.
pub(super) async fn make_backup(State(st): super::S) -> super::ApiResult {
    let store = st.app.store.clone();
    let saved = tokio::task::spawn_blocking(move || store.backup(None)).await.map_err(|e| anyhow::anyhow!("the copy could not be made: {e}"))??;
    Ok(Json(json!({"path": saved.display().to_string()})))
}

pub(super) async fn list_tools(State(st): super::S) -> super::ApiResult {
    let agent = st.app.agent(Arc::new(crate::permissions::DenyAll));
    let ctx = agent.tool_ctx("settings");
    let tools: Vec<Value> = st
        .app
        .tools
        .names()
        .into_iter()
        .filter_map(|name| st.app.tools.get(&name))
        .map(|t| {
            // Tools that never change anything need no setting.
            let risk = t.risk(&json!({}), &ctx);
            let first = t.description().split(". ").next().unwrap_or("").trim_end_matches('.').to_string();
            json!({"name": t.name(), "about": first, "setting": st.app.policy.tool_setting(t.name()), "always_safe": risk == crate::permissions::Effect::LocalRead && !t.name().starts_with("mcp__") && !["read_file", "list_dir", "search_files", "find_files", "shell"].contains(&t.name())})
        })
        .collect();
    Ok(Json(json!(tools)))
}

pub(super) async fn set_tool(State(st): super::S, Path(name): Path<String>, Json(b): Json<Value>) -> super::ApiResult {
    if st.app.tools.get(&name).is_none() {
        return Err(super::ApiError(StatusCode::NOT_FOUND, "Unknown tool.".into()));
    }
    let setting = b.get("setting").and_then(|s| s.as_str()).unwrap_or("ask");
    // Saved first (per-tool rules live in the settings file), and made live only once saved.
    st.app.set_tool_setting(&name, setting)?;
    Ok(Json(json!({"name": name, "setting": st.app.policy.tool_setting(&name)})))
}

// ---------- phone (Telegram) ----------

/// What has been used, what is left and where the month is heading.
pub(super) async fn get_usage(State(st): super::S) -> super::ApiResult {
    let cfg = st.app.cfg();
    let report = crate::usage::report(&st.app.store, &cfg, st.app.background_budget().0);
    let mut out = serde_json::to_value(&report).map_err(anyhow::Error::from)?;
    out["session"] = serde_json::to_value(st.app.usage.lock().unwrap().clone()).unwrap_or_default();
    out["background_owner"] = json!(st.app.holds_background_work());
    out["demo"] = json!(crate::llm::is_demo(&cfg));
    out["spending"] = json!(crate::spending::report(&st.app.store, &cfg)?);
    // Where the provider can say how much credit is left, show that too (OpenRouter can).
    if is_openrouter(&cfg.llm.base_url) {
        if let Some(key) = cfg.api_key() {
            let client = reqwest::Client::builder().timeout(Duration::from_secs(6)).build().map_err(anyhow::Error::from)?;
            if let Ok(resp) = client.get(format!("{}/credits", cfg.llm.base_url.trim_end_matches('/'))).bearer_auth(key).send().await {
                if let Ok(v) = resp.json::<Value>().await {
                    if let (Some(total), Some(used)) = (v["data"]["total_credits"].as_f64(), v["data"]["total_usage"].as_f64()) {
                        out["provider"] = json!({"name": "OpenRouter", "credits_bought": total, "credits_used": used, "credits_left": (total - used).max(0.0)});
                    }
                }
            }
        }
    }
    Ok(Json(out))
}

fn tokens(v: &Value) -> Option<u64> {
    v.as_u64().or_else(|| v.as_str().and_then(|s| s.replace([',', ' ', '_'], "").parse().ok()))
}

/// Set in `cfg` what a `POST /api/usage` body asks for.
fn apply_usage(b: &Value, cfg: &mut Config) {
    if let Some(v) = b.get("daily_token_limit").and_then(tokens) {
        cfg.agent.daily_token_limit = v;
    }
    if let Some(v) = b.get("monthly_token_limit").and_then(tokens) {
        cfg.agent.monthly_token_limit = v;
    }
    if let Some(v) = b.get("background_tokens_per_day").and_then(tokens) {
        cfg.agent.background_tokens_per_day = v;
    }
    if let Some(v) = b.get("routing").and_then(|v| v.as_bool()) {
        cfg.agent.routing = if v { "auto".into() } else { "off".into() };
    }
    if let Some(v) = b.get("fast_model").and_then(|v| v.as_str()) {
        cfg.llm.fast_model = v.trim().to_string();
    }
    if let Some(v) = b.get("deep_model").and_then(|v| v.as_str()) {
        cfg.llm.deep_model = v.trim().to_string();
    }
    if let Some(v) = b.get("axiom").and_then(|v| v.as_bool()) {
        cfg.axiom.enabled = v;
    }
}

/// Change the limits and whether simple requests go to the cheaper model.
pub(super) async fn set_usage(State(st): super::S, Json(b): Json<Value>) -> super::ApiResult {
    if ["daily_token_limit", "monthly_token_limit", "background_tokens_per_day"].iter().any(|k| b.get(k).is_some_and(|v| !v.is_null() && tokens(v).is_none())) {
        return Err(super::bad("Type a whole number of tokens, or 0 for no limit."));
    }
    st.app.update_config(ConfigChange::edit(|cfg| apply_usage(&b, cfg)))?;
    get_usage(State(st)).await
}

/// Set or remove spending limits, and prices of models Heron does not know.
async fn set_spending(State(st): super::S, headers: HeaderMap, Json(change): Json<crate::spending::Change>) -> super::ApiResult {
    super::connectors::local_connector_admin(&st, &headers)?;
    crate::spending::change(&st.app.store, change).map_err(|e| super::bad(&format!("{e:#}")))?;
    st.app.store.audit("usage", "spending.limits", &serde_json::to_string(&crate::spending::limits(&st.app.store)?).unwrap_or_default(), "user-local", "");
    get_usage(State(st)).await
}

pub(super) fn routes() -> Router<Arc<super::ServerState>> {
    Router::new()
        .route("/state", get(get_state))
        .route("/service", get(get_service).post(set_service))
        .route("/mode", post(set_mode))
        .route("/unrestricted", post(set_unrestricted))
        .route("/persona", get(get_persona).post(set_persona).delete(reset_persona))
        .route("/persona/versions", get(super::persona_api::list_versions))
        .route("/persona/versions/{id}/restore", post(super::persona_api::restore_version))
        .route("/persona/diff", get(super::persona_api::diff_versions))
        .route("/persona/tone", post(super::persona_api::set_tone))
        .route("/profile", get(get_profile).post(set_profile))
        .route("/pause", post(set_pause))
        .route("/backup", post(make_backup))
        .route("/tools", get(list_tools))
        .route("/tools/{name}", post(set_tool))
        .route("/usage", get(get_usage).post(set_usage))
        .route("/usage/spending", post(set_spending))
        .route("/settings", get(get_settings).post(set_settings))
        .route("/risk-notice", get(get_risk_notice).post(accept_risk_notice))
        .route("/toolchain", get(get_toolchain))
        .route("/toolchain/trust", post(trust_toolchain))
}

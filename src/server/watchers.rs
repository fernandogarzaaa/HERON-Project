//! Awareness, today, suggestions, browser handoff, and the activity log.

use super::*;

pub(super) async fn get_awareness(State(st): super::S, Query(q): Query<HashMap<String, String>>) -> super::ApiResult {
    let cfg = st.app.cfg();
    let enabled = cfg.agent.ambient_context;
    let reflection = cfg.agent.reflect;
    let owner = st.app.holds_background_work();
    let store = st.app.store.clone();
    let evidence = tokio::task::spawn_blocking(move || store.awareness_evidence(enabled, reflection, owner)).await?;
    if q.get("evidence").is_some_and(|value| value == "true") {
        let evidence = evidence.map_err(|_| super::bad("Awareness activity is unavailable."))?;
        return Ok(Json(json!({"enabled": enabled, "settings_revision": App::awareness_revision(&cfg), "evidence": evidence})));
    }
    let seen = if enabled && !st.app.paused() {
        let (store, ws) = (st.app.store.clone(), st.app.workspace.clone());
        tokio::task::spawn_blocking(move || crate::ambient::awareness(&store, &ws)).await?
    } else {
        crate::ambient::Awareness::default()
    };
    let (cards_last_pass, sessions_last_pass) = st.app.suggestion_passes(&cfg);
    let journal: Vec<Value> = st.app.store.file_observations_since(0, 60)?.into_iter().map(|(ts, subject)| json!({"ts": ts, "path": subject})).collect();
    Ok(Json(json!({
        "enabled": enabled, "reflect": reflection, "settings_revision": App::awareness_revision(&cfg), "evidence": evidence.ok(), "proactive": cfg.agent.proactive,
        "budget_used": st.app.background_budget().0, "budget_limit": st.app.background_budget().1, "demo": crate::llm::is_demo(&cfg),
        "focus": seen.focus, "active_hours": seen.active_hours, "branch": seen.branch, "journal": journal,
        "insights": st.app.store.memories_by_source("observed", 20)?, "workspace": st.app.workspace.display().to_string(),
        "proactive_status": st.app.store.kv_get("proactive_last_status").unwrap_or_else(|| "not_checked".to_string()),
        "proactive_status_at": st.app.store.kv_get("proactive_last_status_at").and_then(|v| v.parse::<i64>().ok()).unwrap_or(0),
        "legacy_work": crate::proactive::Scope::of(&cfg.agent) == crate::proactive::Scope::LegacyWork,
        "sessions_enabled": cfg.inherit.enabled,
        "sources": cfg.agent.proactive_sources.iter().filter(|s| crate::proactive::evidence::Source::SETTINGS.contains(&s.as_str())).collect::<Vec<_>>(),
        "cards_last_pass": cards_last_pass, "sessions_last_pass": sessions_last_pass,
    })))
}

/// Set in `cfg` what a `POST /api/awareness` body asks for, its sources aside. The level is checked first.
pub(super) fn apply_awareness(b: &Value, cfg: &mut Config) {
    if let Some(v) = b.get("enabled").and_then(|v| v.as_bool()) {
        cfg.agent.ambient_context = v;
    }
    if let Some(v) = b.get("reflect").and_then(|v| v.as_bool()) {
        cfg.agent.reflect = v;
    }
    if let Some(v) = b.get("proactive").and_then(|v| v.as_str()) {
        cfg.agent.proactive = v.to_string();
    }
}

pub(super) async fn set_awareness(State(st): super::S, query: Query<HashMap<String, String>>, Json(b): Json<Value>) -> super::ApiResult {
    let proactive = b.get("proactive").and_then(|v| v.as_str());
    if proactive.is_some_and(|v| !["off", "suggest", "prepare", "takeover"].contains(&v)) {
        return Err(super::bad("Unknown proactivity level."));
    }
    let sources = b.get("sources").map(cards::parse_sources).transpose()?;
    let mut stale = false;
    let saved = st.app.update_config(ConfigChange::try_edit(|cfg| {
        if let Some(expected) = b.get("expected_revision") {
            if expected.as_str() != Some(App::awareness_revision(cfg).as_str()) {
                stale = true;
                anyhow::bail!("Suggestion settings changed.");
            }
        }
        let resume_legacy = !cfg.agent.ambient_context
            && b["enabled"] == true
            && crate::proactive::Scope::of(&cfg.agent) == crate::proactive::Scope::LegacyWork;
        apply_awareness(&b, cfg);
        if resume_legacy && proactive.is_none() {
            cfg.agent.proactive = "off".into();
        }
        if let Some(v) = &sources {
            if v.is_empty() {
                cfg.agent.proactive = "off".into();
            }
            cfg.agent.proactive_sources = v.clone();
        }
        Ok(())
    }));
    if stale {
        return Err(ApiError(StatusCode::CONFLICT, "Settings changed. Reload to review the current choices.".into()));
    }
    saved?;
    get_awareness(State(st), query).await
}

pub(super) async fn clear_awareness(State(st): super::S) -> super::ApiResult {
    let store = st.app.store.clone();
    let (removed, memories_removed) = tokio::task::spawn_blocking(move || store.clear_awareness()).await?
        .map_err(|_| super::bad("Awareness activity could not be cleared."))?;
    if memories_removed > 0 {
        super::memory::memory_changed(&st);
    }
    Ok(Json(json!({"removed": removed, "memories_removed": memories_removed})))
}

/// The owner takes the browser window. Heron stops driving it; nothing else is paused.
pub(super) async fn browser_handoff(State(st): super::S) -> super::ApiResult {
    let cfg = st.app.cfg();
    let address = crate::browser::hand_to_owner(&cfg).await?;
    st.app.store.audit("", "browser_handoff", "", "allowed", "the owner has the window");
    Ok(Json(json!({"owner": true, "paused": st.app.paused(), "address": address, "waiting": crate::browser_wait::current()})))
}

/// "Hand back to Heron". A run waiting for the owner continues; this approves nothing and clears no taint.
pub(super) async fn browser_release(State(st): super::S) -> super::ApiResult {
    crate::browser::return_from_owner().await;
    // A pause set by an older Heron's handoff is lifted, as it was before.
    if st.app.store.kv_get("browser_handoff_paused").as_deref() == Some("1") {
        st.app.try_set_paused(false).map_err(|_| super::bad("Heron could not resume."))?;
        let _ = st.app.store.kv_set("browser_handoff_paused", "0");
    }
    st.app.store.audit("", "browser_release", "", "allowed", "Heron may drive the window again");
    Ok(Json(json!({"owner": crate::browser::owner_has_window(), "paused": st.app.paused()})))
}

/// Whether a run is waiting for the owner in the browser, for the app's card.
pub(super) async fn browser_waiting(State(_st): super::S) -> super::ApiResult {
    Ok(Json(json!({"owner": crate::browser::owner_has_window(), "waiting": crate::browser_wait::current()})))
}

/// The owner's "forget this site": Heron's browser drops that site's cookies and stored data, so the
/// next visit is signed out. It does not touch the owner's own browser or the saved login list.
pub(super) async fn browser_forget(State(st): super::S, Json(b): Json<Value>) -> super::ApiResult {
    let site = b.get("site").and_then(|v| v.as_str()).ok_or_else(|| super::bad("Name the site to forget."))?;
    let parsed = url::Url::parse(site.trim()).map_err(|_| super::bad("That is not a web address."))?;
    let host = parsed.host_str().unwrap_or("").to_string();
    let removed = crate::browser::forget_site(&st.app.cfg(), site).await.map_err(|e| super::bad(&e.to_string()))?;
    st.app.store.audit("", "browser_forget", &host, "allowed", &format!("{removed} cookies removed"));
    Ok(Json(json!({"site": host, "cookies_removed": removed})))
}

/// What deserves the user's attention today, assembled locally without a model.
pub(super) async fn get_today(State(st): super::S) -> super::ApiResult {
    let store = &st.app.store;
    let today = chrono::Local::now().format("%Y-%m-%d").to_string();
    let tasks = store.list_tasks(Some("open"))?;
    let due: Vec<&crate::store::Task> = tasks.iter().filter(|t| t.due.as_deref().map(|d| d.get(..10).unwrap_or(d) <= today.as_str()).unwrap_or(false)).collect();
    let due = due.into_iter().take(6).map(|t| json!({"id": t.id, "title": t.title, "due": t.due, "overdue": t.due.as_deref().map(|d| d.get(..10).unwrap_or(d) < today.as_str()).unwrap_or(false), "outside": t.outside})).collect::<Vec<_>>();
    let now = crate::util::now_ts();
    let mail_progress = crate::oauth::mail_sync::pending(store);
    let new_mail = if mail_progress.is_empty() {
        crate::sources::mail_count_between(store, now - 86_400, now + 3600)?
    } else {
        0
    };
    Ok(Json(json!({
        "events": crate::sources::upcoming(store, 24, 6),
        "calendar_changes": if st.app.cfg().agent.morning_brief {
            crate::brief::calendar_changes::lines(store, &crate::brief::Clock::local_now())
        } else { Vec::new() },
        "due_tasks": due,
        "open_tasks": tasks.iter().filter(|t| t.owner != "heron").count(),
        "heron_tasks": tasks.iter().filter(|t| t.owner == "heron").count(),
        "waiting": store.pending_approvals()?.len(),
        "unconfirmed": store.unconfirmed_memory_count(),
        "new_mail": new_mail,
        "mail_progress": mail_progress,
        "unread": store.unread_count()?,
        "paused": st.app.paused(),
    })))
}

/// `?catalog=1` lists suggestion cards; without it, legacy suggestions only, as before.
pub(super) async fn list_suggestions(State(st): super::S, Query(q): Query<HashMap<String, String>>) -> super::ApiResult {
    if q.get("catalog").is_some_and(|v| v == "1") {
        return cards::list_cards(&st);
    }
    Ok(Json(json!(st.app.store.list_suggestions(true, 20)?)))
}

/// accept: the user wants it done (the app starts a conversation with the prompt, under normal approvals).
/// dismiss: not wanted — remembered so similar offers are not repeated.
pub(super) async fn answer_suggestion(State(st): super::S, Path(id): Path<i64>, Json(b): Json<Value>) -> super::ApiResult {
    if let Some(card) = st.app.store.get_card(id) {
        return cards::answer(&st, card, b).await;
    }
    let status = match b.get("action").and_then(|a| a.as_str()) {
        Some("accept") => "accepted",
        Some("dismiss") => "dismissed",
        _ => return Err(super::bad("Unknown action.")),
    };
    let s = st.app.store.get_suggestion(id).ok_or_else(|| super::ApiError(StatusCode::NOT_FOUND, "That suggestion no longer exists.".into()))?;
    if status == "dismissed" {
        st.app.store.update_suggestion(id, status, None, None)?;
        return Ok(Json(json!({"prompt": s.prompt, "session_id": s.session_id})));
    }
    // A suggestion's prompt was written by the model from what Heron noticed, which is outside content.
    // Accepting one opens it in its own background-origin conversation, already tainted, so its words
    // and links are never taken as the owner's. A second accept reuses that conversation, as does a
    // suggestion Heron already prepared in one; taint only tightens, so it is set either way.
    let session_id = match s.session_id {
        Some(existing) => existing,
        None => Session::create_with_origin(&st.app.store, &s.title, crate::agent::Origin::Proactive)?.id,
    };
    st.app.store.kv_set(&format!("tainted:{session_id}"), "1")?;
    st.app.store.update_suggestion(id, status, None, Some(&session_id))?;
    Ok(Json(json!({"prompt": s.prompt, "session_id": session_id})))
}

/// The audit row plus the agent that owned that conversation. Missing rows stay Heron.
/// The extra fields are additive: a client that does not know them ignores them.
pub(super) async fn get_egress(State(st): super::S) -> super::ApiResult {
    Ok(Json(json!({"entries": st.app.store.egress_log(200)?})))
}

pub(super) async fn get_audit(State(st): super::S) -> super::ApiResult {
    let (checked, altered) = st.app.store.verify_audit()?;
    // Many rows share a conversation: its agent is looked up once, not once per row.
    let mut agents: std::collections::HashMap<String, (String, String)> = Default::default();
    let entries: Vec<Value> = st.app.store.audit_log(200)?.into_iter().map(|row| {
        let (agent_id, agent_name) = agents.entry(row.session_id.clone()).or_insert_with(|| {
            let id = crate::agents::session_agent(&st.app.store, &row.session_id);
            let name = crate::agents::agent_label(&st.app.store, &id);
            (id, name)
        }).clone();
        let mut value = json!(row);
        value["args"] = json!(crate::util::readable_activity_args(&row.tool, &row.args));
        value["result"] = json!(crate::util::readable_activity_result(&row.result, row.tainted));
        value["agent_id"] = json!(agent_id);
        value["agent_name"] = json!(agent_name);
        value
    }).collect();
    Ok(Json(json!({"entries": entries, "checked": checked, "intact": altered.is_none()})))
}

pub(super) async fn export_audit_head(State(st): super::S) -> super::ApiResult {
    // The export is an entry too. It is written first, so that what is signed is the log with it.
    if st.app.store.audit_chain()?.broken_at.is_none() {
        st.app.store.audit("", "audit_head", "", "allowed", "exported the signed head");
    }
    let chain = st.app.store.audit_chain()?;
    if chain.broken_at.is_some() {
        return Err(super::bad("the activity log does not check out, so it was not signed"));
    }
    let signed = crate::audit_head::export(&st.app.cfg().home, chain.entries, &chain.hash).map_err(|e| super::bad(&e.to_string()))?;
    Ok(Json(json!(signed)))
}

pub(super) async fn check_audit_head(State(st): super::S, Json(b): Json<Value>) -> super::ApiResult {
    let signed: crate::audit_head::SignedHead = serde_json::from_value(b).map_err(|_| super::bad("the export needs entries, hash, and signature"))?;
    let ok = crate::audit_head::signature_ok(&st.app.cfg().home, &signed).unwrap_or(false);
    // Entries written since then are not a change to the ones that were signed.
    let (chain, then) = st.app.store.audit_chain_at(signed.entries)?;
    let matches_live = ok && chain.broken_at.is_none() && then.as_deref() == Some(signed.hash.as_str());
    let newer = if matches_live { chain.entries - signed.entries } else { 0 };
    Ok(Json(json!({"signature_ok": ok, "matches_live": matches_live, "newer_entries": newer})))
}

pub(super) fn routes() -> Router<Arc<super::ServerState>> {
    Router::new()
        .route("/audit", get(get_audit))
        .route("/audit/head", post(export_audit_head))
        .route("/audit/head/check", post(check_audit_head))
        .route("/egress", get(get_egress))
        .route("/awareness", get(get_awareness).post(set_awareness).delete(clear_awareness))
        .route("/browser/handoff", post(browser_handoff))
        .route("/browser/release", post(browser_release))
        .route("/browser/forget", post(browser_forget))
        .route("/browser/waiting", get(browser_waiting))
        .route("/today", get(get_today))
        .route("/suggestions", get(list_suggestions))
        .route("/suggestions/rules", get(super::cards::list_rules).post(super::cards::add_rule))
        .route("/suggestions/rules/{id}", delete(super::cards::delete_rule))
        .route("/suggestions/{id}", post(answer_suggestion))
}

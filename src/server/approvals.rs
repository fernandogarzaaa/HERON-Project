//! Live and parked approvals, standing grants, skills, and never-rules.

use super::*;

/// Every standing allow rule: folder reads (`read:`) and tool rules. While `config.toml` cannot be
/// read, none of its rules are listed (they do not apply), and the `x-heron-notice` header says why;
/// the body stays the plain list, so a client that does not know the header is unaffected. The
/// header also says when `config.toml` does not list a "never" rule still in force.
pub(super) async fn list_grants(State(st): super::S) -> std::result::Result<Response, super::ApiError> {
    // Including what another Heron on this home granted or revoked since this one last looked.
    st.app.reload_rules();
    // `given` (additive): when it was allowed, or null for one from the settings file or from before
    // this was kept.
    // `last_used` (additive): when a call this rule covers last ran, from recent activity rows, or null.
    // The activity rows are read and opened only when there is a rule to date.
    let rules = st.app.policy.allow_rules();
    let recent = if rules.is_empty() { Vec::new() } else { st.app.store.audit_log(crate::grant_usage::RECENT_ROWS).unwrap_or_default() };
    let since = if rules.is_empty() { Default::default() } else { st.app.rules_since() };
    let grants: Vec<Value> = rules.into_iter().map(|rule| {
        let last_used = crate::grant_usage::last_used(&recent, &rule, None);
        json!({"kind": if rule.starts_with("read:") { "read" } else { "tool" }, "text": crate::always::describe(&rule), "given": since.get(&rule).and_then(|at| chrono::DateTime::from_timestamp(*at, 0)).map(|at| at.to_rfc3339_opts(chrono::SecondsFormat::Secs, true)), "rule": rule, "last_used": last_used})
    }).collect();
    let mut response = Json(json!(grants)).into_response();
    if let Some(notice) = st.app.config_notice() {
        response.headers_mut().insert("x-heron-notice", header::HeaderValue::from_static(notice));
    }
    Ok(response)
}

#[derive(Deserialize)]
pub(super) struct GrantBody {
    rule: String,
}

/// Revoke a standing rule everywhere it lives: the policy, the saved "always" answers and the
/// settings file. When the settings file cannot be updated, nothing is changed.
pub(super) async fn revoke_grant(State(st): super::S, Json(b): Json<GrantBody>) -> super::ApiResult {
    if !st.app.revoke_grant(&b.rule)? {
        return Err(super::ApiError(StatusCode::NOT_FOUND, "That permission is not granted.".into()));
    }
    Ok(Json(json!({"ok": true, "rule": b.rule})))
}

#[derive(Deserialize)]
pub(super) struct SessionGrantBody {
    session_id: String,
    rule: String,
}

/// Grants that last for one conversation, not the standing rules from Settings.
pub(super) async fn list_session_grants(State(st): super::S) -> super::ApiResult {
    let mut items = Vec::new();
    let granted = st.app.store.session_grants()?;
    let recent = if granted.is_empty() { Vec::new() } else { st.app.store.audit_log(crate::grant_usage::RECENT_ROWS).unwrap_or_default() };
    for (session_id, rule) in granted {
        let title = st.app.store.session_title(&session_id);
        let last_used = crate::grant_usage::last_used(&recent, &rule, Some(&session_id));
        items.push(json!({"session_id": session_id, "title": title, "rule": rule, "last_used": last_used}));
    }
    Ok(Json(json!(items)))
}

/// Local skill files. Descriptions only: a skill is not a permission.
pub(super) async fn list_skills(State(st): super::S) -> super::ApiResult {
    let skills = crate::skills::load_all(&st.app.cfg().skills_dir());
    let items: Vec<Value> = skills
        .into_iter()
        .map(|skill| {
            json!({
                "name": skill.name,
                "description": skill.description,
                "version": skill.version.unwrap_or_default(),
            })
        })
        .collect();
    Ok(Json(json!(items)))
}

/// Delete one local skill file. This does not change what Heron is allowed to do.
pub(super) async fn delete_skill(State(st): super::S, Path(name): Path<String>) -> super::ApiResult {
    let removed = crate::skill_export::delete_skill(&st.app.store, &st.app.cfg(), &name)
        .map_err(|err| super::ApiError(StatusCode::BAD_REQUEST, format!("{err:#}")))?;
    if !removed {
        return Err(super::ApiError(StatusCode::NOT_FOUND, "That skill is not on this computer.".into()));
    }
    Ok(Json(json!({"removed": true})))
}

/// Remove one conversation grant. Standing rules are unchanged.
pub(super) async fn revoke_session_grant(State(st): super::S, Json(b): Json<SessionGrantBody>) -> super::ApiResult {
    if !st.app.store.revoke_session_grant(&b.session_id, &b.rule)? {
        return Err(super::ApiError(
            StatusCode::NOT_FOUND,
            "That permission is not granted for that conversation.".into(),
        ));
    }
    Ok(Json(json!({"ok": true})))
}

/// Every "never" rule in force, `[{"rule", "tool", "in_file"}]`, from the ones saved in heron.db;
/// `in_file` says whether `config.toml` lists it. An error when they cannot be read. While heron.db
/// keeps the damaged value of a rebuild that may have lost some, `x-heron-notice` says so.
pub(super) async fn list_nevers(State(st): super::S) -> std::result::Result<Response, super::ApiError> {
    // Including what another Heron on this home added or lifted since this one last looked.
    st.app.reload_rules();
    let nevers = st.app.nevers().map_err(|e| super::ApiError(StatusCode::INTERNAL_SERVER_ERROR, format!("{e:#}")))?;
    let mut response = Json(json!(nevers)).into_response();
    if let Some(notice) = st.app.nevers_notice() {
        response.headers_mut().insert("x-heron-notice", header::HeaderValue::from_static(notice));
    }
    Ok(response)
}

/// Lift one "never" rule, exactly as written, in heron.db and in `config.toml` in one step. 404 when
/// it is not a "never" rule. When `config.toml` is missing and could not be written, the lift still
/// holds on every Heron (heron.db has it), so it succeeds, and `x-heron-notice` says so.
pub(super) async fn remove_never(State(st): super::S, Json(b): Json<GrantBody>) -> std::result::Result<Response, super::ApiError> {
    let notice = match st.app.lift_never(&b.rule)? {
        Lift::NotANever => return Err(super::ApiError(StatusCode::NOT_FOUND, "That is not a \"never\" rule.".into())),
        Lift::Lifted => None,
        Lift::LiftedConfigNotWritten => Some(crate::app::LIFTED_BUT_CONFIG_NOT_WRITTEN_NOTICE),
    };
    let mut response = Json(json!({"ok": true, "rule": b.rule})).into_response();
    if let Some(notice) = notice {
        response.headers_mut().insert("x-heron-notice", header::HeaderValue::from_static(notice));
    }
    Ok(response)
}

pub(super) async fn list_approvals(State(st): super::S) -> super::ApiResult {
    st.app.reload_rules();
    let items: Vec<Value> = st
        .app
        .store
        .pending_approvals()?
        .iter()
        .map(|p| {
            let mut shown = json!(p);
            // For a question from a conversation `origin` is only a word for its kind, so the title comes along.
            let asked_in_chat = p.origin == crate::agent::Origin::Proactive.as_str() || st.app.store.session_origin(&p.session_id).as_deref() == Some(p.origin.as_str());
            shown["chat"] = json!(asked_in_chat.then(|| st.app.store.session_title(&p.session_id)));
            let rule = st.app.always_for_parked(p);
            shown["card"] = json!(crate::app::App::card_with_offer(p, rule.as_deref()));
            shown["always_text"] = json!(rule.as_deref().map(crate::always::describe));
            let here = st.app.always_on_site_for_parked(p);
            shown["always_site"] = json!(here.as_ref().map(|(site, _)| site));
            shown["always_site_text"] = json!(here.as_ref().map(|(_, rule)| crate::always::describe(rule)));
            shown
        })
        .collect();
    Ok(Json(json!(items)))
}

/// The approvals runs are waiting on right now, each as its `approval` event with `session_id` and
/// `run_id`. A client that fell behind the bus (`resync`) reloads them here: the original events are
/// not replayed, and `GET /api/approvals` lists only parked ones.
pub(super) async fn list_live_approvals(State(st): super::S) -> super::ApiResult {
    Ok(Json(json!(live_approvals(&st).into_iter().map(|(event, _)| event).collect::<Vec<_>>())))
}

/// [`list_live_approvals`], each with the call it is about.
pub(super) fn live_approvals(st: &super::ServerState) -> Vec<(Value, AskedCall)> {
    let mut live: Vec<(Value, AskedCall)> = st
        .approvals
        .lock()
        .unwrap()
        .values()
        .map(|p| {
            let mut e = p.event.clone();
            e["session_id"] = json!(p.session_id);
            e["run_id"] = json!(p.run_id);
            (e, p.call.clone())
        })
        .collect();
    live.sort_by(|(a, _), (b, _)| (a["session_id"].as_str(), a["id"].as_str()).cmp(&(b["session_id"].as_str(), b["id"].as_str())));
    live
}

/// The call an approval is about, as far as a phone's answer depends on it.
#[derive(Clone)]
pub(super) struct AskedCall {
    pub(super) session_id: String,
    pub(super) tool: String,
    pub(super) summary: String,
    /// Heron's own words about it, for a request that is not a tool's call.
    pub(super) detail: String,
    pub(super) risk: crate::permissions::Effect,
    pub(super) tainted: bool,
    pub(super) args: Value,
}

impl AskedCall {
    pub(super) fn of(req: &ApprovalRequest) -> Self {
        AskedCall { session_id: req.session_id.clone(), tool: req.tool.clone(), summary: req.summary.clone(), detail: req.detail.clone(), risk: req.risk, tainted: req.tainted, args: req.args.clone() }
    }

    /// None when the saved risk is one this Heron does not know.
    pub(super) fn parked(p: &crate::store::ParkedApproval) -> Option<Self> {
        let risk = crate::permissions::Effect::ALL.into_iter().find(|e| e.label() == p.risk)?;
        Some(AskedCall { session_id: p.session_id.clone(), tool: p.tool.clone(), summary: p.summary.clone(), detail: p.detail.clone(), risk, tainted: p.tainted, args: serde_json::from_str(&p.args).unwrap_or(Value::Null) })
    }
}

/// Whether another device may allow this call, once: the kind of call must be one a phone may allow,
/// and the call is decided again under the phone ceiling, so one the ceiling would refuse
/// (read-only, say) cannot be let through by a tap on the phone. Everything else a phone allows only
/// with a signature ([`super::signed`]).
pub(super) fn phone_may_allow(st: &super::ServerState, session_id: &str, asked: &AskedCall) -> bool {
    !crate::tools::card::is_cut(&asked.detail) && crate::telegram::remote_approvable(&asked.tool, asked.risk, asked.tainted, &asked.args) && {
        let ctx = st.app.agent(Arc::new(crate::permissions::DenyAll)).tool_ctx(session_id);
        ctx.tainted.store(asked.tainted, std::sync::atomic::Ordering::SeqCst);
        let call = crate::permissions::Call { tool: &asked.tool, summary: &asked.summary, effect: asked.risk, read_target: None };
        !matches!(st.app.channel_policy(crate::permissions::PHONE_CALL).decide(&call, &ctx), crate::permissions::Verdict::Deny(_))
    }
}

/// [`phone_may_allow`] for a parked call, as it was asked and as it would run now.
fn phone_may_allow_parked(st: &super::ServerState, id: i64) -> bool {
    let Some(p) = st.app.store.get_approval(id) else { return false };
    let Some(asked) = AskedCall::parked(&p) else { return false };
    let now = st.app.call_now(&p.session_id, &p.tool, &asked.args, st.app.taint_of_parked(&p)).ok().flatten();
    now.is_some_and(|now| crate::telegram::remote_approvable(&asked.tool, now.effect, now.tainted, &asked.args)) && phone_may_allow(st, &p.session_id, &asked)
}

/// Where an answer to a parked call comes from.
pub(super) enum From {
    Mac,
    /// Another device: one with the Mac's own token, or a paired phone. It has only its key to show.
    Device,
    /// A paired phone, with a signature that [`super::signed`] checked, for the call as it is now.
    Signed(crate::app::CallNow),
}

pub(super) async fn answer_approval(State(st): super::S, peer: Option<axum::Extension<ConnectInfo<std::net::SocketAddr>>>, Path(id): Path<i64>, Json(b): Json<Value>) -> super::ApiResult {
    let remote = super::auth::from_another_device(&st, peer.map(|p| p.0).as_ref());
    answer(&st, if remote { From::Device } else { From::Mac }, id, &b).await
}

/// Allow or dismiss a parked call.
pub(super) async fn answer(st: &Arc<super::ServerState>, from: From, id: i64, b: &Value) -> super::ApiResult {
    use crate::app::By;
    let action = b.get("action").and_then(|a| a.as_str());
    // Yes, and to every later one like it. Only this computer gives such a yes.
    let always = match action {
        Some("always") => Some(crate::app::Reach::Anywhere),
        Some("always_site") => Some(crate::app::Reach::ThisSite),
        _ => None,
    };
    if always.is_some() && !matches!(from, From::Mac) {
        return Err(super::auth::approve_at_the_mac());
    }
    match action {
        // Carried out on its own task: a client that stops waiting (a timeout, a closed window) must
        // not cancel the action halfway and leave it marked as running.
        Some("approve" | "always" | "always_site") => {
            let (by, surface) = match from {
                From::Mac => (By::Mac, crate::capability_gate::DESKTOP),
                From::Device if !phone_may_allow_parked(st, id) => return Err(super::auth::approve_at_the_mac()),
                From::Device => (By::Phone, crate::capability_gate::PHONE),
                From::Signed(now) => {
                    let surface = crate::capability_gate::signed_on_phone(now.tainted);
                    (By::Signed(now), surface)
                }
            };
            let signed = matches!(by, By::Signed(_));
            // The yes names the card it was given to. Another window may still show an older one.
            let card = b.get("card").and_then(|c| c.as_str()).unwrap_or_default().to_string();
            if st.app.store.get_approval(id).is_some_and(|p| p.status == "new" && card.split('.').next() != Some(&p.card)) {
                let why = if card.is_empty() { "Heron can't tell which question this answers. Load the list again, then allow or dismiss it.".into() } else { crate::app::ApprovalChanged.to_string() };
                return Err(super::ApiError(StatusCode::CONFLICT, why));
            }
            if let Some(tx) = crate::telegram::take_phone_turn(&st.app, id) {
                // The turn was stopped (`stop`, `off`) and its task is gone: nobody is waiting, so
                // nothing will run. Say so, and close the ask instead of leaving it waiting.
                if tx.is_closed() {
                    let _ = st.app.store.dismiss_approval(id);
                    return Err(super::bad("That reply was stopped, so nothing ran."));
                }
                if !st.app.store.claim_approval(id)? {
                    let _ = tx.send(None);
                    return Err(super::bad("That request is no longer waiting."));
                }
                if tx.send(Some(surface)).is_err() {
                    let _ = st.app.store.resolve_approval(id, "dismissed", Some("The reply was stopped, so nothing ran."));
                    return Err(super::bad("That reply was stopped, so nothing ran."));
                }
                return Ok(Json(json!({"result": "The phone turn will do this now."})));
            }
            match tokio::spawn({
            let app = st.app.clone();
            async move {
                if let Some(reach) = always {
                    app.run_parked_always(id, &card, reach).await
                } else {
                    app.run_parked_as_shown(id, Some(&card), by).await.map(|text| crate::app::CarriedOut { text, notice: None })
                }
            }
        })
        .await
        .unwrap_or_else(|e| Err(anyhow::anyhow!("the approved action stopped unexpectedly: {e}")))
        {
            Ok(crate::app::CarriedOut { text, notice: None }) => Ok(Json(json!({"result": text}))),
            Ok(crate::app::CarriedOut { text, notice }) => Ok(Json(json!({"result": text, "notice": notice}))),
            // It waits again, with a card that says what it would do now.
            Err(e) if e.downcast_ref::<crate::app::ApprovalChanged>().is_some() => Err(super::ApiError(StatusCode::CONFLICT, e.to_string())),
            // As for `/api/chat` (Q15): the request stays waiting until the notice is accepted.
            Err(e) if e.downcast_ref::<crate::risk_notice::RiskNoticeNotAccepted>().is_some() => Err(super::ApiError(StatusCode::PRECONDITION_REQUIRED, "risk_notice_not_accepted".into())),
            Err(e) if e.downcast_ref::<crate::app::NotAsShown>().is_some() => Err(if signed { super::signed::changed() } else { super::auth::approve_at_the_mac() }),
            Err(e) => Err(e.into()),
        }
        }
        Some("dismiss") => {
            if let Some(tx) = crate::telegram::take_phone_turn(&st.app, id) {
                if !st.app.store.dismiss_approval(id)? {
                    let _ = tx.send(None);
                    return Err(super::bad("That request is no longer waiting."));
                }
                let _ = tx.send(None);
                return Ok(Json(json!({"dismissed": true})));
            }
            // Dismiss is a claim, as approve is: a request already running or answered is left as it is.
            let parked = st.app.store.get_approval(id);
            if !st.app.store.dismiss_approval(id)? {
                return Err(super::bad("That request is no longer waiting."));
            }
            if let Some(handler) = parked.as_ref().and_then(|p| crate::journal::resume_handler(&p.tool)) {
                if let Some(resumer) = crate::journal::resumer(handler) {
                    let subject = parked.as_ref().and_then(|p| serde_json::from_str::<Value>(&p.args).ok()).and_then(|a| a.get("subject").and_then(|s| s.as_str()).map(String::from)).unwrap_or_default();
                    resumer.declined(&st.app, &subject);
                }
            }
            Ok(Json(json!({"dismissed": true})))
        }
        _ => Err(super::bad("Unknown action.")),
    }
}

pub(super) fn routes() -> Router<Arc<super::ServerState>> {
    Router::new()
        .route("/approvals", get(list_approvals))
        .route("/approvals/live", get(list_live_approvals))
        .route("/approvals/{id}", post(answer_approval))
        .route("/grants", get(list_grants).delete(revoke_grant))
        .route("/session-grants", get(list_session_grants).delete(revoke_session_grant))
        .route("/skills", get(list_skills))
        .route("/skills/{name}", delete(delete_skill))
        .route("/nevers", get(list_nevers).delete(remove_never))
        .route("/ask-rules", get(super::ask_rules_api::list_ask_rules).post(super::ask_rules_api::add_ask_rule).delete(super::ask_rules_api::remove_ask_rule))
}

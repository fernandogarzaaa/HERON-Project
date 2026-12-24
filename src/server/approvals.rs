//! Live and parked approvals, standing grants, skills, and never-rules.

use super::*;

/// Every standing allow rule: folder reads (`read:`) and tool rules. While `config.toml` cannot be
/// read, none of its rules are listed (they do not apply), and the `x-heron-notice` header says why;
/// the body stays the plain list, so a client that does not know the header is unaffected. The
/// header also says when `config.toml` does not list a "never" rule still in force.
pub(super) async fn list_grants(State(st): super::S) -> std::result::Result<Response, super::ApiError> {
    // Including what another Heron on this home granted or revoked since this one last looked.
    st.app.reload_rules();
    // `last_used` (additive): when a call this rule covers last ran, from recent activity rows, or null.
    let recent = st.app.store.audit_log(crate::grant_usage::RECENT_ROWS).unwrap_or_default();
    let grants: Vec<Value> = st.app.policy.allow_rules().into_iter().map(|rule| {
        let last_used = crate::grant_usage::last_used(&recent, &rule, None);
        json!({"kind": if rule.starts_with("read:") { "read" } else { "tool" }, "rule": rule, "last_used": last_used})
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
    let recent = st.app.store.audit_log(crate::grant_usage::RECENT_ROWS).unwrap_or_default();
    for (session_id, rule) in st.app.store.session_grants()? {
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
    let removed = crate::skills::remove(&st.app.cfg().skills_dir(), &name)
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
    Ok(Json(json!(st.app.store.pending_approvals()?)))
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
    tool: String,
    summary: String,
    risk: crate::permissions::Effect,
    tainted: bool,
    args: Value,
}

impl AskedCall {
    pub(super) fn of(req: &ApprovalRequest) -> Self {
        AskedCall { tool: req.tool.clone(), summary: req.summary.clone(), risk: req.risk, tainted: req.tainted, args: req.args.clone() }
    }

    /// None when the saved risk is one this Heron does not know.
    pub(super) fn parked(p: &crate::store::ParkedApproval) -> Option<Self> {
        let risk = crate::permissions::Effect::ALL.into_iter().find(|e| e.label() == p.risk)?;
        Some(AskedCall { tool: p.tool.clone(), summary: p.summary.clone(), risk, tainted: p.tainted, args: serde_json::from_str(&p.args).unwrap_or(Value::Null) })
    }
}

/// Whether another device may allow this call, once: the kind of call must be one a phone may allow,
/// and the call is decided again under the phone ceiling, so one the ceiling would refuse
/// (read-only, say) cannot be let through by a tap on the phone.
fn device_may_allow(st: &super::ServerState, session_id: &str, asked: &AskedCall) -> bool {
    crate::telegram::remote_approvable(asked.risk, asked.tainted, &asked.args) && paired_phone_may_allow(st, session_id, asked)
}

/// Whether a paired phone may allow this call, once. The owner decided (2026-12-24) that it may be any
/// call, email and commands included, because the phone shows all of it and asks for their face each
/// time. What the phone ceiling refuses stays refused.
pub(super) fn paired_phone_may_allow(st: &super::ServerState, session_id: &str, asked: &AskedCall) -> bool {
    !matches!(under_phone_ceiling(st, session_id, asked), crate::permissions::Verdict::Deny(_))
}

fn under_phone_ceiling(st: &super::ServerState, session_id: &str, asked: &AskedCall) -> crate::permissions::Verdict {
    let ctx = st.app.agent(Arc::new(crate::permissions::DenyAll)).tool_ctx(session_id);
    ctx.tainted.store(asked.tainted, std::sync::atomic::Ordering::SeqCst);
    let call = crate::permissions::Call { tool: &asked.tool, summary: &asked.summary, effect: asked.risk, read_target: None };
    st.app.channel_policy(crate::permissions::PHONE_CALL).decide(&call, &ctx)
}

/// A yes from a paired phone, checked and noted in the activity log.
pub(super) fn phone_allows(st: &super::ServerState, phone: &crate::phones::Phone, confirmed: bool, session_id: &str, asked: &AskedCall) -> std::result::Result<(), super::ApiError> {
    let no = |why: &str| Err(super::ApiError(StatusCode::FORBIDDEN, why.into()));
    if !confirmed {
        return no("Confirm this with Face ID, Touch ID or your passcode in the Heron app.");
    }
    if !paired_phone_may_allow(st, session_id, asked) {
        return no("The limit you set for phones, in Settings › Permissions, does not allow this. Answer it at the Mac.");
    }
    st.app.store.audit(session_id, "phone.approve", &asked.summary, "once", &format!("{} on {}", asked.tool, phone.name));
    Ok(())
}

/// Where an answer to a parked call comes from.
pub(super) enum From<'a> {
    Mac,
    /// Another device with the Mac's own token.
    Device,
    Phone(&'a crate::phones::Phone, bool),
}

pub(super) async fn answer_approval(State(st): super::S, peer: Option<axum::Extension<ConnectInfo<std::net::SocketAddr>>>, Path(id): Path<i64>, Json(b): Json<Value>) -> super::ApiResult {
    let remote = super::auth::from_another_device(&st, peer.map(|p| p.0).as_ref());
    answer(&st, if remote { From::Device } else { From::Mac }, id, &b).await
}

/// Allow or dismiss a parked call.
pub(super) async fn answer(st: &Arc<super::ServerState>, from: From<'_>, id: i64, b: &Value) -> super::ApiResult {
    match b.get("action").and_then(|a| a.as_str()) {
        // Carried out on its own task: a client that stops waiting (a timeout, a closed window) must
        // not cancel the action halfway and leave it marked as running.
        Some("approve") => {
            if !matches!(from, From::Mac) {
                let asked = st.app.store.get_approval(id).and_then(|p| AskedCall::parked(&p).map(|call| (p.session_id, call)));
                let Some((sid, call)) = asked else { return Err(super::auth::approve_at_the_mac()) };
                match from {
                    From::Phone(phone, confirmed) => phone_allows(st, phone, confirmed, &sid, &call)?,
                    _ if !device_may_allow(st, &sid, &call) => return Err(super::auth::approve_at_the_mac()),
                    _ => {}
                }
            }
            if let Some(tx) = crate::telegram::take_phone_turn(&st.app, id) {
                // The turn was stopped (`stop`, `off`) and its task is gone: nobody is waiting, so
                // nothing will run. Say so, and close the ask instead of leaving it waiting.
                if tx.is_closed() {
                    let _ = st.app.store.dismiss_approval(id);
                    return Err(super::bad("That reply was stopped, so nothing ran."));
                }
                if !st.app.store.claim_approval(id)? {
                    let _ = tx.send(false);
                    return Err(super::bad("That request is no longer waiting."));
                }
                if tx.send(true).is_err() {
                    let _ = st.app.store.resolve_approval(id, "dismissed", Some("The reply was stopped, so nothing ran."));
                    return Err(super::bad("That reply was stopped, so nothing ran."));
                }
                return Ok(Json(json!({"result": "The phone turn will do this now."})));
            }
            match tokio::spawn({
            let app = st.app.clone();
            async move { app.run_parked(id).await }
        })
        .await
        .unwrap_or_else(|e| Err(anyhow::anyhow!("the approved action stopped unexpectedly: {e}")))
        {
            Ok(result) => Ok(Json(json!({"result": result}))),
            // As for `/api/chat` (Q15): the request stays waiting until the notice is accepted.
            Err(e) if e.downcast_ref::<crate::risk_notice::RiskNoticeNotAccepted>().is_some() => Err(super::ApiError(StatusCode::PRECONDITION_REQUIRED, "risk_notice_not_accepted".into())),
            Err(e) => Err(e.into()),
        }
        }
        Some("dismiss") => {
            if let Some(tx) = crate::telegram::take_phone_turn(&st.app, id) {
                if !st.app.store.dismiss_approval(id)? {
                    let _ = tx.send(false);
                    return Err(super::bad("That request is no longer waiting."));
                }
                let _ = tx.send(false);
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

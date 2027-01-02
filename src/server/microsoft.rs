//! Connecting the Microsoft apps. Everything that changes something comes from Heron's own window on
//! this computer.

use super::oauth::{callback_page, vault_aware, MAX_SIGN_INS, SIGN_IN_TTL};
use super::*;
use crate::microsoft::{self, sign_in, Part};
use crate::oauth::NotApproved;
use std::time::Instant;

type Peer = Option<axum::Extension<ConnectInfo<std::net::SocketAddr>>>;

enum Phase {
    /// `None` while the browser's code is being used.
    Waiting(Option<Box<sign_in::Pending>>),
    Done { ok: bool, account: Option<String>, message: String, needs_admin: bool, at: Instant },
}

/// The sign-ins under way, by the handle the app asks about. In memory only.
#[derive(Default)]
pub(super) struct SignIns(Mutex<HashMap<String, Phase>>);

impl SignIns {
    fn held(&self) -> std::sync::MutexGuard<'_, HashMap<String, Phase>> {
        let mut all = self.0.lock().unwrap_or_else(|e| e.into_inner());
        all.retain(|_, p| match p {
            Phase::Waiting(pending) => pending.as_ref().is_none_or(|p| !p.expired()),
            Phase::Done { at, .. } => at.elapsed() < SIGN_IN_TTL,
        });
        all
    }

    /// The sign-in `state` belongs to. It can be taken once.
    fn take(&self, state: &str) -> Option<(String, sign_in::Pending)> {
        self.held().iter_mut().find_map(|(attempt, phase)| match phase {
            Phase::Waiting(pending) if pending.as_ref().is_some_and(|p| super::auth::constant_time_eq(&p.state, state)) => pending.take().map(|p| (attempt.clone(), *p)),
            _ => None,
        })
    }

    fn done(&self, attempt: &str, ok: bool, account: Option<String>, message: String, needs_admin: bool) {
        if let Some(phase) = self.held().get_mut(attempt) {
            *phase = Phase::Done { ok, account, message, needs_admin, at: Instant::now() };
        }
    }
}

fn shown(st: &super::ServerState) -> super::ApiResult {
    let ready = sign_in::client_id(&st.app.cfg()).map_err(vault_aware)?.is_some();
    let parts: Vec<Value> = Part::ALL.iter().map(|p| json!({"id": p, "title": p.title(), "about": p.about(), "work_only": p.work_only(), "approval": p.approval(), "permissions": p.scopes()})).collect();
    let accounts: Vec<Value> = microsoft::accounts(&st.app.store).iter()
        .map(|a| json!({"id": a.id, "label": a.label, "personal": a.personal, "parts": a.parts, "look": a.look, "notice": a.notice, "signed_out": a.signed_out})).collect();
    Ok(Json(json!({"client_ready": ready, "parts": parts, "accounts": accounts, "max_accounts": microsoft::MAX_ACCOUNTS})))
}

async fn list(State(st): super::S) -> super::ApiResult {
    shown(&st)
}

#[derive(Deserialize)]
struct Start {
    parts: Vec<Part>,
    account: Option<String>,
    /// The owner said that it is a personal account, which has no administrator.
    #[serde(default)]
    personal: bool,
}

async fn start(State(st): super::S, peer: Peer, headers: HeaderMap, Json(b): Json<Start>) -> super::ApiResult {
    super::auth::owner_at_the_computer(&st, peer.map(|p| p.0), &headers)?;
    if !st.loopback_only || !super::auth::request_is_local(&headers) {
        return Err(super::ApiError(StatusCode::FORBIDDEN, "Connect Microsoft on the computer Heron runs on.".into()));
    }
    let cfg = st.app.cfg();
    if !(cfg!(any(target_os = "macos", windows)) || cfg.test_vault_enrolled()) {
        return Err(super::ApiError(StatusCode::NOT_IMPLEMENTED, "Connecting Microsoft needs the password store of macOS or Windows.".into()));
    }
    let host = headers.get(header::HOST).and_then(|v| v.to_str().ok()).unwrap_or_default();
    let port = host.rsplit_once(':').and_then(|(_, p)| p.parse::<u16>().ok()).ok_or_else(|| super::bad("Cannot find this local server's port."))?;
    let (mut pending, url) = sign_in::begin(&cfg, &st.app.store, &b.parts, b.account.as_deref(), port).map_err(vault_aware)?;
    if b.personal {
        pending.admin_message = None;
    }
    let admin_message = pending.admin_message.clone();
    let attempt = super::new_token();
    let mut all = st.microsoft.held();
    if all.len() >= MAX_SIGN_INS {
        return Err(super::ApiError(StatusCode::TOO_MANY_REQUESTS, "Too many unfinished sign-ins. Try again later.".into()));
    }
    all.insert(attempt.clone(), Phase::Waiting(Some(Box::new(pending))));
    Ok(Json(json!({"attempt": attempt, "authorization_url": url.as_str(), "expires_in_seconds": SIGN_IN_TTL.as_secs(), "admin_message": admin_message})))
}

async fn attempt(State(st): super::S, Path(attempt): Path<String>) -> super::ApiResult {
    Ok(Json(match st.microsoft.held().get(&attempt) {
        None => json!({"status": "expired", "account": null, "message": null, "needs_admin": false}),
        Some(Phase::Waiting(_)) => json!({"status": "waiting", "account": null, "message": null, "needs_admin": false}),
        Some(Phase::Done { ok, account, message, needs_admin, .. }) => json!({"status": if *ok { "done" } else { "failed" }, "account": account, "message": message, "needs_admin": needs_admin}),
    }))
}

/// Shown in Heron and on the page in the browser.
const SEND_IT: &str = "In Heron, under Settings, Connections, Microsoft apps, press \"Copy message for your administrator\" and send it to them. Connect again once they have approved it.";

/// The browser came back with a `state` the mail sign-in doesn't know. None when it isn't one of these
/// either. The caller has checked that the request is local.
pub(super) async fn callback(st: &super::ServerState, state: &str, query: &HashMap<String, String>) -> Option<Response> {
    let (attempt, pending) = st.microsoft.take(state)?;
    /// The browser can drop this request while the code is used. The sign-in then ends too.
    struct Using<'a>(&'a SignIns, &'a str);
    impl Drop for Using<'_> {
        fn drop(&mut self) {
            let waiting = matches!(self.0.held().get(self.1), Some(Phase::Waiting(_)));
            if waiting {
                self.0.done(self.1, false, None, crate::oauth::GENERIC_FAILURE.into(), false);
            }
        }
    }
    let _using = Using(&st.microsoft, &attempt);
    let stopped = query.get("error").filter(|_| pending.admin_message.is_some())
        .and_then(|error| crate::oauth::not_approved(error, query.get("error_description").map(String::as_str)));
    let result = match (query.get("error"), query.get("code")) {
        _ if stopped == Some(NotApproved::NeedsAdmin) => Err(format!("Your organization wants an administrator to approve Heron first. {SEND_IT}")),
        _ if stopped == Some(NotApproved::Declined) => Err(format!("You didn't allow access. If Microsoft said that an administrator has to approve Heron: {SEND_IT}")),
        (Some(error), _) => Err(crate::oauth::describe_failure(crate::oauth::Provider::Microsoft, Some(error), query.get("error_description").map(String::as_str))),
        (None, Some(code)) => sign_in::finish(&st.app.cfg(), &st.app.store, pending, code).await
            .map_err(|e| e.downcast_ref::<crate::oauth::SignInError>().map(crate::oauth::SignInError::message).unwrap_or_else(|| e.to_string())),
        (None, None) => Err(crate::oauth::GENERIC_FAILURE.to_string()),
    };
    Some(match result {
        Ok((account, missing)) => {
            st.app.store.audit("microsoft", "microsoft.connect", &account.parts.iter().map(|p| p.title()).collect::<Vec<_>>().join(", "), "user-local", "");
            let note = if missing.is_empty() { String::new() } else { format!("Microsoft did not allow: {}.", missing.iter().map(|p| p.title()).collect::<Vec<_>>().join(", ")) };
            st.microsoft.done(&attempt, true, Some(account.id), note.clone(), false);
            callback_page(StatusCode::OK, "Microsoft connected", format!("{note} You can close this tab and return to Heron.").trim_start())
        }
        Err(message) => {
            st.microsoft.done(&attempt, false, None, message.clone(), stopped.is_some());
            callback_page(StatusCode::BAD_REQUEST, "Sign-in not completed", &message)
        }
    })
}

#[derive(Deserialize)]
struct Switches {
    look: Option<bool>,
    notice: Option<bool>,
}

async fn set(State(st): super::S, Path(id): Path<String>, peer: Peer, headers: HeaderMap, Json(b): Json<Switches>) -> super::ApiResult {
    super::auth::owner_at_the_computer(&st, peer.map(|p| p.0), &headers)?;
    let account = microsoft::set_switches(&st.app.store, &id, b.look, b.notice)?;
    st.app.store.audit("microsoft", "microsoft.switches", &format!("conversations {}, notice {}", account.look, account.notice), "user-local", "");
    shown(&st)
}

async fn remove(State(st): super::S, Path(id): Path<String>, peer: Peer, headers: HeaderMap) -> super::ApiResult {
    super::auth::owner_at_the_computer(&st, peer.map(|p| p.0), &headers)?;
    microsoft::disconnect(&st.app.cfg(), &st.app.store, &id).map_err(vault_aware)?;
    st.app.store.audit("microsoft", "microsoft.disconnect", "", "user-local", "");
    shown(&st)
}

pub(super) fn routes() -> Router<Arc<super::ServerState>> {
    Router::new()
        .route("/microsoft", get(list))
        .route("/microsoft/sign-in", post(start))
        .route("/microsoft/sign-ins/{attempt}", get(attempt))
        .route("/microsoft/accounts/{id}", post(set).delete(remove))
}

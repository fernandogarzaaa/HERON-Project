//! Provider sign-in and connected sources.

use super::*;


// ---------- optional Google / Microsoft OAuth 2.0, several accounts per provider ----------

/// How long a waiting sign-in lasts, and how long a finished one stays for a late poll.
pub(super) const SIGN_IN_TTL: Duration = Duration::from_secs(600);

/// The most sign-in records kept, finished ones included.
pub(super) const MAX_SIGN_INS: usize = 16;

/// One sign-in, from start until ten minutes after it finished.
pub(super) struct SignIn {
    provider: crate::oauth::Provider,
    started: std::time::Instant,
    finished: Option<std::time::Instant>,
    /// For Sign in again: the account it must renew.
    requested: Option<String>,
    phase: SignInPhase,
}

pub(super) enum SignInPhase {
    /// Waiting for the provider's callback. `pending` is taken while the callback redeems the code
    /// (internal only: a poll still says `waiting`).
    Waiting { state: String, pending: Option<crate::oauth::Pending> },
    Done(SignInDone),
}

pub(super) struct SignInDone {
    status: &'static str,
    account_id: Option<String>,
    label: Option<String>,
    message: Option<String>,
    first_sync: Option<&'static str>,
    first_sync_message: Option<String>,
}

impl SignIn {
    fn expired(&self) -> bool {
        match (&self.phase, self.finished) {
            (_, Some(at)) => at.elapsed() > SIGN_IN_TTL,
            // A code being redeemed is never dropped under the callback.
            (SignInPhase::Waiting { pending: None, .. }, None) => false,
            _ => self.started.elapsed() > SIGN_IN_TTL,
        }
    }

    fn finish(&mut self, done: SignInDone) {
        self.phase = SignInPhase::Done(done);
        self.finished = Some(std::time::Instant::now());
    }

    fn fail(&mut self, message: String) {
        self.finish(SignInDone { status: "failed", account_id: self.requested.clone(), label: None, message: Some(message), first_sync: None, first_sync_message: None });
    }

    /// The record as `GET /api/oauth/sign-ins/{attempt}` shows it. Every key is always there.
    fn json(&self) -> Value {
        match &self.phase {
            SignInPhase::Waiting { .. } => json!({"status": "waiting", "provider": self.provider.name(), "account_id": self.requested, "label": null,
                "message": null, "first_sync": null, "first_sync_message": null}),
            SignInPhase::Done(d) => json!({"status": d.status, "provider": self.provider.name(), "account_id": d.account_id, "label": d.label,
                "message": d.message, "first_sync": d.first_sync, "first_sync_message": d.first_sync_message}),
        }
    }
}

/// An unknown or expired handle: not an error, a status.
pub(super) fn expired_sign_in() -> Value {
    json!({"status": "expired", "provider": null, "account_id": null, "label": null, "message": null, "first_sync": null, "first_sync_message": null})
}

/// A vault read error is HTTP 503 with its fixed message; anything else is the default 400.
pub(super) fn vault_aware(e: anyhow::Error) -> super::ApiError {
    match e.downcast_ref::<crate::config::VaultReadError>() {
        Some(read) => super::ApiError(StatusCode::SERVICE_UNAVAILABLE, read.to_string()),
        None => ApiError::from(e),
    }
}

pub(super) fn unknown_account() -> super::ApiError {
    super::ApiError(StatusCode::NOT_FOUND, "That account isn't in Heron.".into())
}

/// The listed account named in a path or body, or 404.
pub(super) fn listed_account(cfg: &Config, provider: crate::oauth::Provider, id: &str) -> std::result::Result<crate::oauth::AccountRef, super::ApiError> {
    let account = crate::oauth::AccountRef::parse(provider, id).ok_or_else(unknown_account)?;
    if !crate::oauth::is_listed(cfg, &account).map_err(vault_aware)? {
        return Err(unknown_account());
    }
    Ok(account)
}

pub(super) async fn get_oauth_status(State(st): super::S) -> super::ApiResult {
    let cfg = st.app.cfg();
    let mut providers = vec![];
    for p in crate::oauth::Provider::ALL {
        let accounts = crate::oauth::source_accounts(&st.app, p).map_err(vault_aware)?;
        let client = crate::oauth::own_client::choose(&cfg, p, None).map_err(vault_aware)?;
        let own = crate::oauth::own_client::read(&cfg, p).map_err(vault_aware)?;
        let summaries: Vec<_> = accounts.iter().map(|entry| {
            let mut summary = json!(entry);
            if let Some((_, progress)) = crate::oauth::mail_sync::progress(&st.app.store, &entry.account) {
                summary["mail_progress"] = json!(progress);
            }
            summary
        }).collect();
        providers.push(json!({
            "provider": p.name(), "client_configured": client.is_some(),
            // Google's sign-in can't finish without the app's client secret. The secret itself is never returned.
            "client_ready": client.is_some_and(|(_, ready)| ready), "own_client_id": own.map(|o| o.client_id), "read_only": true,
            "connected": accounts.iter().any(|a| a.connected),
            "max_accounts": crate::oauth::MAX_ACCOUNTS_PER_PROVIDER,
            "upgrade_pending": crate::oauth::upgrade_pending(&cfg, p).map_err(vault_aware)?,
            "accounts": summaries,
        }));
    }
    Ok(Json(json!({"providers": providers})))
}

/// A local, authenticated request starts a PKCE authorization: Add (no `account_id`), or Sign in
/// again for a listed account. No arbitrary redirect URI or provider-controlled OAuth URL is
/// accepted. The returned URL must be opened by the user; `attempt` is polled for the result.
pub(super) async fn start_oauth(State(st): super::S, Path(provider): Path<String>, headers: HeaderMap, Json(body): Json<Value>) -> super::ApiResult {
    if !st.loopback_only || !super::auth::request_is_local(&headers) {
        return Err(super::ApiError(StatusCode::FORBIDDEN, "OAuth desktop connections require a loopback-only server.".into()));
    }
    let cfg = st.app.cfg();
    // OAuth account tokens must not be persisted through the legacy plaintext
    // fallback. Until a verified Linux Secret Service backend exists, do not
    // initiate a consent flow that could never be stored securely.
    if !(cfg!(any(target_os = "macos", windows)) || cfg.test_vault_enrolled()) {
        return Err(super::ApiError(StatusCode::NOT_IMPLEMENTED,
            "Google/Microsoft OAuth requires a verified native credential vault (macOS Keychain or Windows Credential Manager).".into()));
    }
    let provider = crate::oauth::Provider::parse(&provider)?;
    let requested = match body.get("account_id") {
        None | Some(Value::Null) => None,
        Some(id) => Some(listed_account(&cfg, provider, id.as_str().unwrap_or_default())?),
    };
    let record = match &requested {
        Some(account) => crate::oauth::read_record(&cfg, account).map_err(vault_aware)?,
        None => None,
    };
    // Sign in again uses the account's own client ID when it has one; otherwise the body's comes
    // first. `choose` has the rest of the order.
    let given = body.get("client_id").and_then(Value::as_str).map(str::trim).filter(|s| !s.is_empty())
        .filter(|_| record.as_ref().and_then(|r| r.client_id.as_deref()).is_none_or(str::is_empty));
    let client_id = match given {
        Some(given) => given.to_string(),
        None => crate::oauth::own_client::choose(&cfg, provider, record.as_ref()).map_err(vault_aware)?
            .ok_or_else(|| super::bad("This build has no public desktop OAuth client ID. Add your own client ID or ask the HERON distributor to register an app."))?.0,
    };
    let hint = record.and_then(|r| r.label);
    let host = headers.get(header::HOST).and_then(|v| v.to_str().ok()).unwrap_or_default();
    let port = host.rsplit_once(':').and_then(|(_, p)| p.parse::<u16>().ok())
        .ok_or_else(|| super::bad("Cannot find this local server's OAuth callback port."))?;
    let callback_host = if provider == crate::oauth::Provider::Google { "127.0.0.1" } else { "localhost" };
    let redirect_uri = format!("http://{callback_host}:{port}/oauth/callback/{}", provider.name());
    let (state, mut pending, url) = crate::oauth::begin(provider, &client_id, &redirect_uri, hint.as_deref())?;
    pending.requested = requested.map(|a| a.id);
    // Linearize sign-in start with Disconnect, which cancels this provider's waiting sign-ins.
    let _transition = st.oauth_transition.lock().await;
    let attempt = super::new_token();
    {
        let mut sign_ins = st.oauth_pending.lock().unwrap_or_else(|e| e.into_inner());
        sign_ins.retain(|_, s| !s.expired());
        if sign_ins.len() >= MAX_SIGN_INS {
            return Err(super::ApiError(StatusCode::TOO_MANY_REQUESTS, "Too many unfinished sign-ins. Try again later.".into()));
        }
        let requested = pending.requested.clone();
        sign_ins.insert(attempt.clone(), SignIn { provider, started: std::time::Instant::now(), finished: None, requested, phase: SignInPhase::Waiting { state, pending: Some(pending) } });
    }
    Ok(Json(json!({"provider": provider.name(), "authorization_url": url.as_str(), "attempt": attempt, "expires_in_seconds": 600})))
}

type Peer = Option<axum::Extension<ConnectInfo<std::net::SocketAddr>>>;

/// Save the owner's own Google or Microsoft app. It goes to the vault, and a secret is never sent back.
async fn save_client(State(st): super::S, Path(provider): Path<String>, peer: Peer, headers: HeaderMap, Json(body): Json<Value>) -> super::ApiResult {
    super::auth::owner_at_the_computer(&st, peer.map(|p| p.0), &headers)?;
    let provider = crate::oauth::Provider::parse(&provider)?;
    let text = |key: &str| body.get(key).and_then(Value::as_str).unwrap_or_default();
    crate::oauth::own_client::save(&st.app.cfg(), provider, text("client_id"), text("client_secret"))?;
    Ok(Json(json!({"saved": true})))
}

async fn remove_client(State(st): super::S, Path(provider): Path<String>, peer: Peer, headers: HeaderMap) -> super::ApiResult {
    super::auth::owner_at_the_computer(&st, peer.map(|p| p.0), &headers)?;
    crate::oauth::own_client::remove(&st.app.cfg(), crate::oauth::Provider::parse(&provider)?)?;
    Ok(Json(json!({"removed": true})))
}

/// Poll a sign-in. Takes only the records' own mutex, never the transition lock.
pub(super) async fn get_sign_in(State(st): super::S, Path(attempt): Path<String>) -> super::ApiResult {
    let sign_ins = st.oauth_pending.lock().unwrap_or_else(|e| e.into_inner());
    Ok(Json(sign_ins.get(&attempt).filter(|s| !s.expired()).map(SignIn::json).unwrap_or_else(expired_sign_in)))
}

pub(super) fn escape_html(text: &str) -> String {
    text.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;").replace('"', "&quot;")
}

pub(super) fn callback_page(status: StatusCode, heading: &str, text: &str) -> Response {
    (status, Html(format!("<!doctype html><meta charset='utf-8'><title>HERON</title><h1>{}</h1><p>{}</p>", escape_html(heading), escape_html(text)))).into_response()
}

/// Set the result of the sign-in record `attempt`, if it is still there.
pub(super) fn update_sign_in(st: &super::ServerState, attempt: &str, change: impl FnOnce(&mut SignIn)) {
    let mut sign_ins = st.oauth_pending.lock().unwrap_or_else(|e| e.into_inner());
    if let Some(sign_in) = sign_ins.get_mut(attempt) {
        change(sign_in);
    }
}

/// The provider sends a GET through the system browser. Its code is never rendered or logged, and
/// neither is any text it sends (`error_description`): only fixed messages and `AADSTS` digits.
/// Each state can be redeemed only once. We do not infer success from a browser navigation alone.
pub(super) async fn oauth_callback(State(st): super::S, Path(provider): Path<String>, headers: HeaderMap, Query(query): Query<HashMap<String, String>>) -> Response {
    if !st.loopback_only || !super::auth::request_is_local(&headers) {
        return (StatusCode::FORBIDDEN, Html("OAuth callback is only available on localhost.")).into_response();
    }
    let Ok(provider) = crate::oauth::Provider::parse(&provider) else {
        return (StatusCode::BAD_REQUEST, Html("Unknown OAuth provider.")).into_response();
    };
    let Some(state) = query.get("state") else {
        return (StatusCode::BAD_REQUEST, Html("Missing OAuth state. Start sign-in in HERON again.")).into_response();
    };
    // Disconnect cancels waiting sign-ins and waits for any callback already underway.
    let _transition = st.oauth_transition.lock().await;
    let taken = {
        let mut sign_ins = st.oauth_pending.lock().unwrap_or_else(|e| e.into_inner());
        sign_ins.iter_mut().find_map(|(attempt, sign_in)| match &mut sign_in.phase {
            SignInPhase::Waiting { state: s, pending } if s == state && pending.is_some() => pending.take().map(|p| (attempt.clone(), p)),
            _ => None,
        })
    };
    let Some((attempt, pending)) = taken else {
        if provider == crate::oauth::Provider::Microsoft {
            if let Some(page) = super::microsoft::callback(&st, state, &query).await {
                return page;
            }
        }
        return (StatusCode::BAD_REQUEST, Html("OAuth sign-in expired or was already used. Start again in HERON.")).into_response();
    };
    /// The browser can drop this request while the code is being exchanged. The sign-in then ends too.
    struct Redeeming<'a>(&'a super::ServerState, &'a str);
    impl Drop for Redeeming<'_> {
        fn drop(&mut self) {
            update_sign_in(self.0, self.1, |s| if matches!(s.phase, SignInPhase::Waiting { .. }) {
                s.fail(crate::oauth::GENERIC_FAILURE.into());
            });
        }
    }
    let done = attempt.clone();
    let _redeeming = Redeeming(&st, &done);
    let failed = |message: String| {
        update_sign_in(&st, &attempt, |s| s.fail(message.clone()));
        callback_page(StatusCode::BAD_REQUEST, "Sign-in not completed", &message)
    };
    if pending.provider != provider || pending.expired() {
        return failed(crate::oauth::GENERIC_FAILURE.into());
    }
    if let Some(error) = query.get("error") {
        return failed(crate::oauth::describe_failure(provider, Some(error), query.get("error_description").map(String::as_str)));
    }
    let Some(code) = query.get("code") else {
        return failed(crate::oauth::GENERIC_FAILURE.into());
    };
    match crate::oauth::finish_with(&st.app.cfg(), &st.oauth_http, pending, code).await {
        Ok(result) => {
            st.app.search_access.revoke(&result.account);
            let renewed = result.outcome == crate::oauth::Admission::Renewed;
            update_sign_in(&st, &attempt, |s| s.finish(SignInDone {
                status: if renewed { "renewed" } else { "added" }, account_id: Some(result.account.id.clone()), label: result.label.clone(),
                message: None, first_sync: Some("running"), first_sync_message: None,
            }));
            // Import that account only, independently of the browser redirect; a temporary
            // Graph/Gmail error must not roll back a valid consent. Background sync retries.
            let (st2, account) = (st.clone(), result.account.clone());
            tokio::spawn(async move {
                let outcome = crate::oauth::sync_with(&st2.app, &st2.oauth_http, &account).await;
                update_sign_in(&st2, &attempt, |s| {
                    if let SignInPhase::Done(done) = &mut s.phase {
                        match outcome {
                            Ok(_) => {
                                let pending = crate::oauth::mail_sync::progress(&st2.app.store, &account).is_some_and(|(current, _)| !current);
                                done.first_sync = Some(if pending { "pending" } else { "done" });
                            }
                            Err(e) => {
                                done.first_sync = Some("failed");
                                done.first_sync_message = Some(e.to_string());
                            }
                        }
                    }
                });
            });
            callback_page(StatusCode::OK, if renewed { "Account renewed" } else { "Account connected" }, "You can close this tab and return to Heron.")
        }
        Err(e) => failed(e.message()),
    }
}

/// Kept for the Slint app: sync every connected account of the provider in turn. If any fails, the
/// first error is returned after every account was tried; the ones that succeeded keep their data.
async fn sync_account(
    State(st): super::S,
    Path((provider, id)): Path<(String, String)>,
    peer: Option<axum::Extension<ConnectInfo<std::net::SocketAddr>>>,
    headers: HeaderMap,
) -> super::ApiResult {
    super::auth::owner_at_the_computer(&st, peer.map(|p| p.0), &headers)?;
    let provider = crate::oauth::Provider::parse(&provider)?;
    let account = listed_account(&st.app.cfg(), provider, &id)?;
    let (emails, events) = crate::oauth::sync_with(&st.app, &st.oauth_http, &account).await.map_err(vault_aware)?;
    let (current, progress) = crate::oauth::mail_sync::progress(&st.app.store, &account).ok_or_else(unknown_account)?;
    Ok(Json(json!({"mail_current":current, "mail_progress":progress, "emails":current.then_some(emails), "events":events})))
}

pub(super) async fn sync_oauth(State(st): super::S, Path(provider): Path<String>) -> super::ApiResult {
    let provider = crate::oauth::Provider::parse(&provider)?;
    let accounts = crate::oauth::connected_sources(&st.app, provider).map_err(vault_aware)?;
    let (mut emails, mut events, mut first_error) = (0, 0, None);
    for account in &accounts {
        match crate::oauth::sync_with(&st.app, &st.oauth_http, account).await {
            Ok((e, v)) => {
                emails += e;
                events += v;
            }
            Err(e) => {
                first_error.get_or_insert(e);
            }
        }
    }
    if let Some(e) = first_error {
        return Err(vault_aware(e));
    }
    let waiting: Vec<_> = accounts.iter().filter_map(|a| crate::oauth::mail_sync::progress(&st.app.store, a))
        .filter_map(|(current, text)| (!current).then_some(text)).collect();
    if !waiting.is_empty() {
        return Ok(Json(json!({"provider":provider.name(), "emails":null, "events":events, "mail_current":false, "mail_progress":waiting})));
    }
    Ok(Json(json!({"provider": provider.name(), "emails": emails, "events": events})))
}

/// Every waiting sign-in of the provider fails: a waiting sign-in can't be tied to an account
/// until its callback arrives, so none may re-add the account being removed.
pub(super) fn cancel_waiting_sign_ins(st: &super::ServerState, provider: crate::oauth::Provider) {
    let mut sign_ins = st.oauth_pending.lock().unwrap_or_else(|e| e.into_inner());
    for sign_in in sign_ins.values_mut() {
        if sign_in.provider == provider && matches!(sign_in.phase, SignInPhase::Waiting { .. }) {
            sign_in.fail(crate::oauth::cancelled_message(provider));
        }
    }
}

/// Disconnect one account: its record, items, memories and registry entry.
pub(super) async fn disconnect_account(State(st): super::S, Path((provider, id)): Path<(String, String)>) -> super::ApiResult {
    let provider = crate::oauth::Provider::parse(&provider)?;
    let account = listed_account(&st.app.cfg(), provider, &id)?;
    let _transition = st.oauth_transition.lock().await;
    cancel_waiting_sign_ins(&st, provider);
    // Wait for any provider-derived memory already being embedded/saved before deleting the
    // account's index and memories. No learning can commit after its record is gone.
    let _learning = crate::oauth::OAUTH_LEARNING_COMMIT.lock().await;
    let (items, memories) = crate::oauth::disconnect(&st.app, &account).map_err(vault_aware)?;
    Ok(Json(json!({"provider": provider.name(), "account_id": account.id, "removed_items": items, "removed_memories": memories})))
}

/// Kept for the Slint app, which knows one account per provider: with none listed it removes what
/// is left from before the upgrade, with one it disconnects it, and with several it refuses.
pub(super) async fn disconnect_oauth(State(st): super::S, Path(provider): Path<String>) -> super::ApiResult {
    let provider = crate::oauth::Provider::parse(&provider)?;
    let _transition = st.oauth_transition.lock().await;
    let listed = crate::oauth::read_registry(&st.app.cfg(), provider).map_err(vault_aware)?;
    if listed.len() > 1 {
        return Err(super::ApiError(StatusCode::CONFLICT, format!("Several {} accounts are set up in Heron. Disconnect them one at a time in the Heron Mac app's Settings.", provider.label())));
    }
    cancel_waiting_sign_ins(&st, provider);
    let _learning = crate::oauth::OAUTH_LEARNING_COMMIT.lock().await;
    let (items, memories) = match listed.first() {
        Some(id) => crate::oauth::disconnect(&st.app, &crate::oauth::AccountRef::new(provider, id.as_str())),
        None => crate::oauth::disconnect_old_data(&st.app, provider),
    }.map_err(vault_aware)?;
    Ok(Json(json!({"provider": provider.name(), "removed_items": items, "removed_memories": memories})))
}

// ---------- onboarding & context sources ----------

pub(super) async fn get_sources(State(st): super::S) -> super::ApiResult {
    let mut documents = super::files::source_summary(&st.app).await;
    let cfg = st.app.cfg();
    let store = &st.app.store;
    let learned = |source: &str| store.memories_by_source(source, 500).map(|m| m.len()).unwrap_or(0);
    if documents["connected"] == true {
        documents["learned"] = json!(learned("documents"));
    }
    let hosts: Vec<String> = crate::sources::calendar_links(&cfg).iter().filter_map(|l| url::Url::parse(&crate::sources::normalize_calendar_url(l)).ok()).filter_map(|u| u.host_str().map(String::from)).collect();
    // Any account connected; counts add up every account's sources by family.
    let google_accounts = crate::oauth::source_accounts(&st.app, crate::oauth::Provider::Google).map_err(vault_aware)?;
    let microsoft_accounts = crate::oauth::source_accounts(&st.app, crate::oauth::Provider::Microsoft).map_err(vault_aware)?;
    let listed = !google_accounts.is_empty() || !microsoft_accounts.is_empty();
    let google = google_accounts.iter().any(|account| account.connected);
    let microsoft = microsoft_accounts.iter().any(|account| account.connected);
    let local_status = |name: &str| st.app.search_access.with_local_revision(name, |revision| {
        let connected = store.kv_get(name).as_deref() == Some("1");
        json!({
            "connected": connected,
            "indexed": store.knowledge_count(name),
            "learned": learned(name),
            "refresh_revision": connected.then(|| revision.to_string()),
        })
    });
    let family = |bases: &[&str]| bases.iter().map(|b| store.knowledge_count_family(b)).sum::<i64>();
    let oauth_email_count = family(&["google_email", "microsoft_email"]);
    let oauth_calendar_count = family(&["google_calendar", "microsoft_calendar"]);
    Ok(Json(json!({
        "onboarded": store.kv_get("onboarded").is_some(),
        "demo": crate::llm::is_demo(&cfg),
        "has_model": cfg.api_key().is_some() || super::settings::is_local(&cfg.llm.base_url),
        "model": cfg.llm.model,
        "about": {"saved": learned("onboarding"), "indexed": store.knowledge_count("about"), "learned": learned("about")},
        "computer": {"connected": store.knowledge_count("computer") > 0, "indexed": store.knowledge_count("computer"), "learned": learned("computer")},
        "documents": documents,
        "calendar": {"connected": !hosts.is_empty() || google || microsoft, "hosts": hosts, "indexed": store.knowledge_count("calendar") + oauth_calendar_count, "learned": learned("calendar"),
            // The link-based calendar on its own: Google/Microsoft accounts are separate sources with their own state.
            "ics_connected": !hosts.is_empty(), "ics_indexed": store.knowledge_count("calendar")},
        "calendar_local": local_status("calendar_local"),
        "email": {"connected": cfg.sources.email.is_some() || google || microsoft, "address": cfg.sources.email.as_ref().map(|e| e.username.clone()), "indexed": store.knowledge_count("email") + oauth_email_count, "learned": learned("email"),
            // The password-based mailbox (iCloud, or any IMAP server) on its own, independent of the Google/Microsoft accounts.
            "imap_connected": cfg.sources.email.is_some(), "imap_host": cfg.sources.email.as_ref().map(|e| e.host.clone()), "imap_indexed": store.knowledge_count("email")},
        "mail_local": local_status("mail_local"),
        "oauth": {"google": google, "microsoft": microsoft},
        "oauth_accounts_listed": listed,
        // Sources the last background refresh could not reach, with the time of the first failure.
        "problems": crate::sources_health::as_json(store),
    })))
}

fn write_local_snapshot(app: &crate::app::App, source: &str, body: &Value, save: impl FnOnce() -> anyhow::Result<usize>) -> super::ApiResult {
    app.search_access.with_local_revision(source, |current| {
        let expected = body.get("refresh_revision");
        if let Some(revision) = expected {
            let local = current.to_string();
            if revision.as_str() != Some(local.as_str()) || app.store.kv_read(source)?.as_deref() != Some("1") {
                return Err(super::ApiError(StatusCode::CONFLICT, "This connection changed. Check its status before refreshing.".into()));
            }
        }
        let indexed = save()?;
        if expected.is_none() {
            *current = uuid::Uuid::new_v4();
        }
        Ok(Json(json!({"indexed": indexed})))
    })
}

pub(super) async fn connect_source(State(st): super::S, Path(name): Path<String>, Json(b): Json<Value>) -> super::ApiResult {
    let text = |k: &str| b.get(k).and_then(|v| v.as_str()).map(str::trim).filter(|v| !v.is_empty());
    let app = &st.app;
    // Secrets are kept by the Heron folder, not in the settings. Every settings change below is
    // applied to the settings as they are when it is saved, never to a copy taken before an await.
    let cfg = app.cfg();
    let result = match name.as_str() {
        "about" => {
            let about: crate::sources::About = serde_json::from_value(b.clone())?;
            json!({"saved": crate::sources::save_about(app, &about).await?})
        }
        "computer" => json!({"learned": crate::sources::scan_computer(app).await?}),
        "documents" => {
            let raw = text("path").ok_or_else(|| super::bad("Enter the folder that holds your notes or documents."))?;
            super::files::add_folder(app, raw)?;
            // A small folder is read before the answer. A large one goes on after it.
            let reading = super::files::read_folders(app);
            json!({"indexed": tokio::time::timeout(std::time::Duration::from_secs(5), reading).await.ok().and_then(|r| r.ok()).transpose()?.unwrap_or(0)})
        }
        "calendar" => {
            let link = text("url").ok_or_else(|| super::bad("Paste your calendar's private ICS link."))?;
                    // do not keep a link that does not work
            json!({"indexed": crate::sources::add_calendar(app, link).await?})
        }
        "email" => {
            let host = text("host").ok_or_else(|| super::bad("Enter your mail server, for example imap.gmail.com."))?;
            let username = text("username").ok_or_else(|| super::bad("Enter your email address."))?;
            let password = text("password").ok_or_else(|| super::bad("Enter the app password for this account."))?;
            let port = match b.get("port").filter(|p| !p.is_null()) {
                None => 993,
                Some(port) => port.as_u64().and_then(|p| u16::try_from(p).ok()).filter(|p| *p > 0).ok_or_else(|| super::bad("The mail port is a number from 1 to 65535, such as 993."))?,
            };
            let tls = b.get("tls").and_then(|t| t.as_bool()).unwrap_or(true);
            // Prove the sign-in works before saving anything.
            crate::mail::fetch_recent(host, port, tls, username, password, 1).await?;
            cfg.store_secret("email_password", password)?;
            let authserv_id = text("authserv_id").unwrap_or_default().to_string();
            let email = crate::config::EmailConfig { host: host.to_string(), port, username: username.to_string(), tls, authserv_id };
            app.update_config(ConfigChange::edit(|c| c.sources.email = Some(email)))?;
            app.search_access.reset("email");
            json!({"indexed": crate::sources::sync_email(app).await?})
        }
        // Events the Mac app read with EventKit. Outside content, like every calendar source.
        "calendar_local" => {
            let events: Vec<crate::sources::LocalEvent> = serde_json::from_value(b.get("events").cloned().unwrap_or(Value::Null))
                .map_err(|_| super::bad("The calendar events were not in the expected format."))?;
            return write_local_snapshot(app, &name, &b, || crate::sources::sync_calendar_local(app, events));
        }
        // Messages the Mac app read from the Mail app over Apple Events. Outside content, like every email source.
        "mail_local" => {
            let mail: Vec<crate::sources::LocalMail> = serde_json::from_value(b.get("messages").cloned().unwrap_or(Value::Null))
                .map_err(|_| super::bad("The messages were not in the expected format."))?;
            return write_local_snapshot(app, &name, &b, || crate::sources::sync_mail_local(app, mail));
        }
        _ => return Err(super::ApiError(StatusCode::NOT_FOUND, "Unknown source.".into())),
    };
    Ok(Json(result))
}

pub(super) async fn learn_source(State(st): super::S, Path(name): Path<String>) -> super::ApiResult {
    Ok(Json(json!({"learned": crate::sources::learn(&st.app, &name).await?})))
}

/// Disconnect a source and forget everything that came from it.
pub(super) async fn disconnect_source(State(st): super::S, Path(name): Path<String>) -> super::ApiResult {
    if !crate::sources::SOURCES.contains(&name.as_str()) {
        return Err(super::ApiError(StatusCode::NOT_FOUND, "Unknown source.".into()));
    }
    let cfg = st.app.cfg();
    // A bare OAuth name belongs to no account. While the provider's upgrade is incomplete the
    // migration still needs those rows, so only the OAuth disconnect may remove them. Once it is
    // done no listed account uses bare names, so what is left (rows brought back by restoring a
    // backup from before the upgrade) may be erased here.
    if let Some(provider) = crate::oauth::Provider::of_base(&name) {
        if crate::oauth::upgrade_pending(&cfg, provider).map_err(vault_aware)? {
            return Err(super::bad("Disconnect Google or Microsoft under Settings > Google and Microsoft accounts to remove its data."));
        }
        let items = st.app.store.clear_knowledge(&name)?;
        let memories = st.app.store.delete_memories_by_source(&name)?;
        return Ok(Json(json!({"removed_items": items, "removed_memories": memories})));
    }
    // OAuth consent covers both mail and calendar. Do not silently claim that clicking a legacy
    // source's Disconnect button removed an account: refused while any account of either provider
    // is listed, a signed-out one included.
    if name == "email" || name == "calendar" {
        for provider in crate::oauth::Provider::ALL {
            if crate::oauth::any_listed(&cfg, provider).map_err(vault_aware)? {
                return Err(super::bad("An account is still listed, even if signed out. Disconnect Google or Microsoft in Settings > Connections first."));
            }
        }
    }
    // The password-based mailbox and the link-based calendar are their own sources. Disconnecting them touches only
    // what they hold ("email" and "calendar" rows), never a Google or Microsoft account, which has
    // its own Disconnect and its own sources (google_email:<id>, microsoft_calendar:<id>, ...).
    match name.as_str() {
        "email" => {
            cfg.store_secret("email_password", "")?;
            st.app.search_access.reset(&name);
        }
        "calendar" => {
            st.app.search_access.calendar.replace(None, |_| cfg.store_secret("calendar_links", ""))?;
        }
        _ => {}
    }
    st.app.update_config(ConfigChange::edit(|c| match name.as_str() {
        "email" => c.sources.email = None,
        "calendar" => c.sources.calendars.clear(),
        "documents" => c.sources.folders.clear(),
        _ => {}
    }))?;
    let clear = || {
        crate::followups::forget_origin(&st.app.store, &name)?;
        crate::money::forget_origin(&st.app.store, &name)?;
        st.app.store.clear_knowledge(&name)
    };
    let finish = |items| -> super::ApiResult {
        let memories = st.app.store.delete_memories_by_source(&name)?;
        Ok(Json(json!({"removed_items": items, "removed_memories": memories})))
    };
    if name == "calendar_local" || name == "mail_local" {
        return st.app.search_access.with_local_revision(&name, |current| {
            st.app.store.kv_delete(&name)?;
            *current = uuid::Uuid::new_v4();
            finish(clear()?)
        });
    }
    let items = clear()?;
    if name == crate::my_files::SOURCE {
        // With no folders left, this empties the index and what conversations quoted from it.
        super::files::read_folders(&st.app).await??;
    }
    finish(items)
}

pub(super) async fn set_onboarded(State(st): super::S) -> super::ApiResult {
    st.app.store.kv_set("onboarded", "1")?;
    Ok(Json(json!({"ok": true})))
}

pub(super) fn routes() -> Router<Arc<super::ServerState>> {
    Router::new()
        .route("/sources", get(get_sources))
        .route("/oauth", get(get_oauth_status))
        .route("/oauth/sign-ins/{attempt}", get(get_sign_in))
        .route("/oauth/{provider}/client", axum::routing::put(save_client).delete(remove_client))
        .route("/oauth/{provider}/start", post(start_oauth))
        .route("/oauth/{provider}/sync", post(sync_oauth))
        .route("/oauth/{provider}/accounts/{id}", delete(disconnect_account))
        .route("/oauth/{provider}/accounts/{id}/sync", post(sync_account))
        .route("/oauth/{provider}", delete(disconnect_oauth))
        .route("/sources/{name}", post(connect_source).delete(disconnect_source))
        .route("/sources/{name}/learn", post(learn_source))
        .route("/onboarded", post(set_onboarded))
}

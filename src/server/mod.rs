//! Local HTTP server behind the desktop app and web UI.
//! Loopback-only by default; every API call requires the per-launch token.

mod accounts;
mod work;
mod calls;
mod team;
mod looks;
mod office;
mod practice;
mod live_practice;
mod opinions;
mod auth;
mod chat;
mod continuation;
mod paid_text;
mod document_reviews;
mod clones;
mod computers;
mod copies;
mod crash_reports;
mod crypto;
mod look_after;
mod memory;
mod answer_context;
mod move_backup;
mod approvals;
mod phone_away;
mod phone_card;
mod phone_jobs;
mod phone_push;
mod phones;
mod pieces;
mod phone_models;
mod phone_settings;
mod phone_team;
mod places;
mod visit;
mod signed;
mod owner_call;
mod voice;
mod settings;
mod share;
mod show;
mod schedules;
mod model_privacy;
mod agents;
mod oauth;
mod cloud;
mod observe;
mod connectors;
mod channels;
mod organism;
mod evolution;
mod own_code;
mod self_evolution;
mod files;
mod library;
mod followups;
mod habits;
mod stand_in;
mod inherit;
mod money;
mod providers;
mod watchers;
mod passwords;
mod vm;
mod debug;

#[cfg(test)]
pub(crate) use settings::save_settings;
pub(crate) use settings::save_own;
use crate::agent::Session;
/// Suggestion-card routes (docs/designs/heron-proactive-onboarding.md).
mod cards;
use crate::app::{App, ConfigChange, Lift};
use crate::config::Config;
use crate::events::Item;
use crate::permissions::{Approval, ApprovalRequest, Approver, Mode};
use anyhow::{Context, Result};
use async_trait::async_trait;
use axum::extract::{ConnectInfo, Path, Query, Request, State};
use axum::http::{header, HeaderMap, StatusCode};
use axum::middleware::{self, Next};
use axum::response::sse::{Event as SseEvent, KeepAlive, Sse};
use axum::response::{Html, IntoResponse, Response};
use axum::routing::{delete, get, post};
use axum::{Json, Router};
use futures_util::StreamExt;
use serde::Deserialize;
use serde_json::{json, Value};
use std::collections::{HashMap, HashSet};
use std::sync::{Arc, Mutex};
use std::time::Duration;
use tokio::sync::oneshot;
const INDEX_HTML: &str = include_str!("../../assets/index.html");
/// A live approval waiting for `POST /api/approve`.
struct PendingApproval {
    session_id: String,
    run_id: String,
    /// The `approval` event as published, so a client that missed it can get it back (`GET /api/approvals/live`).
    event: Value,
    call: approvals::AskedCall,
    /// The answer, and where it was given.
    tx: oneshot::Sender<(Approval, &'static str)>,
}
pub struct ServerState {
    pub app: Arc<App>,
    pub token: String,
    /// True unless the user deliberately bound the server to a non-loopback address.
    pub loopback_only: bool,
    /// The one address the server listens on, when it isn't every address and not this computer's own. A
    /// browser on this computer reaches the server from that same address.
    listens_on: std::sync::OnceLock<std::net::IpAddr>,
    /// Webhooks whose last delivery is still being worked on, by name.
    hooks_running: Mutex<HashSet<String>>,
    approvals: Mutex<HashMap<String, PendingApproval>>,
    /// Sign-in records by their `attempt` handle: waiting, then the result. At most 16, each kept
    /// ten minutes. Never persisted or exposed to the model. Polling takes only this mutex.
    oauth_pending: Mutex<HashMap<String, oauth::SignIn>>,
    /// Serialize sign-in start, callback token installation and account disconnect.
    oauth_transition: tokio::sync::Mutex<()>,
    /// How the provider is reached: the network, or a test's fake.
    oauth_http: crate::oauth::ProviderHttp,
    cloud: Mutex<Option<cloud::Session>>,
    /// Runs in progress, by conversation, with their run id: a run that is finishing can never
    /// clear the entry of the one that followed it. Only `POST /api/cancel` aborts a run.
    running: Mutex<HashMap<String, (String, tokio::task::JoinHandle<()>)>>,
    /// Which of them answer something said out loud, by run id. A call takes the place of these only.
    spoken: Mutex<HashSet<String>>,
    /// Conversations whose reply now is one a piece of split work was started with.
    pieces: Mutex<HashSet<String>>,
    /// The one CLI install job (owner routes only).
    installs: crate::install::Installs,
    /// The memory deleted last, for a moment, so Undo can put it back.
    forgotten: Mutex<Vec<(i64, crate::store::ForgottenMemory, tokio::time::Instant)>>,
    /// Who is reported to be speaking or listening.
    sounding: voice::Sounding,
    /// The one voice download.
    voice_packs: crate::voice_packs::VoicePacks,
    /// Copying a person's voice, one at a time.
    studio: Arc<crate::voice_clones::Studio>,
    /// The one CLI sign-in (owner routes only).
    logins: crate::cli_login::Logins,
    skill_checks: team::SkillChecks,
    opinions: opinions::Running,
    shared_trial: Mutex<debug::TrialShare>,
    continuations: Arc<Mutex<HashMap<String, continuation::Offer>>>,
    review_quotes: Mutex<HashMap<String, document_reviews::Approval>>,
    /// Shared things a team's bots have not had a turn to take yet, by the bot's own conversation.
    shared: Mutex<HashMap<String, Vec<crate::senses::Share>>>,
    /// The door paired phones come in by.
    phones: phones::Door,
}
impl ServerState {
    fn new(app: Arc<App>, token: String, loopback_only: bool, oauth_http: crate::oauth::ProviderHttp) -> Arc<ServerState> {
        app.share();
        // Whatever a message was waiting for ended with the last core. The owner decides about it.
        if let Err(e) = app.store.hold_all_waiting() {
            eprintln!("could not hold the waiting messages: {e:#}");
        }
        Arc::new(ServerState { app, token, loopback_only, listens_on: Default::default(), hooks_running: Default::default(), approvals: Default::default(), oauth_pending: Default::default(), oauth_transition: Default::default(), oauth_http, running: Default::default(), spoken: Default::default(), pieces: Default::default(), forgotten: Default::default(), sounding: Default::default(), installs: crate::install::Installs::real(), voice_packs: Default::default(), studio: Default::default(), logins: Default::default(), skill_checks: Default::default(), opinions: Default::default(), shared_trial: Default::default(), continuations: Default::default(), review_quotes: Default::default(), cloud: Default::default(), shared: Default::default(), phones: Default::default() })
    }

    /// The run is over: clear its entry. False when a cancel got there first, in which case the
    /// cancel has published the run's last events.
    fn finish(&self, sid: &str, run_id: &str) -> bool {
        self.spoken.lock().unwrap().remove(run_id);
        let mut running = self.running.lock().unwrap();
        if running.get(sid).is_some_and(|(id, _)| id == run_id) {
            running.remove(sid);
            true
        } else {
            false
        }
    }
}
mod artifacts;
mod ask_rules_api;
mod intelligence_api;
mod projects;
mod memory_review_api;
mod persona_api;
mod apps_api;
mod plugins_api;
mod recipes_api;
mod recap;
mod spend_api;
mod skill_cards;
type S = State<Arc<ServerState>>;
type ApiResult = std::result::Result<Json<Value>, ApiError>;
pub struct ApiError(StatusCode, String);
impl ApiError {
    pub(crate) fn new(status: StatusCode, message: impl Into<String>) -> Self {
        ApiError(status, message.into())
    }
}
impl IntoResponse for ApiError {
    fn into_response(self) -> Response {
        (self.0, Json(json!({"error": self.1}))).into_response()
    }
}

impl<E: Into<anyhow::Error>> From<E> for ApiError {
    fn from(e: E) -> Self {
        ApiError(StatusCode::BAD_REQUEST, format!("{:#}", e.into()))
    }
}

fn bad(msg: &str) -> ApiError {
    ApiError(StatusCode::BAD_REQUEST, msg.to_string())
}
pub fn new_token() -> String {
    format!("{}{}", uuid::Uuid::new_v4().simple(), uuid::Uuid::new_v4().simple())
}
/// The router, loopback-only unless `[server] bind` names another address.
pub fn router(app: Arc<App>, token: String) -> Router {
    let bind = app.cfg().server.bind.clone();
    let loopback_only = matches!(bind.as_str(), "127.0.0.1" | "localhost" | "::1");
    router_with(app, token, loopback_only)
}
/// The router, with loopback-only checking as given (from the address actually bound).
pub fn router_with(app: Arc<App>, token: String, loopback_only: bool) -> Router {
    build_router(app, token, loopback_only, crate::oauth::ProviderHttp::Live)
}
/// Tests only: the router with a scripted OAuth provider.
#[cfg(test)]
pub(crate) fn router_with_http(app: Arc<App>, token: String, loopback_only: bool, http: crate::oauth::ProviderHttp) -> Router {
    build_router(app, token, loopback_only, http)
}
fn build_router(app: Arc<App>, token: String, loopback_only: bool, http: crate::oauth::ProviderHttp) -> Router {
    build_router_with_installs(app, token, loopback_only, http, crate::install::Installs::real())
}
fn build_router_with_installs(app: Arc<App>, token: String, loopback_only: bool, http: crate::oauth::ProviderHttp, installs: crate::install::Installs) -> Router {
    build(app, token, loopback_only, http, installs).0
}
/// The router and the state behind it, for work the server starts by itself.
fn build(app: Arc<App>, token: String, loopback_only: bool, http: crate::oauth::ProviderHttp, installs: crate::install::Installs) -> (Router, Arc<ServerState>) {
    // The Mac app's driver reaches the computer tools through this home's bridge (computer/bridge.rs).
    crate::computer::bridge::attach(&app.cfg().home, app.events.clone());
    crate::vm::attach(&app.cfg().home, &app.workspace, app.events.clone());
    crate::calls::attach(&app);
    let mut state = ServerState::new(app, token, loopback_only, http);
    Arc::get_mut(&mut state).expect("the state is not shared yet").installs = installs;
    look_after::start(&state);
    pieces::start(&state);
    let api = Router::new()
        // Connector directory is metadata only. Creating registrations or
        // storing API keys never activates a remote tool or exposes a key.
        .merge(settings::routes())
        .merge(crash_reports::routes())
        .merge(chat::routes())
        .merge(continuation::routes())
        .merge(document_reviews::routes())
        .merge(copies::routes())
        .merge(files::routes())
        .merge(library::routes())
        .route("/files/cloud", post(cloud::handle))
        .merge(artifacts::routes())
        .merge(move_backup::routes())
        .merge(computers::routes())
        .merge(memory::routes())
        .merge(agents::routes())
        .merge(accounts::routes())
        .merge(work::routes())
        .merge(team::routes())
        .merge(opinions::routes())
        .merge(calls::routes())
        .merge(followups::routes())
        .merge(habits::routes())
        .merge(stand_in::routes())
        .merge(money::routes())
        .merge(crypto::routes())
        .merge(looks::routes())
        .merge(visit::routes())
        .merge(office::routes())
        .merge(practice::routes())
        .merge(live_practice::routes())
        .merge(schedules::routes())
        .merge(recap::routes())
        .merge(if crate::webhook::offered() { schedules::hook_routes() } else { Router::new() })
        .merge(watchers::routes())
        .merge(passwords::routes())
        .merge(observe::routes())
        .merge(share::routes())
        .merge(show::routes())
        .merge(connectors::routes())
        .merge(apps_api::routes())
        .merge(plugins_api::routes())
        .merge(voice::routes())
        .merge(approvals::routes())
        .merge(phones::routes())
        .merge(owner_call::routes())
        .merge(channels::routes())
        .merge(oauth::routes())
        .merge(providers::routes())
        .merge(vm::routes())
        .merge(debug::routes())
        .merge(organism::routes())
        .merge(evolution::routes())
        .merge(own_code::routes())
        .merge(self_evolution::routes())
        .merge(inherit::routes())
        .route("/self", get(persona_api::get_self))
        .merge(intelligence_api::routes())
        .merge(projects::routes())
        .merge(spend_api::routes())
        .merge(skill_cards::routes())
        .layer(middleware::from_fn_with_state(state.clone(), auth::auth));
    let router = Router::new()
        .route("/", get(|| async { ([(header::CACHE_CONTROL, "no-store"), (header::HeaderName::from_static("content-security-policy"), "default-src 'self'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src 'self' data:; connect-src 'self'; frame-ancestors 'none'")], Html(INDEX_HTML)) }))
        // OAuth provider redirects cannot carry Heron\'s API bearer token; the callback is
        // authenticated by an unguessable, single-use state and a loopback Host check.
        .route("/oauth/callback/connector", get(apps_api::callback))
        .route("/oauth/callback/files/{provider}", get(cloud::callback))
        .route("/oauth/callback/{provider}", get(oauth::oauth_callback))
        .merge(if crate::webhook::offered() { Router::new().route("/hooks/{name}", post(schedules::trigger_hook)) } else { Router::new() })
        .nest("/api", api)
        .with_state(state.clone());
    (router, state)
}
async fn run_server<L>(app: Arc<App>, listener: L, router: Router) -> Result<()>
where
    // A plain `TcpListener`, or the HTTPS one from `server_tls`.
    L: axum::serve::Listener<Addr = std::net::SocketAddr>,
    for<'a> std::net::SocketAddr: axum::extract::connect_info::Connected<axum::serve::IncomingStream<'a, L>>,
{
    // After the endpoint line. A Keychain prompt here does not block `heron serve --print-endpoint`.
    let migrating = app.clone();
    let _ = tokio::task::spawn_blocking(move || crate::oauth::migrate_legacy_accounts(&migrating)).await;
    tokio::spawn(app.clone().scheduler_loop());
    tokio::spawn(app.clone().observer_loop());
    tokio::spawn(app.clone().page_watch_loop());
    crate::calls::attach(&app).resume();
    tokio::spawn(app.clone().browser_wait_loop());
    crate::telegram::spawn_if_configured(&app);
    crate::teams_bot::spawn_if_configured(&app);
    crate::discord_bot::spawn_if_configured(&app);
    crate::slack_bot::spawn_if_configured(&app);
    crate::email_bot::spawn_if_configured(&app);
    axum::serve(listener, router.into_make_service_with_connect_info::<std::net::SocketAddr>()).await?;
    Ok(())
}
/// A server that is running: where it is, its token, and whether this core runs background work.
pub struct Started {
    /// The launch URL, with the token.
    pub url: String,
    pub port: u16,
    pub token: String,
    /// False when another Heron on this home already holds `background.lock`.
    pub background_owner: bool,
    pub task: tokio::task::JoinHandle<Result<()>>,
}
/// Bind and start serving in the background. Returns the launch URL (with token) and the server task.
pub async fn start(app: Arc<App>, bind: &str, port: u16) -> Result<(String, tokio::task::JoinHandle<Result<()>>)> {
    let started = start_endpoint(app, bind, port).await?;
    Ok((started.url, started.task))
}
/// The Mac app's core (`heron serve --print-endpoint`): loopback, a free port, and the app attached
/// before the scheduler starts, so the owner's notifications go to the app from the first job on.
pub async fn start_native_endpoint(app: Arc<App>) -> Result<Started> {
    app.attach_native_app();
    start_endpoint(app, "127.0.0.1", 0).await
}
/// Every port a server in this process listens on. Sandboxed commands may not reach them.
static BOUND_PORTS: Mutex<Vec<u16>> = Mutex::new(Vec::new());
pub fn bound_ports() -> Vec<u16> {
    BOUND_PORTS.lock().unwrap_or_else(|e| e.into_inner()).clone()
}
/// A port in [`bound_ports`] for as long as this lives. The server's task holds it, because a port
/// it gave back may go to another program, such as an app the owner connects.
struct BoundPort(u16);
impl BoundPort {
    fn note(port: u16) -> BoundPort {
        BOUND_PORTS.lock().unwrap_or_else(|e| e.into_inner()).push(port);
        BoundPort(port)
    }
}
impl Drop for BoundPort {
    fn drop(&mut self) {
        let mut ports = BOUND_PORTS.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(at) = ports.iter().position(|p| *p == self.0) {
            ports.swap_remove(at);
        }
    }
}
/// Bind and start serving in the background. Loopback-only checking follows the address bound.
pub async fn start_endpoint(app: Arc<App>, bind: &str, port: u16) -> Result<Started> {
    let listener = match tokio::net::TcpListener::bind((bind, port)).await {
        Ok(l) => l,
        // The preferred port is taken (perhaps another Heron window): fall back to any free port.
        Err(_) => tokio::net::TcpListener::bind((bind, 0)).await?,
    };
    start_on(app, listener, new_token()).await
}
/// A Heron on a server (`heron serve --server`): loopback only, always the same port, and a token kept
/// in the Heron folder, so a link through ssh works again after a restart.
pub async fn start_server(app: Arc<App>, port: u16) -> Result<Started> {
    app.sync_unrestricted_window()?;
    if app.policy.unrestricted() {
        anyhow::bail!("Unrestricted mode stays off while Heron is running as a server. Turn it off, then start the server again.");
    }
    app.mark_hosted_server();
    let token = kept_token(&app.cfg().home)?;
    let listener = tokio::net::TcpListener::bind(("127.0.0.1", port)).await.inspect_err(|_| crate::evolution::health::start_called_off(&app.cfg())).with_context(|| format!("port {port} is in use on this computer"))?;
    start_on(app, listener, token).await
}
/// The token of a Heron on a server. Made on first use; delete the file and restart for a new one.
pub fn kept_token(home: &std::path::Path) -> Result<String> {
    use std::io::Write;
    crate::test_isolation::refuse_real_data_dir(home);
    let path = home.join("server.token");
    match std::fs::read_to_string(&path) {
        Ok(text) => {
            let token = text.trim();
            if token.len() < 32 || !token.bytes().all(|b| b.is_ascii_alphanumeric()) {
                anyhow::bail!("{} is damaged. Delete it and restart Heron for a new link.", path.display());
            }
            Ok(token.to_string())
        }
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
            std::fs::create_dir_all(home)?;
            let token = new_token();
            crate::file_vault::private_file(&path, true)?.write_all(token.as_bytes())?;
            Ok(token)
        }
        Err(e) => Err(e).with_context(|| format!("reading {}", path.display())),
    }
}
/// Where a browser on this computer finds a server that listens on `addr`.
fn reachable(addr: std::net::SocketAddr) -> String {
    use std::net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr};
    let ip = match addr.ip() {
        IpAddr::V4(ip) if ip.is_unspecified() => Ipv4Addr::LOCALHOST.into(),
        IpAddr::V6(ip) if ip.is_unspecified() => Ipv6Addr::LOCALHOST.into(),
        ip => ip,
    };
    SocketAddr::new(ip, addr.port()).to_string()
}
async fn start_on(app: Arc<App>, listener: tokio::net::TcpListener, token: String) -> Result<Started> {
    let addr = listener.local_addr()?;
    let tls = crate::server_tls::prepare(&app.cfg().server, &app.cfg().home, addr.ip())?;
    let bound = BoundPort::note(addr.port());
    let scheme = if tls.is_some() { "https" } else { "http" };
    let url = format!("{scheme}://{}/?token={token}", reachable(addr));
    // Before anything can be started from the app: if this Heron is to own background work, it takes
    // ownership (and reports what the previous one left unfinished) now, never in the middle of its own work.
    let background_owner = app.own_background_work();
    if background_owner {
        if let Err(err) = crate::organism::Organism::recover(&app.store) {
            eprintln!("heron: long runs could not be taken up again: {err:#}");
        }
    }
    if let Err(err) = crate::evolution::health::reconcile_on_boot(&app.store, app.cfg().as_ref()) {
        eprintln!("heron: upgrade health check could not finish: {err:#}");
    }
    let (router, state) = build(app.clone(), token.clone(), addr.ip().is_loopback(), crate::oauth::ProviderHttp::Live, crate::install::Installs::real());
    if !addr.ip().is_unspecified() {
        let _ = state.listens_on.set(addr.ip().to_canonical());
    }
    // Only the Heron that owns background work: another one here may be running that team now.
    if background_owner {
        tokio::spawn(team::resume_cut_off(state.clone()));
    }
    phones::resume(&state).await;
    phone_push::start(&state)?;
    tokio::spawn(inherit::watch(state));
    let task = match tls {
        Some(tls) => {
            eprintln!("{}", crate::server_tls::pairing_line(&tls.fingerprint));
            let serving = run_server(app, crate::server_tls::served(crate::server_tls::TlsListener::new(listener, tls.acceptor)?), router);
            tokio::spawn(async move {
                let _bound = bound;
                serving.await
            })
        }
        None => tokio::spawn(async move {
            let _bound = bound;
            run_server(app, listener, router).await
        }),
    };
    Ok(Started { url, port: addr.port(), token, background_owner, task })
}
/// The one line `heron serve --print-endpoint` prints for the Mac app.
pub fn endpoint_line(started: &Started) -> String {
    json!({"port": started.port, "token": started.token, "background_owner": started.background_owner, "version": env!("CARGO_PKG_VERSION")}).to_string()
}

#[cfg(test)]
mod tests;

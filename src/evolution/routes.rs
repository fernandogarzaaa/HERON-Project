//! HTTP and SSE for the organism. Accept reads the peer from the socket and refuses anything that
//! is not this computer. The handlers sit behind the server's existing token check.

use super::apply::{self, AcceptBody};
use super::health;
use super::persist;
use super::signals::{self, Capture};
use super::{command, engine, CandidateStatus, EvolutionCandidate, EvolutionPaths, SignalKind};
use crate::config::EvolutionConfig;
use crate::store::Store;
use axum::extract::{Path, Request, State};
use axum::http::StatusCode;
use axum::response::sse::{Event, KeepAlive, Sse};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post};
use axum::{Json, Router};
use futures_util::stream;
use serde::Deserialize;
use serde_json::{json, Value};
use std::convert::Infallible;
use std::time::Duration;

pub trait EvolutionAccess: Clone + Send + Sync + 'static {
    fn store(&self) -> Store;
    fn evolution_config(&self) -> EvolutionConfig;
    fn home(&self) -> std::path::PathBuf;
}

pub fn routes<S>() -> Router<S>
where
    S: EvolutionAccess,
{
    Router::new()
        .route("/health", get(health_route::<S>))
        .route("/evolution/signals", get(list_signals::<S>).post(record_signal::<S>))
        .route("/evolution/diagnose", post(diagnose::<S>))
        .route("/evolution/candidates", get(list_candidates::<S>))
        .route("/evolution/candidates/{id}", get(get_candidate::<S>))
        .route("/evolution/candidates/{id}/accept", post(accept::<S>))
        .route("/evolution/candidates/{id}/reject", post(reject::<S>))
        .route("/evolution/candidates/{id}/events", get(events::<S>))
        .route("/evolution/history", get(history::<S>))
}

async fn health_route<S: EvolutionAccess>(State(st): State<S>) -> Response {
    Json(health_body(&st.store())).into_response()
}

pub fn health_body(store: &Store) -> Value {
    let report = health::live_report(store);
    json!({
        "ok": report.healthy(),
        "daemon_boot": report.daemon_boot,
        "store_ok": report.store_ok,
        "core_api": report.core_api,
        "invariants_ok": report.invariants_ok,
        "version": super::build_version(),
        "reason": report.reason,
    })
}

async fn list_signals<S: EvolutionAccess>(State(st): State<S>) -> Response {
    match signals::list(&st.store()) {
        Ok(rows) => Json(json!({ "signals": rows })).into_response(),
        Err(err) => bad(StatusCode::BAD_REQUEST, &format!("{err:#}")),
    }
}

#[derive(Deserialize)]
struct SignalBody {
    kind: String,
    location: String,
    summary: String,
    #[serde(default)]
    origin_tainted: bool,
}

async fn record_signal<S: EvolutionAccess>(State(st): State<S>, Json(body): Json<SignalBody>) -> Response {
    let Some(kind) = SignalKind::parse(&body.kind) else {
        return bad(StatusCode::BAD_REQUEST, "kind must be Error, Limitation, MissingCapability, Performance, or UserReported");
    };
    let cfg = config_of(&st);
    match signals::record(&st.store(), Capture { kind, location: body.location, summary: body.summary, origin_tainted: body.origin_tainted, version: super::build_version(), commit: signals::commit_of(&cfg) }) {
        Ok(signal) => (StatusCode::CREATED, Json(json!({ "signal": signal }))).into_response(),
        Err(err) => bad(StatusCode::BAD_REQUEST, &format!("{err:#}")),
    }
}

async fn diagnose<S: EvolutionAccess>(State(st): State<S>) -> Response {
    let cfg = config_of(&st);
    let store = st.store();
    let signals = match signals::list(&store) {
        Ok(rows) => rows,
        Err(err) => return bad(StatusCode::BAD_REQUEST, &format!("{err:#}")),
    };
    // The HTTP route never searches the web. That egress belongs to request_evolution, after the gate.
    let drafted = command::off_the_runtime(move || {
        let open = signals.into_iter().filter(|s| s.kind == SignalKind::MissingCapability || s.kind == SignalKind::UserReported).filter(|s| !engine::drafted(&store, &cfg, s).unwrap_or(false)).take(8);
        open.filter_map(|signal| engine::draft_once(&store, &cfg, &signal).transpose()).collect::<anyhow::Result<Vec<_>>>()
    });
    match drafted.await.and_then(|done| done) {
        Ok(rows) => Json(json!({ "candidates": rows.into_iter().map(without_key).collect::<Vec<_>>() })).into_response(),
        Err(err) => bad(StatusCode::BAD_REQUEST, &format!("{err:#}")),
    }
}

async fn list_candidates<S: EvolutionAccess>(State(st): State<S>) -> Response {
    match engine::list(&st.store()) {
        Ok(rows) => Json(json!({ "candidates": rows.into_iter().map(for_review).collect::<Vec<_>>() })).into_response(),
        Err(err) => bad(StatusCode::BAD_REQUEST, &format!("{err:#}")),
    }
}

async fn get_candidate<S: EvolutionAccess>(State(st): State<S>, Path(id): Path<String>) -> Response {
    match engine::get(&st.store(), &id) {
        Ok(Some(candidate)) => Json(json!({ "candidate": for_review(candidate) })).into_response(),
        Ok(None) => bad(StatusCode::NOT_FOUND, "That evolution does not exist."),
        Err(err) => bad(StatusCode::BAD_REQUEST, &format!("{err:#}")),
    }
}

async fn accept<S: EvolutionAccess>(State(st): State<S>, Path(id): Path<String>, request: Request) -> Response {
    // Where the accept comes from is read off the connection. The body can only make it stricter.
    let peer_loopback = request.extensions().get::<axum::extract::ConnectInfo<std::net::SocketAddr>>().is_some_and(|info| apply::addr_is_loopback(info.0));
    let from_the_app = peer_loopback && !from_a_web_page(request.headers());
    let bytes = match axum::body::to_bytes(request.into_body(), 64 * 1024).await {
        Ok(bytes) => bytes,
        Err(err) => return bad(StatusCode::BAD_REQUEST, &err.to_string()),
    };
    let body: AcceptBody = match serde_json::from_slice(&bytes) {
        Ok(body) => body,
        Err(err) => return bad(StatusCode::BAD_REQUEST, &format!("invalid approval: {err}")),
    };
    if body.approval_id != id {
        return bad(StatusCode::FORBIDDEN, "The approval does not match this candidate.");
    }
    let cfg = config_of(&st);
    let paths = EvolutionPaths::from_config(&cfg);
    let accept = body.request(from_the_app);
    let now = crate::util::now_ts();
    let token = match crate::capability_gate::issue_evolution(&accept.diff_hash, &accept.approval_id, &accept.nonce, now + 900) {
        Ok(token) => token,
        Err(err) => return bad(StatusCode::FORBIDDEN, &err.to_string()),
    };
    let permit = match crate::capability_gate::take_evolution(&token, &accept.diff_hash) {
        Ok(permit) => permit,
        Err(err) => return bad(StatusCode::FORBIDDEN, &err.to_string()),
    };
    let store = st.store();
    let done = command::off_the_runtime(move || {
        let runner = super::worktree::runner_from_verify(&cfg.evolution.verify);
        let driver = apply::driver_from_config(&cfg.evolution.driver, &cfg.evolution.signing);
        apply::accept(&permit, &store, &paths, &accept, now, runner.as_ref(), driver.as_ref())
    });
    let done = match done.await {
        Ok(done) => done,
        Err(err) => return bad(StatusCode::INTERNAL_SERVER_ERROR, &format!("{err:#}")),
    };
    match done {
        Ok(candidate) => Json(json!({ "candidate": without_key(candidate) })).into_response(),
        Err(err) => bad(StatusCode::from_u16(err.status).unwrap_or(StatusCode::BAD_REQUEST), &err.message),
    }
}

async fn reject<S: EvolutionAccess>(State(st): State<S>, Path(id): Path<String>) -> Response {
    match engine::reject(&st.store(), &EvolutionPaths::from_config(&config_of(&st)), &id) {
        Ok(candidate) => Json(json!({ "candidate": without_key(candidate) })).into_response(),
        Err(err) => bad(StatusCode::BAD_REQUEST, &format!("{err:#}")),
    }
}

async fn history<S: EvolutionAccess>(State(st): State<S>) -> Response {
    let rows = match engine::list(&st.store()) {
        Ok(rows) => rows,
        Err(err) => return bad(StatusCode::BAD_REQUEST, &format!("{err:#}")),
    };
    let history: Vec<_> = rows.into_iter().filter(|c| matches!(c.status, CandidateStatus::Applied | CandidateStatus::RolledBack | CandidateStatus::Rejected | CandidateStatus::Failed)).map(without_key).collect();
    let events = persist::list_all_events(&st.store()).unwrap_or_default();
    Json(json!({ "history": history, "events": events })).into_response()
}

async fn events<S: EvolutionAccess>(State(st): State<S>, Path(id): Path<String>) -> Sse<impl futures_util::Stream<Item = Result<Event, Infallible>>> {
    let past = persist::list_events(&st.store(), &id).unwrap_or_default();
    let frames: Vec<Result<Event, Infallible>> = past
        .into_iter()
        .map(|event| {
            let data = serde_json::to_string(&event).unwrap_or_else(|_| "{}".into());
            Ok(Event::default().event(event.kind).data(data))
        })
        .collect();
    Sse::new(stream::iter(frames)).keep_alive(KeepAlive::new().interval(Duration::from_secs(15)))
}

fn config_of<S: EvolutionAccess>(st: &S) -> crate::config::Config {
    crate::config::Config { home: st.home(), evolution: st.evolution_config(), ..crate::config::Config::default() }
}

/// A browser names the page a request comes from. The Heron window sends neither header.
fn from_a_web_page(headers: &axum::http::HeaderMap) -> bool {
    headers.contains_key(axum::http::header::ORIGIN) || headers.contains_key("sec-fetch-site")
}

/// The one-time value of an accept goes out only with a change that can be accepted now.
fn for_review(candidate: EvolutionCandidate) -> EvolutionCandidate {
    let open = candidate.status == CandidateStatus::ReadyForReview && crate::util::now_ts() <= candidate.approval_expires_at;
    if open { candidate } else { without_key(candidate) }
}

fn without_key(candidate: EvolutionCandidate) -> EvolutionCandidate {
    EvolutionCandidate { approval_nonce: String::new(), ..candidate }
}

fn bad(status: StatusCode, message: &str) -> Response {
    (status, Json(json!({ "error": message }))).into_response()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_health_snapshot_reports_the_fence() {
        let store = Store::in_memory().unwrap();
        let body = health_body(&store);
        assert_eq!(body["ok"], json!(true));
        assert_eq!(body["core_api"], json!(true));
        assert_eq!(body["invariants_ok"], json!(true));
    }
}

use super::{auth, new_token, oauth::callback_page, ApiError, ServerState, S};
use crate::oauth::{cloud::{self, Cursor, Failure, Grant, Lookup, Reply}, Pending, Provider};
use axum::extract::{rejection::JsonRejection, ConnectInfo, Path, RawQuery, State};
use axum::http::{header, HeaderMap, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::Json;
use serde::Deserialize;
use serde_json::{json, Value};
use std::{collections::HashMap, net::SocketAddr, sync::{Arc, MutexGuard}, time::{Duration, Instant}};
use tokio::sync::{oneshot, watch};

#[derive(Deserialize)]
#[serde(tag = "action", rename_all = "snake_case", deny_unknown_fields)]
pub(super) enum Command {
    Begin { provider: String, client_id: String, #[serde(default)] client_secret: String, consent: bool },
    Status { session: String },
    Search { session: String, revision: u64, query: String },
    More { session: String, revision: u64, cursor: String },
    Open { session: String, revision: u64, item: String },
    Cancel { session: String, revision: u64 },
    Disconnect { session: String },
}

#[derive(Default)]
struct Results {
    files: HashMap<String, String>,
    next: Option<(String, Cursor)>,
}

enum Phase {
    Waiting { state: String, pending: Pending },
    Exchanging(oneshot::Sender<()>),
    Failed(Failure),
    Ready { grant: Arc<Grant>, results: Results },
}

pub(super) struct Session {
    id: String,
    phase: Phase,
    deadline: watch::Sender<Instant>,
    revision: u64,
    stop: Option<oneshot::Sender<()>>,
}

fn slot(st: &ServerState) -> MutexGuard<'_, Option<Session>> {
    let mut guard = st.cloud.lock().unwrap_or_else(|e| e.into_inner());
    if guard.as_ref().is_some_and(|s| *s.deadline.borrow() <= Instant::now()) {
        *guard = None;
    }
    guard
}

fn current<'a>(slot: &'a mut Option<Session>, id: &str) -> Result<&'a mut Session, Failure> {
    slot.as_mut().filter(|s| auth::constant_time_eq(&s.id, id)).ok_or(Failure::Expired)
}

fn start(st: &Arc<ServerState>, headers: &HeaderMap, provider: &str, client_id: &str, client_secret: &str, consent: bool) -> Result<Value, Failure> {
    if !consent {
        return Err(Failure::Consent);
    }
    let provider = Provider::parse(provider).map_err(|_| Failure::Registration)?;
    let port = headers.get(header::HOST).and_then(|s| s.to_str().ok())
        .and_then(|s| s.rsplit_once(':')).and_then(|(_, p)| p.parse::<u16>().ok())
        .filter(|port| *port > 0).ok_or(Failure::Registration)?;
    let (state, pending, url) = cloud::begin(&st.app.cfg(), provider, client_id, client_secret, port)?;
    let id = new_token();
    let (deadline, mut expiry) = watch::channel(Instant::now() + Duration::from_secs(600));
    *slot(st) = Some(Session {
        id: id.clone(), phase: Phase::Waiting { state, pending }, deadline, revision: 0, stop: None,
    });
    let weak = Arc::downgrade(st);
    tokio::spawn(async move {
        loop {
            let at = *expiry.borrow_and_update();
            tokio::select! {
                changed = expiry.changed() => if changed.is_err() { return },
                _ = tokio::time::sleep_until(at.into()) => {
                    let Some(st) = weak.upgrade() else { return };
                    drop(slot(&st));
                    if *expiry.borrow() <= Instant::now() { return }
                }
            }
        }
    });
    Ok(json!({"status":"authorize", "session":id, "url":url.as_str()}))
}

fn status(st: &ServerState, id: &str) -> Result<Value, Failure> {
    let mut active = slot(st);
    let session = current(&mut active, id)?;
    match &session.phase {
        Phase::Exchanging(stop) if stop.is_closed() => Err(Failure::Cancelled),
        Phase::Waiting { .. } | Phase::Exchanging(_) => Ok(json!({"status":"waiting"})),
        Phase::Failed(error) => Err(*error),
        Phase::Ready { grant, .. } => Ok(json!({
            "status":"ready", "label":grant.label, "expires_in":grant.expires.saturating_duration_since(Instant::now()).as_secs()
        })),
    }
}

enum Read {
    Search(String),
    More(String),
    Open(String),
}

async fn read(st: &ServerState, id: &str, revision: u64, op: Read) -> Result<Value, Failure> {
    let (grant, lookup, cancelled) = {
        let mut active = slot(st);
        let session = current(&mut active, id)?;
        if revision <= session.revision {
            return Err(Failure::Cancelled);
        }
        let Phase::Ready { grant, results } = &mut session.phase else { return Err(Failure::Consent) };
        let lookup = match op {
            Read::Search(query) => {
                *results = Results::default();
                Lookup::Search(query)
            }
            Read::More(cursor) => {
                let (_, next) = results.next.as_ref().filter(|(key, _)| key == &cursor).ok_or(Failure::RestartSearch)?;
                Lookup::More(next.clone())
            }
            Read::Open(item) => Lookup::Open(results.files.get(&item).cloned().ok_or(Failure::Unavailable)?),
        };
        let (stop, cancelled) = oneshot::channel();
        session.stop = Some(stop);
        session.revision = revision;
        (grant.clone(), lookup, cancelled)
    };
    let response = tokio::select! {
        biased;
        _ = cancelled => return Err(Failure::Cancelled),
        result = grant.lookup(&st.oauth_http, lookup) => result,
    };
    let mut active = slot(st);
    let session = current(&mut active, id)?;
    if session.revision != revision || session.stop.take().is_none() {
        return Err(Failure::Cancelled);
    }
    let Phase::Ready { results, .. } = &mut session.phase else { return Err(Failure::Expired) };
    match response {
        Err(reason @ (Failure::Expired | Failure::Permission)) => {
            *active = None;
            Err(reason)
        }
        Err(reason) => {
            if reason == Failure::RestartSearch {
                results.next = None;
            }
            Err(reason)
        }
        Ok(Reply::Original { url, key_removed }) => {
            let mut reply = json!({"status":"original","url":url.as_str()});
            if key_removed {
                reply["key_removed"] = json!(true);
            }
            Ok(reply)
        }
        Ok(Reply::Page { items, next, mut incomplete }) => {
            let mut files = Vec::new();
            for item in items {
                if results.files.values().any(|seen| seen == &item.id) {
                    continue;
                }
                if results.files.len() == 200 {
                    incomplete = true;
                    break;
                }
                let handle = new_token();
                files.push(json!({"id":handle, "name":item.name, "folder":item.folder, "modified":item.modified}));
                results.files.insert(handle, item.id);
            }
            if results.files.len() == 200 && next.is_some() {
                incomplete = true;
                results.next = None;
            } else {
                results.next = next.map(|cursor| (new_token(), cursor));
            }
            Ok(json!({"status":"page", "files":files, "cursor":results.next.as_ref().map(|(key, _)| key), "incomplete":incomplete}))
        }
    }
}

fn local(st: &ServerState, headers: &HeaderMap) -> bool {
    #[cfg(test)]
    let mac = matches!(&st.oauth_http, crate::oauth::ProviderHttp::Fake(_));
    #[cfg(not(test))]
    let mac = cfg!(target_os = "macos");
    mac && st.loopback_only && auth::request_is_local(headers)
}

pub(super) async fn handle(
    State(st): S,
    peer: Option<axum::Extension<ConnectInfo<SocketAddr>>>,
    headers: HeaderMap,
    command: Result<Json<Command>, JsonRejection>,
) -> Response {
    let peer = peer.map(|value| value.0);
    if !local(&st, &headers) || peer.is_some_and(|p| !auth::is_this_computer(p.0))
        || auth::owner_at_the_computer(&st, peer, &headers).is_err()
    {
        return ApiError::new(StatusCode::FORBIDDEN, "Use cloud file search in the Heron Mac app.").into_response();
    }
    let Ok(Json(command)) = command else {
        return ApiError::new(StatusCode::BAD_REQUEST, "Invalid cloud file request.").into_response();
    };
    let result = match command {
        Command::Begin { provider, client_id, client_secret, consent } => start(&st, &headers, &provider, &client_id, &client_secret, consent),
        Command::Status { session } => status(&st, &session),
        Command::Search { session, revision, query } => read(&st, &session, revision, Read::Search(query)).await,
        Command::More { session, revision, cursor } => read(&st, &session, revision, Read::More(cursor)).await,
        Command::Open { session, revision, item } => read(&st, &session, revision, Read::Open(item)).await,
        Command::Cancel { session, revision } => {
            if let Some(s) = current(&mut slot(&st), &session).ok().filter(|s| revision >= s.revision && matches!(s.phase, Phase::Ready { .. })) {
                s.revision = revision;
                s.stop = None;
            }
            Ok(json!({"status":"cancelled"}))
        }
        Command::Disconnect { session } => {
            let mut active = slot(&st);
            if current(&mut active, &session).is_ok() {
                *active = None;
            }
            Ok(json!({"status":"closed"}))
        }
    };
    let body = result.unwrap_or_else(|reason| json!({"status":"failed", "reason":reason}));
    ([(header::CACHE_CONTROL, "no-store")], Json(body)).into_response()
}

async fn exchange(st: &ServerState, provider: Provider, query: &str) -> Result<(), Failure> {
    let mut pairs = HashMap::new();
    for (key, value) in url::form_urlencoded::parse(query.as_bytes()) {
        if pairs.insert(key, value).is_some() {
            return Err(Failure::Expired);
        }
    }
    let state = pairs.get("state").ok_or(Failure::Expired)?;
    let (id, pending, mut cancelled) = {
        let mut active = slot(st);
        let session = active.as_mut().ok_or(Failure::Expired)?;
        if !matches!(&session.phase, Phase::Waiting { state: expected, pending }
            if pending.provider == provider && auth::constant_time_eq(expected, state)) {
            return Err(Failure::Expired);
        }
        let (stop, cancelled) = oneshot::channel();
        let Phase::Waiting { pending, .. } = std::mem::replace(&mut session.phase, Phase::Exchanging(stop))
            else { return Err(Failure::Expired) };
        (session.id.clone(), pending, cancelled)
    };
    let result = if pairs.contains_key("error") {
        Err(Failure::Permission)
    } else if let Some(code) = pairs.get("code") {
        tokio::select! {
            biased;
            _ = &mut cancelled => return Err(Failure::Cancelled),
            result = cloud::finish(&st.oauth_http, pending, code) => result,
        }
    } else {
        Err(Failure::Expired)
    };
    let mut active = slot(st);
    let session = current(&mut active, &id)?;
    match result {
        Ok(grant) => {
            session.deadline.send_replace(grant.expires);
            session.phase = Phase::Ready { grant: Arc::new(grant), results: Results::default() };
            Ok(())
        }
        Err(reason) => {
            session.phase = Phase::Failed(reason);
            Err(reason)
        }
    }
}

pub(super) async fn callback(State(st): S, Path(name): Path<String>, headers: HeaderMap, RawQuery(query): RawQuery) -> Response {
    let mut response = match (local(&st, &headers), Provider::parse(&name), query) {
        (true, Ok(provider), Some(query)) if exchange(&st, provider, &query).await.is_ok() =>
            callback_page(StatusCode::OK, "File search is ready", "Return to Heron and enter a search."),
        _ => callback_page(StatusCode::BAD_REQUEST, "File search did not connect", "Return to Heron to try again."),
    };
    response.headers_mut().insert(header::CACHE_CONTROL, header::HeaderValue::from_static("no-store"));
    response.headers_mut().insert("referrer-policy", header::HeaderValue::from_static("no-referrer"));
    response
}

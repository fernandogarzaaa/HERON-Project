use super::*;
use axum::{extract::DefaultBodyLimit, Extension};
use crate::config::KeyFrom;
use tokio::sync::{mpsc, watch};
use tokio::time::{timeout, Instant};

mod meter;
mod provider;
#[cfg(test)]
pub(super) mod tests;

const MODEL: &str = "gpt-live-1.2";
const LIMIT: u64 = 30;
const GRANT_LIFE: Duration = Duration::from_secs(60);
const BUSY: &str = "Finish the current live rehearsal first.";
const LIMIT_MESSAGE: &str = "Live rehearsal needs $0.03 available. Check spending limits and unresolved charges in Usage on this Mac.";

#[derive(Deserialize)]
#[serde(tag = "action", rename_all = "snake_case", deny_unknown_fields)]
enum Action {
    Offer {},
    Begin { ticket: String, consent: bool, model: String, seconds: u64, reserve_micros: i64 },
    Audio { ticket: String, seq: u32, pcm: String },
    Stop { ticket: String },
}

struct Grant {
    ticket: String,
    expires: Instant,
    fingerprint: String,
}

impl Grant {
    fn matches(&self, ticket: &str, fingerprint: &str) -> bool {
        Instant::now() < self.expires && auth::constant_time_eq(ticket, &self.ticket)
            && auth::constant_time_eq(fingerprint, &self.fingerprint)
    }
}

struct Batch {
    seq: u32,
    pcm: String,
    answer: oneshot::Sender<Value>,
}

#[derive(Clone)]
struct Connection {
    ticket: String,
    tx: mpsc::Sender<Batch>,
    stop: watch::Sender<bool>,
    status: watch::Receiver<Value>,
}

impl Connection {
    async fn wait(mut self, ending: bool) -> std::result::Result<Value, ApiError> {
        if ending {
            self.stop.send_replace(true);
        }
        let done = self.status.wait_for(|state| {
            state["status"] == "ended" || (!ending && state["status"] == "ready")
        });
        let reply = match timeout(Duration::from_secs(if ending { 6 } else { 12 }), done).await {
            Ok(Ok(status)) => Ok((*status).clone()),
            _ => {
                self.stop.send_replace(true);
                Err(ApiError::new(StatusCode::GATEWAY_TIMEOUT, "The voice link stopped. Check Usage before retrying."))
            }
        };
        reply
    }

    async fn exchange(self, seq: u32, pcm: String) -> std::result::Result<Value, ApiError> {
        let (answer, response) = oneshot::channel();
        if self.status.borrow()["status"] == "ready" && self.tx.try_send(Batch { seq, pcm, answer }).is_ok() {
            if let Ok(Ok(reply)) = timeout(Duration::from_millis(850), response).await {
                return Ok(reply);
            }
        }
        self.wait(true).await
    }
}

#[derive(Default)]
struct Room {
    grant: Option<Grant>,
    connection: Option<Connection>,
}

impl Room {
    fn offer(&mut self, fingerprint: String) -> std::result::Result<Value, ApiError> {
        if self.connection.as_ref().is_some_and(|c| c.status.borrow()["status"] != "ended" && c.status.has_changed().is_ok()) {
            return Err(bad(BUSY));
        }
        let ticket = new_token();
        self.grant = Some(Grant { ticket: ticket.clone(), expires: Instant::now() + GRANT_LIFE, fingerprint });
        Ok(json!({
            "status": "offered", "ticket": ticket, "model": MODEL, "seconds": LIMIT,
            "rate_micros": meter::RATE, "reserve_micros": meter::HOLD
        }))
    }

    fn claim(&mut self, ticket: &str, fingerprint: &str) -> std::result::Result<(), ApiError> {
        if self.grant.as_ref().is_some_and(|g| g.matches(ticket, fingerprint)) {
            self.grant = None;
            Ok(())
        } else {
            Err(expired())
        }
    }

    fn active(&self, ticket: &str) -> std::result::Result<Connection, ApiError> {
        self.connection.as_ref().filter(|c| auth::constant_time_eq(&c.ticket, ticket)).cloned().ok_or_else(expired)
    }
}

fn expired() -> ApiError {
    bad("This rehearsal expired or the account changed. Reopen the live rehearsal to try again.")
}

/// Whether the settings name OpenAI's own API over plain HTTP.
pub(super) fn direct(cfg: &Config) -> bool {
    matches!(cfg.llm.provider.trim(), "" | "http")
        && cfg.llm.base_url.trim().trim_end_matches('/') == "https://api.openai.com/v1"
}

fn enabled(st: &ServerState) -> bool {
    !crate::test_isolation::isolation_enabled()
        && st.loopback_only && st.app.has_native_app() && !st.app.paused()
        && !crate::risk_notice::blocks(&st.app.store)
}

fn authorize(st: &ServerState) -> std::result::Result<(Arc<Config>, String, String), ApiError> {
    let cfg = st.app.cfg();
    if !enabled(st) || !direct(&cfg) {
        return Err(bad("Use a direct OpenAI API account on an unpaused Mac. Live rehearsal is optional."));
    }
    if !meter::preflight(&st.app.store, &meter::billing_bot(&cfg)) {
        return Err(bad(LIMIT_MESSAGE));
    }
    let key = cfg.api_key_from().and_then(|(key, source)| {
        let bound = match source {
            KeyFrom::Saved => cfg.llm.key_saved_for == "https://api.openai.com",
            KeyFrom::Account => !cfg.llm.account.is_empty(),
            KeyFrom::Environment(name) => name == "OPENAI_API_KEY",
        };
        bound.then_some(key)
    }).ok_or_else(|| bad("This rehearsal needs an OpenAI API key for this account."))?;
    let fingerprint = crate::util::sha256_hex(format!("{}\0{}", cfg.llm.account, key).as_bytes());
    Ok((cfg, key, fingerprint))
}

type Desk = Arc<Mutex<Room>>;

async fn command(st: Arc<ServerState>, desk: Desk, action: Action) -> std::result::Result<Value, ApiError> {
    let room = || desk.lock().unwrap_or_else(|e| e.into_inner());
    match action {
        Action::Offer {} => {
            let (_, _, fingerprint) = authorize(&st)?;
            room().offer(fingerprint)
        }
        Action::Begin { ticket, consent, model, seconds, reserve_micros } => {
            if !consent || model != MODEL || seconds != LIMIT || reserve_micros != meter::HOLD {
                return Err(bad("Review this rehearsal’s provider, cost and time limit first."));
            }
            let (cfg, key, fingerprint) = authorize(&st)?;
            let link = {
                let mut room = room();
                room.claim(&ticket, &fingerprint)?;
                let (link, relay) = provider::Relay::pair(ticket);
                room.connection = Some(link.clone());
                tokio::spawn(relay.connect(st, cfg, key));
                link
            };
            link.wait(false).await
        }
        Action::Audio { ticket, seq, pcm } => {
            let link = room().active(&ticket)?;
            link.exchange(seq, pcm).await
        }
        Action::Stop { ticket } => {
            let link = {
                let mut room = room();
                if room.grant.as_ref().is_some_and(|g| auth::constant_time_eq(&ticket, &g.ticket)) {
                    room.grant = None;
                    return Ok(json!({"status":"ended","micros":0}));
                }
                room.active(&ticket)?
            };
            link.wait(true).await
        }
    }
}

async fn control(
    State(st): S,
    Extension(desk): Extension<Desk>,
    peer: Option<Extension<ConnectInfo<std::net::SocketAddr>>>,
    headers: HeaderMap,
    Json(action): Json<Action>,
) -> std::result::Result<impl IntoResponse, ApiError> {
    let peer = peer.map(|value| value.0);
    auth::owner_at_the_computer(&st, peer, &headers)?;
    if !st.loopback_only || !peer.is_some_and(|ConnectInfo(address)| address.ip().is_loopback()) {
        return Err(ApiError::new(StatusCode::FORBIDDEN, "Use this Mac for live rehearsal."));
    }
    let reply = command(st, desk, action).await?;
    Ok(([(header::CACHE_CONTROL, "no-store")], Json(reply)))
}

pub(super) fn routes() -> Router<Arc<ServerState>> {
    Router::new()
        .route("/practice/live/audio", post(control))
        .layer(DefaultBodyLimit::max(40_000))
        .layer(Extension(Desk::default()))
}

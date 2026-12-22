//! The core's side of the Mac app's driver (heron-computer-use.md §1, §2.1, §3).
//!
//! The core never reads the screen or posts input. It publishes a `computer_request` on the
//! event bus and waits for the app's answer on `POST /api/computer/result`. The app's own
//! `PermitBook` is the authority; the core keeps a copy of the live permit so the gate in
//! `computer.rs` and the tool lock can work without a round trip.
//!
//! One bridge per Heron home. The server attaches it when it starts, so a core with no server
//! (the REPL, a headless run) has no bridge and the computer tools say they aren't available.

use crate::events::EventBus;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};
use tokio::sync::oneshot;

/// How long the core waits for the owner to answer the permit sheet.
pub const SHEET_WAIT: Duration = Duration::from_secs(10 * 60);
/// How long the app's driver stream may be gone before live permits end.
pub const DRIVER_GRACE: Duration = Duration::from_secs(5);
/// Permit limits (Draft parameters).
pub const DEFAULT_STEPS: u32 = 60;
pub const DEFAULT_MINUTES: u32 = 20;
pub const MAX_STEPS: u32 = 200;
pub const MAX_MINUTES: u32 = 60;

/// The tools a session may call while its permit is live (the tool lock, G6).
pub const PERMIT_TOOLS: &[&str] = &["computer_observe", "computer_act", "computer_open_app", "computer_stop"];

/// The error codes of the wire contract. An unknown code from the app decodes as `ActionFailed`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ErrorCode {
    NoPermit,
    AppNotInPermit,
    AppDenied,
    TypingNotAllowed,
    SecureField,
    SecureInputOn,
    CardNumber,
    StaleElement,
    TargetMoved,
    KeyNotAllowed,
    Declined,
    OwnerStopped,
    Limit,
    SheetCancelled,
    Busy,
    AppDisconnected,
    WindowOutsideDisplay,
    #[serde(other)]
    ActionFailed,
}

impl ErrorCode {
    /// The sentence the model sees.
    pub fn sentence(self) -> &'static str {
        match self {
            Self::NoPermit => "There is no live driving permit. Ask for one with computer_start.",
            Self::AppNotInPermit => "That app isn't in the permit.",
            Self::AppDenied => "Heron never operates that app.",
            Self::TypingNotAllowed => "This permit doesn't allow typing.",
            Self::SecureField => "That is a password or payment field. Heron never types there.",
            Self::SecureInputOn => "The Mac is in secure input mode, so Heron won't type.",
            Self::CardNumber => "That text looks like a card number. Heron won't type it.",
            Self::StaleElement => "The window changed. Observe again.",
            Self::TargetMoved => "Something else is at that spot now. Observe again.",
            Self::KeyNotAllowed => "That key or shortcut isn't allowed.",
            Self::Declined => "The owner skipped this step.",
            Self::OwnerStopped => "The owner stopped driving.",
            Self::Limit => "The permit's step or time limit is reached.",
            Self::SheetCancelled => "The owner didn't start driving.",
            Self::Busy => "Another driving run is in progress.",
            Self::AppDisconnected => "The Heron app isn't connected, so driving stopped.",
            Self::WindowOutsideDisplay => "That window isn't on Heron's display. Observe again.",
            Self::ActionFailed => "The action didn't work.",
        }
    }

    /// Codes that end the permit when the app answers with them.
    pub fn ends_permit(self) -> bool {
        matches!(self, Self::OwnerStopped | Self::Limit | Self::AppDisconnected)
    }

    pub fn label(self) -> String {
        serde_json::to_value(self).ok().and_then(|v| v.as_str().map(str::to_string)).unwrap_or_else(|| "action_failed".into())
    }
}

/// The live permit, as the app approved it.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Permit {
    pub id: String,
    pub goal: String,
    pub apps: Vec<String>,
    pub allow_typing: bool,
    pub max_steps: u32,
    /// Unix seconds.
    pub expires_at: u64,
}

impl Permit {
    pub fn is_live(&self, now: u64) -> bool {
        now < self.expires_at
    }
}

/// One element of an observation.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Element {
    pub n: i64,
    pub role: String,
    #[serde(default)]
    pub label: String,
    #[serde(default)]
    pub value: String,
    #[serde(default)]
    pub subrole: String,
    /// `plain`, `text_input`, `secure_field`, `irreversible` or `pay`, as the driver classed it.
    #[serde(default)]
    pub class: String,
    #[serde(default)]
    pub frame: Vec<f64>,
}

/// What the driver read from the front window of a permitted app.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Observation {
    pub app: String,
    #[serde(default)]
    pub bundle_id: String,
    #[serde(default)]
    pub window: String,
    #[serde(default)]
    pub window_count: i64,
    #[serde(default)]
    pub elements: Vec<Element>,
}

/// The app's answer to one request.
#[derive(Debug, Clone, Default, PartialEq, Deserialize)]
pub struct ActResult {
    pub id: String,
    pub ok: bool,
    #[serde(default)]
    pub permit: Option<Permit>,
    #[serde(default)]
    pub observation: Option<Observation>,
    #[serde(default)]
    pub error: Option<ErrorCode>,
}

/// What a waiting tool gets back.
#[derive(Debug, Clone, PartialEq)]
pub enum Answer {
    Done { permit: Option<Permit>, observation: Option<Observation> },
    Refused(ErrorCode),
}

/// How long a request may wait.
#[derive(Debug, Clone, Copy)]
pub enum Wait {
    /// The permit sheet (no permit yet).
    Sheet(Duration),
    /// An action: until the permit's `expires_at`.
    UntilPermitEnds,
}

struct Pending {
    session: String,
    request: Value,
    tx: oneshot::Sender<Answer>,
}

#[derive(Default)]
struct Driver {
    id: String,
    /// Open event subscriptions that carry this driver id.
    streams: usize,
    /// Set when the last of them dropped.
    gone_since: Option<Instant>,
    /// `/ready` was posted while a stream was open.
    ready: bool,
}

#[derive(Default)]
struct Inner {
    driver: Option<Driver>,
    /// Sessions whose current turn may use the computer tools, with that turn's run id.
    offers: HashMap<String, String>,
    permits: HashMap<String, Permit>,
    observations: HashMap<String, Observation>,
    pending: HashMap<String, Pending>,
    sheet_open: HashSet<String>,
    /// Runs in which the owner declined a sheet: no second sheet in the same turn.
    declined: HashSet<String>,
    /// Reasons the last permit of each session ended, for answers that arrive after.
    ended: HashMap<String, String>,
}

/// The bridge. Shared through [`attach`] and [`for_home`].
pub struct ComputerBridge {
    events: EventBus,
    grace: Duration,
    inner: Mutex<Inner>,
    /// One request in flight per session, so a `stop` can't race an `observe`.
    turns: Mutex<HashMap<String, Arc<tokio::sync::Mutex<()>>>>,
}

pub(crate) fn now_secs() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0)
}

fn registry() -> &'static Mutex<HashMap<PathBuf, Arc<ComputerBridge>>> {
    static R: OnceLock<Mutex<HashMap<PathBuf, Arc<ComputerBridge>>>> = OnceLock::new();
    R.get_or_init(Default::default)
}

/// The bridge for this home, made once and shared by the server and the tools.
pub fn attach(home: &Path, events: EventBus) -> Arc<ComputerBridge> {
    let mut r = registry().lock().unwrap_or_else(|e| e.into_inner());
    r.entry(home.to_path_buf()).or_insert_with(|| Arc::new(ComputerBridge::new(events, DRIVER_GRACE))).clone()
}

/// The bridge for this home, if a server attached one.
pub fn for_home(home: &Path) -> Option<Arc<ComputerBridge>> {
    registry().lock().unwrap_or_else(|e| e.into_inner()).get(home).cloned()
}

/// The tool lock: while a session's permit is live, only the permit tools run. Returns the
/// refusal to give the model, or `None` when the call may go on.
pub fn lock_refusal(home: &Path, session: &str, tool: &str) -> Option<String> {
    let bridge = for_home(home)?;
    (bridge.permit(session).is_some() && !PERMIT_TOOLS.contains(&tool)).then(|| format!("Error: '{tool}' is not available while driving. Use the computer tools, or call computer_stop first."))
}

/// Clamp the model's limits to the caps.
pub fn clamp_limits(steps: Option<i64>, minutes: Option<i64>, default_steps: u32, default_minutes: u32) -> (u32, u32) {
    let steps = steps.map(|s| s.clamp(1, MAX_STEPS as i64) as u32).unwrap_or(default_steps.clamp(1, MAX_STEPS));
    let minutes = minutes.map(|m| m.clamp(1, MAX_MINUTES as i64) as u32).unwrap_or(default_minutes.clamp(1, MAX_MINUTES));
    (steps, minutes)
}

/// Held for the length of one turn that may drive. Dropping it (the turn ended, failed or was
/// aborted) withdraws the offer and ends the session's permit: the drop guard of §3.
pub struct OfferGuard {
    bridge: Arc<ComputerBridge>,
    session: String,
    run: String,
    finished: bool,
}

impl OfferGuard {
    /// The turn returned normally; the permit ends as `turn_ended` rather than `cancelled`.
    pub fn finish(mut self) {
        self.finished = true;
    }
}

impl Drop for OfferGuard {
    fn drop(&mut self) {
        let reason = if self.finished { "turn_ended" } else { "cancelled" };
        self.bridge.withdraw(&self.session, &self.run, reason);
    }
}

/// Held while one event subscription carries a driver id.
pub struct StreamGuard {
    bridge: Arc<ComputerBridge>,
    id: String,
}

impl Drop for StreamGuard {
    fn drop(&mut self) {
        self.bridge.stream_closed(&self.id);
    }
}

impl ComputerBridge {
    pub fn new(events: EventBus, grace: Duration) -> Self {
        ComputerBridge { events, grace, inner: Mutex::new(Inner::default()), turns: Default::default() }
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, Inner> {
        self.inner.lock().unwrap_or_else(|e| e.into_inner())
    }

    #[cfg(test)]
    pub fn events_for_test(&self) -> &EventBus {
        &self.events
    }

    // ---- the driver ----

    /// An event subscription with `?driver=<id>` opened. A new id replaces the old driver, and a
    /// relaunched app holds none of the old one's permits, so they end.
    pub fn stream_opened(self: &Arc<Self>, id: &str) -> StreamGuard {
        let replaced = {
            let mut inner = self.lock();
            match inner.driver.as_mut() {
                Some(d) if d.id == id => {
                    d.streams += 1;
                    d.gone_since = None;
                    false
                }
                old => {
                    let replaced = old.is_some();
                    inner.driver = Some(Driver { id: id.to_string(), streams: 1, gone_since: None, ready: false });
                    replaced
                }
            }
        };
        if replaced {
            let sessions: Vec<String> = self.lock().permits.keys().cloned().collect();
            for s in sessions {
                self.end_permit(&s, "app_disconnected");
            }
        }
        StreamGuard { bridge: self.clone(), id: id.to_string() }
    }

    fn stream_closed(self: &Arc<Self>, id: &str) {
        let gone = {
            let mut inner = self.lock();
            match inner.driver.as_mut() {
                Some(d) if d.id == id => {
                    d.streams = d.streams.saturating_sub(1);
                    if d.streams == 0 {
                        d.gone_since = Some(Instant::now());
                        true
                    } else {
                        false
                    }
                }
                _ => false,
            }
        };
        if gone {
            let me = self.clone();
            let id = id.to_string();
            let grace = self.grace;
            if let Ok(handle) = tokio::runtime::Handle::try_current() {
                handle.spawn(async move {
                    tokio::time::sleep(grace).await;
                    me.check_driver_gone(&id);
                });
            } else {
                self.check_driver_gone(&id);
            }
        }
    }

    /// After the grace: if the driver hasn't come back, every live permit ends.
    pub fn check_driver_gone(&self, id: &str) {
        let gone = {
            let inner = self.lock();
            inner.driver.as_ref().is_some_and(|d| d.id == id && d.streams == 0 && d.gone_since.is_some_and(|t| t.elapsed() >= self.grace))
        };
        if gone {
            let sessions: Vec<String> = self.lock().permits.keys().cloned().collect();
            for s in sessions {
                self.end_permit(&s, "app_disconnected");
            }
            let mut inner = self.lock();
            if let Some(d) = inner.driver.as_mut() {
                d.ready = false;
            }
            let pending: Vec<String> = inner.pending.keys().cloned().collect();
            for p in pending {
                if let Some(p) = inner.pending.remove(&p) {
                    let _ = p.tx.send(Answer::Refused(ErrorCode::AppDisconnected));
                }
            }
        }
    }

    /// `POST /api/computer/ready`. Accepted only while a stream with that id is open.
    pub fn ready(&self, id: &str) -> bool {
        let mut inner = self.lock();
        match inner.driver.as_mut() {
            Some(d) if d.id == id && d.streams > 0 => {
                d.ready = true;
                true
            }
            _ => false,
        }
    }

    /// The app is connected: a driver stream is open (or within its grace) and it said ready.
    pub fn driver_ready(&self) -> bool {
        self.lock().driver.as_ref().is_some_and(|d| d.ready && (d.streams > 0 || d.gone_since.is_some_and(|t| t.elapsed() < self.grace)))
    }

    // ---- turns ----

    /// Offer the computer tools to this session's turn, if the app is connected. An earlier turn's
    /// offer still standing (its guard drops after the session is freed) is withdrawn first, so its
    /// permit, observation and sheet never carry into this turn.
    pub fn offer(self: &Arc<Self>, session: &str, run: &str) -> Option<OfferGuard> {
        if !self.driver_ready() {
            return None;
        }
        if let Some(old) = self.offered(session).filter(|old| old != run) {
            self.withdraw(session, &old, "turn_ended");
        }
        self.lock().offers.insert(session.to_string(), run.to_string());
        Some(OfferGuard { bridge: self.clone(), session: session.to_string(), run: run.to_string(), finished: false })
    }

    fn withdraw(&self, session: &str, run: &str, reason: &str) {
        {
            let mut inner = self.lock();
            inner.declined.remove(run);
            if !inner.offers.get(session).is_some_and(|r| r == run) {
                return;
            }
        }
        // Ended while the offer still names the run, so `permit_ended` carries the run id.
        self.end_permit(session, reason);
        let mut inner = self.lock();
        inner.offers.remove(session);
        inner.observations.remove(session);
        inner.sheet_open.remove(session);
        // A sheet still open for this turn can't be answered any more.
        let ids: Vec<String> = inner.pending.iter().filter(|(_, p)| p.session == session).map(|(id, _)| id.clone()).collect();
        for id in ids {
            if let Some(p) = inner.pending.remove(&id) {
                let _ = p.tx.send(Answer::Refused(ErrorCode::OwnerStopped));
            }
        }
    }

    /// The run id of this session's turn, when that turn was offered the tools.
    pub fn offered(&self, session: &str) -> Option<String> {
        self.lock().offers.get(session).cloned()
    }

    // ---- permits ----

    /// The session's live permit in the core's copy. An expired one is ended here.
    pub fn permit(&self, session: &str) -> Option<Permit> {
        let permit = self.lock().permits.get(session).cloned()?;
        if permit.is_live(now_secs()) {
            Some(permit)
        } else {
            self.end_permit(session, "limit");
            None
        }
    }

    /// Any live permit at all (one per desktop).
    pub fn any_permit(&self) -> bool {
        let now = now_secs();
        self.lock().permits.values().any(|p| p.is_live(now))
    }

    pub fn set_permit(&self, session: &str, permit: Permit) {
        let mut inner = self.lock();
        inner.ended.remove(session);
        inner.observations.remove(session);
        inner.permits.insert(session.to_string(), permit);
    }

    /// End a session's permit and tell every client. A request waiting on it is answered.
    pub fn end_permit(&self, session: &str, reason: &str) -> bool {
        let (permit, run, waiting) = {
            let mut inner = self.lock();
            let Some(permit) = inner.permits.remove(session) else { return false };
            inner.observations.remove(session);
            inner.ended.insert(session.to_string(), reason.to_string());
            let run = inner.offers.get(session).cloned().unwrap_or_default();
            let ids: Vec<String> = inner.pending.iter().filter(|(_, p)| p.session == session).map(|(id, _)| id.clone()).collect();
            let waiting: Vec<Pending> = ids.into_iter().filter_map(|id| inner.pending.remove(&id)).collect();
            (permit, run, waiting)
        };
        let code = match reason {
            "app_disconnected" => ErrorCode::AppDisconnected,
            "limit" => ErrorCode::Limit,
            _ => ErrorCode::OwnerStopped,
        };
        for p in waiting {
            let _ = p.tx.send(Answer::Refused(code));
        }
        self.events.publish(session, &run, json!({"type": "permit_ended", "permit": permit.id, "reason": reason}));
        true
    }

    /// `POST /api/computer/end`: end whichever session holds this permit id.
    pub fn end_by_id(&self, permit_id: &str, reason: &str) -> bool {
        let session = self.lock().permits.iter().find(|(_, p)| p.id == permit_id).map(|(s, _)| s.clone());
        session.is_some_and(|s| self.end_permit(&s, reason))
    }

    pub fn observation(&self, session: &str) -> Option<Observation> {
        self.lock().observations.get(session).cloned()
    }

    pub fn set_observation(&self, session: &str, observation: Observation) {
        self.lock().observations.insert(session.to_string(), observation);
    }

    // ---- the sheet ----

    /// Whether this turn may raise a permit sheet: none open, none declined this turn, no
    /// permit live anywhere.
    pub fn start_allowed(&self, session: &str, run: &str) -> Result<(), ErrorCode> {
        if self.any_permit() {
            return Err(ErrorCode::Busy);
        }
        let inner = self.lock();
        if inner.declined.contains(run) {
            return Err(ErrorCode::SheetCancelled);
        }
        if inner.sheet_open.contains(session) {
            return Err(ErrorCode::Busy);
        }
        Ok(())
    }

    pub fn sheet_opened(&self, session: &str) {
        self.lock().sheet_open.insert(session.to_string());
    }

    pub fn sheet_closed(&self, session: &str, run: &str, declined: bool) {
        let mut inner = self.lock();
        inner.sheet_open.remove(session);
        if declined {
            inner.declined.insert(run.to_string());
        }
    }

    // ---- requests ----

    /// Publish a `computer_request` and wait for the app's answer, the permit's end, or the wait's
    /// limit. Requests from one session never overlap.
    pub async fn request(&self, session: &str, run: &str, permit: Option<&str>, action: Value, wait: Wait) -> Answer {
        let turn = {
            let mut turns = self.turns.lock().unwrap_or_else(|e| e.into_inner());
            turns.entry(session.to_string()).or_default().clone()
        };
        let _one = turn.lock().await;
        if !self.driver_ready() {
            return Answer::Refused(ErrorCode::AppDisconnected);
        }
        let id = uuid::Uuid::new_v4().simple().to_string();
        let request = json!({"type": "computer_request", "id": id, "permit": permit, "action": action});
        let (tx, rx) = oneshot::channel();
        self.lock().pending.insert(id.clone(), Pending { session: session.to_string(), request: request.clone(), tx });
        self.events.publish(session, run, request);
        let limit = match wait {
            Wait::Sheet(d) => d,
            Wait::UntilPermitEnds => {
                let expires = self.lock().permits.get(session).map(|p| p.expires_at).unwrap_or(0);
                Duration::from_secs(expires.saturating_sub(now_secs()))
            }
        };
        match tokio::time::timeout(limit, rx).await {
            Ok(Ok(answer)) => answer,
            Ok(Err(_)) => Answer::Refused(ErrorCode::AppDisconnected),
            Err(_) => {
                self.lock().pending.remove(&id);
                match wait {
                    Wait::Sheet(_) => Answer::Refused(ErrorCode::SheetCancelled),
                    Wait::UntilPermitEnds => {
                        self.end_permit(session, "limit");
                        Answer::Refused(ErrorCode::Limit)
                    }
                }
            }
        }
    }

    /// `POST /api/computer/result`. False for an id nobody is waiting on.
    pub fn complete(&self, result: ActResult) -> bool {
        let Some(p) = self.lock().pending.remove(&result.id) else { return false };
        let answer = if result.ok {
            Answer::Done { permit: result.permit, observation: result.observation }
        } else {
            Answer::Refused(result.error.unwrap_or(ErrorCode::ActionFailed))
        };
        let _ = p.tx.send(answer);
        true
    }

    /// `GET /api/computer/pending`: the requests still open, for an app that reconnected.
    pub fn pending_requests(&self) -> Vec<Value> {
        self.lock().pending.values().map(|p| p.request.clone()).collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn bridge() -> Arc<ComputerBridge> {
        Arc::new(ComputerBridge::new(EventBus::new(), Duration::from_millis(40)))
    }

    fn permit(id: &str, secs: u64) -> Permit {
        Permit { id: id.into(), goal: "g".into(), apps: vec!["com.apple.Notes".into()], allow_typing: true, max_steps: 60, expires_at: now_secs() + secs }
    }

    fn connected(b: &Arc<ComputerBridge>) -> StreamGuard {
        let g = b.stream_opened("d1");
        assert!(b.ready("d1"));
        g
    }

    #[test]
    fn unknown_error_code_decodes_as_action_failed() {
        let r: ActResult = serde_json::from_value(json!({"id": "x", "ok": false, "error": "something_new"})).unwrap();
        assert_eq!(r.error, Some(ErrorCode::ActionFailed));
        let r: ActResult = serde_json::from_value(json!({"id": "x", "ok": false, "error": "secure_field"})).unwrap();
        assert_eq!(r.error, Some(ErrorCode::SecureField));
        assert_eq!(ErrorCode::WindowOutsideDisplay.label(), "window_outside_display");
    }

    #[test]
    fn permit_expires_by_time() {
        let p = permit("p", 10);
        assert!(p.is_live(now_secs()));
        assert!(!p.is_live(p.expires_at));
        let b = bridge();
        b.set_permit("s", Permit { expires_at: now_secs().saturating_sub(1), ..permit("p", 0) });
        assert_eq!(b.permit("s"), None, "an expired permit is not live");
    }

    #[test]
    fn ready_needs_an_open_driver_stream() {
        let b = bridge();
        assert!(!b.ready("d1"), "no stream yet");
        let g = b.stream_opened("d1");
        assert!(!b.driver_ready(), "a stream alone isn't ready");
        assert!(b.ready("d1"));
        assert!(b.driver_ready());
        assert!(!b.ready("other"));
        drop(g);
    }

    #[test]
    fn tools_not_offered_when_app_not_ready() {
        let b = bridge();
        assert!(b.offer("s", "r").is_none());
        let _g = connected(&b);
        let guard = b.offer("s", "r").expect("offered once the app is ready");
        assert_eq!(b.offered("s").as_deref(), Some("r"));
        guard.finish();
        assert_eq!(b.offered("s"), None);
    }

    #[test]
    fn cancelled_turn_ends_permit_through_guard() {
        let b = bridge();
        let _g = connected(&b);
        let mut sub = b.events.subscribe(None);
        let guard = b.offer("s", "r").unwrap();
        b.set_permit("s", permit("p1", 60));
        drop(guard); // aborted: never finished
        assert_eq!(b.permit("s"), None);
        let rt = tokio::runtime::Builder::new_current_thread().enable_all().build().unwrap();
        let item = rt.block_on(sub.next()).unwrap();
        let v = item.json();
        assert_eq!(v["type"], "permit_ended");
        assert_eq!(v["reason"], "cancelled");
    }

    #[test]
    fn finished_turn_ends_permit_as_turn_ended() {
        let b = bridge();
        let _g = connected(&b);
        let mut sub = b.events.subscribe(None);
        let guard = b.offer("s", "r").unwrap();
        b.set_permit("s", permit("p1", 60));
        guard.finish();
        let rt = tokio::runtime::Builder::new_current_thread().enable_all().build().unwrap();
        assert_eq!(rt.block_on(sub.next()).unwrap().json()["reason"], "turn_ended");
    }

    #[test]
    fn a_new_turn_ends_the_previous_turns_permit() {
        let b = bridge();
        let _g = connected(&b);
        let mut sub = b.events.subscribe(None);
        let first = b.offer("s", "r1").unwrap();
        b.set_permit("s", permit("p1", 60));
        b.set_observation("s", Observation { app: "Notes".into(), bundle_id: "com.apple.Notes".into(), window: "w".into(), window_count: 1, elements: vec![] });
        let second = b.offer("s", "r2").unwrap();
        assert_eq!(b.permit("s"), None, "a permit never carries into the next turn");
        assert_eq!(b.observation("s"), None, "nor does the last turn's observation");
        let rt = tokio::runtime::Builder::new_current_thread().enable_all().build().unwrap();
        let ended = rt.block_on(sub.next()).unwrap().json();
        assert_eq!(ended["type"], "permit_ended");
        assert_eq!(ended["run_id"], "r1", "the event names the turn that held the permit");
        b.set_permit("s", permit("p2", 60));
        drop(first);
        assert_eq!(b.offered("s").as_deref(), Some("r2"), "the old turn's guard leaves the new offer alone");
        assert!(b.permit("s").is_some(), "and the new turn's permit");
        second.finish();
        assert_eq!(b.permit("s"), None);
    }

    #[test]
    fn withdraw_clears_a_replaced_offers_turn() {
        let b = bridge();
        let _g = connected(&b);
        let first = b.offer("s", "r1").unwrap();
        b.sheet_opened("s");
        b.sheet_closed("s", "r1", true);
        let _second = b.offer("s", "r2").unwrap();
        drop(first);
        assert_eq!(b.offered("s").as_deref(), Some("r2"), "the replaced turn is no longer offered the tools");
        assert_eq!(b.start_allowed("s", "r1"), Ok(()), "a decline in the replaced turn leaves nothing behind");
    }

    #[test]
    fn a_relaunched_app_drops_the_old_permit() {
        let b = bridge();
        let _g = connected(&b);
        let mut sub = b.events.subscribe(None);
        b.set_permit("s", permit("p1", 60));
        let _g2 = b.stream_opened("d2");
        assert_eq!(b.permit("s"), None, "a new driver id is a new app, with no permits");
        let rt = tokio::runtime::Builder::new_current_thread().enable_all().build().unwrap();
        assert_eq!(rt.block_on(sub.next()).unwrap().json()["reason"], "app_disconnected");
    }

    #[test]
    fn only_one_sheet_at_a_time_and_one_permit_per_desktop() {
        let b = bridge();
        assert_eq!(b.start_allowed("s", "r"), Ok(()));
        b.sheet_opened("s");
        assert_eq!(b.start_allowed("s", "r"), Err(ErrorCode::Busy));
        b.sheet_closed("s", "r", false);
        b.set_permit("other", permit("p", 60));
        assert_eq!(b.start_allowed("s", "r"), Err(ErrorCode::Busy), "another session's permit holds the desktop");
    }

    #[test]
    fn declined_sheet_blocks_start_for_the_turn() {
        let b = bridge();
        b.sheet_opened("s");
        b.sheet_closed("s", "r1", true);
        assert_eq!(b.start_allowed("s", "r1"), Err(ErrorCode::SheetCancelled));
        assert_eq!(b.start_allowed("s", "r2"), Ok(()), "a new turn may ask again");
    }

    #[test]
    fn tool_lock_refuses_other_tools_during_a_permit() {
        let home = tempfile::tempdir().unwrap();
        let b = attach(home.path(), EventBus::new());
        assert_eq!(lock_refusal(home.path(), "s", "shell"), None, "no permit, no lock");
        b.set_permit("s", permit("p", 60));
        for tool in ["shell", "write_file", "delegate", "computer_start", "web_fetch"] {
            assert!(lock_refusal(home.path(), "s", tool).is_some(), "{tool} must be locked");
        }
        for tool in PERMIT_TOOLS {
            assert_eq!(lock_refusal(home.path(), "s", tool), None, "{tool} stays available");
        }
        assert_eq!(lock_refusal(home.path(), "other", "shell"), None, "the lock is per session");
    }

    #[test]
    fn limits_are_clamped() {
        assert_eq!(clamp_limits(None, None, DEFAULT_STEPS, DEFAULT_MINUTES), (60, 20));
        assert_eq!(clamp_limits(Some(5000), Some(999), 60, 20), (200, 60));
        assert_eq!(clamp_limits(Some(0), Some(-3), 60, 20), (1, 1));
        assert_eq!(clamp_limits(None, None, 900, 900), (200, 60));
    }

    #[tokio::test]
    async fn request_is_answered_by_complete_and_listed_while_pending() {
        let b = bridge();
        let _g = connected(&b);
        let mut sub = b.events.subscribe(None);
        let b2 = b.clone();
        let waiter = tokio::spawn(async move { b2.request("s", "r", None, json!({"kind": "observe", "app": null}), Wait::Sheet(Duration::from_secs(5))).await });
        let published = sub.next().await.unwrap().json();
        assert_eq!(published["type"], "computer_request");
        let id = published["id"].as_str().unwrap().to_string();
        assert_eq!(b.pending_requests().len(), 1, "pending lists open requests");
        assert!(!b.complete(ActResult { id: "nope".into(), ..Default::default() }), "an unknown id is ignored");
        let obs = Observation { app: "Notes".into(), bundle_id: "com.apple.Notes".into(), window: "w".into(), window_count: 1, elements: vec![] };
        assert!(b.complete(ActResult { id, ok: true, permit: None, observation: Some(obs.clone()), error: None }));
        assert_eq!(waiter.await.unwrap(), Answer::Done { permit: None, observation: Some(obs) });
        assert!(b.pending_requests().is_empty());
    }

    #[tokio::test]
    async fn request_waits_until_answer_stream_close_or_expiry() {
        // Expiry: a permit with one second left ends the wait as `limit`.
        let b = bridge();
        let _g = connected(&b);
        b.set_permit("s", permit("p", 1));
        let a = b.request("s", "r", Some("p"), json!({"kind": "act"}), Wait::UntilPermitEnds).await;
        assert_eq!(a, Answer::Refused(ErrorCode::Limit));
        assert_eq!(b.permit("s"), None);

        // Stream close: the driver goes away and doesn't come back within the grace.
        let b = bridge();
        let g = connected(&b);
        b.set_permit("s", permit("p", 60));
        let b2 = b.clone();
        let waiter = tokio::spawn(async move { b2.request("s", "r", Some("p"), json!({"kind": "act"}), Wait::UntilPermitEnds).await });
        tokio::time::sleep(Duration::from_millis(10)).await;
        drop(g);
        let a = tokio::time::timeout(Duration::from_secs(2), waiter).await.unwrap().unwrap();
        assert_eq!(a, Answer::Refused(ErrorCode::AppDisconnected));
        assert_eq!(b.permit("s"), None);
    }

    #[tokio::test]
    async fn stream_gap_under_five_seconds_keeps_permit() {
        let b = bridge();
        let g = connected(&b);
        b.set_permit("s", permit("p", 60));
        drop(g);
        // Back within the grace (40 ms in this test).
        let _g2 = b.stream_opened("d1");
        tokio::time::sleep(Duration::from_millis(80)).await;
        assert!(b.permit("s").is_some(), "a short gap is one connection");
    }

    #[test]
    fn end_by_id_and_end_codes() {
        let b = bridge();
        b.set_permit("s", permit("p9", 60));
        assert!(!b.end_by_id("nope", "owner_stopped"));
        assert!(b.end_by_id("p9", "owner_stopped"));
        assert!(!b.end_permit("s", "done"), "already ended");
        assert!(ErrorCode::OwnerStopped.ends_permit() && ErrorCode::Limit.ends_permit() && ErrorCode::AppDisconnected.ends_permit());
        assert!(!ErrorCode::Declined.ends_permit(), "a skipped step keeps the permit");
    }
}

#[cfg(test)]
#[path = "../bug_props/computer_bridge.rs"]
mod bug_properties;

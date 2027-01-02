//! One event bus for every session (M15). Conversations, background runs and Telegram turns all
//! publish here, each event numbered with a `seq` that starts higher in each core process. A client
//! that reconnects resumes from the last `seq` it saw; one that asks for more than the ring holds, or
//! falls behind the live channel, gets `resync` and is disconnected.

use crate::agent::Event;
use crate::levels::Kind;
use serde_json::{json, Value};
use std::collections::{BTreeMap, HashMap, HashSet, VecDeque};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use tokio::sync::broadcast;

/// Events kept for clients that reconnect: a 5-minute disconnect at 30 events per second.
pub const RING_CAPACITY: usize = 10_000;
/// Events a live subscriber may fall behind before it gets `resync` and is dropped.
pub const LIVE_CAPACITY: usize = 1_024;

/// One published event.
#[derive(Debug)]
pub struct BusEvent {
    pub seq: u64,
    pub session_id: String,
    pub run_id: String,
    pub at: std::time::Instant,
    /// `{"type": …, …fields}`, the shape `/api/chat` has always streamed.
    pub json: Value,
}

impl BusEvent {
    /// The wire form: the event's own fields plus `seq`, `session_id` and `run_id`.
    pub fn envelope(&self) -> Value {
        let mut v = self.json.clone();
        if let Some(o) = v.as_object_mut() {
            o.insert("seq".into(), json!(self.seq));
            o.insert("session_id".into(), json!(self.session_id));
            o.insert("run_id".into(), json!(self.run_id));
        }
        v
    }

    pub fn kind(&self) -> &str {
        self.json.get("type").and_then(Value::as_str).unwrap_or("")
    }
}

/// What a subscription yields.
#[derive(Debug, Clone)]
pub enum Item {
    Event(Arc<BusEvent>),
    /// The client must reload its state; the subscription ends after this.
    Resync { oldest: u64 },
}

impl Item {
    pub fn json(&self) -> Value {
        match self {
            Item::Event(e) => e.envelope(),
            Item::Resync { oldest } => json!({"type": "resync", "oldest": oldest}),
        }
    }
}

/// What one run has done so far.
#[derive(Default)]
struct Worked {
    /// It used a tool and got something back.
    any: bool,
    /// It made or changed something, or sent it somewhere.
    made: bool,
    /// The calls under way, by id, with what each says about the kind of work, and whether it makes something.
    calls: HashMap<String, (Option<(Kind, u32)>, bool)>,
    kinds: BTreeMap<Kind, u32>,
}

/// How long a run has been going, and how much of that it spent waiting for the owner.
struct RunClock {
    started: std::time::Instant,
    started_ts: i64,
    /// The approvals it waits for now, and since when it has waited without a break.
    asks: HashSet<String>,
    asking_since: std::time::Instant,
    waited: std::time::Duration,
}

impl RunClock {
    fn new() -> Self {
        let now = std::time::Instant::now();
        Self { started: now, started_ts: crate::util::now_ts(), asks: HashSet::new(), asking_since: now, waited: Default::default() }
    }

    fn asked(&mut self, id: &str) {
        if self.asks.is_empty() {
            self.asking_since = std::time::Instant::now();
        }
        self.asks.insert(id.to_string());
    }

    fn answered(&mut self, id: &str) {
        if self.asks.remove(id) && self.asks.is_empty() {
            self.waited += self.asking_since.elapsed();
        }
    }

    fn worked(&self) -> std::time::Duration {
        let waiting = if self.asks.is_empty() { Default::default() } else { self.asking_since.elapsed() };
        self.started.elapsed().saturating_sub(self.waited + waiting)
    }
}

struct Shared {
    ring: Mutex<VecDeque<Arc<BusEvent>>>,
    /// What the runs under way have done with their tools.
    worked: Mutex<HashMap<String, Worked>>,
    /// The clocks of the runs under way.
    clocks: Mutex<HashMap<String, RunClock>>,
    tx: broadcast::Sender<Arc<BusEvent>>,
    next_seq: AtomicU64,
    /// The first `seq` this bus issues.
    first: u64,
}

impl Shared {
    /// The oldest `seq` a client can still get: the ring's first event, or the next one when the
    /// ring is empty.
    fn oldest(&self, ring: &VecDeque<Arc<BusEvent>>) -> u64 {
        ring.front().map(|e| e.seq).unwrap_or_else(|| self.next_seq.load(Ordering::SeqCst))
    }
}

/// The bus. Cloning shares it.
#[derive(Clone)]
pub struct EventBus(Arc<Shared>);

impl Default for EventBus {
    fn default() -> Self {
        Self::new()
    }
}

impl EventBus {
    /// A bus numbering from 1.
    pub fn new() -> Self {
        Self::starting_at(1)
    }

    /// The bus of a core process. It numbers from the current time in microseconds, so its first
    /// `seq` is above every one an earlier process issued and a client that reconnects with an old
    /// position is always told to `resync`, never served the new process's events as if it had seen
    /// the ones before them. Positions stay below 2^53, exact in a JSON number, until the year 2255.
    pub fn for_process() -> Self {
        Self::starting_at(chrono::Utc::now().timestamp_micros().max(1) as u64)
    }

    fn starting_at(first: u64) -> Self {
        let (tx, _) = broadcast::channel(LIVE_CAPACITY);
        EventBus(Arc::new(Shared { ring: Mutex::new(VecDeque::new()), worked: Default::default(), clocks: Default::default(), tx, next_seq: AtomicU64::new(first), first }))
    }

    fn worked(&self) -> std::sync::MutexGuard<'_, HashMap<String, Worked>> {
        self.0.worked.lock().unwrap_or_else(|e| e.into_inner())
    }

    fn clocks(&self) -> std::sync::MutexGuard<'_, HashMap<String, RunClock>> {
        self.0.clocks.lock().unwrap_or_else(|e| e.into_inner())
    }

    fn keep_time(&self, run_id: &str, json: &Value) {
        let id = json["id"].as_str().unwrap_or_default();
        match json["type"].as_str() {
            Some("session") => _ = self.clocks().entry(run_id.to_string()).or_insert_with(RunClock::new),
            Some("approval") => _ = self.clocks().get_mut(run_id).map(|c| c.asked(id)),
            Some("approval_resolved" | "approval_parked") => _ = self.clocks().get_mut(run_id).map(|c| c.answered(id)),
            Some("run_end") => _ = self.clocks().remove(run_id),
            _ => {}
        }
    }

    /// When a run that has not ended yet started, and how many seconds it worked since, without the
    /// time it waited for the owner to answer.
    pub fn time_worked(&self, run_id: &str) -> Option<(i64, u64)> {
        self.clocks().get(run_id).map(|c| (c.started_ts, c.worked().as_secs()))
    }

    /// Whether a run that has not ended yet used a tool and got something back.
    pub fn did_work(&self, run_id: &str) -> bool {
        self.worked().get(run_id).is_some_and(|w| w.any)
    }

    /// Whether a run that has not ended yet made or changed something, and did not only look something up.
    pub fn made_something(&self, run_id: &str) -> bool {
        self.worked().get(run_id).is_some_and(|w| w.made)
    }

    /// What kind of work a run that has not ended yet has mostly done.
    pub fn work_kind(&self, run_id: &str) -> Option<Kind> {
        self.worked().get(run_id).and_then(|w| crate::levels::main_kind(&w.kinds))
    }

    fn note_work(&self, run_id: &str, json: &Value) {
        let call = json["id"].to_string();
        match json["type"].as_str() {
            Some("tool_start") => {
                let text = |key: &str| json[key].as_str().unwrap_or("");
                let kind = crate::levels::kind_of(text("name"), text("summary"));
                let makes = crate::levels::makes(text("name"), text("risk"));
                if kind.is_some() || makes {
                    self.worked().entry(run_id.to_string()).or_default().calls.insert(call, (kind, makes));
                }
            }
            Some("tool_end") => {
                let mut runs = self.worked();
                let run = runs.entry(run_id.to_string()).or_default();
                let (kind, makes) = run.calls.remove(&call).unwrap_or_default();
                if json["ok"] == true {
                    run.any = true;
                    run.made |= makes;
                    if let Some((kind, weight)) = kind {
                        *run.kinds.entry(kind).or_default() += weight;
                    }
                }
            }
            Some("run_end") => _ = self.worked().remove(run_id),
            _ => {}
        }
    }

    /// Publish one event and return its `seq`.
    pub fn publish(&self, session_id: &str, run_id: &str, json: Value) -> u64 {
        self.note_work(run_id, &json);
        self.keep_time(run_id, &json);
        // Numbering, the ring and the live channel change together under the ring lock, so every
        // subscriber sees events in `seq` order and none falls between its backlog and its live feed.
        let mut ring = self.0.ring.lock().unwrap_or_else(|e| e.into_inner());
        let seq = self.0.next_seq.fetch_add(1, Ordering::SeqCst);
        let event = Arc::new(BusEvent { seq, session_id: session_id.to_string(), run_id: run_id.to_string(), at: std::time::Instant::now(), json });
        ring.push_back(event.clone());
        while ring.len() > RING_CAPACITY {
            ring.pop_front();
        }
        // No subscriber is not an error: the ring keeps the event for whoever comes back.
        let _ = self.0.tx.send(event);
        seq
    }

    /// What a conversation has streamed as text after `since`, and the `seq` that text runs up to:
    /// a client that joins late shows it, then goes on with the events after that `seq`.
    pub fn text_since(&self, session_id: &str, since: u64) -> (String, u64) {
        let ring = self.0.ring.lock().unwrap_or_else(|e| e.into_inner());
        let text = ring.iter().filter(|e| e.seq > since && e.session_id == session_id && e.kind() == "text").filter_map(|e| e.json["text"].as_str()).collect();
        (text, self.0.next_seq.load(Ordering::SeqCst) - 1)
    }

    /// Whether a run has streamed any words of a reply, of the events kept.
    pub fn has_said(&self, run_id: &str) -> bool {
        let ring = self.0.ring.lock().unwrap_or_else(|e| e.into_inner());
        ring.iter().any(|e| e.run_id == run_id && e.kind() == "text" && e.json["text"].as_str().is_some_and(|t| !t.trim().is_empty()))
    }

    /// What a run has streamed of the message it is in the middle of. A finished message is followed
    /// by its `usage`, and is saved then.
    pub fn unfinished_text(&self, run_id: &str) -> String {
        let ring = self.0.ring.lock().unwrap_or_else(|e| e.into_inner());
        let this: Vec<_> = ring.iter().rev().filter(|e| e.run_id == run_id).take_while(|e| !matches!(e.kind(), "usage" | "session")).collect();
        this.iter().rev().filter(|e| e.kind() == "text").filter_map(|e| e.json["text"].as_str()).collect()
    }

    /// The last thing each conversation did, of the events kept. Bookkeeping (usage, notices, the end
    /// marker after an outcome) is passed over.
    pub fn latest(&self) -> std::collections::HashMap<String, Arc<BusEvent>> {
        let ring = self.0.ring.lock().unwrap_or_else(|e| e.into_inner());
        let mut last = std::collections::HashMap::new();
        for e in ring.iter().rev() {
            if matches!(e.kind(), "session" | "text" | "tool_start" | "tool_end" | "approval" | "approval_resolved" | "approval_parked" | "team_turn" | "done" | "error" | "cancelled") && !last.contains_key(&e.session_id) {
                last.insert(e.session_id.clone(), e.clone());
            }
        }
        last
    }

    /// The team bots that took a turn in a run, by name, of the events kept.
    pub fn took_turns(&self, run_id: &str) -> HashSet<String> {
        let ring = self.0.ring.lock().unwrap_or_else(|e| e.into_inner());
        ring.iter().filter(|e| e.run_id == run_id && e.kind() == "team_turn").filter_map(|e| e.json["bot"].as_str().map(str::to_string)).collect()
    }

    /// The last `seq` issued, or the one before the first when there has been no event.
    pub fn last_seq(&self) -> u64 {
        self.0.next_seq.load(Ordering::SeqCst) - 1
    }

    /// Events after `since` from the ring, then live ones. Without `since`, live events only.
    /// `since` 0, which is never issued, means everything from this bus's first event. A `since` the
    /// ring can no longer serve, one from an earlier core process, or one newer than the last `seq`
    /// issued yields `resync` at once.
    pub fn subscribe(&self, since: Option<u64>) -> Subscription {
        let ring = self.0.ring.lock().unwrap_or_else(|e| e.into_inner());
        let rx = self.0.tx.subscribe();
        let last = self.0.next_seq.load(Ordering::SeqCst) - 1;
        let oldest = self.0.oldest(&ring);
        let mut sub = Subscription { bus: self.clone(), backlog: VecDeque::new(), rx, pending_resync: None, last_yielded: last, done: false };
        if let Some(since) = since.map(|s| if s == 0 { self.0.first - 1 } else { s }) {
            if since > last || since.saturating_add(1) < oldest {
                sub.pending_resync = Some(oldest);
            } else {
                sub.backlog = ring.iter().filter(|e| e.seq > since).cloned().collect();
                sub.last_yielded = since;
            }
        }
        sub
    }
}

/// One client's view of the bus.
pub struct Subscription {
    bus: EventBus,
    backlog: VecDeque<Arc<BusEvent>>,
    rx: broadcast::Receiver<Arc<BusEvent>>,
    pending_resync: Option<u64>,
    last_yielded: u64,
    done: bool,
}

impl Subscription {
    /// The next item, or `None` once the subscription has ended (after `resync`).
    pub async fn next(&mut self) -> Option<Item> {
        if self.done {
            return None;
        }
        if let Some(oldest) = self.pending_resync.take() {
            self.done = true;
            return Some(Item::Resync { oldest });
        }
        if let Some(e) = self.backlog.pop_front() {
            self.last_yielded = e.seq;
            return Some(Item::Event(e));
        }
        loop {
            match self.rx.recv().await {
                Ok(e) if e.seq <= self.last_yielded => continue,
                Ok(e) => {
                    self.last_yielded = e.seq;
                    return Some(Item::Event(e));
                }
                Err(broadcast::error::RecvError::Lagged(_)) => {
                    self.done = true;
                    let ring = self.bus.0.ring.lock().unwrap_or_else(|e| e.into_inner());
                    return Some(Item::Resync { oldest: self.bus.0.oldest(&ring) });
                }
                Err(broadcast::error::RecvError::Closed) => {
                    self.done = true;
                    return None;
                }
            }
        }
    }

    /// The subscription as a stream, for SSE.
    pub fn into_stream(self) -> impl futures_util::Stream<Item = Item> + Send {
        futures_util::stream::unfold(self, |mut sub| async move { sub.next().await.map(|item| (item, sub)) })
    }
}

/// A run's event as JSON, in the shape `/api/chat` streams.
pub fn event_json(e: Event) -> Value {
    match e {
        Event::Text(t) => json!({"type": "text", "text": t}),
        Event::ToolStart { id, name, summary, risk } => json!({"type": "tool_start", "id": id, "name": name, "summary": summary, "risk": risk.label()}),
        Event::ToolEnd { id, name, ok, preview } => json!({"type": "tool_end", "id": id, "name": name, "ok": ok, "preview": preview}),
        Event::Card(card) => json!({"type": "call_card", "card": card}),
        Event::Notice(t) => json!({"type": "notice", "text": t}),
        Event::Allowed { text, kept } => crate::always::notice(&text, kept),
        Event::MessageTaken { id, text } => json!({"type": "message_taken", "id": id, "text": text}),
        Event::Usage(u) => {
            let mut event = json!({"type": "usage", "prompt": u.prompt_tokens, "completion": u.completion_tokens});
            if u.cache_creation_tokens > 0 {
                event["cache_creation"] = json!(u.cache_creation_tokens);
            }
            if u.cache_read_tokens > 0 {
                event["cache_read"] = json!(u.cache_read_tokens);
            }
            event
        }
        Event::Model { name, why } => json!({"type": "model", "name": name, "why": why}),
    }
}

/// How a turn of a call ends when the model could not be used: a `text` event with one sentence,
/// which a call says aloud and shows as the reply, and the `error` event with one short line and
/// none of the provider's own words. `None` for any other failure, which keeps [`error_json`].
pub fn call_failure_json(e: &anyhow::Error, after_words: bool) -> Option<(Value, Value)> {
    let (say, show) = crate::llm::explain::for_call(&format!("{e:#}"))?;
    let mut error = error_json(e);
    // A sign-in or version problem has its own code and screen: leave those as they are.
    if !error["code"].is_null() {
        return None;
    }
    error["message"] = json!(show);
    let gap = if after_words { " " } else { "" };
    Some((json!({"type": "text", "text": format!("{gap}{say}")}), error))
}

/// The `error` event for a run that failed, with the `code` a client acts on.
pub fn error_json(e: &anyhow::Error) -> Value {
    // A failed model call is said in plain words first; anything else is shown as it is.
    let mut v = json!({"type": "error", "message": crate::llm::explain::for_user(&format!("{e:#}")), "code": Value::Null});
    for cause in e.chain() {
        if let Some(u) = cause.downcast_ref::<crate::cli_llm::CliVersionUntested>() {
            v["code"] = json!("cli_version_untested");
            v["provider"] = json!(u.id);
            v["version"] = json!(u.found);
            break;
        }
        if let Some(o) = cause.downcast_ref::<crate::cli_llm::CliLoggedOut>() {
            v["code"] = json!("cli_logged_out");
            v["provider"] = json!(o.name);
            v["hint"] = json!(o.hint);
            if let Some(login) = &o.login {
                v["login"] = json!(login);
            }
            break;
        }
        if cause.downcast_ref::<crate::risk_notice::RiskNoticeNotAccepted>().is_some() {
            v["code"] = json!("risk_notice_not_accepted");
            break;
        }
        if cause.downcast_ref::<crate::permissions::WorkspaceRefused>().is_some() {
            v["code"] = json!("workspace_refused");
            break;
        }
    }
    v
}

/// A new run id: a UUID, unique across core restarts.
pub fn new_run_id() -> String {
    uuid::Uuid::new_v4().to_string()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn text(i: usize) -> Value {
        json!({"type": "text", "text": i.to_string()})
    }

    async fn drain(sub: &mut Subscription, n: usize) -> Vec<Item> {
        let mut out = vec![];
        for _ in 0..n {
            match tokio::time::timeout(std::time::Duration::from_secs(2), sub.next()).await {
                Ok(Some(item)) => out.push(item),
                _ => break,
            }
        }
        out
    }

    fn seqs(items: &[Item]) -> Vec<u64> {
        items.iter().filter_map(|i| if let Item::Event(e) = i { Some(e.seq) } else { None }).collect()
    }

    #[test]
    fn time_worked_leaves_out_the_wait_for_the_owner() {
        let pause = |ms| std::thread::sleep(std::time::Duration::from_millis(ms));
        let bus = EventBus::new();
        let say = |json| bus.publish("s", "r", json);
        assert!(bus.time_worked("r").is_none());
        say(json!({"type": "session"}));
        say(json!({"type": "approval", "id": "a"}));
        say(json!({"type": "approval", "id": "b"}));
        say(json!({"type": "approval_resolved", "id": "a"}));
        pause(1200);
        say(json!({"type": "approval_parked", "id": "b"}));
        say(json!({"type": "approval_resolved", "id": "b"}));
        assert_eq!(bus.time_worked("r").unwrap().1, 0, "over a second went by, all of it waiting");
        say(json!({"type": "approval", "id": "c"}));
        pause(1100);
        assert_eq!(bus.time_worked("r").unwrap().1, 0, "a wait that goes on is left out too");
        say(json!({"type": "run_end"}));
        assert!(bus.time_worked("r").is_none());
    }

    #[tokio::test]
    async fn bus_resumes_from_sequence() {
        let bus = EventBus::new();
        assert_eq!(bus.last_seq(), 0);
        for i in 0..5 {
            assert_eq!(bus.publish("s", "r", text(i)), i as u64 + 1, "seq starts at 1 and counts up");
        }
        // A client that saw up to 3 gets 4 and 5 from the ring, then live events, in order and once.
        let mut sub = bus.subscribe(Some(3));
        bus.publish("s2", "r2", json!({"type": "done", "text": "ok"}));
        let items = drain(&mut sub, 3).await;
        assert_eq!(seqs(&items), vec![4, 5, 6]);
        let Item::Event(last) = &items[2] else { panic!("{items:?}") };
        let wire = last.envelope();
        assert_eq!((wire["seq"].as_u64(), wire["session_id"].as_str(), wire["run_id"].as_str(), wire["type"].as_str()), (Some(6), Some("s2"), Some("r2"), Some("done")));
        // Nothing more until something is published.
        assert!(tokio::time::timeout(std::time::Duration::from_millis(50), sub.next()).await.is_err());
        // Without `since`, only new events.
        let mut live = bus.subscribe(None);
        bus.publish("s", "r", text(7));
        assert_eq!(seqs(&drain(&mut live, 1).await), vec![7]);
        // A client that has seen everything waits for the next one.
        let mut caught_up = bus.subscribe(Some(7));
        bus.publish("s", "r", text(8));
        assert_eq!(seqs(&drain(&mut caught_up, 1).await), vec![8]);
        // `since = 0` replays the whole ring.
        assert_eq!(seqs(&drain(&mut bus.subscribe(Some(0)), 8).await), (1..=8).collect::<Vec<_>>());
    }

    #[tokio::test]
    async fn bus_resyncs_when_since_is_too_old() {
        let bus = EventBus::new();
        for i in 0..RING_CAPACITY + 5 {
            bus.publish("s", "r", text(i));
        }
        // The ring holds the last 10,000: 6 ..= 10,005.
        let oldest = 6;
        assert_eq!(seqs(&drain(&mut bus.subscribe(Some(oldest - 1)), 1).await), vec![oldest], "the event right after `since` is still there");
        for since in [0, oldest - 2] {
            let mut sub = bus.subscribe(Some(since));
            let items = drain(&mut sub, 3).await;
            assert!(matches!(items.as_slice(), [Item::Resync { oldest: o }] if *o == oldest), "since {since}: {items:?}");
            assert_eq!(items[0].json(), json!({"type": "resync", "oldest": oldest}));
            assert!(sub.next().await.is_none(), "the subscription ends after resync");
        }
        // A `since` newer than any seq issued comes from an earlier core process.
        let mut restarted = bus.subscribe(Some(bus.last_seq() + 1));
        assert!(matches!(drain(&mut restarted, 3).await.as_slice(), [Item::Resync { .. }]));
        let fresh = EventBus::new();
        let mut after_restart = fresh.subscribe(Some(500));
        assert!(matches!(drain(&mut after_restart, 3).await.as_slice(), [Item::Resync { oldest: 1 }]));
    }

    #[tokio::test]
    async fn a_position_from_an_earlier_process_resyncs_however_far_the_new_one_has_got() {
        let old = EventBus::for_process();
        for _ in 0..5 {
            old.publish("s", "r", json!({"type": "text"}));
        }
        let seen = old.last_seq();
        assert!(seen < 1 << 53, "exact in a JSON number");
        tokio::time::sleep(std::time::Duration::from_millis(2)).await;
        let new = EventBus::for_process();
        for published in [0, 10] {
            let first = new.last_seq() + 1;
            for _ in 0..published {
                new.publish("s", "r", json!({"type": "text"}));
            }
            let mut sub = new.subscribe(Some(seen));
            assert!(matches!(drain(&mut sub, 3).await.as_slice(), [Item::Resync { oldest }] if *oldest == first), "after {published} events");
        }
        assert_eq!(drain(&mut new.subscribe(Some(0)), 10).await.len(), 10, "0 asks for everything this process sent");
        let mut current = new.subscribe(Some(new.last_seq() - 2));
        assert_eq!(drain(&mut current, 2).await.len(), 2, "a position from this process still resumes");
    }

    #[tokio::test]
    async fn lagging_subscriber_gets_resync_and_is_dropped() {
        let bus = EventBus::new();
        let mut slow = bus.subscribe(None);
        let mut fast = bus.subscribe(None);
        for i in 0..LIVE_CAPACITY + 10 {
            bus.publish("s", "r", text(i));
            if let Some(Item::Event(e)) = fast.next().await {
                assert_eq!(e.seq, i as u64 + 1);
            } else {
                panic!("a reader that keeps up is never dropped");
            }
        }
        let items = drain(&mut slow, 5).await;
        assert!(matches!(items.as_slice(), [Item::Resync { oldest: 1 }]), "{items:?}");
        assert!(slow.next().await.is_none());
        // Publishing goes on; the dropped subscriber's lag cost nobody else anything.
        bus.publish("s", "r", text(0));
        assert!(matches!(fast.next().await, Some(Item::Event(e)) if e.seq == LIVE_CAPACITY as u64 + 11));
    }

    #[test]
    fn a_failed_model_call_on_a_call_is_one_sentence_to_say_and_one_line_to_show() {
        let raw = "[m] 401 Unauthorized from https://openrouter.ai/api/v1: {\"error\":{\"message\":\"API key expired.\",\"code\":401}}\nCheck your API key (see `heron doctor`).";
        let (say, error) = call_failure_json(&anyhow::anyhow!("{raw}"), false).unwrap();
        assert_eq!(say, json!({"type": "text", "text": "I can't answer right now, because the API key for OpenRouter has expired."}));
        assert_eq!((error["type"].as_str(), error["message"].as_str()), (Some("error"), Some("Renew the key in Heron's settings on your Mac, under Model.")));
        // After words already said, the sentence does not run into them.
        let (say, _) = call_failure_json(&anyhow::anyhow!("{raw}"), true).unwrap();
        assert!(say["text"].as_str().unwrap().starts_with(" I can't"), "{say}");
        // Anything that is not a model call's failure, or has a screen of its own, is left as it was.
        assert!(call_failure_json(&anyhow::anyhow!("the file is not there"), false).is_none());
        let signed_out: anyhow::Error = crate::cli_llm::CliVersionUntested { id: "codex-cli".into(), found: "9.9.9".into() }.into();
        assert!(call_failure_json(&signed_out.context(raw), false).is_none());
    }

    #[test]
    fn error_events_carry_a_code() {
        let untested: anyhow::Error = crate::cli_llm::CliVersionUntested { id: "codex-cli".into(), found: "9.9.9".into() }.into();
        let v = error_json(&untested.context("the model call failed"));
        assert_eq!((v["code"].as_str(), v["provider"].as_str(), v["version"].as_str()), (Some("cli_version_untested"), Some("codex-cli"), Some("9.9.9")));
        let out: anyhow::Error = crate::cli_llm::CliLoggedOut::new(&crate::cli_llm::spec_for("opencode-cli").unwrap(), "401".into()).into();
        let v = error_json(&out.context("the model call failed"));
        assert_eq!((v["code"].as_str(), v["provider"].as_str(), v["login"].as_str()), (Some("cli_logged_out"), Some("OpenCode (router)"), Some("opencode auth login")));
        assert_eq!(v["hint"], "opencode auth login (or configure opencode.json)");
        // Prose is never sent as a command to copy.
        let cline: anyhow::Error = crate::cli_llm::CliLoggedOut::new(&crate::cli_llm::spec_for("cline-cli").unwrap(), "401".into()).into();
        let v = error_json(&cline);
        assert_eq!((v.get("login"), v["hint"].as_str()), (None, Some("cline auth <provider>")));
        assert_eq!(error_json(&crate::risk_notice::RiskNoticeNotAccepted.into())["code"], "risk_notice_not_accepted");
        assert_eq!(error_json(&crate::permissions::WorkspaceRefused { path: "/x".into() }.into())["code"], "workspace_refused");
        let other = error_json(&anyhow::anyhow!("boom"));
        assert_eq!((other["code"].clone(), other["message"].as_str()), (Value::Null, Some("boom")));
    }
}

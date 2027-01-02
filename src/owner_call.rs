//! Heron calls the owner: a short morning call with their day, and a call when something can't wait.
//!
//! Both are off until the owner turns them on. A call rings for [`RING_SECS`] in the Mac app and on the
//! paired phones. Until it is answered it says nothing but why it rings; the words are made when the
//! owner picks up, from what is on this computer, without a model.
//!
//! Nothing rings while Heron is paused, in quiet hours, after "not now", during a meeting in the
//! calendar, during a call with Heron, or when the Mac app says that another app has the microphone or
//! the camera. A call that is held back rings once that is over, if it still matters.

use crate::alerts;
use crate::app::App;
use crate::brief::Clock;
use crate::config::AgentConfig;
use crate::link::speak_first;
use crate::store::{KnowledgeItem, Store};
use anyhow::Result;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::sync::{Arc, Mutex};
use std::time::Duration;

/// How long a call rings.
pub const RING_SECS: i64 = 30;
/// A call nobody took can still be answered this long, because a phone may take a while to open.
pub const LATE_SECS: i64 = 10 * 60;
/// "In 10 minutes", and when a missed morning call rings once more.
pub const AGAIN_SECS: i64 = 10 * 60;
/// The morning call rings at most this long after its time, or after quiet hours that covered it. Later the morning is over.
pub const MORNING_WINDOW: u16 = 90;
const MORNING_TRIES: u8 = 2;
/// A question waits this long before Heron calls about it: a notification came first.
pub const WAITED_SECS: i64 = 10 * 60;
/// Older questions and mails don't ring: they are no news.
const NEWS_SECS: i64 = 2 * 60 * 60;
/// Urgent calls: at most this many a day, and this far apart.
pub const PER_DAY: usize = 3;
pub const APART_SECS: i64 = 30 * 60;
/// How long the Mac app has to say that the owner is busy.
const ASK_MAC: Duration = Duration::from_millis(if cfg!(test) { 50 } else { 1_500 });
/// A call with Heron counts as going on this long after its last phrase. It hangs up by itself then.
const ON_CALL_SECS: i64 = 5 * 60;

const LOG: &str = "ring:log";

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Kind {
    Morning,
    /// An action has waited for the owner's yes.
    Waiting,
    Mail,
    /// "Call me now" in Settings.
    Test,
}

impl Kind {
    pub fn as_str(self) -> &'static str {
        match self {
            Kind::Morning => "morning",
            Kind::Waiting => "waiting",
            Kind::Mail => "mail",
            Kind::Test => "test",
        }
    }

    /// Why it rings, in words that may show on a locked phone.
    pub fn why(self) -> &'static str {
        match self {
            Kind::Morning => "Your morning call",
            Kind::Waiting => "Something is waiting for your answer",
            Kind::Mail => "An email looks urgent",
            Kind::Test => "The test call you asked for",
        }
    }

    /// Whether the owner has such calls turned on.
    fn is_on(self, agent: &AgentConfig) -> bool {
        match self {
            Kind::Morning => agent.call_morning,
            Kind::Waiting => agent.call_waiting,
            Kind::Mail => agent.call_mail,
            Kind::Test => true,
        }
    }

    fn urgent(self) -> bool {
        matches!(self, Kind::Waiting | Kind::Mail)
    }
}

/// One call.
#[derive(Clone, Debug, PartialEq)]
pub struct Ring {
    pub id: String,
    pub kind: Kind,
    /// What it is about: `waiting:<approval>` or `mail:<fingerprint>`. Those that ring together share it.
    keys: Vec<String>,
    /// Who calls.
    pub agent: String,
    pub name: String,
    started: i64,
}

/// How a call ended.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum End {
    Answered,
    Declined,
    Later,
    Missed,
}

impl End {
    pub fn as_str(self) -> &'static str {
        match self {
            End::Answered => "answered",
            End::Declined => "declined",
            End::Later => "later",
            End::Missed => "missed",
        }
    }
}

/// What a picked up call begins with.
#[derive(Debug, PartialEq, Serialize)]
pub struct Opening {
    pub agent: String,
    pub text: String,
    /// The conversation that holds it.
    #[serde(skip)]
    pub session: Option<String>,
}

/// Which calls rang, kept across restarts.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
struct Log {
    /// The day the morning fields are about.
    day: String,
    tries: u8,
    morning_done: bool,
    /// The morning call rings again from here.
    morning_next: i64,
    /// Urgent calls that rang, oldest first.
    rang: Vec<(i64, String)>,
    /// "In 10 minutes" for an urgent call: when, and about what.
    again: Option<(i64, Vec<String>)>,
    /// Calls about what waits were turned on here. What came before does not ring.
    since: i64,
    /// The same for urgent mail. None counts from `since`, as both did once.
    mail_since: Option<i64>,
}

impl Log {
    fn read(store: &Store) -> Log {
        store.kv_get(LOG).and_then(|v| serde_json::from_str(&v).ok()).unwrap_or_default()
    }

    fn change(store: &Store, edit: impl FnOnce(&mut Log)) -> Result<()> {
        store.kv_update(LOG, |old| {
            let mut log: Log = old.and_then(|v| serde_json::from_str(&v).ok()).unwrap_or_default();
            edit(&mut log);
            serde_json::to_string(&log).unwrap_or_default()
        })?;
        Ok(())
    }

    fn today(&mut self, day: &str) {
        if self.day != day {
            (self.day, self.tries, self.morning_done, self.morning_next) = (day.into(), 0, false, 0);
        }
    }

    fn has_rung(&self, key: &str) -> bool {
        self.rang.iter().any(|(_, k)| k == key)
    }
}

/// The call that rings now, and since when someone was last on a call with Heron.
#[derive(Default)]
pub struct Desk {
    now: Mutex<State>,
}

#[derive(Default)]
struct State {
    ring: Option<Ring>,
    /// Nobody took it, and it can still be answered.
    missed: Option<Ring>,
    /// The Mac app is being asked whether the owner is busy: the call's id, and whether it said so.
    asking: Option<(String, bool)>,
    last_phrase: i64,
}

impl State {
    fn on_call(&self, now: i64) -> bool {
        (0..ON_CALL_SECS).contains(&(now - self.last_phrase))
    }
}

impl Desk {
    fn lock(&self) -> std::sync::MutexGuard<'_, State> {
        self.now.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// The owner just said something on a call with Heron.
    pub fn on_call(&self, now: i64) {
        self.lock().last_phrase = now;
    }

    /// The Mac app says that the owner is busy. False when it was not asked about this call.
    pub fn busy(&self, id: &str) -> bool {
        let mut state = self.lock();
        match state.asking.as_mut().filter(|(asked, _)| asked == id) {
            Some(asked) => {
                asked.1 = true;
                true
            }
            None => false,
        }
    }
}

/// `clock` after `passed`. The day stays the one the call is about.
fn later(clock: &Clock, passed: Duration) -> Clock {
    let secs = passed.as_secs() as i64;
    let minutes = (i64::from(clock.minutes) + (clock.now.rem_euclid(60) + secs) / 60) % 1_440;
    Clock { now: clock.now + secs, minutes: minutes as u16, ..clock.clone() }
}

/// Weekdays, for the morning call: `YYYY-MM-DD` that can't be read counts as one.
fn is_weekend(day: &str) -> bool {
    use chrono::Datelike;
    chrono::NaiveDate::parse_from_str(day, "%Y-%m-%d").is_ok_and(|d| d.weekday().number_from_monday() > 5)
}

/// When the morning call can ring first: its time, or the end of quiet hours that cover it. None when those
/// end the next day, so that no call would be left of this morning.
fn morning_start(agent: &AgentConfig) -> Option<u16> {
    let at = crate::brief::brief_minutes(&agent.call_morning_at);
    match alerts::parse_quiet(&agent.quiet_hours).filter(|window| alerts::in_quiet(at, *window)) {
        Some((_, end)) => (end > at).then_some(end),
        None => Some(at),
    }
}

/// What the owner should know about the time they chose, when quiet hours cover it.
pub fn morning_note(agent: &AgentConfig) -> Option<String> {
    let at = crate::brief::brief_minutes(&agent.call_morning_at);
    let (_, end) = alerts::parse_quiet(&agent.quiet_hours).filter(|window| agent.call_morning && alerts::in_quiet(at, *window))?;
    let until = format!("{:02}:{:02}", end / 60, end % 60);
    Some(match morning_start(agent) {
        Some(_) => format!("This time is in your quiet hours, which last until {until}. The call comes when they end."),
        None => format!("This time is in your quiet hours, which last until {until} the next day, so this call never comes. Choose another time."),
    })
}

/// Whether the morning call is due.
fn morning_due(log: &Log, agent: &AgentConfig, clock: &Clock) -> bool {
    let Some(at) = morning_start(agent) else { return false };
    let fresh = log.day != clock.day;
    agent.call_morning
        && (agent.call_weekends || !is_weekend(&clock.day))
        && clock.minutes >= at
        && clock.minutes - at < MORNING_WINDOW
        && (fresh || (!log.morning_done && log.tries < MORNING_TRIES && clock.now >= log.morning_next))
}

/// Whether the calls of today leave room for an urgent one.
fn room_for_urgent(log: &Log, clock: &Clock) -> bool {
    let today = log.rang.iter().map(|(at, _)| *at).filter(|at| *at >= clock.day_start);
    // Several things that rang together are one call.
    let mut calls: Vec<i64> = today.collect();
    calls.dedup();
    calls.len() < PER_DAY && calls.last().is_none_or(|last| clock.now - last >= APART_SECS)
}

/// Whether a call about `key`, that came at `ts` after such calls were turned on, is still wanted and has not rung.
fn is_news(log: &Log, since: i64, key: &str, ts: i64, now: i64) -> bool {
    ts >= since && now - ts < NEWS_SECS && !log.has_rung(key)
}

fn waiting_key(id: i64) -> String {
    format!("waiting:{id}")
}

fn mail_key(item: &KnowledgeItem) -> String {
    format!("mail:{}", crate::brief::mail_fingerprint(item))
}

/// The owner changed what Heron may call about. A morning call whose time has passed today starts
/// tomorrow, and only what comes from now on is urgent, so that turning it on never rings at once.
pub fn settings_changed(store: &Store, before: &AgentConfig, now: &AgentConfig, clock: &Clock) -> Result<()> {
    let morning = |a: &AgentConfig| (a.call_morning, a.call_morning_at.clone(), a.call_weekends);
    let (m, waiting, mail) = (morning(before) != morning(now), before.call_waiting != now.call_waiting, before.call_mail != now.call_mail);
    if !m && !waiting && !mail {
        return Ok(());
    }
    Log::change(store, |log| {
        if m {
            let passed = morning_start(now).is_some_and(|at| clock.minutes >= at);
            (log.day, log.tries, log.morning_done, log.morning_next) = (clock.day.clone(), 0, passed, 0);
        }
        let mail_since = log.mail_since.unwrap_or(log.since);
        log.mail_since = Some(if mail { clock.now } else { mail_since });
        if waiting {
            log.since = clock.now;
        }
    })
}

impl App {
    /// Look once whether Heron should call, and ring in the background if so.
    pub(crate) async fn ring_tick(self: &Arc<Self>, clock: &Clock) {
        let cfg = self.cfg();
        if !(cfg.agent.call_morning || cfg.agent.call_waiting || cfg.agent.call_mail) || self.held(&cfg.agent, clock) {
            return;
        }
        let began = tokio::time::Instant::now();
        if let Some(ring) = self.due(&cfg.agent, clock).await {
            self.ring(ring, later(clock, began.elapsed()));
        }
    }

    /// Whether anything keeps Heron from calling now.
    fn held(&self, agent: &AgentConfig, clock: &Clock) -> bool {
        self.kept_quiet(agent, clock) || self.on_the_line(clock.now)
    }

    fn kept_quiet(&self, agent: &AgentConfig, clock: &Clock) -> bool {
        self.paused()
            || crate::risk_notice::blocks(&self.store)
            || alerts::parse_quiet(&agent.quiet_hours).is_some_and(|window| alerts::in_quiet(clock.minutes, window))
            || speak_first::muted_until(&self.store, clock.now.saturating_mul(1_000)).is_some()
            || crate::brief::in_meeting(&self.store, clock)
            || !self.can_ring()
    }

    /// A call rings, or the owner is on one with Heron.
    fn on_the_line(&self, now: i64) -> bool {
        let state = self.rings.lock();
        state.ring.is_some() || state.asking.is_some() || state.on_call(now)
    }

    /// Someone has to be there to ring at: the Mac app, or a phone that takes notifications.
    fn can_ring(&self) -> bool {
        self.has_native_app() || crate::phones::list(&self.store).is_ok_and(|all| all.iter().any(|p| p.push.is_some()))
    }

    async fn due(&self, agent: &AgentConfig, clock: &Clock) -> Option<Ring> {
        let log = Log::read(&self.store);
        if morning_due(&log, agent, clock) {
            return Some(self.make(Kind::Morning, vec![], "heron", clock.now));
        }
        if log.again.as_ref().is_some_and(|(at, _)| clock.now < *at) {
            return None;
        }
        let again = log.again.clone().map(|(_, keys)| keys).unwrap_or_default();
        let room = room_for_urgent(&log, clock);
        if again.is_empty() && !room {
            return None;
        }
        // "In 10 minutes" makes room only for what was put off.
        let put_off = |key: &str| again.iter().any(|k| k == key);
        let wanted = |since: i64, key: &str, ts: i64| put_off(key) || is_news(&log, since, key, ts, clock.now);
        if agent.call_waiting {
            let mut waiting: Vec<_> = self.store.pending_approvals().unwrap_or_default().into_iter().filter(|p| clock.now - p.ts >= WAITED_SECS && wanted(log.since, &waiting_key(p.id), p.ts)).collect();
            if !room && !waiting.iter().any(|p| put_off(&waiting_key(p.id))) {
                waiting.clear();
            }
            if let Some(first) = waiting.last() {
                let who = crate::agents::session_agent(&self.store, &first.session_id);
                let same = waiting.iter().all(|p| crate::agents::session_agent(&self.store, &p.session_id) == who);
                return Some(self.make(Kind::Waiting, waiting.iter().map(|p| waiting_key(p.id)).collect(), if same { &who } else { "heron" }, clock.now));
            }
        }
        if agent.call_mail {
            let mail: Vec<_> = crate::brief::recent_mail(&self.store, clock).into_iter().filter(|m| {
                let key = mail_key(m);
                (room || put_off(&key)) && wanted(log.mail_since.unwrap_or(log.since), &key, m.ts)
            }).collect();
            if let Some(item) = self.first_urgent(mail, clock.now).await {
                return Some(self.make(Kind::Mail, vec![mail_key(&item)], "heron", clock.now));
            }
        }
        if !again.is_empty() {
            // What was put off is settled meanwhile.
            let _ = Log::change(&self.store, |log| log.again = None);
        }
        None
    }

    fn make(&self, kind: Kind, keys: Vec<String>, agent: &str, now: i64) -> Ring {
        Ring { id: uuid::Uuid::new_v4().simple().to_string(), kind, keys, agent: agent.into(), name: crate::agents::agent_label(&self.store, agent), started: now }
    }

    /// Ring now, because the owner asked to hear it. False when a call is going on already.
    pub fn ring_now(self: &Arc<Self>) -> bool {
        let clock = Clock::local_now();
        if self.on_the_line(clock.now) || !self.can_ring() {
            return false;
        }
        self.ring(self.make(Kind::Test, vec![], "heron", clock.now), clock);
        true
    }

    /// Ask the Mac app whether the owner is busy, ring unless they are, and stop after [`RING_SECS`].
    fn ring(self: &Arc<Self>, ring: Ring, clock: Clock) {
        {
            let mut state = self.rings.lock();
            if state.ring.is_some() || state.asking.is_some() {
                return;
            }
            state.asking = Some((ring.id.clone(), false));
        }
        self.events.publish("", "", json!({"type": "ring_ask", "id": ring.id}));
        let app = self.clone();
        tokio::spawn(async move {
            let asked = tokio::time::Instant::now();
            tokio::time::sleep(ASK_MAC).await;
            let clock = later(&clock, asked.elapsed());
            {
                // The owner clicked "Call me now", so nothing they have open stands in the way.
                let test = ring.kind == Kind::Test;
                // The settings, or what the owner is doing, may have changed meanwhile.
                let agent = &app.cfg().agent;
                let unwanted = !test && (!ring.kind.is_on(agent) || app.kept_quiet(agent, &clock));
                let mut state = app.rings.lock();
                let busy = state.asking.take().is_some_and(|(_, busy)| busy) || state.on_call(clock.now);
                // The next tick tries again.
                if unwanted || (busy && !test) {
                    return;
                }
                state.ring = Some(ring.clone());
                state.missed = None;
            }
            if let Err(e) = app.note_rang(&ring, &clock) {
                // Without the note it would ring again and again.
                eprintln!("heron: a call was dropped because it could not be noted: {e:#}");
                app.rings.lock().ring = None;
                return;
            }
            app.store.audit("", "call owner", "", "rang", &format!("kind={}", ring.kind.as_str()));
            app.events.publish("", "", json!({"type": "ring", "id": ring.id, "kind": ring.kind.as_str(), "agent_id": ring.agent, "name": ring.name, "why": ring.kind.why(), "secs": RING_SECS}));
            tokio::time::sleep(Duration::from_secs(RING_SECS as u64)).await;
            let _ = app.end_ring(&ring.id, End::Missed, "", &Clock::local_now());
        });
    }

    fn note_rang(&self, ring: &Ring, clock: &Clock) -> Result<()> {
        Log::change(&self.store, |log| match ring.kind {
            Kind::Test => {}
            Kind::Morning => {
                log.today(&clock.day);
                log.tries += 1;
                log.morning_next = clock.now + AGAIN_SECS;
            }
            Kind::Waiting | Kind::Mail => {
                log.again = None;
                log.rang.retain(|(at, _)| clock.now - at < 2 * 86_400);
                log.rang.extend(ring.keys.iter().map(|key| (clock.now, key.clone())));
            }
        })
    }

    /// End a call. `by` is the phone that ended it, or empty. None when this call is over already, so
    /// that only the first of two devices answers. A missed one can still be answered for a while.
    pub fn end_ring(&self, id: &str, end: End, by: &str, clock: &Clock) -> Option<Opening> {
        let (ring, was_missed) = {
            let mut state = self.rings.lock();
            if state.ring.as_ref().is_some_and(|r| r.id == id) {
                let ring = state.ring.take()?;
                if end == End::Missed {
                    state.missed = Some(ring.clone());
                }
                (ring, false)
            } else if end != End::Missed && state.missed.as_ref().is_some_and(|r| r.id == id && clock.now - r.started < LATE_SECS) {
                (state.missed.take()?, true)
            } else {
                return None;
            }
        };
        let noted = Log::change(&self.store, |log| match end {
            End::Later if ring.kind == Kind::Morning => {
                log.today(&clock.day);
                // Putting it off is not missing it.
                log.tries = log.tries.saturating_sub(1);
                log.morning_next = clock.now + AGAIN_SECS;
            }
            End::Later if ring.kind.urgent() => log.again = Some((clock.now + AGAIN_SECS, ring.keys.clone())),
            End::Answered | End::Declined if ring.kind == Kind::Morning => {
                log.today(&clock.day);
                log.morning_done = true;
            }
            _ => {}
        });
        if let Err(e) = noted {
            eprintln!("heron: how a call ended could not be noted: {e:#}");
        }
        self.store.audit("", "call owner", "", end.as_str(), &format!("kind={}", ring.kind.as_str()));
        if !was_missed || end == End::Answered {
            self.events.publish("", "", json!({"type": "ring_end", "id": ring.id, "how": end.as_str(), "name": ring.name, "by": by}));
        }
        let opening = if end == End::Answered { self.opening(&ring, clock) } else { String::new().into() };
        let mut session = None;
        if end == End::Answered {
            self.rings.on_call(clock.now);
            match self.remember_opening(&ring, &opening, clock.now) {
                Ok(id) => session = Some(id),
                Err(e) => eprintln!("heron: what a call began with could not be kept: {e:#}"),
            }
        }
        Some(Opening { agent: ring.agent, text: opening.text, session })
    }

    /// The call that rings now, for an app that was not listening when it began.
    pub fn ringing(&self) -> Value {
        let state = self.rings.lock();
        state.ring.as_ref().map_or(Value::Null, |r| {
            let left = (r.started + RING_SECS - crate::util::now_ts()).clamp(1, RING_SECS);
            json!({"id": r.id, "kind": r.kind.as_str(), "agent_id": r.agent, "name": r.name, "why": r.kind.why(), "secs": left})
        })
    }

    /// What is said when the owner picks up.
    fn opening(&self, ring: &Ring, clock: &Clock) -> crate::brief::Opening {
        match ring.kind {
            Kind::Morning | Kind::Test => crate::brief::morning_call(&self.store, &ring.name, clock),
            Kind::Waiting => {
                let now: Vec<_> = self.store.pending_approvals().unwrap_or_default().into_iter().map(|p| waiting_key(p.id)).filter(|key| ring.keys.contains(key)).collect();
                match now.len() {
                    0 => format!("Hi, it's {}. I was waiting for your answer, but it's settled now. Sorry for the ring. Is there anything else?", ring.name),
                    1 => format!("Hi, it's {}. I'm waiting for your answer on one thing before I can go on. You can see it on your screen, and only a tap or a click there allows it. Do you want to ask me about it first?", ring.name),
                    n => format!("Hi, it's {}. {n} things are waiting for your answer. You can see them on your screen, and only a tap or a click there allows them. Do you want to ask me about them first?", ring.name),
                }
                .into()
            }
            Kind::Mail => {
                let mail = crate::brief::recent_mail(&self.store, clock).into_iter().find(|m| ring.keys.contains(&mail_key(m)));
                crate::brief::mail_call(mail.as_ref(), &ring.name)
            }
        }
    }

    /// Put the opening into the conversation a call goes on in, so the agent knows what it just said.
    /// Titles that others wrote stay out of the agent's own words: they come before them, marked as outside content.
    fn remember_opening(&self, ring: &Ring, opening: &crate::brief::Opening, now: i64) -> Result<String> {
        use crate::agent::{Origin, Session};
        use crate::llm::Message;
        let open = crate::link::open_heard_session(&self.store, Origin::Talk, &ring.agent, now)?.filter(|id| !self.runs.contains(id));
        let id = match open {
            Some(id) => id,
            None => {
                let id = Session::create_talk(&self.store, ring.kind.why())?.id;
                self.store.kv_set(&format!("session_agent:{id}"), &ring.agent)?;
                id
            }
        };
        // A conversation with a model begins with the other side.
        let mut note = format!("[You called the owner. Reason: {}. They picked up.]", ring.kind.why());
        if !opening.quotes.is_empty() {
            let quotes: Vec<String> = opening.quotes.iter().enumerate().map(|(i, q)| format!("[{}] {q}", i + 1)).collect();
            note.push_str("\n[You read these out where the numbers are:]\n");
            note.push_str(&crate::util::wrap_untrusted("calendar, tasks and mail", &quotes.join("\n")));
        }
        self.store.append_message(&id, &Message::user(note))?;
        self.store.append_message(&id, &Message::assistant(&opening.fixed))?;
        self.store.touch_session(&id)?;
        Ok(id)
    }
}

#[cfg(test)]
mod tests;

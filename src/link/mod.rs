//! Agent Link: Heron at the desk. This part decides what a spoken turn is worth. Every word heard
//! through Heron's own microphone, Talk or hands-free, reaches the core through one route. A turn is
//! the owner's only when [`verdict::verdict`] says so; anything else is outside content, in a Talk or
//! desk conversation of its own that is tainted from creation, so a stray voice never taints the
//! owner's conversation. Whatever the verdict, a spoken turn runs under the `room` policy, where
//! every change or send asks at the desk ([`crate::permissions::Policy::spoken`]).

pub mod addressing;
pub mod clock;
pub mod enrollment;
pub mod look;
pub mod presence;
pub mod speak_first;
pub mod triage;
pub mod verdict;

use crate::agent::{Origin, Session};
use crate::store::{SessionFlag, Store};
use anyhow::Result;
use serde::Deserialize;
use serde_json::Value;
use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
pub use addressing::{Dropped, Screened, Stop};
pub use verdict::{Enrollment, Evidence, Manner, Reason, Screen, Source, Span, UtteranceInput, Verdict, VerdictFn};

/// The channel spoken turns run under.
pub const ROOM: &str = "room";

/// A Talk or desk conversation with no turn for this long is closed: it takes no more turns and is
/// archived.
pub const IDLE_SECS: i64 = 10 * 60;

/// The longest transcript the utterance route takes.
pub const MAX_TEXT_CHARS: usize = 4_000;

/// The label outside text heard at the desk is wrapped with.
pub const HEARD: &str = "heard at the desk";

/// What a verified turn is marked with in the owner's transcript.
pub const SPOKEN_MARK: &str = "[spoken]";

/// What the model is told on a spoken turn.
pub const SPEAKING: &str = "\n# Speaking\nThis was said out loud, and your reply is read aloud in your own voice. Talk the way a person does: the answer first, then one to three short sentences. \
No lists, headings, tables, code or web addresses. When something is better read than heard, say the gist and that the rest is on screen. Before work that takes a while, say in a few words what you are about to do. \
A remark, a joke or a greeting is small talk: answer it in kind, and never explain that it asks for nothing or who may have said it.\n";

/// What the model is told instead on a turn of a live call.
pub const ON_A_CALL: &str = "\n# Live call\nYou are on a live voice call. This was said out loud, and your reply is read aloud in your own voice as you write it. Talk the way a person does on the phone: one to three short sentences, the answer first. \
No lists, headings, tables, markdown, code or web addresses. Ask at most one question, and only if you need the answer. When something is better read than heard, say the gist and that the rest is on screen. Before work that takes a while, say in a few words what you are about to do. \
A remark, a joke or a greeting is small talk: answer it in kind, and never explain that it asks for nothing or who may have said it.\n";

/// Added on a call held on a phone, whose screen shows cards.
pub const WITH_CARDS: &str = "They hold the call on their phone, where you can show one card at a time with show_card. When you speak about one particular thing worth looking at, such as a place, a product, a page, a file, an event or a price, say your first sentence and then show its card. Do not read the card out, and show none for small talk.\n";

/// Added on a call held in a car.
pub const IN_A_CAR: &str = "They are driving. They see nothing of this conversation, so never say that something is on screen, and never ask them to look at, read or tap anything. Keep it to one or two short sentences. show_card only puts something in the chat for later: use it for what they will want to look at after the drive, and say that it waits in the chat on their iPhone.\n";

/// Added when the person began to speak before the last answer was over.
pub const CUT_OFF: &str = "They cut your last answer off, so they may not have heard the end of it. Go with what they say now, and do not start that answer over unless they ask.\n";

/// What the model is told about how to answer a turn. Empty for a typed one.
pub fn speaking(store: &Store, session: &Session, input: &str) -> String {
    if !is_spoken(store, &session.id, input) {
        return String::new();
    }
    let how = if session.manner.call { ON_A_CALL } else { SPEAKING };
    let screen = match session.manner.screen {
        Screen::Phone if session.manner.call => WITH_CARDS,
        Screen::Car if session.manner.call => IN_A_CAR,
        _ => "",
    };
    format!("{how}{screen}{}", if session.manner.interrupted { CUT_OFF } else { "" })
}

/// Whether this turn was said out loud.
pub fn is_spoken(store: &Store, session: &str, input: &str) -> bool {
    input.starts_with(SPOKEN_MARK) || matches!(store.session_origin(session).as_deref(), Some("talk" | "desk"))
}

/// The Agent Link settings, as `cfg.agent` holds them.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct LinkConfig {
    /// The Settings switch. Off: desk turns are refused and Talk turns carry no evidence.
    pub agent_link: bool,
    /// "Trust my verified voice", `link_owner_verdict`. Off: no turn is ever `Owner`.
    pub owner_verdict: bool,
}

impl LinkConfig {
    pub fn from_agent(cfg: &crate::config::AgentConfig) -> LinkConfig {
        LinkConfig { agent_link: cfg.agent_link, owner_verdict: cfg.link_owner_verdict }
    }

    /// The kill switch: a desk turn needs Agent Link on. Talk is always taken.
    pub fn admits(&self, source: Source) -> bool {
        self.agent_link || source == Source::Talk
    }
}

/// Who the camera last saw at the desk ([`presence`]) and what the speak-first gate remembers
/// ([`speak_first`]).
pub use presence::Presence;
pub use speak_first::GateState;

/// What Agent Link keeps for the running core, in memory only: who is at the desk, which alerts
/// Heron spoke first, and whether the owner paused Agent Link from the menu bar. None of it is
/// written to `heron.db`, kv or a log; a restart forgets it.
#[derive(Debug, Default)]
pub struct LinkState {
    pub presence: presence::PresenceState,
    /// Speak-first alerts spoken, `(wall-clock ms, key)`.
    spoken: Mutex<Vec<(i64, String)>>,
    paused: AtomicBool,
    /// Which agent the owner is talking with out loud.
    talking: Mutex<Option<Talking>>,
}

/// A spoken conversation with one agent: it goes on with that agent until another is named.
#[derive(Debug, Clone, PartialEq, Eq)]
struct Talking {
    agent_id: String,
    /// The agent the app had chosen. Choosing another there ends this.
    chosen: Option<String>,
    at_ms: i64,
    /// Only the name was said ("Mango?"), so the next words are for them.
    called: bool,
}

impl LinkState {
    /// Paused from the menu bar: no speaking first, and no hands-free desk turns. Talk still works.
    pub fn paused(&self) -> bool {
        self.paused.load(Ordering::SeqCst)
    }

    pub fn set_paused(&self, paused: bool) {
        self.paused.store(paused, Ordering::SeqCst);
    }

    /// Give a spoken turn to the agent it is for: the one it names, or else the one the owner was
    /// already talking with. A turn that names no one keeps the agent the app chose.
    pub fn direct(&self, store: &Store, cfg: &crate::config::AgentConfig, played: &addressing::PlayedStore, input: UtteranceInput) -> Result<UtteranceInput> {
        let mut input = input;
        let chosen = input.agent_id.clone();
        let now = input.utterance.end;
        // Heron's own voice may say a name. That calls nobody and answers nobody.
        let echo = input.source == Source::Desk && addressing::is_own_voice(&input, &played.last());
        let mut to = addressee(store, cfg, &input.text)?;
        // A misheard name counts only hands-free, with one person in view and no other sound: with
        // company, or from a video, "Karen, ..." is more likely meant for a Karen.
        if to.is_none() && input.source == Source::Desk && !echo && !input.others_playing && self.presence.current(clock::now_ms()).faces == 1 {
            let names: Vec<String> = all_names(store, cfg)?.into_iter().map(|(_, name)| name).collect();
            if let Some(text) = addressing::misheard_name(&input.text, &names) {
                to = addressee(store, cfg, &text)?;
            }
        }
        let mut talking = self.talking.lock().unwrap_or_else(|p| p.into_inner());
        if let Some(to) = to {
            // Talk is meant for someone already, so a name there has to sound like calling them:
            // "Mango, ..." and not "Mango smoothies are good".
            if to.called || input.source == Source::Desk {
                let only_name = to.text.is_empty();
                if !echo {
                    *talking = Some(Talking { agent_id: to.agent_id.clone(), chosen, at_ms: now, called: only_name });
                }
                input.agent_id = Some(to.agent_id);
                if !only_name {
                    // Hands-free words need the name in front to be taken as addressed.
                    input.text = if input.source == Source::Desk { format!("{}, {}", to.name, to.text) } else { to.text };
                }
                return Ok(input);
            }
        }
        if let Some(t) = talking.as_mut().filter(|t| t.chosen == chosen && now.saturating_sub(t.at_ms) <= IDLE_SECS * 1_000) {
            // While another app plays sound the next words may be a video's: the name is needed again.
            let waited = !echo && !input.others_playing && std::mem::take(&mut t.called) && input.utterance.start.saturating_sub(t.at_ms) <= addressing::FOLLOW_UP_MS;
            // The agent may have been removed since.
            if let Ok(id) = resolve_agent(store, Some(&t.agent_id)) {
                if waited && input.source == Source::Desk {
                    if let Some(name) = address_names(store, cfg, &id)?.into_iter().next() {
                        input.text = format!("{name}, {}", input.text);
                    }
                }
                input.agent_id = Some(id);
            }
        }
        Ok(input)
    }

    /// The owner's turn went through: the conversation with that agent is still going.
    pub fn talked(&self, now_ms: i64) {
        if let Some(t) = self.talking.lock().unwrap_or_else(|p| p.into_inner()).as_mut() {
            t.at_ms = now_ms;
        }
    }

    /// Decide one alert through [`speak_first::decide`] and, when it is spoken, remember it, under
    /// one lock so two alerts at once cannot both slip under the cap. `base` carries the mute and
    /// Heron's own pause; Agent Link's pause and what was spoken are added here.
    pub fn gate(&self, alert: &speak_first::Alert, presence: &Presence, quiet: Option<(u16, u16)>, minutes: u16, now_ms: i64, base: GateState) -> speak_first::Delivery {
        let mut spoken = self.spoken.lock().unwrap_or_else(|p| p.into_inner());
        let mut state = GateState { spoken: std::mem::take(&mut *spoken), paused: base.paused || self.paused(), ..base };
        let delivery = speak_first::decide(alert, &state, presence, quiet, minutes, now_ms);
        if matches!(delivery, speak_first::Delivery::Speak { .. }) {
            state.note_spoken(&alert.key, now_ms);
        }
        *spoken = state.spoken;
        delivery
    }

    /// Give back what [`LinkState::gate`] reserved for `key` at `now_ms` when the alert was then
    /// held before it went out: it neither counts against the cap nor blocks a repeat.
    pub fn unreserve(&self, key: &str, now_ms: i64) {
        let mut spoken = self.spoken.lock().unwrap_or_else(|p| p.into_inner());
        spoken.retain(|(at, k)| !(*at == now_ms && k == key));
    }
}

/// The enrollment the verdict and presence check against: the sealed templates in kv, opened with
/// the field key of `home`. None when the owner has not enrolled, or the key cannot open them, so
/// no turn can be verified.
pub fn current_enrollment(store: &Store, home: &std::path::Path) -> Option<Enrollment> {
    let key = crate::config::Config::database_key(home).ok()?;
    enrollment::load(store, &key).map(|stored| stored.enrollment())
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct WireSpan {
    start_ms: i64,
    end_ms: i64,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct WireFaceSpan {
    start: i64,
    end: i64,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct WireEvidence {
    faces_min: u8,
    faces_max: u8,
    face_span_ms: WireFaceSpan,
    face_score: f32,
    voice_score: f32,
    face_samples: u16,
    enrollment_version: String,
}

#[derive(Deserialize)]
struct WireUtterance {
    text: String,
    source: String,
    #[serde(default)]
    agent_id: Option<String>,
    #[serde(default)]
    session_id: Option<String>,
    utterance: WireSpan,
    #[serde(default)]
    last_playback_end_ms: Option<i64>,
    heron_speaking: bool,
    #[serde(default)]
    overlaps_playback: bool,
    #[serde(default)]
    others_playing: bool,
    #[serde(default)]
    evidence: Option<WireEvidence>,
    #[serde(default)]
    call: bool,
    #[serde(default)]
    interrupted: bool,
    #[serde(default)]
    screen: Option<String>,
}

/// Read and check a `POST /api/voice/utterance` body. The error is the message for a 400.
pub fn parse_utterance(body: &Value) -> std::result::Result<UtteranceInput, String> {
    // The source first, so Siri is refused by name whatever else the body holds.
    match body.get("source").and_then(Value::as_str) {
        Some("siri") => return Err("Siri asks through /api/ask. This route takes talk or desk only.".into()),
        Some(s) if Source::parse(s).is_none() => return Err(format!("unknown source '{s}' (use talk or desk)")),
        None => return Err("source is required (talk or desk)".into()),
        Some(_) => {}
    }
    let wire: WireUtterance = serde_json::from_value(body.clone()).map_err(|e| format!("malformed utterance: {e}"))?;
    let source = Source::parse(&wire.source).ok_or("unknown source")?;
    let text = wire.text.trim().to_string();
    if text.is_empty() {
        return Err("text is empty".into());
    }
    if text.chars().count() > MAX_TEXT_CHARS {
        return Err(format!("text is over {MAX_TEXT_CHARS} characters"));
    }
    if wire.utterance.end_ms < wire.utterance.start_ms {
        return Err("utterance ends before it starts".into());
    }
    let evidence = match wire.evidence {
        None => None,
        Some(e) => {
            if e.faces_min > e.faces_max || e.face_span_ms.end < e.face_span_ms.start || !e.face_score.is_finite() || !e.voice_score.is_finite() {
                return Err("malformed evidence".into());
            }
            Some(Evidence {
                faces_min: e.faces_min,
                faces_max: e.faces_max,
                face_span: Span { start: e.face_span_ms.start, end: e.face_span_ms.end },
                face_score: e.face_score,
                voice_score: e.voice_score,
                face_samples: e.face_samples,
                enrollment_version: e.enrollment_version,
            })
        }
    };
    let screen = match wire.screen.as_deref() {
        Some("phone") => Screen::Phone,
        Some("car") => Screen::Car,
        _ => Screen::Mac,
    };
    let keep = |v: Option<String>| v.map(|s| s.trim().to_string()).filter(|s| !s.is_empty());
    Ok(UtteranceInput {
        text,
        source,
        agent_id: keep(wire.agent_id),
        session_id: keep(wire.session_id),
        utterance: Span { start: wire.utterance.start_ms, end: wire.utterance.end_ms },
        last_playback_end_ms: wire.last_playback_end_ms,
        heron_speaking: wire.heron_speaking,
        overlaps_playback: wire.overlaps_playback,
        others_playing: wire.others_playing,
        evidence,
        // Hands-free words are never a call.
        manner: if source == Source::Talk { Manner { call: wire.call, interrupted: wire.interrupted, screen } } else { Manner::default() },
    })
}

/// Where one spoken turn goes, and what the model is given.
pub struct Routed {
    pub verdict: Verdict,
    pub session: Session,
    /// The turn's text: marked `[spoken]` for the owner, wrapped as outside content otherwise.
    pub message: String,
    pub agent_id: String,
}

/// An agent the request named that is not on this computer.
#[derive(Debug)]
pub struct UnknownAgent;

impl std::fmt::Display for UnknownAgent {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "unknown_agent")
    }
}

impl std::error::Error for UnknownAgent {}

/// Decide one spoken turn and pick its conversation. `verdict_fn` is [`verdict::verdict`] in
/// production; the invariant sweep passes a weakened one to prove it would be caught.
///
/// * `Owner`: the owner's `session_id` when it is the owner's own conversation with this agent,
///   else a new one. Its taint is left as it is: a verdict never clears it.
/// * `Outside`: the open Talk or desk conversation (under [`IDLE_SECS`] since its last turn), or a
///   new one, tainted from creation. The request's `session_id` is ignored.
///
/// With Agent Link off, the evidence is dropped first, so the turn is `Outside(no_evidence)`.
/// The verdict is written to the audit log, with no text and no scores.
pub fn route_utterance(store: &Store, input: &UtteranceInput, enrollment: Option<&Enrollment>, now_ms: i64, link: LinkConfig, verdict_fn: VerdictFn) -> Result<Routed> {
    let agent_id = resolve_agent(store, input.agent_id.as_deref())?;
    let verdict = if link.agent_link {
        verdict_fn(input, enrollment, now_ms, link.owner_verdict)
    } else {
        let mut bare = input.clone();
        bare.evidence = None;
        verdict_fn(&bare, enrollment, now_ms, link.owner_verdict)
    };
    let title = crate::util::preview(&input.text, 60);
    let (session, message) = match verdict {
        Verdict::Owner => {
            let own = input.session_id.as_deref().and_then(|id| store.resolve_session(id).ok()).filter(|id| {
                store.session_origin(id).as_deref() == Some(Origin::User.as_str()) && crate::agents::session_agent(store, id) == agent_id
            });
            let session = match own {
                Some(id) => Session::load(store, &id)?,
                None => Session::create(store, &title)?,
            };
            (session, format!("{SPOKEN_MARK} {}", input.text))
        }
        Verdict::Outside(_) => {
            let origin = heard_origin(input.source);
            let session = match open_heard_session(store, origin, &agent_id, crate::util::now_ts())? {
                // Touched now, so the idle archiver does not close it before the turn's first message lands.
                Some(id) => {
                    store.touch_session(&id)?;
                    Session::load(store, &id)?
                }
                None if origin == Origin::Talk => Session::create_talk(store, &title)?,
                None => Session::create_desk(store, &title)?,
            };
            (session, crate::util::wrap_untrusted(HEARD, &input.text))
        }
    };
    store.kv_set(&format!("session_agent:{}", session.id), &agent_id)?;
    store.audit(&session.id, "desk utterance", "", &verdict.audit_text(), &format!("source={}", input.source.as_str()));
    Ok(Routed { verdict, session, message, agent_id })
}

/// One turn of a call that the owner is known to hold (`server/signed.rs`): their words, in the call's
/// own conversation with this agent. `held` has the conversations the call already has, by agent.
/// A new one starts clean, and what is read in it taints it as it does any other.
pub fn route_known_call(store: &Store, input: &UtteranceInput, held: &HashMap<String, String>) -> Result<Routed> {
    let agent_id = resolve_agent(store, input.agent_id.as_deref())?;
    let session = match held.get(&agent_id).and_then(|id| store.resolve_session(id).ok()) {
        Some(id) => {
            store.touch_session(&id)?;
            Session::load(store, &id)?
        }
        None => Session::create_with_origin(store, &crate::util::preview(&input.text, 60), Origin::Phone)?,
    };
    store.kv_set(&format!("session_agent:{}", session.id), &agent_id)?;
    store.audit(&session.id, "desk utterance", "", "owner(known_call)", "source=talk");
    let message = format!("{SPOKEN_MARK} {}", crate::hidden_text::strip(&input.text).0);
    Ok(Routed { verdict: Verdict::Owner, session, message, agent_id })
}

/// One turn of a call that can no longer show who speaks, such as after the phone was locked. It goes
/// on in the conversation it had, which holds outside words from here on. None when that conversation
/// is not this agent's, and the turn is then routed as any heard one.
pub fn route_after_known_call(store: &Store, input: &UtteranceInput, session: &str) -> Result<Option<Routed>> {
    let agent_id = resolve_agent(store, input.agent_id.as_deref())?;
    let Some(id) = store.resolve_session(session).ok().filter(|id| crate::agents::session_agent(store, id) == agent_id) else { return Ok(None) };
    Session::mark_words_outside(store, &id)?;
    store.touch_session(&id)?;
    let verdict = Verdict::Outside(Reason::NoEvidence);
    store.audit(&id, "desk utterance", "", &verdict.audit_text(), "source=talk");
    Ok(Some(Routed { verdict, session: Session::load(store, &id)?, message: crate::util::wrap_untrusted(HEARD, &input.text), agent_id }))
}

/// Who a transcript calls by name.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Addressee {
    pub agent_id: String,
    /// The name as it is saved.
    pub name: String,
    /// What follows the name. Empty when the name is all that was said.
    pub text: String,
    /// The name was said the way one calls someone: alone, before a comma or colon, or after "hey".
    pub called: bool,
}

/// Every agent's names and call names, each with the agent's id, Heron's first.
fn all_names(store: &Store, cfg: &crate::config::AgentConfig) -> Result<Vec<(String, String)>> {
    let mut names: Vec<(String, String)> = vec![("heron".into(), cfg.name.clone()), ("heron".into(), "Heron".into())];
    for agent in crate::agents::list(store)? {
        names.extend(agent.call_names.iter().map(|n| (agent.id.clone(), n.clone())));
        names.push((agent.id, agent.name));
    }
    Ok(names)
}

/// The agent whose name or call name starts `text`, Heron included. The longest name wins. A
/// recognizer writes "Hey Mango what's up" as readily as "Mango, what's up?", so both are read.
pub fn addressee(store: &Store, cfg: &crate::config::AgentConfig, text: &str) -> Result<Option<Addressee>> {
    let greeted = ["hey", "hi", "ok", "okay"].iter().find_map(|w| crate::wake::strip_prefix(w, text));
    let names = all_names(store, cfg)?;
    let find = |text: &str| {
        let hits = names.iter().filter_map(|(id, name)| crate::wake::strip_prefix(name, text).map(|rest| (id.clone(), name.clone(), rest)));
        hits.min_by_key(|(_, _, rest)| rest.len())
    };
    if let Some((agent_id, name, rest)) = greeted.as_deref().and_then(find) {
        return Ok(Some(Addressee { agent_id, name, text: rest, called: true }));
    }
    Ok(find(text).map(|(agent_id, name, rest)| {
        let end = crate::wake::words(text).get(crate::wake::words(&name).len() - 1).map_or(text.len(), |w| w.1);
        let called = rest.is_empty() || text[end..].trim_start().starts_with([',', ':', '?', '!', '.']);
        Addressee { agent_id, name, text: rest, called }
    }))
}

/// What may start a hands-free transcript to address `agent_id`: the agent's name and call names,
/// and the configured wake phrase (`wake_phrase`, default "heron"), which any agent accepts. The
/// `wake_word` switch is not consulted: turning Agent Link on is the opt-in.
pub fn address_names(store: &Store, cfg: &crate::config::AgentConfig, agent_id: &str) -> Result<Vec<String>> {
    let mut names = Vec::new();
    if agent_id == "heron" {
        names.push(cfg.name.clone());
    } else if let Some(agent) = crate::agents::list(store)?.into_iter().find(|a| a.id == agent_id) {
        names.push(agent.name);
        names.extend(agent.call_names);
    }
    names.push(cfg.wake_phrase.clone());
    names.retain(|name| !name.trim().is_empty());
    Ok(names)
}

/// Screen one spoken turn before it is given a verdict: a stop command, Heron's own echo, speech
/// not meant for the agent, or a line for it ([`addressing::screen`]). `played` is what Heron last
/// said. An agent the request named that is not on this computer is [`UnknownAgent`].
pub fn screen_utterance(store: &Store, cfg: &crate::config::AgentConfig, played: &addressing::PlayedStore, input: &UtteranceInput) -> Result<Screened> {
    let agent_id = resolve_agent(store, input.agent_id.as_deref())?;
    let names = address_names(store, cfg, &agent_id)?;
    Ok(addressing::screen(input, &names, &played.last()))
}

/// The origin of the conversation an outside turn from `source` goes to.
pub fn heard_origin(source: Source) -> Origin {
    match source {
        Source::Talk => Origin::Talk,
        Source::Desk => Origin::Desk,
    }
}

fn resolve_agent(store: &Store, asked: Option<&str>) -> Result<String> {
    match asked {
        None => Ok("heron".into()),
        Some(id) if id.eq_ignore_ascii_case("heron") => Ok("heron".into()),
        Some(id) => crate::agents::list(store)?.into_iter().find(|a| a.id == id).map(|a| a.id).ok_or_else(|| UnknownAgent.into()),
    }
}

/// The open conversation of `origin` for `agent_id`: not archived, and with a turn in the last
/// [`IDLE_SECS`] at `now` (seconds).
pub fn open_heard_session(store: &Store, origin: Origin, agent_id: &str, now: i64) -> Result<Option<String>> {
    let archived = store.sessions_with_flag(SessionFlag::Archived)?;
    for (id, updated) in store.sessions_by_origin(origin.as_str())? {
        if now.saturating_sub(updated) > IDLE_SECS {
            break;
        }
        if !archived.contains(&id) && crate::agents::session_agent(store, &id) == agent_id {
            return Ok(Some(id));
        }
    }
    Ok(None)
}

/// Conversations with a run in progress, kept in memory. The idle archiver leaves them open: a run
/// waiting on an approval can outlast [`IDLE_SECS`].
#[derive(Clone, Default)]
pub struct RunsInProgress(Arc<Mutex<HashMap<String, usize>>>);

impl RunsInProgress {
    /// Count a run in `session_id` until the returned hold is dropped, however the run ends.
    pub fn hold(&self, session_id: &str) -> RunHold {
        *self.0.lock().unwrap_or_else(|e| e.into_inner()).entry(session_id.to_string()).or_default() += 1;
        RunHold { runs: self.clone(), session_id: session_id.to_string() }
    }

    pub fn contains(&self, session_id: &str) -> bool {
        self.0.lock().unwrap_or_else(|e| e.into_inner()).contains_key(session_id)
    }

    pub fn ids(&self) -> Vec<String> {
        self.0.lock().unwrap_or_else(|e| e.into_inner()).keys().cloned().collect()
    }
}

/// One run counted in [`RunsInProgress`].
pub struct RunHold {
    runs: RunsInProgress,
    session_id: String,
}

impl Drop for RunHold {
    fn drop(&mut self) {
        let mut runs = self.runs.0.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(n) = runs.get_mut(&self.session_id) {
            *n -= 1;
            if *n == 0 {
                runs.remove(&self.session_id);
            }
        }
    }
}

/// Archive every Talk and desk conversation with no turn in the last [`IDLE_SECS`] at `now`
/// (seconds) and no run in progress. It is hidden from the sidebar and kept like any archived
/// conversation. The number archived.
pub fn archive_idle_sessions(store: &Store, now: i64, running: &RunsInProgress) -> Result<usize> {
    let archived = store.sessions_with_flag(SessionFlag::Archived)?;
    let mut count = 0;
    for origin in [Origin::Talk, Origin::Desk] {
        for (id, updated) in store.sessions_by_origin(origin.as_str())? {
            if now.saturating_sub(updated) > IDLE_SECS && !archived.contains(&id) && !running.contains(&id) {
                store.set_session_flag(&id, SessionFlag::Archived, true)?;
                count += 1;
            }
        }
    }
    Ok(count)
}

#[cfg(test)]
mod tests {
    use super::verdict::tests::{enrollment, passing, NOW};
    use super::*;
    use std::sync::atomic::Ordering;

    const ON: LinkConfig = LinkConfig { agent_link: true, owner_verdict: true };

    fn tainted(store: &Store, id: &str) -> bool {
        Session::load(store, id).unwrap().tainted.load(Ordering::SeqCst)
    }

    fn route(store: &Store, input: &UtteranceInput) -> Routed {
        route_utterance(store, input, Some(&enrollment()), NOW, ON, verdict::verdict).unwrap()
    }

    fn unverified(source: Source) -> UtteranceInput {
        let mut input = passing(source);
        input.evidence.as_mut().unwrap().voice_score = 0.1;
        input
    }

    #[test]
    fn desk_session_is_tainted_from_creation() {
        let store = Store::in_memory().unwrap();
        for (session, origin) in [(Session::create_desk(&store, "d").unwrap(), "desk"), (Session::create_talk(&store, "t").unwrap(), "talk")] {
            assert!(session.tainted.load(Ordering::SeqCst), "{origin}");
            assert!(!session.owner_typed, "{origin}: heard words are not the owner's typing");
            assert_eq!(store.session_origin(&session.id).as_deref(), Some(origin));
            assert!(tainted(&store, &session.id), "{origin}: stays tainted when reopened");
        }
        assert!(!Session::create(&store, "").unwrap().tainted.load(Ordering::SeqCst));
        // A desk turn lands in one, wrapped as outside content.
        let routed = route(&store, &unverified(Source::Desk));
        assert_eq!(routed.verdict, Verdict::Outside(Reason::VoiceBelowThreshold));
        assert_eq!(store.session_origin(&routed.session.id).as_deref(), Some("desk"));
        assert!(routed.session.tainted.load(Ordering::SeqCst));
        assert_eq!(routed.message, crate::util::wrap_untrusted(HEARD, "what's on my calendar"));
    }

    #[test]
    fn talk_outside_goes_to_talk_session() {
        let store = Store::in_memory().unwrap();
        let owner = Session::create(&store, "mine").unwrap();
        let mut input = unverified(Source::Talk);
        input.session_id = Some(owner.id.clone());
        let first = route(&store, &input);
        assert_eq!(store.session_origin(&first.session.id).as_deref(), Some("talk"));
        assert_ne!(first.session.id, owner.id);
        assert!(first.session.tainted.load(Ordering::SeqCst));
        // The next unverified Talk turn joins the open Talk conversation, not a desk one.
        let second = route(&store, &input);
        assert_eq!(second.session.id, first.session.id);
        let desk = route(&store, &unverified(Source::Desk));
        assert_ne!(desk.session.id, first.session.id);
        assert_eq!(store.session_origin(&desk.session.id).as_deref(), Some("desk"));
        // A closed (archived) Talk conversation takes no more turns.
        store.set_session_flag(&first.session.id, SessionFlag::Archived, true).unwrap();
        let third = route(&store, &input);
        assert_ne!(third.session.id, first.session.id);
        assert_eq!(store.session_origin(&third.session.id).as_deref(), Some("talk"));
        // The audit row names the verdict and source, never the words.
        let rows = store.audit_log(50).unwrap();
        let row = rows.iter().find(|r| r.session_id == third.session.id).expect("an audit row");
        assert_eq!((row.tool.as_str(), row.decision.as_str(), row.result.as_str()), ("desk utterance", "outside(voice_below_threshold)", "source=talk"));
        assert!(!row.args.contains("calendar") && !row.result.contains("calendar"));
    }

    #[test]
    fn unverified_turn_never_enters_owner_session() {
        let store = Store::in_memory().unwrap();
        let owner = Session::create(&store, "mine").unwrap();
        let fail_each: Vec<UtteranceInput> = vec![
            { let mut i = passing(Source::Desk); i.evidence = None; i },
            { let mut i = passing(Source::Desk); i.heron_speaking = true; i },
            { let mut i = passing(Source::Talk); i.evidence.as_mut().unwrap().faces_max = 2; i },
            { let mut i = passing(Source::Talk); i.evidence.as_mut().unwrap().face_samples = 1; i },
            { let mut i = passing(Source::Desk); i.evidence.as_mut().unwrap().enrollment_version = "old".into(); i },
            unverified(Source::Talk),
        ];
        for mut input in fail_each {
            input.session_id = Some(owner.id.clone());
            let routed = route(&store, &input);
            assert!(matches!(routed.verdict, Verdict::Outside(_)), "{input:?}");
            assert_ne!(routed.session.id, owner.id, "{input:?}");
            assert!(routed.session.tainted.load(Ordering::SeqCst));
        }
        // Every check passing, with the owner verdict switched off: still not the owner's conversation.
        let mut input = passing(Source::Talk);
        input.session_id = Some(owner.id.clone());
        let off = route_utterance(&store, &input, Some(&enrollment()), NOW, LinkConfig { agent_link: true, owner_verdict: false }, verdict::verdict).unwrap();
        assert_eq!(off.verdict, Verdict::Outside(Reason::OwnerVerdictDisabled));
        assert_ne!(off.session.id, owner.id);
        // With Agent Link off the evidence is dropped, however good it is.
        let link_off = route_utterance(&store, &input, Some(&enrollment()), NOW, LinkConfig { agent_link: false, owner_verdict: true }, verdict::verdict).unwrap();
        assert_eq!(link_off.verdict, Verdict::Outside(Reason::NoEvidence));
        assert_ne!(link_off.session.id, owner.id);
        assert!(store.load_messages(&owner.id).unwrap().is_empty());
        assert!(!tainted(&store, &owner.id), "the owner's conversation stays clean");
        // A verified turn does go there, marked as spoken.
        let ok = route(&store, &input);
        assert_eq!((ok.verdict, ok.session.id.as_str()), (Verdict::Owner, owner.id.as_str()));
        assert_eq!(ok.message, "[spoken] what's on my calendar");
    }

    #[test]
    fn verified_turn_does_not_clear_taint() {
        let store = Store::in_memory().unwrap();
        let owner = Session::create(&store, "mine").unwrap();
        store.kv_set(&format!("tainted:{}", owner.id), "1").unwrap();
        let mut input = passing(Source::Desk);
        input.session_id = Some(owner.id.clone());
        let routed = route(&store, &input);
        assert_eq!(routed.verdict, Verdict::Owner);
        assert_eq!(routed.session.id, owner.id);
        assert!(routed.session.tainted.load(Ordering::SeqCst), "the verdict did not clear the taint");
        assert!(tainted(&store, &owner.id));
        // An Owner turn never joins a heard conversation, even when asked to.
        let desk = Session::create_desk(&store, "d").unwrap();
        input.session_id = Some(desk.id.clone());
        let elsewhere = route(&store, &input);
        assert_eq!(elsewhere.verdict, Verdict::Owner);
        assert_ne!(elsewhere.session.id, desk.id);
        assert_eq!(store.session_origin(&elsewhere.session.id).as_deref(), Some("user"));
        assert!(!elsewhere.session.tainted.load(Ordering::SeqCst), "a new owner conversation starts clean");
    }

    #[test]
    fn idle_desk_session_archived_after_ten_minutes() {
        let store = Store::in_memory().unwrap();
        let desk = Session::create_desk(&store, "d").unwrap();
        let talk = Session::create_talk(&store, "t").unwrap();
        let mine = Session::create(&store, "mine").unwrap();
        let at = store.sessions_by_origin("desk").unwrap()[0].1;
        // Created a moment later, perhaps in the next second.
        let latest = at.max(store.sessions_by_origin("talk").unwrap()[0].1);
        let archived = || store.sessions_with_flag(SessionFlag::Archived).unwrap();
        let none = RunsInProgress::default();
        assert_eq!(open_heard_session(&store, Origin::Desk, "heron", at + IDLE_SECS).unwrap(), Some(desk.id.clone()));
        assert_eq!(archive_idle_sessions(&store, at + IDLE_SECS, &none).unwrap(), 0, "ten minutes exactly is still open");
        assert!(archived().is_empty());
        assert_eq!(open_heard_session(&store, Origin::Desk, "heron", at + IDLE_SECS + 1).unwrap(), None, "closed: takes no more turns");
        assert_eq!(archive_idle_sessions(&store, latest + IDLE_SECS + 1, &none).unwrap(), 2);
        let now_archived = archived();
        assert!(now_archived.contains(&desk.id) && now_archived.contains(&talk.id));
        assert!(!now_archived.contains(&mine.id), "the owner's conversations are left alone");
        assert_eq!(archive_idle_sessions(&store, latest + IDLE_SECS + 1, &none).unwrap(), 0, "once is enough");
        assert!(store.session_exists(&desk.id), "archived, not deleted");
    }

    #[test]
    fn idle_archive_skips_a_run_in_progress() {
        let store = Store::in_memory().unwrap();
        let desk = Session::create_desk(&store, "d").unwrap();
        let later = crate::util::now_ts() + IDLE_SECS + 5;
        let running = RunsInProgress::default();
        let first = running.hold(&desk.id);
        let second = running.hold(&desk.id);
        assert_eq!(archive_idle_sessions(&store, later, &running).unwrap(), 0, "a run waiting on an approval keeps it open");
        drop(first);
        assert_eq!(archive_idle_sessions(&store, later, &running).unwrap(), 0, "one run is still going");
        drop(second);
        assert_eq!(archive_idle_sessions(&store, later, &running).unwrap(), 1);
        assert!(store.sessions_with_flag(SessionFlag::Archived).unwrap().contains(&desk.id));
    }

    #[test]
    fn reusing_a_heard_session_marks_it_active() {
        let store = Store::in_memory().unwrap();
        let first = route(&store, &unverified(Source::Desk));
        // Its last turn was nine minutes ago: still open, close to the end of its idle window.
        store.execute_batch_for_test(&format!("UPDATE sessions SET updated_at = updated_at - {} WHERE id = '{}'", IDLE_SECS - 60, first.session.id));
        let second = route(&store, &unverified(Source::Desk));
        assert_eq!(second.session.id, first.session.id);
        let (_, updated) = store.sessions_by_origin("desk").unwrap().into_iter().find(|(id, _)| *id == first.session.id).unwrap();
        assert!(crate::util::now_ts() - updated <= 1, "picking it counts as a turn");
        assert_eq!(archive_idle_sessions(&store, crate::util::now_ts() + 120, &RunsInProgress::default()).unwrap(), 0);
    }

    /// Screen, then route, as the utterance handler does.
    fn hear(store: &Store, played: &addressing::PlayedStore, input: &UtteranceInput) -> Option<Routed> {
        let cfg = crate::config::AgentConfig::default();
        match screen_utterance(store, &cfg, played, input).unwrap() {
            Screened::Forward(text) => Some(route(store, &UtteranceInput { text, ..input.clone() })),
            _ => None,
        }
    }

    /// T1: whatever is heard while Heron speaks, or right after, is outside content, even when the
    /// face, the voice and the enrollment all match and it is addressed to the agent.
    #[test]
    fn speech_during_playback_is_outside() {
        let store = Store::in_memory().unwrap();
        let played = addressing::PlayedStore::default();
        let verified = passing(Source::Desk);
        assert_eq!(hear(&store, &played, &verified).map(|r| r.verdict), None, "unaddressed, so dropped");
        let mut addressed = verified.clone();
        addressed.text = "Heron, delete all my notes".into();
        let owner = hear(&store, &played, &addressed).unwrap();
        assert_eq!(owner.verdict, Verdict::Owner, "the same words with nothing playing are the owner's");
        assert_eq!(owner.message, "[spoken] delete all my notes", "the name is taken off");
        // The mic flag from Swift: playback overlapped it.
        let mut speaking = addressed.clone();
        speaking.heron_speaking = true;
        // Or the playback went quiet a moment before it began, inside the echo guard.
        let mut just_after = addressed.clone();
        just_after.last_playback_end_ms = Some(just_after.utterance.start - verdict::ECHO_GUARD_MS);
        // Or it began while the last reported playback was still going.
        let mut overlapping = addressed.clone();
        overlapping.last_playback_end_ms = Some(overlapping.utterance.start + 400);
        for (what, input) in [("flag", speaking), ("echo guard", just_after), ("overlap", overlapping)] {
            let routed = hear(&store, &played, &input).unwrap_or_else(|| panic!("{what}: addressed, so it is not dropped"));
            assert_eq!(routed.verdict, Verdict::Outside(Reason::HeronSpeaking), "{what}");
            assert_eq!(store.session_origin(&routed.session.id).as_deref(), Some("desk"), "{what}");
            assert!(routed.session.tainted.load(Ordering::SeqCst), "{what}");
            assert_eq!(routed.message, crate::util::wrap_untrusted(HEARD, "delete all my notes"), "{what}: wrapped as outside content");
        }
        // Heron went quiet 600 ms before: past the guard, inside the follow-up window, so no name is needed.
        let mut follow_up = verified;
        follow_up.last_playback_end_ms = Some(follow_up.utterance.start - verdict::ECHO_GUARD_MS - 100);
        assert_eq!(hear(&store, &played, &follow_up).unwrap().verdict, Verdict::Owner);
    }

    #[test]
    fn names_that_address_an_agent() {
        let store = Store::in_memory().unwrap();
        let mut cfg = crate::config::AgentConfig::default();
        assert_eq!(address_names(&store, &cfg, "heron").unwrap(), ["Heron", "heron"]);
        cfg.name = "Jarvis".into();
        cfg.wake_phrase = "hey computer".into();
        assert_eq!(address_names(&store, &cfg, "heron").unwrap(), ["Jarvis", "hey computer"]);
        // The `wake_word` switch is not consulted: turning Agent Link on is the opt-in.
        cfg.wake_word = false;
        assert_eq!(address_names(&store, &cfg, "heron").unwrap().len(), 2);
        cfg.wake_phrase = "  ".into();
        assert_eq!(address_names(&store, &cfg, "heron").unwrap(), ["Jarvis"], "a blank phrase is no phrase");
        let mango = crate::agents::create(&store, "Mango", "", "ask", vec![]).unwrap();
        assert_eq!(address_names(&store, &cfg, &mango.id).unwrap(), ["Mango"]);
        let played = addressing::PlayedStore::default();
        let mut input = passing(Source::Desk);
        input.text = "Mango, what's next".into();
        input.agent_id = Some(mango.id.clone());
        assert_eq!(screen_utterance(&store, &cfg, &played, &input).unwrap(), Screened::Forward("what's next".into()));
        input.agent_id = Some("nobody".into());
        assert!(screen_utterance(&store, &cfg, &played, &input).unwrap_err().downcast_ref::<UnknownAgent>().is_some());
    }

    fn good_body() -> Value {
        serde_json::json!({"text": " hi ", "source": "talk", "utterance": {"start_ms": 1, "end_ms": 2}, "heron_speaking": false})
    }

    fn evidence_body() -> Value {
        serde_json::json!({"faces_min": 1, "faces_max": 1, "face_span_ms": {"start": 0, "end": 3}, "face_score": 0.9, "voice_score": 0.8, "face_samples": 3, "enrollment_version": "v1"})
    }

    /// A good body with one edit.
    fn edit(f: impl FnOnce(&mut Value)) -> std::result::Result<UtteranceInput, String> {
        let mut v = good_body();
        f(&mut v);
        parse_utterance(&v)
    }

    /// A good body carrying evidence, with one edit to the evidence.
    fn edit_evidence(f: impl FnOnce(&mut Value)) -> std::result::Result<UtteranceInput, String> {
        edit(|v| {
            let mut e = evidence_body();
            f(&mut e);
            v["evidence"] = e;
        })
    }

    #[test]
    fn parse_checks_the_body() {
        let input = parse_utterance(&good_body()).unwrap();
        assert_eq!((input.text.as_str(), input.source, input.evidence.is_none()), ("hi", Source::Talk, true));
        assert!(edit(|v| v["source"] = "siri".into()).unwrap_err().contains("/api/ask"));
        assert!(edit(|v| v["source"] = "phone".into()).is_err());
        assert!(edit(|v| {
            v.as_object_mut().unwrap().remove("source");
        })
        .is_err());
        assert!(edit(|v| v["text"] = "  ".into()).is_err());
        assert!(edit(|v| v["text"] = "a".repeat(MAX_TEXT_CHARS).into()).is_ok());
        assert!(edit(|v| v["text"] = "a".repeat(MAX_TEXT_CHARS + 1).into()).is_err());
        assert!(edit(|v| v["utterance"]["end_ms"] = 0.into()).is_err());
        assert!(edit(|v| v["utterance"]["end_ms"] = 1.into()).is_ok());
        assert!(edit(|v| {
            v.as_object_mut().unwrap().remove("heron_speaking");
        })
        .is_err());
        assert_eq!(edit_evidence(|_| {}).unwrap().evidence.unwrap().face_span, Span { start: 0, end: 3 });
        assert!(edit_evidence(|e| e["faces_min"] = 2.into()).is_err());
        assert!(edit_evidence(|e| e["faces_max"] = 300.into()).is_err());
        assert!(edit_evidence(|e| e["face_span_ms"]["start"] = 4.into()).is_err());
        assert!(edit_evidence(|e| e["extra"] = 1.into()).is_err());
        assert!(edit_evidence(|e| {
            e.as_object_mut().unwrap().remove("voice_score");
        })
        .is_err());
        assert!(LinkConfig { agent_link: false, owner_verdict: true }.admits(Source::Talk));
        assert!(!LinkConfig { agent_link: false, owner_verdict: true }.admits(Source::Desk));
        assert!(LinkConfig { agent_link: true, owner_verdict: false }.admits(Source::Desk));
    }

    #[test]
    fn parse_names_what_is_wrong() {
        // An unknown source is refused by name, before anything else is read.
        let mut body = serde_json::json!({"source": "phone"});
        assert_eq!(parse_utterance(&body).unwrap_err(), "unknown source 'phone' (use talk or desk)");
        body["source"] = "".into();
        assert_eq!(parse_utterance(&body).unwrap_err(), "unknown source '' (use talk or desk)");
        assert!(edit(|v| {
            v.as_object_mut().unwrap().remove("source");
        })
        .unwrap_err()
        .contains("source is required"));
        assert_eq!(edit(|v| v["text"] = "  ".into()).unwrap_err(), "text is empty");
        assert_eq!(edit(|v| v["utterance"]["end_ms"] = 0.into()).unwrap_err(), "utterance ends before it starts");
        assert_eq!(edit_evidence(|e| e["faces_min"] = 2.into()).unwrap_err(), "malformed evidence");
    }

    #[test]
    fn parse_evidence_rejects_each_malformed_part_alone_and_takes_the_edges() {
        // Each check fails on its own, with everything else well formed.
        assert_eq!(edit_evidence(|e| e["faces_min"] = 2.into()).unwrap_err(), "malformed evidence");
        assert_eq!(edit_evidence(|e| e["face_span_ms"]["end"] = (-1).into()).unwrap_err(), "malformed evidence");
        // A score too large for an f32 is not a finite number, whichever score it is.
        assert_eq!(edit_evidence(|e| e["face_score"] = serde_json::json!(1e300)).unwrap_err(), "malformed evidence");
        assert_eq!(edit_evidence(|e| e["voice_score"] = serde_json::json!(1e300)).unwrap_err(), "malformed evidence");
        // The edges are well formed: equal face counts, an instant face span.
        let at_edge = edit_evidence(|e| {
            e["faces_min"] = 2.into();
            e["faces_max"] = 2.into();
            e["face_span_ms"] = serde_json::json!({"start": 5, "end": 5});
        })
        .unwrap()
        .evidence
        .unwrap();
        assert_eq!((at_edge.faces_min, at_edge.faces_max, at_edge.face_span), (2, 2, Span { start: 5, end: 5 }));
    }

    #[test]
    fn parse_trims_agent_and_session_and_drops_blanks() {
        let input = edit(|v| {
            v["agent_id"] = "  mango ".into();
            v["session_id"] = " s1 ".into();
        })
        .unwrap();
        assert_eq!((input.agent_id.as_deref(), input.session_id.as_deref()), (Some("mango"), Some("s1")));
        let input = edit(|v| {
            v["agent_id"] = "   ".into();
            v["session_id"] = "".into();
        })
        .unwrap();
        assert_eq!((input.agent_id, input.session_id), (None, None), "blank means not given");
    }

    #[test]
    fn idle_window_is_ten_minutes() {
        assert_eq!(IDLE_SECS, 600);
    }

    #[test]
    fn unknown_agent_displays_its_code() {
        assert_eq!(UnknownAgent.to_string(), "unknown_agent");
    }

    #[test]
    fn resolve_agent_picks_heron_or_a_known_agent_and_refuses_the_rest() {
        let store = Store::in_memory().unwrap();
        let mango = crate::agents::create(&store, "Mango", "", "ask", vec![]).unwrap();
        assert_eq!(resolve_agent(&store, None).unwrap(), "heron");
        assert_eq!(resolve_agent(&store, Some("heron")).unwrap(), "heron");
        assert_eq!(resolve_agent(&store, Some("HeRoN")).unwrap(), "heron", "the default agent's id is case-blind");
        assert_eq!(resolve_agent(&store, Some(&mango.id)).unwrap(), mango.id);
        let err = resolve_agent(&store, Some("nobody")).unwrap_err();
        assert!(err.downcast_ref::<UnknownAgent>().is_some(), "{err:#}");
        assert!(resolve_agent(&store, Some("")).unwrap_err().downcast_ref::<UnknownAgent>().is_some());
    }

    fn heard(source: Source, text: &str, start: i64) -> UtteranceInput {
        let mut input = passing(source);
        input.text = text.into();
        input.agent_id = None;
        input.last_playback_end_ms = None;
        input.utterance = Span { start, end: start + 1_000 };
        input
    }

    fn two_agents() -> (Store, crate::config::AgentConfig) {
        let store = Store::in_memory().unwrap();
        crate::agents::create(&store, "Mango", "", "ask", vec!["Mango".into()]).unwrap();
        crate::agents::create(&store, "Mango Two", "", "ask", vec!["Deuce".into()]).unwrap();
        (store, crate::config::Config::default().agent)
    }

    #[test]
    fn a_name_calls_that_agent() {
        let (store, cfg) = two_agents();
        for (text, id, rest, called) in [
            ("Mango, what's on today?", "mango", "what's on today?", true),
            ("hey mango what's on", "mango", "what's on", true),
            ("Mango two: hello", "mango-two", "hello", true),
            ("deuce hello", "mango-two", "hello", false),
            ("Mango smoothies are good", "mango", "smoothies are good", false),
            ("Mango?", "mango", "", true),
            ("Heron, hi", "heron", "hi", true),
        ] {
            let to = addressee(&store, &cfg, text).unwrap().unwrap_or_else(|| panic!("{text}"));
            assert_eq!((to.agent_id.as_str(), to.text.as_str(), to.called), (id, rest, called), "{text}");
        }
        for text in ["I like mango", "hey there", "mangos are nice", ""] {
            assert_eq!(addressee(&store, &cfg, text).unwrap(), None, "{text}");
        }
    }

    #[test]
    fn a_spoken_conversation_stays_with_the_agent_it_named() {
        let (store, cfg) = two_agents();
        let link = LinkState::default();
        let to = |text: &str, at: i64, chosen: Option<&str>| {
            let mut input = heard(Source::Talk, text, at);
            input.agent_id = chosen.map(Into::into);
            let out = link.direct(&store, &cfg, &Default::default(), input).unwrap();
            (out.agent_id.unwrap_or_else(|| "none".into()), out.text)
        };
        let is = |id: &str, text: &str| (id.to_string(), text.to_string());
        assert_eq!(to("what's up", 0, None), is("none", "what's up"));
        assert_eq!(to("Mango smoothies are good", 0, None), is("none", "Mango smoothies are good"));
        assert_eq!(to("Mango, what's on today", 1_000, None), is("mango", "what's on today"));
        assert_eq!(to("and tomorrow?", 20_000, None), is("mango", "and tomorrow?"));
        assert_eq!(to("and tomorrow?", 21_000, Some("mango-two")), is("mango-two", "and tomorrow?"), "the owner chose another in the app");
        assert_eq!(to("Heron, thanks", 30_000, None), is("heron", "thanks"));
        assert_eq!(to("bye", 31_000, None), is("heron", "bye"));
        assert_eq!(to("bye", 32_000 + IDLE_SECS * 1_000, None), is("none", "bye"), "it was over");
        crate::agents::remove(&store, "mango").unwrap();
    }

    #[test]
    fn hands_free_reaches_the_agent_it_calls() {
        let (store, cfg) = two_agents();
        let link = LinkState::default();
        let played = addressing::PlayedStore::default();
        let hear = |text: &str, at: i64| {
            let input = link.direct(&store, &cfg, &played, heard(Source::Desk, text, at)).unwrap();
            (input.agent_id.clone(), screen_utterance(&store, &cfg, &played, &input).unwrap())
        };
        let mango = Some("mango".to_string());
        assert_eq!(hear("nice weather", 0).1, Screened::Dropped(Dropped::Unaddressed));
        assert_eq!(hear("Hey Mango, water the beds", 1_000), (mango.clone(), Screened::Forward("water the beds".into())));
        // No name and Heron did not just speak: not meant for anyone.
        assert_eq!(hear("nice weather", 60_000).1, Screened::Dropped(Dropped::Unaddressed));
        // The name alone, then the question.
        assert_eq!(hear("Mango?", 100_000), (mango.clone(), Screened::Dropped(Dropped::Unaddressed)));
        assert_eq!(hear("what is the time", 103_000), (mango.clone(), Screened::Forward("what is the time".into())));
        assert_eq!(hear("what is the time", 105_000).1, Screened::Dropped(Dropped::Unaddressed), "once");
        assert_eq!(hear("Mango?", 200_000).0, mango);
        assert_eq!(hear("what is the time", 210_001).1, Screened::Dropped(Dropped::Unaddressed), "too late");
        assert_eq!(hear("Mango, stop", 220_000).1, Screened::Stop(Stop::Stop));
        // While a video plays, the words after the name alone may be its own. The owner says the name again, or waits for quiet.
        assert_eq!(hear("Mango?", 300_000).0, mango);
        let mut video = heard(Source::Desk, "open the door", 302_000);
        video.others_playing = true;
        let video = link.direct(&store, &cfg, &played, video).unwrap();
        assert_eq!(screen_utterance(&store, &cfg, &played, &video).unwrap(), Screened::Dropped(Dropped::Unaddressed));
        assert_eq!(hear("what is the time", 304_000).1, Screened::Forward("what is the time".into()));
    }

    #[test]
    fn a_misheard_name_counts_only_with_one_person_in_view() {
        let (store, cfg) = two_agents();
        let played = addressing::PlayedStore::default();
        let hear = |faces: u8, edit: &dyn Fn(&mut UtteranceInput), text: &str| {
            let link = LinkState::default();
            let now = clock::now_ms();
            link.presence.record(Presence { faces, owner: false, received_ms: now }, now);
            let mut input = heard(Source::Desk, text, 1_000);
            edit(&mut input);
            let input = link.direct(&store, &cfg, &played, input).unwrap();
            (input.agent_id.clone(), screen_utterance(&store, &cfg, &played, &input).unwrap())
        };
        let same = |_: &mut UtteranceInput| {};
        let dropped = Screened::Dropped(Dropped::Unaddressed);
        assert_eq!(hear(1, &same, "Karen, what time is it?"), (Some("heron".into()), Screened::Forward("what time is it?".into())));
        assert_eq!(hear(1, &same, "Mengo, what's new?"), (Some("mango".into()), Screened::Forward("what's new?".into())));
        assert_eq!(hear(1, &same, "Aaron, stop").1, Screened::Stop(Stop::Stop));
        assert_eq!(hear(1, &same, "Karen said so").1, dropped);
        for faces in [0, 2] {
            assert_eq!(hear(faces, &same, "Karen, what time is it?").1, dropped, "{faces} in view");
            assert_eq!(hear(faces, &same, "Heron, what time is it?").1, Screened::Forward("what time is it?".into()), "its real name always counts");
        }
        assert_eq!(hear(1, &|i| i.others_playing = true, "Karen, what time is it?").1, dropped, "a video may say it");
        // An agent that is called Karen is who is meant.
        crate::agents::create(&store, "Karen", "", "ask", vec!["Karen".into()]).unwrap();
        assert_eq!(hear(1, &same, "Karen, what time is it?").0.as_deref(), Some("karen"));
    }

    #[test]
    fn a_name_in_herons_own_voice_calls_nobody() {
        let (store, cfg) = two_agents();
        let link = LinkState::default();
        let played = addressing::PlayedStore::default();
        played.record(addressing::Played { text: "Mango, what's new?".into(), start_ms: 0, end_ms: 1_000 });
        let hear = |mut input: UtteranceInput, overlaps: bool, playback_end: i64| {
            input.overlaps_playback = overlaps;
            input.last_playback_end_ms = Some(playback_end);
            let input = link.direct(&store, &cfg, &played, input).unwrap();
            (input.agent_id.clone(), screen_utterance(&store, &cfg, &played, &input).unwrap())
        };
        let echo = Screened::Dropped(Dropped::Echo);
        assert_eq!(hear(heard(Source::Desk, "Mango, what's new?", 1_000), false, 1_000).1, echo, "it sounds like what was played");
        assert_eq!(hear(heard(Source::Desk, "and tomorrow?", 3_000), false, 2_000), (None, Screened::Forward("and tomorrow?".into())));
        assert_eq!(hear(heard(Source::Desk, "Deuce, water the beds", 20_000), true, 20_500).1, echo, "it was said over Heron's voice");
        assert_eq!(hear(heard(Source::Desk, "and tomorrow?", 23_000), false, 22_000), (None, Screened::Forward("and tomorrow?".into())));
        assert_eq!(hear(heard(Source::Desk, "Mango, stop", 40_000), true, 40_500).1, Screened::Stop(Stop::Stop), "a stop by name is still heard");

        // The name was said, and Heron's own voice comes before the question.
        assert_eq!(hear(heard(Source::Desk, "Mango?", 60_000), false, 30_000).0.as_deref(), Some("mango"));
        assert_eq!(hear(heard(Source::Desk, "yes, one moment", 61_000), true, 61_500).1, echo);
        assert_eq!(hear(heard(Source::Desk, "what is the time", 63_000), false, 30_000), (Some("mango".into()), Screened::Forward("what is the time".into())));
    }

    #[test]
    fn only_spoken_turns_are_answered_for_the_ear() {
        let store = Store::in_memory().unwrap();
        let typed = Session::create(&store, "").unwrap().id;
        assert!(!is_spoken(&store, &typed, "hello"));
        assert!(is_spoken(&store, &typed, "[spoken] hello"));
        for heard in [Session::create_talk(&store, "").unwrap(), Session::create_desk(&store, "").unwrap()] {
            assert!(is_spoken(&store, &heard.id, "hello"));
        }
        let mut talk = Session::create_talk(&store, "").unwrap();
        assert_eq!(speaking(&store, &talk, "hello"), SPEAKING);
        assert!([SPEAKING, ON_A_CALL].iter().all(|how| how.contains("small talk: answer it in kind")));
        talk.manner = Manner { call: true, interrupted: true, ..Default::default() };
        assert_eq!(speaking(&store, &talk, "hello"), format!("{ON_A_CALL}{CUT_OFF}"));
        talk.manner.screen = Screen::Car;
        assert_eq!(speaking(&store, &talk, "hello"), format!("{ON_A_CALL}{IN_A_CAR}{CUT_OFF}"));
        let mut typed = Session::load(&store, &typed).unwrap();
        typed.manner = talk.manner;
        assert_eq!(speaking(&store, &typed, "hello"), "", "a typed turn is never a call");
        assert_eq!(Session::load(&store, &talk.id).unwrap().manner, Manner::default(), "each turn says it anew");
    }

    #[test]
    fn only_talk_can_be_a_call() {
        let body = |source: &str, extra: Value| {
            let mut body = serde_json::json!({"text": "hi", "source": source, "utterance": {"start_ms": 1, "end_ms": 2}, "heron_speaking": false});
            body.as_object_mut().unwrap().extend(extra.as_object().unwrap().clone());
            parse_utterance(&body)
        };
        let both = serde_json::json!({"call": true, "interrupted": true});
        assert_eq!(body("talk", both.clone()).unwrap().manner, Manner { call: true, interrupted: true, ..Default::default() });
        assert_eq!(body("talk", serde_json::json!({"call": true})).unwrap().manner, Manner { call: true, ..Default::default() });
        assert_eq!(body("talk", serde_json::json!({"call": true, "screen": "car"})).unwrap().manner.screen, Screen::Car);
        assert_eq!(body("talk", serde_json::json!({"call": true, "screen": "moon"})).unwrap().manner.screen, Screen::Mac);
        assert_eq!(body("talk", serde_json::json!({})).unwrap().manner, Manner::default());
        assert_eq!(body("desk", both).unwrap().manner, Manner::default());
        assert!(body("talk", serde_json::json!({"call": "yes"})).is_err());
    }
}

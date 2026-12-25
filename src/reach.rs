//! What an agent may ask of the owner's iPhone: a look at the calendar, the reminders, a person the
//! owner picks, or roughly where the phone is; adding a reminder or an event; and proposing a job that
//! starts when the owner arrives somewhere or leaves.
//!
//! The phone decides. Each kind is off there until the owner switches it on, and this side is never told
//! which are on: it asks, and the phone answers or says no. Nothing is kept here, and the phone can be
//! asked only while its app is open. Only a conversation the owner takes part in may ask.

use crate::permissions::Effect;
use crate::tools::{arg_str, card, opt_str, schema, FnTool, ToolCtx};
use anyhow::{bail, Result};
use serde::Deserialize;
use serde_json::{json, Value};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::{Arc, LazyLock, Mutex};
use std::time::Duration;
use tokio::sync::mpsc;

pub const LOOK: &str = "phone_look";
pub const ADD: &str = "phone_add";
pub const PLACE_JOB: &str = "phone_place_job";
/// Every tool here, for the rules that keep them from work Heron starts by itself.
pub const TOOLS: [&str; 3] = [LOOK, ADD, PLACE_JOB];

/// How long the phone has to answer, or to say that it is asking its owner.
const ANSWER_IN: Duration = Duration::from_secs(15);
/// How long the owner has then.
const OWNER_IN: Duration = Duration::from_secs(180);
/// Said when the phone's answer is not known.
const MAYBE_ADDED: &str = "If you asked it to add something, it may have been added: have the owner look before you try again.";
/// The most text one answer may hold.
pub const MAX_ANSWER_CHARS: usize = 20_000;
const MAX_TEXT_CHARS: usize = 2_000;
const MAX_NAME_CHARS: usize = 80;

/// What a phone sends back.
#[derive(Debug, Deserialize)]
#[serde(tag = "state", rename_all = "lowercase")]
pub enum Answer {
    /// The owner is being asked on the phone. The answer follows.
    Asking,
    Done { text: String },
    No { why: Why },
}

/// Why the phone gave nothing. Its own words never reach the model as Heron's.
#[derive(Debug, Clone, Copy, PartialEq, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Why {
    /// The owner has this kind switched off, or just said no.
    Off,
    /// iOS doesn't let the app.
    Blocked,
    /// The place or the time could not be found.
    Unknown,
    /// Anything else, or a reason this Heron doesn't know.
    #[serde(other)]
    Failed,
}

impl Why {
    fn words(self) -> &'static str {
        match self {
            Why::Off => "The owner has not allowed this on the iPhone. Don't ask again now. They can switch it on in the iPhone app: Settings, then What Heron can reach. Go on without it, or ask them to tell you.",
            Why::Blocked => "iOS does not let the app do this. The owner can change that in the iPhone's own Settings, under the app's name.",
            Why::Unknown => "The iPhone could not find that place. Ask the owner for its address.",
            Why::Failed => "The iPhone could not do this. Nothing was added.",
        }
    }
}

struct Line {
    phone: String,
    number: u64,
    out: mpsc::UnboundedSender<Value>,
}

struct Waiting {
    number: u64,
    answer: mpsc::UnboundedSender<Answer>,
}

/// One core's open phones, in memory only.
#[derive(Default)]
pub struct Reach {
    /// The newest last.
    lines: Mutex<Vec<Line>>,
    waiting: Mutex<HashMap<String, Waiting>>,
    /// The phone each conversation is held on, while its last message came from one.
    held_on: Mutex<HashMap<String, String>>,
    count: std::sync::atomic::AtomicU64,
}

static ALL: LazyLock<Mutex<HashMap<PathBuf, Arc<Reach>>>> = LazyLock::new(Default::default);

/// The one for the core whose home is `home`, so tools and routes meet in it.
pub fn for_home(home: &Path) -> Arc<Reach> {
    held(&ALL).entry(home.to_path_buf()).or_default().clone()
}

fn held<T>(m: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}

/// A phone whose app is open. Dropping it hangs up, and whoever waits for that phone is told at once.
pub struct Open {
    reach: Arc<Reach>,
    number: u64,
    asks: mpsc::UnboundedReceiver<Value>,
}

impl Open {
    pub async fn next(&mut self) -> Option<Value> {
        self.asks.recv().await
    }
}

impl Drop for Open {
    fn drop(&mut self) {
        held(&self.reach.lines).retain(|l| l.number != self.number);
        held(&self.reach.waiting).retain(|_, w| w.number != self.number);
    }
}

/// Takes the question back when nobody waits for its answer any more, and tells the phone, so that it
/// doesn't ask its owner or add something late.
struct Asked<'a> {
    reach: &'a Reach,
    id: String,
    what: Value,
    phone: mpsc::UnboundedSender<Value>,
}

impl Drop for Asked<'_> {
    fn drop(&mut self) {
        if held(&self.reach.waiting).remove(&self.id).is_some() {
            let _ = self.phone.send(json!({"type": "phone_ask_over", "ask": {"id": self.id, "what": self.what}}));
        }
    }
}

impl Reach {
    pub fn open(self: &Arc<Self>, phone: &str) -> Open {
        let number = self.count.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
        let (out, asks) = mpsc::unbounded_channel();
        held(&self.lines).push(Line { phone: phone.into(), number, out });
        Open { reach: self.clone(), number, asks }
    }

    /// Take a phone's answer. False when that phone was not asked this, or it is too late.
    pub fn answer(&self, phone: &str, id: &str, answer: Answer) -> bool {
        let lines = held(&self.lines);
        let mut waiting = held(&self.waiting);
        let asked = waiting.get(id).is_some_and(|w| lines.iter().any(|l| l.number == w.number && l.phone == phone));
        if !asked {
            return false;
        }
        if matches!(answer, Answer::Asking) {
            return waiting[id].answer.send(answer).is_ok();
        }
        waiting.remove(id).is_some_and(|w| w.answer.send(answer).is_ok())
    }

    /// A message came in for `session`, from a phone or from somewhere else.
    pub fn message_from(&self, session: &str, phone: Option<&str>) {
        let mut on = held(&self.held_on);
        match phone {
            Some(phone) => on.insert(session.into(), phone.into()),
            None => on.remove(session),
        };
    }

    #[cfg(test)]
    pub fn is_closed(&self) -> bool {
        held(&self.lines).is_empty()
    }

    /// Ask the phone `session` is held on, or the one whose app was opened last.
    async fn ask(&self, session: &str, mut ask: Value) -> Result<String> {
        let id = uuid::Uuid::new_v4().simple().to_string();
        ask["id"] = json!(id);
        let (tx, mut rx) = mpsc::unbounded_channel();
        let _asked = {
            let phone = held(&self.held_on).get(session).cloned();
            let lines = held(&self.lines);
            let Some(line) = lines.iter().rev().find(|l| phone.as_ref().is_none_or(|p| *p == l.phone)) else {
                bail!("The Heron app is not open on the owner's iPhone, so it can't be asked. Nothing was read or added. The owner can open the app and ask again.");
            };
            held(&self.waiting).insert(id.clone(), Waiting { number: line.number, answer: tx });
            let what = ask["what"].clone();
            let _ = line.out.send(json!({"type": "phone_ask", "ask": ask}));
            Asked { reach: self, id, what, phone: line.out.clone() }
        };
        let mut patience = ANSWER_IN;
        loop {
            match tokio::time::timeout(patience, rx.recv()).await {
                Ok(Some(Answer::Asking)) => patience = OWNER_IN,
                Ok(Some(Answer::Done { text })) => return Ok(text.chars().take(MAX_ANSWER_CHARS).collect()),
                Ok(Some(Answer::No { why })) => bail!("{}", why.words()),
                Ok(None) => bail!("The app on the iPhone was closed before it answered. {MAYBE_ADDED}"),
                Err(_) => bail!("The iPhone did not answer in time. {MAYBE_ADDED}"),
            }
        }
    }
}

/// Whether the owner takes part in this conversation. A schedule, a channel, a team or a voice heard in
/// a room doesn't get to ask the phone. A call held on the phone itself does.
fn owners(ctx: &ToolCtx) -> Result<()> {
    match ctx.store.session_origin(&ctx.session_id).as_deref() {
        Some("user" | "phone") => Ok(()),
        Some("talk") if ctx.from_phone => Ok(()),
        _ => bail!("Only a conversation with the owner can ask their iPhone."),
    }
}

async fn ask(ctx: &ToolCtx, ask: Value) -> Result<String> {
    owners(ctx)?;
    let what = ask["what"].as_str().unwrap_or_default().to_string();
    let said = for_home(&ctx.cfg.home).ask(&ctx.session_id, ask).await;
    // What was asked and how it went, never what the phone said.
    ctx.store.audit(&ctx.session_id, "phone.ask", &what, if said.is_ok() { "answered" } else { "nothing" }, "");
    said
}

/// `YYYY-MM-DD`, or with ` HH:MM`. The phone reads it in its own time zone.
fn time<'a>(args: &'a Value, key: &str) -> Result<Option<&'a str>> {
    let Some(t) = opt_str(args, key) else { return Ok(None) };
    if chrono::NaiveDate::parse_from_str(t, "%Y-%m-%d").is_err() && chrono::NaiveDateTime::parse_from_str(t, "%Y-%m-%d %H:%M").is_err() {
        bail!("'{key}' must be YYYY-MM-DD or YYYY-MM-DD HH:MM");
    }
    Ok(Some(t))
}

/// Words the owner decides on, without the characters nobody can see.
fn seen(args: &Value, key: &str) -> String {
    crate::hidden_text::strip(opt_str(args, key).unwrap_or_default()).0.trim().to_string()
}

fn short(args: &Value, key: &str) -> Result<String> {
    let (text, most) = (seen(args, key), if key == "name" { MAX_NAME_CHARS } else { MAX_TEXT_CHARS });
    if text.chars().count() > most {
        bail!("Keep '{key}' under {most} characters.");
    }
    Ok(text)
}

fn crossing(args: &Value) -> Result<Option<&str>> {
    match opt_str(args, "when") {
        None => Ok(None),
        Some(w @ ("arriving" | "leaving")) => Ok(Some(w)),
        Some(_) => bail!("'when' is arriving or leaving"),
    }
}

async fn look(args: &Value, ctx: &ToolCtx) -> Result<String> {
    let what = arg_str(args, "what")?;
    if !["calendar", "reminders", "place", "person"].contains(&what) {
        bail!("'what' is calendar, reminders, place or person");
    }
    ask(ctx, json!({"what": what, "from": time(args, "from")?, "to": time(args, "to")?, "name": short(args, "name")?})).await
}

/// The checked question for the phone. The same words are on the approval card.
fn addition(args: &Value) -> Result<Value> {
    let title = short(args, "title")?;
    if title.is_empty() {
        bail!("Say what to add in 'title'.");
    }
    let (start, end, place, when) = (time(args, "start")?, time(args, "end")?, short(args, "place")?, crossing(args)?);
    let what = match arg_str(args, "kind")? {
        "event" => {
            if start.is_none() || when.is_some() {
                bail!("An event needs a 'start', and can't have a 'when'.");
            }
            "add_event"
        }
        "reminder" => {
            if when.is_some() == place.is_empty() {
                bail!("A reminder at a place needs both 'place' and 'when'.");
            }
            if when.is_some() && start.is_some() {
                bail!("A reminder rings at a place or at a time, not both.");
            }
            "add_reminder"
        }
        _ => bail!("'kind' is reminder or event"),
    };
    Ok(json!({"what": what, "title": title, "notes": short(args, "notes")?, "from": start, "to": end, "place": place, "when": when}))
}

fn addition_card(args: &Value, _: &ToolCtx) -> String {
    let kind = if opt_str(args, "kind") == Some("event") { "event to the calendar" } else { "reminder" };
    let mut out = format!("Add this {kind} on your iPhone.");
    for key in ["title", "start", "end", "when", "place", "notes"] {
        let v = seen(args, key);
        if !v.is_empty() {
            out.push_str(&format!("\n{}", card::field(key, &json!(v))));
        }
    }
    out
}

async fn place_job(args: &Value, ctx: &ToolCtx) -> Result<String> {
    let (place, job) = (short(args, "place")?, short(args, "job")?);
    let Some(when) = crossing(args)?.filter(|_| !place.is_empty() && !job.is_empty()) else {
        bail!("Say 'place', 'when' and 'job'.");
    };
    let outside = ctx.tainted.load(std::sync::atomic::Ordering::SeqCst);
    let agent = crate::agents::session_agent(&ctx.store, &ctx.session_id);
    ask(ctx, json!({"what": "place_job", "place": place, "when": when, "title": job, "agent": agent, "outside": outside})).await
}

pub fn tools() -> Vec<FnTool> {
    vec![
        FnTool {
            name: LOOK,
            description: "Ask the owner's iPhone, while its app is open: their calendar or open reminders there, roughly where they are now, or a person they pick from their contacts. Use it when the owner's question needs it. For the schedule try `upcoming_events` first, which works without the phone. The first time, the owner is asked on the phone.",
            parameters: schema(
                json!({
                    "what": {"type": "string", "enum": ["calendar", "reminders", "place", "person"]},
                    "from": {"type": "string", "description": "calendar: first day, YYYY-MM-DD. Default today"},
                    "to": {"type": "string", "description": "calendar: last day, YYYY-MM-DD. Default a week later, at most 62 days"},
                    "name": {"type": "string", "description": "person: who you mean, shown to the owner while they pick"}
                }),
                &["what"],
            ),
            summary: |a| format!("look at the iPhone: {}", opt_str(a, "what").unwrap_or_default()),
            risk: |_, _| Effect::LocalRead,
            detail: None,
            untrusted: true,
            target: None,
            run: |a, c| Box::pin(look(a, c)),
        },
        FnTool {
            name: ADD,
            description: "Add a reminder or a calendar event on the owner's iPhone, when they ask for one there. A reminder can ring at a time (start) or on arriving at or leaving a place (place and when). For your own later work use `schedule_add`, and for a to-do in Heron `task_add`.",
            parameters: schema(
                json!({
                    "kind": {"type": "string", "enum": ["reminder", "event"]},
                    "title": {"type": "string"},
                    "notes": {"type": "string"},
                    "start": {"type": "string", "description": "YYYY-MM-DD, or YYYY-MM-DD HH:MM, in the owner's time"},
                    "end": {"type": "string", "description": "event only, the same form. Default an hour later"},
                    "place": {"type": "string", "description": "An address, a place with its town, or the name of one of the owner's saved places"},
                    "when": {"type": "string", "enum": ["arriving", "leaving"], "description": "reminder only"}
                }),
                &["kind", "title"],
            ),
            summary: |a| format!("add to the iPhone: {}", opt_str(a, "title").unwrap_or_default()),
            risk: |_, _| Effect::ExternalWrite,
            detail: Some(addition_card),
            untrusted: true,
            target: None,
            run: |a, c| Box::pin(async move { ask(c, addition(a)?).await }),
        },
        FnTool {
            name: PLACE_JOB,
            description: "Propose a job that starts when the owner arrives at a place or leaves it. It opens on their iPhone, where they check the place and the words and save it or not. Nothing starts before they save it. Only when they ask for something at a place.",
            parameters: schema(
                json!({
                    "place": {"type": "string", "description": "An address, a place with its town, or the name of one of the owner's saved places"},
                    "when": {"type": "string", "enum": ["arriving", "leaving"]},
                    "job": {"type": "string", "description": "What the owner wants done then, as they would write it to you. It must make sense on its own"}
                }),
                &["place", "when", "job"],
            ),
            summary: |a| format!("propose a job when {} {}", opt_str(a, "when").unwrap_or("arriving at"), opt_str(a, "place").unwrap_or_default()),
            // The owner saves it on the phone or doesn't. Nothing changes before that.
            risk: |_, _| Effect::LocalRead,
            detail: None,
            untrusted: true,
            target: None,
            run: |a, c| Box::pin(place_job(a, c)),
        },
    ]
}

#[cfg(test)]
mod tests {
    use super::*;

    async fn asked(open: &mut Open) -> (String, Value) {
        let event = open.next().await.unwrap();
        assert_eq!(event["type"], "phone_ask");
        (event["ask"]["id"].as_str().unwrap().into(), event["ask"].clone())
    }

    #[tokio::test]
    async fn only_the_phone_that_was_asked_answers_and_once() {
        let reach = Arc::new(Reach::default());
        assert!(reach.ask("s", json!({"what": "place"})).await.unwrap_err().to_string().contains("not open"));
        let _old = reach.open("one");
        let mut open = reach.open("two");
        let (said, ()) = tokio::join!(reach.ask("s", json!({"what": "place"})), async {
            let (id, _) = asked(&mut open).await;
            assert!(!reach.answer("one", &id, Answer::Done { text: "x".into() }), "another phone");
            assert!(!reach.answer("two", "nope", Answer::Done { text: "x".into() }));
            assert!(reach.answer("two", &id, Answer::Asking));
            assert!(reach.answer("two", &id, Answer::Done { text: "Harbour".into() }));
            assert!(!reach.answer("two", &id, Answer::Done { text: "again".into() }));
        });
        assert_eq!(said.unwrap(), "Harbour");
        assert!(held(&reach.waiting).is_empty());
    }

    #[tokio::test]
    async fn a_phone_that_closes_ends_the_wait_and_a_stopped_turn_takes_its_question_back() {
        let reach = Arc::new(Reach::default());
        let mut open = reach.open("one");
        let (said, ()) = tokio::join!(reach.ask("s", json!({"what": "place"})), async {
            asked(&mut open).await;
            drop(open);
        });
        assert!(said.unwrap_err().to_string().contains("closed"));
        let mut open = reach.open("one");
        assert!(tokio::time::timeout(Duration::from_millis(20), reach.ask("s", json!({"what": "place"}))).await.is_err());
        assert!(held(&reach.waiting).is_empty());
        let (id, _) = asked(&mut open).await;
        let over = open.next().await.unwrap();
        assert_eq!((over["type"].as_str(), over["ask"]["id"].as_str()), (Some("phone_ask_over"), Some(id.as_str())), "the phone hears of it");
    }

    #[tokio::test]
    async fn a_conversation_held_on_a_phone_asks_that_phone() {
        let reach = Arc::new(Reach::default());
        let mut first = reach.open("one");
        let mut newest = reach.open("two");
        reach.message_from("s", Some("one"));
        let (said, ()) = tokio::join!(reach.ask("s", json!({"what": "place"})), async {
            let (id, _) = asked(&mut first).await;
            assert!(reach.answer("one", &id, Answer::Done { text: "Harbour".into() }));
        });
        assert_eq!(said.unwrap(), "Harbour");
        drop(first);
        assert!(reach.ask("s", json!({"what": "place"})).await.unwrap_err().to_string().contains("not open"), "never the other one");
        // Gone on with at the Mac.
        reach.message_from("s", None);
        let (_, ()) = tokio::join!(reach.ask("s", json!({"what": "place"})), async {
            let (id, _) = asked(&mut newest).await;
            assert!(reach.answer("two", &id, Answer::No { why: Why::Off }));
        });
    }

    #[test]
    fn what_nobody_can_see_is_neither_shown_nor_sent() {
        let args = json!({"kind": "reminder", "title": "Buy\u{200B} milk\u{E0041}"});
        assert_eq!(addition(&args).unwrap()["title"], "Buy milk");
        assert!(short(&json!({"name": "x".repeat(81)}), "name").is_err());
    }

    #[test]
    fn what_is_added_is_checked_before_the_phone_hears_of_it() {
        let ok = |v: Value| addition(&v).unwrap();
        assert_eq!(ok(json!({"kind": "reminder", "title": "Milk", "place": "Mill Street 4, Porto", "when": "arriving"}))["what"], "add_reminder");
        assert_eq!(ok(json!({"kind": "event", "title": "Dentist", "start": "2027-01-07 10:00", "place": "Rua 1"}))["what"], "add_event");
        for bad in [
            json!({"kind": "reminder", "title": ""}),
            json!({"kind": "reminder", "title": "Milk", "place": "Mill Street"}),
            json!({"kind": "reminder", "title": "Milk", "when": "arriving"}),
            json!({"kind": "reminder", "title": "Milk", "when": "near", "place": "x"}),
            json!({"kind": "reminder", "title": "Milk", "when": "leaving", "place": "x", "start": "2027-01-07"}),
            json!({"kind": "event", "title": "Dentist"}),
            json!({"kind": "event", "title": "Dentist", "start": "tomorrow"}),
            json!({"kind": "note", "title": "x"}),
            json!({"kind": "event", "title": "x".repeat(MAX_TEXT_CHARS + 1), "start": "2027-01-07"}),
        ] {
            assert!(addition(&bad).is_err(), "{bad}");
        }
    }

    #[test]
    fn a_reason_this_heron_does_not_know_is_a_failure() {
        let answer: Answer = serde_json::from_value(json!({"state": "no", "why": "something new"})).unwrap();
        assert!(matches!(answer, Answer::No { why: Why::Failed }));
    }
}

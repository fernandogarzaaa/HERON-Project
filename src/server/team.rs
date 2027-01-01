//! Runs a team's turns ([`crate::team`]) in its chat, and the routes that start and show one.
//!
//! A team run is a chat run like any other: it streams on the team chat's id, `/cancel` stops it, its
//! approvals wait in the same place, and its file changes are undone as one. Only the bots take
//! turns inside it.

use super::*;
use crate::agent::{Event, EventSink, Origin, Session};
use crate::accounts::SETTINGS;
use crate::llm::Message;
use crate::team::{Pick, Status, Step, Team};
use anyhow::Context;
use std::sync::atomic::{AtomicBool, Ordering};

fn failed(e: anyhow::Error) -> super::ApiError {
    match e.to_string().as_str() {
        "unknown_agent" => super::ApiError(StatusCode::NOT_FOUND, "That agent is not on this computer.".into()),
        "unknown_account" => super::ApiError(StatusCode::NOT_FOUND, "That account is not on this computer.".into()),
        other => super::bad(other),
    }
}

/// Start a team on `goal` and return its chat's id and the run's. Without `picks` Heron chooses the
/// bots from the accounts that can work now; without `roles` it assigns them by strength.
/// `owner_asked` is false when the goal is Heron's own proposal, even one the owner accepted: its
/// words are then not taken as the owner's typing. With `copy` the team works in its own copy of the
/// git project at that folder, which its chat owns; when one can't be made, no team is started.
pub(crate) async fn start(st: &Arc<super::ServerState>, goal: &str, picks: Option<Vec<Pick>>, roles: Option<[usize; 4]>, owner_asked: bool, copy: Option<std::path::PathBuf>) -> Result<(String, String)> {
    start_as(st, goal, picks, roles, if owner_asked { Origin::User } else { Origin::Proactive }, copy).await
}

async fn start_as(st: &Arc<super::ServerState>, goal: &str, picks: Option<Vec<Pick>>, roles: Option<[usize; 4]>, origin: Origin, copy: Option<std::path::PathBuf>) -> Result<(String, String)> {
    let cfg = st.app.cfg();
    let picks = match picks.filter(|p| !p.is_empty()) {
        Some(p) => p,
        None => crate::team::suggest(&cfg, &st.app.store)?,
    };
    let team = crate::team::create(&cfg, &st.app.store, goal, &picks, roles, origin)?;
    let note = match copy {
        Some(folder) => {
            let (state, team, goal) = (st.clone(), team.clone(), goal.to_string());
            // git can take seconds on a large project.
            tokio::task::spawn_blocking(move || own_copy(&state, &team, &folder, &goal)).await.context("Heron hit an internal error while making the copy.")??
        }
        None => None,
    };
    st.app.store.audit(&team.session, "team.start", &team.members.iter().map(|m| m.name.as_str()).collect::<Vec<_>>().join(", "), match origin { Origin::Proactive => "accepted", Origin::Phone => "phone", _ => "user-local" }, "");
    if origin == Origin::Phone {
        crate::team::note_phone(&st.app.store, &team.session, 0)?;
    }
    st.app.store.append_message(&team.session, &Message::user(goal))?;
    if let Some(note) = note {
        save_post(st, &team.session, &format!("**Heron**\n\n{note}"))?;
    }
    let run_id = launch(st, &team.session, origin == Origin::Phone, None).ok_or_else(|| anyhow::anyhow!("The team is already working."))?;
    Ok((team.session, run_id))
}

/// Give a new team one copy of the project: the team chat owns it, and the bots only work there. On
/// an error the team is removed again. Returns what the owner should know about the copy, if anything.
fn own_copy(st: &super::ServerState, team: &Team, folder: &std::path::Path, goal: &str) -> Result<Option<String>> {
    let store = &st.app.store;
    let made = crate::project_copy::create(store, &st.app.cfg(), &team.session, folder, &crate::util::preview(goal, 40)).and_then(|(_, uncommitted)| {
        for m in &team.members {
            crate::project_copy::attach(store, &m.session, &team.session)?;
        }
        Ok(uncommitted)
    });
    match made {
        Ok(0) => Ok(None),
        Ok(n) => Ok(Some(format!("This team works in its own copy of the project, made from the last commit. {n} changed file(s) that you have not committed are not in it."))),
        Err(e) => {
            if crate::project_copy::of(store, &team.session)?.is_some() {
                let _ = crate::project_copy::discard(store, &team.session, true);
            }
            store.delete_session(&team.session)?;
            Err(e)
        }
    }
}

/// Start a run on the team's chat. None when one is going. `phone`: a phone asked, and is told when it ends.
/// `away` is set when the team goes on by itself: how long the chat was then. Until the owner writes at the
/// Mac after that, the background mode applies.
fn launch(st: &Arc<super::ServerState>, chat: &str, phone: bool, away: Option<usize>) -> Option<String> {
    let run_id = crate::events::new_run_id();
    let mut running = st.running.lock().unwrap();
    if running.contains_key(chat) {
        return None;
    }
    if phone {
        st.phones.note_run(&run_id);
    }
    st.app.publish_run_start(chat, &run_id);
    let handle = tokio::spawn(run(st.clone(), chat.to_string(), run_id.clone(), away));
    running.insert(chat.to_string(), (run_id.clone(), handle));
    Some(run_id)
}

/// The owner wrote in a team chat. A working team gets it at its next turn; otherwise it sets the
/// team to work again. Either way the answer is the run's event stream. What a `phone` wrote
/// holds every bot to the phone's ceiling from its next turn to the end of the run.
pub(super) fn message(st: &Arc<super::ServerState>, chat: &str, text: &str, shared: Vec<crate::senses::Share>, phone: bool) -> std::result::Result<Response, super::ApiError> {
    let events = st.app.events.subscribe(None);
    let said = if shared.is_empty() { text.to_string() } else { format!("{text}\n\n{}", crate::senses::listing(&shared)) };
    let joined = {
        // Under the lock, so the run cannot end between looking for messages and this one.
        let running = st.running.lock().unwrap();
        if phone {
            crate::team::note_phone(&st.app.store, chat, 0)?;
        }
        if !shared.is_empty() {
            // Each bot gets it at its next turn, in the form its own model takes.
            for member in crate::team::load(&st.app.store, chat)?.iter().flat_map(|t| &t.members) {
                let mut waiting = st.shared.lock().unwrap_or_else(|e| e.into_inner());
                let waiting = waiting.entry(member.session.clone()).or_default();
                waiting.extend(shared.iter().cloned());
                // A bot may not have a turn for a long time, so only the newest things wait for it.
                waiting.drain(..waiting.len().saturating_sub(crate::senses::MAX_SHARES));
            }
        }
        st.app.store.append_message(chat, &Message::user(&said))?;
        if phone {
            crate::team::note_phone(&st.app.store, chat, 1)?;
        }
        running.get(chat).map(|(run_id, _)| run_id.clone())
    };
    let mut opening = None;
    let run_id = match joined {
        Some(run_id) => {
            if phone {
                st.phones.note_run(&run_id);
            }
            // This answer starts in the middle of a run, so it names the run itself.
            opening = Some(Ok(axum::response::sse::Event::default().data(json!({"type": "session", "id": chat, "session_id": chat, "run_id": run_id}).to_string())));
            st.app.events.publish(chat, &run_id, json!({"type": "team_message", "text": said}));
            run_id
        }
        None => match launch(st, chat, phone, None) {
            Some(run_id) => run_id,
            // Another message started a run in between. It reads this one too.
            None => match st.running.lock().unwrap().get(chat).map(|(run_id, _)| run_id.clone()) {
                Some(run_id) => run_id,
                None => return Ok(super::chat::session_busy()),
            },
        },
    };
    let st = st.clone();
    let stream = super::chat::run_view(events, run_id).map(move |item| Ok::<_, std::convert::Infallible>(if phone { super::phones::told(&st, &item) } else { super::chat::sse(&item) }));
    let mut answer = Sse::new(futures_util::stream::iter(opening).chain(stream)).keep_alive(KeepAlive::new().interval(Duration::from_secs(15))).into_response();
    answer.extensions_mut().insert(super::chat::InSession(chat.to_string()));
    Ok(answer)
}

/// How often a team may go on by itself in a day. A team whose work brings Heron down would
/// otherwise start over, and spend, for ever.
const RESUMES_A_DAY: usize = 3;

fn resumes_key(chat: &str) -> String {
    format!("team_resumes:{chat}")
}

/// After the owner stopped a team's run: the chat must not still say that it works.
pub(super) fn note_stopped(st: &super::ServerState, chat: &str) {
    // Under the lock, so a run the owner has started since is left alone.
    let running = st.running.lock().unwrap();
    if !running.contains_key(chat) && matches!(crate::team::load(&st.app.store, chat), Ok(Some(t)) if t.status == Status::Working) {
        set_status(st, chat, Status::Stopped);
    }
}

/// With "Keep working while I'm away" on, teams that were at work when Heron ended (a restart, an
/// update, a power cut) go on. Called once, when this Heron starts and owns background work.
pub(super) async fn resume_cut_off(st: Arc<super::ServerState>) {
    if !st.app.cfg().agent.keep_working || st.app.paused() || crate::risk_notice::blocks(&st.app.store) {
        return;
    }
    for (_, raw) in st.app.store.kv_with_prefix(crate::team::KEY).unwrap_or_default() {
        let Ok(team) = serde_json::from_str::<Team>(&raw) else { continue };
        if team.status != Status::Working || st.running.lock().unwrap().contains_key(&team.session) {
            continue;
        }
        if let Err(e) = resume(&st, &team) {
            eprintln!("heron: a team could not go on after the restart: {e:#}");
        }
    }
}

fn resume(st: &Arc<super::ServerState>, team: &Team) -> Result<()> {
    let (store, chat) = (&st.app.store, team.session.as_str());
    let now = crate::util::now_ts();
    let mut times: Vec<i64> = store.kv_read(&resumes_key(chat))?.and_then(|raw| serde_json::from_str(&raw).ok()).unwrap_or_default();
    times.retain(|t| now - t < 24 * 3600);
    let held = team.members.iter().find(|m| held(st, m));
    let refusal = if times.len() >= RESUMES_A_DAY {
        Some(format!("Heron ended {} times in a day while this team was working, so the team stopped. Write a message to let it go on.", times.len() + 1))
    } else {
        held.map(|m| format!("Heron restarted while the team was working. {} runs on a subscription, and those wait for you unless Settings lets background work use them. Write a message to let the team go on.", m.name))
    };
    if let Some(why) = refusal {
        set_status(st, chat, Status::Stopped);
        return save_post(st, chat, &format!("**Heron**\n\n{why}"));
    }
    times.push(now);
    store.kv_set(&resumes_key(chat), &serde_json::to_string(&times)?)?;
    save_post(st, chat, "**Heron**\n\nHeron restarted while the team was working, so the team goes on from here. The last turn may be half done: check what is already there before you repeat a step.")?;
    store.audit(chat, "team.resume", "after a restart", "", "");
    let phone = crate::team::phone_wrote_since(store, chat, team.began)?;
    launch(st, chat, phone, Some(store.load_messages(chat)?.len()));
    Ok(())
}

/// Whether a bot's model is a subscription login that work without the owner must not use.
fn held(st: &super::ServerState, member: &crate::team::Member) -> bool {
    crate::team::held(&st.app.cfg(), &st.app.store, member.current_account())
}

/// A moment on two clocks. The computer's sleep moves the calendar on and not the running time.
struct Moment {
    running: std::time::Instant,
    calendar: std::time::SystemTime,
}

impl Moment {
    fn now() -> Self {
        Moment { running: std::time::Instant::now(), calendar: std::time::SystemTime::now() }
    }

    /// Whether the computer has slept since, long enough to cut a model's connection.
    fn slept(&self) -> bool {
        #[cfg(test)]
        if TEST_SLEPT.take() {
            return true;
        }
        self.calendar.elapsed().unwrap_or_default().saturating_sub(self.running.elapsed()) > Duration::from_secs(60)
    }
}

#[cfg(test)]
thread_local! {
    /// The next failed run of a team counts as cut off by sleep.
    pub(super) static TEST_SLEPT: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
}

/// Waits before each new try after the computer woke: its network can take a while to come back.
const AFTER_SLEEP: [u64; 3] = [15, 60, 180];
/// How often one run may go on after sleep. A laptop can wake for a moment many times in a night.
const MAX_WAKES: u32 = 20;

/// The team's turns. With "Keep working while I'm away" on, an error that comes after the computer
/// slept does not end them: the team waits for the network and goes on.
async fn turns_through_sleep(st: &Arc<super::ServerState>, chat: &str, run_id: &str, sink: &EventSink, mut away: Option<usize>) -> Result<String> {
    if let (None, Some(mut team)) = (away, crate::team::load(&st.app.store, chat)?) {
        // The owner's messages from here on are this run's to answer, however often it is interrupted.
        // So are those of a turn that was cut off.
        team.take_back_turn(&st.app.store)?;
        team.began = team.answered;
        crate::team::save(&st.app.store, &team)?;
    }
    let mut since = Moment::now();
    let (mut wakes, mut tries) = (0, AFTER_SLEEP.len());
    loop {
        let error = match turns(st, chat, run_id, sink, &mut away).await {
            Ok(last) => return Ok(last),
            Err(e) => e,
        };
        if !st.app.cfg().agent.keep_working || st.app.paused() {
            return Err(error);
        }
        if since.slept() && wakes < MAX_WAKES {
            (since, wakes, tries) = (Moment::now(), wakes + 1, 0);
            say(st, chat, sink, "This computer slept while the team was working, so the team paused. It goes on now. The last turn may be half done: check what is already there before you repeat a step.")?;
            away = Some(st.app.store.load_messages(chat)?.len());
        }
        let Some(wait) = AFTER_SLEEP.get(tries) else { return Err(error) };
        tries += 1;
        tokio::time::sleep(Duration::from_secs(if cfg!(test) { 0 } else { *wait })).await;
    }
}

/// How the post that says why a team stopped begins. A phone is not shown the rest of it.
pub(super) const STOPPED_POST: &str = "**Heron**\n\nThe team stopped.";

async fn run(st: Arc<super::ServerState>, chat: String, run_id: String, away: Option<usize>) {
    use futures_util::FutureExt;
    let _running = st.app.runs.hold(&chat);
    st.app.reload_rules();
    let sink = st.app.sink_for(&chat, &run_id);
    // A copy that is gone ends the run with its own words at the first turn, which never falls back
    // to the project.
    let folder = st.app.folder_for(&chat).unwrap_or_else(|_| st.app.workspace.clone());
    let frame = crate::agent::RunFrame::new(crate::agent::turn_run_id(&run_id), folder, st.app.store.clone(), sink.clone());
    st.app.snapshot_run(&run_id).await;
    // The whole team's work is one run, filed under the chat the owner sees.
    let turns = crate::agent::in_run(frame, async {
        let _ = crate::runs::identify(&st.app.store, &crate::agent::turn_run_id(&run_id), &chat);
        turns_through_sleep(&st, &chat, &run_id, &sink, away).await
    });
    let outcome = std::panic::AssertUnwindSafe(turns).catch_unwind().await.unwrap_or_else(|_| Err(anyhow::anyhow!("Heron hit an internal error while the team was working. Write a message to let it go on.")));
    // On success the run is already freed, under the lock that owner messages take.
    if let Err(e) = &outcome {
        if !st.finish(&chat, &run_id) {
            return;
        }
        // Saved, so it is still there when the live view is gone.
        let why = crate::util::clean_preview(&format!("{e:#}"), 400);
        let next = if why.contains("Start a new team") { "" } else { "\n\nWrite a message to let it go on." };
        if let Err(e) = save_post(&st, &chat, &format!("{STOPPED_POST} {why}{next}")) {
            eprintln!("heron: why a team stopped was not saved: {e:#}");
        }
        set_status(&st, &chat, Status::Stopped);
    }
    // Also after a team that broke: an answer given for good is kept.
    st.app.persist_rules_after(&chat, &run_id);
    st.app.publish_outcome(&chat, &run_id, outcome.as_ref().map(String::as_str));
    st.app.publish_run_end(&chat, &run_id);
}

fn set_status(st: &super::ServerState, chat: &str, status: Status) {
    if let Ok(Some(mut team)) = crate::team::load(&st.app.store, chat) {
        team.status = status;
        let _ = crate::team::save(&st.app.store, &team);
    }
}

/// Say something in the chat as Heron, or as a bot when `text` starts with its heading.
fn save_post(st: &super::ServerState, chat: &str, text: &str) -> Result<()> {
    st.app.store.append_message(chat, &Message::assistant(text))
}

fn say(st: &super::ServerState, chat: &str, sink: &EventSink, text: &str) -> Result<()> {
    let text = format!("**Heron**\n\n{text}");
    save_post(st, chat, &text)?;
    sink(Event::Text(format!("{text}\n\n")));
    Ok(())
}

/// A bot's stream: its heading before its first words, and its report held back.
fn bot_sink(sink: &EventSink, heading: String) -> (EventSink, Arc<dyn Fn() + Send + Sync>) {
    let state = Arc::new(Mutex::new((Some(heading), crate::team::BlockFilter::default())));
    let show = {
        let (state, sink) = (state.clone(), sink.clone());
        Arc::new(move |delta: Option<&str>| {
            let mut s = state.lock().unwrap_or_else(|e| e.into_inner());
            let text = match delta {
                Some(d) => s.1.push(d),
                None => s.1.end(),
            };
            if !text.is_empty() {
                let text = format!("{}{text}", s.0.take().unwrap_or_default());
                sink(Event::Text(text));
            }
        })
    };
    let (end, out) = (show.clone(), sink.clone());
    let events: EventSink = Arc::new(move |e| match e {
        Event::Text(t) => show(Some(&t)),
        // What a turn writes between tool calls ends where the tool starts.
        other => {
            if matches!(other, Event::ToolStart { .. }) {
                show(None);
            }
            out(other)
        }
    });
    (events, Arc::new(move || end(None)))
}

async fn turns(st: &Arc<super::ServerState>, chat: &str, run_id: &str, sink: &EventSink, away: &mut Option<usize>) -> Result<String> {
    let store = &st.app.store;
    let cfg = st.app.cfg();
    let mut team = crate::team::load(store, chat)?.ok_or_else(|| anyhow::anyhow!("This team is gone."))?;
    team.status = Status::Working;
    team.take_back_turn(store)?;
    let usage: Arc<Mutex<crate::llm::Usage>> = Default::default();
    let mut limits = crate::team::Limits::default();
    let mut refused: Vec<Vec<String>> = vec![vec![]; team.members.len()];
    // What one bot read from outside counts for every bot, and for the chat.
    let sessions: Vec<String> = std::iter::once(chat.to_string()).chain(team.members.iter().map(|m| m.session.clone())).collect();
    let taint = |sid: &String| format!("tainted:{sid}");
    let mut was_tainted = false;
    for sid in &sessions {
        was_tainted |= store.kv_read(&taint(sid))?.is_some();
    }
    let tainted = Arc::new(AtomicBool::new(was_tainted));
    // A credential one bot read counts for all of them too: its post may repeat it.
    let mark = |tainted: &AtomicBool| -> Result<()> {
        if tainted.load(Ordering::SeqCst) {
            for sid in &sessions {
                store.kv_set(&taint(sid), "1")?;
            }
        }
        // A learned task that one bot repeats asks for every bot, too.
        crate::show::share(store, &sessions)?;
        crate::egress::gate::share_secret_mark(store, &sessions)
    };
    mark(&tainted)?;
    loop {
        // The chat as saved: it holds the owner's newest words and the addresses they typed.
        let talk = Session::load(store, chat)?;
        let said = talk.messages.iter().skip(team.answered).rev().find(|m| m.role == "user").map(|m| m.text().to_string());
        if let Some(left) = *away {
            // The owner is back when they write at the Mac. A message from the phone leaves the background mode on.
            if talk.messages.iter().skip(left).any(|m| m.role == "user") && !crate::team::phone_wrote_since(store, chat, left)? {
                *away = None;
            }
        }
        let (who, step) = team.next(said.as_deref());
        team.open_turn(store, who)?;
        if said.is_some() {
            team.answered = talk.messages.len();
        }
        settle_account(st, &mut team, who)?;
        let brief = team.brief(who, &step, &talk.messages, &std::mem::take(&mut refused[who]));
        team.members[who].seen = talk.messages.len();
        crate::team::save(store, &team)?;
        let reply = take_turn(st, &mut team, who, &step, brief, run_id, sink, &usage, &tainted, &talk.seen_urls, away.is_some()).await;
        mark(&tainted)?;
        let reply = reply?;
        team.open_turn = None;

        let (text, report) = crate::team::split_reply(&reply);
        let model = crate::team::model_of(&cfg, store, &team.members[who]);
        let posted = crate::team::heading(&team.members[who], &model) + if text.is_empty() { "(No comment.)" } else { &text };
        save_post(st, chat, &posted)?;
        if !text.is_empty() {
            let me = &team.members[who];
            st.app.events.publish(chat, run_id, json!({"type": "team_said", "bot": me.name, "speaker": me.speaker(), "text": text}));
        }
        let mut last = posted;
        let done = match report {
            Ok(r) => team.apply(who, r),
            Err(why) => crate::team::Applied { refused: vec![format!("Your report block could not be read ({why}). Send it again.")], ..Default::default() },
        };
        refused[who] = done.refused;
        crate::team::save(store, &team)?;
        st.app.events.publish(chat, run_id, json!({"type": "team_tasks", "tasks": team.tasks}));

        let used = {
            let u = usage.lock().unwrap();
            u.prompt_tokens + u.completion_tokens
        };
        let stop = limits.after_turn(done.changed, used);
        let end = if let Some(question) = done.ask {
            if !text.contains(&question) {
                let asked = format!("**{}** asks you: {question}", team.members[who].name);
                say(st, chat, sink, &asked)?;
                last = asked;
            }
            Some(Status::Waiting)
        } else if done.finished || (step == Step::Answer && team.all_closed()) {
            Some(Status::Done)
        } else if let Some(why) = stop {
            say(st, chat, sink, &why)?;
            last = why;
            Some(Status::Waiting)
        } else {
            None
        };
        let Some(status) = end else { continue };
        team.status = status;
        // Under the lock that owner messages take: one that arrived meanwhile keeps the team at work.
        let mut running = st.running.lock().unwrap();
        let heard = store.load_messages(chat)?.iter().skip(team.answered).any(|m| m.role == "user");
        if heard && limits.turns < crate::team::MAX_TURNS && used < crate::team::MAX_TOKENS {
            team.status = Status::Working;
            continue;
        }
        crate::team::save(store, &team)?;
        if running.get(chat).is_some_and(|(id, _)| id == run_id) {
            running.remove(chat);
        }
        return Ok(last);
    }
}

/// A bot whose own account has room again goes back to it.
fn settle_account(st: &super::ServerState, team: &mut Team, who: usize) -> Result<()> {
    let store = &st.app.store;
    let m = &mut team.members[who];
    if m.covering.is_some() && crate::accounts::limited_until(store, &m.account).is_none() {
        m.covering = None;
        crate::accounts::bind_session(store, &m.session, &m.account)?;
    }
    Ok(())
}

#[allow(clippy::too_many_arguments)]
async fn take_turn(
    st: &Arc<super::ServerState>,
    team: &mut Team,
    who: usize,
    step: &Step,
    brief: String,
    run_id: &str,
    sink: &EventSink,
    usage: &Arc<Mutex<crate::llm::Usage>>,
    tainted: &Arc<AtomicBool>,
    seen_urls: &crate::tools::SeenUrls,
    away: bool,
) -> Result<String> {
    let store = &st.app.store;
    let chat = team.session.clone();
    let mut input = brief;
    let mut retried = false;
    let mut shared = vec![];
    // The team picks the stand-in for a bot at its limit itself, by what each model is good at.
    let rule = crate::llm::standby::Rule { attended: !away && store.session_origin(&chat).as_deref() == Some("user"), own_limits: true };
    team.turn = who;
    team.turn_after = st.app.events.last_seq();
    crate::team::save(store, team)?;
    loop {
        let me = team.members[who].clone();
        let model = crate::team::model_of(&st.app.cfg(), store, &me);
        let task = match step {
            Step::Work(id) | Step::Review(id) | Step::Settle(id) => Some(*id),
            _ => None,
        };
        st.app.events.publish(&chat, run_id, json!({"type": "team_turn", "bot": me.name, "roles": me.roles, "model": model, "account": me.current_account(), "task": task, "reviewing": matches!(step, Step::Review(_))}));
        let account = me.current_account();
        if account != crate::accounts::SETTINGS && !crate::accounts::list(store)?.iter().any(|a| a.id == account) {
            anyhow::bail!("{}'s model account was removed, so it cannot go on. Start a new team with another account.", me.name);
        }
        let mut agent = st.app.agent(Arc::new(super::chat::WebApprover { state: st.clone(), session_id: chat.clone(), run_id: run_id.to_string(), bot: Some(me.name.clone()), allowed_at: Default::default(), own_work: false }));
        if away {
            agent.policy = st.app.away_policy();
        }
        agent.usage = usage.clone();
        agent.token_limit = Some(crate::team::MAX_TOKENS);
        let mut session = Session::load(store, &me.session)?;
        let _held = st.app.runs.hold(&me.session);
        session.tainted = tainted.clone();
        session.seen_urls = seen_urls.clone();
        shared.extend(st.shared.lock().unwrap_or_else(|e| e.into_inner()).remove(&me.session).unwrap_or_default());
        session.shared = shared.clone();
        // Looked up after everything this turn is given was taken, so nothing a phone sent is missed.
        let phone = crate::team::phone_wrote_since(store, &chat, team.began)?;
        if phone {
            // A team's bots have the Mac's own standing in the egress checks, so they ask, whatever
            // ceiling is saved for the phone.
            agent.policy = if away { st.app.away_policy_for_phone() } else { st.app.channel_policy(crate::permissions::PHONE_CALL) };
            agent.policy.set_mode(crate::permissions::cap_mode(agent.policy.mode(), Mode::Ask));
        }
        // The owner's own team does what they asked. One HERON proposed does not count as that.
        let _asked = (!phone && store.session_origin(&chat).as_deref() == Some("user")).then(|| crate::mcp::AskedTurn::begin(&me.session));
        let (events, flush) = bot_sink(sink, crate::team::heading(&me, &model));
        let result = crate::llm::standby::run(rule, agent.run_turn(&mut session, &input, &events)).await;
        flush();
        sink(Event::Text("\n\n".into()));
        let e = match result {
            Ok(text) => return Ok(text),
            Err(e) => e,
        };
        let why = format!("{e:#}");
        if crate::accounts::limit_from_error(&why, chrono::Local::now()).is_some() {
            let from = crate::team::spoken_account(store, me.current_account());
            let Some(to) = crate::team::stand_in(&st.app.cfg(), store, team, who, away) else {
                anyhow::bail!("{} has reached the limit of {from}, and no other model account can take over now. Add one, or write here once the limit is over.", me.name);
            };
            crate::accounts::bind_session(store, &me.session, &to)?;
            team.members[who].covering = Some(to.clone()).filter(|t| *t != me.account);
            crate::team::save(store, team)?;
            say(st, &chat, sink, &format!("{from} has reached its limit, so {} carries on with {}.", me.name, crate::team::spoken_account(store, &to)))?;
        } else if retried || crate::spending::is_stop(&e) {
            return Err(e.context(format!("{} could not go on", me.name)));
        } else {
            retried = true;
        }
        // What the bot did before the error is in its own conversation, so it does not start over.
        if session.messages.iter().any(|m| m.role == "user" && crate::senses::own_words(m.text()) == crate::senses::own_words(&input)) {
            input = "The connection to your model was cut. Carry on with your turn from where you were. Check what is already done before you repeat a step.".into();
            shared = crate::senses::once_only(&shared);
        }
    }
}

// ---------- routes ----------

#[derive(Deserialize, Default)]
#[serde(default)]
struct TeamBody {
    goal: String,
    members: Vec<Pick>,
    /// Which member has each role, as positions in `members`. Missing: Heron assigns them.
    roles: Option<RolePicks>,
    /// Work in the team's own copy of the project, which stays as it is until the owner brings the
    /// changes in.
    copy: bool,
    /// A folder in the git project to copy. Heron's own working folder when left out.
    folder: Option<String>,
}

#[derive(Deserialize, Clone, Copy)]
struct RolePicks {
    lead: usize,
    builder: usize,
    reviewer: usize,
    researcher: usize,
}

impl From<RolePicks> for [usize; 4] {
    fn from(r: RolePicks) -> Self {
        [r.lead, r.builder, r.reviewer, r.researcher]
    }
}

/// The bots a team can have, how strong each is and why, and the roles Heron would give the ones
/// named (or the ones it would pick).
async fn plan(State(st): super::S, Json(b): Json<TeamBody>) -> super::ApiResult {
    let (cfg, store) = (st.app.cfg(), &st.app.store);
    let picks = if b.members.is_empty() { crate::team::suggest(&cfg, store).map_err(failed)? } else { b.members };
    let bots = picks.iter().map(|p| crate::team::candidate(&cfg, store, p)).collect::<Result<Vec<_>>>().map_err(failed)?;
    let roles = crate::team::assign(&bots).ok().map(|[lead, builder, reviewer, researcher]| json!({"lead": lead, "builder": builder, "reviewer": reviewer, "researcher": researcher}));
    Ok(Json(json!({"members": bots, "roles": roles, "benchmarks_read": crate::team::roles::benchmarks_read()})))
}

async fn start_team(State(st): super::S, Json(b): Json<TeamBody>) -> std::result::Result<(StatusCode, Json<Value>), super::ApiError> {
    let goal = b.goal.trim();
    if goal.is_empty() {
        return Err(super::bad("Say what the team should do."));
    }
    if crate::risk_notice::blocks(&st.app.store) {
        return Err(super::ApiError(StatusCode::PRECONDITION_REQUIRED, "risk_notice_not_accepted".into()));
    }
    let copy = b.copy.then(|| b.folder.as_deref().map(str::trim).filter(|f| !f.is_empty()).map(crate::permissions::expand_tilde).unwrap_or_else(|| st.app.workspace.clone()));
    let (session_id, run_id) = start(&st, goal, Some(b.members), b.roles.map(Into::into), true, copy).await.map_err(failed)?;
    Ok((StatusCode::CREATED, Json(json!({"session_id": session_id, "run_id": run_id}))))
}

/// What a phone asks a team for. The folder and the roles are chosen at the Mac.
#[derive(Deserialize)]
pub(super) struct PhoneTeam {
    goal: String,
    /// Who works on it: ids of saved agents, or `heron`.
    agents: Vec<String>,
}

/// Start a team from a paired phone. Its bots are held to the phone's ceiling.
pub(super) async fn start_from_phone(State(st): super::S, Json(b): Json<PhoneTeam>) -> std::result::Result<(StatusCode, Json<Value>), super::ApiError> {
    let goal = b.goal.trim();
    if goal.is_empty() {
        return Err(super::bad("Say what the team should do."));
    }
    if crate::risk_notice::blocks(&st.app.store) {
        return Err(super::ApiError(StatusCode::PRECONDITION_REQUIRED, "risk_notice_not_accepted".into()));
    }
    let mut picks: Vec<Pick> = vec![];
    for id in b.agents {
        let pick = if id == "heron" { Pick { agent: None, account: Some(SETTINGS.into()) } } else { Pick { agent: Some(id), account: None } };
        if !picks.contains(&pick) {
            picks.push(pick);
        }
    }
    let size = crate::team::MIN_MEMBERS..=crate::team::MAX_MEMBERS;
    if !size.contains(&picks.len()) {
        return Err(super::bad(&format!("Pick {} to {} bots.", size.start(), size.end())));
    }
    let (session_id, run_id) = start_as(&st, goal, Some(picks), None, Origin::Phone, None).await.map_err(|e| match e.to_string().as_str() {
        "unknown_agent" => failed(e),
        _ => {
            eprintln!("heron: a team asked for from the phone was not started: {}", crate::util::redact_secrets(&format!("{e:#}")));
            super::ApiError(StatusCode::CONFLICT, "Your computer couldn't start this team. Check there that each bot's model is ready.".into())
        }
    })?;
    Ok((StatusCode::CREATED, Json(json!({"session_id": session_id, "run_id": run_id}))))
}

fn team_json(st: &super::ServerState, mut team: Team) -> Value {
    let busy = st.running.lock().unwrap().contains_key(&team.session);
    // A run that was stopped, or a Heron that quit, leaves "working" behind.
    if team.status == Status::Working && !busy {
        team.status = Status::Stopped;
    }
    let (cfg, store) = (st.app.cfg(), &st.app.store);
    let agents = crate::agents::list(store).unwrap_or_default();
    let so_far = busy.then(|| st.app.events.text_since(&team.session, team.turn_after));
    let members: Vec<Value> = team
        .members
        .iter()
        .map(|m| {
            let character = super::office::character(m);
            let look = match agents.iter().find(|a| a.id == character) {
                Some(agent) => agent.look(),
                None if character == "heron" => crate::looks::heron(store),
                None => crate::looks::Look::from_seed(&m.name),
            };
            json!({"name": m.name, "agent": m.agent, "character": character, "look": look, "roles": m.roles, "model": crate::team::model_of(&cfg, store, m), "account": m.current_account(),
                "account_name": crate::team::account_name(store, m.current_account()), "standing_in": m.covering.is_some()})
        })
        .collect();
    let copy = crate::project_copy::of(store, &team.session).ok().flatten().map(|c| json!({"path": c.path, "branch": c.branch, "state": c.state}));
    json!({"session_id": team.session, "copy": copy, "title": store.session_title(&team.session), "status": team.status, "busy": busy, "turn": busy.then_some(team.turn),
        "turn_text": so_far.as_ref().map(|s| &s.0), "seq": so_far.as_ref().map(|s| s.1), "members": members, "tasks": team.tasks})
}

/// A member's name for a phone. Teams from before could name one after its account.
pub(super) fn short_name(st: &super::ServerState, member: &crate::team::Member) -> String {
    if member.agent.is_some() || crate::accounts::plain(&member.name).is_some() {
        return member.name.clone();
    }
    crate::team::spoken_account(&st.app.store, &member.account)
}

/// What a phone is told about a team: who is in it, what each does, and how far they are. Not the accounts
/// they work with or where their files are.
fn for_phone(st: &super::ServerState, team: Team) -> Value {
    let names: Vec<(String, String)> = team.members.iter().map(|m| (m.name.clone(), short_name(st, m))).collect();
    let short = |name: &Value| names.iter().find(|(own, _)| name == own.as_str()).map_or("", |(_, short)| short);
    let whole = team_json(st, team);
    let list = |field: &str| whole[field].as_array().cloned().unwrap_or_default();
    let members: Vec<Value> = list("members").iter().map(|m| json!({"name": short(&m["name"]), "character": m["character"], "look": m["look"], "roles": m["roles"]})).collect();
    let tasks: Vec<Value> = list("tasks").iter().map(|t| json!({"id": t["id"], "title": t["title"], "owner": short(&t["owner"]), "state": t["state"]})).collect();
    json!({"session_id": whole["session_id"], "title": whole["title"], "status": whole["status"], "busy": whole["busy"], "turn": whole["turn"], "members": members, "tasks": tasks})
}

pub(super) async fn get_for_phone(State(st): super::S, Path(id): Path<String>) -> super::ApiResult {
    Ok(Json(for_phone(&st, team_of(&st, &id)?)))
}

pub(super) async fn list_for_phone(State(st): super::S) -> super::ApiResult {
    Ok(Json(json!({"teams": all_teams(&st)?.into_iter().map(|team| for_phone(&st, team)).collect::<Vec<_>>()})))
}

fn team_of(st: &super::ServerState, id: &str) -> std::result::Result<Team, super::ApiError> {
    crate::team::load(&st.app.store, id)?.ok_or_else(|| super::ApiError(StatusCode::NOT_FOUND, "That is not a team's chat.".into()))
}

/// Every team, the one that changed last first.
fn all_teams(st: &super::ServerState) -> Result<Vec<Team>> {
    Ok(crate::team::sessions(&st.app.store)?.iter().filter_map(|id| crate::team::load(&st.app.store, id).ok().flatten()).collect())
}

async fn get_team(State(st): super::S, Path(id): Path<String>) -> super::ApiResult {
    Ok(Json(team_json(&st, team_of(&st, &id)?)))
}

async fn list_teams(State(st): super::S) -> super::ApiResult {
    Ok(Json(json!({"teams": all_teams(&st)?.into_iter().map(|team| team_json(&st, team)).collect::<Vec<_>>()})))
}

// ---------- the skill check ----------

/// Checks in progress and how the last one of each account and model ended, when it failed.
#[derive(Default)]
pub(super) struct SkillChecks(Mutex<HashMap<(String, String), Option<String>>>);

#[derive(Deserialize, Default)]
#[serde(default)]
struct CheckBody {
    /// Empty: the account's own model.
    model: String,
}

fn check_target(st: &super::ServerState, account: &str, model: &str) -> Result<(String, Arc<dyn crate::llm::Llm>)> {
    let cfg = st.app.cfg();
    let model = model.trim();
    if account == SETTINGS {
        return Ok((if model.is_empty() { crate::accounts::settings_model(&cfg).to_string() } else { model.into() }, st.app.llm.clone()));
    }
    let found = crate::accounts::get(&st.app.store, account)?;
    if let Some(why) = crate::accounts::blocker(&found) {
        anyhow::bail!("{why}");
    }
    let cfg = crate::accounts::config_for(&cfg, &found, Some(model));
    Ok((cfg.llm.model.clone(), crate::accounts::client(&cfg, &st.app.store)?))
}

fn check_json(st: &super::ServerState, account: &str, model: &str) -> Value {
    let checks = st.skill_checks.0.lock().unwrap();
    let state = checks.get(&(account.to_string(), model.to_string()));
    json!({"account": account, "model": model, "running": state.is_some_and(Option::is_none), "error": state.cloned().flatten(), "last": crate::team::check::last(&st.app.store, account, model)})
}

/// Ask the account's model Heron's eight questions. It uses the account, so only the owner starts it.
async fn start_check(State(st): super::S, Path(id): Path<String>, headers: HeaderMap, Json(b): Json<CheckBody>) -> std::result::Result<(StatusCode, Json<Value>), super::ApiError> {
    super::connectors::local_connector_admin(&st, &headers)?;
    let (model, llm) = check_target(&st, &id, &b.model).map_err(failed)?;
    let key = (id.clone(), model.clone());
    {
        let mut checks = st.skill_checks.0.lock().unwrap();
        if checks.get(&key).is_some_and(Option::is_none) {
            return Err(super::ApiError(StatusCode::CONFLICT, "This check is already running.".into()));
        }
        checks.insert(key.clone(), None);
    }
    let state = st.clone();
    tokio::spawn(async move {
        let named = Some(key.1.as_str()).filter(|m| !m.is_empty());
        let run = tokio::time::timeout(Duration::from_secs(900), crate::team::check::run(llm.as_ref(), named)).await;
        let ended = match run {
            Ok(Ok(scores)) => crate::team::check::save(&state.app.store, &key.0, &crate::team::check::Checked { at: crate::util::now_ts(), model: key.1.clone(), scores }).map_err(|e| e.to_string()),
            Ok(Err(e)) => Err(format!("{e:#}")),
            Err(_) => Err("The check took longer than 15 minutes.".into()),
        };
        let mut checks = state.skill_checks.0.lock().unwrap();
        match ended {
            Ok(()) => checks.remove(&key),
            Err(why) => checks.insert(key, Some(why)),
        };
    });
    Ok((StatusCode::ACCEPTED, Json(check_json(&st, &id, &model))))
}

async fn get_check(State(st): super::S, Path(id): Path<String>, Query(b): Query<CheckBody>) -> super::ApiResult {
    let (model, _) = check_target(&st, &id, &b.model).map_err(failed)?;
    Ok(Json(check_json(&st, &id, &model)))
}

pub(super) fn routes() -> Router<Arc<super::ServerState>> {
    Router::new()
        .route("/teams", get(list_teams).post(start_team))
        .route("/teams/plan", post(plan))
        .route("/teams/{id}", get(get_team))
        .route("/accounts/{id}/skill-check", post(start_check).get(get_check))
}

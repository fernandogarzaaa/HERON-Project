//! The office: who is there, how each one looks, and what each one is really doing.
//!
//! Nothing here is stored. An agent's state is read from the runs in progress, the approvals that wait,
//! and the last event each conversation published, so the office cannot show work that is not happening.

use super::*;
use crate::accounts::SETTINGS;
use crate::events::BusEvent;
use crate::looks::Look;
use crate::office_room as plans;
use crate::small_talk;
use crate::team::{Status, Team};
use std::collections::HashSet;

/// Three.js (MIT), the characters, the room and the office itself, as one script. The page puts it in an inline
/// element, so the page's content policy stays as strict as it was: no script is ever loaded from an address. The
/// characters, the room and its furniture are the ones the Mac app draws.
const SCENE_JS: &str = concat!(
    include_str!("../../assets/office/three.min.js"),
    "\nglobalThis.HeronPictures = ",
    include_str!("../../shared/HeronAvatar/Characters/pictures.json"),
    ";\n",
    include_str!("../../shared/HeronAvatar/Characters/characters.js"),
    include_str!("../../shared/HeronAvatar/Characters/room.js"),
    include_str!("../../assets/office/figure.js"),
    include_str!("../../assets/office/office.js"),
    include_str!("../../assets/office/decorate.js"),
);

/// Longer than any model should take over a sofa.
const PATIENCE: Duration = Duration::from_secs(120);

/// How long a finished job shows as done, and a failed one as failed.
const DONE: Duration = Duration::from_secs(20);
const FAILED: Duration = Duration::from_secs(10 * 60);
/// A run nothing holds (a phone or Shortcuts turn) counts as going this long after its last event.
const QUIET: Duration = Duration::from_secs(120);
/// How far back a team that waits for the owner, or its board, is still shown.
const TEAM_DAYS: i64 = 2 * 24 * 3600;

/// What the seasons, the weather and the visitors look like, for the page to draw.
const LAKE_PICTURES: &str = include_str!("../../shared/HeronLake/Lake/lake.json");

/// How many characters an office shows (`MAX` in office.js, `OfficeStage.most`).
const SHOWN: usize = 12;

/// What one agent is doing, most pressing first: an agent with several runs shows the first.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, serde::Serialize)]
#[serde(rename_all = "snake_case")]
enum Doing {
    Waiting,
    Working,
    Talking,
    Thinking,
    Listening,
    Error,
    Done,
    Idle,
}

#[derive(Debug, Clone)]
struct Activity {
    doing: Doing,
    session: Option<String>,
    /// The tool in use, or the one that waits, and what it is used on.
    tool: Option<String>,
    detail: Option<String>,
    team: bool,
    outside: bool,
}

impl Activity {
    fn new(doing: Doing, session: &str) -> Self {
        Activity { doing, session: Some(session.into()), tool: None, detail: None, team: false, outside: false }
    }

    fn using(mut self, tool: Option<&str>, detail: Option<&str>) -> Self {
        self.tool = tool.map(str::to_string);
        self.detail = detail.map(|d| crate::util::preview(d, 120));
        self
    }
}

/// What a conversation is doing, from the last thing it published. None: nothing worth showing.
fn activity(store: &crate::store::Store, session: &str, last: Option<&BusEvent>, going: bool, asks: Option<&Value>) -> Option<Activity> {
    let act = |doing| Activity::new(doing, session);
    if let Some(ask) = asks {
        return Some(act(Doing::Waiting).using(ask["tool"].as_str(), ask["summary"].as_str()));
    }
    let Some(last) = last else { return going.then(|| act(Doing::Thinking)) };
    let age = last.at.elapsed();
    match last.kind() {
        // Only a finished job is worth celebrating, not an answer to "hi".
        "done" if !going => (age < DONE && store.is_finished_job(&last.run_id)).then(|| act(Doing::Done)),
        "error" if !going => (age < FAILED).then(|| act(Doing::Error)),
        "cancelled" if !going => None,
        _ if !going && age > QUIET => None,
        "text" => Some(act(Doing::Talking)),
        "tool_start" => Some(act(Doing::Working).using(last.json["name"].as_str(), last.json["summary"].as_str())),
        _ => Some(act(Doing::Thinking)),
    }
}

/// Which character a team member is: its agent, Heron for Heron's own model, or a guest for a bare account.
pub(super) fn character(member: &crate::team::Member) -> String {
    match &member.agent {
        Some(agent) => agent.clone(),
        None if member.account == SETTINGS => "heron".into(),
        None => format!("account:{}", member.account),
    }
}

/// The states of a team's members. The one whose turn it is does what the chat does; the rest listen.
/// A finished job is celebrated by those in `took`, who had a turn in it.
fn team_states(team: &Team, now: Option<Activity>, busy: bool, took: &HashSet<String>) -> Vec<Activity> {
    let quiet = |doing| Activity::new(doing, &team.session);
    let turn = team.turn.min(team.members.len().saturating_sub(1));
    (0..team.members.len())
        .map(|i| {
            let mut a = match (&now, busy) {
                (Some(now), true) if i == turn => now.clone(),
                (_, true) => quiet(Doing::Listening),
                // It asked something, or reached a limit, and goes on when the owner writes.
                (_, false) if team.status == Status::Waiting => quiet(if i == turn { Doing::Waiting } else { Doing::Idle }),
                (Some(now), false) if now.doing == Doing::Done && took.contains(&team.members[i].name) => now.clone(),
                (Some(now), false) if now.doing != Doing::Done && i == turn => now.clone(),
                _ => quiet(Doing::Idle),
            };
            a.team = busy;
            a
        })
        .collect()
}

pub(super) async fn get_office(State(st): super::S) -> super::ApiResult {
    Ok(Json(office(&st)?))
}

/// The states that count as work.
pub(super) const WORKS: &[&str] = &["working", "talking", "thinking", "listening"];

/// The office, with how many agents work right now and how many questions wait. A run ends a moment after it says so,
/// so `over` names a conversation that no longer counts.
pub(super) fn counted(st: &super::ServerState, over: Option<&str>) -> Result<(Value, (usize, usize))> {
    let office = office(st)?;
    let works = |a: &&Value| a["state"].as_str().is_some_and(|s| WORKS.contains(&s)) && !(over.is_some() && a["session_id"].as_str() == over);
    let working = office["agents"].as_array().map_or(0, |agents| agents.iter().filter(works).count());
    let waiting = st.approvals.lock().unwrap().len() + st.app.store.pending_approvals()?.len();
    Ok((office, (working, waiting)))
}

/// Only the numbers, for a phone's widgets.
pub(super) fn counts(st: &super::ServerState, over: Option<&str>) -> Result<(usize, usize)> {
    counted(st, over).map(|(_, counts)| counts)
}

fn office(st: &super::ServerState) -> Result<Value> {
    let store = &st.app.store;
    let last = st.app.events.latest();
    let running: HashSet<String> = st.running.lock().unwrap().keys().cloned().collect();
    let going = |sid: &str| running.contains(sid) || st.app.runs.contains(sid);
    let asks: HashMap<String, Value> = st.approvals.lock().unwrap().values().map(|p| (p.session_id.clone(), p.event.clone())).collect();
    let mut found: HashMap<String, Vec<Activity>> = HashMap::new();
    let mut guests: Vec<(String, String)> = vec![];
    let mut board = Value::Null;

    let mut sessions: HashSet<String> = last.keys().chain(running.iter()).chain(asks.keys()).cloned().collect();
    let mut teams = vec![];
    for s in store.list_sessions(100, false)? {
        if crate::util::now_ts() - s.updated_at < TEAM_DAYS || running.contains(&s.id) {
            if let Ok(Some(team)) = crate::team::load(store, &s.id) {
                sessions.remove(&s.id);
                teams.push((team, s.title));
            }
        }
    }
    // The newest team at work is on the board, or the newest one when none is.
    teams.sort_by_key(|(t, _)| !running.contains(&t.session));
    let outside = |sid: &str| store.kv_get(&format!("tainted:{sid}")).is_some();
    for (team, title) in teams {
        let sid = &team.session;
        let (busy, seen) = (running.contains(sid), outside(sid));
        if board.is_null() && (busy || !team.tasks.is_empty()) {
            board = json!({"session_id": sid, "title": title, "busy": busy, "tasks": team.tasks.iter().map(|t| json!({"title": t.title, "owner": t.owner, "state": t.state})).collect::<Vec<_>>()});
        }
        let end = last.get(sid);
        let now = activity(store, sid, end.map(|e| &**e), busy, asks.get(sid));
        let took = end.map(|e| st.app.events.took_turns(&e.run_id)).unwrap_or_default();
        for (member, mut state) in team.members.iter().zip(team_states(&team, now, busy, &took)) {
            state.outside = seen;
            let id = character(member);
            if member.agent.is_none() && id != "heron" && state.doing != Doing::Idle && !guests.iter().any(|(g, _)| *g == id) {
                guests.push((id.clone(), member.name.clone()));
            }
            found.entry(id).or_default().push(state);
        }
    }
    for sid in sessions {
        if crate::team::is_member(store, &sid) || crate::team::is_team(store, &sid) {
            continue;
        }
        if let Some(mut a) = activity(store, &sid, last.get(&sid).map(|e| &**e), going(&sid), asks.get(&sid)) {
            a.outside = outside(&sid);
            let own = crate::agents::session_agent(store, &sid);
            let handed = crate::agents::at_work(&sid);
            // Those it was handed to do it, and the chat's own agent waits for the answer. A question
            // belongs to the one that asks it.
            let asks = crate::agents::who_asks(&sid).filter(|_| a.doing == Doing::Waiting).unwrap_or_else(|| own.clone());
            for who in handed.iter().filter(|who| **who != asks) {
                found.entry(who.clone()).or_default().push(Activity { outside: a.outside, ..Activity::new(Doing::Working, &sid) });
            }
            if !handed.is_empty() && (asks != own || a.doing != Doing::Waiting) {
                found.entry(own).or_default().push(Activity { outside: a.outside, ..Activity::new(Doing::Listening, &sid) });
            }
            if handed.is_empty() || a.doing == Doing::Waiting {
                found.entry(asks).or_default().push(a);
            }
        }
    }
    // Put off until the owner is back, but still waiting for them.
    for p in store.pending_approvals()? {
        let mut a = Activity::new(Doing::Waiting, &p.session_id).using(Some(&p.tool), Some(&p.summary));
        a.outside = p.tainted;
        let who = crate::agents::who_asks(&p.session_id).unwrap_or_else(|| crate::agents::session_agent(store, &p.session_id));
        found.entry(who).or_default().push(a);
    }

    let agents = crate::agents::list(store)?;
    // A conversation whose agent was removed runs as Heron.
    let gone: Vec<String> = found.keys().filter(|id| !id.starts_with("account:") && *id != "heron" && !agents.iter().any(|a| a.id == **id)).cloned().collect();
    for id in gone {
        let states = found.remove(&id).unwrap_or_default();
        found.entry("heron".into()).or_default().extend(states);
    }
    let clock = crate::brief::Clock::local_now();
    let today = store.finished_since(clock.day_start)?;
    let mut free = vec![];
    let mut rows = vec![("heron".to_string(), crate::agents::main_agent_name(store), crate::looks::heron(store), true, String::new())];
    rows.extend(agents.iter().map(|a| (a.id.clone(), a.name.clone(), a.look(), true, a.identity.title.clone())));
    rows.extend(guests.into_iter().map(|(id, name)| {
        let look = Look::from_seed(&name);
        (id, name, look, false, String::new())
    }));
    let rows: Vec<Value> = rows
        .into_iter()
        .map(|(id, name, look, saved, title)| {
            let mut states = found.remove(&id).unwrap_or_default();
            states.sort_by(|a, b| a.doing.cmp(&b.doing).then_with(|| a.session.cmp(&b.session)));
            let a = states.into_iter().next().filter(|a| a.doing != Doing::Idle);
            let rank = if saved { crate::levels::rank(store, &id) } else { None };
            let manner = saved.then(|| small_talk::manner(store, &id, agents.iter().find(|a| a.id == id).map_or("", |a| &a.identity.personality)));
            if let (None, Some(manner)) = (&a, manner) {
                let risen = rank.as_ref().filter(|r| r.rose_at >= clock.day_start).map(|r| r.title);
                free.push(small_talk::Free { id: id.clone(), name: name.clone(), manner, today: today.get(&id).map_or(0, |n| *n as usize), risen });
            }
            json!({"rank": rank, "manner": manner, "id": id, "name": name, "title": title, "look": look, "saved": saved, "state": a.as_ref().map_or(Doing::Idle, |a| a.doing),
                "session_id": a.as_ref().and_then(|a| a.session.clone()), "tool": a.as_ref().and_then(|a| a.tool.clone()), "detail": a.as_ref().and_then(|a| a.detail.clone()),
                "team": a.as_ref().is_some_and(|a| a.team), "outside": a.as_ref().is_some_and(|a| a.outside)})
        })
        .collect();
    let rows = pressing_first(rows);
    let choices = crate::lake::choices(store);
    let season = crate::lake::season_now(&choices, &clock.day).1;
    // An office shows its first twelve, so only they talk.
    free.retain(|f| rows.iter().take(SHOWN).any(|r| r["id"] == f.id));
    let talk = if choices.small_talk { small_talk::talk(&free, season, clock.now) } else { None };
    Ok(json!({"agents": rows, "board": board, "talk": talk}))
}

/// An office that can't show everyone shows Heron, then who waits for the owner, then who works or is stuck, then the
/// free ones. While everyone fits, the order stays as it is, and so does each one's desk.
fn pressing_first(mut rows: Vec<Value>) -> Vec<Value> {
    if rows.len() > SHOWN {
        rows[1..].sort_by_key(|row| match row["state"].as_str() {
            Some("waiting") => 0,
            Some("idle") => 2,
            _ => 1,
        });
    }
    rows
}

/// Choose how an agent makes small talk. It changes nothing about its work.
async fn set_manner(State(st): super::S, Path(id): Path<String>, Json(b): Json<Value>) -> super::ApiResult {
    let store = &st.app.store;
    let manner: small_talk::Manner = serde_json::from_value(b["manner"].clone()).map_err(|_| super::bad("Choose cheerful, dry, calm, curious or careful."))?;
    if id != "heron" && !crate::agents::list(store)?.iter().any(|a| a.id == id) {
        return Err(super::ApiError(StatusCode::NOT_FOUND, "That agent is not on this computer.".into()));
    }
    small_talk::set_manner(store, &id, manner)?;
    Ok(Json(json!({"id": id, "manner": manner})))
}

/// The lake on the Today page: the season, the weather and who visits, each with its reason.
pub(super) async fn get_lake(State(st): super::S) -> super::ApiResult {
    let running: HashSet<String> = st.running.lock().unwrap().values().map(|(run, _)| run.clone()).collect();
    let going: Vec<i64> = crate::runs::list(&st.app.store, 100)?
        .into_iter()
        .filter(|r| r.status == "running" && (running.contains(&r.id) || st.app.runs.contains(&r.session_id)))
        .map(|r| r.started)
        .collect();
    let mut lake = crate::lake::now(&st.app.store, &st.app.cfg(), &crate::brief::Clock::local_now(), &going)?;
    // What Heron itself does, as the office says it. The office lists it first.
    lake["heron"] = office(&st)?["agents"][0]["state"].clone();
    Ok(Json(lake))
}

/// Heron reads beside the owner while they work for `minutes`. Nothing else changes.
pub(super) async fn start_focus(State(st): super::S, Json(b): Json<Value>) -> super::ApiResult {
    if b["phase"].is_string() {
        let _ = share_focus(State(st.clone()), Json(b)).await?;
        return get_lake(State(st)).await;
    }
    let minutes = b["minutes"].as_i64().filter(|m| crate::focus::LENGTH.contains(m)).ok_or_else(|| super::bad("Choose between 5 and 180 minutes."))?;
    crate::focus::start(&st.app.store, &crate::brief::Clock::local_now(), minutes)?;
    focus_changed(&st);
    get_lake(State(st)).await
}

/// The one focus timer, as it is after the owner changed it in the Mac app or on the phone. It is company and permits nothing.
pub(super) async fn share_focus(State(st): super::S, Json(b): Json<Value>) -> super::ApiResult {
    let session: crate::focus::Session = serde_json::from_value(b).map_err(|_| super::bad("That is not a focus timer."))?;
    let now = crate::focus::share(&st.app.store, &crate::brief::Clock::local_now(), &session)?.map_err(super::bad)?;
    focus_changed(&st);
    Ok(Json(now))
}

/// So that the other device shows the same timer.
fn focus_changed(st: &super::ServerState) {
    st.app.events.publish("", "", json!({"type": "focus_changed"}));
}

/// Stop early. It is not counted, and nothing is lost.
pub(super) async fn stop_focus(State(st): super::S) -> super::ApiResult {
    crate::focus::stop(&st.app.store, &crate::brief::Clock::local_now())?;
    focus_changed(&st);
    get_lake(State(st)).await
}

async fn lake_pictures() -> Response {
    ([(header::CONTENT_TYPE, "application/json")], LAKE_PICTURES).into_response()
}

/// Change some of the owner's choices about the lake and the small talk.
async fn set_lake(State(st): super::S, Json(b): Json<Value>) -> super::ApiResult {
    let mut choices = json!(crate::lake::choices(&st.app.store));
    for (key, value) in b.as_object().ok_or_else(|| super::bad("Say what to change."))? {
        choices[key] = value.clone();
    }
    let choices: crate::lake::Choices = serde_json::from_value(choices).map_err(|e| super::bad(&format!("That is not a choice for the lake: {e}")))?;
    crate::lake::set_choices(&st.app.store, &choices)?;
    get_lake(State(st)).await
}

/// What the agents have finished: how much each did, and the latest conversations with finished work.
pub(super) async fn finished(State(st): super::S) -> super::ApiResult {
    let by_agent = st.app.store.finished_by_agent()?;
    Ok(Json(json!({"total": by_agent.values().sum::<i64>(), "by_agent": by_agent, "latest": st.app.store.finished_jobs(60)?})))
}

/// The room as the owner arranged it. What a plan leaves out comes from its style.
pub(super) async fn get_room(State(st): super::S) -> super::ApiResult {
    Ok(Json(json!({"plan": plans::load(&st.app.store)})))
}

/// Keep a whole plan (`plan`), or only change the style (`style`), which leaves the owner's furniture where it is.
async fn set_room(State(st): super::S, Json(b): Json<Value>) -> super::ApiResult {
    let store = &st.app.store;
    let plan = match b["style"].as_str() {
        Some(style) if b["plan"].is_null() => plans::set_style(store, style),
        _ => plans::save(store, &b["plan"]),
    };
    Ok(Json(json!({"plan": plan.map_err(|e| bad(&e.to_string()))?})))
}

/// Turn the owner's words into a change to try, made of choices from fixed lists. It starts from `plan` when one is
/// sent, or from the saved one, and saves nothing.
async fn describe_room(State(st): super::S, Json(b): Json<Value>) -> super::ApiResult {
    let words = b["words"].as_str().unwrap_or("").trim();
    if words.is_empty() {
        return Err(bad("Say what you want to change."));
    }
    if words.chars().count() > plans::MAX_WORDS {
        return Err(bad(&format!("Keep it under {} characters.", plans::MAX_WORDS)));
    }
    let now = if b["plan"].is_null() { plans::load(&st.app.store) } else { plans::checked(&b["plan"]).map_err(|e| bad(&e.to_string()))? };
    if crate::risk_notice::blocks(&st.app.store) {
        return Err(ApiError(StatusCode::PRECONDITION_REQUIRED, "risk_notice_not_accepted".into()));
    }
    let model = st.app.cfg().fast_model().to_string();
    let made = tokio::time::timeout(PATIENCE, plans::describe(&*st.app.llm, &model, &now, words)).await;
    let made = made.map_err(|_| ApiError(StatusCode::GATEWAY_TIMEOUT, "The model took too long. Try again.".into()))?;
    let made = made.map_err(|e| ApiError(StatusCode::BAD_GATEWAY, format!("{e:#}")))?;
    {
        let mut total = st.app.usage.lock().unwrap();
        total.prompt_tokens += made.usage.prompt_tokens;
        total.completion_tokens += made.usage.completion_tokens;
    }
    Ok(Json(json!({"change": made.change, "note": made.note})))
}

async fn scene() -> Response {
    ([(header::CONTENT_TYPE, "text/javascript; charset=utf-8"), (header::CACHE_CONTROL, "no-store")], SCENE_JS).into_response()
}

pub(super) fn routes() -> Router<Arc<super::ServerState>> {
    Router::new()
        .route("/office", get(get_office))
        .route("/jobs/finished", get(finished))
        .route("/office/scene.js", get(scene))
        .route("/office/room", get(get_room).post(set_room))
        .route("/office/room/describe", post(describe_room))
        .route("/office/manner/{id}", post(set_manner))
        .route("/lake", get(get_lake).post(set_lake))
        .route("/lake/focus", post(start_focus).delete(stop_focus))
        .route("/lake/pictures", get(lake_pictures))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn an_agent_that_waits_is_never_cut_from_a_full_office() {
        let row = |id: usize, state: &str| json!({"id": id, "state": state});
        let ids = |rows: Vec<Value>| rows.iter().map(|r| r["id"].as_u64().unwrap()).collect::<Vec<_>>();
        let crowd = |n: usize| (0..n).map(|i| row(i, if i == n - 1 { "waiting" } else if i == n - 2 { "working" } else { "idle" })).collect::<Vec<_>>();
        assert_eq!(ids(pressing_first(crowd(SHOWN))), (0..12).collect::<Vec<_>>(), "everyone fits, so nobody moves");
        assert_eq!(ids(pressing_first(crowd(14)))[..5], [0, 13, 12, 1, 2]);
    }
}

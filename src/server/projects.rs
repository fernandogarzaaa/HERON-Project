//! `/api/projects/overview` and `/api/projects/{id}/overview`: what each project holds and how it
//! stands. Projects themselves and their notes are `intelligence_api.rs`.

use super::*;
use crate::inherit::Found;
use crate::projects::found::{self, Ask, Book, Sorted};
use crate::store::project_view::ProjectChat;
use std::collections::HashMap;

/// Files listed for one project.
const MAX_FILES: usize = 50;

/// How a conversation stands, in the order a project shows them.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, serde::Serialize)]
#[serde(rename_all = "snake_case")]
enum Standing {
    Waiting,
    Stopped,
    Working,
    Finished,
}

/// Whether Heron is at work in a conversation, for the owner or by itself.
pub(super) fn working(st: &ServerState, id: &str) -> bool {
    st.running.lock().unwrap().contains_key(id) || st.app.runs.contains(id) || st.app.unattended.contains(id)
}

/// Every question that waits for the owner, by conversation: those a reply stands still for (`live`)
/// and those put aside for later (`parked`, with their number).
fn waiting(st: &ServerState) -> Result<HashMap<String, Vec<Value>>> {
    let mut all: HashMap<String, Vec<Value>> = HashMap::new();
    for p in st.approvals.lock().unwrap().values() {
        let e = &p.event;
        all.entry(p.session_id.clone()).or_default().push(json!({"kind": "live", "id": e["id"], "tool": e["tool"], "summary": e["summary"], "outside": e["tainted"]}));
    }
    for p in st.app.store.pending_approvals()? {
        all.entry(p.session_id.clone()).or_default().push(json!({"kind": "parked", "id": p.id.to_string(), "tool": p.tool, "summary": p.summary, "outside": p.tainted}));
    }
    Ok(all)
}

fn standing(st: &ServerState, chat: &ProjectChat, asks: &HashMap<String, Vec<Value>>) -> Result<Standing> {
    if asks.contains_key(&chat.id) {
        return Ok(Standing::Waiting);
    }
    if working(st, &chat.id) {
        return Ok(Standing::Working);
    }
    // The same test as an open conversation's `interrupted`: the last thing there is no answer.
    let cut = st.app.store.last_message(&chat.id)?.is_some_and(|m| m.role != "assistant" || !m.tool_calls.is_empty());
    Ok(if cut { Standing::Stopped } else { Standing::Finished })
}

fn agent(st: &ServerState, session: &str) -> Value {
    let id = crate::agents::session_agent(&st.app.store, session);
    json!({"id": id, "name": crate::agents::agent_label(&st.app.store, &id)})
}

/// Shown when something was said there, or when it is being said now.
fn begun(st: &ServerState, c: &ProjectChat) -> bool {
    c.messages > 0 || working(st, &c.id)
}

/// Sorting reads other tools' files, so it has a thread of its own. What can't be read is not in the
/// way of the owner's own projects.
async fn found(st: &ServerState) -> Result<(Book, Sorted, Option<String>)> {
    let (store, cfg) = (st.app.store.clone(), st.app.cfg());
    Ok(match tokio::task::spawn_blocking(move || found::sort(&store, &cfg)).await? {
        Ok((book, sorted)) => (book, sorted, None),
        Err(e) => (Book::read(&st.app.store)?, Sorted::default(), Some(format!("Your other AI tools could not be looked at: {e:#}"))),
    })
}

/// The tools a project's sessions are from, the last used first.
fn tools(sessions: &[Found]) -> Vec<&str> {
    let mut all: Vec<&str> = vec![];
    for f in sessions {
        if !all.contains(&f.tool.as_str()) {
            all.push(&f.tool);
        }
    }
    all
}

fn asks(st: &ServerState, book: &Book) -> Result<Vec<Value>> {
    let name = |id: i64| -> Result<Option<String>> { Ok(st.app.store.project(id)?.filter(|p| !p.archived).map(|p| p.name)) };
    let mut out = vec![];
    for a in &book.asks {
        match a {
            Ask::Join { from, into } => {
                if let (Some(one), Some(other)) = (name(*from)?, name(*into)?) {
                    out.push(json!({"id": a.id(), "kind": "join", "one": one, "project": other}));
                }
            }
            Ask::Put { title, tool, into, .. } => {
                if let Some(project) = name(*into)? {
                    out.push(json!({"id": a.id(), "kind": "put", "one": title, "tool": tool, "project": project}));
                }
            }
        }
    }
    Ok(out)
}

/// Projects Heron finds by itself are made here, when the owner looks.
async fn overview(State(st): S) -> ApiResult {
    let store = &st.app.store;
    let (book, sorted, problem) = found(&st).await?;
    let waits = waiting(&st)?;
    let made = store.project_artifact_counts()?;
    let mut chats: HashMap<i64, Vec<ProjectChat>> = HashMap::new();
    for c in store.project_chats(None)?.into_iter().filter(|c| !c.archived && begun(&st, c)) {
        chats.entry(c.project_id).or_default().push(c);
    }
    let mut out = vec![];
    for p in store.projects()? {
        let own = chats.remove(&p.id).unwrap_or_default();
        let mut first: Option<(Standing, &ProjectChat)> = None;
        let mut agents: Vec<Value> = vec![];
        for c in &own {
            let s = standing(&st, c, &waits)?;
            if first.is_none_or(|(best, _)| s < best) {
                first = Some((s, c));
            }
            let a = agent(&st, &c.id);
            if !agents.contains(&a) {
                agents.push(a);
            }
        }
        let (results, last_result_at) = made.get(&p.id).copied().unwrap_or((0, 0));
        let sessions = sorted.projects.get(&p.id).map(Vec::as_slice).unwrap_or_default();
        out.push(json!({
            "found": book.projects.get(&p.id).map(|o| json!({"made": o.made, "about": o.about, "tools": tools(sessions), "sessions": sessions.len()})),
            "project": p, "chats": own.len(), "results": results, "agents": agents,
            "last_result_at": (results > 0).then_some(last_result_at),
            "changed_at": own.iter().map(|c| c.updated_at).max().unwrap_or(0).max(sessions.first().map_or(0, |f| f.last_activity)).max(if sessions.is_empty() { p.updated_at } else { 0 }),
            "state": first.map(|(s, _)| s), "state_chat": first.map(|(_, c)| c.title.clone()),
        }));
    }
    out.sort_by_key(|v| std::cmp::Reverse(v["changed_at"].as_i64()));
    let finding = json!({"allowed": st.app.cfg().inherit.enabled, "on": !book.off, "ai": book.ai, "asks": asks(&st, &book)?, "loose": sorted.loose.len(), "problem": problem});
    Ok(Json(json!({"projects": out, "finding": finding})))
}

async fn one(State(st): S, Path(id): Path<i64>) -> ApiResult {
    let store = &st.app.store;
    let Some(project) = store.project(id)? else { return Err(ApiError(StatusCode::NOT_FOUND, "That project does not exist.".into())) };
    let asks = waiting(&st)?;
    let (mut chats, mut needs) = (vec![], vec![]);
    for c in store.project_chats(Some(id))?.iter().filter(|c| begun(&st, c)) {
        let who = agent(&st, &c.id);
        for ask in asks.get(&c.id).into_iter().flatten() {
            let mut ask = ask.clone();
            ask["session_id"] = json!(c.id);
            ask["session_title"] = json!(c.title);
            ask["agent"] = who.clone();
            needs.push(ask);
        }
        let outside = store.kv_read(&format!("tainted:{}", c.id))?.is_some();
        chats.push((standing(&st, c, &asks)?, json!({"id": c.id, "title": c.title, "updated_at": c.updated_at, "archived": c.archived, "agent": who, "outside": outside})));
    }
    // What waits and what runs comes first; among equals the last changed stays first.
    chats.sort_by_key(|(s, _)| *s);
    let chats: Vec<Value> = chats.into_iter().map(|(s, mut c)| { c["state"] = json!(s); c }).collect();
    let results: Vec<Value> = store.project_artifacts(id)?.iter().map(|a| super::artifacts::describe(&st, a)).collect();
    let files: Vec<Value> = crate::changes::files_of(&st.app.cfg(), store, &store.sessions_of_project(id)?, MAX_FILES)?
        .iter()
        .map(|f| json!({"path": f.path, "session_id": f.row.session_id, "updated_at": f.row.ts, "outside": f.row.tainted}))
        .collect();
    let (book, mut sorted, problem) = found(&st).await?;
    let mut sessions = vec![];
    for f in sorted.projects.remove(&id).unwrap_or_default() {
        // The conversation that went on with it, if it is still there.
        let continued = store.kv_read(&crate::proactive::session::record_key(&f.key))?.and_then(|v| v.split_once(' ').map(|(_, sid)| sid.to_string())).filter(|sid| store.session_exists(sid));
        let mut v = serde_json::to_value(&f).map_err(anyhow::Error::from)?;
        v["continued_in"] = json!(continued);
        sessions.push(v);
    }
    let found = book.projects.get(&id).map(|o| json!({"made": o.made, "about": o.about, "places": o.places.iter().map(|p| &p.name).collect::<Vec<_>>(), "sessions": sessions, "problem": problem}));
    let page = page_session(&st, id)?.map(|sid| json!({"artifact_id": results.iter().find(|a| a["session_id"] == sid.as_str()).map(|a| a["id"].clone()), "session_id": sid}));
    Ok(Json(json!({"project": project, "waiting": needs, "chats": chats, "results": results, "files": files, "notes": store.project_context(id)?, "found": found, "together": page})))
}

/// The conversation that keeps the project's one page, while it is still in the project.
fn page_session(st: &ServerState, project: i64) -> Result<Option<String>> {
    let Some(sid) = st.app.store.kv_read(&format!("project_page:{project}"))? else { return Ok(None) };
    Ok((st.app.store.session_project(&sid)? == Some(project)).then_some(sid))
}

const TOGETHER: &str = "Put this project together on one page for me. Look through everything in the project first, also what came from outside. \
    Keep it in one document with these parts: In short, Done, Decided, Still open. Say after each point which conversation or result it comes from, and say what you could not find. \
    If this conversation already has that page, update it.";

/// Where "Put it together" works, and the message it starts with. The app sends the message, so it is
/// the owner's and goes the way of every other one.
async fn together(State(st): S, Path(id): Path<i64>) -> ApiResult {
    let store = &st.app.store;
    let Some(project) = store.project(id)? else { return Err(ApiError(StatusCode::NOT_FOUND, "That project does not exist.".into())) };
    if project.archived {
        return Err(ApiError(StatusCode::CONFLICT, "Restore the project first.".into()));
    }
    let sid = match page_session(&st, id)? {
        Some(sid) if working(&st, &sid) => return Err(ApiError(StatusCode::CONFLICT, "Heron is already working on this page.".into())),
        Some(sid) => sid,
        None => {
            let sid = store.create_session_in_project(id)?;
            store.set_session_title(&sid, &format!("{} on one page", project.name))?;
            store.kv_set(&format!("project_page:{id}"), &sid)?;
            sid
        }
    };
    Ok(Json(json!({"session_id": sid, "message": TOGETHER})))
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct FindBody {
    on: Option<bool>,
    ai: Option<bool>,
}

async fn find(State(st): S, Json(b): Json<FindBody>) -> ApiResult {
    found::choose(&st.app.store, b.on, b.ai)?;
    Ok(Json(json!({"ok": true})))
}

async fn judge(State(st): S) -> ApiResult {
    Ok(Json(json!({"looked": found::judge(&st.app).await?})))
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct AnswerBody {
    yes: bool,
}

async fn answer(State(st): S, Path(id): Path<String>, Json(b): Json<AnswerBody>) -> ApiResult {
    if !found::answer(&st.app.store, &id, b.yes)? {
        return Err(ApiError(StatusCode::NOT_FOUND, "That question is no longer open.".into()));
    }
    Ok(Json(json!({"ok": true})))
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct SeparateBody {
    place: usize,
}

async fn separate(State(st): S, Path(id): Path<i64>, Json(b): Json<SeparateBody>) -> ApiResult {
    let made = found::separate(&st.app.store, id, b.place).map_err(|e| ApiError(StatusCode::CONFLICT, format!("{e:#}")))?;
    Ok(Json(json!({"project_id": made})))
}

pub(super) fn routes() -> Router<Arc<ServerState>> {
    Router::new().route("/projects/overview", get(overview))
        .route("/projects/{id}/overview", get(one))
        .route("/projects/{id}/together", post(together))
        .route("/projects/{id}/separate", post(separate))
        .route("/projects/find", post(find))
        .route("/projects/find/judge", post(judge))
        .route("/projects/find/asks/{id}", post(answer))
}

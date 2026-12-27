//! Session-inheritance routes (docs/designs/session-inheritance.md).

use super::*;
use super::chat::{Turn, WebApprover};
use crate::accounts::SETTINGS;
use crate::agent::{Agent, Event, EventSink, Origin};
use crate::config::OnLimit;
use crate::inherit::route::{self, Next, Out};
use crate::inherit::{self, Stop};
use crate::permissions::{Approval, ApprovalRequest, Effect};
// Holds which conversation continues a session, and the session's last change when it began.
use crate::proactive::session::record_key;

/// The conversation that continues a session.
pub(super) struct Continued {
    pub session_id: String,
    /// None when the session was already being continued: the same conversation is returned.
    pub run_id: Option<String>,
    /// The model account that goes on with the work.
    pub account: String,
}

/// The most accounts one turn moves through.
const MAX_MOVES: usize = 4;
/// How often sessions of other tools are looked at for a new limit.
const WATCH_EVERY: Duration = Duration::from_secs(60);
/// A limit older than this is left for the owner to pick up.
const FRESH_SECS: i64 = 2 * 3600;

/// Two approvals of one session must not start two conversations.
static STARTING: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());

/// Continue a session in a new conversation, tainted before its first turn. The owner's
/// approval is the caller's job: this starts work. Without `account`, a session that stopped at a
/// usage limit goes to an account on another login, and any other to the model in Settings. With
/// `copy` it works in its own copy of the session's project, from the session's branch.
pub(super) async fn continue_session(st: &Arc<ServerState>, key: &str, account: Option<&str>, copy: bool) -> std::result::Result<Continued, ApiError> {
    begin(st, key, account, copy, true, Turn::Typed).await
}

/// The same for an offer the owner approved. One that was finished since is not work any more.
pub(super) async fn continue_unfinished(st: &Arc<ServerState>, key: &str) -> std::result::Result<Continued, ApiError> {
    begin(st, key, None, false, false, Turn::Typed).await
}

async fn begin(st: &Arc<ServerState>, key: &str, account: Option<&str>, copy: bool, finished_too: bool, turn: Turn) -> std::result::Result<Continued, ApiError> {
    if crate::risk_notice::blocks(&st.app.store) {
        return Err(ApiError(StatusCode::PRECONDITION_REQUIRED, "risk_notice_not_accepted".into()));
    }
    let _one = STARTING.lock().await;
    let (cfg, wanted) = (st.app.cfg(), key.to_string());
    let detail = tokio::task::spawn_blocking(move || inherit::find(&cfg, &wanted)).await.map_err(anyhow::Error::from)??;
    let Some(detail) = detail else {
        return Err(ApiError(StatusCode::NOT_FOUND, "That session is no longer on this computer.".into()));
    };
    let store = &st.app.store;
    // A session that changed since was picked up again in its own tool, and may be continued anew.
    let changed = detail.found.last_activity.to_string();
    if let Some((at, sid)) = store.kv_read(&record_key(key))?.as_deref().and_then(|v| v.split_once(' ')) {
        if at == changed && store.session_exists(sid) {
            return Ok(Continued { session_id: sid.to_string(), run_id: None, account: route::name(store, &route::current(store, sid)?) });
        }
    }
    match detail.found.stop {
        Stop::Running => return Err(ApiError(StatusCode::CONFLICT, format!("{} is still working on that session.", detail.found.tool))),
        Stop::Refused => return Err(ApiError(StatusCode::CONFLICT, "The provider declined that request, so Heron doesn't pass it to another one.".into())),
        Stop::Finished if !finished_too => return Err(ApiError(StatusCode::CONFLICT, "That session is already finished.".into())),
        Stop::Finished | Stop::Limited { .. } | Stop::Interrupted | Stop::Failed { .. } => {}
    }
    let limited = matches!(detail.found.stop, Stop::Limited { .. });
    let to = match account {
        Some(id) => {
            if id != SETTINGS {
                let chosen = crate::accounts::get(store, id).map_err(|_| ApiError(StatusCode::NOT_FOUND, "That account is not on this computer.".into()))?;
                if let Some(why) = crate::accounts::blocker(&chosen) {
                    return Err(ApiError(StatusCode::CONFLICT, why));
                }
            }
            id.to_string()
        }
        None if limited => match route::next(&st.app.cfg(), store, &Out::tool(detail.found.provider), turn != Turn::SelfStarted)? {
            Some(next) => next.id,
            None => return Err(ApiError(StatusCode::CONFLICT, format!("{} is at its usage limit, and no other model account can take over now. Add one first.", detail.found.tool))),
        },
        None => SETTINGS.into(),
    };
    // One the owner picked on the page is a conversation of theirs, so it is in the chat history.
    let origin = if finished_too { Origin::User } else { Origin::Proactive };
    let session = Session::create_with_origin(store, &format!("↪ {}", detail.found.title), origin)?;
    let sid = session.id.clone();
    if copy {
        if let Err(e) = own_copy(st, &sid, &detail.found).await {
            let _ = store.delete_session(&sid);
            return Err(ApiError(StatusCode::CONFLICT, format!("{e:#}")));
        }
    }
    store.kv_set(&format!("tainted:{sid}"), "1")?;
    session.tainted.store(true, std::sync::atomic::Ordering::SeqCst);
    crate::accounts::bind_session(store, &sid, &to)?;
    store.kv_set(&record_key(key), &format!("{changed} {sid}"))?;
    let name = route::name(store, &to);
    store.audit(&sid, "inherit.continue", key, if turn == Turn::SelfStarted { "auto" } else { "user-local" }, &format!("{} to {name}", detail.found.tool));
    let run_id = cards::start_run_as(st, session, inherit::brief(&detail), turn);
    Ok(Continued { session_id: sid, run_id, account: name })
}

/// A copy of the project the session worked in, from its branch.
async fn own_copy(st: &Arc<ServerState>, sid: &str, found: &inherit::Found) -> Result<()> {
    let (st, sid, folder, title) = (st.clone(), sid.to_string(), found.folder.clone(), found.title.clone());
    // Claude Code writes "HEAD" when it was on no branch.
    let branch = Some(found.branch.clone()).filter(|b| !b.is_empty() && b != "HEAD");
    tokio::task::spawn_blocking(move || crate::project_copy::create_from(&st.app.store, &st.app.cfg(), &sid, std::path::Path::new(&folder), &title, branch.as_deref())).await??;
    Ok(())
}

/// One turn. With [`OnLimit::Ask`], it moves to another model account when its own reaches a usage limit
/// and the owner says yes. Everything stays in the same conversation, so its approvals and its
/// outside-content mark stay too. Without it, [`crate::llm::standby`] has already gone on by itself.
pub(super) async fn run_turn(st: &Arc<ServerState>, agent: &Agent, session: &mut Session, message: &str, sink: &EventSink, run_id: &str, attended: bool) -> Result<String> {
    let store = &st.app.store;
    route::settle(store, &session.id)?;
    let mut input = message.to_string();
    let mut moves = 0;
    let mut shared = session.shared.clone();
    let rule = crate::llm::standby::Rule { attended, ..Default::default() };
    loop {
        let before = session.messages.len();
        let error = match crate::llm::standby::run(rule, agent.run_turn(session, &input, sink)).await {
            Ok(text) => return Ok(text),
            Err(e) => e,
        };
        let cfg = st.app.cfg();
        if !cfg.inherit.enabled || cfg.inherit.on_limit != OnLimit::Ask || moves == MAX_MOVES || crate::accounts::limit_from_error(&format!("{error:#}"), chrono::Local::now()).is_none() {
            return Err(error);
        }
        moves += 1;
        let from = route::current(store, &session.id)?;
        let from_name = route::name(store, &from);
        let Some(to) = route::next(&cfg, store, &Out::account(&cfg, store, &from)?, attended)? else {
            return Err(error.context(format!("{from_name} has reached its usage limit, and no other model account can take over now")));
        };
        if !may_move(st, session, run_id, &from_name, &to).await {
            return Err(error.context(format!("{from_name} has reached its usage limit. The conversation was not moved to {}", to.name)));
        }
        route::hand_over(store, &session.id, &from, &to.id)?;
        store.audit(&session.id, "inherit.move", &to.id, "user-local", &format!("{from_name} to {}", to.name));
        let said = format!("{from_name} has reached its usage limit, so {} goes on with this conversation.", to.name);
        sink(Event::Notice(said.clone()));
        tell(st, "Moved to another account", &said);
        if session.messages.len() == before + 1 && session.messages.last().is_some_and(|m| m.role == "user" && crate::senses::own_words(m.text()) == crate::senses::own_words(&input)) {
            // Nothing was done yet: the same request is simply asked again.
            session.messages.pop();
            store.replace_messages(&session.id, &session.messages)?;
        } else {
            input = "[system notice] The model that was working reached its usage limit, and you are taking over. Carry on with the user's last request from where it stopped. Check what is already done before you repeat a step.".into();
            shared = crate::senses::once_only(&shared);
        }
        session.shared = shared.clone();
    }
}

/// Ask the owner to let a conversation go to another account. Never parked: later it would move
/// nothing. No answer is a no.
async fn may_move(st: &Arc<ServerState>, session: &Session, run_id: &str, from: &str, to: &Next) -> bool {
    let asks = WebApprover { state: st.clone(), session_id: session.id.clone(), run_id: run_id.into(), bot: None, allowed_at: Default::default() };
    let id = uuid::Uuid::new_v4().simple().to_string();
    let request = ApprovalRequest {
        tool: "switch_account".into(),
        summary: format!("Go on with {}", to.name),
        risk: Effect::NetworkEgress,
        detail: format!("{from} has reached its usage limit. {} would get this conversation and go on with it.", to.name),
        tainted: session.tainted.load(std::sync::atomic::Ordering::SeqCst),
        args: json!({"account": to.id}),
        session_id: session.id.clone(),
        always_rule: None,
        once_only: true,
    };
    let answer = asks.wait(&id, &request).await;
    if answer.is_none() {
        st.app.events.publish(&session.id, run_id, json!({"type": "approval_resolved", "id": id, "decision": "deny"}));
    }
    matches!(answer, Some(Approval::Once | Approval::Session | Approval::Always))
}

fn tell(st: &ServerState, title: &str, body: &str) {
    let _ = st.app.store.add_inbox(title, body);
    st.app.notify(&st.app.cfg(), title, body, crate::brief::NoticeKind::Other, crate::alerts::priority_of(title));
}

/// Go on by itself with sessions other tools leave at a usage limit, while `on_limit` is `auto`.
pub(super) async fn watch(st: Arc<ServerState>) {
    loop {
        tokio::time::sleep(WATCH_EVERY).await;
        if let Err(e) = watch_once(&st).await {
            eprintln!("heron: sessions at a usage limit could not be looked at: {e:#}");
        }
    }
}

/// When this began to watch: a limit from before then is the owner's to pick up.
const SINCE: &str = "inherit:watching_since";

/// Start on at most one session. Returns the conversation, if one began.
async fn watch_once(st: &Arc<ServerState>) -> Result<Option<String>> {
    let (cfg, store) = (st.app.cfg(), &st.app.store);
    if !cfg.inherit.enabled || cfg.inherit.on_limit != OnLimit::Auto {
        store.kv_delete(SINCE)?;
        return Ok(None);
    }
    let now = crate::util::now_ts();
    let Some(since) = store.kv_read(SINCE)?.and_then(|t| t.parse::<i64>().ok()) else {
        store.kv_set(SINCE, &now.to_string())?;
        return Ok(None);
    };
    if !st.app.own_background_work() || st.app.paused() || crate::risk_notice::blocks(store) || !crate::usage::Budget::now(store, &cfg).background_allowed() {
        return Ok(None);
    }
    let read = cfg.clone();
    let found = tokio::task::spawn_blocking(move || inherit::unfinished(&read)).await??;
    for f in found {
        let Stop::Limited { resets_at, .. } = f.stop else { continue };
        // Once for each session: a tool may touch its file again without new work in it.
        if f.last_activity < since.max(now - FRESH_SECS) || resets_at.is_some_and(|t| t <= now) || store.kv_read(&record_key(&f.key))?.is_some() {
            continue;
        }
        if route::next(&cfg, store, &Out::tool(f.provider), false)?.is_none() {
            continue;
        }
        let begun = match begin(st, &f.key, None, false, false, Turn::SelfStarted).await {
            Ok(begun) => begun,
            // Picked up again in its own tool since the list was read, or gone.
            Err(ApiError(StatusCode::CONFLICT | StatusCode::NOT_FOUND, _)) => continue,
            Err(ApiError(_, why)) => anyhow::bail!(why),
        };
        tell(st, "Continuing your session", &format!("{} reached its usage limit on \"{}\". {} goes on with it, and asks before it changes anything. Open it from Activity.", f.tool, f.title, begun.account));
        return Ok(Some(begun.session_id));
    }
    Ok(None)
}

/// The tools the directive names, and the unfinished sessions (`?all=true`: every recent one).
async fn list_sessions(State(st): S, Query(q): Query<HashMap<String, String>>) -> ApiResult {
    let cfg = st.app.cfg();
    let all = q.get("all").is_some_and(|v| v == "true");
    let (tools, sessions) = tokio::task::spawn_blocking(move || -> Result<_> { Ok((inherit::tools(&cfg.home)?, if all { inherit::list(&cfg)? } else { inherit::unfinished(&cfg)? })) }).await.map_err(anyhow::Error::from)??;
    let cfg = st.app.cfg();
    Ok(Json(json!({"enabled": cfg.inherit.enabled, "days": cfg.inherit.days, "on_limit": cfg.inherit.on_limit, "tools": tools, "sessions": sessions})))
}

#[derive(Deserialize)]
struct SwitchBody {
    enabled: Option<bool>,
    on_limit: Option<OnLimit>,
}

async fn switch(State(st): S, Json(b): Json<SwitchBody>) -> ApiResult {
    st.app.update_config(ConfigChange::edit(|c| {
        c.inherit.enabled = b.enabled.unwrap_or(c.inherit.enabled);
        c.inherit.on_limit = b.on_limit.unwrap_or(c.inherit.on_limit);
    }))?;
    let now = st.app.cfg();
    Ok(Json(json!({"enabled": now.inherit.enabled, "on_limit": now.inherit.on_limit})))
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct ContinueBody {
    key: String,
    /// A model account's id, or `settings`. Missing: Heron chooses.
    account: Option<String>,
    /// Work in a new copy of the session's project.
    #[serde(default)]
    copy: bool,
}

async fn continue_route(State(st): S, Json(b): Json<ContinueBody>) -> ApiResult {
    let c = continue_session(&st, &b.key, b.account.as_deref(), b.copy).await?;
    Ok(Json(json!({"session_id": c.session_id, "run_id": c.run_id, "account": c.account})))
}

/// The same continue, held to a paired phone's ceiling.
async fn continue_from_phone(State(st): S, Json(b): Json<ContinueBody>) -> ApiResult {
    continued(&st, b, Turn::Phone).await
}

async fn continued(st: &Arc<ServerState>, b: ContinueBody, turn: Turn) -> ApiResult {
    let c = begin(st, &b.key, b.account.as_deref(), b.copy, true, turn).await?;
    Ok(Json(json!({"session_id": c.session_id, "run_id": c.run_id, "account": c.account})))
}

pub(super) fn routes() -> Router<Arc<ServerState>> {
    Router::new().route("/inherit", get(list_sessions).post(switch)).route("/inherit/continue", post(continue_route))
}

/// Discover, turn on, and continue sessions from a paired phone. Continue runs under the phone ceiling.
pub(super) fn phone_routes() -> Router<Arc<ServerState>> {
    Router::new().route("/inherit", get(list_sessions).post(switch)).route("/inherit/continue", post(continue_from_phone))
}

#[cfg(test)]
pub(super) async fn watch_now(st: &Arc<ServerState>) -> Option<String> {
    watch_once(st).await.unwrap()
}

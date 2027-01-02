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

pub(super) enum Continuation {
    Ready(Continued),
    StaleCard,
}

enum Start<'a> {
    Manual { turn: Turn, account: Option<&'a str>, copy: bool, session_ref: Option<&'a str> },
    Card(i64),
    Automatic,
}

pub(super) async fn continue_unfinished(st: &Arc<ServerState>, key: &str, id: i64) -> std::result::Result<Continuation, ApiError> {
    begin(st, key, Start::Card(id)).await
}

async fn begin(st: &Arc<ServerState>, key: &str, start: Start<'_>) -> std::result::Result<Continuation, ApiError> {
    let (turn, account, copy) = match start {
        Start::Manual { turn, account, copy, .. } => (turn, account, copy),
        Start::Card(_) => (Turn::Typed, None, false),
        Start::Automatic => (Turn::SelfStarted, None, false),
    };
    if crate::risk_notice::blocks(&st.app.store) {
        return Err(ApiError(StatusCode::PRECONDITION_REQUIRED, "risk_notice_not_accepted".into()));
    }
    let _one = STARTING.lock().await;
    let store = &st.app.store;
    if let Start::Card(id) = start {
        if store.get_card(id).is_none_or(|card| card.status != "new") {
            return Ok(Continuation::StaleCard);
        }
    }
    let (cfg, wanted) = (st.app.cfg(), key.to_string());
    if !cfg.inherit.enabled && matches!(start, Start::Manual { .. }) {
        return Err(bad("Session inheritance is off."));
    }
    if !cfg.inherit.enabled || (turn == Turn::SelfStarted && cfg.inherit.on_limit != OnLimit::Auto) {
        return Err(ApiError(StatusCode::CONFLICT, "Review your AI session settings before continuing.".into()));
    }
    let started = cfg.inherit.clone();
    let reference = match start {
        Start::Manual { session_ref, .. } => session_ref.map(str::to_owned),
        _ => None,
    };
    let detail = tokio::task::spawn_blocking(move || inherit::find_reviewed(&cfg, &wanted, reference.as_deref()))
        .await.map_err(anyhow::Error::from)??;
    check_scan(&started, &st.app.cfg().inherit)?;
    let Some(detail) = detail else {
        return Err(ApiError(StatusCode::NOT_FOUND, "That session is no longer on this computer.".into()));
    };
    // Two distinct edits can share a modification time, even when their byte counts match.
    if matches!(start, Start::Manual { session_ref: Some(expected), .. } if expected != detail.found.session_ref) {
        return Err(ApiError::new(StatusCode::CONFLICT, "This session changed. Refresh AI sessions before continuing."));
    }
    let brief = inherit::brief(&detail);
    let changed = crate::util::sha256_hex(brief.as_bytes());
    let marker = record_key(key);
    let check_account = |id: &str| {
        if id != SETTINGS {
            let chosen = crate::accounts::get(store, id).map_err(|_| ApiError(StatusCode::NOT_FOUND, "That account is not on this computer.".into()))?;
            if let Some(why) = crate::accounts::blocker(&chosen) {
                return Err(ApiError(StatusCode::CONFLICT, why));
            }
        }
        Ok(())
    };
    let save_failed = || ApiError::new(StatusCode::INTERNAL_SERVER_ERROR, "The session could not be saved. Refresh your suggestions and try again.");
    let record = |sid: &str| -> std::result::Result<bool, ApiError> {
        let value = format!("{changed} {sid}");
        if let Start::Card(id) = start {
            return store.claim_session_card(id, sid, &marker, &value).map_err(|_| save_failed());
        }
        store.kv_set(&marker, &value)?;
        Ok(true)
    };
    if let Some((at, sid)) = store.kv_read(&marker)?.as_deref().and_then(|v| v.split_once(' ')) {
        let legacy = at.parse::<i64>().ok() == Some(detail.found.last_activity);
        if (at == changed || legacy) && store.session_exists(sid) {
            let current = route::current(store, sid)?;
            if let Some(id) = account {
                check_account(id)?;
                if id != current {
                    return Err(ApiError::new(StatusCode::CONFLICT, "This conversation already uses another account. Choose Continue to reopen it with that account."));
                }
            }
            if copy && !matches!(crate::project_copy::of(store, sid), Ok(Some(c)) if c.session_id == sid && c.state == crate::project_copy::State::Open && c.path.is_dir()) {
                return Err(ApiError::new(StatusCode::CONFLICT, "This conversation has no usable project copy. Choose Continue to see its history, or start a new conversation in a copy."));
            }
            let account = route::name(store, &current);
            if (legacy || matches!(start, Start::Card(_))) && !record(sid)? {
                return Ok(Continuation::StaleCard);
            }
            return Ok(Continuation::Ready(Continued { session_id: sid.to_string(), run_id: None, account }));
        }
    }
    match detail.found.stop {
        Stop::Running => return Err(ApiError(StatusCode::CONFLICT, format!("{} is still working on that session.", detail.found.tool))),
        Stop::Refused => return Err(ApiError(StatusCode::CONFLICT, "The provider declined that request, so Heron doesn't pass it to another one.".into())),
        Stop::Finished if !matches!(start, Start::Manual { .. }) => return Err(ApiError(StatusCode::CONFLICT, "That session is already finished.".into())),
        Stop::Finished | Stop::Limited { .. } | Stop::Interrupted | Stop::Failed { .. } => {}
    }
    let limited = matches!(detail.found.stop, Stop::Limited { .. });
    if turn == Turn::SelfStarted && !limited {
        return Err(ApiError(StatusCode::CONFLICT, "That session no longer needs an automatic handoff.".into()));
    }
    let to = match account {
        Some(id) => {
            check_account(id)?;
            id.to_string()
        }
        None if limited => match route::next(&st.app.cfg(), store, &Out::tool(detail.found.provider), turn != Turn::SelfStarted)? {
            Some(next) => next.id,
            None => return Err(ApiError(StatusCode::CONFLICT, format!("{} is at its usage limit, and no other model account can take over now. Add one first.", detail.found.tool))),
        },
        None => SETTINGS.into(),
    };
    // One the owner picked on the page is a conversation of theirs, so it is in the chat history.
    let origin = if matches!(start, Start::Manual { .. }) { Origin::User } else { Origin::Proactive };
    let session = Session::create_with_origin(store, &format!("↪ {}", detail.found.title), origin)?;
    let sid = session.id.clone();
    let prepared = async {
        store.kv_set(&format!("tainted:{sid}"), "1")?;
        session.tainted.store(true, std::sync::atomic::Ordering::SeqCst);
        if copy {
            if let Err(e) = own_copy(st, &sid, &detail.found).await {
                let _ = store.delete_session(&sid);
                return Err(ApiError(StatusCode::CONFLICT, format!("{e:#}")));
            }
            if check_scan(&started, &st.app.cfg().inherit).is_err() {
                return Err(ApiError(StatusCode::CONFLICT, "AI session settings changed. The project copy is in Chat. No work started.".into()));
            }
        }
        crate::accounts::bind_session(store, &sid, &to)?;
        if let Some(project) = crate::projects::found::project_of(store, &detail.found)? {
            store.bind_session_project(&sid, Some(project))?;
        }
        record(&sid)
    }.await;
    match prepared {
        Ok(true) => {}
        Err(error) if !matches!(start, Start::Card(_)) => {
            // One with a project copy holds the owner's work and stays in Chat.
            if !copy {
                let _ = store.delete_session(&sid);
            }
            return Err(error);
        }
        lost => {
            store.delete_session(&sid).map_err(|_| save_failed())?;
            return lost.map(|_| Continuation::StaleCard).map_err(|_| save_failed());
        }
    }
    let name = route::name(store, &to);
    store.audit(&sid, "inherit.continue", key, if turn == Turn::SelfStarted { "auto" } else { "user-local" }, &format!("{} to {name}", detail.found.tool));
    let run_id = cards::start_run_as(st, session, brief, turn);
    Ok(Continuation::Ready(Continued { session_id: sid, run_id, account: name }))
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
        crate::model_policy::before_handoff(store, &cfg, &to.id)?;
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
    let asks = WebApprover { state: st.clone(), session_id: session.id.clone(), run_id: run_id.into(), bot: None, allowed_at: Default::default(), own_work: false };
    let id = uuid::Uuid::new_v4().simple().to_string();
    let request = ApprovalRequest {
        tool: "switch_account".into(),
        summary: format!("Go on with {}", to.name),
        risk: Effect::NetworkEgress,
        detail: format!("{from} has reached its usage limit. {} would get this conversation and go on with it.", to.name),
        tainted: session.tainted.load(std::sync::atomic::Ordering::SeqCst),
        args: json!({"account": to.id}),
        session_id: session.id.clone(),
        always_rule: None, always_site: None,
        once_only: true,
    };
    let answer = asks.wait(&id, &request).await;
    if answer.is_none() {
        st.app.events.publish(&session.id, run_id, json!({"type": "approval_resolved", "id": id, "decision": "deny"}));
    }
    matches!(answer, Some(Approval::Once | Approval::Session | Approval::Always | Approval::AlwaysOnSite))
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
        let begun = match begin(st, &f.key, Start::Automatic).await {
            Ok(Continuation::Ready(begun)) => begun,
            // Picked up again in its own tool since the list was read, or gone.
            Ok(Continuation::StaleCard) | Err(ApiError(StatusCode::CONFLICT | StatusCode::NOT_FOUND, _)) => continue,
            Err(ApiError(_, why)) => anyhow::bail!(why),
        };
        tell(st, "Continuing your session", &format!("{} reached its usage limit on \"{}\". {} goes on with it, and asks before it changes anything. Open it from Activity.", f.tool, f.title, begun.account));
        return Ok(Some(begun.session_id));
    }
    Ok(None)
}

fn check_scan(started: &crate::config::InheritConfig, current: &crate::config::InheritConfig) -> std::result::Result<(), ApiError> {
    if started != current {
        return Err(ApiError(StatusCode::CONFLICT, "AI session settings changed. Refresh the list before continuing.".into()));
    }
    Ok(())
}

/// The tools the directive names, and the unfinished sessions (`?all=true`: every recent one).
async fn list_sessions(State(st): S, Query(q): Query<HashMap<String, String>>) -> ApiResult {
    let cfg = st.app.cfg();
    let started = cfg.inherit.clone();
    let all = q.get("all").is_some_and(|v| v == "true");
    let (tools, sessions) = tokio::task::spawn_blocking(move || inherit::discover(&cfg, all)).await.map_err(anyhow::Error::from)??;
    let cfg = st.app.cfg();
    check_scan(&started, &cfg.inherit)?;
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
    session_ref: Option<String>,
    /// A model account's id, or `settings`. Missing: Heron chooses.
    account: Option<String>,
    /// Work in a new copy of the session's project.
    #[serde(default)]
    copy: bool,
}

async fn continue_route(State(st): S, Json(b): Json<ContinueBody>) -> ApiResult {
    continue_session(&st, b, Turn::Typed).await
}

/// The same continue, held to a paired phone's ceiling.
async fn continue_from_phone(State(st): S, Json(b): Json<ContinueBody>) -> ApiResult {
    continue_session(&st, b, Turn::Phone).await
}

async fn continue_session(st: &Arc<ServerState>, b: ContinueBody, turn: Turn) -> ApiResult {
    let start = Start::Manual { turn, account: b.account.as_deref(), copy: b.copy, session_ref: b.session_ref.as_deref() };
    let Continuation::Ready(c) = begin(st, &b.key, start).await? else {
        return Err(ApiError::new(StatusCode::CONFLICT, "Refresh your AI sessions and try again."));
    };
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_completed_scan_only_applies_while_the_same_settings_are_in_effect() {
        use crate::config::InheritConfig;
        let original = InheritConfig { enabled: true, on_limit: OnLimit::Auto, days: 14 };
        assert!(check_scan(&original, &original).is_ok());
        for newer in [
            InheritConfig { enabled: false, ..original },
            InheritConfig { days: 7, ..original },
            InheritConfig { on_limit: OnLimit::Ask, ..original },
        ] {
            assert!(matches!(check_scan(&original, &newer), Err(ApiError(StatusCode::CONFLICT, _))));
        }
    }

    #[tokio::test]
    async fn disabled_sessions_decline_manual_requests_from_either_device_before_lookup() {
        let mac = super::super::phones::tests::mac(vec![], |cfg| cfg.inherit.enabled = false).await;
        let request = || Json(ContinueBody { key: "codex:missing".into(), session_ref: None, account: None, copy: true });
        for response in [
            continue_route(State(mac.st.clone()), request()).await,
            continue_from_phone(State(mac.st.clone()), request()).await,
        ] {
            assert!(matches!(response, Err(ApiError(StatusCode::BAD_REQUEST, reason)) if reason == "Session inheritance is off."));
        }
        let automatic = begin(&mac.st, "codex:missing", Start::Automatic).await;
        assert!(matches!(automatic, Err(ApiError(StatusCode::CONFLICT, _))));
    }

    #[tokio::test]
    async fn an_automation_waiting_for_the_previous_scan_respects_ask_first() {
        let mac = super::super::phones::tests::mac(vec![], |cfg| {
            cfg.inherit.enabled = true;
            cfg.inherit.on_limit = OnLimit::Ask;
        }).await;
        let attempted = begin(&mac.st, "codex:previous", Start::Automatic).await;
        assert!(matches!(attempted, Err(ApiError(StatusCode::CONFLICT, _))));
    }
}

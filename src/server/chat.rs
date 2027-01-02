//! Conversations, the streaming chat turn, ask, cancel, undo, and run history.

use super::*;
use crate::store::waiting::{Waiting, When, MAX_WAITING};

// ---------- sessions ----------

#[derive(Deserialize)]
pub(super) struct SessionsQuery {
    archived: Option<bool>,
    /// `true` or `1`: also list Heron's own runs.
    include_scheduled: Option<String>,
}

/// The sidebar's conversations, pinned ones first, then the most recent. A session with no saved
/// message is left out: there is nothing in it to open. `?archived=true` lists the archived ones instead.
/// Heron's own runs (schedules, automations and work it started itself) are left out unless
/// `?include_scheduled=true`, before the limit, so they never push out the owner's chats. The activity
/// log shows them. The archived list holds whatever was archived, runs included.
pub(super) async fn list_sessions(State(st): super::S, Query(q): Query<SessionsQuery>) -> super::ApiResult {
    let want_archived = q.archived.unwrap_or(false);
    let include_runs = want_archived || matches!(q.include_scheduled.as_deref(), Some("true" | "1"));
    let out: Vec<Value> = st
        .app
        .store
        .chats(100, include_runs, want_archived)?
        .into_iter()
        .map(|(s, pinned)| {
            let mut v = json!(s);
            if s.title.contains('<') {
                v["title"] = json!(crate::util::clean_title(&s.title, 60));
            }
            v["pinned"] = json!(pinned);
            v["archived"] = json!(want_archived);
            v
        })
        .collect();
    Ok(Json(json!(out)))
}

#[derive(Deserialize)]
pub(super) struct SessionUpdate {
    title: Option<String>,
    pinned: Option<bool>,
    archived: Option<bool>,
}

pub(super) const MAX_SESSION_TITLE_CHARS: usize = 120;

/// Rename, pin or archive one conversation. The id must match exactly. The whole request is checked
/// before anything is written.
pub(super) async fn update_session(State(st): super::S, Path(id): Path<String>, Json(b): Json<SessionUpdate>) -> super::ApiResult {
    use crate::store::SessionFlag;
    if st.app.store.resolve_session(&id).ok().as_deref() != Some(id.as_str()) {
        return Err(super::ApiError(StatusCode::NOT_FOUND, "That conversation no longer exists.".into()));
    }
    let title = b.title.as_deref().map(str::trim);
    if let Some(t) = title {
        if t.is_empty() {
            return Err(super::bad("A conversation needs a name."));
        }
        if t.chars().count() > MAX_SESSION_TITLE_CHARS {
            return Err(super::bad(&format!("Keep the name to {MAX_SESSION_TITLE_CHARS} characters.")));
        }
    }
    let store = &st.app.store;
    if let Some(t) = title {
        store.set_session_title(&id, t)?;
    }
    if let Some(on) = b.pinned {
        store.set_session_flag(&id, SessionFlag::Pinned, on)?;
    }
    if let Some(on) = b.archived {
        store.set_session_flag(&id, SessionFlag::Archived, on)?;
    }
    Ok(Json(json!({
        "id": id,
        "title": store.session_title(&id),
        "pinned": store.sessions_with_flag(SessionFlag::Pinned)?.contains(&id),
        "archived": store.sessions_with_flag(SessionFlag::Archived)?.contains(&id),
    })))
}

/// A new conversation, in the project `project_id` names. When it cannot join that one, none is made.
pub(super) async fn new_session(State(st): super::S, body: axum::body::Bytes) -> super::ApiResult {
    let body: Value = if body.is_empty() { Value::Null } else { serde_json::from_slice(&body).map_err(|_| super::bad("That is not JSON."))? };
    let id = match &body["project_id"] {
        Value::Null => st.app.store.create_session("", "user")?,
        project => {
            let project = project.as_i64().ok_or_else(|| super::bad("Say which project by its number."))?;
            super::intelligence_api::project_exists(&st, project)?;
            st.app.store.create_session_in_project(project).map_err(super::intelligence_api::not_bound)?
        }
    };
    Ok(Json(json!({"id": id})))
}

pub(super) async fn get_session(State(st): super::S, Path(id): Path<String>) -> super::ApiResult {
    let id = st.app.store.resolve_session(&id).map_err(|e| super::ApiError(StatusCode::NOT_FOUND, e.to_string()))?;
    let busy = st.running.lock().unwrap().contains_key(&id);
    let mut messages = st.app.store.earlier_messages(&id)?;
    messages.extend(st.app.store.load_messages(&id)?);
    // Every step is saved as it happens, so a reply cut short (a crash, a closed window) can be picked up again.
    let interrupted = !busy && messages.last().map(|m| m.role == "tool" || m.role == "user" || !m.tool_calls.is_empty()).unwrap_or(false);
    let origin = st.app.store.session_origin(&id).unwrap_or_else(|| "user".into());
    // Reasoning stays in the sealed transcript for the next model call. Clients see the answer only.
    let cfg = st.app.cfg();
    let messages: Vec<Value> = messages
        .iter()
        .map(|m| {
            let mut shown = m.client_json();
            // What was said on a call reads as it was said.
            if let Some(said) = Some(m).filter(|m| m.role == "user").and_then(|m| m.text().strip_prefix(crate::link::SPOKEN_MARK)) {
                shown["content"] = json!(said.trim_start());
            }
            if let Some(said) = Some(m).filter(|m| m.role == "assistant").and_then(|m| crate::app::shown_approved_later(m.text())) {
                shown["content"] = json!(said);
            }
            // The model's marks become the sources the owner can open.
            if let Some((text, sources)) = Some(m).filter(|m| m.role == "assistant").and_then(|m| crate::my_files::cite::saved(&cfg, &id, m.text())) {
                shown["content"] = json!(text);
                shown["sources"] = json!(sources);
            }
            shown
        })
        .collect();
    Ok(Json(json!({"id": id, "title": st.app.store.session_title(&id), "messages": messages, "busy": busy, "waiting": st.app.store.waiting(&id)?, "interrupted": interrupted, "origin": origin, "agent": crate::agents::session_agent(&st.app.store, &id), "borrowed": crate::show::borrowed(&st.app.store, &id), "team": crate::team::is_team(&st.app.store, &id)})))
}

pub(super) async fn delete_session(State(st): super::S, Path(id): Path<String>) -> super::ApiResult {
    if crate::team::is_member(&st.app.store, &id) {
        return Err(super::bad("This belongs to a team. Delete the team's chat instead."));
    }
    if st.running.lock().unwrap().contains_key(&id) {
        return Err(super::ApiError(StatusCode::CONFLICT, "Stop the running reply before deleting this conversation.".into()));
    }
    if st.app.unattended.contains(&id) {
        return Err(super::ApiError(StatusCode::CONFLICT, "Heron is still working in this conversation. Delete it when the work is done.".into()));
    }
    if crate::project_copy::of(&st.app.store, &id)?.is_some_and(|c| c.state == crate::project_copy::State::Open) {
        return Err(super::ApiError(StatusCode::CONFLICT, "This conversation has its own copy of a project. Throw the copy away first, then delete the conversation.".into()));
    }
    st.app.store.delete_session(&id)?;
    super::continuation::forget(&st, &id);
    crate::senses::forget(&st.app.cfg(), &id);
    crate::tools::dev_server::stop_session(&id).await;
    Ok(Json(json!({"ok": true})))
}

// ---------- chat ----------

pub(super) struct WebApprover {
    pub(super) state: Arc<super::ServerState>,
    pub(super) session_id: String,
    pub(super) run_id: String,
    /// The bot that asks, in a team chat.
    pub(super) bot: Option<String>,
    /// Where the last yes was given. Taken as it is used, so it stands for that one call.
    pub(super) allowed_at: Mutex<Option<&'static str>>,
    /// Heron began this reply by itself (`Turn::own_work`), also in a conversation of the owner's.
    pub(super) own_work: bool,
}


impl WebApprover {
    /// Show the request and wait for the answer. None: nobody answered in time.
    pub(super) async fn wait(&self, id: &str, req: &ApprovalRequest) -> Option<Approval> {
        let app = &self.state.app;
        let (tx, mut rx) = oneshot::channel();
        let event = json!({"type": "approval", "id": id, "tool": req.tool, "summary": req.summary, "risk": req.risk.label(), "detail": req.detail,
            "always_rule": req.always_rule, "can_always": req.can_always(), "always_text": req.always_text(), "always_serious": req.always_serious(), "always_site": req.always_site.as_ref().filter(|_| req.always_site_rule().is_some()), "always_site_text": req.always_site_text(), "can_session": req.can_session(), "tainted": req.tainted, "bot": self.bot,
            "asker": self.bot.clone().unwrap_or_else(|| super::phone_push::who(&self.state, &self.session_id)), "quiet": app.cfg().quiet_now()});
        self.state.approvals.lock().unwrap().insert(id.to_string(), super::PendingApproval { session_id: self.session_id.clone(), run_id: self.run_id.clone(), event: event.clone(), call: super::approvals::AskedCall::of(req), tx });
        // The approval waits on the bus, not on one connection: any client can answer it.
        app.events.publish(&self.session_id, &self.run_id, event);
        let wait = Duration::from_secs(app.cfg().server.approval_timeout_secs);
        match tokio::time::timeout(wait, &mut rx).await {
            Ok(Ok((answer, surface))) => return Some(self.said(answer, surface)),
            // Cancelled: `cancel` cleared it and published `approval_resolved`.
            Ok(Err(_)) => return Some(Approval::Deny(Some("the reply was stopped".into()))),
            Err(_) => {}
        }
        // Nobody answered in time. If an answer or a cancel took the entry at this very moment, it wins.
        if self.state.approvals.lock().unwrap().remove(id).is_none() {
            return Some(match rx.await {
                Ok((answer, surface)) => self.said(answer, surface),
                Err(_) => Approval::Deny(Some("the reply was stopped".into())),
            });
        }
        None
    }

    fn said(&self, answer: Approval, surface: &'static str) -> Approval {
        if !matches!(answer, Approval::Deny(_)) {
            *self.allowed_at.lock().unwrap_or_else(|e| e.into_inner()) = Some(surface);
        }
        answer
    }
}

#[async_trait]
impl Approver for WebApprover {
    fn live(&self) -> bool {
        true
    }
    fn for_bot(&self, name: &str) -> Option<Arc<dyn Approver>> {
        Some(Arc::new(WebApprover { state: self.state.clone(), session_id: self.session_id.clone(), run_id: self.run_id.clone(), bot: Some(name.into()), allowed_at: Default::default(), own_work: self.own_work }))
    }
    fn approval_surface(&self) -> Option<&'static str> {
        // What was allowed for the conversation was allowed at the Mac.
        Some(self.allowed_at.lock().unwrap_or_else(|e| e.into_inner()).take().unwrap_or(crate::capability_gate::DESKTOP))
    }
    async fn approve(&self, req: &ApprovalRequest) -> Approval {
        let app = &self.state.app;
        let id = uuid::Uuid::new_v4().simple().to_string();
        if let Some(answer) = self.wait(&id, req).await {
            return answer;
        }
        // Park it with today's deny-and-carry-on: the user can still approve it later, from the list
        // of waiting approvals. The UUID is never reused.
        let own = self.own_work.then(|| crate::agent::Origin::Proactive.as_str().to_string());
        let origin = own.or_else(|| app.store.session_origin(&self.session_id)).unwrap_or_else(|| "user".into());
        match app.store.park_approval(&self.session_id, &req.tool, &req.args.to_string(), &req.summary, &req.detail, req.risk.label(), req.tainted, &origin) {
            Ok(parked_id) => {
                app.events.publish(&self.session_id, &self.run_id, json!({"type": "approval_parked", "id": id, "parked_id": parked_id}));
                Approval::Deny(Some(crate::permissions::PARKED_FOR_LATER.into()))
            }
            Err(_) => {
                app.events.publish(&self.session_id, &self.run_id, json!({"type": "approval_resolved", "id": id, "decision": "deny"}));
                Approval::Deny(Some("no answer to the approval request".into()))
            }
        }
    }
}

#[derive(Deserialize)]
pub(super) struct ChatBody {
    session_id: Option<String>,
    message: String,
    /// The composer picker. It beats an `@Name` at the start of the message.
    #[serde(default)]
    agent: Option<String>,
    /// When to read the message if Heron is still working in this conversation: `now` (at its next
    /// step) or `next` (after this reply). Without it, a busy conversation refuses the message. A
    /// message with `attachments` never waits: only its words could be kept.
    #[serde(default)]
    while_busy: Option<When>,
    /// Pictures, recordings and documents shared with the message: `{name, data, text}`, `data` in
    /// base64, and web pages: `{link}` ([`crate::senses::parse`]).
    #[serde(default)]
    attachments: Vec<Value>,
    /// The words may be someone else's: a job at a place that an agent proposed after it read
    /// something from outside. The new conversation is marked before its first turn. This only ever
    /// adds the mark.
    #[serde(default)]
    outside: bool,
    /// The phone it was written on. Never read from the message itself.
    #[serde(skip)]
    pub(super) phone: Option<String>,
}

/// The conversation a message went to, on [`send_message`]'s answer.
#[derive(Clone)]
pub(super) struct InSession(pub(super) String);

pub(super) fn session_busy() -> Response {
    (StatusCode::CONFLICT, Json(json!({"error": "session_busy", "message": "A reply is in progress. Stop it or wait for it to finish."}))).into_response()
}

pub(super) async fn chat(
    State(st): super::S,
    peer: Option<axum::Extension<ConnectInfo<std::net::SocketAddr>>>,
    headers: HeaderMap,
    Json(body): Json<ChatBody>,
) -> std::result::Result<Response, super::ApiError> {
    let native = !body.outside && super::auth::owner_at_the_computer(&st, peer.map(|p| p.0), &headers).is_ok();
    send_message(&st, body, if native { Turn::Native } else { Turn::Typed })
}

/// A message the owner typed, here (`Turn::Typed`) or on a paired phone (`Turn::Phone`).
pub(super) fn send_message(st: &Arc<super::ServerState>, body: ChatBody, turn: Turn) -> std::result::Result<Response, super::ApiError> {
    let phone = turn == Turn::Phone;
    if body.outside && body.session_id.is_some() {
        return Err(super::bad("A job from outside starts a conversation of its own."));
    }
    let shared = crate::senses::parse(&body.attachments).map_err(|e| super::bad(&e))?;
    let mut message = body.message.trim().to_string();
    if message.is_empty() {
        if shared.is_empty() {
            return Err(super::bad("Type a message first."));
        }
        message = crate::senses::default_words(&shared).into();
    }
    // Checked before anything starts: once the SSE response begins, its status can no longer change.
    if crate::risk_notice::blocks(&st.app.store) {
        return Err(super::ApiError(StatusCode::PRECONDITION_REQUIRED, "risk_notice_not_accepted".into()));
    }
    if let Some(id) = body.session_id.as_deref().filter(|id| crate::team::is_team(&st.app.store, id)) {
        return super::team::message(st, id, &message, shared, phone);
    }
    if phone && body.session_id.as_deref().is_some_and(|id| crate::team::is_member(&st.app.store, id)) {
        return Err(super::bad("This belongs to a team. Write in the team's chat."));
    }
    let from = if phone { crate::agent::Origin::Phone } else { crate::agent::Origin::User };
    let route = crate::agents::route_chat(&st.app.store, body.session_id.as_deref(), &message, body.agent.as_deref(), from).map_err(|e| {
        let msg = e.to_string();
        if msg == "empty" {
            super::bad("Type a message first.")
        } else if msg == "unknown_agent" {
            super::ApiError(StatusCode::NOT_FOUND, "That agent is not on this computer.".into())
        } else {
            super::ApiError(StatusCode::BAD_REQUEST, msg)
        }
    })?;
    if body.outside {
        Session::mark_words_outside(&st.app.store, &route.session_id)?;
    }
    crate::reach::for_home(&st.app.cfg().home).message_from(&route.session_id, body.phone.as_deref());
    // A waiting message is read by the run in progress, at that run's settings, so a phone's never waits.
    let while_busy = body.while_busy.filter(|_| shared.is_empty() && !phone);
    if let Some(when) = while_busy {
        if let Some(kept) = keep_waiting(st, &route.session_id, &route.text, when)? {
            return Ok(kept);
        }
    }
    if st.running.lock().unwrap().contains_key(&route.session_id) || st.app.unattended.contains(&route.session_id) {
        return Ok(session_busy());
    }
    let mut session = Session::load(&st.app.store, &route.session_id).map_err(|e| super::ApiError(StatusCode::NOT_FOUND, e.to_string()))?;
    session.shared = shared;
    let mut answer = launch_run(st, session, route.text.clone(), turn, None);
    answer.extensions_mut().insert(InSession(route.session_id.clone()));
    // Another message got in first, after the check above.
    if let (StatusCode::CONFLICT, Some(when)) = (answer.status(), while_busy) {
        if let Some(kept) = keep_waiting(st, &route.session_id, &route.text, when)? {
            return Ok(kept);
        }
    }
    Ok(answer)
}

// ---------- messages sent while Heron is working ----------

/// Tell every client what is waiting in a conversation now.
fn publish_waiting(st: &super::ServerState, sid: &str, run_id: &str) {
    if let Ok(waiting) = st.app.store.waiting(sid) {
        st.app.events.publish(sid, run_id, json!({"type": "waiting", "waiting": waiting}));
    }
}

/// Keep a message for the reply in progress, or for after it. None when nothing is in progress, so
/// the message can start a run of its own.
fn keep_waiting(st: &super::ServerState, sid: &str, text: &str, when: When) -> std::result::Result<Option<Response>, super::ApiError> {
    // Under this lock a run cannot end in between: it looks for waiting messages after it has left
    // `running`, so it finds this one.
    let running = st.running.lock().unwrap();
    let run_id = match running.get(sid) {
        Some((run_id, _)) => run_id.clone(),
        // The last reply is done and about to take the next message. This one goes behind it.
        None if st.app.store.waiting(sid)?.iter().any(|w| !w.held) => String::new(),
        None => return Ok(None),
    };
    let Some(kept) = st.app.store.add_waiting(sid, text, when)? else {
        return Err(super::ApiError(StatusCode::TOO_MANY_REQUESTS, format!("{MAX_WAITING} messages are already waiting in this conversation.")));
    };
    publish_waiting(st, sid, &run_id);
    Ok(Some((StatusCode::ACCEPTED, Json(json!({"session_id": sid, "waiting": kept}))).into_response()))
}

/// Hold what is waiting in a conversation, because the reply it waited for did not end well.
fn hold_waiting(st: &super::ServerState, sid: &str, run_id: &str) {
    match st.app.store.hold_waiting(sid) {
        Ok(true) => publish_waiting(st, sid, run_id),
        Ok(false) => {}
        Err(e) => eprintln!("could not hold the waiting messages: {e:#}"),
    }
}

/// Start a run with one waiting message, picked by `take`. None when the conversation is busy or
/// there is nothing to start.
fn start_waiting(st: &Arc<super::ServerState>, sid: &str, take: impl FnOnce(&crate::store::Store) -> anyhow::Result<Option<Waiting>>) -> anyhow::Result<Option<String>> {
    let mut running = st.running.lock().unwrap();
    if running.contains_key(sid) {
        return Ok(None);
    }
    // Read before the message is taken, so a conversation that cannot be read loses nothing.
    let session = Session::load(&st.app.store, sid)?;
    let Some(next) = take(&st.app.store)? else { return Ok(None) };
    // Ahead of everything the run says, so a client shows the message above its answer.
    let taken = json!({"type": "message_taken", "id": next.id, "text": next.text});
    let run_id = begin(st, &mut running, session, next.text, Turn::Typed, Some(taken));
    publish_waiting(st, sid, &run_id);
    Ok(Some(run_id))
}

/// After a run has ended: answer the next message that is waiting, if any.
fn go_on(st: &Arc<super::ServerState>, sid: &str) {
    let started = if crate::risk_notice::blocks(&st.app.store) { Err(anyhow::anyhow!("the risk notice is not accepted")) } else { start_waiting(st, sid, |store| store.take_waiting_next(sid)) };
    if let Err(e) = started {
        eprintln!("the next waiting message was not sent: {e:#}");
        hold_waiting(st, sid, "");
    }
}

fn not_waiting() -> super::ApiError {
    super::ApiError(StatusCode::NOT_FOUND, "That message is no longer waiting.".into())
}

pub(super) async fn list_waiting(State(st): super::S, Path(id): Path<String>) -> super::ApiResult {
    Ok(Json(json!({"waiting": st.app.store.waiting(&id)?})))
}

pub(super) async fn remove_waiting(State(st): super::S, Path((id, message)): Path<(String, String)>) -> super::ApiResult {
    // The whole message comes back, so a client can put it in the composer to change it.
    let removed = st.app.store.take_waiting(&id, &message)?.ok_or_else(not_waiting)?;
    publish_waiting(&st, &id, "");
    Ok(Json(json!({"removed": removed})))
}

#[derive(Deserialize)]
pub(super) struct ReleaseBody {
    when: When,
}

/// Send a waiting message: at once when the conversation is idle, else at `when`.
pub(super) async fn send_waiting(State(st): super::S, Path((id, message)): Path<(String, String)>, Json(b): Json<ReleaseBody>) -> super::ApiResult {
    if crate::risk_notice::blocks(&st.app.store) {
        return Err(super::ApiError(StatusCode::PRECONDITION_REQUIRED, "risk_notice_not_accepted".into()));
    }
    if let Some(run_id) = start_waiting(&st, &id, |store| store.take_waiting(&id, &message))? {
        return Ok(Json(json!({"run_id": run_id})));
    }
    // Released under the lock, for the reason in `keep_waiting`.
    let running = st.running.lock().unwrap();
    let run_id = running.get(&id).map(|(run_id, _)| run_id.clone());
    if run_id.is_none() || !st.app.store.release_waiting(&id, &message, b.when)? {
        return Err(not_waiting());
    }
    publish_waiting(&st, &id, run_id.as_deref().unwrap_or_default());
    Ok(Json(json!({"run_id": Value::Null})))
}

/// Start one conversation's run under the `running` lock, and register it there.
pub(super) fn begin(st: &Arc<super::ServerState>, running: &mut HashMap<String, (String, tokio::task::JoinHandle<()>)>, session: Session, message: String, turn: Turn, first: Option<Value>) -> String {
    let sid = session.id.clone();
    let run_id = crate::events::new_run_id();
    if let Some(first) = first {
        st.app.events.publish(&sid, &run_id, first);
    }
    st.app.publish_run_start(&sid, &run_id);
    if matches!(turn, Turn::Spoken | Turn::PhoneCall | Turn::KnownCall) {
        st.spoken.lock().unwrap().insert(run_id.clone());
    }
    // Boxed, because a run can start the one after it.
    let run: futures_util::future::BoxFuture<'static, ()> = Box::pin(run_chat(st.clone(), session, message, run_id.clone(), turn));
    running.insert(sid, (run_id.clone(), tokio::spawn(run)));
    run_id
}

/// Start one conversation run and stream its events, as `/chat` does. `first` is published on the
/// run before anything else (the utterance route's verdict). Busy conversations get 409.
pub(super) fn launch_run(st: &Arc<super::ServerState>, session: Session, message: String, turn: Turn, first: Option<Value>) -> Response {
    // Subscribed before the run's first event, so this response sees all of them.
    let events = st.app.events.subscribe(None);
    let run_id = {
        let mut running = st.running.lock().unwrap();
        if running.contains_key(&session.id) || (matches!(turn, Turn::Typed | Turn::Native) && st.app.unattended.contains(&session.id)) {
            return session_busy();
        }
        super::continuation::forget(st, &session.id);
        begin(st, &mut running, session, message, turn, first)
    };
    // Dropping this response, or its falling behind, ends only the response: the run goes on, and a
    // client picks it up again from `/api/events`.
    let stream = run_view(events, run_id).map(|item| Ok::<_, std::convert::Infallible>(sse(&item)));
    Sse::new(stream).keep_alive(KeepAlive::new().interval(Duration::from_secs(15))).into_response()
}

/// One run's events from a subscription, ending right after its `run_end` (or a `resync`), without
/// waiting for whatever the bus publishes next.
pub(super) fn run_view(events: crate::events::Subscription, run_id: String) -> impl futures_util::Stream<Item = Item> + Send {
    futures_util::stream::unfold((events, run_id, false), |(mut sub, run_id, ended)| async move {
        if ended {
            return None;
        }
        loop {
            let item = sub.next().await?;
            let last = match &item {
                Item::Event(e) if e.run_id != run_id => continue,
                Item::Event(e) => e.kind() == "run_end",
                Item::Resync { .. } => true,
            };
            return Some((item, (sub, run_id, last)));
        }
    })
}

pub(super) fn sse(item: &Item) -> SseEvent {
    match item {
        Item::Event(e) => SseEvent::default().id(e.seq.to_string()).data(e.envelope().to_string()),
        Item::Resync { .. } => SseEvent::default().data(item.json().to_string()),
    }
}

/// One chat run, as its own task. Whoever ends the run publishes its last events: this task when the
/// turn ends, or `cancel` when it stops the run first.
/// How far a run got, so a panic anywhere still leaves it freed and ended exactly once.
#[derive(Clone, Copy, PartialEq)]
pub(super) enum RunStage {
    Running,
    Freed,
    Ended,
}

/// Who is behind a turn.
#[derive(Clone, Copy, PartialEq)]
pub(super) enum Turn {
    /// The owner typed it, or approved the work.
    Typed,
    Native,
    /// The owner started a job that someone else wrote (`share.rs`): its words are not the owner's.
    Borrowed,
    /// The owner typed it on a paired phone: the phone's ceiling applies, and the computer is not
    /// offered to drive.
    Phone,
    /// Runs under the `room` policy.
    Spoken,
    /// Said on a paired phone's call: the `room` policy, held at the phone's ceiling as well.
    PhoneCall,
    /// Said on a paired phone's call after its owner proved they are there (`signed.rs`): the phone's
    /// policy, held at ask.
    KnownCall,
    /// Heron, looking after the conversation's pull request (`look_after.rs`).
    PullRequest,
    /// Heron started it by itself: `App::self_started_policy` and a token allowance apply.
    SelfStarted,
    /// A piece of split work the owner approved (`pieces.rs`): the conversation's own policy and a
    /// token allowance.
    Piece,
    /// Heron tells the conversation that split the work how it ended: as `SelfStarted`, and nothing
    /// is learned from it.
    Report,
}

impl Turn {
    /// Nobody asked for this reply: what the owner always allows on a card does not answer in it, and its
    /// cards don't offer that. Every kind of turn is named, so that a new one has to say.
    fn own_work(self) -> bool {
        match self {
            Turn::PullRequest | Turn::SelfStarted | Turn::Report => true,
            Turn::Typed | Turn::Native | Turn::Borrowed | Turn::Phone | Turn::Spoken | Turn::PhoneCall | Turn::KnownCall | Turn::Piece => false,
        }
    }
}

pub(super) async fn run_chat(st: Arc<super::ServerState>, session: Session, message: String, run_id: String, turn: Turn) {
    use futures_util::FutureExt;
    let sid = session.id.clone();
    // Dropped when this task ends, aborted by a stop or not, so the idle archiver can close it again.
    let _running = st.app.runs.hold(&sid);
    // Computer use: a typed turn from a client may drive while the Mac app is connected. Dropping the
    // guard (the turn ended or was aborted) ends the session's permit.
    let desktop = (turn == Turn::Native).then(|| (sid.clone(),st.app.clone()));
    let turn = if turn == Turn::Native { Turn::Typed } else { turn };
    let offer = if turn != Turn::Typed { None } else { crate::computer::bridge::for_home(&st.app.cfg().home).and_then(|b| b.offer(&sid, &run_id)) };
    let stage = Arc::new(Mutex::new(RunStage::Running));
    // A panic in the turn must still free the conversation and end its stream, or every new
    // message to it is refused as busy until Heron restarts.
    let privacy = crate::model_policy::ModelPolicy::session(&st.app.store, &sid);
    let chat = run_chat_turn(st.clone(), session, message, run_id.clone(), stage.clone(), turn);
    let chat = crate::library::chat_turn(desktop, chat);
    let finished = std::panic::AssertUnwindSafe(privacy.scope(chat)).catch_unwind().await;
    if finished.is_ok() {
        if let Some(offer) = offer {
            offer.finish();
        }
        go_on(&st, &sid);
        return;
    }
    let at = *stage.lock().unwrap_or_else(|e| e.into_inner());
    if at == RunStage::Running {
        // A run `cancel` already took ends there; only one still registered ends here.
        if !st.finish(&sid, &run_id) {
            return;
        }
        let left: Vec<(String, super::PendingApproval)> = {
            let mut approvals = st.approvals.lock().unwrap_or_else(|e| e.into_inner());
            let ids: Vec<String> = approvals.iter().filter(|(_, p)| p.run_id == run_id).map(|(id, _)| id.clone()).collect();
            ids.into_iter().filter_map(|id| approvals.remove(&id).map(|p| (id, p))).collect()
        };
        for (id, p) in left {
            st.app.events.publish(&p.session_id, &p.run_id, json!({"type": "approval_resolved", "id": id, "decision": "cancelled"}));
        }
        // Also after a reply that broke: an answer given for good is kept.
        st.app.persist_rules_after(&sid, &run_id);
        let err = anyhow::anyhow!("Heron hit an internal error while replying. Try again, or start a new conversation.");
        st.app.publish_outcome(&sid, &run_id, Err(&err));
    }
    hold_waiting(&st, &sid, &run_id);
    if at != RunStage::Ended {
        st.app.publish_run_end(&sid, &run_id);
    }
}

/// The turn's policy is built here, after the rules are reloaded.
pub(super) async fn run_chat_turn(st: Arc<super::ServerState>, mut session: Session, message: String, run_id: String, stage: Arc<Mutex<RunStage>>, turn: Turn) {
    let spoken = matches!(turn, Turn::Spoken | Turn::PhoneCall);
    let sid = session.id.clone();
    // Rules another Heron on this home revoked or added since this one last looked apply from here.
    st.app.reload_rules();
    let mut agent = st.app.agent(Arc::new(WebApprover { state: st.clone(), session_id: sid.clone(), run_id: run_id.clone(), bot: None, allowed_at: Default::default(), own_work: turn.own_work() }));
    // Read before the turn: a look-up that Heron started again by itself is work nobody attends.
    // A record that can't be read holds it to looking.
    let piece = (turn == Turn::Piece).then(|| crate::pieces::of(&st.app.store, &sid).ok().flatten());
    let looks_again = piece.as_ref().is_some_and(|p| p.as_ref().is_none_or(|p| p.resumed));
    if piece.is_some_and(|p| p.is_none_or(|p| p.look)) {
        agent.beside = Some(Default::default());
        if let Ok(Some(named)) = crate::agents::bound_agent(&st.app.store, &sid) {
            agent.approver = agent.approver.for_bot(&named.name).unwrap_or(agent.approver);
        }
    }
    if spoken {
        agent.policy = st.app.channel_policy(crate::link::ROOM);
    }
    if turn == Turn::PhoneCall {
        agent.policy = st.app.phone_call_policy();
    }
    if turn == Turn::KnownCall {
        agent.policy = st.app.known_call_policy();
    }
    if turn == Turn::Phone {
        st.phones.note_run(&run_id);
        agent.policy = st.app.channel_policy(crate::permissions::PHONE_CALL);
        // A conversation begun at the Mac keeps the Mac's own standing in the egress and desktop
        // checks, so a phone's message in it is held at ask, whatever ceiling is saved.
        if st.app.store.session_origin(&sid).as_deref() != Some(crate::agent::Origin::Phone.as_str()) {
            agent.policy.set_mode(crate::permissions::cap_mode(agent.policy.mode(), Mode::Ask));
        }
    }
    if turn.own_work() {
        agent.policy = if turn == Turn::PullRequest { st.app.pull_request_policy() } else { st.app.self_started_policy() };
    }
    if matches!(turn, Turn::SelfStarted | Turn::Report | Turn::Piece) {
        agent.token_limit = Some(crate::team::MAX_TOKENS);
    }
    // Connected apps' look-ups run without asking only in a turn the owner typed (`AppRules::may_look`).
    let asked = (turn == Turn::Typed).then(|| crate::mcp::AskedTurn::begin(&sid));
    agent.takes_messages = true;
    // The frame ends before the outcome is published, so a protected-file notice reaches the stream.
    let sink = st.app.sink_for(&sid, &run_id);
    let frame = crate::agent::RunFrame::new(crate::agent::turn_run_id(&run_id), st.app.folder_for(&sid).unwrap_or_else(|_| st.app.workspace.clone()), st.app.store.clone(), sink.clone());
    st.app.snapshot_run(&run_id).await;
    let attended = matches!(turn, Turn::Typed | Turn::Borrowed | Turn::Phone | Turn::Spoken | Turn::PhoneCall | Turn::KnownCall | Turn::Piece) && !looks_again;
    let outcome = crate::agent::in_run(frame, async {
        let result = super::inherit::run_turn(&st, &agent, &mut session, &message, &sink, &run_id, attended).await;
        if result.is_err() {
            crate::agent::note_turn_failure(&session);
        }
        result
    }).await;
    drop(asked);
    if turn == Turn::PullRequest {
        // Before the conversation is free, so nothing written after this can go out with the fix.
        super::look_after::after_fix(&st, &sid, outcome.is_ok()).await;
    } else if outcome.is_ok() {
        super::own_code::after_turn(&st, &sid).await;
    }
    if turn == Turn::Piece {
        super::pieces::ended(&st, &sid, outcome.as_ref().map(|_| ()).map_err(|e| format!("{e:#}")));
    }
    // Before the conversation is free, so the next message is read after it.
    if outcome.is_err() && !crate::team::is_team(&st.app.store, &sid) {
        keep_unfinished(&st, &sid, &run_id, "\n\n(This reply was cut off before it finished.)");
    }
    // Free the conversation before the (slower) background learning step.
    if !st.finish(&sid, &run_id) {
        return;
    }
    *stage.lock().unwrap_or_else(|e| e.into_inner()) = RunStage::Freed;
    // Also after a reply that broke: an answer given for good is kept.
    st.app.persist_rules_after(&sid, &run_id);
    if outcome.is_err() {
        // What broke this reply would likely break the next one too.
        hold_waiting(&st, &sid, &run_id);
    }
    // On a phone's call the reply is heard, so a model that could not be used is said in one sentence.
    let on_call = match (&outcome, turn) {
        (Err(e), Turn::PhoneCall | Turn::KnownCall) => crate::events::call_failure_json(e, st.app.events.has_said(&run_id)),
        _ => None,
    };
    match on_call {
        Some((say, error)) => {
            st.app.events.publish(&sid, &run_id, say);
            st.app.events.publish(&sid, &run_id, error);
        }
        None => st.app.publish_outcome(&sid, &run_id, outcome.as_deref()),
    }
    // Nothing is learned from a spoken turn, a pull request's findings or a shared job: none is the owner's typing.
    if let (Ok(text), Turn::Typed | Turn::Phone | Turn::SelfStarted) = (&outcome, turn) {
        let learned = if crate::model_policy::current() == crate::model_policy::ModelPolicy::Configured {
            agent.learn(&session, &message, text).await
        } else {
            Default::default()
        };
        if !learned.is_empty() {
            st.app.events.publish(&sid, &run_id, json!({"type": "learned", "items": learned}));
        }
    }
    *stage.lock().unwrap_or_else(|e| e.into_inner()) = RunStage::Ended;
    st.app.publish_run_end(&sid, &run_id);
}

#[derive(Deserialize)]
pub(super) struct AskBody {
    message: String,
}

/// One request from Siri or Shortcuts. The reply comes back as JSON, not a stream. Anything that
/// needs approval is parked for the Mac, and the reply says so. The same rules as a chat apply.
pub(super) async fn ask(State(st): super::S, peer: Option<axum::Extension<ConnectInfo<std::net::SocketAddr>>>, Json(b): Json<AskBody>) -> super::ApiResult {
    let remote = super::auth::from_another_device(&st, peer.map(|p| p.0).as_ref());
    let message = b.message.trim().to_string();
    if message.is_empty() {
        return Err(super::bad("Say what you want Heron to do."));
    }
    if crate::risk_notice::blocks(&st.app.store) {
        return Err(super::ApiError(StatusCode::PRECONDITION_REQUIRED, "risk_notice_not_accepted".into()));
    }
    st.app.reload_rules();
    let title = crate::util::preview(&message, 60);
    let mut session = crate::agent::Session::create_with_origin(&st.app.store, &title, if remote { crate::agent::Origin::Phone } else { crate::agent::Origin::User })?;
    let sid = session.id.clone();
    let _held = (st.app.runs.hold(&sid), st.app.unattended.hold(&sid));
    let run_id = crate::events::new_run_id();
    st.app.publish_run_start(&sid, &run_id);
    let origin = if remote { "Phone" } else { "Shortcuts" };
    let mut agent = st.app.agent(Arc::new(crate::permissions::ParkingApprover::new(st.app.store.clone(), origin, Some(st.app.events.clone()))));
    // A turn asked from another device runs under that channel's ceiling (ask by default), as a
    // Telegram turn does, not at the desktop mode.
    if remote {
        agent.policy = st.app.channel_policy(crate::permissions::PHONE_CALL);
    } else if st.app.policy.unrestricted() {
        // Siri and Shortcuts pass on what was said: unrestricted mode is for what the owner types.
        agent.policy = st.app.restricted_policy();
    }
    let sink = st.app.sink_for(&sid, &run_id);
    let frame = crate::agent::RunFrame::new(crate::agent::turn_run_id(&run_id), st.app.workspace.clone(), st.app.store.clone(), sink.clone());
    st.app.snapshot_run(&run_id).await;
    let outcome = crate::agent::in_run(frame, crate::llm::standby::run(crate::llm::standby::Rule { attended: true, ..Default::default() }, agent.run_turn(&mut session, &message, &sink))).await;
    st.app.publish_outcome(&sid, &run_id, outcome.as_deref());
    st.app.publish_run_end(&sid, &run_id);
    let reply = outcome.map_err(|e| super::ApiError(StatusCode::BAD_REQUEST, format!("{e:#}")))?;
    Ok(Json(json!({"reply": reply, "session_id": sid})))
}

#[derive(Deserialize)]
pub(super) struct ApproveBody {
    pub(super) id: String,
    pub(super) decision: String,
}

pub(super) async fn approve(State(st): super::S, Json(b): Json<ApproveBody>) -> super::ApiResult {
    settle(&st, b, crate::capability_gate::DESKTOP)
}

/// The same from a paired phone: no, or yes to this one call when a phone may allow it.
pub(super) fn approve_from_phone(st: &Arc<super::ServerState>, b: ApproveBody) -> super::ApiResult {
    if b.decision != "deny" {
        // An id is never reused and its call never changes, so the check still holds when it is taken.
        let call = st.approvals.lock().unwrap().get(&b.id).map(|p| (p.session_id.clone(), p.call.clone()));
        if let Some((sid, call)) = call {
            if b.decision != "once" || !super::approvals::phone_may_allow(st, &sid, &call) {
                return Err(super::auth::approve_at_the_mac());
            }
        }
    }
    settle(st, b, crate::capability_gate::PHONE)
}

/// Give the answer to the run that waits for it. `surface` is where a yes was given.
pub(super) fn settle(st: &super::ServerState, b: ApproveBody, surface: &'static str) -> super::ApiResult {
    let Some(pending) = st.approvals.lock().unwrap().remove(&b.id) else {
        return Err(super::ApiError(StatusCode::NOT_FOUND, "That request is no longer waiting for an answer.".into()));
    };
    let (answer, decision) = match b.decision.as_str() {
        "once" => (Approval::Once, "once"),
        "always" => (Approval::Always, "always"),
        "always_site" => (Approval::AlwaysOnSite, "always_site"),
        "session" => (Approval::Session, "session"),
        _ => (Approval::Deny(None), "deny"),
    };
    st.app.events.publish(&pending.session_id, &pending.run_id, json!({"type": "approval_resolved", "id": b.id, "decision": decision}));
    let _ = pending.tx.send((answer, surface));
    Ok(Json(json!({"ok": true})))
}

#[derive(Deserialize)]
pub(super) struct SessionBody {
    session_id: String,
}

pub(super) async fn cancel(State(st): super::S, Json(b): Json<SessionBody>) -> super::ApiResult {
    let cancelled = stop_run(&st, &b.session_id, false).await;
    Ok(Json(json!({"ok": true, "cancelled": cancelled})))
}

/// Stop a conversation's run and wait until it has. False when none was going. `for_a_call`, only
/// the answer to something said out loud is stopped, never typed work. What it had written is
/// saved, so it stays in the chat and the next turn knows what was already said.
pub(super) async fn stop_run(st: &Arc<super::ServerState>, sid: &str, for_a_call: bool) -> bool {
    let (entry, cleared) = {
        let mut running = st.running.lock().unwrap();
        if for_a_call && !running.get(sid).is_some_and(|(run_id, _)| st.spoken.lock().unwrap().contains(run_id)) {
            return false;
        }
        let entry = running.remove(sid);
        // Stop means stop: nothing that was waiting starts on its own after this.
        hold_waiting(st, sid, entry.as_ref().map(|(run_id, _)| run_id.as_str()).unwrap_or_default());
        // Stopped before its approvals are dropped, so a refused approval cannot wake the run for one
        // more step.
        if let Some((run_id, handle)) = &entry {
            crate::journal::request_cancel(&crate::agent::turn_run_id(run_id));
            handle.abort();
        }
        // A new chat must not register its approval between removing the
        // previous run and clearing that previous run's approvals.
        let mut approvals = st.approvals.lock().unwrap();
        let ids: Vec<String> = approvals.iter().filter(|(_, p)| p.session_id == sid).map(|(id, _)| id.clone()).collect();
        let cleared: Vec<(String, super::PendingApproval)> = ids.into_iter().filter_map(|id| approvals.remove(&id).map(|p| (id, p))).collect();
        (entry, cleared)
    };
    for (id, p) in cleared {
        st.app.events.publish(&p.session_id, &p.run_id, json!({"type": "approval_resolved", "id": id, "decision": "cancelled"}));
    }
    let Some((run_id, handle)) = entry else {
        return false;
    };
    st.spoken.lock().unwrap().remove(&run_id);
    // The task may be in the middle of a step on another thread. Once it has stopped it publishes
    // nothing more, so waiting for that keeps `run_end` the run's last event. The run has left
    // `running`, so its end is published by a task of its own: a client that drops this request
    // while it waits cannot leave the run without `run_end`.
    let (st, sid) = (st.clone(), sid.to_string());
    let ended = tokio::spawn(async move {
        let _ = handle.await;
        // A team the owner stopped must not count as one a restart cut off.
        super::team::note_stopped(&st, &sid);
        // An approval that step registered after the ones above were cleared goes too.
        let late: Vec<(String, super::PendingApproval)> = {
            let mut approvals = st.approvals.lock().unwrap();
            let ids: Vec<String> = approvals.iter().filter(|(_, p)| p.run_id == run_id).map(|(id, _)| id.clone()).collect();
            ids.into_iter().filter_map(|id| approvals.remove(&id).map(|p| (id, p))).collect()
        };
        for (id, p) in late {
            st.app.events.publish(&p.session_id, &p.run_id, json!({"type": "approval_resolved", "id": id, "decision": "cancelled"}));
        }
        // A team's chat holds whole posts only.
        if for_a_call || !crate::team::is_team(&st.app.store, &sid) {
            keep_unfinished(&st, &sid, &run_id, "");
        }
        st.app.persist_rules_after(&sid, &run_id);
        st.app.events.publish(&sid, &run_id, json!({"type": "cancelled"}));
        st.app.publish_run_end(&sid, &run_id);
    });
    let _ = ended.await;
    true
}

/// Save what a run had streamed of a reply it never finished, with `note` after it.
fn keep_unfinished(st: &super::ServerState, sid: &str, run_id: &str, note: &str) {
    let said = st.app.events.unfinished_text(run_id);
    if said.trim().is_empty() || st.app.store.load_messages(sid).is_ok_and(|m| m.last().is_some_and(|m| m.role == "assistant" && m.text().starts_with(&said))) {
        return;
    }
    if let Err(e) = st.app.store.append_message(sid, &crate::llm::Message::assistant(format!("{said}{note}"))) {
        eprintln!("the start of an unfinished answer was not saved: {e:#}");
    }
}

// ---------- the event bus, the risk notice, providers and grants ----------

#[derive(Deserialize)]
pub(super) struct EventsQuery {
    since: Option<String>,
    /// The Mac app's driver id (computer use): the subscription that carries it marks the app connected.
    driver: Option<String>,
}

/// Every event on the bus as SSE: after `since` when given, otherwise new events only.
pub(super) async fn get_events(State(st): super::S, Query(q): Query<EventsQuery>) -> std::result::Result<Response, super::ApiError> {
    let since = match q.since.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
        Some(s) => Some(s.parse::<u64>().map_err(|_| super::bad("since must be a sequence number"))?),
        None => None,
    };
    // Held by the stream, so the driver counts as gone when this response is dropped.
    let driver = q.driver.as_deref().filter(|d| !d.is_empty() && d.len() <= 128).and_then(|d| crate::computer::bridge::for_home(&st.app.cfg().home).map(|b| b.stream_opened(d)));
    let stream = st.app.events.subscribe(since).into_stream().map(move |item| {
        let _held = &driver;
        Ok::<_, std::convert::Infallible>(sse(&item))
    });
    Ok(Sse::new(stream).keep_alive(KeepAlive::new().interval(Duration::from_secs(15))).into_response())
}

#[derive(Deserialize)]
pub(super) struct UndoBody {
    session_id: String,
    /// Restore even though the file has changed since (the current version is kept beside it).
    #[serde(default)]
    force: bool,
    /// With `force`: the change the person was asked about, as named in the refusal. Restoring
    /// anyway applies to that one only.
    #[serde(default)]
    checkpoint: Option<String>,
}

/// The conversation whose last file change an undo in `id` takes back. In a team chat each bot's
/// changes are kept under that bot's own conversation, so it is the one with the newest change.
fn undo_session(store: &crate::store::Store, id: &str) -> String {
    let Ok(Some(team)) = crate::team::load(store, id) else { return id.to_string() };
    team.members
        .iter()
        .filter_map(|m| store.last_checkpoint(&m.session).ok().flatten().map(|saved| (saved.0, m.session.clone())))
        .max_by_key(|(newest, _)| *newest)
        .map(|(_, session)| session)
        .unwrap_or_else(|| id.to_string())
}

pub(super) async fn undo(State(st): super::S, Json(b): Json<UndoBody>) -> super::ApiResult {
    use crate::tools::fs::Undo;
    let agent = st.app.agent(Arc::new(crate::permissions::DenyAll));
    let restore_anyway = match (b.force, b.checkpoint.as_deref()) {
        (false, _) => None,
        (true, Some(id)) => Some(id),
        (true, None) => return Err(super::ApiError(StatusCode::BAD_REQUEST, "restoring anyway needs the checkpoint that was asked about".into())),
    };
    let session = undo_session(&st.app.store, &b.session_id);
    Ok(Json(match crate::tools::fs::undo(&agent.tool_ctx(&session), restore_anyway)? {
        Undo::Nothing => json!({"undone": null}),
        Undo::Done(said) => json!({"undone": said}),
        Undo::Conflict { id, why } => json!({"undone": null, "conflict": why, "checkpoint": id}),
        Undo::Stale(why) => json!({"undone": null, "stale": why}),
    }))
}

#[derive(Deserialize)]
pub(super) struct UndoRunBody {
    /// The confirmation a previous conflict returned, to restore that one file anyway.
    #[serde(default)]
    restore_anyway: Option<String>,
}

/// The newest runs, each with the file edits, memories, schedules and shell commands it made.
pub(super) async fn list_runs(State(st): super::S) -> super::ApiResult {
    let runs: Vec<Value> = crate::runs::list(&st.app.store, 100)?.iter().map(|r| r.json()).collect();
    Ok(Json(json!({"runs": runs})))
}

/// Put back the files one run wrote. A run still going is left alone. An unknown run is a 404.
pub(super) async fn undo_run_files(State(st): super::S, Path(run_id): Path<String>, Json(b): Json<UndoRunBody>) -> std::result::Result<Json<Value>, super::ApiError> {
    match crate::run_undo::undo_run(&st.app.store, &run_id, b.restore_anyway.as_deref())? {
        crate::run_undo::UndoRun::Unknown => Err(super::ApiError(StatusCode::NOT_FOUND, "unknown_run".into())),
        crate::run_undo::UndoRun::Active => Err(super::ApiError(StatusCode::CONFLICT, "run_active".into())),
        crate::run_undo::UndoRun::Done(report) => Ok(Json(report.json())),
    }
}

/// What one run did to each file, as a line diff (read only). An unknown run is a 404.
pub(super) async fn run_files_diff(State(st): super::S, Path(run_id): Path<String>) -> super::ApiResult {
    let files = crate::run_diff::run_diff(&st.app.store, &run_id)?.ok_or_else(|| super::ApiError(StatusCode::NOT_FOUND, "unknown_run".into()))?;
    Ok(Json(json!({"run_id": run_id, "files": files.iter().map(|f| f.json()).collect::<Vec<_>>()})))
}

#[derive(Deserialize)]
pub(super) struct ChangesQuery {
    /// Continue after this change: the `next` of the page before.
    before: Option<i64>,
    limit: Option<usize>,
    run: Option<String>,
    #[serde(default)]
    undoable: bool,
}

/// Everything Heron changed, newest first, and whether each can be taken back.
pub(super) async fn list_changes(State(st): super::S, Query(q): Query<ChangesQuery>) -> super::ApiResult {
    let ask = crate::changes::Ask { before: q.before, limit: q.limit.unwrap_or(100), run: q.run, undoable: q.undoable };
    let page = crate::changes::list(&st.app.cfg(), &st.app.store, &ask)?;
    Ok(Json(json!({"changes": page.changes.iter().map(|c| c.json()).collect::<Vec<_>>(), "next": page.next})))
}

/// What taking one change back would do (read only). 404 when it can't be taken back now.
pub(super) async fn preview_change(State(st): super::S, Path(id): Path<i64>) -> super::ApiResult {
    let preview = crate::changes::preview(&st.app.cfg(), &st.app.store, id)?.ok_or_else(|| super::ApiError(StatusCode::NOT_FOUND, "This can't be taken back now.".into()))?;
    Ok(Json(preview.json()))
}

#[derive(Deserialize)]
pub(super) struct UndoChangesBody {
    ids: Vec<i64>,
}

/// Take back the named changes, newest first. One that was changed since is left alone and says why.
pub(super) async fn undo_changes(State(st): super::S, Json(b): Json<UndoChangesBody>) -> super::ApiResult {
    if b.ids.is_empty() || b.ids.len() > crate::changes::MAX_PAGE {
        return Err(super::ApiError(StatusCode::BAD_REQUEST, format!("name 1 to {} changes", crate::changes::MAX_PAGE)));
    }
    let taken = crate::changes::undo(&st.app.cfg(), &st.app.store, &b.ids)?;
    Ok(Json(json!({"results": taken.iter().map(|t| t.json()).collect::<Vec<_>>()})))
}

pub(super) fn routes() -> Router<Arc<super::ServerState>> {
    Router::new()
        .route("/sessions", get(list_sessions).post(new_session))
        .route("/sessions/{id}", get(get_session).post(update_session).delete(delete_session))
        .route("/sessions/{id}/waiting", get(list_waiting))
        .route("/sessions/{id}/waiting/{message}", post(send_waiting).delete(remove_waiting))
        .route("/chat", post(chat).layer(axum::extract::DefaultBodyLimit::max(crate::senses::MAX_BODY_BYTES)))
        .route("/ask", post(ask))
        .route("/approve", post(approve))
        .route("/cancel", post(cancel))
        .route("/undo", post(undo))
        .route("/changes", get(list_changes))
        .route("/changes/undo", post(undo_changes))
        .route("/changes/{id}/preview", get(preview_change))
        .route("/runs", get(list_runs))
        .route("/runs/{run_id}/undo-files", post(undo_run_files))
        .route("/runs/{run_id}/diff", get(run_files_diff))
        .route("/events", get(get_events))
}

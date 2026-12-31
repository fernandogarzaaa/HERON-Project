//! The practice room's routes. The app speaks and listens; the core plays the character, keeps the
//! words and writes the feedback. Nothing here can use a tool.

use super::*;
use crate::llm::{ChatRequest, Llm};
use crate::practice::{self, Line, Practice, Turn, TurnPlan, MAX_SAID};
use std::sync::{LazyLock, Weak};

const ANSWER_PATIENCE: Duration = Duration::from_secs(60);
const FEEDBACK_PATIENCE: Duration = Duration::from_secs(180);

#[derive(PartialEq, Eq, Hash)]
enum Pending {
    Start(String),
    Turn { session: String, turn_id: Option<String>, text_bytes: usize },
    Feedback(String),
}

type Calls = HashMap<Pending, Weak<tokio::sync::Mutex<()>>>;
static CALLS: LazyLock<Mutex<Calls>> = LazyLock::new(Mutex::default);

impl Pending {
    fn answering(id: &str) -> bool {
        let calls = CALLS.lock().unwrap_or_else(|e| e.into_inner());
        calls.iter().any(|(key, lock)| matches!(key, Self::Turn { session, .. } if session == id) && lock.strong_count() > 0)
    }

    /// A retry waits for the saved result. A continuation is longer and can start at once.
    async fn wait(self) -> tokio::sync::OwnedMutexGuard<()> {
        let lock = {
            let mut calls = CALLS.lock().unwrap_or_else(|e| e.into_inner());
            calls.retain(|_, lock| lock.strong_count() > 0);
            if let Some(active) = calls.get(&self).and_then(Weak::upgrade) {
                active
            } else {
                let lock = Arc::new(tokio::sync::Mutex::new(()));
                calls.insert(self, Arc::downgrade(&lock));
                lock
            }
        };
        lock.lock_owned().await
    }
}

fn gone() -> ApiError {
    ApiError(StatusCode::NOT_FOUND, "That practice is not on this computer.".into())
}

#[derive(Debug)]
struct Changed;

impl std::fmt::Display for Changed {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("This practice changed. Reload it before trying again.")
    }
}

impl std::error::Error for Changed {}

fn stale() -> ApiError {
    ApiError(StatusCode::CONFLICT, Changed.to_string())
}

fn record_error(error: anyhow::Error) -> ApiError {
    if error.is::<Changed>() {
        return stale();
    }
    ApiError::new(StatusCode::INTERNAL_SERVER_ERROR, "The practice could not be opened or saved. Check the Mac and try again.")
}

fn find(st: &ServerState, id: &str) -> std::result::Result<Practice, ApiError> {
    st.app.store.practice(id).map_err(record_error)?.ok_or_else(gone)
}

fn model_error(error: anyhow::Error) -> ApiError {
    if crate::spending::is_stop(&error) {
        return ApiError::new(StatusCode::PAYMENT_REQUIRED, "A spending limit stopped this request. Check Usage on the Mac.");
    }
    ApiError::new(StatusCode::BAD_GATEWAY, "The model could not answer. Try again or check your AI account on the Mac.")
}

async fn ask(st: &ServerState, patience: Duration, request: Result<ChatRequest>) -> std::result::Result<String, ApiError> {
    if crate::risk_notice::blocks(&st.app.store) {
        return Err(ApiError::new(StatusCode::PRECONDITION_REQUIRED, "risk_notice_not_accepted"));
    }
    let rule = crate::llm::standby::Rule { attended: true, ..Default::default() };
    let work = st.app.llm.chat(request.map_err(record_error)?, &|_| {});
    let reply = tokio::time::timeout(patience, crate::llm::standby::run(rule, work)).await
        .map_err(|_| ApiError::new(StatusCode::GATEWAY_TIMEOUT, "The model took too long. Try again."))?
        .map_err(model_error)?;

    // Usage includes replies we cannot show, such as feedback containing invented quotes.
    let mut total = st.app.usage.lock().unwrap_or_else(|e| e.into_inner());
    total.prompt_tokens += reply.usage.prompt_tokens;
    total.completion_tokens += reply.usage.completion_tokens;
    total.cache_creation_tokens += reply.usage.cache_creation_tokens;
    total.cache_read_tokens += reply.usage.cache_read_tokens;
    if !reply.message.tool_calls.is_empty() {
        return Err(ApiError::new(StatusCode::BAD_GATEWAY, "The model did not answer in words. Try again."));
    }
    Ok(reply.message.text().to_owned())
}

async fn speak(st: &ServerState, p: &Practice, said: Option<&Line>) -> std::result::Result<String, ApiError> {
    let model = st.app.cfg().fast_model().to_string();
    let request = practice::character_request(&model, p, said, crate::util::now_ts());
    let reply = ask(st, ANSWER_PATIENCE, request).await?;
    practice::answer(p, &reply).ok_or_else(|| ApiError::new(StatusCode::BAD_GATEWAY, "The character did not answer. Try again."))
}

async fn list(State(st): S, phone: Option<axum::Extension<crate::phones::Phone>>) -> ApiResult {
    let read_only = phone.is_some() && super::phone_jobs::phone_read_only(&st);
    let kinds: Vec<Value> = practice::KINDS.iter().map(|k| json!({"id": k.id, "title": k.title, "ask": k.ask, "example": k.example})).collect();
    let people: Vec<Value> = practice::PEOPLE.iter().map(practice::Person::json).collect();
    let (saved, unavailable) = st.app.store.practices().map_err(record_error)?;
    let practices: Vec<Value> = saved.iter().map(Practice::summary).collect();
    Ok(Json(json!({"kinds": kinds, "people": people, "practices": practices, "unavailable": unavailable, "read_only": read_only})))
}

fn prep_title(title: &str) -> String {
    let title: String = crate::hidden_text::strip(title).0.chars().map(|c| if c.is_control() { ' ' } else { c }).collect();
    let cleaned = crate::util::redact_secrets(&title);
    let visible = cleaned.split_whitespace().map(|part| {
        if part.contains("://") || part.starts_with("www.") || (part.len() > 1 && part.contains('@')) { "[address]" } else { part }
    }).collect::<Vec<_>>().join(" ");
    crate::util::preview(&visible, 100)
}

async fn prep(State(st): S, phone: Option<axum::Extension<crate::phones::Phone>>) -> ApiResult {
    if phone.is_some() && super::phone_jobs::phone_read_only(&st) {
        return Err(ApiError(StatusCode::FORBIDDEN, "Choose a meeting on your Mac.".into()));
    }
    let store = &st.app.store;
    let now = crate::util::now_ts();
    let mut events = Vec::new();
    for base in crate::sources::CALENDAR_BASES {
        for event in store.knowledge_between_family(base, now, now + 7 * 86_400, 32).map_err(record_error)? {
            let title = prep_title(&event.title);
            if !title.is_empty() {
                events.push((event.ts, title));
            }
        }
    }
    events.sort();
    events.dedup();
    let meetings: Vec<_> = events.into_iter().take(32).map(|(starts, title)| json!({"title":title, "starts":starts})).collect();
    let tasks: Vec<_> = store.list_tasks(Some("open")).map_err(record_error)?.into_iter().filter_map(|task| {
        let title = prep_title(&task.title);
        let due = task.due.as_deref().and_then(|d| d.get(..10))
            .and_then(|date| chrono::NaiveDate::parse_from_str(date, "%Y-%m-%d").ok());
        (!title.is_empty()).then(|| json!({"title":title, "due":due.map(|d| d.to_string())}))
    }).take(50).collect();
    Ok(Json(json!({"meetings":meetings, "tasks":tasks})))
}

async fn one(State(st): S, Path(id): Path<String>) -> ApiResult {
    Ok(Json(find(&st, &id)?.json()))
}

#[derive(Deserialize)]
struct Start {
    kind: String,
    person: String,
    about: String,
    minutes: u32,
    start_id: Option<String>,
}

/// The call connects and the character says hello. Nothing is kept when it can't.
async fn start(State(st): S, Json(b): Json<Start>) -> ApiResult {
    let mut p = practice::set_up(&b.kind, &b.person, &b.about, b.minutes, crate::util::now_ts()).map_err(|e| bad(&e.to_string()))?;
    let _pending = if let Some(id) = b.start_id {
        p.id = uuid::Uuid::try_parse(&id).map_err(|_| bad("Use a valid start identifier."))?.simple().to_string();
        let opening = Pending::Start(p.id.clone()).wait().await;
        if let Some(saved) = st.app.store.practice(&p.id).map_err(record_error)? {
            if saved.kind != p.kind || saved.person != p.person || saved.about != p.about || saved.minutes != p.minutes || saved.ended_at.is_some() {
                return Err(stale());
            }
            return Ok(Json(saved.json()));
        }
        Some(opening)
    } else {
        None
    };
    let hello = speak(&st, &p, None).await?;
    // The time begins when they are greeted, not while the model is thinking.
    p.started_at = crate::util::now_ts();
    p.lines.push(Line { you: false, text: hello, cut_in: false });
    st.app.store.add_practice(&p).map_err(record_error)?;
    Ok(Json(p.json()))
}

#[derive(Deserialize)]
struct Say {
    text: String,
    after: usize,
    #[serde(default)]
    cut_in: bool,
    turn_id: Option<String>,
    revision: Option<u64>,
}

impl Say {
    fn checked(self, phone: Option<String>) -> std::result::Result<Turn, ApiError> {
        let text = self.text.trim();
        if text.is_empty() || text.chars().count() > MAX_SAID {
            return Err(bad(&format!("Say something, up to {MAX_SAID} characters.")));
        }
        let id = self.turn_id.map(|raw| {
            uuid::Uuid::try_parse(&raw).map(|uuid| uuid.simple().to_string())
                .map_err(|_| bad("Use a valid turn identifier."))
        }).transpose()?;
        Ok(Turn { text: text.to_string(), after: self.after, cut_in: self.cut_in, id, phone, revision: self.revision })
    }
}

async fn say(State(st): S, Path(id): Path<String>, phone: Option<axum::Extension<crate::phones::Phone>>, Json(b): Json<Say>) -> ApiResult {
    let turn = b.checked(phone.map(|p| p.0.id))?;
    let _pending = Pending::Turn {
        session: id.clone(),
        turn_id: turn.id.clone(),
        text_bytes: turn.text.len(),
    }.wait().await;
    let mut p = find(&st, &id)?;
    let said = match p.plan(&turn) {
        TurnPlan::Replay => return Ok(Json(p.json())),
        TurnPlan::Stale => return Err(stale()),
        TurnPlan::Closed => return Err(ApiError::new(StatusCode::CONFLICT, "This practice is over. Reload it or start a new one.")),
        TurnPlan::Full => return Err(ApiError::new(StatusCode::CONFLICT, "This practice is full. End it to get your feedback.")),
        TurnPlan::Answer(line) => line,
    };
    p.lines.truncate(turn.after);
    let reply = speak(&st, &p, Some(&said)).await?;
    let saved = st.app.store.change_practice(&id, |now| {
        // A continuation can change the words without changing the line count.
        anyhow::ensure!(now.lines.get(..turn.after) == Some(p.lines.as_slice()), Changed);
        match now.plan(&turn) {
            TurnPlan::Answer(line) => now.record(turn, line, reply),
            TurnPlan::Replay => {}
            _ => anyhow::bail!(Changed),
        }
        Ok(())
    }).map_err(record_error)?.ok_or_else(gone)?;
    Ok(Json(saved.json()))
}

#[derive(Deserialize)]
struct Card {
    objection: String,
    context: String,
    answer: String,
}

async fn card_reply(State(st): S, Json(card): Json<Card>) -> ApiResult {
    let (objection, context, answer) = (card.objection.trim(), card.context.trim(), card.answer.trim());
    if objection.is_empty() || objection.chars().count() > 400 || context.chars().count() > 400 {
        return Err(bad("Write an objection and optional context of up to 400 characters each."));
    }
    if answer.is_empty() || answer.chars().count() > MAX_SAID {
        return Err(bad(&format!("Write an answer, up to {MAX_SAID} characters.")));
    }
    let request = practice::card_request(st.app.cfg().fast_model(), objection, context, answer);
    let words = ask(&st, ANSWER_PATIENCE, Ok(request)).await?;
    let reply = practice::card_answer(&words).ok_or_else(|| ApiError::new(StatusCode::BAD_GATEWAY, "The character did not answer. Try again."))?;
    Ok(Json(json!({"reply":reply})))
}

#[derive(Deserialize)]
struct Compare {
    revision: u64,
    line: usize,
    text: String,
}

async fn compare(State(st): S, Path(id): Path<String>, Json(body): Json<Compare>) -> ApiResult {
    let retry = body.text.trim();
    if retry.is_empty() || retry.chars().count() > MAX_SAID {
        return Err(bad(&format!("Write an answer, up to {MAX_SAID} characters.")));
    }
    let session = find(&st, &id)?;
    if body.revision != session.revision {
        return Err(stale());
    }
    let comparison = session.compare_answer(body.line, retry).ok_or_else(|| bad("Choose one of your answers."))?;
    Ok(Json(comparison))
}

#[derive(Deserialize)]
struct Finish {
    revision: Option<u64>,
}

/// End the practice and write the feedback. When that fails the practice is still over and kept, and
/// asking again tries again.
async fn finish(State(st): S, Path(id): Path<String>, body: Option<Json<Finish>>) -> ApiResult {
    let revision = body.and_then(|b| b.0.revision);
    let _pending = Pending::Feedback(id.clone()).wait().await;
    let p = find(&st, &id)?;
    if revision.is_some_and(|v| v != p.revision) {
        return Err(stale());
    }
    if !p.has_spoken() {
        return Err(bad("You have not said anything yet, so there is nothing to give feedback on."));
    }
    if p.feedback.is_some() {
        return Ok(Json(p.json()));
    }
    let p = st.app.store.change_practice(&id, |p| {
        anyhow::ensure!(revision.is_none_or(|v| v == p.revision), Changed);
        p.ended_at.get_or_insert_with(crate::util::now_ts);
        Ok(())
    }).map_err(record_error)?.ok_or_else(gone)?;
    let request = practice::feedback_request(&st.app.cfg().llm.model, &p);
    let reply = ask(&st, FEEDBACK_PATIENCE, request).await?;
    let feedback = practice::read_feedback(&reply, &p.lines).ok_or_else(|| {
        ApiError::new(StatusCode::BAD_GATEWAY, "The feedback could not be verified. Try again.")
    })?;
    let saved = st.app.store.change_practice(&id, |now| {
        // It may have been deleted and started again while the feedback was written.
        anyhow::ensure!(now.lines == p.lines && now.ended_at == p.ended_at, Changed);
        now.feedback.get_or_insert(feedback);
        Ok(())
    }).map_err(record_error)?.ok_or_else(gone)?;
    Ok(Json(saved.json()))
}

async fn discard_empty(State(st): S, Path(id): Path<String>) -> std::result::Result<StatusCode, ApiError> {
    if !Pending::answering(&id) && st.app.store.discard_empty_practice(&id).map_err(record_error)? {
        Ok(StatusCode::NO_CONTENT)
    } else {
        Err(stale())
    }
}

async fn remove(State(st): S, Path(id): Path<String>) -> std::result::Result<StatusCode, ApiError> {
    find(&st, &id)?;
    st.app.store.delete_practice(&id).map_err(record_error)?;
    Ok(StatusCode::NO_CONTENT)
}

pub(super) fn phone_routes(st: Arc<ServerState>) -> Router<Arc<ServerState>> {
    routes().route_layer(middleware::from_fn_with_state(st, phone_access))
}

async fn phone_access(State(st): S, request: Request, next: Next) -> Response {
    use axum::http::Method;
    if !matches!(*request.method(), Method::GET | Method::HEAD) && super::phone_jobs::phone_read_only(&st) {
        return ApiError(StatusCode::FORBIDDEN, "This phone can only view practices. Use your Mac to make changes.".into()).into_response();
    }
    next.run(request).await
}

pub(super) fn routes() -> Router<Arc<ServerState>> {
    Router::new()
        .route("/practice", get(list).post(start))
        .route("/practice/prep", get(prep))
        .route("/practice/cards/reply", post(card_reply))
        .route("/practice/{id}", get(one).delete(remove))
        .route("/practice/{id}/say", post(say))
        .route("/practice/{id}/compare", post(compare))
        .route("/practice/{id}/finish", post(finish))
        .route("/practice/{id}/discard-empty", post(discard_empty))
}

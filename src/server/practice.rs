//! The practice room's routes. The app speaks and listens; the core plays the character, keeps the
//! words and writes the feedback. Nothing here can use a tool.

use super::*;
use crate::practice::{self, Line, Practice, MAX_LINES, MAX_SAID};

/// Longer than anyone waits for an answer on a call.
const ANSWER_PATIENCE: Duration = Duration::from_secs(60);
const FEEDBACK_PATIENCE: Duration = Duration::from_secs(180);

fn gone() -> ApiError {
    ApiError(StatusCode::NOT_FOUND, "That practice is not on this computer.".into())
}

fn over() -> ApiError {
    ApiError(StatusCode::CONFLICT, "This practice is over. Start a new one.".into())
}

fn find(st: &ServerState, id: &str) -> std::result::Result<Practice, ApiError> {
    st.app.store.practice(id)?.ok_or_else(gone)
}

/// One model call: its result, or why there is none, and what it used.
async fn ask<T>(st: &ServerState, patience: Duration, work: impl std::future::Future<Output = Result<(T, crate::llm::Usage)>>) -> std::result::Result<T, ApiError> {
    if crate::risk_notice::blocks(&st.app.store) {
        return Err(ApiError(StatusCode::PRECONDITION_REQUIRED, "risk_notice_not_accepted".into()));
    }
    // Someone is waiting, so another of the owner's accounts may answer when the chosen one can't.
    let rule = crate::llm::standby::Rule { attended: true, ..Default::default() };
    let made = tokio::time::timeout(patience, crate::llm::standby::run(rule, work)).await;
    let made = made.map_err(|_| ApiError(StatusCode::GATEWAY_TIMEOUT, "The model took too long. Try again.".into()))?;
    let (made, usage) = made.map_err(|e| {
        let raw = format!("{e:#}");
        ApiError(StatusCode::BAD_GATEWAY, crate::llm::explain::plain(&raw).unwrap_or(raw))
    })?;
    let mut total = st.app.usage.lock().unwrap();
    total.prompt_tokens += usage.prompt_tokens;
    total.completion_tokens += usage.completion_tokens;
    Ok(made)
}

async fn list(State(st): S) -> ApiResult {
    let kinds: Vec<Value> = practice::KINDS.iter().map(|k| json!({"id": k.id, "title": k.title, "ask": k.ask, "example": k.example})).collect();
    let people: Vec<Value> = practice::PEOPLE.iter().map(practice::Person::json).collect();
    let practices: Vec<Value> = st.app.store.practices()?.iter().map(Practice::summary).collect();
    Ok(Json(json!({"kinds": kinds, "people": people, "practices": practices})))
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
}

/// The call connects and the character says hello. Nothing is kept when it can't.
async fn start(State(st): S, Json(b): Json<Start>) -> ApiResult {
    let mut p = practice::set_up(&b.kind, &b.person, &b.about, b.minutes, crate::util::now_ts()).map_err(|e| bad(&e.to_string()))?;
    let model = st.app.cfg().fast_model().to_string();
    let hello = ask(&st, ANSWER_PATIENCE, practice::speak(&*st.app.llm, &model, &p, None, p.started_at)).await?;
    // The time begins when they are greeted, not while the model is thinking.
    p.started_at = crate::util::now_ts();
    p.lines.push(Line { you: false, text: hello, cut_in: false });
    st.app.store.add_practice(&p)?;
    Ok(Json(p.json()))
}

#[derive(Deserialize)]
struct Say {
    text: String,
    /// How many lines the app has. Later ones are answers it did not wait for because the owner went on
    /// talking: `text` then holds all they said, and takes the place of those lines.
    after: usize,
    #[serde(default)]
    cut_in: bool,
}

/// What the owner said, and the character's answer. Both are kept, or neither.
async fn say(State(st): S, Path(id): Path<String>, Json(b): Json<Say>) -> ApiResult {
    let text = b.text.trim();
    if text.is_empty() || text.chars().count() > MAX_SAID {
        return Err(bad(&format!("Say something, up to {MAX_SAID} characters.")));
    }
    let mut p = find(&st, &id)?;
    if p.ended_at.is_some() {
        return Err(over());
    }
    if b.after > p.lines.len() {
        return Err(bad("This practice has fewer lines than that."));
    }
    if b.after + 2 > MAX_LINES {
        return Err(ApiError(StatusCode::CONFLICT, "This practice has become very long. End it to get your feedback.".into()));
    }
    p.lines.truncate(b.after);
    let said = Line { you: true, text: text.into(), cut_in: b.cut_in };
    let model = st.app.cfg().fast_model().to_string();
    let answer = ask(&st, ANSWER_PATIENCE, practice::speak(&*st.app.llm, &model, &p, Some(&said), crate::util::now_ts())).await?;
    p.lines.extend([said, Line { you: false, text: answer, cut_in: false }]);
    let mut ended = false;
    let saved = st.app.store.change_practice(&id, |now| {
        ended = now.ended_at.is_some();
        if !ended {
            now.lines = p.lines;
        }
        Ok(())
    })?;
    match saved {
        Some(_) if ended => Err(over()),
        Some(saved) => Ok(Json(saved.json())),
        None => Err(gone()),
    }
}

/// End the practice and write the feedback. When that fails the practice is still over and kept, and
/// asking again tries again.
async fn finish(State(st): S, Path(id): Path<String>) -> ApiResult {
    let p = find(&st, &id)?;
    if !p.has_spoken() {
        return Err(bad("You have not said anything yet, so there is nothing to give feedback on."));
    }
    if p.feedback.is_some() {
        return Ok(Json(p.json()));
    }
    let p = st.app.store.change_practice(&id, |p| {
        p.ended_at.get_or_insert_with(crate::util::now_ts);
        Ok(())
    })?;
    let p = p.ok_or_else(gone)?;
    let model = st.app.cfg().llm.model.clone();
    let feedback = ask(&st, FEEDBACK_PATIENCE, practice::feedback(&*st.app.llm, &model, &p)).await?;
    let saved = st.app.store.change_practice(&id, |p| {
        p.feedback.get_or_insert(feedback);
        Ok(())
    })?;
    Ok(Json(saved.ok_or_else(gone)?.json()))
}

async fn remove(State(st): S, Path(id): Path<String>) -> std::result::Result<StatusCode, ApiError> {
    find(&st, &id)?;
    st.app.store.delete_practice(&id)?;
    Ok(StatusCode::NO_CONTENT)
}

pub(super) fn routes() -> Router<Arc<ServerState>> {
    Router::new()
        .route("/practice", get(list).post(start))
        .route("/practice/{id}", get(one).delete(remove))
        .route("/practice/{id}/say", post(say))
        .route("/practice/{id}/finish", post(finish))
}

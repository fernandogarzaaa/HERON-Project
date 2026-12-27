//! How Heron and the saved agents look, apart from the rest of an agent's record: a caller that may dress
//! an agent does not need to be able to change what it is told to do.

use super::*;
use crate::looks::{self, Look, MAX_WORDS};

/// Longer than any model should take over a hat.
const PATIENCE: Duration = Duration::from_secs(120);

fn row(id: &str, name: &str, look: Look) -> Value {
    json!({"id": id, "name": name, "look": look})
}

/// The owner's words in a request to describe something.
pub(super) fn words(b: &Value) -> std::result::Result<&str, ApiError> {
    let words = b["words"].as_str().unwrap_or("").trim();
    if words.is_empty() {
        return Err(bad("Describe what you want."));
    }
    if words.chars().count() > MAX_WORDS {
        return Err(bad(&format!("Keep the description under {MAX_WORDS} characters.")));
    }
    Ok(words)
}

/// Whether a description may go to the model, and which model answers it.
pub(super) fn describer(st: &ServerState) -> std::result::Result<String, ApiError> {
    if crate::risk_notice::blocks(&st.app.store) {
        return Err(ApiError(StatusCode::PRECONDITION_REQUIRED, "risk_notice_not_accepted".into()));
    }
    Ok(st.app.cfg().fast_model().to_string())
}

/// Wait for the model to turn words into choices, but not for ever. A phone isn't told why it failed: a
/// provider's error can name an account or a server, or repeat part of a key.
pub(super) async fn answered<T>(to_phone: bool, made: impl std::future::Future<Output = Result<T>>) -> std::result::Result<T, ApiError> {
    let made = tokio::time::timeout(PATIENCE, made).await.map_err(|_| ApiError(StatusCode::GATEWAY_TIMEOUT, "The model took too long. Try again.".into()))?;
    made.map_err(|e| {
        if to_phone {
            eprintln!("heron: a description from the phone was not answered: {}", crate::util::redact_secrets(&format!("{e:#}")));
            return ApiError(StatusCode::BAD_GATEWAY, "Heron couldn't make that. Try again, or say it another way. If it keeps failing, check the model on your computer.".into());
        }
        ApiError(StatusCode::BAD_GATEWAY, format!("{e:#}"))
    })
}

pub(super) fn count(st: &ServerState, used: &crate::llm::Usage) {
    let mut total = st.app.usage.lock().unwrap();
    total.prompt_tokens += used.prompt_tokens;
    total.completion_tokens += used.completion_tokens;
}

/// The one that is meant: its id, name and look now.
fn whose(st: &ServerState, id: &str) -> std::result::Result<(String, Look), ApiError> {
    if id == "heron" {
        return Ok((crate::agents::main_agent_name(&st.app.store), looks::heron(&st.app.store)));
    }
    let agent = crate::agents::list(&st.app.store)?.into_iter().find(|a| a.id == id);
    agent.map(|a| (a.name.clone(), a.look())).ok_or_else(|| ApiError(StatusCode::NOT_FOUND, "That agent is not on this computer.".into()))
}

pub(super) async fn list(State(st): S) -> ApiResult {
    let main = crate::agents::main_agent_name(&st.app.store);
    let mut rows = vec![row("heron", &main, looks::heron(&st.app.store))];
    rows.extend(crate::agents::list(&st.app.store)?.iter().map(|a| row(&a.id, &a.name, a.look())));
    Ok(Json(json!({"looks": rows})))
}

/// Save a look. Null goes back to the first one.
pub(super) async fn wear(State(st): S, Path(id): Path<String>, Json(b): Json<Value>) -> ApiResult {
    let Some(look) = agents::agent_look_field(&b)? else { return Err(bad("Say which look.")) };
    whose(&st, &id)?;
    if id == "heron" {
        looks::set_heron(&st.app.store, look.as_ref())?;
    } else {
        crate::agents::set_look(&st.app.store, &id, look)?;
    }
    let (name, look) = whose(&st, &id)?;
    let stage = crate::visit::saved(&st.app.store);
    st.app.events.publish("", "", json!({"type": "visit_changed", "visit": stage}));
    Ok(Json(row(&id, &name, look)))
}

/// Turn the owner's words into a look to try on. It starts from `look` when one is sent, or from the saved
/// one, and saves nothing.
pub(super) async fn describe(State(st): S, Path(id): Path<String>, phone: Option<axum::Extension<crate::phones::Phone>>, Json(b): Json<Value>) -> ApiResult {
    let words = words(&b)?;
    let (name, saved) = whose(&st, &id)?;
    let now = agents::agent_look_field(&b)?.flatten().unwrap_or(saved);
    let model = describer(&st)?;
    let made = answered(phone.is_some(), looks::describe(&*st.app.llm, &model, &name, &now, words)).await?;
    count(&st, &made.usage);
    Ok(Json(json!({"look": made.look, "note": made.note})))
}

pub(super) fn routes() -> Router<Arc<ServerState>> {
    Router::new().route("/looks", get(list)).route("/looks/{id}", post(wear)).route("/looks/{id}/describe", post(describe))
}

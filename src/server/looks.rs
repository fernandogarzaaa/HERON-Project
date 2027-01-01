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

pub(super) async fn answered<T>(made: impl std::future::Future<Output = Result<T>>) -> std::result::Result<T, ApiError> {
    let made = tokio::time::timeout(PATIENCE, made).await.map_err(|_| ApiError(StatusCode::GATEWAY_TIMEOUT, "The model took too long. Try again.".into()))?;
    made.map_err(|_| ApiError(StatusCode::BAD_GATEWAY, "The model couldn't make a preview. Try again or rephrase your description. If that fails, check the model settings on your computer.".into()))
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

fn complete_look(value: &Value) -> std::result::Result<Look, ApiError> {
    serde_json::from_value::<Look>(value.clone()).ok()
        .and_then(|look| look.checked().ok())
        .filter(|look| json!(look) == *value)
        .ok_or_else(|| bad("Send the complete character look."))
}

fn save_error(error: anyhow::Error) -> ApiError {
    if error.is::<looks::LookChanged>() {
        ApiError(StatusCode::CONFLICT, error.to_string())
    } else {
        error.into()
    }
}

pub(super) async fn list(State(st): S) -> ApiResult {
    let main = crate::agents::main_agent_name(&st.app.store);
    let mut rows = vec![row("heron", &main, looks::heron(&st.app.store))];
    rows.extend(crate::agents::list(&st.app.store)?.iter().map(|a| row(&a.id, &a.name, a.look())));
    Ok(Json(json!({"looks": rows})))
}

/// Save a look. Null goes back to the first one.
pub(super) async fn wear(State(st): S, Path(id): Path<String>, Json(b): Json<Value>) -> ApiResult {
    let (expected, look) = match (b.get("expected"), b.get("next"), b.get("look")) {
        (Some(before), Some(next), None) => {
            let replacement = if next.is_null() { None } else { Some(complete_look(next)?) };
            (Some(complete_look(before)?), replacement)
        }
        (None, None, Some(_)) => (None, agents::agent_look_field(&b)?.flatten()),
        _ => return Err(bad("Say which look.")),
    };
    let (name, _) = whose(&st, &id)?;
    let saved = if id == "heron" {
        looks::save_heron(&st.app.store, look.as_ref(), expected.as_ref()).map_err(save_error)?
    } else {
        crate::agents::save_look(&st.app.store, &id, look, expected.as_ref()).map_err(save_error)?.look()
    };
    notify_look(&st);
    Ok(Json(row(&id, &name, saved)))
}

pub(super) fn notify_look(st: &ServerState) {
    let stage = crate::visit::saved(&st.app.store).ok();
    st.app.events.publish("", "", json!({"type": "visit_changed", "visit": stage}));
}

/// Turn the owner's words into a look to try on. It starts from `look` when one is sent, or from the saved
/// one, and saves nothing.
pub(super) async fn describe(State(st): S, Path(id): Path<String>, Json(b): Json<Value>) -> ApiResult {
    let words = words(&b)?;
    let (name, saved) = whose(&st, &id)?;
    let now = agents::agent_look_field(&b)?.flatten().unwrap_or(saved);
    let model = describer(&st)?;
    let made = answered(looks::describe(&*st.app.llm, &model, &name, &now, words)).await?;
    count(&st, &made.usage);
    Ok(Json(json!({"look": made.look, "note": made.note})))
}

pub(super) fn routes() -> Router<Arc<ServerState>> {
    Router::new().route("/looks", get(list)).route("/looks/{id}", post(wear)).route("/looks/{id}/describe", post(describe))
}

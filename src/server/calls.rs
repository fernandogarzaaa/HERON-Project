//! Agents in video calls. The owner sends one, follows it, types something for it to say, and takes
//! it out. The meeting server's key goes in and never comes back out.

use super::*;
use crate::calls::{service, Ask, Call};

fn failed(e: anyhow::Error) -> super::ApiError {
    if e.downcast_ref::<crate::risk_notice::RiskNoticeNotAccepted>().is_some() {
        return super::ApiError(StatusCode::PRECONDITION_REQUIRED, "risk_notice_not_accepted".into());
    }
    let msg = format!("{e:#}");
    if msg == "unknown_call" {
        return super::ApiError(StatusCode::NOT_FOUND, "That call is not on this computer.".into());
    }
    super::bad(&msg)
}

/// A call for the screens. `whole` adds what was said.
fn call_json(c: &Call, whole: bool) -> Value {
    let mut v = json!({
        "id": c.id, "agent_id": c.agent_id, "agent_name": c.agent_name, "shown_name": c.shown_name, "place": c.place.name(), "phase": c.phase, "note": c.note,
        "started_at": c.started_at, "ended_at": c.ended_at, "meeting_id": c.meeting_id, "notes": c.notes, "suggestions": c.suggestions,
        "server_copy_deleted": c.forgotten, "line_count": c.lines.len(),
    });
    if whole {
        v["lines"] = c.lines.iter().map(|l| json!({"speaker": l.speaker, "text": l.text, "how": l.how, "own": l.own})).collect();
    }
    v
}

fn server_json(st: &super::ServerState) -> Value {
    json!({"address": service::address(&st.app.store), "has_key": service::has_key(&st.app.cfg(), &st.app.store)})
}

/// The last calls, the newest first. A call that is still going comes with everything said so far.
async fn list_calls(State(st): super::S) -> super::ApiResult {
    let calls: Vec<Value> = crate::calls::list(&st.app.store).iter().map(|c| call_json(c, !c.phase.over())).collect();
    Ok(Json(json!({"server": server_json(&st), "calls": calls})))
}

async fn one_call(State(st): super::S, Path(id): Path<String>) -> super::ApiResult {
    Ok(Json(call_json(&crate::calls::get(&st.app.store, &id).map_err(failed)?, true)))
}

async fn join(State(st): super::S, headers: HeaderMap, Json(ask): Json<Ask>) -> super::ApiResult {
    super::connectors::local_connector_admin(&st, &headers)?;
    let call = crate::calls::attach(&st.app).join(&ask).await.map_err(failed)?;
    Ok(Json(call_json(&call, true)))
}

async fn leave(State(st): super::S, Path(id): Path<String>) -> super::ApiResult {
    Ok(Json(call_json(&crate::calls::attach(&st.app).leave(&id).await.map_err(failed)?, true)))
}

#[derive(Deserialize)]
struct Say {
    text: String,
}

async fn say(State(st): super::S, Path(id): Path<String>, Json(body): Json<Say>) -> super::ApiResult {
    Ok(Json(call_json(&crate::calls::attach(&st.app).say(&id, &body.text).await.map_err(failed)?, true)))
}

/// Delete a finished call and everything it left.
async fn delete_call(State(st): super::S, Path(id): Path<String>) -> super::ApiResult {
    let gone = crate::calls::attach(&st.app).delete(&st.app, &id).await.map_err(failed)?;
    Ok(Json(json!({"deleted": true, "server_copy_deleted": gone})))
}

async fn notes(State(st): super::S, Path(id): Path<String>) -> super::ApiResult {
    Ok(Json(call_json(&crate::calls::attach(&st.app).write_notes(&st.app, &id).await.map_err(failed)?, true)))
}

async fn add_task(State(st): super::S, Path((id, index)): Path<(String, usize)>) -> super::ApiResult {
    Ok(Json(call_json(&crate::calls::attach(&st.app).add_task(&id, index).map_err(failed)?, true)))
}

#[derive(Deserialize)]
struct Server {
    address: String,
    /// None keeps the saved key; empty removes it.
    key: Option<String>,
}

async fn set_server(State(st): super::S, headers: HeaderMap, Json(body): Json<Server>) -> super::ApiResult {
    super::connectors::local_connector_admin(&st, &headers)?;
    service::save(&st.app.cfg(), &st.app.store, &body.address, body.key.as_deref()).map_err(failed)?;
    st.app.store.audit("calls", "call.server", &service::address(&st.app.store), "user-local", "");
    Ok(Json(server_json(&st)))
}

/// Does the server answer, and take the key? What the setup script left is taken over first.
async fn check_server(State(st): super::S, headers: HeaderMap) -> super::ApiResult {
    super::connectors::local_connector_admin(&st, &headers)?;
    let adopted = service::adopt_setup(&st.app.cfg(), &st.app.store).map_err(failed)?;
    if adopted {
        st.app.store.audit("calls", "call.server", &service::address(&st.app.store), "user-local", "from the setup script");
    }
    let answer = match service::Service::open(&st.app.cfg(), &st.app.store) {
        Ok(server) => server.check().await.map_err(|e| e.to_string()),
        Err(e) => Err(format!("{e:#}")),
    };
    Ok(Json(json!({"ready": answer.is_ok(), "note": answer.err().unwrap_or_default(), "server": server_json(&st)})))
}

/// The command that sets up a server on this computer. Heron writes the script; the owner runs it.
async fn setup_server(State(st): super::S, headers: HeaderMap) -> super::ApiResult {
    super::connectors::local_connector_admin(&st, &headers)?;
    Ok(Json(json!({"command": service::write_setup(&st.app.cfg()).map_err(failed)?})))
}

pub(super) fn routes() -> Router<Arc<super::ServerState>> {
    Router::new()
        .route("/calls", get(list_calls).post(join))
        .route("/calls/server", post(set_server))
        .route("/calls/server/check", post(check_server))
        .route("/calls/server/setup", post(setup_server))
        .route("/calls/{id}", get(one_call).delete(delete_call))
        .route("/calls/{id}/leave", post(leave))
        .route("/calls/{id}/say", post(say))
        .route("/calls/{id}/notes", post(notes))
        .route("/calls/{id}/tasks/{index}", post(add_task))
}

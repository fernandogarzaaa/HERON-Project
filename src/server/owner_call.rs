//! Heron calls the owner ([`crate::owner_call`]): the routes the apps answer a call with.

use super::*;
use crate::owner_call::End;

#[derive(Deserialize)]
pub(super) struct EndBody {
    how: End,
}

/// The call that rings now, or `null`.
pub(super) async fn ringing(State(st): super::S) -> Json<Value> {
    Json(st.app.ringing())
}

/// `answered` gives what the agent says first. Whoever is second gets 409.
pub(super) fn end(st: &super::ServerState, id: &str, how: End, by: &str) -> super::ApiResult {
    if how == End::Missed {
        return Err(super::bad("A call is missed by itself."));
    }
    match st.app.end_ring(id, how, by, &crate::brief::Clock::local_now()) {
        Some(opening) => {
            // The call this phone starts now goes on from what the agent says first.
            if let Some(session) = opening.session.as_ref().filter(|_| !by.is_empty()) {
                super::signed::picked_up(st, by, &opening.agent, session);
            }
            Ok(Json(json!(opening)))
        }
        None => Err(super::ApiError(StatusCode::CONFLICT, "This call is already over.".into())),
    }
}

async fn end_at_mac(State(st): super::S, Path(id): Path<String>, Json(b): Json<EndBody>) -> super::ApiResult {
    end(&st, &id, b.how, "")
}

pub(super) async fn end_at_phone(State(st): super::S, axum::Extension(phone): axum::Extension<crate::phones::Phone>, Path(id): Path<String>, Json(b): Json<EndBody>) -> super::ApiResult {
    end(&st, &id, b.how, &phone.id)
}

/// The Mac app's answer to `ring_ask` when another app has the microphone or camera, or a call is on.
async fn busy(State(st): super::S, Path(id): Path<String>) -> Json<Value> {
    Json(json!({"ok": st.app.rings.busy(&id)}))
}

/// "Call me now" in Settings.
async fn now(State(st): super::S) -> super::ApiResult {
    if crate::risk_notice::blocks(&st.app.store) {
        return Err(super::ApiError(StatusCode::PRECONDITION_REQUIRED, "risk_notice_not_accepted".into()));
    }
    if !st.app.ring_now() {
        let name = crate::agents::main_agent_name(&st.app.store);
        return Err(super::ApiError(StatusCode::CONFLICT, format!("{name} can't call right now. A call is in progress or no app is available to ring.")));
    }
    Ok(Json(json!({"ok": true})))
}

pub(super) fn routes() -> Router<Arc<super::ServerState>> {
    Router::new().route("/ring", get(ringing)).route("/ring/now", post(now)).route("/ring/{id}", post(end_at_mac)).route("/ring/{id}/busy", post(busy))
}

#[cfg(test)]
mod tests {
    use super::super::phones::tests::mac;
    use super::*;

    async fn until(what: &str, mut is: impl FnMut() -> bool) {
        for _ in 0..200 {
            if is() {
                return;
            }
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
        panic!("timed out: {what}");
    }

    #[tokio::test]
    async fn a_phone_answers_a_call_once_and_the_conversation_knows_what_was_said() {
        let mac = mac(vec![crate::llm::Message::assistant("Moved.")], |cfg| cfg.agent.name = "Wren".into()).await;
        let phone = mac.pair().await;
        assert_eq!(phone.json("GET", "/ring", Value::Null).await, Value::Null);
        let blocked = now(State(mac.st.clone())).await.unwrap_err();
        assert_eq!(blocked.0, StatusCode::CONFLICT);
        assert_eq!(blocked.1, "Wren can't call right now. A call is in progress or no app is available to ring.");
        mac.st.app.attach_native_app();
        // To a phone this is a call by the name of "now", which is over. The Mac can start one after it, so none was started.
        assert_eq!(phone.send("POST", "/ring/now", json!({"how": "answered"})).await.status(), 409);
        assert!(now(State(mac.st.clone())).await.is_ok());
        assert!(now(State(mac.st.clone())).await.is_err(), "one at a time");
        until("it rings", || !mac.st.app.ringing().is_null()).await;
        let ring = phone.json("GET", "/ring", Value::Null).await;
        let path = format!("/ring/{}", ring["id"].as_str().unwrap());
        assert_eq!(ring["agent_id"], "heron");
        assert_eq!(ring["name"], "Wren");
        assert_eq!(ring["why"], "The test call you asked for");
        assert_eq!(phone.send("POST", &path, json!({"how": "missed"})).await.status(), 400);
        let opening = phone.json("POST", &path, json!({"how": "answered"})).await;
        let said = opening["text"].as_str().unwrap().to_string();
        assert!(said.starts_with("Good ") && said.ends_with("What would you like to start with?"), "{said}");
        assert_eq!(phone.send("POST", &path, json!({"how": "answered"})).await.status(), 409);
        assert!(now(State(mac.st.clone())).await.is_err(), "not during the call");

        // What the owner says next goes to the conversation that holds the opening.
        let mut r = phone.send("POST", "/voice/utterance", json!({"text": "move the first one", "source": "talk", "call": true, "utterance": {"start_ms": 1, "end_ms": 2}, "heron_speaking": false})).await;
        assert_eq!(r.status(), 200);
        while r.chunk().await.unwrap().is_some() {}
        let store = &mac.st.app.store;
        let id = store.sessions_by_origin("talk").unwrap();
        assert_eq!(id.len(), 1);
        let texts: Vec<String> = store.load_messages(&id[0].0).unwrap().iter().map(|m| m.text().to_string()).collect();
        assert_eq!(texts[1], said, "with nothing to quote, all of it is Heron's");
        assert!(texts[2].contains("move the first one") && texts[3] == "Moved.", "{texts:?}");
        assert!(store.kv_get(&format!("tainted:{}", id[0].0)).is_some());
    }

    #[tokio::test]
    async fn the_settings_are_off_checked_and_kept() {
        let mac = mac(vec![], |_| {}).await;
        let app = &mac.st.app;
        let cfg = app.cfg();
        assert!(!cfg.agent.call_morning && !cfg.agent.call_waiting && !cfg.agent.call_mail);
        assert!(super::super::settings::save_settings(app, &json!({"call_morning_at": "8am"})).is_err());
        assert!(super::super::settings::save_settings(app, &json!({"call_morning": true, "call_morning_at": "07:30", "call_mail": true})).is_ok());
        let a = app.cfg().agent.clone();
        assert_eq!((a.call_morning, a.call_morning_at.as_str(), a.call_waiting, a.call_mail), (true, "07:30", false, true));
    }
}

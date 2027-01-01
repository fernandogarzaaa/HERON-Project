//! Which voice each agent speaks with, and voices copied from people, for the phone. A phone may choose how
//! an agent sounds as it may choose how one looks: neither changes what an agent may do.

use super::*;
use crate::voice_clones::{self, Refused};
use crate::voices::AgentVoice;

fn off(e: tokio::task::JoinError) -> ApiError {
    anyhow::anyhow!("the voice work stopped: {e}").into()
}

/// What the owner can put right is a 400 in words. Anything else is Heron's own trouble.
fn refused(e: anyhow::Error) -> ApiError {
    match e.downcast_ref::<Refused>() {
        Some(why) => bad(&why.0),
        None => e.into(),
    }
}

fn row(app: &App, voice: &AgentVoice) -> Value {
    let clone = voice_clones::list(&app.store).into_iter().find(|c| c.id == voice.voice_id);
    let name = clone.as_ref().map_or_else(|| crate::voices::display_name(&voice.engine, &voice.voice_id), |c| c.title());
    json!({"engine": voice.engine, "id": voice.voice_id, "name": name, "cloned": clone.is_some()})
}

/// The voice of Heron and of every saved agent, by id.
async fn chosen(State(st): S) -> ApiResult {
    let heron = voice::voice_for(&st.app, &st.app.cfg(), None)?;
    let mut voices = serde_json::Map::from_iter([("heron".to_string(), row(&st.app, &heron))]);
    voices.extend(crate::agents::list(&st.app.store)?.iter().map(|a| (a.id.clone(), row(&st.app, &a.voice))));
    Ok(Json(json!({"voices": voices})))
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Choice {
    engine: String,
    id: String,
}

fn give(app: &App, agent: &str, voice: AgentVoice) -> std::result::Result<(), ApiError> {
    if agent == "heron" {
        settings::save_settings(app, &json!({"voice_engine": voice.engine, "voice_id": voice.voice_id}))?;
        return Ok(());
    }
    // Under the config lock, for the same reason as in `agents::edit_named_agent`.
    app.with_settings_locked(|cfg| crate::agents::set_voice(&app.store, agent, voice, cfg.agent.agent_link)).map_err(|e| agents::voice_error(&e.to_string()))
}

async fn choose(State(st): S, Path(agent): Path<String>, Json(b): Json<Choice>) -> ApiResult {
    let voice = AgentVoice { engine: b.engine, voice_id: b.id };
    give(&st.app, &agent, voice.clone())?;
    st.app.store.audit("", "voices.choose", &agent, "user-local", &voice.voice_id);
    Ok(Json(row(&st.app, &voice)))
}

async fn status(State(st): S) -> ApiResult {
    let state = tokio::task::spawn_blocking(move || {
        let mut state = st.studio.status(&st.app.store, &st.app.cfg().home);
        state["agent_link"] = json!(st.app.cfg().agent.agent_link);
        state
    });
    Ok(Json(state.await.map_err(off)?))
}

/// Refuses what needs an engine this build has not, or that Agent Link rules out.
fn may_clone(st: &ServerState) -> std::result::Result<(), ApiError> {
    if !crate::voices::engine_linked(crate::voices::POCKET) && !cfg!(test) {
        return Err(ApiError(StatusCode::CONFLICT, "Cloning a voice needs Heron on a Mac with Apple silicon.".into()));
    }
    if st.app.cfg().agent.agent_link {
        return Err(ApiError(StatusCode::CONFLICT, crate::voices::CLONE_LINK_MESSAGE.into()));
    }
    Ok(())
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Start {
    name: String,
    #[serde(default)]
    mine: bool,
}

async fn start(State(st): S, Json(b): Json<Start>) -> ApiResult {
    may_clone(&st)?;
    Ok(Json(st.studio.start(&st.app.store, &b.name, b.mine).map_err(refused)?))
}

async fn stop(State(st): S) -> StatusCode {
    st.studio.stop();
    StatusCode::NO_CONTENT
}

/// One text as it was read: base64 of 16-bit little-endian samples, mono, 24,000 a second. The words are
/// taken from the sound, here.
#[derive(Deserialize)]
struct Take {
    id: String,
    page: usize,
    sound: String,
}

async fn take(State(st): S, Json(b): Json<Take>) -> ApiResult {
    use base64::Engine;
    may_clone(&st)?;
    let sound = base64::engine::general_purpose::STANDARD.decode(&b.sound).map_err(|_| bad("That is not a recording."))?;
    if sound.len() > voice_clones::MAX_BYTES {
        return Err(bad("That recording is too long."));
    }
    let samples = sound.as_chunks::<2>().0.iter().map(|s| f32::from(i16::from_le_bytes(*s)) / 32_768.0).collect();
    let work = st.clone();
    let made = tokio::task::spawn_blocking(move || work.studio.take(&work.app.store, &work.app.cfg().home, &b.id, b.page, samples)).await.map_err(off)?.map_err(refused)?;
    if let Some(made) = &made {
        st.app.store.audit("", "voices.clone", &made.name, "user-local", &made.agreed);
    }
    Ok(Json(json!({"clone": made.map(|c| row(&st.app, &c.voice()))})))
}

/// Delete a copy. Whoever spoke with it gets a voice of Heron's own first, so nobody falls silent.
async fn remove(State(st): S, Path(id): Path<String>) -> ApiResult {
    let gone = tokio::task::spawn_blocking(move || -> std::result::Result<bool, ApiError> {
        let Some(clone) = voice_clones::list(&st.app.store).into_iter().find(|c| c.id == id) else { return Ok(false) };
        let voice = clone.voice();
        if voice::voice_for(&st.app, &st.app.cfg(), None)? == voice {
            give(&st.app, "heron", AgentVoice::default())?;
        }
        let agents = crate::agents::list(&st.app.store)?;
        let mut taken: Vec<AgentVoice> = agents.iter().map(|a| a.voice.clone()).collect();
        for agent in agents.iter().filter(|a| a.voice == voice) {
            let next = crate::voices::cast(0, &taken);
            taken.push(next.clone());
            give(&st.app, &agent.id, next)?;
        }
        let gone = voice_clones::remove(&st.app.store, &st.app.cfg().home, &clone.id)?;
        st.app.store.audit("", "voices.clone_deleted", &clone.name, "user-local", "");
        Ok(gone)
    });
    if !gone.await.map_err(off)?? {
        return Err(ApiError(StatusCode::NOT_FOUND, "That cloned voice is no longer on this computer.".into()));
    }
    Ok(Json(json!({"deleted": true})))
}

pub(super) fn routes() -> Router<Arc<ServerState>> {
    Router::new()
        .route("/voices/chosen", get(chosen))
        .route("/voices/chosen/{agent}", post(choose))
        .route("/voices/clones", get(status))
        .route("/voices/clones/start", post(start).delete(stop))
        // Base64 is a third longer than the sound.
        .route("/voices/clones/take", post(take).layer(axum::extract::DefaultBodyLimit::max(voice_clones::MAX_BYTES / 3 * 4 + 8_192)))
        .route("/voices/clones/{id}", delete(remove))
}

#[cfg(test)]
mod tests {
    use super::super::phones::tests::mac;
    use super::*;
    use crate::voice_clones::tests::said;
    use base64::Engine;

    fn sound(text: &str, pitch: f32) -> String {
        let bytes: Vec<u8> = said(text, pitch).iter().flat_map(|s| ((s * 32_767.0) as i16).to_le_bytes()).collect();
        base64::engine::general_purpose::STANDARD.encode(bytes)
    }

    fn clone() -> AgentVoice {
        AgentVoice { engine: "pocket".into(), voice_id: "clone-0".into() }
    }

    #[tokio::test]
    async fn a_phone_chooses_the_voice_of_heron_and_of_a_bot() {
        let mac = mac(vec![], |_| {}).await;
        let phone = mac.pair().await;
        let mango = crate::agents::create(&mac.st.app.store, "Mango", "", "ask", vec![]).unwrap();
        // Without Kokoro there is only the computer's own voice.
        for who in ["heron", mango.id.as_str()].into_iter().filter(|_| crate::voices::engine_linked("kokoro")) {
            let puck = json!({"engine": "kokoro", "id": "am_puck"});
            assert_eq!(phone.json("POST", &format!("/voices/chosen/{who}"), puck).await["name"], "Puck (American, male)");
            let chosen = phone.json("GET", "/voices/chosen", Value::Null).await;
            assert_eq!(chosen["voices"][who]["id"], "am_puck", "{chosen}");
            assert_eq!(chosen["voices"][who]["cloned"], false);
        }
        let own = AgentVoice::default();
        for (who, engine, id, status) in [("nobody", own.engine.as_str(), own.voice_id.as_str(), 404), ("heron", "kokoro", "nobody", 400), ("heron", "pocket", "clone-0", 400), (&mango.id, "pocket", "clone-0", 400), ("heron", "pocket", "clone-../x", 400)] {
            let r = phone.send("POST", &format!("/voices/chosen/{who}"), json!({"engine": engine, "id": id})).await;
            assert_eq!(r.status(), status, "{who} {engine}/{id}");
        }
    }

    #[tokio::test]
    async fn a_voice_is_cloned_from_the_phone_used_and_deleted() {
        let mac = mac(vec![], |_| {}).await;
        let phone = mac.pair().await;
        let store = &mac.st.app.store;
        let mango = crate::agents::create(store, "Mango", "", "ask", vec![]).unwrap();
        let started = phone.json("POST", "/voices/clones/start", json!({"name": "Ana", "mine": false})).await;
        let text = |page: usize| started["pages"][page].as_str().unwrap();
        let read = |page: usize, pitch: f32| json!({"id": started["id"], "page": page, "sound": sound(text(page), pitch)});
        // What a phone says it heard changes nothing.
        let claimed = json!({"id": started["id"], "page": 0, "heard": text(0), "sound": sound("Good evening, and welcome to the show.", 120.0)});
        assert_eq!(phone.send("POST", "/voices/clones/take", claimed).await.status(), 400);
        assert_eq!(phone.json("POST", "/voices/clones/take", read(0, 120.0)).await, json!({"clone": null}));
        let other = phone.send("POST", "/voices/clones/take", read(1, 300.0)).await;
        assert_eq!(other.status(), 400);
        assert!(other.json::<Value>().await.unwrap()["error"].as_str().unwrap().contains("same person"));
        phone.json("POST", "/voices/clones/take", read(1, 120.0)).await;
        let made = phone.json("POST", "/voices/clones/take", read(2, 120.0)).await["clone"].clone();
        assert_eq!((&made["name"], &made["cloned"]), (&json!("Ana (cloned)"), &json!(true)));
        let id = made["id"].as_str().unwrap();

        let listed = phone.json("GET", "/voices", Value::Null).await;
        assert!(listed["voices"].as_array().unwrap().iter().any(|v| v["id"] == made["id"] && v["name"] == "Ana (cloned)" && v["cloned"] == true));
        if crate::voices::engine_linked("pocket") {
            for who in ["heron", mango.id.as_str()] {
                phone.json("POST", &format!("/voices/chosen/{who}"), json!({"engine": "pocket", "id": id})).await;
            }
            // Neither may start while the other is there.
            let link = super::super::settings::save_settings(&mac.st.app, &json!({"agent_link": true}));
            assert!(link.is_err_and(|e| e.1.contains("cloned voice")));
        }

        assert_eq!(phone.json("DELETE", &format!("/voices/clones/{id}"), Value::Null).await, json!({"deleted": true}));
        let chosen = phone.json("GET", "/voices/chosen", Value::Null).await;
        for who in ["heron", mango.id.as_str()] {
            assert_eq!(chosen["voices"][who]["cloned"], false, "{chosen}");
            assert_ne!(chosen["voices"][who]["id"], id);
        }
        assert_eq!(phone.send("DELETE", &format!("/voices/clones/{id}"), Value::Null).await.status(), 404);
        assert_eq!(phone.json("GET", "/voices/clones", Value::Null).await["clones"], json!([]));
    }

    #[tokio::test]
    async fn agent_link_turns_cloning_off() {
        let mac = mac(vec![], |c| c.agent.agent_link = true).await;
        let phone = mac.pair().await;
        assert_eq!(phone.json("GET", "/voices/clones", Value::Null).await["agent_link"], true);
        assert_eq!(phone.send("POST", "/voices/clones/start", json!({"name": "Ana"})).await.status(), 409);
        assert!(crate::agents::set_voice(&mac.st.app.store, "mango", clone(), true).unwrap_err().to_string().contains("Agent Link"));
    }
}

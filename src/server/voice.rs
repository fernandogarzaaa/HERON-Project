//! Speech, Agent Link presence, and spoken turns.

use super::*;

/// What `POST /api/settings` may not do to voices, checked against the settings as they would be:
/// Heron's own voice must be a real, allowed choice, and Agent Link cannot meet a cloned
/// voice, whether the voice is picked after the switch or the switch after the voice.
pub(super) fn check_voice_settings(app: &App, body: &Value, would_be: &crate::config::AgentConfig) -> std::result::Result<(), super::ApiError> {
    let sets = |k: &str| body.get(k).is_some();
    let voice = crate::voices::AgentVoice { engine: would_be.voice_engine.clone(), voice_id: would_be.voice_id.clone() };
    if sets("voice_engine") || sets("voice_id") {
        crate::voices::validate_voice_for(&voice, crate::agents::owner_voice_recorded(&app.store), would_be.agent_link).map_err(|e| super::bad(&e.to_string()))?;
        crate::voice_clones::check(&app.store, &voice).map_err(|e| super::bad(&e.to_string()))?;
    }
    if would_be.agent_link && body.get("agent_link").and_then(|v| v.as_bool()) == Some(true) {
        let mut users = crate::agents::clone_users(&app.store);
        if crate::voices::is_clone(&voice) {
            users.insert(0, would_be.name.clone());
        }
        if !users.is_empty() {
            return Err(super::bad(&format!("Agent Link can't turn on while {} speaks with a cloned voice. {}", users.join(" and "), crate::voices::CLONE_LINK_MESSAGE)));
        }
    }
    Ok(())
}

/// The most text `GET /api/voice/speak` takes in one request.
pub(super) const MAX_SPEAK_CHARS: usize = 2_000;

#[derive(Deserialize)]
pub(super) struct SpeakQuery {
    text: Option<String>,
    agent_id: Option<String>,
    /// A voice to hear before it is chosen, with `voice_id`. It stands in for the agent's own.
    engine: Option<String>,
    voice_id: Option<String>,
}

/// The voice a request speaks with: the saved agent's, or Heron's own from settings.
pub(super) fn voice_for(app: &App, cfg: &Config, agent_id: Option<&str>) -> std::result::Result<crate::voices::AgentVoice, super::ApiError> {
    match agent_id.map(str::trim).filter(|id| !id.is_empty() && *id != "heron") {
        None => Ok(crate::voices::AgentVoice { engine: cfg.agent.voice_engine.clone(), voice_id: cfg.agent.voice_id.clone() }),
        // A team bot that is a model account and no named agent: the account's place in the list gives
        // it a voice no agent has.
        Some(id) if id.starts_with(crate::team::ACCOUNT_SPEAKER) => {
            let account = &id[crate::team::ACCOUNT_SPEAKER.len()..];
            if account == crate::accounts::SETTINGS {
                return voice_for(app, cfg, None);
            }
            let place = crate::accounts::list(&app.store)?.iter().position(|a| a.id == account).ok_or_else(|| super::ApiError(StatusCode::NOT_FOUND, "That account is not on this computer.".into()))?;
            let mut taken: Vec<_> = crate::agents::list(&app.store)?.into_iter().map(|a| a.voice).collect();
            taken.push(voice_for(app, cfg, None)?);
            Ok(crate::voices::cast(place, &taken))
        }
        Some(id) => crate::agents::list(&app.store)?
            .into_iter()
            .find(|agent| agent.id == id)
            .map(|agent| agent.voice)
            .ok_or_else(|| super::ApiError(StatusCode::NOT_FOUND, "That agent is not on this computer.".into())),
    }
}

/// The answer that sends the app to the Mac's own voice, and says why.
pub(super) fn voice_unavailable(reason: impl Into<String>) -> Response {
    (StatusCode::SERVICE_UNAVAILABLE, Json(json!({"reason": reason.into()}))).into_response()
}

/// Heron speaks. Renders `text` in the agent's voice and streams it as 16-bit mono PCM at 24 kHz,
/// one sentence per chunk, so the first sentence plays while the next is still being made. Samples
/// are signed little-endian, as the Mac plays them (`x-heron-pcm: s16le`), whatever the `L16`
/// label's network order says. The work stops when the client closes the connection. When the
/// engine cannot speak (Intel Mac, no model, a failed check) the answer is `503 {"reason"}` and the
/// app uses the system voice.
pub(super) async fn voice_speak(State(st): super::S, Query(q): Query<SpeakQuery>) -> std::result::Result<Response, super::ApiError> {
    let text = q.text.unwrap_or_default().trim().to_string();
    if text.is_empty() {
        return Err(super::bad("text is empty"));
    }
    if text.chars().count() > MAX_SPEAK_CHARS {
        return Err(super::bad(&format!("text is over {MAX_SPEAK_CHARS} characters")));
    }
    let cfg = st.app.cfg();
    let owner_ready = crate::agents::owner_voice_recorded(&st.app.store);
    let voice = match (q.engine, q.voice_id) {
        (None, None) => voice_for(&st.app, &cfg, q.agent_id.as_deref())?,
        (Some(engine), Some(voice_id)) => {
            let voice = crate::voices::AgentVoice { engine, voice_id };
            // An engine this build does not have is no mistake of the caller's: like a saved voice of
            // that engine, it gets the 503 below, with the reason.
            let absent = matches!(voice.engine.as_str(), crate::voices::KOKORO | crate::voices::POCKET) && !crate::voices::engine_linked(&voice.engine);
            if !absent || crate::voices::is_clone(&voice) {
                crate::voices::validate_voice_for(&voice, owner_ready, cfg.agent.agent_link).map_err(|e| super::bad(&e.to_string()))?;
            }
            crate::voice_clones::check(&st.app.store, &voice).map_err(|e| super::bad(&e.to_string()))?;
            voice
        }
        _ => return Err(super::bad("engine and voice_id go together")),
    };
    // A cloned voice would sound like the owner to Heron's own microphone (T1).
    if cfg.agent.agent_link && crate::voices::is_clone(&voice) {
        return Ok(voice_unavailable(crate::voices::CLONE_LINK_MESSAGE));
    }
    let (home, espeak) = (cfg.home.clone(), cfg.agent.espeak_path.clone());
    // Checking a model hashes it, and espeak-ng and the model run for a while: none of it on the runtime.
    let prepared = tokio::task::spawn_blocking(move || {
        let (plan, why) = crate::speech::prepare(&home, &voice, owner_ready)?;
        let speaker = crate::speech::Speaker::open(&home, &plan, &espeak)?;
        anyhow::Ok(speaker.ok_or(why))
    })
    .await
    .map_err(|e| anyhow::anyhow!("speech stopped: {e}"))?;
    let speaker = match prepared {
        Err(e) => return Ok(voice_unavailable(format!("{e:#}"))),
        Ok(Err(why)) => return Ok(voice_unavailable(why.unwrap_or_else(|| "This voice is the Mac's own.".into()))),
        Ok(Ok(speaker)) => Arc::new(speaker),
    };
    let sentences = {
        let speaker = speaker.clone();
        tokio::task::spawn_blocking(move || speaker.sentences(&text)).await.map_err(|e| anyhow::anyhow!("speech stopped: {e}"))?
    };
    let mut sentences = sentences.into_iter();
    let Some(first) = sentences.next() else {
        return Err(super::bad("There is nothing in that text to say."));
    };
    // The first sentence is made before answering, so a model that cannot run is a 503, not a cut-off stream.
    let first_pcm = {
        let speaker = speaker.clone();
        tokio::task::spawn_blocking(move || speaker.render(&first)).await.map_err(|e| anyhow::anyhow!("speech stopped: {e}"))?
    };
    let first_pcm = match first_pcm {
        Ok(pcm) => pcm,
        Err(e) => return Ok(voice_unavailable(format!("{e:#}"))),
    };
    let (tx, rx) = tokio::sync::mpsc::channel::<std::io::Result<Vec<u8>>>(1);
    let _ = tx.send(Ok(pcm_s16le(&first_pcm))).await;
    tokio::task::spawn_blocking(move || {
        for sentence in sentences {
            // The client closed the connection: stop making sound nobody will hear.
            if tx.is_closed() {
                return;
            }
            match speaker.render(&sentence) {
                Ok(pcm) => {
                    if tx.blocking_send(Ok(pcm_s16le(&pcm))).is_err() {
                        return;
                    }
                }
                Err(e) => {
                    // Ends the response early and uncleanly, so the app can tell it was cut short.
                    let _ = tx.blocking_send(Err(std::io::Error::other(format!("{e:#}"))));
                    return;
                }
            }
        }
    });
    let body = axum::body::Body::from_stream(tokio_stream::wrappers::ReceiverStream::new(rx));
    Ok((
        [
            (header::CONTENT_TYPE, "audio/L16; rate=24000; channels=1"),
            (header::CACHE_CONTROL, "no-store"),
            (header::HeaderName::from_static("x-heron-pcm"), "s16le"),
        ],
        body,
    )
        .into_response())
}

/// Samples in `[-1, 1]` as signed 16-bit little-endian bytes.
pub(super) fn pcm_s16le(samples: &[f32]) -> Vec<u8> {
    crate::voice::LiveVoice::samples_from_f32(samples).iter().flat_map(|s| s.to_le_bytes()).collect()
}

/// The voices this Mac can pick from, whether each can speak right now (`installed`), and which
/// engines can and why not.
pub(super) async fn list_voices(State(st): super::S) -> super::ApiResult {
    let cfg = st.app.cfg();
    let home = cfg.home.clone();
    let voice = |engine: &str, id: &str| crate::voices::AgentVoice { engine: engine.into(), voice_id: id.into() };
    let mut voices = vec![voice(crate::voices::SYSTEM, crate::voices::SYSTEM)];
    voices.extend(crate::voices::kokoro_voices().iter().map(|id| voice(crate::voices::KOKORO, id)));
    voices.extend(crate::voices::pocket_voices().iter().map(|id| voice(crate::voices::POCKET, id)));
    // The owner's clone is offered only once recorded, and never while Agent Link is on.
    let owner_ready = crate::agents::owner_voice_recorded(&st.app.store);
    if owner_ready && !cfg.agent.agent_link {
        voices.push(voice(crate::voices::POCKET, crate::voices::OWNER));
    }
    let clones = if cfg.agent.agent_link { vec![] } else { crate::voice_clones::list(&st.app.store) };
    voices.extend(clones.iter().map(|c| c.voice()));
    let (voices, statuses, installed) = tokio::task::spawn_blocking(move || {
        let installed = crate::speech::installed(&home, &voices, owner_ready);
        (voices, crate::speech::engine_statuses(&home), installed)
    })
    .await
    .map_err(|e| anyhow::anyhow!("speech stopped: {e}"))?;
    let engines: Vec<Value> = statuses.iter().map(|s| json!({"id": s.id, "available": s.available, "reason": s.reason})).collect();
    let voices: Vec<Value> = voices
        .iter()
        .zip(installed)
        .map(|(v, installed)| {
            let name = match clones.iter().find(|c| c.id == v.voice_id) {
                Some(clone) => clone.title(),
                None if v.voice_id == crate::voices::OWNER => "My own voice".to_string(),
                None => crate::voices::display_name(&v.engine, &v.voice_id),
            };
            json!({"engine": v.engine, "id": v.voice_id, "name": name, "installed": installed, "cloned": crate::voices::is_clone(v)})
        })
        .collect();
    Ok(Json(json!({"engines": engines, "voices": voices})))
}

/// The voices that can be downloaded, by accent, and how the download is going.
pub(super) async fn voice_packs(State(st): super::S) -> super::ApiResult {
    let status = tokio::task::spawn_blocking(move || st.voice_packs.status(&st.app.cfg().home)).await;
    Ok(Json(status.map_err(|e| anyhow::anyhow!("reading the voices stopped: {e}"))?))
}

/// One of the three: `pack` is a pack's id or `all`, `voice_id` a single Kokoro voice, `engine` what copies voices.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct DownloadBody {
    pack: Option<String>,
    voice_id: Option<String>,
    engine: Option<String>,
}

impl DownloadBody {
    fn want(self) -> std::result::Result<crate::voice_packs::Want, super::ApiError> {
        use crate::voice_packs::Want;
        match (self.pack, self.voice_id, self.engine) {
            (Some(pack), None, None) if pack == "all" => Ok(Want::All),
            (Some(pack), None, None) => Ok(Want::Pack(pack)),
            (None, Some(id), None) => Ok(Want::Voice(id)),
            (None, None, Some(id)) => Ok(Want::Engine(id)),
            _ => Err(super::bad("Say which voices you mean.")),
        }
    }
}

fn pack_error(e: crate::voice_packs::StartError) -> super::ApiError {
    use crate::voice_packs::StartError;
    match e {
        StartError::Busy => super::ApiError(StatusCode::CONFLICT, "Voices are already downloading. Wait for that or cancel it.".into()),
        StartError::Unknown => super::ApiError(StatusCode::NOT_FOUND, "Heron does not know these voices.".into()),
        StartError::Unavailable => super::ApiError(StatusCode::CONFLICT, "These voices need a Mac with Apple silicon.".into()),
        StartError::Needed => super::ApiError(StatusCode::CONFLICT, "Qwen3-TTS needs Pocket TTS. Remove Qwen3-TTS first.".into()),
        StartError::Disk(why) => super::ApiError(StatusCode::INTERNAL_SERVER_ERROR, format!("The voices could not be removed: {why}")),
    }
}

/// Remove downloaded voices or an engine. A voice that someone speaks with stays.
pub(super) async fn remove_voices(State(st): super::S, Json(body): Json<DownloadBody>) -> super::ApiResult {
    let want = body.want()?;
    let name = format!("{want:?}");
    let mut used = vec![voice_for(&st.app, &st.app.cfg(), None)?];
    used.extend(crate::agents::list(&st.app.store)?.into_iter().map(|a| a.voice));
    let state = st.clone();
    let removed = tokio::task::spawn_blocking(move || state.voice_packs.remove(&state.app.cfg().home, &want, &used)).await;
    removed.map_err(|e| anyhow::anyhow!("removing the voices stopped: {e}"))?.map_err(pack_error)?;
    st.app.store.audit("voices", "voices.remove", &name, "user-local", "");
    voice_packs(State(st)).await
}

/// Start a download the owner asked for. No tool calls this route, so a model never starts one.
pub(super) async fn download_voices(State(st): super::S, Json(body): Json<DownloadBody>) -> std::result::Result<(StatusCode, Json<Value>), super::ApiError> {
    let want = body.want()?;
    let name = format!("{want:?}");
    let (state, runtime) = (st.clone(), tokio::runtime::Handle::current());
    // Finding out what is missing reads files.
    let started = tokio::task::spawn_blocking(move || {
        let _runtime = runtime.enter();
        state.voice_packs.start(&state.app.cfg().home, want)
    })
    .await
    .map_err(|e| anyhow::anyhow!("reading the voices stopped: {e}"))?;
    started.map_err(pack_error)?;
    st.app.store.audit("voices", "voices.download", &name, "user-local", "");
    Ok((StatusCode::ACCEPTED, voice_packs(State(st)).await?))
}

pub(super) async fn cancel_voices(State(st): super::S) -> std::result::Result<StatusCode, super::ApiError> {
    if st.voice_packs.cancel() {
        Ok(StatusCode::NO_CONTENT)
    } else {
        Err(super::ApiError(StatusCode::NOT_FOUND, "No voices are downloading.".into()))
    }
}

/// The Mac app reports each sentence it spoke, whatever engine spoke it. The last few are kept in
/// memory so Heron's own voice, heard back through the microphone, is not taken for the owner's.
pub(super) async fn voice_played(State(st): super::S, Json(body): Json<Value>) -> std::result::Result<StatusCode, super::ApiError> {
    let played = crate::link::addressing::PlayedStore::parse(&body).map_err(|e| super::bad(&e))?;
    st.app.played.record(played);
    // A long reply is one report of "speaking"; each sentence of it shows that it is still true.
    let until = tokio::time::Instant::now() + HOLDS;
    st.sounding.lock().values_mut().filter(|(state, _)| *state == "speaking").for_each(|held| held.1 = until);
    Ok(StatusCode::NO_CONTENT)
}

/// How long a report of speaking or listening holds. The one who reported may quit without a word.
const HOLDS: Duration = Duration::from_secs(if cfg!(test) { 2 } else { 30 });

/// What each agent was last reported to be doing with sound, and until when that holds.
#[derive(Default)]
pub(super) struct Sounding(Mutex<HashMap<String, (&'static str, tokio::time::Instant)>>);

impl Sounding {
    fn lock(&self) -> std::sync::MutexGuard<'_, HashMap<String, (&'static str, tokio::time::Instant)>> {
        self.0.lock().unwrap_or_else(|e| e.into_inner())
    }
}

fn tell_voice(st: &super::ServerState, agent: &str, state: &str) {
    st.app.events.publish("", "", json!({"type": "agent_voice", "agent_id": agent, "state": state}));
}

/// Tell every client `idle` once `agent`'s report has run out without a newer one.
async fn run_out(st: Arc<super::ServerState>, agent: String, mut until: tokio::time::Instant) {
    loop {
        tokio::time::sleep_until(until).await;
        let mut held = st.sounding.lock();
        match held.get(&agent) {
            Some((_, later)) if *later > tokio::time::Instant::now() => until = *later,
            Some(_) => {
                held.remove(&agent);
                return tell_voice(&st, &agent, "idle");
            }
            None => return,
        }
    }
}

/// Whoever plays or hears sound says which agent it is for, and every client shows it: `agent_voice`
/// events. "Speaking" and "listening" hold for [`HOLDS`] unless reported again.
pub(super) async fn voice_activity(State(st): super::S, Json(body): Json<Value>) -> std::result::Result<StatusCode, super::ApiError> {
    let state = body.get("state").and_then(Value::as_str).and_then(|s| ["speaking", "listening", "idle"].into_iter().find(|k| *k == s)).ok_or_else(|| super::bad("state must be speaking, listening or idle."))?;
    let agent = body.get("agent_id").and_then(Value::as_str).map(str::trim).filter(|a| !a.is_empty()).unwrap_or("heron");
    // Also checks that there is such an agent.
    voice_for(&st.app, &st.app.cfg(), Some(agent))?;
    // Told while the map is held, so a report that runs out now cannot be told after a newer one.
    let mut held = st.sounding.lock();
    if state == "idle" {
        held.remove(agent);
    } else {
        let until = tokio::time::Instant::now() + HOLDS;
        if held.insert(agent.to_string(), (state, until)).is_none() {
            tokio::spawn(run_out(st.clone(), agent.to_string(), until));
        }
    }
    tell_voice(&st, agent, state);
    Ok(StatusCode::NO_CONTENT)
}

/// What the Mac app's camera sees at the desk: a face count and, once identity exists, a score. The
/// core decides who is present, keeps it in memory only and publishes changes as `presence` events.
/// Refused while Agent Link is off.
pub(super) async fn post_presence(State(st): super::S, Json(body): Json<Value>) -> std::result::Result<StatusCode, super::ApiError> {
    let report = crate::link::presence::parse(&body).map_err(|e| super::bad(&e))?;
    if !st.app.cfg().agent.agent_link {
        return Err(super::ApiError(StatusCode::CONFLICT, "Agent Link is off, so Heron is not watching the desk.".into()));
    }
    st.app.record_presence(&report);
    Ok(StatusCode::NO_CONTENT)
}

/// "Not now": mute spoken alerts for `minutes` (0 clears). Muting only makes Heron quieter, so it
/// needs no verification. The alerts still arrive as their usual notifications.
pub(super) async fn link_mute(State(st): super::S, Json(body): Json<Value>) -> super::ApiResult {
    let minutes = crate::link::speak_first::parse_mute(&body).map_err(|e| super::bad(&e))?;
    let until = crate::link::speak_first::set_mute(&st.app.store, minutes, crate::link::speak_first::wall_ms()).map_err(|e| super::ApiError(StatusCode::INTERNAL_SERVER_ERROR, format!("{e:#}")))?;
    st.app.store.audit("", "link mute", "", if until.is_some() { "muted" } else { "cleared" }, &format!("minutes={minutes}"));
    Ok(Json(json!({"muted_until_ms": until})))
}

/// Pause lives in the Mac app; this tells the core, which then speaks nothing first and refuses
/// hands-free desk turns until it is resumed. Talk still works. In memory only.
pub(super) async fn link_pause(State(st): super::S, Json(body): Json<Value>) -> std::result::Result<StatusCode, super::ApiError> {
    let paused = body.get("paused").and_then(Value::as_bool).ok_or_else(|| super::bad("paused must be true or false."))?;
    st.app.link.set_paused(paused);
    Ok(StatusCode::NO_CONTENT)
}

/// One spoken turn from the Mac's own microphone: Talk or hands-free at the desk. Siri stays on
/// `/ask`. The core first screens it ([`crate::link::addressing`]): a stop command answers
/// `{"stop": true, "muted_until_ms": ...}`, and a desk transcript that is Heron's own echo or not
/// meant for the agent answers `{"dropped": true}`; neither is stored, logged as text or sent to a
/// model. Otherwise the core decides whether the words are the owner's ([`crate::link::verdict`])
/// and picks the conversation; the turn then runs as a chat does, under the `room` policy, and the
/// stream starts with one `verdict` event. Nothing here can approve anything.
/// `call: true` marks a turn of a live call: the agent is told to answer as on the phone, and a
/// spoken answer still being given in that conversation is stopped, with what it had said kept.
/// `interrupted: true` tells the agent its last answer was cut off. Both are read for Talk only.
pub(super) async fn voice_utterance(State(st): super::S, Json(body): Json<Value>) -> std::result::Result<Response, super::ApiError> {
    take_utterance(st, body, super::chat::Turn::Spoken).await
}

/// [`voice_utterance`], for the kind of turn it is.
pub(super) async fn take_utterance(st: Arc<super::ServerState>, body: Value, mut turn: super::chat::Turn) -> std::result::Result<Response, super::ApiError> {
    let input = crate::link::parse_utterance(&body).map_err(|e| super::bad(&e))?;
    let link = crate::link::LinkConfig::from_agent(&st.app.cfg().agent);
    if !link.admits(input.source) {
        return Err(super::ApiError(StatusCode::CONFLICT, "Agent Link is off, so Heron is not listening at the desk.".into()));
    }
    if input.source == crate::link::Source::Desk && st.app.link.paused() {
        return Err(super::ApiError(StatusCode::CONFLICT, "Agent Link is paused, so Heron is not listening at the desk.".into()));
    }
    let utterance_error = |e: anyhow::Error| {
        if e.is::<crate::link::UnknownAgent>() {
            super::ApiError(StatusCode::NOT_FOUND, "That agent is not on this computer.".into())
        } else {
            super::ApiError(StatusCode::INTERNAL_SERVER_ERROR, format!("{e:#}"))
        }
    };
    // What the owner put in the message box goes with what they say about it. Hands-free words carry nothing.
    let attachments = body.get("attachments").and_then(Value::as_array).filter(|_| input.source == crate::link::Source::Talk);
    let shared = crate::senses::parse(attachments.map_or(&[], Vec::as_slice)).map_err(|e| super::bad(&e))?;
    let team = input.session_id.as_deref().filter(|id| input.source == crate::link::Source::Talk && crate::team::is_team(&st.app.store, id)).is_some();
    let input = if team { input } else { st.app.link.direct(&st.app.store, &st.app.cfg().agent, &st.app.played, input).map_err(utterance_error)? };
    let screened = crate::link::screen_utterance(&st.app.store, &st.app.cfg().agent, &st.app.played, &input).map_err(utterance_error)?;
    let input = match screened {
        // Only quieter, so no verdict and no risk notice stand in front of it.
        crate::link::Screened::Stop(stop) => {
            // Spoken input only tightens: a longer mute the owner set stays.
            let until = if stop.mutes() {
                Some(crate::link::speak_first::extend_mute(&st.app.store, crate::link::speak_first::NOT_NOW_MINUTES, crate::link::speak_first::wall_ms()).map_err(|e| super::ApiError(StatusCode::INTERNAL_SERVER_ERROR, format!("{e:#}")))?)
            } else {
                None
            };
            st.app.store.audit("", "link stop", "", stop.as_str(), &format!("source={}", input.source.as_str()));
            return Ok(Json(json!({"stop": true, "muted_until_ms": until})).into_response());
        }
        crate::link::Screened::Dropped(_) => return Ok(Json(json!({"dropped": true})).into_response()),
        crate::link::Screened::Forward(text) => crate::link::UtteranceInput { text, ..input },
    };
    // A team works on what the owner writes. Words nobody has checked would taint its chat, so they
    // come back as a draft: the owner reads them and sends them.
    if team {
        return Ok(Json(json!({"draft": input.text})).into_response());
    }
    if crate::risk_notice::blocks(&st.app.store) {
        return Err(super::ApiError(StatusCode::PRECONDITION_REQUIRED, "risk_notice_not_accepted".into()));
    }
    let now = crate::link::clock::now_ms();
    let enrollment = crate::link::current_enrollment(&st.app.store, &st.app.cfg().home);
    let phone = body["phone"].as_str().filter(|_| turn == super::chat::Turn::PhoneCall);
    // The owner showed their face to the phone this call is held on, and the phone's key signed for it
    // (`signed::begin_call`). A car's call never counts: others ride along, and nobody looks at the phone.
    let pass = body["known_call"].as_str().filter(|_| input.manner.call && input.manner.screen == crate::link::Screen::Phone);
    let known = phone.and_then(|phone| Some((phone, super::signed::known_call(&st, phone, pass)?)));
    let after = match (phone, input.session_id.as_deref()) {
        (Some(phone), Some(id)) if known.is_none() && super::signed::was_held(&st, phone, id) => crate::link::route_after_known_call(&st.app.store, &input, id).map_err(utterance_error)?,
        _ => None,
    };
    let goes_on = after.is_some();
    let mut routed = match (&known, after) {
        (Some((phone, held)), _) => {
            turn = super::chat::Turn::KnownCall;
            let routed = crate::link::route_known_call(&st.app.store, &input, held).map_err(utterance_error)?;
            super::signed::hold(&st, phone, &routed.agent_id, &routed.session.id)?;
            routed
        }
        (None, Some(routed)) => routed,
        (None, None) => crate::link::route_utterance(&st.app.store, &input, enrollment.as_ref(), now, link, crate::link::verdict::verdict).map_err(utterance_error)?,
    };
    st.app.link.talked(now);
    if input.manner.call {
        st.app.rings.on_call(crate::util::now_ts());
    }
    // On a call a new turn takes the place of the spoken answer still being given. Work typed in that
    // conversation goes on, and this turn is told it is busy.
    if input.manner.call && super::chat::stop_run(&st, &routed.session.id, true).await {
        routed.session = crate::agent::Session::load(&st.app.store, &routed.session.id)?;
    }
    // Without a look at its owner's face, a call held on a paired phone comes over that phone's authenticated channel, and its
    // microphone is the phone's, not the Mac's. Words there that are not verified as the owner's
    // stay outside content: the conversation is the tainted Talk one, the verdict stays `outside`,
    // and the phone-call policy holds every change at ask. Only the label changes, so the model
    // does not take the person on the call for someone speaking at the desk. The Mac's own Talk
    // and desk turns keep the "heard at the desk" wrapper.
    if turn == super::chat::Turn::PhoneCall && matches!(routed.verdict, crate::link::Verdict::Outside(_)) {
        let said = crate::hidden_text::strip(&input.text).0;
        // In a conversation the call had before, the mark tells it from what was typed there.
        routed.message = if goes_on { format!("{} {said}", crate::link::SPOKEN_MARK) } else { said.into_owned() };
    }
    crate::reach::for_home(&st.app.cfg().home).message_from(&routed.session.id, phone);
    routed.session.shared = shared;
    routed.session.manner = input.manner;
    let first = json!({"type": "verdict", "verdict": routed.verdict.label(), "reason": routed.verdict.reason(), "session_id": routed.session.id, "agent_id": routed.agent_id});
    Ok(super::chat::launch_run(&st, routed.session, routed.message, turn, Some(first)))
}

/// The one camera frame a `look_request` asked for: raw JPEG, at most 2 MB, once per id, within 5 s.
pub(super) async fn post_look(State(st): super::S, axum::extract::Path(id): axum::extract::Path<String>, body: axum::body::Bytes) -> std::result::Result<StatusCode, super::ApiError> {
    use crate::link::look;
    if body.len() > look::MAX_FRAME_BYTES {
        return Err(super::ApiError(StatusCode::PAYLOAD_TOO_LARGE, "A camera frame can be at most 2 MB.".into()));
    }
    if !body.starts_with(&[0xff, 0xd8, 0xff]) {
        return Err(super::bad("A camera frame must be a JPEG."));
    }
    match look::broker(&st.app.cfg().home).deliver(&id, body.to_vec(), crate::link::clock::now_ms()) {
        Ok(()) => Ok(StatusCode::NO_CONTENT),
        Err(look::Refused::Unknown) => Err(super::ApiError(StatusCode::NOT_FOUND, "No look asked for this frame.".into())),
        Err(look::Refused::Gone) => Err(super::ApiError(StatusCode::GONE, "This look already has its frame or expired.".into())),
    }
}

/// The field key that seals the enrollment, from the core's home.
fn enrollment_key(st: &super::ServerState) -> std::result::Result<String, super::ApiError> {
    crate::config::Config::database_key(&st.app.cfg().home).map_err(|e| super::ApiError(StatusCode::INTERNAL_SERVER_ERROR, format!("cannot read the field key: {e:#}")))
}

/// Enroll the owner: the Mac app posts the averaged face and voice embeddings it computed with the
/// pinned models. The core seals them with the field key and answers the `enrollment_version` that
/// every later utterance and presence report must carry. Refused while Agent Link is off.
pub(super) async fn post_enrollment(State(st): super::S, Json(body): Json<Value>) -> super::ApiResult {
    let req = crate::link::enrollment::parse(&body).map_err(|e| super::bad(&e))?;
    if !st.app.cfg().agent.agent_link {
        return Err(super::ApiError(StatusCode::CONFLICT, "Agent Link is off, so there is nothing to enroll for.".into()));
    }
    let key = enrollment_key(&st)?;
    let version = crate::link::enrollment::save(&st.app.store, &key, &req).map_err(|e| super::ApiError(StatusCode::INTERNAL_SERVER_ERROR, format!("{e:#}")))?;
    Ok(Json(json!({"enrollment_version": version})))
}

/// What the Mac app scores against: the templates, the thresholds and whether a model or threshold
/// changed since enrollment (`stale`, Settings then offers Re-enroll). `{"enrolled": false}` when
/// there is none.
pub(super) async fn get_enrollment(State(st): super::S) -> super::ApiResult {
    let key = enrollment_key(&st)?;
    // `owner_verdict` is "Trust my verified voice", so Settings shows the switch as the core has it.
    let owner_verdict = st.app.cfg().agent.link_owner_verdict;
    let mut body = match crate::link::enrollment::load(&st.app.store, &key) {
        Some(stored) => stored.to_json(),
        None => json!({"enrolled": false}),
    };
    body["owner_verdict"] = json!(owner_verdict);
    Ok(Json(body))
}

/// "Delete my face and voice data".
pub(super) async fn delete_enrollment(State(st): super::S) -> std::result::Result<StatusCode, super::ApiError> {
    crate::link::enrollment::delete(&st.app.store).map_err(|e| super::ApiError(StatusCode::INTERNAL_SERVER_ERROR, format!("{e:#}")))?;
    Ok(StatusCode::NO_CONTENT)
}

pub(super) fn routes() -> Router<Arc<super::ServerState>> {
    Router::new()
        .route("/voice/utterance", post(voice_utterance).layer(axum::extract::DefaultBodyLimit::max(crate::senses::MAX_BODY_BYTES)))
        .route("/voice/activity", post(voice_activity))
        .route("/voice/speak", get(voice_speak))
        .route("/voice/played", post(voice_played))
        .route("/presence", post(post_presence))
        .route("/link/mute", post(link_mute))
        .route("/link/pause", post(link_pause))
        .route("/voice/look/{id}", post(post_look).layer(axum::extract::DefaultBodyLimit::max(crate::link::look::MAX_FRAME_BYTES + 1)))
        .route("/link/enrollment", post(post_enrollment).get(get_enrollment).delete(delete_enrollment))
        .route("/voices", get(list_voices))
        .merge(pack_routes())
}

/// The phone has these too: what it can choose from is what the computer holds.
pub(super) fn pack_routes() -> Router<Arc<super::ServerState>> {
    Router::new()
        .route("/voices/packs", get(voice_packs).post(download_voices).delete(cancel_voices))
        .route("/voices/packs/remove", post(remove_voices))
}

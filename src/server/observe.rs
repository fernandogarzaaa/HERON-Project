//! What Heron may watch on this Mac, and the uploads from the app that watches (docs/designs/heron-harness2.md §8).
//! A phone can't reach these routes (`auth.rs`).

use super::*;
use crate::observe::{forget, Log, Settings, Visit, MAX_BATCH, RETENTION_DAYS};

fn view(st: &super::ServerState) -> super::ApiResult {
    let s = Settings::load(&st.app.store);
    let (held, since) = Log::existing(&st.app.cfg().home).and_then(|l| l.held().ok()).unwrap_or((0, None));
    Ok(Json(json!({
        "apps": s.apps, "screen": s.screen, "keys": s.keys, "exclude": s.exclude, "held": held, "held_since": since, "retention_days": RETENTION_DAYS,
        // JSON readers lose digits past 2^53: null is "until resumed".
        "paused": s.paused_until > crate::util::now_ts(),
        "paused_until": (s.paused_until < i64::MAX).then_some(s.paused_until),
    })))
}

async fn get_observe(State(st): super::S) -> super::ApiResult {
    view(&st)
}

/// `pause_minutes`: 0 resumes, a number pauses that long, null pauses until resumed.
async fn set_observe(State(st): super::S, Json(b): Json<Value>) -> super::ApiResult {
    let mut s = Settings::load(&st.app.store);
    let was_on = s.on();
    if let Some(v) = b.get("apps").and_then(Value::as_bool) {
        s.apps = v;
    }
    if let Some(v) = b.get("screen").and_then(Value::as_bool) {
        s.screen = v;
    }
    if let Some(v) = b.get("keys").and_then(Value::as_bool) {
        s.keys = v;
    }
    if let Some(v) = b.get("pause_minutes") {
        s.paused_until = match v.as_i64() {
            Some(m) if m <= 0 => 0,
            Some(m) => crate::util::now_ts().saturating_add(m.saturating_mul(60)),
            None if v.is_null() => i64::MAX,
            None => return Err(super::bad("pause_minutes must be a number or null.")),
        };
    }
    if let Some(v) = b.get("exclude") {
        let list: Vec<String> = serde_json::from_value(v.clone()).map_err(|_| super::bad("exclude must be a list of app ids."))?;
        s.exclude = list.into_iter().map(|x| x.trim().to_string()).filter(|x| !x.is_empty() && x.len() <= 200).take(200).collect();
    }
    s.save(&st.app.store)?;
    // What is watched is there to be offered as work, so turning it on makes it a source of offers.
    let source = crate::proactive::evidence::Source::Activity.as_str();
    if s.on() && !was_on && !st.app.cfg().agent.proactive_sources.iter().any(|x| x == source) {
        st.app.update_config(ConfigChange::edit(|cfg| cfg.agent.proactive_sources.push(source.to_string())))?;
    }
    view(&st)
}

async fn ingest(State(st): super::S, Json(b): Json<Value>) -> super::ApiResult {
    let visits: Vec<Visit> = serde_json::from_value(b.get("visits").cloned().unwrap_or(Value::Null)).map_err(|_| super::bad("visits must be a list of visits."))?;
    if visits.len() > MAX_BATCH {
        return Err(super::bad("Too many visits at once."));
    }
    if st.app.paused() {
        return Ok(Json(json!({"kept": 0})));
    }
    let (settings, home) = (Settings::load(&st.app.store), st.app.cfg().home.clone());
    let now = crate::util::now_ts();
    let kept = if settings.on() { tokio::task::spawn_blocking(move || Log::open(&home)?.record(&settings, &visits, now)).await?? } else { 0 };
    Ok(Json(json!({"kept": kept})))
}

async fn forget_all(State(st): super::S) -> super::ApiResult {
    forget(&st.app.store, &st.app.cfg().home)?;
    view(&st)
}

pub(super) fn routes() -> Router<Arc<super::ServerState>> {
    Router::new().route("/observe", get(get_observe).post(set_observe).delete(forget_all)).route("/observe/visits", post(ingest))
}

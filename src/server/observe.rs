//! Manage retained visits and app exclusions. Older clients can still send batches, which are discarded.
//! A phone can't reach these routes (`auth.rs`).

use super::*;
use crate::observe::{forget, Log, Settings, Visit, MAX_BATCH, RETENTION_DAYS};

pub(super) fn exclusions(store: &crate::store::Store) -> Result<Settings, ApiError> {
    Settings::read(store).map_err(|_| ApiError::new(StatusCode::SERVICE_UNAVAILABLE, "Could not read the excluded apps. Reload and try again."))
}

fn view(st: &super::ServerState) -> super::ApiResult {
    let s = exclusions(&st.app.store)?;
    let (held, since) = Log::try_existing(&st.app.cfg().home)
        .and_then(|log| log.map(|l| l.held()).transpose())
        .map_err(|_| ApiError::new(StatusCode::SERVICE_UNAVAILABLE, "Could not count earlier visits. Reload or forget earlier activity."))?
        .unwrap_or((0, None));
    Ok(Json(json!({
        "apps": false, "screen": false, "keys": false, "exclude": s.exclude, "held": held, "held_since": since, "retention_days": RETENTION_DAYS,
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
    for flag in ["apps", "screen", "keys"] {
        match b.get(flag) {
            Some(Value::Bool(true)) => return Err(ApiError::new(StatusCode::FORBIDDEN, crate::observe::UNAVAILABLE)),
            Some(Value::Bool(false)) | None => {}
            _ => return Err(super::bad("Watching settings must be true or false.")),
        }
    }
    let mut s = exclusions(&st.app.store)?;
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
        if list.len() > 200 || list.iter().any(|id| id.trim().is_empty() || id.trim().len() > 200) {
            return Err(super::bad("Enter up to 200 nonempty app IDs, each at most 200 bytes."));
        }
        s.exclude = list.into_iter().map(|id| id.trim().to_string()).collect();
    }
    s.save(&st.app.store)?;
    view(&st)
}

async fn ingest(Json(mut b): Json<Value>) -> super::ApiResult {
    let batch = b.get_mut("visits").map(Value::take).unwrap_or(Value::Null);
    let visits: Vec<Visit> = serde_json::from_value(batch).map_err(|_| super::bad("visits must be a list of visits."))?;
    if visits.len() > MAX_BATCH {
        return Err(super::bad("Too many visits at once."));
    }
    Ok(Json(json!({"kept": 0})))
}

async fn forget_all(State(st): super::S) -> super::ApiResult {
    forget(&st.app.store, &st.app.cfg().home)?;
    view(&st)
}

pub(super) fn routes() -> Router<Arc<super::ServerState>> {
    Router::new().route("/observe", get(get_observe).post(set_observe).delete(forget_all)).route("/observe/visits", post(ingest))
}

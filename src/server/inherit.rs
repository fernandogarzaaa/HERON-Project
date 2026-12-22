//! Session-inheritance routes (docs/designs/session-inheritance.md).

use super::*;
use crate::agent::Origin;
use crate::inherit::{self, Stop};

/// The conversation that continues a session.
pub(super) struct Continued {
    pub session_id: String,
    /// None when the session was already being continued: the same conversation is returned.
    pub run_id: Option<String>,
}

/// Which conversation continues a session, and the session's last change when it began.
fn record_key(key: &str) -> String {
    format!("inherit:{key}")
}

/// Two approvals of one session must not start two conversations.
static STARTING: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());

/// Continue an unfinished session in a new conversation, tainted before its first turn. The owner's
/// approval is the caller's job: this starts work.
pub(super) async fn continue_session(st: &Arc<ServerState>, key: &str) -> std::result::Result<Continued, ApiError> {
    if crate::risk_notice::blocks(&st.app.store) {
        return Err(ApiError(StatusCode::PRECONDITION_REQUIRED, "risk_notice_not_accepted".into()));
    }
    let _one = STARTING.lock().await;
    let (cfg, wanted) = (st.app.cfg(), key.to_string());
    let detail = tokio::task::spawn_blocking(move || inherit::find(&cfg, &wanted)).await.map_err(anyhow::Error::from)??;
    let Some(detail) = detail else {
        return Err(ApiError(StatusCode::NOT_FOUND, "That session is no longer on this computer.".into()));
    };
    let store = &st.app.store;
    // A session that changed since was picked up again in its own tool, and may be continued anew.
    let changed = detail.found.last_activity.to_string();
    if let Some((at, sid)) = store.kv_read(&record_key(key))?.as_deref().and_then(|v| v.split_once(' ')) {
        if at == changed && store.session_exists(sid) {
            return Ok(Continued { session_id: sid.to_string(), run_id: None });
        }
    }
    match detail.found.stop {
        Stop::Running => return Err(ApiError(StatusCode::CONFLICT, format!("{} is still working on that session.", detail.found.tool))),
        Stop::Refused => return Err(ApiError(StatusCode::CONFLICT, "The provider declined that request, so Heron doesn't pass it to another one.".into())),
        Stop::Finished => return Err(ApiError(StatusCode::CONFLICT, "That session is already finished.".into())),
        Stop::Limited { .. } | Stop::Interrupted | Stop::Failed { .. } => {}
    }
    let session = Session::create_with_origin(store, &format!("↪ {}", detail.found.title), Origin::Proactive)?;
    let sid = session.id.clone();
    store.kv_set(&format!("tainted:{sid}"), "1")?;
    session.tainted.store(true, std::sync::atomic::Ordering::SeqCst);
    store.kv_set(&record_key(key), &format!("{changed} {sid}"))?;
    let run_id = cards::start_run(st, session, inherit::brief(&detail));
    Ok(Continued { session_id: sid, run_id })
}

/// The tools the directive names, and the unfinished sessions (`?all=true`: every recent one).
async fn list_sessions(State(st): S, Query(q): Query<HashMap<String, String>>) -> ApiResult {
    let cfg = st.app.cfg();
    let all = q.get("all").is_some_and(|v| v == "true");
    let (tools, sessions) = tokio::task::spawn_blocking(move || -> Result<_> { Ok((inherit::tools(&cfg.home)?, if all { inherit::list(&cfg)? } else { inherit::unfinished(&cfg)? })) }).await.map_err(anyhow::Error::from)??;
    let cfg = st.app.cfg();
    Ok(Json(json!({"enabled": cfg.inherit.enabled, "days": cfg.inherit.days, "tools": tools, "sessions": sessions})))
}

#[derive(Deserialize)]
struct SwitchBody {
    enabled: bool,
}

async fn switch(State(st): S, Json(b): Json<SwitchBody>) -> ApiResult {
    st.app.update_config(ConfigChange::edit(|c| c.inherit.enabled = b.enabled))?;
    Ok(Json(json!({"enabled": b.enabled})))
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct ContinueBody {
    key: String,
}

async fn continue_route(State(st): S, Json(b): Json<ContinueBody>) -> ApiResult {
    let c = continue_session(&st, &b.key).await?;
    Ok(Json(json!({"session_id": c.session_id, "run_id": c.run_id})))
}

pub(super) fn routes() -> Router<Arc<ServerState>> {
    Router::new().route("/inherit", get(list_sessions).post(switch)).route("/inherit/continue", post(continue_route))
}

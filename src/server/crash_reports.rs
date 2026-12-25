//! Crash report routes (docs/features/crash-reports.md). One is sent only when the owner asks for that one.

use super::*;
use crate::crash_reports::{self, What};

async fn list_reports(State(st): S) -> ApiResult {
    let home = &st.app.cfg().home;
    Ok(Json(json!({"enabled": crash_reports::enabled(home), "can_send": crash_reports::inbox().is_some(), "reports": crash_reports::list(home)?})))
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct SwitchBody {
    enabled: bool,
}

async fn switch(state: State<Arc<ServerState>>, Json(b): Json<SwitchBody>) -> ApiResult {
    let home = state.0.app.cfg().home.clone();
    // It may wait for another Heron that is saving its settings.
    tokio::task::spawn_blocking(move || crash_reports::set_enabled(&home, b.enabled)).await.map_err(|e| anyhow::anyhow!("the setting was not saved: {e}"))??;
    list_reports(state).await
}

async fn delete_report(State(st): S, Path(id): Path<String>) -> std::result::Result<StatusCode, ApiError> {
    if !crash_reports::delete(&st.app.cfg().home, &id)? {
        return Err(ApiError(StatusCode::NOT_FOUND, "That report is not there any more.".into()));
    }
    Ok(StatusCode::NO_CONTENT)
}

/// The text the owner was shown. Only that is sent.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct SendBody {
    text: String,
}

async fn send_report(State(st): S, Path(id): Path<String>, Json(b): Json<SendBody>) -> std::result::Result<StatusCode, ApiError> {
    let Some(report) = crash_reports::one(&st.app.cfg().home, &id)? else {
        return Err(ApiError(StatusCode::NOT_FOUND, "That report is not there any more.".into()));
    };
    if report.text != b.text {
        return Err(ApiError(StatusCode::CONFLICT, "This report changed since it was shown, so nothing was sent. Open the list again and read it first.".into()));
    }
    let Some(inbox) = crash_reports::inbox() else { return Err(super::bad("This Heron has no place to send reports to.")) };
    crash_reports::send(&inbox, &report).await.map_err(|e| ApiError(StatusCode::BAD_GATEWAY, e.to_string()))?;
    Ok(StatusCode::NO_CONTENT)
}

async fn delete_reports(State(st): S) -> std::result::Result<StatusCode, ApiError> {
    crash_reports::delete_all(&st.app.cfg().home)?;
    Ok(StatusCode::NO_CONTENT)
}

/// How the last core ended. A kind and a number, so no words can get into a report this way.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct ExitBody {
    kind: What,
    number: i32,
}

/// The Mac app says how the core before this one ended. Recorded only while reports are on.
async fn note_exit(State(st): S, Json(b): Json<ExitBody>) -> ApiResult {
    let recorded = crash_reports::record_exit(&st.app.cfg().home, b.kind, b.number).map_err(|e| super::bad(&e.to_string()))?;
    Ok(Json(json!({"recorded": recorded})))
}

pub(super) fn routes() -> Router<Arc<ServerState>> {
    Router::new()
        .route("/crash-reports", get(list_reports).post(switch).delete(delete_reports))
        .route("/crash-reports/exit", post(note_exit))
        .route("/crash-reports/{id}", axum::routing::delete(delete_report))
        .route("/crash-reports/{id}/send", post(send_report))
}

//! Read-only inspection of agent-run traces, OTLP JSON, and stored eval runs.
//! Calibration and eval scoring compute a report from the request body and do not change a conversation.

use super::*;
use axum::extract::Path;

pub(super) fn routes() -> Router<Arc<super::ServerState>> {
    Router::new()
        .route("/debug/runs", get(list_runs))
        .route("/debug/runs/{id}", get(get_run))
        .route("/debug/runs/{id}/spans", get(get_spans))
        .route("/debug/runs/{id}/steps", get(get_steps))
        .route("/debug/runs/{id}/steps/{step_id}", get(get_step))
        .route("/debug/runs/{id}/snapshot", get(get_snapshot))
        .route("/debug/runs/{id}/replay", get(replay_run))
        .route("/traces", get(list_runs))
        .route("/traces/{id}", get(get_run))
        .route("/traces/{id}/otlp", get(get_otlp))
        .route("/evals", get(list_evals))
        .route("/evals/{id}", get(get_eval))
        .route("/evals/{id}/diff", get(diff_eval))
        .route("/evals/calibrate", post(calibrate))
        .route("/evals/run", post(run_eval))
        .route("/evals/diff-summaries", post(diff_summaries))
}

async fn list_runs(State(st): S) -> ApiResult {
    Ok(Json(json!({"runs": crate::trace::list(&st.app.store)?})))
}

fn load_trace(st: &ServerState, id: &str) -> Result<crate::trace::RunTrace, ApiError> {
    crate::trace::get(&st.app.store, id)?.ok_or_else(|| ApiError(StatusCode::NOT_FOUND, "no trace for that run".into()))
}

async fn get_run(State(st): S, Path(id): Path<String>) -> ApiResult {
    let rec = load_trace(&st, &id)?;
    Ok(Json(serde_json::to_value(&rec).map_err(|e| ApiError(StatusCode::INTERNAL_SERVER_ERROR, e.to_string()))?))
}

async fn get_spans(State(st): S, Path(id): Path<String>) -> ApiResult {
    Ok(Json(load_trace(&st, &id)?.tree()))
}

async fn get_steps(State(st): S, Path(id): Path<String>) -> ApiResult {
    let rec = load_trace(&st, &id)?;
    Ok(Json(json!({"id": rec.id, "steps": rec.steps})))
}

async fn get_step(State(st): S, Path((id, step_id)): Path<(String, String)>) -> ApiResult {
    let rec = load_trace(&st, &id)?;
    let step = rec.steps.iter().find(|s| s.id == step_id).ok_or_else(|| ApiError(StatusCode::NOT_FOUND, "no such step".into()))?;
    Ok(Json(serde_json::to_value(step).map_err(|e| ApiError(StatusCode::INTERNAL_SERVER_ERROR, e.to_string()))?))
}

async fn get_snapshot(State(st): S, Path(id): Path<String>) -> ApiResult {
    Ok(Json(load_trace(&st, &id)?.snapshot()))
}

async fn replay_run(State(st): S, Path(id): Path<String>) -> ApiResult {
    Ok(Json(crate::trace::replay(&load_trace(&st, &id)?)))
}

async fn get_otlp(State(st): S, Path(id): Path<String>) -> ApiResult {
    let body = crate::trace::otlp_json(&st.app.store, &id)?.ok_or_else(|| ApiError(StatusCode::NOT_FOUND, "no trace for that run".into()))?;
    Ok(Json(body))
}

async fn list_evals(State(st): S) -> ApiResult {
    Ok(Json(json!({"evals": crate::eval_suite::list_runs(&st.app.store)?})))
}

async fn get_eval(State(st): S, Path(id): Path<String>) -> ApiResult {
    let run = crate::eval_suite::load_run(&st.app.store, &id)?.ok_or_else(|| ApiError(StatusCode::NOT_FOUND, "no such eval run".into()))?;
    Ok(Json(serde_json::to_value(&run).map_err(|e| ApiError(StatusCode::INTERNAL_SERVER_ERROR, e.to_string()))?))
}

#[derive(Deserialize)]
struct DiffQuery {
    baseline: String,
}

async fn diff_eval(State(st): S, Path(id): Path<String>, Query(q): Query<DiffQuery>) -> ApiResult {
    let candidate = crate::eval_suite::load_run(&st.app.store, &id)?.ok_or_else(|| ApiError(StatusCode::NOT_FOUND, "no such eval run".into()))?;
    let baseline = crate::eval_suite::load_run(&st.app.store, &q.baseline)?.ok_or_else(|| ApiError(StatusCode::NOT_FOUND, "no such baseline eval run".into()))?;
    Ok(Json(serde_json::to_value(crate::eval_suite::diff_runs(&baseline, &candidate)).map_err(|e| ApiError(StatusCode::INTERNAL_SERVER_ERROR, e.to_string()))?))
}

async fn calibrate(Json(body): Json<Value>) -> ApiResult {
    let items = crate::eval_suite::labelled_from_json(&body).map_err(|e| bad(&e.to_string()))?;
    Ok(Json(crate::eval_suite::calibrate(&items).json()))
}

async fn run_eval(State(st): S, Json(body): Json<Value>) -> ApiResult {
    let spec: crate::eval_suite::EvalSpec = serde_json::from_value(body).map_err(|e| bad(&format!("eval spec: {e}")))?;
    let run = crate::eval_suite::run_spec(&st.app.store, &spec)?;
    Ok(Json(serde_json::to_value(&run).map_err(|e| ApiError(StatusCode::INTERNAL_SERVER_ERROR, e.to_string()))?))
}

async fn diff_summaries(Json(body): Json<Value>) -> ApiResult {
    let baseline = body.get("baseline").ok_or_else(|| bad("baseline summary missing"))?;
    let candidate = body.get("candidate").ok_or_else(|| bad("candidate summary missing"))?;
    let diff = crate::eval_suite::diff_summaries(baseline, candidate).map_err(|e| bad(&e.to_string()))?;
    Ok(Json(serde_json::to_value(&diff).map_err(|e| ApiError(StatusCode::INTERNAL_SERVER_ERROR, e.to_string()))?))
}

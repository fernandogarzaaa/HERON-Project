//! Read-only inspection of agent-run traces, OTLP JSON, and stored eval runs.
//! Calibration and eval scoring compute a report from the request body and do not change a conversation.

use super::*;
use axum::{extract::Path, Extension};
use crate::trace::redact;

mod model_trial;
pub(super) use model_trial::TrialShare;

pub(super) fn routes() -> Router<Arc<ServerState>> {
    inspection_routes()
        .merge(model_trial::routes())
        .route("/traces", get(list_runs))
        .route("/traces/{id}", get(get_run))
        .route("/evals/run", post(run_eval))
        .route("/evals/diff-summaries", post(diff_summaries))
        .layer(Extension(Viewer::Mac))
}

/// The paired listener permits inspection and a bounded, stateless comparison of labels.
/// Scoring and storing a new eval remain local to the computer.
pub(super) fn phone_routes() -> Router<Arc<ServerState>> {
    inspection_routes()
        .route("/evals/model-trial/latest", get(model_trial::shared_report))
        .layer(Extension(Viewer::Phone))
}

#[derive(Clone, Copy)]
enum Viewer {
    Mac,
    Phone,
}

fn inspection_routes() -> Router<Arc<ServerState>> {
    Router::new()
        .route("/debug/runs", get(list_runs))
        .route("/debug/runs/{id}", get(get_run))
        .route("/debug/runs/{id}/spans", get(get_spans))
        .route("/debug/runs/{id}/steps", get(get_steps))
        .route("/debug/runs/{id}/steps/{step_id}", get(get_step))
        .route("/debug/runs/{id}/snapshot", get(get_snapshot))
        .route("/debug/runs/{id}/replay", get(replay_run))
        .route("/debug/runs/{id}/diff", get(diff_runs))
        .route("/traces/{id}/otlp", get(get_otlp))
        .route("/evals", get(list_evals))
        .route("/evals/{id}", get(get_eval))
        .route("/evals/{id}/diff", get(diff_eval))
        .route("/evals/{id}/replay", get(replay_eval))
        .route("/evals/calibrate", post(calibrate).layer(axum::extract::DefaultBodyLimit::max(1024 * 1024)))
}

async fn list_runs(State(st): S) -> ApiResult {
    Ok(Json(redact::value(&json!({"runs": crate::trace::list(&st.app.store)?}))))
}

impl Viewer {
    fn trace(self, st: &ServerState, id: &str) -> Result<crate::trace::RunTrace, ApiError> {
        let mut trace = crate::trace::get(&st.app.store, id)?.ok_or_else(|| ApiError(StatusCode::NOT_FOUND, "no trace for that run".into()))?;
        if let Self::Phone = self {
            phone_details(&mut trace);
        }
        Ok(trace)
    }
}

// Apply the same phone policy to old recordings, including the requested model in OTLP.
fn phone_details(trace: &mut crate::trace::RunTrace) {
    fn model(name: &str) -> String {
        if name.contains("://") && !name.starts_with("file:") {
            return "model".into();
        }
        crate::accounts::shown(name).to_owned()
    }
    fn maker(provider: &str) -> String {
        if let Some((protocol @ ("http" | "anthropic"), host)) = provider.split_once(':') {
            return super::phone_models::company(protocol, &format!("https://{host}")).unwrap_or_else(|| "Your own model".into());
        }
        match provider {
            "demo" | "replay" => provider.into(),
            _ => crate::accounts::maker(provider, ""),
        }
    }
    fn error(_: &str) -> String {
        "See the error details on your Mac.".into()
    }
    for attempt in &mut trace.model_attempts {
        attempt.provider = maker(&attempt.provider);
        attempt.requested = attempt.requested.as_deref().map(model);
        attempt.reported = attempt.reported.as_deref().map(model);
        attempt.billable = attempt.billable.as_deref().map(model);
    }
    for span in &mut trace.spans {
        span.model = span.model.as_deref().map(model);
        span.provider = span.provider.as_deref().map(maker);
        span.error = span.error.as_deref().map(error);
        span.preview = None;
    }
    for step in &mut trace.steps {
        step.model = step.model.as_deref().map(model);
        step.provider = step.provider.as_deref().map(maker);
        step.error = step.error.as_deref().map(error);
        step.input = step.input.as_ref().and_then(|input| {
            if !matches!(step.kind.as_str(), "llm_request" | "llm_response") {
                return None;
            }
            Some(json!({"model": model(input["model"].as_str()?), "provider": input["provider"].as_str().map(maker)}))
        });
        step.output = step.output.as_ref().and_then(|output| Some(json!({"ok": output["ok"].as_bool()?})));
    }
}

async fn get_run(State(st): S, Extension(viewer): Extension<Viewer>, Path(id): Path<String>) -> ApiResult {
    let rec = viewer.trace(&st, &id)?;
    let mut detail = serde_json::to_value(&rec)?;
    if matches!(viewer, Viewer::Mac) && rec.id == id {
        detail["approval_session_id"] = json!(crate::runs::approval_session(&st.app.store, &id, &rec.session_id));
    }
    Ok(Json(redact::value(&detail)))
}

async fn get_spans(State(st): S, Extension(viewer): Extension<Viewer>, Path(id): Path<String>) -> ApiResult {
    Ok(Json(redact::value(&viewer.trace(&st, &id)?.tree())))
}

async fn get_steps(State(st): S, Extension(viewer): Extension<Viewer>, Path(id): Path<String>) -> ApiResult {
    let rec = viewer.trace(&st, &id)?;
    Ok(Json(redact::value(&json!({"id": rec.id, "steps": rec.steps}))))
}

async fn get_step(State(st): S, Extension(viewer): Extension<Viewer>, Path((id, step_id)): Path<(String, String)>) -> ApiResult {
    let rec = viewer.trace(&st, &id)?;
    let step = rec.steps.iter().find(|s| s.id == step_id).ok_or_else(|| ApiError(StatusCode::NOT_FOUND, "no such step".into()))?;
    Ok(Json(redact::value(&serde_json::to_value(step)?)))
}

async fn get_snapshot(State(st): S, Extension(viewer): Extension<Viewer>, Path(id): Path<String>) -> ApiResult {
    Ok(Json(redact::value(&viewer.trace(&st, &id)?.snapshot())))
}

async fn replay_run(State(st): S, Extension(viewer): Extension<Viewer>, Path(id): Path<String>) -> ApiResult {
    Ok(Json(redact::value(&crate::trace::replay(&viewer.trace(&st, &id)?))))
}

async fn get_otlp(State(st): S, Extension(viewer): Extension<Viewer>, Path(id): Path<String>) -> ApiResult {
    Ok(Json(crate::trace::otel::to_otlp(&viewer.trace(&st, &id)?)))
}

async fn list_evals(State(st): S) -> ApiResult {
    Ok(Json(json!({"evals": crate::eval_suite::list_runs(&st.app.store)?})))
}

fn load_eval(st: &ServerState, id: &str) -> Result<crate::eval_suite::EvalRun, ApiError> {
    crate::eval_suite::load_run(&st.app.store, id)?.ok_or_else(|| ApiError(StatusCode::NOT_FOUND, "no such eval run".into()))
}

async fn get_eval(State(st): S, Path(id): Path<String>) -> ApiResult {
    Ok(Json(serde_json::to_value(load_eval(&st, &id)?)?))
}

async fn replay_eval(State(st): S, Path(id): Path<String>) -> ApiResult {
    let run = load_eval(&st, &id)?;
    Ok(Json(json!({"id": run.id, "replayed": true, "results": run.results})))
}

#[derive(Deserialize)]
struct DiffQuery {
    baseline: String,
}

impl DiffQuery {
    fn check(&self, id: &str) -> Result<(), ApiError> {
        if self.baseline.trim().is_empty() || self.baseline == id {
            return Err(bad("Choose a different run as the baseline."));
        }
        Ok(())
    }
}

async fn diff_runs(State(st): S, Extension(viewer): Extension<Viewer>, Path(id): Path<String>, Query(q): Query<DiffQuery>) -> ApiResult {
    q.check(&id)?;
    let baseline = viewer.trace(&st, &q.baseline)?;
    let candidate = viewer.trace(&st, &id)?;
    Ok(Json(serde_json::to_value(crate::trace::diff::compare(&baseline, &candidate))?))
}

async fn diff_eval(State(st): S, Path(id): Path<String>, Query(q): Query<DiffQuery>) -> ApiResult {
    q.check(&id)?;
    let baseline = load_eval(&st, &q.baseline)?;
    let candidate = load_eval(&st, &id)?;
    let diff = crate::eval_suite::diff_runs(&baseline, &candidate).map_err(|e| bad(&e.to_string()))?;
    Ok(Json(serde_json::to_value(diff)?))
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

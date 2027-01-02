//! Intelligence routes (contract: `docs/designs/intelligence-contract.md`): projects and their
//! context, conversation binding, memory explanations, plan–act–verify executions and triggers.
//!
//! A child of `server` so it shares the router's auth layer and error type; `server.rs` gains one
//! `mod` line and one `merge`.

use super::{bad, ApiError, ApiResult, ServerState, S};
use crate::intelligence::runner;
use crate::intelligence::{ContextKind, Criterion, ExecutionPhase, Provenance, StepPhase};
use axum::extract::{Path, Query, State};
use axum::http::StatusCode;
use axum::response::{IntoResponse, Response};
use axum::routing::{delete, get, post};
use axum::{Json, Router};
use serde_json::{json, Value};
use std::collections::BTreeMap;
use std::sync::Arc;

pub(super) fn routes() -> Router<Arc<ServerState>> {
    Router::new()
        .route("/projects", get(list_projects).post(create_project))
        .route("/projects/{id}", get(get_project).post(update_project))
        .route("/projects/{id}/context", get(list_context).post(add_context))
        .route("/projects/{id}/context/{entry}", delete(delete_context))
        .route("/sessions/{id}/project", get(get_session_project).post(bind_session_project))
        .route("/memories/{id}/explanation", get(explain_memory))
        .route("/tasks/{id}/plan", post(plan_task))
        .route("/executions", get(list_executions))
        .route("/executions/{id}", get(get_execution))
        .route("/executions/{id}/plan", post(replace_plan))
        .route("/executions/{id}/start", post(start_execution))
        .route("/executions/{id}/resume", post(resume_execution))
        .route("/executions/{id}/cancel", post(cancel_execution))
        .route("/executions/{id}/reconcile", post(reconcile_execution))
        .route("/executions/{id}/confirm-criterion", post(confirm_criterion))
        .route("/executions/{id}/save-recipe", post(save_recipe))
        .route("/triggers", get(list_triggers).post(create_trigger))
}

fn not_found(what: &str) -> ApiError {
    ApiError(StatusCode::NOT_FOUND, format!("That {what} does not exist."))
}

/// A refused lifecycle change is 409; a missing row 404; anything else invalid input.
fn classify(e: anyhow::Error) -> ApiError {
    if e.chain().any(|c| c.downcast_ref::<crate::store::Immutable>().is_some()) {
        return ApiError(StatusCode::CONFLICT, format!("{e:#}"));
    }
    if e.chain().any(|c| matches!(c.downcast_ref::<rusqlite::Error>(), Some(rusqlite::Error::QueryReturnedNoRows))) {
        return ApiError(StatusCode::NOT_FOUND, "That item does not exist.".into());
    }
    ApiError(StatusCode::BAD_REQUEST, format!("{e:#}"))
}

fn text<'a>(b: &'a Value, key: &str) -> &'a str {
    b.get(key).and_then(Value::as_str).unwrap_or("")
}

// ---------------------------------------------------------------- projects

async fn list_projects(State(st): S) -> ApiResult {
    Ok(Json(json!({ "projects": st.app.store.projects()? })))
}

async fn create_project(State(st): S, Json(b): Json<Value>) -> ApiResult {
    Ok(Json(json!(st.app.store.create_project(text(&b, "name"), text(&b, "summary")).map_err(classify)?)))
}

async fn get_project(State(st): S, Path(id): Path<i64>) -> ApiResult {
    Ok(Json(json!(st.app.store.project(id)?.ok_or_else(|| not_found("project"))?)))
}

async fn update_project(State(st): S, Path(id): Path<i64>, Json(b): Json<Value>) -> ApiResult {
    let current = st.app.store.project(id)?.ok_or_else(|| not_found("project"))?;
    let name = b.get("name").and_then(Value::as_str).unwrap_or(&current.name).to_string();
    let summary = b.get("summary").and_then(Value::as_str).unwrap_or(&current.summary).to_string();
    let archived = b.get("archived").and_then(Value::as_bool).unwrap_or(current.archived);
    Ok(Json(json!(st.app.store.update_project(id, &name, &summary, archived).map_err(classify)?)))
}

async fn list_context(State(st): S, Path(id): Path<i64>) -> ApiResult {
    st.app.store.project(id)?.ok_or_else(|| not_found("project"))?;
    Ok(Json(json!({ "entries": st.app.store.project_context(id)? })))
}

async fn add_context(State(st): S, Path(id): Path<i64>, Json(b): Json<Value>) -> ApiResult {
    st.app.store.project(id)?.ok_or_else(|| not_found("project"))?;
    let kind: ContextKind = serde_json::from_value(b.get("kind").cloned().unwrap_or(Value::Null)).map_err(|_| bad("kind is decision, constraint, reference or open_question"))?;
    let provenance: Provenance = match b.get("provenance") {
        None | Some(Value::Null) => Provenance::Owner,
        Some(p) => serde_json::from_value(p.clone()).map_err(|_| bad("provenance is owner, external or inference"))?,
    };
    let source_ref = b.get("source_ref").and_then(Value::as_str).map(String::from);
    Ok(Json(json!(st.app.store.add_project_context(id, kind, text(&b, "content"), source_ref, provenance).map_err(classify)?)))
}

async fn delete_context(State(st): S, Path((id, entry)): Path<(i64, i64)>) -> ApiResult {
    if !st.app.store.delete_project_context(id, entry)? {
        return Err(not_found("context entry"));
    }
    Ok(Json(json!({ "ok": true })))
}

fn session_exists(st: &ServerState, id: &str) -> Result<bool, ApiError> {
    Ok(st.app.store.with_conn(|c| Ok(c.query_row("SELECT EXISTS(SELECT 1 FROM sessions WHERE id=?)", [id], |r| r.get::<_, bool>(0))?))?)
}

async fn get_session_project(State(st): S, Path(id): Path<String>) -> ApiResult {
    if !session_exists(&st, &id)? {
        return Err(not_found("conversation"));
    }
    Ok(Json(json!({ "project_id": st.app.store.session_project(&id)? })))
}

pub(super) fn project_exists(st: &ServerState, id: i64) -> Result<(), ApiError> {
    st.app.store.project(id)?.ok_or_else(|| not_found("project"))?;
    Ok(())
}

pub(super) fn not_bound(e: anyhow::Error) -> ApiError {
    let msg = format!("{e:#}");
    let status = if msg.contains("new conversation") || msg.contains("archived") { StatusCode::CONFLICT } else { StatusCode::BAD_REQUEST };
    ApiError(status, msg)
}

async fn bind_session_project(State(st): S, Path(id): Path<String>, Json(b): Json<Value>) -> ApiResult {
    if !session_exists(&st, &id)? {
        return Err(not_found("conversation"));
    }
    let project = b.get("project_id").and_then(Value::as_i64);
    if let Some(p) = project {
        project_exists(&st, p)?;
    }
    // `move` is the owner's wish to file a conversation that has begun. Without it only an empty one
    // is bound, so an app that lost track can't move one by mistake.
    if b.get("move").and_then(Value::as_bool).unwrap_or(false) {
        if super::projects::working(&st, &id) {
            return Err(ApiError(StatusCode::CONFLICT, "Heron is still working in this conversation. Move it when the work is done.".into()));
        }
        st.app.store.move_session_to_project(&id, project).map_err(not_bound)?;
    } else {
        st.app.store.bind_session_project(&id, project).map_err(not_bound)?;
    }
    Ok(Json(json!({ "project_id": st.app.store.session_project(&id)? })))
}

async fn explain_memory(State(st): S, Path(id): Path<i64>) -> ApiResult {
    Ok(Json(runner::explain_memory(&st.app.store, id)?.ok_or_else(|| ApiError(StatusCode::NOT_FOUND, "That memory is no longer saved.".into()))?))
}

// ---------------------------------------------------------------- plans and executions

fn criteria_of(b: &Value) -> Result<Vec<Criterion>, ApiError> {
    serde_json::from_value(b.get("criteria").cloned().unwrap_or(json!([]))).map_err(|e| bad(&format!("criteria are not valid: {e}")))
}

fn workflow_of(st: &ServerState, b: &Value) -> Result<crate::workflow::Workflow, ApiError> {
    let raw = b.get("workflow").cloned().ok_or_else(|| bad("a plan needs a workflow"))?;
    let workflow = crate::workflow::Workflow::parse(&raw)?;
    workflow.validate(&st.app.tools.names())?;
    runner::validate_plan(&workflow)?;
    Ok(workflow)
}

fn task_exists(st: &ServerState, id: i64) -> Result<bool, ApiError> {
    Ok(st.app.store.with_conn(|c| Ok(c.query_row("SELECT EXISTS(SELECT 1 FROM tasks WHERE id=?)", [id], |r| r.get::<_, bool>(0))?))?)
}

/// How long a plan request waits for the model before answering "still proposing". Under the
/// desktop client's 60 s request timeout.
fn plan_wait() -> std::time::Duration {
    let ms = std::env::var("HERON_PLAN_WAIT_MS").ok().and_then(|v| v.parse().ok()).unwrap_or(45_000);
    std::time::Duration::from_millis(ms)
}

/// Propose and store the draft on its own task, so a client that stops waiting never loses it.
/// A fast proposal answers with the draft; a slow one answers 202 and the draft appears in the
/// task's executions when the model is done.
async fn propose_draft(st: &Arc<ServerState>, task: i64, project: Option<i64>, instruction: &str) -> Result<Response, ApiError> {
    let app = st.app.clone();
    let instruction = instruction.to_string();
    let job = tokio::spawn(async move {
        let (workflow, criteria) = runner::propose(&app, &instruction, project).await.map_err(|e| {
            let raw = format!("{e:#}");
            let mut refused = ApiError::from(e);
            refused.1 = crate::llm::explain::for_user(&raw);
            refused
        })?;
        runner::validate_criteria(&workflow, &criteria)?;
        app.store.create_execution(task, project, workflow, json!({}), criteria).map_err(classify)
    });
    match tokio::time::timeout(plan_wait(), job).await {
        Ok(joined) => {
            let draft = joined.map_err(|e| ApiError(StatusCode::INTERNAL_SERVER_ERROR, format!("the proposal stopped: {e}")))??;
            Ok(Json(json!(draft)).into_response())
        }
        Err(_) => Ok((StatusCode::ACCEPTED, Json(json!({"status": "proposing", "task_id": task, "message": "The plan is still being written. It will appear in this task's plans when it is ready."}))).into_response()),
    }
}

/// Create a draft execution for a task: from a given plan, from a recipe with the owner's values,
/// or from a model proposal (`instruction`). Nothing runs until the owner starts it.
async fn plan_task(State(st): S, Path(task): Path<i64>, Json(b): Json<Value>) -> Result<Response, ApiError> {
    if !task_exists(&st, task)? {
        return Err(not_found("task"));
    }
    let project = b.get("project_id").and_then(Value::as_i64);
    if let Some(p) = project {
        st.app.store.project(p)?.ok_or_else(|| not_found("project"))?;
    }
    let (workflow, inputs, criteria) = if let Some(instruction) = b.get("instruction").and_then(Value::as_str) {
        return propose_draft(&st, task, project, instruction).await;
    } else if let Some(recipe) = b.get("recipe") {
        let recipe: crate::recipes::Recipe = match recipe {
            Value::String(t) => crate::recipes::Recipe::parse(t)?,
            other => crate::recipes::Recipe::parse(&other.to_string())?,
        };
        let values: BTreeMap<String, String> = b.get("values").and_then(Value::as_object).map(|m| m.iter().map(|(k, v)| (k.clone(), v.as_str().map(String::from).unwrap_or_else(|| v.to_string()))).collect()).unwrap_or_default();
        if let Some(name) = recipe.missing(&values).first() {
            return Err(bad(&format!("no value for [[{name}]]")));
        }
        let inputs = recipe.typed_values(&values)?;
        let filled = recipe.fill(&values, &st.app.tools.names())?;
        runner::validate_plan(&filled.workflow)?;
        (filled.workflow, inputs, recipe.criteria.clone())
    } else {
        (workflow_of(&st, &b)?, b.get("inputs").cloned().unwrap_or(json!({})), criteria_of(&b)?)
    };
    if !inputs.is_object() {
        return Err(bad("inputs are an object"));
    }
    runner::validate_criteria(&workflow, &criteria)?;
    Ok(Json(json!(st.app.store.create_execution(task, project, workflow, inputs, criteria).map_err(classify)?)).into_response())
}

async fn list_executions(State(st): S, Query(q): Query<BTreeMap<String, String>>) -> ApiResult {
    runner::recover(&st.app);
    let number = |k: &str| q.get(k).and_then(|v| v.parse::<i64>().ok());
    Ok(Json(json!({ "executions": st.app.store.executions(number("project_id"), number("task_id"))? })))
}

fn detail(st: &ServerState, id: &str) -> ApiResult {
    Ok(Json(json!(runner::detail(&st.app, id)?.ok_or_else(|| not_found("execution"))?)))
}

async fn get_execution(State(st): S, Path(id): Path<String>) -> ApiResult {
    detail(&st, &id)
}

async fn replace_plan(State(st): S, Path(id): Path<String>, Json(b): Json<Value>) -> ApiResult {
    let workflow = workflow_of(&st, &b)?;
    let criteria = criteria_of(&b)?;
    runner::validate_criteria(&workflow, &criteria)?;
    let inputs = b.get("inputs").cloned().unwrap_or(json!({}));
    st.app.store.replace_draft_plan(&id, workflow, inputs, criteria).map_err(classify)?.ok_or_else(|| not_found("execution"))?;
    detail(&st, &id)
}

/// Run a claimed execution in the background; the client polls `GET /executions/{id}`.
fn spawn(st: &ServerState, id: String) {
    let app = st.app.clone();
    tokio::spawn(async move {
        let _ = runner::drive(&app, &id, true).await;
    });
}

async fn start_execution(State(st): S, Path(id): Path<String>) -> ApiResult {
    let execution = st.app.store.execution(&id)?.ok_or_else(|| not_found("execution"))?;
    if !matches!(execution.phase, ExecutionPhase::Draft | ExecutionPhase::Ready) {
        return Err(ApiError(StatusCode::CONFLICT, "Only a plan that has not started can be started. Use Resume.".into()));
    }
    runner::claim(&st.app, &id).map_err(classify)?;
    spawn(&st, id.clone());
    detail(&st, &id)
}

async fn resume_execution(State(st): S, Path(id): Path<String>) -> ApiResult {
    let execution = runner::detail(&st.app, &id)?.ok_or_else(|| not_found("execution"))?.execution;
    if !matches!(execution.phase, ExecutionPhase::Interrupted | ExecutionPhase::Failed | ExecutionPhase::WaitingApproval) {
        return Err(ApiError(StatusCode::CONFLICT, "Only a stopped execution can be resumed.".into()));
    }
    runner::settle_waiting(&st.app, &id).map_err(classify)?;
    let steps = runner::detail(&st.app, &id)?.ok_or_else(|| not_found("execution"))?.steps;
    if let Some(step) = steps.iter().find(|s| matches!(s.phase, StepPhase::Uncertain | StepPhase::Failed)) {
        let what = if step.phase == StepPhase::Failed { "failed. Retry that step to go on." } else { "was cut off, so it may or may not have happened. Check it, then retry that step." };
        return Err(ApiError(StatusCode::CONFLICT, format!("The step \"{}\" {what}", step.step_id)));
    }
    runner::claim(&st.app, &id).map_err(classify)?;
    spawn(&st, id.clone());
    detail(&st, &id)
}

async fn cancel_execution(State(st): S, Path(id): Path<String>) -> ApiResult {
    st.app.store.execution(&id)?.ok_or_else(|| not_found("execution"))?;
    st.app.store.cancel_execution(&id).map_err(classify)?;
    detail(&st, &id)
}

async fn reconcile_execution(State(st): S, Path(id): Path<String>, Json(b): Json<Value>) -> ApiResult {
    runner::detail(&st.app, &id)?.ok_or_else(|| not_found("execution"))?;
    if text(&b, "action") != "retry" {
        return Err(ApiError(StatusCode::CONFLICT, "Only retry is supported; an uncertain action is never marked successful.".into()));
    }
    let acknowledged = b.get("acknowledge_duplicate_risk").and_then(Value::as_bool) == Some(true);
    if !acknowledged {
        return Err(bad("Retrying may repeat the action: acknowledge_duplicate_risk must be true."));
    }
    runner::retry_pending(&st.app, &id, text(&b, "address"), acknowledged).map_err(classify)?;
    detail(&st, &id)
}

async fn confirm_criterion(State(st): S, Path(id): Path<String>, Json(b): Json<Value>) -> ApiResult {
    st.app.store.execution(&id)?.ok_or_else(|| not_found("execution"))?;
    st.app.store.confirm_criterion(&id, text(&b, "criterion_id")).map_err(classify)?;
    detail(&st, &id)
}

/// Export a finished execution's plan as a recipe document. Nothing is saved or granted: the
/// document goes through the existing preview, dry run and import like any recipe.
async fn save_recipe(State(st): S, Path(id): Path<String>, Json(b): Json<Value>) -> ApiResult {
    let execution = st.app.store.execution(&id)?.ok_or_else(|| not_found("execution"))?;
    if !matches!(execution.phase, ExecutionPhase::Verified | ExecutionPhase::Completed) {
        return Err(ApiError(StatusCode::CONFLICT, "Only a finished plan can be saved as a recipe.".into()));
    }
    let (steps, placeholders) = crate::recipes::blanks_for_inputs(serde_json::to_value(&execution.workflow.steps)?, &execution.inputs)?;
    let doc = json!({
        "recipe": crate::recipes::FORMAT, "name": text(&b, "name"), "description": text(&b, "description"),
        "when": text(&b, "when"), "placeholders": placeholders, "steps": steps, "criteria": execution.criteria,
    });
    let recipe = crate::recipes::Recipe::parse(&doc.to_string())?;
    Ok(Json(json!({ "recipe": recipe })))
}

// ---------------------------------------------------------------- triggers

async fn list_triggers(State(st): S) -> ApiResult {
    Ok(Json(json!({ "triggers": st.app.store.all_triggers()? })))
}

/// A trigger is created off, with no grants: the owner enables it in Schedules.
async fn create_trigger(State(st): S, Json(b): Json<Value>) -> ApiResult {
    let name = text(&b, "name").trim().to_string();
    if name.is_empty() || name.chars().count() > 120 {
        return Err(bad("A trigger needs a name of at most 120 characters."));
    }
    let kind = text(&b, "kind");
    if !matches!(kind, "file" | "email" | "calendar" | "message") {
        return Err(bad("kind is file, email, calendar or message"));
    }
    let pattern = text(&b, "pattern").trim();
    let pattern = if kind == "file" {
        if b.get("pattern").and_then(Value::as_str).is_none() {
            return Err(bad("Provide a file pattern or choose any file."));
        }
        let glob = if pattern.is_empty() { "**" } else { pattern };
        globset::Glob::new(glob).map_err(|_| bad("Enter a valid file pattern, such as Notes/*.md, or leave it empty."))?;
        glob
    } else {
        pattern
    };
    let prompt = text(&b, "prompt");
    let workflow = match b.get("workflow") {
        None | Some(Value::Null) => {
            if prompt.trim().is_empty() {
                return Err(bad("A trigger needs a prompt or a workflow."));
            }
            crate::workflow::Workflow { steps: vec![crate::workflow::Step { id: "work".into(), kind: crate::workflow::StepKind::Agent { prompt: format!("{prompt}\n\nWhat happened:\n{{{{ trigger.event }}}}") }, retry: 0 }] }
        }
        Some(_) => workflow_of(&st, &b)?,
    };
    let criteria = criteria_of(&b)?;
    runner::validate_criteria(&workflow, &criteria)?;
    let task = st.app.store.add_task(&format!("Trigger: {name}"), "Work started by an event trigger.", 1, None)?;
    let stored = json!({ "steps": workflow.steps, "criteria": criteria, "execution_task": task }).to_string();
    let id = st.app.store.add_trigger_off(&name, &format!("@{kind}:{pattern}"), prompt, &stored, "")?;
    Ok(Json(json!(st.app.store.get_schedule(id).ok_or_else(|| not_found("trigger"))?)))
}

#[cfg(test)]
mod tests {
    use crate::llm::ScriptedLlm;
    use serde_json::{json, Value};
    use std::sync::Arc;

    #[tokio::test]
    async fn new_file_triggers_are_paused_and_invalid_patterns_create_nothing() {
        let dir = tempfile::tempdir().unwrap();
        let cfg = crate::config::Config { home: dir.path().join("home"), ..Default::default() };
        cfg.ensure_home().unwrap();
        let app = Arc::new(crate::app::App::assemble(cfg, dir.path().join("ws"), crate::store::Store::in_memory().unwrap(), Arc::new(ScriptedLlm::new(vec![]))).await.unwrap());
        let state = super::ServerState::new(app.clone(), "test-token".into(), true, crate::oauth::ProviderHttp::Live);
        let request = |pattern: &str| axum::Json(json!({"name": "Notes", "kind": "file", "pattern": pattern, "prompt": "Review notes"}));
        let tasks = app.store.list_tasks(None).unwrap().len();
        let before = app.store.list_schedules().unwrap().len();
        assert!(super::create_trigger(axum::extract::State(state.clone()), request("Notes/[")).await.is_err());
        assert_eq!(app.store.list_schedules().unwrap().len(), before);
        assert_eq!(app.store.list_tasks(None).unwrap().len(), tasks);
        let Ok(axum::Json(reply)) = super::create_trigger(axum::extract::State(state), request("  ")).await else { panic!("optional pattern rejected") };
        assert_eq!(reply["cron"], "@file:**");
        assert_eq!(reply["enabled"], false);
    }

    async fn state(dir: &std::path::Path) -> Arc<super::ServerState> {
        let cfg = crate::config::Config { home: dir.join("home"), ..Default::default() };
        cfg.ensure_home().unwrap();
        std::fs::create_dir_all(dir.join("ws")).unwrap();
        let app = Arc::new(crate::app::App::assemble(cfg, dir.join("ws"), crate::store::Store::in_memory().unwrap(), Arc::new(ScriptedLlm::new(vec![]))).await.unwrap());
        crate::risk_notice::accept_current(&app.store).unwrap();
        super::ServerState::new(app, "test-token".into(), true, crate::oauth::ProviderHttp::Live)
    }

    /// A plan asks the owner before it does a failed step again, so it can't promise to do so alone.
    #[tokio::test]
    async fn a_plan_that_would_retry_alone_is_refused() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path()).await;
        let steps = |retry: u32| json!([{"id": "c", "do": "if", "condition": "true", "then": [{"id": "read", "do": "tool", "tool": "read_file", "args": {"path": "a.txt"}, "retry": retry}]}]);
        let body = |retry: u32| json!({"name": "Mail", "kind": "email", "pattern": "", "workflow": steps(retry)});
        let refused = super::create_trigger(axum::extract::State(st.clone()), axum::Json(body(2))).await.expect_err("refused");
        assert!(refused.1.contains("retry"), "{}", refused.1);
        assert!(st.app.store.all_triggers().unwrap().is_empty());
        assert!(super::create_trigger(axum::extract::State(st.clone()), axum::Json(body(0))).await.is_ok());
        let task = st.app.store.add_task("Read", "", 2, None).unwrap();
        assert!(super::plan_task(axum::extract::State(st.clone()), axum::extract::Path(task), axum::Json(json!({"workflow": steps(1)}))).await.is_err());
        assert!(super::plan_task(axum::extract::State(st), axum::extract::Path(task), axum::Json(json!({"workflow": steps(0)}))).await.is_ok());
    }

    #[tokio::test]
    async fn a_plans_inputs_become_blanks_of_its_recipe() {
        let dir = tempfile::tempdir().unwrap();
        let st = state(dir.path()).await;
        std::fs::write(dir.path().join("ws/a.txt"), "DONE").unwrap();
        let task = st.app.store.add_task("Read", "", 2, None).unwrap();
        let finished = |steps: Value, inputs: Value| {
            let st = st.clone();
            async move {
                let plan = st.app.store.create_execution(task, None, crate::workflow::Workflow::parse(&steps).unwrap(), inputs, vec![]).unwrap();
                crate::intelligence::runner::claim(&st.app, &plan.id).unwrap();
                crate::intelligence::runner::drive(&st.app, &plan.id, true).await.unwrap();
                let body = json!({"name": "Read it", "description": "", "when": "daily 09:00"});
                super::save_recipe(axum::extract::State(st), axum::extract::Path(plan.id), axum::Json(body)).await
            }
        };
        let read = |path: &str| json!({"id": "read", "do": "tool", "tool": "read_file", "args": {"path": path}});
        let Ok(axum::Json(said)) = finished(json!([read("{{ inputs.file }}"), {"id": "n", "do": "set", "value": "{{inputs.file}} has {{ inputs.count }} of {{ steps.read.out }}"}]), json!({"file": "a.txt", "count": 3, "unused": "private"})).await else { panic!("not saved") };
        let recipe = &said["recipe"];
        assert_eq!(recipe["steps"][0]["args"]["path"], "[[file]]");
        assert_eq!(recipe["steps"][1]["value"], "[[file]] has [[count]] of {{ steps.read.out }}");
        let blanks: Vec<(String, String)> = recipe["placeholders"].as_array().unwrap().iter().map(|p| (p["name"].as_str().unwrap().into(), p["type"].as_str().unwrap().into())).collect();
        assert_eq!(blanks, [("count".into(), "number".into()), ("file".into(), "string".into())]);
        assert!(!said.to_string().contains("a.txt") && !said.to_string().contains("private"), "the values stay here: {said}");
        let again = crate::recipes::Recipe::parse(&recipe.to_string()).unwrap();
        let tools = st.app.tools.names();
        let filled = again.fill(&[("file".to_string(), "b.txt".to_string()), ("count".into(), "4".into())].into(), &tools).unwrap();
        assert!(serde_json::to_string(&filled.workflow.steps).unwrap().contains("b.txt has 4 of"));

        // What a blank can't stand for is said, and not left to fail in the recipe.
        for text in ["{{ inputs.file | upper }}", "{{ inputs.list }}", "{{ inputs.list.0 }}"] {
            let refused = finished(json!([{"id": "n", "do": "set", "value": text}]), json!({"file": "a.txt", "list": ["x"]})).await.err().unwrap_or_else(|| panic!("{text} was saved"));
            assert!(refused.1.contains("inputs"), "{}", refused.1);
        }
    }

    #[tokio::test]
    async fn a_trigger_prompt_names_the_event_placeholder_for_the_renderer_to_wrap() {
        let dir = tempfile::tempdir().unwrap();
        let cfg = crate::config::Config { home: dir.path().join("home"), ..Default::default() };
        cfg.ensure_home().unwrap();
        std::fs::create_dir_all(dir.path().join("ws")).unwrap();
        let store = crate::store::Store::open(&dir.path().join("home/heron.db")).unwrap();
        let app = Arc::new(crate::app::App::assemble(cfg, dir.path().join("ws"), store, Arc::new(ScriptedLlm::new(vec![]))).await.unwrap());
        let state = super::ServerState::new(app, "test-token".into(), true, crate::oauth::ProviderHttp::Live);
        let body = json!({"name": "Mail", "kind": "email", "pattern": "", "prompt": "Summarise it"});
        let Ok(axum::Json(reply)) = super::create_trigger(axum::extract::State(state), axum::Json(body)).await else { panic!("the trigger was refused") };
        let workflow: Value = serde_json::from_str(reply["workflow"].as_str().unwrap()).unwrap();
        let prompt = workflow["steps"][0]["do"]["prompt"].as_str().or_else(|| workflow["steps"][0]["prompt"].as_str()).unwrap();
        assert!(prompt.contains("{{ trigger.event }}"), "the event is wrapped when the prompt is rendered, not here");
        assert!(prompt.starts_with("Summarise it"), "the owner's own words stay outside the wrapper");
    }
}

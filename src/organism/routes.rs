//! HTTP surface for the organism runtime. `server` mounts these under `/api`.

use super::{HandoffTrigger, NewRun, Organism, OrganismError, PlanStep, ProvenanceText};
use crate::intelligence::Criterion;
use serde_json::{json, Value};

pub fn list_runs(org: &Organism) -> Result<Value, OrganismError> {
    Ok(json!({ "runs": org.list()? }))
}

pub fn get_run(org: &Organism, id: &str) -> Result<Value, OrganismError> {
    Ok(json!(org.get(id)?))
}

pub fn create_run(org: &Organism, body: &Value) -> Result<Value, OrganismError> {
    let goal = body
        .get("goal")
        .and_then(Value::as_str)
        .unwrap_or("")
        .to_string();
    let acceptance: Vec<Criterion> = match body.get("acceptance") {
        None | Some(Value::Null) => Vec::new(),
        Some(value) => serde_json::from_value(value.clone())
            .map_err(|error| OrganismError::Invalid(format!("acceptance: {error}")))?,
    };
    let steps: Vec<PlanStep> = match body.get("steps") {
        None | Some(Value::Null) => Vec::new(),
        Some(value) => serde_json::from_value(value.clone())
            .map_err(|error| OrganismError::Invalid(format!("steps: {error}")))?,
    };
    if steps.is_empty() {
        return Err(OrganismError::Invalid("Add a step before starting a run.".into()));
    }
    let assumptions = provenance_list(body.get("assumptions"))?;
    let spec = NewRun {
        goal,
        acceptance,
        steps,
        tainted: body
            .get("tainted")
            .and_then(Value::as_bool)
            .unwrap_or(false),
        taint_sources: string_list(body.get("taint_sources")),
        session_id: body
            .get("session_id")
            .and_then(Value::as_str)
            .map(str::to_string),
        assumptions,
        policy_requests: string_list(body.get("policy_requests")),
        estimated_tokens: body
            .get("estimated_tokens")
            .and_then(Value::as_u64)
            .unwrap_or(0),
    };
    Ok(json!(org.create(spec)?))
}

pub async fn tick(org: &Organism, id: &str) -> Result<Value, OrganismError> {
    Ok(json!(org.tick(id).await?))
}

pub fn pause(org: &Organism, id: &str) -> Result<Value, OrganismError> {
    Ok(json!(org.pause(id)?))
}

pub fn resume(org: &Organism, id: &str) -> Result<Value, OrganismError> {
    Ok(json!(org.resume(id)?))
}

pub fn cancel(org: &Organism, id: &str) -> Result<Value, OrganismError> {
    Ok(json!(org.cancel(id)?))
}

pub fn iterations(org: &Organism, id: &str) -> Result<Value, OrganismError> {
    Ok(json!({ "iterations": org.iterations(id)? }))
}

pub async fn handoff(org: &Organism, id: &str, body: &Value) -> Result<Value, OrganismError> {
    let mut trigger = HandoffTrigger::manual(
        body.get("reason")
            .and_then(Value::as_str)
            .unwrap_or("manual"),
    );
    trigger.tainted_hint = body.get("tainted").and_then(Value::as_bool);
    trigger.policy_requests = string_list(body.get("policy_requests"));
    trigger.outside_notes = string_list(body.get("outside_notes"));
    Ok(json!(org.handoff(id, trigger).await?))
}

pub fn handoffs(org: &Organism, id: &str) -> Result<Value, OrganismError> {
    Ok(json!({ "handoffs": org.handoffs(id)? }))
}

pub fn pressure(org: &Organism, id: &str) -> Result<Value, OrganismError> {
    Ok(json!(org.pressure(id)?))
}

pub async fn note_usage(org: &Organism, id: &str, body: &Value) -> Result<Value, OrganismError> {
    let tokens = body
        .get("estimated_tokens")
        .and_then(Value::as_u64)
        .ok_or_else(|| OrganismError::Invalid("estimated_tokens is required".into()))?;
    Ok(json!(org.note_usage(id, tokens).await?))
}

fn string_list(value: Option<&Value>) -> Vec<String> {
    value
        .and_then(Value::as_array)
        .map(|items| {
            items
                .iter()
                .filter_map(|item| item.as_str().map(str::to_string))
                .collect()
        })
        .unwrap_or_default()
}

fn provenance_list(value: Option<&Value>) -> Result<Vec<ProvenanceText>, OrganismError> {
    let Some(value) = value else {
        return Ok(Vec::new());
    };
    if value.is_null() {
        return Ok(Vec::new());
    }
    serde_json::from_value(value.clone())
        .map_err(|error| OrganismError::Invalid(format!("assumptions: {error}")))
}

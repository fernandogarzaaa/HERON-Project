//! Local-first storage of run traces. Kept in the kv table, newest first, last 200.

use super::RunTrace;
use crate::store::Store;
use anyhow::{anyhow, Result};
use serde::{de::IgnoredAny, Deserialize, Deserializer, Serialize};
use serde_json::Value;

const KEEP: usize = 200;
const INDEX: &str = "traces:order";

fn rec_key(id: &str) -> String {
    format!("trace:{id}")
}

pub fn load(store: &Store, id: &str) -> Result<Option<RunTrace>> {
    match store.kv_read(&rec_key(id))? {
        None => Ok(None),
        Some(text) => Ok(Some(serde_json::from_str(&text)?)),
    }
}

pub fn save(store: &Store, rec: &RunTrace) -> Result<()> {
    store.kv_set(&rec_key(&rec.id), &serde_json::to_string(rec)?)
}

#[derive(Deserialize, Serialize)]
struct RunSummary {
    id: String,
    session_id: String,
    title: String,
    status: String,
    verification: Option<String>,
    started_ms: i64,
    ended_ms: Option<i64>,
    input_tokens: u64,
    output_tokens: u64,
    span_count: usize,
    step_count: usize,
    otel_trace_id: String,
    #[serde(rename = "spans", deserialize_with = "skip_array", skip_serializing)]
    _spans: IgnoredAny,
    #[serde(rename = "steps", deserialize_with = "skip_array", skip_serializing)]
    _steps: IgnoredAny,
}

fn skip_array<'de, D: Deserializer<'de>>(de: D) -> Result<IgnoredAny, D::Error> {
    de.deserialize_seq(IgnoredAny)
}

pub fn list(store: &Store) -> Result<Vec<Value>> {
    let Some(index) = store.kv_read(INDEX)? else { return Ok(Vec::new()) };
    // The inspector displays these errors. A JSON type error can quote the stored value.
    let ids: Vec<String> = serde_json::from_str(&index).map_err(|_| anyhow!("Could not read the run list."))?;
    let mut rows = Vec::with_capacity(ids.len());
    for id in ids {
        let Some(text) = store.kv_read(&rec_key(&id))? else { continue };
        let summary: RunSummary = serde_json::from_str(&text).map_err(|_| anyhow!("Could not read a recorded run."))?;
        rows.push(serde_json::to_value(summary)?);
    }
    Ok(rows)
}

pub fn begin(store: &Store, rec: &RunTrace) -> Result<()> {
    if let Some(previous) = load(store, &rec.id)? {
        if previous.ended_ms.is_none() {
            return Ok(());
        }
        update(store, &rec.id, |trace| {
            if trace.ended_ms.take().is_none() {
                return;
            }
            trace.status = "running".into();
            trace.verification = None;
            if let Some(root) = trace.spans.iter_mut().find(|span| span.parent_id.is_none()) {
                root.status = "running".into();
                root.ended_ms = None;
                root.latency_ms = None;
            }
            let mut resume = rec.steps[0].clone();
            resume.seq = trace.steps.len() as u64;
            resume.kind = "run_resumed".into();
            resume.id = format!("{}:resume:{}", rec.id, resume.seq);
            trace.steps.push(resume);
            trace.step_count = trace.steps.len();
        })?;
    } else {
        save(store, rec)?;
    }
    let mut dropped = Vec::new();
    store.kv_update(INDEX, |old| {
        let mut ids: Vec<String> = old.and_then(|text| serde_json::from_str(&text).ok()).unwrap_or_default();
        ids.retain(|id| id != &rec.id);
        ids.insert(0, rec.id.clone());
        if ids.len() > KEEP {
            dropped = ids.split_off(KEEP);
        }
        serde_json::to_string(&ids).unwrap_or_else(|_| "[]".into())
    })?;
    for id in dropped {
        let _ = store.kv_delete(&rec_key(&id));
    }
    Ok(())
}

pub fn update(store: &Store, id: &str, change: impl FnOnce(&mut RunTrace)) -> Result<()> {
    store.kv_update(&rec_key(id), |old| {
        let mut rec: RunTrace = old.and_then(|text| serde_json::from_str(&text).ok()).unwrap_or_else(|| RunTrace::fresh(id));
        change(&mut rec);
        serde_json::to_string(&rec).unwrap_or_else(|_| "{}".into())
    })?;
    Ok(())
}


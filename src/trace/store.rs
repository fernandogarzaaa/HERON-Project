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
        Some(raw) => {
            let text = store.try_open_text(&raw)?;
            Ok(Some(serde_json::from_str(&text)?))
        }
    }
}

fn resume(trace: &mut RunTrace, rec: &RunTrace) {
    if trace.ended_ms.take().is_none() {
        return;
    }
    trace.status = "running".into();
    trace.proc = rec.proc.clone();
    trace.verification = None;
    if let Some(root) = trace.spans.iter_mut().find(|span| span.parent_id.is_none()) {
        root.status = "running".into();
        root.ended_ms = None;
        root.latency_ms = None;
    }
    let mut step = rec.steps[0].clone();
    step.seq = trace.steps.len() as u64;
    step.kind = "run_resumed".into();
    step.id = format!("{}:resume:{}", rec.id, step.seq);
    trace.steps.push(step);
    trace.step_count = trace.steps.len();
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
        let Some(raw) = store.kv_read(&rec_key(&id))? else { continue };
        let text = store.try_open_text(&raw)?;
        let summary: RunSummary = serde_json::from_str(&text).map_err(|_| anyhow!("Could not read a recorded run."))?;
        rows.push(serde_json::to_value(summary)?);
    }
    Ok(rows)
}

/// The runs recorded as going on that no living process carries out.
pub fn abandoned(store: &Store, alive: impl Fn(&str) -> bool) -> Result<Vec<String>> {
    #[derive(Deserialize)]
    struct Open {
        ended_ms: Option<i64>,
        proc: Option<String>,
    }
    let ids: Vec<String> = store.kv_read(INDEX)?.map(|raw| serde_json::from_str(&raw)).transpose()?.unwrap_or_default();
    let mut found = vec![];
    for id in ids {
        let Some(raw) = store.kv_read(&rec_key(&id))? else { continue };
        let text = store.try_open_text(&raw)?;
        let Ok(run) = serde_json::from_str::<Open>(&text) else { continue };
        if run.ended_ms.is_none() && !run.proc.is_some_and(|p| alive(&p)) {
            found.push(id);
        }
    }
    Ok(found)
}

pub fn begin(store: &Store, rec: &RunTrace) -> Result<bool> {
    use rusqlite::OptionalExtension;
    let mut active = store.active_traces.lock().unwrap_or_else(|e| e.into_inner());
    if active.contains(&rec.id) {
        return Ok(false);
    }
    let key = rec_key(&rec.id);
    let mut evicted = Vec::new();
    let fresh = store.with_conn(|db| {
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        let read = |key: &str| tx.query_row("SELECT v FROM kv WHERE k=?", [key], |r| r.get::<_, String>(0)).optional();
        let previous = read(&key)?;
        let fresh = previous.is_none();
        let encoded = if let Some(raw) = previous {
            let text = store.try_open_text(&raw)?;
            let mut trace = serde_json::from_str(&text)?;
            resume(&mut trace, rec);
            serde_json::to_string(&trace)?
        } else {
            serde_json::to_string(rec)?
        };
        let sealed = store.seal_private_in(&tx, &encoded)?;
        let mut ids: Vec<String> = read(INDEX)?.map(|raw| serde_json::from_str(&raw)).transpose()?.unwrap_or_default();
        ids.retain(|id| id != &rec.id);
        while ids.len() >= KEEP {
            let slot = ids.iter().rposition(|id| !active.contains(id)).unwrap_or(ids.len() - 1);
            let victim = ids.remove(slot);
            tx.execute("DELETE FROM kv WHERE k=?", [rec_key(&victim)])?;
            evicted.push(victim);
        }
        ids.insert(0, rec.id.clone());
        Store::kv_set_in(&tx, &key, &sealed)?;
        Store::kv_set_in(&tx, INDEX, &serde_json::to_string(&ids)?)?;
        tx.commit()?;
        Ok(fresh)
    })?;
    for id in evicted {
        active.remove(&id);
    }
    active.insert(rec.id.clone());
    Ok(fresh)
}

pub fn finish(store: &Store, id: &str, change: impl FnOnce(&mut RunTrace)) -> Result<()> {
    let mut active = store.active_traces.lock().unwrap_or_else(|e| e.into_inner());
    let result = update(store, id, change);
    active.remove(id);
    result
}

pub fn update(store: &Store, id: &str, change: impl FnOnce(&mut RunTrace)) -> Result<()> {
    store.try_kv_update_in(&rec_key(id), |db, old| {
        let raw = old.ok_or_else(|| anyhow::anyhow!("This trace is no longer available."))?;
        let text = store.try_open_text(&raw)?;
        let mut rec: RunTrace = serde_json::from_str(&text)?;
        change(&mut rec);
        let encoded = serde_json::to_string(&rec)?;
        store.seal_private_in(db, &encoded)
    })?;
    Ok(())
}

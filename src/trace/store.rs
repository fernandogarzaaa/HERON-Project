//! Local-first storage of run traces. Kept in the kv table, newest first, last 200.

use super::RunTrace;
use crate::store::Store;
use anyhow::Result;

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

fn resume(trace: &mut RunTrace, rec: &RunTrace) {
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
    let mut step = rec.steps[0].clone();
    step.seq = trace.steps.len() as u64;
    step.kind = "run_resumed".into();
    step.id = format!("{}:resume:{}", rec.id, step.seq);
    trace.steps.push(step);
    trace.step_count = trace.steps.len();
}

pub fn list_ids(store: &Store) -> Vec<String> {
    store.kv_get(INDEX).and_then(|text| serde_json::from_str(&text).ok()).unwrap_or_default()
}

pub fn begin(store: &Store, rec: &RunTrace) -> Result<()> {
    use rusqlite::OptionalExtension;
    let mut active = store.active_traces.lock().unwrap_or_else(|e| e.into_inner());
    if active.contains(&rec.id) {
        return Ok(());
    }
    let key = rec_key(&rec.id);
    let mut evicted = Vec::new();
    store.with_conn(|db| {
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        let read = |key: &str| tx.query_row("SELECT v FROM kv WHERE k=?", [key], |r| r.get::<_, String>(0)).optional();
        let encoded = if let Some(raw) = read(&key)? {
            let mut trace = serde_json::from_str(&raw)?;
            resume(&mut trace, rec);
            serde_json::to_string(&trace)?
        } else {
            serde_json::to_string(rec)?
        };
        let mut ids: Vec<String> = read(INDEX)?.map(|raw| serde_json::from_str(&raw)).transpose()?.unwrap_or_default();
        ids.retain(|id| id != &rec.id);
        while ids.len() >= KEEP {
            let slot = ids.iter().rposition(|id| !active.contains(id)).unwrap_or(ids.len() - 1);
            let victim = ids.remove(slot);
            tx.execute("DELETE FROM kv WHERE k=?", [rec_key(&victim)])?;
            evicted.push(victim);
        }
        ids.insert(0, rec.id.clone());
        Store::kv_set_in(&tx, &key, &encoded)?;
        Store::kv_set_in(&tx, INDEX, &serde_json::to_string(&ids)?)?;
        tx.commit()?;
        Ok(())
    })?;
    for id in evicted {
        active.remove(&id);
    }
    active.insert(rec.id.clone());
    Ok(())
}

pub fn finish(store: &Store, id: &str, change: impl FnOnce(&mut RunTrace)) -> Result<()> {
    let mut active = store.active_traces.lock().unwrap_or_else(|e| e.into_inner());
    let result = update(store, id, change);
    active.remove(id);
    result
}

pub fn update(store: &Store, id: &str, change: impl FnOnce(&mut RunTrace)) -> Result<()> {
    store.try_kv_update(&rec_key(id), |old| {
        let text = old.ok_or_else(|| anyhow::anyhow!("This trace is no longer available."))?;
        let mut rec: RunTrace = serde_json::from_str(&text)?;
        change(&mut rec);
        Ok(serde_json::to_string(&rec)?)
    })?;
    Ok(())
}

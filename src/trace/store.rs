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

pub fn save(store: &Store, rec: &RunTrace) -> Result<()> {
    store.kv_set(&rec_key(&rec.id), &serde_json::to_string(rec)?)
}

pub fn list_ids(store: &Store) -> Vec<String> {
    store.kv_get(INDEX).and_then(|text| serde_json::from_str(&text).ok()).unwrap_or_default()
}

pub fn begin(store: &Store, rec: &RunTrace) -> Result<()> {
    if load(store, &rec.id)?.is_some() {
        return Ok(());
    }
    save(store, rec)?;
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


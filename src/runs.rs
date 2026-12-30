//! A list of runs and the changes each one made.
//!
//! One record per run lives in the kv table (`run:<id>`), newest first, kept to 500. It is written
//! when the run starts and filled in as its tools succeed. The model cannot read or undo it. The
//! owner does, from `GET /api/runs`, `heron runs`, and the Mac Runs screen. File edits undo through
//! the existing `POST /api/runs/{id}/undo-files`.

use crate::store::Store;
use crate::util::{now_ts, preview};
use anyhow::Result;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

const KEEP: usize = 500;
const MAX_CHANGES: usize = 200;
const INDEX: &str = "runs:order";

fn rec_key(id: &str) -> String {
    format!("run:{id}")
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct RunChange {
    pub kind: String,
    pub tool: String,
    pub summary: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct RunRecord {
    pub id: String,
    pub session_id: String,
    pub title: String,
    pub origin: String,
    pub status: String,
    pub started: i64,
    pub ended: Option<i64>,
    pub changes: Vec<RunChange>,
}

impl RunRecord {
    fn new(id: &str) -> Self {
        Self { id: id.to_string(), session_id: String::new(), title: String::new(), origin: String::new(), status: "running".into(), started: now_ts(), ended: None, changes: Vec::new() }
    }

    pub fn json(&self) -> Value {
        let bucket = |kind: &str| -> Vec<Value> {
            self.changes.iter().filter(|c| c.kind == kind).map(|c| json!({"tool": c.tool, "summary": c.summary})).collect()
        };
        json!({
            "id": self.id,
            "session_id": self.session_id,
            "title": self.title,
            "origin": self.origin,
            "status": self.status,
            "started": self.started,
            "ended": self.ended,
            "files": bucket("file"),
            "memories": bucket("memory"),
            "schedules": bucket("schedule"),
            "shell": bucket("shell"),
        })
    }
}

/// Which of the listed kinds this tool is, if it is one of them.
pub fn kind_of(tool: &str) -> Option<&'static str> {
    match tool {
        "write_file" | "edit_file" | "create_document" | "create_slides" => Some("file"),
        "remember" | "forget" => Some("memory"),
        "schedule_add" | "schedule_remove" => Some("schedule"),
        "shell" => Some("shell"),
        _ => None,
    }
}

fn load(store: &Store, id: &str) -> Result<Option<RunRecord>> {
    match store.kv_read(&rec_key(id))? {
        None => Ok(None),
        Some(text) => Ok(Some(serde_json::from_str(&text)?)),
    }
}

fn save(store: &Store, rec: &RunRecord) -> Result<()> {
    store.kv_set(&rec_key(&rec.id), &serde_json::to_string(rec)?)
}

pub(crate) fn approval_session(store: &Store, run_id: &str, session: &str) -> Option<String> {
    let run = load(store, run_id).ok()??;
    if run.id != run_id || session.is_empty() || !store.session_exists(session) {
        return None;
    }
    if run.session_id == session {
        return Some(run.session_id);
    }
    let chat = store.kv_read(&format!("{}{session}", crate::team::MEMBER_KEY)).ok()??;
    if chat != run.session_id || !store.session_exists(&chat) {
        return None;
    }
    let team = crate::team::load(store, &chat).ok()??;
    (team.session == chat && team.members.iter().any(|m| m.session == session)).then_some(chat)
}

/// Open a running record. A second start leaves the one already there.
pub fn begin(store: &Store, run_id: &str) -> Result<bool> {
    if load(store, run_id)?.is_some() {
        return Ok(false);
    }
    save(store, &RunRecord::new(run_id))?;
    let mut dropped = Vec::new();
    store.kv_update(INDEX, |old| {
        let mut ids: Vec<String> = old.and_then(|text| serde_json::from_str(&text).ok()).unwrap_or_default();
        ids.retain(|id| id != run_id);
        ids.insert(0, run_id.to_string());
        if ids.len() > KEEP {
            dropped = ids.split_off(KEEP);
        }
        serde_json::to_string(&ids).unwrap_or_else(|_| "[]".into())
    })?;
    for id in dropped {
        let _ = store.kv_delete(&rec_key(&id));
    }
    Ok(true)
}

/// Fill in the conversation this run belongs to, once it is known. The title is the conversation's.
pub fn identify(store: &Store, run_id: &str, session_id: &str) -> Result<()> {
    if session_id.is_empty() {
        return Ok(());
    }
    if load(store, run_id)?.is_none() {
        begin(store, run_id)?;
    }
    let title = store.session_title(session_id);
    let origin = store.session_origin(session_id).unwrap_or_default();
    store.kv_update(&rec_key(run_id), |old| {
        let mut rec: RunRecord = old.and_then(|text| serde_json::from_str(&text).ok()).unwrap_or_else(|| RunRecord::new(run_id));
        if rec.session_id.is_empty() {
            rec.session_id = session_id.to_string();
            rec.title = title.clone();
            rec.origin = origin.clone();
        }
        serde_json::to_string(&rec).unwrap_or_else(|_| "{}".into())
    })?;
    Ok(())
}

/// Record one successful tool call, when it is a file edit, a memory, a schedule, or a shell command.
pub fn note(store: &Store, run_id: &str, session_id: &str, tool: &str, summary: &str) -> Result<()> {
    let Some(kind) = kind_of(tool) else { return Ok(()) };
    if load(store, run_id)?.is_none() {
        begin(store, run_id)?;
    }
    if !session_id.is_empty() {
        let _ = identify(store, run_id, session_id);
    }
    let change = RunChange { kind: kind.into(), tool: tool.into(), summary: preview(summary, 200) };
    store.kv_update(&rec_key(run_id), |old| {
        let mut rec: RunRecord = old.and_then(|text| serde_json::from_str(&text).ok()).unwrap_or_else(|| RunRecord::new(run_id));
        if rec.changes.len() < MAX_CHANGES {
            rec.changes.push(change.clone());
        }
        serde_json::to_string(&rec).unwrap_or_else(|_| "{}".into())
    })?;
    Ok(())
}

/// The run has ended. A second finish leaves the first status in place.
pub fn finish(store: &Store, run_id: &str, status: &str) -> Result<()> {
    let status = match status {
        "cancelled" => "cancelled",
        "error" => "error",
        _ => "done",
    };
    if load(store, run_id)?.is_none() {
        return Ok(());
    }
    let ended = now_ts();
    store.kv_update(&rec_key(run_id), |old| {
        let mut rec: RunRecord = old.and_then(|text| serde_json::from_str(&text).ok()).unwrap_or_else(|| RunRecord::new(run_id));
        if rec.ended.is_none() {
            rec.status = status.into();
            rec.ended = Some(ended);
        }
        serde_json::to_string(&rec).unwrap_or_else(|_| "{}".into())
    })?;
    Ok(())
}

/// Newest first.
pub fn list(store: &Store, limit: usize) -> Result<Vec<RunRecord>> {
    let ids: Vec<String> = match store.kv_read(INDEX)? {
        Some(text) => serde_json::from_str(&text).unwrap_or_default(),
        None => Vec::new(),
    };
    let mut out = Vec::new();
    for id in ids.into_iter().take(limit) {
        if let Some(rec) = load(store, &id)? {
            out.push(rec);
        }
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn store() -> Store {
        Store::in_memory().unwrap()
    }

    #[test]
    fn a_run_lists_its_file_memory_schedule_and_shell_changes() {
        let s = store();
        let sid = s.create_session("Planning the trip", "user").unwrap();
        begin(&s, "turn:1").unwrap();
        identify(&s, "turn:1", &sid).unwrap();
        note(&s, "turn:1", &sid, "write_file", "notes.md").unwrap();
        note(&s, "turn:1", &sid, "edit_file", "notes.md").unwrap();
        note(&s, "turn:1", &sid, "remember", "Prefers the morning ferry").unwrap();
        note(&s, "turn:1", &sid, "schedule_add", "Renew passport").unwrap();
        note(&s, "turn:1", &sid, "shell", "ls").unwrap();
        note(&s, "turn:1", &sid, "read_file", "notes.md").unwrap();
        finish(&s, "turn:1", "done").unwrap();
        finish(&s, "turn:1", "cancelled").unwrap();
        let run = list(&s, 10).unwrap().remove(0);
        assert_eq!(run.title, "Planning the trip");
        assert_eq!(run.status, "done");
        let body = run.json();
        assert_eq!(body["files"].as_array().unwrap().len(), 2);
        assert_eq!(body["memories"][0]["summary"], "Prefers the morning ferry");
        assert_eq!(body["schedules"][0]["tool"], "schedule_add");
        assert_eq!(body["shell"][0]["summary"], "ls");
        assert!(body["files"][0]["summary"].as_str().unwrap().contains("notes.md") || body["files"][0]["summary"] == "notes.md");
    }

    #[test]
    fn only_the_newest_five_hundred_runs_are_kept() {
        let s = store();
        for n in 0..=KEEP {
            begin(&s, &format!("r{n}")).unwrap();
        }
        let ids: Vec<String> = list(&s, KEEP + 10).unwrap().into_iter().map(|r| r.id).collect();
        assert_eq!(ids.len(), KEEP);
        assert_eq!(ids[0], format!("r{KEEP}"));
        assert!(!ids.iter().any(|id| id == "r0"));
        assert!(s.kv_get("run:r0").is_none());
    }
}

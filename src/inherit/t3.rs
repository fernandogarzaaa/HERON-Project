//! T3 Code keeps threads in `~/.t3/userdata/statev2.sqlite`. V1 history is in `projection_thread*`;
//! V2 history is in `orchestration_v2_projection_*`. Deleted and subagent threads are left out.

use super::read::{s, End, Parsed};
use super::sqlite::{self, open};
use super::{SessionFile, Stop, TurnText, MAX_FILES};
use anyhow::Result;
use rusqlite::OptionalExtension;
use serde_json::Value;
use std::path::Path;

pub fn sessions(path: &Path, since: i64) -> Result<Vec<SessionFile>> {
    let db = open(path)?;
    let mut out = vec![];
    if sqlite::has_table(&db, "orchestration_v2_projection_threads") {
        out.extend(list(&db, path, "orchestration_v2_projection_threads", since)?);
    }
    if sqlite::has_table(&db, "projection_threads") {
        for file in list(&db, path, "projection_threads", since)? {
            if !out.iter().any(|o| o.session == file.session) {
                out.push(file);
            }
        }
    }
    out.sort_by_key(|f| std::cmp::Reverse(f.changed));
    if since > 0 {
        out.truncate(MAX_FILES);
    }
    Ok(out)
}

fn list(db: &rusqlite::Connection, path: &Path, table: &str, since: i64) -> Result<Vec<SessionFile>> {
    let sql = format!("SELECT thread_id, updated_at, deleted_at FROM {table}");
    let mut rows = db.prepare(&sql)?;
    let mut out = vec![];
    let found = rows.query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, Option<String>>(1).ok().flatten().unwrap_or_default(), r.get::<_, Option<String>>(2).ok().flatten())))?;
    for row in found.flatten() {
        if row.2.as_deref().is_some_and(|d| !d.is_empty()) || row.0.contains("subagent") {
            continue;
        }
        let changed = chrono::DateTime::parse_from_rfc3339(&row.1).map(|t| t.timestamp()).unwrap_or(0);
        if changed >= since || changed == 0 {
            out.push(SessionFile { path: path.to_path_buf(), session: safe(&row.0), changed, size: changed.max(0) as u64 });
        }
    }
    Ok(out)
}

pub fn read(path: &Path, id: &str) -> Result<Option<Parsed>> {
    let db = open(path)?;
    if sqlite::has_table(&db, "orchestration_v2_projection_threads") {
        if let Some(parsed) = read_v2(&db, id)? {
            return Ok(Some(parsed));
        }
    }
    read_v1(&db, id)
}

fn read_v2(db: &rusqlite::Connection, id: &str) -> Result<Option<Parsed>> {
    let raw_id = id.replace('_', ":");
    let row = db.query_row("SELECT title, payload_json, deleted_at FROM orchestration_v2_projection_threads WHERE thread_id = ?1 OR thread_id = ?2", [id, raw_id.as_str()], |r| {
        Ok((r.get::<_, Option<String>>(0)?.unwrap_or_default(), r.get::<_, Option<String>>(1)?.unwrap_or_default(), r.get::<_, Option<String>>(2)?))
    }).optional()?;
    let Some((title, payload, deleted)) = row else { return Ok(None) };
    if deleted.as_deref().is_some_and(|d| !d.is_empty()) {
        return Ok(None);
    }
    let payload: Value = serde_json::from_str(&payload).unwrap_or_default();
    if payload.pointer("/lineage/relationshipToParent").and_then(Value::as_str) == Some("subagent") {
        return Ok(None);
    }
    let mut out = Parsed { id: id.into(), title, cwd: s(&payload, "worktreePath").into(), ..Default::default() };
    if sqlite::has_table(db, "orchestration_v2_projection_messages") {
        let mut rows = db.prepare("SELECT role, payload_json FROM orchestration_v2_projection_messages WHERE thread_id = ?1 OR thread_id = ?2")?;
        let found = rows.query_map([id, raw_id.as_str()], |r| Ok((r.get::<_, Option<String>>(0)?.unwrap_or_default(), r.get::<_, Option<String>>(1)?.unwrap_or_default())))?;
        for row in found.flatten() {
            let body: Value = serde_json::from_str(&row.1).unwrap_or_default();
            let text = s(&body, "text").trim();
            if text.is_empty() {
                continue;
            }
            let user = row.0 == "user" || s(&body, "role") == "user";
            out.end = if user { End::Open } else { End::Ended(Stop::Finished) };
            out.push(TurnText { user, text: text.into(), at: String::new() });
        }
    }
    Ok(Some(out))
}

fn read_v1(db: &rusqlite::Connection, id: &str) -> Result<Option<Parsed>> {
    if !sqlite::has_table(db, "projection_threads") {
        return Ok(None);
    }
    let row = db.query_row("SELECT title, model, branch, worktree_path, deleted_at FROM projection_threads WHERE thread_id = ?1", [id], |r| {
        Ok((r.get::<_, String>(0)?, r.get::<_, String>(1).unwrap_or_default(), r.get::<_, Option<String>>(2)?.unwrap_or_default(), r.get::<_, Option<String>>(3)?.unwrap_or_default(), r.get::<_, Option<String>>(4)?))
    }).optional()?;
    let Some((title, model, branch, cwd, deleted)) = row else { return Ok(None) };
    if deleted.as_deref().is_some_and(|d| !d.is_empty()) {
        return Ok(None);
    }
    let mut out = Parsed { id: id.into(), title, model, branch, cwd, ..Default::default() };
    if sqlite::has_table(db, "projection_thread_messages") {
        let mut rows = db.prepare("SELECT role, text FROM projection_thread_messages WHERE thread_id = ?1 ORDER BY created_at")?;
        let found = rows.query_map([id], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)))?;
        for row in found.flatten() {
            let user = row.0 == "user";
            if row.1.trim().is_empty() {
                continue;
            }
            out.end = if user { End::Open } else { End::Ended(Stop::Finished) };
            out.push(TurnText { user, text: row.1.trim().into(), at: String::new() });
        }
    }
    if sqlite::has_table(db, "projection_thread_sessions") {
        if let Ok((status, error)) = db.query_row("SELECT status, last_error FROM projection_thread_sessions WHERE thread_id = ?1", [id], |r| Ok((r.get::<_, String>(0)?, r.get::<_, Option<String>>(1)?))) {
            if let Some(error) = error.filter(|e| !e.is_empty()) {
                let detail = crate::util::preview(&error, 200);
                out.end = End::Ended(if super::read::limited(&error, None) { Stop::Limited { resets_at: None, detail } } else { Stop::Failed { detail } });
            } else if status == "running" {
                out.end = End::Open;
            }
        }
    }
    Ok(Some(out))
}

fn safe(id: &str) -> String {
    super::read::safe_id(id)
}

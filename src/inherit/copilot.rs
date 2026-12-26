//! GitHub Copilot Chat in VS Code keeps a chronicle in `session-store.db`, and empty-window chats as
//! JSON Lines under `emptyWindowChatSessions`.

use super::read::{self, s, End, Parsed};
use super::sqlite::{self, open};
use super::{SessionFile, Stop, TurnText, MAX_FILES};
use anyhow::Result;
use rusqlite::OptionalExtension;
use std::path::Path;

pub fn sessions(path: &Path, since: i64) -> Result<Vec<SessionFile>> {
    if path.extension().is_some_and(|e| e == "db") {
        return from_db(path, since);
    }
    Ok(vec![])
}

fn from_db(path: &Path, since: i64) -> Result<Vec<SessionFile>> {
    let db = open(path)?;
    if !sqlite::has_table(&db, "sessions") {
        return Ok(vec![]);
    }
    let mut rows = db.prepare("SELECT id, updated_at FROM sessions")?;
    let mut out = vec![];
    let found = rows.query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, Option<String>>(1).ok().flatten().unwrap_or_default())))?;
    for row in found.flatten() {
        let changed = parse_time(&row.1).unwrap_or_else(|| sqlite::stamp(path).map(|s| s.0).unwrap_or(0));
        if changed >= since {
            out.push(SessionFile { path: path.to_path_buf(), session: row.0, changed, size: changed.max(0) as u64 });
        }
    }
    out.sort_by_key(|f| std::cmp::Reverse(f.changed));
    if since > 0 {
        out.truncate(MAX_FILES);
    }
    Ok(out)
}

pub fn read(path: &Path, session: &str) -> Result<Option<Parsed>> {
    if path.extension().is_some_and(|e| e == "jsonl") {
        return jsonl(path);
    }
    from_db_one(path, session)
}

fn from_db_one(path: &Path, id: &str) -> Result<Option<Parsed>> {
    let db = open(path)?;
    let row = db.query_row("SELECT cwd, branch, summary FROM sessions WHERE id = ?1", [id], |r| {
        Ok((r.get::<_, Option<String>>(0)?.unwrap_or_default(), r.get::<_, Option<String>>(1)?.unwrap_or_default(), r.get::<_, Option<String>>(2)?.unwrap_or_default()))
    }).optional()?;
    let Some((cwd, branch, summary)) = row else { return Ok(None) };
    let mut out = Parsed { id: id.into(), title: summary.trim().into(), cwd, branch, ..Default::default() };
    if sqlite::has_table(&db, "turns") {
        let mut turns = db.prepare("SELECT user_message, assistant_response, timestamp FROM turns WHERE session_id = ?1 ORDER BY turn_index")?;
        let found = turns.query_map([id], |r| Ok((r.get::<_, Option<String>>(0)?.unwrap_or_default(), r.get::<_, Option<String>>(1)?.unwrap_or_default(), r.get::<_, Option<String>>(2)?.unwrap_or_default())))?;
        for row in found.flatten() {
            if !row.0.trim().is_empty() {
                out.end = End::Open;
                out.push(TurnText { user: true, text: row.0.trim().into(), at: row.2.clone() });
            }
            if !row.1.trim().is_empty() {
                out.end = End::Ended(Stop::Finished);
                out.push(TurnText { user: false, text: row.1.trim().into(), at: row.2 });
            }
        }
    }
    if sqlite::has_table(&db, "session_files") {
        let mut files = db.prepare("SELECT file_path FROM session_files WHERE session_id = ?1")?;
        let found = files.query_map([id], |r| r.get::<_, String>(0))?;
        for file in found.flatten() {
            out.file(&file);
        }
    }
    if sqlite::has_table(&db, "checkpoints") {
        if let Ok(Some(overview)) = db.query_row("SELECT overview FROM checkpoints WHERE session_id = ?1 ORDER BY checkpoint_number DESC LIMIT 1", [id], |r| r.get::<_, Option<String>>(0)).optional() {
            if let Some(text) = overview.filter(|t| !t.trim().is_empty()) {
                out.summarized(text);
            }
        }
    }
    Ok(Some(out))
}

fn jsonl(path: &Path) -> Result<Option<Parsed>> {
    let id = path.file_stem().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
    let mut out = Parsed { id, ..Default::default() };
    let mut lines = read::lines(path)?;
    while let Some(r) = lines.next()? {
        if !s(&r, "customTitle").is_empty() {
            out.title = s(&r, "customTitle").into();
        }
        for req in r["requests"].as_array().into_iter().flatten() {
            let text = match &req["message"] {
                serde_json::Value::String(t) => t.trim().to_string(),
                other => s(other, "text").trim().to_string(),
            };
            if !text.is_empty() {
                out.end = End::Open;
                out.push(TurnText { user: true, text, at: String::new() });
            }
            let reply = req["response"].as_array().into_iter().flatten().filter_map(|p| p.get("value").and_then(|v| v.as_str()).or_else(|| p.as_str())).collect::<Vec<_>>().join("\n");
            if !reply.trim().is_empty() {
                out.end = End::Ended(Stop::Finished);
                out.push(TurnText { user: false, text: reply.trim().into(), at: String::new() });
            }
        }
        let user = match s(&r, "role") {
            "user" => true,
            "assistant" => false,
            _ => continue,
        };
        let text = s(&r, "content").trim();
        if !text.is_empty() {
            out.end = if user { End::Open } else { End::Ended(Stop::Finished) };
            out.push(TurnText { user, text: text.into(), at: s(&r, "timestamp").into() });
        }
    }
    Ok(Some(out))
}

fn parse_time(raw: &str) -> Option<i64> {
    chrono::DateTime::parse_from_rfc3339(raw).ok().map(|t| t.timestamp()).or_else(|| raw.parse().ok())
}

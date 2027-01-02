//! Cursor keeps agent transcripts as JSON Lines under `~/.cursor/projects`, and the editor's chats
//! in `state.vscdb`. Subagent transcripts sit in a `subagents` folder and are left out.

use super::read::{self, limited, s, text_of, time, End, Parsed};
use super::sqlite;
use super::{registry::PROBE_FILES, SessionFile, Stop, TurnText};
use anyhow::Result;
use rusqlite::OptionalExtension;
use serde_json::Value;
use std::path::Path;

pub fn sessions(path: &Path, since: i64, limited: &mut super::registry::Limited) -> Result<Vec<SessionFile>> {
    if path.file_name().is_some_and(|n| n == "conversation-search.db") {
        return search_db(path, since, limited);
    }
    if path.extension().is_some_and(|e| e == "vscdb" || e == "sqlite") || path.file_name().is_some_and(|n| n == "state.vscdb" || n == "data.sqlite") {
        return ide(path, since);
    }
    if path.is_dir() {
        return ide_tree(path, since, limited);
    }
    Ok(vec![])
}

fn ide_tree(root: &Path, since: i64, limited: &mut super::registry::Limited) -> Result<Vec<SessionFile>> {
    let mut out = vec![];
    let global = root.join("globalStorage").join("state.vscdb");
    if super::guard::regular_file(&global) {
        out.extend(ide(&global, since).unwrap_or_default());
    }
    let search = root.join("globalStorage").join("conversation-search.db");
    if super::guard::regular_file(&search) {
        match search_db(&search, since, limited) {
            Ok(files) => out.extend(files),
            Err(_) => limited.mark(super::registry::UNREADABLE),
        }
    }
    let workspaces = root.join("workspaceStorage");
    if let Ok(entries) = std::fs::read_dir(workspaces) {
        let mut left = super::MAX_ENTRIES;
        for entry in entries.flatten() {
            if left == 0 {
                limited.mark(super::registry::SCAN_LIMIT);
                break;
            }
            left -= 1;
            if !entry.file_type().map(|t| t.is_dir()).unwrap_or(false) {
                continue;
            }
            let db = entry.path().join("state.vscdb");
            if super::guard::regular_file(&db) {
                out.extend(ide(&db, since).unwrap_or_default());
            }
        }
    }
    Ok(out)
}

fn cell_text(row: &rusqlite::Row<'_>, i: usize) -> String {
    row.get::<_, String>(i).or_else(|_| row.get::<_, i64>(i).map(|n| n.to_string())).unwrap_or_default()
}

fn conversation_key(db: &rusqlite::Connection) -> Result<&'static str> {
    let shape = db.prepare("SELECT * FROM conversations LIMIT 0")?;
    ["id", "composerId", "conversationId"].into_iter()
        .find(|name| shape.column_index(name).is_ok())
        .ok_or_else(|| anyhow::anyhow!("missing conversation id"))
}

fn search_db(path: &Path, since: i64, limited: &mut super::registry::Limited) -> Result<Vec<SessionFile>> {
    let db = sqlite::open(path)?;
    if !super::sqlite::has_table(&db, "conversations") {
        return Ok(vec![]);
    }
    let key = conversation_key(&db)?;
    let shape = db.prepare("SELECT * FROM conversations LIMIT 0")?;
    let fields: Vec<_> = read::ACTIVITY_FIELDS.iter().copied()
        .filter(|name| shape.column_index(name).is_ok())
        .map(|name| format!("nullif({name}, '')")).collect();
    if fields.is_empty() && since > 0 {
        limited.mark_if(db.query_row("SELECT EXISTS(SELECT 1 FROM conversations)", [], |row| row.get::<_, bool>(0))?, super::registry::NO_TIME);
        return Ok(vec![]);
    }
    let activity = if fields.is_empty() { "NULL".into() } else { format!("coalesce({}, NULL)", fields.join(", ")) };
    let order = if since > 0 { "ORDER BY 2 DESC, 1 DESC" } else { "" };
    let most = if since > 0 { (super::MAX_ENTRIES + 1) as i64 } else { -1 };
    let mut rows = db.prepare(&format!("SELECT {key}, {activity} FROM conversations {order} LIMIT ?1"))?;
    let size = sqlite::stamp(path).map_or(0, |s| s.1);
    let mut out = vec![];
    let mut count = 0;
    let mut found = rows.query([most])?;
    while let Some(row) = found.next()? {
        if since > 0 && count == super::MAX_ENTRIES {
            limited.mark(super::registry::SCAN_LIMIT);
            break;
        }
        count += 1;
        let id = cell_text(row, 0);
        if id.is_empty() {
            continue;
        }
        let changed = read::timestamp(&cell_text(row, 1)).unwrap_or(0);
        if since > 0 && changed == 0 {
            limited.mark(super::registry::NO_TIME);
        } else if changed >= since {
            out.push(SessionFile { path: path.to_path_buf(), session: id, changed, size });
        }
    }
    if since > 0 {
        out.sort_by_key(|file| std::cmp::Reverse(file.changed));
        out.truncate(PROBE_FILES);
    }
    Ok(out)
}

fn ide(path: &Path, since: i64) -> Result<Vec<SessionFile>> {
    let db = sqlite::open(path)?;
    let mut rows = db.prepare("SELECT key, value FROM cursorDiskKV WHERE key LIKE 'composerData:%'")?;
    let mut out = vec![];
    let found = rows.query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)))?;
    for row in found.flatten() {
        let Ok(v) = serde_json::from_str::<Value>(&row.1) else { continue };
        let id = s(&v, "composerId");
        let id = if id.is_empty() { row.0.strip_prefix("composerData:").unwrap_or("") } else { id };
        if id.is_empty() {
            continue;
        }
        let changed = read::activity(&v).unwrap_or(0);
        let ms = v["lastUpdatedAt"].as_i64().or(v["createdAt"].as_i64()).unwrap_or(changed);
        if changed == 0 || changed >= since {
            out.push(SessionFile { path: path.to_path_buf(), session: id.into(), changed, size: ms.max(0) as u64 });
        }
    }
    out.sort_by_key(|f| std::cmp::Reverse(f.changed));
    if since > 0 {
        out.truncate(PROBE_FILES);
    }
    Ok(out)
}

pub fn read(path: &Path, session: &str) -> Result<Option<Parsed>> {
    if path.file_name().is_some_and(|n| n == "conversation-search.db") {
        return search_one(path, session);
    }
    if path.extension().is_some_and(|e| e == "vscdb" || e == "sqlite") || path.file_name().is_some_and(|n| n == "data.sqlite") {
        return ide_one(path, session);
    }
    transcript(path)
}

fn search_one(path: &Path, id: &str) -> Result<Option<Parsed>> {
    let db = sqlite::open(path)?;
    let key = conversation_key(&db)?;
    let mut stmt = db.prepare(&format!("SELECT * FROM conversations WHERE {key} = ?1 COLLATE BINARY"))?;
    let mut rows = stmt.query([id])?;
    let Some(row) = rows.next()? else { return Ok(None) };
    let first = |names: &[&str]| names.iter()
        .filter_map(|name| row.get::<_, String>(*name).ok())
        .find(|value| !value.is_empty()).unwrap_or_default();
    let mut out = Parsed { id: id.into(), title: first(&["title", "name"]), cwd: first(&["cwd"]), ..Default::default() };
    let body = first(&["body", "content", "text"]);
    // Messages with their speakers, when Cursor kept them so. Tool output and thoughts are neither.
    if body.trim_start().starts_with(['{', '[']) {
        let doc = serde_json::from_str::<Value>(&body)?;
        let messages = doc.as_array().or_else(|| doc["messages"].as_array()).map(Vec::as_slice).unwrap_or_else(|| std::slice::from_ref(&doc));
        for message in messages {
            let Some(user) = read::speaker(s(message, "role")) else { continue };
            if !matches!(s(message, "type"), "" | "text" | "message") || s(message, "channel") == "analysis" {
                continue;
            }
            let text = text_of(&message["content"]);
            let text = if text.is_empty() { s(message, "text").trim().to_owned() } else { text };
            if !text.is_empty() {
                out.push(TurnText { user, text, at: String::new() });
                out.end = End::Ended(Stop::Finished);
            }
        }
    } else if !body.is_empty() {
        out.push(TurnText { user: true, text: body, at: String::new() });
        out.end = End::Ended(Stop::Finished);
    }
    if out.first_request.is_none() && !out.title.is_empty() {
        out.summarized(out.title.clone());
    }
    Ok(Some(out))
}

fn transcript(path: &Path) -> Result<Option<Parsed>> {
    if path.components().any(|c| c.as_os_str() == "subagents") {
        return Ok(None);
    }
    let id = path.file_stem().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
    let mut out = Parsed { id, cwd: project_of(path), ..Default::default() };
    let mut lines = read::lines(path)?;
    while let Some(r) = lines.next()? {
        if s(&r, "type") == "turn_ended" {
            out.end = match s(&r, "status") {
                "success" | "" => End::Ended(Stop::Finished),
                "error" | "failed" => {
                    let detail = crate::util::preview(s(&r, "error"), 200);
                    End::Ended(if limited(&detail, None) { Stop::Limited { resets_at: None, detail } } else { Stop::Failed { detail } })
                }
                _ => End::Ended(Stop::Interrupted),
            };
            continue;
        }
        let user = match s(&r, "role") {
            "user" => true,
            "assistant" => false,
            _ => continue,
        };
        let content = &r["message"]["content"];
        let mut text = text_of(content);
        if user {
            text = query(&text);
            if text.is_empty() {
                continue;
            }
            out.end = End::Open;
            out.push(TurnText { user, text, at: String::new() });
            continue;
        }
        let mut calls = false;
        for block in content.as_array().into_iter().flatten().filter(|b| s(b, "type") == "tool_use") {
            calls = true;
            if matches!(s(block, "name"), "Write" | "StrReplace" | "EditNotebook") {
                let input = &block["input"];
                out.file(if s(input, "path").is_empty() { s(input, "file_path") } else { s(input, "path") });
            }
        }
        out.end = if calls { End::Open } else { End::Ended(Stop::Finished) };
        if !text.is_empty() && text != "[REDACTED]" {
            out.push(TurnText { user, text, at: String::new() });
        }
    }
    out.partial |= lines.partial;
    Ok(Some(out))
}

fn ide_one(path: &Path, id: &str) -> Result<Option<Parsed>> {
    let db = sqlite::open(path)?;
    let raw: Option<String> = db.query_row("SELECT value FROM cursorDiskKV WHERE key = ?1", [format!("composerData:{id}")], |r| r.get(0)).optional()?;
    let Some(raw) = raw else { return Ok(None) };
    let Ok(meta) = serde_json::from_str::<Value>(&raw) else { return Ok(None) };
    let mut out = Parsed { id: id.into(), title: s(&meta, "name").trim().into(), ..Default::default() };
    let mut bubbles = db.prepare("SELECT value FROM cursorDiskKV WHERE substr(key, 1, length(?1)) = ?1")?;
    let found = bubbles.query_map([format!("bubbleId:{id}:")], |r| r.get::<_, String>(0))?;
    let mut rows: Vec<Value> = found.flatten().filter_map(|v| serde_json::from_str(&v).ok()).collect();
    rows.sort_by_key(|v| v["timestamp"].as_i64().unwrap_or(0));
    for b in rows {
        let user = match b["type"].as_i64() {
            Some(1) => true,
            Some(2) => false,
            _ => continue,
        };
        let text = {
            let t = s(&b, "text");
            if t.is_empty() { s(&b, "rawText").trim().to_string() } else { t.trim().to_string() }
        };
        if out.cwd.is_empty() && !s(&b, "workspaceProjectDir").is_empty() {
            out.cwd = s(&b, "workspaceProjectDir").into();
        }
        if text.is_empty() {
            continue;
        }
        out.end = if user { End::Open } else { End::Ended(Stop::Finished) };
        out.push(TurnText { user, text, at: time(b["timestamp"].as_i64()) });
    }
    Ok(Some(out))
}

fn query(text: &str) -> String {
    text.split_once("<user_query>").and_then(|(_, rest)| rest.split_once("</user_query>")).map(|(t, _)| t.trim().to_string()).unwrap_or_else(|| {
        text.lines().filter(|l| !l.starts_with("<timestamp>") && !l.starts_with("</timestamp>")).collect::<Vec<_>>().join("\n").trim().to_string()
    })
}

/// Cursor names a project folder after its path, with separators turned into hyphens.
/// A hyphen that belongs to a real folder name is kept when that path exists.
fn project_of(path: &Path) -> String {
    let flat = path.parent().and_then(Path::file_name).is_some_and(|n| n == "agent-transcripts");
    path.ancestors().nth(if flat { 2 } else { 3 }).and_then(|p| p.file_name()).map(|n| reconstruct_project(&n.to_string_lossy())).unwrap_or_default()
}

fn reconstruct_project(encoded: &str) -> String {
    let (absolute, rest) = match encoded.strip_prefix('-') {
        Some(rest) => (true, rest),
        None => (false, encoded),
    };
    if rest.is_empty() {
        return encoded.to_string();
    }
    if let Some(found) = existing_path(absolute, rest) {
        return found;
    }
    encoded.to_string()
}

fn existing_path(absolute: bool, rest: &str) -> Option<String> {
    let parts: Vec<&str> = rest.split('-').filter(|p| !p.is_empty()).collect();
    if parts.is_empty() || parts.len() > 64 {
        return None;
    }
    if parts.iter().any(|part| *part == "." || *part == ".." || part.contains('/') || part.contains('\\')) {
        return None;
    }
    let mut built = std::path::PathBuf::new();
    let mut i = 0;
    if absolute {
        #[cfg(windows)]
        {
            let drive = parts[0];
            if drive.len() != 1 || !drive.chars().next().is_some_and(|c| c.is_ascii_alphabetic()) {
                return None;
            }
            built = std::path::PathBuf::from(format!("{drive}:\\"));
            i = 1;
        }
        #[cfg(not(windows))]
        {
            built = std::path::PathBuf::from("/");
        }
    }
    while i < parts.len() {
        let mut matched = None;
        for end in (i + 1..=parts.len()).rev() {
            let name = parts[i..end].join("-");
            let candidate = if built.as_os_str().is_empty() { std::path::PathBuf::from(&name) } else { built.join(&name) };
            if candidate.exists() {
                matched = Some((end, candidate));
                break;
            }
        }
        let (end, candidate) = matched?;
        built = candidate;
        i = end;
    }
    Some(built.to_string_lossy().into_owned())
}

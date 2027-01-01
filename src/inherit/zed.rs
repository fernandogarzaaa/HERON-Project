//! Zed keeps agent threads in `threads.db`. Each row is one thread; the body is JSON, often
//! compressed with zstd. A thread with a parent is a subagent and is left out.

use super::read::{s, End, Parsed};
use super::sqlite;
use super::{SessionFile, Stop, TurnText};
use anyhow::Result;
use rusqlite::OptionalExtension;
use serde_json::Value;
use std::io::Read;
use std::path::Path;

pub fn sessions(path: &Path, since: i64) -> Result<Vec<SessionFile>> {
    let db = sqlite::open(path)?;
    // Older stores have no parent_id. Every thread there is the owner's own.
    let has_parent = db.prepare("SELECT parent_id FROM threads LIMIT 0").is_ok();
    let mut rows = db.prepare(if has_parent { "SELECT id, CAST(updated_at AS TEXT), parent_id FROM threads" } else { "SELECT id, CAST(updated_at AS TEXT), NULL FROM threads" })?;
    let mut out = vec![];
    let found = rows.query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, Option<String>>(1)?.unwrap_or_default(), r.get::<_, Option<String>>(2)?)));
    let Ok(found) = found else { return Ok(out) };
    for row in found.flatten() {
        if row.2.as_deref().is_some_and(|p| !p.is_empty()) {
            continue;
        }
        let changed = super::read::timestamp(&row.1).unwrap_or(0);
        if changed == 0 || changed >= since {
            out.push(SessionFile { path: path.to_path_buf(), session: row.0, changed, size: changed.max(0) as u64 });
        }
    }
    Ok(out)
}

pub fn read(path: &Path, id: &str) -> Result<Option<Parsed>> {
    let db = sqlite::open(path)?;
    let row = db.query_row("SELECT summary, data_type, data, folder_paths, parent_id FROM threads WHERE id = ?1", [id], |r| {
        Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?, r.get::<_, Vec<u8>>(2)?, r.get::<_, Option<String>>(3)?, r.get::<_, Option<String>>(4)?))
    }).optional();
    let Ok(Some((summary, data_type, data, folders, parent))) = row else {
        // Older stores have no parent_id or folder_paths.
        return legacy(path, id);
    };
    if parent.as_deref().is_some_and(|p| !p.is_empty()) {
        return Ok(None);
    }
    parse(id, &summary, &data_type, &data, folders.as_deref().unwrap_or(""))
}

fn legacy(path: &Path, id: &str) -> Result<Option<Parsed>> {
    let db = sqlite::open(path)?;
    let row = db.query_row("SELECT summary, data_type, data FROM threads WHERE id = ?1", [id], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?, r.get::<_, Vec<u8>>(2)?))).optional()?;
    let Some((summary, data_type, data)) = row else { return Ok(None) };
    parse(id, &summary, &data_type, &data, "")
}

fn parse(id: &str, summary: &str, data_type: &str, data: &[u8], folders: &str) -> Result<Option<Parsed>> {
    let raw = match data_type {
        "zstd" => {
            let mut decoded = vec![];
            ruzstd::decoding::StreamingDecoder::new(data)?.take(64 * 1024 * 1024).read_to_end(&mut decoded)?;
            decoded
        }
        "json" | "" => data.to_vec(),
        _ => return Ok(None),
    };
    let Ok(doc) = serde_json::from_slice::<Value>(&raw) else { return Ok(None) };
    let mut out = Parsed {
        id: id.into(),
        title: [s(&doc, "title"), s(&doc, "summary"), summary].into_iter().find(|t| !t.trim().is_empty()).unwrap_or("").trim().into(),
        cwd: folders.lines().next().unwrap_or("").into(),
        ..Default::default()
    };
    for m in doc["messages"].as_array().into_iter().flatten() {
        message(&mut out, m);
    }
    Ok(Some(out))
}

fn message(out: &mut Parsed, m: &Value) {
    if m.as_str() == Some("Resume") {
        return;
    }
    if let Some(user) = m.get("User") {
        let text = blocks(&user["content"]);
        out.end = End::Open;
        if !text.is_empty() {
            out.push(TurnText { user: true, text, at: String::new() });
        }
        return;
    }
    if let Some(agent) = m.get("Agent") {
        let text = blocks(&agent["content"]);
        for block in agent["content"].as_array().into_iter().flatten() {
            if let Some(tool) = block.get("ToolUse") {
                if matches!(s(tool, "name"), "edit_file" | "write_file" | "create_file") {
                    out.file(s(&tool["input"], "path"));
                }
            }
        }
        out.end = End::Ended(Stop::Finished);
        if !text.is_empty() {
            out.push(TurnText { user: false, text, at: String::new() });
        }
        return;
    }
    if let Some(c) = m.get("Compaction") {
        let text = c.get("Summary").and_then(Value::as_str).unwrap_or("").trim();
        if !text.is_empty() {
            out.summarized(text.into());
        }
        return;
    }
    match s(m, "role") {
        "user" => {
            let text = segments(m);
            out.end = End::Open;
            if !text.is_empty() {
                out.push(TurnText { user: true, text, at: String::new() });
            }
        }
        "assistant" => {
            let text = segments(m);
            out.end = End::Ended(Stop::Finished);
            if !text.is_empty() {
                out.push(TurnText { user: false, text, at: String::new() });
            }
        }
        _ => {}
    }
}

fn blocks(content: &Value) -> String {
    content.as_array().into_iter().flatten().filter_map(|b| b.get("Text").and_then(Value::as_str).or_else(|| b.get("Mention").and_then(|m| m.get("content")).and_then(Value::as_str))).map(str::trim).filter(|t| !t.is_empty()).collect::<Vec<_>>().join("\n")
}

fn segments(m: &Value) -> String {
    m["segments"].as_array().into_iter().flatten().filter(|s| s.get("type").and_then(Value::as_str) == Some("text")).filter_map(|s| s.get("text").and_then(Value::as_str)).map(str::trim).filter(|t| !t.is_empty()).collect::<Vec<_>>().join("\n")
}

//! Grok Build keeps each session in its own folder: `summary.json` for the metadata, `updates.jsonl`
//! for the conversation. Subagent folders sit under `subagents/` and are left out.

use super::read::{self, s, text_of, End, Parsed};
use super::{SessionFile, Stop, TurnText, MAX_ENTRIES, MAX_FILES};
use anyhow::Result;
use serde_json::Value;
use std::path::Path;

pub fn sessions(root: &Path, since: i64) -> Vec<SessionFile> {
    if root.file_name().is_some_and(|n| n == "data.sqlite") || root.extension().is_some_and(|e| e == "sqlite") {
        return super::cursor::sessions(root, since).unwrap_or_default();
    }
    let home = if root.join("sessions").is_dir() || root.join("agent-host-daemon").is_dir() { root.to_path_buf() } else { root.parent().unwrap_or(root).to_path_buf() };
    let host = home.join("agent-host-daemon").join("data.sqlite");
    let mut out = if host.is_file() { super::cursor::sessions(&host, since).unwrap_or_default() } else { vec![] };
    let root = if root.join("sessions").is_dir() { root.join("sessions") } else { root.to_path_buf() };
    let mut left = MAX_ENTRIES;
    let Ok(groups) = std::fs::read_dir(&root) else { return out };
    for group in groups.flatten() {
        if left == 0 {
            break;
        }
        left -= 1;
        let Ok(kind) = group.file_type() else { continue };
        if !kind.is_dir() {
            continue;
        }
        let Ok(sessions) = std::fs::read_dir(group.path()) else { continue };
        for session in sessions.flatten() {
            if left == 0 {
                break;
            }
            left -= 1;
            let Ok(kind) = session.file_type() else { continue };
            if !kind.is_dir() {
                continue;
            }
            let dir = session.path();
            let marker = ["updates.jsonl", "summary.json", "chat_history.jsonl"].into_iter().map(|n| dir.join(n)).find(|p| p.is_file());
            let Some(marker) = marker else { continue };
            let Ok(meta) = std::fs::symlink_metadata(&marker) else { continue };
            if !meta.is_file() {
                continue;
            }
            let changed = meta.modified().ok().and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok()).map_or(0, |d| d.as_secs() as i64);
            if changed >= since {
                let id = session.file_name().to_string_lossy().into_owned();
                out.push(SessionFile { path: dir, session: id, changed, size: meta.len() });
            }
        }
    }
    out.sort_by_key(|f| std::cmp::Reverse(f.changed));
    if since > 0 {
        out.truncate(MAX_FILES);
    }
    out
}

pub fn read(dir: &Path, session: &str) -> Result<Option<Parsed>> {
    if dir.extension().is_some_and(|e| e == "sqlite") {
        return super::cursor::read(dir, session);
    }
    anyhow::ensure!(std::fs::symlink_metadata(dir)?.is_dir(), "not a folder");
    let mut out = Parsed::default();
    if let Ok(summary) = read::json_file(&dir.join("summary.json")) {
        let info = &summary["info"];
        out.id = if s(info, "id").is_empty() { s(&summary, "id") } else { s(info, "id") }.into();
        out.cwd = if s(info, "cwd").is_empty() { s(&summary, "cwd") } else { s(info, "cwd") }.into();
        out.title = [s(&summary, "generated_title"), s(&summary, "session_summary"), s(&summary, "title")].into_iter().find(|t| !t.trim().is_empty()).unwrap_or("").trim().into();
        out.model = s(&summary, "current_model_id").into();
        if !s(&summary, "parent_session_id").is_empty() {
            return Ok(None);
        }
        if !s(&summary, "session_summary").is_empty() {
            out.summarized(s(&summary, "session_summary").trim().into());
        }
    }
    if out.id.is_empty() {
        out.id = dir.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
    }
    if out.cwd.is_empty() {
        if let Some(group) = dir.parent() {
            if let Ok(cwd) = std::fs::read_to_string(group.join(".cwd")) {
                out.cwd = cwd.trim().into();
            }
        }
    }
    let log = if dir.join("updates.jsonl").is_file() { dir.join("updates.jsonl") } else { dir.join("chat_history.jsonl") };
    if log.is_file() {
        conversation(&mut out, &log)?;
    }
    Ok(Some(out))
}

fn conversation(out: &mut Parsed, path: &Path) -> Result<()> {
    let mut lines = read::lines(path)?;
    let mut user_buf = String::new();
    let mut agent_buf = String::new();
    while let Some(r) = lines.next()? {
        if r.get("role").is_some() {
            let user = s(&r, "role") == "user";
            let text = text_of(&r["content"]);
            if !text.is_empty() {
                out.end = if user { End::Open } else { End::Ended(Stop::Finished) };
                out.push(TurnText { user, text, at: s(&r, "timestamp").into() });
            }
            continue;
        }
        let update = r.pointer("/params/update").unwrap_or(&r);
        match s(update, "sessionUpdate") {
            "user_message_chunk" => {
                flush(out, false, &mut agent_buf);
                user_buf.push_str(&chunk(update));
                out.end = End::Open;
            }
            "agent_message_chunk" => {
                flush(out, true, &mut user_buf);
                agent_buf.push_str(&chunk(update));
            }
            "tool_call" => {
                flush(out, true, &mut user_buf);
                flush(out, false, &mut agent_buf);
                out.end = End::Open;
            }
            "turn_completed" | "agent_turn_complete" => {
                flush(out, true, &mut user_buf);
                flush(out, false, &mut agent_buf);
                out.end = End::Ended(Stop::Finished);
            }
            _ => {}
        }
    }
    flush(out, true, &mut user_buf);
    flush(out, false, &mut agent_buf);
    Ok(())
}

fn chunk(update: &Value) -> String {
    let content = &update["content"];
    let text = if content.is_string() { content.as_str().unwrap_or("").to_string() } else { s(content, "text").to_string() };
    text
}

fn flush(out: &mut Parsed, user: bool, buf: &mut String) {
    let text = buf.trim().to_string();
    buf.clear();
    if text.is_empty() {
        return;
    }
    if !user {
        out.end = End::Ended(Stop::Finished);
    }
    out.push(TurnText { user, text, at: String::new() });
}

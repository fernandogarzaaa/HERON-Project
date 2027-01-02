//! Grok Build keeps each session in its own folder: `summary.json` for the metadata, `updates.jsonl`
//! for the conversation. Subagent folders sit under `subagents/` and are left out.

use super::read::{self, s, text_of, End, Parsed};
use super::{SessionFile, Stop, TurnText, MAX_ENTRIES};
use anyhow::Result;
use serde_json::Value;
use std::path::{Path, PathBuf};

pub(super) fn inputs(dir: &Path) -> impl Iterator<Item = PathBuf> + '_ {
    ["updates.jsonl", "summary.json", "chat_history.jsonl"].into_iter()
        .map(|name| dir.join(name))
        .chain(dir.parent().map(|group| group.join(".cwd")))
}

pub fn sessions(root: &Path, since: i64, limited: &mut super::registry::Limited) -> Vec<SessionFile> {
    if super::guard::regular_file(root) && (root.file_name().is_some_and(|n| n == "data.sqlite") || root.extension().is_some_and(|e| e == "sqlite")) {
        return super::cursor::sessions(root, since, limited).unwrap_or_default();
    }
    let host = root.join("agent-host-daemon").join("data.sqlite");
    let mut out = if super::guard::regular_file(&host) { super::cursor::sessions(&host, since, limited).unwrap_or_default() } else { vec![] };
    let root = if super::guard::regular_dir(&root.join("sessions")) { root.join("sessions") } else { root.to_path_buf() };
    let mut left = MAX_ENTRIES;
    let Ok(groups) = std::fs::read_dir(&root) else { return out };
    for group in groups.flatten() {
        if left == 0 {
            limited.mark(super::registry::SCAN_LIMIT);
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
                limited.mark(super::registry::SCAN_LIMIT);
                break;
            }
            left -= 1;
            let Ok(kind) = session.file_type() else { continue };
            if !kind.is_dir() {
                continue;
            }
            let dir = session.path();
            let mut changed = 0;
            let mut size = 0u64;
            for name in ["updates.jsonl", "summary.json", "chat_history.jsonl"] {
                let marker = dir.join(name);
                if !super::guard::secret(&marker) {
                    if let Some((at, len)) = super::guard::stamp(&marker) {
                        changed = changed.max(at);
                        size = size.saturating_add(len);
                    }
                }
            }
            if changed == 0 {
                continue;
            }
            if changed >= since {
                let id = session.file_name().to_string_lossy().into_owned();
                out.push(SessionFile { path: dir, session: id, changed, size });
            }
        }
    }
    out
}

pub fn read(dir: &Path, session: &str) -> Result<Option<Parsed>> {
    if dir.extension().is_some_and(|e| e == "sqlite") {
        return super::cursor::read(dir, session);
    }
    anyhow::ensure!(super::guard::regular_dir(dir), "not a folder");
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
            if let Ok(cwd) = read::text_file(&group.join(".cwd")) {
                out.cwd = cwd.trim().into();
            }
        }
    }
    let log = if super::guard::regular_file(&dir.join("updates.jsonl")) { dir.join("updates.jsonl") } else { dir.join("chat_history.jsonl") };
    if super::guard::regular_file(&log) {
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
            let Some(user) = read::speaker(s(&r, "role")) else { continue };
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
    out.partial |= lines.partial;
    Ok(())
}

fn chunk(update: &Value) -> String {
    let content = &update["content"];
    match content {
        Value::String(text) => text.clone(),
        _ if matches!(s(content, "type"), "" | "text") => s(content, "text").to_string(),
        _ => String::new(),
    }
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

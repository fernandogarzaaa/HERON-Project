//! Muse Code keeps each session as `session.jsonl` under a day folder. A subagent's log sits in
//! `subagent/` and is left out.

use super::read::{self, s, End, Parsed};
use super::sqlite::{self, open};
use super::{SessionFile, Stop, TurnText};
use anyhow::Result;
use serde_json::Value;
use std::collections::HashMap;
use std::path::Path;

/// Sessions listed in `session-index.db`. The transcript itself stays in `session.jsonl`.
pub fn sessions_db(path: &Path, since: i64, limited: &mut super::registry::Limited) -> Result<Vec<SessionFile>> {
    let db = open(path)?;
    if !sqlite::has_table(&db, "sessions") {
        return Ok(vec![]);
    }
    let mut rows = db.prepare("SELECT * FROM sessions")?;
    let cols: Vec<String> = rows.column_names().map(|c| c.to_string()).collect();
    let id_at = cols.iter().position(|c| c == "id" || c == "session_id").unwrap_or(0);
    let time_at = cols.iter().position(|c| c.contains("updated") || c.contains("time"));
    let mut indexed = HashMap::new();
    let mut found = rows.query([])?;
    while let Some(row) = found.next()? {
        let id: String = row.get::<_, String>(id_at).or_else(|_| row.get::<_, i64>(id_at).map(|n| n.to_string())).unwrap_or_default();
        if id.is_empty() {
            continue;
        }
        let changed = time_at.and_then(|i| row.get::<_, i64>(i).ok()).map(|n| if n > 1_000_000_000_000 { n / 1000 } else { n }).unwrap_or(0);
        if changed >= since || changed == 0 {
            indexed.insert(id, changed);
        }
    }
    let root = path.parent().unwrap_or(path);
    let sessions = root.join("sessions");
    let mut out = vec![];
    if indexed.is_empty() || !super::guard::regular_dir(&sessions) {
        return Ok(out);
    }
    let mut stack = vec![(sessions, 0usize)];
    let mut left = super::MAX_ENTRIES;
    while let Some((dir, depth)) = stack.pop() {
        if indexed.is_empty() {
            break;
        }
        let Ok(entries) = std::fs::read_dir(&dir) else {
            limited.mark(super::registry::UNREADABLE);
            continue;
        };
        for entry in entries.flatten() {
            if left == 0 {
                limited.mark(super::registry::SCAN_LIMIT);
                return Ok(out);
            }
            left -= 1;
            let Ok(kind) = entry.file_type() else { continue };
            if super::guard::secret(&entry.path()) {
                continue;
            }
            if kind.is_dir() && entry.file_name() != "subagent" {
                if depth < super::guard::MAX_DEPTH {
                    stack.push((entry.path(), depth + 1));
                } else {
                    limited.mark(super::registry::SCAN_LIMIT);
                }
            } else if kind.is_file() && entry.file_name() == "session.jsonl" {
                let Some(id) = dir.file_name().and_then(|n| n.to_str()) else { continue };
                let Some(changed) = indexed.remove(id) else { continue };
                let Some((mtime, size)) = super::guard::stamp(&entry.path()) else { continue };
                let changed = if changed == 0 { mtime } else { changed };
                if changed >= since {
                    out.push(SessionFile { path: entry.path(), session: id.into(), changed, size });
                }
            }
        }
    }
    Ok(out)
}

pub fn read(path: &Path) -> Result<Option<Parsed>> {
    if path.components().any(|c| c.as_os_str() == "subagent") {
        return Ok(None);
    }
    let mut out = Parsed {
        id: path.parent().and_then(|p| p.file_name()).map(|n| n.to_string_lossy().into_owned()).unwrap_or_default(),
        transcript: dunce::canonicalize(path).ok(),
        ..Default::default()
    };
    let mut lines = read::lines(path)?;
    while let Some(r) = lines.next()? {
        if s(&r, "record_type") == "retained_frame" || r.get("children").is_some() {
            for child in r["children"].as_array().into_iter().flatten() {
                if let Ok(inner) = serde_json::from_str::<Value>(s(child, "record_json")) {
                    record(&mut out, &inner);
                }
            }
            continue;
        }
        record(&mut out, &r);
    }
    out.partial |= lines.partial;
    Ok(Some(out))
}

fn record(out: &mut Parsed, r: &Value) {
    let stream = &r["stream"];
    if s(stream, "kind") == "session" && out.id.is_empty() {
        out.id = s(stream, "id").into();
    }
    if s(stream, "kind") != "session" && !s(stream, "id").is_empty() && s(stream, "id") != out.id {
        return;
    }
    let payload = &r["payload"];
    let at = recorded(r["recorded_at"].as_i64());
    match s(r, "payload_type") {
        "runtime.session.metadata" => {
            if !s(payload, "workspace_root").is_empty() {
                out.cwd = s(payload, "workspace_root").into();
            }
        }
        "runtime.session.route_facts" => {
            if out.cwd.is_empty() && !s(payload, "cwd").is_empty() {
                out.cwd = s(payload, "cwd").into();
            }
        }
        "session.workspace_branch.observed" => {
            if out.cwd.is_empty() && !s(payload, "workspace_root").is_empty() {
                out.cwd = s(payload, "workspace_root").into();
            }
            if !s(payload, "branch").is_empty() {
                out.branch = s(payload, "branch").into();
            }
        }
        "session.name.changed" => {
            if !s(payload, "new_name").is_empty() {
                out.title = s(payload, "new_name").trim().into();
            }
        }
        "runtime.session" => event(out, payload, &at),
        _ => {}
    }
}

fn event(out: &mut Parsed, payload: &Value, at: &str) {
    if s(payload, "kind") != "run" {
        return;
    }
    let event = &payload["event"];
    match s(event, "kind") {
        "started" => {
            let prompt = s(event, "prompt").trim();
            if prompt.is_empty() {
                return;
            }
            out.end = End::Open;
            out.push(TurnText { user: true, text: prompt.into(), at: at.into() });
        }
        "assistant_message_committed" => {
            let text = s(event, "text").trim();
            out.end = End::Ended(Stop::Finished);
            if !text.is_empty() {
                out.push(TurnText { user: false, text: text.into(), at: at.into() });
            }
        }
        "assistant_tool_calls_committed" => {
            out.end = End::Open;
            for call in event["tool_calls"].as_array().into_iter().flatten() {
                if matches!(s(call, "name"), "write_file" | "edit_file") {
                    if let Ok(args) = serde_json::from_str::<Value>(s(call, "args")) {
                        out.file(s(&args, "path"));
                    }
                }
            }
        }
        "failed" | "error" => {
            let detail = crate::util::preview(s(event, "message"), 200);
            out.end = End::Ended(if super::read::limited(&detail, None) { Stop::Limited { resets_at: None, detail } } else { Stop::Failed { detail } });
        }
        "cancelled" | "interrupted" => out.end = End::Ended(Stop::Interrupted),
        _ => {}
    }
}

fn recorded(us: Option<i64>) -> String {
    us.and_then(chrono::DateTime::from_timestamp_micros).map(|t| t.to_rfc3339_opts(chrono::SecondsFormat::Secs, true)).unwrap_or_default()
}

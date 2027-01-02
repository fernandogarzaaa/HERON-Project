//! Qodo keeps each workspace's history as `~/.qodo/history/<sha>.json`, with threads and messages.

use super::read::{self, s, End, Parsed};
use super::{registry::Scan, SessionFile, Stop, TurnText, MAX_ENTRIES};
use anyhow::Result;
use std::collections::{HashMap, HashSet};
use std::path::Path;

pub(super) fn sessions(dir: &Path, since: i64, scan: &mut Scan) -> Vec<SessionFile> {
    let mut out = vec![];
    let Ok(entries) = std::fs::read_dir(dir) else { return out };
    let mut left = MAX_ENTRIES;
    for entry in entries.flatten() {
        if left == 0 {
            scan.limited.mark(super::registry::SCAN_LIMIT);
            break;
        }
        left -= 1;
        let Ok(kind) = entry.file_type() else { continue };
        if !kind.is_file() || entry.path().extension().is_none_or(|e| e != "json") {
            continue;
        }
        if super::guard::secret(&entry.path()) {
            continue;
        }
        let Ok(meta) = entry.metadata() else { continue };
        let Ok(doc) = scan.qodo(&entry.path(), meta.len()) else {
            scan.limited.mark(super::registry::UNREADABLE);
            continue;
        };
        let mut last_message = HashMap::<&str, i64>::new();
        for message in doc["messages"].as_array().into_iter().flatten() {
            if read::speaker(s(message, "role")).is_none() {
                continue;
            }
            if let Some(at) = read::activity(message) {
                let last = last_message.entry(thread_id(message)).or_insert(0);
                *last = (*last).max(at);
            }
        }
        let mut ids = HashSet::new();
        let mut ambiguous = false;
        for thread in doc["threads"].as_array().into_iter().flatten() {
            let raw = s(thread, "id");
            let id = read::safe_id(raw);
            if id.is_empty() || !ids.insert(id.clone()) {
                ambiguous = true;
                continue;
            }
            let changed = read::activity(thread).unwrap_or(0).max(last_message.get(raw).copied().unwrap_or(0));
            if changed == 0 || changed >= since {
                out.push(SessionFile { path: entry.path(), session: id, changed, size: meta.len() });
            }
        }
        scan.limited.mark_if(ambiguous, super::registry::AMBIGUOUS);
    }
    out
}

fn thread_id(message: &serde_json::Value) -> &str {
    let id = s(message, "threadID");
    if id.is_empty() { s(message, "threadId") } else { id }
}

pub fn read(doc: &serde_json::Value, id: &str) -> Result<Option<Parsed>> {
    let thread = doc["threads"].as_array().into_iter().flatten().find(|t| read::safe_id(s(t, "id")) == id);
    let Some(thread) = thread else { return Ok(None) };
    let mut out = Parsed {
        id: id.into(),
        cwd: Path::new(s(thread, "focusedFile")).parent().map(|p| p.to_string_lossy().into_owned()).unwrap_or_default(),
        branch: s(&thread["git"], "branch").into(),
        ..Default::default()
    };
    for m in doc["messages"].as_array().into_iter().flatten() {
        if thread_id(m) != s(thread, "id") {
            continue;
        }
        let Some(user) = read::speaker(s(m, "role")) else { continue };
        let text = [s(m, "userInput"), s(m, "content"), s(m, "text")].into_iter().find(|t| !t.trim().is_empty()).unwrap_or("").trim();
        if text.is_empty() {
            continue;
        }
        out.end = if user { End::Open } else { End::Ended(Stop::Finished) };
        out.push(TurnText { user, text: text.into(), at: String::new() });
    }
    Ok(Some(out))
}

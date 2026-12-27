//! Qodo keeps each workspace's history as `~/.qodo/history/<sha>.json`, with threads and messages.

use super::read::{self, s, End, Parsed};
use super::{SessionFile, Stop, TurnText, MAX_ENTRIES, MAX_FILES};
use anyhow::Result;
use std::path::Path;

pub fn sessions(dir: &Path, since: i64) -> Vec<SessionFile> {
    let mut out = vec![];
    let Ok(entries) = std::fs::read_dir(dir) else { return out };
    let mut left = MAX_ENTRIES;
    for entry in entries.flatten() {
        if left == 0 {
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
        let changed = meta.modified().ok().and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok()).map_or(0, |d| d.as_secs() as i64);
        if changed < since {
            continue;
        }
        let Ok(doc) = read::json_file(&entry.path()) else { continue };
        for thread in doc["threads"].as_array().into_iter().flatten() {
            let id = read::safe_id(s(thread, "id"));
            if !id.is_empty() {
                out.push(SessionFile { path: entry.path(), session: id, changed, size: meta.len() });
            }
        }
    }
    out.sort_by_key(|f| std::cmp::Reverse(f.changed));
    if since > 0 {
        out.truncate(MAX_FILES);
    }
    out
}

pub fn read(path: &Path, id: &str) -> Result<Option<Parsed>> {
    let doc = read::json_file(path)?;
    let thread = doc["threads"].as_array().into_iter().flatten().find(|t| read::safe_id(s(t, "id")) == id);
    let Some(thread) = thread else { return Ok(None) };
    let mut out = Parsed {
        id: id.into(),
        cwd: Path::new(s(thread, "focusedFile")).parent().map(|p| p.to_string_lossy().into_owned()).unwrap_or_default(),
        branch: s(&thread["git"], "branch").into(),
        ..Default::default()
    };
    for m in doc["messages"].as_array().into_iter().flatten() {
        if read::safe_id(s(m, "threadID")) != id && s(m, "threadId") != s(thread, "id") {
            continue;
        }
        let user = matches!(s(m, "role"), "user" | "human");
        let text = [s(m, "userInput"), s(m, "content"), s(m, "text")].into_iter().find(|t| !t.trim().is_empty()).unwrap_or("").trim();
        if text.is_empty() {
            continue;
        }
        out.end = if user { End::Open } else { End::Ended(Stop::Finished) };
        out.push(TurnText { user, text: text.into(), at: String::new() });
    }
    Ok(Some(out))
}

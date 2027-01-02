//! OpenCode and Kilo Code keep every session in one SQLite database. A 1.x store uses `session`,
//! `message` and `part`. A 2.0 store uses `session_v2` and `session_message`. Kilo Code also writes
//! `storage/session_diff/ses_*.json` beside the database.
//!
//! While a provider is busy or its limit is reached, both keep trying and write nothing down, so such
//! a session looks like an open turn.

use super::read::{self, limited, s, End, Parsed};
use super::sqlite::{self, open};
use super::{registry::PROBE_FILES, SessionFile, Stop, TurnText, MAX_ENTRIES};
use anyhow::Result;
use rusqlite::OptionalExtension;
use serde_json::Value;
use std::path::Path;

/// The owner's sessions changed since `since`, newest first. Subagents' and archived ones are left out.
pub fn sessions(path: &Path, since: i64, limited: &mut super::registry::Limited) -> Result<Vec<SessionFile>> {
    if path.is_dir() {
        return Ok(diff_files(path, since, limited));
    }
    let db = open(path)?;
    let mut out = vec![];
    if sqlite::has_table(&db, "session_v2") {
        out.extend(list_v2(&db, path, since)?);
    }
    if sqlite::has_table(&db, "session") {
        for file in list_v1(&db, path, since)? {
            if !out.iter().any(|o| o.session == file.session) {
                out.push(file);
            }
        }
    }
    if let Some(storage) = path.parent().map(|p| p.join("storage").join("session_diff")) {
        for file in diff_files(&storage, since, limited) {
            if !out.iter().any(|o| o.session == file.session) {
                out.push(file);
            }
        }
    }
    Ok(out)
}

fn list_v1(db: &rusqlite::Connection, path: &Path, since: i64) -> Result<Vec<SessionFile>> {
    let mut rows = db.prepare(
        "WITH recent AS (
            SELECT session_id, max(time_updated) AS latest FROM message
            WHERE time_updated >= ?1 GROUP BY session_id
         )
         SELECT s.id, max(s.time_updated, coalesce(recent.latest, 0)) AS changed
         FROM session s LEFT JOIN recent ON recent.session_id = s.id
         WHERE s.parent_id IS NULL AND s.time_archived IS NULL AND (s.time_updated >= ?1 OR recent.latest IS NOT NULL)
         ORDER BY changed DESC, s.id LIMIT ?2",
    )?;
    let most = if since > 0 { PROBE_FILES as i64 } else { -1 };
    let found = rows.query_map((since * 1000, most), |r| Ok((r.get::<_, String>(0)?, r.get::<_, i64>(1)?)))?;
    found.map(|r| r.map(|(id, ms)| SessionFile { path: path.to_path_buf(), session: id, changed: ms / 1000, size: ms.max(0) as u64 }).map_err(Into::into)).collect()
}

fn list_v2(db: &rusqlite::Connection, path: &Path, since: i64) -> Result<Vec<SessionFile>> {
    let mut rows = db.prepare(
        "WITH recent AS (
            SELECT session_id, max(time_updated) AS latest FROM session_message
            WHERE time_updated >= ?1 GROUP BY session_id
         )
         SELECT s.id, max(s.time_updated, coalesce(recent.latest, 0)) AS changed
         FROM session_v2 s LEFT JOIN recent ON recent.session_id = s.id
         WHERE s.parent_id IS NULL AND s.time_archived IS NULL AND (s.time_updated >= ?1 OR recent.latest IS NOT NULL)
         ORDER BY changed DESC, s.id LIMIT ?2",
    )?;
    let most = if since > 0 { PROBE_FILES as i64 } else { -1 };
    let found = rows.query_map((since * 1000, most), |r| Ok((r.get::<_, String>(0)?, r.get::<_, i64>(1)?)))?;
    found.map(|r| r.map(|(id, ms)| SessionFile { path: path.to_path_buf(), session: id, changed: ms / 1000, size: ms.max(0) as u64 }).map_err(Into::into)).collect()
}

fn diff_files(dir: &Path, since: i64, limited: &mut super::registry::Limited) -> Vec<SessionFile> {
    let mut out = vec![];
    let Ok(entries) = std::fs::read_dir(dir) else { return out };
    let mut left = MAX_ENTRIES;
    for entry in entries.flatten() {
        if left == 0 {
            limited.mark(super::registry::SCAN_LIMIT);
            break;
        }
        left -= 1;
        let Ok(kind) = entry.file_type() else { continue };
        if !kind.is_file() || super::guard::secret(&entry.path()) {
            continue;
        }
        let name = entry.file_name().to_string_lossy().into_owned();
        let Some(id) = name.strip_prefix("ses_").and_then(|n| n.strip_suffix(".json")) else { continue };
        let Ok(meta) = entry.metadata() else { continue };
        let changed = meta.modified().ok().and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok()).map_or(0, |d| d.as_secs() as i64);
        if changed >= since {
            out.push(SessionFile { path: entry.path(), session: format!("ses_{id}"), changed, size: meta.len() });
        }
    }
    out
}

/// One session. None when it is gone.
pub fn read(path: &Path, id: &str) -> Result<Option<Parsed>> {
    if path.extension().is_some_and(|e| e == "json") {
        return diff_only(path, id);
    }
    let db = open(path)?;
    let mut out = if sqlite::has_table(&db, "session_v2") {
        read_v2(&db, id)?
    } else {
        None
    };
    if out.as_ref().is_none_or(|p| p.first_request.is_none() && p.turns.is_empty()) && sqlite::has_table(&db, "session") {
        out = read_v1(&db, id)?;
    }
    if let Some(parsed) = out.as_mut() {
        apply_diff(path, id, parsed);
    }
    Ok(out)
}

fn read_v1(db: &rusqlite::Connection, id: &str) -> Result<Option<Parsed>> {
    let row = db.query_row("SELECT directory, title, revert FROM session WHERE id = ?1", [id], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?, r.get::<_, Option<String>>(2)?))).optional()?;
    let Some((cwd, title, revert)) = row else { return Ok(None) };
    let mut out = Parsed { id: id.into(), cwd, ..Default::default() };
    if !title.starts_with("New session - ") {
        out.title = title;
    }
    let revert: Value = revert.and_then(|r| serde_json::from_str(&r).ok()).unwrap_or_default();
    let (undone, undone_part) = (s(&revert, "messageID"), s(&revert, "partID"));

    let mut messages = db.prepare("SELECT id, data FROM message WHERE session_id = ?1 ORDER BY id")?;
    let mut parts = db.prepare(
        "SELECT id, json_extract(data, '$.type'), json_extract(data, '$.text'), json_extract(data, '$.synthetic') IS 1 OR json_extract(data, '$.ignored') IS 1,
                json_extract(data, '$.files'), json_extract(data, '$.tool'), json_extract(data, '$.state.status'), json_extract(data, '$.state.input.filePath')
         FROM part WHERE message_id = ?1 AND json_valid(data) ORDER BY id",
    )?;
    let mut rows = messages.query([id])?;
    while let Some(row) = rows.next()? {
        let (message, data): (String, String) = (row.get(0)?, row.get(1)?);
        if !undone.is_empty() && (message.as_str() > undone || message == undone && undone_part.is_empty()) {
            break;
        }
        let Ok(data) = serde_json::from_str::<Value>(&data) else { continue };
        let user = match s(&data, "role") {
            "user" => true,
            "assistant" => false,
            _ => continue,
        };
        let mut text = vec![];
        let mut found = parts.query([&message])?;
        while let Some(p) = found.next()? {
            if message == undone && p.get::<_, String>(0)?.as_str() >= undone_part {
                break;
            }
            let get = |i: usize| p.get::<_, Option<String>>(i).ok().flatten().unwrap_or_default();
            match get(1).as_str() {
                "text" if !p.get::<_, bool>(3)? => text.push(get(2).trim().to_string()),
                "patch" => serde_json::from_str::<Vec<String>>(&get(4)).unwrap_or_default().iter().for_each(|f| out.file(f)),
                "tool" if matches!(get(5).as_str(), "write" | "edit" | "multiedit") && get(6) == "completed" && !get(7).is_empty() => {
                    let file = Path::new(&out.cwd).join(get(7));
                    out.file(&file.to_string_lossy());
                }
                _ => {}
            }
        }
        text.retain(|t| !t.is_empty());
        let turn = TurnText { user, text: text.join("\n"), at: super::read::time(data["time"]["created"].as_i64()) };
        if data["summary"] == true {
            out.end = End::Ended(Stop::Finished);
            out.summarized(turn.text);
            continue;
        }
        if !user && !s(&data, "modelID").is_empty() {
            out.model = s(&data, "modelID").into();
            out.vendor = s(&data, "providerID").into();
        }
        out.end = if user { End::Open } else { end(&data) };
        if !turn.text.is_empty() {
            out.push(turn);
        }
    }
    Ok(Some(out))
}

fn read_v2(db: &rusqlite::Connection, id: &str) -> Result<Option<Parsed>> {
    let row = db.query_row("SELECT directory, title, revert, model FROM session_v2 WHERE id = ?1", [id], |r| {
        Ok((r.get::<_, String>(0)?, r.get::<_, Option<String>>(1)?, r.get::<_, Option<String>>(2)?, r.get::<_, Option<String>>(3)?))
    }).optional()?;
    let Some((cwd, title, revert, model)) = row else { return Ok(None) };
    let mut out = Parsed { id: id.into(), cwd, title: title.unwrap_or_default(), ..Default::default() };
    if out.title.starts_with("New session - ") {
        out.title.clear();
    }
    if let Some(model) = model.and_then(|m| serde_json::from_str::<Value>(&m).ok()) {
        out.model = s(&model, "id").into();
        out.vendor = s(&model, "providerID").into();
    }
    let revert: Value = revert.and_then(|r| serde_json::from_str(&r).ok()).unwrap_or_default();
    let undone = s(&revert, "messageID");
    if !sqlite::has_table(db, "session_message") {
        return Ok(Some(out));
    }
    let mut messages = db.prepare("SELECT type, data, id FROM session_message WHERE session_id = ?1 ORDER BY seq")?;
    let mut rows = messages.query([id])?;
    while let Some(row) = rows.next()? {
        if !undone.is_empty() && row.get::<_, String>(2)? == undone {
            break;
        }
        let (kind, data): (String, String) = (row.get(0)?, row.get(1)?);
        let Ok(data) = serde_json::from_str::<Value>(&data) else { continue };
        match kind.as_str() {
            "user" => {
                let text = s(&data, "text").trim();
                out.end = End::Open;
                if !text.is_empty() {
                    out.push(TurnText { user: true, text: text.into(), at: read::time(data["time"]["created"].as_i64()) });
                }
            }
            "assistant" => {
                let mut text = vec![];
                for part in data["content"].as_array().into_iter().flatten() {
                    match s(part, "type") {
                        "text" => text.push(s(part, "text").trim().to_string()),
                        "tool" if matches!(s(part, "name"), "write" | "edit" | "patch") && s(&part["state"], "status") == "completed" => {
                            let input = &part["state"]["input"];
                            let file = if s(input, "path").is_empty() { s(input, "filePath") } else { s(input, "path") };
                            if !file.is_empty() {
                                out.file(&Path::new(&out.cwd).join(file).to_string_lossy());
                            }
                        }
                        _ => {}
                    }
                }
                text.retain(|t| !t.is_empty());
                out.end = end(&data);
                if !text.is_empty() {
                    out.push(TurnText { user: false, text: text.join("\n"), at: read::time(data["time"]["created"].as_i64()) });
                }
            }
            "compaction" => out.summarized(s(&data, "text").trim().into()),
            _ => {}
        }
    }
    Ok(Some(out))
}

fn apply_diff(db_path: &Path, id: &str, out: &mut Parsed) {
    let Some(dir) = db_path.parent() else { return };
    let path = dir.join("storage").join("session_diff").join(format!("{id}.json"));
    let path = if super::guard::regular_file(&path) { path } else { dir.join("storage").join("session_diff").join(format!("ses_{}.json", id.strip_prefix("ses_").unwrap_or(id))) };
    if super::guard::secret(&path) {
        return;
    }
    let Ok(doc) = read::json_file(&path) else { return };
    for item in doc.as_array().into_iter().flatten() {
        out.file(s(item, "file"));
    }
}

fn diff_only(path: &Path, id: &str) -> Result<Option<Parsed>> {
    let doc = read::json_file(path)?;
    let mut out = Parsed { id: id.into(), title: format!("Session {id}"), ..Default::default() };
    for item in doc.as_array().into_iter().flatten() {
        out.file(s(item, "file"));
    }
    if out.files.is_empty() {
        return Ok(None);
    }
    out.summarized(format!("Changed files: {}", out.files.join(", ")));
    Ok(Some(out))
}

fn end(message: &Value) -> End {
    let error = &message["error"];
    if error.is_object() {
        return End::Ended(match s(error, "name") {
            "MessageAbortedError" => Stop::Interrupted,
            "ContentFilterError" => Stop::Refused,
            name => {
                let data = &error["data"];
                let said = if s(data, "message").is_empty() { name } else { s(data, "message") };
                let detail = crate::util::preview(said, 200);
                if limited(said, data["statusCode"].as_u64()) {
                    let wait = data["responseHeaders"]["retry-after"].as_str().and_then(|w| w.trim().parse::<i64>().ok());
                    let at = message["time"]["completed"].as_i64().or(message["time"]["created"].as_i64());
                    Stop::Limited { resets_at: at.zip(wait).map(|(at, wait)| (at / 1000).saturating_add(wait)), detail }
                } else {
                    Stop::Failed { detail }
                }
            }
        });
    }
    match s(message, "finish") {
        "" | "tool-calls" | "unknown" => End::Open,
        "content-filter" => End::Ended(Stop::Refused),
        _ => End::Ended(Stop::Finished),
    }
}

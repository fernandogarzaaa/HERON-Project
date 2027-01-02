//! Cline keeps a session in two files, `<id>/<id>.messages.json` and `<id>/<id>.json`: what was said,
//! and how the run stands. Checked against what Cline 3.0.77 writes.

use super::read::{limited, s, text_of, End, Parsed};
use super::sqlite::{self, open};
use super::{registry::Scan, SessionFile, Stop, TurnText};
use anyhow::Result;
use std::path::Path;

/// Sessions listed in `~/.cline/data/db/sessions.db`. Subagents are left out.
pub(super) fn sessions_db(path: &Path, since: i64, scan: &mut Scan) -> Result<Vec<SessionFile>> {
    let db = open(path)?;
    if !sqlite::has_table(&db, "sessions") {
        return Ok(vec![]);
    }
    let mut rows = db.prepare("SELECT session_id, CAST(updated_at AS TEXT), is_subagent, parent_session_id, messages_path FROM sessions")?;
    let mut out = vec![];
    let found = rows.query_map([], |r| {
        Ok((
            r.get::<_, String>(0)?,
            r.get::<_, String>(1).unwrap_or_default(),
            r.get::<_, i64>(2).unwrap_or(0),
            r.get::<_, Option<String>>(3)?,
            r.get::<_, Option<String>>(4)?,
        ))
    })?;
    let logs = scan.cline_logs.entry(path.to_owned()).or_default();
    for row in found {
        let Ok((id, updated, subagent, parent, messages)) = row else {
            scan.limited.mark(super::registry::UNREADABLE);
            continue;
        };
        if subagent != 0 || parent.is_some_and(|p| !p.is_empty()) {
            continue;
        }
        let changed = super::read::timestamp(&updated).unwrap_or(0);
        if changed == 0 || changed >= since {
            if let Some(log) = messages_file(path, &id, messages) {
                logs.insert(id.clone(), log);
            }
            out.push(SessionFile { path: path.to_path_buf(), session: id, changed, size: changed.max(0) as u64 });
        }
    }
    Ok(out)
}

fn messages_file(path: &Path, id: &str, messages: Option<String>) -> Option<std::path::PathBuf> {
    messages.filter(|p| !p.is_empty()).map(std::path::PathBuf::from).or_else(|| {
        path.parent().and_then(Path::parent).map(|root| root.join("sessions").join(id).join(format!("{id}.messages.json")))
    }).filter(|p| !super::guard::secret(p))
}

pub(super) fn read_db(path: &Path, id: &str, scan: &mut Scan) -> Result<Option<Parsed>> {
    let db = open(path)?;
    let row = db.query_row(
        "SELECT messages_path, cwd, model, provider, prompt, status, interactive, is_subagent FROM sessions WHERE session_id = ?1",
        [id],
        |r| Ok((r.get::<_, Option<String>>(0)?, r.get::<_, String>(1).unwrap_or_default(), r.get::<_, String>(2).unwrap_or_default(), r.get::<_, String>(3).unwrap_or_default(), r.get::<_, Option<String>>(4)?, r.get::<_, String>(5).unwrap_or_default(), r.get::<_, i64>(6).unwrap_or(1), r.get::<_, i64>(7).unwrap_or(0))),
    );
    let Ok((messages, cwd, model, provider, prompt, status, interactive, sub)) = row else { return Ok(None) };
    if sub != 0 {
        return Ok(None);
    }
    if let Some(file) = messages_file(path, id, messages).filter(|p| super::guard::regular_file(p)) {
        if let Some(mut parsed) = read(&file, scan)? {
            if parsed.cwd.is_empty() {
                parsed.cwd = cwd;
            }
            return Ok(Some(parsed));
        }
    }
    let mut out = Parsed { id: id.into(), cwd, model, vendor: provider, ..Default::default() };
    if let Some(prompt) = prompt.filter(|p| !p.trim().is_empty()) {
        if !scan.reserve(prompt.len() as u64) {
            return Ok(None);
        }
        out.push(TurnText { user: true, text: typed(prompt.trim()), at: String::new() });
        out.end = match status.as_str() {
            "completed" => End::Ended(Stop::Finished),
            "failed" | "cancelled" | "interrupted" if interactive == 0 => End::Ended(Stop::Interrupted),
            _ => End::Open,
        };
    }
    Ok(Some(out))
}

/// `path` is the file with the messages. None for a subagent's.
pub(super) fn metadata_path(path: &Path) -> std::path::PathBuf {
    let name = path.to_string_lossy();
    std::path::PathBuf::from(format!("{}.json", name.strip_suffix(".messages.json").unwrap_or(&name)))
}

pub(super) fn read(path: &Path, scan: &mut Scan) -> Result<Option<Parsed>> {
    if path.extension().is_some_and(|e| e == "db") {
        anyhow::bail!("use read_db");
    }
    let metadata = metadata_path(path);
    if scan.searching() {
        for input in [path, metadata.as_path()] {
            let Some((_, size)) = super::guard::stamp(input) else {
                scan.limited.mark(super::registry::UNREADABLE);
                return Ok(None);
            };
            if !scan.reserve(size) {
                return Ok(None);
            }
        }
    }
    let said = super::read::json_file(path)?;
    if !matches!(s(&said, "agent"), "" | "lead") {
        return Ok(None);
    }
    let run = super::read::json_file(&metadata)?;
    let mut out = Parsed {
        id: s(&run, "session_id").into(),
        transcript: dunce::canonicalize(path).ok(),
        title: s(&run["metadata"], "title").trim().into(),
        cwd: s(&run, "cwd").into(),
        branch: s(&run["metadata"]["git"], "branch").into(),
        model: s(&run, "model").into(),
        vendor: s(&run, "provider").into(),
        ..Default::default()
    };
    for m in said["messages"].as_array().into_iter().flatten() {
        let about = &m["metadata"];
        let text = text_of(&m["content"]);
        let at = super::read::time(m["ts"].as_i64());
        if s(about, "kind") == "compaction_summary" {
            out.summarized(if s(about, "summary").is_empty() { text } else { s(about, "summary").trim().into() });
            continue;
        }
        match (s(m, "role"), s(about, "displayRole")) {
            // Cline's own report of an error, never sent to the model.
            (_, "error") => {
                let detail = crate::util::preview(&text, 200);
                out.end = End::Ended(if limited(&text, None) { Stop::Limited { resets_at: None, detail } } else { Stop::Failed { detail } });
            }
            (_, "system" | "status") => {}
            ("user", _) => {
                // A request, or a tool's result: the model has not answered yet. Cline's own reminders
                // to the model are neither.
                if text.starts_with("[SYSTEM]") {
                    continue;
                }
                out.end = End::Open;
                let text = typed(&text);
                if !text.is_empty() {
                    out.push(TurnText { user: true, text, at });
                }
            }
            ("assistant", _) => {
                let mut text = text;
                let mut calls = false;
                for call in m["content"].as_array().into_iter().flatten().filter(|b| s(b, "type") == "tool_use") {
                    calls = true;
                    match s(call, "name") {
                        "editor" | "write_to_file" | "replace_in_file" => {
                            let file = Path::new(&out.cwd).join(s(&call["input"], "path"));
                            out.file(&file.to_string_lossy());
                        }
                        // A run without anyone watching gives its answer through a tool.
                        "submit_and_exit" if !scan.searching() && text.is_empty() => text = s(&call["input"], "summary").trim().into(),
                        _ => {}
                    }
                }
                out.end = if calls { End::Open } else { End::Ended(Stop::Finished) };
                if !text.is_empty() {
                    out.push(TurnText { user: false, text, at });
                }
            }
            _ => {}
        }
    }
    // Stopped before its first message was written: the request is only in the other file.
    let request = s(&run, "prompt").trim();
    if out.first_request.is_none() && !request.is_empty() {
        out.push(TurnText { user: true, text: typed(request), at: s(&run, "started_at").into() });
        if out.end == End::Empty {
            out.end = End::Open;
        }
    }
    // An error Cline reported says more than the state of the run.
    if !matches!(out.end, End::Empty | End::Ended(Stop::Limited { .. } | Stop::Failed { .. })) {
        match s(&run, "status") {
            "completed" => out.end = End::Ended(Stop::Finished),
            // Closing the window after an answer cancels the run too, and leaves nothing undone. A run
            // without a window ends only when its work does.
            "failed" | "cancelled" | "interrupted" if out.end == End::Open || run["interactive"] == false => out.end = End::Ended(Stop::Interrupted),
            _ => {}
        }
    }
    Ok(Some(out))
}

/// What the owner typed. Cline wraps it in a tag that names the mode it was sent in.
fn typed(text: &str) -> String {
    let inside = text.split_once("<user_input").and_then(|(_, rest)| rest.split_once('>')).and_then(|(_, rest)| rest.rsplit_once("</user_input>"));
    inside.map_or(text, |(t, _)| t).trim().to_string()
}

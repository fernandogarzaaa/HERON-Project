//! Gemini CLI keeps each session under `~/.gemini/tmp/<project>/chats/`. Current versions write
//! JSON Lines; older ones wrote one JSON document. Subagent sessions are left out.

use super::read::{self, limited, parts, s, End, Parsed};
use super::{Stop, TurnText};
use anyhow::Result;
use serde_json::Value;
use std::path::Path;

pub fn read(path: &Path) -> Result<Option<Parsed>> {
    if path.extension().is_some_and(|e| e == "json") {
        return json_doc(path);
    }
    jsonl(path)
}

fn json_doc(path: &Path) -> Result<Option<Parsed>> {
    let doc = read::json_file(path)?;
    if s(&doc, "kind") == "subagent" {
        return Ok(None);
    }
    let mut out = start(&doc, path);
    for m in doc["messages"].as_array().into_iter().flatten() {
        message(&mut out, m);
    }
    Ok(Some(out))
}

fn jsonl(path: &Path) -> Result<Option<Parsed>> {
    let mut lines = read::lines(path)?;
    let mut out = Parsed::default();
    let mut started = false;
    while let Some(r) = lines.next()? {
        if !started {
            if s(&r, "kind") == "subagent" {
                return Ok(None);
            }
            out = start(&r, path);
            started = true;
            if r.get("id").is_none() {
                continue;
            }
        }
        if let Some(set) = r.get("$set") {
            if !s(set, "summary").is_empty() {
                out.summarized(s(set, "summary").trim().into());
            }
            continue;
        }
        if r.get("$rewindTo").is_some() || r.get("$patch").is_some() {
            continue;
        }
        message(&mut out, &r);
    }
    out.partial |= lines.partial;
    Ok(Some(out))
}

fn start(doc: &Value, path: &Path) -> Parsed {
    let mut out = Parsed { id: s(doc, "sessionId").into(), title: s(doc, "summary").trim().into(), ..Default::default() };
    if let Some(root) = path.parent().and_then(Path::parent).map(|p| p.join(".project_root")) {
        if let Ok(cwd) = read::text_file(&root) {
            out.cwd = cwd.trim().into();
        }
    }
    out
}

fn message(out: &mut Parsed, m: &Value) {
    let kind = s(m, "type");
    let text = {
        let display = parts(&m["displayContent"]);
        if display.is_empty() { parts(&m["content"]) } else { display }
    };
    let at = s(m, "timestamp").to_string();
    match kind {
        "user" => {
            out.end = End::Open;
            if !text.is_empty() {
                out.push(TurnText { user: true, text, at });
            }
        }
        "gemini" | "model" => {
            if !s(m, "model").is_empty() {
                out.model = s(m, "model").into();
                out.vendor = "google".into();
            }
            for call in m["toolCalls"].as_array().into_iter().flatten() {
                let args = &call["args"];
                let file = if s(args, "file_path").is_empty() { s(args, "path") } else { s(args, "file_path") };
                if matches!(s(call, "name"), "write_file" | "replace" | "edit_file") {
                    out.file(file);
                }
            }
            out.end = End::Ended(Stop::Finished);
            if !text.is_empty() {
                out.push(TurnText { user: false, text, at });
            }
        }
        "error" => {
            let detail = crate::util::preview(&text, 200);
            out.end = End::Ended(if limited(&text, None) { Stop::Limited { resets_at: None, detail } } else { Stop::Failed { detail } });
        }
        _ => {}
    }
}

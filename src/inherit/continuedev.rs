//! Continue keeps each session as `<id>.json` under `~/.continue/sessions`. `sessions.json` is the
//! index, not a session.

use super::read::{self, s, text_of, End, Parsed};
use super::{Stop, TurnText};
use anyhow::Result;
use std::path::Path;

pub fn read(path: &Path) -> Result<Option<Parsed>> {
    if path.file_name().is_some_and(|n| n == "sessions.json") {
        return Ok(None);
    }
    let doc = read::json_file(path)?;
    let mut out = Parsed {
        id: {
            let id = s(&doc, "sessionId");
            if id.is_empty() { path.file_stem().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default() } else { id.into() }
        },
        title: s(&doc, "title").trim().into(),
        cwd: s(&doc, "workspaceDirectory").into(),
        model: s(&doc, "chatModelTitle").into(),
        ..Default::default()
    };
    for item in doc["history"].as_array().into_iter().flatten() {
        let message = &item["message"];
        let user = match s(message, "role") {
            "user" => true,
            "assistant" => false,
            _ => continue,
        };
        let text = text_of(&message["content"]);
        if text.is_empty() {
            continue;
        }
        out.end = if user { End::Open } else { End::Ended(Stop::Finished) };
        out.push(TurnText { user, text, at: String::new() });
    }
    Ok(Some(out))
}

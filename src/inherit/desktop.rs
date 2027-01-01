//! Claude Desktop keeps Code-tab session records as `local_<uuid>.json`. Files named `deleted_` are
//! left out. The transcript itself lives with Claude Code; this reader takes the Desktop record.

use super::read::{self, s, End, Parsed};
use super::{Stop, TurnText};
use anyhow::Result;
use std::path::Path;

pub fn read(path: &Path) -> Result<Option<Parsed>> {
    let name = path.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
    if name.starts_with("deleted_") || !name.starts_with("local_") {
        return Ok(None);
    }
    let doc = read::json_file(path)?;
    let id = {
        let raw = s(&doc, "sessionId");
        let raw = if raw.is_empty() { name.strip_suffix(".json").unwrap_or(&name) } else { raw };
        raw.replace('.', "_")
    };
    let mut out = Parsed {
        id,
        title: s(&doc, "title").trim().into(),
        cwd: if s(&doc, "cwd").is_empty() { s(&doc, "originCwd").into() } else { s(&doc, "cwd").into() },
        model: s(&doc, "model").into(),
        vendor: "anthropic".into(),
        ..Default::default()
    };
    if let Some(first) = doc.get("initialMessage").and_then(|v| v.as_str()).map(str::trim).filter(|t| !t.is_empty()) {
        out.push(TurnText { user: true, text: first.into(), at: String::new() });
    }
    for item in doc["messages"].as_array().into_iter().flatten() {
        let Some(user) = read::speaker(s(item, "role")) else { continue };
        let text = s(item, "text");
        let text = if text.is_empty() { s(item, "content") } else { text };
        if text.trim().is_empty() {
            continue;
        }
        out.end = if user { End::Open } else { End::Ended(Stop::Finished) };
        out.push(TurnText { user, text: text.trim().into(), at: String::new() });
    }
    if out.first_request.is_none() && !out.title.is_empty() {
        out.summarized(out.title.clone());
    }
    if doc["isArchived"] == true && out.end == End::Empty {
        out.end = End::Ended(Stop::Finished);
    }
    if out.end == End::Empty && out.first_request.is_some() {
        out.end = End::Ended(Stop::Finished);
    }
    Ok(Some(out))
}

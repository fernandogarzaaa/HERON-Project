//! Axiom's owner journal: one JSON Lines file per day under `~/.axiom/journal`. Read only.

use super::read::{self, s, End, Parsed};
use super::{Stop, TurnText};
use anyhow::Result;
use std::path::Path;

pub fn read(path: &Path) -> Result<Option<Parsed>> {
    let id = path.file_stem().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
    let mut out = Parsed { id: read::safe_id(&id), title: format!("Journal {id}"), ..Default::default() };
    let mut lines = read::lines(path)?;
    while let Some(r) = lines.next()? {
        let user = match (s(&r, "role"), s(&r, "kind")) {
            ("", "note") => true,
            (role, "" | "note" | "message") => {
                let Some(user) = read::speaker(role) else { continue };
                user
            }
            _ => continue,
        };
        let text = [s(&r, "text"), s(&r, "content"), s(&r, "body"), s(&r, "note")].into_iter().find(|t| !t.trim().is_empty()).unwrap_or("").trim();
        if text.is_empty() {
            continue;
        }
        if !s(&r, "cwd").is_empty() {
            out.cwd = s(&r, "cwd").into();
        }
        out.end = if user { End::Open } else { End::Ended(Stop::Finished) };
        out.push(TurnText { user: user || out.first_request.is_none(), text: text.into(), at: s(&r, "at").into() });
    }
    if out.first_request.is_none() && !out.turns.is_empty() {
        out.summarized(out.turns.iter().map(|t| t.text.as_str()).collect::<Vec<_>>().join("\n"));
    }
    out.partial |= lines.partial;
    Ok(Some(out))
}

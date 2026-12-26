//! The session-reader registry. Each format names one reader; listing and reading go through it.
//! A missing folder or a file the reader does not know is skipped, never treated as an error of
//! the whole pass.

use super::directive::{Format, Source};
use super::read::{self, Parsed};
use super::SessionFile;
use anyhow::Result;
use std::path::Path;

/// Every format the directive may name.
#[cfg(test)]
pub const ALL: &[Format] = &[
    Format::Codex,
    Format::Claude,
    Format::Desktop,
    Format::OpenCode,
    Format::Cline,
    Format::Cursor,
    Format::Grok,
    Format::Muse,
    Format::Copilot,
    Format::T3,
    Format::Qodo,
    Format::Axiom,
    Format::Gemini,
    Format::Aider,
    Format::Windsurf,
    Format::Continue,
    Format::Zed,
];

/// Session files (or database rows) changed since `since`, newest first.
pub fn sessions(source: &Source, format: Format, since: i64) -> Vec<SessionFile> {
    let mut out = vec![];
    for path in &source.sessions {
        match format {
            Format::OpenCode => out.extend(super::opencode::sessions(path, since).unwrap_or_default()),
            Format::Zed => out.extend(super::zed::sessions(path, since).unwrap_or_default()),
            Format::Grok => out.extend(super::grok::sessions(path, since)),
            Format::Aider => out.extend(super::aider::sessions(path, since)),
            Format::T3 => out.extend(super::t3::sessions(path, since).unwrap_or_default()),
            Format::Qodo => out.extend(super::qodo::sessions(path, since)),
            Format::Copilot if path.extension().is_some_and(|e| e == "db") => out.extend(super::copilot::sessions(path, since).unwrap_or_default()),
            Format::Cline if path.extension().is_some_and(|e| e == "db") => out.extend(super::cline::sessions_db(path, since).unwrap_or_default()),
            Format::Muse if path.extension().is_some_and(|e| e == "db") => out.extend(super::muse::sessions_db(path, since).unwrap_or_default()),
            Format::Cursor if path.is_file() || path.join("globalStorage").is_dir() || path.join("workspaceStorage").is_dir() => {
                out.extend(super::cursor::sessions(path, since).unwrap_or_default());
            }
            Format::Codex | Format::Claude | Format::Desktop | Format::Cline | Format::Cursor | Format::Muse | Format::Copilot | Format::Axiom | Format::Gemini | Format::Windsurf | Format::Continue => {
                out.extend(super::walk(path, source, since));
            }
        }
    }
    out.retain(|f| !secret(&f.path));
    out.sort_by_key(|f| std::cmp::Reverse(f.changed));
    if since > 0 {
        out.truncate(super::MAX_FILES);
    }
    out
}

/// One session. None when it is not one the owner had.
pub fn read(file: &SessionFile, format: Format) -> Result<Option<Parsed>> {
    if secret(&file.path) {
        return Ok(None);
    }
    let found = match format {
        Format::Codex | Format::Claude => return read::jsonl(&file.path, format),
        Format::Desktop => super::desktop::read(&file.path)?,
        Format::OpenCode => super::opencode::read(&file.path, &file.session)?,
        Format::Cline if file.path.extension().is_some_and(|e| e == "db") => super::cline::read_db(&file.path, &file.session)?,
        Format::Cline => super::cline::read(&file.path)?,
        Format::Cursor => super::cursor::read(&file.path, &file.session)?,
        Format::Grok => super::grok::read(&file.path, &file.session)?,
        Format::Muse if file.path.extension().is_some_and(|e| e == "db") => super::muse::read_db(&file.path, &file.session)?,
        Format::Muse => super::muse::read(&file.path)?,
        Format::Copilot => super::copilot::read(&file.path, &file.session)?,
        Format::T3 => super::t3::read(&file.path, &file.session)?,
        Format::Qodo => super::qodo::read(&file.path, &file.session)?,
        Format::Axiom => super::axiom::read(&file.path)?,
        Format::Gemini => super::gemini::read(&file.path)?,
        Format::Aider => super::aider::read(&file.path, &file.session)?,
        Format::Windsurf => super::windsurf::read(&file.path)?,
        Format::Continue => super::continuedev::read(&file.path)?,
        Format::Zed => super::zed::read(&file.path, &file.session)?,
    };
    read::finish(found)
}

/// Files that hold keys, tokens or environment secrets are never opened.
fn secret(path: &Path) -> bool {
    path.components().any(|c| {
        let name = c.as_os_str().to_string_lossy().to_ascii_lowercase();
        name == ".env" || name.starts_with(".env.") || name.ends_with(".key") || name.contains("credential") || name == "auth.json" || name == "oauth.json" || name.ends_with(".pem") || name == "id_rsa" || name == "id_ed25519"
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_format_is_registered() {
        assert_eq!(ALL.len(), 17);
        for format in ALL {
            let _ = format.provider("");
        }
    }
}

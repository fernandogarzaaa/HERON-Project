//! The session-reader registry. Each format names one reader; listing and reading go through it.
//! A missing folder or a file the reader does not know is skipped, never treated as an error of
//! the whole pass.

use super::directive::{Format, Source};
use super::read::{self, Parsed};
use super::SessionFile;
use anyhow::Result;
use std::collections::HashMap;
use std::path::{Path, PathBuf};

pub(super) const PROBE_FILES: usize = super::MAX_FILES + 1;
const MAX_DOCUMENT: u64 = 16 * 1024 * 1024;

pub(super) const SCAN_LIMIT: &str = "The scan stopped at its size limit, so older sessions may be missing.";
pub(super) const UNREADABLE: &str = "Some session files or folders could not be read.";
pub(super) const SKIPPED_LINK: &str = "A session folder is a link, which Heron does not follow.";
pub(super) const NO_TIME: &str = "Some sessions have no recorded time, so Heron could not tell whether they are recent.";
pub(super) const INCOMPLETE: &str = "Some session files were cut off or only partly readable.";
pub(super) const AMBIGUOUS: &str = "Some sessions could not be told apart.";

/// Whether a scan left sessions out, and why.
#[derive(Debug, Default, Clone)]
pub(crate) struct Limited {
    pub on: bool,
    pub reasons: Vec<&'static str>,
}

impl Limited {
    pub fn mark(&mut self, why: &'static str) {
        self.on = true;
        if !self.reasons.contains(&why) {
            self.reasons.push(why);
        }
    }

    pub fn mark_if(&mut self, cond: bool, why: &'static str) {
        if cond {
            self.mark(why);
        }
    }

    /// Takes the flag and keeps the reasons.
    pub fn take_flag(&mut self) -> bool {
        std::mem::take(&mut self.on)
    }
}

#[derive(Default)]
pub(super) struct Scan {
    pub limited: Limited,
    remaining: Option<u64>,
    batch: Option<Batch>,
    pub(super) cline_logs: HashMap<PathBuf, HashMap<String, PathBuf>>,
}

enum Batch {
    Aider(PathBuf, Vec<super::aider::Chat>),
    Qodo(PathBuf, serde_json::Value),
}

impl Scan {
    pub fn bounded() -> Self {
        Self { remaining: Some(64 * 1024 * 1024), ..Self::default() }
    }

    pub fn searching(&self) -> bool {
        self.remaining.is_some()
    }

    pub fn reserve(&mut self, bytes: u64) -> bool {
        let Some(remaining) = &mut self.remaining else { return true };
        if bytes > MAX_DOCUMENT || bytes > *remaining {
            self.limited.mark(SCAN_LIMIT);
            return false;
        }
        *remaining -= bytes;
        true
    }

    pub fn aider(&mut self, path: &Path, size: u64) -> Result<&[super::aider::Chat]> {
        if !matches!(&self.batch, Some(Batch::Aider(p, _)) if p == path) {
            anyhow::ensure!(self.reserve(size), "history scan limit");
            self.batch = Some(Batch::Aider(path.into(), super::aider::blocks(path)?));
        }
        let Some(Batch::Aider(_, blocks)) = &self.batch else { unreachable!() };
        Ok(blocks)
    }

    pub fn qodo(&mut self, path: &Path, size: u64) -> Result<&serde_json::Value> {
        if !matches!(&self.batch, Some(Batch::Qodo(p, _)) if p == path) {
            anyhow::ensure!(self.reserve(size), "history scan limit");
            self.batch = Some(Batch::Qodo(path.into(), read::json_file(path)?));
        }
        let Some(Batch::Qodo(_, doc)) = &self.batch else { unreachable!() };
        Ok(doc)
    }
}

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
pub(super) fn sessions(source: &Source, format: Format, since: i64, scan: &mut Scan) -> Vec<SessionFile> {
    let mut out = vec![];
    for path in &source.sessions {
        if super::guard::secret(path) {
            continue;
        }
        match std::fs::symlink_metadata(path) {
            Ok(meta) if meta.is_symlink() => {
                scan.limited.mark(SKIPPED_LINK);
                continue;
            }
            Err(e) => {
                scan.limited.mark_if(e.kind() != std::io::ErrorKind::NotFound, UNREADABLE);
                continue;
            }
            _ => {}
        }
        let files = match format {
            Format::OpenCode => super::opencode::sessions(path, since, &mut scan.limited),
            Format::Zed => super::zed::sessions(path, since),
            Format::Grok => Ok(super::grok::sessions(path, since, &mut scan.limited)),
            Format::Aider => super::aider::sessions(path, since, scan),
            Format::T3 => super::t3::sessions(path, since),
            Format::Qodo => Ok(super::qodo::sessions(path, since, scan)),
            Format::Copilot if path.extension().is_some_and(|e| e == "db") => super::copilot::sessions(path, since),
            Format::Cline if path.extension().is_some_and(|e| e == "db") => super::cline::sessions_db(path, since, scan),
            Format::Muse if path.extension().is_some_and(|e| e == "db") => super::muse::sessions_db(path, since, &mut scan.limited),
            Format::Cursor if path.is_file() || path.join("globalStorage").is_dir() || path.join("workspaceStorage").is_dir() => {
                super::cursor::sessions(path, since, &mut scan.limited)
            }
            Format::Codex | Format::Claude | Format::Desktop | Format::Cline | Format::Cursor | Format::Muse | Format::Copilot | Format::Axiom | Format::Gemini | Format::Windsurf | Format::Continue => {
                Ok(super::walk(path, source, since, &mut scan.limited))
            }
        };
        match files {
            Ok(files) => out.extend(files),
            Err(_) => scan.limited.mark(UNREADABLE),
        }
    }
    out.retain(|f| {
        if super::guard::secret(&f.path) {
            return false;
        }
        scan.limited.mark_if(since > 0 && f.changed == 0, NO_TIME);
        since == 0 || f.changed >= since
    });
    out.sort_by_key(|f| std::cmp::Reverse(f.changed));
    if since > 0 && out.len() > super::MAX_FILES {
        scan.limited.mark(SCAN_LIMIT);
        out.truncate(super::MAX_FILES);
    }
    out
}

/// One session. None when it is not one the owner had.
pub(super) fn read(file: &SessionFile, format: Format, scan: &mut Scan) -> Result<Option<Parsed>> {
    if super::guard::secret(&file.path) {
        return Ok(None);
    }
    if scan.remaining == Some(0) && !matches!(format, Format::Aider | Format::Qodo) {
        scan.limited.mark(SCAN_LIMIT);
        return Ok(None);
    }
    if matches!(format, Format::Codex | Format::Claude) {
        let budget = scan.remaining.map(|left| left.min(MAX_DOCUMENT));
        let mut input = read::lines_with_limit(&file.path, budget)?;
        let parsed = read::jsonl(&mut input, format);
        if let Some(remaining) = &mut scan.remaining {
            *remaining = remaining.saturating_sub(input.consumed());
        }
        scan.limited.mark_if(input.partial, INCOMPLETE);
        return parsed;
    }
    let database = file.is_database();
    if !database && !matches!(format, Format::Aider | Format::Qodo | Format::Cline) && !scan.reserve(file.size) {
        return Ok(None);
    }
    let found = match format {
        Format::Codex | Format::Claude => unreachable!(),
        Format::Desktop => super::desktop::read(&file.path)?,
        Format::OpenCode => super::opencode::read(&file.path, &file.session)?,
        Format::Cline if file.path.extension().is_some_and(|e| e == "db") => super::cline::read_db(&file.path, &file.session, scan)?,
        Format::Cline => super::cline::read(&file.path, scan)?,
        Format::Cursor => super::cursor::read(&file.path, &file.session)?,
        Format::Grok => super::grok::read(&file.path, &file.session)?,
        Format::Muse => super::muse::read(&file.path)?,
        Format::Copilot => super::copilot::read(&file.path, &file.session)?,
        Format::T3 => super::t3::read(&file.path, &file.session)?,
        Format::Qodo => super::qodo::read(scan.qodo(&file.path, file.size)?, &file.session)?,
        Format::Axiom => super::axiom::read(&file.path)?,
        Format::Gemini => super::gemini::read(&file.path)?,
        Format::Aider => super::aider::read(&file.path, &file.session, scan.aider(&file.path, file.size)?)?,
        Format::Windsurf => super::windsurf::read(&file.path)?,
        Format::Continue => super::continuedev::read(&file.path)?,
        Format::Zed => super::zed::read(&file.path, &file.session)?,
    };
    if database && format != Format::Cline {
        if let Some(parsed) = &found {
            let bytes = parsed.turns.iter().map(|turn| turn.text.len() as u64).sum();
            if !scan.reserve(bytes) {
                return Ok(None);
            }
        }
    }
    let incomplete = found.as_ref().is_some_and(|p| p.partial);
    let finished = read::finish(found)?;
    scan.limited.mark_if(incomplete && finished.is_none(), INCOMPLETE);
    Ok(finished)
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

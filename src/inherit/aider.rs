//! Aider appends every session to one Markdown file, usually `.aider.chat.history.md` in the
//! project. Heron looks only in the folders the directive names, never across the rest of the disk.

use super::read::{safe_id, End, Parsed};
use super::{SessionFile, Stop, TurnText, MAX_FILES};
use anyhow::Result;
use sha2::{Digest, Sha256};
use std::path::Path;

const NAME: &str = ".aider.chat.history.md";
const START: &str = "# aider chat started at ";

pub fn sessions(root: &Path, since: i64) -> Vec<SessionFile> {
    let mut files = vec![];
    if root.is_file() && root.file_name().is_some_and(|n| n == NAME) {
        files.push(root.to_path_buf());
    } else if let Ok(entries) = std::fs::read_dir(root) {
        for entry in entries.flatten() {
            let Ok(kind) = entry.file_type() else { continue };
            if kind.is_file() && entry.file_name() == NAME {
                files.push(entry.path());
            }
        }
        let nested = root.join(NAME);
        if nested.is_file() {
            files.push(nested);
        }
    }
    let mut out = vec![];
    for path in files {
        let Ok(meta) = std::fs::symlink_metadata(&path) else { continue };
        if !meta.is_file() {
            continue;
        }
        let changed = meta.modified().ok().and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok()).map_or(0, |d| d.as_secs() as i64);
        if changed < since {
            continue;
        }
        let Ok(text) = std::fs::read_to_string(&path) else { continue };
        for (i, _) in starts(&text) {
            out.push(SessionFile { path: path.clone(), session: id_of(&path, i), changed, size: meta.len() });
        }
    }
    out.sort_by_key(|f| std::cmp::Reverse(f.changed));
    if since > 0 {
        out.truncate(MAX_FILES);
    }
    out
}

pub fn read(path: &Path, session: &str) -> Result<Option<Parsed>> {
    anyhow::ensure!(std::fs::symlink_metadata(path)?.is_file(), "not a file");
    let text = std::fs::read_to_string(path)?;
    let blocks = starts(&text);
    let Some((_, body)) = blocks.iter().find(|(i, _)| id_of(path, *i) == session) else { return Ok(None) };
    let mut out = Parsed { id: session.into(), cwd: path.parent().map(|p| p.to_string_lossy().into_owned()).unwrap_or_default(), ..Default::default() };
    let mut user = false;
    let mut buf = String::new();
    for line in body.lines() {
        if let Some(rest) = line.strip_prefix("#### ") {
            flush(&mut out, user, &mut buf);
            user = true;
            buf.push_str(rest);
            buf.push('\n');
            out.end = End::Open;
            continue;
        }
        if line.starts_with("> ") {
            continue;
        }
        if user && !buf.is_empty() && line.trim().is_empty() {
            flush(&mut out, true, &mut buf);
            user = false;
            continue;
        }
        buf.push_str(line);
        buf.push('\n');
    }
    flush(&mut out, user, &mut buf);
    if matches!(out.end, End::Open) && out.turns.back().is_some_and(|t| !t.user) {
        out.end = End::Ended(Stop::Finished);
    }
    Ok(Some(out))
}

fn starts(text: &str) -> Vec<(usize, String)> {
    let mut out = vec![];
    let mut current: Option<(usize, String)> = None;
    for (i, line) in text.lines().enumerate() {
        if line.starts_with(START) {
            if let Some(prev) = current.take() {
                out.push(prev);
            }
            current = Some((i, String::new()));
        } else if let Some((_, body)) = current.as_mut() {
            body.push_str(line);
            body.push('\n');
        }
    }
    if let Some(prev) = current {
        out.push(prev);
    }
    out
}

fn id_of(path: &Path, line: usize) -> String {
    let mut hash = Sha256::new();
    hash.update(path.to_string_lossy().as_bytes());
    hash.update(line.to_string().as_bytes());
    safe_id(&format!("a{:x}", hash.finalize())[..17])
}

fn flush(out: &mut Parsed, user: bool, buf: &mut String) {
    let text = buf.trim().to_string();
    buf.clear();
    if text.is_empty() {
        return;
    }
    if !user {
        out.end = End::Ended(Stop::Finished);
    }
    out.push(TurnText { user, text, at: String::new() });
}

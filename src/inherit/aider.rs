//! Aider appends every session to one Markdown file, usually `.aider.chat.history.md` in the
//! project. Heron looks only in the folders the directive names, never across the rest of the disk.

use super::read::{safe_id, End, Parsed};
use super::{registry::Scan, SessionFile, Stop, TurnText};
use anyhow::Result;
use sha2::{Digest, Sha256};
use std::path::Path;

const NAME: &str = ".aider.chat.history.md";
const START: &str = "# aider chat started at ";

pub(super) struct Chat {
    id: String,
    started: i64,
    body: String,
}

pub(super) fn sessions(root: &Path, since: i64, scan: &mut Scan) -> Result<Vec<SessionFile>> {
    let path = if root.file_name().is_some_and(|n| n == NAME) { root.to_path_buf() } else { root.join(NAME) };
    let Some((_, size)) = super::guard::stamp(&path) else { return Ok(vec![]) };
    let mut chats: Vec<_> = scan.aider(&path, size)?.iter().rev()
        .filter(|chat| chat.started == 0 || chat.started >= since)
        .collect();
    if since > 0 {
        chats.sort_by_key(|chat| std::cmp::Reverse(chat.started));
        chats.truncate(super::registry::PROBE_FILES);
    }
    Ok(chats.into_iter().map(|chat| SessionFile {
        path: path.clone(), session: chat.id.clone(), changed: chat.started, size,
    }).collect())
}

pub(super) fn read(path: &Path, session: &str, blocks: &[Chat]) -> Result<Option<Parsed>> {
    let Some(chat) = blocks.iter().rev().find(|chat| chat.id == session) else { return Ok(None) };
    let mut out = Parsed { id: session.into(), cwd: path.parent().map(|p| p.to_string_lossy().into_owned()).unwrap_or_default(), ..Default::default() };
    let mut user = false;
    let mut buf = String::new();
    for line in chat.body.lines() {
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

pub(super) fn blocks(path: &Path) -> Result<Vec<Chat>> {
    let text = super::read::text_file(path)?;
    let mut out = vec![];
    for (i, line) in text.lines().enumerate() {
        if let Some(raw) = line.strip_prefix(START) {
            let started = chrono::NaiveDateTime::parse_from_str(raw.trim(), "%Y-%m-%d %H:%M:%S%.f")
                .ok().and_then(|t| t.and_local_timezone(chrono::Local).earliest())
                .map(|t| t.timestamp()).or_else(|| super::read::timestamp(raw)).unwrap_or(0);
            out.push(Chat { id: id_of(path, i), started, body: String::new() });
        } else if let Some(chat) = out.last_mut() {
            chat.body.push_str(line);
            chat.body.push('\n');
        }
    }
    Ok(out)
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

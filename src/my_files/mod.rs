//! Ask my files: answers from the owner's own documents, showing where each one came from.
//!
//! The owner picks folders. Every file in them that Heron can read becomes passages in an index on
//! this computer ([`index`]); files that look like they hold secrets are left out whole
//! ([`secrets`]). An agent gets passages through `search_knowledge` and `read_my_file`, each with a
//! mark such as `[f3]`. When its reply is shown, [`cite`] turns the marks into numbered sources.
//!
//! Indexing sends nothing anywhere. The passages an agent reads go to the model it runs on.
//! See docs/designs/ask-my-files.md.

pub mod cite;
pub mod extract;
pub mod index;
pub mod passages;
pub mod secrets;
pub mod sync;

pub use cite::{cited, plain, Source};
pub use index::Index;

use crate::config::Config;
use crate::store::Store;
use anyhow::{bail, Result};

/// The source name, as the settings, the learned facts and `search_knowledge` have it.
pub const SOURCE: &str = "documents";
/// The tool that reads on in a file.
pub const READ_TOOL: &str = "read_my_file";

/// Where the marks stand, kept in `heron.db`: a conversation outlives the index, which can be made
/// again, and a mark in it must never come to name another file.
const MARKS: &str = "files_marks";

/// The most text one `read_my_file` call returns, in characters.
const READ_CHARS: usize = 12_000;
/// The most passages of one file in a search, while other files have something too.
const PER_FILE: usize = 3;

/// What a search or a read gives the agent: its passages, each with a mark this conversation can cite.
pub fn search(store: &Store, cfg: &Config, session: &str, query: &str, limit: usize) -> Result<Option<String>> {
    let Some(mut index) = Index::existing(&cfg.home)? else { return Ok(None) };
    // A passage is used only while its file still says it. One more look is enough: what changed is
    // now read, and what is gone has been dropped.
    let mut offline = std::collections::HashSet::new();
    let mut refreshes = 0;
    loop {
        let mut counts = std::collections::HashMap::<String, usize>::new();
        let mut stale = std::collections::HashSet::new();
        let mut spare = vec![];
        let mut kept = index.search_if(query, Some(&cfg.sources.folders), limit, |hit| {
            let full = counts.get(&hit.path).copied().unwrap_or(0) >= PER_FILE;
            if offline.contains(&hit.folder) || stale.contains(&hit.path) || (full && spare.len() == limit) {
                return Ok(false);
            }
            if !sync::available(cfg, &index, hit) {
                let root = std::path::Path::new(&hit.folder);
                if !dunce::canonicalize(root).is_ok_and(|real| real.is_dir() && index.is_target(root, &real).unwrap_or(false)) {
                    offline.insert(hit.folder.clone());
                } else if stale.len() < limit.saturating_mul(6) {
                    stale.insert(hit.path.clone());
                }
                return Ok(false);
            }
            if full {
                spare.push(hit.clone());
                return Ok(false);
            }
            *counts.entry(hit.path.clone()).or_default() += 1;
            Ok(true)
        })?;
        if refreshes < 2 && !stale.is_empty() && sync::refresh(store, cfg, &mut index, stale.iter().map(String::as_str))? {
            refreshes += 1;
            continue;
        }
        kept.extend(spare.into_iter().take(limit - kept.len()));
        if kept.is_empty() {
            return Ok(None);
        }
        let mut out = show(store, &mut index, session, &kept)?;
        let mut names: Vec<&str> = vec![];
        for hit in &kept {
            if !names.contains(&hit.name.as_str()) && index.is_in_part(&hit.path)? {
                names.push(&hit.name);
            }
        }
        for name in names {
            out.push_str(&format!("\n---\n{} is too long to read whole. Heron knows only its first part.", cite::unmarked(name)));
        }
        return Ok(Some(out));
    }
}

#[derive(Default, serde::Serialize, serde::Deserialize)]
struct Marks {
    /// The index the marks are in.
    index: i64,
    /// Marks from an earlier index go up to here.
    after: i64,
    last: i64,
}

/// Marks in this index start after the ones an earlier index gave out.
fn marks_start(store: &Store, index: &Index) -> Result<i64> {
    let made = index.made()?;
    let saved: Option<Marks> = store.kv_read(MARKS)?.map(|raw| serde_json::from_str(&raw)).transpose()?;
    Ok(saved.map_or(0, |m| if m.index == made { m.after } else { m.last }))
}

fn note_marks(store: &Store, index: &Index, after: i64) -> Result<()> {
    let (made, last) = (index.made()?, index.last_mark()?.max(after));
    let known: Marks = store.kv_read(MARKS)?.map(|raw| serde_json::from_str(&raw)).transpose()?.unwrap_or_default();
    if known.index != made || known.last < last {
        store.kv_update(MARKS, |raw| {
            let old: Marks = raw.and_then(|raw| serde_json::from_str(&raw).ok()).unwrap_or_default();
            serde_json::json!({"index": made, "after": after, "last": last.max(old.last)}).to_string()
        })?;
    }
    Ok(())
}

fn show(store: &Store, index: &mut Index, session: &str, hits: &[index::Hit]) -> Result<String> {
    let mut out = vec![];
    let after = marks_start(store, index)?;
    for hit in hits {
        let mark = index.mark(session, hit, after)?;
        out.push(format!("[f{mark}] {}\n{}", cite::unmarked(&hit.label()), cite::unmarked(&hit.text)));
    }
    note_marks(store, index, after)?;
    Ok(out.join("\n---\n"))
}

/// Read on in one file: from a passage the conversation has a mark for, or from the start of a file
/// named by `file`.
pub fn read(store: &Store, cfg: &Config, session: &str, file: &str, from: Option<usize>) -> Result<String> {
    let nothing = "There is no such file in the user's chosen folders. Search with `search_knowledge` first, and use a mark or a file name from what it returns.";
    let Some(mut index) = Index::existing(&cfg.home)? else { bail!("{nothing}") };
    let asked = file.trim().trim_matches(['[', ']']);
    let marked = asked.strip_prefix(['f', 'F']).and_then(|n| n.parse::<i64>().ok());
    let (path, start) = match marked.map(|n| index.marked(session, n)).transpose()?.flatten() {
        Some(at) => (at.path, at.number),
        None => {
            let named = |part: &str| index.files_named_if(part, 20, |folder, path| sync::current_document(cfg, &index, folder, path).is_some());
            let mut names = named(asked)?;
            match names.len() {
                0 => bail!("{nothing}"),
                1 => (names.remove(0).0, 0),
                _ => {
                    let mut list = vec![];
                    for (path, name) in &names {
                        let alone = !names.iter().any(|(other, same)| other != path && same.eq_ignore_ascii_case(name));
                        // In two folders under the same name: as much of the path as names this one only.
                        let path = path.replace('\\', "/");
                        let mut label = name.as_str();
                        while !alone && label.len() < path.len() {
                            let up = path[..path.len() - label.len()].trim_end_matches('/');
                            label = &path[up.rfind('/').map_or(0, |i| i + 1)..];
                            if named(label)?.len() == 1 {
                                break;
                            }
                        }
                        list.push(format!("- {}", cite::unmarked(label)));
                    }
                    return Ok(format!("Several files match. Give more of the name:\n{}", list.join("\n")));
                }
            }
        }
    };
    sync::refresh(store, cfg, &mut index, [path.as_str()].into_iter())?;
    let start = from.map_or(start, |n| n.saturating_sub(1));
    let (hits, total) = index.passages_from(&path, start, 60)?;
    if hits.is_empty() {
        bail!("There is nothing there to read. The file has {total} passages.");
    }
    let mut room = READ_CHARS;
    let fits = hits.iter().take_while(|h| { let ok = room > 0; room = room.saturating_sub(h.text.len()); ok }).count();
    let Some(stamp) = sync::current_document(cfg, &index, &hits[0].folder, &path) else {
        bail!("Heron can't open that file right now.");
    };
    for hit in &hits[..fits] {
        if !index.matches_passage(hit, &stamp)? {
            bail!("That file changed. Search again to read its current contents.");
        }
    }
    let end = start + fits;
    let text = show(store, &mut index, session, &hits[..fits])?;
    let rest = if end < total { format!("To read on, call `{READ_TOOL}` with the same file and from: {}.", end + 1) } else if index.is_in_part(&path)? { "That is the last part Heron has. The file goes on, but it is too long to read whole.".into() } else { "That is the end of the file.".into() };
    Ok(format!("Passages {}–{end} of {total}. {rest}\n\n{text}", start + 1))
}

/// Forget what a conversation was shown, when it is deleted.
pub fn forget_session(home: &std::path::Path, session: &str) {
    if let Ok(Some(index)) = Index::existing(home) {
        let _ = index.forget_session(session);
    }
}

#[cfg(test)]
mod tests;

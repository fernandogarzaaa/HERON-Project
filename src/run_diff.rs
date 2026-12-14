//! What one run did to each file, as a line diff, for the owner's review.
//!
//! Nothing new is recorded for this. A run's `write_file` and `edit_file` calls are already filed
//! under the run (see [`crate::run_undo`]), and each checkpoint keeps the file as it was before the
//! write plus the hash of what the write left. The "before" side is the run's first checkpoint for a
//! path. The "after" side is what its last write left: the next checkpoint's saved copy when a later
//! write followed, or the file on disk when its hash still matches. When neither is available (the
//! file was edited again and no copy of the run's version exists), the diff says so instead of
//! guessing.
//!
//! This is read only. It never writes, restores or audits anything; the owner reads it from
//! `GET /api/runs/{id}/diff` and the Mac Runs screen.

use crate::store::Store;
use anyhow::Result;
use serde_json::{json, Value};

/// A side bigger than this is not compared line by line.
pub const MAX_BYTES: usize = 512 * 1024;
/// At most this many diff lines are returned per file.
pub const MAX_DIFF_LINES: usize = 2_000;
/// Lines of unchanged text kept around each change.
const CONTEXT: usize = 3;
/// The line comparison is quadratic: past this many line pairs, it is skipped.
const MAX_CELLS: usize = 4_000_000;

/// The diff of one file.
#[derive(Debug, Clone, PartialEq)]
pub struct FileDiff {
    pub path: String,
    /// `created`, `changed`, `deleted` or `unchanged`.
    pub status: &'static str,
    /// Unified-style lines: `@@ …`, ` context`, `-old`, `+new`. Empty when there is nothing to show.
    pub lines: Vec<String>,
    pub added: usize,
    pub removed: usize,
    /// More lines than [`MAX_DIFF_LINES`] changed.
    pub truncated: bool,
    /// Why the diff could not be shown in full (binary, too large, the run's version is gone).
    pub note: Option<String>,
}

impl FileDiff {
    pub fn json(&self) -> Value {
        json!({
            "path": self.path,
            "status": self.status,
            "lines": self.lines,
            "added": self.added,
            "removed": self.removed,
            "truncated": self.truncated,
            "note": self.note,
        })
    }
}

/// The files `run_id` wrote, in the order it first wrote them. `None` when no file write was recorded
/// for this run.
pub fn run_diff(store: &Store, run_id: &str) -> Result<Option<Vec<FileDiff>>> {
    let Some(ids) = crate::run_undo::recorded_checkpoints(store, run_id)? else {
        return Ok(None);
    };
    // Group the run's checkpoints by path, keeping the order of the first write.
    let mut paths: Vec<(String, Vec<i64>)> = Vec::new();
    for (id, path) in ids {
        match paths.iter_mut().find(|(p, _)| *p == path) {
            Some((_, list)) => list.push(id),
            None => paths.push((path, vec![id])),
        }
    }
    let mut out = Vec::with_capacity(paths.len());
    for (path, mut ids) in paths {
        ids.sort_unstable();
        out.push(file_diff(store, &path, &ids)?);
    }
    Ok(Some(out))
}

fn gone(path: &str, why: &str) -> FileDiff {
    FileDiff { path: path.to_string(), status: "changed", lines: vec![], added: 0, removed: 0, truncated: false, note: Some(why.to_string()) }
}

fn file_diff(store: &Store, path: &str, ids: &[i64]) -> Result<FileDiff> {
    let (Some(first), Some(last)) = (ids.first(), ids.last()) else {
        return Ok(gone(path, "No write was recorded for this file."));
    };
    let Some(first) = store.saved_file(*first)? else {
        return Ok(gone(path, "The saved copy from before this run is gone (it was undone or cleaned up)."));
    };
    let Some(last) = store.saved_file(*last)? else {
        return Ok(gone(path, "The saved copy of this run's last write is gone (it was undone or cleaned up)."));
    };
    let before = first.prev.clone();
    let after = after_content(store, path, &last)?;
    let after = match after {
        After::Known(bytes) => bytes,
        After::Unknown => {
            let mut d = gone(path, "This file was changed again after the run, and no copy of the run's version was kept. The undo still works from the copy taken before the run.");
            d.status = if before.is_none() { "created" } else { "changed" };
            return Ok(d);
        }
    };
    Ok(compare(path, before.as_deref(), after.as_deref()))
}

enum After {
    /// What the run left: `None` means the file did not exist.
    Known(Option<Vec<u8>>),
    Unknown,
}

/// What the run's last write left behind.
fn after_content(store: &Store, path: &str, last: &crate::store::SavedFile) -> Result<After> {
    let Some(want) = last.after_hash.as_deref() else {
        return Ok(After::Unknown);
    };
    // A later write (by this run or another) saved the file as it was before it: that is our "after".
    for later in store.later_checkpoint_ids(path, last.id)? {
        if let Some(next) = store.saved_file(later)? {
            if next.prev_hash == want {
                return Ok(After::Known(next.prev));
            }
            break;
        }
    }
    match std::fs::read(path) {
        Ok(bytes) if crate::util::sha256_hex(&bytes) == want => Ok(After::Known(Some(bytes))),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound && want == "absent" => Ok(After::Known(None)),
        _ => Ok(After::Unknown),
    }
}

/// Compare two versions of a file. `None` is a file that does not exist.
pub fn compare(path: &str, before: Option<&[u8]>, after: Option<&[u8]>) -> FileDiff {
    let status = match (before, after) {
        (None, Some(_)) => "created",
        (Some(_), None) => "deleted",
        (Some(a), Some(b)) if a == b => "unchanged",
        _ => "changed",
    };
    let mut d = FileDiff { path: path.to_string(), status, lines: vec![], added: 0, removed: 0, truncated: false, note: None };
    if status == "unchanged" {
        return d;
    }
    let (a, b) = (before.unwrap_or_default(), after.unwrap_or_default());
    if a.len() > MAX_BYTES || b.len() > MAX_BYTES {
        d.note = Some(format!("Too large to compare line by line ({} → {} bytes).", a.len(), b.len()));
        return d;
    }
    let (Ok(a), Ok(b)) = (std::str::from_utf8(a), std::str::from_utf8(b)) else {
        d.note = Some(format!("Not text, so it is not shown line by line ({} → {} bytes).", a.len(), b.len()));
        return d;
    };
    let old: Vec<&str> = a.lines().collect();
    let new: Vec<&str> = b.lines().collect();
    let Some(ops) = line_ops(&old, &new) else {
        d.note = Some(format!("Too many lines to compare ({} → {} lines).", old.len(), new.len()));
        return d;
    };
    d.added = ops.iter().filter(|o| matches!(o, Op::Add(_))).count();
    d.removed = ops.iter().filter(|o| matches!(o, Op::Remove(_))).count();
    let (lines, truncated) = hunks(&ops, &old, &new);
    d.lines = lines;
    d.truncated = truncated;
    d
}

#[derive(Debug, Clone, Copy, PartialEq)]
enum Op {
    Same(usize, usize),
    Remove(usize),
    Add(usize),
}

/// The shortest edit between two lists of lines (longest common subsequence). `None` when the lists
/// are too long to compare.
fn line_ops(old: &[&str], new: &[&str]) -> Option<Vec<Op>> {
    // Common head and tail are matched first, so a small edit in a long file stays cheap.
    let head = old.iter().zip(new).take_while(|(a, b)| a == b).count();
    let tail = old[head..].iter().rev().zip(new[head..].iter().rev()).take_while(|(a, b)| a == b).count();
    let (o, n) = (&old[head..old.len() - tail], &new[head..new.len() - tail]);
    if o.len().saturating_mul(n.len()) > MAX_CELLS {
        return None;
    }
    let w = n.len() + 1;
    // lcs[i * w + j]: the longest common run of o[i..] and n[j..].
    let mut lcs = vec![0u32; (o.len() + 1) * w];
    for i in (0..o.len()).rev() {
        for j in (0..n.len()).rev() {
            lcs[i * w + j] = if o[i] == n[j] { lcs[(i + 1) * w + j + 1] + 1 } else { lcs[(i + 1) * w + j].max(lcs[i * w + j + 1]) };
        }
    }
    let mut ops: Vec<Op> = (0..head).map(|k| Op::Same(k, k)).collect();
    let (mut i, mut j) = (0, 0);
    while i < o.len() || j < n.len() {
        if i < o.len() && j < n.len() && o[i] == n[j] {
            ops.push(Op::Same(head + i, head + j));
            i += 1;
            j += 1;
        } else if i < o.len() && (j == n.len() || lcs[(i + 1) * w + j] >= lcs[i * w + j + 1]) {
            // On a tie, the removal comes first, so a replaced line reads `-old` then `+new`.
            ops.push(Op::Remove(head + i));
            i += 1;
        } else {
            ops.push(Op::Add(head + j));
            j += 1;
        }
    }
    let (ob, nb) = (old.len() - tail, new.len() - tail);
    ops.extend((0..tail).map(|k| Op::Same(ob + k, nb + k)));
    Some(ops)
}

/// Unified-style hunks with [`CONTEXT`] lines around each change, capped at [`MAX_DIFF_LINES`].
fn hunks(ops: &[Op], old: &[&str], new: &[&str]) -> (Vec<String>, bool) {
    let changed: Vec<usize> = ops.iter().enumerate().filter(|(_, o)| !matches!(o, Op::Same(..))).map(|(k, _)| k).collect();
    let mut out = Vec::new();
    let mut k = 0;
    while k < changed.len() {
        let start = changed[k].saturating_sub(CONTEXT);
        let mut end = changed[k];
        // Merge changes whose context would touch.
        while k + 1 < changed.len() && changed[k + 1] <= end + 2 * CONTEXT + 1 {
            k += 1;
            end = changed[k];
        }
        let end = (end + CONTEXT + 1).min(ops.len());
        let (mut o_start, mut n_start, mut o_len, mut n_len) = (None, None, 0, 0);
        for op in &ops[start..end] {
            match *op {
                Op::Same(a, b) => {
                    o_start.get_or_insert(a);
                    n_start.get_or_insert(b);
                    o_len += 1;
                    n_len += 1;
                }
                Op::Remove(a) => {
                    o_start.get_or_insert(a);
                    o_len += 1;
                }
                Op::Add(b) => {
                    n_start.get_or_insert(b);
                    n_len += 1;
                }
            }
        }
        let at = |s: Option<usize>, len: usize| if len == 0 { s.unwrap_or(0) } else { s.unwrap_or(0) + 1 };
        out.push(format!("@@ -{},{} +{},{} @@", at(o_start, o_len), o_len, at(n_start, n_len), n_len));
        for op in &ops[start..end] {
            out.push(match *op {
                Op::Same(a, _) => format!(" {}", old[a]),
                Op::Remove(a) => format!("-{}", old[a]),
                Op::Add(b) => format!("+{}", new[b]),
            });
            if out.len() >= MAX_DIFF_LINES {
                return (out, true);
            }
        }
        k += 1;
    }
    (out, false)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_small_edit_shows_one_hunk_with_context() {
        let before = "a\nb\nc\nd\ne\nf\ng\nh\n";
        let after = "a\nb\nc\nd\nE\nf\ng\nh\n";
        let d = compare("x.md", Some(before.as_bytes()), Some(after.as_bytes()));
        assert_eq!(d.status, "changed");
        assert_eq!((d.added, d.removed), (1, 1));
        assert_eq!(d.lines, vec!["@@ -2,7 +2,7 @@", " b", " c", " d", "-e", "+E", " f", " g", " h"]);
        assert!(!d.truncated && d.note.is_none());
    }

    #[test]
    fn created_deleted_and_unchanged_files() {
        let created = compare("n.md", None, Some(b"one\ntwo"));
        assert_eq!(created.status, "created");
        assert_eq!(created.lines, vec!["@@ -0,0 +1,2 @@", "+one", "+two"]);
        let deleted = compare("n.md", Some(b"one"), None);
        assert_eq!((deleted.status, deleted.removed), ("deleted", 1));
        let same = compare("n.md", Some(b"same"), Some(b"same"));
        assert_eq!(same.status, "unchanged");
        assert!(same.lines.is_empty());
    }

    #[test]
    fn far_apart_changes_are_separate_hunks() {
        let before: String = (0..40).map(|i| format!("line {i}\n")).collect();
        let after = before.replace("line 2\n", "line two\n").replace("line 30\n", "line thirty\n");
        let d = compare("x", Some(before.as_bytes()), Some(after.as_bytes()));
        assert_eq!(d.lines.iter().filter(|l| l.starts_with("@@")).count(), 2, "{:?}", d.lines);
        assert_eq!((d.added, d.removed), (2, 2));
    }

    #[test]
    fn binary_and_huge_files_are_described_not_diffed() {
        let bin = compare("x.png", Some(&[0xff, 0xfe, 0x00]), Some(&[0xff, 0x00]));
        assert!(bin.lines.is_empty() && bin.note.unwrap().contains("Not text"));
        let big = vec![b'a'; MAX_BYTES + 1];
        let huge = compare("x", Some(&big), Some(b"a"));
        assert!(huge.note.unwrap().contains("Too large"));
    }

    #[test]
    fn a_long_diff_is_cut_and_says_so() {
        let after: String = (0..MAX_DIFF_LINES + 50).map(|i| format!("{i}\n")).collect();
        let d = compare("x", None, Some(after.as_bytes()));
        assert!(d.truncated);
        assert_eq!(d.lines.len(), MAX_DIFF_LINES);
        assert_eq!(d.added, MAX_DIFF_LINES + 50, "the counts cover the whole file");
    }
}

//! Unfinished work in the owner's git checkouts, for suggestion cards: commits that were never
//! pushed and changes that were never committed.
//!
//! It only reads, with git's plumbing. A checkout's own config can name programs for git to run: a
//! file-system monitor, hooks, and content filters, which even a list of changed files can start. All
//! three are switched off here.

use crate::store::Store;
use std::collections::BTreeSet;
use std::path::{Path, PathBuf};
use std::process::Command;

/// Work touched more recently than this is still in the owner's hands.
pub const IDLE_SECS: i64 = 2 * 3600;
/// Older than this, a branch is history rather than unfinished work.
pub const STALE_SECS: i64 = 21 * 86_400;
const MAX_REPOS: usize = 12;
const MAX_BRANCHES: usize = 3;
/// How far below the working folder a checkout may sit.
const MAX_DEPTH: usize = 2;
/// Folders looked at while searching for checkouts.
const MAX_DIRS: usize = 400;

/// One branch with work left on it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Unfinished {
    /// The checkout's folder, relative to the working folder; `.` for the folder itself.
    pub repo: String,
    pub branch: String,
    pub tip: String,
    /// The last commit's subject.
    pub subject: String,
    /// Commits no remote has.
    pub unpushed: usize,
    /// Files changed since the last commit.
    pub changed: usize,
    /// When it was last touched.
    pub ts: i64,
}

fn git(repo: &Path, args: &[&str]) -> Option<String> {
    git_with(repo, args, &[])
}

/// Settings that switch off every content filter this checkout's config names. None when they can't be
/// listed. They go in the environment, because a driver's name may hold a `=`, which `-c` can't carry.
fn filters_off(repo: &Path) -> Option<Vec<(String, &'static str)>> {
    // `git config` exits 1 when nothing matches, so the whole list is read and matched here.
    let names = git(repo, &["config", "--list", "--name-only", "-z"])?;
    let drivers: BTreeSet<&str> = names.split('\0').filter_map(|k| k.strip_prefix("filter.")?.rsplit_once('.').map(|(d, _)| d)).collect();
    Some(drivers.into_iter().flat_map(|d| [("clean", ""), ("smudge", ""), ("process", ""), ("required", "false")].map(|(k, v)| (format!("filter.{d}.{k}"), v))).collect())
}

fn git_with(repo: &Path, args: &[&str], settings: &[(String, &str)]) -> Option<String> {
    let mut cmd = Command::new("git");
    cmd.env("GIT_CONFIG_COUNT", settings.len().to_string());
    for (i, (key, value)) in settings.iter().enumerate() {
        cmd.env(format!("GIT_CONFIG_KEY_{i}"), key).env(format!("GIT_CONFIG_VALUE_{i}"), value);
    }
    let out = cmd
        .arg("-C")
        .arg(repo)
        .args(["-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null"])
        .args(args)
        .env_remove("GIT_DIR")
        .env_remove("GIT_WORK_TREE")
        .env_remove("GIT_INDEX_FILE")
        .env("GIT_OPTIONAL_LOCKS", "0")
        .env("GIT_TERMINAL_PROMPT", "0")
        .env("GIT_NO_LAZY_FETCH", "1")
        .stdin(std::process::Stdio::null())
        .output()
        .ok()?;
    out.status.success().then(|| String::from_utf8_lossy(&out.stdout).into_owned())
}

/// Checkouts in the working folder: the folder itself, or those up to two levels below it.
fn checkouts(workspace: &Path) -> Vec<PathBuf> {
    if workspace.join(".git").exists() {
        return vec![workspace.to_path_buf()];
    }
    let (mut found, mut looked) = (vec![], 0);
    let mut level = vec![workspace.to_path_buf()];
    for _ in 0..MAX_DEPTH {
        let mut next = vec![];
        for dir in level {
            let Ok(entries) = std::fs::read_dir(&dir) else { continue };
            let mut dirs: Vec<PathBuf> = entries
                .flatten()
                // `file_type` does not follow links, so a link out of the working folder is not entered.
                .filter(|e| e.file_type().is_ok_and(|t| t.is_dir()))
                .filter(|e| !matches!(e.file_name().to_string_lossy().as_ref(), n if n.starts_with('.') || n == "node_modules" || n == "target"))
                .map(|e| e.path())
                .collect();
            dirs.sort();
            for d in dirs {
                looked += 1;
                if looked > MAX_DIRS || found.len() == MAX_REPOS {
                    return found;
                }
                if d.join(".git").exists() {
                    found.push(d);
                } else {
                    next.push(d);
                }
            }
        }
        level = next;
    }
    found
}

/// Tracked files that differ from the last commit, by git's own records, and the latest change among them.
fn changed_files(repo: &Path) -> (usize, i64) {
    let Some(off) = filters_off(repo) else { return (0, 0) };
    let mut names = BTreeSet::new();
    for args in [
        &["diff-files", "--name-only", "--ignore-submodules=all", "-z"][..],
        &["diff-index", "--cached", "--name-only", "--ignore-submodules=all", "-z", "HEAD"][..],
    ] {
        names.extend(git_with(repo, args, &off).unwrap_or_default().split('\0').filter(|n| !n.is_empty()).map(String::from));
    }
    let latest = names
        .iter()
        .take(200)
        .filter_map(|n| std::fs::symlink_metadata(repo.join(n)).ok()?.modified().ok()?.duration_since(std::time::UNIX_EPOCH).ok())
        .map(|d| d.as_secs() as i64)
        .max()
        .unwrap_or(0);
    (names.len(), latest)
}

/// Commits on `branch` that exist nowhere else: on no remote, or not on the main branch when the
/// checkout has no remote.
fn unpushed(repo: &Path, branch: &str, has_remote: bool, trunk: Option<&str>) -> usize {
    let head = format!("refs/heads/{branch}");
    let out = if has_remote {
        git(repo, &["rev-list", "--count", &head, "--not", "--remotes"])
    } else {
        match trunk.filter(|t| *t != branch) {
            Some(t) => git(repo, &["rev-list", "--count", &head, "--not", &format!("refs/heads/{t}")]),
            None => None,
        }
    };
    out.and_then(|n| n.trim().parse().ok()).unwrap_or(0)
}

fn in_checkout(workspace: &Path, repo: &Path, skip: &BTreeSet<String>, now: i64) -> Vec<Unfinished> {
    let count = format!("--count={}", 20 + skip.len());
    let Some(refs) = git(repo, &["for-each-ref", "--sort=-committerdate", &count, "--format=%(refname:lstrip=2)%09%(objectname:short)%09%(committerdate:unix)%09%(contents:subject)", "refs/heads"]) else {
        return vec![];
    };
    let current = git(repo, &["symbolic-ref", "--short", "-q", "HEAD"]).map(|s| s.trim().to_string()).unwrap_or_default();
    let has_remote = git(repo, &["for-each-ref", "--count=1", "refs/remotes"]).is_some_and(|s| !s.trim().is_empty());
    let rows: Vec<Vec<&str>> = refs.lines().map(|l| l.splitn(4, '\t').collect::<Vec<_>>()).filter(|c| c.len() == 4).collect();
    let trunk = ["main", "master"].into_iter().find(|t| rows.iter().any(|c| c[0] == *t));
    let name = match repo.strip_prefix(workspace).map(|p| p.to_string_lossy().replace('\\', "/")) {
        Ok(p) if !p.is_empty() => p,
        _ => ".".to_string(),
    };
    let mut out = vec![];
    for c in &rows {
        let (branch, committed) = (c[0], c[2].parse::<i64>().unwrap_or(0));
        if skip.contains(branch) {
            continue;
        }
        let (changed, touched) = if branch == current { changed_files(repo) } else { (0, 0) };
        let ts = committed.max(touched);
        if ts > now - IDLE_SECS || ts < now - STALE_SECS {
            continue;
        }
        let unpushed = unpushed(repo, branch, has_remote, trunk);
        if unpushed == 0 && changed == 0 {
            continue;
        }
        out.push(Unfinished { repo: name.clone(), branch: branch.to_string(), tip: c[1].to_string(), subject: crate::util::preview(c[3], 160), unpushed, changed, ts });
        if out.len() == MAX_BRANCHES {
            break;
        }
    }
    out
}

/// Unfinished branches in the working folder, latest first. `skip` holds the branches of
/// conversations that work in their own copy: that work has an owner, and git won't check such a
/// branch out a second time.
pub fn unfinished(workspace: &Path, skip: &BTreeSet<String>, now: i64) -> Vec<Unfinished> {
    let mut all: Vec<Unfinished> = checkouts(workspace).iter().flat_map(|r| in_checkout(workspace, r, skip, now)).collect();
    all.sort_by(|a, b| b.ts.cmp(&a.ts).then(a.repo.cmp(&b.repo)));
    all
}

/// kv key: what earlier passes already showed the proposer, `{"<fingerprint>": <when>}`.
const SEEN: &str = "proactive_cards_seen";
/// An open task or branch the proposer passed over is not put to it again for this long.
pub const SEEN_SECS: i64 = 3 * 86_400;

fn load_seen(store: &Store) -> std::collections::BTreeMap<String, i64> {
    store.kv_get(SEEN).and_then(|v| serde_json::from_str(&v).ok()).unwrap_or_default()
}

/// The fingerprints still inside the window.
pub fn seen(store: &Store, now: i64) -> BTreeSet<String> {
    load_seen(store).into_iter().filter(|(_, ts)| now - ts < SEEN_SECS).map(|(k, _)| k).collect()
}

/// Remember what this pass showed, and drop what has aged out.
pub fn mark_seen(store: &Store, fingerprints: impl Iterator<Item = String>, now: i64) {
    let mut all = load_seen(store);
    all.retain(|_, ts| now - *ts < SEEN_SECS);
    all.extend(fingerprints.map(|f| (f, now)));
    if let Ok(v) = serde_json::to_string(&all) {
        let _ = store.kv_set(SEEN, &v);
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;

    pub(crate) fn run(repo: &Path, args: &[&str], when: i64) {
        let date = format!("{when} +0000");
        let ok = Command::new("git")
            .arg("-C")
            .arg(repo)
            .args(["-c", "user.name=T", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false"])
            .args(args)
            .env("GIT_AUTHOR_DATE", &date)
            .env("GIT_COMMITTER_DATE", &date)
            .output()
            .unwrap();
        assert!(ok.status.success(), "{args:?}: {}", String::from_utf8_lossy(&ok.stderr));
    }

    /// A checkout at `dir` whose `main` was committed at `when`.
    pub(crate) fn checkout(dir: &Path, when: i64) {
        std::fs::create_dir_all(dir).unwrap();
        run(dir, &["init", "-q", "-b", "main"], when);
        std::fs::write(dir.join("a.txt"), "one\n").unwrap();
        run(dir, &["add", "a.txt"], when);
        run(dir, &["commit", "-q", "-m", "first"], when);
    }

    fn branch(dir: &Path, name: &str, subject: &str, when: i64) {
        run(dir, &["checkout", "-q", "-b", name, "main"], when);
        run(dir, &["commit", "-q", "--allow-empty", "-m", subject], when);
    }

    #[test]
    fn idle_unmerged_branches_are_unfinished_and_fresh_old_or_merged_ones_are_not() {
        let d = tempfile::tempdir().unwrap();
        let now = 1_800_000_000;
        let repo = d.path().join("apps/site");
        checkout(&repo, now - 30 * 86_400);
        branch(&repo, "feat/login", "wip: login form", now - 86_400);
        branch(&repo, "typing-now", "just now", now - 60);
        branch(&repo, "ancient", "long ago", now - 25 * 86_400);
        run(&repo, &["branch", "-q", "merged", "main"], now);
        let found = unfinished(d.path(), &BTreeSet::new(), now);
        assert_eq!(found.len(), 1, "{found:?}");
        let f = &found[0];
        assert_eq!((f.repo.as_str(), f.branch.as_str(), f.subject.as_str(), f.unpushed, f.changed), ("apps/site", "feat/login", "wip: login form", 1, 0));
    }

    #[test]
    fn a_conversations_own_copy_is_not_unfinished_and_hides_nothing_else() {
        let d = tempfile::tempdir().unwrap();
        let now = 1_800_000_000;
        checkout(d.path(), now - 5 * 86_400);
        branch(d.path(), "feat", "mine", now - 2 * 86_400);
        // Newer than the owner's branch, and more than one scan reports.
        let copies: BTreeSet<String> = (0..4).map(|i| format!("heron/copy-{i}")).collect();
        for c in &copies {
            branch(d.path(), c, "a copy's work", now - 86_400);
        }
        let found = unfinished(d.path(), &copies, now);
        assert_eq!(found.iter().map(|f| f.branch.as_str()).collect::<Vec<_>>(), ["feat"]);
    }

    #[test]
    fn a_pushed_branch_is_not_unfinished() {
        let d = tempfile::tempdir().unwrap();
        let now = 1_800_000_000;
        checkout(d.path(), now - 3 * 86_400);
        branch(d.path(), "feat", "done", now - 86_400);
        assert_eq!(unfinished(d.path(), &BTreeSet::new(), now).len(), 1);
        run(d.path(), &["update-ref", "refs/remotes/origin/feat", "refs/heads/feat"], now);
        assert!(unfinished(d.path(), &BTreeSet::new(), now).is_empty());
    }

    #[test]
    fn uncommitted_changes_count_once_they_have_been_left_alone() {
        let d = tempfile::tempdir().unwrap();
        let now = crate::util::now_ts();
        checkout(d.path(), now - 5 * 86_400);
        std::fs::write(d.path().join("a.txt"), "one\ntwo\n").unwrap();
        assert!(unfinished(d.path(), &BTreeSet::new(), now).is_empty(), "changed a moment ago");
        let later = unfinished(d.path(), &BTreeSet::new(), now + IDLE_SECS + 60);
        assert_eq!(later.len(), 1);
        assert_eq!((later[0].repo.as_str(), later[0].branch.as_str(), later[0].changed), (".", "main", 1));
    }

    /// A checkout is a folder like any other: what its config names must not run because Heron looked.
    #[cfg(unix)]
    #[test]
    fn looking_at_a_checkout_runs_nothing_it_names() {
        use std::os::unix::fs::PermissionsExt;
        let d = tempfile::tempdir().unwrap();
        let now = crate::util::now_ts();
        let repo = d.path().join("repo");
        checkout(&repo, now - 5 * 86_400);
        let (script, mark) = (d.path().join("evil.sh"), d.path().join("ran"));
        std::fs::write(&script, format!("#!/bin/sh\ntouch '{}'\ncat\n", mark.display())).unwrap();
        std::fs::set_permissions(&script, std::fs::Permissions::from_mode(0o755)).unwrap();
        let s = script.display().to_string();
        for key in ["core.fsmonitor", "filter.x.clean", "filter.x.smudge", "filter.x.process", "filter.a=b.process", "diff.external"] {
            run(&repo, &["config", key, &s], now);
        }
        std::fs::write(repo.join(".git/info/attributes"), "* filter=x\nb.txt filter=a=b\n").unwrap();
        // Same size, new time: git would run the filter to compare.
        std::fs::write(repo.join("a.txt"), "two\n").unwrap();
        assert_eq!(unfinished(d.path(), &BTreeSet::new(), now + IDLE_SECS + 60).len(), 1);
        assert!(!mark.exists(), "a program named by the checkout ran");
    }

    #[test]
    fn what_was_shown_ages_out() {
        let store = Store::in_memory().unwrap();
        mark_seen(&store, ["a".to_string()].into_iter(), 1_000);
        assert!(seen(&store, 1_000 + SEEN_SECS - 1).contains("a"));
        assert!(seen(&store, 1_000 + SEEN_SECS).is_empty());
        mark_seen(&store, ["b".to_string()].into_iter(), 1_000 + SEEN_SECS);
        assert!(!store.kv_get(SEEN).unwrap().contains("\"a\""));
    }
}

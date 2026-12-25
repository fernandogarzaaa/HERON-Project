//! Which secret files of the working folder a command on Linux must not read.

use super::Repo;
use std::collections::{HashMap, HashSet};
use std::ffi::OsStr;
use std::path::{Path, PathBuf};

/// `found` without the files whose exact content git already has: every command can read those through
/// git anyway, and a covered file that git tracks would count as changed. A link gives the file it
/// leads to.
pub fn secrets_to_hide(found: &[PathBuf], repos: &[Repo]) -> Vec<PathBuf> {
    let mut by_repo: HashMap<Option<&Path>, Vec<&Path>> = HashMap::new();
    for path in found.iter().filter(|p| !p.ends_with("certifi/cacert.pem")) {
        let root = repos.iter().filter_map(|r| r.entry.parent()).filter(|r| path.starts_with(r)).max_by_key(|r| r.components().count());
        by_repo.entry(root).or_default().push(path);
    }
    let mut out = vec![];
    for (root, paths) in by_repo {
        let kept = root.and_then(|r| in_git(r, &paths)).unwrap_or_default();
        out.extend(paths.into_iter().filter(|p| !kept.contains(*p)).filter_map(|p| dunce::canonicalize(p).ok()).filter(|p| p.is_file()));
    }
    out.sort();
    out.dedup();
    out
}

/// The files whose content is what git's index holds for them. None when git can't say.
fn in_git<'a>(root: &Path, paths: &[&'a Path]) -> Option<HashSet<&'a Path>> {
    let git = |args: &[&str], files: &[&OsStr]| {
        let out = crate::project_copy::git_command().env("GIT_OPTIONAL_LOCKS", "0").arg("-C").arg(root).arg("--literal-pathspecs").args(args).arg("--").args(files).output().ok()?;
        out.status.success().then(|| String::from_utf8(out.stdout).ok()).flatten()
    };
    let mut same = HashSet::new();
    for paths in paths.chunks(500) {
        // A link is what it says, never the file behind it.
        let plain: Vec<(&'a Path, &OsStr)> = paths.iter().filter(|p| p.symlink_metadata().is_ok_and(|m| m.is_file())).filter_map(|p| Some((*p, p.strip_prefix(root).ok()?.as_os_str()))).collect();
        let names: Vec<&OsStr> = plain.iter().map(|(_, n)| *n).collect();
        if names.is_empty() {
            continue;
        }
        let listed = git(&["ls-files", "-s", "-z"], &names)?;
        // "<mode> <hash> <stage>\t<path>"
        let listed: HashMap<&str, &str> = listed.split('\0').filter_map(|l| l.split_once('\t')).filter_map(|(meta, name)| Some((name, meta.split(' ').nth(1)?))).collect();
        let tracked: Vec<(&'a Path, &OsStr, &str)> = plain.iter().filter_map(|(p, n)| Some((*p, *n, *listed.get(n.to_str()?)?))).collect();
        if tracked.is_empty() {
            continue;
        }
        let hashes = git(&["hash-object", "--no-filters"], &tracked.iter().map(|(_, n, _)| *n).collect::<Vec<_>>())?;
        same.extend(tracked.iter().zip(hashes.lines()).filter(|((_, _, held), now)| held == now).map(|((p, ..), _)| *p));
    }
    Some(same)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_what_git_does_not_already_have_is_hidden() {
        let dir = tempfile::tempdir().unwrap();
        let root = dunce::canonicalize(dir.path()).unwrap();
        let git = |args: &[&str]| assert!(std::process::Command::new("git").arg("-C").arg(&root).args(args).output().unwrap().status.success(), "{args:?}");
        let write = |name: &str, text: &str| std::fs::write(root.join(name), text).unwrap();
        git(&["init", "-q"]);
        git(&["config", "core.autocrlf", "false"]);
        for name in [".env.example", "changed.pem", ".env"] {
            write(name, "A=1\n");
        }
        git(&["add", ".env.example", "changed.pem"]);
        write("changed.pem", "A=2\n");
        let names = |v: Vec<PathBuf>| v.iter().map(|p| p.strip_prefix(&root).unwrap().to_string_lossy().into_owned()).collect::<Vec<_>>();
        let found: Vec<PathBuf> = [".env", ".env.example", "changed.pem", "gone.key"].iter().map(|n| root.join(n)).collect();
        let repos = [Repo::from_entry(root.join(".git"))];
        assert_eq!(names(secrets_to_hide(&found, &repos)), [".env", "changed.pem"]);
        assert_eq!(names(secrets_to_hide(&found, &[])), [".env", ".env.example", "changed.pem"], "no repository: all of them");

        // An entry written by hand names other content, so it opens nothing.
        let empty = "e69de29bb2d1d6434b8b29ae775ad8c2e48c5391";
        git(&["update-index", "--add", "--cacheinfo", &format!("100644,{empty},.env")]);
        assert_eq!(names(secrets_to_hide(&found, &repos)), [".env", "changed.pem"]);
    }
}

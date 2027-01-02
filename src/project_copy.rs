//! A conversation's own copy of a project, so several can work on it at once.
//!
//! The copy is a git worktree on its own branch, in a folder outside the project. Everything the
//! conversation reads, writes and runs happens there. The project itself does not change until the
//! owner says so: they look at the changes, then save them on the branch, bring them into the
//! project, publish the branch, or throw the copy away.
//!
//! Heron runs git here itself, outside the command sandbox, so three things are fixed:
//!
//! - The git folder is the one recorded when the copy was made and is always named outright. A `.git`
//!   the agent writes in the copy is never followed, and hooks and file watchers never start.
//! - A nested repository in the copy is skipped, not entered: its config could name a program.
//! - What the owner approves is a tree id. If the copy changed after they looked, nothing is done.
//!
//! Where commands run in the sandbox (macOS, and Linux with bubblewrap) the agent cannot commit: the
//! git folder is outside the copy. Elsewhere it could, and nothing here relies on it not doing so:
//! changes are always shown against what the project has, committed or not.

use crate::config::Config;
use crate::evolution::own_change::{self, Own};
use crate::store::Store;
use anyhow::{anyhow, bail, Context, Result};
use serde::{Deserialize, Serialize};
use std::collections::HashSet;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::process::{Command, Output, Stdio};

/// The longest patch returned for review. The file list is always complete.
pub const MAX_PATCH_BYTES: usize = 400 * 1024;
/// The most branches offered to start a copy from.
const MAX_BRANCHES: usize = 200;
/// Where a project keeps its notes for whoever works on it. The first one found counts.
const NOTES: [&str; 2] = ["AGENTS.md", "CLAUDE.md"];
/// The most of those notes a conversation is given.
const MAX_NOTES_CHARS: usize = 16_000;
/// What the branches of copies start with.
const BRANCHES: &str = "heron/";
const KEY: &str = "copy:";
const ATTACHED: &str = "copy_of:";

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum State {
    Open,
    Discarded,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ProjectCopy {
    pub session_id: String,
    /// The project's own folder.
    pub project: PathBuf,
    /// The copy the conversation works in.
    pub path: PathBuf,
    /// This worktree's git folder, inside the project's `.git`.
    git_dir: PathBuf,
    pub branch: String,
    /// The project's branch when the copy was made. Empty when it was on none.
    pub from_branch: String,
    /// What the project already has of this copy: changes are shown against this commit.
    base: String,
    /// The project commit being brought in by an update whose conflicts are not settled yet.
    #[serde(default)]
    merging: Option<String>,
    #[serde(default)]
    pub conflicts: Vec<String>,
    pub state: State,
    pub created_at: i64,
    /// Set when this is Heron's own code and Heron changes it. Nothing leaves such a copy before
    /// [`own_change`] has judged it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub own: Option<Own>,
}

/// Why something was not done, in words for the owner.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Refused {
    /// The copy is not as the owner last saw it.
    Changed,
    Conflicts(Vec<String>),
    /// Throwing it away would lose work that is only in the copy.
    HasWork(usize),
    Other(String),
}

impl std::fmt::Display for Refused {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Refused::Changed => write!(f, "The copy changed after you looked at it. Look at the changes again first."),
            Refused::Conflicts(files) => write!(f, "The project changed the same lines in: {}. Update the copy, settle those files there, then try again.", files.join(", ")),
            Refused::HasWork(n) => write!(f, "This copy has changes in {n} file(s) that the project does not have. Confirm to throw them away."),
            Refused::Other(text) => write!(f, "{text}"),
        }
    }
}

impl std::error::Error for Refused {}

fn refuse<T>(text: impl Into<String>) -> Result<T> {
    Err(Refused::Other(text.into()).into())
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct ChangedFile {
    pub path: String,
    /// `created`, `changed` or `deleted`.
    pub status: &'static str,
    /// Missing for a file that is not text.
    pub added: Option<usize>,
    pub removed: Option<usize>,
}

#[derive(Debug, Clone, Serialize)]
pub struct Changes {
    /// Names exactly what was looked at. Saving and bringing in need it back.
    pub tree: String,
    pub files: Vec<ChangedFile>,
    pub patch: String,
    pub patch_cut: bool,
    /// Whether some of this is not saved on the branch yet.
    pub unsaved: bool,
    /// Commits the project's branch gained since the copy last had them.
    pub behind: usize,
    /// Folders that are repositories of their own. They are left out.
    pub skipped: Vec<String>,
}

impl Changes {
    /// Each file's own lines of the patch, in the order of `files`, and whether some are missing.
    pub fn lines_by_file(&self) -> Vec<(Vec<&str>, bool)> {
        let mut out: Vec<(Vec<&str>, bool)> = vec![];
        let (mut header, mut in_text) = ("", false);
        for line in self.patch.lines() {
            // A line of a file always starts with a space, a plus, a minus or a backslash.
            if line.starts_with("diff --git ") {
                // A file that became a link has two parts under one name.
                if line != header {
                    out.push((vec![], false));
                }
                (header, in_text) = (line, false);
            } else if let Some((lines, _)) = out.last_mut() {
                in_text |= line.starts_with("@@");
                if in_text {
                    lines.push(line);
                }
            }
        }
        if self.patch_cut {
            if let Some(last) = out.last_mut() {
                last.1 = true;
            }
        }
        out.resize(self.files.len(), (vec![], self.patch_cut));
        out
    }
}

// ---------------- records ----------------

/// The copy a conversation owns, if it has one.
pub fn of(store: &Store, session_id: &str) -> Result<Option<ProjectCopy>> {
    store.kv_read(&format!("{KEY}{session_id}"))?.map(|v| serde_json::from_str(&v).context("this conversation's copy record is damaged")).transpose()
}

pub fn all(store: &Store) -> Result<Vec<ProjectCopy>> {
    let mut out: Vec<ProjectCopy> = store.kv_with_prefix(KEY)?.into_iter().filter_map(|(_, v)| serde_json::from_str(&v).ok()).collect();
    out.sort_by_key(|c| std::cmp::Reverse(c.created_at));
    Ok(out)
}

/// Let a conversation work in another conversation's copy, as the bots of one team do. It only works
/// there: saving, bringing in, publishing and throwing away stay with the conversation that owns the
/// copy. The conversation must be new, so that it never changes folder half-way.
pub fn attach(store: &Store, session_id: &str, owner_session_id: &str) -> Result<()> {
    open(store, owner_session_id)?;
    if of(store, session_id)?.is_some() || store.kv_read(&format!("{ATTACHED}{session_id}"))?.is_some() {
        return refuse("This conversation already has a copy.");
    }
    if !store.load_messages(session_id)?.is_empty() {
        return refuse("Start a new conversation for a copy: this one already worked in another folder.");
    }
    store.kv_set(&format!("{ATTACHED}{session_id}"), owner_session_id)
}

/// The conversations that work in this one's copy besides itself.
pub fn attached(store: &Store, owner_session_id: &str) -> Result<Vec<String>> {
    Ok(store.kv_with_prefix(ATTACHED)?.into_iter().filter(|(_, owner)| owner == owner_session_id).map(|(k, _)| k[ATTACHED.len()..].to_string()).collect())
}

/// The copy a conversation works in: its own, or the one it is attached to. An error when it is
/// attached to a copy that has no record any more.
pub fn working_in(store: &Store, session_id: &str) -> Result<Option<ProjectCopy>> {
    match store.kv_read(&format!("{ATTACHED}{session_id}"))? {
        Some(owner) => match of(store, &owner)? {
            Some(copy) => Ok(Some(copy)),
            None => refuse("The copy of the project this conversation worked in is gone. Start a new conversation to go on."),
        },
        None => of(store, session_id),
    }
}

fn save(store: &Store, copy: &ProjectCopy) -> Result<()> {
    store.kv_set(&format!("{KEY}{}", copy.session_id), &serde_json::to_string(copy)?)
}

fn open(store: &Store, session_id: &str) -> Result<ProjectCopy> {
    match of(store, session_id)? {
        Some(c) if c.state == State::Open => Ok(c),
        Some(_) => refuse("This conversation's copy was thrown away."),
        None => refuse("This conversation has no copy of a project."),
    }
}

/// The folder a conversation works in when it is not Heron's usual one. An error when it had a copy
/// that is gone: it must never carry on in the project itself.
pub fn folder(store: &Store, session_id: &str) -> Result<Option<PathBuf>> {
    let Some(copy) = working_in(store, session_id)? else { return Ok(None) };
    if copy.state != State::Open {
        return refuse("This conversation's copy of the project was thrown away. Start a new conversation to go on.");
    }
    if !copy.path.is_dir() {
        return refuse(format!("This conversation's copy of the project is missing from {}. Start a new conversation to go on.", copy.path.display()));
    }
    Ok(Some(copy.path))
}

pub(crate) async fn recording_head(store: &Store, session_id: &str, workspace: &Path) -> Option<String> {
    let owner = store.kv_read(&format!("{ATTACHED}{session_id}")).ok()?;
    let owner = owner.as_deref().unwrap_or(session_id);
    let copy = of(store, owner).ok()??;
    if copy.state != State::Open || copy.session_id != owner || copy.path != workspace
        || !store.session_exists(session_id) || !store.session_exists(owner)
    {
        return None;
    }
    tokio::task::spawn_blocking(move || copy.checked_out_head()).await.ok()?
}

/// Where copies are kept: `[agent] copies_dir`, or `HeronCopies` in the user's home folder.
pub(crate) fn copies_dir(cfg: &Config) -> Result<PathBuf> {
    let set = cfg.agent.copies_dir.trim();
    if !set.is_empty() {
        return Ok(crate::permissions::expand_tilde(set));
    }
    Ok(dirs::home_dir().ok_or_else(|| anyhow!("no home folder"))?.join("HeronCopies"))
}

// ---------------- git ----------------

pub(crate) fn git_command() -> Command {
    let mut cmd = Command::new("git");
    // Another git's leftovers (Heron started from a hook, say) must not redirect this one.
    for (name, _) in std::env::vars_os() {
        if name.to_string_lossy().starts_with("GIT_") {
            cmd.env_remove(name);
        }
    }
    cmd.env("GIT_TERMINAL_PROMPT", "0").env("LC_ALL", "C").stdin(Stdio::null());
    cmd.args(["-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false", "-c", "core.splitIndex=false", "-c", "core.quotePath=false"]);
    cmd
}

/// Longer than any honest fetch or push, short enough that a remote which went quiet does not
/// hold a button, or the watcher of every pull request, for ever.
const GIT_WAIT: std::time::Duration = std::time::Duration::from_secs(10 * 60);

fn finish(cmd: Command, input: Option<&[u8]>) -> Result<Output> {
    finish_within(cmd, input, GIT_WAIT)
}

fn finish_within(mut cmd: Command, input: Option<&[u8]>, wait: std::time::Duration) -> Result<Output> {
    use std::io::Read;
    cmd.stdout(Stdio::piped()).stderr(Stdio::piped());
    if input.is_some() {
        cmd.stdin(Stdio::piped());
    }
    let mut child = cmd.spawn().map_err(|e| anyhow!("git could not be started ({e}). Copies of a project need git."))?;
    let writer = input.map(|bytes| {
        let (mut stdin, bytes) = (child.stdin.take().expect("piped"), bytes.to_vec());
        std::thread::spawn(move || stdin.write_all(&bytes))
    });
    let read = |mut pipe: Box<dyn Read + Send>| {
        std::thread::spawn(move || {
            let mut all = Vec::new();
            let _ = pipe.read_to_end(&mut all);
            all
        })
    };
    let stdout = read(Box::new(child.stdout.take().expect("piped")));
    let stderr = read(Box::new(child.stderr.take().expect("piped")));
    let deadline = std::time::Instant::now() + wait;
    let mut nap = std::time::Duration::from_millis(1);
    let status = loop {
        if let Some(status) = child.try_wait()? {
            break status;
        }
        if std::time::Instant::now() >= deadline {
            // The readers are left behind on purpose: a helper git started may still hold the pipes.
            let _ = child.kill();
            let _ = child.wait();
            bail!("git did not finish within {} minutes and was stopped. Check the connection to the remote and try again.", wait.as_secs().max(60) / 60);
        }
        std::thread::sleep(nap);
        nap = (nap * 2).min(std::time::Duration::from_millis(40));
    };
    if let Some(w) = writer {
        let _ = w.join();
    }
    Ok(Output { status, stdout: stdout.join().unwrap_or_default(), stderr: stderr.join().unwrap_or_default() })
}

fn text(out: &Output) -> String {
    String::from_utf8_lossy(&out.stdout).trim().to_string()
}

fn checked(what: &str, out: Output) -> Result<Output> {
    if !out.status.success() {
        bail!("{what} failed: {}", crate::util::redact_secrets(String::from_utf8_lossy(&out.stderr).trim()));
    }
    Ok(out)
}

/// git in the project's own folder.
fn in_project(project: &Path, args: &[&str]) -> Result<Output> {
    let mut cmd = git_command();
    cmd.arg("-C").arg(project).args(args);
    finish(cmd, None)
}

/// The same for a command that reads or writes the project's files, or merges. A file is taken as it is,
/// and lines are merged git's own way.
fn in_project_plainly(project: &Path, args: &[&str]) -> Result<Output> {
    let listing = checked("git config", in_project(project, &LIST_CONFIG)?)?.stdout;
    let mut settings = filters_off(&filters(&listing)?, "false");
    for entry in listing.split(|b| *b == 0).filter(|e| e.starts_with(b"merge.")) {
        let key = std::str::from_utf8(entry).context("a git merge driver has a name Heron cannot read")?.lines().next().unwrap_or_default();
        if key.ends_with(".driver") {
            settings.push((key.into(), "git merge-file --marker-size=%L %A %O %B"));
        }
    }
    let mut cmd = git_command();
    with_settings(&mut cmd, &settings);
    cmd.arg("-C").arg(project).args(args);
    finish(cmd, None)
}

/// Settings go in the environment, because a filter's name may hold a `=`, which `-c` can't carry.
fn with_settings(cmd: &mut Command, settings: &[(String, &str)]) {
    cmd.env("GIT_CONFIG_COUNT", settings.len().to_string());
    for (i, (key, value)) in settings.iter().enumerate() {
        cmd.env(format!("GIT_CONFIG_KEY_{i}"), key).env(format!("GIT_CONFIG_VALUE_{i}"), value);
    }
}

fn filters_off<'a>(names: &[String], required: &'a str) -> Vec<(String, &'a str)> {
    names.iter().flat_map(|n| [("clean", ""), ("smudge", ""), ("process", ""), ("required", required)].map(|(k, v)| (format!("filter.{n}.{k}"), v))).collect()
}

fn project_text(project: &Path, args: &[&str]) -> Result<String> {
    Ok(text(&checked(&format!("git {}", args[0]), in_project(project, args)?)?))
}

/// A computer with no git identity set still gets its work saved.
fn identity(project: &Path) -> Vec<&'static str> {
    if project_text(project, &["config", "user.email"]).unwrap_or_default().is_empty() {
        vec!["-c", "user.name=Heron", "-c", "user.email=heron@localhost"]
    } else {
        vec![]
    }
}

/// The content filters named in a `git config --list -z`, without Git LFS.
///
/// A filter is a program git starts when it reads or writes a file. The command often names a script
/// in the project, which a conversation can change in its copy, along with the `.gitattributes` that
/// picks the files. So Heron starts none of them there. Git LFS is known, and not part of a project.
fn filters(listing: &[u8]) -> Result<Vec<String>> {
    let mut found = Vec::new();
    for entry in listing.split(|b| *b == 0).filter(|e| e.starts_with(b"filter.")) {
        let entry = std::str::from_utf8(entry).context("a git filter has a name Heron cannot read")?;
        let (key, value) = entry.split_once('\n').unwrap_or((entry, ""));
        let Some((name, "clean" | "smudge" | "process")) = key["filter.".len()..].rsplit_once('.') else { continue };
        let lfs = value.starts_with("git-lfs ") && value.chars().all(|c| c.is_ascii_alphanumeric() || " %-".contains(c));
        if !value.is_empty() && !lfs && !found.iter().any(|f| f == name) {
            found.push(name.to_string());
        }
    }
    Ok(found)
}

const LIST_CONFIG: [&str; 4] = ["config", "--list", "--includes", "-z"];

fn refuse_filter<T>(name: &str) -> Result<T> {
    refuse(format!("This project passes some of these files through the git filter \"{name}\". Heron does not run it for a copy, because the conversation could have changed what it runs."))
}

/// Refuse when git would start a filter to write the files of `tree` that differ from `changed_from`,
/// or all of them.
fn check_filters(project: &Path, tree: &str, changed_from: Option<&str>) -> Result<()> {
    let names = filters(&checked("git config", in_project(project, &LIST_CONFIG)?)?.stdout)?;
    if names.is_empty() {
        return Ok(());
    }
    let paths = match changed_from {
        Some(from) => in_project(project, &["diff-tree", "-r", "-z", "--no-renames", "--name-only", from, tree])?,
        None => in_project(project, &["ls-tree", "-r", "-z", "--name-only", tree])?,
    };
    let paths = checked("Listing the files", paths)?.stdout;
    // The attributes that count are the ones in `tree`, read through a spare index.
    let spare = Path::new(&project_text(project, &["rev-parse", "--absolute-git-dir"])?).join(format!("heron-index-{}", uuid::Uuid::new_v4().simple()));
    let with_index = |args: &[&str], input: Option<&[u8]>| {
        let mut cmd = git_command();
        cmd.env("GIT_INDEX_FILE", &spare).arg("-C").arg(project).args(args);
        finish(cmd, input)
    };
    let picked = with_index(&["read-tree", tree], None).and_then(|o| checked("git read-tree", o)).and_then(|_| with_index(&["check-attr", "--cached", "-z", "--stdin", "filter"], Some(&paths)));
    let _ = std::fs::remove_file(&spare);
    let picked = checked("git check-attr", picked?)?.stdout;
    // Path, attribute and value, over and over.
    let picked: HashSet<&[u8]> = picked.split(|b| *b == 0).skip(2).step_by(3).collect();
    match names.iter().find(|n| picked.contains(n.as_bytes())) {
        Some(name) => refuse_filter(name),
        None => Ok(()),
    }
}

impl ProjectCopy {
    /// git in the copy. It starts no filter but Git LFS: a file that needs another one is an error, so
    /// it is never saved or written unfiltered. Git LFS uses the files this computer has and does not
    /// go online, because the copy's `.lfsconfig` can name any server. A file it lacks stays a pointer.
    fn git(&self, index: Option<&Path>, args: &[&str], input: Option<&[u8]>) -> Result<Output> {
        self.git_filtering(true, index, args, input)
    }

    /// With `strict` off, a file that needs another filter is taken as it is.
    fn git_filtering(&self, strict: bool, index: Option<&Path>, args: &[&str], input: Option<&[u8]>) -> Result<Output> {
        let names = filters(&checked("git config", self.run(&[], None, &LIST_CONFIG, None)?)?.stdout)?;
        let mut off = filters_off(&names, if strict { "true" } else { "false" });
        off.push(("lfs.url".into(), "file:///dev/null"));
        let out = self.run(&off, index, args, input)?;
        if !out.status.success() {
            let said = String::from_utf8_lossy(&out.stderr);
            if let Some(name) = names.iter().find(|n| said.contains(&format!("filter '{n}' failed"))) {
                return refuse_filter(name);
            }
        }
        Ok(out)
    }

    fn run(&self, settings: &[(String, &str)], index: Option<&Path>, args: &[&str], input: Option<&[u8]>) -> Result<Output> {
        let mut cmd = git_command();
        cmd.env("GIT_LFS_SKIP_DOWNLOAD_ERRORS", "1");
        with_settings(&mut cmd, settings);
        if let Some(index) = index {
            cmd.env("GIT_INDEX_FILE", index);
        }
        cmd.current_dir(&self.path).arg("--git-dir").arg(&self.git_dir).arg("--work-tree").arg(&self.path).args(args);
        finish(cmd, input)
    }

    fn git_text(&self, args: &[&str]) -> Result<String> {
        Ok(text(&checked(&format!("git {}", args[0]), self.git(None, args, None)?)?))
    }

    fn branch_ref(&self) -> String {
        format!("refs/heads/{}", self.branch)
    }

    /// The project's remote for the branch the copy was made from.
    fn remote(&self) -> String {
        Some(self.from_branch.as_str())
            .filter(|b| !b.is_empty())
            .and_then(|b| project_text(&self.project, &["config", &format!("branch.{b}.remote")]).ok())
            .filter(|r| !r.is_empty() && r != ".")
            .unwrap_or_else(|| "origin".into())
    }

    /// The project's own notes for whoever works on it. Only from a commit the owner has in the
    /// project: the local branch the copy was made from, else the one the project is on. `base` can be
    /// someone else's commit from the remote, and a branch of Heron's own holds what a conversation wrote.
    pub fn notes(&self) -> Option<(&'static str, String)> {
        let local = format!("refs/heads/{}", self.from_branch);
        let theirs = self.from_branch.is_empty() || self.from_branch.starts_with(BRANCHES) || !in_project(&self.project, &["show-ref", "--verify", "--quiet", &local]).is_ok_and(|o| o.status.success());
        let at = if theirs { "HEAD" } else { &local };
        NOTES.into_iter().find_map(|name| {
            let out = in_project(&self.project, &["cat-file", "blob", &format!("{at}:{name}")]).ok().filter(|o| o.status.success())?;
            // Every line end is one the reader sees, and so is every hidden character.
            let notes = text(&out).replace("\r\n", "\n").replace(['\r', '\u{2028}', '\u{2029}', '\u{85}'], "\n");
            Some((name, crate::util::truncate_middle(&crate::hidden_text::reveal(&notes), MAX_NOTES_CHARS))).filter(|(_, t)| !t.is_empty())
        })
    }

    pub(crate) fn head(&self) -> Result<String> {
        self.git_text(&["rev-parse", "--verify", &format!("{}^{{commit}}", self.branch_ref())])
    }

    pub(crate) fn checked_out_head(&self) -> Option<String> {
        if dunce::canonicalize(&self.path).ok()? != self.path || dunce::canonicalize(&self.git_dir).ok()? != self.git_dir {
            return None;
        }
        let mut cmd = git_command();
        cmd.current_dir(&self.path)
            .arg("--git-dir").arg(&self.git_dir).arg("--work-tree").arg(&self.path)
            .args(["rev-parse", "--verify", "HEAD^{commit}"])
            .env("GIT_OPTIONAL_LOCKS", "0").env("GIT_NO_LAZY_FETCH", "1").env("GIT_ALLOW_PROTOCOL", "")
            .env("GIT_CONFIG_NOSYSTEM", "1").env("GIT_CONFIG_GLOBAL", "/dev/null");
        let output = finish_within(cmd, None, std::time::Duration::from_millis(300)).ok()?;
        let id = text(&output);
        (output.status.success() && matches!(id.len(), 40 | 64) && id.bytes().all(|b| b.is_ascii_hexdigit()) && id.bytes().any(|b| b != b'0'))
            .then(|| id.to_ascii_lowercase())
    }

    /// The copy's files right now, as a tree. Works on a spare index, so looking changes nothing.
    fn snapshot(&self) -> Result<(String, Vec<String>)> {
        self.snapshot_filtering(true)
    }

    fn snapshot_filtering(&self, strict: bool) -> Result<(String, Vec<String>)> {
        let index = self.git_dir.join(format!("heron-index-{}", uuid::Uuid::new_v4().simple()));
        let own = self.git_dir.join("index");
        std::fs::copy(&own, &index).context("reading the copy's index")?;
        // git compares a file with the index's own time to know whether it may have changed in the
        // same second. A newer time would hide an edit made right after the index was written.
        let same_time = std::fs::File::options().write(true).open(&index).and_then(|f| f.set_modified(own.metadata()?.modified()?));
        same_time.context("reading the copy's index")?;
        let recorded = self.record_files(strict, &index);
        let _ = std::fs::remove_file(&index);
        recorded
    }

    fn record_files(&self, strict: bool, index: &Path) -> Result<(String, Vec<String>)> {
        let staged = checked("git ls-files", self.git_filtering(strict, Some(index), &["ls-files", "-s", "-z"], None)?)?;
        let submodules: HashSet<Vec<u8>> = staged.stdout.split(|b| *b == 0).filter(|l| l.starts_with(b"160000 ")).filter_map(|l| l.iter().position(|b| *b == b'\t').map(|i| l[i + 1..].to_vec())).collect();
        let touched = checked("git ls-files", self.git_filtering(strict, Some(index), &["ls-files", "-z", "-m", "-o", "-d", "--exclude-standard"], None)?)?;
        let (mut paths, mut skipped, mut seen) = (Vec::new(), Vec::new(), HashSet::new());
        for path in touched.stdout.split(|b| *b == 0).filter(|p| !p.is_empty()) {
            if !seen.insert(path) || submodules.contains(path) {
                continue;
            }
            // git names an untracked folder, with a slash, only when it is a repository of its own.
            if path.ends_with(b"/") {
                skipped.push(String::from_utf8_lossy(path).into_owned());
                continue;
            }
            paths.extend_from_slice(path);
            paths.push(0);
        }
        checked("git update-index", self.git_filtering(strict, Some(index), &["update-index", "--add", "--remove", "--replace", "-z", "--stdin"], Some(&paths))?)?;
        Ok((text(&checked("git write-tree", self.git_filtering(strict, Some(index), &["write-tree"], None)?)?), skipped))
    }

    fn files_between(&self, from: &str, to: &str) -> Result<Vec<ChangedFile>> {
        let names = checked("git diff-tree", self.git(None, &["diff-tree", "-r", "-z", "--no-renames", "--name-status", from, to], None)?)?;
        let counts = checked("git diff-tree", self.git(None, &["diff-tree", "-r", "-z", "--no-renames", "--no-ext-diff", "--no-textconv", "--numstat", from, to], None)?)?;
        let mut lines = std::collections::HashMap::new();
        for row in String::from_utf8_lossy(&counts.stdout).split('\0') {
            let mut cols = row.splitn(3, '\t');
            if let (Some(a), Some(r), Some(path)) = (cols.next(), cols.next(), cols.next()) {
                lines.insert(path.to_string(), (a.parse().ok(), r.parse().ok()));
            }
        }
        let names = String::from_utf8_lossy(&names.stdout).into_owned();
        let mut fields = names.split('\0');
        let mut out = Vec::new();
        while let (Some(status), Some(path)) = (fields.next().filter(|s| !s.is_empty()), fields.next()) {
            let (added, removed) = lines.get(path).copied().unwrap_or((None, None));
            let status = match status {
                "A" => "created",
                "D" => "deleted",
                _ => "changed",
            };
            out.push(ChangedFile { path: path.to_string(), status, added, removed });
        }
        Ok(out)
    }

    /// The whole patch between two trees, however long.
    fn patch_between(&self, from: &str, to: &str) -> Result<String> {
        let out = self.git(None, &["diff-tree", "-r", "-p", "--no-renames", "--no-ext-diff", "--no-textconv", "--no-color", from, to], None)?;
        Ok(String::from_utf8_lossy(&checked("git diff-tree", out)?.stdout).into_owned())
    }

    /// Refuse `tree` when this is Heron's own code and the change is one Heron may not make to itself.
    /// It reads what git recorded, and the rules of the program that is running.
    fn check_own(&self, tree: &str) -> Result<()> {
        let Some(own) = &self.own else { return Ok(()) };
        let files = self.files_between(&self.base, tree)?;
        let why = match own {
            Own::Change => own_change::refusal(&files, &self.patch_between(&self.base, tree)?),
            Own::Release { version, date } => {
                let text = |at: &str, path: &str| -> Result<String> { Ok(String::from_utf8(checked("git cat-file", self.git(None, &["cat-file", "blob", &format!("{at}:{path}")], None)?)?.stdout)?) };
                let planned = crate::own_code::release::plan(version, date, &|path| text(&self.base, path))?;
                let same = files.len() == planned.len() && files.iter().all(|f| f.status == "changed") && planned.iter().all(|(path, now)| text(tree, path).is_ok_and(|t| t == *now));
                (!same && !files.is_empty()).then(|| "This is no longer only the version change Heron wrote. Throw it away and ask Heron to prepare the release again.".to_string())
            }
        };
        why.map_or(Ok(()), refuse)
    }

    /// Commits on the project's branch that the copy does not have.
    fn behind(&self) -> usize {
        if self.from_branch.is_empty() || self.merging.is_some() {
            return 0;
        }
        let range = format!("{}..refs/heads/{}", self.branch_ref(), self.from_branch);
        self.git_text(&["rev-list", "--count", &range]).ok().and_then(|n| n.parse().ok()).unwrap_or(0)
    }

    /// Commit `tree` on the branch and make the copy's index match it.
    fn commit_tree(&self, tree: &str, parents: &[&str], message: &str) -> Result<String> {
        let mut args = identity(&self.project);
        args.extend(["commit-tree", tree]);
        for p in parents {
            args.extend(["-p", p]);
        }
        args.extend(["-F", "-"]);
        let commit = text(&checked("git commit-tree", self.git(None, &args, Some(message.as_bytes()))?)?);
        checked("git update-ref", self.git(None, &["update-ref", "-m", "heron: save", &self.branch_ref(), &commit, parents[0]], None)?)?;
        checked("git read-tree", self.git(None, &["read-tree", tree], None)?)?;
        let _ = self.git(None, &["update-index", "-q", "--refresh"], None);
        Ok(commit)
    }
}

// ---------------- what the owner can do ----------------

fn slug(name: &str) -> String {
    let mut out = String::new();
    for c in name.chars().flat_map(char::to_lowercase) {
        if c.is_ascii_alphanumeric() {
            out.push(c);
        } else if !out.is_empty() && !out.ends_with('-') {
            out.push('-');
        }
        if out.len() >= 40 {
            break;
        }
    }
    let out = out.trim_matches('-').to_string();
    if out.is_empty() { "work".into() } else { out }
}

/// The git project that holds `folder`, when Heron may work there.
fn project_at(cfg: &Config, folder: &Path) -> Result<PathBuf> {
    let folder = dunce::canonicalize(folder).map_err(|_| Refused::Other(format!("There is no folder at {}.", folder.display())))?;
    crate::permissions::check_workspace(&folder, cfg)?;
    let top = in_project(&folder, &["rev-parse", "--show-toplevel"])?;
    if !top.status.success() {
        return refuse(format!("{} is not in a git project, so it can't be copied this way.", folder.display()));
    }
    let project = dunce::canonicalize(text(&top))?;
    crate::permissions::check_workspace(&project, cfg)?;
    Ok(project)
}

fn on_branch(project: &Path) -> String {
    in_project(project, &["symbolic-ref", "--short", "-q", "HEAD"]).map(|o| text(&o)).unwrap_or_default()
}

/// The branches a copy can start from: the one the project is on, then the others with the newest
/// work first. Those on GitHub are as this computer last saw them.
pub fn branches(cfg: &Config, folder: &Path) -> Result<Vec<String>> {
    let project = project_at(cfg, folder)?;
    let mut out: Vec<String> = Some(on_branch(&project)).filter(|b| !b.is_empty()).into_iter().collect();
    let listed = project_text(&project, &["for-each-ref", "--sort=-committerdate", &format!("--count={MAX_BRANCHES}"), "--format=%(refname)", "refs/heads", "refs/remotes/origin"])?;
    for name in listed.lines().filter_map(|r| r.strip_prefix("refs/heads/").or_else(|| r.strip_prefix("refs/remotes/origin/"))) {
        if name != "HEAD" && !out.iter().any(|b| b == name) {
            out.push(name.to_string());
        }
    }
    Ok(out)
}

/// The last commit of a branch: the one on this computer, or else the one on the project's remote,
/// which is fetched first. The project's own branches stay as they are.
fn tip(project: &Path, branch: &str) -> Result<String> {
    if !in_project(project, &["check-ref-format", "--branch", branch])?.status.success() || branch.starts_with('-') || branch.starts_with('@') {
        return refuse(format!("{branch:?} is not the name of a branch."));
    }
    let commit = |r: String| in_project(project, &["rev-parse", "-q", "--verify", &format!("{r}^{{commit}}")]).ok().filter(|o| o.status.success()).map(|o| text(&o));
    if let Some(found) = commit(format!("refs/heads/{branch}")) {
        return Ok(found);
    }
    let kept = format!("refs/heron/remote/{branch}");
    let fetched = in_project(project, &["fetch", "--quiet", "--no-tags", "--no-write-fetch-head", "--no-recurse-submodules", "origin", &format!("+refs/heads/{branch}:{kept}")])?.status.success();
    match fetched.then(|| commit(kept)).flatten().or_else(|| commit(format!("refs/remotes/origin/{branch}"))) {
        Some(found) => Ok(found),
        None => refuse(format!("There is no branch {branch} in this project, here or on its remote.")),
    }
}

/// Give a new conversation its own copy of the project at `folder`, from the project's last commit.
/// Returns the copy and how many files in the project are not committed, which the copy lacks.
pub fn create(store: &Store, cfg: &Config, session_id: &str, folder: &Path, name: &str) -> Result<(ProjectCopy, usize)> {
    create_from(store, cfg, session_id, folder, name, None)
}

/// [`create`], from the last commit of `start`. The copy's pull request then goes into that branch.
pub fn create_from(store: &Store, cfg: &Config, session_id: &str, folder: &Path, name: &str, start: Option<&str>) -> Result<(ProjectCopy, usize)> {
    create_at(store, cfg, session_id, folder, name, start.map(Start::Branch), None)
}

/// A copy of Heron's own code for Heron to change. It starts from the newest published code, or from
/// what this computer has when that can't be reached.
pub fn create_own(store: &Store, cfg: &Config, session_id: &str, folder: &Path, name: &str, own: Own) -> Result<ProjectCopy> {
    if !own_change::is_heron(folder) {
        return refuse(format!("There is no copy of Heron's code at {}. Choose its folder on the Evolution page.", folder.display()));
    }
    Ok(create_at(store, cfg, session_id, folder, name, Some(Start::Published), Some(own))?.0)
}

enum Start<'a> {
    Branch(&'a str),
    /// The project's main branch as its remote has it now.
    Published,
}

/// The newest commit of `branch` on the project's remote: fetched now, or as last seen.
fn published_tip(project: &Path, branch: &str) -> Option<String> {
    let kept = format!("refs/heron/remote/{branch}");
    let _ = in_project(project, &["fetch", "--quiet", "--no-tags", "--no-write-fetch-head", "--no-recurse-submodules", "origin", &format!("+refs/heads/{branch}:{kept}")]);
    [kept, format!("refs/remotes/origin/{branch}")].iter().find_map(|r| in_project(project, &["rev-parse", "-q", "--verify", &format!("{r}^{{commit}}")]).ok().filter(|o| o.status.success()).map(|o| text(&o)))
}

fn create_at(store: &Store, cfg: &Config, session_id: &str, folder: &Path, name: &str, start: Option<Start<'_>>, own: Option<Own>) -> Result<(ProjectCopy, usize)> {
    if working_in(store, session_id)?.is_some() {
        return refuse("This conversation already has a copy.");
    }
    if !store.load_messages(session_id)?.is_empty() {
        return refuse("Start a new conversation for a copy: this one already worked in another folder.");
    }
    let project = project_at(cfg, folder)?;
    let head = in_project(&project, &["rev-parse", "--verify", "HEAD^{commit}"])?;
    if !head.status.success() {
        return refuse("This project has no commits yet. Commit something first.");
    }
    let current = on_branch(&project);
    let (base, from_branch) = match start {
        Some(Start::Branch(branch)) if branch != current => (tip(&project, branch)?, branch.to_string()),
        Some(Start::Published) => match published_tip(&project, own_change::MAIN) {
            Some(commit) => (commit, own_change::MAIN.to_string()),
            None => (text(&head), current),
        },
        _ => (text(&head), current),
    };
    check_filters(&project, &base, None)?;
    let uncommitted = checked("git status", in_project_plainly(&project, &["status", "--porcelain", "-z", "--no-renames", "--ignore-submodules=all"])?)?.stdout.split(|b| *b == 0).filter(|l| !l.is_empty()).count();

    let id = uuid::Uuid::new_v4().simple().to_string()[..6].to_string();
    let branch = format!("{BRANCHES}{}-{id}", slug(name));
    let project_name = project.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_else(|| "project".into());
    let parent = copies_dir(cfg)?;
    std::fs::create_dir_all(&parent).with_context(|| format!("creating {}", parent.display()))?;
    let parent = dunce::canonicalize(&parent)?;
    if parent.starts_with(&project) {
        return refuse("The folder for copies is inside this project. Set [agent] copies_dir to somewhere else.");
    }
    let path = parent.join(format!("{}-{}-{id}", slug(&project_name), slug(name)));
    crate::permissions::check_workspace(&path, cfg)?;
    let shown = path.to_string_lossy().into_owned();
    checked("Making the copy", in_project_plainly(&project, &["worktree", "add", "--quiet", "-b", &branch, &shown, &base])?)?;
    let git_dir = dunce::canonicalize(project_text(&path, &["rev-parse", "--absolute-git-dir"])?)?;
    let copy = ProjectCopy { session_id: session_id.into(), project, path: dunce::canonicalize(&path)?, git_dir, branch, from_branch, base, merging: None, conflicts: vec![], state: State::Open, created_at: crate::util::now_ts(), own };
    save(store, &copy)?;
    Ok((copy, uncommitted))
}

/// What the copy has that the project does not.
pub fn changes(store: &Store, session_id: &str) -> Result<Changes> {
    let copy = open(store, session_id)?;
    let (tree, skipped) = copy.snapshot()?;
    let files = copy.files_between(&copy.base, &tree)?;
    let patch = copy.patch_between(&copy.base, &tree)?;
    let cut = patch.len() > MAX_PATCH_BYTES;
    let mut end = patch.len().min(MAX_PATCH_BYTES);
    while !patch.is_char_boundary(end) {
        end -= 1;
    }
    let saved = copy.git_text(&["rev-parse", &format!("{}^{{tree}}", copy.branch_ref())])?;
    Ok(Changes { unsaved: saved != tree || copy.merging.is_some(), tree, files, patch: patch[..end].to_string(), patch_cut: cut, behind: copy.behind(), skipped })
}

/// Save what the owner looked at as a commit on the copy's branch. `None` when there is nothing new.
pub fn commit(store: &Store, session_id: &str, seen: &str, message: &str) -> Result<Option<String>> {
    let mut copy = open(store, session_id)?;
    let message = message.trim();
    if message.is_empty() {
        return refuse("Say in a few words what changed.");
    }
    let (tree, _) = copy.snapshot()?;
    if tree != seen {
        return Err(Refused::Changed.into());
    }
    copy.check_own(&tree)?;
    let head = copy.head()?;
    let saved = copy.git_text(&["rev-parse", &format!("{head}^{{tree}}")])?;
    if saved == tree && copy.merging.is_none() {
        return Ok(None);
    }
    let left: Vec<String> = copy.conflicts.iter().filter(|f| std::fs::read(copy.path.join(f)).is_ok_and(|b| has_conflict_marks(&b))).cloned().collect();
    if !left.is_empty() {
        return Err(Refused::Conflicts(left).into());
    }
    let mut parents = vec![head.as_str()];
    parents.extend(copy.merging.as_deref());
    let commit = copy.commit_tree(&tree, &parents, message)?;
    copy.merging = None;
    copy.conflicts.clear();
    save(store, &copy)?;
    Ok(Some(commit))
}

fn has_conflict_marks(bytes: &[u8]) -> bool {
    bytes.split(|b| *b == b'\n').any(|l| l.starts_with(b"<<<<<<< ") || l.starts_with(b">>>>>>> "))
}

/// Merge two commits without touching any folder. Gives the merged tree and the files in conflict,
/// whose text in that tree carries the usual conflict marks.
fn trial_merge(project: &Path, ours: &str, theirs: &str) -> Result<(String, Vec<String>)> {
    let out = in_project_plainly(project, &["merge-tree", "--write-tree", "--name-only", "--no-messages", "-z", ours, theirs])?;
    if !matches!(out.status.code(), Some(0 | 1)) {
        bail!("git could not compare the two versions (git 2.38 or later is needed): {}", String::from_utf8_lossy(&out.stderr).trim());
    }
    let listed = String::from_utf8_lossy(&out.stdout).into_owned();
    let mut fields = listed.split('\0').filter(|f| !f.is_empty());
    let tree = fields.next().ok_or_else(|| anyhow!("git merge-tree gave no result"))?.trim().to_string();
    Ok((tree, fields.map(String::from).collect()))
}

/// Bring the project's newer commits into the copy. Everything must be saved first. Returns the files
/// in conflict: they now carry conflict marks for the conversation to settle, and the next save ends
/// the update.
pub fn update(store: &Store, session_id: &str) -> Result<Vec<String>> {
    let copy = open(store, session_id)?;
    if copy.merging.is_some() {
        return Err(Refused::Conflicts(copy.conflicts).into());
    }
    if copy.from_branch.is_empty() {
        return refuse("The project was on no branch when this copy was made, so there is nothing to update from.");
    }
    let from = format!("refs/heads/{}", copy.from_branch);
    // A copy of a branch that is only on the remote, or of Heron's published code.
    if (copy.own.is_some() && project_text(&copy.project, &["remote", "get-url", "origin"]).is_ok()) || copy.git_text(&["rev-parse", "-q", "--verify", &from]).is_err() {
        let branch = copy.from_branch.clone();
        return update_from_remote(store, session_id, &branch);
    }
    update_to(store, copy, &from)
}

/// [`update`], from `branch` as the project's remote has it now. The project's own branches stay as
/// they are.
pub(crate) fn update_from_remote(store: &Store, session_id: &str, branch: &str) -> Result<Vec<String>> {
    let copy = open(store, session_id)?;
    if copy.merging.is_some() {
        return Err(Refused::Conflicts(copy.conflicts).into());
    }
    checked("git check-ref-format", in_project(&copy.project, &["check-ref-format", "--branch", branch])?)?;
    let kept = format!("refs/heron/remote/{branch}");
    checked("Getting the latest commits", in_project(&copy.project, &["fetch", "--quiet", "--no-tags", "--no-write-fetch-head", "--no-recurse-submodules", &copy.remote(), &format!("+refs/heads/{branch}:{kept}")])?)?;
    update_to(store, copy, &kept)
}

fn update_to(store: &Store, mut copy: ProjectCopy, from: &str) -> Result<Vec<String>> {
    let head = copy.head()?;
    let (tree, _) = copy.snapshot()?;
    if copy.git_text(&["rev-parse", &format!("{head}^{{tree}}")])? != tree {
        return refuse("Save the copy's changes first.");
    }
    let theirs = copy.git_text(&["rev-parse", "--verify", &format!("{from}^{{commit}}")])?;
    if copy.git_text(&["rev-list", "--count", &format!("{head}..{theirs}")])? == "0" {
        return Ok(vec![]);
    }
    let (merged, conflicts) = trial_merge(&copy.project, &head, &theirs)?;
    check_filters(&copy.project, &merged, Some(&tree))?;
    // Recorded first: if Heron stops half-way, the next save still knows it is a merge.
    copy.base = theirs.clone();
    copy.merging = Some(theirs.clone());
    copy.conflicts = conflicts.clone();
    save(store, &copy)?;
    let _ = copy.git(None, &["update-index", "-q", "--refresh"], None);
    if let Err(e) = copy.git(None, &["read-tree", "-m", "-u", &tree, &merged], None).and_then(|o| checked("Updating the copy", o)) {
        // Nothing was written (an ignored file is in the way, say), so it is not a merge after all.
        copy.merging = None;
        copy.conflicts.clear();
        copy.base = copy.git_text(&["merge-base", &head, &theirs])?;
        save(store, &copy)?;
        return Err(e);
    }
    if conflicts.is_empty() {
        let name = from.trim_start_matches("refs/heads/").trim_start_matches("refs/heron/remote/");
        let message = format!("Merge branch '{name}' into {}", copy.branch);
        copy.commit_tree(&merged, &[&head, &theirs], &message)?;
        copy.merging = None;
        save(store, &copy)?;
    }
    Ok(conflicts)
}

/// Bring what the owner looked at into the project's own folder, on the branch it is on now. Unsaved
/// changes are saved first, with `message`. Returns that branch.
pub fn merge(store: &Store, session_id: &str, seen: &str, message: &str) -> Result<String> {
    let copy = open(store, session_id)?;
    let into = text(&in_project(&copy.project, &["symbolic-ref", "--short", "-q", "HEAD"])?);
    if into.is_empty() {
        return refuse("The project is not on a branch right now. Switch it to one first.");
    }
    // The changes were shown against another branch, whose own work would come along unseen.
    if into != copy.from_branch && !copy.from_branch.is_empty() && !in_project(&copy.project, &["merge-base", "--is-ancestor", &copy.base, "HEAD"])?.status.success() {
        return refuse(format!("This copy started from {}, and the project is on {into}. Switch the project to {} first, or publish the copy.", copy.from_branch, copy.from_branch));
    }
    for busy in ["MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "REBASE_HEAD"] {
        if in_project(&copy.project, &["rev-parse", "-q", "--verify", busy])?.status.success() {
            return refuse("The project is in the middle of a merge or a rebase. Finish that first.");
        }
    }
    if changes(store, session_id)?.files.is_empty() {
        return refuse("The project already has everything in this copy.");
    }
    commit(store, session_id, seen, message)?;
    let mut copy = open(store, session_id)?;
    copy.check_own(seen)?;
    if copy.git_text(&["rev-parse", &format!("{}^{{tree}}", copy.branch_ref())])? != seen {
        return Err(Refused::Changed.into());
    }
    let head = copy.head()?;
    let (merged, conflicts) = trial_merge(&copy.project, "HEAD", &head)?;
    if !conflicts.is_empty() {
        return Err(Refused::Conflicts(conflicts).into());
    }
    check_filters(&copy.project, &merged, Some("HEAD"))?;
    let note = format!("Merge {}", copy.branch);
    let mut args = identity(&copy.project);
    args.extend(["merge", "--quiet", "--no-gpg-sign", "-m", &note, &head]);
    let out = in_project_plainly(&copy.project, &args)?;
    if !out.status.success() {
        // git refuses before it writes anything when files not committed in the project are in the way.
        return refuse(format!("The project was left as it was: {}", String::from_utf8_lossy(&out.stderr).trim()));
    }
    copy.base = head;
    save(store, &copy)?;
    Ok(into)
}

/// What publishing did.
#[derive(Debug, Clone, Serialize)]
pub struct Published {
    pub branch: String,
    /// The pull request, when GitHub's `gh` could open one.
    pub url: Option<String>,
    pub note: Option<String>,
}

/// Whether this computer's owner may publish changes to Heron: the folder's remote is the published
/// repository, and GitHub says they may push there. GitHub has the last word either way. This is
/// so that someone else's Heron says plainly that it can't, before it does any work.
fn may_publish(project: &Path, remote: &str) -> Result<()> {
    const NOT_THE_MAKER: &str = "Only Heron's maker publishes changes to Heron. You can keep this one in your own copy of the code: bring it in there.";
    if !goes_to_heron(project, remote) {
        return refuse(NOT_THE_MAKER);
    }
    let said = crate::pull_request::gh(project, &["api", &format!("repos/{}", crate::own_code::REPOSITORY), "--jq", ".permissions.push"])?;
    if said.trim() != "true" {
        return refuse(NOT_THE_MAKER);
    }
    Ok(())
}

/// Whether `folder` is a checkout of the published repository, not of someone's own copy of it.
pub(crate) fn is_herons_own(folder: &Path) -> bool {
    goes_to_heron(folder, "origin")
}

/// By the address as it is written down, or as the owner's git settings spell it out.
fn goes_to_heron(project: &Path, remote: &str) -> bool {
    let written = |key: &str| project_text(project, &["config", &format!("remote.{remote}.{key}")]).ok();
    let address = written("pushurl").or_else(|| written("url"));
    address.is_some_and(|a| own_change::is_official(&a)) || project_text(project, &["remote", "get-url", "--push", remote]).is_ok_and(|a| own_change::is_official(&a))
}

/// [`may_publish`], for the folder of Heron's code.
pub fn may_publish_heron(folder: &Path) -> Result<()> {
    may_publish(folder, "origin")
}

/// Push the copy's branch to the project's remote. What is there must be what was looked at, and
/// saved. Returns the commit that was pushed.
pub(crate) fn push(store: &Store, session_id: &str, seen: &str) -> Result<String> {
    let copy = open(store, session_id)?;
    let (tree, _) = copy.snapshot()?;
    if tree != seen {
        return Err(Refused::Changed.into());
    }
    copy.check_own(&tree)?;
    let head = copy.head()?;
    if copy.merging.is_some() || copy.git_text(&["rev-parse", &format!("{head}^{{tree}}")])? != tree {
        return refuse("Save the copy's changes first.");
    }
    let remote = copy.remote();
    if project_text(&copy.project, &["remote", "get-url", &remote]).is_err() {
        return refuse("This project has no remote to publish to.");
    }
    if copy.own.is_some() {
        may_publish(&copy.project, &remote)?;
    }
    let refspec = format!("{head}:{}", copy.branch_ref());
    checked("Publishing the branch", in_project(&copy.project, &["push", "--quiet", &remote, &refspec])?)?;
    let _ = in_project(&copy.project, &["config", &format!("branch.{}.remote", copy.branch), &remote]);
    let _ = in_project(&copy.project, &["config", &format!("branch.{}.merge", copy.branch), &copy.branch_ref()]);
    Ok(head)
}

/// Push the saved branch and open a pull request with the owner's own `gh`, when it is installed.
/// The next time, the push alone updates that pull request.
pub fn publish(store: &Store, session_id: &str, seen: &str, title: &str, body: &str) -> Result<Published> {
    let copy = open(store, session_id)?;
    let head = push(store, session_id, seen)?;
    let mut done = Published { branch: copy.branch.clone(), url: None, note: None };
    if let Some(open) = crate::pull_request::of(store, session_id)?.filter(|w| !w.ended()) {
        crate::pull_request::opened(store, session_id, &open.url, &head)?;
        done.url = Some(open.url);
        return Ok(done);
    }
    let mut args = vec!["pr", "create", "--head", &copy.branch, "--title", title, "--body", body];
    if !copy.from_branch.is_empty() {
        args.extend(["--base", &copy.from_branch]);
    }
    if copy.own.is_some() {
        args.extend(["--draft", "--repo", crate::own_code::REPOSITORY]);
    }
    match crate::pull_request::gh(&copy.project, &args) {
        Ok(said) => done.url = said.lines().rev().find(|l| l.starts_with("https://")).map(|l| l.trim().to_string()),
        Err(e) => done.note = Some(format!("The branch is published, but no pull request was opened: {e:#}")),
    }
    if let Some(url) = &done.url {
        crate::pull_request::opened(store, session_id, url, &head)?;
    }
    Ok(done)
}

/// What is in the copy and not in the commit that was published.
pub(crate) struct Unpublished {
    pub tree: String,
    /// The files written here. What an update brought in from the project's branch is not listed.
    pub files: Vec<ChangedFile>,
    /// Their whole patch, however long.
    pub patch: String,
    pub nothing: bool,
}

/// The whole of what the copy changed, for work that nobody has looked at.
pub(crate) fn unpublished_from_start(store: &Store, session_id: &str) -> Result<Unpublished> {
    let copy = open(store, session_id)?;
    let (tree, _) = copy.snapshot()?;
    let (files, patch) = (copy.files_between(&copy.base, &tree)?, copy.patch_between(&copy.base, &tree)?);
    Ok(Unpublished { nothing: files.is_empty(), tree, files, patch })
}

/// Compared with `published` itself, not with the branch: where there is no sandbox a command could
/// have committed.
pub(crate) fn unpublished(store: &Store, session_id: &str, published: &str) -> Result<Unpublished> {
    let copy = open(store, session_id)?;
    let (tree, _) = copy.snapshot()?;
    let nothing = copy.merging.is_none() && copy.head()? == published && copy.git_text(&["rev-parse", &format!("{published}^{{tree}}")])? == tree;
    let own: HashSet<String> = copy.files_between(&copy.base, &tree)?.into_iter().map(|f| f.path).collect();
    let mut files = copy.files_between(published, &tree)?;
    files.retain(|f| own.contains(&f.path));
    let mut patch = String::new();
    if !files.is_empty() {
        let mut args = vec!["--literal-pathspecs", "diff-tree", "-r", "-p", "--no-renames", "--no-ext-diff", "--no-textconv", "--no-color", published, &tree, "--"];
        args.extend(files.iter().map(|f| f.path.as_str()));
        patch = String::from_utf8_lossy(&checked("git diff-tree", copy.git(None, &args, None)?)?.stdout).into_owned();
    }
    Ok(Unpublished { tree, files, patch, nothing })
}

/// Throw the copy and its branch away. Refused while the project lacks some of its work, unless
/// `sure`. What git can keep stays under `refs/heron/thrown-away/`, and that commit is returned.
/// Files git ignores (installed packages, `.env`) are gone.
pub fn discard(store: &Store, session_id: &str, sure: bool) -> Result<Option<String>> {
    let mut copy = open(store, session_id)?;
    let mut kept = None;
    if copy.path.is_dir() {
        // Nothing a filter would have changed may stop the owner from throwing a copy away.
        let (tree, skipped) = copy.snapshot_filtering(false)?;
        let work = copy.files_between(&copy.base, &tree)?.len() + skipped.len();
        if work > 0 && !sure {
            return Err(Refused::HasWork(work).into());
        }
        let head = copy.head()?;
        let commit = copy.commit_tree(&tree, &[&head], "Heron: a copy that was thrown away")?;
        let name = copy.branch.rsplit('/').next().unwrap_or("copy");
        checked("git update-ref", copy.git(None, &["update-ref", &format!("refs/heron/thrown-away/{name}"), &commit], None)?)?;
        kept = Some(commit);
        // git checks this link before it removes a copy, and the agent may have changed it.
        let link = copy.path.join(".git");
        let _ = if link.is_dir() && !link.is_symlink() { std::fs::remove_dir_all(&link) } else { std::fs::remove_file(&link) };
        std::fs::write(&link, format!("gitdir: {}\n", copy.git_dir.display()))?;
        let path = copy.path.to_string_lossy().into_owned();
        checked("Removing the copy", in_project(&copy.project, &["worktree", "remove", "--force", &path])?)?;
    } else {
        let _ = in_project(&copy.project, &["worktree", "prune"]);
    }
    copy.state = State::Discarded;
    save(store, &copy)?;
    if kept.is_some() {
        let _ = in_project(&copy.project, &["branch", "-D", "--quiet", &copy.branch]);
    }
    Ok(kept)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[cfg(unix)]
    #[test]
    fn a_git_that_never_finishes_is_stopped_and_said_so() {
        let mut stuck = Command::new("sleep");
        stuck.arg("30");
        let started = std::time::Instant::now();
        let err = finish_within(stuck, None, std::time::Duration::from_millis(200)).unwrap_err().to_string();
        assert!(err.contains("did not finish") && err.contains("was stopped"), "{err}");
        assert!(started.elapsed() < std::time::Duration::from_secs(5), "it does not wait for the program");
        let mut quick = Command::new("sh");
        quick.args(["-c", "cat; echo err >&2"]);
        let out = finish_within(quick, Some(b"in and out"), std::time::Duration::from_secs(20)).unwrap();
        assert_eq!((out.stdout.as_slice(), out.stderr.as_slice()), (&b"in and out"[..], &b"err\n"[..]));
    }

    #[test]
    fn a_patch_is_split_into_its_files() {
        let file = |path: &str| ChangedFile { path: path.into(), status: "changed", added: Some(1), removed: Some(0) };
        let patch = "diff --git a/a.txt b/a.txt\nindex 1..2 100644\n--- a/a.txt\n+++ b/a.txt\n@@ -1 +1,2 @@\n one\n+diff --git a/x b/x\n\
                     diff --git a/link b/link\ndeleted file mode 100644\n--- a/link\n+++ /dev/null\n@@ -1 +0,0 @@\n-text\n\
                     diff --git a/link b/link\nnew file mode 120000\n--- /dev/null\n+++ b/link\n@@ -0,0 +1 @@\n+a.txt\n\
                     diff --git a/p.png b/p.png\nBinary files a/p.png and b/p.png differ\n";
        let mut seen = Changes { tree: String::new(), files: ["a.txt", "link", "p.png"].map(file).into(), patch: patch.into(), patch_cut: false, unsaved: true, behind: 0, skipped: vec![] };
        assert_eq!(
            seen.lines_by_file(),
            [
                (vec!["@@ -1 +1,2 @@", " one", "+diff --git a/x b/x"], false),
                (vec!["@@ -1 +0,0 @@", "-text", "@@ -0,0 +1 @@", "+a.txt"], false),
                (vec![], false),
            ]
        );
        // A patch that was too long says so for the file it stops in and for every file after it.
        seen.patch.truncate(patch.find("+diff").unwrap());
        seen.patch_cut = true;
        assert_eq!(seen.lines_by_file().iter().map(|(lines, cut)| (lines.len(), *cut)).collect::<Vec<_>>(), [(2, true), (0, true), (0, true)]);
    }
}

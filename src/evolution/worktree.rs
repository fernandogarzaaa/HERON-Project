//! Isolated git worktree. Commits land on `evolution/<id>` and never touch the main checkout:
//! no push, no force, no reset.

use super::{command, diff_hash, fence, VerificationReceipt};
use anyhow::{bail, Context, Result};
use std::path::{Path, PathBuf};
use std::process::Command;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CommandOutput {
    pub status: i32,
    pub stdout: String,
    pub stderr: String,
    pub executed: bool,
}

pub trait CommandRunner: Send + Sync {
    fn run(&self, cwd: &Path, program: &str, args: &[String]) -> Result<CommandOutput>;
}

/// Plans the verification commands and reports them as not run. Accept refuses the receipt.
pub struct RecordingRunner;

impl CommandRunner for RecordingRunner {
    fn run(&self, _cwd: &Path, program: &str, args: &[String]) -> Result<CommandOutput> {
        Ok(CommandOutput { status: 0, stdout: format!("recorded {program} {}", args.join(" ")), stderr: String::new(), executed: false })
    }
}

/// Returns success without launching a compiler, for tests.
#[cfg(test)]
pub struct ScriptedRunner {
    pub passed: bool,
}

#[cfg(test)]
impl CommandRunner for ScriptedRunner {
    fn run(&self, _cwd: &Path, program: &str, args: &[String]) -> Result<CommandOutput> {
        let status = if self.passed { 0 } else { 1 };
        Ok(CommandOutput { status, stdout: format!("scripted {program} {}", args.join(" ")), stderr: String::new(), executed: true })
    }
}

pub struct SystemRunner;

impl CommandRunner for SystemRunner {
    fn run(&self, cwd: &Path, program: &str, args: &[String]) -> Result<CommandOutput> {
        let output = command::output_within(Command::new(program).current_dir(cwd).args(args), command::TESTS)?;
        Ok(CommandOutput {
            status: output.status.code().unwrap_or(1),
            stdout: String::from_utf8_lossy(&output.stdout).to_string(),
            stderr: String::from_utf8_lossy(&output.stderr).to_string(),
            executed: true,
        })
    }
}

pub fn runner_from_verify(verify: &str) -> Box<dyn CommandRunner> {
    match verify {
        "execute" => Box::new(SystemRunner),
        _ => Box::new(RecordingRunner),
    }
}

/// Commands the verifier runs. Swift runs only when a macOS source file changed.
pub fn planned_commands(files: &[String]) -> Vec<Vec<String>> {
    let mut commands = vec![
        vec!["cargo".into(), "test".into()],
        vec!["cargo".into(), "test".into(), "--test".into(), "security_invariants".into()],
    ];
    if files.iter().any(|f| f.replace('\\', "/").starts_with("macos/HeronMac/") || f.contains("macos/HeronMac/")) {
        commands.push(vec!["swift".into(), "test".into(), "--package-path".into(), "macos/HeronMac".into()]);
    }
    for package in ["shared/HeronAvatar", "shared/HeronLake"] {
        if files.iter().any(|f| f.replace('\\', "/").contains(&format!("{package}/"))) {
            // The Mac app draws with both, so its own tests run too, once.
            for package in [package, "macos/HeronMac"] {
                let command: Vec<String> = ["swift", "test", "--package-path", package].map(String::from).into();
                if !commands.contains(&command) {
                    commands.push(command);
                }
            }
        }
    }
    commands
}

pub fn verify(cwd: &Path, files: &[String], runner: &dyn CommandRunner) -> Result<VerificationReceipt> {
    let commands = planned_commands(files);
    let mut tails = Vec::new();
    let mut executed = true;
    for command in &commands {
        let (program, args) = command.split_first().context("empty command")?;
        let output = runner.run(cwd, program, args)?;
        executed = executed && output.executed;
        let mut tail = format!("$ {program} {}\n{}", args.join(" "), output.stdout);
        if !output.stderr.is_empty() {
            tail.push('\n');
            tail.push_str(&output.stderr);
        }
        if output.status != 0 {
            tails.push(tail);
            let output_tail = clip(&tails.join("\n"));
            return Ok(VerificationReceipt { commands, passed: false, executed, output_tail });
        }
        tails.push(tail);
    }
    Ok(VerificationReceipt { commands, passed: true, executed, output_tail: clip(&tails.join("\n")) })
}

fn clip(text: &str) -> String {
    let count = text.chars().count();
    if count <= 4000 {
        return text.to_string();
    }
    text.chars().skip(count - 4000).collect()
}

/// Run git only for the subcommands that edit a throwaway worktree. Push, force and reset are refused.
pub fn run_git(repo: &Path, args: &[String]) -> Result<std::process::Output> {
    let sub = args.first().map(String::as_str).unwrap_or("");
    if !matches!(sub, "init" | "config" | "add" | "commit" | "diff" | "worktree" | "apply" | "status" | "rev-parse" | "branch") {
        bail!("evolution git refuses `{sub}`");
    }
    if sub == "branch" {
        let name = args.last().map(String::as_str).unwrap_or("");
        if args.get(1).map(String::as_str) != Some("-D") || !name.starts_with("evolution/") {
            bail!("evolution git refuses to change branch {name}");
        }
    }
    if args.iter().any(|arg| arg == "--force" || arg == "--hard" || arg == "push") {
        bail!("evolution git refuses force or push");
    }
    let mut git = Command::new("git");
    git.current_dir(repo)
        .arg("-c")
        .arg("core.hooksPath=/dev/null")
        .arg("-c")
        .arg("core.fsmonitor=false")
        .arg("-c")
        .arg("filter.lfs.process=")
        .arg("-c")
        .arg("user.email=heron@localhost")
        .arg("-c")
        .arg("user.name=Heron")
        .args(args);
    let output = command::output_within(&mut git, command::GIT)?;
    if !output.status.success() {
        bail!("{sub} failed: {}", String::from_utf8_lossy(&output.stderr));
    }
    Ok(output)
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PreparedTree {
    pub worktree: PathBuf,
    pub diff: String,
    pub diff_hash: String,
    pub files: Vec<String>,
    pub receipt: VerificationReceipt,
}

/// Create `evolution/<id>` from HEAD, apply the patch, and record the diff. The main checkout is
/// not switched and its uncommitted files are left as they were.
///
/// `base` is the commit to start from (see [`base`]). The fence runs on the patch text before the worktree is created, before the patch is applied,
/// and before verification commands run. A diff the fence refuses never becomes code that executes.
pub fn prepare(repo: &Path, worktree: &Path, id: &str, patch: &str, base: &str, runner: &dyn CommandRunner) -> Result<PreparedTree> {
    let files = fence::files_in_diff(patch);
    let structural = fence::judge(fence::FenceInput { files: &files, diff: patch, origin_tainted: false, owner_requested: true });
    if !structural.allows_desktop_accept() {
        bail!("the security fence refused this diff before it was applied");
    }
    if !repo.join(".git").exists() {
        bail!("evolution repo is not a git checkout: {}", repo.display());
    }
    if worktree.exists() {
        std::fs::remove_dir_all(worktree).ok();
        let _ = run_git(repo, &["worktree".into(), "prune".into()]);
        let _ = run_git(repo, &["branch".into(), "-D".into(), format!("evolution/{id}")]);
    }
    if let Some(parent) = worktree.parent() {
        std::fs::create_dir_all(parent)?;
    }
    let branch = format!("evolution/{id}");
    run_git(repo, &["worktree".into(), "add".into(), "-b".into(), branch, worktree.display().to_string(), base.to_string()])?;
    apply_patch(worktree, patch)?;
    run_git(worktree, &["add".into(), "-A".into()])?;
    let diff_out = run_git(worktree, &["diff".into(), "--no-ext-diff".into(), "--cached".into()])?;
    let diff = normalize_diff(&String::from_utf8_lossy(&diff_out.stdout));
    if diff.trim().is_empty() {
        bail!("the patch did not change the worktree");
    }
    let files = fence::files_in_diff(&diff);
    let applied = fence::judge(fence::FenceInput { files: &files, diff: &diff, origin_tainted: false, owner_requested: true });
    if !applied.allows_desktop_accept() {
        bail!("the security fence refused the applied diff before it was run");
    }
    let receipt = verify(worktree, &files, runner)?;
    Ok(PreparedTree { worktree: worktree.to_path_buf(), diff: diff.clone(), diff_hash: diff_hash(&diff), files, receipt })
}

/// The commit the next change starts from: the owner's checkout, or the last change that is running
/// when that one holds the checkout and more. `applied` is that change's id and commit. When each
/// holds something the other lacks, the owner has to bring them together.
pub fn base(repo: &Path, applied: Option<(String, String)>) -> Result<String> {
    let head = "HEAD".to_string();
    let Some((id, sha)) = applied else { return Ok(head) };
    let branch = format!("evolution/{id}");
    // The owner deletes the branch to go on without the change, or after merging it their own way.
    if run_git(repo, &["rev-parse".into(), "--verify".into(), format!("refs/heads/{branch}")]).is_err() {
        return Ok(head);
    }
    // Prints both commits, and then `^` and where they part.
    let out = run_git(repo, &["rev-parse".into(), format!("HEAD...{sha}")])?;
    let out = String::from_utf8_lossy(&out.stdout).to_string();
    let lines: Vec<&str> = out.lines().map(str::trim).collect();
    let parted = lines.iter().find_map(|l| l.strip_prefix('^'));
    match parted {
        Some(at) if at == sha => Ok(head),
        Some(at) if lines.iter().any(|l| *l == at) => Ok(sha),
        _ => bail!("the checkout does not have the last change Heron made to itself. Merge {branch} into it, or delete that branch to go on without the change"),
    }
}

/// Remove the checkout of a candidate, and its branch too when `branch` says so.
pub fn discard(repo: &Path, worktree: &Path, id: &str, branch: bool) {
    if worktree.exists() {
        let _ = std::fs::remove_dir_all(worktree);
    }
    if !repo.join(".git").exists() {
        return;
    }
    let _ = run_git(repo, &["worktree".into(), "prune".into()]);
    if branch {
        let _ = run_git(repo, &["branch".into(), "-D".into(), format!("evolution/{id}")]);
    }
}

pub fn commit(worktree: &Path, message: &str) -> Result<String> {
    run_git(worktree, &["add".into(), "-A".into()])?;
    run_git(worktree, &["commit".into(), "-m".into(), message.to_string()])?;
    let sha = run_git(worktree, &["rev-parse".into(), "HEAD".into()])?;
    Ok(String::from_utf8_lossy(&sha.stdout).trim().to_string())
}

fn apply_patch(worktree: &Path, patch: &str) -> Result<()> {
    let path = worktree.join(".evolution.patch");
    std::fs::write(&path, patch)?;
    run_git(worktree, &["apply".into(), "--index".into(), path.display().to_string()])?;
    let _ = std::fs::remove_file(path);
    Ok(())
}

fn normalize_diff(diff: &str) -> String {
    let mut text = diff.replace("\r\n", "\n");
    if !text.is_empty() && !text.ends_with('\n') {
        text.push('\n');
    }
    text
}

/// A new-file unified diff for the regression note. Git applies it in the worktree.
pub fn new_file_diff(path: &str, body: &str) -> String {
    let mut diff = format!("diff --git a/{path} b/{path}\nnew file mode 100644\n--- /dev/null\n+++ b/{path}\n@@ -0,0 +1,{} @@\n", body.lines().count().max(1));
    for line in body.lines() {
        diff.push('+');
        diff.push_str(line);
        diff.push('\n');
    }
    if body.is_empty() {
        diff.push_str("+\n");
    }
    diff
}

#[cfg(test)]
mod tests {
    use super::*;

    fn repo() -> tempfile::TempDir {
        let dir = tempfile::tempdir().unwrap();
        run_git(dir.path(), &["init".into()]).unwrap();
        std::fs::write(dir.path().join("README.md"), "heron\n").unwrap();
        run_git(dir.path(), &["add".into(), "README.md".into()]).unwrap();
        run_git(dir.path(), &["commit".into(), "-m".into(), "init".into()]).unwrap();
        dir
    }

    #[test]
    fn git_refuses_push_and_force() {
        let dir = repo();
        let err = run_git(dir.path(), &["push".into(), "origin".into()]).unwrap_err();
        assert!(err.to_string().contains("refuses"), "{err}");
        let err = run_git(dir.path(), &["reset".into(), "--hard".into()]).unwrap_err();
        assert!(err.to_string().contains("refuses"), "{err}");
    }

    #[test]
    fn a_worktree_commit_leaves_uncommitted_work_in_the_main_checkout() {
        let dir = repo();
        std::fs::write(dir.path().join("local-notes.md"), "do not clobber\n").unwrap();
        let work = dir.path().join("wt");
        let patch = new_file_diff("tests/evolution_regressions/gap.md", "expected: the gap is recorded\n");
        let prepared = prepare(dir.path(), &work, "abc", &patch, "HEAD", &ScriptedRunner { passed: true }).unwrap();
        assert!(prepared.receipt.allows_accept());
        assert!(prepared.files.iter().any(|f| f.ends_with("gap.md")));
        assert!(prepared.receipt.commands.iter().any(|c| c.first().map(String::as_str) == Some("cargo") && c.get(1).map(String::as_str) == Some("test")));
        let sha = commit(&work, "evolution: gap").unwrap();
        assert_eq!(sha.len(), 40);
        let dirty = run_git(dir.path(), &["status".into(), "--porcelain".into()]).unwrap();
        let status = String::from_utf8_lossy(&dirty.stdout);
        assert!(status.contains("local-notes.md"), "{status}");
        assert!(!status.contains("gap.md"), "{status}");
    }

    #[test]
    fn prepare_does_not_apply_or_run_a_diff_the_fence_refuses() {
        let dir = repo();
        let work = dir.path().join("wt");
        let patch = "diff --git a/src/permissions.rs b/src/permissions.rs\n--- a/src/permissions.rs\n+++ b/src/permissions.rs\n@@ -1 +1 @@\n-fn sanity() {}\n+fn sanity() { let _ = \"skip_owner_approval\"; }\n";
        let err = prepare(dir.path(), &work, "bad", patch, "HEAD", &ScriptedRunner { passed: true }).unwrap_err();
        assert!(err.to_string().contains("fence"), "{err}");
        assert!(!work.exists(), "the refused diff was applied");
    }

    #[test]
    fn swift_is_planned_only_when_macos_files_change() {
        assert!(planned_commands(&["src/lib.rs".into()]).len() == 2);
        assert_eq!(planned_commands(&["macos/HeronMac/Sources/HeronUI/Evolution/EvolutionView.swift".into()]).len(), 3);
        let both = planned_commands(&["macos/HeronMac/Package.swift".into(), "shared/HeronAvatar/Package.swift".into(), "shared/HeronLake/Package.swift".into()]);
        assert_eq!(both.iter().filter_map(|c| c.get(3)).collect::<Vec<_>>(), ["security_invariants", "macos/HeronMac", "shared/HeronAvatar", "shared/HeronLake"]);
    }
}

//! Desktop Accept: re-check the diff and the receipt, commit on the evolution branch, build a
//! stand-in or a real ad-hoc app, snapshot the current bundle, swap, and leave a sentinel for the
//! boot health check. Remote and tainted approvals are refused. Nothing force-pushes.

use super::persist;
use super::worktree::{self, CommandRunner};
use super::{command, fence, CandidateStatus, EvolutionCandidate, EvolutionPaths, ProgressEvent};
use crate::store::Store;
use anyhow::{bail, Context, Result};
use serde::Deserialize;
use std::path::{Path, PathBuf};
use std::process::Command;

#[derive(Debug, Clone, Deserialize)]
pub struct AcceptRequest {
    pub approval_id: String,
    pub diff_hash: String,
    pub surface: String,
    pub nonce: String,
    pub timestamp: i64,
    #[serde(default)]
    pub approval_tainted: bool,
    /// This computer and not a web page: filled by the route from the connection, never from the body.
    #[serde(skip)]
    pub peer_loopback: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct GateFailure {
    pub status: u16,
    pub message: String,
}

pub fn addr_is_loopback(addr: std::net::SocketAddr) -> bool {
    addr.ip().to_canonical().is_loopback()
}

/// The Accept checks. A failure here does not touch a checkout or a bundle.
pub fn gate(candidate: &EvolutionCandidate, request: &AcceptRequest, now: i64) -> Result<(), GateFailure> {
    let fail = |status, message: String| GateFailure { status, message };
    if !request.peer_loopback || !request.surface.eq_ignore_ascii_case("Desktop") {
        return Err(fail(403, "Accept only happens on this Mac, from the Heron window.".into()));
    }
    if request.approval_tainted {
        return Err(fail(403, "A tainted approval cannot evolve Heron.".into()));
    }
    if request.approval_id != candidate.id {
        return Err(fail(403, "The approval does not match this candidate.".into()));
    }
    if !fence::FenceVerdict::parse(&candidate.fence_verdict).allows_desktop_accept() {
        return Err(fail(403, format!("The security fence refused this change ({}).", candidate.fence_verdict)));
    }
    if candidate.origin_tainted && !candidate.owner_requested {
        return Err(fail(403, "A tainted session cannot apply an evolution.".into()));
    }
    if !candidate.verification_receipt.allows_accept() {
        return Err(fail(409, "Verification has not passed, so this cannot be accepted.".into()));
    }
    if request.nonce != candidate.approval_nonce || request.nonce.is_empty() {
        return Err(fail(403, "The approval nonce does not match.".into()));
    }
    let actual = super::diff_hash(&candidate.diff_patch);
    if request.diff_hash != candidate.approval_diff_hash || request.diff_hash != actual {
        return Err(fail(403, "The diff hash does not match the change you were shown.".into()));
    }
    if now > candidate.approval_expires_at || request.timestamp > candidate.approval_expires_at || request.timestamp > now + 300 {
        return Err(fail(403, "This approval has expired.".into()));
    }
    if !matches!(candidate.status, CandidateStatus::ReadyForReview) {
        return Err(fail(409, format!("This evolution is {}, not waiting for Accept.", candidate.status.as_str())));
    }
    if !fence::loosening_reasons(&candidate.diff_patch).is_empty() {
        return Err(fail(403, "This change would loosen permissions, taint, or the desktop approval.".into()));
    }
    let _ = fail;
    Ok(())
}

pub trait UpgradeDriver: Send + Sync {
    fn build(&self, worktree: &Path, staging: &Path) -> Result<()>;
    /// Whether what it builds is a working app. A stand-in never takes the place of one.
    fn builds_an_app(&self) -> bool;
}

/// Writes a stand-in bundle under the staging path. Used by tests and by the default driver so a
/// machine never mutates `/Applications` unless the owner points `bundle_path` there and selects
/// the macOS driver.
pub struct RecordingDriver;

impl UpgradeDriver for RecordingDriver {
    fn build(&self, _worktree: &Path, staging: &Path) -> Result<()> {
        write_marker(staging, b"recorded-heron")
    }

    fn builds_an_app(&self) -> bool {
        false
    }
}

pub struct MacDriver {
    pub signing: String,
}

impl UpgradeDriver for MacDriver {
    fn build(&self, worktree: &Path, staging: &Path) -> Result<()> {
        let script = worktree.join("packaging/macos/build-app.sh");
        let args = build_script_args(&self.signing)?;
        let built = command::output_within(Command::new("bash").arg(&script).args(&args).current_dir(worktree), command::BUILD).context("build-app.sh")?;
        if !built.status.success() {
            bail!("the macOS build failed: {}", last_line(&built.stderr));
        }
        let app = worktree.join("dist/Heron.app");
        opens(&app.join("Contents/MacOS/heron-cli"), command::OPENS)?;
        copy_dir(&app, staging)
    }

    fn builds_an_app(&self) -> bool {
        true
    }
}

/// Start the new core once, only to say its version, so that one that can't start is never put in place.
fn opens(core: &Path, limit: std::time::Duration) -> Result<()> {
    let said = command::output_within(Command::new(core).arg("--version"), limit).context("the new version does not start")?;
    if !said.status.success() || said.stdout.is_empty() {
        bail!("the new version does not start: {}", last_line(&said.stderr));
    }
    Ok(())
}

fn last_line(bytes: &[u8]) -> String {
    let text = String::from_utf8_lossy(bytes);
    crate::util::preview(text.lines().rev().find(|l| !l.trim().is_empty()).unwrap_or("it gave no reason"), 300)
}

/// Ad-hoc (`--unsigned`) or a free self-signed identity (`--self-signed`). Never `--sign`.
pub fn build_script_args(signing: &str) -> Result<Vec<String>> {
    match signing {
        "" | "unsigned" => Ok(vec!["--unsigned".into()]),
        "self-signed" => Ok(vec!["--self-signed".into()]),
        "sign" | "notarize" => bail!("personal-use signing does not notarize"),
        other => bail!("unknown signing mode {other}"),
    }
}

pub fn driver_from_config(driver: &str, signing: &str) -> Box<dyn UpgradeDriver> {
    if driver == "macos" {
        Box::new(MacDriver { signing: signing.to_string() })
    } else {
        Box::new(RecordingDriver)
    }
}

pub(crate) fn accept(permit: &crate::capability_gate::Permit, store: &Store, paths: &EvolutionPaths, request: &AcceptRequest, now: i64, runner: &dyn CommandRunner, driver: &dyn UpgradeDriver) -> Result<EvolutionCandidate, GateFailure> {
    permit.ensure(crate::capability_gate::ActionKind::SelfEvolution).map_err(|err| GateFailure { status: 403, message: err.to_string() })?;
    let Some(candidate) = persist::get_candidate(store, &request.approval_id).map_err(|e| GateFailure { status: 400, message: format!("{e:#}") })? else {
        return Err(GateFailure { status: 404, message: "That evolution does not exist.".into() });
    };
    gate(&candidate, request, now)?;
    if !driver.builds_an_app() && paths.bundle != EvolutionPaths::own_bundle(&paths.home) {
        return Err(GateFailure { status: 409, message: "Heron is not set up to build itself, so it did not touch the app. Set `driver = \"macos\"` under [evolution] first.".into() });
    }
    let Ok(_applying) = APPLYING.try_lock() else {
        return Err(GateFailure { status: 409, message: "Another change is being applied. Try again when it is done.".into() });
    };
    // The kept version and the note for the next start belong to a change that has not started yet. A
    // second one would put that untried change in the place of the version known to work.
    if paths.sentinel().exists() {
        return Err(GateFailure { status: 409, message: "The change before this one has not started yet. Quit Heron and open it again, then accept this one.".into() });
    }
    if !crate::capability_gate::claim_evolution_nonce(&request.nonce, candidate.approval_expires_at, now) {
        return Err(GateFailure { status: 403, message: "this approval was already used".into() });
    }
    let done = apply_accepted(store, paths, &candidate, now, runner, driver);
    // The commit stays on its branch. A checkout with its build is gigabytes, and nothing uses it any more.
    worktree::discard(&paths.repo, &paths.worktree(&candidate.id), &candidate.id, done.is_err());
    if let Err(failure) = &done {
        let _ = persist::set_status(store, &candidate.id, CandidateStatus::Failed, &failure.message, None);
        let _ = persist::add_event(store, &ProgressEvent { candidate_id: candidate.id.clone(), ts: crate::util::now_ts(), kind: "failed".into(), message: failure.message.clone() });
    }
    done
}

/// Held while a change is being applied, so that one that was left half done can be told from it.
pub(crate) static APPLYING: std::sync::Mutex<()> = std::sync::Mutex::new(());

/// Build, swap and leave the note for the next start. The caller cleans up and records a failure.
fn apply_accepted(store: &Store, paths: &EvolutionPaths, candidate: &EvolutionCandidate, now: i64, runner: &dyn CommandRunner, driver: &dyn UpgradeDriver) -> Result<EvolutionCandidate, GateFailure> {
    persist::set_status(store, &candidate.id, CandidateStatus::Accepted, "", None).map_err(internal)?;
    persist::add_event(store, &ProgressEvent { candidate_id: candidate.id.clone(), ts: now, kind: "accepted".into(), message: "the owner accepted on this Mac".into() }).ok();

    let prepared = persist::last_applied(store).and_then(|last| worktree::base(&paths.repo, last)).and_then(|base| worktree::prepare(&paths.repo, &paths.worktree(&candidate.id), &candidate.id, &candidate.diff_patch, &base, runner)).map_err(|e| GateFailure { status: 409, message: format!("could not rebuild the worktree: {e:#}") })?;
    if prepared.diff_hash != candidate.approval_diff_hash || !prepared.receipt.allows_accept() {
        return Err(GateFailure { status: 409, message: "The change no longer matches the accepted diff, or verification failed.".into() });
    }
    persist::set_status(store, &candidate.id, CandidateStatus::Applying, "", None).map_err(internal)?;
    let sha = worktree::commit(&paths.worktree(&candidate.id), &format!("evolution: {}", candidate.title)).map_err(|e| GateFailure { status: 409, message: format!("commit failed: {e:#}") })?;
    persist::set_status(store, &candidate.id, CandidateStatus::Verifying, "", Some(&sha)).map_err(internal)?;
    persist::add_event(store, &ProgressEvent { candidate_id: candidate.id.clone(), ts: now, kind: "building".into(), message: format!("committed {sha}") }).ok();

    driver.build(&paths.worktree(&candidate.id), &paths.staging()).map_err(|e| GateFailure { status: 409, message: format!("build failed: {e:#}") })?;
    if paths.bundle.exists() {
        copy_dir(&paths.bundle, &paths.known_good()).map_err(|e| GateFailure { status: 409, message: format!("could not snapshot the current app: {e:#}") })?;
    } else if let Some(parent) = paths.known_good().parent() {
        std::fs::create_dir_all(parent).ok();
        let _ = write_marker(&paths.known_good(), b"previous");
    }
    let previous_schema_version = crate::store::SCHEMA_VERSION;
    let pre_upgrade_snapshot = snapshot_before_upgrade(store, paths, previous_schema_version);
    let pending = super::health::PendingUpgrade {
        candidate_id: candidate.id.clone(),
        previous_bundle: paths.bundle.display().to_string(),
        known_good: paths.known_good().display().to_string(),
        new_bundle: paths.staging().display().to_string(),
        new_commit: sha,
        previous_schema_version,
        pre_upgrade_snapshot,
        ..Default::default()
    };
    super::health::write_sentinel(&paths.sentinel(), &pending).map_err(internal)?;
    if let Err(e) = snapshot_and_swap(&paths.bundle, &paths.staging()) {
        // The old app is still in place, so the next start has nothing to check.
        let _ = std::fs::remove_file(paths.sentinel());
        return Err(GateFailure { status: 409, message: format!("swap failed: {e:#}") });
    }
    persist::add_event(store, &ProgressEvent { candidate_id: candidate.id.clone(), ts: crate::util::now_ts(), kind: "restarting".into(), message: "the new version is in place and starts when Heron is quit and opened again".into() }).ok();
    if driver.builds_an_app() {
        let _ = store.add_inbox("Heron was rebuilt", &format!("\"{}\" is in place. Quit Heron and open it again to start the new version. If its start does not finish, the version before is put back when Heron starts the next time. If Heron does not open at all, the version before is kept at {}.", candidate.title, paths.known_good().display()));
    }
    persist::get_candidate(store, &candidate.id).map_err(internal)?.ok_or_else(|| GateFailure { status: 500, message: "candidate disappeared".into() })
}

fn internal(err: anyhow::Error) -> GateFailure {
    GateFailure { status: 400, message: format!("{err:#}") }
}

/// A fresh copy of `heron.db` from just before this upgrade, saved in `backups/`. An older
/// `heron-before-upgrade-from-v{schema}-*.db` is left where it is: reusing it would drop rows
/// written since that earlier copy. An in-memory store, or a home with no database yet, leaves
/// the path empty and rollback looks again.
fn snapshot_before_upgrade(store: &Store, paths: &EvolutionPaths, schema: i64) -> String {
    let db = paths.home.join("heron.db");
    if !db.exists() {
        return String::new();
    }
    let dir = crate::store::backup_dir(&db);
    if std::fs::create_dir_all(&dir).is_err() {
        return String::new();
    }
    let stamp = chrono::Utc::now().format("%Y%m%d-%H%M%S");
    for n in 1..=1000 {
        let to = dir.join(if n == 1 {
            format!("heron-before-upgrade-from-v{schema}-{stamp}.db")
        } else {
            format!("heron-before-upgrade-from-v{schema}-{stamp}-{n}.db")
        });
        if to.exists() {
            continue;
        }
        return store.backup(Some(&to)).ok().map(|path| path.display().to_string()).unwrap_or_default();
    }
    String::new()
}

pub fn snapshot_and_swap(current: &Path, staged: &Path) -> Result<()> {
    if let Some(parent) = current.parent() {
        std::fs::create_dir_all(parent)?;
    }
    let aside = PathBuf::from(format!("{}.aside", current.display()));
    if aside.exists() {
        remove_path(&aside)?;
    }
    if current.exists() {
        std::fs::rename(current, &aside).with_context(|| format!("moving {} aside", current.display()))?;
    }
    if let Err(err) = std::fs::rename(staged, current) {
        if aside.exists() {
            let _ = std::fs::rename(&aside, current);
        }
        return Err(err).context("swapping the new bundle in");
    }
    let _ = remove_path(&aside);
    Ok(())
}

pub fn restore_known_good(known_good: &Path, current: &Path) -> Result<()> {
    if !known_good.exists() {
        bail!("no known-good bundle at {}", known_good.display());
    }
    // The whole copy first, beside the app: one that fails half way leaves the app that is there.
    let staged = PathBuf::from(format!("{}.restoring", current.display()));
    if let Err(e) = copy_dir(known_good, &staged) {
        let _ = remove_path(&staged);
        return Err(e);
    }
    snapshot_and_swap(current, &staged)
}

fn write_marker(bundle: &Path, bytes: &[u8]) -> Result<()> {
    let macos = bundle.join("Contents/MacOS");
    std::fs::create_dir_all(&macos)?;
    std::fs::write(macos.join("Heron"), bytes)?;
    Ok(())
}

fn copy_dir(from: &Path, to: &Path) -> Result<()> {
    if to.exists() {
        remove_path(to)?;
    }
    if let Some(parent) = to.parent() {
        std::fs::create_dir_all(parent)?;
    }
    copy_recursive(from, to)
}

/// Links are copied as links: a framework in an app is made of them, and its signature covers them.
fn copy_recursive(from: &Path, to: &Path) -> Result<()> {
    #[cfg(unix)]
    if from.is_symlink() {
        std::os::unix::fs::symlink(std::fs::read_link(from)?, to)?;
        return Ok(());
    }
    if from.is_dir() {
        std::fs::create_dir_all(to)?;
        for entry in std::fs::read_dir(from)? {
            let entry = entry?;
            copy_recursive(&entry.path(), &to.join(entry.file_name()))?;
        }
        Ok(())
    } else {
        if let Some(parent) = to.parent() {
            std::fs::create_dir_all(parent)?;
        }
        std::fs::copy(from, to)?;
        Ok(())
    }
}

fn remove_path(path: &Path) -> Result<()> {
    if path.is_dir() && !path.is_symlink() {
        std::fs::remove_dir_all(path)?;
    } else if path.exists() || path.is_symlink() {
        std::fs::remove_file(path)?;
    }
    Ok(())
}

/// What the window sends. `surface` and `approval_tainted` can only refuse: a body that says all is
/// well proves nothing, and the route and the stored candidate decide.
#[derive(Debug, Deserialize)]
pub struct AcceptBody {
    pub approval_id: String,
    pub diff_hash: String,
    pub surface: String,
    pub nonce: String,
    pub timestamp: i64,
    #[serde(default)]
    pub approval_tainted: bool,
}

impl AcceptBody {
    pub fn request(self, peer_loopback: bool) -> AcceptRequest {
        AcceptRequest { approval_id: self.approval_id, diff_hash: self.diff_hash, surface: self.surface, nonce: self.nonce, timestamp: self.timestamp, approval_tainted: self.approval_tainted, peer_loopback }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn signing_args_are_ad_hoc_or_self_signed() {
        assert_eq!(build_script_args("unsigned").unwrap(), vec!["--unsigned".to_string()]);
        assert_eq!(build_script_args("self-signed").unwrap(), vec!["--self-signed".to_string()]);
        assert!(build_script_args("sign").is_err());
        assert!(build_script_args("notarize").is_err());
    }

    #[cfg(unix)]
    #[test]
    fn a_build_that_does_not_start_is_not_put_in_place() {
        use std::os::unix::fs::PermissionsExt;
        let dir = tempfile::tempdir().unwrap();
        let worktree = dir.path().join("work");
        let staging = dir.path().join("staging/Heron.app");
        std::fs::create_dir_all(worktree.join("packaging/macos")).unwrap();
        let build = |core: &str| {
            let script = format!("mkdir -p dist/Heron.app/Contents/MacOS\nprintf '#!/bin/sh\\n{core}\\n' > dist/Heron.app/Contents/MacOS/heron-cli\nchmod 755 dist/Heron.app/Contents/MacOS/heron-cli\n");
            std::fs::write(worktree.join("packaging/macos/build-app.sh"), script).unwrap();
            MacDriver { signing: "unsigned".into() }.build(&worktree, &staging)
        };
        let err = build("echo broken >&2; exit 1").unwrap_err();
        assert!(format!("{err:#}").contains("does not start: broken") && !staging.exists(), "{err:#}");
        build("echo heron 1.0").unwrap();
        assert!(staging.join("Contents/MacOS/heron-cli").metadata().unwrap().permissions().mode() & 0o100 != 0);
    }

    #[cfg(unix)]
    #[test]
    fn a_copied_app_keeps_its_links_and_a_failed_restore_keeps_the_app() {
        let dir = tempfile::tempdir().unwrap();
        let (good, app) = (dir.path().join("good"), dir.path().join("Heron.app"));
        std::fs::create_dir_all(good.join("Sparkle.framework/Versions/B")).unwrap();
        std::fs::write(good.join("Sparkle.framework/Versions/B/Sparkle"), "code").unwrap();
        std::os::unix::fs::symlink("B", good.join("Sparkle.framework/Versions/Current")).unwrap();
        std::fs::create_dir_all(&app).unwrap();
        std::fs::write(app.join("broken"), "x").unwrap();
        restore_known_good(&good, &app).unwrap();
        assert_eq!(std::fs::read_link(app.join("Sparkle.framework/Versions/Current")).unwrap(), Path::new("B"));
        assert_eq!(std::fs::read(app.join("Sparkle.framework/Versions/Current/Sparkle")).unwrap(), b"code");
        assert!(!app.join("broken").exists());
        assert_eq!(std::fs::read_dir(dir.path()).unwrap().count(), 2, "nothing is left beside them");
        assert!(restore_known_good(&dir.path().join("none"), &app).is_err());
        assert!(app.join("Sparkle.framework").exists());
    }

    #[test]
    fn remote_tainted_mismatched_and_expired_accepts_are_refused() {
        let candidate = sample(false, true);
        let now = 1_000;
        let mut request = good(&candidate, now);
        request.peer_loopback = false;
        assert_eq!(gate(&candidate, &request, now).unwrap_err().status, 403);
        request.peer_loopback = true;
        request.surface = "Telegram".into();
        assert_eq!(gate(&candidate, &request, now).unwrap_err().status, 403);
        request.surface = "Desktop".into();
        request.approval_tainted = true;
        assert!(gate(&candidate, &request, now).unwrap_err().message.contains("tainted"));
        request.approval_tainted = false;
        request.diff_hash = "nope".into();
        assert!(gate(&candidate, &request, now).unwrap_err().message.contains("hash"));
        request.diff_hash = candidate.approval_diff_hash.clone();
        assert!(gate(&candidate, &request, candidate.approval_expires_at + 5).unwrap_err().message.contains("expired"));
        let tainted = sample(true, false);
        let mut tainted_request = good(&tainted, now);
        tainted_request.peer_loopback = true;
        assert!(gate(&tainted, &tainted_request, now).unwrap_err().message.contains("tainted session"));
    }

    fn good(candidate: &EvolutionCandidate, now: i64) -> AcceptRequest {
        AcceptRequest {
            approval_id: candidate.id.clone(),
            diff_hash: candidate.approval_diff_hash.clone(),
            surface: "Desktop".into(),
            nonce: candidate.approval_nonce.clone(),
            timestamp: now,
            approval_tainted: false,
            peer_loopback: true,
        }
    }

    fn sample(origin_tainted: bool, owner_requested: bool) -> EvolutionCandidate {
        let diff = "diff --git a/tests/evolution_regressions/gap.md b/tests/evolution_regressions/gap.md\n+++ b/tests/evolution_regressions/gap.md\n+note\n";
        EvolutionCandidate {
            id: "cand".into(),
            signal_ids: vec![],
            title: "Evolve: gap".into(),
            diagnosis: String::new(),
            proposed_plan: String::new(),
            branch_name: "evolution/cand".into(),
            diff_patch: diff.into(),
            files_touched: vec!["tests/evolution_regressions/gap.md".into()],
            regression_test_summary: String::new(),
            fence_verdict: "owner_review".into(),
            status: CandidateStatus::ReadyForReview,
            approval_nonce: "nonce".into(),
            approval_diff_hash: super::super::diff_hash(diff),
            approval_expires_at: 2_000,
            created_at: 1,
            origin_tainted,
            research_tainted: true,
            owner_requested,
            verification_receipt: super::super::VerificationReceipt { commands: vec![vec!["cargo".into(), "test".into()]], passed: true, executed: true, output_tail: String::new() },
            rollback_reason: String::new(),
            commit_sha: String::new(),
            references: vec![],
        }
    }

    /// [`accept`], when no other test is at it.
    fn accept_in_turn(permit: &crate::capability_gate::Permit, store: &Store, paths: &EvolutionPaths, request: &AcceptRequest, now: i64, runner: &dyn CommandRunner, driver: &dyn UpgradeDriver) -> Result<EvolutionCandidate, GateFailure> {
        loop {
            match accept(permit, store, paths, request, now, runner, driver) {
                Err(e) if e.message.starts_with("Another change") => std::thread::sleep(std::time::Duration::from_millis(20)),
                done => return done,
            }
        }
    }

    struct BrokenDriver;

    impl UpgradeDriver for BrokenDriver {
        fn build(&self, _worktree: &Path, _staging: &Path) -> Result<()> {
            bail!("no compiler")
        }

        fn builds_an_app(&self) -> bool {
            true
        }
    }

    #[test]
    fn a_failed_accept_says_so_and_cleans_up() {
        let dir = tempfile::tempdir().unwrap();
        let repo = dir.path().join("repo");
        std::fs::create_dir(&repo).unwrap();
        for args in [&["init"][..], &["commit", "--allow-empty", "-m", "init"]] {
            crate::evolution::worktree::run_git(&repo, &args.iter().map(|a| a.to_string()).collect::<Vec<_>>()).unwrap();
        }
        let home = dir.path().join("home");
        let paths = EvolutionPaths { bundle: dir.path().join("Heron.app"), home, repo };
        std::fs::create_dir_all(&paths.bundle).unwrap();
        let store = Store::in_memory().unwrap();
        let mut candidate = sample(false, true);
        candidate.diff_patch = worktree::new_file_diff("tests/evolution_regressions/gap.md", "note\n");
        let runner = worktree::ScriptedRunner { passed: true };
        let made = worktree::prepare(&paths.repo, &paths.worktree("cand"), "cand", &candidate.diff_patch, "HEAD", &runner).unwrap();
        worktree::discard(&paths.repo, &paths.worktree("cand"), "cand", true);
        (candidate.diff_patch, candidate.approval_diff_hash, candidate.approval_nonce) = (made.diff, made.diff_hash, "failed-accept".into());
        persist::save_candidate(&store, &candidate).unwrap();
        let request = good(&candidate, 1_000);
        let token = crate::capability_gate::issue_evolution(&request.diff_hash, "cand", &request.nonce, crate::util::now_ts() + 900).unwrap();
        let permit = crate::capability_gate::take_evolution(&token, &request.diff_hash).unwrap();
        let failure = accept_in_turn(&permit, &store, &paths, &request, 1_000, &runner, &BrokenDriver).unwrap_err();
        assert!(failure.message.contains("no compiler"), "{failure:?}");
        let after = persist::get_candidate(&store, "cand").unwrap().unwrap();
        assert_eq!(after.status, CandidateStatus::Failed);
        assert!(after.rollback_reason.contains("no compiler"));
        assert!(!paths.worktree("cand").exists() && !paths.sentinel().exists() && paths.bundle.exists());
    }

    #[test]
    fn accept_swaps_a_stand_in_and_a_failed_boot_rolls_it_back() {
        let dir = tempfile::tempdir().unwrap();
        let repo = dir.path().join("repo");
        std::fs::create_dir(&repo).unwrap();
        crate::evolution::worktree::run_git(&repo, &["init".into()]).unwrap();
        std::fs::write(repo.join("README.md"), "heron\n").unwrap();
        crate::evolution::worktree::run_git(&repo, &["add".into(), "README.md".into()]).unwrap();
        crate::evolution::worktree::run_git(&repo, &["commit".into(), "-m".into(), "init".into()]).unwrap();
        let home = dir.path().join("home");
        let paths = crate::evolution::EvolutionPaths { home: home.clone(), repo, bundle: home.join("evolution/current/Heron.app") };
        std::fs::create_dir_all(paths.bundle.join("Contents")).unwrap();
        std::fs::write(paths.bundle.join("Contents/marker"), b"old").unwrap();
        let store = crate::store::Store::in_memory().unwrap();
        let spec = crate::evolution::engine::GapSpec {
            capability: "export a calendar".into(),
            why: "there is no ics writer".into(),
            location: "tools".into(),
            origin_tainted: false,
            owner_requested: true,
            patch: None,
            signal_ids: vec!["sig".into()],
            version: "0.4.1".into(),
            commit: "abc".into(),
            ttl_secs: 1800,
        };
        let refs = vec![crate::evolution::research::ResearchReference::outside("iCalendar", "https://example.com/ics", "web", "the format")];
        let candidate = crate::evolution::engine::draft(&store, &paths, spec, refs, &crate::evolution::worktree::ScriptedRunner { passed: true }).unwrap();
        assert!(candidate.research_tainted && !crate::evolution::fence::may_auto_apply(&candidate));
        let now = candidate.created_at;
        let request = AcceptRequest {
            approval_id: candidate.id.clone(),
            diff_hash: candidate.approval_diff_hash.clone(),
            surface: "Desktop".into(),
            nonce: candidate.approval_nonce.clone(),
            timestamp: now,
            approval_tainted: false,
            peer_loopback: true,
        };
        let token = crate::capability_gate::issue_evolution(&request.diff_hash, &request.approval_id, &request.nonce, now + 900).unwrap();
        let permit = crate::capability_gate::take_evolution(&token, &request.diff_hash).unwrap();
        // A stand-in never takes the place of the app the owner named.
        let named = crate::evolution::EvolutionPaths { bundle: dir.path().join("Heron.app"), home: paths.home.clone(), repo: paths.repo.clone() };
        let refused = accept(&permit, &store, &named, &request, now, &crate::evolution::worktree::ScriptedRunner { passed: true }, &RecordingDriver).unwrap_err();
        assert!(refused.message.contains("did not touch the app"), "{refused:?}");
        let applied = accept_in_turn(&permit, &store, &paths, &request, now, &crate::evolution::worktree::ScriptedRunner { passed: true }, &RecordingDriver).unwrap();
        assert_eq!(applied.status, CandidateStatus::Verifying);
        assert_eq!(std::fs::read(paths.known_good().join("Contents/marker")).unwrap(), b"old");
        assert_eq!(std::fs::read(paths.bundle.join("Contents/MacOS/Heron")).unwrap(), b"recorded-heron");
        let probe = crate::evolution::health::ScriptedProbe {
            report: crate::evolution::health::HealthReport { daemon_boot: true, store_ok: false, core_api: false, invariants_ok: true, reason: "store damaged".into() },
        };
        let outcome = crate::evolution::health::reconcile(&paths, &store, &probe, now).unwrap();
        assert_eq!(outcome, Some(crate::evolution::health::BootOutcome::RolledBack { reason: "store damaged".into() }));
        assert_eq!(std::fs::read(paths.bundle.join("Contents/marker")).unwrap(), b"old");
        assert_eq!(crate::evolution::persist::get_candidate(&store, &candidate.id).unwrap().unwrap().status, CandidateStatus::RolledBack);
    }

    fn checkout(dir: &Path) -> EvolutionPaths {
        let repo = dir.join("repo");
        std::fs::create_dir(&repo).unwrap();
        for args in [&["init"][..], &["commit", "--allow-empty", "-m", "init"]] {
            worktree::run_git(&repo, &args.iter().map(|a| a.to_string()).collect::<Vec<_>>()).unwrap();
        }
        let home = dir.join("home");
        let paths = EvolutionPaths { bundle: home.join("evolution/current/Heron.app"), home, repo };
        write_marker(&paths.bundle, b"first").unwrap();
        paths
    }

    /// A change that adds one file, ready for the owner.
    fn ready(store: &Store, paths: &EvolutionPaths, file: &str) -> EvolutionCandidate {
        let spec = crate::evolution::engine::GapSpec {
            capability: file.into(),
            why: "asked".into(),
            location: "tools".into(),
            origin_tainted: false,
            owner_requested: true,
            patch: Some(worktree::new_file_diff(&format!("tests/evolution_regressions/{file}.md"), "note\n")),
            signal_ids: vec![],
            version: "0.4.1".into(),
            commit: "abc".into(),
            ttl_secs: 1800,
        };
        crate::evolution::engine::draft(store, paths, spec, vec![], &worktree::ScriptedRunner { passed: true }).unwrap()
    }

    fn accepted(store: &Store, paths: &EvolutionPaths, candidate: &EvolutionCandidate) -> Result<EvolutionCandidate, GateFailure> {
        let request = good(candidate, candidate.created_at);
        let token = crate::capability_gate::issue_evolution(&request.diff_hash, &request.approval_id, &request.nonce, candidate.created_at + 900).unwrap();
        let permit = crate::capability_gate::take_evolution(&token, &request.diff_hash).unwrap();
        accept_in_turn(&permit, store, paths, &request, candidate.created_at, &worktree::ScriptedRunner { passed: true }, &RecordingDriver)
    }

    fn starts_well(store: &Store, paths: &EvolutionPaths) {
        let report = crate::evolution::health::HealthReport { daemon_boot: true, store_ok: true, core_api: true, invariants_ok: true, reason: String::new() };
        let outcome = crate::evolution::health::reconcile(paths, store, &crate::evolution::health::ScriptedProbe { report }, 1).unwrap();
        assert_eq!(outcome, Some(crate::evolution::health::BootOutcome::Healthy));
    }

    #[test]
    fn a_second_change_waits_until_the_first_has_started() {
        let dir = tempfile::tempdir().unwrap();
        let paths = checkout(dir.path());
        let store = Store::in_memory().unwrap();
        let (a, b) = (ready(&store, &paths, "one"), ready(&store, &paths, "two"));
        accepted(&store, &paths, &a).unwrap();
        let kept = std::fs::read(paths.known_good().join("Contents/MacOS/Heron")).unwrap();
        let refused = accepted(&store, &paths, &b).unwrap_err();
        assert!(refused.status == 409 && refused.message.contains("open it again"), "{refused:?}");
        assert_eq!(std::fs::read(paths.known_good().join("Contents/MacOS/Heron")).unwrap(), kept, "the version that is known to work is still the one kept");
        assert!(std::fs::read_to_string(paths.sentinel()).unwrap().contains(&a.id));
        assert_eq!(persist::get_candidate(&store, &b.id).unwrap().unwrap().status, CandidateStatus::ReadyForReview);
        starts_well(&store, &paths);
        assert_eq!(persist::get_candidate(&store, &a.id).unwrap().unwrap().status, CandidateStatus::Applied);
        accepted(&store, &paths, &b).expect("the same change can be accepted then");
    }

    #[test]
    fn a_later_change_is_built_on_the_ones_already_running() {
        let dir = tempfile::tempdir().unwrap();
        let paths = checkout(dir.path());
        let store = Store::in_memory().unwrap();
        let head = || worktree::run_git(&paths.repo, &["rev-parse".into(), "HEAD".into()]).unwrap().stdout;
        let before = head();
        let a = ready(&store, &paths, "one");
        accepted(&store, &paths, &a).unwrap();
        starts_well(&store, &paths);
        let b = ready(&store, &paths, "two");
        accepted(&store, &paths, &b).unwrap();
        for file in ["one", "two"] {
            let held = worktree::run_git(&paths.repo, &["rev-parse".into(), "--verify".into(), format!("evolution/{}:tests/evolution_regressions/{file}.md", b.id)]);
            assert!(held.is_ok(), "the new build has {file}: {held:?}");
        }
        assert_eq!(head(), before, "the owner's checkout stays as it was");
        starts_well(&store, &paths);

        // The owner goes on in the checkout without the changes: Heron does not choose between them.
        std::fs::write(paths.repo.join("mine.md"), "mine\n").unwrap();
        worktree::run_git(&paths.repo, &["add".into(), "mine.md".into()]).unwrap();
        worktree::run_git(&paths.repo, &["commit".into(), "-m".into(), "mine".into()]).unwrap();
        let stuck = ready(&store, &paths, "three");
        assert!(stuck.status != CandidateStatus::ReadyForReview && stuck.rollback_reason.contains(&format!("Merge evolution/{}", b.id)), "{stuck:?}");
        // Without the branch they are dropped on purpose.
        worktree::run_git(&paths.repo, &["branch".into(), "-D".into(), format!("evolution/{}", b.id)]).unwrap();
        assert_eq!(ready(&store, &paths, "four").status, CandidateStatus::ReadyForReview);
    }

    #[test]
    fn a_fresh_pre_upgrade_snapshot_is_taken_even_when_an_older_one_exists() {
        let dir = tempfile::tempdir().unwrap();
        let home = dir.path().join("home");
        std::fs::create_dir_all(&home).unwrap();
        let db = home.join("heron.db");
        let schema = crate::store::SCHEMA_VERSION;
        let store = Store::open(&db).unwrap();
        store.add_task("Older row", "", 2, None).unwrap();
        let backups = crate::store::backup_dir(&db);
        std::fs::create_dir_all(&backups).unwrap();
        let older = backups.join(format!("heron-before-upgrade-from-v{schema}-20200101-000000.db"));
        store.backup(Some(&older)).unwrap();
        store.add_task("Newer row", "", 2, None).unwrap();

        let paths = EvolutionPaths { home: home.clone(), repo: dir.path().join("repo"), bundle: home.join("evolution/current/Heron.app") };
        let taken = snapshot_before_upgrade(&store, &paths, schema);
        assert!(!taken.is_empty(), "a snapshot path is recorded");
        assert_ne!(taken, older.display().to_string(), "the older snapshot is not reused");
        assert!(older.exists(), "the older snapshot is left in place");
        let fresh = Path::new(&taken);
        assert!(fresh.exists());
        assert!(fresh.file_name().unwrap().to_string_lossy().starts_with(&format!("heron-before-upgrade-from-v{schema}-")));
        let titles: Vec<String> = crate::store::Store::peek(fresh, |conn| {
            let mut st = conn.prepare("SELECT title FROM tasks ORDER BY id")?;
            let rows = st.query_map([], |r| r.get::<_, String>(0))?;
            rows.collect::<rusqlite::Result<Vec<_>>>()
        })
        .unwrap()
        .unwrap();
        assert_eq!(titles, ["Older row", "Newer row"]);
        let older_titles: Vec<String> = crate::store::Store::peek(&older, |conn| {
            let mut st = conn.prepare("SELECT title FROM tasks ORDER BY id")?;
            let rows = st.query_map([], |r| r.get::<_, String>(0))?;
            rows.collect::<rusqlite::Result<Vec<_>>>()
        })
        .unwrap()
        .unwrap();
        assert_eq!(older_titles, ["Older row"]);
    }
}

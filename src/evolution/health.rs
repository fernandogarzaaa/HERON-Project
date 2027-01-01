//! Post-boot health check. A pending upgrade that is unhealthy, or whose previous boot never
//! cleared the sentinel, is swapped back to the known-good bundle and remembered.

use super::persist;
use super::{fence, CandidateStatus, EvolutionPaths, ProgressEvent};
use crate::store::Store;
use anyhow::Result;
use serde::{Deserialize, Serialize};
use std::fs::File;
use std::path::Path;

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct PendingUpgrade {
    pub candidate_id: String,
    pub previous_bundle: String,
    pub known_good: String,
    pub new_bundle: String,
    pub new_commit: String,
    pub boot_attempted: bool,
    /// The process whose start this is. Its own mark is not an earlier start that failed.
    #[serde(default)]
    pub attempt_pid: Option<u32>,
    /// The version before is in place again, and the store has yet to be told.
    #[serde(default)]
    pub restored: bool,
    /// The data format the version before understands, recorded when the change was applied.
    #[serde(default)]
    pub previous_schema_version: i64,
    /// The copy of `heron.db` from before the upgrade, if one was saved when the change was applied.
    #[serde(default)]
    pub pre_upgrade_snapshot: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HealthReport {
    pub daemon_boot: bool,
    pub store_ok: bool,
    pub core_api: bool,
    pub invariants_ok: bool,
    pub reason: String,
}

impl HealthReport {
    pub fn healthy(&self) -> bool {
        self.daemon_boot && self.store_ok && self.core_api && self.invariants_ok && self.reason.is_empty()
    }
}

pub trait HealthProbe {
    fn check(&self, store: &Store) -> HealthReport;
}

pub struct LiveProbe;

impl HealthProbe for LiveProbe {
    fn check(&self, store: &Store) -> HealthReport {
        live_report(store)
    }
}

/// The same snapshot `GET /api/health` returns. Store integrity, the fence sanity check, and a
/// core-api bit that is true only when both of those passed.
pub fn live_report(store: &Store) -> HealthReport {
    let problems = store.integrity().unwrap_or_else(|err| vec![err.to_string()]);
    let store_ok = problems.is_empty();
    let invariants_ok = fence::sanity();
    let core_api = store_ok && invariants_ok;
    let mut reason = String::new();
    if !store_ok {
        reason = problems.join("; ");
    }
    if !invariants_ok {
        if !reason.is_empty() {
            reason.push(' ');
        }
        reason.push_str("security invariants sanity failed");
    }
    HealthReport { daemon_boot: true, store_ok, core_api, invariants_ok, reason }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum BootOutcome {
    Healthy,
    RolledBack { reason: String },
    /// The health check or database restore failed, and this build is still the one running.
    StayedOnCurrent { reason: String },
}

/// A boot step that could not finish. `stayed_on_current` is true when the previous bundle was not put back.
#[derive(Debug)]
struct BootFailure {
    stayed_on_current: bool,
    message: String,
}

impl std::fmt::Display for BootFailure {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.message)
    }
}

impl std::error::Error for BootFailure {}

pub fn write_sentinel(path: &Path, pending: &PendingUpgrade) -> Result<()> {
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent)?;
    }
    std::fs::write(path, serde_json::to_vec_pretty(pending)?)?;
    Ok(())
}

pub fn read_sentinel(path: &Path) -> Result<Option<PendingUpgrade>> {
    if !path.exists() {
        return Ok(None);
    }
    Ok(Some(serde_json::from_slice(&std::fs::read(path)?)?))
}

/// The first thing a starting Heron does, before it opens its data: mark that the new version is being
/// started. When an earlier start of it was marked and never finished, put the version before back now,
/// because this one may stop at the same place. Says whether it did.
pub fn note_start(paths: &EvolutionPaths) -> Result<bool> {
    Ok(note_start_detailed(paths)?.0)
}

fn note_start_detailed(paths: &EvolutionPaths) -> Result<(bool, Option<String>)> {
    let Some(mut pending) = read_sentinel(&paths.sentinel())? else { return Ok((false, None)) };
    if pending.restored {
        return Ok((false, restore_db_for_previous(paths, &pending)?));
    }
    let known = Path::new(&pending.known_good);
    let put_back = pending.boot_attempted && known.exists();
    if put_back {
        super::apply::restore_known_good(known, Path::new(&pending.previous_bundle))?;
        pending.restored = true;
        write_sentinel(&paths.sentinel(), &pending)?;
        return Ok((true, restore_db_for_previous(paths, &pending)?));
    } else if !pending.boot_attempted {
        pending.boot_attempted = true;
        pending.attempt_pid = Some(std::process::id());
    }
    write_sentinel(&paths.sentinel(), &pending)?;
    Ok((put_back, None))
}

/// `path`, locked. None when another Heron holds it, or when it cannot be opened.
fn locked(path: &Path) -> Option<File> {
    let file = std::fs::OpenOptions::new().create(true).truncate(false).write(true).open(path).ok()?;
    file.try_lock().is_ok().then_some(file)
}

fn start_lock(paths: &EvolutionPaths) -> std::path::PathBuf {
    paths.evolution_dir().join("start.lock")
}

/// `note_start` for this home, unless another Heron is running on it: that one may be starting now.
/// What it returns is kept until this process ends. Until then, a mark that is still there does not
/// mean that this start failed.
pub fn note_start_on_boot(cfg: &crate::config::Config) -> Option<File> {
    let paths = EvolutionPaths::from_config(cfg);
    if !paths.sentinel().exists() {
        return None;
    }
    let start = locked(&start_lock(&paths))?;
    let _background = locked(&cfg.home.join("background.lock"))?;
    match note_start_detailed(&paths) {
        Ok((true, note)) => {
            let extra = note.map(|note| format!(" {note}")).unwrap_or_default();
            eprintln!("heron: the new version did not finish starting, so the version before is in place again. Quit Heron and open it again.{extra}");
        }
        Ok((false, Some(note))) => eprintln!("heron: {note}"),
        Ok((false, None)) => {}
        Err(err) => eprintln!("heron: the start of the new version could not be noted: {err:#}"),
    }
    Some(start)
}

/// This start ends for a reason that says nothing about the new version, so it is not counted against it.
pub fn start_called_off(cfg: &crate::config::Config) {
    let paths = EvolutionPaths::from_config(cfg);
    if let Ok(Some(mut pending)) = read_sentinel(&paths.sentinel()) {
        if pending.attempt_pid == Some(std::process::id()) && !pending.restored {
            pending.boot_attempted = false;
            pending.attempt_pid = None;
            if let Err(err) = write_sentinel(&paths.sentinel(), &pending) {
                eprintln!("heron: the start of the new version could not be taken back: {err:#}");
            }
        }
    }
}

/// Whether another Heron marked the start that is waiting for its health check, and still runs.
fn starting_elsewhere(paths: &EvolutionPaths) -> bool {
    matches!(read_sentinel(&paths.sentinel()), Ok(Some(p)) if p.boot_attempted && !p.restored && p.attempt_pid != Some(std::process::id()))
        && locked(&start_lock(paths)).is_none()
}

pub fn reconcile(paths: &EvolutionPaths, store: &Store, probe: &dyn HealthProbe, now: i64) -> Result<Option<BootOutcome>> {
    let Some(mut pending) = read_sentinel(&paths.sentinel())? else { return Ok(None) };
    let this_start = pending.attempt_pid == Some(std::process::id());
    if pending.restored || (pending.boot_attempted && !this_start) {
        return Ok(Some(rollback(paths, store, &pending, "the previous boot did not finish its health check")?));
    }
    pending.boot_attempted = true;
    write_sentinel(&paths.sentinel(), &pending)?;
    let report = probe.check(store);
    if report.healthy() {
        persist::set_status(store, &pending.candidate_id, CandidateStatus::Applied, "", None)?;
        persist::add_event(store, &ProgressEvent { candidate_id: pending.candidate_id.clone(), ts: now, kind: "applied".into(), message: "the upgrade booted cleanly".into() })?;
        let _ = std::fs::remove_file(paths.sentinel());
        return Ok(Some(BootOutcome::Healthy));
    }
    let reason = if report.reason.is_empty() { "the post-boot health check failed".to_string() } else { report.reason };
    Ok(Some(rollback(paths, store, &pending, &reason)?))
}

fn rollback(paths: &EvolutionPaths, store: &Store, pending: &PendingUpgrade, reason: &str) -> Result<BootOutcome> {
    let known = std::path::PathBuf::from(&pending.known_good);
    let current = std::path::PathBuf::from(&pending.previous_bundle);
    let bundle_restored = if pending.restored {
        true
    } else if known.exists() {
        super::apply::restore_known_good(&known, &current).map_err(|err| BootFailure { stayed_on_current: true, message: format!("{err:#}") })?;
        true
    } else {
        false
    };
    let db_note = restore_db_for_previous(paths, pending);
    let reason = match &db_note {
        Ok(Some(note)) => format!("{reason}. {note}"),
        Ok(None) => reason.to_string(),
        Err(err) => format!("{reason}. {err:#}"),
    };
    let status = if bundle_restored { CandidateStatus::RolledBack } else { CandidateStatus::Failed };
    if persist::get_candidate(store, &pending.candidate_id)?.is_some() {
        persist::set_status(store, &pending.candidate_id, status, &reason, None)?;
        if bundle_restored {
            if let Some(candidate) = persist::get_candidate(store, &pending.candidate_id)? {
                let _ = persist::remember_rollback(store, &candidate, &reason);
            }
        }
    }
    let kind = if bundle_restored { "rolled_back" } else { "health_failed" };
    persist::add_event(store, &ProgressEvent { candidate_id: pending.candidate_id.clone(), ts: crate::util::now_ts(), kind: kind.into(), message: reason.clone() })?;
    if db_still_ahead(paths, pending) {
        let mut kept = pending.clone();
        kept.restored = bundle_restored;
        write_sentinel(&paths.sentinel(), &kept)?;
    } else if db_note.is_ok() {
        let _ = std::fs::remove_file(paths.sentinel());
    }
    if let Err(err) = db_note {
        return Err(BootFailure { stayed_on_current: !bundle_restored, message: format!("{err:#}") }.into());
    }
    if bundle_restored {
        Ok(BootOutcome::RolledBack { reason })
    } else {
        Ok(BootOutcome::StayedOnCurrent { reason })
    }
}

fn stayed_on_current(err: &anyhow::Error) -> bool {
    err.downcast_ref::<BootFailure>().map(|failure| failure.stayed_on_current).unwrap_or(true)
}

pub fn reconcile_on_boot(store: &Store, cfg: &crate::config::Config) -> Result<Option<BootOutcome>> {
    let paths = EvolutionPaths::from_config(cfg);
    if starting_elsewhere(&paths) {
        return Ok(None);
    }
    match reconcile(&paths, store, &LiveProbe, crate::util::now_ts()) {
        Ok(outcome) => {
            if cfg.evolution.driver == "macos" {
                match &outcome {
                    Some(BootOutcome::RolledBack { reason }) => {
                        let _ = store.add_inbox("Heron went back to the version before", &format!("The rebuilt Heron did not start well ({reason}), so the version before is in place again. Quit Heron and open it again to start it."));
                    }
                    Some(BootOutcome::StayedOnCurrent { reason }) => {
                        let _ = store.add_inbox("Heron is still running this build", &format!("The rebuilt Heron did not start well ({reason}). This build is still in place."));
                    }
                    Some(BootOutcome::Healthy) | None => {}
                }
            }
            Ok(outcome)
        }
        Err(err) => {
            if cfg.evolution.driver == "macos" {
                if stayed_on_current(&err) {
                    let _ = store.add_inbox("Heron is still running this build", &format!("The rebuilt Heron did not start well, and this build is still in place. {err:#}"));
                } else {
                    let _ = store.add_inbox("Heron went back to the version before", &format!("The rebuilt Heron did not start well, so the version before is in place again. {err:#}"));
                }
            }
            Err(err)
        }
    }
}

/// Put `heron.db` back to the format the version before understands, when a rollback would otherwise
/// leave a newer file. The running build must itself understand that format: a newer build would
/// upgrade the copy again as soon as it opened the store, so it leaves the file and the sentinel
/// for the version before, which restores it on the next start before opening its data.
fn restore_db_for_previous(paths: &EvolutionPaths, pending: &PendingUpgrade) -> Result<Option<String>> {
    let previous = pending.previous_schema_version;
    if previous <= 0 {
        return Ok(None);
    }
    let db = paths.home.join("heron.db");
    if !db.exists() {
        return Ok(None);
    }
    let Some(found) = crate::store::peek_user_version(&db)? else { return Ok(None) };
    if found <= previous {
        return Ok(None);
    }
    if crate::store::SCHEMA_VERSION > previous {
        return Ok(None);
    }
    let backups = crate::store::backup_dir(&db);
    let snapshot = locate_pre_upgrade_snapshot(pending, &db, previous).ok_or_else(|| missing_snapshot_error(&db, previous, found, &backups))?;
    let taken = std::fs::metadata(&snapshot).and_then(|m| m.modified()).map(|at| chrono::DateTime::<chrono::Local>::from(at).format(" It is from %Y-%m-%d %H:%M.").to_string()).unwrap_or_default();
    match Store::restore(&db, &snapshot) {
        Ok(preserved) => {
            let kept = preserved.map(|path| path.display().to_string()).unwrap_or_else(|| backups.display().to_string());
            Ok(Some(format!("The database was restored to schema {previous}.{taken} The newer database was kept at {kept}.")))
        }
        Err(err) => Err(anyhow::anyhow!(
            "{err:#}. The database could not be restored to schema {previous}. Restore a copy with `heron restore <path>` from {}.",
            backups.display()
        )),
    }
}

/// The newest copy. The recorded one is from when the owner accepted the change, and the old version
/// may have gone on working for days after that.
fn locate_pre_upgrade_snapshot(pending: &PendingUpgrade, db: &Path, previous: i64) -> Option<std::path::PathBuf> {
    crate::store::find_pre_upgrade_snapshot(db, previous).or_else(|| {
        let recorded = std::path::PathBuf::from(&pending.pre_upgrade_snapshot);
        (recorded.exists() && crate::store::peek_user_version(&recorded).ok().flatten() == Some(previous)).then_some(recorded)
    })
}

fn missing_snapshot_error(db: &Path, previous: i64, found: i64, backups: &Path) -> anyhow::Error {
    anyhow::anyhow!(
        "{} is data format {found}, and the version before understands up to {previous}. No usable copy from before the upgrade was found in {}. Restore one with `heron restore <path>` from {}.",
        db.display(),
        backups.display(),
        backups.display()
    )
}

fn db_still_ahead(paths: &EvolutionPaths, pending: &PendingUpgrade) -> bool {
    if pending.previous_schema_version <= 0 {
        return false;
    }
    let db = paths.home.join("heron.db");
    crate::store::peek_user_version(&db).ok().flatten().is_some_and(|found| found > pending.previous_schema_version)
}

pub struct ScriptedProbe {
    pub report: HealthReport,
}

impl HealthProbe for ScriptedProbe {
    fn check(&self, _store: &Store) -> HealthReport {
        self.report.clone()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::evolution::{EvolutionCandidate, VerificationReceipt};
    use crate::store::Store;

    fn paths(dir: &Path) -> EvolutionPaths {
        EvolutionPaths { home: dir.join("home"), repo: dir.join("repo"), bundle: dir.join("home/evolution/current/Heron.app") }
    }

    fn pending(paths: &EvolutionPaths) -> PendingUpgrade {
        PendingUpgrade {
            candidate_id: "cand".into(),
            previous_bundle: paths.bundle.display().to_string(),
            known_good: paths.known_good().display().to_string(),
            new_bundle: paths.staging().display().to_string(),
            new_commit: "abc".into(),
            ..Default::default()
        }
    }

    fn healthy() -> ScriptedProbe {
        ScriptedProbe { report: HealthReport { daemon_boot: true, store_ok: true, core_api: true, invariants_ok: true, reason: String::new() } }
    }

    #[test]
    fn a_failed_health_check_restores_the_known_good_bundle() {
        let dir = tempfile::tempdir().unwrap();
        let paths = paths(dir.path());
        std::fs::create_dir_all(paths.bundle.join("Contents")).unwrap();
        std::fs::write(paths.bundle.join("Contents/marker"), b"new").unwrap();
        std::fs::create_dir_all(paths.known_good().join("Contents")).unwrap();
        std::fs::write(paths.known_good().join("Contents/marker"), b"good").unwrap();
        let store = Store::in_memory().unwrap();
        let saved = EvolutionCandidate {
            id: "cand".into(),
            signal_ids: vec![],
            title: "Evolve: gap".into(),
            diagnosis: String::new(),
            proposed_plan: String::new(),
            branch_name: "evolution/cand".into(),
            diff_patch: String::new(),
            files_touched: vec![],
            regression_test_summary: String::new(),
            fence_verdict: "owner_review".into(),
            status: CandidateStatus::Verifying,
            approval_nonce: String::new(),
            approval_diff_hash: String::new(),
            approval_expires_at: 0,
            created_at: 1,
            origin_tainted: false,
            research_tainted: true,
            owner_requested: true,
            verification_receipt: VerificationReceipt { commands: vec![], passed: true, executed: true, output_tail: String::new() },
            rollback_reason: String::new(),
            commit_sha: "abc".into(),
            references: vec![],
        };
        persist::save_candidate(&store, &saved).unwrap();
        write_sentinel(&paths.sentinel(), &pending(&paths)).unwrap();
        let probe = ScriptedProbe { report: HealthReport { daemon_boot: true, store_ok: false, core_api: false, invariants_ok: true, reason: "store damaged".into() } };
        let outcome = reconcile(&paths, &store, &probe, 1_000).unwrap();
        assert_eq!(outcome, Some(BootOutcome::RolledBack { reason: "store damaged".into() }));
        assert_eq!(std::fs::read(paths.bundle.join("Contents/marker")).unwrap(), b"good");
        assert!(!paths.sentinel().exists());
        assert_eq!(persist::get_candidate(&store, "cand").unwrap().unwrap().status, CandidateStatus::RolledBack);
        let memories = store.list_memories(None, 20).unwrap();
        assert!(memories.iter().any(|m| m.content.contains("Rolled back") && m.source == "outside"), "{memories:?}");
    }

    #[test]
    fn a_crash_before_the_sentinel_clears_rolls_back() {
        let dir = tempfile::tempdir().unwrap();
        let paths = paths(dir.path());
        std::fs::create_dir_all(paths.known_good()).unwrap();
        std::fs::write(paths.known_good().join("marker"), b"good").unwrap();
        std::fs::create_dir_all(&paths.bundle).unwrap();
        std::fs::write(paths.bundle.join("marker"), b"bad").unwrap();
        let store = Store::in_memory().unwrap();
        let mut pending = pending(&paths);
        pending.boot_attempted = true;
        write_sentinel(&paths.sentinel(), &pending).unwrap();
        let outcome = reconcile(&paths, &store, &healthy(), 1_000).unwrap();
        assert!(matches!(outcome, Some(BootOutcome::RolledBack { .. })));
        assert_eq!(std::fs::read(paths.bundle.join("marker")).unwrap(), b"good");
    }

    #[test]
    fn a_version_that_stops_before_its_data_opens_is_put_back_at_the_next_start() {
        let dir = tempfile::tempdir().unwrap();
        let paths = paths(dir.path());
        std::fs::create_dir_all(paths.known_good()).unwrap();
        std::fs::write(paths.known_good().join("marker"), b"good").unwrap();
        std::fs::create_dir_all(&paths.bundle).unwrap();
        std::fs::write(paths.bundle.join("marker"), b"bad").unwrap();
        let marker = || std::fs::read(paths.bundle.join("marker")).unwrap();
        assert!(!note_start(&paths).unwrap(), "nothing waits for a start");
        write_sentinel(&paths.sentinel(), &pending(&paths)).unwrap();
        // The first start marks itself and stops. Its process is gone when the next one starts.
        assert!(!note_start(&paths).unwrap());
        assert_eq!(marker(), b"bad");
        assert!(note_start(&paths).unwrap());
        assert_eq!(marker(), b"good");
        // What was put back starts, changes nothing, and writes down what happened.
        std::fs::write(paths.bundle.join("marker"), b"started").unwrap();
        assert!(!note_start(&paths).unwrap());
        let store = Store::in_memory().unwrap();
        assert!(matches!(reconcile(&paths, &store, &healthy(), 1_000).unwrap(), Some(BootOutcome::RolledBack { .. })));
        assert_eq!(marker(), b"started");
        assert!(!paths.sentinel().exists());
    }

    #[test]
    fn a_second_start_leaves_the_new_version_alone_while_the_first_is_under_way() {
        let dir = tempfile::tempdir().unwrap();
        let cfg = crate::config::Config { home: dir.path().join("home"), ..Default::default() };
        let paths = EvolutionPaths::from_config(&cfg);
        rollback_ready(&paths);
        let marker = || std::fs::read(paths.bundle.join("marker")).unwrap();
        let store = Store::in_memory().unwrap();
        let mut other = pending(&paths);
        other.boot_attempted = true;
        other.attempt_pid = Some(1);
        write_sentinel(&paths.sentinel(), &other).unwrap();
        let first = std::fs::File::create(dir.path().join("home/evolution/start.lock")).unwrap();
        first.try_lock().unwrap();
        let _second = note_start_on_boot(&cfg);
        assert_eq!(marker(), b"bad", "the first start may still finish");
        assert_eq!(reconcile_on_boot(&store, &cfg).unwrap(), None);
        assert_eq!(marker(), b"bad");
        assert_eq!(read_sentinel(&paths.sentinel()).unwrap(), Some(other));
        // The first one stopped without finishing.
        drop(first);
        let _third = note_start_on_boot(&cfg);
        assert_eq!(marker(), b"good");
    }

    #[test]
    fn a_start_that_marked_itself_still_gets_its_health_check() {
        let dir = tempfile::tempdir().unwrap();
        let paths = paths(dir.path());
        let store = Store::in_memory().unwrap();
        write_sentinel(&paths.sentinel(), &pending(&paths)).unwrap();
        note_start(&paths).unwrap();
        assert!(!matches!(reconcile(&paths, &store, &healthy(), 1_000), Ok(Some(BootOutcome::RolledBack { .. }))));
    }

    #[test]
    fn a_healthy_boot_clears_the_sentinel() {
        let dir = tempfile::tempdir().unwrap();
        let paths = paths(dir.path());
        let store = Store::in_memory().unwrap();
        let saved = EvolutionCandidate {
            id: "cand".into(),
            signal_ids: vec![],
            title: "ok".into(),
            diagnosis: String::new(),
            proposed_plan: String::new(),
            branch_name: "evolution/cand".into(),
            diff_patch: String::new(),
            files_touched: vec![],
            regression_test_summary: String::new(),
            fence_verdict: "owner_review".into(),
            status: CandidateStatus::Verifying,
            approval_nonce: String::new(),
            approval_diff_hash: String::new(),
            approval_expires_at: 0,
            created_at: 1,
            origin_tainted: false,
            research_tainted: false,
            owner_requested: true,
            verification_receipt: VerificationReceipt { commands: vec![], passed: true, executed: true, output_tail: String::new() },
            rollback_reason: String::new(),
            commit_sha: String::new(),
            references: vec![],
        };
        persist::save_candidate(&store, &saved).unwrap();
        write_sentinel(&paths.sentinel(), &pending(&paths)).unwrap();
        assert_eq!(reconcile(&paths, &store, &healthy(), 1_000).unwrap(), Some(BootOutcome::Healthy));
        assert!(!paths.sentinel().exists());
        assert_eq!(persist::get_candidate(&store, "cand").unwrap().unwrap().status, CandidateStatus::Applied);
    }

    fn file_db(home: &Path) -> std::path::PathBuf {
        std::fs::create_dir_all(home).unwrap();
        home.join("heron.db")
    }

    fn bump_user_version(db: &Path, version: i64) {
        let conn = crate::test_isolation::open_connection(db).unwrap();
        conn.execute_batch(&format!("PRAGMA user_version={version};")).unwrap();
        let _ = conn.query_row("PRAGMA wal_checkpoint(TRUNCATE)", [], |_| Ok(()));
    }

    fn backups_named(db: &Path, prefix: &str) -> Vec<std::path::PathBuf> {
        let mut found: Vec<_> = std::fs::read_dir(crate::store::backup_dir(db))
            .into_iter()
            .flatten()
            .flatten()
            .map(|entry| entry.path())
            .filter(|path| path.file_name().unwrap().to_string_lossy().starts_with(prefix))
            .collect();
        found.sort();
        found
    }

    fn rollback_ready(paths: &EvolutionPaths) {
        std::fs::create_dir_all(paths.known_good()).unwrap();
        std::fs::write(paths.known_good().join("marker"), b"good").unwrap();
        std::fs::create_dir_all(&paths.bundle).unwrap();
        std::fs::write(paths.bundle.join("marker"), b"bad").unwrap();
    }

    #[test]
    fn a_bundle_rollback_restores_the_pre_upgrade_database() {
        let dir = tempfile::tempdir().unwrap();
        let paths = paths(dir.path());
        rollback_ready(&paths);
        let db = file_db(&paths.home);
        let n = crate::store::SCHEMA_VERSION;
        let store = Store::open(&db).unwrap();
        store.add_task("Keep me", "", 2, None).unwrap();
        let snapshot = store.backup(None).unwrap();
        drop(store);
        bump_user_version(&db, n + 1);
        assert_eq!(crate::store::peek_user_version(&db).unwrap(), Some(n + 1));
        assert!(Store::open(&db).is_err(), "the newer format must not open as this build");

        let mut pending = pending(&paths);
        pending.boot_attempted = true;
        pending.previous_schema_version = n;
        pending.pre_upgrade_snapshot = snapshot.display().to_string();
        write_sentinel(&paths.sentinel(), &pending).unwrap();
        assert!(note_start(&paths).unwrap());
        assert_eq!(std::fs::read(paths.bundle.join("marker")).unwrap(), b"good");
        assert_eq!(crate::store::peek_user_version(&db).unwrap(), Some(n));
        let kept = backups_named(&db, "heron-before-restore-");
        assert_eq!(kept.len(), 1, "{kept:?}");
        assert_eq!(crate::store::peek_user_version(&kept[0]).unwrap(), Some(n + 1));
        let opened = Store::open(&db).unwrap();
        assert_eq!(opened.schema_version().unwrap(), n);
        assert_eq!(opened.list_tasks(None).unwrap()[0].title, "Keep me");
    }

    #[test]
    fn a_rollback_keeps_what_was_written_between_the_yes_and_the_restart() {
        let dir = tempfile::tempdir().unwrap();
        let paths = paths(dir.path());
        rollback_ready(&paths);
        let db = file_db(&paths.home);
        let n = crate::store::SCHEMA_VERSION;
        let store = Store::open(&db).unwrap();
        store.add_task("Before the yes", "", 2, None).unwrap();
        let copy = |stamp: &str| store.backup(Some(&crate::store::backup_dir(&db).join(format!("heron-before-upgrade-from-v{n}-{stamp}.db")))).unwrap();
        let accepted = copy("20260101-000000");
        std::fs::File::options().write(true).open(&accepted).unwrap().set_modified(std::time::SystemTime::now() - std::time::Duration::from_secs(86_400)).unwrap();
        store.add_task("The day after", "", 2, None).unwrap();
        copy("20260102-000000");
        drop(store);
        bump_user_version(&db, n + 1);

        let mut pending = pending(&paths);
        pending.boot_attempted = true;
        pending.previous_schema_version = n;
        pending.pre_upgrade_snapshot = accepted.display().to_string();
        write_sentinel(&paths.sentinel(), &pending).unwrap();
        assert!(note_start(&paths).unwrap());
        assert_eq!(Store::open(&db).unwrap().list_tasks(None).unwrap().len(), 2);
    }

    #[test]
    fn a_missing_pre_upgrade_snapshot_names_the_restore_command() {
        let dir = tempfile::tempdir().unwrap();
        let paths = paths(dir.path());
        rollback_ready(&paths);
        let db = file_db(&paths.home);
        let n = crate::store::SCHEMA_VERSION;
        drop(Store::open(&db).unwrap());
        bump_user_version(&db, n + 1);
        let backups = crate::store::backup_dir(&db);

        let mut pending = pending(&paths);
        pending.boot_attempted = true;
        pending.previous_schema_version = n;
        write_sentinel(&paths.sentinel(), &pending).unwrap();

        let store = Store::in_memory().unwrap();
        let mut cfg = crate::config::Config { home: paths.home.clone(), ..Default::default() };
        cfg.evolution.driver = "macos".into();
        cfg.evolution.bundle_path = paths.bundle.display().to_string();
        cfg.evolution.repo_path = paths.repo.display().to_string();
        let err = reconcile_on_boot(&store, &cfg).unwrap_err();
        let text = format!("{err:#}");
        assert!(text.contains("heron restore "), "{text}");
        assert!(text.contains(&backups.display().to_string()), "{text}");
        let inbox = store.inbox(false, 10).unwrap();
        assert!(inbox.iter().any(|item| item.title.contains("went back") && item.body.contains("heron restore ") && item.body.contains(&backups.display().to_string())), "{inbox:?}");
        assert_eq!(std::fs::read(paths.bundle.join("marker")).unwrap(), b"good");
        assert_eq!(crate::store::peek_user_version(&db).unwrap(), Some(n + 1), "the newer database was left in place");
        assert!(paths.sentinel().exists(), "the next start of the version before can try again");
    }

    #[test]
    fn a_failed_restore_on_the_current_build_does_not_claim_a_rollback() {
        let dir = tempfile::tempdir().unwrap();
        let paths = paths(dir.path());
        std::fs::create_dir_all(&paths.bundle).unwrap();
        std::fs::write(paths.bundle.join("marker"), b"current").unwrap();
        let db = file_db(&paths.home);
        let n = crate::store::SCHEMA_VERSION;
        drop(Store::open(&db).unwrap());
        bump_user_version(&db, n + 1);
        let backups = crate::store::backup_dir(&db);

        let mut pending = pending(&paths);
        pending.boot_attempted = true;
        pending.previous_schema_version = n;
        write_sentinel(&paths.sentinel(), &pending).unwrap();

        let store = Store::in_memory().unwrap();
        let mut cfg = crate::config::Config { home: paths.home.clone(), ..Default::default() };
        cfg.evolution.driver = "macos".into();
        cfg.evolution.bundle_path = paths.bundle.display().to_string();
        cfg.evolution.repo_path = paths.repo.display().to_string();
        let err = reconcile_on_boot(&store, &cfg).unwrap_err();
        let text = format!("{err:#}");
        assert!(text.contains("heron restore "), "{text}");
        assert!(text.contains(&backups.display().to_string()), "{text}");
        let inbox = store.inbox(false, 10).unwrap();
        assert!(inbox.iter().any(|item| item.title.contains("still running this build") && item.body.contains("heron restore ") && item.body.contains(&backups.display().to_string())), "{inbox:?}");
        assert!(!inbox.iter().any(|item| item.title.contains("went back") || item.body.contains("version before is in place")), "{inbox:?}");
        assert_eq!(std::fs::read(paths.bundle.join("marker")).unwrap(), b"current");
        assert_eq!(crate::store::peek_user_version(&db).unwrap(), Some(n + 1), "the newer database was left in place");
        assert!(paths.sentinel().exists(), "the next start can try the restore again");
    }

    #[test]
    fn a_health_check_rollback_reports_the_previous_bundle() {
        let dir = tempfile::tempdir().unwrap();
        let paths = paths(dir.path());
        rollback_ready(&paths);
        let mut pending = pending(&paths);
        pending.boot_attempted = true;
        write_sentinel(&paths.sentinel(), &pending).unwrap();
        let store = Store::in_memory().unwrap();
        let mut cfg = crate::config::Config { home: paths.home.clone(), ..Default::default() };
        cfg.evolution.driver = "macos".into();
        cfg.evolution.bundle_path = paths.bundle.display().to_string();
        cfg.evolution.repo_path = paths.repo.display().to_string();
        let outcome = reconcile_on_boot(&store, &cfg).unwrap();
        assert!(matches!(outcome, Some(BootOutcome::RolledBack { .. })), "{outcome:?}");
        assert_eq!(std::fs::read(paths.bundle.join("marker")).unwrap(), b"good");
        let inbox = store.inbox(false, 10).unwrap();
        assert!(inbox.iter().any(|item| item.title.contains("went back") && item.body.contains("version before is in place")), "{inbox:?}");
        assert!(!inbox.iter().any(|item| item.title.contains("still running this build")), "{inbox:?}");
    }

    #[test]
    fn a_corrupt_sentinel_does_not_claim_a_rollback() {
        let dir = tempfile::tempdir().unwrap();
        let paths = paths(dir.path());
        rollback_ready(&paths);
        std::fs::create_dir_all(paths.sentinel().parent().unwrap()).unwrap();
        std::fs::write(paths.sentinel(), b"{not a sentinel").unwrap();
        let store = Store::in_memory().unwrap();
        let mut cfg = crate::config::Config { home: paths.home.clone(), ..Default::default() };
        cfg.evolution.driver = "macos".into();
        cfg.evolution.bundle_path = paths.bundle.display().to_string();
        cfg.evolution.repo_path = paths.repo.display().to_string();
        let err = reconcile_on_boot(&store, &cfg).unwrap_err();
        assert!(!format!("{err:#}").is_empty());
        let inbox = store.inbox(false, 10).unwrap();
        assert!(inbox.iter().any(|item| item.title.contains("still running this build")), "{inbox:?}");
        assert!(!inbox.iter().any(|item| item.title.contains("went back") || item.body.contains("version before is in place")), "{inbox:?}");
        assert_eq!(std::fs::read(paths.bundle.join("marker")).unwrap(), b"bad");
    }

    #[test]
    fn rollback_leaves_the_database_alone_when_it_was_not_migrated_past_the_previous_schema() {
        let old = br#"{"candidate_id":"cand","previous_bundle":"bundle","known_good":"good","new_bundle":"new","new_commit":"abc","boot_attempted":true}"#;
        let parsed: PendingUpgrade = serde_json::from_slice(old).unwrap();
        assert_eq!(parsed.previous_schema_version, 0);
        assert!(parsed.pre_upgrade_snapshot.is_empty());
        assert!(!parsed.restored);

        let dir = tempfile::tempdir().unwrap();
        let paths = paths(dir.path());
        rollback_ready(&paths);
        let db = file_db(&paths.home);
        let n = crate::store::SCHEMA_VERSION;
        drop(Store::open(&db).unwrap());
        let before = std::fs::read(&db).unwrap();

        let mut pending = pending(&paths);
        pending.boot_attempted = true;
        pending.previous_schema_version = n;
        write_sentinel(&paths.sentinel(), &pending).unwrap();
        let store = Store::in_memory().unwrap();
        let outcome = reconcile(&paths, &store, &healthy(), 1_000).unwrap();
        assert!(matches!(outcome, Some(BootOutcome::RolledBack { .. })));
        assert_eq!(std::fs::read(paths.bundle.join("marker")).unwrap(), b"good");
        assert_eq!(crate::store::peek_user_version(&db).unwrap(), Some(n));
        assert_eq!(std::fs::read(&db).unwrap(), before);
        assert!(backups_named(&db, "heron-before-restore-").is_empty());
        assert!(!paths.sentinel().exists());
    }
}

//! Post-boot health check. A pending upgrade that is unhealthy, or whose previous boot never
//! cleared the sentinel, is swapped back to the known-good bundle and remembered.

use super::persist;
use super::{fence, CandidateStatus, EvolutionPaths, ProgressEvent};
use crate::store::Store;
use anyhow::Result;
use serde::{Deserialize, Serialize};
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
}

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
    let Some(mut pending) = read_sentinel(&paths.sentinel())? else { return Ok(false) };
    if pending.restored {
        return Ok(false);
    }
    let known = Path::new(&pending.known_good);
    let put_back = pending.boot_attempted && known.exists();
    if put_back {
        super::apply::restore_known_good(known, Path::new(&pending.previous_bundle))?;
        pending.restored = true;
    } else if !pending.boot_attempted {
        pending.boot_attempted = true;
        pending.attempt_pid = Some(std::process::id());
    }
    write_sentinel(&paths.sentinel(), &pending)?;
    Ok(put_back)
}

/// `note_start` for this home, unless another Heron is running on it: that one may be starting now.
pub fn note_start_on_boot(cfg: &crate::config::Config) {
    let paths = EvolutionPaths::from_config(cfg);
    if !paths.sentinel().exists() {
        return;
    }
    let Ok(lock) = std::fs::OpenOptions::new().create(true).truncate(false).write(true).open(cfg.home.join("background.lock")) else { return };
    if lock.try_lock().is_err() {
        return;
    }
    match note_start(&paths) {
        Ok(true) => eprintln!("heron: the new version did not finish starting, so the version before is in place again. Quit Heron and open it again."),
        Ok(false) => {}
        Err(err) => eprintln!("heron: the start of the new version could not be noted: {err:#}"),
    }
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
    if known.exists() && !pending.restored {
        super::apply::restore_known_good(&known, &current)?;
    }
    if persist::get_candidate(store, &pending.candidate_id)?.is_some() {
        persist::set_status(store, &pending.candidate_id, CandidateStatus::RolledBack, reason, None)?;
        if let Some(candidate) = persist::get_candidate(store, &pending.candidate_id)? {
            let _ = persist::remember_rollback(store, &candidate, reason);
        }
    }
    persist::add_event(store, &ProgressEvent { candidate_id: pending.candidate_id.clone(), ts: crate::util::now_ts(), kind: "rolled_back".into(), message: reason.to_string() })?;
    let _ = std::fs::remove_file(paths.sentinel());
    Ok(BootOutcome::RolledBack { reason: reason.to_string() })
}

pub fn reconcile_on_boot(store: &Store, cfg: &crate::config::Config) -> Result<Option<BootOutcome>> {
    let paths = EvolutionPaths::from_config(cfg);
    let outcome = reconcile(&paths, store, &LiveProbe, crate::util::now_ts())?;
    if let Some(BootOutcome::RolledBack { reason }) = &outcome {
        if cfg.evolution.driver == "macos" {
            let _ = store.add_inbox("Heron went back to the version before", &format!("The rebuilt Heron did not start well ({reason}), so the version before is in place again. Quit Heron and open it again to start it."));
        }
    }
    Ok(outcome)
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
}

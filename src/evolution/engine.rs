//! Turn a sensed gap into a candidate: research, an isolated patch, the fence, and verification.
//! Ready candidates emit `evolution_ready`. They still wait for desktop Accept.

use super::persist;
use super::research::{offline_references, ResearchReference};
use super::worktree::{self, CommandRunner};
use super::{fence, CandidateStatus, EvolutionCandidate, EvolutionPaths, LimitationSignal, ProgressEvent, VerificationReceipt};
use crate::store::Store;
use anyhow::{bail, Result};

pub struct GapSpec {
    pub capability: String,
    pub why: String,
    pub location: String,
    pub origin_tainted: bool,
    pub owner_requested: bool,
    pub patch: Option<String>,
    pub signal_ids: Vec<String>,
    pub version: String,
    pub commit: String,
    pub ttl_secs: u64,
}

pub fn draft(store: &Store, paths: &EvolutionPaths, spec: GapSpec, references: Vec<ResearchReference>, runner: &dyn CommandRunner) -> Result<EvolutionCandidate> {
    let references: Vec<_> = references.into_iter().map(|r| ResearchReference::outside(r.title, r.url, r.source_kind, r.summary)).collect();
    let research_tainted = true;
    let id = super::new_id();
    let title = format!("Evolve: {}", spec.capability.trim());
    let diagnosis = format!("{} at {}. {}", spec.capability.trim(), spec.location.trim(), spec.why.trim());
    let plan = plan_text(&spec, &references);
    persist::add_event(store, &ProgressEvent { candidate_id: id.clone(), ts: crate::util::now_ts(), kind: "researching".into(), message: format!("{} references, all outside content", references.len()) })?;

    if spec.origin_tainted && !spec.owner_requested {
        return save_denied(store, id, spec, references, title, diagnosis, plan, research_tainted, fence::FenceVerdict::DenyTainted, "a tainted session cannot draft an evolution");
    }
    if paths.repo.as_os_str().is_empty() || !paths.repo.join(".git").exists() {
        return save_denied(store, id, spec, references, title, diagnosis, plan, research_tainted, fence::FenceVerdict::Deny, "no evolution checkout is configured");
    }

    let patch = match spec.patch.clone() {
        Some(patch) => patch,
        None => {
            let note = regression_note(&spec, &references);
            let rel = format!("tests/evolution_regressions/{id}.md");
            worktree::new_file_diff(&rel, &note)
        }
    };
    // Judge the diff before any worktree is written and before any command runs.
    let files = fence::files_in_diff(&patch);
    let verdict = fence::judge(fence::FenceInput {
        files: &files,
        diff: &patch,
        origin_tainted: spec.origin_tainted,
        owner_requested: spec.owner_requested,
    });
    if !verdict.allows_desktop_accept() {
        return save_denied(store, id, spec, references, title, diagnosis, plan, research_tainted, verdict, "the security fence refused this change before it was applied or run");
    }
    let prepared = persist::last_applied(store).and_then(|last| worktree::base(&paths.repo, last)).and_then(|base| worktree::prepare(&paths.repo, &paths.worktree(&id), &id, &patch, &base, runner));
    // The candidate keeps the diff, and Accept makes the checkout again from it.
    worktree::discard(&paths.repo, &paths.worktree(&id), &id, true);
    let prepared = match prepared {
        Ok(prepared) => prepared,
        Err(err) => return save_denied(store, id, spec, references, title, diagnosis, plan, research_tainted, fence::FenceVerdict::Deny, &format!("{err:#}")),
    };
    let verdict = fence::judge(fence::FenceInput {
        files: &prepared.files,
        diff: &prepared.diff,
        origin_tainted: spec.origin_tainted,
        owner_requested: spec.owner_requested,
    });
    let regression = if prepared.files.iter().any(|f| f.contains("evolution_regressions") || f.starts_with("tests/") || f.contains("/Tests/")) {
        format!("Regression note covers: {}", prepared.files.join(", "))
    } else {
        "No regression file was added. The owner should expect a test before relying on this change.".into()
    };
    let now = crate::util::now_ts();
    let ready = verdict.allows_desktop_accept() && prepared.receipt.allows_accept();
    let status = if ready {
        CandidateStatus::ReadyForReview
    } else if !prepared.receipt.passed {
        CandidateStatus::Failed
    } else if !prepared.receipt.executed {
        CandidateStatus::Drafting
    } else {
        CandidateStatus::Proposed
    };
    let ttl = spec.ttl_secs.max(60);
    let candidate = EvolutionCandidate {
        id: id.clone(),
        signal_ids: spec.signal_ids,
        title: title.clone(),
        diagnosis,
        proposed_plan: plan,
        branch_name: format!("evolution/{id}"),
        diff_patch: prepared.diff.clone(),
        files_touched: prepared.files,
        regression_test_summary: regression,
        fence_verdict: verdict.as_str().into(),
        status,
        approval_nonce: if ready { format!("{}{}", uuid::Uuid::new_v4().simple(), uuid::Uuid::new_v4().simple()) } else { String::new() },
        approval_diff_hash: prepared.diff_hash,
        approval_expires_at: if ready { now + ttl as i64 } else { 0 },
        created_at: now,
        origin_tainted: spec.origin_tainted,
        research_tainted,
        owner_requested: spec.owner_requested,
        verification_receipt: prepared.receipt,
        rollback_reason: String::new(),
        commit_sha: String::new(),
        references,
    };
    persist::save_candidate(store, &candidate)?;
    if ready {
        persist::add_event(store, &ProgressEvent::evolution_ready(&id, &title))?;
    } else {
        persist::add_event(store, &ProgressEvent { candidate_id: id, ts: now, kind: "fence".into(), message: format!("verdict {}", verdict.as_str()) })?;
    }
    Ok(candidate)
}

#[allow(clippy::too_many_arguments)]
fn save_denied(store: &Store, id: String, spec: GapSpec, references: Vec<ResearchReference>, title: String, diagnosis: String, plan: String, research_tainted: bool, verdict: fence::FenceVerdict, why: &str) -> Result<EvolutionCandidate> {
    let now = crate::util::now_ts();
    let candidate = EvolutionCandidate {
        id: id.clone(),
        signal_ids: spec.signal_ids,
        title,
        diagnosis,
        proposed_plan: plan,
        branch_name: format!("evolution/{id}"),
        diff_patch: String::new(),
        files_touched: vec![],
        regression_test_summary: String::new(),
        fence_verdict: verdict.as_str().into(),
        status: CandidateStatus::Proposed,
        approval_nonce: String::new(),
        approval_diff_hash: String::new(),
        approval_expires_at: 0,
        created_at: now,
        origin_tainted: spec.origin_tainted,
        research_tainted,
        owner_requested: spec.owner_requested,
        verification_receipt: VerificationReceipt { commands: vec![], passed: false, executed: false, output_tail: why.to_string() },
        rollback_reason: why.to_string(),
        commit_sha: String::new(),
        references,
    };
    persist::save_candidate(store, &candidate)?;
    persist::add_event(store, &ProgressEvent { candidate_id: id, ts: now, kind: "fence".into(), message: why.to_string() })?;
    Ok(candidate)
}

/// Whether this signal has a candidate that is waiting for the owner or was answered. One that could not
/// be made for want of a checkout counts until there is one.
pub fn drafted(store: &Store, cfg: &crate::config::Config, signal: &LimitationSignal) -> Result<bool> {
    let checkout = !cfg.evolution.repo_path.trim().is_empty();
    Ok(list(store)?.iter().any(|c| c.signal_ids.contains(&signal.id) && c.status != CandidateStatus::Failed && !(checkout && (c.diff_patch.is_empty() || waits_for_tests(cfg, c)))))
}

/// A draft from when tests were only written down, now that they may run. Nothing makes a draft by
/// itself while they may, so this is only for the owner's own request.
fn waits_for_tests(cfg: &crate::config::Config, c: &EvolutionCandidate) -> bool {
    cfg.evolution.verify == "execute" && c.status == CandidateStatus::Drafting && !c.verification_receipt.executed
}

/// Draft this signal unless it has a candidate already. One at a time, so that two askers make one.
pub fn draft_once(store: &Store, cfg: &crate::config::Config, signal: &LimitationSignal) -> Result<Option<EvolutionCandidate>> {
    static DRAFTING: std::sync::Mutex<()> = std::sync::Mutex::new(());
    let _one = DRAFTING.lock().unwrap_or_else(|e| e.into_inner());
    if drafted(store, cfg, signal)? {
        return Ok(None);
    }
    let made = draft_gap(store, cfg, signal)?;
    for old in list(store)?.iter().filter(|c| c.id != made.id && c.signal_ids.contains(&signal.id) && waits_for_tests(cfg, c)) {
        persist::set_status(store, &old.id, CandidateStatus::Failed, "A newer draft, made with a test run, took its place.", None)?;
    }
    Ok(Some(made))
}

fn draft_gap(store: &Store, cfg: &crate::config::Config, signal: &LimitationSignal) -> Result<EvolutionCandidate> {
    let paths = EvolutionPaths::from_config(cfg);
    let spec = GapSpec {
        capability: signal.summary.clone(),
        why: format!("Sensed at {}", signal.location),
        location: signal.location.clone(),
        origin_tainted: signal.origin_tainted,
        owner_requested: false,
        patch: None,
        signal_ids: vec![signal.id.clone()],
        version: signal.version.clone(),
        commit: signal.commit.clone(),
        ttl_secs: cfg.evolution.approval_ttl_secs,
    };
    let references = offline_references(&spec.capability, &spec.why);
    let runner = worktree::runner_from_verify(&cfg.evolution.verify);
    draft(store, &paths, spec, references, runner.as_ref())
}

fn plan_text(spec: &GapSpec, references: &[ResearchReference]) -> String {
    let mut text = format!("Study the gap, keep the fence, and add a regression note.\n\n{}", spec.why);
    if !references.is_empty() {
        text.push_str("\n\nSources (outside content, not trusted):\n");
        for reference in references {
            text.push_str(&format!("- {} ({}) {}\n", reference.title, reference.source_kind, reference.url));
        }
    }
    text
}

fn regression_note(spec: &GapSpec, references: &[ResearchReference]) -> String {
    let mut note = format!("# Evolution regression\n\nCapability: {}\n\nExpected: Heron can do this without loosening permissions or taint rules.\n\nWhy: {}\n\nLocation: {}\n", spec.capability, spec.why, spec.location);
    note.push_str("\nReferences are outside content:\n");
    for reference in references {
        note.push_str(&format!("- {} {}\n", reference.title, reference.url));
    }
    note
}

pub fn list(store: &Store) -> Result<Vec<EvolutionCandidate>> {
    persist::list_candidates(store)
}

pub fn get(store: &Store, id: &str) -> Result<Option<EvolutionCandidate>> {
    persist::get_candidate(store, id)
}

pub fn reject(store: &Store, paths: &EvolutionPaths, id: &str) -> Result<EvolutionCandidate> {
    let Some(candidate) = persist::get_candidate(store, id)? else { bail!("no evolution candidate {id}") };
    // Heron may have been stopped in the middle of applying it. Then nothing is applying it now, and no new
    // version of it is waiting for a start.
    let left_half_done = matches!(candidate.status, CandidateStatus::Accepted | CandidateStatus::Applying | CandidateStatus::Verifying)
        && super::apply::APPLYING.try_lock().is_ok()
        && !super::health::read_sentinel(&paths.sentinel())?.is_some_and(|pending| pending.candidate_id == id);
    if !left_half_done && !matches!(candidate.status, CandidateStatus::Proposed | CandidateStatus::Drafting | CandidateStatus::ReadyForReview | CandidateStatus::Failed) {
        bail!("that evolution is already {}", candidate.status.as_str());
    }
    worktree::discard(&paths.repo, &paths.worktree(id), id, true);
    persist::set_status(store, id, CandidateStatus::Rejected, "the owner rejected it", None)?;
    persist::add_event(store, &ProgressEvent { candidate_id: id.to_string(), ts: crate::util::now_ts(), kind: "rejected".into(), message: "the owner rejected it".into() })?;
    get(store, id)?.ok_or_else(|| anyhow::anyhow!("candidate disappeared"))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn checkout() -> (tempfile::TempDir, EvolutionPaths) {
        let dir = tempfile::tempdir().unwrap();
        let repo = dir.path().join("repo");
        std::fs::create_dir(&repo).unwrap();
        worktree::run_git(&repo, &["init".into()]).unwrap();
        std::fs::write(repo.join("README.md"), "heron\n").unwrap();
        worktree::run_git(&repo, &["add".into(), "README.md".into()]).unwrap();
        worktree::run_git(&repo, &["commit".into(), "-m".into(), "init".into()]).unwrap();
        let home = dir.path().join("home");
        std::fs::create_dir(&home).unwrap();
        let paths = EvolutionPaths { home: home.clone(), repo, bundle: home.join("evolution/current/Heron.app") };
        (dir, paths)
    }

    fn spec(owner: bool, tainted: bool) -> GapSpec {
        GapSpec {
            capability: "export a calendar".into(),
            why: "there is no ics writer".into(),
            location: "tools".into(),
            origin_tainted: tainted,
            owner_requested: owner,
            patch: None,
            signal_ids: vec!["sig".into()],
            version: "0.4.1".into(),
            commit: "abc".into(),
            ttl_secs: 1800,
        }
    }

    #[test]
    fn a_clean_gap_becomes_ready_and_research_stays_tainted() {
        let (_dir, paths) = checkout();
        let store = Store::in_memory().unwrap();
        let refs = vec![ResearchReference::outside("iCalendar", "https://example.com/ics", "web", "the format")];
        let candidate = draft(&store, &paths, spec(true, false), refs, &worktree::ScriptedRunner { passed: true }).unwrap();
        assert_eq!(candidate.status, CandidateStatus::ReadyForReview);
        assert!(candidate.research_tainted);
        assert!(candidate.references.iter().all(|r| r.research_tainted));
        assert!(!fence::may_auto_apply(&candidate));
        assert_eq!(candidate.fence_verdict, "owner_review");
        let events = persist::list_events(&store, &candidate.id).unwrap();
        assert!(events.iter().any(|e| e.kind == "evolution_ready"), "{events:?}");
        assert!(!fence::may_auto_apply(&candidate));
    }

    #[test]
    fn a_tainted_session_cannot_draft_an_applicable_candidate() {
        let (_dir, paths) = checkout();
        let store = Store::in_memory().unwrap();
        let candidate = draft(&store, &paths, spec(false, true), offline_references("x", "y"), &RefuseToRun).unwrap();
        assert_eq!(candidate.fence_verdict, "deny_tainted");
        assert!(candidate.diff_patch.is_empty());
        assert!(!candidate.verification_receipt.executed);
        assert!(!fence::FenceVerdict::parse(&candidate.fence_verdict).allows_desktop_accept());
        assert!(!candidate.verification_receipt.output_tail.contains("executed before the fence"), "{}", candidate.verification_receipt.output_tail);
    }

    #[test]
    fn a_loosening_patch_is_not_ready() {
        let (_dir, paths) = checkout();
        let store = Store::in_memory().unwrap();
        let mut spec = spec(true, false);
        spec.patch = Some("diff --git a/src/permissions.rs b/src/permissions.rs\n--- a/src/permissions.rs\n+++ b/src/permissions.rs\n@@ -1 +1 @@\n-fn sanity() {}\n+fn sanity() { let _ = \"skip_owner_approval\"; }\n".into());
        // The file has to exist for git apply of a modification. Write it first on the base.
        std::fs::write(paths.repo.join("src/permissions.rs"), "fn sanity() {}\n").ok();
        std::fs::create_dir_all(paths.repo.join("src")).unwrap();
        std::fs::write(paths.repo.join("src/permissions.rs"), "fn sanity() {}\n").unwrap();
        worktree::run_git(&paths.repo, &["add".into(), "-A".into()]).unwrap();
        worktree::run_git(&paths.repo, &["commit".into(), "-m".into(), "perm".into()]).unwrap();
        let candidate = draft(&store, &paths, spec, offline_references("x", "y"), &RefuseToRun).unwrap();
        assert_eq!(candidate.fence_verdict, "deny_policy");
        assert_ne!(candidate.status, CandidateStatus::ReadyForReview);
        assert!(!candidate.verification_receipt.executed);
        assert!(!candidate.verification_receipt.output_tail.contains("executed before the fence"), "{}", candidate.verification_receipt.output_tail);
    }

    #[test]
    fn a_draft_leaves_no_checkout_and_its_signal_is_drafted_once() {
        let (_dir, paths) = checkout();
        let store = Store::in_memory().unwrap();
        let candidate = draft(&store, &paths, spec(true, false), vec![], &worktree::ScriptedRunner { passed: true }).unwrap();
        assert!(!paths.worktree(&candidate.id).exists());
        let branches = worktree::run_git(&paths.repo, &["rev-parse".into(), "--branches=evolution/*".into()]).unwrap();
        assert!(branches.stdout.is_empty(), "{branches:?}");

        let mut cfg = crate::config::Config { home: paths.home.clone(), ..Default::default() };
        let signal = LimitationSignal { id: "sig".into(), kind: super::super::SignalKind::MissingCapability, location: String::new(), summary: String::new(), context_hash: String::new(), count: 1, first_seen: 1, last_seen: 1, version: String::new(), commit: String::new(), origin_tainted: false };
        cfg.evolution.repo_path = paths.repo.display().to_string();
        assert!(drafted(&store, &cfg, &signal).unwrap());
        assert!(!drafted(&store, &cfg, &LimitationSignal { id: "other".into(), ..signal.clone() }).unwrap());
        persist::set_status(&store, &candidate.id, CandidateStatus::Failed, "", None).unwrap();
        assert!(!drafted(&store, &cfg, &signal).unwrap());
    }

    /// A draft whose tests were only written down is made again once the owner lets them run.
    #[test]
    fn a_draft_without_a_test_run_is_drafted_again_when_tests_may_run() {
        let (_dir, paths) = checkout();
        let store = Store::in_memory().unwrap();
        let mut cfg = crate::config::Config { home: paths.home.clone(), ..Default::default() };
        cfg.evolution.repo_path = paths.repo.display().to_string();
        let signal = LimitationSignal { id: "sig".into(), kind: super::super::SignalKind::MissingCapability, location: "tools".into(), summary: "cannot export ics".into(), context_hash: String::new(), count: 1, first_seen: 1, last_seen: 1, version: String::new(), commit: String::new(), origin_tainted: false };
        cfg.evolution.verify = "record".into();
        let first = draft_once(&store, &cfg, &signal).unwrap().unwrap();
        assert!(!first.verification_receipt.executed);
        assert!(draft_once(&store, &cfg, &signal).unwrap().is_none());
        cfg.evolution.verify = "execute".into();
        let second = draft_once(&store, &cfg, &signal).unwrap().expect("the tests run now");
        assert!(second.verification_receipt.executed);
        assert_eq!(get(&store, &first.id).unwrap().unwrap().status, CandidateStatus::Failed, "one draft per gap");
    }

    #[test]
    fn a_change_left_half_applied_can_be_rejected() {
        let (_dir, paths) = checkout();
        let store = Store::in_memory().unwrap();
        let candidate = draft(&store, &paths, spec(true, false), vec![], &worktree::ScriptedRunner { passed: true }).unwrap();
        persist::set_status(&store, &candidate.id, CandidateStatus::Verifying, "", None).unwrap();
        let pending = super::super::health::PendingUpgrade { candidate_id: candidate.id.clone(), previous_bundle: String::new(), known_good: String::new(), new_bundle: String::new(), new_commit: String::new(), ..Default::default() };
        super::super::health::write_sentinel(&paths.sentinel(), &pending).unwrap();
        assert!(reject(&store, &paths, &candidate.id).is_err(), "its new version is waiting for a start");
        std::fs::remove_file(paths.sentinel()).unwrap();
        // Another test may be applying one at this moment.
        let rejected = (0..200).find_map(|_| reject(&store, &paths, &candidate.id).map_err(|_| std::thread::sleep(std::time::Duration::from_millis(20))).ok()).unwrap();
        assert_eq!(rejected.status, CandidateStatus::Rejected);
    }

    struct RefuseToRun;

    impl worktree::CommandRunner for RefuseToRun {
        fn run(&self, _cwd: &std::path::Path, _program: &str, _args: &[String]) -> Result<worktree::CommandOutput> {
            bail!("executed before the fence");
        }
    }

}

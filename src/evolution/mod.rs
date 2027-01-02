//! The organism: sense a limitation, remember it, research a gap, and propose a patch the owner
//! accepts on this Mac. Nothing here applies itself, and a tainted origin cannot loosen policy.
//!
//! The fence that judges a diff is the one compiled into the running binary
//! ([`fence`]), the same rule as `docs/designs/heron-harness2.md` §3.

pub mod apply;
pub mod command;
pub mod engine;
pub mod persist;
pub mod fence;
pub mod health;
pub mod own_change;
pub mod research;
pub mod routes;
pub mod signals;
pub mod tool;
pub mod ways;
pub mod worktree;

use serde::{Deserialize, Serialize};
use std::sync::OnceLock;

/// Why a limitation was sensed.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum SignalKind {
    Error,
    Limitation,
    MissingCapability,
    Performance,
    UserReported,
}

impl SignalKind {
    pub fn as_str(self) -> &'static str {
        match self {
            SignalKind::Error => "Error",
            SignalKind::Limitation => "Limitation",
            SignalKind::MissingCapability => "MissingCapability",
            SignalKind::Performance => "Performance",
            SignalKind::UserReported => "UserReported",
        }
    }

    pub fn parse(raw: &str) -> Option<Self> {
        Some(match raw {
            "Error" => SignalKind::Error,
            "Limitation" => SignalKind::Limitation,
            "MissingCapability" => SignalKind::MissingCapability,
            "Performance" => SignalKind::Performance,
            "UserReported" => SignalKind::UserReported,
            _ => return None,
        })
    }
}

/// Where a candidate sits. The owner accepts only `ReadyForReview`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum CandidateStatus {
    Proposed,
    Drafting,
    ReadyForReview,
    Accepted,
    Applying,
    Verifying,
    Applied,
    RolledBack,
    Rejected,
    Failed,
}

impl CandidateStatus {
    pub fn as_str(self) -> &'static str {
        match self {
            CandidateStatus::Proposed => "Proposed",
            CandidateStatus::Drafting => "Drafting",
            CandidateStatus::ReadyForReview => "ReadyForReview",
            CandidateStatus::Accepted => "Accepted",
            CandidateStatus::Applying => "Applying",
            CandidateStatus::Verifying => "Verifying",
            CandidateStatus::Applied => "Applied",
            CandidateStatus::RolledBack => "RolledBack",
            CandidateStatus::Rejected => "Rejected",
            CandidateStatus::Failed => "Failed",
        }
    }

    pub fn parse(raw: &str) -> Option<Self> {
        Some(match raw {
            "Proposed" => CandidateStatus::Proposed,
            "Drafting" => CandidateStatus::Drafting,
            "ReadyForReview" => CandidateStatus::ReadyForReview,
            "Accepted" => CandidateStatus::Accepted,
            "Applying" => CandidateStatus::Applying,
            "Verifying" => CandidateStatus::Verifying,
            "Applied" => CandidateStatus::Applied,
            "RolledBack" => CandidateStatus::RolledBack,
            "Rejected" => CandidateStatus::Rejected,
            "Failed" => CandidateStatus::Failed,
            _ => return None,
        })
    }
}

/// One sensed limitation. Repeated hits with the same context increment `count`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct LimitationSignal {
    pub id: String,
    pub kind: SignalKind,
    pub location: String,
    pub summary: String,
    pub context_hash: String,
    pub count: i64,
    pub first_seen: i64,
    pub last_seen: i64,
    pub version: String,
    pub commit: String,
    pub origin_tainted: bool,
}

/// What the local verifier reported before a candidate may be shown for Accept.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct VerificationReceipt {
    pub commands: Vec<Vec<String>>,
    pub passed: bool,
    /// False when the commands were only planned. Accept refuses that receipt.
    pub executed: bool,
    pub output_tail: String,
}

impl VerificationReceipt {
    pub fn allows_accept(&self) -> bool {
        self.executed && self.passed
    }
}

/// A proposed change. `research_tainted` is true whenever references were gathered: those sources
/// are outside content, so the candidate cannot apply itself.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct EvolutionCandidate {
    pub id: String,
    pub signal_ids: Vec<String>,
    pub title: String,
    pub diagnosis: String,
    pub proposed_plan: String,
    pub branch_name: String,
    pub diff_patch: String,
    pub files_touched: Vec<String>,
    pub regression_test_summary: String,
    pub fence_verdict: String,
    pub status: CandidateStatus,
    pub approval_nonce: String,
    pub approval_diff_hash: String,
    pub approval_expires_at: i64,
    pub created_at: i64,
    pub origin_tainted: bool,
    pub research_tainted: bool,
    pub owner_requested: bool,
    pub verification_receipt: VerificationReceipt,
    pub rollback_reason: String,
    pub commit_sha: String,
    pub references: Vec<research::ResearchReference>,
}

/// Progress the desktop streams while a candidate is researched, verified, or swapped.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ProgressEvent {
    pub candidate_id: String,
    pub ts: i64,
    pub kind: String,
    pub message: String,
}

impl ProgressEvent {
    pub fn evolution_ready(candidate_id: &str, title: &str) -> Self {
        ProgressEvent {
            candidate_id: candidate_id.to_string(),
            ts: crate::util::now_ts(),
            kind: "evolution_ready".into(),
            message: format!("Evolution ready: {title}"),
        }
    }
}

/// Directories the organism uses. Tests point every path at a temporary folder.
#[derive(Debug, Clone)]
pub struct EvolutionPaths {
    pub home: std::path::PathBuf,
    pub repo: std::path::PathBuf,
    pub bundle: std::path::PathBuf,
}

impl EvolutionPaths {
    pub fn from_config(cfg: &crate::config::Config) -> Self {
        let home = cfg.home.clone();
        let bundle = if cfg.evolution.bundle_path.trim().is_empty() {
            Self::own_bundle(&home)
        } else {
            std::path::PathBuf::from(&cfg.evolution.bundle_path)
        };
        EvolutionPaths { home, repo: std::path::PathBuf::from(&cfg.evolution.repo_path), bundle }
    }

    /// The bundle Heron keeps for itself when the settings name none. Nothing starts it.
    pub fn own_bundle(home: &std::path::Path) -> std::path::PathBuf {
        home.join("evolution/current/Heron.app")
    }

    pub fn evolution_dir(&self) -> std::path::PathBuf {
        self.home.join("evolution")
    }

    pub fn worktree(&self, id: &str) -> std::path::PathBuf {
        self.evolution_dir().join("worktrees").join(id)
    }

    pub fn staging(&self) -> std::path::PathBuf {
        self.evolution_dir().join("staging/Heron.app")
    }

    pub fn known_good(&self) -> std::path::PathBuf {
        self.evolution_dir().join("known-good/Heron.app")
    }

    pub fn sentinel(&self) -> std::path::PathBuf {
        self.evolution_dir().join("pending-upgrade.json")
    }
}

pub fn new_id() -> String {
    uuid::Uuid::new_v4().simple().to_string()
}

pub fn diff_hash(diff: &str) -> String {
    crate::util::sha256_hex(diff.as_bytes())
}

fn progress_bus() -> &'static tokio::sync::broadcast::Sender<String> {
    static BUS: OnceLock<tokio::sync::broadcast::Sender<String>> = OnceLock::new();
    BUS.get_or_init(|| tokio::sync::broadcast::channel(256).0)
}

pub fn publish_progress(event: &ProgressEvent) {
    if let Ok(text) = serde_json::to_string(event) {
        let _ = progress_bus().send(text);
    }
}

pub fn subscribe_progress() -> tokio::sync::broadcast::Receiver<String> {
    progress_bus().subscribe()
}

/// The build this binary was compiled as.
pub fn build_version() -> String {
    env!("CARGO_PKG_VERSION").to_string()
}

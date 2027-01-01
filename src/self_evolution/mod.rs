//! Self-Evolution v2: idle memory consolidation, skill distillation, scorecards, and the
//! Evolution + Memory timeline.
//!
//! Security invariants:
//! - The idle pass never confirms a memory and never writes a skill.
//! - Tainted or outside content stays unconfirmed.
//! - Proposed skills grant no permission and cannot loosen policy.
//! - Applying, rejecting, or rolling back a proposal is an owner action at the computer.

pub mod consolidate;
pub mod distill;
pub mod persist;
pub mod scorecard;
pub mod timeline;

use crate::app::App;
use crate::config::Config;
use crate::organism::{Organism, RunStatus};
use crate::skills;
use crate::store::Store;
use anyhow::{bail, Result};
use serde::{Deserialize, Serialize};
use serde_json::Value;

pub use persist::{list_memory_proposals, list_revisions, list_scorecards, list_skill_proposals};
pub use timeline::TimelineItem;

const IDLE_EVERY: i64 = 60 * 60;
const LAST_IDLE: &str = "self_evolution:last_idle";
/// The last try, finished or not, so one that fails waits its hour too.
const TRIED_IDLE: &str = "self_evolution:tried_idle";

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ProposalStatus {
    Pending,
    Approved,
    Rejected,
    Applied,
    RolledBack,
}

impl ProposalStatus {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Pending => "pending",
            Self::Approved => "approved",
            Self::Rejected => "rejected",
            Self::Applied => "applied",
            Self::RolledBack => "rolled_back",
        }
    }

    pub fn parse(raw: &str) -> Option<Self> {
        Some(match raw {
            "pending" => Self::Pending,
            "approved" => Self::Approved,
            "rejected" => Self::Rejected,
            "applied" => Self::Applied,
            "rolled_back" => Self::RolledBack,
            _ => return None,
        })
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct MemoryProposal {
    pub id: String,
    pub kind: String,
    pub status: ProposalStatus,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub valid_until: Option<i64>,
    pub memory_ids: Vec<i64>,
    pub summary: String,
    pub detail: Value,
    pub origin_tainted: bool,
    pub outside: bool,
    pub created_at: i64,
    pub decided_at: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct SkillProposal {
    pub id: String,
    pub kind: String,
    pub status: ProposalStatus,
    pub name: String,
    pub title: String,
    pub body: String,
    pub diff: String,
    #[serde(serialize_with = "distill::previous_for_display")]
    pub previous_body: String,
    pub signal_ids: Vec<String>,
    pub origin_tainted: bool,
    pub created_at: i64,
    pub decided_at: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct SkillRevision {
    pub id: String,
    pub proposal_id: String,
    pub name: String,
    #[serde(serialize_with = "distill::previous_for_display")]
    pub previous_body: String,
    pub new_body: String,
    pub diff: String,
    pub applied_at: i64,
    pub rolled_back_at: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct SkillScorecard {
    pub name: String,
    pub uses: i64,
    pub successes: i64,
    pub failures: i64,
    pub done_check_pass: i64,
    pub done_check_fail: i64,
    pub undo_count: i64,
    pub updated_at: i64,
}

impl SkillScorecard {
    pub fn empty(name: &str) -> Self {
        Self {
            name: name.into(),
            uses: 0,
            successes: 0,
            failures: 0,
            done_check_pass: 0,
            done_check_fail: 0,
            undo_count: 0,
            updated_at: 0,
        }
    }

    pub fn done_check_pass_rate(&self) -> f64 {
        let total = self.done_check_pass + self.done_check_fail;
        if total == 0 {
            0.0
        } else {
            self.done_check_pass as f64 / total as f64
        }
    }
}

pub fn new_id() -> String {
    uuid::Uuid::new_v4().simple().to_string()
}

pub fn unified_diff(before: &str, after: &str) -> String {
    let mut out = String::from("--- previous\n+++ proposed\n");
    for line in before.lines() {
        out.push('-');
        out.push_str(line);
        out.push('\n');
    }
    for line in after.lines() {
        out.push('+');
        out.push_str(line);
        out.push('\n');
    }
    out
}

/// Run consolidation and distillation. Never confirms memories or writes skills.
pub fn idle_pass(store: &Store, cfg: &Config) -> Result<IdleReport> {
    let ingest = crate::inherit::ingest(store, cfg);
    let memories = consolidate::run(store)?;
    let skills = distill::run(store, cfg)?;
    ingest.map_err(|err| {
        if err.is::<toml::de::Error>() {
            anyhow::anyhow!("Could not read {}. Check the file and try again.", crate::inherit::directive::OVERRIDE_FILE)
        } else {
            anyhow::anyhow!("Could not import AI sessions. Check the sources and try again.")
        }
    })?;
    store.kv_set(LAST_IDLE, &crate::util::now_ts().to_string())?;
    Ok(IdleReport { memory_proposals: memories, skill_proposals: skills })
}

#[derive(Debug, Clone, Serialize)]
pub struct IdleReport {
    pub memory_proposals: Vec<MemoryProposal>,
    pub skill_proposals: Vec<SkillProposal>,
}

/// When the computer is idle, run the overnight pass at most once an hour, then advance long runs.
pub async fn background_tick(app: &App) {
    if app.paused() {
        return;
    }
    drive_active_runs(app).await;
    let idle = app.runs.ids().is_empty() && app.unattended.ids().is_empty();
    if !idle {
        return;
    }
    let now = crate::util::now_ts();
    let last = [LAST_IDLE, TRIED_IDLE].iter().filter_map(|key| app.store.kv_get(key)?.parse::<i64>().ok()).max().unwrap_or(0);
    if now - last < IDLE_EVERY || app.store.kv_set(TRIED_IDLE, &now.to_string()).is_err() {
        return;
    }
    let (store, cfg) = (app.store.clone(), app.cfg());
    match tokio::task::spawn_blocking(move || idle_pass(&store, &cfg)).await {
        Ok(Err(err)) => eprintln!("heron: idle self-evolution pass failed: {err:#}"),
        Err(err) => eprintln!("heron: idle self-evolution pass stopped: {err}"),
        Ok(Ok(_)) => {}
    }
}

/// Tick each active persistent run once, at a tool boundary.
pub async fn drive_active_runs(app: &App) {
    let org = Organism::from_app(app);
    let Ok(runs) = org.list() else { return };
    for run in runs {
        if run.status != RunStatus::Active || !run.hold.is_empty() {
            continue;
        }
        let _ = org.tick(&run.id).await;
    }
}

/// Keep ticking one run until it waits, finishes, or uses its iteration budget.
pub async fn drive_run(app: &App, id: &str) -> Result<crate::organism::PersistentRun, crate::organism::OrganismError> {
    let org = Organism::from_app(app);
    let mut run = org.get(id)?;
    for _ in 0..run.max_iterations.max(1) {
        if run.status != RunStatus::Active || !run.hold.is_empty() {
            break;
        }
        run = org.tick(id).await?;
    }
    Ok(run)
}

pub fn approve_memory(store: &Store, id: &str, keep_id: Option<i64>) -> Result<MemoryProposal> {
    persist::decide_memory(store, id, persist::MemoryDecision::Approve(keep_id))
}

pub fn reject_memory(store: &Store, id: &str) -> Result<MemoryProposal> {
    persist::decide_memory(store, id, persist::MemoryDecision::Reject)
}

pub fn approve_skill(store: &Store, cfg: &Config, id: &str) -> Result<SkillProposal> {
    let lock = skills::lock_skill_writes(&cfg.home)?;
    let proposal = persist::get_skill_proposal(store, id)?.ok_or_else(|| persist::missing("that skill proposal"))?;
    if proposal.status != ProposalStatus::Pending {
        bail!("that skill proposal is not waiting for a decision");
    }
    if distill::loosens_policy(&proposal.body) {
        bail!("that skill proposal would loosen security policy");
    }
    if proposal.body.is_empty() {
        bail!("cannot approve an empty skill");
    }
    let revision = SkillRevision {
        id: new_id(),
        proposal_id: proposal.id.clone(),
        name: proposal.name.clone(),
        previous_body: proposal.previous_body.clone(),
        new_body: proposal.body.clone(),
        diff: proposal.diff.clone(),
        applied_at: crate::util::now_ts(),
        rolled_back_at: 0,
    };
    change_skill(cfg, &lock, &proposal.name, &proposal.previous_body, &proposal.body, || {
        persist::commit_applied_revision(store, &revision, id, revision.applied_at)
    })?;
    persist::get_skill_proposal(store, id)?.ok_or_else(|| persist::missing("that skill proposal"))
}

fn change_skill(
    cfg: &Config,
    lock: &crate::config::ConfigLock,
    name: &str,
    before: &str,
    after: &str,
    commit: impl FnOnce() -> Result<()>,
) -> Result<()> {
    let dir = cfg.skills_dir();
    let replace = |expected: &str, next: &str| -> Result<()> {
        if skills::review_target(&dir, name)? != expected {
            bail!("that skill changed after review");
        }
        if next.is_empty() {
            if !skills::remove(&dir, name)? {
                bail!("could not remove the reviewed skill");
            }
        } else {
            skills::write_locked(cfg, name, next, lock)?;
        }
        if skills::review_target(&dir, name)? != next {
            bail!("the skill file did not match the approved text");
        }
        Ok(())
    };
    replace(before, after)?;
    if let Err(err) = commit() {
        replace(after, before)?;
        return Err(err);
    }
    Ok(())
}

pub fn reject_skill(store: &Store, id: &str) -> Result<SkillProposal> {
    persist::set_skill_proposal_status(store, id, ProposalStatus::Pending, ProposalStatus::Rejected, crate::util::now_ts())?;
    persist::get_skill_proposal(store, id)?.ok_or_else(|| persist::missing("that skill proposal"))
}

pub fn rollback_revision(store: &Store, cfg: &Config, id: &str) -> Result<SkillRevision> {
    let lock = skills::lock_skill_writes(&cfg.home)?;
    let revision = persist::get_revision(store, id)?.ok_or_else(|| persist::missing("that skill revision"))?;
    if revision.rolled_back_at != 0 {
        bail!("that skill revision is already rolled back");
    }
    if let Some(latest) = persist::latest_active_revision(store, &revision.name)? {
        if latest.id != revision.id {
            bail!("a newer revision of that skill is still applied");
        }
    }
    change_skill(cfg, &lock, &revision.name, &revision.new_body, &revision.previous_body, || {
        persist::mark_revision_rolled_back(store, id, crate::util::now_ts())
    })?;
    persist::get_revision(store, id)?.ok_or_else(|| persist::missing("that skill revision"))
}

#[cfg(test)]
mod tests;

#[cfg(test)]
mod proposal_reads;

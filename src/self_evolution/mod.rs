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
    if cfg.inherit.enabled {
        let _ = crate::inherit::ingest(store, cfg);
    }
    let memories = consolidate::run(store)?;
    let skills = distill::run(store, cfg)?;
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
    let last = app.store.kv_get(LAST_IDLE).and_then(|v| v.parse::<i64>().ok()).unwrap_or(0);
    if now - last < IDLE_EVERY {
        return;
    }
    if let Err(err) = idle_pass(&app.store, app.cfg().as_ref()) {
        eprintln!("heron: idle self-evolution pass failed: {err:#}");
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
    let proposal = persist::get_memory_proposal(store, id)?.ok_or_else(|| persist::missing("that memory proposal"))?;
    if proposal.status != ProposalStatus::Pending {
        bail!("that memory proposal is not waiting for a decision");
    }
    consolidate::apply(store, &proposal, keep_id)?;
    persist::set_memory_proposal_status(store, id, ProposalStatus::Approved, crate::util::now_ts())?;
    persist::get_memory_proposal(store, id)?.ok_or_else(|| persist::missing("that memory proposal"))
}

pub fn reject_memory(store: &Store, id: &str) -> Result<MemoryProposal> {
    persist::set_memory_proposal_status(store, id, ProposalStatus::Rejected, crate::util::now_ts())?;
    persist::get_memory_proposal(store, id)?.ok_or_else(|| persist::missing("that memory proposal"))
}

pub fn approve_skill(store: &Store, cfg: &Config, id: &str) -> Result<SkillProposal> {
    let proposal = persist::get_skill_proposal(store, id)?.ok_or_else(|| persist::missing("that skill proposal"))?;
    if proposal.status != ProposalStatus::Pending {
        bail!("that skill proposal is not waiting for a decision");
    }
    if distill::loosens_policy(&proposal.body) {
        bail!("that skill proposal would loosen security policy");
    }
    let prior = current_skill_text(cfg, &proposal.name);
    skills::write_or_replace(cfg, &proposal.name, &proposal.body)?;
    if let Err(err) = verify_skill_text(cfg, &proposal.name, &proposal.body) {
        restore_skill(cfg, &proposal.name, prior.as_deref())?;
        return Err(err);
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
    if let Err(err) = persist::insert_revision(store, &revision) {
        restore_skill(cfg, &proposal.name, prior.as_deref())?;
        return Err(err);
    }
    if let Err(err) = persist::set_skill_proposal_status(store, id, ProposalStatus::Pending, ProposalStatus::Applied, crate::util::now_ts()) {
        restore_skill(cfg, &proposal.name, prior.as_deref())?;
        return Err(err);
    }
    persist::get_skill_proposal(store, id)?.ok_or_else(|| persist::missing("that skill proposal"))
}

fn current_skill_text(cfg: &Config, name: &str) -> Option<String> {
    std::fs::read_to_string(cfg.skills_dir().join(format!("{name}.md"))).ok()
}

fn verify_skill_text(cfg: &Config, name: &str, expected: &str) -> Result<()> {
    if current_skill_text(cfg, name).unwrap_or_default() != expected {
        bail!("the skill file did not match the approved text");
    }
    Ok(())
}

fn restore_skill(cfg: &Config, name: &str, prior: Option<&str>) -> Result<()> {
    match prior {
        Some(body) if !body.trim().is_empty() => skills::write_or_replace(cfg, name, body),
        _ => {
            let _ = skills::remove(&cfg.skills_dir(), name)?;
            Ok(())
        }
    }
}

pub fn reject_skill(store: &Store, id: &str) -> Result<SkillProposal> {
    persist::set_skill_proposal_status(store, id, ProposalStatus::Pending, ProposalStatus::Rejected, crate::util::now_ts())?;
    persist::get_skill_proposal(store, id)?.ok_or_else(|| persist::missing("that skill proposal"))
}

pub fn rollback_revision(store: &Store, cfg: &Config, id: &str) -> Result<SkillRevision> {
    let revision = persist::get_revision(store, id)?.ok_or_else(|| persist::missing("that skill revision"))?;
    if revision.rolled_back_at != 0 {
        bail!("that skill revision is already rolled back");
    }
    if let Some(latest) = persist::latest_active_revision(store, &revision.name)? {
        if latest.id != revision.id {
            bail!("a newer revision of that skill is still applied");
        }
    }
    if let Some(current) = current_skill_text(cfg, &revision.name) {
        if current != revision.new_body {
            bail!("that skill changed after this revision was applied");
        }
    } else if !revision.new_body.trim().is_empty() {
        bail!("that skill is no longer on disk");
    }
    if revision.previous_body.trim().is_empty() {
        skills::remove(&cfg.skills_dir(), &revision.name)?;
    } else {
        skills::write_or_replace(cfg, &revision.name, &revision.previous_body)?;
    }
    persist::mark_revision_rolled_back(store, id, crate::util::now_ts())?;
    let _ = persist::set_skill_proposal_status(store, &revision.proposal_id, ProposalStatus::Applied, ProposalStatus::RolledBack, crate::util::now_ts());
    persist::get_revision(store, id)?.ok_or_else(|| persist::missing("that skill revision"))
}

#[cfg(test)]
mod tests;

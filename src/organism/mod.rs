//! Persistent organism runtime.
//!
//! A multi-step run is a row in `persistent_runs`, so it survives a daemon restart, sleep, and the
//! end of the conversation that was holding it. Each pass is Act → Observe → Verify → Record →
//! Adapt ([`feedback`]). When the context window fills, [`handoff`] freezes the run at a tool
//! boundary and continues it in a new session. Taint is copied onto that session and is never
//! cleared. Learnings go through [`memory_sync`], which cannot turn outside content into a
//! confirmed owner memory or into a permission.

mod feedback;
mod handoff;
mod memory_sync;
pub mod routes;

use crate::app::App;
use crate::config::Config;
use crate::events::EventBus;
use crate::intelligence::Criterion;
use crate::memory::Memory;
use crate::permissions::Policy;
use crate::store::Store;
use crate::util::now_ts;
use anyhow::Context;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::BTreeMap;
use std::path::PathBuf;
use std::sync::Arc;

pub use feedback::{decide_action, ActionGate, FeedbackVerdict, GateDecision, ProposedAction};
pub use handoff::{estimate_tokens, utilization, HandoffTrigger};
pub use memory_sync::forced_source;

/// Fraction of the context window that starts a handoff when settings do not say otherwise.
pub const DEFAULT_HANDOFF_THRESHOLD: f64 = 0.82;
/// Capsule schema. A later reader refuses a version it does not know.
pub const CAPSULE_VERSION: u32 = 1;

pub(crate) const EVENT_FEEDBACK: &str = "feedback_tick";
pub(crate) const EVENT_PRESSURE: &str = "context_pressure";
pub(crate) const EVENT_HANDOFF: &str = "session_handoff";

/// Why a stored or requested organism operation was refused.
#[derive(Debug)]
pub enum OrganismError {
    NotFound,
    Conflict(String),
    Invalid(String),
    Store(anyhow::Error),
}

impl std::fmt::Display for OrganismError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::NotFound => write!(f, "that persistent run does not exist"),
            Self::Conflict(message) | Self::Invalid(message) => write!(f, "{message}"),
            Self::Store(error) => write!(f, "{error:#}"),
        }
    }
}

impl std::error::Error for OrganismError {}

fn store_err(error: anyhow::Error) -> OrganismError {
    OrganismError::Store(error)
}

/// Where a capsule field came from. Outside and inference stay untrusted across a handoff.
#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum FieldProvenance {
    Owner,
    Outside,
    Inference,
}

/// A piece of working context, with the provenance the next session must keep.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct ProvenanceText {
    pub text: String,
    pub provenance: FieldProvenance,
    #[serde(default)]
    pub untrusted: bool,
}

/// Show a field to the next session without letting a tainted run relabel it as the owner's.
pub fn present_field(run_tainted: bool, field: &ProvenanceText) -> ProvenanceText {
    let outside = run_tainted || field.provenance != FieldProvenance::Owner || field.untrusted;
    ProvenanceText {
        text: field.text.clone(),
        provenance: if outside {
            FieldProvenance::Outside
        } else {
            FieldProvenance::Owner
        },
        untrusted: outside,
    }
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum RunStatus {
    Active,
    Paused,
    Cancelled,
    Completed,
    BudgetExhausted,
}

impl RunStatus {
    fn as_str(self) -> &'static str {
        match self {
            Self::Active => "active",
            Self::Paused => "paused",
            Self::Cancelled => "cancelled",
            Self::Completed => "completed",
            Self::BudgetExhausted => "budget_exhausted",
        }
    }

    fn is_runnable(self) -> bool {
        matches!(self, Self::Active)
    }
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq, Default)]
#[serde(rename_all = "snake_case")]
pub enum StepStatus {
    #[default]
    Pending,
    Running,
    Done,
    Blocked,
    Failed,
}

/// One planned action. `owner_approved` is intentionally not a field: a plan cannot grant itself
/// an approval. The feedback loop reads the approvals table.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct PlanStep {
    pub id: String,
    pub tool: String,
    pub summary: String,
    #[serde(default = "default_effect_name")]
    pub effect: String,
    #[serde(default)]
    pub args: Value,
    #[serde(default)]
    pub output: String,
    #[serde(default)]
    pub path: Option<String>,
    /// Claimed by the plan. Verification ignores it; only a passed artifact check records a sha.
    #[serde(default)]
    pub sha256: Option<String>,
    #[serde(default)]
    pub test_result: Option<String>,
    #[serde(default)]
    pub attempts: u32,
    #[serde(default = "default_max_attempts")]
    pub max_attempts: u32,
    #[serde(default)]
    pub status: StepStatus,
}

fn default_effect_name() -> String {
    "local_read".into()
}

fn default_max_attempts() -> u32 {
    2
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct FailedAttempt {
    pub step_id: String,
    pub tool: String,
    pub reason: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct ArtifactRef {
    pub path: String,
    #[serde(default)]
    pub sha256: Option<String>,
    #[serde(default)]
    pub label: String,
}

/// A step verification accepted. `sha256` is set only when an authorized digest check passed.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct CompletedStep {
    pub id: String,
    pub tool: String,
    #[serde(default)]
    pub path: Option<String>,
    #[serde(default)]
    pub sha256: Option<String>,
    #[serde(default)]
    pub test_result: Option<String>,
    pub observation: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct PersistentRun {
    pub id: String,
    pub goal: String,
    pub acceptance: Vec<Criterion>,
    pub status: RunStatus,
    #[serde(default)]
    pub stop_reason: String,
    pub session_id: String,
    pub tainted: bool,
    #[serde(default)]
    pub taint_sources: Vec<String>,
    pub context_limit: u64,
    pub estimated_tokens: u64,
    #[serde(default)]
    pub tokens_at_handoff: u64,
    pub handoff_threshold: f64,
    pub max_iterations: u32,
    pub iteration: u32,
    pub steps: Vec<PlanStep>,
    #[serde(default)]
    pub outputs: Value,
    #[serde(default)]
    pub failed_attempts: Vec<FailedAttempt>,
    #[serde(default)]
    pub assumptions: Vec<ProvenanceText>,
    #[serde(default)]
    pub artifacts: Vec<ArtifactRef>,
    #[serde(default)]
    pub pending_notes: Vec<String>,
    #[serde(default)]
    pub decisions: Vec<String>,
    #[serde(default)]
    pub completed: Vec<CompletedStep>,
    /// Permission requests carried with the run. They are recorded and never applied.
    #[serde(default)]
    pub policy_requests: Vec<String>,
    /// `approval:<step>` or `owner_confirmation` while the loop is waiting, not spinning.
    #[serde(default)]
    pub hold: String,
    pub created_at: i64,
    pub updated_at: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct FeedbackIteration {
    pub id: i64,
    pub run_id: String,
    pub session_id: String,
    pub n: u32,
    pub action: String,
    pub observation: String,
    pub verdict: String,
    pub retry_strategy: String,
    pub detail: Value,
    pub created_at: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct HandoffCapsule {
    pub version: u32,
    pub run_id: String,
    pub from_session_id: String,
    pub to_session_id: String,
    pub generation: u32,
    pub reason: String,
    pub goal: String,
    pub acceptance: Vec<Criterion>,
    pub verified_completed_steps: Vec<CompletedStep>,
    pub pending_next_steps: Vec<PlanStep>,
    pub open_decisions: Vec<String>,
    pub blockers: Vec<String>,
    pub active_artifacts: Vec<ArtifactRef>,
    pub workspace: String,
    /// Heron does not invent a VM id. References the run actually holds are listed here.
    #[serde(default)]
    pub vm_refs: Vec<String>,
    pub working_assumptions: Vec<ProvenanceText>,
    pub failed_attempts: Vec<FailedAttempt>,
    pub tainted: bool,
    pub taint_sources: Vec<String>,
    /// JSON fields the next session must treat as untrusted.
    pub outside_fields: Vec<String>,
    /// Policy changes requested inside the capsule. Never granted.
    pub ignored_policy_requests: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct ContextPressure {
    pub run_id: String,
    pub session_id: String,
    pub estimated_tokens: u64,
    pub context_limit: u64,
    pub utilization: f64,
    pub threshold: f64,
    pub handoff_due: bool,
}

/// What a caller asks the runtime to keep doing.
pub struct NewRun {
    pub goal: String,
    pub acceptance: Vec<Criterion>,
    pub steps: Vec<PlanStep>,
    pub tainted: bool,
    pub taint_sources: Vec<String>,
    pub session_id: Option<String>,
    pub assumptions: Vec<ProvenanceText>,
    pub policy_requests: Vec<String>,
    pub estimated_tokens: u64,
}

/// The durable runtime. Cloning is cheap; the store and the event bus are shared.
pub struct Organism {
    pub store: Store,
    pub memory: Memory,
    pub events: EventBus,
    pub policy: Arc<Policy>,
    pub workspace: PathBuf,
    pub cfg: Arc<Config>,
    pub context_limit: u64,
    pub handoff_threshold: f64,
    pub max_iterations: u32,
    /// Digests a real authorized read produced. Empty means every artifact check stays unverified.
    pub digests: BTreeMap<String, String>,
}

fn cancelled(run: &mut PersistentRun) {
    run.status = RunStatus::Cancelled;
    run.stop_reason = "cancelled".into();
    run.hold.clear();
}

fn read_run(
    conn: &rusqlite::Connection,
    id: &str,
) -> anyhow::Result<Result<PersistentRun, OrganismError>> {
    let mut statement = conn.prepare("SELECT body FROM persistent_runs WHERE id=?")?;
    let mut rows = statement.query([id])?;
    let Some(row) = rows.next()? else {
        return Ok(Err(OrganismError::NotFound));
    };
    let body: String = row.get(0)?;
    Ok(serde_json::from_str(&body).map_err(|error| {
        OrganismError::Invalid(format!("persistent run {id} is damaged: {error}"))
    }))
}

impl Organism {
    pub fn from_app(app: &App) -> Self {
        let cfg = app.cfg();
        let context_limit = if cfg.agent.model_context_limit == 0 {
            cfg.agent.context_tokens as u64
        } else {
            cfg.agent.model_context_limit
        };
        Self {
            store: app.store.clone(),
            memory: app.memory.clone(),
            events: app.events.clone(),
            policy: Arc::clone(&app.policy),
            workspace: app.workspace.clone(),
            cfg: Arc::clone(&cfg),
            context_limit,
            handoff_threshold: cfg.agent.handoff_threshold,
            max_iterations: cfg.agent.organism_max_iterations,
            digests: BTreeMap::new(),
        }
    }

    pub fn session_tainted(&self, session_id: &str) -> bool {
        self.store
            .kv_get(&format!("tainted:{session_id}"))
            .is_some()
    }

    /// A daemon that has just started does not keep an in-process lock. Clear locks left by a
    /// process that died mid-tick. A step left `running` is returned to pending by the next tick,
    /// which does not resume a tool call in the middle.
    pub fn recover(store: &Store) -> anyhow::Result<()> {
        store.with_conn(|conn| {
            conn.execute("UPDATE persistent_runs SET busy=0 WHERE busy=1", [])?;
            Ok(())
        })
    }

    pub fn create(&self, spec: NewRun) -> Result<PersistentRun, OrganismError> {
        let goal = spec.goal.trim();
        if goal.is_empty() {
            return Err(OrganismError::Invalid(
                "a persistent run needs a goal".into(),
            ));
        }
        if !self.handoff_threshold.is_finite()
            || self.handoff_threshold <= 0.0
            || self.handoff_threshold > 1.0
        {
            return Err(OrganismError::Invalid(
                "handoff_threshold must be greater than 0 and at most 1".into(),
            ));
        }
        if self.max_iterations == 0 {
            return Err(OrganismError::Invalid(
                "organism_max_iterations must be at least 1".into(),
            ));
        }
        let session_id = match spec.session_id {
            Some(id) if self.store.session_exists(&id) => id,
            Some(_) => {
                return Err(OrganismError::Invalid(
                    "that conversation does not exist".into(),
                ))
            }
            None => self
                .store
                .create_session(&title_of(goal), "organism")
                .map_err(store_err)?,
        };
        let session_tainted = self.session_tainted(&session_id);
        let tainted = spec.tainted || session_tainted;
        let mut taint_sources = spec.taint_sources;
        if tainted && session_tainted && !taint_sources.iter().any(|source| source == "session") {
            taint_sources.push("session".into());
        }
        if tainted {
            self.store
                .kv_set(&format!("tainted:{session_id}"), "1")
                .map_err(store_err)?;
        }
        let mut steps = spec.steps;
        for step in &mut steps {
            if step.max_attempts == 0 {
                step.max_attempts = 1;
            }
            step.status = StepStatus::Pending;
            step.attempts = 0;
        }
        let now = now_ts();
        let run = PersistentRun {
            id: new_id(),
            goal: goal.to_string(),
            acceptance: spec.acceptance,
            status: RunStatus::Active,
            stop_reason: String::new(),
            session_id,
            tainted,
            taint_sources,
            context_limit: self.context_limit,
            estimated_tokens: spec.estimated_tokens,
            tokens_at_handoff: 0,
            handoff_threshold: self.handoff_threshold,
            max_iterations: self.max_iterations,
            iteration: 0,
            steps,
            outputs: json!({}),
            failed_attempts: vec![],
            assumptions: spec.assumptions,
            artifacts: vec![],
            pending_notes: vec![],
            decisions: vec![],
            completed: vec![],
            policy_requests: spec.policy_requests,
            hold: String::new(),
            created_at: now,
            updated_at: now,
        };
        self.insert(&run)?;
        Ok(run)
    }

    pub fn get(&self, id: &str) -> Result<PersistentRun, OrganismError> {
        self.load(id)
    }

    pub fn list(&self) -> Result<Vec<PersistentRun>, OrganismError> {
        self.store
            .with_conn(|conn| {
                let mut statement =
                    conn.prepare("SELECT body FROM persistent_runs ORDER BY updated_at DESC, id")?;
                let rows = statement.query_map([], |row| row.get::<_, String>(0))?;
                rows.map(|body| serde_json::from_str(&body?).context("persistent run"))
                    .collect::<anyhow::Result<_>>()
            })
            .map_err(store_err)
    }

    pub fn pressure(&self, id: &str) -> Result<ContextPressure, OrganismError> {
        let run = self.load(id)?;
        Ok(pressure_of(&run))
    }

    pub fn iterations(&self, id: &str) -> Result<Vec<FeedbackIteration>, OrganismError> {
        self.load(id)?;
        self.store
            .with_conn(|conn| {
                let mut statement = conn.prepare(
                    "SELECT id, run_id, session_id, n, action, observation, verdict, retry_strategy, detail, created_at FROM feedback_iterations WHERE run_id=? ORDER BY n, id",
                )?;
                let rows = statement.query_map([id], |row| {
                    Ok(FeedbackIteration {
                        id: row.get(0)?,
                        run_id: row.get(1)?,
                        session_id: row.get(2)?,
                        n: row.get::<_, i64>(3)? as u32,
                        action: row.get(4)?,
                        observation: row.get(5)?,
                        verdict: row.get(6)?,
                        retry_strategy: row.get(7)?,
                        detail: serde_json::from_str(&row.get::<_, String>(8)?).unwrap_or(Value::Null),
                        created_at: row.get(9)?,
                    })
                })?;
                rows.collect::<Result<Vec<_>, _>>().map_err(anyhow::Error::from)
            })
            .map_err(store_err)
    }

    pub fn handoffs(&self, id: &str) -> Result<Vec<HandoffCapsule>, OrganismError> {
        self.load(id)?;
        self.load_handoffs(id)
    }

    pub fn pause(&self, id: &str) -> Result<PersistentRun, OrganismError> {
        self.set_status(id, RunStatus::Paused, RunStatus::Active, "pause")
    }

    pub fn resume(&self, id: &str) -> Result<PersistentRun, OrganismError> {
        self.set_status(id, RunStatus::Active, RunStatus::Paused, "resume")
    }

    pub fn cancel(&self, id: &str) -> Result<PersistentRun, OrganismError> {
        self.change(id, |mut run| {
            if matches!(run.status, RunStatus::Completed | RunStatus::Cancelled) {
                return Err(OrganismError::Conflict(format!(
                    "a {} run cannot be cancelled",
                    run.status.as_str()
                )));
            }
            cancelled(&mut run);
            Ok(run)
        })
    }

    pub async fn tick(&self, id: &str) -> Result<PersistentRun, OrganismError> {
        if !self.try_lock(id)? {
            return Err(OrganismError::Conflict(
                "not at a tool boundary: a feedback tick is already in progress".into(),
            ));
        }
        let result = feedback::advance(self, id).await;
        let _ = self.unlock(id);
        result
    }

    pub async fn handoff(
        &self,
        id: &str,
        trigger: HandoffTrigger,
    ) -> Result<HandoffCapsule, OrganismError> {
        if !self.try_lock(id)? {
            return Err(OrganismError::Conflict(
                "not at a tool boundary: a feedback tick is already in progress".into(),
            ));
        }
        let result = async {
            let mut run = self.load(id)?;
            if !matches!(run.status, RunStatus::Active | RunStatus::Paused) {
                return Err(OrganismError::Conflict(format!(
                    "a {} run cannot hand off",
                    run.status.as_str()
                )));
            }
            handoff::perform(self, &mut run, &trigger).await
        }
        .await;
        let _ = self.unlock(id);
        result
    }

    pub async fn note_usage(
        &self,
        id: &str,
        estimated_tokens: u64,
    ) -> Result<PersistentRun, OrganismError> {
        if !self.try_lock(id)? {
            return Err(OrganismError::Conflict(
                "not at a tool boundary: a feedback tick is already in progress".into(),
            ));
        }
        let result = async {
            let mut run = self.load(id)?;
            run.estimated_tokens = estimated_tokens;
            self.publish(&run.session_id, &run.id, pressure_event(&run));
            if handoff::due(&run) && run.status.is_runnable() {
                handoff::perform(self, &mut run, &HandoffTrigger::pressure()).await?;
                Ok(run)
            } else {
                self.save(&run)
            }
        }
        .await;
        let _ = self.unlock(id);
        result
    }

    fn set_status(
        &self,
        id: &str,
        next: RunStatus,
        from: RunStatus,
        verb: &str,
    ) -> Result<PersistentRun, OrganismError> {
        self.change(id, |mut run| {
            if run.status != from {
                return Err(OrganismError::Conflict(format!(
                    "cannot {verb} a {} run",
                    run.status.as_str()
                )));
            }
            run.status = next;
            if next == RunStatus::Paused {
                run.stop_reason = "paused".into();
            } else if next == RunStatus::Active {
                run.stop_reason.clear();
            }
            Ok(run)
        })
    }

    fn try_lock(&self, id: &str) -> Result<bool, OrganismError> {
        self.load(id)?;
        let changed = self
            .store
            .with_conn(|conn| {
                Ok(conn.execute(
                    "UPDATE persistent_runs SET busy=1 WHERE id=? AND busy=0",
                    [id],
                )?)
            })
            .map_err(store_err)?;
        Ok(changed == 1)
    }

    fn unlock(&self, id: &str) -> Result<(), OrganismError> {
        self.store
            .with_conn(|conn| {
                Ok(conn.execute("UPDATE persistent_runs SET busy=0 WHERE id=?", [id])?)
            })
            .map_err(store_err)?;
        Ok(())
    }

    fn insert(&self, run: &PersistentRun) -> Result<(), OrganismError> {
        let body = serde_json::to_string(run)
            .map_err(|error| OrganismError::Invalid(error.to_string()))?;
        self.store
            .with_conn(|conn| {
                conn.execute(
                    "INSERT INTO persistent_runs(id, status, session_id, tainted, busy, updated_at, body) VALUES (?,?,?,?,0,?,?)",
                    rusqlite::params![run.id, run.status.as_str(), run.session_id, run.tainted as i64, run.updated_at, body],
                )?;
                Ok(())
            })
            .map_err(store_err)
    }

    /// Keep what a step did, and return the run as it is kept. A step can take minutes: a cancel or a
    /// pause that came in meanwhile stands.
    pub(crate) fn save(&self, run: &PersistentRun) -> Result<PersistentRun, OrganismError> {
        self.change(&run.id, |stored| {
            let mut run = run.clone();
            if stored.status == RunStatus::Cancelled {
                cancelled(&mut run);
            } else if stored.status == RunStatus::Paused && run.status == RunStatus::Active {
                run.status = RunStatus::Paused;
                run.stop_reason = stored.stop_reason;
            }
            Ok(run)
        })
    }

    /// Read a run, change it and write it, with nothing in between.
    fn change(
        &self,
        id: &str,
        how: impl FnOnce(PersistentRun) -> Result<PersistentRun, OrganismError>,
    ) -> Result<PersistentRun, OrganismError> {
        self.store
            .with_conn(|conn| {
                let tx = conn.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
                let stored = match read_run(&tx, id)? {
                    Ok(run) => run,
                    Err(error) => return Ok(Err(error)),
                };
                let mut run = match how(stored) {
                    Ok(run) => run,
                    Err(error) => return Ok(Err(error)),
                };
                run.updated_at = now_ts();
                let body = serde_json::to_string(&run)?;
                tx.execute(
                    "UPDATE persistent_runs SET status=?, session_id=?, tainted=?, updated_at=?, body=? WHERE id=?",
                    rusqlite::params![run.status.as_str(), run.session_id, run.tainted as i64, run.updated_at, body, id],
                )?;
                tx.commit()?;
                Ok(Ok(run))
            })
            .map_err(store_err)?
    }

    fn load(&self, id: &str) -> Result<PersistentRun, OrganismError> {
        self.store
            .with_conn(|conn| read_run(conn, id))
            .map_err(store_err)?
    }

    pub(crate) fn load_handoffs(&self, id: &str) -> Result<Vec<HandoffCapsule>, OrganismError> {
        self.store
            .with_conn(|conn| {
                let mut statement = conn.prepare(
                    "SELECT capsule FROM session_handoffs WHERE run_id=? ORDER BY generation",
                )?;
                let rows = statement.query_map([id], |row| row.get::<_, String>(0))?;
                rows.map(|capsule| serde_json::from_str(&capsule?).context("handoff capsule"))
                    .collect::<anyhow::Result<_>>()
            })
            .map_err(store_err)
    }

    pub(crate) fn handoff_count(&self, id: &str) -> Result<u32, OrganismError> {
        self.store
            .with_conn(|conn| {
                Ok(conn.query_row(
                    "SELECT COALESCE(MAX(generation), 0) FROM session_handoffs WHERE run_id=?",
                    [id],
                    |row| row.get::<_, i64>(0),
                )?)
            })
            .map(|count| count as u32)
            .map_err(store_err)
    }

    pub(crate) fn insert_handoff(&self, capsule: &HandoffCapsule) -> Result<(), OrganismError> {
        let body = serde_json::to_string(capsule)
            .map_err(|error| OrganismError::Invalid(error.to_string()))?;
        let sources = serde_json::to_string(&capsule.taint_sources)
            .map_err(|error| OrganismError::Invalid(error.to_string()))?;
        self.store
            .with_conn(|conn| {
                conn.execute(
                    "INSERT INTO session_handoffs(run_id, from_session_id, to_session_id, generation, reason, capsule, tainted, taint_sources, created_at) VALUES (?,?,?,?,?,?,?,?,?)",
                    rusqlite::params![
                        capsule.run_id,
                        capsule.from_session_id,
                        capsule.to_session_id,
                        capsule.generation,
                        capsule.reason,
                        body,
                        capsule.tainted as i64,
                        sources,
                        now_ts(),
                    ],
                )?;
                Ok(())
            })
            .map_err(store_err)
    }

    pub(crate) fn record_iteration(
        &self,
        iteration: &FeedbackIteration,
    ) -> Result<i64, OrganismError> {
        let detail = serde_json::to_string(&iteration.detail).unwrap_or_else(|_| "{}".into());
        self.store
            .with_conn(|conn| {
                conn.execute(
                    "INSERT INTO feedback_iterations(run_id, session_id, n, action, observation, verdict, retry_strategy, detail, created_at) VALUES (?,?,?,?,?,?,?,?,?)",
                    rusqlite::params![
                        iteration.run_id,
                        iteration.session_id,
                        iteration.n,
                        iteration.action,
                        iteration.observation,
                        iteration.verdict,
                        iteration.retry_strategy,
                        detail,
                        iteration.created_at,
                    ],
                )?;
                Ok(conn.last_insert_rowid())
            })
            .map_err(store_err)
    }

    pub(crate) fn publish(&self, session_id: &str, run_id: &str, event: Value) {
        self.events.publish(session_id, run_id, event);
    }
}

pub(crate) fn pressure_of(run: &PersistentRun) -> ContextPressure {
    ContextPressure {
        run_id: run.id.clone(),
        session_id: run.session_id.clone(),
        estimated_tokens: run.estimated_tokens,
        context_limit: run.context_limit,
        utilization: utilization(run.estimated_tokens, run.context_limit),
        threshold: run.handoff_threshold,
        handoff_due: handoff::due(run),
    }
}

pub(crate) fn pressure_event(run: &PersistentRun) -> Value {
    let pressure = pressure_of(run);
    json!({
        "type": EVENT_PRESSURE,
        "utilization": pressure.utilization,
        "threshold": pressure.threshold,
        "estimated_tokens": pressure.estimated_tokens,
        "context_limit": pressure.context_limit,
        "handoff_due": pressure.handoff_due,
    })
}

fn new_id() -> String {
    uuid::Uuid::new_v4().simple().to_string()[..12].to_string()
}

fn title_of(goal: &str) -> String {
    let mut title: String = goal.chars().take(80).collect();
    if goal.chars().count() > 80 {
        title.push('…');
    }
    title
}

#[cfg(test)]
mod tests;

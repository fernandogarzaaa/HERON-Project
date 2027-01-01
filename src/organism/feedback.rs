//! Default verify-feedback loop: Act → Observe → Verify → Record → Adapt.
//!
//! Verification goes through [`crate::intelligence::verification`], so a step that says it succeeded
//! does not satisfy a different predicate, an owner confirmation, or a file hash the loop cannot
//! read. A plan cannot approve itself. Desktop-only high-risk tools need a real approval row, and
//! a Deny is final.

use super::{
    pressure_event, ArtifactRef, CompletedStep, FailedAttempt, FeedbackIteration, HandoffTrigger,
    Organism, OrganismError, PersistentRun, RunStatus, StepStatus,
};
use crate::intelligence::verification::{verify, ArtifactVerifier};
use crate::intelligence::{Check, CheckOutcome, CheckResult, Criterion};
use crate::permissions::{stricter, Call, Effect, Verdict};
use crate::tools::ToolCtx;
use crate::util::now_ts;
use anyhow::Context;
use serde_json::{json, Value};
use std::collections::BTreeMap;
use std::sync::atomic::AtomicBool;
use std::sync::Arc;

const DESKTOP_HIGH_RISK: &[&str] = &[
    "computer_act",
    "computer_open_app",
    "computer_stop",
    "computer_start",
];

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FeedbackVerdict {
    Success,
    Partial,
    Error,
}

impl FeedbackVerdict {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Success => "success",
            Self::Partial => "partial",
            Self::Error => "error",
        }
    }
}

pub struct ProposedAction<'a> {
    pub tool: &'a str,
    pub summary: &'a str,
    pub effect_name: &'a str,
}

pub struct ActionGate<'a> {
    pub policy: &'a crate::permissions::Policy,
    pub store: &'a crate::store::Store,
    pub ctx: &'a ToolCtx,
    pub session_id: &'a str,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum GateDecision {
    Execute,
    Blocked { reason: String },
}

pub fn known_effect(name: &str) -> bool {
    matches!(
        name,
        "local_read"
            | "safe"
            | "local_state_write"
            | "state"
            | "workspace_write"
            | "write"
            | "sensitive_read"
            | "sensitive"
            | "sensitive_write"
            | "process_exec"
            | "exec"
            | "network_read"
            | "network"
            | "network_egress"
            | "egress"
            | "external_write"
            | "external"
            | "privileged"
            | "outside_read"
            | "outside"
            | "refused"
            | "forbidden"
    )
}

pub fn parse_effect(name: &str) -> Effect {
    match name {
        "local_read" | "safe" => Effect::LocalRead,
        "local_state_write" | "state" => Effect::LocalStateWrite,
        "workspace_write" | "write" => Effect::WorkspaceWrite,
        "sensitive_read" | "sensitive" => Effect::SensitiveRead,
        "sensitive_write" => Effect::SensitiveWrite,
        "process_exec" | "exec" => Effect::ProcessExec,
        "network_read" | "network" => Effect::NetworkRead,
        "network_egress" | "egress" => Effect::NetworkEgress,
        "external_write" | "external" => Effect::ExternalWrite,
        "privileged" => Effect::Privileged,
        "outside_read" | "outside" => Effect::OutsideRead,
        "refused" => Effect::Refused,
        "forbidden" => Effect::Forbidden,
        _ => Effect::Privileged,
    }
}

pub fn is_desktop_high_risk(tool: &str) -> bool {
    DESKTOP_HIGH_RISK.contains(&tool)
}

/// The effect the policy sees. A desktop tool that claims to be a plain read is still privileged.
pub fn effective_effect(tool: &str, claimed: Effect) -> Effect {
    if is_desktop_high_risk(tool) {
        stricter(Effect::Privileged, claimed)
    } else {
        claimed
    }
}

/// Whether the owner approved this very action: the same tool with the same summary. A yes to one
/// step says nothing about another step that uses the same tool.
pub fn owner_has_approved(store: &crate::store::Store, session_id: &str, tool: &str, summary: &str) -> bool {
    let ids: Vec<i64> = store
        .with_conn(|conn| {
            let mut st = conn.prepare("SELECT id FROM approvals WHERE session_id=?1 AND tool=?2 AND status='approved'")?;
            let ids = st.query_map(rusqlite::params![session_id, tool], |row| row.get(0))?.collect::<rusqlite::Result<_>>()?;
            Ok(ids)
        })
        .unwrap_or_default();
    ids.into_iter().filter_map(|id| store.get_approval(id)).any(|approval| approval.summary == summary)
}

/// Act is allowed only when the live policy allows it, or the owner has a real approval for an Ask.
/// A Deny is never overridden. Desktop-only high-risk tools need that approval even when the mode
/// would otherwise allow them. The plan's own claims are not an approval.
pub fn decide_action(gate: &ActionGate<'_>, action: &ProposedAction<'_>) -> GateDecision {
    let claimed = parse_effect(action.effect_name);
    let effect = effective_effect(action.tool, claimed);
    let approved = owner_has_approved(gate.store, gate.session_id, action.tool, action.summary);
    if is_desktop_high_risk(action.tool) && !approved {
        return GateDecision::Blocked {
            reason: "desktop-only high-risk effects need the owner's approval".into(),
        };
    }
    if !known_effect(action.effect_name) && !approved {
        return GateDecision::Blocked {
            reason: "an unclassified effect needs the owner's approval".into(),
        };
    }
    let call = Call {
        tool: action.tool,
        summary: action.summary,
        effect,
        read_target: None,
    };
    match gate.policy.decide(&call, gate.ctx) {
        Verdict::Allow => GateDecision::Execute,
        Verdict::Ask if approved => GateDecision::Execute,
        Verdict::Ask => GateDecision::Blocked {
            reason: "waiting for the owner's approval".into(),
        },
        Verdict::Deny(reason) => GateDecision::Blocked { reason },
    }
}

struct Digests<'a> {
    digests: &'a BTreeMap<String, String>,
}

#[async_trait::async_trait]
impl ArtifactVerifier for Digests<'_> {
    async fn authorized_digest(&self, path: &str) -> anyhow::Result<String> {
        self.digests
            .get(path)
            .cloned()
            .context("artifact is not an authorized readable file")
    }
}

pub async fn advance(org: &Organism, id: &str) -> Result<PersistentRun, OrganismError> {
    let mut run = org.load(id)?;
    if !run.status.is_runnable() {
        return Ok(run);
    }
    absorb_session_taint(org, &mut run);
    recover_interrupted(&mut run);
    super::handoff::ensure_injected(org, &run)?;
    if approval_still_blocked(org, &mut run) {
        return Ok(run);
    }
    if run.hold == "owner_confirmation" && still_needs_owner(org, &run).await {
        return Ok(run);
    }
    run.hold.clear();
    if run.iteration >= run.max_iterations {
        run.status = RunStatus::BudgetExhausted;
        run.stop_reason = "iteration budget exhausted".into();
        return org.save(&run);
    }
    if super::handoff::due(&run) {
        super::handoff::perform(org, &mut run, &HandoffTrigger::pressure()).await?;
    }
    let Some(index) = run
        .steps
        .iter()
        .position(|step| step.status == StepStatus::Pending)
    else {
        settle(org, &mut run).await;
        run = org.save(&run)?;
        org.publish(&run.session_id, &run.id, pressure_event(&run));
        return Ok(run);
    };

    run.iteration += 1;
    run.steps[index].status = StepStatus::Running;
    let tool = run.steps[index].tool.clone();
    let summary = run.steps[index].summary.clone();
    let effect_name = run.steps[index].effect.clone();
    let proposed = ProposedAction {
        tool: &tool,
        summary: &summary,
        effect_name: &effect_name,
    };
    let ctx = tool_ctx(org, &run);
    let decision = decide_action(
        &ActionGate {
            policy: &org.policy,
            store: &org.store,
            ctx: &ctx,
            session_id: &run.session_id,
        },
        &proposed,
    );
    let (executed, observation, reason) = match &decision {
        GateDecision::Execute => (true, run.steps[index].output.clone(), String::new()),
        GateDecision::Blocked { reason } => (false, format!("blocked: {reason}"), reason.clone()),
    };
    if executed {
        record_output(&mut run.outputs, &run.steps[index].id, &observation);
        run.steps[index].attempts += 1;
    }
    let results = verify(
        &run.acceptance,
        &run.outputs,
        &Digests {
            digests: &org.digests,
        },
    )
    .await;
    let step_id = run.steps[index].id.clone();
    let step_path = run.steps[index].path.clone();
    let verdict = if executed {
        classify_step(&run.acceptance, &step_id, step_path.as_deref(), &results)
    } else {
        FeedbackVerdict::Error
    };
    let retry_strategy = adapt(&mut run, index, executed, verdict, &reason);
    if executed && verdict == FeedbackVerdict::Success {
        apply_verified_digest(&mut run, index, &results);
    }
    let detail = json!({
        "act": {"tool": tool, "effect": effect_name, "decision": if executed { "execute" } else { "blocked" }, "reason": reason},
        "observe": observation,
        "verify": results,
        "record": {"verdict": verdict.as_str()},
        "adapt": {"retry_strategy": retry_strategy},
    });
    org.record_iteration(&FeedbackIteration {
        id: 0,
        run_id: run.id.clone(),
        session_id: run.session_id.clone(),
        n: run.iteration,
        action: format!("{tool}: {summary}"),
        observation: observation.clone(),
        verdict: verdict.as_str().into(),
        retry_strategy: retry_strategy.clone(),
        detail,
        created_at: now_ts(),
    })?;
    // Caller-supplied step output is not a tool result. It must not become a verified memory.
    if executed {
        if let Some(step) = run.steps.get(index) {
            if step.status == StepStatus::Done {
                remember_unexecuted(org, &run, &observation).await?;
            }
        }
    } else if verdict == FeedbackVerdict::Error {
        remember_limitation(org, &run, &tool, &reason).await?;
    }
    settle(org, &mut run).await;
    if run.status == RunStatus::Active && run.hold.is_empty() && run.iteration >= run.max_iterations
    {
        run.status = RunStatus::BudgetExhausted;
        if run.stop_reason.is_empty() {
            run.stop_reason = "iteration budget exhausted".into();
        }
    }
    let run = org.save(&run)?;
    org.publish(
        &run.session_id,
        &run.id,
        json!({"type": super::EVENT_FEEDBACK, "iteration": run.iteration, "verdict": verdict.as_str(), "status": run.status.as_str()}),
    );
    org.publish(&run.session_id, &run.id, pressure_event(&run));
    Ok(run)
}

fn absorb_session_taint(org: &Organism, run: &mut PersistentRun) {
    if org.session_tainted(&run.session_id) && !run.tainted {
        run.tainted = true;
        if !run.taint_sources.iter().any(|source| source == "session") {
            run.taint_sources.push("session".into());
        }
    }
    if run.tainted {
        let _ = org
            .store
            .kv_set(&format!("tainted:{}", run.session_id), "1");
    }
}

fn recover_interrupted(run: &mut PersistentRun) {
    for step in &mut run.steps {
        if step.status != StepStatus::Running {
            continue;
        }
        step.attempts = step.attempts.saturating_add(1);
        let reason =
            "interrupted before the tool finished; it was not resumed mid-call".to_string();
        run.failed_attempts.push(FailedAttempt {
            step_id: step.id.clone(),
            tool: step.tool.clone(),
            reason,
        });
        step.status = if step.attempts >= step.max_attempts.max(1) {
            StepStatus::Failed
        } else {
            StepStatus::Pending
        };
    }
}

fn approval_still_blocked(org: &Organism, run: &mut PersistentRun) -> bool {
    let Some(step_id) = run.hold.strip_prefix("approval:").map(str::to_string) else {
        return false;
    };
    let Some(step) = run.steps.iter().find(|step| step.id == step_id) else {
        return false;
    };
    let tool = step.tool.clone();
    let summary = step.summary.clone();
    let effect_name = step.effect.clone();
    let proposed = ProposedAction {
        tool: &tool,
        summary: &summary,
        effect_name: &effect_name,
    };
    let session_id = run.session_id.clone();
    let decision = {
        let ctx = tool_ctx(org, run);
        decide_action(
            &ActionGate {
                policy: &org.policy,
                store: &org.store,
                ctx: &ctx,
                session_id: &session_id,
            },
            &proposed,
        )
    };
    if matches!(decision, GateDecision::Blocked { .. }) {
        return true;
    }
    if let Some(step) = run.steps.iter_mut().find(|step| step.id == step_id) {
        if step.status == StepStatus::Blocked {
            step.status = StepStatus::Pending;
        }
    }
    run.hold.clear();
    false
}

async fn still_needs_owner(org: &Organism, run: &PersistentRun) -> bool {
    let results = verify(
        &run.acceptance,
        &run.outputs,
        &Digests {
            digests: &org.digests,
        },
    )
    .await;
    classify(&run.acceptance, &results) == FeedbackVerdict::Partial
        && results.iter().any(|result| {
            is_owner(&run.acceptance, &result.criterion_id)
                && result.outcome == CheckOutcome::Unverified
        })
}

fn tool_ctx(org: &Organism, run: &PersistentRun) -> ToolCtx {
    ToolCtx {
        workspace: org.workspace.clone(),
        store: org.store.clone(),
        memory: org.memory.clone(),
        session_id: run.session_id.clone(),
        cfg: Arc::clone(&org.cfg),
        tainted: Arc::new(AtomicBool::new(run.tainted)),
        seen_urls: crate::tools::SeenUrls::default(),
        from_phone: false,
        own_grants: None,
    }
}

fn record_output(outputs: &mut Value, step_id: &str, observation: &str) {
    if !outputs.is_object() {
        *outputs = json!({});
    }
    if let Some(object) = outputs.as_object_mut() {
        object.insert(step_id.to_string(), Value::String(observation.to_string()));
    }
}

fn targets_step(criterion: &Criterion, step_id: &str, path: Option<&str>) -> bool {
    match &criterion.check {
        Check::OutputContains { step, .. } | Check::OutputEquals { step, .. } => step == step_id,
        Check::ArtifactDigest { path: wanted, .. } => path == Some(wanted.as_str()),
        Check::OwnerConfirmation => false,
    }
}

fn classify_step(
    criteria: &[Criterion],
    step_id: &str,
    path: Option<&str>,
    results: &[CheckResult],
) -> FeedbackVerdict {
    let relevant: Vec<CheckResult> = results
        .iter()
        .filter(|result| {
            criteria.iter().any(|criterion| {
                criterion.id == result.criterion_id && targets_step(criterion, step_id, path)
            })
        })
        .cloned()
        .collect();
    if relevant.is_empty() {
        FeedbackVerdict::Success
    } else {
        classify(criteria, &relevant)
    }
}

fn classify(criteria: &[Criterion], results: &[CheckResult]) -> FeedbackVerdict {
    if results.is_empty() {
        return FeedbackVerdict::Success;
    }
    let failed = results
        .iter()
        .any(|result| result.outcome == CheckOutcome::Failed);
    let unverified_owner = results.iter().any(|result| {
        is_owner(criteria, &result.criterion_id)
            && result.outcome != CheckOutcome::OwnerConfirmed
            && result.outcome != CheckOutcome::Passed
    });
    let pending = results
        .iter()
        .any(|result| result.outcome == CheckOutcome::Unverified);
    if failed {
        return if results
            .iter()
            .any(|result| result.outcome == CheckOutcome::Passed)
        {
            FeedbackVerdict::Partial
        } else {
            FeedbackVerdict::Error
        };
    }
    if unverified_owner || pending {
        FeedbackVerdict::Partial
    } else {
        FeedbackVerdict::Success
    }
}

fn is_owner(criteria: &[Criterion], id: &str) -> bool {
    criteria
        .iter()
        .any(|criterion| criterion.id == id && matches!(criterion.check, Check::OwnerConfirmation))
}

fn adapt(
    run: &mut PersistentRun,
    index: usize,
    executed: bool,
    verdict: FeedbackVerdict,
    reason: &str,
) -> String {
    let step_id = run.steps[index].id.clone();
    let tool = run.steps[index].tool.clone();
    if !executed {
        run.steps[index].status = StepStatus::Blocked;
        run.hold = format!("approval:{step_id}");
        push_failure(run, &step_id, &tool, reason);
        return "wait for the owner's approval; do not retry a blocked effect".into();
    }
    if verdict == FeedbackVerdict::Success {
        let observation = run.steps[index].output.clone();
        let path = run.steps[index].path.clone();
        run.steps[index].status = StepStatus::Done;
        // The sha stays empty until `apply_verified_digest` sees a check that actually passed.
        run.completed.push(CompletedStep {
            id: step_id,
            tool,
            path: path.clone(),
            sha256: None,
            test_result: Some(observation.clone()),
            observation,
        });
        if let Some(path) = path {
            run.artifacts.push(ArtifactRef {
                path,
                sha256: None,
                label: "checked step".into(),
            });
        }
        String::new()
    } else if run.steps[index].attempts >= run.steps[index].max_attempts.max(1) {
        run.steps[index].status = StepStatus::Failed;
        let limitation = format!(
            "verification returned {} and the step used its retries",
            verdict.as_str()
        );
        push_failure(run, &step_id, &tool, &limitation);
        "stop retrying this step; it did not meet the criterion".into()
    } else {
        run.steps[index].status = StepStatus::Pending;
        "retry the step against the failed criterion; do not repeat a blocked effect".into()
    }
}

fn push_failure(run: &mut PersistentRun, step_id: &str, tool: &str, reason: &str) {
    if run
        .failed_attempts
        .iter()
        .any(|attempt| attempt.step_id == step_id && attempt.reason == reason)
    {
        return;
    }
    run.failed_attempts.push(FailedAttempt {
        step_id: step_id.into(),
        tool: tool.into(),
        reason: reason.into(),
    });
}

async fn settle(org: &Organism, run: &mut PersistentRun) {
    if run.hold.starts_with("approval:") {
        return;
    }
    let results = verify(
        &run.acceptance,
        &run.outputs,
        &Digests {
            digests: &org.digests,
        },
    )
    .await;
    let verdict = classify(&run.acceptance, &results);
    let pending = run.steps.iter().any(|step| {
        matches!(
            step.status,
            StepStatus::Pending | StepStatus::Running | StepStatus::Blocked
        )
    });
    if verdict == FeedbackVerdict::Success && !pending {
        run.status = RunStatus::Completed;
        run.stop_reason.clear();
        run.hold.clear();
        return;
    }
    if verdict == FeedbackVerdict::Partial
        && !pending
        && results
            .iter()
            .any(|result| is_owner(&run.acceptance, &result.criterion_id))
    {
        run.hold = "owner_confirmation".into();
        run.status = RunStatus::Active;
        return;
    }
    if !pending && verdict != FeedbackVerdict::Success {
        run.status = RunStatus::BudgetExhausted;
        run.stop_reason = "stopped: verification did not pass within the retry budget".into();
    }
}

async fn remember_unexecuted(
    org: &Organism,
    run: &PersistentRun,
    observation: &str,
) -> Result<(), OrganismError> {
    let text = format!(
        "Unverified step output for {}: {observation}",
        run.goal
    );
    super::memory_sync::record_learning(org, true, &text, true).await
}

async fn remember_limitation(
    org: &Organism,
    run: &PersistentRun,
    tool: &str,
    reason: &str,
) -> Result<(), OrganismError> {
    let text = format!("Limitation on {}: {tool} was not run ({reason})", run.goal);
    super::memory_sync::record_learning(org, run.tainted, &text, run.tainted).await
}

pub(crate) fn verified_digest_for(
    criteria: &[Criterion],
    results: &[CheckResult],
) -> Option<(String, String)> {
    for result in results {
        if result.outcome != CheckOutcome::Passed {
            continue;
        }
        if let Some(Check::ArtifactDigest { path, sha256 }) = criteria
            .iter()
            .find(|criterion| criterion.id == result.criterion_id)
            .map(|criterion| &criterion.check)
        {
            if result.observed == *sha256 {
                return Some((path.clone(), sha256.clone()));
            }
        }
    }
    None
}

/// Replace the sha recorded at adapt time with one verification actually passed, if it did.
pub(crate) fn apply_verified_digest(
    run: &mut PersistentRun,
    step_index: usize,
    results: &[CheckResult],
) {
    let Some((path, sha)) = verified_digest_for(&run.acceptance, results) else {
        if let Some(completed) = run
            .completed
            .iter_mut()
            .rev()
            .find(|step| step.id == run.steps[step_index].id)
        {
            completed.sha256 = None;
        }
        return;
    };
    if let Some(completed) = run
        .completed
        .iter_mut()
        .rev()
        .find(|step| step.id == run.steps[step_index].id)
    {
        completed.path = Some(path.clone());
        completed.sha256 = Some(sha.clone());
    }
    if let Some(artifact) = run
        .artifacts
        .iter_mut()
        .find(|artifact| artifact.path == path)
    {
        artifact.sha256 = Some(sha);
    }
}

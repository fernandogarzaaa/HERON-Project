pub mod runner;
pub mod verification;

use serde::{Deserialize, Serialize};
use serde_json::Value;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Project {
    pub id: i64,
    pub name: String,
    pub summary: String,
    pub archived: bool,
    pub revision: i64,
    pub created_at: i64,
    pub updated_at: i64,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum ContextKind { Decision, Constraint, Reference, OpenQuestion }

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum Provenance { Owner, External, Inference }

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct ContextEntry {
    pub id: i64,
    pub project_id: i64,
    pub kind: ContextKind,
    pub content: String,
    pub source_ref: Option<String>,
    pub provenance: Provenance,
    pub created_at: i64,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum ExecutionPhase {
    Draft, Ready, Running, WaitingApproval, Interrupted, Verifying, Verified,
    Completed, NeedsAttention, Failed, Cancelled,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum Check {
    OutputContains { step: String, text: String },
    OutputEquals { step: String, value: Value },
    ArtifactDigest { path: String, sha256: String },
    OwnerConfirmation,
}

impl Check {
    /// It names nothing to look for, so whatever the step wrote would pass it.
    pub fn is_blank(&self) -> bool {
        match self {
            Check::OutputContains { text, .. } => text.trim().is_empty(),
            Check::OutputEquals { value, .. } => value.is_null() || value.as_str().is_some_and(|text| text.trim().is_empty()),
            Check::ArtifactDigest { path, sha256 } => path.trim().is_empty() || sha256.trim().is_empty(),
            Check::OwnerConfirmation => false,
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Criterion { pub id: String, pub description: String, pub check: Check }

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Execution {
    pub id: String,
    pub task_id: i64,
    pub project_id: Option<i64>,
    pub schedule_id: Option<i64>,
    pub session_id: String,
    pub phase: ExecutionPhase,
    pub workflow: crate::workflow::Workflow,
    pub inputs: Value,
    pub criteria: Vec<Criterion>,
    pub definition_hash: String,
    pub created_at: i64,
    pub updated_at: i64,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum StepPhase { Prepared, Running, Succeeded, Failed, Uncertain, Waiting }

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Checkpoint {
    pub address: String,
    pub step_id: String,
    pub phase: StepPhase,
    pub output: String,
    pub evidence_ref: Option<String>,
    pub updated_at: i64,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum CheckOutcome { Passed, Failed, Unverified, OwnerConfirmed }

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct CheckResult {
    pub criterion_id: String,
    pub outcome: CheckOutcome,
    pub observed: String,
    pub evidence_ref: Option<String>,
    pub checked_at: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct ExecutionDetail {
    pub execution: Execution,
    pub steps: Vec<Checkpoint>,
    pub checks: Vec<CheckResult>,
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn desktop_fixtures_decode_without_losing_fields() {
        let raw = include_str!("../tests/fixtures/api/intelligence/execution-detail.json");
        let detail: ExecutionDetail = serde_json::from_str(raw).unwrap();
        assert_eq!(detail.execution.phase, ExecutionPhase::Verified);
        assert_eq!(detail.checks[0].outcome, CheckOutcome::Passed);
        assert_eq!(serde_json::to_value(detail).unwrap(), serde_json::from_str::<Value>(raw).unwrap());
    }
}

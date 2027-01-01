use super::{Check, CheckOutcome, CheckResult, Criterion};
use serde_json::Value;

#[async_trait::async_trait]
pub trait ArtifactVerifier: Send + Sync {
    /// Implementations must enforce current read permissions and workspace confinement.
    async fn authorized_digest(&self, path: &str) -> anyhow::Result<String>;
}

pub async fn verify(criteria: &[Criterion], outputs: &Value, artifacts: &dyn ArtifactVerifier) -> Vec<CheckResult> {
    let mut results = Vec::with_capacity(criteria.len());
    for criterion in criteria {
        let (outcome, observed, evidence_ref) = match &criterion.check {
            check if check.is_blank() => (CheckOutcome::Unverified, "This check has nothing to look for".into(), None),
            Check::OwnerConfirmation => (CheckOutcome::Unverified, "Waiting for owner confirmation".into(), None),
            Check::OutputContains { step, text } => {
                match outputs.get(step) {
                    Some(value) => {
                        let observed = value.as_str().map(str::to_owned).unwrap_or_else(|| value.to_string());
                        let passed = observed.contains(text);
                        (if passed { CheckOutcome::Passed } else { CheckOutcome::Failed }, observed, Some(format!("step:{step}")))
                    }
                    None => (CheckOutcome::Unverified, "Step output is unavailable".into(), None),
                }
            }
            Check::OutputEquals { step, value } => match outputs.get(step) {
                Some(observed) => (if observed == value { CheckOutcome::Passed } else { CheckOutcome::Failed }, observed.to_string(), Some(format!("step:{step}"))),
                None => (CheckOutcome::Unverified, "Step output is unavailable".into(), None),
            },
            Check::ArtifactDigest { path, sha256 } => match artifacts.authorized_digest(path).await {
                Ok(digest) => (if &digest == sha256 { CheckOutcome::Passed } else { CheckOutcome::Failed }, digest.clone(), Some(format!("sha256:{digest}"))),
                Err(_) => (CheckOutcome::Unverified, "Artifact is unavailable or read permission was denied".into(), None),
            },
        };
        results.push(CheckResult { criterion_id: criterion.id.clone(), outcome, observed: crate::util::preview(&observed,400), evidence_ref, checked_at: crate::util::now_ts() });
    }
    results
}

#[cfg(test)]
mod tests {
    use super::*;
    struct Denied;
    #[async_trait::async_trait]
    impl ArtifactVerifier for Denied { async fn authorized_digest(&self,_: &str) -> anyhow::Result<String> { anyhow::bail!("denied") } }
    #[tokio::test]
    async fn successful_output_is_not_proof_of_a_different_predicate_or_owner_confirmation() {
        let checks = vec![
            Criterion {id:"wrong".into(),description:"".into(),check:Check::OutputEquals {step:"tool".into(),value:serde_json::json!("artifact exists")}},
            Criterion {id:"owner".into(),description:"".into(),check:Check::OwnerConfirmation},
            Criterion {id:"file".into(),description:"".into(),check:Check::ArtifactDigest {path:"secret".into(),sha256:"abc".into()}},
        ];
        let results = verify(&checks,&serde_json::json!({"tool":"success"}),&Denied).await;
        assert_eq!(results.iter().map(|r|r.outcome).collect::<Vec<_>>(),vec![CheckOutcome::Failed,CheckOutcome::Unverified,CheckOutcome::Unverified]);
        assert!(results[2].evidence_ref.is_none());
    }
}

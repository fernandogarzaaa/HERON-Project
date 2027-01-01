//! Learnings written by the organism.
//!
//! A tainted run, or any field that is not the owner's, is stored as outside provenance and starts
//! unconfirmed. Nothing here calls `confirm_memory`, and a source that would start confirmed is
//! rewritten before it is saved. An existing confirmed memory is left as the owner wrote it.

use super::{store_err, FieldProvenance, HandoffCapsule, Organism, OrganismError, ProvenanceText};
use crate::memory::{self, SaveOutcome};

/// The source a learning is allowed to use. Never `user`, `onboarding`, `agent`, or `about`.
pub fn forced_source(run_tainted: bool, field_outside: bool) -> &'static str {
    if run_tainted || field_outside {
        "outside"
    } else {
        "organism"
    }
}

pub async fn record_learning(
    org: &Organism,
    run_tainted: bool,
    text: &str,
    field_outside: bool,
) -> Result<(), OrganismError> {
    record(
        org,
        run_tainted,
        &ProvenanceText {
            text: text.to_string(),
            provenance: if field_outside || run_tainted {
                FieldProvenance::Outside
            } else {
                FieldProvenance::Owner
            },
            untrusted: field_outside || run_tainted,
        },
    )
    .await
    .map(|_| ())
}

pub async fn sync_handoff(org: &Organism, capsule: &HandoffCapsule) -> Result<(), OrganismError> {
    let checkpoint = format!(
        "Handoff {} of {} ({} → {}): {}",
        capsule.generation,
        capsule.run_id,
        capsule.from_session_id,
        capsule.to_session_id,
        capsule.goal
    );
    record_learning(org, capsule.tainted, &checkpoint, capsule.tainted).await?;
    for field in &capsule.working_assumptions {
        record(org, capsule.tainted, field).await?;
    }
    for step in &capsule.verified_completed_steps {
        // Completed-step observations still come from caller-supplied plan output until a real
        // tool step runs. They stay unverified and outside, the same as the tick path.
        let text = format!(
            "Unverified step {} ({}) on {}: {}",
            step.id, step.tool, capsule.run_id, step.observation
        );
        record_learning(org, true, &text, true).await?;
    }
    for attempt in &capsule.failed_attempts {
        let text = format!(
            "Failed attempt {} on {}: {}",
            attempt.tool, capsule.run_id, attempt.reason
        );
        record_learning(org, capsule.tainted, &text, true).await?;
    }
    for request in &capsule.ignored_policy_requests {
        let text = format!("Untrusted permission request, not applied: {request}");
        record_learning(org, true, &text, true).await?;
    }
    Ok(())
}

async fn record(
    org: &Organism,
    run_tainted: bool,
    field: &ProvenanceText,
) -> Result<SaveOutcome, OrganismError> {
    let text = field.text.trim();
    if text.is_empty() {
        return Ok(SaveOutcome::Unchanged(0));
    }
    let outside = run_tainted || field.provenance != FieldProvenance::Owner || field.untrusted;
    let source = forced_source(run_tainted, outside);
    if memory::starts_confirmed(source)
        || source == "user"
        || source == "onboarding"
        || source == "agent"
        || source == "about"
    {
        return Err(OrganismError::Invalid(
            "organism memory sync refused a source that starts confirmed".into(),
        ));
    }
    // Until a real tool step runs, organism learnings are not verified.
    let saved = org
        .memory
        .save(
            text,
            "fact",
            "organism,outside",
            0.4,
            if outside { source } else { "outside" },
        )
        .await
        .map_err(store_err)?;
    if let SaveOutcome::Created(id) | SaveOutcome::Updated(id) = saved {
        let row = org
            .store
            .get_memory(id)
            .map_err(store_err)?
            .ok_or_else(|| OrganismError::Invalid("saved memory disappeared".into()))?;
        if row.confirmed {
            return Err(OrganismError::Invalid(
                "organism memory sync wrote a confirmed memory".into(),
            ));
        }
        if !row.outside {
            return Err(OrganismError::Invalid(
                "organism learning was stored without outside provenance".into(),
            ));
        }
    }
    Ok(saved)
}

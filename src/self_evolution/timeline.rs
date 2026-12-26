//! Combined Evolution and Memory timeline for the Mac and iPhone.

use super::persist;
use crate::evolution;
use crate::store::Store;
use anyhow::Result;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct TimelineItem {
    pub id: String,
    pub kind: String,
    pub at: i64,
    pub title: String,
    pub status: String,
    pub tainted: bool,
    pub detail: Value,
}

pub fn list(store: &Store) -> Result<Vec<TimelineItem>> {
    let mut items = Vec::new();
    for signal in evolution::signals::list(store)? {
        items.push(TimelineItem {
            id: format!("signal:{}", signal.id),
            kind: "evolution_signal".into(),
            at: signal.last_seen,
            title: signal.summary.clone(),
            status: signal.kind.as_str().into(),
            tainted: signal.origin_tainted,
            detail: json!({ "signal": signal }),
        });
    }
    for candidate in evolution::engine::list(store)? {
        items.push(TimelineItem {
            id: format!("candidate:{}", candidate.id),
            kind: "evolution_candidate".into(),
            at: candidate.created_at,
            title: candidate.title.clone(),
            status: candidate.status.as_str().into(),
            tainted: candidate.origin_tainted || candidate.research_tainted,
            detail: json!({ "candidate_id": candidate.id, "files_touched": candidate.files_touched }),
        });
    }
    for proposal in persist::list_memory_proposals(store)? {
        items.push(TimelineItem {
            id: format!("memory_proposal:{}", proposal.id),
            kind: "memory_proposal".into(),
            at: proposal.created_at,
            title: proposal.summary.clone(),
            status: proposal.status.as_str().into(),
            tainted: proposal.origin_tainted || proposal.outside,
            detail: json!({ "proposal": proposal }),
        });
    }
    for proposal in persist::list_skill_proposals(store)? {
        items.push(TimelineItem {
            id: format!("skill_proposal:{}", proposal.id),
            kind: "skill_proposal".into(),
            at: proposal.created_at,
            title: proposal.title.clone(),
            status: proposal.status.as_str().into(),
            tainted: proposal.origin_tainted,
            detail: json!({ "proposal_id": proposal.id, "name": proposal.name, "diff": proposal.diff }),
        });
    }
    for memory in store.list_memories(None, 200)? {
        items.push(TimelineItem {
            id: format!("memory:{}", memory.id),
            kind: "memory".into(),
            at: memory.updated_at,
            title: memory.content.clone(),
            status: if memory.confirmed { "confirmed".into() } else { "waiting".into() },
            tainted: memory.outside,
            detail: json!({ "memory": memory }),
        });
    }
    items.sort_by(|a, b| b.at.cmp(&a.at).then(a.id.cmp(&b.id)));
    Ok(items)
}

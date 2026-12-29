//! Combined Evolution and Memory timeline for the Mac and iPhone.

use super::{persist, ProposalStatus};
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
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub valid_until: Option<i64>,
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
            valid_until: None,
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
            valid_until: None,
            detail: json!({ "candidate_id": candidate.id, "files_touched": candidate.files_touched }),
        });
    }
    for mut proposal in persist::list_memory_proposals(store)? {
        let snapshot = proposal.detail.take();
        let mut detail = json!({ "proposal": proposal });
        detail["proposal"]["detail"] = snapshot;
        items.push(TimelineItem {
            id: format!("memory_proposal:{}", proposal.id),
            kind: "memory_proposal".into(),
            at: proposal.created_at,
            title: proposal.summary,
            status: proposal.status.as_str().into(),
            tainted: proposal.origin_tainted || proposal.outside,
            valid_until: proposal.valid_until,
            detail,
        });
    }
    store.with_conn(|db| {
        let mut st = db.prepare("SELECT id, name, status, title, diff, origin_tainted, created_at FROM skill_proposals")?;
        let mut rows = st.query([])?;
        while let Some(row) = rows.next()? {
            let id: String = row.get(0)?;
            let name: String = row.get(1)?;
            let status = ProposalStatus::parse(&row.get::<_, String>(2)?).unwrap_or(ProposalStatus::Pending);
            let diff: String = row.get(4)?;
            items.push(TimelineItem {
                id: format!("skill_proposal:{id}"),
                kind: "skill_proposal".into(),
                at: row.get(6)?,
                title: row.get(3)?,
                status: status.as_str().into(),
                tainted: row.get::<_, i64>(5)? != 0,
                valid_until: None,
                detail: json!({ "proposal_id": id, "name": name, "diff": diff }),
            });
        }
        Ok(())
    })?;
    for memory in store.list_memories(None, 200)? {
        items.push(TimelineItem {
            id: format!("memory:{}", memory.id),
            kind: "memory".into(),
            at: memory.updated_at,
            title: memory.content.clone(),
            status: if memory.confirmed { "confirmed".into() } else { "waiting".into() },
            tainted: memory.outside,
            valid_until: memory.valid_until,
            detail: json!({ "memory": memory }),
        });
    }
    items.sort_by(|a, b| b.at.cmp(&a.at).then_with(|| a.id.cmp(&b.id)));
    Ok(items)
}

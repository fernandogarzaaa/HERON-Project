//! Overnight / idle memory consolidation.
//!
//! Unconfirmed memories are clustered. Duplicates and contradictions become owner-review
//! proposals. This pass never confirms a memory, never writes a skill, and never changes policy.

use super::persist;
use super::{new_id, MemoryProposal, ProposalStatus};
use crate::memory;
use crate::store::{MemoryItem, Store};
use anyhow::Result;
use serde_json::json;
use std::collections::{BTreeSet, HashSet};

const CLUSTER: f32 = 0.55;
const DUPLICATE: f32 = 0.85;
const MAX_UNCONFIRMED: usize = 200;
const MAX_PROPOSALS: usize = 32;

/// Cluster unconfirmed memories and queue proposals. Existing proposals for the same
/// memories are left alone. Confirmed memories are not rewritten.
pub fn run(store: &Store) -> Result<Vec<MemoryProposal>> {
    let mut waiting = unconfirmed(store)?;
    waiting.sort_by_key(|item| item.id);
    let already = persist::pending_memory_ids(store)?;
    let already: HashSet<i64> = already.into_iter().collect();
    let seen = existing_clusters(store)?;
    let mut made = Vec::new();
    let mut used = HashSet::new();
    for (i, left) in waiting.iter().enumerate() {
        if made.len() >= MAX_PROPOSALS {
            break;
        }
        if used.contains(&left.id) || already.contains(&left.id) {
            continue;
        }
        let mut cluster = vec![left];
        for right in waiting.iter().skip(i + 1) {
            if used.contains(&right.id) || already.contains(&right.id) {
                continue;
            }
            if similarity(&left.content, &right.content) >= CLUSTER {
                cluster.push(right);
            }
        }
        if cluster.len() < 2 {
            continue;
        }
        cluster.sort_by_key(|item| item.id);
        let ids: Vec<i64> = cluster.iter().map(|item| item.id).collect();
        if seen.contains(&ids) {
            for item in &cluster {
                used.insert(item.id);
            }
            continue;
        }
        for item in &cluster {
            used.insert(item.id);
        }
        if let Some(proposal) = propose(&cluster) {
            persist::insert_memory_proposal(store, &proposal)?;
            made.push(proposal);
        }
    }
    Ok(made)
}

fn existing_clusters(store: &Store) -> Result<HashSet<Vec<i64>>> {
    let mut seen = HashSet::new();
    for proposal in persist::list_memory_proposals(store)? {
        let mut ids = proposal.memory_ids;
        ids.sort_unstable();
        seen.insert(ids);
    }
    Ok(seen)
}

fn unconfirmed(store: &Store) -> Result<Vec<MemoryItem>> {
    store.list_memories_filtered(None, Some(false), Some(MAX_UNCONFIRMED))
}

fn propose(cluster: &[&MemoryItem]) -> Option<MemoryProposal> {
    let mut ids: Vec<i64> = cluster.iter().map(|item| item.id).collect();
    ids.sort_unstable();
    let outside = cluster.iter().any(|item| item.outside || memory::is_outside(&item.source));
    let origin_tainted = outside || cluster.iter().any(|item| item.source == "outside" || item.source == "organism");
    let duplicate = cluster.windows(2).all(|pair| {
        similarity(&pair[0].content, &pair[1].content) >= DUPLICATE
            || normalize(&pair[0].content) == normalize(&pair[1].content)
    }) || cluster.iter().any(|left| {
        cluster.iter().any(|right| left.id != right.id && (normalize(&left.content) == normalize(&right.content) || similarity(&left.content, &right.content) >= DUPLICATE))
    });
    let contradiction = cluster.iter().any(|left| cluster.iter().any(|right| left.id < right.id && contradicts(&left.content, &right.content)));
    let kind = if contradiction {
        "contradiction"
    } else if duplicate {
        "duplicate"
    } else {
        "cluster"
    };
    let keep = cluster.iter().max_by_key(|item| item.content.len()).map(|item| item.id)?;
    let summary = match kind {
        "contradiction" => format!("{} waiting memories disagree. Choose which wording to keep.", cluster.len()),
        "duplicate" => format!("{} waiting memories say the same thing. Keep one after you confirm.", cluster.len()),
        _ => format!("{} waiting memories look related. Review them before anything is merged.", cluster.len()),
    };
    Some(MemoryProposal {
        id: new_id(),
        kind: kind.into(),
        status: ProposalStatus::Pending,
        memory_ids: ids.clone(),
        summary,
        detail: json!({
            "keep_id": keep,
            "members": cluster.iter().map(|item| json!({
                "id": item.id,
                "content": item.content,
                "source": item.source,
                "confirmed": item.confirmed,
                "outside": item.outside,
            })).collect::<Vec<_>>(),
            "never_auto_confirm": true,
            "outside": outside,
        }),
        origin_tainted,
        outside,
        created_at: crate::util::now_ts(),
        decided_at: 0,
    })
}

/// Apply an approved proposal: retire the memories the owner did not keep. Never confirms.
pub fn apply(store: &Store, proposal: &MemoryProposal, keep_id: Option<i64>) -> Result<()> {
    let keep = keep_id
        .or_else(|| proposal.detail.get("keep_id").and_then(|v| v.as_i64()))
        .ok_or_else(|| anyhow::anyhow!("keep_id is required"))?;
    if !proposal.memory_ids.contains(&keep) {
        anyhow::bail!("keep_id is not one of the memories in this proposal");
    }
    for id in &proposal.memory_ids {
        let Some(row) = store.get_memory(*id)? else { continue };
        // Outside and tainted rows stay unconfirmed even after the owner accepts the grouping.
        if row.confirmed && (row.outside || memory::is_outside(&row.source)) {
            anyhow::bail!("consolidation refused to keep a confirmed outside memory");
        }
        if *id != keep {
            persist::retire_memory(store, *id)?;
        }
    }
    if let Some(kept) = store.get_memory(keep)? {
        if kept.confirmed && (kept.outside || proposal.outside || proposal.origin_tainted) {
            anyhow::bail!("consolidation must not confirm tainted or outside content");
        }
    }
    Ok(())
}

pub fn similarity(left: &str, right: &str) -> f32 {
    let a = tokens(left);
    let b = tokens(right);
    if a.is_empty() || b.is_empty() {
        return 0.0;
    }
    let inter = a.intersection(&b).count() as f32;
    let union = a.union(&b).count() as f32;
    inter / union
}

fn tokens(text: &str) -> BTreeSet<String> {
    text.to_lowercase()
        .split(|c: char| !c.is_alphanumeric())
        .filter(|word| word.len() > 2)
        .map(str::to_string)
        .collect()
}

fn normalize(text: &str) -> String {
    tokens(text).into_iter().collect::<Vec<_>>().join(" ")
}

fn contradicts(left: &str, right: &str) -> bool {
    if similarity(left, right) < CLUSTER {
        return false;
    }
    polarity(left) != polarity(right) || different_place(left, right)
}

fn polarity(text: &str) -> i8 {
    let lower = format!(" {} ", text.to_lowercase());
    if [" not ", " never ", " don't ", " doesn't ", " no longer ", " cannot ", " can't "]
        .iter()
        .any(|mark| lower.contains(mark))
    {
        -1
    } else {
        1
    }
}

fn different_place(left: &str, right: &str) -> bool {
    match (place_of(left), place_of(right)) {
        (Some(a), Some(b)) => a != b,
        _ => false,
    }
}

fn place_of(text: &str) -> Option<String> {
    let lower = text.to_lowercase();
    for marker in ["lives in ", "live in ", "based in ", "works in "] {
        if let Some(rest) = lower.split(marker).nth(1) {
            let place: String = rest
                .split(|c: char| !c.is_alphanumeric() && c != ' ')
                .next()
                .unwrap_or("")
                .trim()
                .to_string();
            if !place.is_empty() {
                return Some(place);
            }
        }
    }
    None
}

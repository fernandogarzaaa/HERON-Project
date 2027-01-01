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
pub(super) const MAX_PROPOSALS: usize = 32;

/// Cluster unconfirmed memories and queue proposals. Existing proposals for the same
/// memories are left alone. Confirmed memories are not rewritten.
pub fn run(store: &Store) -> Result<Vec<MemoryProposal>> {
    let mut waiting = unconfirmed(store)?;
    waiting.sort_by_key(|item| item.id);
    let already: HashSet<_> = persist::pending_memory_ids(store)?.into_iter().collect();
    let mut made = Vec::new();
    let mut used = HashSet::new();
    for (i, left) in waiting.iter().enumerate() {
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
        used.extend(cluster.iter().map(|item| item.id));
        if let Some(proposal) = propose(&cluster) {
            made.push(proposal);
        }
    }
    persist::queue_memory_proposals(store, made)
}

fn unconfirmed(store: &Store) -> Result<Vec<MemoryItem>> {
    store.list_memories_filtered(None, Some(false), Some(MAX_UNCONFIRMED))
}

fn propose(cluster: &[&MemoryItem]) -> Option<MemoryProposal> {
    let mut ids: Vec<i64> = cluster.iter().map(|item| item.id).collect();
    ids.sort_unstable();
    let outside = cluster.iter().any(|item| item.outside || memory::is_outside(&item.source));
    let origin_tainted = outside || cluster.iter().any(|item| item.source == "outside" || item.source == "organism");
    let kind = relationship(cluster);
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
        valid_until: cluster.iter().filter_map(|item| item.valid_until).min(),
        memory_ids: ids,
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

fn relationship(cluster: &[&MemoryItem]) -> &'static str {
    let mut duplicate = true;
    for (i, left) in cluster.iter().enumerate() {
        for right in &cluster[i + 1..] {
            let overlap = similarity(&left.content, &right.content);
            if overlap >= CLUSTER && (polarity(&left.content) != polarity(&right.content) || different_place(&left.content, &right.content)) {
                return "contradiction";
            }
            duplicate &= overlap >= DUPLICATE;
        }
    }
    if duplicate { "duplicate" } else { "cluster" }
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

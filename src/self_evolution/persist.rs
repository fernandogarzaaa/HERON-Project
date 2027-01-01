//! SQLite rows for consolidation proposals, skill proposals, revisions, and scorecards.

use super::{MemoryProposal, ProposalStatus, SkillProposal, SkillRevision, SkillScorecard};
use crate::store::Store;
use anyhow::{anyhow, bail, Result};
use rusqlite::{params, Connection, OptionalExtension, TransactionBehavior};
use serde_json::Value;
use std::collections::HashMap;

const STALE_GROUP: &str = "These memories changed. Reload Memory Studio to review the current suggestions.";
const MEMORY_SELECT: &str = "SELECT id, kind, status, memory_ids, summary, detail, origin_tainted, outside, created_at, decided_at FROM memory_proposals";

/// A pending review is all or nothing. Older decisions can outlive a forgotten member,
/// including decisions made before Forget removed the corresponding proposal text.
fn visible_group(current: &CurrentMembers, proposal: &mut MemoryProposal) -> Result<bool> {
    if !visible_members(current, proposal.status, &proposal.memory_ids, &mut proposal.detail)? {
        return Ok(false);
    }
    proposal.valid_until = proposal.detail["members"].as_array().into_iter().flatten()
        .filter_map(|member| current.get(&member["id"].as_i64()?)?.as_ref().ok()?.valid_until)
        .min();
    Ok(true)
}

fn visible_members(current: &CurrentMembers, status: ProposalStatus, ids: &[i64], detail: &mut Value) -> Result<bool> {
    let waiting = status == ProposalStatus::Pending;
    let Some(members) = detail.get_mut("members").and_then(Value::as_array_mut) else { return Ok(!waiting) };
    if waiting && (ids.len() < 2 || ids.len() != members.len() || ids.windows(2).any(|w| w[0] >= w[1])) {
        return Ok(false);
    }
    for index in (0..members.len()).rev() {
        let member = &members[index];
        let id = member["id"].as_i64();
        let matches = match id.and_then(|id| current.get(&id)) {
            Some(Ok(row)) => member["content"] == row.content && member["source"] == row.source
                && (!waiting || (id == Some(ids[index]) && row.waiting
                    && member["confirmed"].as_bool() == Some(false)
                    && member["outside"] == crate::memory::is_outside(&row.source))),
            Some(Err(error)) => bail!("Cannot read a memory in this proposal. {error}"),
            None => false,
        };
        if !matches {
            if waiting {
                return Ok(false);
            }
            members.remove(index);
        }
    }
    Ok(true)
}

type CurrentMembers = HashMap<i64, rusqlite::Result<MemberState>>;

struct MemberState {
    content: String,
    source: String,
    valid_until: Option<i64>,
    waiting: bool,
}

fn current_members<'a>(db: &Connection, details: impl Iterator<Item = &'a Value>) -> Result<CurrentMembers> {
    fn state(row: &rusqlite::Row<'_>) -> rusqlite::Result<MemberState> {
        let confirmed: bool = row.get(3)?;
        let retired: Option<i64> = row.get(4)?;
        Ok(MemberState {
            content: row.get(1)?,
            source: row.get(2)?,
            valid_until: row.get(5)?,
            waiting: !confirmed && retired.is_none(),
        })
    }
    let mut ids: Vec<_> = details.filter_map(|detail| detail["members"].as_array())
        .flatten().filter_map(|member| member["id"].as_i64()).collect();
    if ids.is_empty() {
        return Ok(HashMap::new());
    }
    ids.sort_unstable();
    ids.dedup();
    let mut st = db.prepare(&format!(
        "SELECT id, content, source, confirmed, invalid_at, valid_until FROM (
         SELECT {}, invalid_at FROM memories
         WHERE id IN (SELECT value FROM json_each(?1)) AND id NOT IN ({}))",
        crate::store::memory_columns(Some(ids.len())), crate::store::memory_lifecycle::EXPIRED
    ))?;
    let rows = st.query_map([serde_json::to_string(&ids)?], |row| Ok((row.get::<_, i64>(0)?, state(row))))?;
    rows.collect::<rusqlite::Result<_>>().map_err(Into::into)
}

fn read_snapshot<T>(store: &Store, read: impl FnOnce(&Connection) -> Result<T>) -> Result<T> {
    store.with_conn(|db| {
        let snapshot = db.savepoint()?;
        let result = read(&snapshot)?;
        snapshot.commit()?;
        Ok(result)
    })
}

fn memory_proposals(db: &Connection) -> Result<Vec<MemoryProposal>> {
    let mut st = db.prepare(&format!("{MEMORY_SELECT} ORDER BY created_at DESC, id"))?;
    let groups = st.query_map([], memory_from_row)?.collect::<rusqlite::Result<Vec<_>>>()?;
    let current = current_members(db, groups.iter().map(|p| &p.detail))?;
    let mut proposals = Vec::with_capacity(groups.len());
    for mut proposal in groups {
        if visible_group(&current, &mut proposal)? {
            proposals.push(proposal);
        }
    }
    Ok(proposals)
}

pub fn list_memory_proposals(store: &Store) -> Result<Vec<MemoryProposal>> {
    read_snapshot(store, memory_proposals)
}

pub fn pending_memory_ids(store: &Store) -> Result<Vec<i64>> {
    let mut ids = read_snapshot(store, |db| {
        let mut st = db.prepare("SELECT memory_ids, detail FROM memory_proposals WHERE status=?")?;
        let groups = st.query_map([ProposalStatus::Pending.as_str()], |row| {
            Ok((memory_ids_from_row(row, 0)?, memory_detail_from_row(row, 1)?))
        })?.collect::<rusqlite::Result<Vec<_>>>()?;
        let current = current_members(db, groups.iter().map(|(_, detail)| detail))?;
        let mut ids = Vec::new();
        for (group, mut detail) in groups {
            if visible_members(&current, ProposalStatus::Pending, &group, &mut detail)? {
                ids.extend(group);
            }
        }
        Ok(ids)
    })?;
    ids.sort_unstable();
    ids.dedup();
    Ok(ids)
}

fn memory_proposal(db: &Connection, id: &str) -> Result<Option<MemoryProposal>> {
    let Some(mut proposal) = db.query_row(&format!("{MEMORY_SELECT} WHERE id=?"), [id], memory_from_row).optional()? else {
        return Ok(None);
    };
    let current = current_members(db, std::iter::once(&proposal.detail))?;
    if !visible_group(&current, &mut proposal)? {
        bail!(STALE_GROUP);
    }
    Ok(Some(proposal))
}

pub fn get_memory_proposal(store: &Store, id: &str) -> Result<Option<MemoryProposal>> {
    read_snapshot(store, |db| memory_proposal(db, id))
}

#[cfg(test)]
pub(crate) fn insert_memory_proposal(store: &Store, proposal: &MemoryProposal) -> Result<()> {
    store.with_conn(|db| insert_memory_proposal_on(db, proposal))
}

fn insert_memory_proposal_on(db: &Connection, proposal: &MemoryProposal) -> Result<()> {
    db.execute(
        "INSERT INTO memory_proposals(id, kind, status, memory_ids, summary, detail, origin_tainted, outside, created_at, decided_at) VALUES (?,?,?,?,?,?,?,?,?,?)",
        params![
            proposal.id,
            proposal.kind,
            proposal.status.as_str(),
            serde_json::to_string(&proposal.memory_ids)?,
            proposal.summary,
            serde_json::to_string(&proposal.detail)?,
            proposal.origin_tainted as i64,
            proposal.outside as i64,
            proposal.created_at,
            proposal.decided_at,
        ],
    )?;
    Ok(())
}

/// Clustering runs outside the writer lock. Recheck both the facts and competing passes
/// before storing a snapshot, so a concurrent Forget cannot put the text back.
pub(super) fn queue_memory_proposals(store: &Store, candidates: Vec<MemoryProposal>) -> Result<Vec<MemoryProposal>> {
    if candidates.is_empty() {
        return Ok(candidates);
    }
    store.with_conn(|db| {
        let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let existing = memory_proposals(&tx)?;
        let current = current_members(&tx, candidates.iter().map(|p| &p.detail))?;
        let mut queued = Vec::new();
        for mut proposal in candidates {
            if queued.len() >= super::consolidate::MAX_PROPOSALS {
                break;
            }
            let seen = existing.iter().any(|old| {
                (old.status == ProposalStatus::Pending && old.memory_ids.iter().any(|id| proposal.memory_ids.contains(id)))
                    || (old.memory_ids == proposal.memory_ids && old.detail["members"] == proposal.detail["members"])
            });
            if seen || !visible_group(&current, &mut proposal)? {
                continue;
            }
            insert_memory_proposal_on(&tx, &proposal)?;
            queued.push(proposal);
        }
        tx.commit()?;
        Ok(queued)
    })
}

pub(super) enum MemoryDecision {
    Approve(Option<i64>),
    Reject,
}

pub(super) fn decide_memory(store: &Store, id: &str, decision: MemoryDecision) -> Result<MemoryProposal> {
    store.transact_memories(|tx| {
        let mut proposal = memory_proposal(tx, id)?.ok_or_else(|| missing("that memory proposal"))?;
        if proposal.status != ProposalStatus::Pending {
            bail!("This proposal was already decided. Reload Memory Studio.");
        }
        proposal.decided_at = crate::util::now_ts();
        let mut retired = Vec::new();
        proposal.status = match decision {
            MemoryDecision::Reject => ProposalStatus::Rejected,
            MemoryDecision::Approve(choice) => {
                let keep = choice.or_else(|| proposal.detail["keep_id"].as_i64())
                    .filter(|id| proposal.memory_ids.contains(id))
                    .ok_or_else(|| anyhow!("Choose a memory from this proposal."))?;
                proposal.detail["keep_id"] = Value::from(keep);
                for &member in &proposal.memory_ids {
                    if member == keep {
                        continue;
                    }
                    let changed = tx.execute(
                        "UPDATE memories SET invalid_at=? WHERE id=? AND invalid_at IS NULL AND confirmed=0",
                        params![proposal.decided_at, member],
                    )?;
                    if changed != 1 {
                        bail!(STALE_GROUP);
                    }
                    retired.push(member);
                }
                ProposalStatus::Approved
            }
        };
        let changed = tx.execute(
            "UPDATE memory_proposals SET status=?, decided_at=?, detail=? WHERE id=? AND status='pending'",
            params![proposal.status.as_str(), proposal.decided_at, serde_json::to_string(&proposal.detail)?, id],
        )?;
        if changed != 1 {
            bail!(STALE_GROUP);
        }
        Ok((proposal, retired))
    })
}

pub fn insert_skill_proposal(store: &Store, proposal: &SkillProposal) -> Result<()> {
    store.with_conn(|conn| {
        conn.execute(
            "INSERT INTO skill_proposals(id, kind, status, name, title, body, diff, previous_body, signal_ids, origin_tainted, created_at, decided_at) VALUES (?,?,?,?,?,?,?,?,?,?,?,?)",
            params![
                proposal.id,
                proposal.kind,
                proposal.status.as_str(),
                proposal.name,
                proposal.title,
                proposal.body,
                proposal.diff,
                proposal.previous_body,
                serde_json::to_string(&proposal.signal_ids)?,
                proposal.origin_tainted as i64,
                proposal.created_at,
                proposal.decided_at,
            ],
        )?;
        Ok(())
    })
}

pub fn list_skill_proposals(store: &Store) -> Result<Vec<SkillProposal>> {
    store.with_conn(|conn| {
        let mut st = conn.prepare("SELECT id, kind, status, name, title, body, diff, previous_body, signal_ids, origin_tainted, created_at, decided_at FROM skill_proposals ORDER BY created_at DESC, id")?;
        let rows = st.query_map([], skill_from_row)?;
        rows.collect::<rusqlite::Result<Vec<_>>>().map_err(Into::into)
    })
}

pub fn get_skill_proposal(store: &Store, id: &str) -> Result<Option<SkillProposal>> {
    store.with_conn(|conn| {
        conn.query_row(
            "SELECT id, kind, status, name, title, body, diff, previous_body, signal_ids, origin_tainted, created_at, decided_at FROM skill_proposals WHERE id=?",
            [id],
            skill_from_row,
        )
        .optional()
        .map_err(Into::into)
    })
}

pub fn set_skill_proposal_status(store: &Store, id: &str, from: ProposalStatus, to: ProposalStatus, decided_at: i64) -> Result<()> {
    store.with_conn(|conn| {
        let changed = conn.execute(
            "UPDATE skill_proposals SET status=?, decided_at=? WHERE id=? AND status=?",
            params![to.as_str(), decided_at, id, from.as_str()],
        )?;
        if changed == 0 {
            anyhow::bail!("that skill proposal is not in the expected state");
        }
        Ok(())
    })
}

pub fn pending_skill_names(store: &Store) -> Result<Vec<String>> {
    store.with_conn(|db| {
        let mut st = db.prepare("SELECT name, created_at, id FROM skill_proposals WHERE status=? ORDER BY created_at DESC, id")?;
        let rows = st.query_map([ProposalStatus::Pending.as_str()], |row| {
            // SQLite can sort a malformed timestamp or id. Keep the full list's error for a bad ordering key.
            row.get::<_, i64>(1)?;
            row.get::<_, String>(2)?;
            row.get(0)
        })?;
        rows.collect::<rusqlite::Result<Vec<_>>>().map_err(Into::into)
    })
}

pub(super) fn skill_pending(store: &Store, name: &str) -> Result<bool> {
    store.with_conn(|db| {
        Ok(db.query_row(
            "SELECT EXISTS(SELECT 1 FROM skill_proposals WHERE status=? AND name=?)",
            [ProposalStatus::Pending.as_str(), name],
            |row| row.get(0),
        )?)
    })
}

pub fn insert_revision(store: &Store, revision: &SkillRevision) -> Result<()> {
    store.with_conn(|conn| insert_revision_on(conn, revision))
}

fn insert_revision_on(conn: &rusqlite::Connection, revision: &SkillRevision) -> Result<()> {
    conn.execute(
        "INSERT INTO skill_revisions(id, proposal_id, name, previous_body, new_body, diff, applied_at, rolled_back_at) VALUES (?,?,?,?,?,?,?,?)",
        params![
            revision.id,
            revision.proposal_id,
            revision.name,
            revision.previous_body,
            revision.new_body,
            revision.diff,
            revision.applied_at,
            revision.rolled_back_at,
        ],
    )?;
    Ok(())
}

/// Record the applied revision and mark the proposal applied in one transaction.
/// A failed status change leaves no revision row behind.
pub fn commit_applied_revision(store: &Store, revision: &SkillRevision, proposal_id: &str, decided_at: i64) -> Result<()> {
    store.with_conn(|conn| {
        let tx = conn.transaction()?;
        insert_revision_on(&tx, revision)?;
        let changed = tx.execute(
            "UPDATE skill_proposals SET status=?, decided_at=? WHERE id=? AND status=?",
            params![ProposalStatus::Applied.as_str(), decided_at, proposal_id, ProposalStatus::Pending.as_str()],
        )?;
        if changed != 1 {
            anyhow::bail!("that skill proposal is not in the expected state");
        }
        tx.commit()?;
        Ok(())
    })
}

pub fn list_revisions(store: &Store) -> Result<Vec<SkillRevision>> {
    store.with_conn(|conn| {
        let mut st = conn.prepare("SELECT id, proposal_id, name, previous_body, new_body, diff, applied_at, rolled_back_at FROM skill_revisions ORDER BY applied_at DESC, rowid DESC")?;
        let rows = st.query_map([], revision_from_row)?;
        rows.collect::<rusqlite::Result<Vec<_>>>().map_err(Into::into)
    })
}

pub fn latest_active_revision(store: &Store, name: &str) -> Result<Option<SkillRevision>> {
    store.with_conn(|conn| {
        conn.query_row(
            "SELECT id, proposal_id, name, previous_body, new_body, diff, applied_at, rolled_back_at FROM skill_revisions WHERE name=? AND rolled_back_at=0 ORDER BY applied_at DESC, rowid DESC LIMIT 1",
            [name],
            revision_from_row,
        )
        .optional()
        .map_err(Into::into)
    })
}

pub fn get_revision(store: &Store, id: &str) -> Result<Option<SkillRevision>> {
    store.with_conn(|conn| {
        conn.query_row(
            "SELECT id, proposal_id, name, previous_body, new_body, diff, applied_at, rolled_back_at FROM skill_revisions WHERE id=?",
            [id],
            revision_from_row,
        )
        .optional()
        .map_err(Into::into)
    })
}

pub fn mark_revision_rolled_back(store: &Store, id: &str, at: i64) -> Result<()> {
    store.with_conn(|conn| {
        let tx = conn.transaction()?;
        let changed = tx.execute(
            "UPDATE skill_revisions SET rolled_back_at=? WHERE id=? AND rolled_back_at=0",
            params![at, id],
        )?;
        if changed == 0 {
            anyhow::bail!("that skill revision is already rolled back or does not exist");
        }
        let changed = tx.execute(
            "UPDATE skill_proposals SET status=?, decided_at=? WHERE id=(SELECT proposal_id FROM skill_revisions WHERE id=?) AND status=?",
            params![ProposalStatus::RolledBack.as_str(), at, id, ProposalStatus::Applied.as_str()],
        )?;
        if changed != 1 {
            anyhow::bail!("that skill proposal is not in the expected state");
        }
        tx.commit()?;
        Ok(())
    })
}

pub fn scorecard(store: &Store, name: &str) -> Result<SkillScorecard> {
    store.with_conn(|conn| {
        let row = conn
            .query_row(
                "SELECT name, uses, successes, failures, done_check_pass, done_check_fail, undo_count, updated_at FROM skill_scorecards WHERE name=?",
                [name],
                scorecard_from_row,
            )
            .optional()?;
        Ok(row.unwrap_or_else(|| SkillScorecard::empty(name)))
    })
}

pub fn list_scorecards(store: &Store) -> Result<Vec<SkillScorecard>> {
    store.with_conn(|conn| {
        let mut st = conn.prepare("SELECT name, uses, successes, failures, done_check_pass, done_check_fail, undo_count, updated_at FROM skill_scorecards ORDER BY name")?;
        let rows = st.query_map([], scorecard_from_row)?;
        rows.collect::<rusqlite::Result<Vec<_>>>().map_err(Into::into)
    })
}

pub fn bump_scorecard(store: &Store, name: &str, field: ScoreField) -> Result<()> {
    let now = crate::util::now_ts();
    store.with_conn(|conn| {
        conn.execute(
            "INSERT INTO skill_scorecards(name, uses, successes, failures, done_check_pass, done_check_fail, undo_count, updated_at) VALUES (?,0,0,0,0,0,0,?) ON CONFLICT(name) DO NOTHING",
            params![name, now],
        )?;
        let sql = match field {
            ScoreField::Uses => "UPDATE skill_scorecards SET uses=uses+1, updated_at=? WHERE name=?",
            ScoreField::Success => "UPDATE skill_scorecards SET successes=successes+1, updated_at=? WHERE name=?",
            ScoreField::Failure => "UPDATE skill_scorecards SET failures=failures+1, updated_at=? WHERE name=?",
            ScoreField::DonePass => "UPDATE skill_scorecards SET done_check_pass=done_check_pass+1, updated_at=? WHERE name=?",
            ScoreField::DoneFail => "UPDATE skill_scorecards SET done_check_fail=done_check_fail+1, updated_at=? WHERE name=?",
            ScoreField::Undo => "UPDATE skill_scorecards SET undo_count=undo_count+1, updated_at=? WHERE name=?",
        };
        conn.execute(sql, params![now, name])?;
        Ok(())
    })
}

#[derive(Clone, Copy)]
pub enum ScoreField {
    Uses,
    Success,
    Failure,
    DonePass,
    DoneFail,
    Undo,
}

fn memory_ids_from_row(row: &rusqlite::Row<'_>, column: usize) -> rusqlite::Result<Vec<i64>> {
    Ok(serde_json::from_str(&row.get::<_, String>(column)?).unwrap_or_default())
}

fn memory_detail_from_row(row: &rusqlite::Row<'_>, column: usize) -> rusqlite::Result<Value> {
    Ok(serde_json::from_str(&row.get::<_, String>(column)?).unwrap_or(Value::Null))
}

fn memory_from_row(row: &rusqlite::Row<'_>) -> rusqlite::Result<MemoryProposal> {
    Ok(MemoryProposal {
        id: row.get(0)?,
        kind: row.get(1)?,
        status: ProposalStatus::parse(&row.get::<_, String>(2)?).unwrap_or(ProposalStatus::Pending),
        valid_until: None,
        memory_ids: memory_ids_from_row(row, 3)?,
        summary: row.get(4)?,
        detail: memory_detail_from_row(row, 5)?,
        origin_tainted: row.get::<_, i64>(6)? != 0,
        outside: row.get::<_, i64>(7)? != 0,
        created_at: row.get(8)?,
        decided_at: row.get(9)?,
    })
}

fn skill_from_row(row: &rusqlite::Row<'_>) -> rusqlite::Result<SkillProposal> {
    Ok(SkillProposal {
        id: row.get(0)?,
        kind: row.get(1)?,
        status: ProposalStatus::parse(&row.get::<_, String>(2)?).unwrap_or(ProposalStatus::Pending),
        name: row.get(3)?,
        title: row.get(4)?,
        body: row.get(5)?,
        diff: row.get(6)?,
        previous_body: row.get(7)?,
        signal_ids: serde_json::from_str(&row.get::<_, String>(8)?).unwrap_or_default(),
        origin_tainted: row.get::<_, i64>(9)? != 0,
        created_at: row.get(10)?,
        decided_at: row.get(11)?,
    })
}

fn revision_from_row(row: &rusqlite::Row<'_>) -> rusqlite::Result<SkillRevision> {
    Ok(SkillRevision {
        id: row.get(0)?,
        proposal_id: row.get(1)?,
        name: row.get(2)?,
        previous_body: row.get(3)?,
        new_body: row.get(4)?,
        diff: row.get(5)?,
        applied_at: row.get(6)?,
        rolled_back_at: row.get(7)?,
    })
}

fn scorecard_from_row(row: &rusqlite::Row<'_>) -> rusqlite::Result<SkillScorecard> {
    Ok(SkillScorecard {
        name: row.get(0)?,
        uses: row.get(1)?,
        successes: row.get(2)?,
        failures: row.get(3)?,
        done_check_pass: row.get(4)?,
        done_check_fail: row.get(5)?,
        undo_count: row.get(6)?,
        updated_at: row.get(7)?,
    })
}

pub fn missing(what: &str) -> anyhow::Error {
    anyhow!("{what} does not exist")
}

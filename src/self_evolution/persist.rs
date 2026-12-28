//! SQLite rows for consolidation proposals, skill proposals, revisions, and scorecards.

use super::{MemoryProposal, ProposalStatus, SkillProposal, SkillRevision, SkillScorecard};
use crate::store::Store;
use anyhow::{anyhow, Result};
use rusqlite::{params, OptionalExtension};

pub fn insert_memory_proposal(store: &Store, proposal: &MemoryProposal) -> Result<()> {
    store.with_conn(|conn| {
        conn.execute(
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
    })
}

pub fn list_memory_proposals(store: &Store) -> Result<Vec<MemoryProposal>> {
    store.with_conn(|conn| {
        let mut st = conn.prepare("SELECT id, kind, status, memory_ids, summary, detail, origin_tainted, outside, created_at, decided_at FROM memory_proposals ORDER BY created_at DESC, id")?;
        let rows = st.query_map([], memory_from_row)?;
        rows.collect::<rusqlite::Result<Vec<_>>>().map_err(Into::into)
    })
}

pub fn get_memory_proposal(store: &Store, id: &str) -> Result<Option<MemoryProposal>> {
    store.with_conn(|conn| {
        conn.query_row(
            "SELECT id, kind, status, memory_ids, summary, detail, origin_tainted, outside, created_at, decided_at FROM memory_proposals WHERE id=?",
            [id],
            memory_from_row,
        )
        .optional()
        .map_err(Into::into)
    })
}

pub fn set_memory_proposal_status(store: &Store, id: &str, status: ProposalStatus, decided_at: i64) -> Result<()> {
    store.with_conn(|conn| {
        let changed = conn.execute(
            "UPDATE memory_proposals SET status=?, decided_at=? WHERE id=? AND status='pending'",
            params![status.as_str(), decided_at, id],
        )?;
        if changed == 0 {
            anyhow::bail!("that memory proposal is not waiting for a decision");
        }
        Ok(())
    })
}

pub fn pending_memory_ids(store: &Store) -> Result<Vec<i64>> {
    let mut ids = Vec::new();
    for proposal in list_memory_proposals(store)? {
        if proposal.status == ProposalStatus::Pending {
            ids.extend(proposal.memory_ids);
        }
    }
    ids.sort_unstable();
    ids.dedup();
    Ok(ids)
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
        let mut st = conn.prepare("SELECT id, proposal_id, name, previous_body, new_body, diff, applied_at, rolled_back_at FROM skill_revisions ORDER BY applied_at DESC, id")?;
        let rows = st.query_map([], revision_from_row)?;
        rows.collect::<rusqlite::Result<Vec<_>>>().map_err(Into::into)
    })
}

pub fn latest_active_revision(store: &Store, name: &str) -> Result<Option<SkillRevision>> {
    store.with_conn(|conn| {
        conn.query_row(
            "SELECT id, proposal_id, name, previous_body, new_body, diff, applied_at, rolled_back_at FROM skill_revisions WHERE name=? AND rolled_back_at=0 ORDER BY applied_at DESC, id DESC LIMIT 1",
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
        let changed = conn.execute(
            "UPDATE skill_revisions SET rolled_back_at=? WHERE id=? AND rolled_back_at=0",
            params![at, id],
        )?;
        if changed == 0 {
            anyhow::bail!("that skill revision is already rolled back or does not exist");
        }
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

/// Retire a memory the owner chose not to keep. Confirmed standing is never raised here.
pub fn retire_memory(store: &Store, id: i64) -> Result<()> {
    store.with_conn(|conn| {
        conn.execute(
            "UPDATE memories SET invalid_at=? WHERE id=? AND invalid_at IS NULL",
            params![crate::util::now_ts(), id],
        )?;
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

fn memory_from_row(row: &rusqlite::Row<'_>) -> rusqlite::Result<MemoryProposal> {
    Ok(MemoryProposal {
        id: row.get(0)?,
        kind: row.get(1)?,
        status: ProposalStatus::parse(&row.get::<_, String>(2)?).unwrap_or(ProposalStatus::Pending),
        memory_ids: serde_json::from_str(&row.get::<_, String>(3)?).unwrap_or_default(),
        summary: row.get(4)?,
        detail: serde_json::from_str(&row.get::<_, String>(5)?).unwrap_or(serde_json::Value::Null),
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

//! Self-Evolution v2 tables (schema format 19): memory consolidation proposals, skill
//! distillation proposals, applied skill revisions, and skill scorecards.
//!
//! A proposal starts pending. Nothing here confirms a memory or writes a skill.

use super::*;

/// To format 19: owner-review proposals from the idle consolidation and distillation passes,
/// rollbackable skill revisions, and outcome scorecards.
pub(super) fn to_v19(conn: &Connection) -> Result<()> {
    conn.execute_batch(
        "CREATE TABLE IF NOT EXISTS memory_proposals(
            id TEXT PRIMARY KEY,
            kind TEXT NOT NULL CHECK (kind IN ('duplicate','contradiction','cluster')),
            status TEXT NOT NULL CHECK (status IN ('pending','approved','rejected')),
            memory_ids TEXT NOT NULL,
            summary TEXT NOT NULL,
            detail TEXT NOT NULL,
            origin_tainted INTEGER NOT NULL CHECK (origin_tainted IN (0, 1)),
            outside INTEGER NOT NULL CHECK (outside IN (0, 1)),
            created_at INTEGER NOT NULL,
            decided_at INTEGER NOT NULL DEFAULT 0
         );
         CREATE INDEX IF NOT EXISTS idx_memory_proposals_status ON memory_proposals(status, created_at);
         CREATE TABLE IF NOT EXISTS skill_proposals(
            id TEXT PRIMARY KEY,
            kind TEXT NOT NULL CHECK (kind IN ('skill','preference')),
            status TEXT NOT NULL CHECK (status IN ('pending','approved','rejected','applied','rolled_back')),
            name TEXT NOT NULL,
            title TEXT NOT NULL,
            body TEXT NOT NULL,
            diff TEXT NOT NULL,
            previous_body TEXT NOT NULL DEFAULT '',
            signal_ids TEXT NOT NULL,
            origin_tainted INTEGER NOT NULL CHECK (origin_tainted IN (0, 1)),
            created_at INTEGER NOT NULL,
            decided_at INTEGER NOT NULL DEFAULT 0
         );
         CREATE INDEX IF NOT EXISTS idx_skill_proposals_status ON skill_proposals(status, created_at);
         CREATE TABLE IF NOT EXISTS skill_revisions(
            id TEXT PRIMARY KEY,
            proposal_id TEXT NOT NULL,
            name TEXT NOT NULL,
            previous_body TEXT NOT NULL,
            new_body TEXT NOT NULL,
            diff TEXT NOT NULL,
            applied_at INTEGER NOT NULL,
            rolled_back_at INTEGER NOT NULL DEFAULT 0
         );
         CREATE INDEX IF NOT EXISTS idx_skill_revisions_name ON skill_revisions(name, applied_at);
         CREATE TABLE IF NOT EXISTS skill_scorecards(
            name TEXT PRIMARY KEY,
            uses INTEGER NOT NULL DEFAULT 0,
            successes INTEGER NOT NULL DEFAULT 0,
            failures INTEGER NOT NULL DEFAULT 0,
            done_check_pass INTEGER NOT NULL DEFAULT 0,
            done_check_fail INTEGER NOT NULL DEFAULT 0,
            undo_count INTEGER NOT NULL DEFAULT 0,
            updated_at INTEGER NOT NULL
         );",
    )?;
    Ok(())
}

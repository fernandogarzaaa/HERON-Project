//! Evolution tables (schema format 15). A research reference is stored tainted.

use super::*;

/// To format 15: the organism's limitation signals, evolution candidates, the references a candidate
/// was researched from, and the progress events the desktop watches. A research reference cannot be
/// stored as trusted: `research_tainted` is checked to 1.
pub(super) fn to_v15(conn: &Connection) -> Result<()> {
    conn.execute_batch(
        "CREATE TABLE IF NOT EXISTS evolution_signals(
            id TEXT PRIMARY KEY,
            kind TEXT NOT NULL CHECK (kind IN ('Error','Limitation','MissingCapability','Performance','UserReported')),
            location TEXT NOT NULL,
            summary TEXT NOT NULL,
            context_hash TEXT NOT NULL,
            count INTEGER NOT NULL,
            first_seen INTEGER NOT NULL,
            last_seen INTEGER NOT NULL,
            version TEXT NOT NULL,
            \"commit\" TEXT NOT NULL,
            origin_tainted INTEGER NOT NULL CHECK (origin_tainted IN (0, 1))
         );
         CREATE INDEX IF NOT EXISTS idx_evolution_signals_key ON evolution_signals(kind, location, context_hash, version, \"commit\", origin_tainted);
         CREATE TABLE IF NOT EXISTS evolution_candidates(
            id TEXT PRIMARY KEY,
            signal_ids TEXT NOT NULL,
            title TEXT NOT NULL,
            diagnosis TEXT NOT NULL,
            proposed_plan TEXT NOT NULL,
            branch_name TEXT NOT NULL,
            diff_patch TEXT NOT NULL,
            files_touched TEXT NOT NULL,
            regression_test_summary TEXT NOT NULL,
            fence_verdict TEXT NOT NULL,
            status TEXT NOT NULL CHECK (status IN ('Proposed','Drafting','ReadyForReview','Accepted','Applying','Verifying','Applied','RolledBack','Rejected','Failed')),
            approval_nonce TEXT NOT NULL,
            approval_diff_hash TEXT NOT NULL,
            approval_expires_at INTEGER NOT NULL,
            created_at INTEGER NOT NULL,
            origin_tainted INTEGER NOT NULL CHECK (origin_tainted IN (0, 1)),
            research_tainted INTEGER NOT NULL CHECK (research_tainted IN (0, 1)),
            owner_requested INTEGER NOT NULL CHECK (owner_requested IN (0, 1)),
            verification_receipt TEXT NOT NULL DEFAULT '',
            rollback_reason TEXT NOT NULL DEFAULT '',
            commit_sha TEXT NOT NULL DEFAULT ''
         );
         CREATE TABLE IF NOT EXISTS evolution_references(
            id TEXT PRIMARY KEY,
            candidate_id TEXT NOT NULL,
            title TEXT NOT NULL,
            url TEXT NOT NULL,
            source_kind TEXT NOT NULL,
            summary TEXT NOT NULL,
            fetched_at INTEGER NOT NULL,
            research_tainted INTEGER NOT NULL CHECK (research_tainted = 1)
         );
         CREATE INDEX IF NOT EXISTS idx_evolution_references_candidate ON evolution_references(candidate_id);
         CREATE TABLE IF NOT EXISTS evolution_events(
            id INTEGER PRIMARY KEY,
            candidate_id TEXT NOT NULL,
            ts INTEGER NOT NULL,
            kind TEXT NOT NULL,
            message TEXT NOT NULL
         );
         CREATE INDEX IF NOT EXISTS idx_evolution_events_candidate ON evolution_events(candidate_id, id);",
    )?;
    Ok(())
}

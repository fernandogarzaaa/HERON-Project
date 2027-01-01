//! Organism tables (schema format 14).

use super::*;

/// To format 14: durable organism runs, their feedback-loop iterations, and session handoff capsules.
/// A run outlives the daemon, sleep, and the conversation that was holding it. Handoff rows keep the
/// taint bit in their own column so a capsule cannot be reread as clean.
pub(super) fn to_v14(conn: &Connection) -> Result<()> {
    conn.execute_batch(
        "CREATE TABLE IF NOT EXISTS persistent_runs(
           id TEXT PRIMARY KEY,
           status TEXT NOT NULL,
           session_id TEXT NOT NULL,
           tainted INTEGER NOT NULL DEFAULT 0,
           busy INTEGER NOT NULL DEFAULT 0,
           updated_at INTEGER NOT NULL,
           body TEXT NOT NULL);
         CREATE INDEX IF NOT EXISTS idx_persistent_runs_status ON persistent_runs(status, updated_at);
         CREATE TABLE IF NOT EXISTS feedback_iterations(
           id INTEGER PRIMARY KEY,
           run_id TEXT NOT NULL,
           session_id TEXT NOT NULL,
           n INTEGER NOT NULL,
           action TEXT NOT NULL,
           observation TEXT NOT NULL,
           verdict TEXT NOT NULL,
           retry_strategy TEXT NOT NULL DEFAULT '',
           detail TEXT NOT NULL DEFAULT '{}',
           created_at INTEGER NOT NULL);
         CREATE INDEX IF NOT EXISTS idx_feedback_run ON feedback_iterations(run_id, n);
         CREATE TABLE IF NOT EXISTS session_handoffs(
           id INTEGER PRIMARY KEY,
           run_id TEXT NOT NULL,
           from_session_id TEXT NOT NULL,
           to_session_id TEXT NOT NULL,
           generation INTEGER NOT NULL,
           reason TEXT NOT NULL,
           capsule TEXT NOT NULL,
           tainted INTEGER NOT NULL,
           taint_sources TEXT NOT NULL,
           created_at INTEGER NOT NULL,
           UNIQUE(run_id, generation));
         CREATE INDEX IF NOT EXISTS idx_handoff_run ON session_handoffs(run_id, generation);",
    )?;
    Ok(())
}

/// Delete what a long run kept of a conversation. The run ends with the conversation it is in now.
pub(super) fn forget_session(tx: &rusqlite::Transaction, id: &str) -> Result<()> {
    for table in ["session_handoffs", "feedback_iterations"] {
        tx.execute(&format!("DELETE FROM {table} WHERE run_id IN (SELECT id FROM persistent_runs WHERE session_id=?)"), [id])?;
    }
    tx.execute("DELETE FROM persistent_runs WHERE session_id=?", [id])?;
    tx.execute("DELETE FROM session_handoffs WHERE from_session_id=?1 OR to_session_id=?1", [id])?;
    tx.execute("DELETE FROM feedback_iterations WHERE session_id=?", [id])?;
    Ok(())
}

/// Delete runs that ended before `cutoff`, with what belongs to them.
pub(super) fn prune(conn: &mut Connection, cutoff: i64) -> Result<()> {
    let tx = conn.transaction()?;
    tx.execute("DELETE FROM persistent_runs WHERE status IN ('completed','cancelled','budget_exhausted') AND updated_at<?", [cutoff])?;
    for table in ["session_handoffs", "feedback_iterations"] {
        tx.execute(&format!("DELETE FROM {table} WHERE created_at<? AND run_id NOT IN (SELECT id FROM persistent_runs)"), [cutoff])?;
    }
    tx.commit()?;
    Ok(())
}

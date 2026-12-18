//! Approvals parked while nobody was here.

use super::*;

/// Something Heron wanted to do while nobody was there to approve it, kept for the user to decide.
#[derive(Debug, Clone, Serialize)]
pub struct ParkedApproval {
    pub id: i64,
    pub ts: i64,
    pub session_id: String,
    pub tool: String,
    pub args: String,
    pub summary: String,
    pub detail: String,
    pub risk: String,
    pub tainted: bool,
    /// What Heron was doing at the time (the job or suggestion title).
    pub origin: String,
    pub status: String,
    pub result: Option<String>,
}


impl Store {

    // ---------- approvals parked for later ----------

    #[allow(clippy::too_many_arguments)]
    pub fn park_approval(&self, session_id: &str, tool: &str, args: &str, summary: &str, detail: &str, risk: &str, tainted: bool, origin: &str) -> Result<i64> {
        // The same request from the same piece of work is kept once. Compared after opening,
        // because the stored text is encrypted with a fresh nonce.
        if let Some(found) = self.pending_approvals().ok().and_then(|rows| rows.into_iter().find(|row| row.tool == tool && row.origin == origin && row.args == args)) {
            return Ok(found.id);
        }
        let db = self.db();
        db.execute(
            "INSERT INTO approvals(ts, session_id, tool, args, summary, detail, risk, tainted, origin) VALUES (?,?,?,?,?,?,?,?,?)",
            params![now_ts(), session_id, tool, self.seal_text(args), self.seal_text(summary), self.seal_text(detail), risk, tainted as i64, origin],
        )?;
        Ok(db.last_insert_rowid())
    }


    pub fn pending_approvals(&self) -> Result<Vec<ParkedApproval>> {
        self.approval_rows("SELECT id, ts, session_id, tool, args, summary, detail, risk, tainted, origin, status, result FROM approvals WHERE status='new' ORDER BY id DESC LIMIT 50", &[])
    }


    /// Take a waiting request for execution. Exactly one caller gets `true`, however many ask at the
    /// same moment: the change from "new" to "running" is a single statement that only succeeds while
    /// the request is still new.
    pub fn claim_approval(&self, id: i64) -> Result<bool> {
        Ok(self.db().execute("UPDATE approvals SET status='running' WHERE id=? AND status='new'", [id])? == 1)
    }


    /// Requests that were being carried out when Heron last stopped. Whether they finished is not
    /// known, so they are neither repeated nor reported as done: the user is told and decides. The
    /// ones in `skip` are left `running`: another live process is carrying them out.
    pub fn recover_interrupted_approvals(&self, skip: &[i64]) -> Result<usize> {
        let holes = vec!["?"; skip.len()].join(",");
        let sql = format!(
            "UPDATE approvals SET status='unknown', result='Heron stopped while doing this, so it is not known whether it finished. Check before asking for it again.' WHERE status='running'{}",
            if skip.is_empty() { String::new() } else { format!(" AND id NOT IN ({holes})") }
        );
        Ok(self.db().execute(&sql, rusqlite::params_from_iter(skip))?)
    }


    /// Dismiss a waiting request. Like [`Store::claim_approval`], exactly one caller wins and only
    /// while the request is still new: one that is running or already answered is left as it is.
    pub fn dismiss_approval(&self, id: i64) -> Result<bool> {
        Ok(self.db().execute("UPDATE approvals SET status='dismissed' WHERE id=? AND status='new'", [id])? == 1)
    }


    /// Put a claimed request back to waiting, with `reason` in its result, when nothing ran.
    pub fn requeue_approval(&self, id: i64, reason: &str) -> Result<bool> {
        Ok(self.db().execute("UPDATE approvals SET status='new', result=? WHERE id=? AND status='running'", params![reason, id])? == 1)
    }


    pub fn get_approval(&self, id: i64) -> Option<ParkedApproval> {
        self.approval_rows("SELECT id, ts, session_id, tool, args, summary, detail, risk, tainted, origin, status, result FROM approvals WHERE id=?", &[&id]).ok()?.pop()
    }


    pub fn resolve_approval(&self, id: i64, status: &str, result: Option<&str>) -> Result<()> {
        let result = result.map(|text| self.seal_text(text));
        self.db().execute("UPDATE approvals SET status=?, result=? WHERE id=?", params![status, result, id])?;
        Ok(())
    }
}

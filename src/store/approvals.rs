//! Approvals parked while nobody was here.

use super::*;

const PENDING: &str = "SELECT id, ts, session_id, tool, args, summary, detail, risk, tainted, origin, status, result FROM approvals WHERE status='new'";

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
    /// A name for what the card says now. A yes carries it, so that it counts for the card that was
    /// on the screen and no other.
    pub card: String,
}

impl ParkedApproval {
    pub(super) fn name_card(&mut self) {
        let said = serde_json::json!([self.tool, self.risk, self.tainted, self.summary, self.detail]).to_string();
        self.card = crate::util::sha256_hex(said.as_bytes())[..32].to_string();
    }
}


impl Store {

    // ---------- approvals parked for later ----------

    #[allow(clippy::too_many_arguments)]
    pub fn park_approval(&self, session_id: &str, tool: &str, args: &str, summary: &str, detail: &str, risk: &str, tainted: bool, origin: &str) -> Result<i64> {
        Ok(self.park_approval_once(session_id, tool, args, summary, detail, risk, tainted, origin)?.0)
    }

    /// [`Store::park_approval`], saying whether the request is a new one.
    #[allow(clippy::too_many_arguments)]
    pub(crate) fn park_approval_once(&self, session_id: &str, tool: &str, args: &str, summary: &str, detail: &str, risk: &str, tainted: bool, origin: &str) -> Result<(i64, bool)> {
        // The same request from the same piece of work is kept once: one conversation, or the runs of
        // one job. Another conversation has its own folder and may hold outside content, and a card
        // that reads differently is another question. Compared after opening, because the stored
        // text is encrypted with a fresh nonce.
        let same = |row: &ParkedApproval| row.tool == tool && row.origin == origin && row.tainted == tainted && row.risk == risk && row.args == args && row.detail == detail;
        for row in self.approval_rows(&format!("{PENDING} AND tool=?1 AND origin=?2 ORDER BY id"), &[&tool, &origin]).unwrap_or_default().into_iter().filter(same) {
            if row.session_id == session_id || self.same_job(&row.session_id, session_id)? {
                return Ok((row.id, false));
            }
        }
        let db = self.db();
        db.execute(
            "INSERT INTO approvals(ts, session_id, tool, args, summary, detail, risk, tainted, origin) VALUES (?,?,?,?,?,?,?,?,?)",
            params![now_ts(), session_id, tool, self.seal_text(args)?, self.seal_text(summary)?, self.seal_text(detail)?, risk, tainted as i64, origin],
        )?;
        Ok((db.last_insert_rowid(), true))
    }


    pub fn pending_approvals(&self) -> Result<Vec<ParkedApproval>> {
        self.approval_rows(&format!("{PENDING} ORDER BY id DESC LIMIT 50"), &[])
    }


    /// Whether something from this conversation still waits for the owner, however many others do.
    pub(crate) fn waits_for_approval(&self, session_id: &str) -> Result<bool> {
        Ok(self.read().query_row("SELECT EXISTS(SELECT 1 FROM approvals WHERE session_id=? AND status IN ('new','running'))", [session_id], |r| r.get(0))?)
    }


    /// Take a waiting request for execution. Exactly one caller gets `true`, however many ask at the
    /// same moment: the change from "new" to "running" is a single statement that only succeeds while
    /// the request is still new.
    pub fn claim_approval(&self, id: i64) -> Result<bool> {
        Ok(self.db().execute("UPDATE approvals SET status='running' WHERE id=? AND status='new'", [id])? == 1)
    }


    #[cfg(test)]
    pub(crate) fn set_approval_ts(&self, id: i64, ts: i64) {
        self.db().execute("UPDATE approvals SET ts=? WHERE id=?", params![ts, id]).unwrap();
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
        let db = self.db();
        let interrupted = db.execute(&sql, rusqlite::params_from_iter(skip))?;
        Self::settle_waiting_suggestions(&db)?;
        Ok(interrupted)
    }


    /// Dismiss a waiting request. Like [`Store::claim_approval`], exactly one caller wins and only
    /// while the request is still new: one that is running or already answered is left as it is.
    pub fn dismiss_approval(&self, id: i64) -> Result<bool> {
        let db = self.db();
        let dismissed = db.execute("UPDATE approvals SET status='dismissed' WHERE id=? AND status='new'", [id])? == 1;
        Self::settle_waiting_suggestions(&db)?;
        Ok(dismissed)
    }


    /// Whether two conversations are runs of the same scheduled job.
    fn same_job(&self, a: &str, b: &str) -> Result<bool> {
        Ok(self.read().query_row(
            "SELECT EXISTS(SELECT 1 FROM job_runs a JOIN job_runs b ON a.schedule_id=b.schedule_id WHERE a.session_id=? AND b.session_id=?)",
            [a, b],
            |r| r.get(0),
        )?)
    }


    /// Put a claimed request back to waiting with a new card, when what it would do has changed.
    pub fn ask_again(&self, id: i64, risk: &str, summary: &str, detail: &str) -> Result<bool> {
        let (summary, detail) = (self.seal_text(summary)?, self.seal_text(detail)?);
        Ok(self.db().execute("UPDATE approvals SET status='new', risk=?, summary=?, detail=?, result=NULL WHERE id=? AND status='running'", params![risk, summary, detail, id])? == 1)
    }


    /// Put a claimed request back to waiting, with `reason` in its result, when nothing ran.
    pub fn requeue_approval(&self, id: i64, reason: &str) -> Result<bool> {
        Ok(self.db().execute("UPDATE approvals SET status='new', result=? WHERE id=? AND status='running'", params![reason, id])? == 1)
    }


    pub fn get_approval(&self, id: i64) -> Option<ParkedApproval> {
        self.approval_rows("SELECT id, ts, session_id, tool, args, summary, detail, risk, tainted, origin, status, result FROM approvals WHERE id=?", &[&id]).ok()?.pop()
    }


    pub fn resolve_approval(&self, id: i64, status: &str, result: Option<&str>) -> Result<()> {
        // The action has already run or been refused: the status is always written. A result that
        // cannot be sealed is replaced by a note, never stored as plain text.
        let result = result.map(|text| self.seal_text(text).unwrap_or_else(|_| super::AUDIT_TEXT_NOT_SAVED.to_string()));
        let db = self.db();
        db.execute("UPDATE approvals SET status=?, result=? WHERE id=?", params![status, result, id])?;
        Self::settle_waiting_suggestions(&db)
    }
}

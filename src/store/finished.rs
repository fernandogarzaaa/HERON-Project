//! Finished jobs (schema format 16): which runs did real work and ended well. Only that is kept, never
//! what was said, so deleting a conversation takes its title along and leaves the count.

use super::*;

/// Conversations nobody asked for: what Heron starts by itself, and a team bot's own notes.
const NOT_JOBS: &[&str] = &["proactive", "organism", "team"];

/// A conversation with finished work in it.
#[derive(Debug, Clone, PartialEq, serde::Serialize)]
pub struct FinishedJob {
    pub session_id: String,
    pub title: String,
    pub agent: String,
    pub at: i64,
}

pub(super) fn to_v16(conn: &Connection) -> Result<()> {
    conn.execute_batch(
        "CREATE TABLE IF NOT EXISTS finished_jobs(
            run_id TEXT PRIMARY KEY,
            session_id TEXT,
            agent TEXT NOT NULL,
            ts INTEGER NOT NULL
         );
         CREATE INDEX IF NOT EXISTS idx_finished_jobs_session ON finished_jobs(session_id, ts);",
    )?;
    Ok(())
}

impl Store {
    /// Count a run as a finished job of `agent`. A run counts once. True when it was counted now.
    pub fn finish_job(&self, run_id: &str, session_id: &str, agent: &str) -> Result<bool> {
        if self.session_origin(session_id).is_none_or(|o| NOT_JOBS.contains(&o.as_str())) {
            return Ok(false);
        }
        let new = self.db().execute("INSERT OR IGNORE INTO finished_jobs(run_id, session_id, agent, ts) VALUES (?,?,?,?)", params![run_id, session_id, agent, now_ts()])?;
        Ok(new == 1)
    }

    /// Whether this run was counted as a finished job, by [`Store::finish_job`]'s rules.
    pub fn is_finished_job(&self, run_id: &str) -> bool {
        self.read().query_row("SELECT 1 FROM finished_jobs WHERE run_id=?", [run_id], |_| Ok(())).is_ok()
    }

    /// How many jobs each agent finished.
    pub fn finished_by_agent(&self) -> Result<std::collections::BTreeMap<String, i64>> {
        self.finished_since(0)
    }

    /// How many jobs each agent finished since `ts`.
    pub fn finished_since(&self, ts: i64) -> Result<std::collections::BTreeMap<String, i64>> {
        let db = self.read();
        let mut st = db.prepare("SELECT agent, COUNT(*) FROM finished_jobs WHERE ts>=? GROUP BY agent")?;
        let counts = st.query_map([ts], |r| Ok((r.get(0)?, r.get(1)?)))?.collect::<rusqlite::Result<_>>()?;
        Ok(counts)
    }

    /// Who finished a job when, from `from` up to but not including `to`, oldest first.
    pub fn finished_between(&self, from: i64, to: i64) -> Result<Vec<(String, i64)>> {
        let db = self.read();
        let mut st = db.prepare("SELECT agent, ts FROM finished_jobs WHERE ts>=? AND ts<? ORDER BY ts, rowid")?;
        let rows = st.query_map(params![from, to], |r| Ok((r.get(0)?, r.get(1)?)))?.collect::<rusqlite::Result<_>>()?;
        Ok(rows)
    }

    /// The conversations that finished work last, each once, with who finished it.
    pub fn finished_jobs(&self, limit: usize) -> Result<Vec<FinishedJob>> {
        let db = self.read();
        // With one MAX, SQLite takes the other columns from the row that holds it.
        let mut st = db.prepare(
            "SELECT f.session_id, s.title, f.agent, MAX(f.ts) FROM finished_jobs f JOIN sessions s ON s.id=f.session_id
             GROUP BY f.session_id ORDER BY MAX(f.ts) DESC, MAX(f.rowid) DESC LIMIT ?",
        )?;
        let mut jobs: Vec<FinishedJob> = st.query_map([limit as i64], |r| Ok(FinishedJob { session_id: r.get(0)?, title: r.get(1)?, agent: r.get(2)?, at: r.get(3)? }))?.collect::<rusqlite::Result<_>>()?;
        for job in &mut jobs {
            job.title = self.try_open_text(&job.title)?;
        }
        Ok(jobs)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_job_counts_once_and_a_deleted_conversation_leaves_only_the_count() {
        let s = Store::in_memory().unwrap();
        let menu = s.create_session("Fix the menu", "user").unwrap();
        let own = s.create_session("An idea", "proactive").unwrap();
        for (run, sid, agent) in [("r1", &menu, "willow"), ("r1", &menu, "willow"), ("r2", &menu, "willow"), ("r3", &own, "heron")] {
            s.finish_job(run, sid, agent).unwrap();
        }
        assert!(!s.finish_job("r1", &menu, "willow").unwrap() && !s.finish_job("r9", &own, "heron").unwrap());
        assert_eq!((s.finished_since(0).unwrap()["willow"], s.finished_since(now_ts() + 60).unwrap().len()), (2, 0));
        assert_eq!(s.finished_by_agent().unwrap().into_iter().collect::<Vec<_>>(), [("willow".to_string(), 2)]);
        let jobs = s.finished_jobs(10).unwrap();
        assert_eq!(jobs.iter().map(|j| (j.title.as_str(), j.agent.as_str())).collect::<Vec<_>>(), [("Fix the menu", "willow")]);
        s.delete_session(&menu).unwrap();
        assert!(s.finished_jobs(10).unwrap().is_empty());
        assert_eq!(s.finished_by_agent().unwrap()["willow"], 2);
        let left: i64 = s.db().query_row("SELECT COUNT(*) FROM finished_jobs WHERE session_id IS NOT NULL", [], |r| r.get(0)).unwrap();
        assert_eq!(left, 0);
    }
}

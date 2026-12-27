//! Schedules, hooks, automations, and job runs.

use super::*;

#[derive(Debug, Clone, Serialize)]
pub struct Schedule {
    pub id: i64,
    pub name: String,
    /// Cron expression for recurring jobs; empty for one-shot jobs.
    pub cron: String,
    pub prompt: String,
    pub enabled: bool,
    pub next_run: Option<i64>,
    pub last_run: Option<i64>,
    pub last_result: Option<String>,
    /// Permission rules granted to this job by the user (one per line). Empty = default unattended mode.
    pub allow: String,
    /// Only tell the user when something needs their attention.
    pub quiet: bool,
    /// Tokens the most recent run used.
    pub last_tokens: i64,
    /// The steps of an automation (JSON), or empty when the job is a plain request to the agent.
    pub workflow: String,
}

/// Under this and a job's id: a phone paused it.
const PHONE_PAUSED: &str = "phone_paused:";
/// These marks in `kv`. A restore drops them: it switches jobs off, and a phone must not switch those on.
pub(crate) const PHONE_PAUSED_JOBS: &str = "k GLOB 'phone_paused:*'";

fn phone_paused(id: i64) -> String {
    format!("{PHONE_PAUSED}{id}")
}

/// The id of the job just added. SQLite may give it the number of a job that was deleted, so a hook left
/// from that one goes.
fn new_schedule_id(db: &rusqlite::Connection) -> Result<i64> {
    let id = db.last_insert_rowid();
    drop_hooks_of(db, id)?;
    Ok(id)
}

/// Delete the webhooks that start this job.
fn drop_hooks_of(db: &rusqlite::Connection, job: i64) -> rusqlite::Result<()> {
    let names = db.prepare("SELECT k FROM kv WHERE k GLOB 'hook:*:job' AND v=?")?.query_map([job.to_string()], |r| r.get::<_, String>(0))?.collect::<rusqlite::Result<Vec<_>>>()?;
    for name in names.iter().filter_map(|k| k.strip_suffix("job")) {
        db.execute("DELETE FROM kv WHERE substr(k, 1, length(?1))=?1", [name])?;
    }
    Ok(())
}

impl Store {

    // ---------- schedules ----------

    /// A job that runs when something happens (a file changes, an email arrives) rather than at a time.
    pub fn add_trigger(&self, name: &str, trigger: &str, prompt: &str, allow: &str) -> Result<i64> {
        let db = self.db();
        db.execute("INSERT INTO schedules(name, cron, prompt, next_run, created_at, allow) VALUES (?,?,?,NULL,?,?)", params![name, trigger, prompt, now_ts(), allow])?;
        new_schedule_id(&db)
    }


    /// An event trigger saved in one insert, off, with its steps in place (see [`Store::add_automation_off`]).
    pub fn add_trigger_off(&self, name: &str, trigger: &str, prompt: &str, workflow_json: &str, allow: &str) -> Result<i64> {
        let db = self.db();
        db.execute("INSERT INTO schedules(name, cron, prompt, next_run, created_at, allow, workflow, enabled) VALUES (?,?,?,NULL,?,?,?,0)", params![name, trigger, prompt, now_ts(), allow, workflow_json])?;
        new_schedule_id(&db)
    }


    pub fn triggers(&self) -> Result<Vec<Schedule>> {
        let db = self.read();
        let mut st = db.prepare(&format!("SELECT {SCHED_COLS} FROM schedules WHERE enabled=1 AND cron LIKE '@%' ORDER BY id"))?;
        let v = st.query_map([], row_to_schedule)?.collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }


    /// An automation saved in one insert, off, with its steps in place. Made in two steps, a tick
    /// or a trigger could meet an enabled job with no steps, or one that is not yet off.
    pub fn add_automation_off(&self, name: &str, cron: &str, next_run: Option<i64>, workflow_json: &str, allow: &str) -> Result<i64> {
        let db = self.db();
        db.execute(
            "INSERT INTO schedules(name, cron, prompt, next_run, created_at, allow, workflow, enabled) VALUES (?,?,'automation',?,?,?,?,0)",
            params![name, cron, next_run, now_ts(), allow, workflow_json],
        )?;
        new_schedule_id(&db)
    }


    /// For the last step of adding a job: when it failed, the half-made job goes again, so none is left
    /// that would run without its steps or settings.
    pub fn finish_or_remove_schedule(&self, id: i64, last_step: Result<()>) -> Result<()> {
        if last_step.is_err() {
            self.remove_schedule(id)?;
        }
        last_step
    }


    pub fn set_schedule_workflow(&self, id: i64, workflow_json: &str) -> Result<()> {
        self.db().execute("UPDATE schedules SET workflow=? WHERE id=?", params![workflow_json, id])?;
        Ok(())
    }


    pub fn set_schedule_allow(&self, id: i64, allow: &str) -> Result<bool> {
        Ok(self.db().execute("UPDATE schedules SET allow=? WHERE id=?", params![allow, id])? > 0)
    }


    pub fn get_schedule(&self, id: i64) -> Option<Schedule> {
        self.read().query_row(&format!("SELECT {SCHED_COLS} FROM schedules WHERE id=?"), [id], row_to_schedule).ok()
    }


    /// Keep the record of an automation run (the last 30 per automation).
    pub fn add_run(&self, schedule_id: i64, status: &str, tokens: u64, record_json: &str) -> Result<()> {
        let db = self.db();
        db.execute("INSERT INTO runs(schedule_id, ts, status, tokens, record) VALUES (?,?,?,?,?)", params![schedule_id, now_ts(), status, tokens as i64, record_json])?;
        db.execute("DELETE FROM runs WHERE schedule_id=?1 AND id NOT IN (SELECT id FROM runs WHERE schedule_id=?1 ORDER BY id DESC LIMIT 30)", [schedule_id])?;
        Ok(())
    }


    /// (when, status, tokens, record JSON), newest first.
    pub fn list_runs(&self, schedule_id: i64, limit: usize) -> Result<Vec<(i64, String, i64, String)>> {
        let db = self.read();
        let mut st = db.prepare("SELECT ts, status, tokens, record FROM runs WHERE schedule_id=? ORDER BY id DESC LIMIT ?")?;
        let v = st.query_map(params![schedule_id, limit as i64], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)))?.collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }


    pub fn set_schedule_quiet(&self, id: i64, quiet: bool) -> Result<()> {
        self.db().execute("UPDATE schedules SET quiet=? WHERE id=?", params![quiet as i64, id])?;
        Ok(())
    }


    /// Pause or resume a job without deleting it. A paused job is not due.
    /// Resume leaves its next time as it was, so an overdue job can run again. An imported recipe is
    /// the exception: it was never run by its owner yet, so one that sat off past its time waits for
    /// its next time instead of running the moment it is switched on.
    pub fn set_schedule_enabled(&self, id: i64, enabled: bool) -> Result<bool> {
        let db = self.db();
        if enabled {
            let row: Option<(String, Option<i64>, String)> = db.query_row("SELECT cron, next_run, workflow FROM schedules WHERE id=?", [id], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?))).optional()?;
            if let Some((cron, Some(due), workflow)) = row {
                let now = now_ts();
                if due <= now && crate::job_opts::JobOpts::from_stored(&workflow).imported {
                    if let Some(next) = crate::schedule::next_run(&cron, chrono::Local::now()) {
                        db.execute("UPDATE schedules SET next_run=? WHERE id=?", params![next, id])?;
                    }
                }
            }
        }
        // Whatever a phone paused before, this choice at the Mac now stands.
        db.execute("DELETE FROM kv WHERE k=?", [phone_paused(id)])?;
        Ok(db.execute("UPDATE schedules SET enabled=? WHERE id=?", params![enabled as i64, id])? > 0)
    }


    /// Switch a job off from a phone, and remember that a phone did. False when it is off already or gone.
    pub fn pause_from_phone(&self, id: i64) -> Result<bool> {
        let mut db = self.db();
        let tx = db.transaction()?;
        if tx.execute("UPDATE schedules SET enabled=0 WHERE id=? AND enabled=1", [id])? != 1 {
            return Ok(false);
        }
        tx.execute("INSERT INTO kv(k,v) VALUES (?,'1') ON CONFLICT(k) DO UPDATE SET v=excluded.v", [phone_paused(id)])?;
        tx.commit()?;
        Ok(true)
    }


    /// Switch on a job that a phone paused. One switched off at the Mac stays off, and the answer is false.
    /// A repeating job goes on at its next time: what it missed meanwhile is not made up for.
    pub fn resume_from_phone(&self, id: i64) -> Result<bool> {
        let mut db = self.db();
        let tx = db.transaction()?;
        if tx.execute("DELETE FROM kv WHERE k=?", [phone_paused(id)])? != 1 {
            return Ok(false);
        }
        let cron: Option<String> = tx.query_row("SELECT cron FROM schedules WHERE id=? AND enabled=0", [id], |r| r.get(0)).optional()?;
        let Some(cron) = cron else { return Ok(false) };
        if let Some(next) = crate::schedule::next_run(&cron, chrono::Local::now()) {
            tx.execute("UPDATE schedules SET next_run=? WHERE id=?", params![next, id])?;
        }
        tx.execute("UPDATE schedules SET enabled=1 WHERE id=?", [id])?;
        tx.commit()?;
        Ok(true)
    }


    /// The jobs a phone paused and nobody switched on since.
    pub fn paused_from_phone(&self) -> Result<std::collections::HashSet<i64>> {
        Ok(self.kv_with_prefix(PHONE_PAUSED)?.iter().filter_map(|(k, _)| k[PHONE_PAUSED.len()..].parse().ok()).collect())
    }


    /// The scheduled runs under way, each with its schedule and, once it has one, its conversation.
    pub fn running_jobs(&self) -> Result<Vec<(i64, Option<String>)>> {
        let db = self.read();
        let mut st = db.prepare("SELECT schedule_id, session_id FROM job_runs WHERE status='running' ORDER BY id")?;
        let v = st.query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?.collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }


    pub fn record_schedule_run(&self, id: i64, result: &str, tokens: u64) -> Result<()> {
        self.db().execute("UPDATE schedules SET last_result=?, last_tokens=?, last_run=? WHERE id=?", params![result, tokens as i64, now_ts(), id])?;
        Ok(())
    }



    pub fn add_schedule(&self, name: &str, cron: &str, prompt: &str, next_run: i64, allow: &str) -> Result<i64> {
        let db = self.db();
        db.execute("INSERT INTO schedules(name, cron, prompt, next_run, created_at, allow) VALUES (?,?,?,?,?,?)", params![name, cron, prompt, next_run, now_ts(), allow])?;
        new_schedule_id(&db)
    }

    /// A timed job saved in one insert, off. Made in two steps, a tick could meet it enabled.
    pub fn add_schedule_off(&self, name: &str, cron: &str, prompt: &str, next_run: i64, allow: &str) -> Result<i64> {
        let db = self.db();
        db.execute(
            "INSERT INTO schedules(name, cron, prompt, next_run, created_at, allow, enabled) VALUES (?,?,?,?,?,?,0)",
            params![name, cron, prompt, next_run, now_ts(), allow],
        )?;
        new_schedule_id(&db)
    }

    /// Insert a disabled job and remember its id under `mark`, in one transaction, so a crash
    /// cannot leave an enabled job or a confirm that cannot find the job it already made.
    pub fn add_schedule_off_marked(&self, name: &str, cron: &str, prompt: &str, next_run: i64, allow: &str, mark: &str) -> Result<i64> {
        let mut db = self.db();
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        if let Ok(existing) = tx.query_row("SELECT v FROM kv WHERE k=?", [mark], |r| r.get::<_, String>(0)) {
            if let Ok(id) = existing.parse::<i64>() {
                if tx.query_row("SELECT 1 FROM schedules WHERE id=?", [id], |_| Ok(())).optional()?.is_some() {
                    tx.commit()?;
                    return Ok(id);
                }
            }
        }
        tx.execute(
            "INSERT INTO schedules(name, cron, prompt, next_run, created_at, allow, enabled) VALUES (?,?,?,?,?,?,0)",
            params![name, cron, prompt, next_run, now_ts(), allow],
        )?;
        let id = new_schedule_id(&tx)?;
        tx.execute("INSERT INTO kv(k,v) VALUES (?,?) ON CONFLICT(k) DO UPDATE SET v=excluded.v", params![mark, id.to_string()])?;
        tx.commit()?;
        Ok(id)
    }


    pub fn list_schedules(&self) -> Result<Vec<Schedule>> {
        let db = self.read();
        let mut st = db.prepare(&format!("SELECT {SCHED_COLS} FROM schedules ORDER BY enabled DESC, next_run"))?;
        let v = st.query_map([], row_to_schedule)?.collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }


    pub fn due_schedules(&self, now: i64) -> Result<Vec<Schedule>> {
        let db = self.read();
        let mut st = db.prepare(&format!("SELECT {SCHED_COLS} FROM schedules WHERE enabled=1 AND next_run IS NOT NULL AND next_run<=? ORDER BY next_run"))?;
        let v = st.query_map([now], row_to_schedule)?.collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }


    /// Advance a schedule *before* running it so a crash can never cause a re-run loop.
    pub fn advance_schedule(&self, id: i64, next_run: Option<i64>) -> Result<()> {
        self.db().execute(
            "UPDATE schedules SET last_run=?, next_run=?, enabled=CASE WHEN ?2 IS NULL THEN 0 ELSE enabled END WHERE id=?",
            params![now_ts(), next_run, id],
        )?;
        Ok(())
    }


    /// Take a due job for running. In one transaction the schedule moves on to its next time and a
    /// "running" record is written, and only if the job is still due at the time that was seen. So
    /// two schedulers looking at the same moment cannot both run it, a crash cannot make it fire in a
    /// loop, and a run that is cut short leaves a record behind instead of vanishing.
    /// Returns the run's id, or None if someone else took the job first.
    pub fn claim_due_job(&self, job: &Schedule, next_run: Option<i64>) -> Result<Option<i64>> {
        let mut db = self.db();
        let tx = db.transaction()?;
        let taken = tx.execute(
            "UPDATE schedules SET last_run=?1, next_run=?2, enabled=CASE WHEN ?2 IS NULL THEN 0 ELSE enabled END WHERE id=?3 AND enabled=1 AND next_run IS ?4",
            params![now_ts(), next_run, job.id, job.next_run],
        )?;
        if taken != 1 {
            return Ok(None);
        }
        let id = Self::insert_job_run(&tx, job.id, &job.name, job.next_run.unwrap_or(0))?;
        tx.commit()?;
        Ok(Some(id))
    }


    /// A "running" record for a run nobody claimed ("Run now", a trigger, a hook), so that every
    /// scheduled run has a row to link its conversation to. Errors when the schedule is gone.
    pub fn start_job_run(&self, schedule_id: i64) -> Result<i64> {
        let mut db = self.db();
        let tx = db.transaction()?;
        let name: String = tx.query_row("SELECT name FROM schedules WHERE id=?", [schedule_id], |r| r.get(0))?;
        let id = Self::insert_job_run(&tx, schedule_id, &name, now_ts())?;
        tx.commit()?;
        Ok(id)
    }


    /// Records the conversation a run wrote to.
    pub fn link_job_run(&self, run_id: i64, session_id: &str) -> Result<()> {
        self.db().execute("UPDATE job_runs SET session_id=? WHERE id=?", params![session_id, run_id])?;
        Ok(())
    }


    /// One schedule's recent runs from `job_runs`, newest first: (started, finished, status, note, conversation).
    #[allow(clippy::type_complexity)]
    pub fn schedule_job_runs(&self, schedule_id: i64, limit: usize) -> Result<Vec<(i64, Option<i64>, String, String, Option<String>)>> {
        let db = self.read();
        let mut st = db.prepare(
            "SELECT j.started_at, j.finished_at, j.status, j.note, CASE WHEN s.id IS NULL THEN NULL ELSE j.session_id END
             FROM job_runs j LEFT JOIN sessions s ON s.id = j.session_id WHERE j.schedule_id=? ORDER BY j.id DESC LIMIT ?",
        )?;
        let v = st.query_map(params![schedule_id, limit as i64], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?)))?.collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }


    /// Jobs still marked running that started before `started_before` (unix seconds).
    pub fn running_jobs_started_before(&self, started_before: i64) -> Result<Vec<(i64, String)>> {
        let db = self.read();
        let mut st = db.prepare("SELECT id, name FROM job_runs WHERE status='running' AND started_at<? ORDER BY id")?;
        let v = st.query_map([started_before], |r| Ok((r.get(0)?, r.get(1)?)))?.collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }


    #[cfg(test)]
    pub fn backdate_job_run(&self, id: i64, started_at: i64) -> Result<()> {
        self.db().execute("UPDATE job_runs SET started_at=? WHERE id=?", params![started_at, id])?;
        Ok(())
    }


    pub fn finish_job_run(&self, run_id: i64, status: &str, note: &str) -> Result<()> {
        self.db().execute("UPDATE job_runs SET status=?, note=?, finished_at=? WHERE id=? AND status='running'", params![status, note, now_ts(), run_id])?;
        self.db().execute("DELETE FROM kv WHERE k='job_proc:' || ?", [run_id])?;
        Ok(())
    }


    /// Runs that were under way when Heron last stopped. Whether they finished is not known, so they are
    /// marked that way and returned (schedule id, job name) for the user to be told. They are not repeated.
    /// A run whose process is still `alive` is left alone.
    pub fn recover_interrupted_jobs(&self, notice: &str, alive: impl Fn(&str) -> bool) -> Result<Vec<(i64, String)>> {
        let mut db = self.db();
        // One transaction: a run is never marked without its notice being written, so stopping
        // half-way cannot leave an interrupted run that nobody is told about.
        let tx = db.transaction()?;
        let running: Vec<(i64, i64, String, Option<String>)> = {
            let mut st = tx.prepare("SELECT j.id, j.schedule_id, j.name, kv.v FROM job_runs j LEFT JOIN kv ON kv.k='job_proc:' || j.id WHERE j.status='running' ORDER BY j.id")?;
            let rows = st.query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)))?.collect::<rusqlite::Result<_>>()?;
            rows
        };
        let now = now_ts();
        let mut found = vec![];
        for (id, schedule, name, proc) in running {
            if proc.is_some_and(|p| alive(&p)) {
                continue;
            }
            tx.execute("UPDATE job_runs SET status='unknown', finished_at=?, note='Heron stopped while this was running' WHERE id=?", params![now, id])?;
            tx.execute("DELETE FROM kv WHERE k='job_proc:' || ?", [id])?;
            found.push((schedule, name));
        }
        for (_, name) in &found {
            tx.execute("INSERT INTO inbox(ts, title, body) VALUES (?,?,?)", params![now, name, notice])?;
        }
        tx.commit()?;
        Ok(found)
    }


    /// Recent runs of scheduled jobs, newest first: (job name, due, started, finished, status, note).
    #[allow(clippy::type_complexity)]
    pub fn job_runs(&self, limit: usize) -> Result<Vec<(String, i64, i64, Option<i64>, String, String)>> {
        let db = self.read();
        let mut st = db.prepare("SELECT name, due_at, started_at, finished_at, status, note FROM job_runs ORDER BY id DESC LIMIT ?")?;
        let v = st.query_map([limit as i64], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?, r.get(5)?)))?.collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }


    pub fn set_schedule_result(&self, id: i64, result: &str) -> Result<()> {
        self.db().execute("UPDATE schedules SET last_result=? WHERE id=?", params![result, id])?;
        Ok(())
    }


    /// The webhooks, as `(name, job)`.
    pub fn hooks(&self) -> Result<Vec<(String, i64)>> {
        let all = self.kv_with_prefix("hook:")?;
        Ok(all.iter().filter_map(|(k, v)| Some((k.strip_prefix("hook:")?.strip_suffix(":job")?.to_string(), v.parse().ok()?))).collect())
    }


    /// False when there is no such hook.
    pub fn remove_hook(&self, name: &str) -> Result<bool> {
        Ok(self.db().execute("DELETE FROM kv WHERE k GLOB 'hook:*' AND substr(k, 1, length(?1))=?1", [format!("hook:{name}:")])? > 0)
    }


    pub fn remove_schedule(&self, id: i64) -> Result<bool> {
        let mut db = self.db();
        let tx = db.transaction()?;
        let removed = self.remove_schedule_in(&tx, id)?;
        crate::changes::row_deleted(&tx, crate::store::RowTable::Schedules, id)?;
        tx.commit()?;
        Ok(removed)
    }

    /// Delete the job and everything that belongs to it, except what the undo list holds about it.
    pub(super) fn remove_schedule_in(&self, tx: &rusqlite::Transaction, id: i64) -> Result<bool> {
        tx.execute("DELETE FROM runs WHERE schedule_id=?", [id])?;
        // The next job made may get this id.
        tx.execute("DELETE FROM kv WHERE k=?", [phone_paused(id)])?;
        let ready = tx.prepare("SELECT e.id FROM trigger_receipts r JOIN executions e ON e.id=r.execution_id WHERE r.trigger_id=? AND e.phase='ready'")?.query_map([id], |r| r.get::<_, String>(0))?.collect::<rusqlite::Result<Vec<_>>>()?;
        for execution in ready { self.cancel_execution_in(tx, &execution)?; }
        tx.execute("DELETE FROM trigger_receipts WHERE trigger_id=?", [id])?;
        drop_hooks_of(tx, id)?;
        // Ids are used again, so what a page watch remembered must not outlive it.
        tx.execute("DELETE FROM kv WHERE k=?", [crate::page_watch::state::key(id)])?;
        // A later job can get this number, and would show these runs as its own. They stay in the list of
        // what ran, but belong to no job.
        tx.execute("UPDATE job_runs SET schedule_id=-id WHERE schedule_id=?", [id])?;
        Ok(tx.execute("DELETE FROM schedules WHERE id=?", [id])? > 0)
    }
}

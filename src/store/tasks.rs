//! Tasks.

use super::*;

/// The highest number a deleted task had. No other task gets it: a plan that is still being written
/// for the deleted one would land on the other.
const MAX_DELETED_ID: &str = "tasks_max_deleted_id";
const NEXT_ID: &str = "1 + MAX((SELECT COALESCE(MAX(id), 0) FROM tasks), (SELECT COALESCE(MAX(CAST(v AS INTEGER)), 0) FROM kv WHERE k=?))";

#[derive(Debug, Clone, Serialize)]
pub struct Task {
    pub id: i64,
    pub title: String,
    pub notes: String,
    pub status: String,
    pub priority: i64,
    pub due: Option<String>,
    pub created_at: i64,
    /// When it was last finished. Kept when it is opened again.
    pub done_at: Option<i64>,
    /// Who is doing it: "user" or "heron".
    pub owner: String,
    /// Its words may come from outside content, and the owner has not written or confirmed them. They
    /// are data to a model: never in its instructions, and reading them marks the conversation.
    pub outside: bool,
    pub slack_source: bool,
}

/// In the KV store, so that it needs no new data format.
fn slack_key(id: i64) -> String {
    format!("task-slack:{id}")
}

fn outside_key(id: i64) -> String {
    format!("task-outside:{id}")
}

/// A title is one line: a line break would let it pose as something else wherever tasks are listed.
fn one_line(title: &str) -> String {
    let title: String = crate::hidden_text::strip(title).0.chars().map(|c| if c.is_control() || matches!(c, '\u{2028}' | '\u{2029}') { ' ' } else { c }).collect();
    title.split_whitespace().collect::<Vec<_>>().join(" ")
}


impl Store {

    // ---------- tasks ----------

    pub fn add_task(&self, title: &str, notes: &str, priority: i64, due: Option<&str>) -> Result<i64> {
        self.add_task_from(title, notes, priority, due, false)
    }


    /// `outside`: outside content may have worded it.
    pub fn add_task_from(&self, title: &str, notes: &str, priority: i64, due: Option<&str>, outside: bool) -> Result<i64> {
        self.insert_task(title, notes, priority, due, outside, None)
    }

    pub(crate) fn add_slack_task(&self, title: &str, link: &str) -> Result<i64> {
        self.insert_task(title, "", 2, None, true, Some(&self.seal_text(link)?))
    }

    pub(crate) fn slack_task_source(&self, id: i64) -> Result<Option<String>> {
        let link: Option<String> = self.read().query_row(
            "SELECT v FROM kv WHERE k=? AND EXISTS(SELECT 1 FROM tasks WHERE id=?)",
            params![slack_key(id), id], |r| r.get(0),
        ).optional()?;
        link.map(|v| self.try_open_text(&v)).transpose()
    }

    fn insert_task(&self, title: &str, notes: &str, priority: i64, due: Option<&str>, outside: bool, slack: Option<&str>) -> Result<i64> {
        let mut db = self.db();
        let tx = db.transaction()?;
        tx.execute(&format!("INSERT INTO tasks(id, title, notes, priority, due, created_at) VALUES ({NEXT_ID},?,?,?,?,?)"), params![MAX_DELETED_ID, one_line(title), notes, priority, due, now_ts()])?;
        let id = tx.last_insert_rowid();
        Self::mark_task(&tx, id, outside)?;
        if let Some(link) = slack {
            Self::kv_set_in(&tx, &slack_key(id), link)?;
        }
        tx.commit()?;
        Ok(id)
    }


    pub(super) fn task_marked(db: &Connection, id: i64) -> Result<bool> {
        Ok(db.query_row("SELECT EXISTS(SELECT 1 FROM kv WHERE k=?)", [outside_key(id)], |r| r.get(0))?)
    }


    pub(super) fn mark_task(db: &Connection, id: i64, outside: bool) -> Result<()> {
        if outside {
            db.execute("INSERT OR REPLACE INTO kv(k,v) VALUES (?,'1')", [outside_key(id)])?;
        } else {
            db.execute("DELETE FROM kv WHERE k=?", [outside_key(id)])?;
        }
        Ok(())
    }


    pub fn task_title(&self, id: i64) -> Option<String> {
        self.read().query_row("SELECT title FROM tasks WHERE id=?", [id], |r| r.get(0)).optional().ok().flatten()
    }


    /// Say whether a task's words may come from outside content. The owner's own edit ends that.
    pub fn set_task_outside(&self, id: i64, outside: bool) -> Result<()> {
        Self::mark_task(&self.db(), id, outside)
    }


    pub fn list_tasks(&self, status: Option<&str>) -> Result<Vec<Task>> {
        let db = self.read();
        let mut st = db.prepare(
            "SELECT id, title, notes, status, priority, due, created_at, owner, EXISTS(SELECT 1 FROM kv WHERE k='task-outside:' || tasks.id), done_at, EXISTS(SELECT 1 FROM kv WHERE k='task-slack:' || tasks.id) FROM tasks WHERE (?1 IS NULL OR status=?1)
             ORDER BY status='done', priority, COALESCE(due,'9999'), id",
        )?;
        let v = st
            .query_map(params![status], |r| Ok(Task { id: r.get(0)?, title: r.get(1)?, notes: r.get(2)?, status: r.get(3)?, priority: r.get(4)?, due: r.get(5)?, created_at: r.get(6)?, owner: r.get(7)?, outside: r.get(8)?, done_at: r.get(9)?, slack_source: r.get(10)? }))?
            .collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }


    pub fn update_task(&self, id: i64, title: Option<&str>, notes: Option<&str>, status: Option<&str>, priority: Option<i64>, due: Option<&str>) -> Result<bool> {
        let db = self.db();
        let n = db.execute(
            "UPDATE tasks SET title=COALESCE(?2,title), notes=COALESCE(?3,notes), status=COALESCE(?4,status),
             priority=COALESCE(?5,priority), due=CASE WHEN ?6 IS NULL THEN due ELSE NULLIF(?6,'') END,
             done_at=CASE WHEN ?4='done' THEN ?7 WHEN ?4 IS NULL THEN done_at END WHERE id=?1",
            params![id, title.map(one_line), notes, status, priority, due, now_ts()],
        )?;
        Ok(n > 0)
    }


    /// Deletes a task and its finished work plans. `None` when there is no such task, otherwise how many
    /// plans went with it. Refused (`TaskBusy`) while a plan is live or a trigger is bound to the task.
    pub fn delete_task(&self, id: i64) -> Result<Option<usize>> {
        let mut db = self.db();
        let tx = db.transaction()?;
        if tx.query_row("SELECT COUNT(*) FROM tasks WHERE id=?", [id], |r| r.get::<_, i64>(0))? == 0 {
            return Ok(None);
        }
        let live: i64 = tx.query_row("SELECT COUNT(*) FROM executions WHERE task_id=? AND phase IN ('ready','running','waiting_approval','interrupted','verifying')", [id], |r| r.get(0))?;
        if live > 0 {
            bail!(TaskBusy(format!("{live} work plan(s) of this task are still active. Cancel them first.")));
        }
        let workflows = tx.prepare("SELECT workflow FROM schedules WHERE workflow<>''")?.query_map([], |r| r.get::<_, String>(0))?.collect::<rusqlite::Result<Vec<_>>>()?;
        if workflows.iter().any(|w| serde_json::from_str::<serde_json::Value>(w).ok().and_then(|v| v.get("execution_task")?.as_i64()) == Some(id)) {
            bail!(TaskBusy("a trigger is bound to this task. Remove the trigger first.".into()));
        }
        let plans = "SELECT id FROM executions WHERE task_id=?";
        let receipts: i64 = tx.query_row(&format!("SELECT COUNT(*) FROM trigger_receipts WHERE execution_id IN ({plans})"), [id], |r| r.get(0))?;
        if receipts > 0 {
            bail!(TaskBusy("a trigger still runs this task. Remove the trigger first.".into()));
        }
        let rows = tx.prepare("SELECT payload FROM executions WHERE task_id=?")?.query_map([id], |r| r.get::<_, String>(0))?.collect::<rusqlite::Result<Vec<_>>>()?;
        let sessions = rows.iter().map(|raw| self.open_intelligence::<crate::intelligence::Execution>(raw).map(|e| e.session_id)).collect::<Result<Vec<_>>>()?;
        tx.execute(&format!("DELETE FROM execution_steps WHERE execution_id IN ({plans})"), [id])?;
        tx.execute(&format!("DELETE FROM execution_checks WHERE execution_id IN ({plans})"), [id])?;
        let removed = tx.execute("DELETE FROM executions WHERE task_id=?", [id])?;
        for session in sessions {
            let pinned: bool = tx.query_row("SELECT EXISTS(SELECT 1 FROM kv WHERE k=?)", [SessionFlag::Pinned.key(&session)], |r| r.get(0))?;
            if !pinned { Self::delete_session_in(&tx, &session)?; }
        }
        tx.execute("DELETE FROM tasks WHERE id=?", [id])?;
        crate::changes::row_deleted(&tx, crate::store::RowTable::Tasks, id)?;
        Self::forget_task_metadata(&tx, id)?;
        tx.commit()?;
        Ok(Some(removed))
    }


    /// For a task that is gone: its marks go too, and no other task gets its number.
    pub(super) fn forget_task_metadata(db: &Connection, id: i64) -> Result<()> {
        Self::mark_task(db, id, false)?;
        db.execute("DELETE FROM kv WHERE k=?", [slack_key(id)])?;
        #[cfg(test)]
        crate::backup_file::tests::has_a_place(MAX_DELETED_ID);
        db.execute("INSERT INTO kv(k,v) VALUES (?1,?2) ON CONFLICT(k) DO UPDATE SET v=?2 WHERE ?2>CAST(v AS INTEGER)", params![MAX_DELETED_ID, id])?;
        Ok(())
    }

    pub fn set_task_owner(&self, id: i64, owner: &str) -> Result<bool> {
        Ok(self.db().execute("UPDATE tasks SET owner=? WHERE id=?", params![if owner == "heron" { "heron" } else { "user" }, id])? > 0)
    }
}

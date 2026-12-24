//! Tasks.

use super::*;

#[derive(Debug, Clone, Serialize)]
pub struct Task {
    pub id: i64,
    pub title: String,
    pub notes: String,
    pub status: String,
    pub priority: i64,
    pub due: Option<String>,
    pub created_at: i64,
    /// Who is doing it: "user" or "heron".
    pub owner: String,
}


impl Store {

    // ---------- tasks ----------

    pub fn add_task(&self, title: &str, notes: &str, priority: i64, due: Option<&str>) -> Result<i64> {
        let db = self.db();
        db.execute("INSERT INTO tasks(title, notes, priority, due, created_at) VALUES (?,?,?,?,?)", params![title, notes, priority, due, now_ts()])?;
        Ok(db.last_insert_rowid())
    }


    pub fn list_tasks(&self, status: Option<&str>) -> Result<Vec<Task>> {
        let db = self.read();
        let mut st = db.prepare(
            "SELECT id, title, notes, status, priority, due, created_at, owner FROM tasks WHERE (?1 IS NULL OR status=?1)
             ORDER BY status='done', priority, COALESCE(due,'9999'), id",
        )?;
        let v = st
            .query_map(params![status], |r| Ok(Task { id: r.get(0)?, title: r.get(1)?, notes: r.get(2)?, status: r.get(3)?, priority: r.get(4)?, due: r.get(5)?, created_at: r.get(6)?, owner: r.get(7)? }))?
            .collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }


    pub fn update_task(&self, id: i64, title: Option<&str>, notes: Option<&str>, status: Option<&str>, priority: Option<i64>, due: Option<&str>) -> Result<bool> {
        let db = self.db();
        let n = db.execute(
            "UPDATE tasks SET title=COALESCE(?2,title), notes=COALESCE(?3,notes), status=COALESCE(?4,status),
             priority=COALESCE(?5,priority), due=COALESCE(?6,due),
             done_at=CASE WHEN ?4='done' THEN ?7 ELSE done_at END WHERE id=?1",
            params![id, title, notes, status, priority, due, now_ts()],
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
        tx.commit()?;
        Ok(Some(removed))
    }


    pub fn set_task_owner(&self, id: i64, owner: &str) -> Result<bool> {
        Ok(self.db().execute("UPDATE tasks SET owner=? WHERE id=?", params![if owner == "heron" { "heron" } else { "user" }, id])? > 0)
    }
}

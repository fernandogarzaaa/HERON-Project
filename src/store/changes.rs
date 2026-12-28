//! The store's side of the undo timeline ([`crate::changes`]): the journal rows it lists, and the
//! compare-and-put-back of one row or one memory, each in a single transaction.

use super::*;
use rusqlite::types::Value as Sql;
use rusqlite::TransactionBehavior;
use serde_json::{Map, Value};

/// One finished call of the effect journal, as the timeline reads it.
#[derive(Debug, Clone, PartialEq)]
pub struct ChangeRow {
    pub id: i64,
    pub ts: i64,
    pub session_id: String,
    pub run_id: String,
    pub tool: String,
    pub summary: String,
    /// `done`, `failed`, `interrupted`, `asked` or `cancelled`.
    pub state: String,
    pub tainted: bool,
}

/// A table whose rows the timeline can put back whole.
#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum RowTable {
    Tasks,
    Schedules,
}

impl RowTable {
    fn name(self) -> &'static str {
        match self {
            RowTable::Tasks => "tasks",
            RowTable::Schedules => "schedules",
        }
    }

    /// Columns Heron moves by itself while a job runs. They are not somebody's edit.
    fn bookkeeping(self) -> &'static [&'static str] {
        match self {
            RowTable::Tasks => &[],
            RowTable::Schedules => &["next_run", "last_run", "last_result", "last_tokens"],
        }
    }
}

/// A row as its columns, whatever columns this build has.
pub type RowJson = Map<String, Value>;

/// Whether putting something back happened.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PutBack {
    Done,
    /// It is not as Heron left it, or something now depends on it. Nothing was written.
    Refused(&'static str),
}

pub(crate) const ROW_CHANGED: &str = "It has been changed since, so Heron left it alone.";
pub(crate) const ROW_GONE: &str = "It has been removed since, so there is nothing to take back.";
pub(crate) const ROW_USED: &str = "Heron has already started work on it, so it stays.";
pub(crate) const ALREADY_RAN: &str = "It has already run, so it can't be taken back.";

fn read_row(conn: &Connection, table: RowTable, id: i64) -> Result<Option<RowJson>> {
    let mut st = conn.prepare(&format!("SELECT * FROM {} WHERE id=?", table.name()))?;
    let names: Vec<String> = st.column_names().map(str::to_string).collect();
    let mut row = st
        .query_row([id], |r| {
            let mut out = Map::new();
            for (i, name) in names.iter().enumerate() {
                let value = match r.get::<_, Sql>(i)? {
                    Sql::Null | Sql::Blob(_) => Value::Null,
                    Sql::Integer(n) => n.into(),
                    Sql::Real(f) => serde_json::Number::from_f64(f).map_or(Value::Null, Value::Number),
                    Sql::Text(t) => t.into(),
                };
                out.insert(name.clone(), value);
            }
            Ok(out)
        })
        .optional()?;
    if let (RowTable::Tasks, Some(row)) = (table, row.as_mut()) {
        row.insert(OUTSIDE.into(), Store::task_marked(conn, id)?.into());
    }
    Ok(row)
}

fn sql_value(v: &Value) -> Sql {
    match v {
        Value::Null => Sql::Null,
        Value::Bool(b) => Sql::Integer(*b as i64),
        Value::Number(n) => n.as_i64().map(Sql::Integer).unwrap_or_else(|| Sql::Real(n.as_f64().unwrap_or(0.0))),
        Value::String(s) => Sql::Text(s.clone()),
        other => Sql::Text(other.to_string()),
    }
}

/// Whether `now` is still the row Heron left, apart from what running a job moves.
fn row_unchanged(table: RowTable, left: &RowJson, now: &RowJson) -> bool {
    let same = |k: &String| table.bookkeeping().contains(&k.as_str()) || left.get(k) == now.get(k);
    left.keys().chain(now.keys()).all(same)
}

/// Marks a task whose words may come from outside content. The mark is kept beside the table, and it
/// is part of the row here, so putting a task back never loses it.
const OUTSIDE: &str = "from_outside";

/// Why the row can't be taken back to `before`, or None when it can. `left` is what Heron left.
fn row_blocked(conn: &Connection, table: RowTable, id: i64, before: Option<&RowJson>, left: Option<&RowJson>) -> Result<Option<&'static str>> {
    let now = read_row(conn, table, id)?;
    let Some(left) = left else {
        // Heron deleted it. Somebody else may have been given the number since: then the old row
        // goes in under a new one, so nothing is in the way.
        return Ok(None);
    };
    let Some(now) = now else { return Ok(Some(ROW_GONE)) };
    if table == RowTable::Schedules && before.is_none() && left.get("cron").and_then(Value::as_str) == Some("") && now.get("last_run").is_some_and(|v| !v.is_null()) {
        return Ok(Some(ALREADY_RAN));
    }
    if !row_unchanged(table, left, &now) {
        return Ok(Some(ROW_CHANGED));
    }
    if before.is_none() {
        let used: i64 = match table {
            RowTable::Tasks => conn.query_row("SELECT COUNT(*) FROM executions WHERE task_id=?", [id], |r| r.get(0))?,
            RowTable::Schedules => conn.query_row("SELECT COUNT(*) FROM trigger_receipts WHERE trigger_id=?", [id], |r| r.get(0))?,
        };
        if used > 0 {
            return Ok(Some(ROW_USED));
        }
    }
    Ok(None)
}

fn write_row(conn: &Connection, table: RowTable, id: i64, row: &RowJson, exists: bool) -> Result<()> {
    let known: HashSet<String> = conn.prepare(&format!("SELECT * FROM {} LIMIT 0", table.name()))?.column_names().map(str::to_string).collect();
    let cols: Vec<(&String, Sql)> = row.iter().filter(|(k, _)| k.as_str() != "id" && known.contains(*k)).map(|(k, v)| (k, sql_value(v))).collect();
    let mut values: Vec<Sql> = cols.iter().map(|(_, v)| v.clone()).collect();
    let sql = if exists {
        values.push(id.into());
        let sets: Vec<String> = cols.iter().map(|(k, _)| format!("\"{k}\"=?")).collect();
        format!("UPDATE {} SET {} WHERE id=?", table.name(), sets.join(", "))
    } else {
        // The old number is used again only when it is free.
        let free = read_row(conn, table, id)?.is_none();
        values.push(if free { id.into() } else { Sql::Null });
        let names: Vec<String> = cols.iter().map(|(k, _)| format!("\"{k}\"")).collect();
        format!("INSERT INTO {}({}, id) VALUES ({})", table.name(), names.join(", "), vec!["?"; values.len()].join(","))
    };
    conn.execute(&sql, rusqlite::params_from_iter(values))?;
    if table == RowTable::Tasks {
        let id = if exists { id } else { conn.last_insert_rowid() };
        Store::mark_task(conn, id, row.get(OUTSIDE).and_then(Value::as_bool).unwrap_or(false))?;
    }
    Ok(())
}

fn memory_blocked(conn: &Connection, id: i64, content_hash: &str, confirmed: bool) -> Result<Option<&'static str>> {
    let row: Option<(String, i64, Option<i64>)> = conn.query_row("SELECT content, confirmed, invalid_at FROM memories WHERE id=?", [id], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?))).optional()?;
    Ok(match row {
        None => Some(ROW_GONE),
        Some((content, now_confirmed, invalid)) if invalid.is_some() || (now_confirmed != 0) != confirmed || crate::util::sha256_hex(content.as_bytes()) != content_hash => Some(ROW_CHANGED),
        Some(_) => None,
    })
}

impl Store {
    /// Finished tool calls of the effect journal, newest first, older than `before` when it is given.
    pub fn change_rows(&self, before: Option<i64>, limit: usize) -> Result<Vec<ChangeRow>> {
        let db = self.read();
        let mut st = db.prepare(&format!("{CHANGE_SELECT} AND (?1 IS NULL OR id<?1) ORDER BY id DESC LIMIT ?2"))?;
        let v = st.query_map(params![before, limit as i64], change_row)?.collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }

    pub fn change_row(&self, id: i64) -> Result<Option<ChangeRow>> {
        Ok(self.read().query_row(&format!("{CHANGE_SELECT} AND id=?1"), [id], change_row).optional()?)
    }

    pub fn row_json(&self, table: RowTable, id: i64) -> Result<Option<RowJson>> {
        read_row(&self.read(), table, id)
    }

    /// Why this row can't be put back right now, or None when it can.
    pub fn row_undo_blocked(&self, table: RowTable, id: i64, before: Option<&RowJson>, left: Option<&RowJson>) -> Result<Option<&'static str>> {
        row_blocked(&self.read(), table, id, before, left)
    }

    /// Put a row back to `before`, only if it is still what Heron left. The check and the write are
    /// one transaction, so an edit cannot land between them.
    pub fn undo_row(&self, table: RowTable, id: i64, before: Option<&RowJson>, left: Option<&RowJson>) -> Result<PutBack> {
        let mut db = self.db();
        let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
        if let Some(why) = row_blocked(&tx, table, id, before, left)? {
            return Ok(PutBack::Refused(why));
        }
        match before {
            Some(row) => {
                let mut row = row.clone();
                if table == RowTable::Schedules {
                    if left.is_some() {
                        // The job has gone on since: what running it recorded stays.
                        for k in table.bookkeeping() {
                            row.remove(*k);
                        }
                    } else {
                        revive_schedule(&mut row, now_ts());
                    }
                }
                write_row(&tx, table, id, &row, left.is_some())?;
            }
            None => {
                if table == RowTable::Schedules {
                    self.remove_schedule_in(&tx, id)?;
                }
                tx.execute(&format!("DELETE FROM {} WHERE id=?", table.name()), [id])?;
                if table == RowTable::Tasks {
                    Self::mark_task(&tx, id, false)?;
                }
            }
        }
        tx.commit()?;
        Ok(PutBack::Done)
    }

    /// Delete a saved meeting, and its text in the undo notes with it.
    pub(crate) fn delete_meeting(&self, key: &str, id: &str) -> Result<()> {
        let mut db = self.db();
        let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
        tx.execute("DELETE FROM kv WHERE k=?", [key])?;
        crate::changes::meeting_deleted(&tx, id)?;
        tx.commit()?;
        Ok(())
    }

    /// The newest memory's number, so a caller can tell a memory it added from one it reworded.
    pub fn newest_memory_id(&self) -> Result<i64> {
        Ok(self.read().query_row("SELECT COALESCE(MAX(id), 0) FROM memories", [], |r| r.get(0))?)
    }

    /// The memories that `id` took the place of directly.
    pub fn memories_replaced_by(&self, id: i64) -> Result<Vec<i64>> {
        let db = self.read();
        let mut st = db.prepare("SELECT id FROM memories WHERE superseded_by=? ORDER BY id")?;
        let v = st.query_map([id], |r| r.get(0))?.collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }

    pub fn memory_undo_blocked(&self, id: i64, content_hash: &str, confirmed: bool) -> Result<Option<&'static str>> {
        memory_blocked(&self.read(), id, content_hash, confirmed)
    }

    /// Take back a memory Heron added, and bring back the ones it replaced.
    pub fn undo_memory(&self, id: i64, content_hash: &str, confirmed: bool, replaced: &[i64]) -> Result<PutBack> {
        let mut db = self.db();
        let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
        if let Some(why) = memory_blocked(&tx, id, content_hash, confirmed)? {
            return Ok(PutBack::Refused(why));
        }
        for old in replaced {
            tx.execute("UPDATE memories SET invalid_at=NULL, superseded_by=NULL WHERE id=? AND superseded_by=?", params![old, id])?;
        }
        tx.execute("DELETE FROM memories WHERE id=?", [id])?;
        Self::forget_proposal_members(&tx, &[id])?;
        tx.execute("DELETE FROM kv WHERE k='corrects:' || ?", [id])?;
        tx.commit()?;
        let mut touched = replaced.to_vec();
        touched.push(id);
        self.note_memory_ids(&db, &touched);
        Ok(PutBack::Done)
    }
}

/// A deleted job that comes back must not run the moment it is back because its time passed while
/// it was gone: a repeating one waits for its next time, a one-time one comes back switched off.
fn revive_schedule(row: &mut RowJson, now: i64) {
    let Some(due) = row.get("next_run").and_then(Value::as_i64).filter(|due| *due <= now) else { return };
    let cron = row.get("cron").and_then(Value::as_str).unwrap_or_default().to_string();
    match crate::schedule::next_run(&cron, chrono::Local::now()) {
        Some(next) => row.insert("next_run".into(), next.into()),
        None => {
            row.insert("next_run".into(), due.into());
            row.insert("enabled".into(), 0.into())
        }
    };
}

const CHANGE_SELECT: &str = "SELECT id, COALESCE(finished_at, started_at), session_id, run_id, name, summary, state, tainted FROM effects WHERE kind='tool' AND state<>'intent'";

fn change_row(r: &rusqlite::Row<'_>) -> rusqlite::Result<ChangeRow> {
    Ok(ChangeRow { id: r.get(0)?, ts: r.get(1)?, session_id: r.get(2)?, run_id: r.get(3)?, tool: r.get(4)?, summary: r.get(5)?, state: r.get(6)?, tainted: r.get::<_, i64>(7)? != 0 })
}

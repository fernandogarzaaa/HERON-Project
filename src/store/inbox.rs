//! The inbox.

use super::*;

#[derive(Debug, Clone, Serialize)]
pub struct InboxItem {
    pub id: i64,
    pub ts: i64,
    pub title: String,
    pub body: String,
    pub read: bool,
}


pub(super) fn insert(db: &Connection, title: &str, body: &str) -> Result<()> {
    db.execute("INSERT INTO inbox(ts, title, body) VALUES (?,?,?)", params![now_ts(), title, body])?;
    Ok(())
}

impl Store {

    // ---------- inbox ----------

    pub fn add_inbox(&self, title: &str, body: &str) -> Result<()> {
        insert(&self.db(), title, body)
    }


    /// Put a note in the inbox and remember it under `key`, both or neither. False when `key` says that
    /// it is there already.
    pub(crate) fn add_inbox_once(&self, key: &str, title: &str, body: &str) -> Result<bool> {
        let mut db = self.db();
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        let there: Option<String> = tx.query_row("SELECT v FROM kv WHERE k=?", [key], |r| r.get(0)).optional()?;
        if there.as_deref() == Some("1") {
            return Ok(false);
        }
        Self::kv_set_in(&tx, key, "1")?;
        insert(&tx, title, body)?;
        tx.commit()?;
        Ok(true)
    }


    /// Change the value of `k` and put the note `change` gives in the inbox, both or neither. With no
    /// note, nothing is written.
    pub(crate) fn kv_update_telling(&self, k: &str, change: impl FnOnce(Option<String>) -> Result<Option<(String, String, String)>>) -> Result<Option<(String, String)>> {
        let mut db = self.db();
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        let old: Option<String> = tx.query_row("SELECT v FROM kv WHERE k=?", [k], |r| r.get(0)).optional()?;
        let Some((new, title, body)) = change(old)? else { return Ok(None) };
        Self::kv_set_in(&tx, k, &new)?;
        insert(&tx, &title, &body)?;
        tx.commit()?;
        Ok(Some((title, body)))
    }


    pub fn unread_count(&self) -> Result<i64> {
        Ok(self.read().query_row("SELECT count(*) FROM inbox WHERE read=0", [], |r| r.get(0))?)
    }

    pub fn inbox(&self, unread_only: bool, limit: usize) -> Result<Vec<InboxItem>> {
        let db = self.read();
        let mut st = db.prepare("SELECT id, ts, title, body, read FROM inbox WHERE (?1=0 OR read=0) ORDER BY id DESC LIMIT ?2")?;
        let v = st
            .query_map(params![unread_only as i64, limit as i64], |r| Ok(InboxItem { id: r.get(0)?, ts: r.get(1)?, title: r.get(2)?, body: r.get(3)?, read: r.get::<_, i64>(4)? != 0 }))?
            .collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }


    /// The inbox rows for these ids, oldest first. At most 50. Unknown ids are left out.
    pub fn inbox_by_ids(&self, ids: &[i64]) -> Result<Vec<InboxItem>> {
        if ids.is_empty() {
            return Ok(Vec::new());
        }
        let marks = (1..=ids.len()).map(|i| format!("?{i}")).collect::<Vec<_>>().join(",");
        let sql = format!("SELECT id, ts, title, body, read FROM inbox WHERE id IN ({marks}) ORDER BY id");
        let db = self.read();
        let mut st = db.prepare(&sql)?;
        let args: Vec<&dyn rusqlite::ToSql> = ids.iter().map(|id| id as &dyn rusqlite::ToSql).collect();
        let v = st.query_map(args.as_slice(), |r| Ok(InboxItem { id: r.get(0)?, ts: r.get(1)?, title: r.get(2)?, body: r.get(3)?, read: r.get::<_, i64>(4)? != 0 }))?.collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }


    /// Return the oldest inbox items after a durable consumer cursor.
    ///
    /// Unlike the user-facing inbox view (newest-first), background consumers
    /// must page forward in ascending ID order so a backlog larger than one
    /// batch cannot cause older notifications to be skipped.
    pub fn inbox_after(&self, after_id: i64, limit: usize) -> Result<Vec<InboxItem>> {
        let db = self.read();
        let mut st = db.prepare("SELECT id, ts, title, body, read FROM inbox WHERE id>?1 ORDER BY id ASC LIMIT ?2")?;
        let v = st
            .query_map(params![after_id, limit as i64], |r| Ok(InboxItem { id: r.get(0)?, ts: r.get(1)?, title: r.get(2)?, body: r.get(3)?, read: r.get::<_, i64>(4)? != 0 }))?
            .collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }


    /// The newest messages before `before`, newest first, and how many are older than those.
    pub fn inbox_page(&self, unread_only: bool, before: Option<i64>, limit: usize) -> Result<(Vec<InboxItem>, usize)> {
        let db = self.read();
        let mut st = db.prepare("SELECT id, ts, title, body, read FROM inbox WHERE (?1=0 OR read=0) AND (?2 IS NULL OR id<?2) ORDER BY id DESC LIMIT ?3")?;
        let page: Vec<InboxItem> = st
            .query_map(params![unread_only as i64, before, limit as i64], |r| Ok(InboxItem { id: r.get(0)?, ts: r.get(1)?, title: r.get(2)?, body: r.get(3)?, read: r.get::<_, i64>(4)? != 0 }))?
            .collect::<rusqlite::Result<_>>()?;
        let Some(last) = page.last() else { return Ok((page, 0)) };
        let older: i64 = db.query_row("SELECT count(*) FROM inbox WHERE (?1=0 OR read=0) AND id<?2", params![unread_only as i64, last.id], |r| r.get(0))?;
        Ok((page, older as usize))
    }


    /// Mark as read what was shown, and nothing else: one that came meanwhile is still new.
    pub fn mark_inbox_shown(&self, shown: &[InboxItem]) -> Result<()> {
        let ids: Vec<i64> = shown.iter().map(|m| m.id).collect();
        self.db().execute("UPDATE inbox SET read=1 WHERE read=0 AND id IN (SELECT value FROM json_each(?))", [serde_json::to_string(&ids)?])?;
        Ok(())
    }


    pub fn mark_inbox_read(&self) -> Result<()> {
        self.db().execute("UPDATE inbox SET read=1 WHERE read=0", [])?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_the_messages_that_were_shown_are_marked_as_read() {
        let store = Store::in_memory().unwrap();
        (1..=21).for_each(|n| store.add_inbox(&format!("Reminder {n}"), "").unwrap());
        let (page, older) = store.inbox_page(true, None, 20).unwrap();
        assert_eq!((page.len(), page[0].title.as_str(), older), (20, "Reminder 21", 1));
        store.add_inbox("Came meanwhile", "").unwrap();
        store.mark_inbox_shown(&page).unwrap();
        let unread: Vec<String> = store.inbox(true, 50).unwrap().into_iter().map(|m| m.title).collect();
        assert_eq!(unread, ["Came meanwhile", "Reminder 1"]);
        let (rest, older) = store.inbox_page(false, page.last().map(|m| m.id), 20).unwrap();
        assert_eq!((rest.len(), rest[0].title.as_str(), older), (1, "Reminder 1", 0));
    }
}

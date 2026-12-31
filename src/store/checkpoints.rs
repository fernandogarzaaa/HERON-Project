//! File checkpoints and observations.

use super::*;

/// One file checkpoint: what was there, and a hash of what Heron left.
pub struct SavedFile {
    pub id: i64,
    pub ts: i64,
    pub session_id: String,
    pub path: String,
    pub prev: Option<Vec<u8>>,
    pub after_hash: Option<String>,
    pub prev_hash: String,
}


impl Store {

    // ---------- checkpoints (undo for file writes) ----------

    /// Note a file change that is about to be made: what was there (`prev`), and a hash of what the
    /// file will hold afterwards, so undo can tell later whether anyone has touched it since.
    pub fn save_checkpoint(&self, session_id: &str, path: &str, prev: Option<&[u8]>, after_hash: Option<&str>) -> Result<i64> {
        let db = self.db();
        db.execute("INSERT INTO checkpoints(ts, session_id, path, existed, prev, after_hash) VALUES (?,?,?,?,?,?)", params![now_ts(), session_id, path, prev.is_some() as i64, prev, after_hash])?;
        Ok(db.last_insert_rowid())
    }


    /// The change turned out not to happen (the write failed): there is nothing to undo.
    pub fn drop_checkpoint(&self, id: i64) -> Result<()> {
        self.db().execute("DELETE FROM checkpoints WHERE id=?", [id])?;
        Ok(())
    }


    /// The most recent checkpoint of a conversation, left in place:
    /// (id, path, previous content or None if the file did not exist, hash after Heron's change).
    #[allow(clippy::type_complexity)]
    pub fn last_checkpoint(&self, session_id: &str) -> Result<Option<(i64, String, Option<Vec<u8>>, Option<String>)>> {
        let row: Option<(i64, String, i64, Option<Vec<u8>>, Option<String>)> = self
            .read()
            .query_row("SELECT id, path, existed, prev, after_hash FROM checkpoints WHERE session_id=? ORDER BY id DESC LIMIT 1", [session_id], |r| {
                Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?))
            })
            .optional()?;
        Ok(row.map(|(id, path, existed, prev, after)| (id, path, if existed != 0 { Some(prev.unwrap_or_default()) } else { None }, after)))
    }


    /// One checkpoint, including the hash of what was there before. None if that row is gone.
    pub fn saved_file(&self, id: i64) -> Result<Option<SavedFile>> {
        let row = self.read().query_row("SELECT id, ts, session_id, path, existed, prev, after_hash FROM checkpoints WHERE id=?", [id], |r| {
            let existed: i64 = r.get(4)?;
            let raw: Option<Vec<u8>> = r.get(5)?;
            let prev = if existed != 0 { Some(raw.unwrap_or_default()) } else { None };
            let prev_hash = prev.as_ref().map(|bytes| crate::util::sha256_hex(bytes)).unwrap_or_else(|| "absent".into());
            Ok(SavedFile { id: r.get(0)?, ts: r.get(1)?, session_id: r.get(2)?, path: r.get(3)?, prev, after_hash: r.get(6)?, prev_hash })
        }).optional()?;
        Ok(row)
    }


    /// Checkpoint ids for `path` that were recorded after `after_id`.
    pub fn later_checkpoint_ids(&self, path: &str, after_id: i64) -> Result<Vec<i64>> {
        let db = self.read();
        let mut st = db.prepare("SELECT id FROM checkpoints WHERE path=? AND id>? ORDER BY id")?;
        let ids = st.query_map(params![path, after_id], |r| r.get(0))?.collect::<rusqlite::Result<_>>()?;
        Ok(ids)
    }


    /// When a checkpoint was made (seconds), or None if it is gone.
    pub fn checkpoint_made_at(&self, id: i64) -> Result<Option<i64>> {
        Ok(self.read().query_row("SELECT ts FROM checkpoints WHERE id=?", [id], |r| r.get(0)).optional()?)
    }


    /// Pop the most recent checkpoint for a session: (path, previous content or None if the file did not exist).
    pub fn pop_checkpoint(&self, session_id: &str) -> Result<Option<(String, Option<Vec<u8>>)>> {
        let db = self.db();
        let row: Option<(i64, String, i64, Option<Vec<u8>>)> = db
            .query_row("SELECT id, path, existed, prev FROM checkpoints WHERE session_id=? ORDER BY id DESC LIMIT 1", [session_id], |r| {
                Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?))
            })
            .optional()?;
        let Some((id, path, existed, prev)) = row else { return Ok(None) };
        db.execute("DELETE FROM checkpoints WHERE id=?", [id])?;
        Ok(Some((path, if existed != 0 { Some(prev.unwrap_or_default()) } else { None })))
    }


    // ---------- observations (background awareness journal) ----------

    /// Record that something was noticed. Repeats of the same thing within 30 minutes collapse into one row.
    pub fn observe(&self, kind: &str, subject: &str, ts: i64) -> bool {
        Self::observe_in(&self.db(), kind, subject, ts).unwrap_or(false)
    }

    pub(super) fn observe_in(db: &Connection, kind: &str, subject: &str, ts: i64) -> Result<bool> {
        Ok(db.execute("INSERT OR IGNORE INTO observations(ts, kind, subject, bucket) VALUES (?,?,?,?)", params![ts, kind, subject, ts / 1800])? > 0)
    }


    /// (ts, kind, subject), newest first.
    pub fn observations_since(&self, since: i64, limit: usize) -> Result<Vec<(i64, String, String)>> {
        let db = self.read();
        let mut st = db.prepare("SELECT ts, kind, subject FROM observations WHERE ts>=? ORDER BY ts DESC LIMIT ?")?;
        let v = st.query_map(params![since, limit as i64], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))?.collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }


    pub fn clear_observations(&self) -> Result<usize> {
        let db = self.db();
        let deleted = db.execute("DELETE FROM observations", [])?;
        super::awareness::file_triggers_after_delete(&db)?;
        Ok(deleted)
    }


    /// Keep the journal bounded: drop anything older than `keep_secs`.
    pub fn prune_observations(&self, keep_secs: i64) {
        let db = self.db();
        let _ = db.execute("DELETE FROM observations WHERE ts<?", [now_ts() - keep_secs]);
        let _ = super::awareness::file_triggers_after_delete(&db);
    }


    /// Files Heron itself changed since `since` (absolute paths).
    pub fn checkpoint_paths_since(&self, since: i64) -> Vec<String> {
        self.try_checkpoint_paths_since(since).unwrap_or_default()
    }

    pub(crate) fn try_checkpoint_paths_since(&self, since: i64) -> Result<Vec<String>> {
        let db = self.read();
        let mut st = db.prepare("SELECT DISTINCT path FROM checkpoints WHERE ts>=?")?;
        let paths = st.query_map([since], |r| r.get(0))?.collect::<rusqlite::Result<_>>()?;
        Ok(paths)
    }
}

//! Memories, embeddings, and history.

use super::*;

pub(super) fn page_sql() -> String {
    format!("SELECT {MEM_COLS} FROM memories WHERE invalid_at IS NULL AND (?1 IS NULL OR kind=?1) AND (?2 IS NULL OR confirmed=?2) ORDER BY importance DESC, updated_at DESC, id LIMIT ?3")
}

pub(super) fn confirmed_sql(kinds: usize, limit: usize) -> String {
    let marks = vec!["?"; kinds].join(",");
    format!("SELECT {MEM_COLS} FROM memories WHERE invalid_at IS NULL AND confirmed=1 AND kind IN ({marks}) ORDER BY importance DESC, updated_at DESC, id LIMIT {}", limit as i64)
}

#[derive(Debug, Clone, Serialize)]
pub struct MemoryItem {
    pub id: i64,
    pub kind: String,
    pub content: String,
    pub tags: String,
    pub importance: f64,
    pub created_at: i64,
    pub updated_at: i64,
    pub uses: i64,
    /// Where it came from: user, agent, auto, onboarding, email, calendar, documents, observed, computer.
    pub source: String,
    /// False for facts taken from outside material that the user has not vouched for yet.
    pub confirmed: bool,
    /// Whether `source` is outside content, by the core's own rule ([`crate::memory::is_outside`]).
    pub outside: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub score: Option<f64>,
    /// For a search result, which of the search's rankings found it: `words` (it shares a word with
    /// the question), `likeness` (its text is similar as a whole), `spelling` (it is spelled alike).
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub matched: Vec<&'static str>,
}

/// A deleted memory and its earlier wordings, row by row, for Undo. Kept in the process only.
pub struct ForgottenMemory {
    ids: Vec<i64>,
    columns: Vec<String>,
    rows: Vec<Vec<rusqlite::types::Value>>,
}

impl Store {

    pub(crate) fn embed_generation(&self) -> u64 {
        self.embed_generation.load(Ordering::Relaxed)
    }


    /// Decoded vectors from the last search with this filter and length, if nothing has been written since.
    pub(crate) fn cached_embeddings(&self, embedder: &str, confirmed: Option<bool>, dims: usize, generation: u64) -> Option<EmbeddingSnapshot> {
        let cache = self.embed_cache.lock().unwrap_or_else(|e| e.into_inner());
        let slot = cache.get(&Self::embed_key(embedder, confirmed, dims))?;
        if slot.generation == generation { Some(slot.rows.clone()) } else { None }
    }


    pub(crate) fn store_embeddings(&self, embedder: &str, confirmed: Option<bool>, dims: usize, generation: u64, rows: EmbeddingSnapshot) {
        let mut cache = self.embed_cache.lock().unwrap_or_else(|e| e.into_inner());
        // Checked under the same lock as [`Store::note_memory_ids`], so a search that started
        // before a row change cannot replace the updated slot with the snapshot it loaded.
        if self.embed_generation.load(Ordering::Acquire) != generation {
            return;
        }
        cache.insert(Self::embed_key(embedder, confirmed, dims), EmbedSlot { generation, rows });
    }


    pub(crate) fn cached_hash_vector(&self, text: &str) -> Option<Vec<f32>> {
        self.hash_cache.lock().ok()?.get(text).cloned()
    }


    pub(crate) fn store_hash_vector(&self, text: &str, vector: Vec<f32>) {
        let Ok(mut cache) = self.hash_cache.lock() else { return };
        if cache.len() >= 4096 && !cache.contains_key(text) {
            cache.clear();
        }
        cache.insert(text.to_string(), vector);
    }


    // ---------- memories ----------
    // A memory is never overwritten when a fact changes: the old row is marked invalid and points
    // at its replacement, so history is kept and only current facts are retrieved.

    #[allow(clippy::too_many_arguments)]
    pub fn insert_memory(&self, kind: &str, content: &str, tags: &str, importance: f64, source: &str, embedding: Option<&[u8]>, confirmed: bool, embedder: &str) -> Result<i64> {
        let now = now_ts();
        let db = self.db();
        db.execute(
            "INSERT INTO memories(kind, content, tags, importance, source, created_at, updated_at, embedding, confirmed, embedder) VALUES (?,?,?,?,?,?,?,?,?,?)",
            params![kind, content, tags, importance, source, now, now, embedding, confirmed as i64, embedder],
        )?;
        let id = db.last_insert_rowid();
        self.note_memory_ids(&db, &[id]);
        Ok(id)
    }


    /// Save the outside text and its two import markers together. A refresh and an idle
    /// pass can read the same file, and either one may be interrupted before it finishes.
    pub(crate) fn record_inherited_once(&self, text: &str, tags: &str, hash_key: &str, wm_key: &str, mark: &str) -> Result<bool> {
        #[cfg(test)]
        for key in [hash_key, wm_key] {
            crate::backup_file::tests::has_a_place(key);
        }
        let mut db = self.db();
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        let seen: bool = tx.query_row("SELECT EXISTS(SELECT 1 FROM kv WHERE k=?)", [hash_key], |r| r.get(0))?;
        let inserted = if seen {
            None
        } else {
            let now = now_ts();
            tx.execute(
                "INSERT INTO memories(kind, content, tags, importance, source, created_at, updated_at, confirmed, embedder)
                 VALUES ('fact', ?, ?, 0.3, 'outside', ?, ?, 0, 'hash-v1')",
                params![text, tags, now, now],
            )?;
            let id = tx.last_insert_rowid();
            tx.execute("INSERT INTO kv(k,v) VALUES (?,?)", params![hash_key, id.to_string()])?;
            Some(id)
        };
        tx.execute("INSERT INTO kv(k,v) VALUES (?,?) ON CONFLICT(k) DO UPDATE SET v=excluded.v", params![wm_key, mark])?;
        tx.commit()?;
        if let Some(id) = inserted {
            self.note_memory_ids(&db, &[id]);
        }
        Ok(inserted.is_some())
    }

    #[allow(clippy::too_many_arguments)]
    pub fn update_memory(&self, id: i64, content: &str, tags: &str, importance: f64, embedding: Option<&[u8]>, confirmed: bool, embedder: &str) -> Result<()> {
        let db = self.db();
        db.execute(
            "UPDATE memories SET content=?, tags=?, importance=?, embedding=?, confirmed=?, embedder=?, updated_at=? WHERE id=?",
            params![content, tags, importance, embedding, confirmed as i64, embedder, now_ts(), id],
        )?;
        self.note_memory_ids(&db, &[id]);
        Ok(())
    }


    /// Current facts whose vector was made by a different embedder than `embedder` (or is missing).
    pub fn memories_to_reindex(&self, embedder: &str, limit: usize) -> Result<Vec<(i64, String)>> {
        let db = self.read();
        let mut st = db.prepare("SELECT id, content FROM memories WHERE invalid_at IS NULL AND (embedding IS NULL OR embedder<>?) ORDER BY id LIMIT ?")?;
        let v = st.query_map(params![embedder, limit as i64], |r| Ok((r.get(0)?, r.get(1)?)))?.collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }


    /// Flag a vector that no longer fits the current model, so it is made again.
    pub fn mark_embedding_stale(&self, id: i64) -> Result<()> {
        let db = self.db();
        db.execute("UPDATE memories SET embedder='stale' WHERE id=?", [id])?;
        self.note_memory_ids(&db, &[id]);
        Ok(())
    }


    /// Replace only the vector of a memory (re-indexing leaves its text, date and standing untouched).
    pub fn set_memory_embedding(&self, id: i64, embedding: &[u8], embedder: &str) -> Result<()> {
        let db = self.db();
        db.execute("UPDATE memories SET embedding=?, embedder=? WHERE id=?", params![embedding, embedder, id])?;
        self.note_memory_ids(&db, &[id]);
        Ok(())
    }


    /// Retire a fact in favour of a newer one.
    pub fn supersede_memory(&self, old_id: i64, new_id: i64) -> Result<()> {
        let db = self.db();
        db.execute("UPDATE memories SET invalid_at=?, superseded_by=? WHERE id=? AND invalid_at IS NULL", params![now_ts(), new_id, old_id])?;
        self.note_memory_ids(&db, &[old_id]);
        self.settle_correction(&db, old_id, new_id)
    }


    /// Remembers that a waiting memory was meant to correct a confirmed one. Nothing is retired until the
    /// user confirms the new one.
    pub fn set_correction(&self, waiting_id: i64, corrects_id: i64) -> Result<()> {
        // The times say which rows were meant, should an id ever be used again.
        self.db().execute(
            "INSERT OR REPLACE INTO kv(k,v) SELECT 'corrects:' || w.id, c.id || ':' || c.created_at || ':' || w.created_at FROM memories w, memories c
             WHERE w.id=?1 AND c.id=?2 AND w.confirmed=0 AND c.confirmed=1 AND c.invalid_at IS NULL",
            [waiting_id, corrects_id],
        )?;
        Ok(())
    }


    /// The confirmed memory that confirming `waiting_id` would replace, if it is still current.
    pub fn correction_of(&self, waiting_id: i64) -> Result<Option<MemoryItem>> {
        let target = Self::correction_target(&self.read(), waiting_id)?;
        target.map_or(Ok(None), |id| self.get_memory(id))
    }


    fn correction_target(db: &Connection, waiting_id: i64) -> Result<Option<i64>> {
        Ok(db
            .query_row(
                "SELECT c.id FROM kv, memories w, memories c WHERE kv.k='corrects:' || ?1 AND w.id=?1 AND c.invalid_at IS NULL AND c.confirmed=1
                 AND kv.v = c.id || ':' || c.created_at || ':' || w.created_at",
                [waiting_id],
                |r| r.get(0),
            )
            .optional()?)
    }


    /// `now` holds what the waiting memory `was` said (the same row, or the one that took its place). Once
    /// it is confirmed, the memory it corrects is retired. Until then the link goes with it.
    fn settle_correction(&self, db: &Connection, was: i64, now: i64) -> Result<()> {
        let Some(target) = Self::correction_target(db, was)?.filter(|t| *t != now) else { return Ok(()) };
        db.execute(
            "INSERT OR REPLACE INTO kv(k,v) SELECT 'corrects:' || w.id, c.id || ':' || c.created_at || ':' || w.created_at FROM memories w, memories c WHERE w.id=?1 AND c.id=?2 AND w.confirmed=0",
            [now, target],
        )?;
        let retired = db.execute("UPDATE memories SET invalid_at=?1, superseded_by=?2 WHERE id=?3 AND (SELECT confirmed FROM memories WHERE id=?2)=1", params![now_ts(), now, target])? > 0;
        if retired || was != now {
            db.execute("DELETE FROM kv WHERE k='corrects:' || ?1", [was])?;
        }
        if retired {
            self.note_memory_ids(db, &[target]);
        }
        Ok(())
    }


    /// Store a new wording and retire `old_id` in one transaction. If `old_id` is no longer current,
    /// nothing is stored and the caller gets an error.
    #[allow(clippy::too_many_arguments)]
    pub fn replace_memory(&self, old_id: i64, kind: &str, content: &str, tags: &str, importance: f64, source: &str, embedding: Option<&[u8]>, confirmed: bool, embedder: &str) -> Result<i64> {
        let now = now_ts();
        let mut db = self.db();
        let tx = db.transaction()?;
        tx.execute(
            "INSERT INTO memories(kind, content, tags, importance, source, created_at, updated_at, embedding, confirmed, embedder) VALUES (?,?,?,?,?,?,?,?,?,?)",
            params![kind, content, tags, importance, source, now, now, embedding, confirmed as i64, embedder],
        )?;
        let new_id = tx.last_insert_rowid();
        let retired = tx.execute("UPDATE memories SET invalid_at=?, superseded_by=? WHERE id=? AND invalid_at IS NULL", params![now, new_id, old_id])?;
        if retired == 0 {
            return Err(anyhow::anyhow!("This memory changed; reload and try again."));
        }
        self.settle_correction(&tx, old_id, new_id)?;
        tx.commit()?;
        self.note_memory_ids(&db, &[old_id, new_id]);
        Ok(new_id)
    }


    /// Retire a fact the owner removed, without naming a replacement.
    pub fn retire_memory(&self, id: i64) -> Result<()> {
        let db = self.db();
        db.execute("UPDATE memories SET invalid_at=? WHERE id=? AND invalid_at IS NULL", params![now_ts(), id])?;
        self.note_memory_ids(&db, &[id]);
        Ok(())
    }


    /// Earlier versions of a fact, newest first.
    pub fn memory_history(&self, id: i64) -> Result<Vec<String>> {
        let db = self.read();
        let mut out = vec![];
        if db.query_row("SELECT COUNT(*) FROM memories WHERE id=?", [id], |r| r.get::<_, i64>(0))? == 0 {
            return Ok(out);
        }
        let mut cur = id;
        for _ in 0..20 {
            let prev: Option<(i64, String)> = db.query_row("SELECT id, content FROM memories WHERE superseded_by=? ORDER BY id DESC LIMIT 1", [cur], |r| Ok((r.get(0)?, r.get(1)?))).optional()?;
            match prev {
                Some((pid, content)) => {
                    out.push(content);
                    cur = pid;
                }
                None => break,
            }
        }
        Ok(out)
    }


    /// Publish the changed vectors only after the decision and all its retirements commit.
    pub(crate) fn transact_memories<T>(&self, change: impl FnOnce(&rusqlite::Transaction<'_>) -> Result<(T, Vec<i64>)>) -> Result<T> {
        let mut db = self.db();
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        let (result, affected) = change(&tx)?;
        tx.commit()?;
        self.note_memory_ids(&db, &affected);
        Ok(result)
    }


    /// The user vouches for a fact that came from an outside source. A fact it was meant to correct is
    /// retired with it, so the two are never both current.
    pub fn confirm_memory(&self, id: i64) -> Result<bool> {
        let mut db = self.db();
        let tx = db.transaction()?;
        let changed = tx.execute("UPDATE memories SET confirmed=1, importance=MAX(importance, 0.7) WHERE id=? AND invalid_at IS NULL", [id])? > 0;
        if !changed {
            return Ok(false);
        }
        self.settle_correction(&tx, id, id)?;
        tx.commit()?;
        self.note_memory_ids(&db, &[id]);
        Ok(true)
    }


    /// Forgets a fact and every earlier version of it, so no text of it stays in the database.
    pub fn delete_memory(&self, id: i64) -> Result<bool> {
        Ok(self.forget_memory(id)?.is_some())
    }


    /// Keep the decision, but erase the forgotten wording before its row id can be reused.
    pub(super) fn forget_proposal_members(db: &Connection, ids: &[i64]) -> Result<()> {
        if ids.is_empty() {
            return Ok(());
        }
        db.execute(
            "UPDATE memory_proposals SET detail=json_set(detail, '$.members', json((
                 SELECT json_group_array(json(member.value)) FROM json_each(detail, '$.members') AS member
                 WHERE json_extract(member.value, '$.id') NOT IN (SELECT value FROM json_each(?1))
             ))) WHERE EXISTS (
                 SELECT 1 FROM json_each(memory_ids) WHERE value IN (SELECT value FROM json_each(?1))
             )",
            [serde_json::to_string(ids)?],
        )?;
        Ok(())
    }


    /// As `delete_memory`, handing back what was deleted so it can be put back. None when there was nothing.
    pub fn forget_memory(&self, id: i64) -> Result<Option<ForgottenMemory>> {
        let mut db = self.db();
        let tx = db.transaction()?;
        let mut st = tx.prepare("WITH RECURSIVE chain(id) AS (SELECT id FROM memories WHERE id=?1 UNION SELECT m.id FROM memories m JOIN chain c ON m.superseded_by=c.id) SELECT id FROM chain")?;
        let ids: Vec<i64> = st.query_map([id], |row| row.get(0))?.collect::<rusqlite::Result<_>>()?;
        drop(st);
        let marks = vec!["?"; ids.len()].join(",");
        let mut st = tx.prepare(&format!("SELECT * FROM memories WHERE id IN ({marks})"))?;
        let columns: Vec<String> = st.column_names().map(|c| c.to_string()).collect();
        let rows = st
            .query_map(rusqlite::params_from_iter(&ids), |row| (0..columns.len()).map(|i| row.get(i)).collect::<rusqlite::Result<Vec<rusqlite::types::Value>>>())?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        drop(st);
        let changed = tx.execute(
            "WITH RECURSIVE chain(id) AS (SELECT id FROM memories WHERE id=?1 UNION SELECT m.id FROM memories m JOIN chain c ON m.superseded_by=c.id)
             DELETE FROM memories WHERE id IN (SELECT id FROM chain)",
            [id],
        )? > 0;
        Self::forget_proposal_members(&tx, &ids)?;
        for id in &ids {
            tx.execute("DELETE FROM kv WHERE k='corrects:' || ?1", [id])?;
        }
        tx.commit()?;
        if changed {
            self.note_memory_ids(&db, &ids);
        }
        Ok(changed.then_some(ForgottenMemory { ids, columns, rows }))
    }


    /// Put back what `forget_memory` took: the same row, with its dates, uses, standing and earlier wordings.
    /// False when its place has been taken since.
    pub fn restore_memory(&self, gone: &ForgottenMemory) -> Result<bool> {
        let mut db = self.db();
        let tx = db.transaction()?;
        let marks = vec!["?"; gone.ids.len()].join(",");
        let taken: i64 = tx.query_row(&format!("SELECT count(*) FROM memories WHERE id IN ({marks})"), rusqlite::params_from_iter(&gone.ids), |r| r.get(0))?;
        if taken > 0 {
            return Ok(false);
        }
        let marks = vec!["?"; gone.columns.len()].join(",");
        for row in &gone.rows {
            tx.execute(&format!("INSERT INTO memories({}) VALUES ({marks})", gone.columns.join(",")), rusqlite::params_from_iter(row))?;
        }
        tx.commit()?;
        self.note_memory_ids(&db, &gone.ids);
        Ok(true)
    }


    pub fn get_memory(&self, id: i64) -> Result<Option<MemoryItem>> {
        Ok(self.read().query_row(&format!("SELECT {MEM_COLS} FROM memories WHERE id=? AND invalid_at IS NULL"), [id], row_to_memory).optional()?)
    }


    pub fn list_memories(&self, kind: Option<&str>, limit: usize) -> Result<Vec<MemoryItem>> {
        self.list_memories_filtered(kind, None, Some(limit))
    }


    pub(crate) fn list_memories_filtered(&self, kind: Option<&str>, confirmed: Option<bool>, limit: Option<usize>) -> Result<Vec<MemoryItem>> {
        let db = self.read();
        let sql = page_sql();
        let mut st = db.prepare(&sql)?;
        let v = st.query_map(params![kind, confirmed.map(i64::from), limit.map_or(-1, |n| n as i64)], row_to_memory)?.collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }


    /// The user's own (confirmed) facts of the given kinds, most important first across all of them.
    pub fn list_confirmed_memories(&self, kinds: &[&str], limit: usize) -> Result<Vec<MemoryItem>> {
        let db = self.read();
        let sql = confirmed_sql(kinds.len(), limit);
        let mut st = db.prepare(&sql)?;
        let v = st.query_map(rusqlite::params_from_iter(kinds.iter()), row_to_memory)?.collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }


    /// Vectors of current facts made by one embedder. Vectors from different embedders live in
    /// different spaces and must never be compared with each other.
    pub fn memory_embeddings(&self, embedder: &str) -> Result<Vec<(i64, Vec<u8>)>> {
        self.memory_embeddings_where(embedder, None)
    }


    /// As `memory_embeddings`, keeping only confirmed (`Some(true)`) or only unconfirmed (`Some(false)`) facts.
    pub fn memory_embeddings_where(&self, embedder: &str, confirmed: Option<bool>) -> Result<Vec<(i64, Vec<u8>)>> {
        let db = self.read();
        let mut st = db.prepare("SELECT id, embedding FROM memories WHERE embedding IS NOT NULL AND invalid_at IS NULL AND embedder=?1 AND (?2 IS NULL OR confirmed=?2)")?;
        let v = st.query_map(params![embedder, confirmed.map(|c| c as i64)], |r| Ok((r.get(0)?, r.get(1)?)))?.collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }


    /// Full-text search over current facts; returns ids ordered best-first.
    pub fn fts_memories(&self, match_expr: &str, limit: usize) -> Result<Vec<i64>> {
        self.fts_memories_where(match_expr, limit, None)
    }


    /// As `fts_memories`, keeping only confirmed (`Some(true)`) or only unconfirmed (`Some(false)`) facts,
    /// chosen in the query so the other kind cannot use up the `limit`.
    pub fn fts_memories_where(&self, match_expr: &str, limit: usize, confirmed: Option<bool>) -> Result<Vec<i64>> {
        let db = self.read();
        let mut st = db.prepare(
            "SELECT f.rowid FROM memories_fts f JOIN memories m ON m.id=f.rowid WHERE memories_fts MATCH ?1 AND m.invalid_at IS NULL AND (?3 IS NULL OR m.confirmed=?3) ORDER BY bm25(memories_fts) LIMIT ?2",
        )?;
        let v = st.query_map(params![match_expr, limit as i64, confirmed.map(|c| c as i64)], |r| r.get(0))?.collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }


    pub fn touch_memories(&self, ids: &[i64]) -> Result<()> {
        let db = self.db();
        for id in ids {
            db.execute("UPDATE memories SET uses=uses+1, last_used=? WHERE id=?", params![now_ts(), id])?;
        }
        Ok(())
    }


    pub fn memory_count(&self) -> i64 {
        self.read().query_row("SELECT COUNT(*) FROM memories WHERE invalid_at IS NULL", [], |r| r.get(0)).unwrap_or(0)
    }


    pub fn unconfirmed_memory_count(&self) -> i64 {
        self.read().query_row("SELECT COUNT(*) FROM memories WHERE confirmed=0 AND invalid_at IS NULL", [], |r| r.get(0)).unwrap_or(0)
    }


    pub fn memories_by_source(&self, source: &str, limit: usize) -> Result<Vec<MemoryItem>> {
        let db = self.read();
        let mut st = db.prepare(&format!("SELECT {MEM_COLS} FROM memories WHERE source=? AND invalid_at IS NULL ORDER BY updated_at DESC LIMIT ?"))?;
        let v = st.query_map(params![source, limit as i64], row_to_memory)?.collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }


    /// Erase everything one source taught. A fact it retired comes back, unless a fact from another
    /// source later replaced it: then that later fact stays the current version.
    pub fn delete_memories_by_source(&self, source: &str) -> Result<usize> {
        let mut db = self.db();
        let tx = db.transaction()?;
        let next: HashMap<i64, Option<i64>> = tx
            .prepare("SELECT id, superseded_by FROM memories WHERE source=?")?
            .query_map([source], |r| Ok((r.get(0)?, r.get(1)?)))?
            .collect::<rusqlite::Result<_>>()?;
        let survivors: Vec<(i64, i64)> = tx
            .prepare("SELECT id, superseded_by FROM memories WHERE source<>?1 AND superseded_by IN (SELECT id FROM memories WHERE source=?1)")?
            .query_map([source], |r| Ok((r.get(0)?, r.get(1)?)))?
            .collect::<rusqlite::Result<_>>()?;
        let mut revived = Vec::new();
        for (id, mut successor) in survivors {
            // Skip over the versions being erased to the first one that stays.
            while let Some(Some(later)) = next.get(&successor) {
                successor = *later;
            }
            if next.contains_key(&successor) {
                tx.execute("UPDATE memories SET invalid_at=NULL, superseded_by=NULL WHERE id=?", [id])?;
                revived.push(id);
            } else {
                tx.execute("UPDATE memories SET superseded_by=? WHERE id=?", params![successor, id])?;
            }
        }
        let deleted = tx.execute("DELETE FROM memories WHERE source=?", [source])?;
        let mut touched: Vec<i64> = next.into_keys().collect();
        Self::forget_proposal_members(&tx, &touched)?;
        tx.commit()?;
        touched.extend(revived);
        self.note_memory_ids(&db, &touched);
        Ok(deleted)
    }


    /// Credit a fact to whoever stated it last with more authority, so erasing an outside source
    /// never takes a fact the user also stated.
    pub fn set_memory_source(&self, id: i64, source: &str) -> Result<()> {
        self.db().execute("UPDATE memories SET source=? WHERE id=?", params![source, id])?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::Instant;

    const KINDS: &[&str] = &["profile", "preference", "workflow"];
    const ROWS: usize = 12_000;
    const LIMIT: usize = 40;
    const WARM_RUNS: usize = 9;

    fn seed_rank_rows(store: &Store) {
        let db = store.db();
        let tx = db.unchecked_transaction().unwrap();
        {
            let mut insert = tx.prepare("INSERT INTO memories(kind, content, tags, importance, source, created_at, updated_at, confirmed, invalid_at, embedder) VALUES (?1, ?2, '', ?3, 'user', ?4, ?4, ?5, ?6, 'hash-v1')").unwrap();
            for i in 0..ROWS {
                let kind = match i % 5 {
                    0 => "fact",
                    1 => "profile",
                    2 => "preference",
                    3 => "workflow",
                    _ => "profile",
                };
                let confirmed = i64::from(i % 11 != 0);
                let invalid_at = if i % 17 == 0 { Some(1_i64) } else { None };
                let importance = (i % 100) as f64 / 100.0;
                let updated_at = 1_700_000_000_i64 + i as i64;
                insert.execute(params![kind, format!("memory {i}"), importance, updated_at, confirmed, invalid_at]).unwrap();
            }
        }
        tx.commit().unwrap();
    }

    fn ranked_ids(store: &Store, indexed: bool) -> Vec<i64> {
        let db = store.read();
        let marks = vec!["?"; KINDS.len()].join(",");
        let table = if indexed { "memories" } else { "memories NOT INDEXED" };
        let sql = format!("SELECT id FROM {table} WHERE invalid_at IS NULL AND confirmed=1 AND kind IN ({marks}) ORDER BY importance DESC, updated_at DESC, id LIMIT {LIMIT}");
        let mut st = db.prepare(&sql).unwrap();
        st.query_map(rusqlite::params_from_iter(KINDS.iter()), |r| r.get(0)).unwrap().collect::<rusqlite::Result<Vec<_>>>().unwrap()
    }

    fn query_plan(store: &Store) -> String {
        let db = store.read();
        let sql = format!("EXPLAIN QUERY PLAN {}", confirmed_sql(KINDS.len(), LIMIT));
        let mut st = db.prepare(&sql).unwrap();
        let rows: Vec<String> = st.query_map(rusqlite::params_from_iter(KINDS.iter()), |r| r.get::<_, String>(3)).unwrap().collect::<rusqlite::Result<_>>().unwrap();
        rows.join("\n")
    }

    fn median_list_ms(store: &Store) -> f64 {
        for _ in 0..3 {
            let _ = store.list_confirmed_memories(KINDS, LIMIT).unwrap();
        }
        let mut samples = Vec::with_capacity(WARM_RUNS);
        for _ in 0..WARM_RUNS {
            let start = Instant::now();
            let rows = store.list_confirmed_memories(KINDS, LIMIT).unwrap();
            samples.push(start.elapsed().as_secs_f64() * 1000.0);
            assert_eq!(rows.len(), LIMIT);
        }
        samples.sort_by(f64::total_cmp);
        samples[WARM_RUNS / 2]
    }

    #[test]
    fn confirmed_memory_rank_uses_live_index_and_matches_unindexed_order() {
        let store = Store::in_memory().unwrap();
        seed_rank_rows(&store);

        let plan = query_plan(&store);
        assert!(plan.contains("idx_memories_live_rank"), "expected idx_memories_live_rank in plan:\n{plan}");
        assert!(!plan.contains("USE TEMP B-TREE FOR ORDER BY"), "indexed rank still sorted with a temp b-tree:\n{plan}");

        let indexed = store.list_confirmed_memories(KINDS, LIMIT).unwrap();
        let indexed_ids: Vec<i64> = indexed.iter().map(|m| m.id).collect();
        assert_eq!(indexed_ids, ranked_ids(&store, true));
        assert_eq!(indexed_ids, ranked_ids(&store, false), "top-{LIMIT} order must match an unindexed scan");

        store.execute_batch_for_test("DROP INDEX IF EXISTS idx_memories_live_rank;");
        let before_ms = median_list_ms(&store);
        super::super::migrations::to_v21(&store.db()).unwrap();
        let after_ms = median_list_ms(&store);
        let sqlite: String = store.db().query_row("SELECT sqlite_version()", [], |r| r.get(0)).unwrap();
        eprintln!("list_confirmed_memories({LIMIT}) median latency on {ROWS} rows, {WARM_RUNS} warm runs, SQLite {sqlite}: before {before_ms:.3} ms, after {after_ms:.3} ms");
        assert_eq!(store.list_confirmed_memories(KINDS, LIMIT).unwrap().iter().map(|m| m.id).collect::<Vec<_>>(), indexed_ids);
    }
}

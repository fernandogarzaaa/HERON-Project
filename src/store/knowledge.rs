//! Mail, calendars, and other connected-source records.

use super::*;

/// An item from a connected source (an email, a calendar event, a document), indexed locally for lookup.
#[derive(Debug, Clone, Serialize)]
pub struct KnowledgeItem {
    pub id: i64,
    pub source: String,
    pub reference: String,
    pub title: String,
    pub body: String,
    pub ts: i64,
}


#[derive(Clone, Copy)]
pub(crate) struct LearningBatch<'a> {
    pub generation: uuid::Uuid,
    pub items: &'a [&'a KnowledgeItem],
}

impl LearningBatch<'_> {
    pub(crate) fn check(self, store: &Store) -> Result<()> {
        self.check_in(store, &store.db())
    }

    pub(super) fn check_in(self, store: &Store, db: &Connection) -> Result<()> {
        let first = self.items.first().context("No items to learn from.")?;
        if store.learning_generation(&first.source) != self.generation {
            bail!("The source was disconnected during learning. Check its connection and try again.");
        }
        let mut current = db.prepare(
            "SELECT 1 FROM knowledge WHERE id=?1 AND source=?2 AND ref=?3 AND title=?4 AND body=?5 AND digested=0",
        )?;
        for item in self.items {
            if !current.exists(params![item.id, first.source, item.reference, item.title, item.body])? {
                bail!("The source changed during learning. Try again with the latest items.");
            }
        }
        Ok(())
    }

    pub(crate) fn finish(self, store: &Store) -> Result<()> {
        let mut db = store.db();
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        self.check_in(store, &tx)?;
        for item in self.items {
            tx.execute("UPDATE knowledge SET digested=1 WHERE id=?", [item.id])?;
        }
        tx.commit()?;
        Ok(())
    }
}

/// The highest id an item ever had. What looks for new items remembers the last id it saw, so the id
/// of an item that is gone is not given to another.
const LAST_ID: &str = "knowledge_last_id";
const NEXT_ID: &str = "(SELECT 1 + MAX(COALESCE((SELECT MAX(id) FROM knowledge), 0), COALESCE((SELECT CAST(v AS INTEGER) FROM kv WHERE k='knowledge_last_id'), 0)))";

fn note_last_id(db: &Connection) -> Result<()> {
    let highest: i64 = db.query_row("SELECT COALESCE(MAX(id), 0) FROM knowledge", [], |r| r.get(0))?;
    let noted: Option<i64> = db.query_row("SELECT CAST(v AS INTEGER) FROM kv WHERE k=?", [LAST_ID], |r| r.get(0)).optional()?;
    if noted.is_none_or(|n| n < highest) {
        Store::kv_set_in(db, LAST_ID, &highest.to_string())?;
    }
    Ok(())
}

impl Store {
    pub(crate) fn learning_generation(&self, source: &str) -> uuid::Uuid {
        let mut generations = self.pool.learning_generations.lock().unwrap_or_else(|e| e.into_inner());
        *generations.entry(source.to_owned()).or_insert_with(uuid::Uuid::new_v4)
    }

    pub fn knowledge_after(&self, source: &str, after_id: i64, limit: usize) -> Result<Vec<KnowledgeItem>> {
        self.knowledge_rows("SELECT id, source, ref, title, body, ts FROM knowledge WHERE source=?1 AND id>?2 ORDER BY id LIMIT ?3", &[&source, &after_id, &(limit as i64)])
    }


    pub fn max_knowledge_id(&self, source: &str) -> i64 {
        self.read().query_row("SELECT COALESCE(MAX(id),0) FROM knowledge WHERE source=?", [source], |r| r.get(0)).unwrap_or(0)
    }


    // ---------- knowledge (connected sources) ----------

    /// Insert or refresh an item. Returns true when it is new or its content changed.
    pub fn upsert_knowledge(&self, source: &str, reference: &str, title: &str, body: &str, ts: i64) -> Result<bool> {
        let db = self.db();
        let existing: Option<(i64, String, String)> =
            db.query_row("SELECT id, title, body FROM knowledge WHERE source=? AND ref=?", params![source, reference], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?))).optional()?;
        match existing {
            Some((id, t, b)) if t == title && b == body => {
                // Same text, but the date may have moved (a rescheduled event): keep it current
                // without sending the text to be read again.
                db.execute("UPDATE knowledge SET ts=? WHERE id=? AND ts<>?", params![ts, id, ts])?;
                Ok(false)
            }
            Some((id, _, _)) => {
                db.execute("UPDATE knowledge SET title=?, body=?, ts=?, digested=0 WHERE id=?", params![title, body, ts, id])?;
                Ok(true)
            }
            None => {
                db.execute(&format!("INSERT INTO knowledge(id, source, ref, title, body, ts) VALUES ({NEXT_ID},?,?,?,?,?)"), params![source, reference, title, body, ts])?;
                note_last_id(&db)?;
                Ok(true)
            }
        }
    }


    /// Record who sent a mail row and what DMARC said, as the mail source read them. `None` for
    /// either leaves it unknown.
    pub fn set_mail_auth(&self, source: &str, reference: &str, sender: Option<&str>, dmarc_pass: Option<bool>) -> Result<()> {
        self.db().execute("UPDATE knowledge SET sender=?, dmarc_pass=? WHERE source=? AND ref=?", params![sender, dmarc_pass, source, reference])?;
        Ok(())
    }


    /// The sender and DMARC result stored with a knowledge row; both `None` when unknown or absent.
    /// One mail can be stored more than once (IMAP, the Mail app, an OAuth account): when DMARC
    /// failed on any copy of it, every copy reads as failed, so a twin stored with no result cannot
    /// pass for the sender.
    pub fn mail_auth(&self, id: i64) -> (Option<String>, Option<bool>) {
        let (sender, dmarc_pass): (Option<String>, Option<bool>) =
            self.read().query_row("SELECT sender, dmarc_pass FROM knowledge WHERE id=?", [id], |r| Ok((r.get(0)?, r.get(1)?))).optional().ok().flatten().unwrap_or((None, None));
        let Some(address) = sender.as_deref().filter(|_| dmarc_pass != Some(false)) else { return (sender, dmarc_pass) };
        let copies = self.mail_copies(address);
        let groups = mail_groups(&copies);
        let mine = copies.iter().zip(&groups).find(|(c, _)| c.id == id).map(|(_, g)| *g);
        let vetoed = copies.iter().zip(&groups).any(|(c, g)| c.dmarc_failed && Some(*g) == mine);
        (sender, if vetoed { Some(false) } else { dmarc_pass })
    }


    /// How many mails from `sender` are dated in `[from, before)`, leaving out the row `except` and
    /// its other copies, and any mail whose DMARC failed on any copy. A mail stored more than once
    /// counts once.
    pub fn mail_count_from(&self, sender: &str, from: i64, before: i64, except: i64) -> usize {
        let copies = self.mail_copies(sender);
        let groups = mail_groups(&copies);
        let left_out: Vec<usize> = copies.iter().zip(&groups).filter(|(c, _)| c.dmarc_failed || c.id == except).map(|(_, g)| *g).collect();
        let mut mails: Vec<usize> = copies.iter().zip(&groups).filter(|(c, g)| c.ts >= from && c.ts < before && !left_out.contains(g)).map(|(_, g)| *g).collect();
        mails.sort_unstable();
        mails.dedup();
        mails.len()
    }


    /// Atomically replace a bounded provider snapshot. Unchanged records keep
    /// their digested marker; changed content is eligible for learning again.
    /// A failed transaction never removes the previously indexed snapshot.
    pub fn replace_knowledge_snapshot(&self, source: &str, records: &[(String, String, String, i64)]) -> Result<()> {
        let mut db = self.db();
        let tx = db.transaction()?;
        Self::replace_knowledge_in(&tx, source, records)?;
        tx.commit()?;
        Ok(())
    }

    pub(crate) fn checkpoint_sources(&self) -> Result<Vec<String>> {
        let db = self.read();
        let mut query = db.prepare("SELECT substr(k, 13) FROM kv WHERE k GLOB 'source-sync:*' ORDER BY k")?;
        let keys = query.query_map([], |row| row.get(0))?.collect::<rusqlite::Result<_>>()?;
        Ok(keys)
    }

    pub(crate) fn mail_progress_sources(&self) -> Result<Vec<String>> {
        let db = self.read();
        let mut query = db.prepare("SELECT substr(k, 13) FROM kv WHERE k GLOB 'source-sync:*'
            UNION SELECT source FROM knowledge WHERE source GLOB 'google_email:*' OR source GLOB 'microsoft_email:*'")?;
        let keys = query.query_map([], |row| row.get(0))?.collect::<rusqlite::Result<_>>()?;
        Ok(keys)
    }

    pub(crate) fn checkpoint<T: serde::de::DeserializeOwned>(&self, source: &str) -> Result<Option<T>> {
        self.read_checkpoint(&self.read(), source)
    }

    fn read_checkpoint<T: serde::de::DeserializeOwned>(&self, db: &Connection, source: &str) -> Result<Option<T>> {
        let raw: Option<String> = db.query_row("SELECT v FROM kv WHERE k=?", [format!("source-sync:{source}")], |row| row.get(0)).optional()?;
        raw.map(|text| {
            let opened = self.try_open_text(&text)?;
            Ok(serde_json::from_str(&opened)?)
        }).transpose()
    }

    pub(crate) fn update_checkpoint<T: Serialize + serde::de::DeserializeOwned>(
        &self,
        source: &str,
        records: Option<&[(String, String, String, i64)]>,
        change: impl FnOnce(Option<T>) -> Option<T>,
    ) -> Result<()> {
        self.update_checkpoint_with_keys(source, records, &[], change)
    }

    pub(crate) fn update_checkpoint_with_keys<T: Serialize + serde::de::DeserializeOwned>(
        &self,
        source: &str,
        records: Option<&[(String, String, String, i64)]>,
        keys: &[(&str, Option<String>)],
        change: impl FnOnce(Option<T>) -> Option<T>,
    ) -> Result<()> {
        let mut db = self.db();
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        let Some(next) = change(self.read_checkpoint(&tx, source)?) else { return Ok(()) };
        let sealed = self.seal_text(&serde_json::to_string(&next)?)?;
        if let Some(records) = records {
            Self::replace_knowledge_in(&tx, source, records)?;
        }
        Self::kv_set_in(&tx, &format!("source-sync:{source}"), &sealed)?;
        for (key, value) in keys {
            if let Some(value) = value {
                Self::kv_set_in(&tx, key, value)?;
            } else {
                tx.execute("DELETE FROM kv WHERE k=?", [*key])?;
            }
        }
        tx.commit()?;
        Ok(())
    }

    /// Change the checkpoints of `sources`, each with `change` (None leaves it), and put the note that
    /// `note` then gives in the inbox, all or nothing.
    pub(crate) fn update_checkpoints_telling<T: Serialize + serde::de::DeserializeOwned>(
        &self,
        sources: &[String],
        mut change: impl FnMut(T) -> Option<T>,
        note: impl FnOnce() -> Option<(String, String)>,
    ) -> Result<()> {
        let mut db = self.db();
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        for source in sources {
            // One that cannot be read must not keep the others waiting.
            let Ok(Some(old)) = self.read_checkpoint::<T>(&tx, source) else { continue };
            let Some(next) = change(old) else { continue };
            Self::kv_set_in(&tx, &format!("source-sync:{source}"), &self.seal_text(&serde_json::to_string(&next)?)?)?;
        }
        if let Some((title, body)) = note() {
            inbox::insert(&tx, &title, &body)?;
        }
        tx.commit()?;
        Ok(())
    }

    fn replace_knowledge_in(tx: &Connection, source: &str, records: &[(String, String, String, i64)]) -> Result<()> {
        let insert = format!("INSERT INTO knowledge(id,source,ref,title,body,ts,digested)
                 VALUES ({NEXT_ID},?1,?2,?3,?4,?5,0)
                 ON CONFLICT(source,ref) DO UPDATE SET
                   ts=excluded.ts,
                   digested=CASE WHEN knowledge.title=excluded.title
                     AND knowledge.body=excluded.body THEN knowledge.digested ELSE 0 END,
                   title=excluded.title, body=excluded.body
                 WHERE knowledge.title IS NOT excluded.title
                    OR knowledge.body IS NOT excluded.body
                    OR knowledge.ts IS NOT excluded.ts");
        let mut insert = tx.prepare(&insert)?;
        for (reference, title, body, ts) in records {
            insert.execute(params![source, reference, title, body, ts])?;
        }
        note_last_id(tx)?;
        // Rows the new snapshot no longer holds go, one by one, so a large snapshot never runs
        // into the limit on values in one statement.
        let kept: std::collections::HashSet<&str> = records.iter().map(|row| row.0.as_str()).collect();
        let gone: Vec<i64> = {
            let mut q = tx.prepare("SELECT id, ref FROM knowledge WHERE source=?1")?;
            let rows = q.query_map([source], |r| Ok((r.get::<_, i64>(0)?, r.get::<_, String>(1)?)))?;
            rows.filter_map(|r| r.ok()).filter(|(_, reference)| !kept.contains(reference.as_str())).map(|(id, _)| id).collect()
        };
        for id in gone {
            tx.execute("DELETE FROM knowledge WHERE id=?1", [id])?;
        }
        Ok(())
    }


    pub fn search_knowledge(&self, match_expr: &str, source: Option<&str>, limit: usize) -> Result<Vec<KnowledgeItem>> {
        self.knowledge_rows(
            "SELECT k.id, k.source, k.ref, k.title, k.body, k.ts FROM knowledge_fts f JOIN knowledge k ON k.id=f.rowid
             WHERE knowledge_fts MATCH ?1 AND (?2 IS NULL OR k.source=?2) ORDER BY bm25(knowledge_fts) LIMIT ?3",
            &[&match_expr, &source, &(limit as i64)],
        )
    }


    /// Items of a source, newest first. `undigested_only` = not yet learned from.
    pub(crate) fn search_excerpts(&self, expr: &str, source: &str, references: Option<&str>, limit: usize) -> Result<Vec<KnowledgeItem>> {
        self.knowledge_rows(
            "SELECT k.id, k.source, k.ref, k.title, snippet(knowledge_fts, 1, '', '', '…', 24), k.ts
             FROM knowledge_fts f JOIN knowledge k ON k.id=f.rowid
             WHERE knowledge_fts MATCH ?1 AND k.source=?2 AND (?3 IS NULL OR k.ref IN (SELECT value FROM json_each(?3)))
             ORDER BY bm25(knowledge_fts) LIMIT ?4",
            &[&expr, &source, &references, &(limit as i64)],
        )
    }

    pub(crate) fn count_references(&self, source: &str, references: &str) -> Result<usize> {
        let count = self.read().query_row(
            "SELECT COUNT(*) FROM knowledge WHERE source=?1 AND ref IN (SELECT value FROM json_each(?2))",
            params![source, references], |row| row.get::<_, i64>(0),
        )?;
        Ok(usize::try_from(count)?)
    }

    pub fn knowledge_of(&self, source: &str, undigested_only: bool, limit: usize) -> Result<Vec<KnowledgeItem>> {
        self.knowledge_rows(
            "SELECT id, source, ref, title, body, ts FROM knowledge WHERE source=?1 AND (?2=0 OR digested=0) ORDER BY ts DESC LIMIT ?3",
            &[&source, &(undigested_only as i64), &(limit as i64)],
        )
    }


    /// Items of a source whose time falls in a window, soonest first (calendar lookups).
    pub fn knowledge_between(&self, source: &str, from: i64, to: i64, limit: usize) -> Result<Vec<KnowledgeItem>> {
        self.knowledge_rows(
            "SELECT id, source, ref, title, body, ts FROM knowledge WHERE source=?1 AND ts>=?2 AND ts<=?3 ORDER BY ts LIMIT ?4",
            &[&source, &from, &to, &(limit as i64)],
        )
    }


    pub fn mark_digested(&self, ids: &[i64]) {
        let db = self.db();
        for id in ids {
            let _ = db.execute("UPDATE knowledge SET digested=1 WHERE id=?", [id]);
        }
    }


    pub(crate) fn knowledge_sources(&self) -> Result<Vec<(String, usize)>> {
        let db = self.read();
        let mut stmt = db.prepare("SELECT source,COUNT(*) FROM knowledge GROUP BY source")?;
        let rows = stmt.query_map([], |r| Ok((r.get(0)?, r.get::<_, i64>(1)?)))?;
        rows.map(|row| {
            let (source, count) = row?;
            Ok((source, usize::try_from(count)?))
        }).collect()
    }

    pub fn knowledge_count(&self, source: &str) -> i64 {
        self.read().query_row("SELECT COUNT(*) FROM knowledge WHERE source=?", [source], |r| r.get(0)).unwrap_or(0)
    }


    /// Items in a source family: the bare `base`, or `base:` followed by an account ID. Not a `LIKE`
    /// pattern, because `_` in `google_email` is a `LIKE` wildcard.
    pub fn knowledge_count_family(&self, base: &str) -> i64 {
        self.read().query_row(&format!("SELECT COUNT(*) FROM knowledge WHERE {}", family_match("source", "?1")), [base], |r| r.get(0)).unwrap_or(0)
    }


    /// As `search_knowledge`, over every source in the given families, in one ranked query.
    pub fn search_knowledge_families(&self, match_expr: &str, bases: &[&str], limit: usize) -> Result<Vec<KnowledgeItem>> {
        let families = (0..bases.len()).map(|i| family_match("k.source", &format!("?{}", i + 2))).collect::<Vec<_>>().join(" OR ");
        let families = if families.is_empty() { "0".to_string() } else { families };
        let sql = format!(
            "SELECT k.id, k.source, k.ref, k.title, k.body, k.ts FROM knowledge_fts f JOIN knowledge k ON k.id=f.rowid
             WHERE knowledge_fts MATCH ?1 AND ({families}) ORDER BY bm25(knowledge_fts) LIMIT ?{}",
            bases.len() + 2
        );
        let limit = limit as i64;
        let mut args: Vec<&dyn rusqlite::ToSql> = vec![&match_expr];
        args.extend(bases.iter().map(|s| s as &dyn rusqlite::ToSql));
        args.push(&limit);
        self.knowledge_rows(&sql, &args)
    }


    /// As `knowledge_between`, over a source family.
    pub fn knowledge_between_family(&self, base: &str, from: i64, to: i64, limit: usize) -> Result<Vec<KnowledgeItem>> {
        self.knowledge_rows(
            &format!("SELECT id, source, ref, title, body, ts FROM knowledge WHERE {} AND ts>=?2 AND ts<=?3 ORDER BY ts LIMIT ?4", family_match("source", "?1")),
            &[&base, &from, &to, &(limit as i64)],
        )
    }

    pub(crate) fn newest_knowledge_between_family(&self, base: &str, from: i64, to: i64, limit: usize) -> Result<Vec<KnowledgeItem>> {
        self.knowledge_rows(
            &format!("SELECT id, source, ref, title, body, ts FROM knowledge WHERE {} AND ts>=?2 AND ts<=?3 ORDER BY ts DESC, id ASC LIMIT ?4", family_match("source", "?1")),
            &[&base, &from, &to, &(limit as i64)],
        )
    }


    pub(crate) fn knowledge_count_between_family(&self, base: &str, from: i64, to: i64) -> Result<i64> {
        Ok(self.read().query_row(&format!("SELECT count(*) FROM knowledge WHERE {} AND ts>=?2 AND ts<=?3", family_match("source", "?1")), params![base, from, to], |r| r.get(0))?)
    }

    /// Rename sources in one transaction: for each `(old, new)`, items and memories move from `old` to
    /// `new`, and memory tags equal to `old` become `new`. An `old` item whose reference `new` already
    /// has is dropped, keeping the one already renamed. Returns (items renamed, memories renamed).
    pub fn rename_sources(&self, pairs: &[(&str, &str)]) -> Result<(usize, usize)> {
        let mut db = self.db();
        let tx = db.transaction()?;
        let (mut items, mut memories) = (0, 0);
        for (old, new) in pairs {
            tx.execute("DELETE FROM knowledge WHERE source=?1 AND ref IN (SELECT ref FROM knowledge WHERE source=?2)", params![old, new])?;
            items += tx.execute("UPDATE knowledge SET source=?2 WHERE source=?1", params![old, new])?;
            memories += tx.execute("UPDATE memories SET source=?2 WHERE source=?1", params![old, new])?;
            tx.execute("UPDATE memories SET tags=?2 WHERE tags=?1", params![old, new])?;
        }
        tx.commit()?;
        Ok((items, memories))
    }


    /// The one-time copy made before the multi-account upgrade. Nothing is done, and `None` returned,
    /// for a store in memory or when a usable copy is already there (one that opens and passes the
    /// damage check, and holds Heron's tables), so a retry never replaces the true pre-upgrade copy.
    /// A copy that isn't usable is left where it is and a new one is made. These copies are never pruned.
    pub fn backup_before_multi_account(&self) -> Result<Option<PathBuf>> {
        let Some(path) = &self.path else { return Ok(None) };
        if let Ok(entries) = std::fs::read_dir(backup_dir(path)) {
            for entry in entries.flatten() {
                let name = entry.file_name().to_string_lossy().to_string();
                if !(name.starts_with("heron-before-multi-account-") && name.ends_with(".db")) {
                    continue;
                }
                let usable = crate::test_isolation::open_connection_with_flags(entry.path(), rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY)
                    .ok()
                    .is_some_and(|c| damage(&c).is_ok_and(|d| d.is_empty()) && has_data(&c).unwrap_or(false));
                if usable {
                    return Ok(None);
                }
            }
        }
        let db = self.db();
        snapshot(&db, path, "before-multi-account").map(Some)
    }

    /// As `search_knowledge`, over every source but one.
    pub fn search_knowledge_except(&self, match_expr: &str, source: &str, limit: usize) -> Result<Vec<KnowledgeItem>> {
        self.knowledge_rows(
            "SELECT k.id, k.source, k.ref, k.title, k.body, k.ts FROM knowledge_fts f JOIN knowledge k ON k.id=f.rowid
             WHERE knowledge_fts MATCH ?1 AND k.source<>?2 ORDER BY bm25(knowledge_fts) LIMIT ?3",
            &[&match_expr, &source, &(limit as i64)],
        )
    }

    /// The references a source has.
    pub fn knowledge_refs(&self, source: &str) -> Result<Vec<String>> {
        let db = self.read();
        let mut st = db.prepare("SELECT ref FROM knowledge WHERE source=?")?;
        let refs = st.query_map([source], |r| r.get(0))?.collect::<rusqlite::Result<_>>()?;
        Ok(refs)
    }

    pub(crate) fn knowledge_refs_after(&self, source: &str, after: &str) -> Result<Vec<String>> {
        let db = self.read();
        let mut st = db.prepare("SELECT ref FROM knowledge WHERE source=? AND ref>? ORDER BY ref LIMIT 256")?;
        let refs = st.query_map(params![source, after], |r| r.get(0))?.collect::<rusqlite::Result<_>>()?;
        Ok(refs)
    }

    pub(crate) fn remove_knowledge_refs(&self, source: &str, references: &[String]) -> Result<()> {
        if !references.is_empty() {
            self.db().execute(
                "DELETE FROM knowledge WHERE source=?1 AND ref IN (SELECT value FROM json_each(?2))",
                params![source, serde_json::to_string(references)?],
            )?;
        }
        Ok(())
    }

    pub fn remove_knowledge(&self, source: &str, reference: &str) -> Result<()> {
        self.db().execute("DELETE FROM knowledge WHERE source=? AND ref=?", params![source, reference])?;
        Ok(())
    }

    pub fn clear_knowledge(&self, source: &str) -> Result<usize> {
        let mut db = self.db();
        let tx = db.transaction()?;
        tx.execute("DELETE FROM kv WHERE k=?", [format!("source-sync:{source}")])?;
        let count = tx.execute("DELETE FROM knowledge WHERE source=?", [source])?;
        tx.commit()?;
        self.pool.learning_generations.lock().unwrap_or_else(|e| e.into_inner()).remove(source);
        Ok(count)
    }


    /// Items of a source family added after `after_id`, oldest first (new mail for suggestion cards).
    pub fn knowledge_after_family(&self, base: &str, after_id: i64, limit: usize) -> Result<Vec<KnowledgeItem>> {
        self.knowledge_rows(
            &format!("SELECT id, source, ref, title, body, ts FROM knowledge WHERE {} AND id>?2 ORDER BY id LIMIT ?3", family_match("source", "?1")),
            &[&base, &after_id, &(limit as i64)],
        )
    }


    /// The newest knowledge id of all, so a pass can move its cursor past what it has read.
    pub fn max_knowledge_id_all(&self) -> i64 {
        self.read().query_row("SELECT COALESCE(MAX(id),0) FROM knowledge", [], |r| r.get(0)).unwrap_or(0)
    }


    /// The newest knowledge id of a source family: the bare base and every `base:<account>`.
    pub fn max_knowledge_id_family(&self, base: &str) -> i64 {
        self.read().query_row(&format!("SELECT COALESCE(MAX(id),0) FROM knowledge WHERE {}", family_match("source", "?1")), [base], |r| r.get(0)).unwrap_or(0)
    }
}

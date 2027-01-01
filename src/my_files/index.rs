//! The index: `files-index.db` in Heron's folder. It is kept apart from `heron.db` because it can be
//! made again from the files, so it needs no upgrade steps and is in no backup.

use super::passages::Passage;
use anyhow::{Context, Result};
use rusqlite::{params, Connection, OptionalExtension};
use std::path::{Path, PathBuf};

const FILE: &str = "files-index.db";
/// A file with another number is thrown away and made again.
const FORMAT: i64 = 1;

const SCHEMA: &str = "
CREATE TABLE files(
  id INTEGER PRIMARY KEY, folder TEXT NOT NULL, path TEXT NOT NULL UNIQUE, name TEXT NOT NULL,
  stamp TEXT NOT NULL, left_out TEXT, passages INTEGER NOT NULL DEFAULT 0);
CREATE TABLE passages(
  id INTEGER PRIMARY KEY, file INTEGER NOT NULL REFERENCES files(id) ON DELETE CASCADE, number INTEGER NOT NULL,
  place TEXT NOT NULL, name TEXT NOT NULL, heading TEXT NOT NULL, body TEXT NOT NULL, UNIQUE(file, number));
CREATE VIRTUAL TABLE passages_fts USING fts5(name, heading, body, content='passages', content_rowid='id', tokenize='porter unicode61 remove_diacritics 2');
INSERT INTO passages_fts(passages_fts, rank) VALUES('secure-delete', 1);
CREATE TRIGGER passages_in AFTER INSERT ON passages BEGIN
  INSERT INTO passages_fts(rowid, name, heading, body) VALUES (new.id, new.name, new.heading, new.body); END;
CREATE TRIGGER passages_out AFTER DELETE ON passages BEGIN
  INSERT INTO passages_fts(passages_fts, rowid, name, heading, body) VALUES('delete', old.id, old.name, old.heading, old.body); END;
CREATE TABLE shown(
  session TEXT NOT NULL, mark INTEGER NOT NULL, path TEXT NOT NULL, folder TEXT NOT NULL, name TEXT NOT NULL,
  number INTEGER NOT NULL, place TEXT NOT NULL, heading TEXT NOT NULL, quote TEXT NOT NULL, ts INTEGER NOT NULL,
  PRIMARY KEY(session, mark));
";

/// One passage, and the file it stands in.
#[derive(Debug, Clone, PartialEq)]
pub struct Hit {
    pub path: String,
    pub folder: String,
    /// The path inside the chosen folder, with `/` between its parts.
    pub name: String,
    /// Its place in the file's passages, from 0.
    pub number: usize,
    pub place: String,
    pub heading: String,
    pub text: String,
}

impl Hit {
    /// "Contracts/lease.pdf, page 3, under “Deposit”".
    pub fn label(&self) -> String {
        let mut out = self.name.clone();
        if !self.place.is_empty() {
            out.push_str(&format!(", {}", self.place));
        }
        if !self.heading.is_empty() {
            let columns = self.place.starts_with("sheet ") || self.place.starts_with("row");
            out.push_str(&if columns { format!(", columns: {}", self.heading) } else { format!(", under “{}”", self.heading) });
        }
        out
    }
}

fn hit(r: &rusqlite::Row) -> rusqlite::Result<Hit> {
    Ok(Hit { path: r.get(0)?, folder: r.get(1)?, name: r.get(2)?, number: r.get::<_, i64>(3)? as usize, place: r.get(4)?, heading: r.get(5)?, text: r.get(6)? })
}

/// How many files a folder holds.
#[derive(Debug, Clone, Default, PartialEq, serde::Serialize)]
pub struct Counts {
    pub files: i64,
    pub left_out: i64,
    pub incomplete: bool,
}

pub struct Index {
    db: Connection,
}

impl Index {
    fn path(home: &Path) -> PathBuf {
        home.join(FILE)
    }

    pub fn is_there(home: &Path) -> bool {
        Self::path(home).exists()
    }

    /// The index if there is one. Asking never makes one.
    pub(crate) fn for_search(home: &Path) -> Result<Option<Index>> {
        if !Self::is_there(home) {
            return Ok(None);
        }
        let path = Self::path(&dunce::canonicalize(home)?);
        anyhow::ensure!(std::fs::symlink_metadata(&path)?.is_file(), "The file index is unavailable.");
        let db = crate::test_isolation::open_connection_with_flags(
            path,
            rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY | rusqlite::OpenFlags::SQLITE_OPEN_NOFOLLOW,
        )?;
        Ok(Some(Index { db }))
    }

    pub fn existing(home: &Path) -> Result<Option<Index>> {
        if Self::is_there(home) { Self::open(home).map(Some) } else { Ok(None) }
    }

    pub fn open(home: &Path) -> Result<Index> {
        let path = Self::path(home);
        match Self::open_at(&path) {
            Ok(index) => Ok(index),
            // Damaged. Everything in it can be read from the files again.
            Err(e) if matches!(e.sqlite_error_code(), Some(rusqlite::ErrorCode::NotADatabase | rusqlite::ErrorCode::DatabaseCorrupt)) => {
                Self::remove(&path)?;
                Self::open_at(&path).context("could not make the index of your files")
            }
            Err(e) => Err(e).context("could not open the index of your files"),
        }
    }

    fn remove(path: &Path) -> Result<()> {
        for end in ["", "-wal", "-shm"] {
            let part = PathBuf::from(format!("{}{end}", path.display()));
            if part.exists() {
                std::fs::remove_file(part)?;
            }
        }
        Ok(())
    }

    fn open_at(path: &Path) -> rusqlite::Result<Index> {
        // Made readable by this user only before anything is written to it.
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            let _ = std::fs::OpenOptions::new().create(true).append(true).mode(0o600).open(path);
        }
        let mut db = crate::test_isolation::open_connection(path)?;
        db.busy_timeout(std::time::Duration::from_secs(10))?;
        db.execute_batch("PRAGMA journal_mode=WAL; PRAGMA foreign_keys=ON; PRAGMA secure_delete=ON; PRAGMA synchronous=NORMAL;")?;
        let format = |db: &Connection| db.query_row("PRAGMA user_version", [], |r| r.get::<_, i64>(0));
        if format(&db)? != FORMAT {
            let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
            // Another Heron may have made it while this one waited.
            if format(&tx)? != FORMAT {
                tx.execute_batch(
                    "DROP TABLE IF EXISTS passages_fts; DROP TABLE IF EXISTS passages; DROP TABLE IF EXISTS files;
                     DROP TABLE IF EXISTS shown; DROP TABLE IF EXISTS unfinished_scans; DROP TABLE IF EXISTS folder_targets;
                     DROP TABLE IF EXISTS read_in_part;",
                )?;
                tx.execute_batch(SCHEMA)?;
                tx.pragma_update(None, "user_version", FORMAT)?;
                tx.pragma_update(None, "application_id", (uuid::Uuid::new_v4().as_u128() as i32 & i32::MAX).max(1))?;
            }
            tx.commit()?;
        }
        db.execute_batch(
            "CREATE TABLE IF NOT EXISTS unfinished_scans(folder TEXT PRIMARY KEY) WITHOUT ROWID;
             CREATE TABLE IF NOT EXISTS folder_targets(folder TEXT PRIMARY KEY, target TEXT NOT NULL) WITHOUT ROWID;
             CREATE TABLE IF NOT EXISTS read_in_part(file INTEGER PRIMARY KEY REFERENCES files(id) ON DELETE CASCADE);
             CREATE INDEX IF NOT EXISTS files_by_folder ON files(folder, left_out);
             CREATE INDEX IF NOT EXISTS files_omitted ON files(left_out, name) WHERE left_out IS NOT NULL;",
        )?;
        Ok(Index { db })
    }

    // ---------- files ----------

    /// What was last seen of a file: its size and time, as [`super::sync`] writes them.
    pub fn stamp(&self, path: &str) -> Result<Option<String>> {
        Ok(self.db.query_row("SELECT stamp FROM files WHERE path=?", [path], |r| r.get(0)).optional()?)
    }

    pub(super) fn matching_owner(&self, path: &str, stamp: &str) -> Result<Option<String>> {
        let mut st = self.db.prepare("SELECT folder FROM files WHERE path=? AND stamp=?")?;
        Ok(st.query_row(params![path, stamp], |r| r.get(0)).optional()?)
    }

    pub(super) fn matches_passage(&self, expected: &Hit, stamp: &str) -> Result<bool> {
        let mut st = self.db.prepare(
            "SELECT f.path, f.folder, f.name, p.number, p.place, p.heading, p.body
             FROM files f JOIN passages p ON p.file=f.id
             WHERE f.path=? AND p.number=? AND f.stamp=?",
        )?;
        let current = st.query_row(params![expected.path, expected.number as i64, stamp], hit).optional()?;
        Ok(current.as_ref() == Some(expected))
    }

    /// Put a file's passages in place of what the index had for it. `in_part`: the file goes on after them.
    pub fn put(&mut self, folder: &str, path: &str, name: &str, stamp: &str, passages: &[Passage], in_part: bool) -> Result<()> {
        let tx = self.db.transaction()?;
        tx.execute("DELETE FROM files WHERE path=?", [path])?;
        tx.execute("INSERT INTO files(folder, path, name, stamp, passages) VALUES (?,?,?,?,?)", params![folder, path, name, stamp, passages.len() as i64])?;
        let file = tx.last_insert_rowid();
        if in_part {
            tx.execute("INSERT INTO read_in_part(file) VALUES (?)", [file])?;
        }
        {
            let mut insert = tx.prepare("INSERT INTO passages(file, number, place, name, heading, body) VALUES (?,?,?,?,?,?)")?;
            for (n, p) in passages.iter().enumerate() {
                insert.execute(params![file, n as i64, p.place, name, p.heading, p.text])?;
            }
        }
        tx.commit()?;
        Ok(())
    }

    /// Note a file that is not read, and why. What the index had of it goes, quotes included.
    pub fn leave_out(&mut self, folder: &str, path: &str, name: &str, stamp: &str, why: &str) -> Result<()> {
        let tx = self.db.transaction()?;
        tx.execute("DELETE FROM files WHERE path=?", [path])?;
        tx.execute("UPDATE shown SET quote='', heading='' WHERE path=?", [path])?;
        tx.execute("INSERT INTO files(folder, path, name, stamp, left_out) VALUES (?,?,?,?,?)", params![folder, path, name, stamp, why])?;
        tx.commit()?;
        Ok(())
    }

    /// A file that is gone. Answers that quoted it keep their quote.
    pub fn drop_file(&mut self, path: &str) -> Result<()> {
        self.db.execute("DELETE FROM files WHERE path=?", [path])?;
        Ok(())
    }

    /// A folder the owner removed. What was quoted from it is forgotten too.
    pub fn drop_folder(&mut self, folder: &str) -> Result<()> {
        let tx = self.db.transaction()?;
        tx.execute("DELETE FROM files WHERE folder=?", [folder])?;
        tx.execute("DELETE FROM unfinished_scans WHERE folder=?", [folder])?;
        tx.execute("DELETE FROM folder_targets WHERE folder=?", [folder])?;
        tx.execute("UPDATE shown SET quote='', heading='' WHERE folder=?", [folder])?;
        tx.commit()?;
        self.compact()
    }

    fn compact(&self) -> Result<()> {
        // The write-ahead log would keep the deleted text until it is next written over.
        self.db.execute_batch("INSERT INTO passages_fts(passages_fts) VALUES('optimize'); VACUUM; PRAGMA wal_checkpoint(TRUNCATE);")?;
        Ok(())
    }

    pub fn folders(&self) -> Result<Vec<String>> {
        let mut st = self.db.prepare(
            "SELECT folder FROM files UNION SELECT folder FROM shown WHERE quote<>''
             UNION SELECT folder FROM unfinished_scans UNION SELECT folder FROM folder_targets",
        )?;
        let rows = st.query_map([], |r| r.get(0))?.collect::<rusqlite::Result<_>>()?;
        Ok(rows)
    }

    pub(crate) fn bind_folder(&self, folder: &str, real: &Path) -> Result<bool> {
        let Some(target) = real.to_str() else { return Ok(false) };
        let tx = self.db.unchecked_transaction()?;
        let added = tx.execute(
            "INSERT OR IGNORE INTO folder_targets(folder, target)
             VALUES (?1, CASE WHEN EXISTS(SELECT 1 FROM files WHERE folder=?1) THEN ?1 ELSE ?2 END)",
            params![folder, target],
        )?;
        if added > 0 {
            tx.execute("INSERT OR IGNORE INTO unfinished_scans(folder) VALUES (?)", [folder])?;
        }
        tx.commit()?;
        self.is_target(Path::new(folder), real)
    }

    pub(crate) fn is_target(&self, folder: &Path, real: &Path) -> Result<bool> {
        let Some(key) = folder.to_str() else { return Ok(false) };
        let mut st = self.db.prepare("SELECT target FROM folder_targets WHERE folder=?")?;
        let saved = st.query_row([key], |row| row.get::<_, String>(0)).optional()?;
        let target = saved.as_deref().map(Path::new).unwrap_or(folder);
        Ok(dunce::simplified(target) == dunce::simplified(real))
    }

    pub(super) fn begin_scan(&self, folder: &str) -> Result<bool> {
        self.db.execute("INSERT OR IGNORE INTO unfinished_scans(folder) VALUES (?)", [folder])?;
        self.db.execute_batch("CREATE TEMP TABLE IF NOT EXISTS pending_files(id INTEGER PRIMARY KEY); DELETE FROM pending_files;")?;
        Ok(self.db.execute("INSERT INTO pending_files SELECT id FROM files WHERE folder=?", [folder])? > 0)
    }

    pub(super) fn seen(&self, path: &str) -> Result<()> {
        self.db.prepare("DELETE FROM pending_files WHERE id=(SELECT id FROM files WHERE path=?)")?.execute([path])?;
        Ok(())
    }

    pub(super) fn finish_scan(&mut self, folder: &str) -> Result<()> {
        let tx = self.db.transaction()?;
        tx.execute("DELETE FROM files WHERE folder=? AND id IN (SELECT id FROM pending_files)", [folder])?;
        tx.execute("DELETE FROM unfinished_scans WHERE folder=?", [folder])?;
        tx.commit()?;
        Ok(())
    }

    pub fn paths_in(&self, folder: &str) -> Result<Vec<String>> {
        let mut st = self.db.prepare("SELECT path FROM files WHERE folder=?")?;
        let rows = st.query_map([folder], |r| r.get(0))?.collect::<rusqlite::Result<_>>()?;
        Ok(rows)
    }

    pub fn is_ready(&self, path: &str) -> Result<bool> {
        let mut st = self.db.prepare("SELECT 1 FROM files WHERE path=? AND left_out IS NULL")?;
        Ok(st.exists([path])?)
    }

    pub(super) fn confirm_summary(&self, path: &str, pending: &str, stamp: &str) -> Result<()> {
        self.db.prepare("UPDATE files SET stamp=? WHERE path=? AND stamp=?")?.execute(params![stamp, path, pending])?;
        Ok(())
    }

    /// Whether only the first part of a file is in the index.
    pub fn is_in_part(&self, path: &str) -> Result<bool> {
        let mut st = self.db.prepare("SELECT 1 FROM read_in_part WHERE file=(SELECT id FROM files WHERE path=?)")?;
        Ok(st.exists([path])?)
    }

    /// The files of `folders` that are only read in part, as (folder, name).
    pub(crate) fn in_part(&self, folders: &[String], limit: usize) -> Result<Vec<(String, String)>> {
        let mut st = self.db.prepare("SELECT folder, name FROM files JOIN read_in_part ON file=id WHERE folder IN (SELECT value FROM json_each(?)) ORDER BY name LIMIT ?")?;
        let rows = st.query_map(params![serde_json::to_string(folders)?, limit as i64], |r| Ok((r.get(0)?, r.get(1)?)))?.collect::<rusqlite::Result<_>>()?;
        Ok(rows)
    }

    pub(super) fn ready_after(&self, after: &str) -> Result<Vec<String>> {
        let mut st = self.db.prepare("SELECT path FROM files WHERE path>? AND left_out IS NULL ORDER BY path LIMIT 256")?;
        let rows = st.query_map([after], |r| r.get(0))?.collect::<rusqlite::Result<_>>()?;
        Ok(rows)
    }

    /// The folder and name of a file the index knows.
    pub fn place_of(&self, path: &str) -> Result<Option<(String, String)>> {
        Ok(self.db.query_row("SELECT folder, name FROM files WHERE path=?", [path], |r| Ok((r.get(0)?, r.get(1)?))).optional()?)
    }

    pub(super) fn pending_scan(&self, folders: &[String]) -> Result<bool> {
        Ok(self.db.query_row(
            "SELECT EXISTS(SELECT 1 FROM json_each(?1) AS f
             WHERE f.value IN (SELECT folder FROM unfinished_scans)
                OR NOT EXISTS (SELECT 1 FROM folder_targets WHERE folder=f.value))",
            [serde_json::to_string(folders)?],
            |row| row.get(0),
        )?)
    }

    pub fn counts(&self, folder: &str) -> Result<Counts> {
        Ok(self.db.query_row(
            "SELECT count(*) - count(left_out), count(left_out),
             EXISTS(SELECT 1 FROM unfinished_scans WHERE folder=?1) OR NOT EXISTS(SELECT 1 FROM folder_targets WHERE folder=?1)
             FROM files WHERE folder=?1",
            [folder],
            |r| Ok(Counts { files: r.get(0)?, left_out: r.get(1)?, incomplete: r.get(2)? }),
        )?)
    }

    /// Files left out: (folder, name, why).
    pub fn left_out(&self, limit: usize) -> Result<Vec<(String, String, String)>> {
        self.left_out_for(None, limit)
    }

    pub(crate) fn left_out_for(&self, folders: Option<&[String]>, limit: usize) -> Result<Vec<(String, String, String)>> {
        let selected = folders.map(serde_json::to_string).transpose()?;
        let mut st = self.db.prepare(
            "SELECT folder, name, left_out FROM files WHERE left_out IS NOT NULL
             AND (?1 IS NULL OR folder IN (SELECT value FROM json_each(?1))) ORDER BY left_out, name LIMIT ?2",
        )?;
        let rows = st.query_map(params![selected, limit as i64], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))?.collect::<rusqlite::Result<_>>()?;
        Ok(rows)
    }

    /// Files whose name holds `part`, as (path, name). An exact name or path wins alone.
    pub fn files_named(&self, part: &str) -> Result<Vec<(String, String)>> {
        self.files_named_if(part, 200, |_, _| true)
    }

    pub(super) fn files_named_if(&self, part: &str, limit: usize, available: impl Fn(&str, &str) -> bool) -> Result<Vec<(String, String)>> {
        if part.is_empty() {
            return Ok(vec![]);
        }
        let mut st = self.db.prepare(
            // The end of a path counts too, so a file can be told from one of the same name in another folder.
            "SELECT path, name, folder, CASE WHEN path=?1 THEN 3 WHEN name=?1 COLLATE NOCASE THEN 2 WHEN at_end THEN 1 ELSE 0 END AS exact_name
             FROM (SELECT *, instr(?1, '/') > 0 AND substr(lower(replace(path, '\\', '/')), -length(?1) - 1) = '/' || lower(?1) AS at_end FROM files WHERE left_out IS NULL)
             WHERE instr(lower(name), lower(?1)) > 0 OR path=?1 OR at_end
             ORDER BY exact_name DESC, name, path",
        )?;
        let mut cursor = st.query([part])?;
        let mut rows = Vec::new();
        let mut exact = 0;
        while let Some(row) = cursor.next()? {
            let exact_name = row.get::<_, i64>(3)?;
            if exact > exact_name {
                break;
            }
            let path = row.get::<_, String>(0)?;
            if available(&row.get::<_, String>(2)?, &path) {
                exact = exact_name;
                rows.push((path, row.get(1)?));
                if rows.len() == limit {
                    break;
                }
            }
        }
        Ok(rows)
    }

    // ---------- passages ----------

    /// The best passages for a question, best first.
    pub fn search(&self, query: &str, limit: usize) -> Result<Vec<Hit>> {
        self.search_if(query, None, limit, |_| Ok(true))
    }

    pub(crate) fn search_if(
        &self,
        query: &str,
        folders: Option<&[String]>,
        limit: usize,
        accept: impl FnMut(&Hit) -> Result<bool>,
    ) -> Result<Vec<Hit>> {
        self.search_words_if(&crate::memory::tokenize(query), folders, limit, accept)
    }

    pub(crate) fn search_words_if(
        &self,
        words: &[String],
        folders: Option<&[String]>,
        limit: usize,
        mut accept: impl FnMut(&Hit) -> Result<bool>,
    ) -> Result<Vec<Hit>> {
        const FIELDS: &str = "f.path, f.folder, f.name, p.number, p.place, p.heading, p.body";
        const SELECTED: &str = "(?2 IS NULL OR f.folder IN (SELECT value FROM json_each(?2)))";
        if words.is_empty() || limit == 0 || folders.is_some_and(<[String]>::is_empty) {
            return Ok(vec![]);
        }
        let selected = folders.map(serde_json::to_string).transpose()?;
        let mut found = vec![];
        let mut collect = |mut cursor: rusqlite::Rows<'_>| -> Result<usize> {
            while let Some(row) = cursor.next()? {
                let candidate = hit(row)?;
                if accept(&candidate)? {
                    found.push(candidate);
                    if found.len() == limit {
                        break;
                    }
                }
            }
            Ok(found.len())
        };
        let any = words.iter().map(|w| format!("\"{}\"", w.replace('"', ""))).collect::<Vec<_>>().join(" OR ");
        let sql = format!(
            "SELECT {FIELDS} FROM passages_fts x CROSS JOIN passages p ON p.id=x.rowid CROSS JOIN files f ON f.id=p.file
             WHERE passages_fts MATCH ?1 AND {SELECTED} AND rank MATCH 'bm25(4.0, 2.0, 1.0)' ORDER BY rank"
        );
        let mut st = self.db.prepare(&sql)?;
        if collect(st.query(params![any, selected])?)? > 0 {
            return Ok(found);
        }
        // Chinese, Japanese and Thai are written without spaces, so the index holds whole clauses as
        // one word. A part of a word is found this way too.
        let sql = format!(
            "SELECT {FIELDS} FROM passages p JOIN files f ON f.id=p.file
             WHERE {SELECTED} AND (instr(lower(p.body), ?1) > 0 OR instr(lower(p.name), ?1) > 0)
             AND NOT EXISTS (SELECT 1 FROM json_each(?3) WHERE instr(lower(p.body), value) > 0 OR instr(lower(p.name), value) > 0)"
        );
        let mut st = self.db.prepare(&sql)?;
        let mut earlier = vec![];
        for word in words.iter().filter(|w| w.chars().count() >= if w.is_ascii() { 4 } else { 2 }).take(6) {
            if collect(st.query(params![word, selected, serde_json::to_string(&earlier)?])?)? == limit {
                break;
            }
            earlier.push(word);
        }
        Ok(found)
    }

    /// Up to `limit` passages of a file from number `start`, and how many it has in all.
    pub fn passages_from(&self, path: &str, start: usize, limit: usize) -> Result<(Vec<Hit>, usize)> {
        let mut st = self.db.prepare(
            "SELECT f.path, f.folder, f.name, p.number, p.place, p.heading, p.body FROM passages p JOIN files f ON f.id=p.file
             WHERE f.path=? AND p.number>=? ORDER BY p.number LIMIT ?",
        )?;
        let hits = st.query_map(params![path, start as i64, limit as i64], hit)?.collect::<rusqlite::Result<_>>()?;
        let total: Option<i64> = self.db.query_row("SELECT passages FROM files WHERE path=?", [path], |r| r.get(0)).optional()?;
        Ok((hits, total.unwrap_or(0) as usize))
    }

    // ---------- what a conversation was shown ----------

    /// A number that names this index, so one that was made again is known as another. Zero for one
    /// made before indexes had it.
    pub(super) fn made(&self) -> Result<i64> {
        Ok(self.db.query_row("PRAGMA application_id", [], |r| r.get(0))?)
    }

    /// The highest mark any conversation has.
    pub(super) fn last_mark(&self) -> Result<i64> {
        Ok(self.db.query_row("SELECT coalesce(max(mark), 0) FROM shown", [], |r| r.get(0))?)
    }

    /// The mark of a passage in a conversation, above `after`. The same passage keeps its mark.
    pub fn mark(&mut self, session: &str, hit: &Hit, after: i64) -> Result<i64> {
        let tx = self.db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        let same: Option<i64> = tx
            .query_row(
                "SELECT mark FROM shown WHERE session=? AND path=? AND folder=? AND name=?
                 AND number=? AND place=? AND heading=? AND quote=?",
                params![session, hit.path, hit.folder, hit.name, hit.number as i64, hit.place, hit.heading, hit.text],
                |r| r.get(0),
            )
            .optional()?;
        if let Some(mark) = same {
            return Ok(mark);
        }
        let mark: i64 = tx.query_row("SELECT max(coalesce(max(mark), 0), ?2) + 1 FROM shown WHERE session=?1", params![session, after], |r| r.get(0))?;
        tx.execute(
            "INSERT INTO shown(session, mark, path, folder, name, number, place, heading, quote, ts) VALUES (?,?,?,?,?,?,?,?,?,?)",
            params![session, mark, hit.path, hit.folder, hit.name, hit.number as i64, hit.place, hit.heading, hit.text, crate::util::now_ts()],
        )?;
        tx.commit()?;
        Ok(mark)
    }

    pub fn marked(&self, session: &str, mark: i64) -> Result<Option<Hit>> {
        let mut st = self.db.prepare("SELECT path, folder, name, number, place, heading, quote FROM shown WHERE session=? AND mark=?")?;
        Ok(st.query_row(params![session, mark], hit).optional()?)
    }

    pub fn was_shown_any(&self, session: &str) -> Result<bool> {
        Ok(self.db.query_row("SELECT 1 FROM shown WHERE session=? LIMIT 1", [session], |_| Ok(())).optional()?.is_some())
    }

    pub fn forget_session(&self, session: &str) -> Result<()> {
        self.db.execute("DELETE FROM shown WHERE session=?", [session])?;
        Ok(())
    }

    /// Conversations with something shown before `cutoff`.
    pub fn sessions_before(&self, cutoff: i64) -> Result<Vec<String>> {
        let mut st = self.db.prepare("SELECT session FROM shown GROUP BY session HAVING max(ts) < ?")?;
        let rows = st.query_map([cutoff], |r| r.get(0))?.collect::<rusqlite::Result<_>>()?;
        Ok(rows)
    }
}

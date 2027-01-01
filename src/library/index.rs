use super::{
    files::{self, Entry, Mode},
    Progress, State,
};
use crate::{app::App, config::Config, test_isolation, util::now_ts};
use anyhow::{ensure, Result};
use rusqlite::{params, Connection, OpenFlags, OptionalExtension, TransactionBehavior};
use std::path::Path;
use std::time::{Duration, Instant};

const SCHEMA: &str = "
CREATE TABLE IF NOT EXISTS scan(
    id INTEGER PRIMARY KEY CHECK(id=1),
    generation TEXT NOT NULL,
    touched INTEGER NOT NULL,
    progress TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS entries(
    id INTEGER PRIMARY KEY,
    path TEXT NOT NULL UNIQUE,
    root TEXT NOT NULL,
    stamp TEXT NOT NULL,
    mode INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS visible(id INTEGER PRIMARY KEY);
CREATE VIRTUAL TABLE IF NOT EXISTS names USING fts5(
    name, tokenize='trigram remove_diacritics 1',
    content='', contentless_delete=1
);
CREATE VIRTUAL TABLE IF NOT EXISTS terms USING fts5(
    location, body, tokenize='unicode61 remove_diacritics 2',
    detail=none, content='', contentless_delete=1
);
CREATE TRIGGER IF NOT EXISTS forget_entry AFTER DELETE ON entries BEGIN
    DELETE FROM names WHERE rowid=old.id;
    DELETE FROM terms WHERE rowid=old.id;
    DELETE FROM visible WHERE id=old.id;
END;";

pub(super) const EDGE: char = '\x1e';

pub(super) fn name_key(name: &str) -> String {
    let mut key = String::with_capacity(2 * name.len() + 3);
    key.push(EDGE);
    key.push('\x1f');
    for c in name.chars().filter(|c| !matches!(*c, '\u{0300}'..='\u{036f}')) {
        key.push(c);
        key.push('\x1f');
    }
    key.push(EDGE);
    key
}

const INTERRUPTED: u64 = 300;
const RESCAN: i64 = 24 * 60 * 60;

pub(super) struct Scan {
    pub generation: String,
    pub progress: Progress,
}

fn open(home: &Path, create: bool) -> Result<Option<Connection>> {
    let name = "mac-search.db";
    let path = home.join(name);
    test_isolation::refuse_real_data_dir(&path);
    if !path.try_exists()? {
        if !create {
            return Ok(None);
        }
        let mut opts = std::fs::OpenOptions::new();
        opts.write(true).create_new(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            opts.mode(0o600);
        }
        if let Err(e) = opts.open(&path) {
            if e.kind() != std::io::ErrorKind::AlreadyExists {
                return Err(e.into());
            }
        }
    }
    ensure!(std::fs::symlink_metadata(&path)?.is_file(), "The Mac search index is unavailable.");
    let path = dunce::canonicalize(home)?.join(name);
    let db = test_isolation::open_connection_with_flags(path, OpenFlags::SQLITE_OPEN_READ_WRITE | OpenFlags::SQLITE_OPEN_NOFOLLOW)?;
    db.busy_timeout(Duration::from_secs(5))?;
    db.execute_batch("PRAGMA secure_delete=ON; PRAGMA synchronous=NORMAL;")?;
    if create {
        db.execute_batch("PRAGMA auto_vacuum=FULL; PRAGMA journal_mode=WAL;")?;
    }
    Ok(Some(db))
}

fn current(db: &Connection) -> Result<Option<Scan>> {
    let row = db
        .query_row("SELECT generation,touched,progress FROM scan WHERE id=1", [], |r| {
            Ok((r.get::<_, String>(0)?, r.get::<_, i64>(1)?, r.get::<_, String>(2)?))
        })
        .optional()?;
    let Some((generation, touched, text)) = row else { return Ok(None) };
    let mut progress: Progress = serde_json::from_str(&text)?;
    if progress.state == State::Scanning && now_ts().abs_diff(touched) > INTERRUPTED {
        progress.finish(State::Paused);
        progress.finished_at = Some(touched);
        progress.message = Some("The last scan was interrupted. It can resume when background work is available.".into());
    }
    Ok(Some(Scan { generation, progress }))
}

pub(super) fn read(home: &Path) -> Result<Option<(Connection, Scan)>> {
    let Some(db) = open(home, false)? else { return Ok(None) };
    Ok(current(&db)?.map(|scan| (db, scan)))
}

pub(super) fn still_enabled(db: &Connection, generation: &str) -> Result<bool> {
    Ok(db
        .prepare("SELECT EXISTS(SELECT 1 FROM scan WHERE generation=?)")?
        .query_row([generation], |r| r.get(0))?)
}

fn save(db: &Connection, scan: &Scan) -> Result<()> {
    db.execute(
        "INSERT INTO scan(id,generation,touched,progress) VALUES(1,?,?,?)
        ON CONFLICT(id) DO UPDATE SET generation=excluded.generation,touched=excluded.touched,progress=excluded.progress",
        params![scan.generation, now_ts(), serde_json::to_string(&scan.progress)?],
    )?;
    Ok(())
}

pub(super) fn begin(home: &Path, enable: bool, automatic: bool) -> Result<Option<Scan>> {
    let Some(mut db) = open(home, enable)? else {
        ensure!(automatic, "Turn on Search this Mac here first.");
        return Ok(None);
    };
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    if enable {
        tx.execute_batch(SCHEMA)?;
    }
    match current(&tx)? {
        None if automatic => return Ok(None),
        None => ensure!(enable, "Turn on Search this Mac here first."),
        Some(old) => {
            if old.progress.state == State::Scanning || enable {
                return Ok(None);
            }
            if automatic && !old.progress.due() {
                return Ok(None);
            }
        }
    }
    tx.execute("DELETE FROM visible", [])?;
    let scan = Scan {
        generation: uuid::Uuid::new_v4().to_string(),
        progress: Progress::starting(),
    };
    save(&tx, &scan)?;
    tx.commit()?;
    Ok(Some(scan))
}

impl Progress {
    pub(super) fn due(&self) -> bool {
        self.state == State::Paused
            || matches!(self.state, State::Partial | State::Complete)
                && self.finished_at.is_some_and(|t| now_ts().saturating_sub(t) >= RESCAN)
    }
}

pub(super) fn cancel(home: &Path, disable: bool) -> Result<()> {
    let Some(mut db) = open(home, false)? else { return Ok(()) };
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    if disable {
        tx.execute_batch(
            "DELETE FROM scan;
             DROP TRIGGER IF EXISTS forget_entry;
             DROP TABLE IF EXISTS names;
             DROP TABLE IF EXISTS terms;
             DROP TABLE IF EXISTS visible;
             DROP TABLE IF EXISTS entries;",
        )?;
    } else if let Some(mut scan) = current(&tx)? {
        if matches!(scan.progress.state, State::Scanning | State::Paused) {
            scan.progress.finish(State::Stopped);
            save(&tx, &scan)?;
        }
    }
    tx.commit()?;
    if disable {
        let _ = db.execute_batch("PRAGMA wal_checkpoint(TRUNCATE);");
    }
    Ok(())
}

enum Change {
    Keep(i64),
    Put(Entry, String),
}

fn path_terms(path: &str) -> String {
    let mut terms = path.to_owned();
    let mut previous = ' ';
    let mut suffix = false;
    for c in path.chars() {
        if !c.is_alphanumeric() {
            suffix = false;
        } else if (c.is_uppercase() && previous.is_lowercase()) || (c.is_alphabetic() && previous.is_numeric()) {
            terms.push(' ');
            suffix = true;
        }
        if suffix {
            terms.push(c);
        }
        previous = c;
    }
    terms
}

fn store(tx: &Connection, changes: &mut Vec<Change>) -> Result<()> {
    let mut show = tx.prepare("INSERT OR IGNORE INTO visible(id) VALUES(?)")?;
    let mut remove = tx.prepare("DELETE FROM entries WHERE path=?")?;
    let mut add = tx.prepare("INSERT INTO entries(path,root,stamp,mode) VALUES(?,?,?,?)")?;
    let mut name = tx.prepare("INSERT INTO names(rowid,name) VALUES(?,?)")?;
    let mut index = tx.prepare("INSERT INTO terms(rowid,location,body) VALUES(?,?,?)")?;
    for change in changes.drain(..) {
        let id = match change {
            Change::Keep(id) => id,
            Change::Put(entry, text) => {
                remove.execute([&entry.path])?;
                add.execute(params![entry.path, entry.root, entry.stamp, entry.mode as i64])?;
                let id = tx.last_insert_rowid();
                name.execute(params![id, name_key(&entry.name)])?;
                index.execute(params![id, path_terms(&entry.path), text])?;
                id
            }
        };
        show.execute([id])?;
    }
    Ok(())
}

fn flush(db: &mut Connection, scan: &Scan, changes: &mut Vec<Change>) -> Result<bool> {
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    if !current(&tx)?.is_some_and(|s| s.generation == scan.generation && s.progress.state == State::Scanning) {
        return Ok(false);
    }
    store(&tx, changes)?;
    if matches!(scan.progress.state, State::Complete | State::Partial) {
        tx.execute("DELETE FROM entries WHERE id NOT IN (SELECT id FROM visible)", [])?;
    }
    save(&tx, scan)?;
    tx.commit()?;
    Ok(true)
}

fn step(db: &Connection, mut entry: Entry, progress: &mut Progress) -> Result<Option<Change>> {
    let existing = db
        .prepare("SELECT id,mode FROM entries WHERE path=? AND root=? AND stamp=?")?
        .query_row(params![entry.path, entry.root, entry.stamp], |r| Ok((r.get(0)?, r.get::<_, i64>(1)?)))
        .optional()?;
    let id = existing.and_then(|(id, mode)| {
        if entry.mode == Mode::Content && mode == Mode::NoText as i64 {
            entry.mode = Mode::NoText;
        }
        (mode == entry.mode as i64).then_some(id)
    });
    let body = if id.is_none() {
        match entry.read() {
            Ok(body) => body,
            Err(Mode::Omit) => {
                progress.omitted += 1;
                return Ok(None);
            }
            Err(Mode::NoText) => {
                entry.mode = Mode::NoText;
                String::new()
            }
            Err(_) => {
                progress.unreadable += 1;
                entry.mode = Mode::Failed;
                String::new()
            }
        }
    } else {
        String::new()
    };
    match entry.mode {
        Mode::Folder => progress.folders += 1,
        mode => {
            progress.files += 1;
            if mode == Mode::Content {
                progress.content += 1;
            }
            if mode == Mode::Cloud {
                progress.cloud_only += 1;
            }
        }
    }
    Ok(Some(match id {
        Some(id) => Change::Keep(id),
        None => Change::Put(entry, body),
    }))
}

fn walk(cfg: &Config, db: &mut Connection, scan: &mut Scan, paused: impl Fn() -> bool) -> Result<()> {
    let roots = files::roots(cfg);
    scan.progress.roots = roots.dirs.len();
    scan.progress.unreadable = roots.unavailable;
    let mut batch = Vec::new();
    let mut bytes = 0;
    let mut last = Instant::now();
    for root in roots.dirs {
        for item in files::walk(&root, cfg) {
            if batch.len() >= 512 || bytes >= 1024 * 1024 || last.elapsed() >= Duration::from_millis(250) {
                if paused() {
                    scan.progress.finish(State::Paused);
                }
                if !flush(db, scan, &mut batch)? || scan.progress.state != State::Scanning {
                    return Ok(());
                }
                last = Instant::now();
                bytes = 0;
                std::thread::yield_now();
            }
            let entry = match item {
                Ok(Some(entry)) => entry,
                Ok(None) => {
                    scan.progress.omitted += 1;
                    continue;
                }
                Err(_) => {
                    scan.progress.unreadable += 1;
                    continue;
                }
            };
            if let Some(change) = step(db, entry, &mut scan.progress)? {
                if let Change::Put(_, ref text) = change {
                    bytes += text.len();
                }
                batch.push(change);
            }
        }
    }
    scan.progress.finish(if paused() {
        State::Paused
    } else if scan.progress.unreadable > 0 || scan.progress.roots == 0 {
        State::Partial
    } else {
        State::Complete
    });
    flush(db, scan, &mut batch)?;
    Ok(())
}

pub(super) fn run(app: &App, mut scan: Scan) -> Result<()> {
    let cfg = app.cfg();
    let Some(mut db) = open(&cfg.home, false)? else { return Ok(()) };
    if !current(&db)?.is_some_and(|s| s.generation == scan.generation && s.progress.state == State::Scanning) {
        return Ok(());
    }
    if app.paused() {
        scan.progress.finish(State::Paused);
        flush(&mut db, &scan, &mut Vec::new())?;
        return Ok(());
    }
    if walk(&cfg, &mut db, &mut scan, || app.paused()).is_err() {
        if let Some(mut saved) = current(&db)? {
            if saved.generation == scan.generation {
                saved.progress.finish(State::Failed);
                flush(&mut db, &saved, &mut Vec::new())?;
            }
        }
        anyhow::bail!("Search stopped. Check available space and try again.");
    }
    Ok(())
}

#[cfg(test)]
pub(super) fn scan_fixture(cfg: &Config) -> (Connection, Scan) {
    let mut scan = begin(&cfg.home, true, false).unwrap().unwrap();
    let mut db = open(&cfg.home, false).unwrap().unwrap();
    walk(cfg, &mut db, &mut scan, || false).unwrap();
    (db, scan)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[cfg(unix)]
    #[test]
    fn mac_library_opens_one_index_via_an_alias_of_its_parent() {
        let data = tempfile::tempdir().unwrap();
        let disk = dunce::canonicalize(data.path()).unwrap();
        let home = disk.join("home");
        std::fs::create_dir(&home).unwrap();
        let scan = begin(&home, true, false).unwrap().unwrap();

        let location = tempfile::tempdir().unwrap();
        let link = dunce::canonicalize(location.path()).unwrap().join("directory");
        std::os::unix::fs::symlink(&disk, &link).unwrap();
        let (_, observed) = read(&link.join("home")).unwrap().unwrap();
        assert_eq!(observed.generation, scan.generation);

        let other = disk.join("other");
        std::fs::create_dir(&other).unwrap();
        std::os::unix::fs::symlink(home.join("mac-search.db"), other.join("mac-search.db")).unwrap();
        assert!(read(&other).is_err());
        cancel(&link.join("home"), true).unwrap();
        assert!(read(&home).unwrap().is_none());
    }

    #[test]
    fn mac_library_recovers_an_interrupted_worker_but_preserves_a_manual_stop() {
        let home = tempfile::tempdir().unwrap();
        let old = begin(home.path(), true, false).unwrap().unwrap();
        let mut db = open(home.path(), false).unwrap().unwrap();
        db.execute("UPDATE scan SET touched=0", []).unwrap();
        let interrupted = current(&db).unwrap().unwrap();
        assert!(interrupted.progress.state == State::Paused);
        let resumed = begin(home.path(), false, true).unwrap().unwrap();
        assert_ne!(old.generation, resumed.generation);
        assert!(!flush(&mut db, &old, &mut Vec::new()).unwrap());
        cancel(home.path(), false).unwrap();
        assert!(!flush(&mut db, &resumed, &mut Vec::new()).unwrap());
        assert!(begin(home.path(), false, true).unwrap().is_none());
        assert!(current(&db).unwrap().unwrap().progress.state == State::Stopped);
    }

    #[test]
    fn mac_library_disable_removes_content_and_filename_indexes() {
        let home = tempfile::tempdir().unwrap();
        assert!(begin(home.path(), true, false).unwrap().is_some());
        cancel(home.path(), true).unwrap();
        assert!(read(home.path()).unwrap().is_none());
        let db = open(home.path(), false).unwrap().unwrap();
        let remaining = db
            .query_row(
                "SELECT count(*) FROM sqlite_schema WHERE name LIKE 'names%' OR name LIKE 'terms%' OR name IN ('entries','visible')",
                [],
                |row| row.get::<_, i64>(0),
            )
            .unwrap();
        assert_eq!(remaining, 0);
    }
}

//! Opening the file, the read-only pool, snapshots, and damage checks.

use super::*;

/// Never change the data format under a Heron that is still running on the old one: it would go on writing
/// rows in the old shape into the new tables. The Heron that runs background work holds `background.lock` for as
/// long as it lives (the operating system lets go of it when it dies), so a lock that cannot be taken means
/// another one is still there. The login item leaves before this runs (see `handover.rs`). Wait for it to exit, then give up and leave the database untouched.
pub(super) fn wait_for_older_heron(db: &Path, wait: std::time::Duration) -> Result<()> {
    let Some(home) = db.parent() else { return Ok(()) };
    let lock = home.join("background.lock");
    if !lock.exists() {
        return Ok(());
    }
    let Ok(file) = std::fs::OpenOptions::new().write(true).open(&lock) else { return Ok(()) };
    let deadline = std::time::Instant::now() + wait;
    let mut said = false;
    loop {
        if file.try_lock().is_ok() {
            let _ = file.unlock();
            return Ok(());
        }
        if !said {
            said = true;
            eprintln!("heron: another Heron is still using this data. Waiting up to {} seconds for it to exit before upgrading.", wait.as_secs().max(1));
        }
        if std::time::Instant::now() >= deadline {
            bail!(
                "{} was not upgraded: an older Heron is still using it. Quit that Heron (the Heron app, or a terminal `heron serve` or `heron daemon`) and open this one again. If none is open, restart this computer. Nothing was changed.",
                db.display()
            );
        }
        std::thread::sleep(std::time::Duration::from_millis(100));
    }
}

/// Whether the database at `db` is in an older format than this build's.
pub(crate) fn needs_upgrade(db: &Path) -> bool {
    db.is_file() && peek_connection(db).and_then(|conn| user_version(&conn)).is_ok_and(|found| found < SCHEMA_VERSION)
}

/// The processes that are in the middle of a job, a task or a step, from a database that may be in an
/// older format. None stands for one that left no name.
pub(crate) fn working_processes(db: &Path) -> Result<Vec<Option<String>>> {
    let conn = peek_connection(db)?;
    let mut found = vec![];
    for (table, sql) in [
        ("job_runs", "SELECT kv.v FROM job_runs j LEFT JOIN kv ON kv.k='job_proc:' || j.id WHERE j.status='running'"),
        ("executions", "SELECT owner_proc FROM executions WHERE phase='running'"),
        ("effects", "SELECT proc FROM effects WHERE state='intent'"),
    ] {
        if conn.query_row("SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name=?", [table], |r| r.get::<_, i64>(0))? == 1 {
            found.extend(conn.prepare(sql)?.query_map([], |r| r.get(0))?.collect::<rusqlite::Result<Vec<_>>>()?);
        }
    }
    Ok(found)
}

/// The folder beside the database where copies of it are kept.
pub fn backup_dir(db: &Path) -> PathBuf {
    db.parent().filter(|p| !p.as_os_str().is_empty()).unwrap_or(Path::new(".")).join("backups")
}

/// Save a complete copy of the database in its `backups` folder under a name nothing else has.
pub(super) fn snapshot(conn: &Connection, db: &Path, label: &str) -> Result<PathBuf> {
    let dir = backup_dir(db);
    std::fs::create_dir_all(&dir).with_context(|| format!("cannot create {}", dir.display()))?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = std::fs::set_permissions(&dir, std::fs::Permissions::from_mode(0o700));
    }
    let stamp = chrono::Utc::now().format("%Y%m%d-%H%M%S");
    for n in 1..=1000 {
        let to = dir.join(if n == 1 { format!("heron-{label}-{stamp}.db") } else { format!("heron-{label}-{stamp}-{n}.db") });
        match snapshot_to(conn, &to) {
            Ok(()) => return Ok(to),
            // The name was taken (perhaps this very moment, by another program): try the next.
            Err(e) if e.root_cause().downcast_ref::<std::io::Error>().is_some_and(|io| io.kind() == std::io::ErrorKind::AlreadyExists) => continue,
            Err(e) => return Err(e),
        }
    }
    bail!("cannot name a new copy in {}", dir.display())
}

/// Write a complete, consistent copy of the database to `to`, which must not exist yet. The copy is
/// made by SQLite itself, so it is correct even while the database is in use, and it is private to
/// the user from the moment it is created. It is checked before this returns.
pub(super) fn snapshot_to(conn: &Connection, to: &Path) -> Result<()> {
    crate::test_isolation::refuse_real_data_dir(to);
    if let Some(parent) = to.parent().filter(|p| !p.as_os_str().is_empty()) {
        std::fs::create_dir_all(parent)?;
    }
    let mut open = std::fs::OpenOptions::new();
    open.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        open.mode(0o600);
    }
    // Claim the name (and set who may read it) first; SQLite then fills the empty file.
    open.open(to).with_context(|| format!("cannot create {}", to.display()))?;
    let made = (|| -> Result<()> {
        conn.execute("VACUUM INTO ?1", [to.to_string_lossy().as_ref()])?;
        let copy = open_stored(to, rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY)?;
        let problems = damage(&copy)?;
        if !problems.is_empty() {
            bail!("the copy did not pass its check ({})", problems.join("; "));
        }
        Ok(())
    })();
    if made.is_err() {
        let _ = std::fs::remove_file(to);
    }
    made.with_context(|| format!("cannot save a copy of the database to {}", to.display()))
}

/// What to do about a damaged database at `db`, as every message about one says it: move it aside
/// first (`heron restore` refuses over a database it cannot read, as it would lose the permission
/// rules kept there), then restore a copy.
pub fn damaged_database_guidance(db: &Path) -> String {
    let name = db.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_else(|| "heron.db".into());
    format!(
        "Close Heron, move {} aside (with {name}-wal and {name}-shm beside it, if they are there), then restore a copy from {} with `heron restore <file>`. The rules kept only in the damaged file (\"never\" and \"always\") are not brought back; check them in Heron's settings afterwards",
        db.display(),
        backup_dir(db).display()
    )
}

pub(super) fn open_stored(path: &Path, flags: rusqlite::OpenFlags) -> Result<Connection> {
    let conn = crate::test_isolation::open_connection_with_flags(path, flags).with_context(|| format!("cannot open {}", path.display()))?;
    conn.busy_timeout(std::time::Duration::from_secs(5))?;
    Ok(conn)
}

/// The read-only connection [`Store::peek`] reads through. It waits for a busy database as
/// [`Store::open`] does: a read that gave up at once would be taken for a database that cannot be
/// read.
pub(super) fn peek_connection(path: &Path) -> Result<Connection> {
    open_stored(path, rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY)
}

pub(super) fn shared_memory_uri() -> String {
    format!("file:heron-{}?mode=memory&cache=shared", uuid::Uuid::new_v4().simple())
}

/// A named in-memory database. `cache=shared` lets the writer and the read pool see one database;
/// a plain `:memory:` connection would be private to itself. `SQLITE_OPEN_NO_MUTEX` is left off:
/// shared-cache refuses it.
pub(super) fn open_shared_memory(uri: &str, write: bool) -> Result<Connection> {
    let flags = if write {
        rusqlite::OpenFlags::SQLITE_OPEN_READ_WRITE | rusqlite::OpenFlags::SQLITE_OPEN_CREATE
    } else {
        rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY
    } | rusqlite::OpenFlags::SQLITE_OPEN_URI
        | rusqlite::OpenFlags::SQLITE_OPEN_SHARED_CACHE;
    Connection::open_with_flags(uri, flags).with_context(|| format!("cannot open {uri}"))
}

pub(super) fn configure_reader(conn: &Connection) -> Result<()> {
    conn.busy_timeout(std::time::Duration::from_secs(5))?;
    conn.execute_batch("PRAGMA foreign_keys=ON; PRAGMA query_only=ON;")?;
    let on: i64 = conn.query_row("PRAGMA query_only", [], |row| row.get(0))?;
    if on != 1 {
        bail!("read connection is not query-only");
    }
    Ok(())
}

/// A reader is usable when it is query-only and attached to the database the writer migrated.
pub(super) fn reader_attached(writer: &Connection, reader: &Connection) -> bool {
    match (user_version(writer), user_version(reader)) {
        (Ok(writer_version), Ok(reader_version)) if writer_version == reader_version && writer_version > 0 => {
            reader.query_row("SELECT count(*) FROM sessions", [], |row| row.get::<_, i64>(0)).is_ok()
        }
        _ => false,
    }
}

pub(super) fn open_file_readers(path: &Path, writer: &Connection) -> Vec<Connection> {
    let mut readers = Vec::with_capacity(READER_POOL_SIZE);
    for _ in 0..READER_POOL_SIZE {
        let Ok(conn) = open_stored(path, rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY) else { break };
        if configure_reader(&conn).is_err() || !reader_attached(writer, &conn) {
            break;
        }
        readers.push(conn);
    }
    readers
}

pub(super) fn open_memory_readers(uri: &str, writer: &Connection) -> Vec<Connection> {
    let mut readers = Vec::with_capacity(READER_POOL_SIZE);
    for _ in 0..READER_POOL_SIZE {
        let Ok(conn) = open_shared_memory(uri, false) else { break };
        // Shared-cache connections lock whole tables, and a held table answers SQLITE_LOCKED at once:
        // busy_timeout only covers SQLITE_BUSY. Reading uncommitted takes no table locks, so a read
        // during a write neither fails nor blocks the writer. Only in-memory stores (tests, evals) do this.
        if conn.execute_batch("PRAGMA read_uncommitted=ON;").is_err() || configure_reader(&conn).is_err() || !reader_attached(writer, &conn) {
            break;
        }
        readers.push(conn);
    }
    readers
}

pub(super) fn assemble(writer: Connection, path: Option<PathBuf>, readers: Vec<Connection>) -> Store {
    let caches = fresh_embed_caches();
    Store {
        pool: Arc::new(ConnPool {
            readers: readers.into_iter().map(Mutex::new).collect(),
            next_reader: AtomicUsize::new(0),
            writer: Mutex::new(writer),
            learning_generations: Default::default(),
        }),
        path,
        live_policy: Default::default(),
        live_app: Default::default(),
        active_traces: Default::default(),
        unpriced_activity: Default::default(),
        embed_generation: caches.generation,
        embed_cache: caches.vectors,
        hash_cache: caches.hashes,
        sealer: Default::default(),
    }
}

/// Every trigger, view or other schema object (anything but a table or an index, whatever the case of
/// its type) in a database that Heron's own schema does not have, as `"<type> <name>"`.
/// A copy holding one could run its own SQL on every later write (a trigger on `kv` could reset the
/// permission rules), so it is never restored.
pub(super) fn foreign_schema(conn: &Connection) -> Result<Vec<String>> {
    static OWN: std::sync::OnceLock<Vec<(String, String, String)>> = std::sync::OnceLock::new();
    let read = |conn: &Connection| -> Result<Vec<(String, String, String)>> {
        // Anything that is not a table or an index, by any spelling of its type: SQLite loads a row typed
        // `TRIGGER` or `VIEW` (set through `writable_schema`) as a working trigger or view.
        let mut st = conn.prepare("SELECT type, name, coalesce(sql, '') FROM sqlite_master WHERE lower(type) NOT IN ('table', 'index')")?;
        let rows = st.query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?, r.get::<_, String>(2)?)))?;
        // Compared without regard to spacing, which SQLite keeps as written.
        Ok(rows.collect::<rusqlite::Result<Vec<_>>>()?.into_iter().map(|(t, n, sql)| (t, n, sql.split_whitespace().collect::<Vec<_>>().join(" "))).collect())
    };
    let own = match OWN.get() {
        Some(own) => own,
        None => {
            let fresh = Store::in_memory()?;
            let own = read(&fresh.db())?;
            OWN.get_or_init(|| own)
        }
    };
    Ok(read(conn)?.into_iter().filter(|item| !own.contains(item)).map(|(t, n, _)| format!("{t} {n}")).collect())
}

/// Move a database that SQLite cannot read out of the way, exactly as it is, together with its log
/// files, into the `backups` folder. Nothing in it is changed, so whatever a repair tool could still
/// recover remains recoverable. Returns where the main file went.
pub(super) fn set_aside_damaged(db: &Path) -> Result<PathBuf> {
    let dir = backup_dir(db);
    std::fs::create_dir_all(&dir).with_context(|| format!("cannot create {}", dir.display()))?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = std::fs::set_permissions(&dir, std::fs::Permissions::from_mode(0o700));
    }
    let stamp = chrono::Utc::now().format("%Y%m%d-%H%M%S");
    let with = |base: &Path, suffix: &str| PathBuf::from(format!("{}{suffix}", base.display()));
    for n in 1..=1000 {
        let to = dir.join(if n == 1 { format!("heron-damaged-{stamp}.db") } else { format!("heron-damaged-{stamp}-{n}.db") });
        // Claim the name first, so two restores cannot pick the same one and nothing is ever replaced.
        match std::fs::OpenOptions::new().write(true).create_new(true).open(&to) {
            Ok(_) => {}
            Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => continue,
            Err(e) => return Err(e).with_context(|| format!("cannot create {}", to.display())),
        }
        std::fs::rename(db, &to).with_context(|| format!("cannot move the damaged database to {}", to.display()))?;
        // The log files belong to it; keep them beside it under matching names.
        for suffix in ["-wal", "-shm"] {
            let part = with(db, suffix);
            if part.exists() {
                let _ = std::fs::rename(&part, with(&to, suffix));
            }
        }
        return Ok(to);
    }
    bail!("cannot name the damaged database's copy in {}", dir.display())
}

/// Keep the newest `keep` copies whose name starts with `heron-{prefix}` and remove the older ones
/// (but only ones that have been there a while).
pub(super) fn prune_snapshots(db: &Path, prefix: &str, keep: usize) {
    let Ok(entries) = std::fs::read_dir(backup_dir(db)) else { return };
    let wanted = format!("heron-{prefix}");
    let mut copies: Vec<(std::time::SystemTime, PathBuf)> = entries
        .filter_map(|e| e.ok())
        .filter(|e| {
            let name = e.file_name().to_string_lossy().to_string();
            name.starts_with(&wanted) && name.ends_with(".db")
        })
        .filter_map(|e| Some((e.metadata().ok()?.modified().ok()?, e.path())))
        .collect();
    copies.sort();
    let extra = copies.len().saturating_sub(keep);
    // Never one made in the last few minutes: another program starting at the same moment may still
    // be writing or checking it.
    let settled = std::time::SystemTime::now() - std::time::Duration::from_secs(600);
    for (made, path) in copies.into_iter().take(extra) {
        if made < settled {
            let _ = std::fs::remove_file(path);
        }
    }
}

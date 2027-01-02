//! SQLite persistence: sessions, messages, memories (FTS5 + vectors), tasks,
//! schedules, inbox, audit log and file checkpoints. One file, fully local.

mod migrations;
mod private_text;
pub(crate) use private_text::{has_encrypted_database, transfer_restored};
mod pool;
mod practice;
mod messages;
mod memory;
pub(crate) mod memory_lifecycle;
pub(crate) mod answer_context;
mod tasks;
mod approvals;
mod schedules;
mod inbox;
mod audit;
mod changes;
pub(crate) mod awareness;
mod checkpoints;
mod knowledge;
mod suggestions;
mod kv;
pub mod waiting;
mod opinions;
mod organism;
mod evolution;
mod self_evolution;
pub mod finished;
pub mod artifacts;
mod intelligence;
#[cfg(test)]
mod invariants;
#[cfg(test)]
mod measurement;
pub use intelligence::{all_satisfied, Immutable, TaskBusy};

pub use migrations::SCHEMA_VERSION;
pub use pool::{backup_dir, damaged_database_guidance};
pub(crate) use pool::{needs_upgrade, working_processes};

/// `PRAGMA user_version` of the database at `path`, read without opening it as Heron does (no
/// upgrade, nothing written). `None` when there is no database.
pub fn peek_user_version(path: &Path) -> Result<Option<i64>> {
    Store::peek(path, |conn| conn.query_row("PRAGMA user_version", [], |r| r.get(0)))
}

/// The newest pre-upgrade copy of `db` taken from format `from_version`, if one is in the backups
/// folder. Looks for `heron-before-upgrade-from-v{from_version}-*.db`, the name [`Store::open`]
/// uses, and for `heron-pre-upgrade-v{from_version}-*.db`.
pub fn find_pre_upgrade_snapshot(db: &Path, from_version: i64) -> Option<PathBuf> {
    let dir = backup_dir(db);
    let prefixes = [format!("heron-before-upgrade-from-v{from_version}-"), format!("heron-pre-upgrade-v{from_version}-")];
    let mut copies: Vec<(std::time::SystemTime, PathBuf)> = std::fs::read_dir(&dir)
        .ok()?
        .filter_map(|entry| entry.ok())
        .filter(|entry| {
            let name = entry.file_name().to_string_lossy().into_owned();
            name.ends_with(".db") && prefixes.iter().any(|prefix| name.starts_with(prefix))
        })
        .filter_map(|entry| Some((entry.metadata().ok()?.modified().ok()?, entry.path())))
        .collect();
    copies.sort();
    copies.into_iter().rev().map(|(_, path)| path).find(|path| peek_user_version(path).ok().flatten() == Some(from_version))
}

pub use messages::{SessionFlag, SessionInfo};
pub use memory::{ForgottenMemory, MemoryItem};
pub use tasks::Task;
pub use approvals::ParkedApproval;
pub use schedules::Schedule;
pub(crate) use schedules::PHONE_PAUSED_JOBS;
pub use inbox::InboxItem;
pub use knowledge::KnowledgeItem;
pub(crate) use knowledge::LearningBatch;
pub(crate) use memory::MemoryGuard;
pub use suggestions::{Card, NewCard, Suggestion, SuggestionRule};
pub(crate) use suggestions::SUGGESTION_WAITING;
pub use audit::{AuditChain, AuditEntry, AuditRow, EgressEntry};
pub use changes::{ChangeRow, PutBack, RowJson, RowTable};
pub(crate) use changes::{ROW_CHANGED, ROW_GONE};
pub use checkpoints::SavedFile;
use migrations::*;
use pool::*;
use audit::{AUDIT_HASH_VERSION, audit_hash_v3, hash_fields};
#[cfg(test)]
use audit::{audit_hash, audit_hash_v2};

use crate::llm::Message;
use crate::util::now_ts;
use anyhow::{anyhow, bail, Context, Result};
use rusqlite::{params, Connection, OptionalExtension};
use serde::Serialize;
use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, TryLockError};







#[derive(Clone)]
pub struct Store {
    /// One writing connection and a pool of read-only ones. File databases run in WAL mode, so
    /// those readers do not queue on the writer or on each other. A `:memory:` database shares one
    /// cache under a private URI; if that cannot be opened, reads use the writer.
    pool: Arc<ConnPool>,
    /// Where the database file is; `None` for one that lives only in memory.
    path: Option<PathBuf>,
    /// The live permission policy of the app that owns this store (see [`Store::live_policy`]).
    live_policy: Arc<std::sync::RwLock<std::sync::Weak<crate::permissions::Policy>>>,
    /// The app that owns this store (see [`Store::live_app`]).
    live_app: Arc<std::sync::RwLock<std::sync::Weak<crate::app::App>>>,
    pub(crate) active_traces: Arc<Mutex<HashSet<String>>>,
    pub(crate) unpriced_activity: Arc<tokio::sync::Mutex<()>>,
    /// Bumped when a fact's vector or visibility changes. Shared by every clone of this store.
    embed_generation: Arc<AtomicU64>,
    /// Decoded embedding rows for one embedder, confirmed-filter, and vector length.
    /// Valid only at `generation`. Length is part of the key: a model that starts returning a
    /// new size must miss and queue the old rows, not replay them.
    embed_cache: Arc<Mutex<HashMap<EmbedKey, EmbedSlot>>>,
    /// Feature-hash vectors keyed by the exact text. A rewritten fact misses. Capped at 4096.
    hash_cache: Arc<Mutex<HashMap<String, Vec<f32>>>>,
    /// The database key, made ready for sealing once it has been read. The key for a folder is
    /// already kept for the life of the process (`Config::database_key`); this saves finding the
    /// folder's real path and setting the cipher up again for every stored value.
    sealer: Arc<std::sync::OnceLock<crate::fieldcrypt::Sealer>>,
}

/// How many read-only connections a store keeps. Enough for handlers, watchers and vector scans
/// to run at once, and small enough that tests opening many stores stay light.
const READER_POOL_SIZE: usize = 4;

struct ConnPool {
    /// Declared before `writer` so they close first. A read-only connection cannot fold the
    /// write-ahead log, and the log is removed only when the last connection closes.
    readers: Vec<Mutex<Connection>>,
    next_reader: AtomicUsize,
    writer: Mutex<Connection>,
    learning_generations: Mutex<HashMap<String, uuid::Uuid>>,
}

impl Drop for ConnPool {
    fn drop(&mut self) {
        // Close readers, then fold the log, before the writer itself closes. A replaced database
        // file must not stay readable from a log the readers left behind.
        self.readers.clear();
        let writer = self.writer.get_mut().unwrap_or_else(|err| err.into_inner());
        let _ = writer.execute_batch("PRAGMA wal_checkpoint(TRUNCATE);");
    }
}

pub(crate) type EmbeddingSnapshot = Arc<[(i64, Vec<f32>)]>;

#[derive(Clone)]
struct EmbedSlot {
    generation: u64,
    rows: EmbeddingSnapshot,
}

/// One current memory vector, as stored for the in-memory search cache.
struct CachedVector {
    id: i64,
    embedder: String,
    confirmed: bool,
    vector: Vec<f32>,
}

/// One cached decode. `dims` is the length the caller asked for, so a longer vector from the
/// same embedder does not reuse a shorter one.
#[derive(Clone, PartialEq, Eq, Hash)]
struct EmbedKey {
    embedder: String,
    confirmed: i8,
    dims: usize,
}

struct EmbedCaches {
    generation: Arc<AtomicU64>,
    vectors: Arc<Mutex<HashMap<EmbedKey, EmbedSlot>>>,
    hashes: Arc<Mutex<HashMap<String, Vec<f32>>>>,
}

fn fresh_embed_caches() -> EmbedCaches {
    EmbedCaches {
        generation: Arc::new(AtomicU64::new(0)),
        vectors: Arc::new(Mutex::new(HashMap::new())),
        hashes: Arc::new(Mutex::new(HashMap::new())),
    }
}































/// SQL that is true when `column` is in the family named by the parameter `base`: the bare base,
/// or the base followed by `:`.
#[allow(dead_code)]
fn like_contains(query: &str) -> String {
    let escaped = query.replace('\\', "\\\\").replace('%', "\\%").replace('_', "\\_");
    format!("%{escaped}%")
}

fn family_match(column: &str, base: &str) -> String {
    format!("({column}={base} OR substr({column}, 1, length({base}) + 1)={base} || ':')")
}



























/// One stored copy of a mail, as [`Store::mail_count_from`] and [`Store::mail_auth`] compare them.
struct MailCopy {
    id: i64,
    message_id: Option<String>,
    ts: i64,
    title: String,
    dmarc_failed: bool,
}

impl MailCopy {
    /// Whether two rows from one sender are the same mail: the same Message-ID when both have one,
    /// else the same date and subject.
    fn same_mail(&self, other: &MailCopy) -> bool {
        match (&self.message_id, &other.message_id) {
            (Some(a), Some(b)) => a == b,
            _ => self.ts == other.ts && self.title == other.title,
        }
    }
}

/// Which mail each copy is: copies of one mail share the lowest index among them, through a chain of
/// copies (IMAP and the Mail app share a Message-ID, an OAuth copy only a date and subject).
fn mail_groups(copies: &[MailCopy]) -> Vec<usize> {
    let mut groups: Vec<usize> = (0..copies.len()).collect();
    loop {
        let next: Vec<usize> = copies.iter().zip(&groups).map(|(copy, own)| copies.iter().zip(&groups).filter(|(c, _)| c.same_mail(copy)).map(|(_, g)| *g).fold(*own, usize::min)).collect();
        if next == groups {
            return groups;
        }
        groups = next;
    }
}

/// The Message-ID a mail row's `ref` holds, without brackets and lowercased: IMAP keeps the header as
/// received, the Mail app sends it bare. `None` for a ref that is no Message-ID: a provider's own id,
/// or IMAP's `date|from|subject` stand-in.
fn message_id(reference: &str) -> Option<String> {
    let id = reference.trim().trim_start_matches('<').trim_end_matches('>').trim().to_ascii_lowercase();
    (id.contains('@') && !id.contains(['|', ' ', '<', '>'])).then_some(id)
}









/// Append one activity log entry. The read of the last hash and the append are one write
/// transaction, so another Heron process on the same database cannot chain from the same row in
/// between.
fn append_audit(db: &mut Connection, row: &AuditRow) -> Result<()> {
    // When the text cannot be sealed, the entry is still written, so the log keeps its record that
    // the action happened. What it did and returned is replaced by a note, never stored as plain
    // text, and the hash covers the entry as stored, so the chain still checks.
    let sealed = seal_on(db, row.args).and_then(|args| Ok((args, seal_on(db, row.result)?)));
    let unsaved = AuditRow { args: AUDIT_TEXT_NOT_SAVED, result: AUDIT_TEXT_NOT_SAVED, ..*row };
    let (row, args, result) = match sealed {
        Ok((args, result)) => (row, args, result),
        Err(_) => (&unsaved, AUDIT_TEXT_NOT_SAVED.to_string(), AUDIT_TEXT_NOT_SAVED.to_string()),
    };
    let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
    let ts = now_ts();
    let prev: String = tx.query_row("SELECT COALESCE(hash,'') FROM audit ORDER BY id DESC LIMIT 1", [], |r| r.get(0)).unwrap_or_default();
    let hash = audit_hash_v3(&prev, ts, row);
    tx.execute(
        "INSERT INTO audit(ts, session_id, tool, args, decision, result, provider, cli_version, tainted, hash_version, hash) VALUES (?,?,?,?,?,?,?,?,?,?,?)",
        params![ts, row.session_id, row.tool, args, row.decision, result, row.provider, row.cli_version, row.tainted as i64, AUDIT_HASH_VERSION, hash],
    )?;
    tx.commit()?;
    Ok(())
}

/// Stands in an activity log entry for text that could not be encrypted when it was written.
pub const AUDIT_TEXT_NOT_SAVED: &str = "(not saved: the database key could not be read when this was logged)";

fn row_to_memory(r: &rusqlite::Row) -> rusqlite::Result<MemoryItem> {
    let source: String = r.get(8)?;
    Ok(MemoryItem {
        id: r.get(0)?,
        kind: r.get(1)?,
        content: r.get(2)?,
        tags: r.get(3)?,
        importance: r.get(4)?,
        created_at: r.get(5)?,
        updated_at: r.get(6)?,
        uses: r.get(7)?,
        outside: crate::memory::is_outside(&source),
        source,
        confirmed: r.get::<_, i64>(9)? != 0,
        valid_until: r.get(10)?,
        nonce: r.get(11)?,
        score: None,
        matched: Vec::new(),
    })
}
pub(crate) fn memory_columns(limit: Option<usize>) -> &'static str {
    use std::sync::LazyLock;
    const FIELDS: &str = "id, kind, content, tags, importance, created_at, updated_at, uses, source, confirmed";
    const DEADLINE: &str = "(SELECT CAST(v AS INTEGER) FROM kv WHERE k='memory_until:' || memories.id)";
    const EARLIER_DEADLINE: &str = "(SELECT MIN(CAST(v AS INTEGER)) FROM (
        SELECT v FROM kv WHERE k='memory_until:' || memories.id
        UNION ALL
        SELECT due.v FROM kv link JOIN memories c ON c.id=CAST(link.v AS INTEGER)
        JOIN kv due ON due.k='memory_until:' || c.id
        WHERE link.k='corrects:' || memories.id AND c.invalid_at IS NULL AND c.confirmed=1
          AND link.v=c.id || ':' || c.created_at || ':' || memories.created_at
    ))";
    const REVISION: &str = "COALESCE((SELECT v FROM kv WHERE k='memory_revision:' || memories.id), '')";
    static DIRECT: LazyLock<String> = LazyLock::new(|| format!(
        "{FIELDS}, CASE WHEN confirmed=1 THEN {DEADLINE} ELSE {EARLIER_DEADLINE} END AS valid_until, {REVISION}"
    ));
    static PAGE: LazyLock<String> = LazyLock::new(|| format!(
        "{FIELDS}, CASE
            WHEN NOT EXISTS (SELECT 1 FROM kv WHERE k GLOB 'memory_until:*') THEN NULL
            WHEN confirmed=1 OR NOT EXISTS (SELECT 1 FROM kv WHERE k GLOB 'corrects:*') THEN {DEADLINE}
            ELSE {EARLIER_DEADLINE}
        END AS valid_until,
        CASE WHEN EXISTS (SELECT 1 FROM kv WHERE k GLOB 'memory_revision:*') THEN {REVISION} ELSE '' END"
    ));
    const BULK_READ: usize = 128;
    if limit.is_some_and(|n| n < BULK_READ) { &DIRECT } else { &PAGE }
}

fn row_to_schedule(r: &rusqlite::Row) -> rusqlite::Result<Schedule> {
    Ok(Schedule {
        id: r.get(0)?,
        name: r.get(1)?,
        cron: r.get(2)?,
        prompt: r.get(3)?,
        enabled: r.get::<_, i64>(4)? != 0,
        next_run: r.get(5)?,
        last_run: r.get(6)?,
        last_result: r.get(7)?,
        allow: r.get(8)?,
        quiet: r.get::<_, i64>(9)? != 0,
        last_tokens: r.get(10)?,
        workflow: r.get(11)?,
        model_policy: crate::model_policy::ModelPolicy::stored(r.get::<_, Option<String>>(12)?.as_deref()),
        result_model_policy: crate::model_policy::ModelPolicy::stored(r.get::<_, Option<String>>(13)?.as_deref()),
    })
}
const SCHED_COLS: &str = "id, name, cron, prompt, enabled, next_run, last_run, last_result, allow, quiet, last_tokens, workflow, (SELECT v FROM kv WHERE k='job_model_policy:' || schedules.id), (SELECT v FROM kv WHERE k='result_model_policy:' || schedules.id)";


impl Store {
    /// Open the database, bringing it up to this build's data format first if it is older.
    ///
    /// Before an existing database is upgraded it is checked for damage and a complete copy is saved in
    /// the `backups` folder beside it. The upgrade runs as one transaction: it either finishes or leaves
    /// the file exactly as it was. A database written by a newer Heron is refused and not touched.
    pub fn open(path: &Path) -> Result<Store> {
        Self::open_checked_waiting(path, OLDER_HERON_WAIT).map_err(|e| {
            // SQLite saying the file itself is broken: say what can be done about it.
            let broken = e.chain().filter_map(|c| c.downcast_ref::<rusqlite::Error>()).any(|c| matches!(c.sqlite_error_code(), Some(rusqlite::ErrorCode::DatabaseCorrupt | rusqlite::ErrorCode::NotADatabase)));
            if broken {
                e.context(format!("{} is damaged and cannot be read. {}.", path.display(), damaged_database_guidance(path)))
            } else {
                e
            }
        })
    }

    fn open_checked_waiting(path: &Path, wait: std::time::Duration) -> Result<Store> {
        crate::test_isolation::refuse_real_data_dir(path);
        if let Some(p) = path.parent() {
            std::fs::create_dir_all(p)?;
        }
        let mut conn = open_stored(path, rusqlite::OpenFlags::SQLITE_OPEN_READ_WRITE | rusqlite::OpenFlags::SQLITE_OPEN_CREATE)?;
        conn.busy_timeout(std::time::Duration::from_secs(5))?;
        let found = user_version(&conn)?;
        if found > SCHEMA_VERSION {
            bail!(
                "{} was last used by a newer version of Heron (data format {found}; this version understands up to {SCHEMA_VERSION}). Nothing was changed. Install the newer version, or restore an older copy from {} with `heron restore`.",
                path.display(),
                backup_dir(path).display()
            );
        }
        conn.execute_batch(PRAGMAS)?;
        if found < SCHEMA_VERSION {
            if has_data(&conn)? {
                wait_for_older_heron(path, wait)?;
                let problems = damage(&conn).unwrap_or_else(|e| vec![e.to_string()]);
                if !problems.is_empty() {
                    bail!("{} is damaged and was not upgraded ({}). {}.", path.display(), problems.join("; "), damaged_database_guidance(path));
                }
                let copy = snapshot(&conn, path, &format!("before-upgrade-from-v{found}"))?;
                // Another program may have finished the upgrade while the copy was being made. Then the
                // copy is not "from before" anything and is not kept; the upgrade below finds nothing to do.
                if open_stored(&copy, rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY).and_then(|c| c.query_row("PRAGMA user_version", [], |r| r.get::<_, i64>(0)).map_err(anyhow::Error::from)).map(|v| v >= SCHEMA_VERSION).unwrap_or(false) {
                    let _ = std::fs::remove_file(&copy);
                }
                migrate(&mut conn, STEPS).with_context(|| format!("upgrading {} failed and it was left as it was; a copy from before the attempt is at {}", path.display(), copy.display()))?;
                prune_snapshots(path, "before-upgrade-", KEEP_UPGRADE_SNAPSHOTS);
            } else {
                migrate(&mut conn, STEPS)?;
            }
        }
        private_text::reseal_on_open(&mut conn, path)?;
        let readers = open_file_readers(path, &conn);
        Ok(assemble(conn, Some(path.to_path_buf()), readers))
    }

    #[cfg(test)]
    pub(crate) fn execute_batch_for_test(&self, sql: &str) {
        self.db().execute_batch(sql).unwrap();
    }

    pub fn in_memory() -> Result<Store> {
        let uri = shared_memory_uri();
        if let Ok(mut conn) = open_shared_memory(&uri, true) {
            conn.busy_timeout(std::time::Duration::from_secs(5))?;
            conn.execute_batch(PRAGMAS)?;
            migrate(&mut conn, STEPS)?;
            let readers = open_memory_readers(&uri, &conn);
            if !readers.is_empty() {
                return Ok(assemble(conn, None, readers));
            }
            // Shared cache opened, but a query-only reader could not see it. One connection still works.
            return Ok(assemble(conn, None, Vec::new()));
        }
        let mut conn = Connection::open_in_memory()?;
        conn.busy_timeout(std::time::Duration::from_secs(5))?;
        conn.execute_batch(PRAGMAS)?;
        migrate(&mut conn, STEPS)?;
        Ok(assemble(conn, None, Vec::new()))
    }

    /// The folder that holds the database file. None when the database lives only in memory.
    pub fn directory(&self) -> Option<&Path> {
        self.path.as_deref().and_then(|p| p.parent()).filter(|p| !p.as_os_str().is_empty())
    }

    /// The data format of the open database.
    pub fn schema_version(&self) -> Result<i64> {
        user_version(&self.read())
    }

    /// Look for damage: broken pages or indexes, and rows that point at rows which no longer exist.
    /// Returns what was found, in SQLite's words; an empty list means the database is sound.
    pub fn integrity(&self) -> Result<Vec<String>> {
        integrity_problems(&self.read())
    }

    /// Save a complete, consistent copy of the database in the `backups` folder beside it (or at `to`),
    /// while Heron keeps running. Returns where the copy is.
    pub fn backup(&self, to: Option<&Path>) -> Result<PathBuf> {
        let Some(path) = &self.path else { bail!("this database lives only in memory and cannot be backed up") };
        let db = self.db();
        match to {
            Some(to) => {
                snapshot_to(&db, to)?;
                Ok(to.to_path_buf())
            }
            None => snapshot(&db, path, "backup"),
        }
    }

    /// Replace the database at `path` with the copy in `from`.
    ///
    /// The copy is checked first (it must be an undamaged Heron database, no newer than this build
    /// understands), then the current database is itself saved to the `backups` folder, so a restore
    /// can be undone by restoring that. If the current database is damaged it cannot be copied through
    /// SQLite, so its files are moved to the `backups` folder exactly as they are instead. The content
    /// is replaced through SQLite, in one transaction, and then upgraded if it is from an older version. Returns where the previous database was saved
    /// (`None` if there was nothing there to save).
    pub fn restore(path: &Path, from: &Path) -> Result<Option<PathBuf>> {
        crate::test_isolation::refuse_real_data_dir(path);
        crate::test_isolation::refuse_real_data_dir(from);
        let source = open_stored(from, rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY).with_context(|| format!("cannot open {}", from.display()))?;
        let Ok(version) = user_version(&source) else { bail!("{} is not a database", from.display()) };
        if !has_data(&source).unwrap_or(false) {
            bail!("{} is not a Heron database", from.display());
        }
        if version > SCHEMA_VERSION {
            bail!("{} was made by a newer version of Heron (data format {version}; this version understands up to {SCHEMA_VERSION})", from.display());
        }
        let problems = damage(&source).unwrap_or_else(|e| vec![e.to_string()]);
        if !problems.is_empty() {
            bail!("{} is damaged and was not restored ({})", from.display(), problems.join("; "));
        }
        // Checked before anything is copied: the upgrade below writes, and would set them off.
        let foreign = foreign_schema(&source)?;
        if !foreign.is_empty() {
            bail!("{} was not restored: it holds SQL that Heron's own data does not ({}), which could change your permission rules behind your back. Restore a copy Heron made", from.display(), foreign.join(", "));
        }
        if let Some(p) = path.parent() {
            std::fs::create_dir_all(p)?;
        }
        // Save what is there now. A sound database is copied through SQLite. A damaged one cannot be
        // read that way (that is what damaged means), and it is exactly the case a restore is for: its
        // files are moved aside as they are, untouched, and the restore goes into a new file.
        let previous = match open_stored(path, rusqlite::OpenFlags::SQLITE_OPEN_READ_WRITE | rusqlite::OpenFlags::SQLITE_OPEN_CREATE) {
            Ok(live) => {
                let sound = damage(&live).map(|d| d.is_empty()).unwrap_or(false);
                match (sound, has_data(&live)) {
                    (true, Ok(true)) => Some(snapshot(&live, path, "before-restore")?),
                    (true, Ok(false)) => None,
                    _ => {
                        drop(live);
                        Some(set_aside_damaged(path)?)
                    }
                }
            }
            Err(_) => Some(set_aside_damaged(path)?),
        };
        let mut live = open_stored(path, rusqlite::OpenFlags::SQLITE_OPEN_READ_WRITE | rusqlite::OpenFlags::SQLITE_OPEN_CREATE)?;
        live.busy_timeout(std::time::Duration::from_secs(5))?;
        {
            let copy = rusqlite::backup::Backup::new(&source, &mut live)?;
            copy.run_to_completion(256, std::time::Duration::from_millis(0), None).with_context(|| match &previous {
                Some(p) => format!("restoring into {} failed; the previous database is at {}", path.display(), p.display()),
                None => format!("restoring into {} failed", path.display()),
            })?;
        }
        drop(live);
        drop(source);
        Store::open(path)?;
        Ok(previous)
    }

    /// The value of `k` in the kv table of the database at `path`, read without opening it as Heron
    /// does (no upgrade, nothing written). `None` when there is no database or no such value. While
    /// another program is writing, it waits as [`Store::open`] does before it gives up with an error.
    pub fn peek_kv(path: &Path, k: &str) -> Result<Option<String>> {
        Ok(Self::peek(path, |conn| conn.query_row("SELECT v FROM kv WHERE k=?", [k], |r| r.get(0)).optional())?.flatten())
    }

    /// Run `read` on the database at `path`, opened read-only without opening it as Heron does (no
    /// upgrade, nothing written). `None` when there is no database. While another program is
    /// writing, it waits as [`Store::open`] does before it gives up with an error.
    pub fn peek<T>(path: &Path, read: impl FnOnce(&Connection) -> rusqlite::Result<T>) -> Result<Option<T>> {
        if !path.exists() {
            return Ok(None);
        }
        let conn = peek_connection(path)?;
        Ok(Some(read(&conn)?))
    }

    /// Housekeeping for a long-running process: fold the write-ahead log back into the main file so it
    /// cannot grow without limit, and let SQLite refresh its query statistics.
    pub fn maintain(&self) -> Result<()> {
        let old = now_ts() - crate::journal::RETAIN_SECS;
        self.with_conn(|c| crate::journal::sql::prune(c, old))?;
        self.with_conn(|c| organism::prune(c, old))?;
        let db = self.db();
        // Statistics first (that is itself a write), then the fold, so the log ends up empty.
        db.execute_batch("PRAGMA optimize;")?;
        db.query_row("PRAGMA wal_checkpoint(TRUNCATE)", [], |_| Ok(())).optional()?;
        Ok(())
    }

    /// The live permission policy of the app that owns this store, while that app exists. A tool
    /// call reads its standing `read:` rules from here rather than from its settings snapshot, so a
    /// rule revoked during a run is gone for the run's next command.
    pub fn live_policy(&self) -> Option<Arc<crate::permissions::Policy>> {
        self.live_policy.read().unwrap_or_else(|e| e.into_inner()).upgrade()
    }

    /// Make `policy` the one [`Store::live_policy`] returns, for this store and its clones.
    pub(crate) fn set_live_policy(&self, policy: &Arc<crate::permissions::Policy>) {
        *self.live_policy.write().unwrap_or_else(|e| e.into_inner()) = Arc::downgrade(policy);
    }

    /// The running app that owns this store, for a tool that changes Heron's own settings. None in a
    /// program that only opened the database.
    pub(crate) fn live_app(&self) -> Option<Arc<crate::app::App>> {
        self.live_app.read().unwrap_or_else(|e| e.into_inner()).upgrade()
    }

    pub(crate) fn set_live_app(&self, app: &Arc<crate::app::App>) {
        *self.live_app.write().unwrap_or_else(|e| e.into_inner()) = Arc::downgrade(app);
    }

    /// The writing connection. Reads that only look go through [`Store::read`] instead, so they do
    /// not queue behind this lock.
    fn db(&self) -> MutexGuard<'_, Connection> {
        self.pool.writer.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// A read-only connection. Callers do not block each other while a free reader remains, and a
    /// file database in WAL mode does not make them wait on [`Store::db`]. When the pool is empty
    /// (a private `:memory:` database), this is the writer.
    pub(crate) fn read(&self) -> MutexGuard<'_, Connection> {
        let n = self.pool.readers.len();
        if n == 0 {
            return self.db();
        }
        let start = self.pool.next_reader.fetch_add(1, Ordering::Relaxed);
        for step in 0..n {
            let idx = (start + step) % n;
            match self.pool.readers[idx].try_lock() {
                Ok(guard) => return guard,
                Err(TryLockError::Poisoned(poisoned)) => return poisoned.into_inner(),
                Err(TryLockError::WouldBlock) => {}
            }
        }
        let idx = start % n;
        self.pool.readers[idx].lock().unwrap_or_else(|e| e.into_inner())
    }

    #[cfg(test)]
    fn reader_pool_len(&self) -> usize {
        self.pool.readers.len()
    }

    /// Run `f` on the writing connection while holding its lock, recovering a poisoned lock as
    /// [`Store::db`] does. `f` must never call a `Store` method: the lock is a `std::sync::Mutex`,
    /// which is not re-entrant, so such a call would deadlock.
    pub(crate) fn with_conn<T>(&self, f: impl FnOnce(&mut Connection) -> Result<T>) -> Result<T> {
        f(&mut self.db())
    }

    fn delete_session_in(tx: &rusqlite::Transaction, id: &str) -> Result<()> {
        tx.execute("UPDATE job_runs SET session_id=NULL WHERE session_id=?", [id])?;
        tx.execute("UPDATE finished_jobs SET session_id=NULL WHERE session_id=?", [id])?;
        tx.execute("DELETE FROM session_projects WHERE session_id=?", [id])?;
        tx.execute("DELETE FROM sessions WHERE id=?", [id])?;
        for flag in [SessionFlag::Pinned, SessionFlag::Archived] {
            tx.execute("DELETE FROM kv WHERE k=?", [flag.key(id)])?;
        }
        // The agent and the outside-content mark belong to this conversation.
        // The activity log stays: it is append-only.
        tx.execute("DELETE FROM kv WHERE k=?", [format!("session_agent:{id}")])?;
        tx.execute("DELETE FROM kv WHERE k=?", [format!("tainted:{id}")])?;
        // Its folder grants and marks, and what it parked or saved, go with it. The egress ledger
        // stays beside the activity log: the database refuses changes to it.
        for key in ["answer_context", "answer_ticket", "memory_summary", "grants", "egress-gate:secret-read", "session_from", "handed_out", "script_only", "session_model_policy", "session_account", "session_covering", "team", "team_phone", "team_member", "waiting", "copy_of", "piece", "words_outside", "heron_rang", "asks_first", "opened_here", "harness", "check", "check_result", "summarized", "later_notes"] {
            tx.execute("DELETE FROM kv WHERE k=?", [format!("{key}:{id}")])?;
        }
        let opinions = opinions::about(id);
        tx.execute("DELETE FROM kv WHERE substr(k, 1, length(?1)) = ?1", [&opinions])?;
        crate::changes::session_deleted(tx, id)?;
        for table in ["approvals", "checkpoints"] {
            tx.execute(&format!("DELETE FROM {table} WHERE session_id=?"), [id])?;
        }
        Self::delete_suggestions_in(tx, "session_id=?1", id)?;
        organism::forget_session(tx, id)
    }

    /// Little-endian `f32`s, the same layout `memory::to_blob` writes.
    fn embedding_floats(blob: &[u8]) -> Vec<f32> {
        blob.as_chunks::<4>().0.iter().map(|chunk| f32::from_le_bytes(*chunk)).collect()
    }

    fn slot_accepts(key: &EmbedKey, embedder: &str, confirmed: bool, dims: usize) -> bool {
        if key.embedder != embedder || key.dims != dims {
            return false;
        }
        match key.confirmed {
            -1 => true,
            0 => !confirmed,
            1 => confirmed,
            _ => false,
        }
    }

    /// Drop every cached vector and move the generation forward, so a search that already read the
    /// old generation cannot store a snapshot from before this change.
    fn clear_embed_cache(&self) {
        let mut cache = self.embed_cache.lock().unwrap_or_else(|e| e.into_inner());
        self.embed_generation.fetch_add(1, Ordering::AcqRel);
        cache.clear();
    }

    /// Current vectors for `ids`, read on `db` (the writer). An id that is retired or has no vector
    /// is absent, which removes it from the cache.
    fn current_embed_rows(db: &Connection, ids: &[i64]) -> Result<Vec<CachedVector>> {
        let mut out = Vec::new();
        for chunk in ids.chunks(200) {
            let marks = vec!["?"; chunk.len()].join(",");
            let sql = format!("SELECT id, embedder, confirmed, embedding FROM memories WHERE invalid_at IS NULL AND embedding IS NOT NULL AND id IN ({marks}) AND id NOT IN ({})", memory_lifecycle::EXPIRED);
            let mut st = db.prepare(&sql)?;
            let rows = st.query_map(rusqlite::params_from_iter(chunk), |row| {
                Ok(CachedVector { id: row.get(0)?, embedder: row.get(1)?, confirmed: row.get::<_, i64>(2)? != 0, vector: Self::embedding_floats(&row.get::<_, Vec<u8>>(3)?) })
            })?;
            for row in rows {
                let row = row?;
                if !row.vector.is_empty() {
                    out.push(row);
                }
            }
        }
        Ok(out)
    }

    /// Change only the cached rows for `ids`. `db` must be the writer, still held, so the read of
    /// those rows and the cache edit cannot pass another write. Slots that were never filled stay
    /// empty, so a later search still loads the whole set from the database. The generation moves
    /// with the edit: a snapshot loaded at the previous generation is not written back over this one.
    fn note_memory_ids(&self, db: &Connection, ids: &[i64]) {
        if ids.is_empty() {
            return;
        }
        let Ok(rows) = Self::current_embed_rows(db, ids) else {
            self.clear_embed_cache();
            return;
        };
        let touched: HashSet<i64> = ids.iter().copied().collect();
        let mut cache = self.embed_cache.lock().unwrap_or_else(|e| e.into_inner());
        let generation = self.embed_generation.fetch_add(1, Ordering::AcqRel) + 1;
        for (key, slot) in cache.iter_mut() {
            let mut next = Vec::with_capacity(slot.rows.len() + rows.len());
            for (id, vector) in slot.rows.iter() {
                if !touched.contains(id) {
                    next.push((*id, vector.clone()));
                }
            }
            for row in &rows {
                if Self::slot_accepts(key, &row.embedder, row.confirmed, row.vector.len()) {
                    next.push((row.id, row.vector.clone()));
                }
            }
            slot.rows = next.into();
            slot.generation = generation;
        }
    }

    fn confirmed_key(confirmed: Option<bool>) -> i8 {
        match confirmed {
            None => -1,
            Some(false) => 0,
            Some(true) => 1,
        }
    }

    fn embed_key(embedder: &str, confirmed: Option<bool>, dims: usize) -> EmbedKey {
        EmbedKey { embedder: embedder.to_string(), confirmed: Self::confirmed_key(confirmed), dims }
    }

    fn approval_rows(&self, sql: &str, args: &[&dyn rusqlite::ToSql]) -> Result<Vec<ParkedApproval>> {
        let db = self.read();
        let mut st = db.prepare(sql)?;
        let v = st
            .query_map(args, |r| {
                Ok(ParkedApproval {
                    id: r.get(0)?, ts: r.get(1)?, session_id: r.get(2)?, tool: r.get(3)?, args: r.get(4)?, summary: r.get(5)?, detail: r.get(6)?,
                    risk: r.get(7)?, tainted: r.get::<_, i64>(8)? != 0, origin: r.get(9)?, status: r.get(10)?, result: r.get(11)?, card: String::new(),
                })
            })?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        Ok(v.into_iter().map(|mut row| {
            row.args = self.open_text(&row.args);
            row.summary = self.open_text(&row.summary);
            row.detail = self.open_text(&row.detail);
            if let Some(result) = row.result.as_mut() {
                *result = self.open_text(result);
            }
            row.name_card();
            row
        }).collect())
    }

    fn insert_job_run(tx: &rusqlite::Transaction, schedule_id: i64, name: &str, due_at: i64) -> Result<i64> {
        tx.execute("INSERT INTO job_runs(schedule_id, name, due_at, started_at, status) VALUES (?,?,?,?,'running')", params![schedule_id, name, due_at, now_ts()])?;
        let id = tx.last_insert_rowid();
        // Which Heron process carries it out, so another one that starts does not call it stopped.
        tx.execute("INSERT OR REPLACE INTO kv(k,v) VALUES ('job_proc:' || ?, ?)", params![id, crate::journal::proc_id()])?;
        // Keep the last 500 finished runs. A run still in progress is never removed, however old.
        tx.execute("DELETE FROM job_runs WHERE status != 'running' AND id NOT IN (SELECT id FROM job_runs WHERE status != 'running' ORDER BY id DESC LIMIT 500)", [])?;
        Ok(id)
    }

    /// The key that stored text is sealed with. `Ok(None)` only for a store that has no file.
    /// A key that cannot be read is an error: the caller must not go on as if there were none.
    fn text_key(&self) -> Result<Option<String>> {
        let Some(home) = self.path.as_ref().and_then(|p| p.parent()) else { return Ok(None) };
        crate::config::Config::database_key(home).map(Some)
    }

    /// The prepared cipher for [`Store::text_key`], kept after the first time the key was read and
    /// found usable. `Ok(None)` for a store that has no file; `Ok(Some(Err(())))` for a key that is
    /// not a usable key. A key that cannot be read is an error, and is asked for again next time.
    fn sealer(&self) -> Result<Option<std::result::Result<&crate::fieldcrypt::Sealer, ()>>> {
        if let Some(ready) = self.sealer.get() {
            return Ok(Some(Ok(ready)));
        }
        let Some(key) = self.text_key()? else { return Ok(None) };
        Ok(Some(crate::fieldcrypt::Sealer::new(&key).map(|made| self.sealer.get_or_init(|| made))))
    }

    /// Seal text for storing. Fails rather than store plain text when the key cannot be read.
    pub(crate) fn seal_text(&self, text: &str) -> Result<String> {
        match self.sealer()? {
            Some(sealer) => sealer.and_then(|s| s.seal(text)).map_err(|()| anyhow::anyhow!("could not encrypt text for the database: the database key is not usable")),
            None => Ok(text.to_string()),
        }
    }

    /// Open stored text for showing. Text that cannot be opened comes back as stored.
    pub(crate) fn open_text(&self, text: &str) -> String {
        self.try_open_text(text).unwrap_or_else(|_| text.to_string())
    }

    /// Open stored text. Sealed text that cannot be opened (the key cannot be read, or is not the
    /// key it was sealed with) is an error, so nothing is decided on text that was not read.
    pub(crate) fn try_open_text(&self, text: &str) -> Result<String> {
        if !crate::fieldcrypt::is_sealed(text) {
            return Ok(text.to_string());
        }
        let sealer = match self.sealer.get() {
            Some(ready) => Ok(ready),
            None => {
                let home = self.path.as_ref().and_then(|p| p.parent()).ok_or_else(|| anyhow::anyhow!("this text is encrypted and the database has no key"))?;
                // Reading encrypted text must never mint a replacement for a missing key.
                let key = crate::config::Config::existing_database_key(home)?;
                crate::fieldcrypt::Sealer::new(&key).map(|made| self.sealer.get_or_init(|| made))
            }
        };
        sealer.and_then(|s| s.try_open(text)).map_err(|()| anyhow::anyhow!("this text was encrypted with a different database key"))
    }

    /// Whether this computer holds the key that conversation text in the database was encrypted with.
    /// True when there is none to read.
    pub fn conversations_open(&self) -> bool {
        let db = self.read();
        let queries = [
            "SELECT json FROM messages WHERE json LIKE 'enc1:%' LIMIT 1",
            "SELECT title FROM sessions WHERE title LIKE 'enc1:%' LIMIT 1",
            "SELECT summary FROM sessions WHERE summary LIKE 'enc1:%' LIMIT 1",
            "SELECT v FROM kv WHERE substr(k, 1, 6)='trace:' AND v LIKE 'enc1:%' LIMIT 1",
        ];
        queries.iter().all(|sql| {
            let sealed = db.query_row(sql, [], |r| r.get::<_, String>(0));
            sealed.map_or(true, |text| self.try_open_text(&text).is_ok())
        })
    }

    /// Every stored mail row from `sender`, for telling copies of one mail apart.
    fn mail_copies(&self, sender: &str) -> Vec<MailCopy> {
        let db = self.read();
        let Ok(mut st) = db.prepare("SELECT id, ref, ts, title, dmarc_pass FROM knowledge WHERE sender=?") else { return vec![] };
        let copies = st
            .query_map([sender], |r| {
                let reference: String = r.get(1)?;
                Ok(MailCopy { id: r.get(0)?, message_id: message_id(&reference), ts: r.get(2)?, title: r.get(3)?, dmarc_failed: r.get::<_, Option<bool>>(4)? == Some(false) })
            })
            .map(|rows| rows.flatten().collect())
            .unwrap_or_default();
        copies
    }

    fn knowledge_rows(&self, sql: &str, args: &[&dyn rusqlite::ToSql]) -> Result<Vec<KnowledgeItem>> {
        let db = self.read();
        let mut st = db.prepare(sql)?;
        let v = st
            .query_map(args, |r| Ok(KnowledgeItem { id: r.get(0)?, source: r.get(1)?, reference: r.get(2)?, title: r.get(3)?, body: r.get(4)?, ts: r.get(5)? }))?
            .collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }

    fn card_rows(&self, sql: &str, args: &[&dyn rusqlite::ToSql]) -> Result<Vec<Card>> {
        let db = self.read();
        let mut st = db.prepare(sql)?;
        let v = st
            .query_map(args, |r| {
                let json = |s: String| serde_json::from_str(&s).unwrap_or(serde_json::Value::Null);
                Ok(Card {
                    id: r.get(0)?,
                    ts: r.get(1)?,
                    kind: r.get(2)?,
                    class: r.get(3)?,
                    title: r.get(4)?,
                    why: r.get(5)?,
                    status: r.get(6)?,
                    evidence: json(r.get(7)?),
                    params: json(r.get(8)?),
                    expires_at: r.get(9)?,
                    answered_at: r.get(10)?,
                    reason: r.get(11)?,
                    session_id: r.get(12)?,
                    prompt: r.get(13)?,
                })
            })?
            .collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }

    const CARD_COLUMNS: &'static str = "id, ts, kind, class, title, why, status, evidence, params, expires_at, answered_at, reason, session_id, prompt";
}

fn session_grant_id_ok(id: &str) -> bool {
    !id.is_empty()
        && id.len() <= 80
        && id.chars().all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_')
}

fn grant_rule_ok(rule: &str) -> bool {
    !rule.is_empty() && rule.len() <= 2000 && !rule.chars().any(char::is_control)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// One mail row as each source stores it: `(source, ref, subject, ts, dmarc)`.
    fn add_mail(store: &Store, rows: &[(&str, &str, &str, i64, Option<bool>)]) -> Vec<i64> {
        rows.iter()
            .map(|(source, reference, subject, ts, dmarc)| {
                store.upsert_knowledge(source, reference, subject, "From: Dana <dana@bank.test>\n\nwire the money", *ts).unwrap();
                store.set_mail_auth(source, reference, Some("dana@bank.test"), *dmarc).unwrap();
                store.db().query_row("SELECT id FROM knowledge WHERE source=? AND ref=?", params![source, reference], |r| r.get(0)).unwrap()
            })
            .collect()
    }

    #[test]
    fn dmarc_fail_on_one_copy_vetoes_its_twins() {
        let store = Store::in_memory().unwrap();
        let now = 1_800_000_000;
        // A forged mail read over IMAP fails DMARC; the Mail app and an OAuth account store copies
        // with no result. IMAP keeps the Message-ID with brackets, the Mail app sends it bare.
        let ids = add_mail(&store, &[
            ("email", "<Forged-1@bank.test>", "Wire today", now, Some(false)),
            ("mail_local", "forged-1@bank.test", "Wire today", now + 2, None),
            // No Message-ID on either side: the same date and subject are the same mail. An OAuth
            // copy matches only when its provider's date equals the Date header IMAP read.
            ("email", "Mon, 1 Jan 2027 09:00:00 +0000|Dana <dana@bank.test>|Invoice", "Invoice", now - 600, Some(false)),
            ("oauth_google_mail", "18c0ffee", "Invoice", now - 600, None),
            // Another mail from the same address is untouched, as is an OAuth copy dated otherwise.
            ("mail_local", "real-2@bank.test", "Lunch", now - 60, None),
            ("oauth_google_mail", "18c0ffef", "Wire today", now + 5, None),
        ]);
        for twin in [ids[1], ids[3]] {
            assert_eq!(store.mail_auth(twin), (Some("dana@bank.test".into()), Some(false)), "row {twin}");
            assert_eq!(crate::link::triage::sender_gate(true, true, store.mail_auth(twin).1), crate::link::triage::Gate::Ineligible);
        }
        assert_eq!(store.mail_auth(ids[4]).1, None, "a different Message-ID");
        assert_eq!(store.mail_auth(ids[5]).1, None, "the same subject at another time, with no Message-ID");
        assert_eq!(store.mail_auth(ids[0]).1, Some(false));
    }

    #[test]
    fn known_sender_count_ignores_duplicate_copies() {
        let store = Store::in_memory().unwrap();
        let now = 1_800_000_000;
        // Two real mails, each stored by IMAP and by the Mail app: two mails, not four.
        let ids = add_mail(&store, &[
            ("email", "<a@bank.test>", "One", now - 300, Some(true)),
            ("mail_local", "a@bank.test", "One", now - 300, None),
            ("email", "<b@bank.test>", "Two", now - 200, None),
            ("mail_local", "b@bank.test", "Two", now - 199, None),
            // This mail, and its own copy with a slightly earlier date, are not earlier mail.
            ("email", "<this@bank.test>", "Now", now, None),
            ("mail_local", "this@bank.test", "Now", now - 1, None),
        ]);
        assert_eq!(store.mail_count_from("dana@bank.test", 0, now, ids[4]), 2);
        // A chain of copies is one mail: IMAP and the Mail app share a Message-ID, and an OAuth copy
        // shares the Mail app's date and subject.
        add_mail(&store, &[("email", "<c@bank.test>", "Three", now - 100, None), ("mail_local", "c@bank.test", "Three", now - 99, None), ("oauth_microsoft_mail", "AAMkAD1", "Three", now - 99, None)]);
        assert_eq!(store.mail_count_from("dana@bank.test", 0, now, ids[4]), 3);
        // A copy that failed DMARC takes its twins out of the count.
        add_mail(&store, &[("oauth_google_mail", "18c0ffee", "Two", now - 199, Some(false))]);
        assert_eq!(store.mail_count_from("dana@bank.test", 0, now, ids[4]), 2, "\"Two\" is out, through the Mail app copy to the IMAP one");
        // Mail outside the window is not counted.
        assert_eq!(store.mail_count_from("dana@bank.test", now - 250, now, ids[4]), 1);
    }
    #[test]
    fn kv_set_many_rolls_back_all_values_when_one_write_fails() {
        let store = Store::in_memory().unwrap();
        store.execute_batch_for_test(
            "CREATE TRIGGER reject_kv_write BEFORE INSERT ON kv
             WHEN NEW.k = 'reject'
             BEGIN SELECT RAISE(ABORT, 'rejected key'); END;",
        );
        assert!(store.kv_set_many(&[("first", "one"), ("reject", "no")]).is_err());
        assert_eq!(store.kv_get("first"), None);
    }

    #[test]
    fn the_activity_log_chain_holds_when_two_herons_write_at_once() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("heron.db");
        let writers: Vec<_> = (0..2)
            .map(|w| {
                let store = Store::open(&path).unwrap();
                std::thread::spawn(move || {
                    for i in 0..150 {
                        store.audit("s", "shell", &format!("{w}-{i}"), "allowed", "ok");
                    }
                })
            })
            .collect();
        for w in writers {
            w.join().unwrap();
        }
        let (checked, first_bad) = Store::open(&path).unwrap().verify_audit().unwrap();
        assert_eq!((checked, first_bad), (300, None), "two processes writing at once must not look like tampering");
    }

    /// An in-memory store is one shared cache, where a table being written answered "table is locked"
    /// to a reader at once. That failed `stopped_run_rehashes_without_a_notice` now and then in CI.
    #[test]
    fn an_in_memory_read_during_a_write_is_not_refused() {
        let store = Store::in_memory().unwrap();
        assert!(store.reader_pool_len() > 0);
        store.audit("s", "t", "a", "d", "r");
        let writer = store.db();
        writer.execute_batch("BEGIN IMMEDIATE; INSERT INTO audit(ts, session_id, tool, args, decision) VALUES (1, 's', 't', '', 'd');").unwrap();
        store.audit_log(10).unwrap();
        writer.execute_batch("ROLLBACK").unwrap();
    }

    #[test]
    fn an_activity_log_entry_waits_for_a_busy_database_instead_of_being_dropped() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("heron.db");
        let store = Store::open(&path).unwrap();
        // As on Windows, where SQLite can refuse a write as busy at once: no waiting inside SQLite.
        store.db().busy_timeout(std::time::Duration::ZERO).unwrap();
        let other = crate::test_isolation::open_connection(&path).unwrap();
        other.execute_batch("BEGIN IMMEDIATE").unwrap();
        let release = std::thread::spawn(move || {
            std::thread::sleep(std::time::Duration::from_millis(300));
            other.execute_batch("COMMIT").unwrap();
        });
        store.audit("s", "shell", "ls", "allowed", "ok");
        release.join().unwrap();
        assert_eq!(store.verify_audit().unwrap(), (1, None), "the entry written while the database was busy is missing");
    }

    #[test]
    fn sessions_and_messages_roundtrip() {
        let s = Store::in_memory().unwrap();
        let id = s.create_session("t", "user").unwrap();
        s.append_message(&id, &Message::user("hi")).unwrap();
        s.append_message(&id, &Message::assistant("hello")).unwrap();
        assert_eq!(s.load_messages(&id).unwrap().len(), 2);
        assert_eq!(s.resolve_session(&id[..4]).unwrap(), id);
        s.replace_messages(&id, &[Message::user("only")]).unwrap();
        assert_eq!(s.load_messages(&id).unwrap()[0].text(), "only");
        assert_eq!(s.list_sessions(10, true).unwrap()[0].messages, 1);
        s.delete_session(&id).unwrap();
        assert!(s.load_messages(&id).unwrap().is_empty());
    }

    #[test]
    fn deleting_a_session_drops_its_agent_and_taint_and_keeps_the_audit() {
        let s = Store::in_memory().unwrap();
        let id = s.create_session("t", "user").unwrap();
        s.kv_set(&format!("session_agent:{id}"), "mango").unwrap();
        s.kv_set(&format!("tainted:{id}"), "1").unwrap();
        s.set_session_flag(&id, SessionFlag::Pinned, true).unwrap();
        s.audit(&id, "shell", "ls", "allowed", "ok");
        s.delete_session(&id).unwrap();
        assert!(s.kv_get(&format!("session_agent:{id}")).is_none());
        assert!(s.kv_get(&format!("tainted:{id}")).is_none());
        assert!(s.kv_get(&format!("pinned:{id}")).is_none());
        let (checked, bad) = s.verify_audit().unwrap();
        assert_eq!((checked, bad), (1, None), "the activity log stays after the conversation is deleted");
    }

    #[test]
    fn fts_stays_in_sync_on_update_and_delete() {
        let s = Store::in_memory().unwrap();
        let id = s.insert_memory("fact", "user loves espresso", "coffee", 0.5, "", None, true, "hash-v1").unwrap();
        assert_eq!(s.fts_memories("\"espresso\"", 5).unwrap(), vec![id]);
        s.update_memory(id, "user loves green tea", "tea", 0.5, None, true, "hash-v1").unwrap();
        assert!(s.fts_memories("\"espresso\"", 5).unwrap().is_empty());
        assert_eq!(s.fts_memories("\"tea\"", 5).unwrap(), vec![id]);
        assert!(s.delete_memory(id).unwrap());
        assert!(s.fts_memories("\"tea\"", 5).unwrap().is_empty());
    }

    #[test]
    fn activity_log_is_append_only_and_tamper_evident() {
        let s = Store::in_memory().unwrap();
        s.audit("s1", "shell", "{\"command\":\"ls\"}", "allowed", "ok");
        s.audit("s1", "write_file", "{\"path\":\"a\"}", "approved", "wrote");
        s.audit("s2", "shell", "{\"command\":\"rm x\"}", "denied-by-user", "");
        assert_eq!(s.verify_audit().unwrap(), (3, None));
        // The database itself refuses to change or remove entries.
        assert!(s.db().execute("UPDATE audit SET decision='allowed' WHERE id=3", []).is_err());
        assert!(s.db().execute("DELETE FROM audit WHERE id=2", []).is_err());
        assert_eq!(s.verify_audit().unwrap(), (3, None));
        // Someone who edits the file directly (bypassing those guards) is still caught by the chain.
        s.db().execute_batch("DROP TRIGGER audit_no_update; UPDATE audit SET decision='allowed' WHERE id=3;").unwrap();
        assert_eq!(s.verify_audit().unwrap(), (2, Some(3)));
        s.db().execute_batch("UPDATE audit SET decision='denied-by-user' WHERE id=3; UPDATE audit SET result='edited' WHERE id=1;").unwrap();
        assert_eq!(s.verify_audit().unwrap(), (0, Some(1)));
    }

    #[test]
    fn sessions_record_their_origin() {
        let s = Store::in_memory().unwrap();
        for origin in ["user", "telegram", "schedule", "automation", "proactive"] {
            let id = s.create_session("t", origin).unwrap();
            assert_eq!(s.session_origin(&id).as_deref(), Some(origin));
        }
        assert_eq!(s.session_origin("no-such-session"), None);
        // A row written without an origin (as format 2 wrote them) counts as the user's.
        s.db().execute("INSERT INTO sessions(id, title, created_at, updated_at) VALUES ('old1', 't', 1, 1)", []).unwrap();
        assert_eq!(s.session_origin("old1").as_deref(), Some("user"));
    }

    #[test]
    fn audit_rows_keep_the_outside_content_mark_inside_the_chain() {
        let s = Store::in_memory().unwrap();
        s.audit("s1", "read_file", "a", "allowed", "ok");
        let row = AuditRow { session_id: "s1", tool: "write_file", args: "b", decision: "approved", result: "wrote", provider: "claude-cli", cli_version: "2.1.3", tainted: true };
        s.audit_row(&row);
        s.audit_row(&AuditRow { tainted: false, ..row });
        assert_eq!(s.verify_audit().unwrap(), (3, None));
        // Newest first: clean, marked, clean.
        let log = s.audit_log(10).unwrap();
        assert_eq!(log.iter().map(|e| e.tainted).collect::<Vec<_>>(), [false, true, false]);
        let stored: Vec<(i64, Option<i64>)> = s.db().prepare("SELECT tainted, hash_version FROM audit ORDER BY id").unwrap().query_map([], |r| Ok((r.get(0)?, r.get(1)?))).unwrap().map(|v| v.unwrap()).collect();
        assert_eq!(stored, [(0, Some(3)), (1, Some(3)), (0, Some(3))], "the mark is its own column; every new row is hash version 3");
        // The mark is hashed: v3 differs with and without it, and from v2.
        assert_ne!(audit_hash_v3("", 7, &row), audit_hash_v3("", 7, &AuditRow { tainted: false, ..row }));
        assert_ne!(audit_hash_v3("", 7, &AuditRow { tainted: false, ..row }), audit_hash_v2("", 7, &row));
        // Stripping the mark breaks the chain at that row.
        s.db().execute_batch("DROP TRIGGER audit_no_update; UPDATE audit SET tainted=0 WHERE id=2;").unwrap();
        assert_eq!(s.verify_audit().unwrap(), (1, Some(2)));
        // So does adding one.
        s.db().execute_batch("UPDATE audit SET tainted=1 WHERE id=2; UPDATE audit SET tainted=1 WHERE id=3;").unwrap();
        assert_eq!(s.verify_audit().unwrap(), (2, Some(3)));
        // Passing a marked row off as version 2 (whose formula ignores the column) is caught too.
        s.db().execute_batch("UPDATE audit SET tainted=0 WHERE id=3; UPDATE audit SET hash_version=2 WHERE id=2;").unwrap();
        assert_eq!(s.verify_audit().unwrap(), (1, Some(2)));
    }

    #[test]
    fn rows_from_before_version_3_verify_as_before_and_cannot_gain_the_mark() {
        let s = Store::in_memory().unwrap();
        // A version 1 row and a version 2 row, as earlier builds wrote them (tainted defaults to 0).
        let first = audit_hash("", 100, "abc", "read_file", "notes.md", "allowed", "ok");
        s.db().execute("INSERT INTO audit(ts, session_id, tool, args, decision, result, hash) VALUES (100,'abc','read_file','notes.md','allowed','ok',?)", [&first]).unwrap();
        let old = AuditRow { session_id: "abc", tool: "shell", args: "ls", decision: "allowed", result: "ok", provider: "codex-cli", cli_version: "0.164.0", tainted: false };
        let second = audit_hash_v2(&first, 101, &old);
        s.db().execute("INSERT INTO audit(ts, session_id, tool, args, decision, result, provider, cli_version, hash_version, hash) VALUES (101,'abc','shell','ls','allowed','ok','codex-cli','0.164.0',2,?)", [&second]).unwrap();
        s.audit_row(&AuditRow { tainted: true, ..old });
        assert_eq!(s.verify_audit().unwrap(), (3, None));
        assert_eq!(s.audit_log(10).unwrap().iter().map(|e| e.tainted).collect::<Vec<_>>(), [true, false, false]);
        // A mark added to an entry from before version 3 is not something Heron wrote.
        s.db().execute_batch("DROP TRIGGER audit_no_update; UPDATE audit SET tainted=1 WHERE id=2;").unwrap();
        assert_eq!(s.verify_audit().unwrap(), (1, Some(2)));
        s.db().execute_batch("UPDATE audit SET tainted=0 WHERE id=2; UPDATE audit SET tainted=1 WHERE id=1;").unwrap();
        assert_eq!(s.verify_audit().unwrap(), (0, Some(1)));
    }

    #[test]
    fn audit_json_says_tainted_and_older_rows_read_clean() {
        let s = Store::in_memory().unwrap();
        // A row from before the mark: no hash_version at all (the version 1 formula).
        s.db().execute("INSERT INTO audit(ts, session_id, tool, args, decision, result, hash) VALUES (1,'s','shell','ls','allowed','ok',NULL)", []).unwrap();
        s.audit_row(&AuditRow { session_id: "s", tool: "shell", args: "ls", decision: "allowed", result: "ok", tainted: true, ..Default::default() });
        let log = s.audit_log(10).unwrap();
        let json = serde_json::to_value(&log).unwrap();
        assert_eq!(json[0]["tainted"], true, "{json}");
        assert_eq!(json[1]["tainted"], false, "{json}");
    }

    #[test]
    fn audit_v2_hash_covers_provider_and_version() {
        let s = Store::in_memory().unwrap();
        let row = AuditRow { session_id: "s1", tool: "shell", args: "ls", decision: "allowed", result: "ok", provider: "claude-cli", cli_version: "2.1.3", tainted: false };
        s.audit_row(&row);
        s.audit("s1", "read_file", "a", "allowed", "ok");
        assert_eq!(s.verify_audit().unwrap(), (2, None));
        let (provider, version, hash_version): (String, String, Option<i64>) = s.db().query_row("SELECT provider, cli_version, hash_version FROM audit WHERE id=1", [], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?))).unwrap();
        assert_eq!((provider.as_str(), version.as_str(), hash_version), ("claude-cli", "2.1.3", Some(AUDIT_HASH_VERSION)));
        let log = s.audit_log(10).unwrap();
        assert_eq!((log[1].provider.as_str(), log[1].cli_version.as_str()), ("claude-cli", "2.1.3"), "the activity log shows which model acted");
        assert_eq!((log[0].provider.as_str(), log[0].cli_version.as_str()), ("", ""));
        // The hash covers the two new fields: changing either one is caught.
        let v2 = audit_hash_v2("", 7, &row);
        assert_ne!(v2, audit_hash_v2("", 7, &AuditRow { provider: "codex-cli", ..row }));
        assert_ne!(v2, audit_hash_v2("", 7, &AuditRow { cli_version: "2.1.4", ..row }));
        assert_ne!(v2, audit_hash("", 7, "s1", "shell", "ls", "allowed", "ok"), "version 2 is not the old formula");
        s.db().execute_batch("DROP TRIGGER audit_no_update; UPDATE audit SET provider='codex-cli' WHERE id=1;").unwrap();
        assert_eq!(s.verify_audit().unwrap(), (0, Some(1)));
        s.db().execute_batch("UPDATE audit SET provider='claude-cli', cli_version='9.9.9' WHERE id=1;").unwrap();
        assert_eq!(s.verify_audit().unwrap(), (0, Some(1)));
        s.db().execute_batch("UPDATE audit SET cli_version='2.1.3' WHERE id=1;").unwrap();
        assert_eq!(s.verify_audit().unwrap(), (2, None));
        // A row cannot be passed off as the old formula to hide the new fields.
        s.db().execute_batch("UPDATE audit SET hash_version=NULL WHERE id=1;").unwrap();
        assert_eq!(s.verify_audit().unwrap(), (0, Some(1)));
        // Nor as a hash version this build does not know.
        s.db().execute_batch("UPDATE audit SET hash_version=4 WHERE id=1;").unwrap();
        assert_eq!(s.verify_audit().unwrap(), (0, Some(1)));
    }

    #[test]
    fn verify_audit_accepts_mixed_v1_and_v2_rows() {
        let s = Store::in_memory().unwrap();
        // Two entries as format 2 wrote them: the first formula, no hash version.
        let first = audit_hash("", 100, "abc", "read_file", "notes.md", "allowed", "ok");
        let second = audit_hash(&first, 101, "abc", "write_file", "notes.md", "approved", "ok");
        for (ts, tool, decision, hash) in [(100, "read_file", "allowed", &first), (101, "write_file", "approved", &second)] {
            s.db().execute("INSERT INTO audit(ts, session_id, tool, args, decision, result, hash) VALUES (?, 'abc', ?, 'notes.md', ?, 'ok', ?)", params![ts, tool, decision, hash]).unwrap();
        }
        // New entries chain on from them with version 2, then an old-style entry again.
        s.audit_row(&AuditRow { session_id: "abc", tool: "shell", args: "ls", decision: "allowed", result: "ok", provider: "codex-cli", cli_version: "0.164.0", tainted: false });
        s.audit("abc", "list_dir", ".", "allowed", "ok");
        let last: String = s.db().query_row("SELECT hash FROM audit ORDER BY id DESC LIMIT 1", [], |r| r.get(0)).unwrap();
        let old_style = audit_hash(&last, 200, "abc", "read_file", "b.md", "allowed", "ok");
        s.db().execute("INSERT INTO audit(ts, session_id, tool, args, decision, result, hash) VALUES (200, 'abc', 'read_file', 'b.md', 'allowed', 'ok', ?)", [&old_style]).unwrap();
        assert_eq!(s.verify_audit().unwrap(), (5, None));
        let versions: Vec<Option<i64>> = s.db().prepare("SELECT hash_version FROM audit ORDER BY id").unwrap().query_map([], |r| r.get(0)).unwrap().collect::<rusqlite::Result<_>>().unwrap();
        assert_eq!(versions, vec![None, None, Some(AUDIT_HASH_VERSION), Some(AUDIT_HASH_VERSION), None]);
        // Tampering with an old row is still caught by the old formula.
        s.db().execute_batch("DROP TRIGGER audit_no_update; UPDATE audit SET decision='denied' WHERE id=2;").unwrap();
        assert_eq!(s.verify_audit().unwrap(), (1, Some(2)));
    }

    #[test]
    fn a_run_in_progress_is_never_pruned_and_is_reported_with_its_notice_in_one_step() {
        let s = Store::in_memory().unwrap();
        let slow = s.add_schedule("slow job", "0 9 * * *", "p", 1, "").unwrap();
        let quick = s.add_schedule("quick job", "* * * * *", "p", 1, "").unwrap();
        let job = |id: i64| s.list_schedules().unwrap().into_iter().find(|j| j.id == id).unwrap();

        // One long run starts and stays in progress while another job runs many hundreds of times.
        assert!(s.claim_due_job(&job(slow), Some(i64::MAX - 1)).unwrap().is_some());
        for n in 0..520 {
            let run = s.claim_due_job(&job(quick), Some(1000 + n)).unwrap().expect("claimed");
            s.finish_job_run(run, "ok", "").unwrap();
        }
        let runs = s.job_runs(1000).unwrap();
        // (Pruning happens as a run starts, so the newest finished run can sit one above the cap.)
        assert!((500..=501).contains(&runs.iter().filter(|r| r.4 == "ok").count()), "finished history is capped");
        assert_eq!(runs.iter().filter(|r| r.0 == "slow job" && r.4 == "running").count(), 1, "the run in progress is still on record");

        // Heron stops. On the next start the run is marked and its notice written together.
        let found = s.recover_interrupted_jobs("it is not known whether it finished", |proc| proc == crate::journal::proc_id()).unwrap();
        assert!(found.is_empty(), "the process that runs it is alive");
        let found = s.recover_interrupted_jobs("it is not known whether it finished", |_| false).unwrap();
        assert_eq!(found, vec![(slow, "slow job".to_string())]);
        let notices: Vec<_> = s.inbox(true, 10).unwrap().into_iter().filter(|m| m.title == "slow job").collect();
        assert_eq!(notices.len(), 1);
        assert!(notices[0].body.contains("not known whether it finished"));
        // Starting again finds nothing new and says nothing twice.
        assert!(s.recover_interrupted_jobs("x", |_| false).unwrap().is_empty());
        assert_eq!(s.inbox(true, 10).unwrap().iter().filter(|m| m.title == "slow job").count(), 1);
    }

    #[test]
    fn tasks_schedules_checkpoints() {
        let s = Store::in_memory().unwrap();
        let t = s.add_task("write report", "", 1, Some("2026-12-01")).unwrap();
        assert!(s.update_task(t, None, None, Some("done"), None, None).unwrap());
        assert_eq!(s.list_tasks(Some("done")).unwrap().len(), 1);
        assert!(s.list_tasks(Some("open")).unwrap().is_empty());

        let sc = s.add_schedule("daily", "0 9 * * *", "brief me", 100, "").unwrap();
        assert_eq!(s.due_schedules(100).unwrap().len(), 1);
        s.advance_schedule(sc, None).unwrap();
        assert!(s.due_schedules(i64::MAX).unwrap().is_empty());
        assert!(!s.list_schedules().unwrap()[0].enabled);
        assert!(s.set_schedule_enabled(sc, true).unwrap());
        assert!(s.list_schedules().unwrap()[0].enabled);
        assert!(s.set_schedule_enabled(sc, false).unwrap());
        assert!(s.due_schedules(i64::MAX).unwrap().is_empty(), "a paused job is not due");
        assert!(!s.set_schedule_enabled(sc + 99, true).unwrap());

        let first = s.save_checkpoint("s", "/a", Some(b"old"), Some("abc")).unwrap();
        assert_eq!(s.last_checkpoint("s").unwrap(), Some((first, "/a".into(), Some(b"old".to_vec()), Some("abc".into()))));
        s.save_checkpoint("s", "/b", None, None).unwrap();
        assert_eq!(s.pop_checkpoint("s").unwrap(), Some(("/b".into(), None)));
        assert_eq!(s.pop_checkpoint("s").unwrap(), Some(("/a".into(), Some(b"old".to_vec()))));
        assert_eq!(s.pop_checkpoint("s").unwrap(), None);
    }

    const A: &str = "google_email:68c0b45ff8d4a21e5bb2430d4507a770";

    #[test]
    fn rename_sources_moves_rows_and_drops_duplicates() {
        let s = Store::in_memory().unwrap();
        s.upsert_knowledge("google_email", "m1", "Invoice", "Pay Acme", 1).unwrap();
        s.upsert_knowledge("google_email", "m2", "Lunch", "Friday", 2).unwrap();
        // An earlier, half-finished run already renamed m2.
        s.upsert_knowledge(A, "m2", "Lunch (renamed)", "Friday", 2).unwrap();
        s.upsert_knowledge("google_calendar", "e1", "Dentist", "When: soon", 3).unwrap();
        s.upsert_knowledge("email", "x1", "IMAP", "untouched", 4).unwrap();
        s.insert_memory("fact", "Acme invoices are due Friday", "google_email", 0.5, "google_email", None, false, "hash-v1").unwrap();
        s.insert_memory("fact", "Lunch with Jo", "work", 0.5, "google_email", None, false, "hash-v1").unwrap();
        s.insert_memory("fact", "IMAP fact", "google_email", 0.5, "email", None, false, "hash-v1").unwrap();
        let cal = "google_calendar:68c0b45ff8d4a21e5bb2430d4507a770";
        let (items, memories) = s.rename_sources(&[("google_email", A), ("google_calendar", cal)]).unwrap();
        assert_eq!((items, memories), (2, 2), "m1 and e1 moved; the duplicate m2 was dropped, not counted");
        assert_eq!(s.knowledge_count("google_email"), 0);
        assert_eq!(s.knowledge_count(A), 2);
        assert_eq!(s.knowledge_count(cal), 1);
        assert_eq!(s.knowledge_count("email"), 1, "other sources are untouched");
        let kept = s.knowledge_of(A, false, 10).unwrap();
        assert!(kept.iter().any(|k| k.title == "Lunch (renamed)") && !kept.iter().any(|k| k.title == "Lunch"), "the renamed row is kept");
        let moved = s.memories_by_source(A, 10).unwrap();
        assert_eq!(moved.len(), 2);
        assert!(moved.iter().any(|m| m.tags == A), "a tag equal to the old name follows it");
        assert!(moved.iter().any(|m| m.tags == "work"), "other tags stay");
        let imap = s.memories_by_source("email", 10).unwrap();
        assert_eq!(imap[0].tags, A, "tags equal to the old name are renamed whatever the row's source");
        // Search still finds the moved rows (the full-text index follows).
        assert_eq!(s.search_knowledge("\"acme\"", Some(A), 5).unwrap().len(), 1);
        // A second run finds nothing to do.
        assert_eq!(s.rename_sources(&[("google_email", A), ("google_calendar", cal)]).unwrap(), (0, 0));
        // All or nothing: a failure part-way leaves every row where it was.
        s.upsert_knowledge("google_email", "m3", "New", "x", 5).unwrap();
        s.upsert_knowledge("google_calendar", "e2", "New", "x", 5).unwrap();
        s.execute_batch_for_test("CREATE TEMP TRIGGER stuck BEFORE UPDATE ON memories BEGIN SELECT RAISE(ABORT, 'disk busy'); END;");
        s.insert_memory("fact", "Blocked", "", 0.5, "google_calendar", None, false, "hash-v1").unwrap();
        assert!(s.rename_sources(&[("google_email", A), ("google_calendar", cal)]).is_err());
        assert_eq!((s.knowledge_count("google_email"), s.knowledge_count("google_calendar")), (1, 1));
        s.execute_batch_for_test("DROP TRIGGER stuck;");
    }

    #[test]
    fn family_queries_match_bare_and_suffixed_names_only() {
        let s = Store::in_memory().unwrap();
        let b = "google_email:b71c0000000000000000000000000000";
        for (source, r) in [("google_email", "1"), (A, "2"), (b, "3"), ("google_emailx", "4"), ("google_email_x", "5"), ("xgoogle_email", "6"), ("google_calendar", "7")] {
            s.upsert_knowledge(source, r, "Invoice", "Pay the invoice", 100 + r.parse::<i64>().unwrap()).unwrap();
        }
        assert_eq!(s.knowledge_count_family("google_email"), 3);
        assert_eq!(s.knowledge_count_family("google_calendar"), 1);
        assert_eq!(s.knowledge_count_family("microsoft_email"), 0);
        let found: Vec<String> = s.search_knowledge_families("\"invoice\"", &["google_email"], 10).unwrap().into_iter().map(|k| k.source).collect();
        let mut sorted = found.clone();
        sorted.sort();
        assert_eq!(sorted, vec!["google_email".to_string(), A.to_string(), b.to_string()]);
        assert_eq!(s.search_knowledge_families("\"invoice\"", &["google_email", "google_calendar"], 10).unwrap().len(), 4);
        assert_eq!(s.search_knowledge_families("\"invoice\"", &["google_email"], 2).unwrap().len(), 2, "the limit applies across the family");
        assert!(s.search_knowledge_families("\"invoice\"", &[], 10).unwrap().is_empty());
        let window: Vec<String> = s.knowledge_between_family("google_email", 101, 102, 10).unwrap().into_iter().map(|k| k.source).collect();
        assert_eq!(window, vec!["google_email".to_string(), A.to_string()], "soonest first, inside the window");
        assert!(s.knowledge_between_family("google_email", 104, 106, 10).unwrap().is_empty(), "google_emailx and google_email_x are not in the family");
    }

    fn multi_account_copies(db: &Path) -> Vec<PathBuf> {
        let mut v: Vec<PathBuf> = std::fs::read_dir(backup_dir(db)).map(|rd| rd.flatten().map(|e| e.path())
            .filter(|p| p.file_name().unwrap().to_string_lossy().starts_with("heron-before-multi-account-")).collect()).unwrap_or_default();
        v.sort();
        v
    }

    #[test]
    fn the_first_migration_backup_survives_a_retry() {
        assert_eq!(Store::in_memory().unwrap().backup_before_multi_account().unwrap(), None, "nothing to copy in memory");
        let dir = tempfile::tempdir().unwrap();
        let db = dir.path().join("heron.db");
        let s = Store::open(&db).unwrap();
        s.upsert_knowledge("google_email", "m1", "Before", "the upgrade", 1).unwrap();
        let first = s.backup_before_multi_account().unwrap().expect("a first copy");
        assert!(first.file_name().unwrap().to_string_lossy().starts_with("heron-before-multi-account-"));
        // A retry later (the copy is no longer new) makes no second copy and keeps the first.
        let old = std::time::SystemTime::now() - std::time::Duration::from_secs(11 * 60);
        std::fs::File::options().write(true).open(&first).unwrap().set_modified(old).unwrap();
        s.rename_sources(&[("google_email", A)]).unwrap();
        assert_eq!(s.backup_before_multi_account().unwrap(), None);
        assert_eq!(multi_account_copies(&db), vec![first.clone()]);
        let copy = crate::test_isolation::open_connection_with_flags(&first, rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY).unwrap();
        let bare: i64 = copy.query_row("SELECT count(*) FROM knowledge WHERE source='google_email'", [], |r| r.get(0)).unwrap();
        assert_eq!(bare, 1, "the copy is from before the rename");
        // Other backups are no reason to skip it, and they do not prune it.
        prune_snapshots(&db, "before-upgrade-", 0);
        assert!(first.exists());

        // A copy cut short (here an empty file) does not count: a real copy is still made beside it.
        let dir = tempfile::tempdir().unwrap();
        let db = dir.path().join("heron.db");
        let s = Store::open(&db).unwrap();
        std::fs::create_dir_all(backup_dir(&db)).unwrap();
        let planted = backup_dir(&db).join("heron-before-multi-account-20260101-000000.db");
        std::fs::write(&planted, b"").unwrap();
        let made = s.backup_before_multi_account().unwrap().expect("a real copy");
        assert!(planted.exists(), "the unusable copy is left where it is");
        assert_eq!(multi_account_copies(&db).len(), 2);
        assert!(has_data(&crate::test_isolation::open_connection_with_flags(&made, rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY).unwrap()).unwrap());
    }
}

/// Upgrades, copies and restores, tried against a database built exactly as Heron 0.1.0 built it.
#[cfg(test)]
pub(crate) mod upgrade_tests {
    mod v0_4_1;
    mod private_text;

    use super::*;

    const RELEASED: &str = include_str!("../../tests/fixtures/schema-v0.1.0.sql");

    /// A database as 0.1.0 would have left it: its schema, no format number, and a little of everything in it.
    fn released_database(path: &Path) {
        let conn = crate::test_isolation::open_connection(path).unwrap();
        // (Git on Windows may hand the file over with CRLF line endings; 0.1.0 itself never wrote those.)
        conn.execute_batch(&RELEASED.replace("\r\n", "\n")).unwrap();
        conn.execute_batch(
            "INSERT INTO sessions(id, title, created_at, updated_at) VALUES ('abc123', 'Planning the trip', 100, 200);
             INSERT INTO messages(session_id, json, created_at) VALUES ('abc123', '{\"role\":\"user\",\"content\":\"book the ferry\"}', 100);
             INSERT INTO memories(kind, content, tags, importance, source, created_at, updated_at) VALUES ('fact', 'Prefers the morning ferry', 'travel', 0.8, 'user', 100, 100);
             INSERT INTO tasks(title, created_at) VALUES ('Renew passport', 100);
             INSERT INTO schedules(name, cron, prompt, next_run, created_at) VALUES ('Morning brief', '0 9 * * 1-5', 'brief me', 4102444800, 100);
             INSERT INTO schedules(name, cron, prompt, next_run, created_at, workflow, allow, quiet) VALUES ('Inbox digest', '0 18 * * *', 'digest', 4102444800, 100, '{\"steps\":[]}', 'web_search', 1);
             INSERT INTO runs(schedule_id, ts, status, tokens, record) VALUES (2, 150, 'ok', 1200, '[]');
             INSERT INTO inbox(ts, title, body) VALUES (150, 'Digest', 'three new things');
             INSERT INTO checkpoints(ts, session_id, path, existed, prev) VALUES (160, 'abc123', '/tmp/notes.md', 1, x'6f6c64');
             INSERT INTO kv(k, v) VALUES ('onboarded', '1');
             INSERT INTO knowledge(source, ref, title, body, ts) VALUES ('notes', 'a.md', 'Ferry times', 'departs at seven', 100);
             INSERT INTO suggestions(ts, title, prompt) VALUES (170, 'Check ferry prices', 'look up ferry prices');",
        )
        .unwrap();
        // Two entries in the activity log, chained the way 0.1.0 chained them.
        let first = audit_hash("", 100, "abc123", "read_file", "notes.md", "allowed", "ok");
        let second = audit_hash(&first, 101, "abc123", "write_file", "notes.md", "approved", "ok");
        conn.execute("INSERT INTO audit(ts, session_id, tool, args, decision, result, hash) VALUES (100, 'abc123', 'read_file', 'notes.md', 'allowed', 'ok', ?)", [&first]).unwrap();
        conn.execute("INSERT INTO audit(ts, session_id, tool, args, decision, result, hash) VALUES (101, 'abc123', 'write_file', 'notes.md', 'approved', 'ok', ?)", [&second]).unwrap();
        assert_eq!(user_version(&conn).unwrap(), 0, "0.1.0 did not number its format");
    }

    fn copies(db: &Path, starting: &str) -> Vec<PathBuf> {
        let mut found: Vec<PathBuf> = std::fs::read_dir(backup_dir(db))
            .map(|d| d.filter_map(|e| e.ok()).map(|e| e.path()).filter(|p| p.file_name().unwrap().to_string_lossy().starts_with(starting)).collect())
            .unwrap_or_default();
        found.sort();
        found
    }

    /// Every table, index and trigger with its definition, in a fixed order (search-index internals left out).
    fn shape(conn: &Connection) -> Vec<String> {
        let mut st = conn.prepare("SELECT type || ' ' || name || ': ' || COALESCE(sql, '') FROM sqlite_master WHERE name NOT LIKE '%\\_fts\\_%' ESCAPE '\\' AND name NOT LIKE 'sqlite\\_%' ESCAPE '\\' ORDER BY type, name").unwrap();
        let rows = st.query_map([], |r| r.get::<_, String>(0)).unwrap().collect::<rusqlite::Result<Vec<_>>>().unwrap();
        rows
    }

    fn file_hash(path: &Path) -> String {
        use sha2::{Digest, Sha256};
        Sha256::digest(std::fs::read(path).unwrap()).iter().map(|b| format!("{b:02x}")).collect()
    }

    #[test]
    fn a_database_from_the_released_version_is_upgraded_with_everything_in_it_and_a_copy_kept() {
        let dir = tempfile::tempdir().unwrap();
        let db = dir.path().join("heron.db");
        released_database(&db);

        let s = Store::open(&db).unwrap();
        assert_eq!(s.schema_version().unwrap(), SCHEMA_VERSION);
        assert!(s.integrity().unwrap().is_empty());

        // Everything that was there still is, and reads back through the ordinary functions.
        assert_eq!(s.load_messages("abc123").unwrap().len(), 1);
        let memories = s.list_memories(None, 10).unwrap();
        assert_eq!(memories.len(), 1);
        assert_eq!(memories[0].content, "Prefers the morning ferry");
        assert_eq!(s.fts_memories("ferry", 10).unwrap(), vec![memories[0].id], "the search index came along");
        assert_eq!(s.list_tasks(None).unwrap()[0].title, "Renew passport");
        let jobs = s.list_schedules().unwrap();
        assert_eq!(jobs.len(), 2, "reminders and automations are preserved");
        let digest = jobs.iter().find(|j| j.name == "Inbox digest").unwrap();
        assert_eq!((digest.cron.as_str(), digest.workflow.as_str(), digest.allow.as_str(), digest.quiet, digest.next_run), ("0 18 * * *", "{\"steps\":[]}", "web_search", true, Some(4102444800)));
        assert_eq!(s.inbox(false, 10).unwrap().len(), 1);
        assert_eq!(s.verify_audit().unwrap(), (2, None), "the activity log's chain is unbroken");
        assert_eq!(s.last_checkpoint("abc123").unwrap().map(|c| (c.1, c.2, c.3)), Some(("/tmp/notes.md".into(), Some(b"old".to_vec()), None)), "an old checkpoint has no after-hash and still restores");

        // What the newer format adds works on the upgraded database.
        s.record_usage("2026-11-13", "some-model", 10, 5).unwrap();
        assert_eq!(s.usage_per_day("2026-11-01").unwrap(), vec![("2026-11-13".to_string(), 15)]);
        assert!(s.claim_due_job(&jobs[0], None).unwrap().is_some());

        // One copy was made first, it is the database as it was, and only the user can read it.
        let kept = copies(&db, "heron-before-upgrade-from-v0-");
        assert_eq!(kept.len(), 1, "{kept:?}");
        let old = crate::test_isolation::open_connection(&kept[0]).unwrap();
        assert_eq!(user_version(&old).unwrap(), 0);
        assert!(!has_column(&old, "usage", "day") && !has_column(&old, "checkpoints", "after_hash"), "the copy is from before the upgrade");
        assert_eq!(old.query_row("SELECT count(*) FROM schedules", [], |r| r.get::<_, i64>(0)).unwrap(), 2);
        assert_eq!(old.query_row("SELECT content FROM memories", [], |r| r.get::<_, String>(0)).unwrap(), "Prefers the morning ferry");
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            assert_eq!(std::fs::metadata(&kept[0]).unwrap().permissions().mode() & 0o777, 0o600);
            assert_eq!(std::fs::metadata(backup_dir(&db)).unwrap().permissions().mode() & 0o777, 0o700);
        }

        // Opening again is not an upgrade and makes no second copy.
        drop(s);
        Store::open(&db).unwrap();
        assert_eq!(copies(&db, "heron-before-upgrade-").len(), 1);

        // The copy can be opened by this build like any older database, which is what a restore does.
        let again = dir.path().join("restored-elsewhere.db");
        std::fs::copy(&kept[0], &again).unwrap();
        assert_eq!(Store::open(&again).unwrap().list_schedules().unwrap().len(), 2);
    }

    #[test]
    fn an_upgraded_database_and_a_new_one_are_the_same_shape() {
        let dir = tempfile::tempdir().unwrap();
        let old = dir.path().join("old.db");
        released_database(&old);
        drop(Store::open(&old).unwrap());
        let elsewhere = tempfile::tempdir().unwrap();
        let new = elsewhere.path().join("new.db");
        drop(Store::open(&new).unwrap());
        assert!(copies(&new, "heron-").is_empty(), "a new, empty database has nothing to copy");
        assert_eq!(shape(&crate::test_isolation::open_connection(&old).unwrap()), shape(&crate::test_isolation::open_connection(&new).unwrap()));

        // Builds made between 0.1.0 and the first numbered format already had the newer tables,
        // unnumbered. They upgrade too, keeping what is in them.
        let between = dir.path().join("between.db");
        released_database(&between);
        {
            let conn = crate::test_isolation::open_connection(&between).unwrap();
            conn.execute_batch(
                "CREATE TABLE usage(day TEXT NOT NULL, model TEXT NOT NULL, prompt INTEGER NOT NULL DEFAULT 0, completion INTEGER NOT NULL DEFAULT 0, calls INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(day, model));
                 INSERT INTO usage VALUES ('2026-11-12', 'm', 100, 50, 3);
                 ALTER TABLE checkpoints ADD COLUMN after_hash TEXT;",
            )
            .unwrap();
        }
        let s = Store::open(&between).unwrap();
        assert_eq!(s.schema_version().unwrap(), SCHEMA_VERSION);
        assert_eq!(s.usage_per_day("2026-11-01").unwrap(), vec![("2026-11-12".to_string(), 150)]);
        assert!(s.job_runs(10).is_ok());
    }

    #[test]
    fn to_v3_adds_columns_and_keeps_rows() {
        let dir = tempfile::tempdir().unwrap();
        let db = dir.path().join("heron.db");
        // A database in data format 2, with a conversation and a chained activity log in it.
        {
            let mut conn = crate::test_isolation::open_connection(&db).unwrap();
            migrate(&mut conn, &STEPS[..2]).unwrap();
            assert_eq!(user_version(&conn).unwrap(), 2);
            assert!(!has_column(&conn, "audit", "provider") && !has_column(&conn, "sessions", "origin"));
            conn.execute_batch("INSERT INTO sessions(id, title, created_at, updated_at) VALUES ('abc123', 'Planning the trip', 100, 200);").unwrap();
            let first = audit_hash("", 100, "abc123", "read_file", "notes.md", "allowed", "ok");
            let second = audit_hash(&first, 101, "abc123", "write_file", "notes.md", "approved", "ok");
            conn.execute("INSERT INTO audit(ts, session_id, tool, args, decision, result, hash) VALUES (100, 'abc123', 'read_file', 'notes.md', 'allowed', 'ok', ?)", [&first]).unwrap();
            conn.execute("INSERT INTO audit(ts, session_id, tool, args, decision, result, hash) VALUES (101, 'abc123', 'write_file', 'notes.md', 'approved', 'ok', ?)", [&second]).unwrap();
        }
        let s = Store::open(&db).unwrap();
        assert_eq!(s.schema_version().unwrap(), SCHEMA_VERSION);
        for (table, column) in [("audit", "provider"), ("audit", "cli_version"), ("audit", "hash_version"), ("sessions", "origin")] {
            assert!(has_column(&s.db(), table, column), "{table}.{column}");
        }
        // The old rows are kept, read back with the defaults, and their chain still verifies.
        assert_eq!(s.session_origin("abc123").as_deref(), Some("user"));
        assert_eq!(s.list_sessions(10, true).unwrap()[0].title, "Planning the trip");
        let log = s.audit_log(10).unwrap();
        assert_eq!(log.len(), 2);
        assert!(log.iter().all(|e| e.provider.is_empty() && e.cli_version.is_empty()));
        assert_eq!(s.verify_audit().unwrap(), (2, None));
        // New rows chain on from them.
        s.audit_row(&AuditRow { session_id: "abc123", tool: "shell", args: "ls", decision: "allowed", result: "ok", provider: "claude-cli", cli_version: "2.1.0", tainted: false });
        assert_eq!(s.verify_audit().unwrap(), (3, None));
        // The upgrade kept a copy of the format-2 database first.
        let kept = copies(&db, "heron-before-upgrade-from-v2-");
        assert_eq!(kept.len(), 1, "{kept:?}");
        let old = crate::test_isolation::open_connection(&kept[0]).unwrap();
        assert_eq!(user_version(&old).unwrap(), 2);
        assert!(!has_column(&old, "audit", "provider"));
        // Running the step again on an upgraded database changes nothing.
        to_v3(&s.db()).unwrap();
        assert_eq!(s.verify_audit().unwrap(), (3, None));
    }

    #[test]
    fn to_v9_adds_the_audit_mark_and_keeps_the_chain() {
        let dir = tempfile::tempdir().unwrap();
        let db = dir.path().join("heron.db");
        let first = audit_hash("", 100, "abc123", "read_file", "notes.md", "allowed", "ok");
        let old = AuditRow { session_id: "abc123", tool: "shell", args: "ls", decision: "allowed", result: "ok", provider: "claude-cli", cli_version: "2.1.0", tainted: false };
        let second = audit_hash_v2(&first, 101, &old);
        {
            let mut conn = crate::test_isolation::open_connection(&db).unwrap();
            migrate(&mut conn, &STEPS[..8]).unwrap();
            assert_eq!(user_version(&conn).unwrap(), 8);
            assert!(!has_column(&conn, "audit", "tainted"));
            conn.execute("INSERT INTO audit(ts, session_id, tool, args, decision, result, hash) VALUES (100,'abc123','read_file','notes.md','allowed','ok',?)", [&first]).unwrap();
            conn.execute("INSERT INTO audit(ts, session_id, tool, args, decision, result, provider, cli_version, hash_version, hash) VALUES (101,'abc123','shell','ls','allowed','ok','claude-cli','2.1.0',2,?)", [&second]).unwrap();
        }
        let s = Store::open(&db).unwrap();
        assert_eq!(s.schema_version().unwrap(), SCHEMA_VERSION);
        assert!(has_column(&s.db(), "audit", "tainted"));
        // Older entries read clean and verify with the formulas they were written with.
        assert_eq!(s.audit_log(10).unwrap().iter().map(|e| e.tainted).collect::<Vec<_>>(), [false, false]);
        assert_eq!(s.verify_audit().unwrap(), (2, None));
        // New entries chain on from them as version 3, mark included.
        s.audit_row(&AuditRow { tainted: true, ..old });
        assert_eq!(s.verify_audit().unwrap(), (3, None));
        let (tainted, version): (i64, Option<i64>) = s.db().query_row("SELECT tainted, hash_version FROM audit WHERE id=3", [], |r| Ok((r.get(0)?, r.get(1)?))).unwrap();
        assert_eq!((tainted, version), (1, Some(AUDIT_HASH_VERSION)));
        let kept = copies(&db, "heron-before-upgrade-from-v8-");
        assert_eq!(kept.len(), 1, "{kept:?}");
    }

    #[test]
    fn to_v4_adds_effects_and_keeps_rows() {
        let dir = tempfile::tempdir().unwrap();
        let db = dir.path().join("heron.db");
        {
            let mut conn = crate::test_isolation::open_connection(&db).unwrap();
            migrate(&mut conn, &STEPS[..3]).unwrap();
            assert_eq!(user_version(&conn).unwrap(), 3);
            assert!(!has_column(&conn, "effects", "id"));
            conn.execute_batch("INSERT INTO sessions(id, title, created_at, updated_at) VALUES ('abc123', 'Planning the trip', 100, 200);").unwrap();
            conn.execute("INSERT INTO approvals(ts, session_id, tool, args, summary, detail, risk) VALUES (5, 'abc123', 'shell', '{}', 'ls', '', 'exec')", []).unwrap();
        }
        let s = Store::open(&db).unwrap();
        assert_eq!(s.schema_version().unwrap(), SCHEMA_VERSION);
        assert_eq!(s.list_sessions(10, true).unwrap()[0].title, "Planning the trip");
        assert_eq!(s.pending_approvals().unwrap()[0].summary, "ls");

        let columns = "id started_at finished_at proc session_id run_id origin workspace kind name label args args_hash summary risk tainted child_pgid state outcome approval_id";
        for column in columns.split(' ') {
            assert!(has_column(&s.db(), "effects", column), "effects.{column}");
        }
        s.db()
            .execute(
                "INSERT INTO effects(started_at, proc, session_id, run_id, workspace, kind, name, args_hash, summary, risk) VALUES (1, 'p', 'abc123', 'r', '/w', 'tool', 'shell', 'h', 'ls', 'exec')",
                [],
            )
            .unwrap();
        let (state, origin, tainted, args): (String, String, i64, Option<String>) =
            s.db().query_row("SELECT state, origin, tainted, args FROM effects", [], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?))).unwrap();
        assert_eq!((state.as_str(), origin.as_str(), tainted, args), ("intent", "", 0, None));
        let indexes: Vec<String> = s
            .db()
            .prepare("SELECT name FROM sqlite_master WHERE type='index' AND tbl_name='effects' AND name LIKE 'idx_%' ORDER BY name")
            .unwrap()
            .query_map([], |r| r.get(0))
            .unwrap()
            .collect::<rusqlite::Result<_>>()
            .unwrap();
        assert_eq!(indexes, ["idx_effects_approval", "idx_effects_call", "idx_effects_state"]);

        let kept = copies(&db, "heron-before-upgrade-from-v3-");
        assert_eq!(kept.len(), 1, "{kept:?}");
        let old = crate::test_isolation::open_connection(&kept[0]).unwrap();
        assert_eq!(user_version(&old).unwrap(), 3);
        assert!(!has_column(&old, "effects", "id"));
        assert_eq!(old.query_row("SELECT count(*) FROM approvals", [], |r| r.get::<_, i64>(0)).unwrap(), 1);

        to_v4(&s.db()).unwrap();
        assert_eq!(s.db().query_row("SELECT count(*) FROM effects", [], |r| r.get::<_, i64>(0)).unwrap(), 1);
    }

    #[test]
    fn an_upgrade_waits_for_an_older_heron_that_still_holds_the_database_then_refuses() {
        let dir = tempfile::tempdir().unwrap();
        let db = dir.path().join("heron.db");
        released_database(&db);
        let older = std::fs::OpenOptions::new().create(true).truncate(false).write(true).open(dir.path().join("background.lock")).unwrap();
        older.lock().unwrap();

        let err = format!("{:#}", Store::open_checked_waiting(&db, std::time::Duration::from_millis(250)).err().expect("an older core holds the database"));
        assert!(err.contains("still using") && err.contains("not upgraded"), "{err}");
        assert_eq!(user_version(&crate::test_isolation::open_connection(&db).unwrap()).unwrap(), 0, "nothing was migrated while the older Heron held the database");
        assert!(copies(&db, "heron-before-upgrade-").is_empty(), "nor was a copy made");

        older.unlock().unwrap();
        let s = Store::open_checked_waiting(&db, std::time::Duration::from_millis(250)).unwrap();
        assert_eq!(s.schema_version().unwrap(), SCHEMA_VERSION, "once the older one is gone the upgrade runs");
    }

    #[test]
    fn an_upgrade_starts_as_soon_as_the_older_heron_lets_go() {
        let dir = tempfile::tempdir().unwrap();
        let db = dir.path().join("heron.db");
        released_database(&db);
        let older = std::fs::OpenOptions::new().create(true).truncate(false).write(true).open(dir.path().join("background.lock")).unwrap();
        older.lock().unwrap();
        let releaser = std::thread::spawn(move || {
            std::thread::sleep(std::time::Duration::from_millis(300));
            older.unlock().unwrap();
        });
        let started = std::time::Instant::now();
        let s = Store::open_checked_waiting(&db, std::time::Duration::from_secs(10)).unwrap();
        releaser.join().unwrap();
        assert_eq!(s.schema_version().unwrap(), SCHEMA_VERSION);
        assert!(started.elapsed() < std::time::Duration::from_secs(5), "it did not sit out the whole wait");
    }

    #[test]
    fn a_database_already_at_this_format_opens_even_while_another_heron_holds_it() {
        let dir = tempfile::tempdir().unwrap();
        let db = dir.path().join("heron.db");
        drop(Store::open(&db).unwrap());
        let other = std::fs::OpenOptions::new().create(true).truncate(false).write(true).open(dir.path().join("background.lock")).unwrap();
        other.lock().unwrap();
        assert!(Store::open_checked_waiting(&db, std::time::Duration::from_millis(50)).is_ok(), "no upgrade is owed, so there is nothing to wait for");
    }

    #[test]
    fn conversation_text_is_encrypted_and_a_plaintext_row_still_reads() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("heron.db");
        let s = Store::open(&path).unwrap();
        let id = s.create_session("notes", "user").unwrap();
        s.append_message(&id, &Message::user("book the ferry")).unwrap();
        s.audit(&id, "shell", "echo secret", "allowed", "ok");
        let raw: String = s.db().query_row("SELECT json FROM messages", [], |r| r.get(0)).unwrap();
        assert!(raw.starts_with("enc1:"), "{raw}");
        assert_eq!(s.load_messages(&id).unwrap()[0].text(), "book the ferry");
        s.db().execute("INSERT INTO messages(session_id, json, created_at) VALUES (?, ?, 1)", params![id, r#"{"role":"user","content":"still plain"}"#]).unwrap();
        let texts: Vec<_> = s.load_messages(&id).unwrap().into_iter().map(|m| m.text().to_string()).collect();
        assert_eq!(texts, vec!["book the ferry".to_string(), "still plain".to_string()]);
        let (checked, altered) = s.verify_audit().unwrap();
        assert_eq!((checked, altered), (1, None));
        assert_eq!(s.audit_log(5).unwrap()[0].args, "echo secret");
        let stored_args: String = s.db().query_row("SELECT args FROM audit", [], |r| r.get(0)).unwrap();
        assert!(stored_args.starts_with("enc1:"), "{stored_args}");
        let header = std::fs::read(&path).unwrap();
        assert!(header.starts_with(b"SQLite format 3"), "the file stays a normal database so backup and restore keep working");
    }

    #[cfg(unix)]
    #[test]
    fn the_database_key_is_the_same_through_a_different_path_to_the_folder() {
        use std::os::unix::fs::symlink;
        let dir = tempfile::tempdir().unwrap();
        let home = dir.path().join("home");
        std::fs::create_dir(&home).unwrap();
        let alias = dir.path().join("alias");
        symlink(&home, &alias).unwrap();
        let first = crate::config::Config::database_key(&home).unwrap();
        let second = crate::config::Config::database_key(&alias).unwrap();
        assert_eq!(first, second, "a path alias must not mint a second key");
    }

    /// A database whose rows were sealed with another key, as after its key was lost or replaced.
    fn store_with_a_lost_key() -> (tempfile::TempDir, Store, String) {
        let dir = tempfile::tempdir().unwrap();
        let (first, second) = (dir.path().join("first"), dir.path().join("second"));
        std::fs::create_dir_all(&first).unwrap();
        std::fs::create_dir_all(&second).unwrap();
        let id = {
            let s = Store::open(&first.join("heron.db")).unwrap();
            let id = s.create_session("notes", "user").unwrap();
            s.append_message(&id, &Message::user("book the ferry")).unwrap();
            s.append_message(&id, &Message::user("and the hotel")).unwrap();
            id
        };
        for name in ["heron.db", "heron.db-wal"] {
            if first.join(name).exists() {
                std::fs::copy(first.join(name), second.join(name)).unwrap();
            }
        }
        (dir, Store::open(&second.join("heron.db")).unwrap(), id)
    }

    #[test]
    fn messages_that_cannot_be_opened_are_an_error_and_are_never_rewritten_away() {
        let (_dir, s, id) = store_with_a_lost_key();
        let count = |s: &Store| -> i64 { s.db().query_row("SELECT COUNT(*) FROM messages", [], |r| r.get(0)).unwrap() };
        assert_eq!(count(&s), 2);
        assert!(s.load_messages(&id).is_err(), "an unreadable conversation must not load as an empty one");
        assert!(s.replace_messages(&id, &[]).is_err(), "and must not be rewritten from that empty view");
        assert!(s.replace_messages(&id, &[Message::user("a new start")]).is_err());
        assert_eq!(count(&s), 2, "the stored messages are still there");
    }

    #[test]
    fn a_rewrite_keeps_a_stored_message_this_version_cannot_parse() {
        let dir = tempfile::tempdir().unwrap();
        let s = Store::open(&dir.path().join("heron.db")).unwrap();
        let id = s.create_session("notes", "user").unwrap();
        s.append_message(&id, &Message::user("one")).unwrap();
        s.db().execute("INSERT INTO messages(session_id, json, created_at) VALUES (?, ?, 1)", params![id, r#"{"a_shape":"from another version"}"#]).unwrap();
        s.append_message(&id, &Message::user("two")).unwrap();
        assert_eq!(s.load_messages(&id).unwrap().len(), 2);
        s.replace_messages(&id, &[Message::user("summary")]).unwrap();
        let texts: Vec<_> = s.load_messages(&id).unwrap().into_iter().map(|m| m.text().to_string()).collect();
        assert_eq!(texts, vec!["summary".to_string()]);
        let kept: i64 = s.db().query_row("SELECT COUNT(*) FROM messages WHERE json LIKE '%another version%'", [], |r| r.get(0)).unwrap();
        assert_eq!(kept, 1, "the unreadable row is kept, not deleted");
    }

    /// A store on a file whose key is in a credential store that does not answer, as under a locked
    /// Keychain, with one conversation that holds one message. Also the folder to make it answer again.
    pub(crate) fn store_with_an_unreadable_key(dir: &std::path::Path) -> (Store, String, PathBuf) {
        use crate::config::test_vault;
        let (first, second) = (dir.join("first"), dir.join("second"));
        std::fs::create_dir_all(&first).unwrap();
        std::fs::create_dir_all(&second).unwrap();
        let id = {
            let s = Store::open(&first.join("heron.db")).unwrap();
            crate::risk_notice::accept_current(&s).unwrap();
            let id = s.create_session("notes", "user").unwrap();
            s.append_message(&id, &Message::user("before")).unwrap();
            id
        };
        for name in ["heron.db", "heron.db-wal"] {
            if first.join(name).exists() {
                std::fs::copy(first.join(name), second.join(name)).unwrap();
            }
        }
        let canonical = dunce::canonicalize(&second).unwrap();
        test_vault::enroll(&canonical);
        test_vault::write(&canonical, "heron_db_key", &"ab".repeat(32)).unwrap();
        test_vault::set_unreadable(&canonical, "heron_db_key", true);
        (Store::open(&second.join("heron.db")).unwrap(), id, canonical)
    }

    #[test]
    fn nothing_is_stored_unencrypted_when_the_key_cannot_be_read() {
        use crate::config::test_vault;
        let dir = tempfile::tempdir().unwrap();
        let (s, id, canonical) = store_with_an_unreadable_key(dir.path());
        let second = canonical.clone();
        assert!(s.load_messages(&id).is_err());
        assert!(s.append_message(&id, &Message::user("a secret plan")).is_err());
        assert!(s.park_approval(&id, "shell", "echo a secret plan", "s", "d", "exec", false, "desktop").is_err());
        let plain: i64 = s.db().query_row("SELECT (SELECT COUNT(*) FROM messages WHERE json LIKE '%secret plan%') + (SELECT COUNT(*) FROM approvals WHERE args LIKE '%secret plan%')", [], |r| r.get(0)).unwrap();
        assert_eq!(plain, 0, "no plain text reached the file");
        assert!(!second.join("db.key").exists(), "and no second key was made");
        // An action that already ran is recorded as done, with a note where its result would be.
        s.db().execute("INSERT INTO approvals(ts, session_id, tool, args, summary, detail, risk, tainted, origin, status) VALUES (1, ?, 'shell', 'a', 's', 'd', 'exec', 0, 'desktop', 'running')", [&id]).unwrap();
        let parked = s.db().last_insert_rowid();
        s.resolve_approval(parked, "done", Some("a secret plan, carried out")).unwrap();
        let (status, result): (String, String) = s.db().query_row("SELECT status, result FROM approvals WHERE id=?", [parked], |r| Ok((r.get(0)?, r.get(1)?))).unwrap();
        assert_eq!((status.as_str(), result.as_str()), ("done", AUDIT_TEXT_NOT_SAVED));
        // The activity log keeps the entry and says its text was not saved; the chain still checks.
        s.audit(&id, "shell", "echo a secret plan", "allowed", "a secret plan");
        let (tool, args, result): (String, String, String) = s.db().query_row("SELECT tool, args, result FROM audit ORDER BY id DESC LIMIT 1", [], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?))).unwrap();
        assert_eq!((tool.as_str(), args.as_str(), result.as_str()), ("shell", AUDIT_TEXT_NOT_SAVED, AUDIT_TEXT_NOT_SAVED));
        assert_eq!(s.verify_audit().unwrap().1, None);
        // Once the key answers again, entries are sealed as before and the chain goes on.
        test_vault::set_unreadable(&canonical, "heron_db_key", false);
        s.audit(&id, "shell", "echo done", "allowed", "done");
        let stored: String = s.db().query_row("SELECT args FROM audit ORDER BY id DESC LIMIT 1", [], |r| r.get(0)).unwrap();
        assert!(stored.starts_with("enc1:"), "{stored}");
        assert_eq!(s.verify_audit().unwrap(), (2, None));
    }

    #[test]
    fn the_egress_log_is_append_only() {
        let s = Store::in_memory().unwrap();
        let allowed = crate::egress::Note { host: "example.com", surface: "desktop", agent: "heron", session_id: "s", bytes: 42, allowed: true, approval_id: "7" };
        let id = s.record_egress(&allowed).unwrap();
        assert!(id > 0);
        let loopback = crate::egress::Note { host: "127.0.0.1", surface: "desktop", agent: "heron", session_id: "s", bytes: 1, allowed: true, approval_id: "" };
        assert_eq!(s.record_egress(&loopback).unwrap(), 0, "loopback is not egress");
        let rows = s.egress_log(10).unwrap();
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].host, "example.com");
        assert_eq!(rows[0].decision, "allowed");
        assert_eq!(rows[0].bytes, 42);
        assert_eq!(rows[0].approval_id, "7");
        let err = s.db().execute("UPDATE egress_log SET host='evil.test' WHERE id=?", [id]).unwrap_err();
        assert!(err.to_string().contains("append-only"), "{err}");
        let err = s.db().execute("DELETE FROM egress_log WHERE id=?", [id]).unwrap_err();
        assert!(err.to_string().contains("append-only"), "{err}");
        assert_eq!(s.egress_log(10).unwrap()[0].host, "example.com");
    }

    /// If this fails you changed the schema. Do not edit an existing step: add a new one to `STEPS`
    /// (which raises `SCHEMA_VERSION`), then update the two values below together.
    #[test]
    fn to_v10_adds_persona_history_and_keeps_everything() {
        let dir = tempfile::tempdir().unwrap();
        let db = dir.path().join("heron.db");
        {
            let mut conn = crate::test_isolation::open_connection(&db).unwrap();
            migrate(&mut conn, &STEPS[..9]).unwrap();
            assert_eq!(user_version(&conn).unwrap(), 9);
            conn.execute("INSERT INTO kv(k, v) VALUES ('tainted:abc', '1')", []).unwrap();
        }
        let s = Store::open(&db).unwrap();
        assert_eq!(s.schema_version().unwrap(), SCHEMA_VERSION);
        assert_eq!(s.kv_get("tainted:abc").as_deref(), Some("1"));
        let n: i64 = s.db().query_row("SELECT COUNT(*) FROM persona_versions", [], |r| r.get(0)).unwrap();
        assert_eq!(n, 0);
        let err = s.db().execute("INSERT INTO persona_versions(ts, persona_md, persona_md_sha256, cause) VALUES (1,'x','y','vibes')", []).unwrap_err();
        assert!(err.to_string().contains("CHECK"), "{err}");
    }

    #[test]
    fn to_v12_adds_mail_sender_columns_to_a_format_11_database_and_keeps_its_mail() {
        let dir = tempfile::tempdir().unwrap();
        let db = dir.path().join("heron.db");
        {
            let mut conn = crate::test_isolation::open_connection(&db).unwrap();
            migrate(&mut conn, &STEPS[..11]).unwrap();
            assert_eq!(user_version(&conn).unwrap(), 11);
            assert!(!has_column(&conn, "knowledge", "sender"));
            conn.execute("INSERT INTO knowledge(source, ref, title, body, ts) VALUES ('mail', '<a@b>', 'Rent', 'due', 5)", []).unwrap();
        }
        let s = Store::open(&db).unwrap();
        assert_eq!(s.schema_version().unwrap(), SCHEMA_VERSION);
        let row: (String, Option<String>, Option<bool>) =
            s.db().query_row("SELECT title, sender, dmarc_pass FROM knowledge WHERE ref='<a@b>'", [], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?))).unwrap();
        assert_eq!(row, ("Rent".to_string(), None, None));
        s.set_mail_auth("mail", "<a@b>", Some("dana@bank.test"), Some(true)).unwrap();
        to_v12(&s.db()).unwrap();
        let index: i64 = s.db().query_row("SELECT COUNT(*) FROM sqlite_master WHERE type='index' AND name='idx_knowledge_sender'", [], |r| r.get(0)).unwrap();
        assert_eq!(index, 1);
        let sender: Option<String> = s.db().query_row("SELECT sender FROM knowledge WHERE ref='<a@b>'", [], |r| r.get(0)).unwrap();
        assert_eq!(sender.as_deref(), Some("dana@bank.test"));
    }

    #[test]
    fn job_run_session_and_ask_reason_columns_upgrade() {
        let dir = tempfile::tempdir().unwrap();
        let db = dir.path().join("heron.db");
        {
            let mut conn = crate::test_isolation::open_connection(&db).unwrap();
            migrate(&mut conn, &STEPS[..12]).unwrap();
            assert_eq!(user_version(&conn).unwrap(), 12);
            assert!(!has_column(&conn, "job_runs", "session_id"));
            assert!(!has_column(&conn, "approvals", "ask_reason"));
            conn.execute("INSERT INTO job_runs(schedule_id, name, due_at, started_at, status) VALUES (7, 'digest', 1, 2, 'ok')", []).unwrap();
            conn.execute("INSERT INTO approvals(ts, session_id, tool, args, summary, detail, risk) VALUES (5, 's', 'shell', '{}', 'run it', '', 'exec')", []).unwrap();
        }
        let s = Store::open(&db).unwrap();
        assert_eq!(s.schema_version().unwrap(), SCHEMA_VERSION);
        let run: (String, Option<String>) = s.db().query_row("SELECT name, session_id FROM job_runs WHERE schedule_id=7", [], |r| Ok((r.get(0)?, r.get(1)?))).unwrap();
        assert_eq!(run, ("digest".to_string(), None), "the old run keeps its row and links to no conversation");
        let approval: (String, String) = s.db().query_row("SELECT summary, ask_reason FROM approvals", [], |r| Ok((r.get(0)?, r.get(1)?))).unwrap();
        assert_eq!(approval, ("run it".to_string(), String::new()), "the old approval keeps its row and has an empty reason");
        to_v13(&s.db()).unwrap();
    }

    #[test]
    fn delete_session_clears_job_run_link() {
        let s = Store::in_memory().unwrap();
        let id = s.create_session("⏰ digest", "schedule").unwrap();
        let other = s.create_session("⏰ other", "schedule").unwrap();
        s.db().execute("INSERT INTO schedules(name, cron, prompt, created_at) VALUES ('digest', '', 'p', 1)", []).unwrap();
        let job: i64 = s.db().query_row("SELECT id FROM schedules", [], |r| r.get(0)).unwrap();
        let run = s.start_job_run(job).unwrap();
        let run2 = s.start_job_run(job).unwrap();
        s.link_job_run(run, &id).unwrap();
        s.link_job_run(run2, &other).unwrap();
        s.delete_session(&id).unwrap();
        let linked = |r: i64| -> Option<String> { s.db().query_row("SELECT session_id FROM job_runs WHERE id=?", [r], |row| row.get(0)).unwrap() };
        assert_eq!(linked(run), None, "the run stays and says its conversation is gone");
        assert_eq!(linked(run2).as_deref(), Some(other.as_str()), "other runs keep theirs");
    }

    #[test]
    fn expire_sessions_deletes_only_old_ones_outside_the_keep_set() {
        let s = Store::in_memory().unwrap();
        let old = s.create_session("old", "user").unwrap();
        let kept = s.create_session("kept", "user").unwrap();
        let fresh = s.create_session("fresh", "user").unwrap();
        s.db().execute("UPDATE sessions SET updated_at=100 WHERE id IN (?, ?)", [&old, &kept]).unwrap();
        s.db().execute("UPDATE sessions SET updated_at=500 WHERE id=?", [&fresh]).unwrap();
        let keep: std::collections::HashSet<String> = [kept.clone()].into();
        assert_eq!(s.expire_sessions(500, &keep).unwrap(), 1, "updated_at below the cutoff is old; equal to it is not");
        assert!(!s.session_exists(&old) && s.session_exists(&kept) && s.session_exists(&fresh));
    }

    #[test]
    fn a_new_database_starts_at_the_current_format_with_the_mail_sender_columns() {
        let s = Store::in_memory().unwrap();
        assert_eq!(s.schema_version().unwrap(), SCHEMA_VERSION);
        assert!(has_column(&s.db(), "knowledge", "sender"));
        assert!(has_column(&s.db(), "knowledge", "dmarc_pass"));
        assert!(has_column(&s.db(), "suggestions", "kind"));
        assert!(has_column(&s.db(), "persistent_runs", "tainted"));
        assert!(has_column(&s.db(), "feedback_iterations", "verdict"));
        assert!(has_column(&s.db(), "session_handoffs", "taint_sources"));
    }

    #[test]
    fn the_schema_cannot_change_without_a_new_version() {
        use sha2::{Digest, Sha256};
        let s = Store::in_memory().unwrap();
        let text = shape(&s.db()).join("\n");
        let fingerprint: String = Sha256::digest(text.as_bytes()).iter().take(8).map(|b| format!("{b:02x}")).collect();
        assert_eq!((SCHEMA_VERSION, fingerprint.as_str()), (21, "b9e85d0ed88807de"), "the schema is now:\n{text}");
    }

    fn parked(s: &Store, n: usize) -> i64 {
        s.park_approval("s", "shell", &format!("{{\"n\":{n}}}"), &format!("job {n}"), "", "exec", false, "test").unwrap()
    }

    #[test]
    fn with_conn_runs_on_the_stores_connection_and_survives_a_poisoned_lock() {
        let s = Store::in_memory().unwrap();
        let id = parked(&s, 1);
        let status: String = s.with_conn(|c| Ok(c.query_row("SELECT status FROM approvals WHERE id=?", [id], |r| r.get(0))?)).unwrap();
        assert_eq!(status, "new");
        s.with_conn(|c| Ok(c.execute("UPDATE approvals SET status='running'", [])?)).unwrap();
        assert_eq!(s.get_approval(id).unwrap().status, "running");
        assert!(s.with_conn::<()>(|_| anyhow::bail!("nope")).is_err());

        let poisoner = s.clone();
        let _ = std::thread::spawn(move || {
            let _held = poisoner.db();
            panic!("poison the lock");
        })
        .join();
        assert_eq!(s.with_conn(|c| Ok(c.query_row("SELECT count(*) FROM approvals", [], |r| r.get::<_, i64>(0))?)).unwrap(), 1);
    }

    #[test]
    fn dismiss_approval_wins_only_while_new() {
        let s = Store::in_memory().unwrap();
        let id = parked(&s, 1);
        assert!(s.dismiss_approval(id).unwrap());
        assert_eq!(s.get_approval(id).unwrap().status, "dismissed");
        assert!(!s.dismiss_approval(id).unwrap(), "a second dismiss loses");
        assert!(!s.dismiss_approval(id + 100).unwrap(), "no such request");
        assert!(!s.claim_approval(id).unwrap(), "a dismissed request cannot be claimed");
        assert!(s.pending_approvals().unwrap().is_empty());
    }

    #[test]
    fn dismiss_of_a_running_approval_is_refused() {
        let s = Store::in_memory().unwrap();
        let running = parked(&s, 1);
        assert!(s.claim_approval(running).unwrap());
        assert!(!s.dismiss_approval(running).unwrap());
        assert_eq!(s.get_approval(running).unwrap().status, "running");

        let answered = parked(&s, 2);
        s.resolve_approval(answered, "approved", Some("done")).unwrap();
        assert!(!s.dismiss_approval(answered).unwrap());
        let kept = s.get_approval(answered).unwrap();
        assert_eq!((kept.status.as_str(), kept.result.as_deref()), ("approved", Some("done")));
    }

    #[test]
    fn requeue_approval_sets_running_back_to_new() {
        let s = Store::in_memory().unwrap();
        let id = parked(&s, 1);
        assert!(!s.requeue_approval(id, "too early").unwrap(), "a waiting request is not running");
        assert_eq!(s.get_approval(id).unwrap().result, None);

        assert!(s.claim_approval(id).unwrap());
        assert!(s.requeue_approval(id, "This ran in /a, and Heron is now working in /b.").unwrap());
        let back = s.get_approval(id).unwrap();
        assert_eq!((back.status.as_str(), back.result.as_deref()), ("new", Some("This ran in /a, and Heron is now working in /b.")));
        assert_eq!(s.pending_approvals().unwrap().len(), 1);
        assert!(s.claim_approval(id).unwrap(), "it can be run again");

        assert!(!s.requeue_approval(id + 100, "x").unwrap(), "no such request");
        let done = parked(&s, 2);
        s.resolve_approval(done, "failed", Some("boom")).unwrap();
        assert!(!s.requeue_approval(done, "x").unwrap(), "an answered request stays answered");
        assert_eq!(s.get_approval(done).unwrap().result.as_deref(), Some("boom"));
    }

    #[test]
    fn maintain_prunes_finished_rows_after_30_days() {
        let s = Store::in_memory().unwrap();
        let old = now_ts() - crate::journal::RETAIN_SECS - 60;
        let recent = now_ts() - 60;
        let waiting = parked(&s, 1);
        let answered = parked(&s, 2);
        s.resolve_approval(answered, "approved", None).unwrap();
        let row = |state: &str, finished: i64, approval: Option<i64>| -> i64 {
            s.with_conn(|c| {
                c.execute(
                    "INSERT INTO effects(started_at, finished_at, proc, session_id, run_id, workspace, kind, name, args_hash, summary, risk, state, approval_id) \
                     VALUES (?1, ?1, 'p', 's', 'none', '/w', 'tool', 'shell', 'h', 'x', 'exec', ?2, ?3)",
                    params![finished, state, approval],
                )?;
                Ok(c.last_insert_rowid())
            })
            .unwrap()
        };
        let gone = [row("done", old, None), row("failed", old, None), row("cancelled", old, None), row("asked", old, Some(answered)), row("asked", old, Some(9999))];
        let kept = [row("done", recent, None), row("intent", old, None), row("interrupted", old, None), row("asked", old, Some(waiting))];
        s.maintain().unwrap();
        let ids: Vec<i64> = s.with_conn(|c| Ok(c.prepare("SELECT id FROM effects ORDER BY id")?.query_map([], |r| r.get(0))?.collect::<rusqlite::Result<_>>()?)).unwrap();
        assert_eq!(ids, kept.to_vec());
        assert!(gone.iter().all(|g| !ids.contains(g)));
    }

    #[test]
    fn recover_interrupted_approvals_skips_listed_ids() {
        let s = Store::in_memory().unwrap();
        let (a, b, c, waiting) = (parked(&s, 1), parked(&s, 2), parked(&s, 3), parked(&s, 4));
        for id in [a, b, c] {
            assert!(s.claim_approval(id).unwrap());
        }
        assert_eq!(s.recover_interrupted_approvals(&[b]).unwrap(), 2);
        let status = |id| s.get_approval(id).unwrap().status;
        assert_eq!((status(a).as_str(), status(b).as_str(), status(c).as_str(), status(waiting).as_str()), ("unknown", "running", "unknown", "new"));
        assert!(s.get_approval(a).unwrap().result.unwrap().contains("not known whether it finished"));
        assert_eq!(s.get_approval(b).unwrap().result, None);

        assert_eq!(s.recover_interrupted_approvals(&[b, 9999]).unwrap(), 0, "a listed id stays running");
        assert_eq!(s.recover_interrupted_approvals(&[]).unwrap(), 1);
        assert_eq!(status(b), "unknown");
        assert_eq!(status(waiting), "new");
    }

    #[test]
    fn a_database_from_a_newer_heron_is_refused_and_not_touched() {
        let dir = tempfile::tempdir().unwrap();
        let db = dir.path().join("heron.db");
        released_database(&db);
        {
            let conn = crate::test_isolation::open_connection(&db).unwrap();
            conn.execute_batch(&format!("CREATE TABLE something_new(x); PRAGMA user_version={};", SCHEMA_VERSION + 1)).unwrap();
        }
        let before = file_hash(&db);
        let err = Store::open(&db).err().expect("must not open").to_string();
        assert!(err.contains("newer version of Heron") && err.contains("Nothing was changed"), "{err}");
        assert_eq!(file_hash(&db), before);
        assert!(!backup_dir(&db).exists(), "nothing was written anywhere");
    }

    #[test]
    fn an_upgrade_that_fails_part_way_leaves_the_database_as_it_was() {
        let dir = tempfile::tempdir().unwrap();
        let db = dir.path().join("heron.db");
        released_database(&db);
        let mut conn = crate::test_isolation::open_connection(&db).unwrap();
        fn breaks(conn: &Connection) -> Result<()> {
            conn.execute_batch("CREATE TABLE half_done(x); DELETE FROM tasks; ALTER TABLE schedules ADD COLUMN extra TEXT;")?;
            bail!("the disk filled up")
        }
        let err = format!("{:#}", migrate(&mut conn, &[to_v1, to_v2, breaks]).unwrap_err());
        assert!(err.contains("step to data format 3") && err.contains("the disk filled up"), "{err}");
        // Not even the steps that succeeded were kept: it is still the released format, whole.
        assert_eq!(user_version(&conn).unwrap(), 0);
        assert!(!has_column(&conn, "half_done", "x") && !has_column(&conn, "usage", "day") && !has_column(&conn, "schedules", "extra"));
        assert_eq!(conn.query_row("SELECT count(*) FROM tasks", [], |r| r.get::<_, i64>(0)).unwrap(), 1);
        drop(conn);
        // And the real upgrade still works on it afterwards.
        assert_eq!(Store::open(&db).unwrap().list_tasks(None).unwrap().len(), 1);
    }

    #[test]
    fn a_damaged_database_is_not_upgraded() {
        let dir = tempfile::tempdir().unwrap();
        let db = dir.path().join("heron.db");
        released_database(&db);
        {
            // Enough rows to spread over many pages, then closed so everything is in the main file.
            let conn = crate::test_isolation::open_connection(&db).unwrap();
            for i in 0..400 {
                conn.execute("INSERT INTO memories(kind, content, created_at, updated_at) VALUES ('fact', ?, 1, 1)", [format!("{i} {}", "padding ".repeat(60))]).unwrap();
            }
            conn.query_row("PRAGMA wal_checkpoint(TRUNCATE)", [], |_| Ok(())).unwrap();
        }
        // Scribble over the middle of the file, leaving the first page (which says what the file is) alone.
        let mut bytes = std::fs::read(&db).unwrap();
        let (from, to) = (bytes.len() / 3, bytes.len() / 3 * 2);
        assert!(from > 8192);
        for b in &mut bytes[from..to] {
            *b = 0xA5;
        }
        std::fs::write(&db, &bytes).unwrap();
        let before = file_hash(&db);

        let err = Store::open(&db).err().expect("must not open a damaged database").to_string();
        assert!(err.contains("damaged") && err.contains("was not upgraded"), "{err}");
        assert_eq!(file_hash(&db), before, "it was left exactly as found");
        assert!(copies(&db, "heron-").is_empty(), "and no copy of a damaged file is passed off as a backup");
    }

    #[test]
    fn two_programs_starting_at_once_upgrade_the_database_once() {
        let dir = tempfile::tempdir().unwrap();
        let db = dir.path().join("heron.db");
        released_database(&db);
        let threads: Vec<_> = (0..12)
            .map(|_| {
                let db = db.clone();
                std::thread::spawn(move || Store::open(&db).map(|s| (s.schema_version().unwrap(), s.list_schedules().unwrap().len())).map_err(|e| format!("{e:#}")))
            })
            .collect();
        for t in threads {
            assert_eq!(t.join().unwrap(), Ok((SCHEMA_VERSION, 2)));
        }
        let s = Store::open(&db).unwrap();
        assert!(s.integrity().unwrap().is_empty());
        assert_eq!(s.verify_audit().unwrap(), (2, None));
    }

    #[test]
    fn a_backup_can_be_restored_and_a_restore_can_be_undone() {
        let dir = tempfile::tempdir().unwrap();
        let db = dir.path().join("heron.db");
        let s = Store::open(&db).unwrap();
        s.add_task("Keep me", "", 2, None).unwrap();
        s.insert_memory("fact", "Lives by the harbour", "", 0.5, "user", None, true, "hash-v1").unwrap();
        s.add_schedule("Morning brief", "0 9 * * *", "brief me", 4102444800, "").unwrap();
        s.audit("x", "read_file", "a", "allowed", "ok");

        let saved = s.backup(None).unwrap();
        assert!(saved.starts_with(backup_dir(&db)) && saved.file_name().unwrap().to_string_lossy().starts_with("heron-backup-"));
        let elsewhere = dir.path().join("my-copy.db");
        assert_eq!(s.backup(Some(&elsewhere)).unwrap(), elsewhere);
        assert!(s.backup(Some(&elsewhere)).is_err(), "a copy is never written over an existing file");

        // Things change after the backup...
        let later = s.add_task("Added later", "", 2, None).unwrap();
        s.update_task(1, None, None, Some("done"), None, None).unwrap();
        drop(s);

        // ...and restoring brings back the state at the backup, whole.
        let previous = Store::restore(&db, &saved).unwrap().expect("there was data to save first");
        let s = Store::open(&db).unwrap();
        let tasks = s.list_tasks(None).unwrap();
        assert_eq!(tasks.iter().map(|t| (t.title.as_str(), t.status.as_str())).collect::<Vec<_>>(), [("Keep me", "open")]);
        assert_eq!(s.list_memories(None, 10).unwrap().len(), 1);
        assert_eq!(s.fts_memories("harbour", 10).unwrap().len(), 1);
        assert_eq!(s.list_schedules().unwrap().len(), 1);
        assert_eq!(s.verify_audit().unwrap(), (1, None));
        assert!(s.integrity().unwrap().is_empty());
        drop(s);

        // What was there before the restore was saved first, so the restore itself can be undone.
        assert!(previous.file_name().unwrap().to_string_lossy().starts_with("heron-before-restore-"));
        Store::restore(&db, &previous).unwrap();
        let s = Store::open(&db).unwrap();
        assert!(s.list_tasks(None).unwrap().iter().any(|t| t.id == later && t.title == "Added later"));
        drop(s);

        // Things that are not usable backups are refused, and the database is left alone.
        let before = Store::open(&db).unwrap().list_tasks(None).unwrap().len();
        let junk = dir.path().join("junk.db");
        std::fs::write(&junk, "this is not a database at all, just some text that is long enough").unwrap();
        assert!(Store::restore(&db, &junk).is_err());
        let empty = dir.path().join("empty.db");
        crate::test_isolation::open_connection(&empty).unwrap().execute_batch("CREATE TABLE unrelated(x);").unwrap();
        assert!(Store::restore(&db, &empty).unwrap_err().to_string().contains("not a Heron database"));
        let newer = dir.path().join("newer.db");
        std::fs::copy(&elsewhere, &newer).unwrap();
        crate::test_isolation::open_connection(&newer).unwrap().execute_batch(&format!("PRAGMA user_version={};", SCHEMA_VERSION + 5)).unwrap();
        assert!(Store::restore(&db, &newer).unwrap_err().to_string().contains("newer version"));
        assert!(Store::restore(&db, &dir.path().join("missing.db")).is_err());
        assert_eq!(Store::open(&db).unwrap().list_tasks(None).unwrap().len(), before);

        // A backup from the released version restores into this one and is upgraded on the way.
        let released = dir.path().join("released.db");
        released_database(&released);
        Store::restore(&db, &released).unwrap();
        let s = Store::open(&db).unwrap();
        assert_eq!((s.schema_version().unwrap(), s.list_schedules().unwrap().len()), (SCHEMA_VERSION, 2));
        drop(s);

        // Restoring onto a computer that has no Heron data yet works, and there is nothing to save first.
        let fresh = dir.path().join("new-computer").join("heron.db");
        assert_eq!(Store::restore(&fresh, &elsewhere).unwrap(), None);
        assert_eq!(Store::open(&fresh).unwrap().list_tasks(None).unwrap()[0].title, "Keep me");
    }

    #[test]
    fn a_copy_from_another_computer_says_its_conversations_cannot_be_read() {
        let dir = tempfile::tempdir().unwrap();
        let s = Store::open(&dir.path().join("here/heron.db")).unwrap();
        assert!(s.conversations_open(), "nothing to read");
        let id = s.create_session("notes", "user").unwrap();
        s.append_message(&id, &Message::user("book the ferry")).unwrap();
        assert!(s.conversations_open());
        let copy = s.backup(None).unwrap();
        let there = dir.path().join("there/heron.db");
        Store::restore(&there, &copy).unwrap();
        assert!(!Store::open(&there).unwrap().conversations_open());
    }

    #[test]
    fn long_runs_that_ended_a_month_ago_are_removed() {
        let s = Store::in_memory().unwrap();
        let old = now_ts() - crate::journal::RETAIN_SECS - 60;
        for (id, status, at) in [("done", "completed", old), ("recent", "completed", now_ts()), ("open", "active", old)] {
            s.db().execute("INSERT INTO persistent_runs(id,status,session_id,updated_at,body) VALUES (?,?,'s',?,'{}')", params![id, status, at]).unwrap();
            s.db().execute("INSERT INTO feedback_iterations(run_id,session_id,n,action,observation,verdict,created_at) VALUES (?,'s',1,'','','ok',?)", params![id, old]).unwrap();
        }
        s.maintain().unwrap();
        for (table, column) in [("persistent_runs", "id"), ("feedback_iterations", "run_id")] {
            let left: Vec<String> = s.db().prepare(&format!("SELECT {column} FROM {table} ORDER BY 1")).unwrap().query_map([], |r| r.get(0)).unwrap().collect::<rusqlite::Result<_>>().unwrap();
            assert_eq!(left, ["open", "recent"], "{table}");
        }
    }

    #[test]
    fn a_good_backup_can_be_restored_over_a_damaged_database() {
        let dir = tempfile::tempdir().unwrap();
        let db = dir.path().join("heron.db");
        let s = Store::open(&db).unwrap();
        s.add_task("Keep me", "", 2, None).unwrap();
        for i in 0..400 {
            s.insert_memory("fact", &format!("{i} {}", "padding ".repeat(60)), "", 0.5, "user", None, true, "hash-v1").unwrap();
        }
        let saved = s.backup(None).unwrap();
        s.maintain().unwrap();
        drop(s);

        // The database is damaged after the backup was made: Heron will not open it...
        let mut bytes = std::fs::read(&db).unwrap();
        let (from, to) = (bytes.len() / 3, bytes.len() / 3 * 2);
        for b in &mut bytes[from..to] {
            *b = 0xA5;
        }
        std::fs::write(&db, &bytes).unwrap();
        let broken = file_hash(&db);
        match Store::open(&db) {
            // Depending on which pages were hit, Heron either cannot open it at all (and says what to do)...
            Err(e) => assert!(format!("{e:#}").contains("heron restore"), "{e:#}"),
            // ...or opens it and the check reports the damage.
            Ok(s) => assert!(!s.integrity().unwrap().is_empty(), "the damage is real"),
        }

        // ...and this is the moment a restore is for. It works, and the damaged file is kept exactly
        // as it was, in case something can still be recovered from it.
        let aside = Store::restore(&db, &saved).unwrap().expect("the damaged database is kept");
        assert!(aside.file_name().unwrap().to_string_lossy().starts_with("heron-damaged-"), "{aside:?}");
        assert_eq!(file_hash(&aside), broken);
        let s = Store::open(&db).unwrap();
        assert!(s.integrity().unwrap().is_empty());
        assert_eq!(s.list_tasks(None).unwrap()[0].title, "Keep me");
        assert_eq!(s.list_memories(None, 1000).unwrap().len(), 400);
        drop(s);

        // A file that is not a database at all, sitting where the database should be, is handled the same way.
        std::fs::write(&db, "not a database, just some text that happens to be where the database belongs").unwrap();
        for part in ["heron.db-wal", "heron.db-shm"] {
            let _ = std::fs::remove_file(dir.path().join(part));
        }
        let said = format!("{:#}", Store::open(&db).err().expect("text is not a database"));
        assert!(said.contains("damaged and cannot be read") && said.contains("heron restore"), "{said}");
        let aside = Store::restore(&db, &saved).unwrap().unwrap();
        assert!(std::fs::read_to_string(&aside).unwrap().starts_with("not a database"));
        assert_eq!(Store::open(&db).unwrap().list_tasks(None).unwrap().len(), 1);
    }

    #[test]
    fn housekeeping_keeps_the_log_file_small_and_only_the_newest_upgrade_copies() {
        let dir = tempfile::tempdir().unwrap();
        let db = dir.path().join("heron.db");
        let s = Store::open(&db).unwrap();
        for i in 0..200 {
            s.add_inbox(&format!("note {i}"), &"body ".repeat(200)).unwrap();
        }
        let log = dir.path().join("heron.db-wal");
        assert!(std::fs::metadata(&log).unwrap().len() > 0, "writes go to the log first");
        s.maintain().unwrap();
        assert_eq!(std::fs::metadata(&log).unwrap().len(), 0, "and are folded into the main file");
        assert_eq!(s.inbox(false, 500).unwrap().len(), 200);

        // Five upgrade copies and one made by hand: the three newest upgrade copies stay, and the hand-made one.
        std::fs::create_dir_all(backup_dir(&db)).unwrap();
        for n in 1..=5 {
            let p = backup_dir(&db).join(format!("heron-before-upgrade-from-v{n}-x.db"));
            std::fs::write(&p, "x").unwrap();
            let when = std::time::SystemTime::UNIX_EPOCH + std::time::Duration::from_secs(1_000_000 + n);
            std::fs::File::options().write(true).open(&p).unwrap().set_modified(when).unwrap();
        }
        std::fs::write(backup_dir(&db).join("heron-backup-mine.db"), "x").unwrap();
        prune_snapshots(&db, "before-upgrade-", KEEP_UPGRADE_SNAPSHOTS);
        let left: Vec<String> = copies(&db, "heron-").iter().map(|p| p.file_name().unwrap().to_string_lossy().to_string()).collect();
        assert_eq!(left, ["heron-backup-mine.db", "heron-before-upgrade-from-v3-x.db", "heron-before-upgrade-from-v4-x.db", "heron-before-upgrade-from-v5-x.db"]);
    }
}

#[cfg(test)]
mod provider_snapshot_tests {
    use super::*;

    #[test]
    fn unchanged_provider_rows_retain_digest_marker_and_missing_rows_are_pruned() {
        let db = Store::in_memory().unwrap();
        let unchanged = vec![("m1".into(), "subject".into(), "body".into(), 100)];
        db.replace_knowledge_snapshot("google_email", &unchanged).unwrap();
        let items = db.knowledge_of("google_email", true, 10).unwrap();
        assert_eq!(items.len(), 1);
        db.mark_digested(&[items[0].id]);
        db.replace_knowledge_snapshot("google_email", &unchanged).unwrap();
        assert!(db.knowledge_of("google_email", true, 10).unwrap().is_empty());
        db.replace_knowledge_snapshot("google_email", &[("m1".into(), "subject".into(), "updated".into(), 102)]).unwrap();
        assert_eq!(db.knowledge_of("google_email", true, 10).unwrap().len(), 1);
        db.replace_knowledge_snapshot("google_email", &[]).unwrap();
        assert_eq!(db.knowledge_count("google_email"), 0);
    }
}

#[cfg(test)]
mod inbox_cursor_tests {
    use super::*;

    #[test]
    fn inbox_cursor_pages_oldest_unforwarded_items_without_skipping_backlog() {
        let db = Store::in_memory().unwrap();
        for i in 0..25 {
            db.add_inbox(&format!("notification {i}"), "body").unwrap();
        }

        // The UI query intentionally returns the newest 20. A background
        // consumer instead starts at the oldest ID after its cursor.
        assert_eq!(db.inbox(false, 20).unwrap()[0].title, "notification 24");

        let first = db.inbox_after(0, 20).unwrap();
        assert_eq!(first.len(), 20);
        assert_eq!(first.first().unwrap().title, "notification 0");
        assert_eq!(first.last().unwrap().title, "notification 19");

        let second = db.inbox_after(first.last().unwrap().id, 20).unwrap();
        assert_eq!(second.len(), 5);
        assert_eq!(second.first().unwrap().title, "notification 20");
        assert_eq!(second.last().unwrap().title, "notification 24");
        assert!(db.inbox_after(second.last().unwrap().id, 20).unwrap().is_empty());
    }
}

#[cfg(test)]
mod wal_pool_tests {
    use super::*;
    use std::sync::{mpsc, Arc, Barrier};
    use std::time::Duration;

    fn blob(values: &[f32]) -> Vec<u8> {
        values.iter().flat_map(|value| value.to_le_bytes()).collect()
    }

    fn vector_for(slot: &EmbeddingSnapshot, id: i64) -> Vec<f32> {
        slot.iter().find(|(row_id, _)| *row_id == id).map(|(_, vector)| vector.clone()).unwrap_or_else(|| panic!("cached embedding {id} is missing"))
    }

    fn file_store() -> (tempfile::TempDir, Store) {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(&dir.path().join("heron.db")).unwrap();
        (dir, store)
    }

    /// Which connection the holder keeps checked out while `probe` runs.
    enum Held {
        Writer,
        Reader,
    }

    /// `probe` must finish while one connection stays checked out. A read that still needed that
    /// same connection would sit until the holder is released and miss the timeout.
    fn finishes_while_held(store: &Store, held: Held, probe: impl FnOnce(&Store) + Send + 'static) {
        let entered = Arc::new(Barrier::new(2));
        let (release_tx, release_rx) = mpsc::channel::<()>();
        let holder = {
            let store = store.clone();
            let entered = Arc::clone(&entered);
            std::thread::spawn(move || {
                let _guard = match held {
                    Held::Writer => store.db(),
                    Held::Reader => store.read(),
                };
                entered.wait();
                let _ = release_rx.recv();
            })
        };
        entered.wait();
        let (done_tx, done_rx) = mpsc::channel();
        let store = store.clone();
        std::thread::spawn(move || {
            probe(&store);
            let _ = done_tx.send(());
        });
        let finished = done_rx.recv_timeout(Duration::from_secs(3));
        let _ = release_tx.send(());
        holder.join().unwrap();
        finished.expect("the read blocked behind another connection");
    }

    fn assert_pool(store: &Store, journal: &str) {
        assert_eq!(store.reader_pool_len(), READER_POOL_SIZE);
        let mode: String = store.db().query_row("PRAGMA journal_mode", [], |row| row.get(0)).unwrap();
        assert_eq!(mode.to_lowercase(), journal);
        {
            let reader = store.read();
            let query_only: i64 = reader.query_row("PRAGMA query_only", [], |row| row.get(0)).unwrap();
            assert_eq!(query_only, 1, "readers refuse writes");
            assert!(reader.execute("INSERT INTO kv(k,v) VALUES ('pool-probe','no')", []).is_err());
        }
        assert_eq!(store.kv_get("pool-probe"), None);
    }

    fn exercise_concurrency(store: &Store) {
        let id = store.create_session("desk", "user").unwrap();
        store.append_message(&id, &Message::user("one")).unwrap();
        store.kv_set("kept", "yes").unwrap();

        finishes_while_held(store, Held::Writer, {
            let id = id.clone();
            move |store| {
                assert_eq!(store.load_messages(&id).unwrap().len(), 1);
                assert_eq!(store.kv_get("kept").as_deref(), Some("yes"));
                assert_eq!(store.list_sessions(10, true).unwrap().len(), 1);
            }
        });
        finishes_while_held(store, Held::Reader, {
            let id = id.clone();
            move |store| {
                assert_eq!(store.load_messages(&id).unwrap().len(), 1);
                assert!(store.session_exists(&id));
            }
        });

        store.append_message(&id, &Message::user("two")).unwrap();
        assert_eq!(store.load_messages(&id).unwrap().len(), 2, "a committed write is visible to a reader");
    }

    fn exercise_embed_cache(store: &Store) -> Vec<(String, Vec<f32>)> {
        let alpha = blob(&[1.0, 0.0, 0.0, 0.0]);
        let beta = blob(&[0.0, 1.0, 0.0, 0.0]);
        let gamma = blob(&[0.0, 0.0, 1.0, 0.0]);
        let a = store.insert_memory("fact", "alpha", "", 0.4, "user", Some(&alpha), true, "hash-v1").unwrap();
        let b = store.insert_memory("fact", "beta", "", 0.4, "user", Some(&beta), true, "hash-v1").unwrap();
        let hidden = store.insert_memory("fact", "hidden", "", 0.2, "email", Some(&gamma), false, "hash-v1").unwrap();
        let generation = store.embed_generation();
        let confirmed: EmbeddingSnapshot = vec![(a, vec![1.0, 0.0, 0.0, 0.0]), (b, vec![0.0, 1.0, 0.0, 0.0])].into();
        let all: EmbeddingSnapshot = vec![(a, vec![1.0, 0.0, 0.0, 0.0]), (b, vec![0.0, 1.0, 0.0, 0.0]), (hidden, gamma_vec())].into();
        let unconfirmed: EmbeddingSnapshot = vec![(hidden, gamma_vec())].into();
        store.store_embeddings("hash-v1", Some(true), 4, generation, confirmed);
        store.store_embeddings("hash-v1", None, 4, generation, all.clone());
        store.store_embeddings("hash-v1", Some(false), 4, generation, unconfirmed);
        store.store_embeddings("other", None, 4, generation, vec![(b, vec![0.0, 1.0, 0.0, 0.0])].into());

        let rewritten = blob(&[0.5, 0.5, 0.0, 0.0]);
        assert!(!store.set_memory_embedding(a, "what it said before", &blob(&[0.0, 0.0, 1.0, 0.0]), "hash-v1").unwrap(), "made from other words");
        assert!(store.set_memory_embedding(a, "alpha", &rewritten, "hash-v1").unwrap());
        let generation = store.embed_generation();
        let confirmed = store.cached_embeddings("hash-v1", Some(true), 4, generation).expect("confirmed vectors stay cached");
        assert_eq!(vector_for(&confirmed, a), vec![0.5, 0.5, 0.0, 0.0]);
        assert_eq!(vector_for(&confirmed, b), vec![0.0, 1.0, 0.0, 0.0], "updating alpha leaves beta in the cache");
        assert!(!confirmed.iter().any(|(id, _)| *id == hidden));
        let all = store.cached_embeddings("hash-v1", None, 4, generation).expect("unfiltered vectors stay cached");
        assert_eq!(vector_for(&all, b), vec![0.0, 1.0, 0.0, 0.0]);
        assert_eq!(vector_for(&all, hidden), gamma_vec());
        let other = store.cached_embeddings("other", None, 4, generation).expect("another embedder stays cached");
        assert_eq!(other.len(), 1);
        assert_eq!(vector_for(&other, b), vec![0.0, 1.0, 0.0, 0.0]);

        // A search that loaded the cache before this write must not put that old snapshot back.
        store.store_embeddings("hash-v1", Some(true), 4, generation - 1, vec![(b, vec![9.0, 9.0, 9.0, 9.0])].into());
        let kept = store.cached_embeddings("hash-v1", Some(true), 4, generation).unwrap();
        assert_eq!(vector_for(&kept, a), vec![0.5, 0.5, 0.0, 0.0]);
        assert_eq!(vector_for(&kept, b), vec![0.0, 1.0, 0.0, 0.0]);

        assert!(store.confirm_memory(hidden).unwrap());
        let generation = store.embed_generation();
        let confirmed = store.cached_embeddings("hash-v1", Some(true), 4, generation).unwrap();
        assert_eq!(vector_for(&confirmed, hidden), gamma_vec(), "confirming adds the row to the confirmed slot");
        assert_eq!(vector_for(&confirmed, b), vec![0.0, 1.0, 0.0, 0.0]);
        let unconfirmed = store.cached_embeddings("hash-v1", Some(false), 4, generation).unwrap();
        assert!(unconfirmed.is_empty(), "the confirmed row leaves the unconfirmed slot");
        let all = store.cached_embeddings("hash-v1", None, 4, generation).unwrap();
        assert_eq!(all.len(), 3);

        store.retire_memory(a).unwrap();
        let generation = store.embed_generation();
        let confirmed = store.cached_embeddings("hash-v1", Some(true), 4, generation).unwrap();
        assert!(!confirmed.iter().any(|(id, _)| *id == a));
        assert_eq!(vector_for(&confirmed, b), vec![0.0, 1.0, 0.0, 0.0]);

        let mut pairs: Vec<(String, Vec<f32>)> = confirmed
            .iter()
            .map(|(id, vector)| (store.get_memory(*id).unwrap().unwrap().content, vector.clone()))
            .collect();
        pairs.sort_by(|left, right| left.0.cmp(&right.0));
        pairs
    }

    fn gamma_vec() -> Vec<f32> {
        vec![0.0, 0.0, 1.0, 0.0]
    }

    #[test]
    fn readers_do_not_block_each_other_on_a_file_or_in_memory() {
        let memory = Store::in_memory().unwrap();
        assert_pool(&memory, "memory");
        exercise_concurrency(&memory);

        let (_dir, file) = file_store();
        assert_pool(&file, "wal");
        exercise_concurrency(&file);
    }

    #[test]
    fn embed_cache_updates_one_row_on_a_file_and_in_memory() {
        let memory = Store::in_memory().unwrap();
        let (_dir, file) = file_store();
        let from_memory = exercise_embed_cache(&memory);
        let from_file = exercise_embed_cache(&file);
        assert_eq!(from_memory, from_file, "row-delta caching matches on both databases");
        assert_eq!(from_memory.iter().map(|(content, _)| content.as_str()).collect::<Vec<_>>(), vec!["beta", "hidden"]);
    }

    #[test]
    fn closing_the_pool_removes_the_log_so_a_replaced_file_cannot_be_read() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("heron.db");
        {
            let store = Store::open(&path).unwrap();
            store.create_session("now", "user").unwrap();
        }
        assert!(!path.with_file_name("heron.db-wal").exists() || std::fs::metadata(path.with_file_name("heron.db-wal")).unwrap().len() == 0);
        std::fs::write(&path, "this is not a database").unwrap();
        let Err(err) = Store::open(&path) else { panic!("a replaced database file was still readable") };
        let said = format!("{err:#}");
        assert!(said.contains("database"), "{said}");
    }

    #[test]
    fn a_waiting_request_belongs_to_one_piece_of_work() {
        let s = Store::in_memory().unwrap();
        let park = |sid: &str, detail: &str, tainted| s.park_approval(sid, "shell", "{\"command\":\"./deploy.sh\"}", "./deploy.sh", detail, "exec", tainted, "user").unwrap();
        let (a, b) = (s.create_session("a", "user").unwrap(), s.create_session("b", "user").unwrap());
        let first = park(&a, "", false);
        assert_eq!(first, park(&a, "", false), "asked twice in one conversation");
        let marked = park(&a, "", true);
        assert_ne!(first, marked, "outside content arrived in between");
        assert!(s.get_approval(marked).unwrap().tainted);
        assert_ne!(first, park(&a, "another card", false));
        assert_ne!(first, park(&b, "", false), "another conversation");
    }

    #[test]
    fn a_changed_request_waits_again_with_its_new_card() {
        let s = Store::in_memory().unwrap();
        let id = s.park_approval("a", "write_file", "{}", "old", "old card", "write", false, "user").unwrap();
        assert!(!s.ask_again(id, "exec", "new", "new card").unwrap(), "only the one who claimed it");
        assert!(s.claim_approval(id).unwrap());
        assert!(s.ask_again(id, "exec", "new", "new card").unwrap());
        let row = s.get_approval(id).unwrap();
        assert_eq!((row.status.as_str(), row.risk.as_str(), row.summary.as_str(), row.detail.as_str()), ("new", "exec", "new", "new card"));
    }
}

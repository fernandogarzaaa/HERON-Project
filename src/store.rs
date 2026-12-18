//! SQLite persistence: sessions, messages, memories (FTS5 + vectors), tasks,
//! schedules, inbox, audit log and file checkpoints. One file, fully local.

mod intelligence;
#[cfg(test)]
mod invariants;
pub use intelligence::{all_satisfied, Immutable, TaskBusy};

use crate::llm::Message;
use crate::util::now_ts;
use anyhow::{anyhow, bail, Context, Result};
use rusqlite::{params, Connection, OptionalExtension};
use serde::Serialize;
use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, TryLockError};

fn audit_hash(prev: &str, ts: i64, session: &str, tool: &str, args: &str, decision: &str, result: &str) -> String {
    hash_fields(&[prev, &ts.to_string(), session, tool, args, decision, result])
}

/// Hash version 2: the same fields, then which model acted (`provider`) and the CLI's version.
fn audit_hash_v2(prev: &str, ts: i64, row: &AuditRow) -> String {
    hash_fields(&[prev, &ts.to_string(), row.session_id, row.tool, row.args, row.decision, row.result, row.provider, row.cli_version])
}

/// Hash version 3: the version 2 fields, then the `tainted` column ("1" when outside content, such
/// as a web page, an email or another app, was in the run; "0" when not). Every new entry uses it,
/// so clearing or setting the mark on a stored row no longer matches its hash.
fn audit_hash_v3(prev: &str, ts: i64, row: &AuditRow) -> String {
    let tainted = if row.tainted { "1" } else { "0" };
    hash_fields(&[prev, &ts.to_string(), row.session_id, row.tool, row.args, row.decision, row.result, row.provider, row.cli_version, tainted])
}

/// The hash version new activity-log entries are written with.
const AUDIT_HASH_VERSION: i64 = 3;

fn hash_fields(fields: &[&str]) -> String {
    use sha2::{Digest, Sha256};
    let mut h = Sha256::new();
    // Length-prefix each field so that no two different entries can produce the same input.
    for field in fields {
        h.update((field.len() as u64).to_le_bytes());
        h.update(field.as_bytes());
    }
    h.finalize().iter().map(|b| format!("{b:02x}")).collect()
}

/// One entry for the activity log, with the model that acted: `provider` is a CLI provider id,
/// `http:<host>`, `demo`, `mcp` or empty, and `cli_version` is the CLI's version when known.
#[derive(Debug, Clone, Copy, Default)]
pub struct AuditRow<'a> {
    pub session_id: &'a str,
    pub tool: &'a str,
    pub args: &'a str,
    pub decision: &'a str,
    pub result: &'a str,
    pub provider: &'a str,
    pub cli_version: &'a str,
    /// Outside content was in the run when this step was decided (the same mark an approval card
    /// carries, from the tool context's taint).
    pub tainted: bool,
}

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
    /// Bumped when a fact's vector or visibility changes. Shared by every clone of this store.
    embed_generation: Arc<AtomicU64>,
    /// Decoded embedding rows for one embedder, confirmed-filter, and vector length.
    /// Valid only at `generation`. Length is part of the key: a model that starts returning a
    /// new size must miss and queue the old rows, not replay them.
    embed_cache: Arc<Mutex<HashMap<EmbedKey, EmbedSlot>>>,
    /// Feature-hash vectors keyed by the exact text. A rewritten fact misses. Capped at 4096.
    hash_cache: Arc<Mutex<HashMap<String, Vec<f32>>>>,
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

/// A mark the user puts on a conversation in the sidebar.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SessionFlag {
    /// Listed first.
    Pinned,
    /// Left out of the list until unarchived.
    Archived,
}

impl SessionFlag {
    fn key(self, id: &str) -> String {
        match self {
            SessionFlag::Pinned => format!("pinned:{id}"),
            SessionFlag::Archived => format!("archived:{id}"),
        }
    }
}

#[derive(Debug, Clone, Serialize)]
pub struct SessionInfo {
    pub id: String,
    pub title: String,
    pub created_at: i64,
    pub updated_at: i64,
    pub messages: i64,
    /// Where it came from (see [`Store::create_session`]); `talk` and `desk` are heard at the desk.
    pub origin: String,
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

/// Something Heron wanted to do while nobody was there to approve it, kept for the user to decide.
#[derive(Debug, Clone, Serialize)]
pub struct ParkedApproval {
    pub id: i64,
    pub ts: i64,
    pub session_id: String,
    pub tool: String,
    pub args: String,
    pub summary: String,
    pub detail: String,
    pub risk: String,
    pub tainted: bool,
    /// What Heron was doing at the time (the job or suggestion title).
    pub origin: String,
    pub status: String,
    pub result: Option<String>,
}

#[derive(Debug, Clone, Serialize)]
pub struct Schedule {
    pub id: i64,
    pub name: String,
    /// Cron expression for recurring jobs; empty for one-shot jobs.
    pub cron: String,
    pub prompt: String,
    pub enabled: bool,
    pub next_run: Option<i64>,
    pub last_run: Option<i64>,
    pub last_result: Option<String>,
    /// Permission rules granted to this job by the user (one per line). Empty = default unattended mode.
    pub allow: String,
    /// Only tell the user when something needs their attention.
    pub quiet: bool,
    /// Tokens the most recent run used.
    pub last_tokens: i64,
    /// The steps of an automation (JSON), or empty when the job is a plain request to the agent.
    pub workflow: String,
}

#[derive(Debug, Clone, Serialize)]
pub struct InboxItem {
    pub id: i64,
    pub ts: i64,
    pub title: String,
    pub body: String,
    pub read: bool,
}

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

/// Work Heron proposed on its own initiative.
#[derive(Debug, Clone, Serialize)]
pub struct Suggestion {
    pub id: i64,
    pub ts: i64,
    pub title: String,
    pub why: String,
    pub prompt: String,
    /// new | prepared | done | failed | accepted | dismissed
    pub status: String,
    pub result: Option<String>,
    pub session_id: Option<String>,
}

/// A suggestion card: a `suggestions` row with a kind from the catalog. `prompt` is the run's fixed
/// template and is never sent to clients.
#[derive(Debug, Clone, Serialize)]
pub struct Card {
    pub id: i64,
    pub ts: i64,
    pub kind: String,
    /// direct | run
    pub class: String,
    pub title: String,
    pub why: String,
    /// new | approved | accepted | snoozed | dismissed | expired
    pub status: String,
    /// [{source, account, ref, label, key}]
    pub evidence: serde_json::Value,
    pub params: serde_json::Value,
    pub expires_at: Option<i64>,
    pub answered_at: Option<i64>,
    /// not_useful | done | never | ruled_out
    pub reason: Option<String>,
    pub session_id: Option<String>,
    #[serde(skip)]
    pub prompt: String,
}

/// A card to save.
#[derive(Debug, Clone, PartialEq)]
pub struct NewCard {
    pub kind: String,
    pub class: String,
    pub title: String,
    pub why: String,
    pub prompt: String,
    pub evidence: serde_json::Value,
    pub params: serde_json::Value,
    pub expires_at: Option<i64>,
}

/// "Don't suggest this again": `kind`, `source` and `key` are each a value or `*`. A rule with
/// `source` `*` and a `key` is a topic, matched against titles and subjects.
#[derive(Debug, Clone, Serialize, PartialEq)]
pub struct SuggestionRule {
    pub id: i64,
    pub kind: String,
    pub source: String,
    pub key: String,
    pub label: String,
    /// card | onboarding | settings
    pub origin: String,
    pub created_at: i64,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
pub struct EgressEntry {
    pub id: i64,
    pub ts: i64,
    pub host: String,
    pub surface: String,
    pub agent: String,
    pub session_id: String,
    pub bytes: i64,
    /// `allowed` or `denied`.
    pub decision: String,
    pub approval_id: String,
}

#[derive(Debug, Clone, Serialize)]
pub struct AuditEntry {
    pub ts: i64,
    pub session_id: String,
    pub tool: String,
    pub args: String,
    pub decision: String,
    pub result: String,
    /// Which model acted (a CLI provider id, `http:<host>`, `demo`, `mcp`); empty for older entries
    /// and for entries no model made.
    pub provider: String,
    pub cli_version: String,
    /// Outside content was in the run when this step was decided. False for entries from before
    /// the mark was recorded.
    #[serde(default)]
    pub tainted: bool,
}

/// The head of the activity log after a chain check.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AuditChain {
    pub entries: usize,
    pub hash: String,
    /// The id of the first entry that does not match. None means the chain is intact.
    pub broken_at: Option<i64>,
}

/// The data format this build reads and writes, kept in the database file as `PRAGMA user_version`.
/// It is the number of upgrade steps in [`STEPS`]. To change the schema: add a step, never edit an
/// old one. A test (`the_schema_cannot_change_without_a_new_version`) fails until both are done.
pub const SCHEMA_VERSION: i64 = STEPS.len() as i64;

type Step = fn(&Connection) -> Result<()>;

/// One entry per data format, in order. Step N takes a database from format N-1 to format N.
const STEPS: &[Step] = &[to_v1, to_v2, to_v3, to_v4, to_v5, to_v6, to_v7, to_v8, to_v9, to_v10, intelligence::migrate, to_v12, to_v13, to_v14, to_v15];

/// Format 1: what Heron 0.1.0 shipped.
const SCHEMA_V1: &str = r#"
CREATE TABLE IF NOT EXISTS sessions(
  id TEXT PRIMARY KEY, title TEXT NOT NULL DEFAULT '', summary TEXT,
  created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS messages(
  id INTEGER PRIMARY KEY, session_id TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
  json TEXT NOT NULL, created_at INTEGER NOT NULL);
CREATE INDEX IF NOT EXISTS idx_messages_session ON messages(session_id, id);
CREATE TABLE IF NOT EXISTS memories(
  id INTEGER PRIMARY KEY, kind TEXT NOT NULL DEFAULT 'fact', content TEXT NOT NULL,
  tags TEXT NOT NULL DEFAULT '', importance REAL NOT NULL DEFAULT 0.5, source TEXT NOT NULL DEFAULT '',
  created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL, last_used INTEGER, uses INTEGER NOT NULL DEFAULT 0,
  embedding BLOB, confirmed INTEGER NOT NULL DEFAULT 1, invalid_at INTEGER, superseded_by INTEGER,
  embedder TEXT NOT NULL DEFAULT 'hash-v1');
CREATE VIRTUAL TABLE IF NOT EXISTS memories_fts USING fts5(content, tags, content='memories', content_rowid='id', tokenize='porter unicode61');
CREATE TRIGGER IF NOT EXISTS memories_ai AFTER INSERT ON memories BEGIN
  INSERT INTO memories_fts(rowid, content, tags) VALUES (new.id, new.content, new.tags); END;
CREATE TRIGGER IF NOT EXISTS memories_ad AFTER DELETE ON memories BEGIN
  INSERT INTO memories_fts(memories_fts, rowid, content, tags) VALUES('delete', old.id, old.content, old.tags); END;
CREATE TRIGGER IF NOT EXISTS memories_au AFTER UPDATE OF content, tags ON memories BEGIN
  INSERT INTO memories_fts(memories_fts, rowid, content, tags) VALUES('delete', old.id, old.content, old.tags);
  INSERT INTO memories_fts(rowid, content, tags) VALUES (new.id, new.content, new.tags); END;
CREATE TABLE IF NOT EXISTS tasks(
  id INTEGER PRIMARY KEY, title TEXT NOT NULL, notes TEXT NOT NULL DEFAULT '', status TEXT NOT NULL DEFAULT 'open',
  priority INTEGER NOT NULL DEFAULT 2, due TEXT, created_at INTEGER NOT NULL, done_at INTEGER, owner TEXT NOT NULL DEFAULT 'user');
CREATE TABLE IF NOT EXISTS approvals(
  id INTEGER PRIMARY KEY, ts INTEGER NOT NULL, session_id TEXT NOT NULL, tool TEXT NOT NULL, args TEXT NOT NULL,
  summary TEXT NOT NULL, detail TEXT NOT NULL, risk TEXT NOT NULL, tainted INTEGER NOT NULL DEFAULT 0,
  origin TEXT NOT NULL DEFAULT '', status TEXT NOT NULL DEFAULT 'new', result TEXT);
CREATE TABLE IF NOT EXISTS schedules(
  id INTEGER PRIMARY KEY, name TEXT NOT NULL, cron TEXT NOT NULL DEFAULT '', prompt TEXT NOT NULL,
  enabled INTEGER NOT NULL DEFAULT 1, next_run INTEGER, last_run INTEGER, last_result TEXT, created_at INTEGER NOT NULL,
  allow TEXT NOT NULL DEFAULT '', quiet INTEGER NOT NULL DEFAULT 0, last_tokens INTEGER NOT NULL DEFAULT 0,
  workflow TEXT NOT NULL DEFAULT '');
CREATE TABLE IF NOT EXISTS runs(
  id INTEGER PRIMARY KEY, schedule_id INTEGER NOT NULL, ts INTEGER NOT NULL, status TEXT NOT NULL, tokens INTEGER NOT NULL DEFAULT 0, record TEXT NOT NULL);
CREATE INDEX IF NOT EXISTS idx_runs_schedule ON runs(schedule_id, id);
CREATE TABLE IF NOT EXISTS inbox(
  id INTEGER PRIMARY KEY, ts INTEGER NOT NULL, title TEXT NOT NULL, body TEXT NOT NULL, read INTEGER NOT NULL DEFAULT 0);
CREATE TABLE IF NOT EXISTS audit(
  id INTEGER PRIMARY KEY, ts INTEGER NOT NULL, session_id TEXT NOT NULL, tool TEXT NOT NULL,
  args TEXT NOT NULL, decision TEXT NOT NULL, result TEXT NOT NULL DEFAULT '', hash TEXT);
CREATE TABLE IF NOT EXISTS checkpoints(
  id INTEGER PRIMARY KEY, ts INTEGER NOT NULL, session_id TEXT NOT NULL, path TEXT NOT NULL,
  existed INTEGER NOT NULL, prev BLOB);
CREATE TABLE IF NOT EXISTS kv(k TEXT PRIMARY KEY, v TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS observations(
  id INTEGER PRIMARY KEY, ts INTEGER NOT NULL, kind TEXT NOT NULL, subject TEXT NOT NULL, bucket INTEGER NOT NULL,
  UNIQUE(kind, subject, bucket));
CREATE INDEX IF NOT EXISTS idx_observations_ts ON observations(ts);
CREATE TABLE IF NOT EXISTS knowledge(
  id INTEGER PRIMARY KEY, source TEXT NOT NULL, ref TEXT NOT NULL, title TEXT NOT NULL, body TEXT NOT NULL, ts INTEGER NOT NULL,
  digested INTEGER NOT NULL DEFAULT 0, UNIQUE(source, ref));
CREATE VIRTUAL TABLE IF NOT EXISTS knowledge_fts USING fts5(title, body, content='knowledge', content_rowid='id', tokenize='porter unicode61');
CREATE TRIGGER IF NOT EXISTS knowledge_ai AFTER INSERT ON knowledge BEGIN
  INSERT INTO knowledge_fts(rowid, title, body) VALUES (new.id, new.title, new.body); END;
CREATE TRIGGER IF NOT EXISTS knowledge_ad AFTER DELETE ON knowledge BEGIN
  INSERT INTO knowledge_fts(knowledge_fts, rowid, title, body) VALUES('delete', old.id, old.title, old.body); END;
CREATE TRIGGER IF NOT EXISTS knowledge_au AFTER UPDATE OF title, body ON knowledge BEGIN
  INSERT INTO knowledge_fts(knowledge_fts, rowid, title, body) VALUES('delete', old.id, old.title, old.body);
  INSERT INTO knowledge_fts(rowid, title, body) VALUES (new.id, new.title, new.body); END;
CREATE TABLE IF NOT EXISTS suggestions(
  id INTEGER PRIMARY KEY, ts INTEGER NOT NULL, title TEXT NOT NULL, why TEXT NOT NULL DEFAULT '', prompt TEXT NOT NULL,
  status TEXT NOT NULL DEFAULT 'new', result TEXT, session_id TEXT);
"#;

/// Settings applied to every connection. (The journal mode is stored in the file; the rest is per connection.)
const PRAGMAS: &str = "PRAGMA journal_mode=WAL; PRAGMA foreign_keys=ON;";

/// How many copies made before upgrades are kept. Copies made by hand or before a restore are never removed.
const KEEP_UPGRADE_SNAPSHOTS: usize = 3;

/// How long an upgrade waits for an older Heron that still holds this home. The Mac app asks its previous core
/// to exit before it starts a new one, so this only covers a core the app did not start (a terminal `heron serve`,
/// or an older app).
const OLDER_HERON_WAIT: std::time::Duration = std::time::Duration::from_secs(30);

/// Never change the data format under a Heron that is still running on the old one: it would go on writing
/// rows in the old shape into the new tables. The Heron that runs background work holds `background.lock` for as
/// long as it lives (the operating system lets go of it when it dies), so a lock that cannot be taken means
/// another one is still there. Wait for it to exit, then give up and leave the database untouched.
fn wait_for_older_heron(db: &Path, wait: std::time::Duration) -> Result<()> {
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
                "{} was not upgraded: an older Heron is still using it. Quit that Heron (the Heron app, or a terminal `heron serve` or `heron daemon`) and open this one again. Nothing was changed.",
                db.display()
            );
        }
        std::thread::sleep(std::time::Duration::from_millis(100));
    }
}

fn user_version(conn: &Connection) -> Result<i64> {
    Ok(conn.query_row("PRAGMA user_version", [], |r| r.get(0))?)
}

/// Is this a database Heron has used before (as opposed to a new, empty file)?
fn has_data(conn: &Connection) -> Result<bool> {
    Ok(conn.query_row("SELECT count(*) FROM sqlite_master WHERE type='table' AND name='sessions'", [], |r| r.get::<_, i64>(0))? > 0)
}

fn has_column(conn: &Connection, table: &str, column: &str) -> bool {
    conn.prepare(&format!("SELECT {column} FROM {table} LIMIT 0")).is_ok()
}

/// Physical damage: broken pages or indexes. A database with any is not upgraded, copied or restored from.
fn damage(conn: &Connection) -> Result<Vec<String>> {
    // A database can be too damaged for the check itself to run. That is a finding, not a failure to report.
    let run = || -> rusqlite::Result<Vec<String>> {
        let mut st = conn.prepare("PRAGMA quick_check")?;
        let lines = st.query_map([], |r| r.get::<_, String>(0))?.collect::<rusqlite::Result<Vec<String>>>()?;
        Ok(lines.into_iter().filter(|line| line != "ok").collect())
    };
    Ok(run().unwrap_or_else(|e| vec![e.to_string()]))
}

/// Damage, plus rows that point at rows which no longer exist. The second kind does not stop an
/// upgrade (the data is all there and the steps do not depend on it) but is worth reporting.
fn integrity_problems(conn: &Connection) -> Result<Vec<String>> {
    let mut problems = damage(conn)?;
    if !problems.is_empty() {
        return Ok(problems); // the second check cannot be trusted on a damaged file
    }
    let orphans = || -> rusqlite::Result<Vec<String>> {
        let mut st = conn.prepare("PRAGMA foreign_key_check")?;
        let rows = st.query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, Option<i64>>(1)?, r.get::<_, String>(2)?)))?.collect::<rusqlite::Result<Vec<_>>>()?;
        Ok(rows.into_iter().map(|(table, rowid, parent)| format!("{table} row {} refers to a missing row in {parent}", rowid.map(|r| r.to_string()).unwrap_or_else(|| "?".into()))).collect())
    };
    problems.extend(orphans().unwrap_or_else(|e| vec![e.to_string()]));
    Ok(problems)
}

/// The folder beside the database where copies of it are kept.
pub fn backup_dir(db: &Path) -> PathBuf {
    db.parent().filter(|p| !p.as_os_str().is_empty()).unwrap_or(Path::new(".")).join("backups")
}

/// SQL that is true when `column` is in the family named by the parameter `base`: the bare base,
/// or the base followed by `:`.
fn like_contains(query: &str) -> String {
    let escaped = query.replace('\\', "\\\\").replace('%', "\\%").replace('_', "\\_");
    format!("%{escaped}%")
}

fn family_match(column: &str, base: &str) -> String {
    format!("({column}={base} OR substr({column}, 1, length({base}) + 1)={base} || ':')")
}

/// Save a complete copy of the database in its `backups` folder under a name nothing else has.
fn snapshot(conn: &Connection, db: &Path, label: &str) -> Result<PathBuf> {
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
fn snapshot_to(conn: &Connection, to: &Path) -> Result<()> {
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

fn open_stored(path: &Path, flags: rusqlite::OpenFlags) -> Result<Connection> {
    let conn = crate::test_isolation::open_connection_with_flags(path, flags).with_context(|| format!("cannot open {}", path.display()))?;
    conn.busy_timeout(std::time::Duration::from_secs(5))?;
    Ok(conn)
}

/// The read-only connection [`Store::peek`] reads through. It waits for a busy database as
/// [`Store::open`] does: a read that gave up at once would be taken for a database that cannot be
/// read.
fn peek_connection(path: &Path) -> Result<Connection> {
    open_stored(path, rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY)
}

fn shared_memory_uri() -> String {
    format!("file:heron-{}?mode=memory&cache=shared", uuid::Uuid::new_v4().simple())
}

/// A named in-memory database. `cache=shared` lets the writer and the read pool see one database;
/// a plain `:memory:` connection would be private to itself. `SQLITE_OPEN_NO_MUTEX` is left off:
/// shared-cache refuses it.
fn open_shared_memory(uri: &str, write: bool) -> Result<Connection> {
    let flags = if write {
        rusqlite::OpenFlags::SQLITE_OPEN_READ_WRITE | rusqlite::OpenFlags::SQLITE_OPEN_CREATE
    } else {
        rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY
    } | rusqlite::OpenFlags::SQLITE_OPEN_URI
        | rusqlite::OpenFlags::SQLITE_OPEN_SHARED_CACHE;
    Connection::open_with_flags(uri, flags).with_context(|| format!("cannot open {uri}"))
}

fn configure_reader(conn: &Connection) -> Result<()> {
    conn.busy_timeout(std::time::Duration::from_secs(5))?;
    conn.execute_batch("PRAGMA foreign_keys=ON; PRAGMA query_only=ON;")?;
    let on: i64 = conn.query_row("PRAGMA query_only", [], |row| row.get(0))?;
    if on != 1 {
        bail!("read connection is not query-only");
    }
    Ok(())
}

/// A reader is usable when it is query-only and attached to the database the writer migrated.
fn reader_attached(writer: &Connection, reader: &Connection) -> bool {
    match (user_version(writer), user_version(reader)) {
        (Ok(writer_version), Ok(reader_version)) if writer_version == reader_version && writer_version > 0 => {
            reader.query_row("SELECT count(*) FROM sessions", [], |row| row.get::<_, i64>(0)).is_ok()
        }
        _ => false,
    }
}

fn open_file_readers(path: &Path, writer: &Connection) -> Vec<Connection> {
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

fn open_memory_readers(uri: &str, writer: &Connection) -> Vec<Connection> {
    let mut readers = Vec::with_capacity(READER_POOL_SIZE);
    for _ in 0..READER_POOL_SIZE {
        let Ok(conn) = open_shared_memory(uri, false) else { break };
        if configure_reader(&conn).is_err() || !reader_attached(writer, &conn) {
            break;
        }
        readers.push(conn);
    }
    readers
}

fn assemble(writer: Connection, path: Option<PathBuf>, readers: Vec<Connection>) -> Store {
    let caches = fresh_embed_caches();
    Store {
        pool: Arc::new(ConnPool {
            readers: readers.into_iter().map(Mutex::new).collect(),
            next_reader: AtomicUsize::new(0),
            writer: Mutex::new(writer),
        }),
        path,
        live_policy: Default::default(),
        embed_generation: caches.generation,
        embed_cache: caches.vectors,
        hash_cache: caches.hashes,
    }
}

/// Every trigger, view or other schema object (anything but a table or an index, whatever the case of
/// its type) in a database that Heron's own schema does not have, as `"<type> <name>"`.
/// A copy holding one could run its own SQL on every later write (a trigger on `kv` could reset the
/// permission rules), so it is never restored.
fn foreign_schema(conn: &Connection) -> Result<Vec<String>> {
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
fn set_aside_damaged(db: &Path) -> Result<PathBuf> {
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
fn prune_snapshots(db: &Path, prefix: &str, keep: usize) {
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

/// Bring a database up to the latest format, as one transaction: every step that is still owed runs,
/// the version is recorded, and only then is anything kept. If a step fails, nothing is.
/// The version is read again inside the transaction, so two programs starting at once cannot both upgrade.
fn migrate(conn: &mut Connection, steps: &[Step]) -> Result<()> {
    let tx = conn.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
    let found = user_version(&tx)?;
    for (done, step) in steps.iter().enumerate().skip(found.max(0) as usize) {
        step(&tx).with_context(|| format!("step to data format {}", done + 1))?;
    }
    if found < steps.len() as i64 {
        tx.pragma_update(None, "user_version", steps.len() as i64)?;
    }
    tx.commit()?;
    Ok(())
}

/// To format 1. Databases from before formats were numbered are also "format 0", and some of those
/// were made by builds older than 0.1.0 that lacked a few columns, so this step adds whatever is missing.
fn to_v1(conn: &Connection) -> Result<()> {
    conn.execute_batch(SCHEMA_V1)?;
    if !has_column(conn, "audit", "hash") {
        conn.execute_batch("ALTER TABLE audit ADD COLUMN hash TEXT;")?;
    }
    if !has_column(conn, "memories", "embedder") {
        conn.execute_batch("ALTER TABLE memories ADD COLUMN embedder TEXT NOT NULL DEFAULT 'hash-v1';")?;
    }
    // The activity log can only grow.
    conn.execute_batch(
        "CREATE TRIGGER IF NOT EXISTS audit_no_update BEFORE UPDATE ON audit BEGIN SELECT RAISE(ABORT, 'the activity log is append-only'); END;
         CREATE TRIGGER IF NOT EXISTS audit_no_delete BEFORE DELETE ON audit BEGIN SELECT RAISE(ABORT, 'the activity log is append-only'); END;",
    )?;
    if !has_column(conn, "schedules", "quiet") {
        conn.execute_batch("ALTER TABLE schedules ADD COLUMN quiet INTEGER NOT NULL DEFAULT 0; ALTER TABLE schedules ADD COLUMN last_tokens INTEGER NOT NULL DEFAULT 0;")?;
    }
    if !has_column(conn, "schedules", "workflow") {
        conn.execute_batch("ALTER TABLE schedules ADD COLUMN workflow TEXT NOT NULL DEFAULT '';")?;
    }
    if !has_column(conn, "tasks", "owner") {
        conn.execute_batch("ALTER TABLE tasks ADD COLUMN owner TEXT NOT NULL DEFAULT 'user';")?;
    }
    if !has_column(conn, "memories", "confirmed") {
        conn.execute_batch("ALTER TABLE memories ADD COLUMN confirmed INTEGER NOT NULL DEFAULT 1; ALTER TABLE memories ADD COLUMN invalid_at INTEGER; ALTER TABLE memories ADD COLUMN superseded_by INTEGER;")?;
    }
    if !has_column(conn, "schedules", "allow") {
        conn.execute_batch("ALTER TABLE schedules ADD COLUMN allow TEXT NOT NULL DEFAULT ''")?;
    }
    Ok(())
}

/// To format 2: token usage, the record of scheduled runs, and what a file looked like after Heron
/// changed it. Builds made between 0.1.0 and the first numbered format already have some of these
/// (still as "format 0"), so each part is added only if it is not there.
fn to_v2(conn: &Connection) -> Result<()> {
    conn.execute_batch(
        "CREATE TABLE IF NOT EXISTS job_runs(
           id INTEGER PRIMARY KEY, schedule_id INTEGER NOT NULL, name TEXT NOT NULL, due_at INTEGER NOT NULL,
           started_at INTEGER NOT NULL, finished_at INTEGER, status TEXT NOT NULL, note TEXT NOT NULL DEFAULT '');
         CREATE INDEX IF NOT EXISTS idx_job_runs_status ON job_runs(status);
         CREATE TABLE IF NOT EXISTS usage(day TEXT NOT NULL, model TEXT NOT NULL, prompt INTEGER NOT NULL DEFAULT 0, completion INTEGER NOT NULL DEFAULT 0, calls INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(day, model));",
    )?;
    if !has_column(conn, "checkpoints", "after_hash") {
        conn.execute_batch("ALTER TABLE checkpoints ADD COLUMN after_hash TEXT;")?;
    }
    Ok(())
}

/// To format 3: which model acted, recorded with each activity-log entry (and the hash version that
/// covers it), and where each conversation came from (the user, the phone, a schedule, ...).
fn to_v3(conn: &Connection) -> Result<()> {
    for (table, column, ddl) in [
        ("audit", "provider", "ALTER TABLE audit ADD COLUMN provider TEXT NOT NULL DEFAULT '';"),
        ("audit", "cli_version", "ALTER TABLE audit ADD COLUMN cli_version TEXT NOT NULL DEFAULT '';"),
        ("audit", "hash_version", "ALTER TABLE audit ADD COLUMN hash_version INTEGER;"),
        ("sessions", "origin", "ALTER TABLE sessions ADD COLUMN origin TEXT NOT NULL DEFAULT 'user';"),
    ] {
        if !has_column(conn, table, column) {
            conn.execute_batch(ddl)?;
        }
    }
    Ok(())
}

/// To format 8: suggestion cards. A card is a `suggestions` row with a kind from the fixed catalog
/// (`crate::proactive::catalog`); older rows keep kind `legacy` and behave as before. Rules are the
/// owner's "don't suggest this again" choices. Only defaulted columns are added, so older clients
/// keep reading the table.
fn to_v8(conn: &Connection) -> Result<()> {
    for (column, ddl) in [
        ("kind", "ALTER TABLE suggestions ADD COLUMN kind TEXT NOT NULL DEFAULT 'legacy';"),
        ("class", "ALTER TABLE suggestions ADD COLUMN class TEXT NOT NULL DEFAULT 'run';"),
        ("evidence", "ALTER TABLE suggestions ADD COLUMN evidence TEXT NOT NULL DEFAULT '[]';"),
        ("params", "ALTER TABLE suggestions ADD COLUMN params TEXT NOT NULL DEFAULT '{}';"),
        ("expires_at", "ALTER TABLE suggestions ADD COLUMN expires_at INTEGER;"),
        ("answered_at", "ALTER TABLE suggestions ADD COLUMN answered_at INTEGER;"),
        ("reason", "ALTER TABLE suggestions ADD COLUMN reason TEXT;"),
        ("origin", "ALTER TABLE suggestions ADD COLUMN origin TEXT NOT NULL DEFAULT 'proactive';"),
    ] {
        if !has_column(conn, "suggestions", column) {
            conn.execute_batch(ddl)?;
        }
    }
    conn.execute_batch(
        "CREATE TABLE IF NOT EXISTS suggestion_rules(
           id INTEGER PRIMARY KEY, kind TEXT NOT NULL DEFAULT '*', source TEXT NOT NULL DEFAULT '*',
           key TEXT NOT NULL DEFAULT '*', label TEXT NOT NULL, origin TEXT NOT NULL,
           created_at INTEGER NOT NULL, UNIQUE(kind, source, key));",
    )?;
    Ok(())
}

/// To format 9: the outside-content mark on activity-log entries, the same `tainted` an approval
/// carries. Older entries read 0 and keep the hash version they were written with; new entries use
/// hash version 3, which covers the mark. Only a defaulted column is added.
fn to_v9(conn: &Connection) -> Result<()> {
    if !has_column(conn, "audit", "tainted") {
        conn.execute_batch("ALTER TABLE audit ADD COLUMN tainted INTEGER NOT NULL DEFAULT 0;")?;
    }
    Ok(())
}

/// To format 10: the history of Heron's character and tone (`persona_versions`), one row per
/// change, never updated (docs/designs/heron-animated-personas.md §5.3). A new table only.
fn to_v10(conn: &Connection) -> Result<()> {
    conn.execute_batch(
        "CREATE TABLE IF NOT EXISTS persona_versions(
            id INTEGER PRIMARY KEY,
            ts INTEGER NOT NULL,
            persona_id TEXT NOT NULL DEFAULT 'heron',
            parent_id INTEGER,
            traits TEXT NOT NULL DEFAULT '{}',
            persona_md TEXT NOT NULL,
            persona_md_sha256 TEXT NOT NULL,
            cause TEXT NOT NULL CHECK (cause IN ('explicit','observed','edit','reset','migration')),
            note TEXT NOT NULL DEFAULT '',
            source_session TEXT NOT NULL DEFAULT '',
            approved_by_owner INTEGER NOT NULL DEFAULT 0
        );
        CREATE INDEX IF NOT EXISTS idx_persona_versions ON persona_versions(persona_id, id);
        CREATE TRIGGER IF NOT EXISTS persona_versions_no_update BEFORE UPDATE ON persona_versions BEGIN SELECT RAISE(ABORT, 'persona history is append-only'); END;",
    )?;
    Ok(())
}

/// To format 4: the effect journal, which records each action before it runs.
fn to_v4(conn: &Connection) -> Result<()> {
    crate::journal::sql::step(conn)
}

/// To format 5: a ceiling per channel. Empty means the default, ask. Yolo is not stored.
fn to_v5(conn: &Connection) -> Result<()> {
    conn.execute_batch("CREATE TABLE IF NOT EXISTS channel_settings(channel TEXT PRIMARY KEY, ceiling TEXT NOT NULL);")?;
    Ok(())
}

/// To format 6: an append-only ledger of outbound network destinations.
fn to_v6(conn: &Connection) -> Result<()> {
    conn.execute_batch(
        "CREATE TABLE IF NOT EXISTS egress_log(
            id INTEGER PRIMARY KEY,
            ts INTEGER NOT NULL,
            host TEXT NOT NULL,
            surface TEXT NOT NULL,
            agent TEXT NOT NULL DEFAULT '',
            session_id TEXT NOT NULL DEFAULT '',
            bytes INTEGER NOT NULL DEFAULT 0,
            decision TEXT NOT NULL,
            approval_id TEXT NOT NULL DEFAULT ''
        );
        CREATE TRIGGER IF NOT EXISTS egress_no_update BEFORE UPDATE ON egress_log BEGIN SELECT RAISE(ABORT, 'the egress log is append-only'); END;
        CREATE TRIGGER IF NOT EXISTS egress_no_delete BEFORE DELETE ON egress_log BEGIN SELECT RAISE(ABORT, 'the egress log is append-only'); END;",
    )?;
    Ok(())
}

/// To format 7: encrypt conversation text, approval text, and activity-log arguments already stored.
/// The hash chain stays on the plaintext. Existing plaintext rows are rewritten inside this step,
/// after the upgrade snapshot has been saved.
fn to_v7(conn: &Connection) -> Result<()> {
    let path: String = conn.query_row("SELECT file FROM pragma_database_list WHERE name='main'", [], |r| r.get(0)).unwrap_or_default();
    if path.is_empty() {
        return Ok(());
    }
    let Some(home) = std::path::Path::new(&path).parent() else { return Ok(()) };
    let key = crate::config::Config::database_key(home)?;
    conn.execute_batch("DROP TRIGGER IF EXISTS audit_no_update;")?;
    seal_column(conn, &key, "messages", "id", "json")?;
    for column in ["args", "summary", "detail", "result"] {
        seal_column(conn, &key, "approvals", "id", column)?;
    }
    seal_column(conn, &key, "audit", "id", "args")?;
    seal_column(conn, &key, "audit", "id", "result")?;
    conn.execute_batch(
        "CREATE TRIGGER IF NOT EXISTS audit_no_update BEFORE UPDATE ON audit BEGIN SELECT RAISE(ABORT, 'the activity log is append-only'); END;",
    )?;
    Ok(())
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

/// To format 12: who sent a mail row, and whether the owner's own receiving server saw it pass DMARC
/// (1 pass, 0 fail, NULL unknown). Smart triage reads both; other rows leave them NULL.
fn to_v12(conn: &Connection) -> Result<()> {
    for (column, ddl) in [("sender", "ALTER TABLE knowledge ADD COLUMN sender TEXT;"), ("dmarc_pass", "ALTER TABLE knowledge ADD COLUMN dmarc_pass INTEGER;")] {
        if !has_column(conn, "knowledge", column) {
            conn.execute_batch(ddl)?;
        }
    }
    conn.execute_batch("CREATE INDEX IF NOT EXISTS idx_knowledge_sender ON knowledge(sender, ts);")?;
    Ok(())
}

/// To format 13: the conversation a scheduled run wrote to (`job_runs.session_id`, NULL for runs made
/// before and after the conversation is deleted) and why an approval asked (`approvals.ask_reason`).
fn to_v13(conn: &Connection) -> Result<()> {
    if !has_column(conn, "job_runs", "session_id") {
        conn.execute_batch("ALTER TABLE job_runs ADD COLUMN session_id TEXT;")?;
    }
    if !has_column(conn, "approvals", "ask_reason") {
        conn.execute_batch("ALTER TABLE approvals ADD COLUMN ask_reason TEXT NOT NULL DEFAULT '';")?;
    }
    Ok(())
}

/// To format 14: durable organism runs, their feedback-loop iterations, and session handoff capsules.
/// A run outlives the daemon, sleep, and the conversation that was holding it. Handoff rows keep the
/// taint bit in their own column so a capsule cannot be reread as clean.
fn to_v14(conn: &Connection) -> Result<()> {
    conn.execute_batch(
        "CREATE TABLE IF NOT EXISTS persistent_runs(
           id TEXT PRIMARY KEY,
           status TEXT NOT NULL,
           session_id TEXT NOT NULL,
           tainted INTEGER NOT NULL DEFAULT 0,
           busy INTEGER NOT NULL DEFAULT 0,
           updated_at INTEGER NOT NULL,
           body TEXT NOT NULL);
         CREATE INDEX IF NOT EXISTS idx_persistent_runs_status ON persistent_runs(status, updated_at);
         CREATE TABLE IF NOT EXISTS feedback_iterations(
           id INTEGER PRIMARY KEY,
           run_id TEXT NOT NULL,
           session_id TEXT NOT NULL,
           n INTEGER NOT NULL,
           action TEXT NOT NULL,
           observation TEXT NOT NULL,
           verdict TEXT NOT NULL,
           retry_strategy TEXT NOT NULL DEFAULT '',
           detail TEXT NOT NULL DEFAULT '{}',
           created_at INTEGER NOT NULL);
         CREATE INDEX IF NOT EXISTS idx_feedback_run ON feedback_iterations(run_id, n);
         CREATE TABLE IF NOT EXISTS session_handoffs(
           id INTEGER PRIMARY KEY,
           run_id TEXT NOT NULL,
           from_session_id TEXT NOT NULL,
           to_session_id TEXT NOT NULL,
           generation INTEGER NOT NULL,
           reason TEXT NOT NULL,
           capsule TEXT NOT NULL,
           tainted INTEGER NOT NULL,
           taint_sources TEXT NOT NULL,
           created_at INTEGER NOT NULL,
           UNIQUE(run_id, generation));
         CREATE INDEX IF NOT EXISTS idx_handoff_run ON session_handoffs(run_id, generation);",
    )?;
    Ok(())
}

/// To format 15: the organism's limitation signals, evolution candidates, the references a candidate
/// was researched from, and the progress events the desktop watches. A research reference cannot be
/// stored as trusted: `research_tainted` is checked to 1.
fn to_v15(conn: &Connection) -> Result<()> {
    conn.execute_batch(
        "CREATE TABLE IF NOT EXISTS evolution_signals(
            id TEXT PRIMARY KEY,
            kind TEXT NOT NULL CHECK (kind IN ('Error','Limitation','MissingCapability','Performance','UserReported')),
            location TEXT NOT NULL,
            summary TEXT NOT NULL,
            context_hash TEXT NOT NULL,
            count INTEGER NOT NULL,
            first_seen INTEGER NOT NULL,
            last_seen INTEGER NOT NULL,
            version TEXT NOT NULL,
            \"commit\" TEXT NOT NULL,
            origin_tainted INTEGER NOT NULL CHECK (origin_tainted IN (0, 1))
         );
         CREATE INDEX IF NOT EXISTS idx_evolution_signals_key ON evolution_signals(kind, location, context_hash, version, \"commit\", origin_tainted);
         CREATE TABLE IF NOT EXISTS evolution_candidates(
            id TEXT PRIMARY KEY,
            signal_ids TEXT NOT NULL,
            title TEXT NOT NULL,
            diagnosis TEXT NOT NULL,
            proposed_plan TEXT NOT NULL,
            branch_name TEXT NOT NULL,
            diff_patch TEXT NOT NULL,
            files_touched TEXT NOT NULL,
            regression_test_summary TEXT NOT NULL,
            fence_verdict TEXT NOT NULL,
            status TEXT NOT NULL CHECK (status IN ('Proposed','Drafting','ReadyForReview','Accepted','Applying','Verifying','Applied','RolledBack','Rejected','Failed')),
            approval_nonce TEXT NOT NULL,
            approval_diff_hash TEXT NOT NULL,
            approval_expires_at INTEGER NOT NULL,
            created_at INTEGER NOT NULL,
            origin_tainted INTEGER NOT NULL CHECK (origin_tainted IN (0, 1)),
            research_tainted INTEGER NOT NULL CHECK (research_tainted IN (0, 1)),
            owner_requested INTEGER NOT NULL CHECK (owner_requested IN (0, 1)),
            verification_receipt TEXT NOT NULL DEFAULT '',
            rollback_reason TEXT NOT NULL DEFAULT '',
            commit_sha TEXT NOT NULL DEFAULT ''
         );
         CREATE TABLE IF NOT EXISTS evolution_references(
            id TEXT PRIMARY KEY,
            candidate_id TEXT NOT NULL,
            title TEXT NOT NULL,
            url TEXT NOT NULL,
            source_kind TEXT NOT NULL,
            summary TEXT NOT NULL,
            fetched_at INTEGER NOT NULL,
            research_tainted INTEGER NOT NULL CHECK (research_tainted = 1)
         );
         CREATE INDEX IF NOT EXISTS idx_evolution_references_candidate ON evolution_references(candidate_id);
         CREATE TABLE IF NOT EXISTS evolution_events(
            id INTEGER PRIMARY KEY,
            candidate_id TEXT NOT NULL,
            ts INTEGER NOT NULL,
            kind TEXT NOT NULL,
            message TEXT NOT NULL
         );
         CREATE INDEX IF NOT EXISTS idx_evolution_events_candidate ON evolution_events(candidate_id, id);",
    )?;
    Ok(())
}

fn seal_column(conn: &Connection, key: &str, table: &str, id_col: &str, column: &str) -> Result<()> {
    let sql = format!("SELECT {id_col}, {column} FROM {table} WHERE {column} IS NOT NULL AND {column} NOT LIKE 'enc1:%'");
    let rows: Vec<(i64, String)> = {
        let mut st = conn.prepare(&sql)?;
        let mapped = st.query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?;
        mapped.collect::<rusqlite::Result<_>>()?
    };
    let update = format!("UPDATE {table} SET {column}=? WHERE {id_col}=?");
    for (id, value) in rows {
        let Ok(sealed) = crate::fieldcrypt::seal(key, &value) else { continue };
        conn.execute(&update, params![sealed, id])?;
    }
    Ok(())
}

fn key_on(conn: &Connection) -> Option<String> {
    let path: String = conn.query_row("SELECT file FROM pragma_database_list WHERE name='main'", [], |r| r.get(0)).ok()?;
    if path.is_empty() {
        return None;
    }
    let home = std::path::Path::new(&path).parent()?;
    crate::config::Config::database_key(home).ok()
}

fn seal_on(conn: &Connection, text: &str) -> String {
    key_on(conn).and_then(|key| crate::fieldcrypt::seal(&key, text).ok()).unwrap_or_else(|| text.to_string())
}

fn is_loopback_host(host: &str) -> bool {
    let host = host.trim_matches(['[', ']']).trim();
    matches!(host, "localhost" | "127.0.0.1" | "::1" | "0.0.0.0" | "::")
}

/// Append one activity log entry. The read of the last hash and the append are one write
/// transaction, so another Heron process on the same database cannot chain from the same row in
/// between.
fn append_audit(db: &mut Connection, row: &AuditRow) -> Result<()> {
    let args = seal_on(db, row.args);
    let result = seal_on(db, row.result);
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
        score: None,
        matched: Vec::new(),
    })
}
const MEM_COLS: &str = "id, kind, content, tags, importance, created_at, updated_at, uses, source, confirmed";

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
    })
}
const SCHED_COLS: &str = "id, name, cron, prompt, enabled, next_run, last_run, last_result, allow, quiet, last_tokens, workflow";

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
        self.with_conn(|c| crate::journal::sql::prune(c, now_ts() - crate::journal::RETAIN_SECS))?;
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

    /// The writing connection. Reads that only look go through [`Store::read`] instead, so they do
    /// not queue behind this lock.
    fn db(&self) -> MutexGuard<'_, Connection> {
        self.pool.writer.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// A read-only connection. Callers do not block each other while a free reader remains, and a
    /// file database in WAL mode does not make them wait on [`Store::db`]. When the pool is empty
    /// (a private `:memory:` database), this is the writer.
    fn read(&self) -> MutexGuard<'_, Connection> {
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
    #[allow(dead_code)]
    pub(crate) fn with_conn<T>(&self, f: impl FnOnce(&mut Connection) -> Result<T>) -> Result<T> {
        f(&mut self.db())
    }

    // ---------- sessions ----------

    /// A new conversation. `origin` says where it came from: `user`, `telegram`, `schedule`,
    /// `automation`, `proactive`, or `talk` and `desk` for words heard at the desk.
    pub fn create_session(&self, title: &str, origin: &str) -> Result<String> {
        let id = uuid::Uuid::new_v4().simple().to_string()[..12].to_string();
        let now = now_ts();
        self.db().execute("INSERT INTO sessions(id, title, created_at, updated_at, origin) VALUES (?,?,?,?,?)", params![id, title, now, now, origin])?;
        Ok(id)
    }

    /// Where a conversation came from, or `None` for one that does not exist.
    pub fn session_origin(&self, id: &str) -> Option<String> {
        self.read().query_row("SELECT origin FROM sessions WHERE id=?", [id], |r| r.get(0)).optional().ok().flatten()
    }

    pub fn session_exists(&self, id: &str) -> bool {
        self.read().query_row("SELECT 1 FROM sessions WHERE id=?", [id], |_| Ok(())).optional().ok().flatten().is_some()
    }

    /// Resolve a full id or unique prefix.
    pub fn resolve_session(&self, prefix: &str) -> Result<String> {
        let db = self.read();
        let mut st = db.prepare("SELECT id FROM sessions WHERE id LIKE ? || '%' ORDER BY updated_at DESC LIMIT 2")?;
        let ids: Vec<String> = st.query_map([prefix], |r| r.get(0))?.collect::<rusqlite::Result<_>>()?;
        match ids.len() {
            0 => Err(anyhow!("no session matching '{prefix}'")),
            1 => Ok(ids[0].clone()),
            _ => Err(anyhow!("session prefix '{prefix}' is ambiguous")),
        }
    }

    /// Mark a conversation active now, as a new message would.
    pub fn touch_session(&self, session_id: &str) -> Result<()> {
        self.db().execute("UPDATE sessions SET updated_at=? WHERE id=?", params![now_ts(), session_id])?;
        Ok(())
    }

    pub fn append_message(&self, session_id: &str, msg: &Message) -> Result<()> {
        let now = now_ts();
        let db = self.db();
        db.execute("INSERT INTO messages(session_id, json, created_at) VALUES (?,?,?)", params![session_id, self.seal_text(&serde_json::to_string(msg)?), now])?;
        db.execute("UPDATE sessions SET updated_at=? WHERE id=?", params![now, session_id])?;
        Ok(())
    }

    pub fn load_messages(&self, session_id: &str) -> Result<Vec<Message>> {
        let db = self.read();
        let mut st = db.prepare("SELECT json FROM messages WHERE session_id=? ORDER BY id")?;
        let rows: Vec<String> = st.query_map([session_id], |r| r.get(0))?.collect::<rusqlite::Result<_>>()?;
        Ok(rows.iter().filter_map(|j| serde_json::from_str(&self.open_text(j)).ok()).collect())
    }

    /// Replace the whole transcript (used after compaction).
    pub fn replace_messages(&self, session_id: &str, msgs: &[Message]) -> Result<()> {
        let mut db = self.db();
        let tx = db.transaction()?;
        tx.execute("DELETE FROM messages WHERE session_id=?", [session_id])?;
        for m in msgs {
            tx.execute("INSERT INTO messages(session_id, json, created_at) VALUES (?,?,?)", params![session_id, self.seal_text(&serde_json::to_string(m)?), now_ts()])?;
        }
        tx.commit()?;
        Ok(())
    }

    /// The most recently changed conversations. Without `include_runs`, the filter is in the query,
    /// so the window holds only conversations the owner or a card started: sessions that a schedule
    /// or an automation made cannot push them out.
    pub fn list_sessions(&self, limit: usize, include_runs: bool) -> Result<Vec<SessionInfo>> {
        let db = self.read();
        let mut st = db.prepare(
            "SELECT s.id, s.title, s.created_at, s.updated_at, (SELECT COUNT(*) FROM messages m WHERE m.session_id=s.id), s.origin
             FROM sessions s WHERE (?2 = 1 OR s.origin NOT IN ('schedule', 'automation')) ORDER BY s.updated_at DESC LIMIT ?1",
        )?;
        let v = st
            .query_map(params![limit as i64, include_runs as i64], |r| Ok(SessionInfo { id: r.get(0)?, title: r.get(1)?, created_at: r.get(2)?, updated_at: r.get(3)?, messages: r.get(4)?, origin: r.get(5)? }))?
            .collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }

    /// Conversations that came from `origin`, most recently changed first, each with when it last
    /// changed.
    pub fn sessions_by_origin(&self, origin: &str) -> Result<Vec<(String, i64)>> {
        let db = self.read();
        let mut st = db.prepare("SELECT id, updated_at FROM sessions WHERE origin=? ORDER BY updated_at DESC, rowid DESC")?;
        let v = st.query_map([origin], |r| Ok((r.get(0)?, r.get(1)?)))?.collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }

    pub fn set_session_title(&self, id: &str, title: &str) -> Result<()> {
        self.db().execute("UPDATE sessions SET title=? WHERE id=?", params![title, id])?;
        Ok(())
    }

    pub fn session_title(&self, id: &str) -> String {
        self.read().query_row("SELECT title FROM sessions WHERE id=?", [id], |r| r.get(0)).unwrap_or_default()
    }

    pub fn set_session_summary(&self, id: &str, summary: &str) -> Result<()> {
        self.db().execute("UPDATE sessions SET summary=? WHERE id=?", params![summary, id])?;
        Ok(())
    }

    pub fn session_summary(&self, id: &str) -> Option<String> {
        self.read().query_row("SELECT summary FROM sessions WHERE id=?", [id], |r| r.get(0)).ok().flatten()
    }

    /// Sessions whose local summary contains `query`. `%` and `_` in the query are matched literally.
    /// The taint flag is the session's own mark.
    pub fn search_session_summaries(&self, query: &str, limit: usize) -> Result<Vec<(String, String, String, bool)>> {
        let pattern = like_contains(query);
        let db = self.read();
        let mut st = db.prepare(
            "SELECT s.id, s.title, COALESCE(s.summary,''), CASE WHEN k.v='1' THEN 1 ELSE 0 END
             FROM sessions s LEFT JOIN kv k ON k.k = 'tainted:' || s.id
             WHERE COALESCE(s.summary,'') LIKE ?1 ESCAPE '\\'
             ORDER BY s.updated_at DESC LIMIT ?2",
        )?;
        let v = st.query_map(params![pattern, limit as i64], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get::<_, i64>(3)? != 0)))?.collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }

    pub fn delete_session(&self, id: &str) -> Result<()> {
        let home = self.directory().map(std::path::Path::to_path_buf);
        {
            let mut db = self.db();
            let tx = db.transaction()?;
            Self::delete_session_in(&tx, id)?;
            tx.commit()?;
        }
        // Tool-output files live beside the database and end with the conversation.
        if let Some(home) = home {
            crate::context_arch::remove_session_outputs(&home, id);
        }
        Ok(())
    }

    /// Deletes conversations that last changed before `cutoff_unix` (seconds), except those in
    /// `keep`. Each goes through [`Store::delete_session`], so a deletion cleans up exactly as the
    /// user's own does. Archived ones are not exempt. The number deleted.
    pub fn expire_sessions(&self, cutoff_unix: i64, keep: &std::collections::HashSet<String>) -> Result<usize> {
        let old = self.sessions_older_than(cutoff_unix)?;
        let mut deleted = 0;
        for id in old.iter().filter(|id| !keep.contains(*id)) {
            self.delete_session(id)?;
            deleted += 1;
        }
        Ok(deleted)
    }

    /// Ids of conversations that last changed before `cutoff_unix` (seconds).
    pub fn sessions_older_than(&self, cutoff_unix: i64) -> Result<Vec<String>> {
        let db = self.read();
        let mut st = db.prepare("SELECT id FROM sessions WHERE updated_at < ?")?;
        let ids = st.query_map([cutoff_unix], |r| r.get(0))?.collect::<rusqlite::Result<_>>()?;
        Ok(ids)
    }

    /// Conversations with a request waiting for an answer, or approved and being carried out.
    pub fn sessions_with_open_approvals(&self) -> Result<std::collections::HashSet<String>> {
        let db = self.read();
        let mut st = db.prepare("SELECT DISTINCT session_id FROM approvals WHERE status IN ('new', 'running')")?;
        let ids = st.query_map([], |r| r.get(0))?.collect::<rusqlite::Result<_>>()?;
        Ok(ids)
    }

    fn delete_session_in(tx: &rusqlite::Transaction, id: &str) -> Result<()> {
        tx.execute("UPDATE job_runs SET session_id=NULL WHERE session_id=?", [id])?;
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
        for key in ["grants", "egress-gate:secret-read", "session_from", "script_only"] {
            tx.execute("DELETE FROM kv WHERE k=?", [format!("{key}:{id}")])?;
        }
        for table in ["approvals", "checkpoints", "suggestions"] {
            tx.execute(&format!("DELETE FROM {table} WHERE session_id=?"), [id])?;
        }
        Ok(())
    }

    /// Turns a conversation's pin or archive mark on or off. Kept in `kv`, so it needs no new column.
    pub fn set_session_flag(&self, id: &str, flag: SessionFlag, on: bool) -> Result<()> {
        if on { self.kv_set(&flag.key(id), "1") } else { self.kv_delete(&flag.key(id)) }
    }

    /// Every conversation id that has `flag` on.
    pub fn sessions_with_flag(&self, flag: SessionFlag) -> Result<std::collections::HashSet<String>> {
        let prefix = flag.key("");
        let db = self.read();
        let mut st = db.prepare("SELECT k FROM kv WHERE substr(k, 1, ?) = ?")?;
        let keys = st.query_map(params![prefix.len() as i64, prefix], |r| r.get::<_, String>(0))?.collect::<rusqlite::Result<Vec<_>>>()?;
        Ok(keys.into_iter().map(|k| k[prefix.len()..].to_string()).collect())
    }

    pub(crate) fn embed_generation(&self) -> u64 {
        self.embed_generation.load(Ordering::Relaxed)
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
            let sql = format!("SELECT id, embedder, confirmed, embedding FROM memories WHERE invalid_at IS NULL AND embedding IS NOT NULL AND id IN ({marks})");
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

    /// Decoded vectors from the last search with this filter and length, if nothing has been written since.
    pub(crate) fn cached_embeddings(&self, embedder: &str, confirmed: Option<bool>, dims: usize, generation: u64) -> Option<EmbeddingSnapshot> {
        let cache = self.embed_cache.lock().unwrap_or_else(|e| e.into_inner());
        let slot = cache.get(&Self::embed_key(embedder, confirmed, dims))?;
        if slot.generation == generation { Some(slot.rows.clone()) } else { None }
    }

    fn embed_key(embedder: &str, confirmed: Option<bool>, dims: usize) -> EmbedKey {
        EmbedKey { embedder: embedder.to_string(), confirmed: Self::confirmed_key(confirmed), dims }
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

    /// The user vouches for a fact that came from an outside source.
    pub fn confirm_memory(&self, id: i64) -> Result<bool> {
        let db = self.db();
        let changed = db.execute("UPDATE memories SET confirmed=1, importance=MAX(importance, 0.7) WHERE id=?", [id])? > 0;
        if changed {
            self.note_memory_ids(&db, &[id]);
        }
        Ok(changed)
    }

    /// Forgets a fact and every earlier version of it, so no text of it stays in the database.
    pub fn delete_memory(&self, id: i64) -> Result<bool> {
        let mut db = self.db();
        let tx = db.transaction()?;
        let mut st = tx.prepare("WITH RECURSIVE chain(id) AS (SELECT id FROM memories WHERE id=?1 UNION SELECT m.id FROM memories m JOIN chain c ON m.superseded_by=c.id) SELECT id FROM chain")?;
        let ids: Vec<i64> = st.query_map([id], |row| row.get(0))?.collect::<rusqlite::Result<_>>()?;
        drop(st);
        let changed = tx.execute(
            "WITH RECURSIVE chain(id) AS (SELECT id FROM memories WHERE id=?1 UNION SELECT m.id FROM memories m JOIN chain c ON m.superseded_by=c.id)
             DELETE FROM memories WHERE id IN (SELECT id FROM chain)",
            [id],
        )? > 0;
        tx.commit()?;
        if changed {
            self.note_memory_ids(&db, &ids);
        }
        Ok(changed)
    }

    pub fn get_memory(&self, id: i64) -> Result<Option<MemoryItem>> {
        Ok(self.read().query_row(&format!("SELECT {MEM_COLS} FROM memories WHERE id=? AND invalid_at IS NULL"), [id], row_to_memory).optional()?)
    }

    pub fn list_memories(&self, kind: Option<&str>, limit: usize) -> Result<Vec<MemoryItem>> {
        self.list_memories_filtered(kind, None, Some(limit))
    }

    pub(crate) fn list_memories_filtered(&self, kind: Option<&str>, confirmed: Option<bool>, limit: Option<usize>) -> Result<Vec<MemoryItem>> {
        let db = self.read();
        let sql = format!("SELECT {MEM_COLS} FROM memories WHERE invalid_at IS NULL AND (?1 IS NULL OR kind=?1) AND (?2 IS NULL OR confirmed=?2) ORDER BY importance DESC, updated_at DESC LIMIT ?3");
        let mut st = db.prepare(&sql)?;
        let v = st.query_map(params![kind, confirmed.map(i64::from), limit.map_or(-1, |n| n as i64)], row_to_memory)?.collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }

    /// The user's own (confirmed) facts of the given kinds, most important first across all of them.
    pub fn list_confirmed_memories(&self, kinds: &[&str], limit: usize) -> Result<Vec<MemoryItem>> {
        let db = self.read();
        let marks = vec!["?"; kinds.len()].join(",");
        let sql = format!("SELECT {MEM_COLS} FROM memories WHERE invalid_at IS NULL AND confirmed=1 AND kind IN ({marks}) ORDER BY importance DESC, updated_at DESC LIMIT {}", limit as i64);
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
        tx.commit()?;
        Ok(Some(removed))
    }

    pub fn set_task_owner(&self, id: i64, owner: &str) -> Result<bool> {
        Ok(self.db().execute("UPDATE tasks SET owner=? WHERE id=?", params![if owner == "heron" { "heron" } else { "user" }, id])? > 0)
    }

    // ---------- approvals parked for later ----------

    #[allow(clippy::too_many_arguments)]
    pub fn park_approval(&self, session_id: &str, tool: &str, args: &str, summary: &str, detail: &str, risk: &str, tainted: bool, origin: &str) -> Result<i64> {
        // The same request from the same piece of work is kept once. Compared after opening,
        // because the stored text is encrypted with a fresh nonce.
        if let Some(found) = self.pending_approvals().ok().and_then(|rows| rows.into_iter().find(|row| row.tool == tool && row.origin == origin && row.args == args)) {
            return Ok(found.id);
        }
        let db = self.db();
        db.execute(
            "INSERT INTO approvals(ts, session_id, tool, args, summary, detail, risk, tainted, origin) VALUES (?,?,?,?,?,?,?,?,?)",
            params![now_ts(), session_id, tool, self.seal_text(args), self.seal_text(summary), self.seal_text(detail), risk, tainted as i64, origin],
        )?;
        Ok(db.last_insert_rowid())
    }

    fn approval_rows(&self, sql: &str, args: &[&dyn rusqlite::ToSql]) -> Result<Vec<ParkedApproval>> {
        let db = self.read();
        let mut st = db.prepare(sql)?;
        let v = st
            .query_map(args, |r| {
                Ok(ParkedApproval {
                    id: r.get(0)?, ts: r.get(1)?, session_id: r.get(2)?, tool: r.get(3)?, args: r.get(4)?, summary: r.get(5)?, detail: r.get(6)?,
                    risk: r.get(7)?, tainted: r.get::<_, i64>(8)? != 0, origin: r.get(9)?, status: r.get(10)?, result: r.get(11)?,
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
            row
        }).collect())
    }

    pub fn pending_approvals(&self) -> Result<Vec<ParkedApproval>> {
        self.approval_rows("SELECT id, ts, session_id, tool, args, summary, detail, risk, tainted, origin, status, result FROM approvals WHERE status='new' ORDER BY id DESC LIMIT 50", &[])
    }

    /// Take a waiting request for execution. Exactly one caller gets `true`, however many ask at the
    /// same moment: the change from "new" to "running" is a single statement that only succeeds while
    /// the request is still new.
    pub fn claim_approval(&self, id: i64) -> Result<bool> {
        Ok(self.db().execute("UPDATE approvals SET status='running' WHERE id=? AND status='new'", [id])? == 1)
    }

    /// Requests that were being carried out when Heron last stopped. Whether they finished is not
    /// known, so they are neither repeated nor reported as done: the user is told and decides. The
    /// ones in `skip` are left `running`: another live process is carrying them out.
    pub fn recover_interrupted_approvals(&self, skip: &[i64]) -> Result<usize> {
        let holes = vec!["?"; skip.len()].join(",");
        let sql = format!(
            "UPDATE approvals SET status='unknown', result='Heron stopped while doing this, so it is not known whether it finished. Check before asking for it again.' WHERE status='running'{}",
            if skip.is_empty() { String::new() } else { format!(" AND id NOT IN ({holes})") }
        );
        Ok(self.db().execute(&sql, rusqlite::params_from_iter(skip))?)
    }

    /// Dismiss a waiting request. Like [`Store::claim_approval`], exactly one caller wins and only
    /// while the request is still new: one that is running or already answered is left as it is.
    pub fn dismiss_approval(&self, id: i64) -> Result<bool> {
        Ok(self.db().execute("UPDATE approvals SET status='dismissed' WHERE id=? AND status='new'", [id])? == 1)
    }

    /// Put a claimed request back to waiting, with `reason` in its result, when nothing ran.
    pub fn requeue_approval(&self, id: i64, reason: &str) -> Result<bool> {
        Ok(self.db().execute("UPDATE approvals SET status='new', result=? WHERE id=? AND status='running'", params![reason, id])? == 1)
    }

    pub fn get_approval(&self, id: i64) -> Option<ParkedApproval> {
        self.approval_rows("SELECT id, ts, session_id, tool, args, summary, detail, risk, tainted, origin, status, result FROM approvals WHERE id=?", &[&id]).ok()?.pop()
    }

    pub fn resolve_approval(&self, id: i64, status: &str, result: Option<&str>) -> Result<()> {
        let result = result.map(|text| self.seal_text(text));
        self.db().execute("UPDATE approvals SET status=?, result=? WHERE id=?", params![status, result, id])?;
        Ok(())
    }

    // ---------- schedules ----------

    /// A job that runs when something happens (a file changes, an email arrives) rather than at a time.
    pub fn add_trigger(&self, name: &str, trigger: &str, prompt: &str, allow: &str) -> Result<i64> {
        let db = self.db();
        db.execute("INSERT INTO schedules(name, cron, prompt, next_run, created_at, allow) VALUES (?,?,?,NULL,?,?)", params![name, trigger, prompt, now_ts(), allow])?;
        Ok(db.last_insert_rowid())
    }

    /// An event trigger saved in one insert, off, with its steps in place (see [`Store::add_automation_off`]).
    pub fn add_trigger_off(&self, name: &str, trigger: &str, prompt: &str, workflow_json: &str, allow: &str) -> Result<i64> {
        let db = self.db();
        db.execute("INSERT INTO schedules(name, cron, prompt, next_run, created_at, allow, workflow, enabled) VALUES (?,?,?,NULL,?,?,?,0)", params![name, trigger, prompt, now_ts(), allow, workflow_json])?;
        Ok(db.last_insert_rowid())
    }

    pub fn triggers(&self) -> Result<Vec<Schedule>> {
        let db = self.read();
        let mut st = db.prepare(&format!("SELECT {SCHED_COLS} FROM schedules WHERE enabled=1 AND cron LIKE '@%' ORDER BY id"))?;
        let v = st.query_map([], row_to_schedule)?.collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }

    /// An automation saved in one insert, off, with its steps in place. Made in two steps, a tick
    /// or a trigger could meet an enabled job with no steps, or one that is not yet off.
    pub fn add_automation_off(&self, name: &str, cron: &str, next_run: Option<i64>, workflow_json: &str, allow: &str) -> Result<i64> {
        let db = self.db();
        db.execute(
            "INSERT INTO schedules(name, cron, prompt, next_run, created_at, allow, workflow, enabled) VALUES (?,?,'automation',?,?,?,?,0)",
            params![name, cron, next_run, now_ts(), allow, workflow_json],
        )?;
        Ok(db.last_insert_rowid())
    }

    pub fn set_schedule_workflow(&self, id: i64, workflow_json: &str) -> Result<()> {
        self.db().execute("UPDATE schedules SET workflow=? WHERE id=?", params![workflow_json, id])?;
        Ok(())
    }

    pub fn set_schedule_allow(&self, id: i64, allow: &str) -> Result<bool> {
        Ok(self.db().execute("UPDATE schedules SET allow=? WHERE id=?", params![allow, id])? > 0)
    }

    pub fn get_schedule(&self, id: i64) -> Option<Schedule> {
        self.read().query_row(&format!("SELECT {SCHED_COLS} FROM schedules WHERE id=?"), [id], row_to_schedule).ok()
    }

    /// Keep the record of an automation run (the last 30 per automation).
    pub fn add_run(&self, schedule_id: i64, status: &str, tokens: u64, record_json: &str) -> Result<()> {
        let db = self.db();
        db.execute("INSERT INTO runs(schedule_id, ts, status, tokens, record) VALUES (?,?,?,?,?)", params![schedule_id, now_ts(), status, tokens as i64, record_json])?;
        db.execute("DELETE FROM runs WHERE schedule_id=?1 AND id NOT IN (SELECT id FROM runs WHERE schedule_id=?1 ORDER BY id DESC LIMIT 30)", [schedule_id])?;
        Ok(())
    }

    /// (when, status, tokens, record JSON), newest first.
    pub fn list_runs(&self, schedule_id: i64, limit: usize) -> Result<Vec<(i64, String, i64, String)>> {
        let db = self.read();
        let mut st = db.prepare("SELECT ts, status, tokens, record FROM runs WHERE schedule_id=? ORDER BY id DESC LIMIT ?")?;
        let v = st.query_map(params![schedule_id, limit as i64], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)))?.collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }

    pub fn set_schedule_quiet(&self, id: i64, quiet: bool) -> Result<()> {
        self.db().execute("UPDATE schedules SET quiet=? WHERE id=?", params![quiet as i64, id])?;
        Ok(())
    }

    /// Pause or resume a job without deleting it. A paused job is not due.
    /// Resume leaves its next time as it was, so an overdue job can run again. An imported recipe is
    /// the exception: it was never run by its owner yet, so one that sat off past its time waits for
    /// its next time instead of running the moment it is switched on.
    pub fn set_schedule_enabled(&self, id: i64, enabled: bool) -> Result<bool> {
        let db = self.db();
        if enabled {
            let row: Option<(String, Option<i64>, String)> = db.query_row("SELECT cron, next_run, workflow FROM schedules WHERE id=?", [id], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?))).optional()?;
            if let Some((cron, Some(due), workflow)) = row {
                let now = now_ts();
                if due <= now && crate::job_opts::JobOpts::from_stored(&workflow).imported {
                    if let Some(next) = crate::schedule::next_run(&cron, chrono::Local::now()) {
                        db.execute("UPDATE schedules SET next_run=? WHERE id=?", params![next, id])?;
                    }
                }
            }
        }
        Ok(db.execute("UPDATE schedules SET enabled=? WHERE id=?", params![enabled as i64, id])? > 0)
    }

    pub fn record_schedule_run(&self, id: i64, result: &str, tokens: u64) -> Result<()> {
        self.db().execute("UPDATE schedules SET last_result=?, last_tokens=?, last_run=? WHERE id=?", params![result, tokens as i64, now_ts(), id])?;
        Ok(())
    }

    pub fn knowledge_after(&self, source: &str, after_id: i64, limit: usize) -> Result<Vec<KnowledgeItem>> {
        self.knowledge_rows("SELECT id, source, ref, title, body, ts FROM knowledge WHERE source=?1 AND id>?2 ORDER BY id LIMIT ?3", &[&source, &after_id, &(limit as i64)])
    }

    pub fn max_knowledge_id(&self, source: &str) -> i64 {
        self.read().query_row("SELECT COALESCE(MAX(id),0) FROM knowledge WHERE source=?", [source], |r| r.get(0)).unwrap_or(0)
    }

    pub fn unconfirmed_memory_count(&self) -> i64 {
        self.read().query_row("SELECT COUNT(*) FROM memories WHERE confirmed=0 AND invalid_at IS NULL", [], |r| r.get(0)).unwrap_or(0)
    }


    pub fn add_schedule(&self, name: &str, cron: &str, prompt: &str, next_run: i64, allow: &str) -> Result<i64> {
        let db = self.db();
        db.execute("INSERT INTO schedules(name, cron, prompt, next_run, created_at, allow) VALUES (?,?,?,?,?,?)", params![name, cron, prompt, next_run, now_ts(), allow])?;
        Ok(db.last_insert_rowid())
    }

    pub fn list_schedules(&self) -> Result<Vec<Schedule>> {
        let db = self.read();
        let mut st = db.prepare(&format!("SELECT {SCHED_COLS} FROM schedules ORDER BY enabled DESC, next_run"))?;
        let v = st.query_map([], row_to_schedule)?.collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }

    pub fn due_schedules(&self, now: i64) -> Result<Vec<Schedule>> {
        let db = self.read();
        let mut st = db.prepare(&format!("SELECT {SCHED_COLS} FROM schedules WHERE enabled=1 AND next_run IS NOT NULL AND next_run<=? ORDER BY next_run"))?;
        let v = st.query_map([now], row_to_schedule)?.collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }

    /// Advance a schedule *before* running it so a crash can never cause a re-run loop.
    pub fn advance_schedule(&self, id: i64, next_run: Option<i64>) -> Result<()> {
        self.db().execute(
            "UPDATE schedules SET last_run=?, next_run=?, enabled=CASE WHEN ?2 IS NULL THEN 0 ELSE enabled END WHERE id=?",
            params![now_ts(), next_run, id],
        )?;
        Ok(())
    }

    /// Take a due job for running. In one transaction the schedule moves on to its next time and a
    /// "running" record is written, and only if the job is still due at the time that was seen. So
    /// two schedulers looking at the same moment cannot both run it, a crash cannot make it fire in a
    /// loop, and a run that is cut short leaves a record behind instead of vanishing.
    /// Returns the run's id, or None if someone else took the job first.
    pub fn claim_due_job(&self, job: &Schedule, next_run: Option<i64>) -> Result<Option<i64>> {
        let mut db = self.db();
        let tx = db.transaction()?;
        let taken = tx.execute(
            "UPDATE schedules SET last_run=?1, next_run=?2, enabled=CASE WHEN ?2 IS NULL THEN 0 ELSE enabled END WHERE id=?3 AND enabled=1 AND next_run IS ?4",
            params![now_ts(), next_run, job.id, job.next_run],
        )?;
        if taken != 1 {
            return Ok(None);
        }
        let id = Self::insert_job_run(&tx, job.id, &job.name, job.next_run.unwrap_or(0))?;
        tx.commit()?;
        Ok(Some(id))
    }

    fn insert_job_run(tx: &rusqlite::Transaction, schedule_id: i64, name: &str, due_at: i64) -> Result<i64> {
        tx.execute("INSERT INTO job_runs(schedule_id, name, due_at, started_at, status) VALUES (?,?,?,?,'running')", params![schedule_id, name, due_at, now_ts()])?;
        let id = tx.last_insert_rowid();
        // Keep the last 500 finished runs. A run still in progress is never removed, however old.
        tx.execute("DELETE FROM job_runs WHERE status != 'running' AND id NOT IN (SELECT id FROM job_runs WHERE status != 'running' ORDER BY id DESC LIMIT 500)", [])?;
        Ok(id)
    }

    /// A "running" record for a run nobody claimed ("Run now", a trigger, a hook), so that every
    /// scheduled run has a row to link its conversation to. Errors when the schedule is gone.
    pub fn start_job_run(&self, schedule_id: i64) -> Result<i64> {
        let mut db = self.db();
        let tx = db.transaction()?;
        let name: String = tx.query_row("SELECT name FROM schedules WHERE id=?", [schedule_id], |r| r.get(0))?;
        let id = Self::insert_job_run(&tx, schedule_id, &name, now_ts())?;
        tx.commit()?;
        Ok(id)
    }

    /// Records the conversation a run wrote to.
    pub fn link_job_run(&self, run_id: i64, session_id: &str) -> Result<()> {
        self.db().execute("UPDATE job_runs SET session_id=? WHERE id=?", params![session_id, run_id])?;
        Ok(())
    }

    /// One schedule's recent runs from `job_runs`, newest first: (started, finished, status, note, conversation).
    #[allow(clippy::type_complexity)]
    pub fn schedule_job_runs(&self, schedule_id: i64, limit: usize) -> Result<Vec<(i64, Option<i64>, String, String, Option<String>)>> {
        let db = self.read();
        let mut st = db.prepare(
            "SELECT j.started_at, j.finished_at, j.status, j.note, CASE WHEN s.id IS NULL THEN NULL ELSE j.session_id END
             FROM job_runs j LEFT JOIN sessions s ON s.id = j.session_id WHERE j.schedule_id=? ORDER BY j.id DESC LIMIT ?",
        )?;
        let v = st.query_map(params![schedule_id, limit as i64], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?)))?.collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }

    /// Jobs still marked running that started before `started_before` (unix seconds).
    pub fn running_jobs_started_before(&self, started_before: i64) -> Result<Vec<(i64, String)>> {
        let db = self.read();
        let mut st = db.prepare("SELECT id, name FROM job_runs WHERE status='running' AND started_at<? ORDER BY id")?;
        let v = st.query_map([started_before], |r| Ok((r.get(0)?, r.get(1)?)))?.collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }

    #[cfg(test)]
    pub fn backdate_job_run(&self, id: i64, started_at: i64) -> Result<()> {
        self.db().execute("UPDATE job_runs SET started_at=? WHERE id=?", params![started_at, id])?;
        Ok(())
    }

    pub fn finish_job_run(&self, run_id: i64, status: &str, note: &str) -> Result<()> {
        self.db().execute("UPDATE job_runs SET status=?, note=?, finished_at=? WHERE id=? AND status='running'", params![status, note, now_ts(), run_id])?;
        Ok(())
    }

    /// Runs that were under way when Heron last stopped. Whether they finished is not known, so they are
    /// marked that way and returned (schedule id, job name) for the user to be told. They are not repeated.
    pub fn recover_interrupted_jobs(&self, notice: &str) -> Result<Vec<(i64, String)>> {
        let mut db = self.db();
        // One transaction: a run is never marked without its notice being written, so stopping
        // half-way cannot leave an interrupted run that nobody is told about.
        let tx = db.transaction()?;
        let found: Vec<(i64, String)> = {
            let mut st = tx.prepare("SELECT schedule_id, name FROM job_runs WHERE status='running' ORDER BY id")?;
            let rows = st.query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?.collect::<rusqlite::Result<_>>()?;
            rows
        };
        let now = now_ts();
        tx.execute("UPDATE job_runs SET status='unknown', finished_at=?, note='Heron stopped while this was running' WHERE status='running'", [now])?;
        for (_, name) in &found {
            tx.execute("INSERT INTO inbox(ts, title, body) VALUES (?,?,?)", params![now, name, notice])?;
        }
        tx.commit()?;
        Ok(found)
    }

    /// Recent runs of scheduled jobs, newest first: (job name, due, started, finished, status, note).
    #[allow(clippy::type_complexity)]
    pub fn job_runs(&self, limit: usize) -> Result<Vec<(String, i64, i64, Option<i64>, String, String)>> {
        let db = self.read();
        let mut st = db.prepare("SELECT name, due_at, started_at, finished_at, status, note FROM job_runs ORDER BY id DESC LIMIT ?")?;
        let v = st.query_map([limit as i64], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?, r.get(5)?)))?.collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }

    pub fn set_schedule_result(&self, id: i64, result: &str) -> Result<()> {
        self.db().execute("UPDATE schedules SET last_result=? WHERE id=?", params![result, id])?;
        Ok(())
    }

    pub fn remove_schedule(&self, id: i64) -> Result<bool> {
        let mut db = self.db();
        let tx = db.transaction()?;
        tx.execute("DELETE FROM runs WHERE schedule_id=?", [id])?;
        let ready = tx.prepare("SELECT e.id FROM trigger_receipts r JOIN executions e ON e.id=r.execution_id WHERE r.trigger_id=? AND e.phase='ready'")?.query_map([id], |r| r.get::<_, String>(0))?.collect::<rusqlite::Result<Vec<_>>>()?;
        for execution in ready { self.cancel_execution_in(&tx, &execution)?; }
        tx.execute("DELETE FROM trigger_receipts WHERE trigger_id=?", [id])?;
        let removed = tx.execute("DELETE FROM schedules WHERE id=?", [id])? > 0;
        tx.commit()?;
        Ok(removed)
    }

    // ---------- inbox ----------

    pub fn add_inbox(&self, title: &str, body: &str) -> Result<()> {
        self.db().execute("INSERT INTO inbox(ts, title, body) VALUES (?,?,?)", params![now_ts(), title, body])?;
        Ok(())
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
        let ids = if ids.len() > 50 { &ids[..50] } else { ids };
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

    pub fn mark_inbox_read(&self) -> Result<()> {
        self.db().execute("UPDATE inbox SET read=1 WHERE read=0", [])?;
        Ok(())
    }

    // ---------- audit ----------

    /// Append to the activity log. The log is append-only (the database refuses changes and deletions)
    /// and every entry carries a hash of itself and the entry before it, so tampering can be detected.
    pub fn audit(&self, session_id: &str, tool: &str, args: &str, decision: &str, result: &str) {
        self.audit_row(&AuditRow { session_id, tool, args, decision, result, provider: "", cli_version: "", tainted: false });
    }

    /// Append one entry that also says which model acted. New entries use hash version 2, which
    /// covers `provider` and `cli_version` too. The chain read and the append happen under one lock.
    pub fn audit_row(&self, row: &AuditRow) {
        let mut db = self.db();
        // A write can be refused as busy at once, without waiting on busy_timeout, while another
        // Heron process is committing (Windows does this). SQLite's own wait is also five seconds,
        // so one refused attempt can use up a five-second budget and drop the row. The activity log
        // waits longer than that one attempt, so two Herons writing together do not leave a hole.
        let appended = crate::channel::retry_while_busy(std::time::Duration::from_secs(30), std::time::Instant::now, std::thread::sleep, || append_audit(&mut db, row));
        if let Err(err) = appended {
            eprintln!("heron: an activity log entry for {} could not be written: {err:#}", row.tool);
        }
    }

    /// Check the activity log's hash chain. Returns how many entries were checked and the id of the
    /// first entry that does not match (None = intact). Entries written before chaining existed are
    /// skipped. Each entry is checked with the formula of its own hash version: entries from before
    /// format 3 have none and use the first formula.
    pub fn verify_audit(&self) -> Result<(usize, Option<i64>)> {
        let chain = self.audit_chain()?;
        Ok((chain.entries, chain.broken_at))
    }

    /// The head of the activity log: how many entries checked and the last hash.
    /// `broken_at` is set when the chain does not match, and then `hash` is the last intact entry.
    pub fn audit_chain(&self) -> Result<AuditChain> {
        let db = self.read();
        let mut st = db.prepare("SELECT id, ts, session_id, tool, args, decision, result, provider, cli_version, hash_version, hash, tainted FROM audit ORDER BY id")?;
        type Row = (i64, i64, String, String, String, String, String, String, String, Option<i64>, Option<String>, i64);
        let rows = st.query_map([], |r| -> rusqlite::Result<Row> {
            Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?, r.get(5)?, r.get(6)?, r.get(7)?, r.get(8)?, r.get(9)?, r.get(10)?, r.get(11)?))
        })?;
        let (mut prev, mut checked) = (String::new(), 0usize);
        for row in rows {
            let (id, ts, session, tool, args, decision, result, provider, cli_version, version, hash, tainted) = row?;
            let args = self.open_text(&args);
            let result = self.open_text(&result);
            let Some(hash) = hash else { continue };
            if tainted != 0 && version.unwrap_or(1) < AUDIT_HASH_VERSION {
                // Entries from before version 3 were never marked, so a mark on one was added later.
                return Ok(AuditChain { entries: checked, hash: prev, broken_at: Some(id) });
            }
            let expected = match version {
                None => audit_hash(&prev, ts, &session, &tool, &args, &decision, &result),
                Some(v @ (2 | 3)) => {
                    let row = AuditRow { session_id: &session, tool: &tool, args: &args, decision: &decision, result: &result, provider: &provider, cli_version: &cli_version, tainted: tainted != 0 };
                    if v == 2 {
                        // Written before the mark was hashed: the formula ignores the column, as before.
                        audit_hash_v2(&prev, ts, &row)
                    } else {
                        audit_hash_v3(&prev, ts, &row)
                    }
                }
                Some(_) => return Ok(AuditChain { entries: checked, hash: prev, broken_at: Some(id) }),
            };
            if hash != expected {
                return Ok(AuditChain { entries: checked, hash: prev, broken_at: Some(id) });
            }
            prev = hash;
            checked += 1;
        }
        Ok(AuditChain { entries: checked, hash: prev, broken_at: None })
    }

    /// Append one outbound destination. The table refuses updates and deletes.
    pub fn record_egress(&self, note: &crate::egress::Note<'_>) -> Result<i64> {
        let host = note.host.trim();
        if host.is_empty() || is_loopback_host(host) {
            return Ok(0);
        }
        let decision = if note.allowed { "allowed" } else { "denied" };
        let db = self.db();
        db.execute(
            "INSERT INTO egress_log(ts, host, surface, agent, session_id, bytes, decision, approval_id) VALUES (?,?,?,?,?,?,?,?)",
            params![now_ts(), host, note.surface, note.agent, note.session_id, note.bytes.max(0), decision, note.approval_id],
        )?;
        Ok(db.last_insert_rowid())
    }

    pub fn egress_log(&self, limit: usize) -> Result<Vec<EgressEntry>> {
        let db = self.read();
        let mut st = db.prepare("SELECT id, ts, host, surface, agent, session_id, bytes, decision, approval_id FROM egress_log ORDER BY id DESC LIMIT ?")?;
        let v = st
            .query_map([limit as i64], |r| {
                Ok(EgressEntry {
                    id: r.get(0)?,
                    ts: r.get(1)?,
                    host: r.get(2)?,
                    surface: r.get(3)?,
                    agent: r.get(4)?,
                    session_id: r.get(5)?,
                    bytes: r.get(6)?,
                    decision: r.get(7)?,
                    approval_id: r.get(8)?,
                })
            })?
            .collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }

    pub fn audit_log(&self, limit: usize) -> Result<Vec<AuditEntry>> {
        let db = self.read();
        let mut st = db.prepare("SELECT ts, session_id, tool, args, decision, result, provider, cli_version, tainted FROM audit ORDER BY id DESC LIMIT ?")?;
        let v = st
            .query_map([limit as i64], |r| {
                Ok(AuditEntry { ts: r.get(0)?, session_id: r.get(1)?, tool: r.get(2)?, args: r.get(3)?, decision: r.get(4)?, result: r.get(5)?, provider: r.get(6)?, cli_version: r.get(7)?, tainted: r.get::<_, i64>(8)? != 0 })
            })?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        Ok(v.into_iter().map(|mut entry| {
            entry.args = self.open_text(&entry.args);
            entry.result = self.open_text(&entry.result);
            entry
        }).collect())
    }

    fn text_key(&self) -> Option<String> {
        let path = self.path.as_ref()?;
        let home = path.parent()?;
        crate::config::Config::database_key(home).ok()
    }

    fn seal_text(&self, text: &str) -> String {
        self.text_key().and_then(|key| crate::fieldcrypt::seal(&key, text).ok()).unwrap_or_else(|| text.to_string())
    }

    fn open_text(&self, text: &str) -> String {
        self.text_key().map(|key| crate::fieldcrypt::open(&key, text)).unwrap_or_else(|| text.to_string())
    }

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
        self.db().execute("INSERT OR IGNORE INTO observations(ts, kind, subject, bucket) VALUES (?,?,?,?)", params![ts, kind, subject, ts / 1800]).map(|n| n > 0).unwrap_or(false)
    }

    /// (ts, kind, subject), newest first.
    pub fn observations_since(&self, since: i64, limit: usize) -> Result<Vec<(i64, String, String)>> {
        let db = self.read();
        let mut st = db.prepare("SELECT ts, kind, subject FROM observations WHERE ts>=? ORDER BY ts DESC LIMIT ?")?;
        let v = st.query_map(params![since, limit as i64], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))?.collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }

    pub fn clear_observations(&self) -> Result<usize> {
        Ok(self.db().execute("DELETE FROM observations", [])?)
    }

    /// Keep the journal bounded: drop anything older than `keep_secs`.
    pub fn prune_observations(&self, keep_secs: i64) {
        let _ = self.db().execute("DELETE FROM observations WHERE ts<?", [now_ts() - keep_secs]);
    }

    pub fn memories_by_source(&self, source: &str, limit: usize) -> Result<Vec<MemoryItem>> {
        let db = self.read();
        let mut st = db.prepare(&format!("SELECT {MEM_COLS} FROM memories WHERE source=? AND invalid_at IS NULL ORDER BY updated_at DESC LIMIT ?"))?;
        let v = st.query_map(params![source, limit as i64], row_to_memory)?.collect::<rusqlite::Result<_>>()?;
        Ok(v)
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
                db.execute("INSERT INTO knowledge(source, ref, title, body, ts) VALUES (?,?,?,?,?)", params![source, reference, title, body, ts])?;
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

    /// Atomically replace a bounded provider snapshot. Unchanged records keep
    /// their digested marker; changed content is eligible for learning again.
    /// A failed transaction never removes the previously indexed snapshot.
    pub fn replace_knowledge_snapshot(&self, source: &str, records: &[(String, String, String, i64)]) -> Result<()> {
        let mut db = self.db();
        let tx = db.transaction()?;
        for (reference, title, body, ts) in records {
            tx.execute(
                "INSERT INTO knowledge(source,ref,title,body,ts,digested)
                 VALUES (?1,?2,?3,?4,?5,0)
                 ON CONFLICT(source,ref) DO UPDATE SET
                   ts=excluded.ts,
                   digested=CASE WHEN knowledge.title=excluded.title
                     AND knowledge.body=excluded.body THEN knowledge.digested ELSE 0 END,
                   title=excluded.title, body=excluded.body",
                params![source, reference, title, body, ts],
            )?;
        }
        if records.is_empty() {
            tx.execute("DELETE FROM knowledge WHERE source=?1", [source])?;
        } else {
            let args: Vec<&dyn rusqlite::ToSql> = std::iter::once(&source as &dyn rusqlite::ToSql)
                .chain(records.iter().map(|row| &row.0 as &dyn rusqlite::ToSql)).collect();
            let marks = vec!["?"; records.len()].join(",");
            tx.execute(
                &format!("DELETE FROM knowledge WHERE source=? AND ref NOT IN ({marks})"),
                rusqlite::params_from_iter(args),
            )?;
        }
        tx.commit()?;
        Ok(())
    }

    fn knowledge_rows(&self, sql: &str, args: &[&dyn rusqlite::ToSql]) -> Result<Vec<KnowledgeItem>> {
        let db = self.read();
        let mut st = db.prepare(sql)?;
        let v = st
            .query_map(args, |r| Ok(KnowledgeItem { id: r.get(0)?, source: r.get(1)?, reference: r.get(2)?, title: r.get(3)?, body: r.get(4)?, ts: r.get(5)? }))?
            .collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }

    pub fn search_knowledge(&self, match_expr: &str, source: Option<&str>, limit: usize) -> Result<Vec<KnowledgeItem>> {
        self.knowledge_rows(
            "SELECT k.id, k.source, k.ref, k.title, k.body, k.ts FROM knowledge_fts f JOIN knowledge k ON k.id=f.rowid
             WHERE knowledge_fts MATCH ?1 AND (?2 IS NULL OR k.source=?2) ORDER BY bm25(knowledge_fts) LIMIT ?3",
            &[&match_expr, &source, &(limit as i64)],
        )
    }

    /// As `search_knowledge`, over several sources in one ranked query, so the best matches win
    /// across all of them rather than the newest from each.
    pub fn search_knowledge_in(&self, match_expr: &str, sources: &[&str], limit: usize) -> Result<Vec<KnowledgeItem>> {
        let marks = vec!["?"; sources.len()].join(",");
        let sql = format!(
            "SELECT k.id, k.source, k.ref, k.title, k.body, k.ts FROM knowledge_fts f JOIN knowledge k ON k.id=f.rowid
             WHERE knowledge_fts MATCH ? AND k.source IN ({marks}) ORDER BY bm25(knowledge_fts) LIMIT ?"
        );
        let limit = limit as i64;
        let mut args: Vec<&dyn rusqlite::ToSql> = vec![&match_expr];
        args.extend(sources.iter().map(|s| s as &dyn rusqlite::ToSql));
        args.push(&limit);
        self.knowledge_rows(&sql, &args)
    }

    /// Items of a source, newest first. `undigested_only` = not yet learned from.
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

    pub fn knowledge_count(&self, source: &str) -> i64 {
        self.read().query_row("SELECT COUNT(*) FROM knowledge WHERE source=?", [source], |r| r.get(0)).unwrap_or(0)
    }

    /// Items in a source family: the bare `base`, or `base:` followed by an account ID. Not a `LIKE`
    /// pattern, because `_` in `google_email` is a `LIKE` wildcard.
    pub fn knowledge_count_family(&self, base: &str) -> i64 {
        self.read().query_row(&format!("SELECT COUNT(*) FROM knowledge WHERE {}", family_match("source", "?1")), [base], |r| r.get(0)).unwrap_or(0)
    }

    /// As `search_knowledge_in`, over every source in the given families, in one ranked query.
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

    pub fn clear_knowledge(&self, source: &str) -> Result<usize> {
        Ok(self.db().execute("DELETE FROM knowledge WHERE source=?", [source])?)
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
        tx.commit()?;
        let mut touched: Vec<i64> = next.into_keys().collect();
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

    // ---------- suggestions (proactive work) ----------

    pub fn add_suggestion(&self, title: &str, why: &str, prompt: &str) -> Result<i64> {
        let db = self.db();
        db.execute("INSERT INTO suggestions(ts, title, why, prompt) VALUES (?,?,?,?)", params![now_ts(), title, why, prompt])?;
        Ok(db.last_insert_rowid())
    }

    /// Newest first. `open_only` keeps what still deserves the user's attention.
    pub fn list_suggestions(&self, open_only: bool, limit: usize) -> Result<Vec<Suggestion>> {
        let db = self.read();
        let mut st = db.prepare(
            "SELECT id, ts, title, why, prompt, status, result, session_id FROM suggestions
             WHERE kind='legacy' AND (?1=0 OR status IN ('new','prepared','done','failed')) ORDER BY id DESC LIMIT ?2",
        )?;
        let v = st
            .query_map(params![open_only as i64, limit as i64], |r| {
                Ok(Suggestion { id: r.get(0)?, ts: r.get(1)?, title: r.get(2)?, why: r.get(3)?, prompt: r.get(4)?, status: r.get(5)?, result: r.get(6)?, session_id: r.get(7)? })
            })?
            .collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }

    pub fn update_suggestion(&self, id: i64, status: &str, result: Option<&str>, session_id: Option<&str>) -> Result<bool> {
        let n = self.db().execute(
            "UPDATE suggestions SET status=?2, result=COALESCE(?3,result), session_id=COALESCE(?4,session_id) WHERE id=?1",
            params![id, status, result, session_id],
        )?;
        Ok(n > 0)
    }

    pub fn get_suggestion(&self, id: i64) -> Option<Suggestion> {
        self.read()
            .query_row("SELECT id, ts, title, why, prompt, status, result, session_id FROM suggestions WHERE id=?", [id], |r| {
                Ok(Suggestion { id: r.get(0)?, ts: r.get(1)?, title: r.get(2)?, why: r.get(3)?, prompt: r.get(4)?, status: r.get(5)?, result: r.get(6)?, session_id: r.get(7)? })
            })
            .ok()
    }

    // ---------- suggestion cards (docs/designs/heron-proactive-onboarding.md) ----------

    /// Save a card the proposer made and validation kept. `prompt` is Heron's fixed template for the
    /// run, built by code from the evidence rows, never text the model wrote.
    pub fn add_card(&self, card: &NewCard) -> Result<i64> {
        let db = self.db();
        db.execute(
            "INSERT INTO suggestions(ts, title, why, prompt, kind, class, evidence, params, expires_at, origin) VALUES (?,?,?,?,?,?,?,?,?,'proactive')",
            params![now_ts(), card.title, card.why, card.prompt, card.kind, card.class, card.evidence.to_string(), card.params.to_string(), card.expires_at],
        )?;
        Ok(db.last_insert_rowid())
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

    /// Cards newest first. `open_only` keeps the ones still waiting for an answer.
    pub fn list_cards(&self, open_only: bool, limit: usize) -> Result<Vec<Card>> {
        self.card_rows(
            &format!("SELECT {} FROM suggestions WHERE kind!='legacy' AND (?1=0 OR status='new') ORDER BY id DESC LIMIT ?2", Self::CARD_COLUMNS),
            &[&(open_only as i64), &(limit as i64)],
        )
    }

    /// Cards made at or after `since`, newest first (for the daily cap and the 14-day card key check).
    pub fn cards_since(&self, since: i64) -> Result<Vec<Card>> {
        self.card_rows(&format!("SELECT {} FROM suggestions WHERE kind!='legacy' AND ts>=?1 ORDER BY id DESC", Self::CARD_COLUMNS), &[&since])
    }

    /// A card by id. None for a legacy suggestion, which keeps its old routes.
    pub fn get_card(&self, id: i64) -> Option<Card> {
        self.card_rows(&format!("SELECT {} FROM suggestions WHERE kind!='legacy' AND id=?1", Self::CARD_COLUMNS), &[&id]).ok()?.into_iter().next()
    }

    /// Record the owner's answer. The session is kept once set.
    pub fn answer_card(&self, id: i64, status: &str, reason: Option<&str>, session_id: Option<&str>) -> Result<bool> {
        let n = self.db().execute(
            "UPDATE suggestions SET status=?2, reason=COALESCE(?3,reason), session_id=COALESCE(?4,session_id), answered_at=?5 WHERE id=?1 AND kind!='legacy'",
            params![id, status, reason, session_id, now_ts()],
        )?;
        Ok(n > 0)
    }

    /// Open cards whose time has passed become `expired`. Returns how many.
    pub fn expire_cards(&self, now: i64) -> Result<usize> {
        Ok(self.db().execute("UPDATE suggestions SET status='expired' WHERE kind!='legacy' AND status='new' AND expires_at IS NOT NULL AND expires_at<=?1", [now])?)
    }

    /// The owner's latest answers to cards, newest first: (kind, approved). Only answers that say
    /// something about usefulness count: approved is yes; "not useful" and "don't suggest" are no.
    pub fn card_answers(&self, limit: usize) -> Result<Vec<(String, bool)>> {
        let db = self.read();
        let mut st = db.prepare(
            "SELECT kind, status FROM suggestions WHERE kind!='legacy' AND (status='approved' OR (status='dismissed' AND reason IN ('not_useful','never')))
             ORDER BY COALESCE(answered_at, ts) DESC, id DESC LIMIT ?1",
        )?;
        let v = st.query_map([limit as i64], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)? == "approved")))?.collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }

    /// The owner's "don't suggest this again" rules, oldest first.
    pub fn suggestion_rules(&self) -> Result<Vec<SuggestionRule>> {
        let db = self.read();
        let mut st = db.prepare("SELECT id, kind, source, key, label, origin, created_at FROM suggestion_rules ORDER BY id")?;
        let v = st
            .query_map([], |r| Ok(SuggestionRule { id: r.get(0)?, kind: r.get(1)?, source: r.get(2)?, key: r.get(3)?, label: r.get(4)?, origin: r.get(5)?, created_at: r.get(6)? }))?
            .collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }

    /// Add a rule, or return the id of the same rule already saved.
    pub fn add_suggestion_rule(&self, kind: &str, source: &str, key: &str, label: &str, origin: &str) -> Result<i64> {
        let db = self.db();
        db.execute(
            "INSERT OR IGNORE INTO suggestion_rules(kind, source, key, label, origin, created_at) VALUES (?,?,?,?,?,?)",
            params![kind, source, key, label, origin, now_ts()],
        )?;
        Ok(db.query_row("SELECT id FROM suggestion_rules WHERE kind=? AND source=? AND key=?", params![kind, source, key], |r| r.get(0))?)
    }

    pub fn delete_suggestion_rule(&self, id: i64) -> Result<bool> {
        Ok(self.db().execute("DELETE FROM suggestion_rules WHERE id=?", [id])? > 0)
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

    /// The conversation the user last said something in (empty ones, opened and closed, do not count).
    pub fn last_conversation(&self) -> Option<String> {
        self.read().query_row("SELECT s.id FROM sessions s WHERE EXISTS (SELECT 1 FROM messages m WHERE m.session_id=s.id) ORDER BY s.updated_at DESC LIMIT 1", [], |r| r.get(0)).ok()
    }

    /// Files Heron itself changed since `since` (absolute paths).
    pub fn checkpoint_paths_since(&self, since: i64) -> Vec<String> {
        let db = self.read();
        let Ok(mut st) = db.prepare("SELECT DISTINCT path FROM checkpoints WHERE ts>=?") else { return vec![] };
        st.query_map([since], |r| r.get(0)).map(|rows| rows.flatten().collect()).unwrap_or_default()
    }

    // ---------- token usage ----------

    /// Add one model call to the record for that day and model.
    pub fn record_usage(&self, day: &str, model: &str, prompt: u64, completion: u64) -> Result<()> {
        self.db().execute(
            "INSERT INTO usage(day, model, prompt, completion, calls) VALUES (?1,?2,?3,?4,1)
             ON CONFLICT(day, model) DO UPDATE SET prompt=prompt+?3, completion=completion+?4, calls=calls+1",
            params![day, model, prompt as i64, completion as i64],
        )?;
        Ok(())
    }

    /// Total tokens per day from `since` (YYYY-MM-DD) on, oldest first.
    pub fn usage_per_day(&self, since: &str) -> Result<Vec<(String, u64)>> {
        let db = self.read();
        let mut st = db.prepare("SELECT day, SUM(prompt + completion) FROM usage WHERE day>=? GROUP BY day ORDER BY day")?;
        let v = st.query_map([since], |r| Ok((r.get::<_, String>(0)?, r.get::<_, i64>(1)? as u64)))?.collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }

    /// Per model from `since` on: (model, tokens in, tokens out, calls), heaviest first.
    pub fn usage_per_model(&self, since: &str) -> Result<Vec<(String, u64, u64, u64)>> {
        let db = self.read();
        let mut st = db.prepare("SELECT model, SUM(prompt), SUM(completion), SUM(calls) FROM usage WHERE day>=? GROUP BY model ORDER BY SUM(prompt + completion) DESC")?;
        let v = st.query_map([since], |r| Ok((r.get::<_, String>(0)?, r.get::<_, i64>(1)? as u64, r.get::<_, i64>(2)? as u64, r.get::<_, i64>(3)? as u64)))?.collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }

    // ---------- kv ----------

    pub fn kv_get(&self, k: &str) -> Option<String> {
        self.read().query_row("SELECT v FROM kv WHERE k=?", [k], |r| r.get(0)).ok()
    }

    /// [`Store::kv_get`], where a database that cannot be read is an error, not "no value".
    pub fn kv_read(&self, k: &str) -> Result<Option<String>> {
        Ok(self.read().query_row("SELECT v FROM kv WHERE k=?", [k], |r| r.get(0)).optional()?)
    }

    pub fn kv_set(&self, k: &str, v: &str) -> Result<()> {
        self.db().execute("INSERT INTO kv(k,v) VALUES (?,?) ON CONFLICT(k) DO UPDATE SET v=excluded.v", params![k, v])?;
        Ok(())
    }

    /// The stored ceiling for `channel`, if one was saved. Missing means the caller uses ask.
    pub fn channel_ceiling(&self, channel: &str) -> Result<Option<String>> {
        Ok(self.read().query_row("SELECT ceiling FROM channel_settings WHERE channel=?", [channel], |r| r.get(0)).optional()?)
    }

    pub fn set_channel_ceiling(&self, channel: &str, ceiling: &str) -> Result<()> {
        self.db().execute(
            "INSERT INTO channel_settings(channel, ceiling) VALUES (?,?) ON CONFLICT(channel) DO UPDATE SET ceiling=excluded.ceiling",
            params![channel, ceiling],
        )?;
        Ok(())
    }

    /// Remove `k`, so it reads as no value at all.
    pub fn kv_delete(&self, k: &str) -> Result<()> {
        self.db().execute("DELETE FROM kv WHERE k=?", [k])?;
        Ok(())
    }

    /// Conversation grants, as `(session id, rule)`. A damaged entry is skipped so the rest still show.
    pub fn session_grants(&self) -> Result<Vec<(String, String)>> {
        let db = self.read();
        let mut st = db.prepare("SELECT k, v FROM kv WHERE substr(k, 1, 7) = 'grants:' ORDER BY k")?;
        let rows = st
            .query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)))?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        let mut out = Vec::new();
        for (key, value) in rows {
            let Some(session_id) = key.strip_prefix("grants:") else { continue };
            if !session_grant_id_ok(session_id) {
                continue;
            }
            let Ok(rules) = serde_json::from_str::<Vec<String>>(&value) else { continue };
            for rule in rules {
                if grant_rule_ok(&rule) {
                    out.push((session_id.to_string(), rule));
                }
            }
        }
        Ok(out)
    }

    /// Drop one conversation grant. False when that conversation does not have it.
    pub fn revoke_session_grant(&self, session_id: &str, rule: &str) -> Result<bool> {
        if !session_grant_id_ok(session_id) || !grant_rule_ok(rule) {
            anyhow::bail!("That conversation permission could not be read.");
        }
        let key = format!("grants:{session_id}");
        let Some(raw) = self.kv_read(&key)? else { return Ok(false) };
        let Ok(mut rules) = serde_json::from_str::<Vec<String>>(&raw) else { return Ok(false) };
        let before = rules.len();
        rules.retain(|existing| existing != rule);
        if rules.len() == before {
            return Ok(false);
        }
        if rules.is_empty() {
            self.kv_delete(&key)?;
        } else {
            self.kv_set(&key, &serde_json::to_string(&rules)?)?;
        }
        Ok(true)
    }

    /// Read a value and write what `change` makes of it, holding the database's write lock from the
    /// read to the write, so another program on the same database cannot write in between. Returns
    /// what was written.
    pub fn kv_update(&self, k: &str, change: impl FnOnce(Option<String>) -> String) -> Result<String> {
        let mut db = self.db();
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        let old: Option<String> = tx.query_row("SELECT v FROM kv WHERE k=?", [k], |r| r.get(0)).optional()?;
        let new = change(old);
        tx.execute("INSERT INTO kv(k,v) VALUES (?,?) ON CONFLICT(k) DO UPDATE SET v=excluded.v", params![k, new])?;
        tx.commit()?;
        Ok(new)
    }

    /// Apply related state changes atomically so recovery cannot observe a
    /// partially updated ownership or revocation state.
    pub fn kv_set_many(&self, values: &[(&str, &str)]) -> Result<()> {
        let mut db = self.db();
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        for (key, value) in values {
            tx.execute(
                "INSERT INTO kv(k,v) VALUES (?,?) ON CONFLICT(k) DO UPDATE SET v=excluded.v",
                params![key, value],
            )?;
        }
        tx.commit()?;
        Ok(())
    }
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
        let found = s.recover_interrupted_jobs("it is not known whether it finished").unwrap();
        assert_eq!(found, vec![(slow, "slow job".to_string())]);
        let notices: Vec<_> = s.inbox(true, 10).unwrap().into_iter().filter(|m| m.title == "slow job").collect();
        assert_eq!(notices.len(), 1);
        assert!(notices[0].body.contains("not known whether it finished"));
        // Starting again finds nothing new and says nothing twice.
        assert!(s.recover_interrupted_jobs("x").unwrap().is_empty());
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
mod upgrade_tests {
    use super::*;

    const RELEASED: &str = include_str!("../tests/fixtures/schema-v0.1.0.sql");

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
        assert_eq!((SCHEMA_VERSION, fingerprint.as_str()), (15, "a69e518e73316e26"), "the schema is now:\n{text}");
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
        store.set_memory_embedding(a, &rewritten, "hash-v1").unwrap();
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
}

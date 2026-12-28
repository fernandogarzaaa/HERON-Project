//! Schema steps. Format 19 is the current database. Old steps are never edited.

use super::*;

/// The data format this build reads and writes, kept in the database file as `PRAGMA user_version`.
/// It is the number of upgrade steps in [`STEPS`]. To change the schema: add a step, never edit an
/// old one. A test (`the_schema_cannot_change_without_a_new_version`) fails until both are done.
pub const SCHEMA_VERSION: i64 = STEPS.len() as i64;

pub(super) type Step = fn(&Connection) -> Result<()>;

/// One entry per data format, in order. Step N takes a database from format N-1 to format N.
pub(super) const STEPS: &[Step] = &[to_v1, to_v2, to_v3, to_v4, to_v5, to_v6, to_v7, to_v8, to_v9, to_v10, super::intelligence::migrate, to_v12, to_v13, super::organism::to_v14, super::evolution::to_v15, super::finished::to_v16, to_v17, super::artifacts::migrate, super::self_evolution::to_v19, to_v20, to_v21];

/// Format 1: what Heron 0.1.0 shipped.
pub(super) const SCHEMA_V1: &str = r#"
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
pub(super) const PRAGMAS: &str = "PRAGMA journal_mode=WAL; PRAGMA foreign_keys=ON;";

/// How many copies made before upgrades are kept. Copies made by hand or before a restore are never removed.
pub(super) const KEEP_UPGRADE_SNAPSHOTS: usize = 3;

/// How long an upgrade waits for an older Heron that still holds this home. The Mac app asks its previous core
/// to exit before it starts a new one, so this only covers a core the app did not start (a terminal `heron serve`,
/// or an older app).
pub(super) const OLDER_HERON_WAIT: std::time::Duration = std::time::Duration::from_secs(30);

pub(super) fn user_version(conn: &Connection) -> Result<i64> {
    Ok(conn.query_row("PRAGMA user_version", [], |r| r.get(0))?)
}

/// Is this a database Heron has used before (as opposed to a new, empty file)?
pub(super) fn has_data(conn: &Connection) -> Result<bool> {
    Ok(conn.query_row("SELECT count(*) FROM sqlite_master WHERE type='table' AND name='sessions'", [], |r| r.get::<_, i64>(0))? > 0)
}

pub(super) fn has_column(conn: &Connection, table: &str, column: &str) -> bool {
    conn.prepare(&format!("SELECT {column} FROM {table} LIMIT 0")).is_ok()
}

/// Physical damage: broken pages or indexes. A database with any is not upgraded, copied or restored from.
pub(super) fn damage(conn: &Connection) -> Result<Vec<String>> {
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
pub(super) fn integrity_problems(conn: &Connection) -> Result<Vec<String>> {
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

/// Bring a database up to the latest format, as one transaction: every step that is still owed runs,
/// the version is recorded, and only then is anything kept. If a step fails, nothing is.
/// The version is read again inside the transaction, so two programs starting at once cannot both upgrade.
pub(super) fn migrate(conn: &mut Connection, steps: &[Step]) -> Result<()> {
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
pub(super) fn to_v1(conn: &Connection) -> Result<()> {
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
pub(super) fn to_v2(conn: &Connection) -> Result<()> {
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
pub(super) fn to_v3(conn: &Connection) -> Result<()> {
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
pub(super) fn to_v8(conn: &Connection) -> Result<()> {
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
pub(super) fn to_v9(conn: &Connection) -> Result<()> {
    if !has_column(conn, "audit", "tainted") {
        conn.execute_batch("ALTER TABLE audit ADD COLUMN tainted INTEGER NOT NULL DEFAULT 0;")?;
    }
    Ok(())
}

/// To format 10: the history of Heron's character and tone (`persona_versions`), one row per
/// change, never updated (docs/designs/heron-animated-personas.md §5.3). A new table only.
pub(super) fn to_v10(conn: &Connection) -> Result<()> {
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
pub(super) fn to_v4(conn: &Connection) -> Result<()> {
    crate::journal::sql::step(conn)
}

/// To format 5: a ceiling per channel. Empty means the default, ask. Yolo is not stored.
pub(super) fn to_v5(conn: &Connection) -> Result<()> {
    conn.execute_batch("CREATE TABLE IF NOT EXISTS channel_settings(channel TEXT PRIMARY KEY, ceiling TEXT NOT NULL);")?;
    Ok(())
}

/// To format 6: an append-only ledger of outbound network destinations.
pub(super) fn to_v6(conn: &Connection) -> Result<()> {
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
pub(super) fn to_v7(conn: &Connection) -> Result<()> {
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

/// To format 12: who sent a mail row, and whether the owner's own receiving server saw it pass DMARC
/// (1 pass, 0 fail, NULL unknown). Smart triage reads both; other rows leave them NULL.
pub(super) fn to_v12(conn: &Connection) -> Result<()> {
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
pub(super) fn to_v13(conn: &Connection) -> Result<()> {
    if !has_column(conn, "job_runs", "session_id") {
        conn.execute_batch("ALTER TABLE job_runs ADD COLUMN session_id TEXT;")?;
    }
    if !has_column(conn, "approvals", "ask_reason") {
        conn.execute_batch("ALTER TABLE approvals ADD COLUMN ask_reason TEXT NOT NULL DEFAULT '';")?;
    }
    Ok(())
}

/// To format 17: what model calls cost, by day and bot, in millionths of a dollar. `unpriced` counts the
/// calls whose price was not known.
pub(super) fn to_v17(conn: &Connection) -> Result<()> {
    conn.execute_batch("CREATE TABLE IF NOT EXISTS spending(day TEXT NOT NULL, bot TEXT NOT NULL, micros INTEGER NOT NULL DEFAULT 0, unpriced INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(day, bot));")?;
    Ok(())
}

/// To format 20: per-call spend events and secret-free provider failover telemetry.
pub(super) fn to_v20(conn: &Connection) -> Result<()> {
    conn.execute_batch(
        "CREATE TABLE IF NOT EXISTS spend_events(
           id INTEGER PRIMARY KEY,
           bot_id TEXT NOT NULL,
           routine_id TEXT,
           provider TEXT NOT NULL,
           model TEXT NOT NULL,
           input_tokens INTEGER NOT NULL,
           output_tokens INTEGER NOT NULL,
           estimated_cost_usd REAL NOT NULL,
           status TEXT NOT NULL,
           ts INTEGER NOT NULL);
         CREATE INDEX IF NOT EXISTS idx_spend_events_ts ON spend_events(ts);
         CREATE INDEX IF NOT EXISTS idx_spend_events_bot ON spend_events(bot_id, ts);
         CREATE INDEX IF NOT EXISTS idx_spend_events_routine ON spend_events(routine_id, ts);
         CREATE TABLE IF NOT EXISTS failover_events(
           id INTEGER PRIMARY KEY,
           from_provider TEXT NOT NULL,
           to_provider TEXT NOT NULL,
           reason_code TEXT NOT NULL,
           ts INTEGER NOT NULL);
         CREATE INDEX IF NOT EXISTS idx_failover_events_ts ON failover_events(ts);",
    )?;
    Ok(())
}

/// To format 21: rank live memories by importance, then recency, without a temp sort.
pub(super) fn to_v21(conn: &Connection) -> Result<()> {
    const RANK_INDEX: &str = "CREATE INDEX idx_memories_live_rank ON memories(importance DESC, updated_at DESC) WHERE invalid_at IS NULL";
    let prior: Option<String> = conn
        .query_row(
            "SELECT sql FROM sqlite_master WHERE type='index' AND name='idx_memories_live_rank' COLLATE NOCASE",
            [],
            |row| row.get(0),
        )
        .optional()?;
    match prior {
        None => conn.execute_batch(RANK_INDEX)?,
        Some(sql) if sql == RANK_INDEX => {}
        Some(_) => bail!("idx_memories_live_rank has a different definition"),
    }
    Ok(())
}

pub(super) fn seal_column(conn: &Connection, key: &str, table: &str, id_col: &str, column: &str) -> Result<()> {
    let sql = format!("SELECT {id_col}, {column} FROM {table} WHERE {column} IS NOT NULL AND substr({column}, 1, 5) <> 'enc1:'");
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

/// The key for text stored through `conn`. `Ok(None)` only for a database that has no file.
pub(super) fn key_on(conn: &Connection) -> Result<Option<String>> {
    let path: String = conn.query_row("SELECT file FROM pragma_database_list WHERE name='main'", [], |r| r.get(0))?;
    if path.is_empty() {
        return Ok(None);
    }
    let Some(home) = std::path::Path::new(&path).parent() else { return Ok(None) };
    crate::config::Config::database_key(home).map(Some)
}

/// Seal text for storing through `conn`. An error when the key cannot be read or used: the caller
/// decides what to store instead, and it is never the plain text.
pub(super) fn seal_on(conn: &Connection, text: &str) -> Result<String> {
    match key_on(conn)? {
        Some(key) => crate::fieldcrypt::seal(&key, text).map_err(|()| anyhow!("the database key is not usable")),
        None => Ok(text.to_string()),
    }
}

pub(super) fn is_loopback_host(host: &str) -> bool {
    let host = host.trim_matches(['[', ']']).trim();
    matches!(host, "localhost" | "127.0.0.1" | "::1" | "0.0.0.0" | "::")
}

//! Idempotent encryption of session text and traces written by earlier versions.
use super::*;
use rusqlite::types::Value;

const TARGETS: &[(&str, &str, &str, &str)] = &[
    ("sessions", "id", "title", "1=1"),
    ("sessions", "id", "summary", "1=1"),
    ("kv", "k", "v", "substr(k, 1, 6) = 'trace:'"),
];

fn plain_condition(column: &str, filter: &str) -> String {
    format!("{column} IS NOT NULL AND typeof({column}) = 'text' AND {column} <> '' AND substr({column}, 1, 5) <> 'enc1:' AND ({filter})")
}

fn needs_sealing(conn: &Connection) -> Result<bool> {
    for (table, _, column, filter) in TARGETS {
        let sql = format!("SELECT EXISTS(SELECT 1 FROM {table} WHERE {})", plain_condition(column, filter));
        if conn.query_row(&sql, [], |r| r.get::<_, bool>(0))? {
            return Ok(true);
        }
    }
    Ok(false)
}

/// One encrypted value from each kind of row, enough to tell which key the database uses.
fn sealed_samples(conn: &Connection) -> Result<Vec<String>> {
    let columns = [
        ("sessions", "title", "1=1"),
        ("sessions", "summary", "1=1"),
        ("kv", "v", "substr(k, 1, 6) = 'trace:' OR substr(k, 1, 18) = 'privacy_token_map:'"),
        ("messages", "json", "1=1"),
        ("approvals", "args", "1=1"),
        ("audit", "args", "1=1"),
        ("projects", "payload", "1=1"),
    ];
    let mut samples = Vec::new();
    for (table, column, filter) in columns {
        if !has_column(conn, table, column) {
            continue;
        }
        let sql = format!("SELECT {column} FROM {table} WHERE typeof({column})='text' AND substr({column}, 1, 5)='enc1:' AND ({filter}) LIMIT 1");
        if let Some(value) = conn.query_row(&sql, [], |r| r.get::<_, String>(0)).optional()? {
            samples.push(value);
        }
    }
    Ok(samples)
}

pub(crate) fn has_encrypted_database(home: &Path) -> Result<bool> {
    let db = home.join("heron.db");
    if !db.is_file() {
        return Ok(false);
    }
    let conn = open_stored(&db, rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY)?;
    Ok(!sealed_samples(&conn)?.is_empty())
}

fn check_samples(sealer: &crate::fieldcrypt::Sealer, samples: &[String]) -> Result<()> {
    for sample in samples {
        sealer.try_open(sample).map_err(|()| anyhow!("the database contains text encrypted with a different database key; nothing was changed"))?;
    }
    Ok(())
}

#[derive(Debug)]
struct KeyUnavailable(String);
impl std::fmt::Display for KeyUnavailable {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.0)
    }
}
impl std::error::Error for KeyUnavailable {}

fn unavailable(e: impl std::fmt::Display) -> anyhow::Error {
    anyhow::Error::new(KeyUnavailable(format!("{e:#}")))
}

fn key_for(home: &Path, samples: &[String]) -> Result<String> {
    if samples.is_empty() {
        crate::config::Config::database_key(home)
    } else {
        crate::config::Config::existing_database_key(home)
    }
}

/// Seal legacy plaintext in one transaction. Already sealed values are never rewritten.
/// Returns the number of values sealed.
pub(super) fn reseal(conn: &mut Connection, home: &Path) -> Result<usize> {
    if !needs_sealing(conn)? {
        return Ok(0);
    }
    let tx = conn.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
    if !needs_sealing(&tx)? {
        return Ok(0);
    }
    let samples = sealed_samples(&tx)?;
    let key = key_for(home, &samples).map_err(unavailable)?;
    let sealer = crate::fieldcrypt::Sealer::new(&key).map_err(|()| unavailable("the database key is not usable"))?;
    check_samples(&sealer, &samples).map_err(unavailable)?;

    // Check every encrypted value this migration owns before writing any new ciphertext.
    for (table, _, column, filter) in TARGETS {
        let sql = format!("SELECT {column} FROM {table} WHERE typeof({column})='text' AND substr({column}, 1, 5)='enc1:' AND ({filter})");
        let mut st = tx.prepare(&sql)?;
        let rows = st.query_map([], |r| r.get::<_, String>(0))?;
        for row in rows {
            sealer.try_open(&row?).map_err(|()| unavailable("the database contains text encrypted with a different database key; nothing was changed"))?;
        }
    }

    let mut count = 0;
    for (table, id, column, filter) in TARGETS {
        let rows: Vec<(Value, String)> = {
            let sql = format!("SELECT {id}, {column} FROM {table} WHERE {}", plain_condition(column, filter));
            let mut st = tx.prepare(&sql)?;
            let mapped = st.query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?;
            mapped.collect::<rusqlite::Result<_>>()?
        };
        let mut update = tx.prepare(&format!("UPDATE {table} SET {column}=?1 WHERE {id}=?2 AND {column}=?3"))?;
        for (id, plain) in rows {
            let sealed = sealer.seal(&plain).map_err(|()| anyhow!("could not encrypt text for the database"))?;
            if update.execute(params![sealed, id, plain])? != 1 {
                bail!("the database changed while its text was being encrypted");
            }
            count += 1;
        }
    }
    tx.commit()?;
    Ok(count)
}

pub(super) fn reseal_on_open(conn: &mut Connection, path: &Path) -> Result<()> {
    let Some(home) = path.parent() else { return Ok(()) };
    match reseal(conn, home) {
        Ok(_) => Ok(()),
        // The database can still be opened to restore a key or a backup. Readers and writers of
        // the affected rows fail closed, and the next open retries the migration.
        Err(e) if e.downcast_ref::<KeyUnavailable>().is_some() => Ok(()),
        Err(e) => Err(e.context("could not encrypt existing conversation text; the existing text was left as it was")),
    }
}

impl Store {
    /// Encrypt session text or a trace without mixing it with rows encrypted under another key.
    pub(crate) fn seal_private_in(&self, db: &Connection, text: &str) -> Result<String> {
        let Some(home) = self.path.as_ref().and_then(|p| p.parent()) else {
            return Ok(text.to_string());
        };
        let samples = sealed_samples(db)?;
        let sealer = match self.sealer.get() {
            Some(sealer) => sealer,
            None => {
                let key = key_for(home, &samples)?;
                let made = crate::fieldcrypt::Sealer::new(&key).map_err(|()| anyhow!("could not encrypt text for the database: the database key is not usable"))?;
                self.sealer.get_or_init(|| made)
            }
        };
        check_samples(sealer, &samples)?;
        sealer.seal(text).map_err(|()| anyhow!("could not encrypt text for the database: the database key is not usable"))
    }

    pub(crate) fn check_private_overwrite(&self, db: &Connection, id: &str, column: &str) -> Result<()> {
        let sql = match column {
            "title" => "SELECT title FROM sessions WHERE id=?",
            "summary" => "SELECT summary FROM sessions WHERE id=?",
            _ => bail!("unknown session column"),
        };
        let old: Option<Option<String>> = db.query_row(sql, [id], |r| r.get(0)).optional()?;
        if let Some(Some(old)) = old {
            self.try_open_text(&old)?;
        }
        Ok(())
    }
}

/// Titles and summaries were plain text before this upgrade, so restoring a copy from another
/// folder kept them readable. Keep that behavior when the copy's original key is still available
/// here. Foreign copies whose key is unavailable stay encrypted and unreadable.
pub(crate) fn transfer_restored(work: &Path, from: &Path, home: &Path) -> Result<()> {
    let mut conn = open_stored(work, rusqlite::OpenFlags::SQLITE_OPEN_READ_WRITE)?;
    let tx = conn.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
    let mut sealed: Vec<(&str, &str, &str, Value, String)> = Vec::new();
    for &(table, id, column, filter) in TARGETS {
        if !has_column(&tx, table, column) {
            continue;
        }
        let sql = format!("SELECT {id}, {column} FROM {table} WHERE typeof({column})='text' AND substr({column}, 1, 5)='enc1:' AND ({filter})");
        let mut st = tx.prepare(&sql)?;
        let rows = st.query_map([], |r| Ok((r.get::<_, Value>(0)?, r.get::<_, String>(1)?)))?;
        for row in rows {
            let (key, value) = row?;
            sealed.push((table, id, column, key, value));
        }
    }
    if sealed.is_empty() {
        return Ok(());
    }
    let destination = crate::config::Config::existing_database_key(home).ok()
        .and_then(|key| crate::fieldcrypt::Sealer::new(&key).ok());
    sealed.retain(|(_, _, _, _, value)| destination.as_ref().is_none_or(|d| d.try_open(value).is_err()));
    if sealed.is_empty() {
        return Ok(());
    }

    let parent = from.parent().filter(|p| !p.as_os_str().is_empty()).unwrap_or(Path::new("."));
    let mut homes = vec![parent.to_path_buf()];
    if parent.file_name().is_some_and(|n| n == "backups") {
        homes.push(parent.parent().filter(|p| !p.as_os_str().is_empty()).unwrap_or(Path::new(".")).to_path_buf());
    }
    let mut opened = Vec::new();
    for source_home in homes {
        let Some(source) = crate::config::Config::existing_database_key(&source_home).ok()
            .and_then(|key| crate::fieldcrypt::Sealer::new(&key).ok()) else { continue };
        sealed.retain(|(table, id, column, key, value)| match source.try_open(value) {
            Ok(plain) => {
                opened.push((*table, *id, *column, key.clone(), plain));
                false
            }
            Err(()) => true,
        });
        if sealed.is_empty() {
            break;
        }
    }
    if opened.is_empty() {
        return Ok(());
    }
    let destination = match destination {
        Some(d) => d,
        None => {
            let Ok(key) = crate::config::Config::database_key(home) else { return Ok(()) };
            crate::fieldcrypt::Sealer::new(&key).map_err(|()| anyhow!("the database key is not usable"))?
        }
    };
    for (table, id, column, key, plain) in opened {
        let value = destination.seal(&plain).map_err(|()| anyhow!("could not encrypt text for the database"))?;
        tx.execute(&format!("UPDATE {table} SET {column}=?1 WHERE {id}=?2"), params![value, key])?;
    }
    tx.commit()?;
    reseal_on_open(&mut conn, work)
}

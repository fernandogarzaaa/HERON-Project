//! Open another tool's SQLite store for reading only. Never writes, never follows a link.

use anyhow::Result;
use rusqlite::{Connection, OpenFlags};
use std::path::Path;

/// Open the tool's database without changing it.
pub fn open(path: &Path) -> Result<Connection> {
    anyhow::ensure!(std::fs::symlink_metadata(path)?.is_file(), "not a file");
    // Without a write-ahead log everything is in the one file. `immutable` then keeps SQLite from
    // making its two side files in the tool's folder. With a log, SQLite has to join in as a reader.
    let mut log = path.as_os_str().to_owned();
    log.push("-wal");
    let settled = std::fs::metadata(&log).map_or(true, |m| m.len() == 0);
    let mut uri = url::Url::from_file_path(path).map_err(|()| anyhow::anyhow!("not a full path"))?;
    uri.set_query(settled.then_some("immutable=1"));
    let db = crate::test_isolation::open_connection_with_flags(uri.as_str(), OpenFlags::SQLITE_OPEN_READ_ONLY | OpenFlags::SQLITE_OPEN_URI | OpenFlags::SQLITE_OPEN_NO_MUTEX)?;
    db.busy_timeout(std::time::Duration::from_secs(2))?;
    db.pragma_update(None, "trusted_schema", false)?;
    Ok(db)
}

pub fn has_table(db: &Connection, name: &str) -> bool {
    db.query_row("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?1", [name], |_| Ok(())).is_ok()
}

/// The stamp of a database file, for listing. Missing or unreadable is None.
pub fn stamp(path: &Path) -> Option<(i64, u64)> {
    let meta = std::fs::symlink_metadata(path).ok()?;
    if !meta.is_file() {
        return None;
    }
    let changed = meta.modified().ok().and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok()).map_or(0, |d| d.as_secs() as i64);
    Some((changed, meta.len()))
}

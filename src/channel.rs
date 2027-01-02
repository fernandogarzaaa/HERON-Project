//! Local-first channel transport primitives.
//!
//! A channel is how a verified person talks to HERON. Connectors are how
//! HERON reads or writes a service. A provider adapter must authenticate the
//! sender *before* constructing an envelope. Data in an envelope is untrusted.
//!
//! SQLite stores accepted inbound message IDs and durable outbound retries.
//! The gateway is not an agent or a permission bypass; platform adapters must
//! route through the existing HERON Agent and Approver.

use anyhow::{bail, Context, Result};
use rusqlite::{params, Connection, OpenFlags, OptionalExtension, TransactionBehavior};
use std::path::Path;
use std::sync::{Arc, Mutex};

const MAX_ID_LEN: usize = 160;
const MAX_TEXT_BYTES: usize = 32 * 1024;
const MAX_PENDING: i64 = 1000;
const MAX_ATTEMPTS: i64 = 10;
/// Messages kept for `/catchup`, per account.
const MAX_HELD: i64 = 50;
/// While the server cannot be reached at all, a message is kept this long before it is given up,
/// so an evening without network loses nothing. Every other failure keeps to `MAX_ATTEMPTS`.
const GIVE_UP_AFTER_SECS: i64 = 24 * 60 * 60;
/// Keep terminal deduplication keys long enough to cover ordinary provider replay windows.
/// Adapters with a longer replay horizon must increase this before they become active.
const TERMINAL_HISTORY_RETENTION_SECS: i64 = 30 * 24 * 60 * 60;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ChannelKind {
    Telegram,
    Discord,
    Slack,
    Teams,
    Email,
}

impl ChannelKind {
    pub fn name(self) -> &'static str {
        match self {
            Self::Telegram => "telegram",
            Self::Discord => "discord",
            Self::Slack => "slack",
            Self::Teams => "teams",
            Self::Email => "email",
        }
    }
}

/// Provider-authenticated identity. Account, chat and user are independent:
/// never route a shared-channel event using chat ID alone.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ChannelIdentity {
    pub kind: ChannelKind,
    pub account_id: String,
    pub chat_id: String,
    pub sender_id: String,
}

impl ChannelIdentity {
    fn validate(&self) -> Result<()> {
        for value in [&self.account_id, &self.chat_id, &self.sender_id] {
            check_id(value)?;
        }
        Ok(())
    }
}

#[derive(Debug, Clone)]
pub struct InboundMessage {
    pub identity: ChannelIdentity,
    pub provider_message_id: String,
    pub thread_id: Option<String>,
    pub text: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OutboundMessage {
    pub id: i64,
    pub identity: ChannelIdentity,
    pub thread_id: Option<String>,
    pub text: String,
    pub attempts: i64,
    /// Proof of the claim made by `due`. Only the holder of the current lease may acknowledge or
    /// reschedule the row, so a worker whose lease expired cannot undo a newer worker's ack.
    pub lease: String,
}

/// What became of a delivery that did not go through.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RetryOutcome {
    Scheduled,
    /// The whole logical message was given up; nothing after it in the chat is held back by it.
    GaveUp,
    /// The caller's lease is no longer current; another worker owns the row now.
    NotHeld,
}

fn check_id(value: &str) -> Result<()> {
    if value.is_empty()
        || value.len() > MAX_ID_LEN
        || value.chars().any(char::is_control)
    {
        bail!("Invalid channel identity or message identifier");
    }
    Ok(())
}

fn check_text(text: &str) -> Result<()> {
    if text.is_empty() || text.len() > MAX_TEXT_BYTES {
        bail!("Channel message must contain 1-32768 UTF-8 bytes");
    }
    Ok(())
}

/// A shared database handle lets several asynchronous adapters atomically
/// deduplicate event IDs and serialize delivery acknowledgements. SQLite is
/// intentionally separate from HERON's agent DB migration lifecycle.
///
/// Message text (`channel_inbox.text`, `channel_outbox.text`) is sealed with the same field key
/// as `heron.db` (`Config::database_key` for the folder holding the spool) through
/// [`crate::fieldcrypt`]. Identifiers stay plaintext: they are matched by equality and indexed.
#[derive(Clone)]
pub struct ChannelStore {
    db: Arc<Mutex<Connection>>,
    /// The field key, when one could be read or created. Without it text is stored as before,
    /// the same fallback `heron.db` uses.
    text_key: Option<Arc<str>>,
}

/// Run `attempt` again after a short wait while it fails as busy, until `budget` has passed on `now`.
/// The clock and the wait are given, so a test drives time itself; the real ones are
/// `Instant::now` and `thread::sleep`.
pub(crate) fn retry_while_busy<T>(
    budget: std::time::Duration,
    mut now: impl FnMut() -> std::time::Instant,
    mut sleep: impl FnMut(std::time::Duration),
    mut attempt: impl FnMut() -> Result<T>,
) -> Result<T> {
    let deadline = now() + budget;
    loop {
        match attempt() {
            Err(err) if is_busy(&err) && now() < deadline => {
                sleep(std::time::Duration::from_millis(25));
            }
            other => return other,
        }
    }
}

pub(crate) fn is_busy(err: &anyhow::Error) -> bool {
    matches!(
        err.downcast_ref::<rusqlite::Error>(),
        Some(rusqlite::Error::SqliteFailure(e, _))
            if e.code == rusqlite::ErrorCode::DatabaseBusy
                || e.code == rusqlite::ErrorCode::DatabaseLocked
    )
}

#[cfg(unix)]
fn open_private_spool_file(path: &Path) -> Result<std::fs::File> {
    use std::os::unix::fs::{MetadataExt, OpenOptionsExt};

    // Open the final spool component without following a symlink, so permissions
    // are applied to this inode, not to a later pathname replacement.
    let mut options = std::fs::OpenOptions::new();
    options.read(true).write(true).create(true).mode(0o600)
        .custom_flags(libc::O_NOFOLLOW | libc::O_CLOEXEC);
    let file = options.open(path)?;
    let metadata = file.metadata()?;
    anyhow::ensure!(metadata.is_file(), "The channel spool must be a regular file");
    anyhow::ensure!(metadata.nlink() == 1, "The channel spool must not be hard-linked");
    Ok(file)
}

/// Make sure the spool is a private regular file, without opening it unless it has to be created.
///
/// Closing any handle on a file drops every lock this process holds on it, another SQLite
/// connection's included (sqlite.org/howtocorrupt.html, section 2.2): a second Heron could then
/// write the spool in the middle of this one's transaction. So a spool that exists is only looked
/// at by name: it is refused, left alone, or has its mode set without following a link. A spool
/// that does not exist yet, which no connection can hold, is opened here. So is one with a wide
/// mode on a system that cannot set a mode by name without following links: there the mode is
/// fixed through a handle, once, by the first open after an upgrade.
#[cfg(unix)]
fn prepare_private_spool(path: &Path) -> Result<()> {
    use std::os::unix::fs::MetadataExt;

    static PREPARING: std::sync::Mutex<()> = std::sync::Mutex::new(());
    let _one_at_a_time = PREPARING.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
    match std::fs::symlink_metadata(path) {
        Ok(meta) => {
            anyhow::ensure!(meta.is_file(), "The channel spool must be a regular file");
            anyhow::ensure!(meta.nlink() == 1, "The channel spool must not be hard-linked");
            if meta.mode() & 0o777 == 0o600 || set_private_mode_by_name(path)? {
                return Ok(());
            }
        }
        Err(err) if err.kind() == std::io::ErrorKind::NotFound => {}
        Err(err) => return Err(err.into()),
    }
    let file = open_private_spool_file(path)?;
    set_private_spool_permissions(&file)
}

/// Set mode 0600 on `path` itself, never on what a symlink there points at, and without a handle.
/// False where that did not work: an older Linux refuses the request, and one without `/proc`
/// cannot carry it out. The caller then uses a handle, which reports a real failure itself.
#[cfg(unix)]
fn set_private_mode_by_name(path: &Path) -> Result<bool> {
    use std::os::unix::ffi::OsStrExt;

    let name = std::ffi::CString::new(path.as_os_str().as_bytes())?;
    // SAFETY: `name` is a valid NUL-terminated path that outlives the call.
    Ok(unsafe { libc::fchmodat(libc::AT_FDCWD, name.as_ptr(), 0o600, libc::AT_SYMLINK_NOFOLLOW) } == 0)
}

#[cfg(unix)]
fn set_private_spool_permissions(file: &std::fs::File) -> Result<()> {
    use std::os::unix::fs::PermissionsExt;
    file.set_permissions(std::fs::Permissions::from_mode(0o600))?;
    Ok(())
}

#[cfg(windows)]
fn open_private_spool_file(path: &Path) -> Result<std::fs::File> {
    use std::os::windows::fs::OpenOptionsExt;
    use std::os::windows::io::AsRawHandle;
    use windows_sys::Win32::Storage::FileSystem::{
        GetFileInformationByHandle, BY_HANDLE_FILE_INFORMATION,
        FILE_ATTRIBUTE_DIRECTORY, FILE_ATTRIBUTE_REPARSE_POINT,
        FILE_FLAG_OPEN_REPARSE_POINT, FILE_SHARE_READ, FILE_SHARE_WRITE,
    };

    // Open the final component itself, not a reparse-point target. Omitting
    // FILE_SHARE_DELETE keeps this directory entry stable while SQLite opens
    // the same path; read/write sharing remains available to SQLite.
    let mut options = std::fs::OpenOptions::new();
    options
        .read(true)
        .write(true)
        .create(true)
        .share_mode(FILE_SHARE_READ | FILE_SHARE_WRITE)
        .custom_flags(FILE_FLAG_OPEN_REPARSE_POINT);
    let file = options.open(path)?;
    let metadata = file.metadata()?;
    anyhow::ensure!(metadata.is_file(), "The channel spool must be a regular file");

    let mut info = std::mem::MaybeUninit::<BY_HANDLE_FILE_INFORMATION>::uninit();
    let ok = unsafe {
        GetFileInformationByHandle(file.as_raw_handle() as _, info.as_mut_ptr())
    };
    anyhow::ensure!(ok != 0, "Could not inspect the channel spool file handle");
    let info = unsafe { info.assume_init() };
    anyhow::ensure!(
        info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT == 0,
        "The channel spool must not be a reparse point"
    );
    anyhow::ensure!(
        info.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY == 0,
        "The channel spool must be a regular file"
    );
    anyhow::ensure!(
        info.nNumberOfLinks == 1,
        "The channel spool must not be hard-linked"
    );
    Ok(file)
}

impl ChannelStore {
    pub fn open(path: &Path) -> Result<Self> {
        Self::open_as(path, true)
    }

    /// Delete everything the queue holds for one account, and for the accounts whose id starts
    /// with it and a colon. Deleting reads no text, so this works even when the key can't be read.
    pub fn remove_account(path: &Path, kind: ChannelKind, account: &str) -> Result<()> {
        let queue = Self::open_as(path, false)?;
        queue.purge_account(kind, account)?;
        queue.purge_outbox_account_prefix(kind, &format!("{account}:"))?;
        Ok(())
    }

    /// Delete everything the queue holds for one kind of channel, whichever account it was for.
    /// Like `remove_account`, it needs no key.
    pub fn remove_kind(path: &Path, kind: ChannelKind) -> Result<()> {
        let queue = Self::open_as(path, false)?;
        let mut db = queue.db.lock().unwrap_or_else(|e| e.into_inner());
        let tx = Self::write_tx(&mut db)?;
        tx.execute("DELETE FROM channel_inbox WHERE kind=?1", params![kind.name()])?;
        tx.execute("DELETE FROM channel_outbox WHERE kind=?1", params![kind.name()])?;
        tx.commit()?;
        Ok(())
    }

    fn open_as(path: &Path, needs_key: bool) -> Result<Self> {
        crate::test_isolation::refuse_real_data_dir(path);
        let parent = path
            .parent()
            .filter(|parent| !parent.as_os_str().is_empty())
            .unwrap_or_else(|| Path::new("."));
        std::fs::create_dir_all(parent)?;
        // SQLite's SQLITE_OPEN_NOFOLLOW also rejects symlinked ancestor
        // components. Resolve the parent once so ordinary macOS paths such as
        // /var/folders (a symlink to /private/var/folders) remain usable.
        // The final component is still opened with O_NOFOLLOW and checked
        // below, so a symlink swapped in at channels.db is rejected.
        let parent = std::fs::canonicalize(parent)?;
        let filename = path
            .file_name()
            .context("The channel spool path must include a file name")?;
        let path = parent.join(filename);
        // Without the key nothing here can be sealed or read, and a queue opened that way would
        // store new text plain and give up the messages it holds. So it does not open.
        let text_key = match crate::config::Config::database_key(&parent) {
            Ok(key) => Some(key),
            Err(err) if needs_key => return Err(err.context("the message queue was not opened, because the database key could not be read")),
            Err(_) => None,
        };
        // Never follow a pre-existing symlink to an arbitrary database or
        // chmod another file through a symlinked channels.db path.
        match std::fs::symlink_metadata(&path) {
            Ok(meta) if meta.file_type().is_symlink() || !meta.is_file() => {
                bail!("The channel spool path must be a regular file, not a symlink");
            }
            Ok(_) => {}
            Err(err) if err.kind() == std::io::ErrorKind::NotFound => {}
            Err(err) => return Err(err.into()),
        }
        // Apply Unix permissions through a no-follow file handle, never by resolving
        // the pathname again. SQLite's NOFOLLOW flag closes the remaining final-
        // component symlink window between this preparation and its own open.
        #[cfg(unix)]
        prepare_private_spool(&path)?;
        #[cfg(windows)]
        let spool_file = open_private_spool_file(&path)?;

        // On Windows, setting up the schema can fail with "database is locked" at once, without
        // waiting on busy_timeout, while another Heron process is committing. Retry it the way
        // busy_timeout would. The Windows handle above rejects reparse points and hard links,
        // and pins the final directory entry while SQLite opens the path.
        let result = retry_while_busy(
            std::time::Duration::from_secs(5),
            std::time::Instant::now,
            std::thread::sleep,
            || Self::init(crate::test_isolation::open_connection_with_flags(
                &path,
                OpenFlags::SQLITE_OPEN_READ_WRITE
                    | OpenFlags::SQLITE_OPEN_CREATE
                    | OpenFlags::SQLITE_OPEN_NOFOLLOW,
            )?, text_key.clone()),
        );
        #[cfg(windows)]
        drop(spool_file);
        result
    }

    #[cfg(test)]
    pub(crate) fn in_memory() -> Result<Self> {
        Self::init(Connection::open_in_memory()?, None)
    }

    #[cfg(test)]
    pub(crate) fn in_memory_with_key(key: &str) -> Result<Self> {
        Self::init(Connection::open_in_memory()?, Some(key.to_string()))
    }

    fn init(mut db: Connection, text_key: Option<String>) -> Result<Self> {
        db.busy_timeout(std::time::Duration::from_secs(5))?;
        db.execute_batch(
            "PRAGMA journal_mode=DELETE;
             PRAGMA synchronous=FULL;
             PRAGMA secure_delete=ON;",
        )?;
        // One process sets up or upgrades the schema at a time. Another opening the spool waits,
        // then finds the work done; checking first and adding a column later would let both see
        // it missing, and the second ALTER would fail.
        let tx = Self::write_tx(&mut db)?;
        tx.execute_batch(
            "CREATE TABLE IF NOT EXISTS channel_inbox(
               kind TEXT NOT NULL, account_id TEXT NOT NULL, chat_id TEXT NOT NULL,
               sender_id TEXT NOT NULL, provider_message_id TEXT NOT NULL,
               thread_id TEXT, text TEXT NOT NULL, received_at INTEGER NOT NULL,
               status TEXT NOT NULL DEFAULT 'accepted',
               terminal_at INTEGER,
               PRIMARY KEY(kind, account_id, provider_message_id)
             );
             CREATE INDEX IF NOT EXISTS idx_channel_inbox_received ON channel_inbox(received_at);
             CREATE INDEX IF NOT EXISTS idx_channel_inbox_terminal
               ON channel_inbox(status, received_at);
             CREATE TABLE IF NOT EXISTS channel_outbox(
               id INTEGER PRIMARY KEY,
               kind TEXT NOT NULL, account_id TEXT NOT NULL, chat_id TEXT NOT NULL,
               sender_id TEXT NOT NULL, thread_id TEXT, text TEXT NOT NULL,
               idempotency_key TEXT NOT NULL, queued_at INTEGER NOT NULL,
               next_attempt INTEGER NOT NULL, attempts INTEGER NOT NULL DEFAULT 0,
               status TEXT NOT NULL DEFAULT 'pending',
               provider_message_id TEXT,
               lease_token TEXT,
               message_key TEXT,
               terminal_at INTEGER,
               UNIQUE(kind, account_id, idempotency_key)
             );
             CREATE INDEX IF NOT EXISTS idx_channel_outbox_due
               ON channel_outbox(kind, account_id, status, next_attempt, id);
             CREATE INDEX IF NOT EXISTS idx_channel_outbox_terminal
               ON channel_outbox(status, queued_at);",
        )?;
        for column in ["lease_token", "message_key"] {
            let present: bool = tx.query_row(
                "SELECT COUNT(*) FROM pragma_table_info('channel_outbox') WHERE name=?1",
                [column], |r| r.get::<_, i64>(0),
            )? > 0;
            if !present {
                tx.execute_batch(&format!("ALTER TABLE channel_outbox ADD COLUMN {column} TEXT"))?;
            }
        }
        for (table, column) in [("channel_inbox", "terminal_at"), ("channel_outbox", "terminal_at")] {
            let present: bool = tx.query_row(
                &format!("SELECT COUNT(*) FROM pragma_table_info('{table}') WHERE name=?1"),
                [column], |r| r.get::<_, i64>(0),
            )? > 0;
            if !present {
                tx.execute_batch(&format!("ALTER TABLE {table} ADD COLUMN {column} INTEGER"))?;
            }
        }
        // Legacy rows have no reliable terminal-transition timestamp. Use migration
        // time so every pre-existing dedupe key receives a full retention window;
        // this conservatively keeps some already-expired rows for one extra window.
        let migration_time = crate::util::now_ts();
        tx.execute(
            "UPDATE channel_inbox SET terminal_at=?1
             WHERE terminal_at IS NULL AND status IN ('done','interrupted')",
            [migration_time],
        )?;
        tx.execute(
            "UPDATE channel_outbox SET terminal_at=?1
             WHERE terminal_at IS NULL AND status IN ('sent','failed')",
            [migration_time],
        )?;
        tx.execute_batch(
            "CREATE INDEX IF NOT EXISTS idx_channel_inbox_terminal_at ON channel_inbox(status, terminal_at);
             CREATE INDEX IF NOT EXISTS idx_channel_outbox_terminal_at ON channel_outbox(status, terminal_at);",
        )?;
        Self::backfill_message_keys(&tx)?;
        if let Some(key) = text_key.as_deref() {
            Self::seal_plaintext_rows(&tx, key)?;
        }
        tx.commit()?;
        Ok(Self { db: Arc::new(Mutex::new(db)), text_key: text_key.map(Arc::from) })
    }

    /// Encrypt message text written before the spool sealed it. Runs inside the schema
    /// transaction on every open; rows already sealed, and the empty text left on terminal rows,
    /// are skipped, so running it again changes nothing. `secure_delete` overwrites the old cells.
    fn seal_plaintext_rows(tx: &rusqlite::Transaction<'_>, key: &str) -> Result<()> {
        for (table, id_col) in [("channel_inbox", "rowid"), ("channel_outbox", "id")] {
            let rows: Vec<(i64, String)> = tx
                .prepare(&format!(
                    "SELECT {id_col}, text FROM {table} WHERE text <> '' AND substr(text, 1, 5) <> 'enc1:'"
                ))?
                .query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?
                .collect::<rusqlite::Result<_>>()?;
            let update = format!("UPDATE {table} SET text=?1 WHERE {id_col}=?2");
            for (id, text) in rows {
                let Ok(sealed) = crate::fieldcrypt::seal(key, &text) else { continue };
                tx.execute(&update, params![sealed, id])?;
            }
        }
        Ok(())
    }

    fn seal_text(key: Option<&str>, text: &str) -> String {
        key.and_then(|key| crate::fieldcrypt::seal(key, text).ok()).unwrap_or_else(|| text.to_string())
    }

    /// Plaintext (a legacy row, or one written without a key) reads as stored. Sealed text that
    /// this key cannot open is an error; it is never handed out as ciphertext.
    fn open_text(key: Option<&str>, stored: &str) -> Result<String, ()> {
        match key {
            Some(key) => crate::fieldcrypt::try_open(key, stored),
            None if crate::fieldcrypt::is_sealed(stored) => Err(()),
            None => Ok(stored.to_string()),
        }
    }

    /// Chunks queued before message_key existed carry it only inside their own key ("reply:0",
    /// "reply:1"). Without it, giving up a message would fail its head chunk and still send the tail.
    fn backfill_message_keys(tx: &rusqlite::Transaction<'_>) -> Result<()> {
        let rows: Vec<(i64, String)> = tx
            .prepare("SELECT id, idempotency_key FROM channel_outbox WHERE message_key IS NULL")?
            .query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?
            .collect::<rusqlite::Result<_>>()?;
        for (id, key) in rows {
            if let Some((message, index)) = key.rsplit_once(':') {
                if !message.is_empty() && !index.is_empty() && index.bytes().all(|b| b.is_ascii_digit()) {
                    tx.execute("UPDATE channel_outbox SET message_key=?1 WHERE id=?2", params![message, id])?;
                }
            }
        }
        Ok(())
    }

    /// Writers take the database lock up front. A deferred transaction that reads first and
    /// upgrades later fails at once with "database is locked" when another process got there
    /// between the two, without waiting for busy_timeout.
    fn write_tx(db: &mut Connection) -> rusqlite::Result<rusqlite::Transaction<'_>> {
        db.transaction_with_behavior(TransactionBehavior::Immediate)
    }

    /// Prune only terminal history. Active inbound turns and pending/leased outbound
    /// deliveries are never removed by retention cleanup.
    fn prune_terminal_history(tx: &rusqlite::Transaction<'_>, now: i64) -> rusqlite::Result<()> {
        let cutoff = now.saturating_sub(TERMINAL_HISTORY_RETENTION_SECS);
        tx.execute(
            "DELETE FROM channel_inbox
             WHERE status IN ('done','interrupted') AND terminal_at < ?1",
            [cutoff],
        )?;
        // Keep every chunk of a logical reply until the whole reply is terminal
        // and its newest terminal transition is outside the retention window.
        // COALESCE matches fail_message() and supports rows from older schemas.
        tx.execute(
            "DELETE FROM channel_outbox
             WHERE status IN ('sent','failed') AND terminal_at < ?1
               AND NOT EXISTS (
                 SELECT 1 FROM channel_outbox active
                 WHERE active.kind=channel_outbox.kind
                   AND active.account_id=channel_outbox.account_id
                   AND COALESCE(active.message_key,active.idempotency_key)
                       = COALESCE(channel_outbox.message_key,channel_outbox.idempotency_key)
                   AND active.status IN ('pending','leased')
               )
               AND NOT EXISTS (
                 SELECT 1 FROM channel_outbox retained
                 WHERE retained.kind=channel_outbox.kind
                   AND retained.account_id=channel_outbox.account_id
                   AND COALESCE(retained.message_key,retained.idempotency_key)
                       = COALESCE(channel_outbox.message_key,channel_outbox.idempotency_key)
                   AND (retained.terminal_at IS NULL OR retained.terminal_at >= ?1)
               )",
            [cutoff],
        )?;
        Ok(())
    }

    /// Fails every remaining chunk of the logical message `row` belongs to.
    fn fail_message(tx: &rusqlite::Transaction<'_>, row: i64, now: i64) -> rusqlite::Result<()> {
        tx.execute(
            "UPDATE channel_outbox SET status='failed',text='',lease_token=NULL,terminal_at=?1
             WHERE status IN ('pending','leased') AND (kind,account_id,COALESCE(message_key,idempotency_key)) =
               (SELECT kind,account_id,COALESCE(message_key,idempotency_key) FROM channel_outbox WHERE id=?2)",
            params![now, row],
        )?;
        Ok(())
    }

    /// Whether the platform's message was accepted before (any status). Reads only, so a repeat can
    /// be recognised before it is charged against a rate limit.
    pub fn has_inbound(&self, kind: ChannelKind, account: &str, provider_message_id: &str) -> Result<bool> {
        check_id(provider_message_id)?;
        let db = self.db.lock().unwrap_or_else(|e| e.into_inner());
        Ok(db
            .query_row(
                "SELECT 1 FROM channel_inbox WHERE kind=?1 AND account_id=?2 AND provider_message_id=?3",
                params![kind.name(), account, provider_message_id],
                |_| Ok(()),
            )
            .optional()?
            .is_some())
    }

    /// Whether the queue at `path` holds a message that is being answered.
    pub(crate) fn is_answering(path: &std::path::Path) -> Result<bool> {
        let db = crate::test_isolation::open_connection_with_flags(path, rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY)?;
        Ok(db.query_row("SELECT EXISTS(SELECT 1 FROM channel_inbox WHERE status='accepted')", [], |r| r.get(0))?)
    }

    /// Refuse unpaired or spoofed senders before writing *any* content.
    /// Returns false for a duplicate provider event; duplicates are scoped
    /// by platform and bot account, not by a global message ID.
    pub fn accept_inbound(
        &self,
        expected_owner: &ChannelIdentity,
        event: &InboundMessage,
        now: i64,
    ) -> Result<bool> {
        expected_owner.validate()?;
        event.identity.validate()?;
        check_id(&event.provider_message_id)?;
        if let Some(thread) = &event.thread_id {
            check_id(thread)?;
        }
        check_text(&event.text)?;
        if expected_owner != &event.identity {
            bail!("Unpaired or mismatched channel sender");
        }
        let mut db = self.db.lock().unwrap_or_else(|e| e.into_inner());
        let tx = Self::write_tx(&mut db)?;
        Self::prune_terminal_history(&tx, now)?;
        let added = tx.execute(
            "INSERT OR IGNORE INTO channel_inbox
             (kind,account_id,chat_id,sender_id,provider_message_id,thread_id,text,received_at)
             VALUES (?1,?2,?3,?4,?5,?6,?7,?8)",
            params![
                event.identity.kind.name(), event.identity.account_id,
                event.identity.chat_id, event.identity.sender_id,
                event.provider_message_id, event.thread_id,
                Self::seal_text(self.text_key.as_deref(), &event.text), now
            ],
        )?;
        tx.commit()?;
        Ok(added == 1)
    }

    /// Keep the owner's message for `/catchup` instead of running it, through a restart too. The oldest
    /// one goes when there are too many. Returns how many went, so the owner can be told.
    pub fn hold_inbound(&self, owner: &ChannelIdentity, event: &InboundMessage, forwarded: bool, now: i64) -> Result<usize> {
        owner.validate()?;
        check_id(&event.provider_message_id)?;
        check_text(&event.text)?;
        if owner != &event.identity {
            bail!("Unpaired or mismatched channel sender");
        }
        let mut db = self.db.lock().unwrap_or_else(|e| e.into_inner());
        let tx = Self::write_tx(&mut db)?;
        Self::prune_terminal_history(&tx, now)?;
        tx.execute(
            "INSERT OR IGNORE INTO channel_inbox
             (kind,account_id,chat_id,sender_id,provider_message_id,text,received_at,status)
             VALUES (?1,?2,?3,?4,?5,?6,?7,?8)",
            params![
                owner.kind.name(), owner.account_id, owner.chat_id, owner.sender_id, event.provider_message_id,
                Self::seal_text(self.text_key.as_deref(), &event.text), now,
                if forwarded { "held_forwarded" } else { "held" }
            ],
        )?;
        let dropped = tx.execute(
            "UPDATE channel_inbox SET status='done',text='',terminal_at=?1 WHERE rowid IN (
               SELECT rowid FROM channel_inbox
               WHERE kind=?2 AND account_id=?3 AND chat_id=?4 AND status IN ('held','held_forwarded')
               ORDER BY rowid DESC LIMIT -1 OFFSET ?5)",
            params![now, owner.kind.name(), owner.account_id, owner.chat_id, MAX_HELD],
        )?;
        tx.commit()?;
        Ok(dropped)
    }

    /// How many messages wait for `/catchup` from this chat.
    pub fn held_count(&self, owner: &ChannelIdentity) -> usize {
        let db = self.db.lock().unwrap_or_else(|e| e.into_inner());
        db.query_row(
            "SELECT COUNT(*) FROM channel_inbox WHERE kind=?1 AND account_id=?2 AND chat_id=?3 AND status IN ('held','held_forwarded')",
            params![owner.kind.name(), owner.account_id, owner.chat_id],
            |r| r.get::<_, i64>(0),
        )
        .unwrap_or(0) as usize
    }

    /// The oldest message that waits, with whether it was forwarded. It is accepted by this, as one that
    /// just came is: a restart in the middle of it reports it and never runs it twice.
    pub fn take_held(&self, owner: &ChannelIdentity) -> Result<Option<(InboundMessage, bool)>> {
        let mut db = self.db.lock().unwrap_or_else(|e| e.into_inner());
        let tx = Self::write_tx(&mut db)?;
        loop {
            let row: Option<(i64, String, String, String)> = tx.query_row(
                "SELECT rowid,provider_message_id,text,status FROM channel_inbox
                 WHERE kind=?1 AND account_id=?2 AND chat_id=?3 AND status IN ('held','held_forwarded') ORDER BY rowid LIMIT 1",
                params![owner.kind.name(), owner.account_id, owner.chat_id],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)),
            ).optional()?;
            let Some((row, provider_message_id, stored, status)) = row else {
                tx.commit()?;
                return Ok(None);
            };
            // One this key can't read is reported as interrupted, so it doesn't stand before the others.
            let text = Self::open_text(self.text_key.as_deref(), &stored).ok();
            tx.execute("UPDATE channel_inbox SET status='accepted' WHERE rowid=?1", [row])?;
            if let Some(text) = text {
                tx.commit()?;
                return Ok(Some((InboundMessage { identity: owner.clone(), provider_message_id, thread_id: None, text }, status == "held_forwarded")));
            }
        }
    }

    /// Put a message from [`ChannelStore::take_held`] back to wait, since nothing was done with it.
    pub fn hold_again(&self, identity: &ChannelIdentity, provider_message_id: &str, forwarded: bool) -> Result<()> {
        let db = self.db.lock().unwrap_or_else(|e| e.into_inner());
        db.execute(
            "UPDATE channel_inbox SET status=?1 WHERE kind=?2 AND account_id=?3 AND chat_id=?4 AND provider_message_id=?5 AND status='accepted'",
            params![if forwarded { "held_forwarded" } else { "held" }, identity.kind.name(), identity.account_id, identity.chat_id, provider_message_id],
        )?;
        Ok(())
    }

    pub fn complete_inbound(
        &self,
        identity: &ChannelIdentity,
        provider_message_id: &str,
        now: i64,
    ) -> Result<()> {
        identity.validate()?;
        check_id(provider_message_id)?;
        let db = self.db.lock().unwrap_or_else(|e| e.into_inner());
        Self::close_inbound(&db, identity, provider_message_id, now)?;
        Ok(())
    }

    /// `accepted` to `done`. An update a restart already reported as interrupted stays so.
    fn close_inbound(db: &Connection, identity: &ChannelIdentity, provider_message_id: &str, now: i64) -> rusqlite::Result<usize> {
        db.execute(
            "UPDATE channel_inbox SET status='done',text='',terminal_at=?1
             WHERE kind=?2 AND account_id=?3 AND chat_id=?4 AND sender_id=?5
             AND provider_message_id=?6 AND status='accepted'",
            params![now, identity.kind.name(), identity.account_id, identity.chat_id,
                    identity.sender_id, provider_message_id],
        )
    }

    /// Queue the reply to an accepted inbound update and mark that update done, in one
    /// transaction: a crash leaves both or neither, so a restart never reports as interrupted a
    /// request whose reply goes out. Queues nothing when the update is no longer `accepted` (a
    /// restart already reported it).
    #[allow(clippy::too_many_arguments)]
    pub fn enqueue_answer(
        &self,
        identity: &ChannelIdentity,
        thread_id: Option<&str>,
        chunks: &[String],
        key: &str,
        now: i64,
        answers: &ChannelIdentity,
        provider_message_id: &str,
    ) -> Result<Vec<i64>> {
        answers.validate()?;
        check_id(provider_message_id)?;
        Self::check_parts(identity, thread_id, chunks, key)?;
        let mut db = self.db.lock().unwrap_or_else(|e| e.into_inner());
        let tx = Self::write_tx(&mut db)?;
        Self::prune_terminal_history(&tx, now)?;
        let ids = Self::insert_parts(&tx, self.text_key.as_deref(), identity, thread_id, chunks, key, now)?;
        if Self::close_inbound(&tx, answers, provider_message_id, now)? != 1 {
            bail!("The update this reply answers is no longer open");
        }
        tx.commit()?;
        Ok(ids)
    }

    /// On restart an accepted-but-incomplete turn is uncertain: it may have
    /// already used tools. Suppress automatic replay and ask the owner to
    /// resend instead of silently executing potentially non-idempotent work.
    pub fn mark_interrupted(&self, kind: ChannelKind, account: &str, now: i64) -> Result<usize> {
        check_id(account)?;
        let db = self.db.lock().unwrap_or_else(|e| e.into_inner());
        Ok(db.execute(
            "UPDATE channel_inbox SET status='interrupted',text='',terminal_at=?1
             WHERE kind=?2 AND account_id=?3 AND status='accepted'",
            params![now, kind.name(), account],
        )?)
    }

    /// A whole logical message is stored in a single transaction. A two-part
    /// reply cannot leave its prefix behind when the queue is almost full.
    /// Key is stable across caller retries (inbox ID), or random for one-off
    /// conversational responses. The suffix is deterministic per chunk.
    pub fn enqueue_parts(
        &self,
        identity: &ChannelIdentity,
        thread_id: Option<&str>,
        chunks: &[String],
        key: &str,
        now: i64,
    ) -> Result<Vec<i64>> {
        Self::check_parts(identity, thread_id, chunks, key)?;
        let mut db = self.db.lock().unwrap_or_else(|e| e.into_inner());
        let tx = Self::write_tx(&mut db)?;
        Self::prune_terminal_history(&tx, now)?;
        let ids = Self::insert_parts(&tx, self.text_key.as_deref(), identity, thread_id, chunks, key, now)?;
        tx.commit()?;
        Ok(ids)
    }

    fn check_parts(identity: &ChannelIdentity, thread_id: Option<&str>, chunks: &[String], key: &str) -> Result<()> {
        identity.validate()?;
        if let Some(thread) = thread_id { check_id(thread)?; }
        check_id(key)?;
        if key.len() > MAX_ID_LEN.saturating_sub(12) ||
            chunks.is_empty() || chunks.len() > 512 {
            bail!("Invalid logical outbound message");
        }
        for part in chunks { check_text(part)?; }
        Ok(())
    }

    fn insert_parts(
        tx: &rusqlite::Transaction<'_>,
        text_key: Option<&str>,
        identity: &ChannelIdentity,
        thread_id: Option<&str>,
        chunks: &[String],
        key: &str,
        now: i64,
    ) -> Result<Vec<i64>> {
        let keys: Vec<String> = (0..chunks.len())
            .map(|i| format!("{key}:{i}")).collect();
        let mut missing = 0;
        for (index, chunk_key) in keys.iter().enumerate() {
            let prior: Option<(String, String, String)> = tx.query_row(
                "SELECT chat_id,sender_id,text FROM channel_outbox
                 WHERE kind=?1 AND account_id=?2 AND idempotency_key=?3",
                params![identity.kind.name(), identity.account_id, chunk_key],
                |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
            ).optional()?;
            if let Some((chat,sender,stored)) = prior {
                let Ok(text) = Self::open_text(text_key, &stored) else {
                    bail!("Outbound key was reused for a queued message this key cannot read");
                };
                if chat != identity.chat_id || sender != identity.sender_id
                    || (!text.is_empty() && text != chunks[index]) {
                    bail!("Outbound key was reused for different message content or identity");
                }
            } else {
                missing += 1;
            }
        }
        let occupied: i64 = tx.query_row(
            "SELECT COUNT(*) FROM channel_outbox WHERE status IN ('pending','leased')",
            [], |r| r.get(0)
        )?;
        if occupied + missing > MAX_PENDING {
            bail!("Channel outbox lacks capacity for the complete reply");
        }
        let mut ids = Vec::with_capacity(chunks.len());
        for (text, chunk_key) in chunks.iter().zip(keys.iter()) {
            tx.execute(
                "INSERT OR IGNORE INTO channel_outbox
                 (kind,account_id,chat_id,sender_id,thread_id,text,idempotency_key,queued_at,next_attempt,message_key)
                 VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?8,?9)",
                params![identity.kind.name(), identity.account_id, identity.chat_id,
                        identity.sender_id, thread_id, Self::seal_text(text_key, text), chunk_key, now, key],
            )?;
            ids.push(tx.query_row(
                "SELECT id FROM channel_outbox
                 WHERE kind=?1 AND account_id=?2 AND idempotency_key=?3",
                params![identity.kind.name(), identity.account_id, chunk_key],
                |row| row.get(0),
            )?);
        }
        Ok(ids)
    }

    /// Compatibility API for one-part messages.
    pub fn enqueue(
        &self,
        identity: &ChannelIdentity,
        thread_id: Option<&str>,
        text: &str,
        key: &str,
        now: i64,
    ) -> Result<i64> {
        let parts = [text.to_owned()];
        Ok(self.enqueue_parts(identity, thread_id, &parts, key, now)?[0])
    }

    /// Lease messages atomically across processes. A crashed sender can retry
    /// only after its lease expires. Telegram does not offer idempotent sends,
    /// so a crash after provider acceptance but before ack can still repeat
    /// the message; every outbound action must remain non-high-impact.
    pub fn due(&self, kind: ChannelKind, account: &str, now: i64, limit: usize) -> Result<Vec<OutboundMessage>> {
        check_id(account)?;
        let lease = uuid::Uuid::new_v4().simple().to_string();
        let mut db = self.db.lock().unwrap_or_else(|e| e.into_inner());
        let tx = Self::write_tx(&mut db)?;
        let fetched: Vec<OutboundMessage> = {
            let mut stmt = tx.prepare(
                "SELECT id,chat_id,sender_id,thread_id,text,attempts
                 FROM channel_outbox
                 WHERE kind=?1 AND account_id=?2
                   AND status IN ('pending','leased') AND next_attempt<=?3
                   AND NOT EXISTS (
                     SELECT 1 FROM channel_outbox earlier
                     WHERE earlier.kind=channel_outbox.kind
                       AND earlier.account_id=channel_outbox.account_id
                       AND earlier.chat_id=channel_outbox.chat_id
                       AND earlier.id<channel_outbox.id
                       AND earlier.status IN ('pending','leased')
                   )
                 ORDER BY id LIMIT ?4"
            )?;
            let rows = stmt.query_map(params![kind.name(), account, now, limit.min(100) as i64], |row| {
                Ok(OutboundMessage {
                    id: row.get(0)?,
                    identity: ChannelIdentity {
                        kind,
                        account_id: account.to_string(),
                        chat_id: row.get(1)?,
                        sender_id: row.get(2)?,
                    },
                    thread_id: row.get(3)?,
                    text: row.get(4)?,
                    attempts: row.get(5)?,
                    lease: lease.clone(),
                })
            })?;
            rows.collect::<rusqlite::Result<Vec<_>>>()?
        };
        // Open each text before leasing. A row this key cannot read is given up whole, so a
        // provider is never handed ciphertext and the chat is not blocked behind it.
        let mut readable = Vec::with_capacity(fetched.len());
        for mut msg in fetched {
            match Self::open_text(self.text_key.as_deref(), &msg.text) {
                Ok(text) => {
                    msg.text = text;
                    readable.push(msg);
                }
                Err(()) => Self::fail_message(&tx, msg.id, now)?,
            }
        }
        let batch = readable;
        for msg in &batch {
            tx.execute(
                "UPDATE channel_outbox SET status='leased',next_attempt=?2,lease_token=?3 WHERE id=?1",
                params![msg.id, now.saturating_add(60), lease],
            )?;
        }
        tx.commit()?;
        Ok(batch)
    }

    /// Acknowledge only the named outbox row for the expected account.
    pub fn delivered(&self, id: i64, identity: &ChannelIdentity, lease: &str, message_id: Option<&str>, now: i64) -> Result<()> {
        identity.validate()?;
        if let Some(mid) = message_id {
            check_id(mid)?;
        }
        let db = self.db.lock().unwrap_or_else(|e| e.into_inner());
        db.execute(
            "UPDATE channel_outbox SET status='sent',text='',provider_message_id=?1,lease_token=NULL,terminal_at=?2
             WHERE id=?3 AND kind=?4 AND account_id=?5 AND chat_id=?6 AND sender_id=?7
             AND status='leased' AND lease_token=?8",
            params![message_id, now, id, identity.kind.name(), identity.account_id,
                    identity.chat_id, identity.sender_id, lease],
        )?;
        Ok(())
    }

    /// Reschedule a delivery that failed for a reason that may pass (network, 5xx, 429).
    /// `not_before` carries the provider's own retry-after, when it gave one. After
    /// `MAX_ATTEMPTS` the whole logical message is given up together.
    pub fn retry(&self, id: i64, identity: &ChannelIdentity, lease: &str, now: i64, not_before: Option<i64>) -> Result<RetryOutcome> {
        identity.validate()?;
        let mut db = self.db.lock().unwrap_or_else(|e| e.into_inner());
        let tx = Self::write_tx(&mut db)?;
        let Some(previous) = Self::held_attempts(&tx, id, identity, lease)? else {
            return Ok(RetryOutcome::NotHeld);
        };
        let next = previous + 1;
        let outcome = if next >= MAX_ATTEMPTS {
            Self::fail_message(&tx, id, now)?;
            RetryOutcome::GaveUp
        } else {
            let backoff = now.saturating_add(2_i64.pow(next.min(8) as u32).min(300));
            tx.execute(
                "UPDATE channel_outbox SET attempts=?1,next_attempt=?2,status='pending',lease_token=NULL WHERE id=?3",
                params![next, backoff.max(not_before.unwrap_or(0)), id],
            )?;
            RetryOutcome::Scheduled
        };
        tx.commit()?;
        Ok(outcome)
    }

    /// Try again later after a send that never reached the server (no connection at all). Such a
    /// try is not counted as an attempt: nothing was sent and nobody was asked. The message is
    /// given up only once it is a day old.
    pub fn retry_unreached(&self, id: i64, identity: &ChannelIdentity, lease: &str, now: i64) -> Result<RetryOutcome> {
        identity.validate()?;
        let mut db = self.db.lock().unwrap_or_else(|e| e.into_inner());
        let tx = Self::write_tx(&mut db)?;
        if Self::held_attempts(&tx, id, identity, lease)?.is_none() {
            return Ok(RetryOutcome::NotHeld);
        }
        let queued_at: i64 = tx.query_row("SELECT queued_at FROM channel_outbox WHERE id=?1", params![id], |row| row.get(0))?;
        let age = now.saturating_sub(queued_at);
        let outcome = if age >= GIVE_UP_AFTER_SECS {
            Self::fail_message(&tx, id, now)?;
            RetryOutcome::GaveUp
        } else {
            tx.execute(
                "UPDATE channel_outbox SET next_attempt=?1,status='pending',lease_token=NULL WHERE id=?2",
                params![now.saturating_add(age.clamp(5, 300)), id],
            )?;
            RetryOutcome::Scheduled
        };
        tx.commit()?;
        Ok(outcome)
    }

    /// Give up at once on a delivery the provider refused for good (a 4xx other than 429),
    /// together with the rest of its logical message.
    pub fn fail(&self, id: i64, identity: &ChannelIdentity, lease: &str, now: i64) -> Result<RetryOutcome> {
        identity.validate()?;
        let mut db = self.db.lock().unwrap_or_else(|e| e.into_inner());
        let tx = Self::write_tx(&mut db)?;
        if Self::held_attempts(&tx, id, identity, lease)?.is_none() {
            return Ok(RetryOutcome::NotHeld);
        }
        Self::fail_message(&tx, id, now)?;
        tx.commit()?;
        Ok(RetryOutcome::GaveUp)
    }

    fn held_attempts(tx: &rusqlite::Transaction<'_>, id: i64, identity: &ChannelIdentity, lease: &str) -> rusqlite::Result<Option<i64>> {
        tx.query_row(
            "SELECT attempts FROM channel_outbox WHERE id=?1 AND kind=?2
             AND account_id=?3 AND chat_id=?4 AND sender_id=?5 AND status='leased' AND lease_token=?6",
            params![id, identity.kind.name(), identity.account_id, identity.chat_id,
                    identity.sender_id, lease],
            |row| row.get(0),
        ).optional()
    }

    /// One-time migration safety: old gateway builds put approval questions
    /// into the persistent spool. They are never valid after a process restart;
    /// discard them before forwarding any queued outgoing messages.
    pub fn discard_stale_approval_prompts(&self, kind: ChannelKind, account: &str, now: i64) -> Result<usize> {
        check_id(account)?;
        // Text is sealed, so the match runs here on the opened text instead of a SQL LIKE. The
        // comparison is ASCII case-insensitive, as LIKE was.
        const PROMPT: &str = "heron wants permission (";
        let mut db = self.db.lock().unwrap_or_else(|e| e.into_inner());
        let tx = Self::write_tx(&mut db)?;
        let rows: Vec<(i64, String)> = tx
            .prepare(
                "SELECT id, text FROM channel_outbox
                 WHERE kind=?1 AND account_id=?2 AND status IN ('pending','leased')",
            )?
            .query_map(params![kind.name(), account], |r| Ok((r.get(0)?, r.get(1)?)))?
            .collect::<rusqlite::Result<_>>()?;
        let mut discarded = 0;
        for (id, stored) in rows {
            let Ok(text) = Self::open_text(self.text_key.as_deref(), &stored) else { continue };
            let head = text.get(..PROMPT.len()).unwrap_or("");
            if head.eq_ignore_ascii_case(PROMPT) {
                discarded += tx.execute(
                    "UPDATE channel_outbox SET status='failed',text='',terminal_at=?1 WHERE id=?2",
                    params![now, id],
                )?;
            }
        }
        tx.commit()?;
        Ok(discarded)
    }

    /// Local account revocation discards cached messages and unsent responses.
    /// Adapters must also revoke credentials and cancel in-flight work.
    pub fn purge_account(&self, kind: ChannelKind, account: &str) -> Result<()> {
        check_id(account)?;
        let mut db = self.db.lock().unwrap_or_else(|e| e.into_inner());
        let tx = Self::write_tx(&mut db)?;
        tx.execute(
            "DELETE FROM channel_inbox WHERE kind=?1 AND account_id=?2",
            params![kind.name(), account],
        )?;
        tx.execute(
            "DELETE FROM channel_outbox WHERE kind=?1 AND account_id=?2",
            params![kind.name(), account],
        )?;
        tx.commit()?;
        Ok(())
    }

    /// Discard legacy outbox rows that predate pairing-epoch scoping.
    pub fn purge_outbox_account(&self, kind: ChannelKind, account: &str) -> Result<usize> {
        check_id(account)?;
        let mut db = self.db.lock().unwrap_or_else(|e| e.into_inner());
        let tx = Self::write_tx(&mut db)?;
        let removed = tx.execute(
            "DELETE FROM channel_outbox WHERE kind=?1 AND account_id=?2",
            params![kind.name(), account],
        )?;
        tx.commit()?;
        Ok(removed)
    }

    /// Revoke all pairing-scoped outbox accounts belonging to one bot token.
    /// Inbound deduplication remains keyed by the token account itself.
    pub fn purge_outbox_account_prefix(&self, kind: ChannelKind, prefix: &str) -> Result<usize> {
        check_id(prefix)?;
        let mut db = self.db.lock().unwrap_or_else(|e| e.into_inner());
        let tx = Self::write_tx(&mut db)?;
        let removed = tx.execute(
            "DELETE FROM channel_outbox
             WHERE kind=?1 AND substr(account_id, 1, length(?2))=?2",
            params![kind.name(), prefix],
        )?;
        tx.commit()?;
        Ok(removed)
    }

    pub fn count_pending(&self) -> Result<i64> {
        let db = self.db.lock().unwrap_or_else(|e| e.into_inner());
        db.query_row("SELECT COUNT(*) FROM channel_outbox WHERE status IN ('pending','leased')", [], |r| r.get(0))
            .context("Cannot inspect channel outbox")
    }

    pub fn count_failed(&self) -> Result<i64> {
        let db = self.db.lock().unwrap_or_else(|e| e.into_inner());
        db.query_row("SELECT COUNT(*) FROM channel_outbox WHERE status='failed'", [], |r| r.get(0))
            .context("Cannot inspect failed channel deliveries")
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn owner() -> ChannelIdentity {
        ChannelIdentity {
            kind: ChannelKind::Telegram,
            account_id: "bot-1".into(),
            chat_id: "42".into(),
            sender_id: "42".into(),
        }
    }

    #[test]
    fn held_messages_outlive_a_restart_come_back_in_order_and_run_once() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("channels.db");
        let event = |n: i64| InboundMessage { identity: owner(), provider_message_id: n.to_string(), thread_id: None, text: format!("message {n}") };
        let store = ChannelStore::open(&path).unwrap();
        for n in 1..=MAX_HELD + 2 {
            assert_eq!(store.hold_inbound(&owner(), &event(n), n == 4, n).unwrap(), usize::from(n > MAX_HELD));
        }
        let mut stranger = owner();
        stranger.chat_id = "9".into();
        assert!(store.hold_inbound(&stranger, &event(99), false, 99).is_err());
        drop(store);

        let store = ChannelStore::open(&path).unwrap();
        assert_eq!(store.mark_interrupted(ChannelKind::Telegram, &owner().account_id, 200).unwrap(), 0, "a held message has not begun");
        assert_eq!((store.held_count(&owner()), store.held_count(&stranger)), (MAX_HELD as usize, 0));
        let (first, forwarded) = store.take_held(&owner()).unwrap().unwrap();
        assert_eq!((first.text.as_str(), forwarded), ("message 3", false));
        let (second, forwarded) = store.take_held(&owner()).unwrap().unwrap();
        assert_eq!((second.text.as_str(), forwarded), ("message 4", true));
        store.complete_inbound(&owner(), &second.provider_message_id, 201).unwrap();
        assert!(!store.accept_inbound(&owner(), &event(5), 202).unwrap(), "Telegram may send it again");
        drop(store);
        let store = ChannelStore::open(&path).unwrap();
        assert_eq!(store.mark_interrupted(ChannelKind::Telegram, &owner().account_id, 203).unwrap(), 1, "only the one that had begun");
        assert_eq!(store.held_count(&owner()), MAX_HELD as usize - 2);
    }

    #[test]
    fn a_worker_whose_lease_expired_cannot_undo_the_next_workers_ack() {
        let store = ChannelStore::in_memory().unwrap();
        let id = store.enqueue(&owner(), None, "hello", "one", 100).unwrap();
        let stale = store.due(ChannelKind::Telegram, "bot-1", 100, 1).unwrap().remove(0);
        let current = store.due(ChannelKind::Telegram, "bot-1", 161, 1).unwrap().remove(0);
        assert_eq!(store.retry(id, &owner(), &stale.lease, 161, None).unwrap(), RetryOutcome::NotHeld);
        assert_eq!(store.fail(id, &owner(), &stale.lease, 161).unwrap(), RetryOutcome::NotHeld);
        store.delivered(id, &owner(), &current.lease, Some("tg-1"), 161).unwrap();
        assert_eq!(store.count_pending().unwrap(), 0, "delivered once, not queued again");
        assert_eq!(store.count_failed().unwrap(), 0);
    }

    #[test]
    fn an_evening_without_network_does_not_lose_a_queued_reply() {
        let store = ChannelStore::in_memory().unwrap();
        store.enqueue(&owner(), None, "still here", "reply", 100).unwrap();
        // Three hours in which the server is never reached: far more tries than the attempt limit.
        let mut at = 100;
        let mut tries = 0;
        while at < 100 + 3 * 60 * 60 {
            let claim = store.due(ChannelKind::Telegram, "bot-1", at, 10).unwrap();
            if let Some(msg) = claim.first() {
                assert_eq!(store.retry_unreached(msg.id, &owner(), &msg.lease, at).unwrap(), RetryOutcome::Scheduled);
                tries += 1;
            }
            at += 60;
        }
        assert!(tries > MAX_ATTEMPTS, "{tries}");
        assert_eq!(store.count_failed().unwrap(), 0);
        // They were not counted, so the ten real attempts are all still there once it is reached.
        let claim = store.due(ChannelKind::Telegram, "bot-1", at + 300, 10).unwrap();
        assert_eq!((claim[0].text.as_str(), claim[0].attempts), ("still here", 0));
        assert_eq!(store.retry(claim[0].id, &owner(), &claim[0].lease, at + 300, None).unwrap(), RetryOutcome::Scheduled);
        // A day without any connection gives it up.
        let late = 100 + GIVE_UP_AFTER_SECS;
        let claim = store.due(ChannelKind::Telegram, "bot-1", late, 10).unwrap();
        assert_eq!(store.retry_unreached(claim[0].id, &owner(), &claim[0].lease, late).unwrap(), RetryOutcome::GaveUp);
    }

    #[test]
    fn a_reply_that_keeps_failing_is_given_up_whole_and_never_sent_tail_first() {
        let store = ChannelStore::in_memory().unwrap();
        store.enqueue_parts(&owner(), None, &["head".into(), "tail".into()], "reply", 100).unwrap();
        let mut at = 100;
        let mut outcome = RetryOutcome::Scheduled;
        for _ in 0..MAX_ATTEMPTS {
            let claim = store.due(ChannelKind::Telegram, "bot-1", at, 10).unwrap();
            assert_eq!(claim.len(), 1, "only the head is ever offered");
            assert_eq!(claim[0].text, "head");
            outcome = store.retry(claim[0].id, &owner(), &claim[0].lease, at, None).unwrap();
            at += 1000;
        }
        assert_eq!(outcome, RetryOutcome::GaveUp);
        assert!(store.due(ChannelKind::Telegram, "bot-1", at, 10).unwrap().is_empty());
        assert_eq!(store.count_failed().unwrap(), 2);
    }

    #[test]
    fn a_refused_reply_is_given_up_at_once_and_a_rate_limit_is_waited_out() {
        let store = ChannelStore::in_memory().unwrap();
        store.enqueue_parts(&owner(), None, &["a".into(), "b".into()], "refused", 100).unwrap();
        let claim = store.due(ChannelKind::Telegram, "bot-1", 100, 1).unwrap().remove(0);
        assert_eq!(store.fail(claim.id, &owner(), &claim.lease, 200).unwrap(), RetryOutcome::GaveUp);
        assert_eq!(store.count_failed().unwrap(), 2);

        store.enqueue(&owner(), None, "later", "limited", 200).unwrap();
        let claim = store.due(ChannelKind::Telegram, "bot-1", 200, 1).unwrap().remove(0);
        store.retry(claim.id, &owner(), &claim.lease, 200, Some(320)).unwrap();
        assert!(store.due(ChannelKind::Telegram, "bot-1", 319, 1).unwrap().is_empty());
        assert_eq!(store.due(ChannelKind::Telegram, "bot-1", 320, 1).unwrap().len(), 1);
    }

    #[test]
    fn two_processes_sharing_the_spool_wait_for_each_other_instead_of_failing_at_once() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("channels.db");
        ChannelStore::open(&path).unwrap();
        // Before the fix, about 35 of 1,200 operations failed after a millisecond. Under this much
        // contention a slow disk (Windows CI) can still starve a writer past busy_timeout; that is
        // the timeout working, so only a failure that did not wait it out counts.
        // Both processes start up first, as Heron's do, then work at the same time.
        let early = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        let started = std::sync::Arc::new(std::sync::Barrier::new(2));
        let workers: Vec<_> = (0..2)
            .map(|w| {
                let (path, early, started) = (path.clone(), early.clone(), started.clone());
                std::thread::spawn(move || {
                    let start = std::time::Instant::now();
                    let opened = ChannelStore::open(&path);
                    started.wait();
                    let store = match opened {
                        Ok(store) => store,
                        Err(e) => {
                            early.lock().unwrap().push(format!("open: {e:#} after {:?}", start.elapsed()));
                            return;
                        }
                    };
                    let timed = |what: &str, op: &dyn Fn() -> Result<()>| {
                        let start = std::time::Instant::now();
                        if let Err(e) = op() {
                            if start.elapsed() < std::time::Duration::from_secs(4) {
                                early.lock().unwrap().push(format!("{what}: {e:#} after {:?}", start.elapsed()));
                            }
                        }
                    };
                    for i in 0..300 {
                        timed("enqueue", &|| store.enqueue(&owner(), None, "hi", &format!("w{w}-{i}"), 0).map(|_| ()));
                        timed("due", &|| store.due(ChannelKind::Telegram, "bot-1", 0, 1).map(|_| ()));
                    }
                })
            })
            .collect();
        for w in workers {
            w.join().unwrap();
        }
        let early = early.lock().unwrap();
        assert!(early.is_empty(), "{} operations failed without waiting, first: {:?}", early.len(), early.first());
    }

    fn sqlite_error(code: std::os::raw::c_int) -> anyhow::Error {
        rusqlite::Error::SqliteFailure(rusqlite::ffi::Error::new(code), None).into()
    }

    #[test]
    fn only_a_busy_database_counts_as_busy() {
        assert!(is_busy(&sqlite_error(rusqlite::ffi::SQLITE_BUSY)));
        assert!(is_busy(&sqlite_error(rusqlite::ffi::SQLITE_LOCKED)));
        assert!(!is_busy(&sqlite_error(rusqlite::ffi::SQLITE_CONSTRAINT)));
        assert!(!is_busy(&anyhow::anyhow!("database is locked")));
    }

    #[test]
    fn busy_attempts_are_retried_within_the_budget_and_nothing_else_is() {
        // Time is the test's: a sleep moves a fake clock by exactly what it asked for, so how loaded
        // the machine is cannot change how many attempts fit in the budget.
        let base = std::time::Instant::now();
        let elapsed = std::cell::Cell::new(std::time::Duration::ZERO);
        let now = || base + elapsed.get();
        let sleep = |wait: std::time::Duration| elapsed.set(elapsed.get() + wait);
        let budget = std::time::Duration::from_millis(300);

        let mut calls = 0;
        let result = retry_while_busy(budget, now, sleep, || {
            calls += 1;
            if calls < 4 { Err(sqlite_error(rusqlite::ffi::SQLITE_BUSY)) } else { Ok(calls) }
        });
        assert_eq!(result.unwrap(), 4);
        assert_eq!(elapsed.get(), std::time::Duration::from_millis(75), "it waited between attempts only");

        elapsed.set(std::time::Duration::ZERO);
        let mut calls = 0;
        let other = retry_while_busy(budget, now, sleep, || -> Result<()> {
            calls += 1;
            Err(sqlite_error(rusqlite::ffi::SQLITE_CONSTRAINT))
        });
        assert!(other.is_err());
        assert_eq!(calls, 1, "a non-busy error was retried");
        assert_eq!(elapsed.get(), std::time::Duration::ZERO, "and was not waited for");

        elapsed.set(std::time::Duration::ZERO);
        let mut calls = 0;
        let stuck = retry_while_busy(budget, now, sleep, || -> Result<()> {
            calls += 1;
            Err(sqlite_error(rusqlite::ffi::SQLITE_BUSY))
        });
        assert!(stuck.is_err());
        // It gives up when the budget is spent, not before and not long after: attempts at 0, 25, ...
        // 300 ms.
        assert_eq!(elapsed.get(), budget);
        assert_eq!(calls, 13);
    }

    #[test]
    fn two_processes_upgrading_an_old_spool_at_once_both_open_it() {
        for _ in 0..20 {
            let dir = tempfile::tempdir().unwrap();
            let path = dir.path().join("channels.db");
            ChannelStore::open(&path).unwrap();
            crate::test_isolation::open_connection(&path).unwrap()
                .execute_batch("ALTER TABLE channel_outbox DROP COLUMN lease_token; ALTER TABLE channel_outbox DROP COLUMN message_key;")
                .unwrap();
            let go = std::sync::Arc::new(std::sync::Barrier::new(2));
            let openers: Vec<_> = (0..2)
                .map(|_| {
                    let (path, go) = (path.clone(), go.clone());
                    std::thread::spawn(move || {
                        go.wait();
                        ChannelStore::open(&path).map(|_| ()).map_err(|e| format!("{e:#}"))
                    })
                })
                .collect();
            for opener in openers {
                opener.join().unwrap().expect("a second Heron process failed to open a spool being upgraded");
            }
        }
    }

    #[test]
    fn opening_the_spool_waits_while_another_process_is_writing() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("channels.db");
        ChannelStore::open(&path).unwrap();
        // Another process in the middle of a commit: nobody may read or write until it finishes.
        let writer = crate::test_isolation::open_connection(&path).unwrap();
        writer.execute_batch("BEGIN EXCLUSIVE").unwrap();
        let release = std::thread::spawn(move || {
            std::thread::sleep(std::time::Duration::from_millis(300));
            writer.execute_batch("COMMIT").unwrap();
        });
        let opened = ChannelStore::open(&path);
        release.join().unwrap();
        opened.expect("a second Heron process could not open the spool while the first was writing");
    }

    #[test]
    fn replies_queued_before_the_upgrade_are_still_given_up_whole() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("channels.db");
        ChannelStore::open(&path).unwrap().enqueue_parts(&owner(), None, &["head".into(), "tail".into()], "old-reply", 100).unwrap();
        // What an older build left behind: no lease or message-key columns, and keys of every shape.
        let old = crate::test_isolation::open_connection(&path).unwrap();
        old.execute_batch("ALTER TABLE channel_outbox DROP COLUMN lease_token; ALTER TABLE channel_outbox DROP COLUMN message_key;").unwrap();
        for key in ["note:x1", "note:", ":0", "plain"] {
            old.execute(
                "INSERT INTO channel_outbox(kind,account_id,chat_id,sender_id,text,idempotency_key,queued_at,next_attempt)
                 VALUES ('telegram','bot-2','42','42','x',?1,100,100)",
                [key],
            ).unwrap();
        }
        drop(old);
        let store = ChannelStore::open(&path).unwrap();
        let raw = crate::test_isolation::open_connection(&path).unwrap();
        let keys: Vec<(String, Option<String>)> = raw
            .prepare("SELECT idempotency_key, message_key FROM channel_outbox ORDER BY id").unwrap()
            .query_map([], |r| Ok((r.get(0)?, r.get(1)?))).unwrap()
            .collect::<rusqlite::Result<_>>().unwrap();
        let some = |k: &str| Some(k.to_string());
        assert_eq!(keys, [
            ("old-reply:0".into(), some("old-reply")), ("old-reply:1".into(), some("old-reply")),
            ("note:x1".into(), None), ("note:".into(), None), (":0".into(), None), ("plain".into(), None),
        ]);
        let head = store.due(ChannelKind::Telegram, "bot-1", 100, 1).unwrap().remove(0);
        assert_eq!(head.text, "head");
        assert_eq!(store.fail(head.id, &owner(), &head.lease, 100).unwrap(), RetryOutcome::GaveUp);
        assert!(store.due(ChannelKind::Telegram, "bot-1", 100, 5).unwrap().is_empty(), "the tail was sent without its head");
        assert_eq!(store.count_failed().unwrap(), 2);
    }

    fn inbound(message_id: &str) -> InboundMessage {
        InboundMessage {
            identity: owner(),
            provider_message_id: message_id.into(),
            thread_id: None,
            text: "hello".into(),
        }
    }

    /// A reply and the update it answers are settled together: when marking the update done fails,
    /// no part of the reply is left queued, so a restart cannot send both it and the notice.
    #[test]
    fn a_reply_is_queued_only_together_with_closing_the_update_it_answers() {
        let store = ChannelStore::in_memory().unwrap();
        assert!(store.accept_inbound(&owner(), &inbound("update-1"), 100).unwrap());
        store.db.lock().unwrap().execute_batch(
            "CREATE TRIGGER reject_close BEFORE UPDATE ON channel_inbox
             BEGIN SELECT RAISE(ABORT, 'injected close failure'); END;",
        ).unwrap();
        let reply = ["head".to_string(), "tail".to_string()];
        assert!(store.enqueue_answer(&owner(), None, &reply, "reply-1", 101, &owner(), "update-1").is_err());
        assert_eq!(store.count_pending().unwrap(), 0, "the reply was queued without closing its update");

        store.db.lock().unwrap().execute_batch("DROP TRIGGER reject_close").unwrap();
        store.enqueue_answer(&owner(), None, &reply, "reply-1", 102, &owner(), "update-1").unwrap();
        assert_eq!(store.count_pending().unwrap(), 2);
        assert_eq!(store.mark_interrupted(ChannelKind::Telegram, "bot-1", 103).unwrap(), 0, "the update is done");
    }

    /// A late reply to an update a restart already reported as interrupted is not sent: the owner
    /// was told to resend, and getting both would be confusing.
    #[test]
    fn a_reply_to_an_update_already_reported_interrupted_is_not_queued() {
        let store = ChannelStore::in_memory().unwrap();
        assert!(store.accept_inbound(&owner(), &inbound("update-1"), 100).unwrap());
        assert_eq!(store.mark_interrupted(ChannelKind::Telegram, "bot-1", 101).unwrap(), 1);
        assert!(store.enqueue_answer(&owner(), None, &["late".to_string()], "late", 102, &owner(), "update-1").is_err());
        assert_eq!(store.count_pending().unwrap(), 0);
    }

    #[test]
    fn pairing_and_dedup_are_scoped_to_account_and_sender() {
        let store = ChannelStore::in_memory().unwrap();
        let expected = owner();
        let event = inbound("update-1");
        assert!(store.accept_inbound(&expected, &event, 123).unwrap());
        assert!(!store.accept_inbound(&expected, &event, 123).unwrap());
        let mut spoofed = event.clone();
        spoofed.identity.sender_id = "attacker".into();
        assert!(store.accept_inbound(&expected, &spoofed, 124).is_err());
        let mut other_account = expected.clone();
        other_account.account_id = "bot-2".into();
        let mut other_event = event.clone();
        other_event.identity = other_account.clone();
        assert!(store.accept_inbound(&other_account, &other_event, 125).unwrap());
        store.complete_inbound(&expected, "update-1", 124).unwrap();
    }

    #[test]
    fn durable_retries_ack_and_revoke_are_isolated() {
        let store = ChannelStore::in_memory().unwrap();
        let expected = owner();
        let id = store.enqueue(&expected, None, "Hello!", "reply-1", 100).unwrap();
        assert_eq!(store.enqueue(&expected, None, "Hello!", "reply-1", 100).unwrap(), id);
        let claim = store.due(ChannelKind::Telegram, "bot-1", 100, 10).unwrap();
        assert_eq!(claim.len(), 1);
        store.retry(id, &expected, &claim[0].lease, 100, None).unwrap();
        assert_eq!(store.due(ChannelKind::Telegram, "bot-1", 100, 10).unwrap().len(), 0);
        let again = store.due(ChannelKind::Telegram, "bot-1", 102, 10).unwrap();
        assert_eq!(again[0].attempts, 1);
        let mut wrong = expected.clone();
        wrong.account_id = "bot-2".into();
        store.delivered(id, &wrong, &again[0].lease, Some("remote-id"), 102).unwrap();
        assert_eq!(store.count_pending().unwrap(), 1);
        store.delivered(id, &expected, &again[0].lease, Some("remote-id"), 102).unwrap();
        assert_eq!(store.count_pending().unwrap(), 0);
        let second = store.enqueue(&expected, None, "Reply", "reply-2", 100).unwrap();
        for i in 0..MAX_ATTEMPTS {
            let at = 100 + i * 1000;
            let claimed = store.due(ChannelKind::Telegram, "bot-1", at, 10).unwrap();
            assert_eq!(claimed.len(), 1);
            assert_eq!(claimed[0].id, second);
            store.retry(second, &expected, &claimed[0].lease, at, None).unwrap();
        }
        assert_eq!(store.count_failed().unwrap(), 1);
        store.purge_account(ChannelKind::Telegram, "bot-1").unwrap();
        assert_eq!(store.count_failed().unwrap(), 0);
    }

    #[test]
    fn leased_outbox_cannot_be_claimed_twice_until_expiry() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("channels.db");
        let first = ChannelStore::open(&path).unwrap();
        let second = ChannelStore::open(&path).unwrap();
        let owner = owner();
        let id = first.enqueue(&owner, None, "hello", "one", 100).unwrap();
        assert_eq!(first.due(ChannelKind::Telegram, "bot-1", 100, 3).unwrap().len(), 1);
        assert!(second.due(ChannelKind::Telegram, "bot-1", 100, 3).unwrap().is_empty());
        assert!(second.due(ChannelKind::Telegram, "bot-1", 159, 3).unwrap().is_empty());
        let reclaimed = second.due(ChannelKind::Telegram, "bot-1", 160, 3).unwrap();
        assert_eq!(reclaimed.len(), 1);
        first.delivered(id, &owner, &reclaimed[0].lease, Some("remote-1"), 160).unwrap();
        assert_eq!(first.count_pending().unwrap(), 0);
    }

    #[test]
    fn interrupted_requests_are_not_replayed_automatically() {
        let store = ChannelStore::in_memory().unwrap();
        let owner = owner();
        store.accept_inbound(&owner, &inbound("u1"), 100).unwrap();
        assert_eq!(store.mark_interrupted(ChannelKind::Telegram, "bot-1", 101).unwrap(), 1);
        assert_eq!(store.mark_interrupted(ChannelKind::Telegram, "bot-1", 101).unwrap(), 0);
        assert!(!store.accept_inbound(&owner, &inbound("u1"), 101).unwrap());
    }

    #[test]
    fn partial_multi_chunk_queue_admission_rolls_back_completely() {
        let q = ChannelStore::in_memory().unwrap();
        let identity = owner();
        // Use direct insertion to reproduce the edge at max capacity without
        // allocating hundreds of large chunks.
        {
            let db = q.db.lock().unwrap();
            for i in 0..(MAX_PENDING - 1) {
                db.execute(
                    "INSERT INTO channel_outbox(kind,account_id,chat_id,sender_id,
                    thread_id,text,idempotency_key,queued_at,next_attempt)
                    VALUES ('telegram','bot-1','42','42',NULL,'p',?1,100,100)",
                    [format!("fill-{i}")],
                ).unwrap();
            }
        }
        assert!(q.enqueue_parts(&identity, None,
            &["one".into(), "two".into()], "logical", 100).is_err());
        let db = q.db.lock().unwrap();
        let count: i64 = db.query_row(
            "SELECT COUNT(*) FROM channel_outbox WHERE idempotency_key LIKE 'logical:%'",
            [], |r| r.get(0)
        ).unwrap();
        assert_eq!(count, 0, "no partial reply should be committed");
    }

    #[test]
    fn a_delayed_first_chunk_blocks_later_chunks_in_the_same_chat() {
        let q = ChannelStore::in_memory().unwrap();
        let identity = owner();
        let ids = q.enqueue_parts(&identity, None,
            &["first".into(), "second".into()], "reply", 100).unwrap();
        let head = q.due(ChannelKind::Telegram, "bot-1", 100, 40).unwrap();
        assert_eq!(head.len(), 1);
        q.retry(ids[0], &identity, &head[0].lease, 100, None).unwrap();
        assert!(q.due(ChannelKind::Telegram, "bot-1", 101, 40).unwrap().is_empty());
        let retried = q.due(ChannelKind::Telegram, "bot-1", 102, 40).unwrap();
        assert_eq!(retried.len(), 1);
        assert_eq!(retried[0].id, ids[0]);
        q.delivered(ids[0], &identity, &retried[0].lease, Some("tg-1"), 100).unwrap();
        let second = q.due(ChannelKind::Telegram, "bot-1", 103, 40).unwrap();
        assert_eq!(second.len(), 1);
        assert_eq!(second[0].id, ids[1]);
    }

    #[test]
    fn stale_approval_prompts_are_discarded_before_reconnect() {
        let spool = ChannelStore::in_memory().unwrap();
        let owner = owner();
        let sent = spool.enqueue(&owner, None, "Heron wants permission (write_file):\\nReply yes or no.",
            "old-approval", 100).unwrap();
        let ordinary = spool.enqueue(&owner, None, "Ordinary notification", "safe-notice", 100).unwrap();
        assert_eq!(spool.discard_stale_approval_prompts(ChannelKind::Telegram, "bot-1", 101).unwrap(), 1);
        let terminal_at: Option<i64> = spool.db.lock().unwrap().query_row(
            "SELECT terminal_at FROM channel_outbox WHERE id=?1", [sent], |row| row.get(0)
        ).unwrap();
        assert_eq!(terminal_at, Some(101));
        let due = spool.due(ChannelKind::Telegram, "bot-1", 100, 4).unwrap();
        assert_eq!(due.len(), 1);
        assert_eq!(due[0].id, ordinary);
        assert_ne!(due[0].id, sent);
    }

    #[test]
    fn persistence_prevents_replaying_accepted_updates() {
        let dir = tempfile::tempdir().unwrap();
        let db = dir.path().join("channels.db");
        let expected = owner();
        {
            let store = ChannelStore::open(&db).unwrap();
            assert!(store.accept_inbound(&expected, &inbound("u9"), 100).unwrap());
            store.enqueue(&expected, None, "Hi", "response-u9", 100).unwrap();
        }
        let reopened = ChannelStore::open(&db).unwrap();
        assert!(!reopened.accept_inbound(&expected, &inbound("u9"), 101).unwrap());
        assert_eq!(reopened.count_pending().unwrap(), 1);
    }

    #[cfg(unix)]
    #[test]
    fn opens_spool_through_a_symlinked_parent_directory() {
        use std::os::unix::fs::symlink;

        let temp = tempfile::tempdir().unwrap();
        let real = temp.path().join("real");
        let alias = temp.path().join("alias");
        std::fs::create_dir(&real).unwrap();
        symlink(&real, &alias).unwrap();

        let _store = ChannelStore::open(&alias.join("channels.db")).unwrap();
        assert!(real.join("channels.db").is_file());
    }

    #[cfg(unix)]
    #[test]
    fn spool_permissions_apply_to_the_open_inode_not_a_replaced_symlink() {
        use std::os::unix::fs::{symlink, PermissionsExt};

        let temp = tempfile::tempdir().unwrap();
        let path = temp.path().join("channels.db");
        let victim = temp.path().join("victim.txt");
        std::fs::write(&path, b"spool").unwrap();
        std::fs::write(&victim, b"private").unwrap();
        std::fs::set_permissions(&victim, std::fs::Permissions::from_mode(0o644)).unwrap();

        let file = open_private_spool_file(&path).unwrap();
        std::fs::remove_file(&path).unwrap();
        symlink(&victim, &path).unwrap();

        set_private_spool_permissions(&file).unwrap();
        assert_eq!(
            std::fs::metadata(&victim).unwrap().permissions().mode() & 0o777,
            0o644,
            "replacing the spool pathname must not chmod the symlink target"
        );
    }

    /// Run by `preparing_the_spool_again_keeps_another_connections_lock` in a second process, where
    /// this process's locks are someone else's. Passes only while the spool is locked.
    #[cfg(unix)]
    #[test]
    #[ignore = "helper: needs HERON_TEST_LOCKED_SPOOL, set by the test that starts it"]
    fn the_spool_is_locked_by_another_process() {
        let Some(path) = std::env::var_os("HERON_TEST_LOCKED_SPOOL") else { return };
        let db = crate::test_isolation::open_connection(path).unwrap();
        db.busy_timeout(std::time::Duration::ZERO).unwrap();
        let refused = db.execute_batch("BEGIN EXCLUSIVE").expect_err("another process took the spool while a connection was reading it");
        assert_eq!(refused.sqlite_error_code(), Some(rusqlite::ErrorCode::DatabaseBusy), "{refused}");
    }

    #[cfg(unix)]
    #[test]
    fn preparing_the_spool_again_keeps_another_connections_lock() {
        use std::os::unix::fs::PermissionsExt;

        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("channels.db");
        let reader = ChannelStore::open(&path).unwrap();
        // A read in progress holds a lock on the file, as the gateway's connection does mid-work.
        let db = reader.db.lock().unwrap();
        db.execute_batch("BEGIN").unwrap();
        let _: i64 = db.query_row("SELECT COUNT(*) FROM channel_inbox", [], |r| r.get(0)).unwrap();
        // Another process still finds the spool locked. Its own run must have happened: a filter
        // that matches no test also exits with success.
        let still_locked = |after: &str| {
            let other_process = std::process::Command::new(std::env::current_exe().unwrap())
                .args(["--exact", "channel::tests::the_spool_is_locked_by_another_process", "--ignored", "--nocapture"])
                .env("HERON_TEST_LOCKED_SPOOL", &path)
                .output()
                .unwrap();
            let said = String::from_utf8_lossy(&other_process.stdout).to_string();
            assert!(other_process.status.success() && said.contains("1 passed"), "the reader's lock was dropped by {after}:\n{said}");
        };

        // The settings handlers open the spool again in the same process. This is the part of
        // that open which runs before SQLite waits its turn for the lock.
        prepare_private_spool(&path).unwrap();
        still_locked("opening a private spool again");

        // Its mode was widened from outside while the gateway is connected.
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o644)).unwrap();
        prepare_private_spool(&path).unwrap();
        assert_eq!(std::fs::metadata(&path).unwrap().permissions().mode() & 0o777, 0o600);
        still_locked("making the spool private again");

        // A hard link appeared: refused, and refusing it is not what lets another process in.
        std::fs::hard_link(&path, dir.path().join("link.db")).unwrap();
        let refused = prepare_private_spool(&path).expect_err("a hard-linked spool is refused");
        assert!(refused.to_string().contains("hard-linked"), "{refused}");
        still_locked("refusing a hard-linked spool");
        db.execute_batch("COMMIT").unwrap();
    }

    #[cfg(unix)]
    #[test]
    fn a_spool_with_a_wide_mode_is_made_private_and_a_private_one_is_not_reopened() {
        use std::os::unix::fs::PermissionsExt;

        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("channels.db");
        drop(ChannelStore::open(&path).unwrap());
        let mode = |path: &Path| std::fs::metadata(path).unwrap().permissions().mode() & 0o777;
        assert_eq!(mode(&path), 0o600, "a new spool is private");

        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o644)).unwrap();
        drop(ChannelStore::open(&path).unwrap());
        assert_eq!(mode(&path), 0o600, "a spool from an older Heron is made private");

        // A hard link is still refused, private or not.
        let link = dir.path().join("link.db");
        std::fs::hard_link(&path, &link).unwrap();
        let refused = ChannelStore::open(&path).err().expect("a hard-linked spool is refused");
        assert!(refused.to_string().contains("hard-linked"), "{refused}");
    }

    #[cfg(windows)]
    #[test]
    fn rejects_hard_linked_spool_paths() {
        let temp = tempfile::tempdir().unwrap();
        let victim = temp.path().join("victim.txt");
        let spool = temp.path().join("channels.db");
        std::fs::write(&victim, b"not a channel database").unwrap();
        std::fs::hard_link(&victim, &spool).unwrap();

        assert!(ChannelStore::open(&spool).is_err());
        assert_eq!(
            std::fs::read(&victim).unwrap(),
            b"not a channel database",
            "a hard-linked spool must be rejected before SQLite can modify its target"
        );
    }

    #[cfg(unix)]
    #[test]
    fn rejects_symlinked_spool_paths() {
        use std::os::unix::fs::symlink;
        let temp = tempfile::tempdir().unwrap();
        let target = temp.path().join("unrelated.sqlite3");
        std::fs::write(&target, b"not a spool").unwrap();
        let alias = temp.path().join("channels.db");
        symlink(&target, &alias).unwrap();
        assert!(ChannelStore::open(&alias).is_err());
        assert_eq!(std::fs::read(&target).unwrap(), b"not a spool");
    }

    #[test]
    fn invalid_id_and_messages_are_rejected() {
        let store = ChannelStore::in_memory().unwrap();
        let mut bad = inbound("");
        assert!(store.accept_inbound(&owner(), &bad, 1).is_err());
        bad.provider_message_id = "one".into();
        bad.text = "x".repeat(MAX_TEXT_BYTES + 1);
        assert!(store.accept_inbound(&owner(), &bad, 1).is_err());
        assert!(store.enqueue(&owner(), None, "ok", "", 1).is_err());
    }
    #[test]
    fn terminal_history_retention_starts_when_work_becomes_terminal() {
        let store = ChannelStore::in_memory().unwrap();
        let identity = owner();
        let terminal_at = 200_000_000;
        let admitted_at = terminal_at - TERMINAL_HISTORY_RETENTION_SECS - 10;

        store.accept_inbound(&identity, &inbound("long-running"), admitted_at).unwrap();
        store.complete_inbound(&identity, "long-running", terminal_at).unwrap();

        let old_id = store.enqueue(&identity, None, "delayed reply", "delayed-key", admitted_at).unwrap();
        let claim = store.due(ChannelKind::Telegram, "bot-1", terminal_at, 1).unwrap().remove(0);
        store.delivered(old_id, &identity, &claim.lease, Some("remote-delayed"), terminal_at).unwrap();
        {
            let db = store.db.lock().unwrap();
            let state: (String, Option<i64>) = db.query_row(
                "SELECT status, terminal_at FROM channel_outbox WHERE id=?1",
                [old_id], |row| Ok((row.get(0)?, row.get(1)?))
            ).unwrap();
            assert_eq!(state, ("sent".into(), Some(terminal_at)));
        }

        // Admission was older than 30 days, but completion/delivery happened now.
        // Both terminal dedupe keys must survive for a full 30 days after that transition.
        let before_expiry = terminal_at + TERMINAL_HISTORY_RETENTION_SECS - 1;
        assert!(store.accept_inbound(&identity, &inbound("before-expiry"), before_expiry).unwrap());
        assert_eq!(store.enqueue(&identity, None, "delayed reply", "delayed-key", before_expiry).unwrap(), old_id);
        {
            let db = store.db.lock().unwrap();
            let inbound_count: i64 = db.query_row(
                "SELECT COUNT(*) FROM channel_inbox WHERE provider_message_id='long-running'",
                [], |row| row.get(0)
            ).unwrap();
            let outbound_count: i64 = db.query_row(
                "SELECT COUNT(*) FROM channel_outbox WHERE idempotency_key='delayed-key:0'",
                [], |row| row.get(0)
            ).unwrap();
            assert_eq!(inbound_count, 1);
            assert_eq!(outbound_count, 1);
        }

        let after_expiry = terminal_at + TERMINAL_HISTORY_RETENTION_SECS + 1;
        assert!(store.accept_inbound(&identity, &inbound("after-expiry"), after_expiry).unwrap());
        assert!(store.accept_inbound(&identity, &inbound("long-running"), after_expiry).unwrap());
        {
            let db = store.db.lock().unwrap();
            let remaining: i64 = db.query_row(
                "SELECT COUNT(*) FROM channel_outbox WHERE id=?1", [old_id], |row| row.get(0)
            ).unwrap();
            assert_eq!(remaining, 0, "expired terminal outbound history should be pruned");
        }
        let replacement_id = store.enqueue(&identity, None, "delayed reply", "delayed-key", after_expiry).unwrap();
        let (status, terminal_at, queued_at): (String, Option<i64>, i64) = store.db.lock().unwrap().query_row(
            "SELECT status, terminal_at, queued_at FROM channel_outbox WHERE id=?1",
            [replacement_id], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?))
        ).unwrap();
        assert_eq!(status, "pending");
        assert_eq!(terminal_at, None);
        assert_eq!(queued_at, after_expiry);
        let _ = old_id; // SQLite may reuse the deleted highest ROWID.
    }

    #[test]
    fn legacy_terminal_rows_get_a_full_retention_window_after_migration() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("channels.db");
        let identity = owner();
        let recent_completion = crate::util::now_ts() - 5;
        let old_admission = recent_completion - TERMINAL_HISTORY_RETENTION_SECS - 10;
        let outbound_id;
        {
            let store = ChannelStore::open(&path).unwrap();
            store.accept_inbound(&identity, &inbound("legacy-inbound"), old_admission).unwrap();
            store.complete_inbound(&identity, "legacy-inbound", recent_completion).unwrap();
            outbound_id = store.enqueue(&identity, None, "legacy reply", "legacy-outbound", old_admission).unwrap();
            let claim = store.due(ChannelKind::Telegram, "bot-1", recent_completion, 1).unwrap().remove(0);
            store.delivered(outbound_id, &identity, &claim.lease, Some("legacy-remote"), recent_completion).unwrap();
        }
        // Simulate the schema immediately before terminal_at was introduced.
        crate::test_isolation::open_connection(&path).unwrap().execute_batch(
            "DROP INDEX IF EXISTS idx_channel_inbox_terminal_at;
             DROP INDEX IF EXISTS idx_channel_outbox_terminal_at;
             ALTER TABLE channel_inbox DROP COLUMN terminal_at;
             ALTER TABLE channel_outbox DROP COLUMN terminal_at;"
        ).unwrap();

        let migration_started = crate::util::now_ts();
        let migrated = ChannelStore::open(&path).unwrap();
        let (inbound_terminal, outbound_terminal): (i64, i64) = {
            let db = migrated.db.lock().unwrap();
            let inbound_terminal = db.query_row(
                "SELECT terminal_at FROM channel_inbox WHERE provider_message_id='legacy-inbound'",
                [], |row| row.get(0)
            ).unwrap();
            let outbound_terminal = db.query_row(
                "SELECT terminal_at FROM channel_outbox WHERE id=?1",
                [outbound_id], |row| row.get(0)
            ).unwrap();
            (inbound_terminal, outbound_terminal)
        };
        assert!(inbound_terminal >= migration_started);
        assert!(outbound_terminal >= migration_started);

        let after_migration = crate::util::now_ts() + 1;
        assert!(!migrated.accept_inbound(&identity, &inbound("legacy-inbound"), after_migration).unwrap(),
            "the migrated provider ID must still deduplicate");
        assert_eq!(
            migrated.enqueue(&identity, None, "legacy reply", "legacy-outbound", after_migration).unwrap(),
            outbound_id,
            "the migrated idempotency key must still deduplicate"
        );
    }

    #[test]
    fn terminal_outbox_chunks_are_pruned_only_as_a_complete_expired_group() {
        let store = ChannelStore::in_memory().unwrap();
        let identity = owner();
        let admitted_at = 200_000_000;
        let after_head_expiry = admitted_at + TERMINAL_HISTORY_RETENTION_SECS + 10;
        let ids = store.enqueue_parts(
            &identity, None, &["head".into(), "tail".into()], "logical-reply", admitted_at
        ).unwrap();
        let head = store.due(ChannelKind::Telegram, "bot-1", admitted_at, 1).unwrap().remove(0);
        assert_eq!(head.id, ids[0]);
        store.delivered(ids[0], &identity, &head.lease, Some("head-remote"), admitted_at).unwrap();

        // The head is older than retention, but the tail is still active. A write
        // must not prune part of the logical reply or let a retry reinsert its head.
        store.accept_inbound(&identity, &inbound("trigger-retention"), after_head_expiry).unwrap();
        let replay = store.enqueue_parts(
            &identity, None, &["head".into(), "tail".into()], "logical-reply", after_head_expiry
        ).unwrap();
        assert_eq!(replay, ids, "retry must reuse both original chunk rows");
        let tail = store.due(ChannelKind::Telegram, "bot-1", after_head_expiry, 10).unwrap();
        assert_eq!(tail.len(), 1);
        assert_eq!(tail[0].id, ids[1], "the existing tail must remain next; no new head may be inserted");
        store.delivered(ids[1], &identity, &tail[0].lease, Some("tail-remote"), after_head_expiry).unwrap();

        let after_group_expiry = after_head_expiry + TERMINAL_HISTORY_RETENTION_SECS + 1;
        store.accept_inbound(&identity, &inbound("trigger-group-expiry"), after_group_expiry).unwrap();
        let remaining: i64 = store.db.lock().unwrap().query_row(
            "SELECT COUNT(*) FROM channel_outbox WHERE message_key='logical-reply'",
            [], |row| row.get(0)
        ).unwrap();
        assert_eq!(remaining, 0, "all chunks should be pruned after the entire logical reply expires");
    }

    #[test]
    fn terminal_history_is_pruned_after_retention_without_removing_active_rows() {
        let store = ChannelStore::in_memory().unwrap();
        let now = 200_000_000;
        let cutoff = now - TERMINAL_HISTORY_RETENTION_SECS;
        let old_at = cutoff - 1;
        let recent_at = cutoff + 10;
        let identity = owner();

        // Completed inbound IDs and delivered outbound keys are terminal history.
        store.accept_inbound(&identity, &inbound("old-update"), old_at).unwrap();
        store.complete_inbound(&identity, "old-update", old_at).unwrap();
        store.accept_inbound(&identity, &inbound("recent-update"), recent_at).unwrap();
        store.complete_inbound(&identity, "recent-update", recent_at).unwrap();

        let old_id = store.enqueue(&identity, None, "old reply", "old-key", old_at).unwrap();
        let old_claim = store.due(ChannelKind::Telegram, "bot-1", old_at, 1).unwrap().remove(0);
        store.delivered(old_id, &identity, &old_claim.lease, Some("old-remote"), old_at).unwrap();

        let recent_id = store.enqueue(&identity, None, "recent reply", "recent-key", recent_at).unwrap();
        let recent_claim = store.due(ChannelKind::Telegram, "bot-1", recent_at, 1).unwrap().remove(0);
        store.delivered(recent_id, &identity, &recent_claim.lease, Some("recent-remote"), recent_at).unwrap();

        // These old rows are not terminal and must survive cleanup.
        store.accept_inbound(&identity, &inbound("still-accepted"), old_at).unwrap();
        let pending_id = store.enqueue(&identity, None, "pending reply", "pending-key", old_at).unwrap();

        // A new inbound event runs retention cleanup for both journals.
        assert!(store.accept_inbound(&identity, &inbound("trigger"), now).unwrap());
        {
            let db = store.db.lock().unwrap();
            let inbox_count = |id: &str| db.query_row(
                "SELECT COUNT(*) FROM channel_inbox WHERE provider_message_id=?1",
                [id], |row| row.get::<_, i64>(0)
            ).unwrap();
            let outbox_count = |key: &str| db.query_row(
                "SELECT COUNT(*) FROM channel_outbox WHERE idempotency_key=?1",
                [key], |row| row.get::<_, i64>(0)
            ).unwrap();
            assert_eq!(inbox_count("old-update"), 0);
            assert_eq!(inbox_count("recent-update"), 1);
            assert_eq!(inbox_count("still-accepted"), 1);
            assert_eq!(outbox_count("old-key:0"), 0);
            assert_eq!(outbox_count("recent-key:0"), 1);
            assert_eq!(outbox_count("pending-key:0"), 1);
        }

        // Deduplication is preserved inside the retention window; after expiry the old
        // provider ID/key may be accepted again, as documented.
        assert!(store.accept_inbound(&identity, &inbound("old-update"), now + 1).unwrap());
        assert!(!store.accept_inbound(&identity, &inbound("recent-update"), now + 1).unwrap());
        assert_ne!(store.enqueue(&identity, None, "old reply", "old-key", now + 2).unwrap(), old_id);
        assert_eq!(store.enqueue(&identity, None, "recent reply", "recent-key", now + 2).unwrap(), recent_id);
        assert_eq!(store.enqueue(&identity, None, "pending reply", "pending-key", now + 2).unwrap(), pending_id);
    }


    // ---------- message text encrypted at rest ----------

    const KEY_A: &str = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
    const KEY_B: &str = "fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210";

    fn raw_texts(store: &ChannelStore, table: &str) -> Vec<String> {
        let db = store.db.lock().unwrap();
        let mut st = db.prepare(&format!("SELECT text FROM {table} ORDER BY rowid")).unwrap();
        st.query_map([], |r| r.get(0)).unwrap().collect::<rusqlite::Result<Vec<String>>>().unwrap()
    }

    fn secret_inbound(message_id: &str, text: &str) -> InboundMessage {
        InboundMessage { text: text.into(), ..inbound(message_id) }
    }

    #[test]
    fn message_text_is_sealed_on_disk_and_reads_back_whole() {
        let store = ChannelStore::in_memory_with_key(KEY_A).unwrap();
        assert!(store.accept_inbound(&owner(), &secret_inbound("u1", "my bank PIN is 4321"), 100).unwrap());
        let parts = ["first SECRET part".to_string(), "second SECRET part".to_string()];
        store.enqueue_parts(&owner(), None, &parts, "reply", 100).unwrap();
        for table in ["channel_inbox", "channel_outbox"] {
            for text in raw_texts(&store, table) {
                assert!(text.starts_with("enc1:"), "{table} kept plaintext: {text}");
                assert!(!text.contains("SECRET") && !text.contains("4321"), "{table} leaked: {text}");
            }
        }
        // The same chunks queued again are recognised through the cipher (random nonces differ).
        store.enqueue_parts(&owner(), None, &parts, "reply", 100).unwrap();
        assert_eq!(store.count_pending().unwrap(), 2);
        let changed = ["first SECRET part".to_string(), "edited".to_string()];
        assert!(store.enqueue_parts(&owner(), None, &changed, "reply", 100).is_err());
        let head = store.due(ChannelKind::Telegram, "bot-1", 100, 5).unwrap();
        assert_eq!(head.len(), 1);
        assert_eq!(head[0].text, "first SECRET part");
        store.delivered(head[0].id, &owner(), &head[0].lease, Some("tg-1"), 100).unwrap();
        let tail = store.due(ChannelKind::Telegram, "bot-1", 100, 5).unwrap();
        assert_eq!(tail[0].text, "second SECRET part");
    }

    #[test]
    fn opening_an_old_spool_seals_its_plaintext_once_and_keeps_it_readable() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("channels.db");
        drop(ChannelStore::open(&path).unwrap());
        {
            let conn = crate::test_isolation::open_connection(&path).unwrap();
            conn.execute_batch(
                "INSERT INTO channel_inbox(kind,account_id,chat_id,sender_id,provider_message_id,text,received_at)
                   VALUES ('telegram','bot-1','42','42','u1','legacy inbound SECRET',100);
                 INSERT INTO channel_outbox(kind,account_id,chat_id,sender_id,text,idempotency_key,queued_at,next_attempt,message_key)
                   VALUES ('telegram','bot-1','42','42','legacy reply SECRET','old:0',100,100,'old');
                 INSERT INTO channel_outbox(kind,account_id,chat_id,sender_id,text,idempotency_key,queued_at,next_attempt,status,terminal_at)
                   VALUES ('telegram','bot-1','42','42','','done:0',90,90,'sent',95);",
            ).unwrap();
        }
        let first = ChannelStore::open(&path).unwrap();
        let inbox = raw_texts(&first, "channel_inbox");
        let outbox = raw_texts(&first, "channel_outbox");
        assert!(inbox[0].starts_with("enc1:") && !inbox[0].contains("SECRET"));
        assert!(outbox[0].starts_with("enc1:") && !outbox[0].contains("SECRET"));
        assert_eq!(outbox[1], "", "the empty text of a terminal row is left alone");
        drop(first);
        let second = ChannelStore::open(&path).unwrap();
        assert_eq!(raw_texts(&second, "channel_inbox"), inbox, "a second open re-sealed sealed rows");
        assert_eq!(raw_texts(&second, "channel_outbox"), outbox, "a second open re-sealed sealed rows");
        let key = crate::config::Config::database_key(dir.path()).unwrap();
        assert_eq!(crate::fieldcrypt::open(&key, &inbox[0]), "legacy inbound SECRET");
        let due = second.due(ChannelKind::Telegram, "bot-1", 100, 5).unwrap();
        assert_eq!(due.len(), 1);
        assert_eq!(due[0].text, "legacy reply SECRET");
        // A queued reply retried by its caller after the upgrade still matches its old row.
        let parts = ["legacy reply SECRET".to_string()];
        second.enqueue_parts(&owner(), None, &parts, "old", 101).unwrap();
        assert_eq!(second.count_pending().unwrap(), 1);
    }

    #[test]
    fn plaintext_rows_still_read_during_the_transition() {
        let store = ChannelStore::in_memory_with_key(KEY_A).unwrap();
        {
            // A row written by an older process sharing the spool, after this one migrated.
            let db = store.db.lock().unwrap();
            db.execute(
                "INSERT INTO channel_outbox(kind,account_id,chat_id,sender_id,text,idempotency_key,queued_at,next_attempt,message_key)
                 VALUES ('telegram','bot-1','42','42','plain from an older build','legacy:0',100,100,'legacy')",
                [],
            ).unwrap();
        }
        let parts = ["plain from an older build".to_string()];
        store.enqueue_parts(&owner(), None, &parts, "legacy", 100).unwrap();
        assert_eq!(store.count_pending().unwrap(), 1, "the plaintext row was matched, not duplicated");
        let due = store.due(ChannelKind::Telegram, "bot-1", 100, 5).unwrap();
        assert_eq!(due[0].text, "plain from an older build");
        // Without a key nothing is sealed and plaintext reads as it always did.
        let keyless = ChannelStore::in_memory().unwrap();
        keyless.enqueue(&owner(), None, "no key here", "k", 100).unwrap();
        assert_eq!(raw_texts(&keyless, "channel_outbox"), ["no key here"]);
        assert_eq!(keyless.due(ChannelKind::Telegram, "bot-1", 100, 5).unwrap()[0].text, "no key here");
    }

    #[test]
    fn the_queue_does_not_open_without_its_key_and_keeps_what_it_holds() {
        use crate::config::test_vault;
        let dir = tempfile::tempdir().unwrap();
        // Two Heron folders with the same key in a credential store; the second stands for the
        // first as another process finds it, while the credential store does not answer.
        let folder = |name: &str| {
            let home = dir.path().join(name);
            std::fs::create_dir_all(&home).unwrap();
            let home = dunce::canonicalize(&home).unwrap();
            std::fs::write(home.join("heron.db"), b"").unwrap();
            test_vault::enroll(&home);
            test_vault::write(&home, "heron_db_key", KEY_A).unwrap();
            home
        };
        let (first, second) = (folder("first"), folder("second"));
        {
            let store = ChannelStore::open(&first.join("channels.db")).unwrap();
            store.enqueue(&owner(), None, "for your eyes only", "secret", 100).unwrap();
            assert!(raw_texts(&store, "channel_outbox").iter().all(|t| crate::fieldcrypt::is_sealed(t)));
        }
        for name in ["channels.db", "channels.db-wal"] {
            if first.join(name).exists() {
                std::fs::copy(first.join(name), second.join(name)).unwrap();
            }
        }
        let path = second.join("channels.db");
        test_vault::set_unreadable(&second, "heron_db_key", true);
        assert!(ChannelStore::open(&path).is_err(), "no queue without its key");
        test_vault::set_unreadable(&second, "heron_db_key", false);
        let store = ChannelStore::open(&path).unwrap();
        let due = store.due(ChannelKind::Telegram, "bot-1", 100, 5).unwrap();
        assert_eq!(due.len(), 1, "the message is still there");
        assert_eq!(due[0].text, "for your eyes only");
        drop(store);

        // Removing an account reads no text, so it works without the key and leaves the rest.
        let third = folder("third");
        std::fs::copy(&path, third.join("channels.db")).unwrap();
        let path = third.join("channels.db");
        {
            let store = ChannelStore::open(&path).unwrap();
            let mut other = owner();
            other.account_id = "bot-1:epoch".into();
            store.enqueue(&other, None, "under a pairing", "p", 100).unwrap();
            other.account_id = "bot-2".into();
            store.enqueue(&other, None, "someone else's", "q", 100).unwrap();
        }
        let fourth = folder("fourth");
        std::fs::copy(&path, fourth.join("channels.db")).unwrap();
        let path = fourth.join("channels.db");
        test_vault::set_unreadable(&fourth, "heron_db_key", true);
        ChannelStore::remove_account(&path, ChannelKind::Telegram, "bot-1").unwrap();
        test_vault::set_unreadable(&fourth, "heron_db_key", false);
        let store = ChannelStore::open(&path).unwrap();
        assert_eq!(store.count_pending().unwrap(), 1, "only the other account's message is left");
        assert_eq!(store.due(ChannelKind::Telegram, "bot-2", 100, 5).unwrap().len(), 1);
        drop(store);
        test_vault::set_unreadable(&fourth, "heron_db_key", true);
        ChannelStore::remove_kind(&path, ChannelKind::Telegram).unwrap();
        test_vault::set_unreadable(&fourth, "heron_db_key", false);
        assert_eq!(ChannelStore::open(&path).unwrap().count_pending().unwrap(), 0, "nothing of that channel is left");
    }

    #[test]
    fn a_wrong_key_never_hands_out_ciphertext() {
        let store = ChannelStore::in_memory_with_key(KEY_A).unwrap();
        store.enqueue(&owner(), None, "for your eyes only", "secret", 100).unwrap();
        store.enqueue(&owner(), None, "Heron wants permission (write_file)", "prompt", 100).unwrap();
        let wrong = ChannelStore { db: store.db.clone(), text_key: Some(Arc::from(KEY_B)) };
        let keyless = ChannelStore { db: store.db.clone(), text_key: None };
        assert!(wrong.enqueue(&owner(), None, "for your eyes only", "secret", 101).is_err());
        assert!(keyless.enqueue(&owner(), None, "for your eyes only", "secret", 101).is_err());
        assert_eq!(wrong.discard_stale_approval_prompts(ChannelKind::Telegram, "bot-1", 101).unwrap(), 0);
        // One row per chat is due at a time; each unreadable one is given up in turn.
        for _ in 0..2 {
            let due = wrong.due(ChannelKind::Telegram, "bot-1", 101, 5).unwrap();
            assert!(due.is_empty(), "undecryptable rows were handed out: {:?}", due.iter().map(|m| &m.text).collect::<Vec<_>>());
        }
        assert_eq!(store.count_failed().unwrap(), 2, "rows the key cannot read are given up");
        assert_eq!(store.count_pending().unwrap(), 0);
        assert!(raw_texts(&store, "channel_outbox").iter().all(String::is_empty));
    }

    #[test]
    fn sealed_approval_prompts_are_still_found_and_discarded() {
        let spool = ChannelStore::in_memory_with_key(KEY_A).unwrap();
        spool.enqueue(&owner(), None, "HERON WANTS PERMISSION (shell): yes or no", "old-approval", 100).unwrap();
        let ordinary = spool.enqueue(&owner(), None, "Heron wants a coffee", "notice", 100).unwrap();
        assert_eq!(spool.discard_stale_approval_prompts(ChannelKind::Telegram, "bot-1", 101).unwrap(), 1);
        let due = spool.due(ChannelKind::Telegram, "bot-1", 101, 5).unwrap();
        assert_eq!(due.len(), 1);
        assert_eq!(due[0].id, ordinary);
    }
}

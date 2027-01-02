//! One encrypted file that carries Heron to another computer (`heron backup --move`, and Settings ›
//! General in the Mac app).
//!
//! `heron backup` copies the database for this computer only: the text in it is sealed with a key the
//! Keychain holds. This file holds that key too, so it is encrypted as a whole with a password the
//! owner chooses. Nobody can open it without the password.
//!
//! Sign-ins, passwords and API keys in the Keychain are not in it ([`LEFT_OUT`]). A restore is
//! prepared first, away from the live data, and takes the place of it only when Heron starts
//! ([`apply_pending`]). It goes through [`crate::app::restore_keeping_nevers`], and what gives anyone
//! or anything leave on this computer ([`THIS_COMPUTER`], and the settings `settings.rs` leaves out)
//! stays this computer's own, so a restore never loosens what Heron may do here.

mod seal;
mod settings;
#[cfg(test)]
pub(crate) mod tests;

use crate::config::Config;
use crate::store::Store;
use anyhow::{bail, Context, Result};
use rusqlite::{Connection, OptionalExtension};
use serde::{Deserialize, Serialize};
use std::fs::File;
use std::io::{Read, Write};
use std::path::{Component, Path, PathBuf};
use std::sync::Mutex;
use zeroize::Zeroizing;

pub use seal::{is_backup_file, is_wrong_password};

pub const EXTENSION: &str = "heronbackup";
pub const MIN_PASSWORD: usize = 10;
const FORMAT: u32 = 1;
const DB: &str = "heron.db";
const KEY: &str = "db.key";
const MANIFEST: &str = "manifest.json";
/// What goes along beside the database.
const FILES: [&str; 3] = ["config.toml", "persona.md", "connectors.json"];
const FOLDERS: [&str; 2] = ["skills", "plugins"];
/// Entries of the database that belong to one computer, as an SQL condition on `k`: who and what it
/// trusts, what it is connected to, and records of files and programs on it. None goes into a backup
/// file, and one found in a file is dropped: the computer that restores keeps its own. An entry that moves
/// is in `MOVES` in tests.rs instead, and a test that writes one of neither kind fails.
const THIS_COMPUTER: &str = "k GLOB 'grants:*' OR k GLOB 'document_review:*' OR k GLOB 'opened_here:*' OR k GLOB 'mcp_pin:*' OR k GLOB 'mcp_off:*' OR k GLOB 'telegram_*' OR k GLOB 'channel_*' OR k GLOB 'bot:*' OR k GLOB 'sources_problem:*' \
     OR k GLOB 'hook:*' OR k GLOB 'computer:*' OR k GLOB 'link:*' OR k GLOB 'copy:*' OR k GLOB 'copy_of:*' OR k GLOB 'pull:*' OR k GLOB 'piece:*' OR k GLOB 'runfiles:*' \
     OR k GLOB 'toolchain:*' OR k GLOB 'cli_version_ok:*' OR k GLOB 'inherit:*' OR k GLOB 'backup:*' OR k GLOB 'phones:*' OR k GLOB 'phone-sent:*' OR k GLOB 'job_proc:*' OR k GLOB 'check:*' OR k GLOB 'check_agent:*' \
     OR k GLOB 'stand_in:*' OR k GLOB 'answer_ticket:*' OR k GLOB 'crypto:*' OR k GLOB 'trace:*' OR k GLOB 'traces:*' OR k GLOB 'evalrun:*' OR k GLOB 'evalruns:*' OR k GLOB 'local_window:*' \
     OR k IN ('phones', 'observe_settings', 'followups:settings', 'money:settings', 'allow_rules', 'allow_rules_since', 'calls:server', 'risk_notice_version', 'voice_owner_recorded', 'voice_clones', 'mail_local', 'calendar_local', 'wake_listening', 'browser_handoff_paused', 'ring:log', 'server_port')";
/// Entries that go by a number only this database knows, so a restore keeps neither side's.
const OF_ITS_OWN: &str = "k GLOB 'task-slack:*' OR k GLOB 'source-sync:*' OR k GLOB 'change:*' OR k GLOB 'phone_paused:*' OR k GLOB 'job_failing:*'";
const PENDING: &str = ".restore-pending";
const WORK_PREFIX: &str = ".moving-";
const REPORT: &str = "restore-report.json";
const READY: &str = "ready.json";
/// In the prepared copy: what was here before, until the restore is complete.
const BEFORE: &str = "before";
const LAST: &str = "backup:last";
/// In the database a restore put in place: which one it was.
const RESTORED: &str = "backup:restored";
/// The most files one backup holds.
const MOST_FILES: usize = 10_000;
/// The most one settings, persona or connector file may hold.
const MOST_BYTES: u64 = 8 << 20;

/// One backup is made or prepared at a time.
static ONE: Mutex<()> = Mutex::new(());

/// What a backup file does not hold, as every screen says it.
pub const LEFT_OUT: [&str; 6] = [
    "Sign-ins, passwords and API keys that your computer keeps for Heron, and so the apps on the Plugins page and the logins on the Passwords page, and the keys of MCP servers. Sign in, connect, import and enter them again on the other computer.",
    "Your \"always allow\" answers, allowed folders and safety settings. Heron asks again there, and schedules and MCP servers wait until you turn them on.",
    "Whether Heron may see your apps, screen and typing, guess your answers, or read the mail you sent and your bills. It is off there until you turn it on.",
    "Your paired phone and chat apps, webhooks, the other computers you added, your face and voice, and voices copied from people.",
    "What Heron noticed on your screen, the full text of very long tool results, and downloaded voices, models and virtual machines.",
    "Your own files and project folders, and the undo history of files. Copy those yourself.",
];

/// What a file holds. It is encrypted like the rest.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Manifest {
    pub format: u32,
    pub heron: String,
    pub created_at: i64,
    pub conversations: i64,
    pub memories: i64,
    pub agents: i64,
    pub schedules: i64,
    pub skills: i64,
}

/// How the last restore went, for the screen after the restart.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Report {
    pub at: i64,
    pub ok: bool,
    /// What the owner should know, in full sentences.
    pub notes: Vec<String>,
}

/// What a prepared restore needs to know when it takes its place.
#[derive(Serialize, Deserialize)]
struct Ready {
    id: String,
    /// The files and folders beside the database.
    files: Vec<String>,
    notes: Vec<String>,
}

/// A folder in Heron's home that is removed when this ends.
struct Work(PathBuf);

impl Work {
    fn new(home: &Path) -> Result<Work> {
        let at = home.join(format!("{WORK_PREFIX}{}", uuid::Uuid::new_v4().simple()));
        private_dir(&at)?;
        Ok(Work(at))
    }
}

impl Drop for Work {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

fn private_dir(at: &Path) -> Result<()> {
    std::fs::create_dir_all(at).with_context(|| format!("cannot create {}", at.display()))?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(at, std::fs::Permissions::from_mode(0o700))?;
    }
    Ok(())
}

/// A new file only the owner can read.
fn private_file(at: &Path) -> Result<File> {
    let mut open = std::fs::OpenOptions::new();
    open.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        open.mode(0o600);
    }
    open.open(at).with_context(|| format!("cannot create {}", at.display()))
}

fn check_path(path: &Path) -> Result<()> {
    if !path.is_absolute() || path.extension().and_then(|e| e.to_str()) != Some(EXTENSION) {
        bail!("Give the whole path of a .{EXTENSION} file.");
    }
    Ok(())
}

/// Write everything that moves to `to`, encrypted with `password`, while Heron keeps running. A file
/// already there is replaced only when it is a backup file too, once the new one is complete and was
/// read back.
pub fn create(cfg: &Config, store: &Store, to: &Path, password: &str) -> Result<Manifest> {
    check_path(to)?;
    if password.chars().count() < MIN_PASSWORD {
        bail!("Choose a password of at least {MIN_PASSWORD} characters. Without it nobody can open the backup, and with a short one others could.");
    }
    if std::fs::symlink_metadata(to).is_ok() && !is_backup_file(to) {
        bail!("{} is already there and is not a Heron backup. Choose another name.", to.display());
    }
    let _one = ONE.lock().unwrap_or_else(|e| e.into_inner());
    clear_old_work(&cfg.home);
    let work = Work::new(&cfg.home)?;
    let db = work.0.join(DB);
    store.backup(Some(&db))?;
    let key = Zeroizing::new(Config::database_key(&cfg.home)?);
    let mut kept = vec![];
    for folder in FOLDERS {
        kept.extend(files_in(&cfg.home, folder)?);
    }
    if kept.len() > MOST_FILES - 10 {
        bail!("There are more than {} files in the skills and plugins folders. Move what does not belong there out of them, then try again.", MOST_FILES - 10);
    }
    let manifest = {
        let conn = crate::test_isolation::open_connection(&db)?;
        check_key(&conn, &key)?;
        drop_this_computers(&conn)?;
        conn.execute_batch("VACUUM")?;
        let count = |sql: &str| conn.query_row(sql, [], |r| r.get::<_, i64>(0));
        Manifest {
            format: FORMAT,
            heron: env!("CARGO_PKG_VERSION").into(),
            created_at: crate::util::now_ts(),
            conversations: count("SELECT count(*) FROM sessions WHERE origin='user'")?,
            memories: count("SELECT count(*) FROM memories WHERE superseded_by IS NULL")?,
            agents: crate::agents::list(store)?.len() as i64,
            schedules: count("SELECT count(*) FROM schedules")?,
            skills: kept.iter().filter(|(name, _)| name.starts_with("skills/") && name.ends_with(".md")).count() as i64,
        }
    };
    let settings = toml::to_string(&settings::to_carry(&settings::read(&cfg.home.join("config.toml"))?))?;
    let beside: Vec<(&str, PathBuf)> = FILES[1..].iter().map(|name| (*name, cfg.home.join(name))).filter(|(_, at)| std::fs::symlink_metadata(at).is_ok_and(|m| m.is_file())).collect();
    // What a restore would refuse is said now, while the owner can still do something about it.
    for (name, len) in beside.iter().map(|(name, at)| Ok((*name, std::fs::metadata(at)?.len()))).chain([Ok((FILES[0], settings.len() as u64))]).collect::<std::io::Result<Vec<_>>>()? {
        if len > MOST_BYTES {
            bail!("{name} in Heron's folder is larger than {} MB, so a backup can't hold it. Make it shorter, then try again.", MOST_BYTES >> 20);
        }
    }
    let part = to.with_extension(format!("{EXTENSION}.part-{}", uuid::Uuid::new_v4().simple()));
    let made = (|| -> Result<()> {
        let mut out = seal::Sealer::new(std::io::BufWriter::new(private_file(&part)?), password)?;
        put(&mut out, MANIFEST, &serde_json::to_vec(&manifest)?)?;
        put(&mut out, KEY, key.as_bytes())?;
        put_file(&mut out, DB, &db)?;
        put(&mut out, FILES[0], settings.as_bytes())?;
        for (name, at) in &beside {
            put_file(&mut out, name, at)?;
        }
        for (name, at) in &kept {
            put_file(&mut out, name, at)?;
        }
        out.write_all(&0u16.to_le_bytes())?;
        out.finish()?.into_inner().map_err(|e| e.into_error())?.sync_all()?;
        // Read back whole: a backup that cannot be opened is worse than none.
        let mut entries = Entries::open(&part, password)?;
        entries.manifest()?;
        let mut count = 0;
        while let Some(mut entry) = entries.next()? {
            if ![DB, KEY].contains(&entry.name.as_str()) {
                entry.admit(&mut count)?;
            }
            std::io::copy(&mut entry, &mut std::io::sink())?;
        }
        std::fs::rename(&part, to).with_context(|| format!("cannot save {}", to.display()))
    })();
    if made.is_err() {
        let _ = std::fs::remove_file(&part);
    }
    made?;
    // The file is there, so a note that cannot be kept is no failure.
    let _ = store.kv_set(LAST, &manifest.created_at.to_string());
    Ok(manifest)
}

/// When the last file was made here.
pub fn last_made(store: &Store) -> Option<i64> {
    store.kv_get(LAST)?.parse().ok()
}

/// What `from` holds, without touching anything here.
pub fn look(from: &Path, password: &str) -> Result<Manifest> {
    Entries::open(from, password)?.manifest()
}

/// Open `from`, check all of it and set it ready to take the place of what is here at the next start.
pub fn prepare(cfg: &Config, from: &Path, password: &str) -> Result<Manifest> {
    let _one = ONE.lock().unwrap_or_else(|e| e.into_inner());
    let mut entries = Entries::open(from, password)?;
    let manifest = entries.manifest()?;
    cfg.ensure_home()?;
    clear_old_work(&cfg.home);
    let work = Work::new(&cfg.home)?;
    let (raw, checked, ready) = (work.0.join("raw"), work.0.join("checked"), work.0.join("ready"));
    for folder in [&raw, &checked, &ready] {
        private_dir(folder)?;
    }
    let mut key = Zeroizing::new(String::new());
    let (mut files, mut count) = (vec![], 0);
    while let Some(mut entry) = entries.next()? {
        let name = entry.name.clone();
        match name.as_str() {
            KEY => {
                entry.by_ref().take(200).read_to_string(&mut key)?;
            }
            DB => {
                std::io::copy(&mut entry, &mut private_file(&raw.join(DB))?)?;
            }
            _ => {
                let at = ready.join(entry.admit(&mut count)?);
                private_dir(at.parent().unwrap_or(&ready))?;
                std::io::copy(&mut entry, &mut private_file(&at)?)?;
                let top = name.split('/').next().unwrap_or(&name).to_string();
                if !files.contains(&top) {
                    files.push(top);
                }
            }
        }
    }
    if !raw.join(DB).is_file() || key.len() != 64 || !key.bytes().all(|b| b.is_ascii_hexdigit()) {
        bail!("This backup holds no Heron data.");
    }
    // Everything a restore checks is checked now, and data of an older Heron is brought up to date.
    // That seals text with the key beside the database, so there it is the old one.
    private_file(&checked.join(KEY))?.write_all(key.as_bytes())?;
    let db = checked.join(DB);
    for at in [&db, &ready.join(DB)] {
        private_file(at)?;
    }
    Store::restore(&db, &raw.join(DB))?;
    let unreadable = reseal(cfg, &db, &key, &Zeroizing::new(Config::database_key(&cfg.home)?))?;
    Store::restore(&ready.join(DB), &db)?;
    if files.iter().any(|f| f == FILES[0]) {
        settings::fit(cfg, &ready.join(FILES[0]), &raw)?;
    }
    let notes = if unreadable > 0 { vec![format!("{unreadable} entries could not be read on the other computer either, and stay unreadable.")] } else { vec![] };
    let id = uuid::Uuid::new_v4().simple().to_string();
    private_file(&ready.join(READY))?.write_all(&serde_json::to_vec(&Ready { id, files, notes })?)?;
    drop_pending(&cfg.home)?;
    std::fs::rename(&ready, cfg.home.join(PENDING))?;
    Ok(manifest)
}

/// Whether a restore is prepared and waits for the next start.
pub fn is_pending(home: &Path) -> bool {
    home.join(PENDING).is_dir()
}

/// Forget a prepared restore. The data here stays as it is.
pub fn cancel(home: &Path) -> Result<()> {
    let _one = ONE.lock().unwrap_or_else(|e| e.into_inner());
    drop_pending(home)
}

fn drop_pending(home: &Path) -> Result<()> {
    let pending = home.join(PENDING);
    if pending.is_dir() {
        // A start that was cut off may have left what was here in it.
        put_back(home, &pending)?;
        std::fs::remove_dir_all(&pending)?;
    }
    Ok(())
}

/// Put a prepared restore in place. Heron calls this as it starts, before it opens its data. When it
/// fails, the data here stays as it was, the prepared copy is set aside, and the report says why.
/// While another Heron runs, nothing is done and the restore keeps waiting.
pub fn apply_pending(cfg: &Config) -> Option<Report> {
    clear_old_work(&cfg.home);
    let pending = cfg.home.join(PENDING);
    if !pending.is_dir() {
        return None;
    }
    let report = |ok, notes| Report { at: crate::util::now_ts(), ok, notes };
    let Some(_alone) = alone(&cfg.home) else {
        return Some(report(false, vec!["The backup was not restored yet, because another Heron is still running on this computer. Quit it, then open Heron again.".into()]));
    };
    // Another start may have done it while this one waited.
    if !pending.is_dir() {
        return None;
    }
    let report = match apply(cfg, &pending) {
        Ok(notes) => report(true, notes),
        Err(e) => {
            let mut notes = vec![format!("The backup was not restored: {e:#}")];
            match put_back(&cfg.home, &pending) {
                Ok(()) => notes.push("What was here is as it was.".into()),
                Err(e) => notes.push(format!("Some files from before could not be put back ({e:#}). They are in the folder named below.")),
            }
            match set_aside(cfg, &pending, "restore-failed") {
                Ok(at) => notes.push(format!("The copy that was not restored is in {}.", at.display())),
                Err(e) => notes.push(format!("The copy that was not restored is in {} ({e:#}).", pending.display())),
            }
            report(false, notes)
        }
    };
    if let Ok(text) = serde_json::to_vec(&report) {
        let _ = std::fs::write(cfg.home.join(REPORT), text);
    }
    Some(report)
}

/// How the last restore went, until the owner has read it.
pub fn last_report(home: &Path) -> Option<Report> {
    serde_json::from_slice(&std::fs::read(home.join(REPORT)).ok()?).ok()
}

pub fn forget_report(home: &Path) {
    let _ = std::fs::remove_file(home.join(REPORT));
}

/// The background lock, held while a restore is put in place: no other Heron runs on this data then.
/// One that is just closing gets a moment.
fn alone(home: &Path) -> Option<File> {
    let file = std::fs::OpenOptions::new().create(true).truncate(false).write(true).open(home.join("background.lock")).ok()?;
    for _ in 0..50 {
        if file.try_lock().is_ok() {
            return Some(file);
        }
        std::thread::sleep(std::time::Duration::from_millis(100));
    }
    None
}

/// Move `what` into the backups folder under a name nothing else has.
fn set_aside(cfg: &Config, what: &Path, label: &str) -> Result<PathBuf> {
    let dir = crate::store::backup_dir(&cfg.db_path());
    private_dir(&dir)?;
    let stamp = chrono::Utc::now().format("%Y%m%d-%H%M%S");
    let to = (1..1000).map(|n| dir.join(if n == 1 { format!("{label}-{stamp}") } else { format!("{label}-{stamp}-{n}") })).find(|to| !to.exists());
    let to = to.context("the backups folder is full")?;
    std::fs::rename(what, &to)?;
    Ok(to)
}

fn there(at: &Path) -> bool {
    std::fs::symlink_metadata(at).is_ok()
}

/// The files go first and can be put back; the database goes last, in one step. A start that is cut
/// off in between goes on from where it was at the next one.
fn apply(cfg: &Config, pending: &Path) -> Result<Vec<String>> {
    let Ready { id, files, mut notes } = serde_json::from_slice(&std::fs::read(pending.join(READY))?).context("the prepared copy is not complete")?;
    let before = pending.join(BEFORE);
    if !before.is_dir() {
        let (settings, mut apps) = (pending.join(FILES[0]), vec![]);
        if settings.is_file() {
            // Now and not only when it was prepared: a rule may have been added here since.
            let fitted = pending.join("fitted");
            let _ = std::fs::remove_dir_all(&fitted);
            private_dir(&fitted)?;
            private_file(&fitted.join(FILES[0]))?;
            let settings::Fitted { notes: more, apps: off } = settings::fit(cfg, &settings, &fitted)?;
            std::fs::rename(fitted.join(FILES[0]), &settings)?;
            notes.extend(more);
            apps = off;
        }
        keep_this_computers(&pending.join(DB), &cfg.db_path(), &apps, &id)?;
        let plan = pending.join("ready.new");
        std::fs::write(&plan, serde_json::to_vec(&Ready { id: id.clone(), files: files.clone(), notes: notes.clone() })?)?;
        std::fs::rename(&plan, pending.join(READY))?;
        private_dir(&before)?;
    }
    for name in &files {
        let (new, live) = (pending.join(name), cfg.home.join(name));
        if there(&new) {
            if there(&live) {
                std::fs::rename(&live, before.join(name)).with_context(|| format!("{name} could not be replaced"))?;
            }
            std::fs::rename(&new, &live).with_context(|| format!("{name} could not be replaced"))?;
        }
    }
    let done = || Store::peek_kv(&cfg.db_path(), RESTORED).ok().flatten().as_deref() == Some(id.as_str());
    let had_data = there(&cfg.db_path());
    if !done() {
        if let Err(e) = crate::app::restore_keeping_nevers(cfg, &pending.join(DB)) {
            // Once the new data is in place, going back to the old files would mix the two.
            if !done() {
                return Err(e);
            }
        }
    }
    for folder in FOLDERS {
        let _ = std::fs::remove_dir(before.join(folder)); // only when it is empty
    }
    let had_files = std::fs::remove_dir(&before).is_err();
    if had_files {
        if let Err(e) = set_aside(cfg, &before, "before-restore") {
            // They must not go with the prepared copy. The next start tries again.
            notes.push(format!("The settings and skills from before are still in {} ({e:#}).", before.display()));
            return Ok(notes);
        }
    }
    if had_files || had_data {
        notes.push(format!("What was here before is kept in {}.", crate::store::backup_dir(&cfg.db_path()).display()));
    }
    let _ = std::fs::remove_dir_all(pending);
    Ok(notes)
}

/// Undo what [`apply`] did to the files here.
fn put_back(home: &Path, pending: &Path) -> Result<()> {
    let before = pending.join(BEFORE);
    if !before.is_dir() {
        return Ok(());
    }
    let ready: Ready = serde_json::from_slice(&std::fs::read(pending.join(READY))?)?;
    for name in &ready.files {
        let (new, live, old) = (pending.join(name), home.join(name), before.join(name));
        if !there(&new) && there(&live) {
            std::fs::rename(&live, &new)?;
        }
        if there(&old) {
            std::fs::rename(&old, &live)?;
        }
    }
    std::fs::remove_dir(&before)?;
    Ok(())
}

/// Take out of the copy `conn` what belongs to the computer it was made on. How to undo a change to its
/// files (`change:*` and the checkpoints) is no use anywhere else, and this computer's own is not kept
/// either: it goes by the number of a step, and the restored steps have other numbers. The same goes for
/// the jobs a phone paused (`phone_paused:*`). A request that waited for an answer there
/// is over, and a team at work there does not go on here by itself.
fn drop_this_computers(conn: &Connection) -> rusqlite::Result<()> {
    conn.execute_batch(&format!("PRAGMA secure_delete=ON; DELETE FROM kv WHERE {THIS_COMPUTER} OR {OF_ITS_OWN}; DELETE FROM channel_settings; DELETE FROM checkpoints; UPDATE approvals SET status='dismissed' WHERE status='new'; \
         UPDATE kv SET v=json_set(v,'$.status','stopped') WHERE k GLOB 'team:*' AND CASE WHEN json_valid(v) THEN json_extract(v,'$.status')='working' END;"))
}

/// Whether a voice was made from a recording of a person. The recording never moves, so neither does the
/// choice of that voice.
fn copied_voice(engine: &str, id: &str) -> bool {
    engine.trim() == crate::voices::POCKET && (id.trim() == crate::voices::OWNER || id.trim().starts_with("clone-"))
}

/// Give the prepared copy at `db` what belongs to this computer, from the data here now, and leave the
/// connected apps in `apps` off.
fn keep_this_computers(db: &Path, live: &Path, apps: &[String], id: &str) -> Result<()> {
    type Pairs = Vec<(String, String)>;
    let pairs = |conn: &Connection, sql: &str| -> rusqlite::Result<Pairs> { conn.prepare(sql)?.query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?.collect() };
    let mut kept = Store::peek(live, |c| pairs(c, &format!("SELECT k, v FROM kv WHERE {THIS_COMPUTER}"))).context("the data on this computer cannot be read")?.unwrap_or_default();
    let has_limits = Store::peek(live, |c| c.prepare("SELECT 1 FROM sqlite_master WHERE name='channel_settings'")?.exists([]))?.unwrap_or(false);
    let limits = if has_limits { Store::peek(live, |c| pairs(c, "SELECT channel, ceiling FROM channel_settings"))?.unwrap_or_default() } else { vec![] };
    kept.extend(apps.iter().map(|name| (format!("mcp_off:{name}"), "1".into())));
    kept.push((RESTORED.into(), id.into()));
    let mut conn = crate::test_isolation::open_connection(db)?;
    let tx = conn.transaction()?;
    drop_this_computers(&tx)?;
    for pair in kept {
        tx.execute("INSERT OR REPLACE INTO kv(k, v) VALUES (?, ?)", [pair.0, pair.1])?;
    }
    let named: Option<String> = tx.query_row("SELECT v FROM kv WHERE k='named_agents'", [], |r| r.get(0)).optional()?;
    if let Some(mut agents) = named.and_then(|all| serde_json::from_str::<Vec<serde_json::Map<String, serde_json::Value>>>(&all).ok()) {
        for agent in &mut agents {
            let part = |key: &str| agent.get("voice").and_then(|v| v[key].as_str()).unwrap_or("");
            if copied_voice(part("engine"), part("voice_id")) {
                agent.remove("voice"); // it speaks with the usual one
            }
        }
        tx.execute("UPDATE kv SET v=? WHERE k='named_agents'", [serde_json::to_string(&agents)?])?;
    }
    for pair in limits {
        tx.execute("INSERT INTO channel_settings(channel, ceiling) VALUES (?, ?)", [pair.0, pair.1])?;
    }
    Ok(tx.commit()?)
}

/// Seal every sealed text in the database at `db` with the key of this computer instead of `old`, and
/// drop what belongs to the computer it came from. Returns how many texts `old` did not open.
fn reseal(cfg: &Config, db: &Path, old: &str, new: &str) -> Result<usize> {
    let mut conn = crate::test_isolation::open_connection(db)?;
    conn.execute_batch("PRAGMA trusted_schema=OFF")?;
    drop_this_computers(&conn)?;
    let tx = conn.transaction()?;
    let named = |sql: &str, about: &[&str]| -> Result<Vec<(String, String)>> {
        let mut st = tx.prepare(sql)?;
        let rows = st.query_map(rusqlite::params_from_iter(about), |r| Ok((r.get(0)?, r.get(1)?)))?.collect::<rusqlite::Result<_>>()?;
        Ok(rows)
    };
    let quoted = |name: &str| format!("\"{}\"", name.replace('"', "\"\""));
    // The logs refuse changes through triggers, so they are put back afterwards as they were. They are
    // Heron's own: the check before this refuses any other.
    let triggers = named("SELECT name, sql FROM sqlite_master WHERE type='trigger'", &[])?;
    for (name, _) in &triggers {
        tx.execute_batch(&format!("DROP TRIGGER {}", quoted(name)))?;
    }
    let (mut opened, mut unreadable) = (0, 0);
    for (table, _) in named("SELECT name, sql FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' AND name NOT LIKE '%\\_fts%' ESCAPE '\\'", &[])? {
        for (column, _) in named("SELECT name, type FROM pragma_table_info(?)", &[&table])? {
            let (t, c) = (quoted(&table), quoted(&column));
            let mut rows = tx.prepare(&format!("SELECT rowid, {c} FROM {t} WHERE typeof({c})='text' AND substr({c},1,5)='enc1:'"))?;
            let mut change = tx.prepare(&format!("UPDATE {t} SET {c}=?2 WHERE rowid=?1"))?;
            let sealed = rows.query_map([], |r| Ok((r.get::<_, i64>(0)?, r.get::<_, String>(1)?)))?.collect::<rusqlite::Result<Vec<_>>>()?;
            for (row, text) in sealed {
                let Ok(plain) = crate::fieldcrypt::try_open(old, &text) else {
                    unreadable += 1;
                    continue;
                };
                let text = crate::fieldcrypt::seal(new, &plain).map_err(|_| anyhow::anyhow!("the data could not be sealed for this computer"))?;
                change.execute(rusqlite::params![row, text])?;
                opened += 1;
            }
        }
    }
    if opened == 0 && unreadable > 0 {
        bail!(WRONG_KEY);
    }
    for (_, sql) in &triggers {
        tx.execute_batch(sql)?;
    }
    for (_, accounts) in named("SELECT k, v FROM kv WHERE k=?", &[crate::accounts::KEY])? {
        if let Some(accounts) = crate::accounts::with_keys_of_this_computer(cfg, &accounts) {
            tx.execute("UPDATE kv SET v=? WHERE k=?", [accounts.as_str(), crate::accounts::KEY])?;
        }
    }
    tx.commit()?;
    Ok(unreadable)
}

const WRONG_KEY: &str = "The conversations cannot be read with the key kept for them, so a backup of them would be no use.";

/// The newest messages must open with `key`: a backup whose key does not fit its data is no use.
fn check_key(conn: &Connection, key: &str) -> Result<()> {
    let mut st = conn.prepare("SELECT json FROM messages WHERE json LIKE 'enc1:%' ORDER BY id DESC LIMIT 20")?;
    let sealed = st.query_map([], |r| r.get::<_, String>(0))?.collect::<rusqlite::Result<Vec<_>>>()?;
    if !sealed.is_empty() && sealed.iter().all(|t| crate::fieldcrypt::try_open(key, t).is_err()) {
        bail!(WRONG_KEY);
    }
    Ok(())
}

/// Work left by a Heron that was ended while it made or prepared a backup.
fn clear_old_work(home: &Path) {
    let day = std::time::Duration::from_secs(24 * 3600);
    for entry in std::fs::read_dir(home).into_iter().flatten().flatten() {
        let old = entry.metadata().and_then(|m| m.modified()).is_ok_and(|at| at.elapsed().is_ok_and(|age| age > day));
        if old && entry.file_name().to_string_lossy().starts_with(WORK_PREFIX) {
            let _ = std::fs::remove_dir_all(entry.path());
        }
    }
}

/// The most parts that a name in a backup has.
const DEEPEST: usize = 16;

/// The plain files under `home/folder`, by the name they have in a backup. Links are left out.
fn files_in(home: &Path, folder: &str) -> Result<Vec<(String, PathBuf)>> {
    let mut found = vec![];
    let mut todo = vec![(folder.to_string(), home.join(folder))];
    while let Some((name, at)) = todo.pop() {
        if !std::fs::symlink_metadata(&at).is_ok_and(|m| m.is_dir()) {
            continue;
        }
        for entry in std::fs::read_dir(&at)? {
            let entry = entry?;
            let (path, kind) = (entry.path(), entry.file_type()?);
            let name = format!("{name}/{}", entry.file_name().to_string_lossy());
            if kind.is_dir() {
                todo.push((name, path));
            } else if kind.is_file() {
                if Path::new(&name).components().count() > DEEPEST {
                    bail!("A backup can't hold {} because it is more than {DEEPEST} folders deep. Move it out of Heron's folder, then try again.", crate::util::preview(&name, 200));
                }
                if path.to_str().is_none() || place(&name).is_err() {
                    bail!("A backup can't hold {} in Heron's folder because of its name. Rename it or move it out of there, then try again.", crate::util::preview(&name, 200));
                }
                found.push((name, path));
            }
        }
    }
    found.sort();
    Ok(found)
}

/// Where a file named `name` in a backup goes, under Heron's home. Only what a backup holds, and never
/// outside.
fn place(name: &str) -> Result<PathBuf> {
    let path = Path::new(name);
    let plain = !name.contains(['\\', ':']) && !name.contains(char::is_control) && path.components().all(|c| matches!(c, Component::Normal(_))) && path.components().count() <= DEEPEST;
    let known = FILES.contains(&name) || FOLDERS.iter().any(|f| name.strip_prefix(f).is_some_and(|rest| rest.starts_with('/') && rest.len() > 1));
    if !plain || !known {
        bail!("This backup holds a file that Heron does not put in one ({}).", crate::util::preview(name, 80));
    }
    Ok(path.to_path_buf())
}

// Inside the encryption: for each file the length of its name, its name, its length and its bytes,
// and a zero at the end.

fn put(out: &mut impl Write, name: &str, mut bytes: &[u8]) -> Result<()> {
    put_from(out, name, bytes.len() as u64, &mut bytes)
}

fn put_file(out: &mut impl Write, name: &str, at: &Path) -> Result<()> {
    let mut file = File::open(at).with_context(|| format!("cannot read {}", at.display()))?;
    let len = file.metadata()?.len();
    put_from(out, name, len, &mut file)
}

fn put_from(out: &mut impl Write, name: &str, len: u64, from: &mut impl Read) -> Result<()> {
    out.write_all(&u16::try_from(name.len())?.to_le_bytes())?;
    out.write_all(name.as_bytes())?;
    out.write_all(&len.to_le_bytes())?;
    if std::io::copy(&mut from.take(len), out)? != len {
        bail!("{name} changed while it was being saved. Try again.");
    }
    Ok(())
}

struct Entries {
    from: seal::Opener<std::io::BufReader<File>>,
}

struct Entry<'a> {
    name: String,
    left: std::io::Take<&'a mut seal::Opener<std::io::BufReader<File>>>,
}

impl Entry<'_> {
    /// Where this file goes, when it may be in a backup beside the others counted so far. Making a
    /// backup and restoring one ask the same, so what is made can be restored.
    fn admit(&self, count: &mut usize) -> Result<PathBuf> {
        let at = place(&self.name)?;
        *count += 1;
        if *count > MOST_FILES || (FILES.contains(&self.name.as_str()) && self.left.limit() > MOST_BYTES) {
            bail!("This backup holds more than Heron puts in one.");
        }
        Ok(at)
    }
}

impl Read for Entry<'_> {
    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
        let n = self.left.read(buf)?;
        if n == 0 && !buf.is_empty() && self.left.limit() > 0 {
            return Err(std::io::Error::other(seal::DAMAGED));
        }
        Ok(n)
    }
}

impl Entries {
    fn open(from: &Path, password: &str) -> Result<Entries> {
        let file = File::open(from).with_context(|| format!("cannot open {}", from.display()))?;
        Ok(Entries { from: seal::Opener::new(std::io::BufReader::new(file), password)? })
    }

    /// The next file. Each must be read to its end before the one after it.
    fn next(&mut self) -> Result<Option<Entry<'_>>> {
        let mut two = [0; 2];
        self.from.read_exact(&mut two)?;
        let len = u16::from_le_bytes(two) as usize;
        if len == 0 {
            if self.from.read(&mut two)? != 0 {
                bail!(seal::DAMAGED);
            }
            return Ok(None);
        }
        let mut name = vec![0; len];
        self.from.read_exact(&mut name)?;
        let mut eight = [0; 8];
        self.from.read_exact(&mut eight)?;
        Ok(Some(Entry { name: String::from_utf8(name).context(seal::DAMAGED)?, left: (&mut self.from).take(u64::from_le_bytes(eight)) }))
    }

    fn manifest(&mut self) -> Result<Manifest> {
        let entry = self.next()?.filter(|e| e.name == MANIFEST).context(seal::DAMAGED)?;
        let mut bytes = vec![];
        entry.take(1 << 20).read_to_end(&mut bytes)?;
        let format = serde_json::from_slice::<serde_json::Value>(&bytes).ok().and_then(|m| m["format"].as_u64()).context(seal::DAMAGED)?;
        if format > FORMAT as u64 {
            bail!("This backup was made by a newer Heron. Update Heron on this computer, then try again.");
        }
        serde_json::from_slice(&bytes).context(seal::DAMAGED)
    }
}

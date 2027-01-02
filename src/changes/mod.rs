//! The undo timeline: everything Heron changed in the last 30 days, and taking back what can be.
//!
//! The list is the effect journal ([`crate::journal`]), which already has one row for every call that
//! changes something. A tool that can be reversed also leaves a note of how, under that row
//! ([`note`]): the file's checkpoint, the row as it was, the memory that was added. A row without a
//! note can't be taken back, and says why ([`words::cannot`]).
//!
//! Three rules hold for every kind of change:
//! - Something is put back only while it is still exactly what Heron left. If the owner, another
//!   program or a later job changed it, it is left alone, and there is no way to force it from here.
//! - The model has no tool for this. It is the owner's action, and each one is an audit row.
//! - No copy is kept of what Heron was asked to forget.

pub mod words;

use crate::config::Config;
use crate::run_diff::{compare, FileDiff};
use crate::store::{ChangeRow, PutBack, RowJson, RowTable, SavedFile, Store};
use crate::tools::fs::{self, Undo};
use anyhow::Result;
use rusqlite::{Connection, OptionalExtension};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::sync::Mutex;

/// Journal rows looked at for one page, so a filter that matches little still ends.
const MAX_SCAN: usize = 1_000;
pub const MAX_PAGE: usize = 200;

const EDITED: &str = "You or another program changed this file after Heron did, so Heron left it alone.";
const REMOVED: &str = "This file was moved or deleted after Heron changed it, so there is nothing to put back.";
const AGAIN: &str = "Heron changed this file again later. Undo the newer change first.";
const RUNNING: &str = "Heron is still working on this. You can undo it when the job ends.";
const NO_COPY: &str = "The saved copy is gone, so this can't be taken back.";

/// How to take one change back, noted when it was made.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum Back {
    /// A file, through its checkpoint. The other fields name exactly that checkpoint, because the
    /// database may give a deleted checkpoint's number to a later one.
    File { checkpoint: i64, ts: i64, path: String, existed: bool, prev_hash: String, after_hash: Option<String> },
    /// A task or a reminder. No `before` means Heron added it; no `left` means Heron deleted it.
    Row { table: RowTable, id: i64, before: Option<RowJson>, left: Option<RowJson> },
    /// A memory Heron added. Only a hash of its text is kept here, so deleting the memory deletes the text.
    Memory { id: i64, content_hash: String, confirmed: bool, replaced: Vec<i64> },
    /// A memory Heron reworded in place. The old wording was not kept.
    Reworded { id: i64 },
    /// Heron's character and tone, by version.
    Character { before: i64, left: i64 },
    /// The notes beside a meeting transcript.
    Notes { meeting: String, before: String, left: String },
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
struct Record {
    back: Vec<Back>,
    /// When the owner took it back.
    #[serde(default)]
    undone: Option<i64>,
}

fn key(id: i64) -> String {
    format!("change:{id}")
}

fn load(store: &Store, id: i64) -> Result<Option<Record>> {
    // A note that can't be read counts as no note: the change is listed, and can't be taken back.
    Ok(store.kv_read(&key(id))?.map(|text| serde_json::from_str(&text).unwrap_or_default()))
}

// ---------- noting ----------

/// Note how to take back what the call running now just did. The change has already happened, so a
/// note that can't be saved is reported and the call still succeeds: the timeline then says it can't
/// be taken back. Outside a journalled call it does nothing.
pub fn note(store: &Store, back: Back) {
    let Some(id) = crate::journal::current_entry() else { return };
    let saved = store.kv_update(&key(id), |old| {
        let mut rec: Record = old.and_then(|text| serde_json::from_str(&text).ok()).unwrap_or_default();
        rec.back.push(back.clone());
        serde_json::to_string(&rec).unwrap_or_else(|_| "{\"back\":[]}".into())
    });
    if let Err(e) = saved {
        eprintln!("heron: how to undo change {id} could not be saved: {e:#}");
    }
}

pub fn note_file(store: &Store, checkpoint: i64) {
    match store.saved_file(checkpoint) {
        Ok(Some(f)) => note(store, Back::File { checkpoint, ts: f.ts, path: f.path, existed: f.prev.is_some(), prev_hash: f.prev_hash, after_hash: f.after_hash }),
        Ok(None) => {}
        Err(e) => eprintln!("heron: the saved copy of a changed file could not be read: {e:#}"),
    }
}

/// Note a task or reminder that was `before` and is now whatever the table holds. Nothing is noted
/// when nothing changed.
pub fn note_row(store: &Store, table: RowTable, id: i64, before: Option<RowJson>) {
    match store.row_json(table, id) {
        Ok(left) if left != before => note(store, Back::Row { table, id, before, left }),
        Ok(_) => {}
        Err(e) => eprintln!("heron: how to undo a change could not be saved: {e:#}"),
    }
}

/// Note a memory save that ended at memory `id`. `newest` is the newest memory's number from before;
/// `reworded` says a memory that was already there got new text.
pub fn note_memory(store: &Store, newest: i64, id: i64, reworded: bool) {
    let made = || -> Result<Option<Back>> {
        let Some(m) = store.get_memory(id)? else { return Ok(None) };
        if id > newest {
            let replaced = store.memories_replaced_by(id)?;
            return Ok(Some(Back::Memory { id, content_hash: crate::util::sha256_hex(m.content.as_bytes()), confirmed: m.confirmed, replaced }));
        }
        Ok(None)
    };
    match made() {
        Ok(Some(back)) => note(store, back),
        Ok(None) if reworded => note(store, Back::Reworded { id }),
        Ok(None) => {}
        Err(e) => eprintln!("heron: how to undo a memory could not be saved: {e:#}"),
    }
}

// ---------- letting go of the owner's text ----------

/// Rewrite the notes `ids` name through `keep`, dropping the parts it refuses. A note stays as a mark
/// that something happened, so the change is still listed, without the text.
fn let_go(conn: &Connection, ids: Vec<i64>, keep: impl Fn(&Back, bool) -> bool) -> Result<()> {
    for id in ids {
        let text: Option<String> = conn.query_row("SELECT v FROM kv WHERE k=?", [key(id)], |r| r.get(0)).optional()?;
        let Some(mut rec) = text.and_then(|t| serde_json::from_str::<Record>(&t).ok()) else { continue };
        let (parts, undone) = (rec.back.len(), rec.undone.is_some());
        rec.back.retain(|b| keep(b, undone));
        if rec.back.len() < parts {
            conn.execute("UPDATE kv SET v=? WHERE k=?", rusqlite::params![serde_json::to_string(&rec)?, key(id)])?;
        }
    }
    Ok(())
}

/// The journal rows that have a note.
fn noted(conn: &Connection) -> Result<Vec<i64>> {
    Ok(conn.prepare("SELECT CAST(substr(k, 8) AS INTEGER) FROM kv WHERE k>='change:' AND k<'change;'")?.query_map([], |r| r.get(0))?.collect::<rusqlite::Result<_>>()?)
}

/// A saved meeting was deleted, by the owner or because the list was full: its notes go here too.
pub(crate) fn meeting_deleted(conn: &Connection, id: &str) -> Result<()> {
    let_go(conn, noted(conn)?, |b, _| !matches!(b, Back::Notes { meeting, .. } if meeting == id))
}

/// The owner deleted a task or reminder: what the notes kept of it goes too, in the caller's
/// transaction. When Heron deletes one, the text stays, because the owner may want it back.
pub(crate) fn row_deleted(conn: &Connection, table: RowTable, id: i64) -> Result<()> {
    if crate::journal::current_entry().is_some() {
        return Ok(());
    }
    let ids = noted(conn)?;
    // A row Heron deleted, and nobody took back, is another one that had the same number.
    let_go(conn, ids, |b, undone| !matches!(b, Back::Row { table: t, id: i, left, .. } if *t == table && *i == id && (left.is_some() || undone)))
}

/// A conversation was deleted, and its saved files with it: its notes keep no text either. A memory's
/// note has none, so a memory can still be taken back.
pub(crate) fn session_deleted(conn: &Connection, session: &str) -> Result<()> {
    let ids = conn.prepare("SELECT id FROM effects WHERE session_id=?")?.query_map([session], |r| r.get(0))?.collect::<rusqlite::Result<_>>()?;
    let_go(conn, ids, |b, _| !matches!(b, Back::Row { .. } | Back::Notes { .. } | Back::File { .. }))
}

// ---------- the list ----------

/// Whether a change can be taken back now.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum State {
    Available,
    /// Already taken back, and when, if it was done from the timeline.
    Undone(Option<i64>),
    /// It could be, but something is in the way: it was changed since, or the job is still going.
    Blocked(String),
    /// It can never be.
    Never(String),
}

#[derive(Debug, Clone, PartialEq)]
pub struct Change {
    pub row: ChangeRow,
    pub kind: &'static str,
    pub title: String,
    /// The whole path of a changed file.
    pub path: Option<String>,
    /// The conversation or job it was part of.
    pub job: String,
    pub origin: String,
    pub state: State,
}

impl Change {
    pub fn json(&self) -> Value {
        let (state, why, undone_at) = match &self.state {
            State::Available => ("available", None, None),
            State::Undone(at) => ("undone", None, *at),
            State::Blocked(why) => ("blocked", Some(why.as_str()), None),
            State::Never(why) => ("never", Some(why.as_str()), None),
        };
        json!({
            "id": self.row.id,
            "ts": self.row.ts,
            "session_id": self.row.session_id,
            "run_id": self.row.run_id,
            "job": self.job,
            "origin": self.origin,
            "tool": self.row.tool,
            "kind": self.kind,
            "title": self.title,
            "path": self.path,
            // A call that stopped half way may have done part of its work.
            "finished": self.row.state == "done",
            "outside": self.row.tainted,
            "undo": state,
            "why": why,
            "undone_at": undone_at,
        })
    }
}

/// One page of the timeline, newest first. `next` is what to pass as `before` for the page after it.
#[derive(Debug, Clone, PartialEq)]
pub struct Page {
    pub changes: Vec<Change>,
    pub next: Option<i64>,
}

#[derive(Debug, Clone, Default)]
pub struct Ask {
    pub before: Option<i64>,
    pub limit: usize,
    /// Only the changes of this run.
    pub run: Option<String>,
    /// Only what can be taken back now.
    pub undoable: bool,
}

pub fn list(cfg: &Config, store: &Store, ask: &Ask) -> Result<Page> {
    let limit = ask.limit.clamp(1, MAX_PAGE);
    let (mut out, mut before, mut scanned) = (Vec::new(), ask.before, 0);
    loop {
        let rows = store.change_rows(before, MAX_PAGE)?;
        let last_batch = rows.len() < MAX_PAGE;
        for row in rows {
            before = Some(row.id);
            scanned += 1;
            if ask.run.as_ref().is_some_and(|run| *run != row.run_id) {
                continue;
            }
            if let Some(change) = describe(cfg, store, row)? {
                if !ask.undoable || change.state == State::Available {
                    out.push(change);
                }
            }
            if out.len() == limit {
                return Ok(Page { changes: out, next: before });
            }
        }
        if last_batch {
            return Ok(Page { changes: out, next: None });
        }
        if scanned >= MAX_SCAN {
            return Ok(Page { changes: out, next: before });
        }
    }
}

/// The files these conversations made or changed, each once, the last changed first.
pub fn files_of(cfg: &Config, store: &Store, sessions: &[String], limit: usize) -> Result<Vec<Change>> {
    let (mut seen, mut out) = (std::collections::HashSet::new(), Vec::new());
    for row in store.change_rows_of(sessions, MAX_SCAN)? {
        // One that was taken back is no result.
        let Some(change) = describe(cfg, store, row)?.filter(|c| c.row.state == "done" && !matches!(c.state, State::Undone(_))) else { continue };
        if change.path.as_ref().is_some_and(|p| seen.insert(p.clone())) {
            out.push(change);
            if out.len() == limit {
                break;
            }
        }
    }
    Ok(out)
}

/// One change, or None when the journal has no such row or the call changed nothing.
pub fn get(cfg: &Config, store: &Store, id: i64) -> Result<Option<Change>> {
    match store.change_row(id)? {
        Some(row) => describe(cfg, store, row),
        None => Ok(None),
    }
}

fn describe(cfg: &Config, store: &Store, row: ChangeRow) -> Result<Option<Change>> {
    let record = load(store, row.id)?;
    if record.is_none() && words::always_recorded(&row.tool) {
        return Ok(None);
    }
    let record = record.unwrap_or_default();
    let state = state(cfg, store, &row, &record)?;
    let (title, path) = match record.back.first() {
        Some(Back::File { path, existed, .. }) if row.tool != "save_skill" => (words::file_title(path, *existed), Some(path.clone())),
        Some(back) => (back_title(cfg, store, back, &row)?, None),
        None => (words::title(&row.tool, &crate::util::redact_secrets(&row.summary)), None),
    };
    let origin = store.session_origin(&row.session_id).unwrap_or_default();
    Ok(Some(Change {
        kind: words::kind_of(&row.tool),
        title: crate::util::preview(&crate::hidden_text::reveal(&title), 200),
        path,
        job: store.session_title(&row.session_id),
        origin,
        state,
        row,
    }))
}

fn text<'a>(row: &'a Option<RowJson>, key: &str) -> Option<&'a str> {
    row.as_ref()?.get(key)?.as_str()
}

fn back_title(cfg: &Config, store: &Store, back: &Back, row: &ChangeRow) -> Result<String> {
    Ok(match back {
        Back::File { path, existed, .. } => {
            let name = std::path::Path::new(path).file_stem().map(|s| s.to_string_lossy().into_owned()).unwrap_or_default();
            format!("{} the skill “{name}”", if *existed { "Changed" } else { "Saved" })
        }
        Back::Row { table: RowTable::Tasks, before, left, .. } => {
            let name = text(before, "title").or(text(left, "title")).unwrap_or_default();
            let done = |r: &Option<RowJson>| text(r, "status") == Some("done");
            match (before, left) {
                (None, _) => format!("Added the task “{name}”"),
                (_, None) => format!("Deleted the task “{name}”"),
                _ if done(left) && !done(before) => format!("Finished the task “{name}”"),
                _ => format!("Changed the task “{name}”"),
            }
        }
        Back::Row { before, left, .. } => {
            let name = text(before, "name").or(text(left, "name")).unwrap_or_default();
            let what = if [before, left].iter().any(|r| text(r, "workflow").is_some_and(|w| !w.is_empty())) { "automation" } else { "reminder" };
            format!("{} the {what} “{name}”", if left.is_none() { "Removed" } else { "Set up" })
        }
        // The text is read from the memory itself: a memory that is gone is not quoted here.
        Back::Memory { id, content_hash, .. } => match store.get_memory(*id)?.filter(|m| crate::util::sha256_hex(m.content.as_bytes()) == *content_hash) {
            Some(m) => format!("Remembered “{}”", m.content),
            None => "Remembered something".into(),
        },
        Back::Reworded { id } => match store.get_memory(*id)? {
            Some(m) => format!("Updated the memory “{}”", m.content),
            None => "Updated a memory".into(),
        },
        Back::Character { .. } => format!("Changed {}'s character or tone", cfg.agent.name),
        Back::Notes { .. } => format!("Saved {}", if row.summary.is_empty() { "meeting notes" } else { &row.summary }),
    })
}

// ---------- can it be taken back ----------

fn state(cfg: &Config, store: &Store, row: &ChangeRow, record: &Record) -> Result<State> {
    if record.undone.is_some() {
        return Ok(State::Undone(record.undone));
    }
    if record.back.is_empty() {
        return Ok(State::Never(if words::always_recorded(&row.tool) { NO_COPY.into() } else { words::cannot(&row.tool, row.state == "done") }));
    }
    let mut left_to_do = false;
    for back in &record.back {
        match back_state(cfg, store, back)? {
            State::Available => left_to_do = true,
            State::Undone(_) => {}
            other => return Ok(other),
        }
    }
    if !left_to_do {
        return Ok(State::Undone(None));
    }
    if crate::run_undo::is_active(store, &row.run_id) {
        return Ok(State::Blocked(RUNNING.into()));
    }
    Ok(State::Available)
}

/// The checkpoint this note names, unless its number now belongs to another one.
fn checkpoint(store: &Store, back: &Back) -> Result<Option<SavedFile>> {
    let Back::File { checkpoint, ts, path, prev_hash, after_hash, .. } = back else { return Ok(None) };
    Ok(store.saved_file(*checkpoint)?.filter(|f| f.ts == *ts && f.path == *path && f.prev_hash == *prev_hash && f.after_hash == *after_hash))
}

fn back_state(cfg: &Config, store: &Store, back: &Back) -> Result<State> {
    let blocked = |why: Option<&str>| why.map_or(State::Available, |w| State::Blocked(w.into()));
    Ok(match back {
        Back::File { path, prev_hash, after_hash, .. } => {
            // A checkpoint is used up by any undo: this one, the one in the conversation, or a whole run's.
            let Some(saved) = checkpoint(store, back)? else { return Ok(State::Undone(None)) };
            if !store.later_checkpoint_ids(path, saved.id)?.is_empty() {
                return Ok(State::Blocked(AGAIN.into()));
            }
            match std::fs::read(path) {
                Ok(bytes) => {
                    let now = crate::util::sha256_hex(&bytes);
                    if Some(&now) == after_hash.as_ref() {
                        State::Available
                    } else if now == *prev_hash {
                        State::Undone(None)
                    } else {
                        State::Blocked(EDITED.into())
                    }
                }
                Err(e) if e.kind() == std::io::ErrorKind::NotFound => State::Blocked(REMOVED.into()),
                Err(e) => State::Blocked(format!("Heron can't read this file right now ({e}).")),
            }
        }
        Back::Row { table, id, before, left } => blocked(store.row_undo_blocked(*table, *id, before.as_ref(), left.as_ref())?),
        Back::Memory { id, content_hash, confirmed, .. } => blocked(store.memory_undo_blocked(*id, content_hash, *confirmed)?),
        Back::Reworded { .. } => State::Never("This changed an existing memory. You can edit or delete it in Memories.".into()),
        Back::Character { left, .. } => {
            let same = crate::persona::latest(store, crate::persona::DEFAULT_PERSONA_ID)?.is_some_and(|v| v.id == *left && v.persona_md_sha256 == crate::util::sha256_hex(crate::persona::load(cfg).as_bytes()));
            blocked((!same).then_some("The character changed again. You can go back to any version in Settings."))
        }
        Back::Notes { meeting, left, .. } => match crate::meeting::get(store, meeting)? {
            None => State::Blocked(crate::store::ROW_GONE.into()),
            Some(m) => blocked((m.notes != *left).then_some(crate::store::ROW_CHANGED)),
        },
    })
}

// ---------- what an undo would do ----------

/// What taking a change back would do: the lines of each file, or a sentence.
#[derive(Debug, Clone, PartialEq)]
pub struct Preview {
    pub files: Vec<FileDiff>,
    pub text: String,
}

impl Preview {
    pub fn json(&self) -> Value {
        json!({ "files": self.files.iter().map(|f| f.json()).collect::<Vec<_>>(), "text": self.text })
    }
}

/// Read only. None when there is no such change or it can't be taken back now.
pub fn preview(cfg: &Config, store: &Store, id: i64) -> Result<Option<Preview>> {
    let Some(change) = get(cfg, store, id)?.filter(|c| c.state == State::Available) else { return Ok(None) };
    let record = load(store, id)?.unwrap_or_default();
    let (mut files, mut lines) = (Vec::new(), Vec::new());
    for back in &record.back {
        match back {
            Back::File { path, existed, .. } => {
                let Some(saved) = checkpoint(store, back)? else { continue };
                let now = std::fs::read(path).ok();
                files.push(compare(path, now.as_deref(), saved.prev.as_deref()));
                lines.push(if *existed { format!("{path} goes back to how it was before this change.") } else { format!("Undoing this change deletes the new file {path}.") });
            }
            Back::Row { table, before, left, .. } => lines.push(row_preview(*table, before, left)),
            Back::Memory { replaced, .. } => lines.push(if replaced.is_empty() { "This memory will be removed.".into() } else { "The previous memory will be restored.".into() }),
            Back::Character { .. } => lines.push(format!("{}'s character and tone go back to how they were before this change.", cfg.agent.name)),
            Back::Notes { before, .. } => lines.push(if before.is_empty() { "The notes are removed. The transcript stays.".into() } else { "The notes go back to how they were. The transcript stays.".into() }),
            Back::Reworded { .. } => {}
        }
    }
    if lines.is_empty() {
        lines.push(change.title);
    }
    Ok(Some(Preview { files, text: lines.join("\n") }))
}

fn row_preview(table: RowTable, before: &Option<RowJson>, left: &Option<RowJson>) -> String {
    let what = if table == RowTable::Tasks { "task" } else { "reminder" };
    match (before, left) {
        (None, _) => format!("The {what} is removed."),
        (Some(_), None) if table == RowTable::Tasks => "The task comes back. Finished work plans that were deleted with it don't.".into(),
        (Some(_), None) => "The reminder comes back with its settings and permissions. If it was due only once and that time has passed, it comes back switched off. Its run history doesn't come back.".into(),
        (Some(b), Some(l)) => {
            let shown = |v: Option<&Value>| match v {
                None | Some(Value::Null) => "nothing".to_string(),
                Some(Value::String(s)) if s.is_empty() => "nothing".to_string(),
                Some(Value::String(s)) => format!("“{}”", crate::util::preview(s, 120)),
                Some(v) => v.to_string(),
            };
            let moved: Vec<String> = ["title", "notes", "status", "priority", "due", "owner"].iter().filter(|k| b.get(**k) != l.get(**k)).map(|k| format!("{k}: {} → {}", shown(l.get(*k)), shown(b.get(*k)))).collect();
            format!("The {what} goes back to how it was.\n{}", moved.join("\n"))
        }
    }
}

// ---------- taking it back ----------

/// What happened to one change the owner asked to take back.
#[derive(Debug, Clone, PartialEq)]
pub struct Taken {
    pub id: i64,
    pub undone: bool,
    /// Why not, when it wasn't.
    pub why: Option<String>,
}

impl Taken {
    pub fn json(&self) -> Value {
        json!({ "id": self.id, "undone": self.undone, "why": self.why })
    }
}

/// One at a time, so two presses can't take the same change back twice.
static UNDOING: Mutex<()> = Mutex::new(());

/// Take back each of `ids`, newest first whatever order they came in, because an older change to a
/// file can only be put back after the newer one. One that can't be is left alone and the rest go on.
pub fn undo(cfg: &Config, store: &Store, ids: &[i64]) -> Result<Vec<Taken>> {
    let _one = UNDOING.lock().unwrap_or_else(|e| e.into_inner());
    let mut ids = ids.to_vec();
    ids.sort_unstable_by(|a, b| b.cmp(a));
    ids.dedup();
    let mut out = Vec::with_capacity(ids.len());
    for id in ids {
        // An error in one is that one's answer: what was already taken back is still reported.
        let why = match undo_one(cfg, store, id) {
            Ok(why) => why,
            Err(e) => Some(format!("It could not be taken back: {e:#}")),
        };
        out.push(Taken { id, undone: why.is_none(), why });
    }
    Ok(out)
}

/// None when it was taken back, otherwise why not.
fn undo_one(cfg: &Config, store: &Store, id: i64) -> Result<Option<String>> {
    let Some(change) = get(cfg, store, id)? else { return Ok(Some("Heron has no record of this change.".into())) };
    match change.state {
        State::Available => {}
        State::Undone(_) => return Ok(Some("This has already been taken back.".into())),
        State::Blocked(why) | State::Never(why) => return Ok(Some(why)),
    }
    let mut record = load(store, id)?.unwrap_or_default();
    let mut refused = None;
    // Within one call too, the newest part goes first.
    for back in record.back.iter().rev() {
        if matches!(back_state(cfg, store, back)?, State::Undone(_)) {
            continue;
        }
        if let Some(why) = put_back(cfg, store, back)? {
            refused = Some(why);
            break;
        }
    }
    if refused.is_none() {
        // The notes may hold the owner's text (a task, meeting notes). Once it is taken back only
        // what names it is needed, but the title comes from there too, so it stays until the
        // journal row goes, 30 days after the change.
        record.undone = Some(crate::util::now_ts());
        store.kv_set(&key(id), &serde_json::to_string(&record)?)?;
        if change.row.tool == "save_skill" {
            if let Some(name) = record.back.iter().find_map(|back| match back {
                Back::File { path, .. } => crate::self_evolution::scorecard::skill_name_from_path(path),
                _ => None,
            }) {
                crate::self_evolution::scorecard::note_undo(store, &name);
            }
        }
    }
    let result = refused.clone().unwrap_or_else(|| "taken back".into());
    store.audit(&change.row.session_id, "undo_change", &json!({ "change": id, "what": crate::util::redact_secrets(&change.title) }).to_string(), "user", &result);
    Ok(refused)
}

fn put_back(cfg: &Config, store: &Store, back: &Back) -> Result<Option<String>> {
    let outcome = |p: PutBack| match p {
        PutBack::Done => None,
        PutBack::Refused(why) => Some(why.to_string()),
    };
    Ok(match back {
        Back::File { .. } => {
            let Some(saved) = checkpoint(store, back)? else { return Ok(Some(NO_COPY.into())) };
            // The file is checked again as it is replaced, so an edit made this second is kept too.
            match fs::restore_checkpoint(store, &saved.session_id, saved.id, saved.ts, &saved.path, saved.prev, saved.after_hash, None)? {
                Undo::Done(_) | Undo::Nothing => None,
                Undo::Conflict { why, .. } | Undo::Stale(why) => Some(why),
            }
        }
        Back::Row { table, id, before, left } => outcome(store.undo_row(*table, *id, before.as_ref(), left.as_ref())?),
        Back::Memory { id, content_hash, confirmed, replaced } => outcome(store.undo_memory(*id, content_hash, *confirmed, replaced)?),
        Back::Character { before, .. } => {
            crate::persona::restore(cfg, store, *before, crate::persona::Requester::settings())?;
            None
        }
        Back::Notes { meeting, before, left } => (!crate::meeting::put_notes_back(store, meeting, left, before)?).then(|| crate::store::ROW_CHANGED.into()),
        Back::Reworded { .. } => Some(NO_COPY.into()),
    })
}

#[cfg(test)]
mod tests;

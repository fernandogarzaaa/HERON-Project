//! Undo the file edits of one run.
//!
//! `write_file` and `edit_file` already keep a checkpoint. While a run is going, each of those
//! checkpoints is also filed under that run. The owner can put them all back, newest first.
//! A file that has been edited since, or written again by a later run, is left alone unless the
//! owner quotes the confirmation for that one file. The model has no undo tool: this is an owner
//! action, and the action is itself an audit row.

use crate::store::{SavedFile, Store};
use crate::tools::fs::{self, Undo};
use anyhow::{Context, Result};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::HashSet;
use std::path::PathBuf;
use std::sync::Mutex;

static LIVE: std::sync::LazyLock<Mutex<HashSet<String>>> =
    std::sync::LazyLock::new(|| Mutex::new(HashSet::new()));

fn live() -> std::sync::MutexGuard<'static, HashSet<String>> {
    LIVE.lock().unwrap_or_else(|e| e.into_inner())
}

/// Held for the life of a run that has written a file. Dropping it, including when the process
/// ends, is what tells a later undo that the run is no longer going.
pub struct LiveGuard {
    run_id: String,
    file: Option<std::fs::File>,
}

impl Drop for LiveGuard {
    fn drop(&mut self) {
        self.file.take();
        live().remove(&self.run_id);
    }
}

/// The lock file another process checks. None for an in-memory database.
pub(crate) fn live_lock_path(store: &Store, run_id: &str) -> Option<PathBuf> {
    Some(
        store
            .directory()?
            .join("run-live")
            .join(crate::util::sha256_hex(run_id.as_bytes())),
    )
}

/// Remember that `run_id` is still going. The in-process set covers this process; the file lock
/// covers a second Heron looking at the same folder.
pub fn hold(store: &Store, run_id: &str) -> Result<LiveGuard> {
    let file = match live_lock_path(store, run_id) {
        None => None,
        Some(path) => {
            if let Some(dir) = path.parent() {
                std::fs::create_dir_all(dir)?;
            }
            let file = std::fs::OpenOptions::new()
                .read(true)
                .write(true)
                .create(true)
                .truncate(false)
                .open(&path)?;
            if file.try_lock().is_err() {
                file.lock()
                    .with_context(|| format!("cannot mark run {run_id} as still going"))?;
            }
            Some(file)
        }
    };
    live().insert(run_id.to_string());
    Ok(LiveGuard {
        run_id: run_id.to_string(),
        file,
    })
}

/// True while the run that wrote these files has not finished, in this process or another.
pub fn is_active(store: &Store, run_id: &str) -> bool {
    if live().contains(run_id) {
        return true;
    }
    let Some(path) = live_lock_path(store, run_id) else {
        return false;
    };
    let Ok(file) = std::fs::File::open(path) else {
        return false;
    };
    // Acquiring the lock means nobody else holds it. Releasing it is what the drop does.
    file.try_lock().is_err()
}

fn record_key(run_id: &str) -> String {
    format!("runfiles:{run_id}")
}

#[derive(Serialize, Deserialize, Clone)]
struct RecordedFile {
    id: i64,
    path: String,
    after_hash: Option<String>,
    ts: i64,
    prev_hash: String,
}

#[derive(Serialize, Deserialize)]
struct RunRecord {
    session_id: String,
    files: Vec<RecordedFile>,
}

/// File one checkpoint under `run_id`. Called after the write has landed.
pub fn record(store: &Store, run_id: &str, session_id: &str, checkpoint_id: i64) -> Result<()> {
    let Some(saved) = store.saved_file(checkpoint_id)? else {
        anyhow::bail!("the file checkpoint was not saved");
    };
    let noted = RecordedFile {
        id: saved.id,
        path: saved.path,
        after_hash: saved.after_hash,
        ts: saved.ts,
        prev_hash: saved.prev_hash,
    };
    store.kv_update(&record_key(run_id), |old| {
        let mut rec: RunRecord = old
            .and_then(|text| serde_json::from_str(&text).ok())
            .unwrap_or(RunRecord {
                session_id: session_id.to_string(),
                files: Vec::new(),
            });
        if rec.session_id.is_empty() {
            rec.session_id = session_id.to_string();
        }
        if !rec.files.iter().any(|f| {
            f.id == noted.id
                && f.prev_hash == noted.prev_hash
                && f.ts == noted.ts
                && f.path == noted.path
        }) {
            rec.files.push(noted.clone());
        }
        serde_json::to_string(&rec).unwrap_or_else(|_| "{}".into())
    })?;
    Ok(())
}

fn load(store: &Store, run_id: &str) -> Result<Option<RunRecord>> {
    match store.kv_read(&record_key(run_id))? {
        None => Ok(None),
        Some(text) => Ok(Some(
            serde_json::from_str(&text).context("the run's file record is damaged")?,
        )),
    }
}

/// A saved copy with its path. `None` when the copy is gone.
pub(crate) type RunCopy = (String, Option<SavedFile>);

/// The saved copies filed under `run_id`, oldest first, each with its path. One that is gone is
/// `None`, also when its number now belongs to another file's copy. `None` for the run when no file
/// write was recorded for it. Read only, for [`crate::run_diff`].
pub(crate) fn recorded_copies(store: &Store, run_id: &str) -> Result<Option<Vec<RunCopy>>> {
    let Some(mut rec) = load(store, run_id)?.filter(|rec| !rec.files.is_empty()) else {
        return Ok(None);
    };
    rec.files.sort_by_key(|f| f.id);
    let copies = rec.files.iter().map(|f| Ok((f.path.clone(), store.saved_file(f.id)?.filter(|saved| same(saved, f, &rec.session_id)))));
    Ok(Some(copies.collect::<Result<_>>()?))
}

/// A file the undo did not restore, and why.
#[derive(Debug, PartialEq)]
pub struct SkippedFile {
    pub path: String,
    pub why: String,
}

/// The first file that is no longer as the run left it. Nothing after it was touched.
#[derive(Debug, PartialEq)]
pub struct FileConflict {
    pub path: String,
    pub why: String,
    pub confirm: String,
}

/// What an undo of one run did.
#[derive(Debug, PartialEq)]
pub struct FileUndo {
    pub undone: Vec<String>,
    pub skipped: Vec<SkippedFile>,
    pub conflict: Option<FileConflict>,
}

impl FileUndo {
    pub fn json(&self) -> Value {
        json!({
            "undone": self.undone,
            "skipped": self.skipped.iter().map(|s| json!({"path": s.path, "why": s.why})).collect::<Vec<_>>(),
            "conflict": self.conflict.as_ref().map(|c| json!({"path": c.path, "why": c.why, "confirm": c.confirm})),
        })
    }
}

/// Why an undo did not start.
#[derive(Debug, PartialEq)]
pub enum UndoRun {
    /// No file writes were recorded for this run.
    Unknown,
    /// The run is still going. Undoing it now could race a write.
    Active,
    Done(FileUndo),
}

const ALREADY: &str = "already undone or replaced";

fn same(saved: &SavedFile, noted: &RecordedFile, session_id: &str) -> bool {
    saved.id == noted.id
        && saved.session_id == session_id
        && saved.path == noted.path
        && saved.ts == noted.ts
        && saved.after_hash == noted.after_hash
        && saved.prev_hash == noted.prev_hash
}

/// Put back the files `run_id` wrote, newest first.
///
/// `restore_anyway`, when it quotes the confirmation of the file we would otherwise stop at,
/// restores that one file (keeping the current version beside it) and then continues. It never
/// applies to a later file.
pub fn undo_run(store: &Store, run_id: &str, restore_anyway: Option<&str>) -> Result<UndoRun> {
    let Some(rec) = load(store, run_id)? else {
        return Ok(UndoRun::Unknown);
    };
    if rec.files.is_empty() || rec.session_id.is_empty() {
        return Ok(UndoRun::Unknown);
    }
    if is_active(store, run_id) {
        return Ok(UndoRun::Active);
    }
    let ours: HashSet<i64> = rec.files.iter().map(|f| f.id).collect();
    let mut allow = restore_anyway.filter(|s| !s.is_empty());
    let mut report = FileUndo {
        undone: Vec::new(),
        skipped: Vec::new(),
        conflict: None,
    };
    let mut restored = 0usize;
    for noted in rec.files.iter().rev() {
        let Some(saved) = store.saved_file(noted.id)? else {
            report.skipped.push(SkippedFile {
                path: noted.path.clone(),
                why: ALREADY.into(),
            });
            continue;
        };
        if !same(&saved, noted, &rec.session_id) {
            report.skipped.push(SkippedFile {
                path: noted.path.clone(),
                why: ALREADY.into(),
            });
            continue;
        }
        let outside = store
            .later_checkpoint_ids(&saved.path, saved.id)?
            .into_iter()
            .any(|id| !ours.contains(&id));
        let confirm = fs::confirmation(
            saved.id,
            saved.ts,
            &saved.path,
            &saved.prev,
            &saved.after_hash,
        );
        if outside {
            if allow == Some(confirm.as_str()) {
                allow = None;
                if restored_one(store, &rec.session_id, &saved, Some(&confirm), &mut report)? {
                    restored += 1;
                } else if report.conflict.is_some() {
                    break;
                }
                continue;
            }
            report.conflict = Some(FileConflict {
                path: saved.path,
                why: format!(
                    "{} was changed again after this run. Nothing was restored.",
                    noted.path
                ),
                confirm,
            });
            break;
        }
        match fs::restore_checkpoint(
            store,
            &rec.session_id,
            saved.id,
            saved.ts,
            &saved.path,
            saved.prev.clone(),
            saved.after_hash.clone(),
            None,
        )? {
            Undo::Done(_) => {
                restored += 1;
                report.undone.push(saved.path);
            }
            Undo::Conflict { id, why } => {
                if allow == Some(id.as_str()) {
                    allow = None;
                    if restored_one(store, &rec.session_id, &saved, Some(&id), &mut report)? {
                        restored += 1;
                    } else if report.conflict.is_some() {
                        break;
                    }
                    continue;
                }
                report.conflict = Some(FileConflict {
                    path: saved.path,
                    why,
                    confirm: id,
                });
                break;
            }
            Undo::Nothing | Undo::Stale(_) => {
                report.skipped.push(SkippedFile {
                    path: saved.path,
                    why: ALREADY.into(),
                });
            }
        }
    }
    // The files are put back newest first, so a stop in the middle leaves some already restored.
    // The message must say so, not that nothing was.
    if let Some(conflict) = report.conflict.as_mut() {
        if restored > 0 {
            let already = if restored == 1 { "1 other file from this run was already put back; this one was not.".to_string() } else { format!("{restored} other files from this run were already put back; this one was not.") };
            conflict.why = match conflict.why.strip_suffix("Nothing was restored.") {
                Some(start) => format!("{start}{already}"),
                None => format!("{} {already}", conflict.why),
            };
        }
    }
    store.audit(
        &rec.session_id,
        "undo_run",
        &json!({"run_id": run_id}).to_string(),
        "user",
        &format!("restored {restored} files"),
    );
    Ok(UndoRun::Done(report))
}

fn restored_one(
    store: &Store,
    session_id: &str,
    saved: &SavedFile,
    confirm: Option<&str>,
    report: &mut FileUndo,
) -> Result<bool> {
    match fs::restore_checkpoint(
        store,
        session_id,
        saved.id,
        saved.ts,
        &saved.path,
        saved.prev.clone(),
        saved.after_hash.clone(),
        confirm,
    )? {
        Undo::Done(_) => {
            report.undone.push(saved.path.clone());
            Ok(true)
        }
        Undo::Conflict { id, why } => {
            report.conflict = Some(FileConflict {
                path: saved.path.clone(),
                why,
                confirm: id,
            });
            Ok(false)
        }
        Undo::Nothing | Undo::Stale(_) => {
            report.skipped.push(SkippedFile {
                path: saved.path.clone(),
                why: ALREADY.into(),
            });
            Ok(false)
        }
    }
}

/// Where a lock file for `run_id` would live, for a test that locks it from another process.
#[cfg(test)]
pub(crate) fn lock_file_for_test(store: &Store, run_id: &str) -> Option<PathBuf> {
    live_lock_path(store, run_id)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::agent::{in_run, null_sink, RunFrame};
    use crate::config::Config;
    use crate::memory::Memory;
    use crate::tools::{ToolCtx, ToolRegistry};
    use serde_json::json;
    use std::path::Path;
    use std::sync::Arc;

    fn ctx(ws: &Path) -> ToolCtx {
        std::fs::create_dir_all(ws).unwrap();
        let store = Store::in_memory().unwrap();
        ToolCtx {
            workspace: dunce::canonicalize(ws).unwrap(),
            memory: Memory::new(store.clone(), None),
            store,
            session_id: "s".into(),
            cfg: Arc::new(Config::default()),
            tainted: Default::default(),
            seen_urls: Default::default(),
            from_phone: false,
            own_grants: None,
        }
    }

    async fn write(ctx: &ToolCtx, path: &str, content: &str) {
        let tools = ToolRegistry::builtin();
        crate::capability_gate::harness_call(tools.get("write_file").unwrap().as_ref(), &json!({"path": path, "content": content}), ctx).await.unwrap();
    }

    async fn during<T>(ctx: &ToolCtx, run: &str, work: impl std::future::Future<Output = T>) -> T {
        let frame = RunFrame::new(
            run.into(),
            ctx.workspace.clone(),
            ctx.store.clone(),
            null_sink(),
        );
        in_run(frame, work).await
    }

    #[tokio::test]
    async fn undo_restores_a_runs_files_newest_first() {
        let dir = tempfile::tempdir().unwrap();
        let c = ctx(&dir.path().join("ws"));
        std::fs::create_dir_all(&c.workspace).unwrap();
        std::fs::write(c.workspace.join("a.md"), "a-old").unwrap();
        std::fs::write(c.workspace.join("b.md"), "b-old").unwrap();
        during(&c, "run-newest", async {
            write(&c, "a.md", "a-new").await;
            write(&c, "b.md", "b-new").await;
            write(&c, "a.md", "a-newer").await;
        })
        .await;
        assert_eq!(
            std::fs::read_to_string(c.workspace.join("a.md")).unwrap(),
            "a-newer"
        );
        let UndoRun::Done(report) = undo_run(&c.store, "run-newest", None).unwrap() else {
            panic!("expected a restore")
        };
        assert!(report.conflict.is_none(), "{report:?}");
        assert_eq!(report.undone.len(), 3, "{report:?}");
        assert_eq!(
            std::fs::read_to_string(c.workspace.join("a.md")).unwrap(),
            "a-old"
        );
        assert_eq!(
            std::fs::read_to_string(c.workspace.join("b.md")).unwrap(),
            "b-old"
        );
        assert!(
            report.undone[0].ends_with("a.md"),
            "the newest write is restored first: {report:?}"
        );
    }

    #[tokio::test]
    async fn an_edit_is_snapshotted_with_the_run() {
        let dir = tempfile::tempdir().unwrap();
        let c = ctx(&dir.path().join("ws"));
        std::fs::create_dir_all(&c.workspace).unwrap();
        std::fs::write(c.workspace.join("notes.md"), "keep this").unwrap();
        during(&c, "run-edit", async {
            let tools = ToolRegistry::builtin();
            crate::capability_gate::harness_call(tools.get("edit_file").unwrap().as_ref(), &json!({"path": "notes.md", "old_string": "keep", "new_string": "drop"}), &c).await.unwrap();
        })
        .await;
        assert_eq!(
            std::fs::read_to_string(c.workspace.join("notes.md")).unwrap(),
            "drop this"
        );
        let UndoRun::Done(_) = undo_run(&c.store, "run-edit", None).unwrap() else {
            panic!("expected a restore")
        };
        assert_eq!(
            std::fs::read_to_string(c.workspace.join("notes.md")).unwrap(),
            "keep this"
        );
    }

    #[tokio::test]
    async fn a_failed_write_is_not_part_of_the_run() {
        let dir = tempfile::tempdir().unwrap();
        let c = ctx(&dir.path().join("ws"));
        std::fs::create_dir_all(&c.workspace).unwrap();
        std::fs::write(c.workspace.join("notdir"), "x").unwrap();
        during(&c, "run-fail", async {
            let tools = ToolRegistry::builtin();
            let err = crate::capability_gate::harness_call(tools.get("write_file").unwrap().as_ref(), &json!({"path": "notdir/a.md", "content": "z"}), &c)
                .await;
            assert!(err.is_err());
        })
        .await;
        assert_eq!(
            undo_run(&c.store, "run-fail", None).unwrap(),
            UndoRun::Unknown
        );
    }

    #[tokio::test]
    async fn undo_stops_when_the_file_was_edited_afterwards() {
        let dir = tempfile::tempdir().unwrap();
        let c = ctx(&dir.path().join("ws"));
        std::fs::create_dir_all(&c.workspace).unwrap();
        std::fs::write(c.workspace.join("a.md"), "old").unwrap();
        during(&c, "run-edited", async {
            write(&c, "a.md", "from heron").await;
            write(&c, "b.md", "also").await;
        })
        .await;
        std::fs::write(c.workspace.join("b.md"), "the owner's later edit").unwrap();
        let UndoRun::Done(report) = undo_run(&c.store, "run-edited", None).unwrap() else {
            panic!("expected a report")
        };
        assert!(report.undone.is_empty(), "{report:?}");
        let conflict = report.conflict.expect("the edited file stops the undo");
        assert!(conflict.path.ends_with("b.md"), "{conflict:?}");
        assert!(conflict.why.contains("changed since"), "{conflict:?}");
        assert_eq!(
            std::fs::read_to_string(c.workspace.join("b.md")).unwrap(),
            "the owner's later edit"
        );
        assert_eq!(
            std::fs::read_to_string(c.workspace.join("a.md")).unwrap(),
            "from heron",
            "an earlier file waits until the conflict is settled"
        );
    }

    #[tokio::test]
    async fn a_stop_in_the_middle_says_what_was_already_put_back() {
        let dir = tempfile::tempdir().unwrap();
        let c = ctx(&dir.path().join("ws"));
        std::fs::create_dir_all(&c.workspace).unwrap();
        std::fs::write(c.workspace.join("a.md"), "a-old").unwrap();
        during(&c, "run-middle", async {
            write(&c, "a.md", "a-new").await;
            write(&c, "b.md", "b-new").await;
            write(&c, "c.md", "c-new").await;
        })
        .await;
        // The owner edits the first file written; the two newer ones are restored before it is reached.
        std::fs::write(c.workspace.join("a.md"), "the owner's later edit").unwrap();
        let UndoRun::Done(report) = undo_run(&c.store, "run-middle", None).unwrap() else {
            panic!("expected a report")
        };
        assert_eq!(report.undone.len(), 2, "{report:?}");
        let conflict = report.conflict.expect("the edited file stops the undo");
        assert!(!conflict.why.contains("Nothing was restored"), "{conflict:?}");
        assert!(conflict.why.contains("2 other files from this run were already put back"), "{conflict:?}");
        assert_eq!(std::fs::read_to_string(c.workspace.join("a.md")).unwrap(), "the owner's later edit");
    }

    #[tokio::test]
    async fn restore_anyway_restores_that_file_and_continues() {
        let dir = tempfile::tempdir().unwrap();
        let c = ctx(&dir.path().join("ws"));
        std::fs::create_dir_all(&c.workspace).unwrap();
        std::fs::write(c.workspace.join("a.md"), "a-old").unwrap();
        during(&c, "run-anyway", async {
            write(&c, "a.md", "a-new").await;
            write(&c, "b.md", "b-new").await;
        })
        .await;
        std::fs::write(c.workspace.join("b.md"), "later").unwrap();
        let UndoRun::Done(stopped) = undo_run(&c.store, "run-anyway", None).unwrap() else {
            panic!("expected a stop")
        };
        let confirm = stopped.conflict.unwrap().confirm;
        let UndoRun::Done(report) = undo_run(&c.store, "run-anyway", Some(&confirm)).unwrap()
        else {
            panic!("expected a restore")
        };
        assert!(report.conflict.is_none(), "{report:?}");
        assert_eq!(
            std::fs::read_to_string(c.workspace.join("a.md")).unwrap(),
            "a-old"
        );
        assert!(
            !c.workspace.join("b.md").exists(),
            "the run created b.md, so undo removes it"
        );
        let kept: Vec<_> = std::fs::read_dir(&c.workspace)
            .unwrap()
            .filter_map(|e| e.ok())
            .filter(|e| {
                e.file_name()
                    .to_string_lossy()
                    .starts_with("b.md.before-undo-")
            })
            .collect();
        assert_eq!(kept.len(), 1);
        assert_eq!(std::fs::read_to_string(kept[0].path()).unwrap(), "later");
    }

    #[tokio::test]
    async fn undo_stops_at_a_later_runs_change() {
        let dir = tempfile::tempdir().unwrap();
        let c = ctx(&dir.path().join("ws"));
        std::fs::create_dir_all(&c.workspace).unwrap();
        std::fs::write(c.workspace.join("a.md"), "old").unwrap();
        during(&c, "run-earlier", async {
            write(&c, "a.md", "first run").await
        })
        .await;
        during(&c, "run-later", async {
            write(&c, "a.md", "second run").await
        })
        .await;
        let UndoRun::Done(report) = undo_run(&c.store, "run-earlier", None).unwrap() else {
            panic!("expected a report")
        };
        let conflict = report
            .conflict
            .expect("the later run blocks the earlier one");
        assert!(
            conflict.why.contains("changed again after this run"),
            "{conflict:?}"
        );
        assert_eq!(
            std::fs::read_to_string(c.workspace.join("a.md")).unwrap(),
            "second run"
        );
    }

    #[tokio::test]
    async fn a_reused_checkpoint_id_does_not_restore_the_new_row() {
        let dir = tempfile::tempdir().unwrap();
        let c = ctx(&dir.path().join("ws"));
        std::fs::create_dir_all(&c.workspace).unwrap();
        std::fs::write(c.workspace.join("a.md"), "old").unwrap();
        during(&c, "run-reused", async {
            write(&c, "a.md", "from heron").await
        })
        .await;
        let rec: Value =
            serde_json::from_str(&c.store.kv_get("runfiles:run-reused").unwrap()).unwrap();
        let id = rec["files"][0]["id"].as_i64().unwrap();
        c.store.drop_checkpoint(id).unwrap();
        c.store
            .with_conn(|conn| {
                conn.execute(
                    "INSERT INTO checkpoints(id, ts, session_id, path, existed, prev, after_hash) VALUES (?1, 1, 's', ?2, 1, x'6e6577', 'different')",
                    rusqlite::params![id, c.workspace.join("other.md").to_string_lossy().as_ref()],
                )?;
                Ok(())
            })
            .unwrap();
        std::fs::write(c.workspace.join("other.md"), "do not touch").unwrap();
        let UndoRun::Done(report) = undo_run(&c.store, "run-reused", None).unwrap() else {
            panic!("expected a report")
        };
        assert!(report.undone.is_empty(), "{report:?}");
        assert_eq!(report.skipped.len(), 1);
        assert_eq!(report.skipped[0].why, "already undone or replaced");
        assert_eq!(
            std::fs::read_to_string(c.workspace.join("a.md")).unwrap(),
            "from heron"
        );
        assert_eq!(
            std::fs::read_to_string(c.workspace.join("other.md")).unwrap(),
            "do not touch"
        );
    }

    #[tokio::test]
    async fn a_same_second_rewrite_with_a_different_previous_is_not_the_recorded_change() {
        let dir = tempfile::tempdir().unwrap();
        let c = ctx(&dir.path().join("ws"));
        std::fs::create_dir_all(&c.workspace).unwrap();
        during(&c, "run-rewrite", async {
            write(&c, "a.md", "from heron").await
        })
        .await;
        let rec: Value =
            serde_json::from_str(&c.store.kv_get("runfiles:run-rewrite").unwrap()).unwrap();
        let id = rec["files"][0]["id"].as_i64().unwrap();
        c.store
            .with_conn(|conn| {
                Ok(conn.execute(
                    "UPDATE checkpoints SET existed=1, prev=?1 WHERE id=?2",
                    rusqlite::params![b"someone-else", id],
                )?)
            })
            .unwrap();
        let UndoRun::Done(report) = undo_run(&c.store, "run-rewrite", None).unwrap() else {
            panic!("expected a report")
        };
        assert!(report.undone.is_empty(), "{report:?}");
        assert_eq!(report.skipped[0].why, "already undone or replaced");
        assert_eq!(
            std::fs::read_to_string(c.workspace.join("a.md")).unwrap(),
            "from heron"
        );
    }

    #[tokio::test]
    async fn an_unknown_run_and_a_run_still_going_are_refused() {
        let dir = tempfile::tempdir().unwrap();
        let c = ctx(&dir.path().join("ws"));
        std::fs::create_dir_all(&c.workspace).unwrap();
        assert_eq!(
            undo_run(&c.store, "missing", None).unwrap(),
            UndoRun::Unknown
        );
        during(&c, "run-live", async {
            write(&c, "a.md", "while going").await;
            assert_eq!(
                undo_run(&c.store, "run-live", None).unwrap(),
                UndoRun::Active
            );
            assert_eq!(
                std::fs::read_to_string(c.workspace.join("a.md")).unwrap(),
                "while going"
            );
        })
        .await;
        let UndoRun::Done(report) = undo_run(&c.store, "run-live", None).unwrap() else {
            panic!("the run has finished")
        };
        assert_eq!(report.undone.len(), 1, "{report:?}");
        assert!(
            !c.workspace.join("a.md").exists(),
            "the file did not exist before the run"
        );
    }

    #[tokio::test]
    async fn undo_appends_one_audit_row_and_the_chain_holds() {
        let dir = tempfile::tempdir().unwrap();
        let c = ctx(&dir.path().join("ws"));
        std::fs::create_dir_all(&c.workspace).unwrap();
        during(&c, "run-audit", async { write(&c, "a.md", "x").await }).await;
        let (before, _) = c.store.verify_audit().unwrap();
        let UndoRun::Done(_) = undo_run(&c.store, "run-audit", None).unwrap() else {
            panic!("expected a restore")
        };
        let (checked, altered) = c.store.verify_audit().unwrap();
        assert_eq!(altered, None);
        assert_eq!(checked, before + 1);
        let row = &c.store.audit_log(1).unwrap()[0];
        assert_eq!(row.tool, "undo_run");
        assert_eq!(row.decision, "user");
        assert_eq!(row.session_id, "s");
        assert_eq!(row.args, r#"{"run_id":"run-audit"}"#);
        assert_eq!(row.result, "restored 1 files");
        let UndoRun::Unknown = undo_run(&c.store, "nope", None).unwrap() else {
            panic!("unknown")
        };
        let (again, _) = c.store.verify_audit().unwrap();
        assert_eq!(again, checked, "a refused undo does not write an audit row");
    }

    #[test]
    fn the_model_is_not_given_an_undo_tool() {
        let names: Vec<_> = ToolRegistry::builtin().names();
        assert!(!names.iter().any(|n| n.contains("undo")), "{names:?}");
    }

    #[test]
    fn run_lock_child_holds() {
        let Ok(path) = std::env::var("HERON_RUN_LOCK_FILE") else {
            return;
        };
        let home = std::path::PathBuf::from(std::env::var("HERON_RUN_LOCK_HOME").unwrap());
        let path = std::path::PathBuf::from(path);
        if let Some(dir) = path.parent() {
            std::fs::create_dir_all(dir).unwrap();
        }
        let file = std::fs::OpenOptions::new()
            .read(true)
            .write(true)
            .create(true)
            .truncate(false)
            .open(&path)
            .unwrap();
        file.lock().unwrap();
        std::fs::write(home.join("child-ready"), b"ready").unwrap();
        let release = home.join("child-release");
        let deadline = std::time::Instant::now() + std::time::Duration::from_secs(10);
        while !release.exists() {
            assert!(
                std::time::Instant::now() < deadline,
                "parent did not release the child lock"
            );
            std::thread::sleep(std::time::Duration::from_millis(10));
        }
    }

    #[test]
    fn another_process_holding_the_run_blocks_undo() {
        let dir = tempfile::tempdir().unwrap();
        let db = dir.path().join("heron.db");
        let store = Store::open(&db).unwrap();
        let ws = dir.path().join("ws");
        std::fs::create_dir(&ws).unwrap();
        let file = ws.join("a.md");
        std::fs::write(&file, "old").unwrap();
        let id = store
            .save_checkpoint(
                "s",
                &file.to_string_lossy(),
                Some(b"old"),
                Some(&crate::util::sha256_hex(b"new")),
            )
            .unwrap();
        std::fs::write(&file, "new").unwrap();
        record(&store, "run-held", "s", id).unwrap();
        let lock_path = lock_file_for_test(&store, "run-held").unwrap();
        let ready = dir.path().join("child-ready");
        let release = dir.path().join("child-release");
        let executable = std::env::current_exe().unwrap();
        let mut child = std::process::Command::new(executable)
            .args([
                "--exact",
                "run_undo::tests::run_lock_child_holds",
                "--nocapture",
            ])
            .env("HERON_RUN_LOCK_FILE", &lock_path)
            .env("HERON_RUN_LOCK_HOME", dir.path())
            .spawn()
            .unwrap();
        let deadline = std::time::Instant::now() + std::time::Duration::from_secs(10);
        while !ready.exists() {
            assert!(
                std::time::Instant::now() < deadline,
                "child never took the lock"
            );
            std::thread::sleep(std::time::Duration::from_millis(10));
        }
        assert_eq!(undo_run(&store, "run-held", None).unwrap(), UndoRun::Active);
        assert_eq!(std::fs::read_to_string(&file).unwrap(), "new");
        std::fs::write(&release, b"release").unwrap();
        let status = child.wait().unwrap();
        assert!(status.success(), "{status}");
        let UndoRun::Done(report) = undo_run(&store, "run-held", None).unwrap() else {
            panic!("the other process has finished")
        };
        assert_eq!(report.undone.len(), 1, "{report:?}");
        assert_eq!(std::fs::read_to_string(&file).unwrap(), "old");
    }

    #[tokio::test]
    async fn a_runs_diff_spans_its_writes_and_follows_later_edits() {
        let dir = tempfile::tempdir().unwrap();
        let c = ctx(&dir.path().join("ws"));
        std::fs::write(c.workspace.join("a.md"), "one\ntwo\nthree\n").unwrap();
        during(&c, "run-diff", async {
            write(&c, "a.md", "one\n2\nthree\n").await;
            write(&c, "a.md", "one\n2\nthree\nfour\n").await;
            write(&c, "new.md", "hello\n").await;
        })
        .await;
        let diffs = crate::run_diff::run_diff(&c.store, "run-diff").unwrap().expect("the run wrote files");
        assert_eq!(diffs.len(), 2, "one entry per file: {diffs:?}");
        assert!(diffs[0].path.ends_with("a.md"));
        assert_eq!(diffs[0].status, "changed");
        assert_eq!((diffs[0].added, diffs[0].removed), (2, 1), "first write to last: {:?}", diffs[0].lines);
        assert!(diffs[0].lines.contains(&"-two".to_string()) && diffs[0].lines.contains(&"+four".to_string()));
        assert_eq!(diffs[1].status, "created");
        assert_eq!(diffs[1].lines, vec!["@@ -0,0 +1,1 @@", "+hello"]);

        // A later run writes a.md again: the first run's version comes from that run's saved copy.
        during(&c, "run-later", async { write(&c, "a.md", "rewritten\n").await }).await;
        let again = crate::run_diff::run_diff(&c.store, "run-diff").unwrap().unwrap();
        assert_eq!(again[0], diffs[0], "the diff is the same after a later write");

        // Someone edits new.md by hand: no copy of the run's version exists, and the diff says so.
        std::fs::write(c.workspace.join("new.md"), "edited by hand\n").unwrap();
        let edited = crate::run_diff::run_diff(&c.store, "run-diff").unwrap().unwrap();
        assert!(edited[1].lines.is_empty());
        assert!(edited[1].note.as_deref().unwrap_or("").contains("changed again"));

        assert!(crate::run_diff::run_diff(&c.store, "no-such-run").unwrap().is_none());
        // The number of a saved copy can be used again for another file once the first one is gone.
        c.store.with_conn(|db| Ok(db.execute("UPDATE checkpoints SET ts=ts+9, session_id='other' WHERE path LIKE '%a.md' AND id=(SELECT MIN(id) FROM checkpoints)", [])?)).unwrap();
        let taken = crate::run_diff::run_diff(&c.store, "run-diff").unwrap().unwrap();
        assert!(taken[0].lines.is_empty(), "{:?}", taken[0].lines);
        assert!(taken[0].note.as_deref().unwrap_or("").contains("is gone"), "{:?}", taken[0].note);
        // Reading the diff wrote nothing.
        assert_eq!(std::fs::read_to_string(c.workspace.join("a.md")).unwrap(), "rewritten\n");
    }
}

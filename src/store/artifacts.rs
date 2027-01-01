//! What bots made and the owner keeps: documents, trackers and pages, with their earlier versions
//! (data format 18). Titles, previews and content are sealed like messages.

use super::*;

/// Versions kept of one artifact by each side: this many of the bots' and this many of the owner's, so
/// neither pushes out the other's. The current one is always kept.
pub const KEEP_VERSIONS: i64 = 30;
/// Artifacts kept at once.
pub const MAX_ARTIFACTS: i64 = 1_000;
/// Artifacts one run may make.
pub const MAX_PER_RUN: i64 = 20;
/// Room for all versions of all artifacts together.
pub const MAX_TOTAL_BYTES: i64 = 256 * 1024 * 1024;
/// The owner's changes this close together are one version, so ticking off a tracker is not thirty.
const OWNER_JOIN_SECS: i64 = 600;
/// The `run_id` of a version the owner put back. It joins nothing and nothing joins it.
pub const RESTORED: &str = "restore";
/// The `run_id` of a version in which the owner only ticked or picked. Such versions join each other, and
/// the words stay whose they were, so Heron may go on keeping the artifact up to date.
pub const TICKED: &str = "tick";

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Artifact {
    pub id: i64,
    /// `document`, `tracker` or `page`.
    pub kind: String,
    pub title: String,
    /// A few lines for a small picture of it.
    pub preview: String,
    pub version: i64,
    /// Written, at any time, in a conversation that had read outside content. Never cleared.
    pub outside: bool,
    /// Written, at any time, in a conversation that had read a credential. Never cleared.
    pub secret: bool,
    /// The owner made the current version.
    pub owner_edited: bool,
    pub pinned: bool,
    /// The conversation that made it.
    pub session_id: String,
    /// The task it was made for.
    pub task_id: Option<i64>,
    pub created_at: i64,
    pub updated_at: i64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct ArtifactVersion {
    pub version: i64,
    pub by_owner: bool,
    pub created_at: i64,
}

/// One save.
pub struct Draft<'a> {
    pub title: &'a str,
    pub content: &'a str,
    pub preview: &'a str,
    pub outside: bool,
    pub secret: bool,
    pub by_owner: bool,
    /// The run that saves it. The versions one run makes are joined. Empty outside a run, or `RESTORED` or `TICKED`.
    pub run_id: &'a str,
}

/// The artifact is not at the version the writer last saw.
#[derive(Debug, PartialEq, Eq)]
pub struct ArtifactChanged(pub i64);

impl std::fmt::Display for ArtifactChanged {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "it was changed since and is now at version {}; read it again first", self.0)
    }
}

impl std::error::Error for ArtifactChanged {}

/// To format 18: artifacts and their versions.
pub(super) fn migrate(conn: &Connection) -> Result<()> {
    conn.execute_batch(
        "CREATE TABLE IF NOT EXISTS artifacts(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            kind TEXT NOT NULL CHECK (kind IN ('document','tracker','page')),
            title TEXT NOT NULL,
            preview TEXT NOT NULL,
            version INTEGER NOT NULL,
            outside INTEGER NOT NULL CHECK (outside IN (0, 1)),
            secret INTEGER NOT NULL CHECK (secret IN (0, 1)),
            owner_edited INTEGER NOT NULL DEFAULT 0,
            pinned INTEGER NOT NULL DEFAULT 0,
            made_in_run TEXT NOT NULL DEFAULT '',
            session_id TEXT NOT NULL DEFAULT '',
            task_id INTEGER,
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL
         );
         CREATE TABLE IF NOT EXISTS artifact_versions(
            artifact_id INTEGER NOT NULL REFERENCES artifacts(id) ON DELETE CASCADE,
            version INTEGER NOT NULL,
            title TEXT NOT NULL,
            preview TEXT NOT NULL,
            content TEXT NOT NULL,
            bytes INTEGER NOT NULL,
            run_id TEXT NOT NULL DEFAULT '',
            by_owner INTEGER NOT NULL,
            created_at INTEGER NOT NULL,
            PRIMARY KEY(artifact_id, version)
         );
         CREATE TRIGGER IF NOT EXISTS artifacts_keep_marks BEFORE UPDATE OF outside, secret ON artifacts WHEN NEW.outside < OLD.outside OR NEW.secret < OLD.secret
            BEGIN SELECT RAISE(ABORT, 'an artifact keeps its marks'); END;",
    )?;
    Ok(())
}

const COLUMNS: &str = "id, kind, title, preview, version, outside, secret, owner_edited, pinned, session_id, task_id, created_at, updated_at";

fn row(r: &rusqlite::Row<'_>) -> rusqlite::Result<Artifact> {
    Ok(Artifact {
        id: r.get(0)?,
        kind: r.get(1)?,
        title: r.get(2)?,
        preview: r.get(3)?,
        version: r.get(4)?,
        outside: r.get::<_, i64>(5)? != 0,
        secret: r.get::<_, i64>(6)? != 0,
        owner_edited: r.get::<_, i64>(7)? != 0,
        pinned: r.get::<_, i64>(8)? != 0,
        session_id: r.get(9)?,
        task_id: r.get(10)?,
        created_at: r.get(11)?,
        updated_at: r.get(12)?,
    })
}

/// One artifact as it is shown, with the version asked for.
pub struct Shown {
    pub artifact: Artifact,
    pub title: String,
    pub content: String,
    pub versions: Vec<ArtifactVersion>,
}

fn versions(db: &Connection, id: i64) -> Result<Vec<ArtifactVersion>> {
    let mut st = db.prepare("SELECT version, by_owner, created_at FROM artifact_versions WHERE artifact_id=? ORDER BY version DESC")?;
    let rows = st.query_map([id], |r| Ok(ArtifactVersion { version: r.get(0)?, by_owner: r.get::<_, i64>(1)? != 0, created_at: r.get(2)? }))?.collect::<rusqlite::Result<_>>()?;
    Ok(rows)
}

struct Sealed {
    title: String,
    preview: String,
    content: String,
}

/// Write one version, unless it no longer fits in the room for all of them.
fn add_version(tx: &Connection, id: i64, version: i64, sealed: &Sealed, draft: &Draft<'_>, now: i64) -> Result<()> {
    let used: i64 = tx.query_row("SELECT COALESCE(sum(bytes), 0) FROM artifact_versions", [], |r| r.get(0))?;
    if used + sealed.content.len() as i64 > MAX_TOTAL_BYTES {
        bail!("artifacts already take {} MB; the user has to delete some first", MAX_TOTAL_BYTES / 1024 / 1024);
    }
    tx.execute(
        "INSERT INTO artifact_versions(artifact_id, version, title, preview, content, bytes, run_id, by_owner, created_at) VALUES (?,?,?,?,?,?,?,?,?)",
        params![id, version, sealed.title, sealed.preview, sealed.content, sealed.content.len() as i64, draft.run_id, draft.by_owner as i64, now],
    )?;
    Ok(())
}

impl Store {
    fn opened(&self, mut a: Artifact) -> Artifact {
        a.title = self.open_text(&a.title);
        a.preview = self.open_text(&a.preview);
        a
    }

    /// Every artifact, the last changed first.
    pub fn artifacts(&self) -> Result<Vec<Artifact>> {
        let rows = {
            let db = self.read();
            let mut st = db.prepare(&format!("SELECT {COLUMNS} FROM artifacts ORDER BY updated_at DESC, id DESC"))?;
            let rows = st.query_map([], row)?.collect::<rusqlite::Result<Vec<_>>>()?;
            rows
        };
        Ok(rows.into_iter().map(|a| self.opened(a)).collect())
    }

    pub fn artifact(&self, id: i64) -> Result<Option<Artifact>> {
        let found = self.read().query_row(&format!("SELECT {COLUMNS} FROM artifacts WHERE id=?"), [id], row).optional()?;
        Ok(found.map(|a| self.opened(a)))
    }

    /// The title and content of one version, the current one when none is named.
    pub fn artifact_content(&self, id: i64, version: Option<i64>) -> Result<Option<(String, String)>> {
        let found: Option<(String, String)> = self
            .read()
            .query_row(
                "SELECT v.title, v.content FROM artifact_versions v JOIN artifacts a ON a.id=v.artifact_id WHERE a.id=?1 AND v.version=COALESCE(?2, a.version)",
                params![id, version],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .optional()?;
        Ok(found.map(|(title, content)| (self.open_text(&title), self.open_text(&content))))
    }

    /// An artifact with one version's title and content, the current one when none is named, and the
    /// versions kept, newest first. All as they were at one moment.
    pub fn artifact_shown(&self, id: i64, version: Option<i64>) -> Result<Option<Shown>> {
        let db = self.read();
        let tx = db.unchecked_transaction()?;
        let Some(artifact) = tx.query_row(&format!("SELECT {COLUMNS} FROM artifacts WHERE id=?"), [id], row).optional()? else { return Ok(None) };
        let found: Option<(String, String)> = tx
            .query_row("SELECT title, content FROM artifact_versions WHERE artifact_id=? AND version=?", params![id, version.unwrap_or(artifact.version)], |r| Ok((r.get(0)?, r.get(1)?)))
            .optional()?;
        let Some((title, content)) = found else { return Ok(None) };
        let versions = versions(&tx, id)?;
        drop(tx);
        drop(db);
        Ok(Some(Shown { artifact: self.opened(artifact), title: self.open_text(&title), content: self.open_text(&content), versions }))
    }

    /// The versions kept, newest first.
    pub fn artifact_versions(&self, id: i64) -> Result<Vec<ArtifactVersion>> {
        versions(&self.read(), id)
    }

    /// Whether reading this artifact brings in outside content, and whether a credential. One that can't
    /// be looked up counts as both.
    pub fn artifact_marks(&self, id: i64) -> (bool, bool) {
        self.read().query_row("SELECT outside, secret FROM artifacts WHERE id=?", [id], |r| Ok((r.get::<_, i64>(0)? != 0, r.get::<_, i64>(1)? != 0))).unwrap_or((true, true))
    }

    pub fn create_artifact(&self, kind: &str, session_id: &str, task_id: Option<i64>, draft: &Draft<'_>) -> Result<i64> {
        let sealed = self.seal_draft(draft)?;
        let now = now_ts();
        let mut db = self.db();
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        if tx.query_row("SELECT count(*) FROM artifacts", [], |r| r.get::<_, i64>(0))? >= MAX_ARTIFACTS {
            bail!("there are already {MAX_ARTIFACTS} artifacts; the user has to delete some first");
        }
        if !draft.run_id.is_empty() && tx.query_row("SELECT count(*) FROM artifacts WHERE made_in_run=?", [draft.run_id], |r| r.get::<_, i64>(0))? >= MAX_PER_RUN {
            bail!("this run already made {MAX_PER_RUN} artifacts; put the rest into those");
        }
        tx.execute(
            "INSERT INTO artifacts(kind, title, preview, version, outside, secret, owner_edited, made_in_run, session_id, task_id, created_at, updated_at) VALUES (?,?,?,1,?,?,?,?,?,?,?,?)",
            params![kind, sealed.title, sealed.preview, draft.outside as i64, draft.secret as i64, draft.by_owner as i64, draft.run_id, session_id, task_id, now, now],
        )?;
        let id = tx.last_insert_rowid();
        add_version(&tx, id, 1, &sealed, draft, now)?;
        tx.commit()?;
        Ok(id)
    }

    /// Save a new version over `base`, the version the writer saw. Returns the new version's number, and
    /// `None` when there is no such artifact. Fails with [`ArtifactChanged`] when `base` is not current.
    pub fn update_artifact(&self, id: i64, base: i64, draft: &Draft<'_>) -> Result<Option<i64>> {
        let sealed = self.seal_draft(draft)?;
        let now = now_ts();
        let mut db = self.db();
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        let Some(current) = tx.query_row("SELECT version FROM artifacts WHERE id=?", [id], |r| r.get::<_, i64>(0)).optional()? else { return Ok(None) };
        if current != base {
            bail!(ArtifactChanged(current));
        }
        // The version this one joins: the same run's last, or the owner's from a moment ago. The owner's keep
        // the time of the first, so a long day of small edits is still several versions.
        let mut since = now;
        if draft.by_owner && matches!(draft.run_id, "" | TICKED) {
            let began = tx
                .query_row("SELECT created_at FROM artifact_versions WHERE artifact_id=? AND version=? AND by_owner=1 AND run_id=? AND created_at>?", params![id, current, draft.run_id, now - OWNER_JOIN_SECS], |r| r.get(0))
                .optional()?;
            if let Some(began) = began {
                since = began;
                tx.execute("DELETE FROM artifact_versions WHERE artifact_id=? AND version=?", params![id, current])?;
            }
        } else if !draft.by_owner && !draft.run_id.is_empty() {
            tx.execute("DELETE FROM artifact_versions WHERE artifact_id=? AND version=? AND by_owner=0 AND run_id=?", params![id, current, draft.run_id])?;
        }
        let next = current + 1;
        add_version(&tx, id, next, &sealed, draft, since)?;
        tx.execute(
            "UPDATE artifacts SET title=?, preview=?, version=?, outside=MAX(outside, ?), secret=MAX(secret, ?), owner_edited=CASE WHEN ? THEN owner_edited ELSE ? END, updated_at=? WHERE id=?",
            params![sealed.title, sealed.preview, next, draft.outside as i64, draft.secret as i64, draft.run_id == TICKED, draft.by_owner as i64, now, id],
        )?;
        tx.execute(
            "DELETE FROM artifact_versions WHERE artifact_id=?1 AND by_owner=?2 AND version NOT IN (SELECT version FROM artifact_versions WHERE artifact_id=?1 AND by_owner=?2 ORDER BY version DESC LIMIT ?3)",
            params![id, draft.by_owner as i64, KEEP_VERSIONS],
        )?;
        tx.commit()?;
        Ok(Some(next))
    }

    fn seal_draft(&self, draft: &Draft<'_>) -> Result<Sealed> {
        Ok(Sealed { title: self.seal_text(draft.title)?, preview: self.seal_text(draft.preview)?, content: self.seal_text(draft.content)? })
    }

    pub fn pin_artifact(&self, id: i64, pinned: bool) -> Result<bool> {
        Ok(self.db().execute("UPDATE artifacts SET pinned=? WHERE id=?", params![pinned as i64, id])? > 0)
    }

    pub fn delete_artifact(&self, id: i64) -> Result<bool> {
        let mut db = self.db();
        let tx = db.transaction()?;
        tx.execute("DELETE FROM artifact_versions WHERE artifact_id=?", [id])?;
        let gone = tx.execute("DELETE FROM artifacts WHERE id=?", [id])? > 0;
        tx.commit()?;
        Ok(gone)
    }
}

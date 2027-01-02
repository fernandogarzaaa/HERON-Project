//! What a project holds: its conversations, and what was made in them.

use super::*;
use crate::store::artifacts::Artifact;

/// Conversations that can't be put in a project by hand: a room other people write in, where the
/// owner's notes don't belong, and the ones Heron makes for a plan or for a team's bot.
const NOT_MOVED: &[&str] = &["channel", "automation", "team"];

/// One conversation of a project.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ProjectChat {
    pub project_id: i64,
    pub id: String,
    pub title: String,
    pub updated_at: i64,
    /// Empty ones are not shown until something is said in them.
    pub messages: i64,
    pub archived: bool,
}

impl Store {
    /// The conversations of every project, or of one, the last changed first. What a plan runs in is
    /// not among them: the plan shows that.
    pub fn project_chats(&self, project_id: Option<i64>) -> Result<Vec<ProjectChat>> {
        let db = self.read();
        let mut st = db.prepare(
            "SELECT p.project_id, s.id, s.title, s.updated_at, (SELECT COUNT(*) FROM messages m WHERE m.session_id=s.id), EXISTS (SELECT 1 FROM kv WHERE k = ?2 || s.id)
             FROM session_projects p JOIN sessions s ON s.id=p.session_id
             WHERE (?1 IS NULL OR p.project_id=?1) AND s.origin NOT IN ('automation', 'team') ORDER BY s.updated_at DESC, s.rowid DESC",
        )?;
        let v = st
            .query_map(params![project_id, SessionFlag::Archived.key("")], |r| Ok(ProjectChat { project_id: r.get(0)?, id: r.get(1)?, title: r.get(2)?, updated_at: r.get(3)?, messages: r.get(4)?, archived: r.get(5)? }))?
            .collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }

    /// Every conversation that belongs to a project, a plan's own too.
    pub fn sessions_of_project(&self, project_id: i64) -> Result<Vec<String>> {
        let db = self.read();
        let mut st = db.prepare("SELECT session_id FROM session_projects WHERE project_id=?")?;
        let v = st.query_map([project_id], |r| r.get(0))?.collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }

    /// The artifacts made in a project's conversations, the last changed first.
    pub fn project_artifacts(&self, project_id: i64) -> Result<Vec<Artifact>> {
        let sessions: std::collections::HashSet<String> = self.sessions_of_project(project_id)?.into_iter().collect();
        Ok(self.artifacts()?.into_iter().filter(|a| sessions.contains(&a.session_id)).collect())
    }

    /// For each project: how many artifacts it has and when one last changed.
    pub fn project_artifact_counts(&self) -> Result<HashMap<i64, (i64, i64)>> {
        let db = self.read();
        let mut st = db.prepare("SELECT p.project_id, COUNT(*), MAX(a.updated_at) FROM artifacts a JOIN session_projects p ON p.session_id=a.session_id GROUP BY p.project_id")?;
        let v = st.query_map([], |r| Ok((r.get(0)?, (r.get(1)?, r.get(2)?))))?.collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }

    /// The last thing said in a conversation.
    pub fn last_message(&self, session_id: &str) -> Result<Option<Message>> {
        let stored: Option<String> = self.read().query_row("SELECT json FROM messages WHERE session_id=? ORDER BY id DESC LIMIT 1", [session_id], |r| r.get(0)).optional()?;
        Ok(stored.and_then(|s| serde_json::from_str(&self.open_text(&s)).ok()))
    }

    /// The owner puts a conversation that has already begun into a project, moves it to another, or
    /// takes it out (`None`). Its messages stay as they are; from its next message on it works with
    /// that project's notes.
    pub fn move_session_to_project(&self, session_id: &str, project_id: Option<i64>) -> Result<()> {
        let mut db = self.db();
        let tx = db.transaction()?;
        if let Some(id) = project_id {
            let raw: String = tx.query_row("SELECT payload FROM projects WHERE id=?", [id], |r| r.get(0))?;
            if self.open_intelligence::<crate::intelligence::Project>(&raw)?.archived {
                bail!("project is archived");
            }
        }
        let origin: Option<String> = tx.query_row("SELECT origin FROM sessions WHERE id=?", [session_id], |r| r.get(0)).optional()?;
        match origin {
            None => bail!("session not found"),
            Some(o) if NOT_MOVED.contains(&o.as_str()) => bail!("This conversation can't be put in a project."),
            Some(_) => {}
        }
        tx.execute("DELETE FROM session_projects WHERE session_id=?", [session_id])?;
        if let Some(id) = project_id {
            tx.execute("INSERT INTO session_projects(session_id,project_id) VALUES (?,?)", params![session_id, id])?;
        }
        tx.commit()?;
        Ok(())
    }

    /// Two projects are one: the conversations, notes and plans of `from` go to `into`, and `from` is gone.
    pub fn join_projects(&self, from: i64, into: i64) -> Result<()> {
        let mut db = self.db();
        let tx = db.transaction()?;
        let raw: String = tx.query_row("SELECT payload FROM projects WHERE id=?", [into], |r| r.get(0))?;
        if self.open_intelligence::<crate::intelligence::Project>(&raw)?.archived {
            bail!("project is archived");
        }
        tx.execute("UPDATE session_projects SET project_id=? WHERE project_id=?", [into, from])?;
        for table in ["project_context", "executions"] {
            let rows: Vec<(rusqlite::types::Value, String)> = {
                let mut st = tx.prepare(&format!("SELECT id, payload FROM {table} WHERE project_id=?"))?;
                let rows = st.query_map([from], |r| Ok((r.get(0)?, r.get(1)?)))?.collect::<rusqlite::Result<_>>()?;
                rows
            };
            for (id, raw) in rows {
                let mut held: serde_json::Value = self.open_intelligence(&raw)?;
                held["project_id"] = serde_json::json!(into);
                tx.execute(&format!("UPDATE {table} SET project_id=?, payload=? WHERE id=?"), params![into, self.seal_intelligence(&held)?, id])?;
            }
        }
        tx.execute("DELETE FROM kv WHERE k=?", [format!("project_page:{from}")])?;
        tx.execute("DELETE FROM projects WHERE id=?", [from])?;
        tx.commit()?;
        Ok(())
    }

    /// Finished tool calls of these conversations that changed something, newest first.
    pub fn change_rows_of(&self, sessions: &[String], limit: usize) -> Result<Vec<ChangeRow>> {
        let all = serde_json::to_string(sessions)?;
        let db = self.read();
        let mut st = db.prepare(&format!("{} AND session_id IN (SELECT value FROM json_each(?1)) ORDER BY id DESC LIMIT ?2", changes::CHANGE_SELECT))?;
        let v = st.query_map(params![all, limit as i64], changes::change_row)?.collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }
}

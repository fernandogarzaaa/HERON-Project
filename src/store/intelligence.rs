use super::*;
use crate::intelligence::{ContextEntry, ContextKind, Project, Provenance, Execution, ExecutionPhase, Criterion, ExecutionDetail, Checkpoint, CheckResult};
use serde::{de::DeserializeOwned, Serialize};

pub(super) fn migrate(db: &Connection) -> Result<()> {
    db.execute_batch("CREATE TABLE IF NOT EXISTS projects(id INTEGER PRIMARY KEY, payload TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS project_context(id INTEGER PRIMARY KEY, project_id INTEGER NOT NULL REFERENCES projects(id), payload TEXT NOT NULL);
CREATE INDEX IF NOT EXISTS project_context_project ON project_context(project_id,id);
CREATE TABLE IF NOT EXISTS session_projects(session_id TEXT PRIMARY KEY REFERENCES sessions(id), project_id INTEGER NOT NULL REFERENCES projects(id));
CREATE TABLE IF NOT EXISTS executions(id TEXT PRIMARY KEY, task_id INTEGER NOT NULL REFERENCES tasks(id), project_id INTEGER REFERENCES projects(id), phase TEXT NOT NULL, owner_proc TEXT, payload TEXT NOT NULL, checkpoint TEXT, cancel_requested INTEGER NOT NULL DEFAULT 0);
CREATE INDEX IF NOT EXISTS executions_task ON executions(task_id,id);
CREATE TABLE IF NOT EXISTS execution_steps(execution_id TEXT NOT NULL REFERENCES executions(id), address TEXT NOT NULL, payload TEXT NOT NULL, PRIMARY KEY(execution_id,address));
CREATE TABLE IF NOT EXISTS execution_checks(execution_id TEXT NOT NULL REFERENCES executions(id), criterion_id TEXT NOT NULL, payload TEXT NOT NULL, PRIMARY KEY(execution_id,criterion_id));
CREATE TABLE IF NOT EXISTS trigger_receipts(trigger_id INTEGER NOT NULL REFERENCES schedules(id), event_key TEXT NOT NULL, execution_id TEXT NOT NULL REFERENCES executions(id), PRIMARY KEY(trigger_id,event_key));")?;
    Ok(())
}

/// A message for the owner: its title, when it has one, and its text.
type Notice = (Option<String>, String);

impl Store {
    pub(crate) fn seal_intelligence<T: Serialize>(&self, value: &T) -> Result<String> {
        let plain = serde_json::to_string(value)?;
        let Some(path) = &self.path else { return Ok(plain) };
        let home = path.parent().ok_or_else(|| anyhow!("database has no parent directory"))?;
        let key = crate::config::Config::database_key(home)?;
        crate::fieldcrypt::seal(&key, &plain).map_err(|_| anyhow!("cannot encrypt retained work"))
    }

    pub(crate) fn open_intelligence<T: DeserializeOwned>(&self, stored: &str) -> Result<T> {
        let plain = if let Some(path) = &self.path {
            let home = path.parent().ok_or_else(|| anyhow!("database has no parent directory"))?;
            if !crate::fieldcrypt::is_sealed(stored) {
                return Ok(serde_json::from_str(stored)?);
            }
            let key = crate::config::Config::existing_database_key(home)?;
            crate::fieldcrypt::try_open(&key, stored).map_err(|_| anyhow!("cannot decrypt retained work"))?
        } else { stored.to_string() };
        Ok(serde_json::from_str(&plain)?)
    }

    pub fn create_execution(&self, task_id: i64, project_id: Option<i64>, workflow: crate::workflow::Workflow, inputs: serde_json::Value, criteria: Vec<Criterion>) -> Result<Execution> {
        let now = now_ts();
        let id = uuid::Uuid::new_v4().to_string();
        let session_id = uuid::Uuid::new_v4().simple().to_string()[..12].to_string();
        let definition_hash = hash_fields(&[&serde_json::to_string(&workflow)?, &serde_json::to_string(&inputs)?, &serde_json::to_string(&criteria)?]);
        let execution = Execution { id, task_id, project_id, schedule_id: None, session_id, phase: ExecutionPhase::Draft, workflow, inputs, criteria, definition_hash, created_at: now, updated_at: now };
        let mut db = self.db();
        let tx = db.transaction()?;
        if !tx.query_row("SELECT EXISTS(SELECT 1 FROM tasks WHERE id=?)", [task_id], |r| r.get::<_, bool>(0))? {
            bail!("the task was deleted, so its plan was not kept");
        }
        tx.execute("INSERT INTO sessions(id,title,created_at,updated_at,origin) VALUES (?,?,?,?,'automation')", params![execution.session_id,self.seal_private_in(&tx,"Work plan")?,now,now])?;
        let privacy = crate::model_policy::current();
        if privacy != crate::model_policy::ModelPolicy::Configured {
            Store::kv_set_in(&tx, &format!("session_model_policy:{}", execution.session_id), &serde_json::to_string(&privacy)?)?;
        }
        if let Some(id) = project_id {
            let raw: String = tx.query_row("SELECT payload FROM projects WHERE id=?", [id], |r| r.get(0))?;
            let project: Project = self.open_intelligence(&raw)?;
            if project.archived { bail!("project is archived"); }
            tx.execute("INSERT INTO session_projects(session_id,project_id) VALUES (?,?)", params![execution.session_id,id])?;
        }
        tx.execute("INSERT INTO executions(id,task_id,project_id,phase,payload) VALUES (?,?,?,'draft',?)", params![execution.id,task_id,project_id,self.seal_intelligence(&execution)?])?;
        tx.commit()?;
        Ok(execution)
    }

    pub fn execution(&self, id: &str) -> Result<Option<Execution>> {
        let raw: Option<String> = self.read().query_row("SELECT payload FROM executions WHERE id=?", [id], |r| r.get(0)).optional()?;
        raw.map(|r| self.open_intelligence(&r)).transpose()
    }

    pub fn executions(&self, project_id: Option<i64>, task_id: Option<i64>) -> Result<Vec<Execution>> {
        let db = self.read();
        let mut query = db.prepare("SELECT payload FROM executions WHERE (? IS NULL OR project_id=?) AND (? IS NULL OR task_id=?) ORDER BY rowid DESC LIMIT 100")?;
        let rows = query.query_map(params![project_id,project_id,task_id,task_id], |r| r.get::<_,String>(0))?.collect::<rusqlite::Result<Vec<_>>>()?;
        rows.iter().map(|r| self.open_intelligence(r)).collect()
    }

    pub fn execution_detail(&self, id: &str) -> Result<Option<ExecutionDetail>> {
        let mut guard = self.read();
        let db = guard.transaction()?;
        let raw: Option<String> = db.query_row("SELECT payload FROM executions WHERE id=?",[id],|r|r.get(0)).optional()?;
        let Some(raw) = raw else { return Ok(None) };
        let execution = self.open_intelligence(&raw)?;
        let mut query = db.prepare("SELECT payload FROM execution_steps WHERE execution_id=? ORDER BY rowid")?;
        let raw = query.query_map([id], |r| r.get::<_,String>(0))?.collect::<rusqlite::Result<Vec<_>>>()?;
        let steps = raw.iter().map(|r| self.open_intelligence::<Checkpoint>(r)).collect::<Result<Vec<_>>>()?;
        let mut query = db.prepare("SELECT payload FROM execution_checks WHERE execution_id=? ORDER BY rowid")?;
        let raw = query.query_map([id], |r| r.get::<_,String>(0))?.collect::<rusqlite::Result<Vec<_>>>()?;
        let checks = raw.iter().map(|r| self.open_intelligence::<CheckResult>(r)).collect::<Result<Vec<_>>>()?;
        Ok(Some(ExecutionDetail { execution, steps, checks }))
    }

    pub(crate) fn claim_execution(&self, id: &str, owner: &str) -> Result<Execution> {
        let mut db = self.db();
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        let (raw, cancelled): (String,bool) = tx.query_row("SELECT payload,cancel_requested FROM executions WHERE id=?", [id], |r| Ok((r.get(0)?,r.get(1)?)))?;
        let mut execution: Execution = self.open_intelligence(&raw)?;
        if cancelled || !matches!(execution.phase, ExecutionPhase::Draft | ExecutionPhase::Ready | ExecutionPhase::Interrupted | ExecutionPhase::Failed) { bail!(Immutable); }
        let rows = {
            let mut st = tx.prepare("SELECT payload FROM execution_steps WHERE execution_id=?")?;
            let rows = st.query_map([id], |r| r.get::<_,String>(0))?.collect::<rusqlite::Result<Vec<_>>>()?;
            rows
        };
        for raw in rows {
            let step: Checkpoint = self.open_intelligence(&raw)?;
            if matches!(step.phase, crate::intelligence::StepPhase::Uncertain | crate::intelligence::StepPhase::Running | crate::intelligence::StepPhase::Waiting | crate::intelligence::StepPhase::Failed) { bail!(Immutable); }
        }
        if let Some(project_id) = execution.project_id {
            let raw: String = tx.query_row("SELECT payload FROM projects WHERE id=?", [project_id], |r| r.get(0))?;
            if self.open_intelligence::<Project>(&raw)?.archived { bail!("project is archived"); }
        }
        execution.phase = ExecutionPhase::Running;
        execution.updated_at = now_ts();
        tx.execute("UPDATE executions SET phase='running',owner_proc=?,payload=? WHERE id=?", params![owner,self.seal_intelligence(&execution)?,id])?;
        tx.commit()?;
        Ok(execution)
    }

    pub(crate) fn execution_cancelled(&self, id: &str) -> Result<bool> {
        Ok(self.read().query_row("SELECT cancel_requested FROM executions WHERE id=?", [id], |r| r.get(0))?)
    }

    /// A cancelled run stopped a step that had started and recorded no answer: its effect is unknown.
    pub(crate) fn abandon_cancelled_steps(&self, id: &str) -> Result<()> {
        let mut db = self.db();
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        let rows = {
            let mut st = tx.prepare("SELECT address,payload FROM execution_steps WHERE execution_id=?")?;
            let rows = st.query_map([id], |r| Ok((r.get::<_,String>(0)?,r.get::<_,String>(1)?)))?.collect::<rusqlite::Result<Vec<_>>>()?;
            rows
        };
        for (address, raw) in rows {
            let mut step: Checkpoint = self.open_intelligence(&raw)?;
            if step.phase == crate::intelligence::StepPhase::Running {
                step.phase = crate::intelligence::StepPhase::Uncertain;
                tx.execute("UPDATE execution_steps SET payload=? WHERE execution_id=? AND address=?", params![self.seal_intelligence(&step)?,id,address])?;
            }
        }
        tx.commit()?;
        Ok(())
    }

    pub fn cancel_execution(&self, id: &str) -> Result<()> {
        let mut db = self.db();
        let tx = db.transaction()?;
        self.cancel_execution_in(&tx, id)?;
        tx.commit()?;
        Ok(())
    }

    pub(super) fn cancel_execution_in(&self, tx: &rusqlite::Transaction, id: &str) -> Result<()> {
        let raw: String = tx.query_row("SELECT payload FROM executions WHERE id=?", [id], |r| r.get(0))?;
        let mut execution: Execution = self.open_intelligence(&raw)?;
        if matches!(execution.phase, ExecutionPhase::Verified | ExecutionPhase::Completed | ExecutionPhase::Cancelled) { bail!(Immutable); }
        execution.phase = ExecutionPhase::Cancelled;
        execution.updated_at = now_ts();
        tx.execute("UPDATE executions SET cancel_requested=1,phase='cancelled',payload=? WHERE id=?", params![self.seal_intelligence(&execution)?,id])?;
        Ok(())
    }

    #[cfg_attr(not(test), allow(dead_code))]
    pub(crate) fn save_execution_checkpoint(&self, id: &str, owner: &str, definition_hash: &str, state: &serde_json::Value, step: &Checkpoint) -> Result<()> {
        self.save_execution_cursor(id, owner, definition_hash, state, Some(step), "Work plan")
    }

    /// The notices this cursor has that the saved one had not.
    fn new_notices(&self, tx: &rusqlite::Transaction, id: &str, state: &serde_json::Value) -> Result<Vec<Notice>> {
        let mut notices: Vec<Notice> = serde_json::from_value(state["record"]["notices"].clone()).unwrap_or_default();
        if notices.is_empty() {
            return Ok(notices);
        }
        let saved: Option<String> = tx.query_row("SELECT checkpoint FROM executions WHERE id=?", [id], |r| r.get(0))?;
        let saved = saved.map(|raw| self.open_intelligence::<serde_json::Value>(&raw)).transpose()?;
        let told = saved.and_then(|s| s["record"]["notices"].as_array().map(Vec::len)).unwrap_or(0);
        Ok(notices.split_off(told.min(notices.len())))
    }

    /// Save how far a run has come. What it told the owner since the last time goes into the inbox in
    /// the same transaction, so a finished notify step always has its message there, and only once.
    pub(crate) fn save_execution_cursor(&self, id: &str, owner: &str, definition_hash: &str, state: &serde_json::Value, step: Option<&Checkpoint>, untitled: &str) -> Result<()> {
        if serde_json::to_vec(state)?.len() > 1024 * 1024 { bail!("execution checkpoint exceeds 1 MiB"); }
        let mut db = self.db();
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        let (raw, current_owner, cancelled): (String, Option<String>, bool) = tx.query_row("SELECT payload,owner_proc,cancel_requested FROM executions WHERE id=?", [id], |r| Ok((r.get(0)?,r.get(1)?,r.get(2)?)))?;
        let execution: Execution = self.open_intelligence(&raw)?;
        if current_owner.as_deref() != Some(owner) { bail!("execution no longer owned"); }
        if execution.phase != ExecutionPhase::Running || cancelled {
            let step = step.ok_or_else(|| anyhow::anyhow!("execution no longer running"))?;
            let prior: Option<String> = tx.query_row("SELECT payload FROM execution_steps WHERE execution_id=? AND address=?",params![id,step.address],|r|r.get(0)).optional()?;
            let finishing_started = prior.map(|raw|self.open_intelligence::<Checkpoint>(&raw)).transpose()?.is_some_and(|prior|prior.phase == crate::intelligence::StepPhase::Running)
                && matches!(step.phase,crate::intelligence::StepPhase::Succeeded | crate::intelligence::StepPhase::Failed);
            if execution.phase != ExecutionPhase::Cancelled || !finishing_started { bail!("execution no longer running"); }
        }
        if execution.definition_hash != definition_hash { bail!("execution definition changed"); }
        for (title, body) in self.new_notices(&tx, id, state)? {
            super::inbox::insert(&tx, title.as_deref().unwrap_or(untitled), &body)?;
        }
        tx.execute("UPDATE executions SET checkpoint=? WHERE id=?", params![self.seal_intelligence(state)?,id])?;
        if let Some(step) = step {
        tx.execute("INSERT INTO execution_steps(execution_id,address,payload) VALUES (?,?,?) ON CONFLICT(execution_id,address) DO UPDATE SET payload=excluded.payload", params![id,step.address,self.seal_intelligence(step)?])?;
        }
        tx.commit()?;
        Ok(())
    }

    pub(crate) fn execution_checkpoint(&self, id: &str) -> Result<Option<serde_json::Value>> {
        let raw: Option<String> = self.read().query_row("SELECT checkpoint FROM executions WHERE id=?", [id], |r| r.get(0))?;
        raw.map(|r| self.open_intelligence(&r)).transpose()
    }

    pub(crate) fn recover_execution(&self, id: &str, home: &std::path::Path) -> Result<bool> {
        let mut db = self.db();
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        let (raw, owner): (String,Option<String>) = tx.query_row("SELECT payload,owner_proc FROM executions WHERE id=?", [id], |r| Ok((r.get(0)?,r.get(1)?)))?;
        let mut execution: Execution = self.open_intelligence(&raw)?;
        if execution.phase != ExecutionPhase::Running { return Ok(false); }
        if let Some(owner) = owner { if !crate::journal::Lease::is_dead(home, &owner) { return Ok(false); } }
        let rows = {
            let mut st = tx.prepare("SELECT address,payload FROM execution_steps WHERE execution_id=?")?;
            let rows = st.query_map([id], |r| Ok((r.get::<_,String>(0)?,r.get::<_,String>(1)?)))?.collect::<rusqlite::Result<Vec<_>>>()?;
            rows
        };
        for (address, raw) in rows {
            let mut step: Checkpoint = self.open_intelligence(&raw)?;
            if step.phase == crate::intelligence::StepPhase::Running {
                step.phase = crate::intelligence::StepPhase::Uncertain;
                tx.execute("UPDATE execution_steps SET payload=? WHERE execution_id=? AND address=?", params![self.seal_intelligence(&step)?,id,address])?;
            }
        }
        execution.phase = ExecutionPhase::Interrupted;
        execution.updated_at = now_ts();
        tx.execute("UPDATE executions SET phase='interrupted',owner_proc=NULL,payload=? WHERE id=?",params![self.seal_intelligence(&execution)?,id])?;
        tx.commit()?;
        Ok(true)
    }

    pub fn bind_session_project(&self, session_id: &str, project_id: Option<i64>) -> Result<()> {
        let mut db = self.db();
        let tx = db.transaction()?;
        self.bind_session_project_in(&tx, session_id, project_id)?;
        tx.commit()?;
        Ok(())
    }

    /// A new conversation of the owner's in a project. Both are saved, or neither is.
    pub fn create_session_in_project(&self, project_id: i64) -> Result<String> {
        let mut db = self.db();
        let tx = db.transaction()?;
        let id = Self::create_session_in(&tx, "", "user")?;
        self.bind_session_project_in(&tx, &id, Some(project_id))?;
        tx.commit()?;
        Ok(id)
    }

    fn bind_session_project_in(&self, tx: &Connection, session_id: &str, project_id: Option<i64>) -> Result<()> {
        if let Some(id) = project_id {
            let raw: String = tx.query_row("SELECT payload FROM projects WHERE id=?", [id], |r| r.get(0))?;
            let project: Project = self.open_intelligence(&raw)?;
            if project.archived { bail!("project is archived"); }
        }
        let exists: bool = tx.query_row("SELECT EXISTS(SELECT 1 FROM sessions WHERE id=?)", [session_id], |r| r.get(0))?;
        if !exists { bail!("session not found"); }
        let populated: bool = tx.query_row("SELECT EXISTS(SELECT 1 FROM messages WHERE session_id=?)", [session_id], |r| r.get(0))?;
        if populated { bail!("Start a new conversation to change its project."); }
        tx.execute("DELETE FROM session_projects WHERE session_id=?", [session_id])?;
        if let Some(id) = project_id {
            tx.execute("INSERT INTO session_projects(session_id,project_id) VALUES (?,?)", params![session_id,id])?;
        }
        Ok(())
    }

    pub fn session_project(&self, session_id: &str) -> Result<Option<i64>> {
        Ok(self.read().query_row("SELECT project_id FROM session_projects WHERE session_id=?", [session_id], |r| r.get(0)).optional()?)
    }

    pub fn update_project(&self, id: i64, name: &str, summary: &str, archived: bool) -> Result<Project> {
        validate_text(name,120,false)?;
        validate_text(summary,4000,true)?;
        let mut db = self.db();
        let tx = db.transaction()?;
        let raw: String = tx.query_row("SELECT payload FROM projects WHERE id=?", [id], |r| r.get(0))?;
        let mut project: Project = self.open_intelligence(&raw)?;
        project.name = name.trim().into();
        project.summary = summary.into();
        project.archived = archived;
        project.revision += 1;
        project.updated_at = now_ts();
        tx.execute("UPDATE projects SET payload=? WHERE id=?", params![self.seal_intelligence(&project)?,id])?;
        tx.commit()?;
        Ok(project)
    }

    pub fn delete_project_context(&self, project_id: i64, id: i64) -> Result<bool> {
        Ok(self.db().execute("DELETE FROM project_context WHERE id=? AND project_id=?", params![id,project_id])? == 1)
    }

    pub fn create_project(&self, name: &str, summary: &str) -> Result<Project> {
        validate_text(name, 120, false)?;
        validate_text(summary, 4000, true)?;
        let now = now_ts();
        let mut project = Project { id: 0, name: name.trim().into(), summary: summary.into(), archived: false, revision: 1, created_at: now, updated_at: now };
        let mut db = self.db();
        let tx = db.transaction()?;
        tx.execute("INSERT INTO projects(payload) VALUES (?)", [self.seal_intelligence(&project)?])?;
        project.id = tx.last_insert_rowid();
        tx.execute("UPDATE projects SET payload=? WHERE id=?", params![self.seal_intelligence(&project)?, project.id])?;
        tx.commit()?;
        Ok(project)
    }

    pub fn project(&self, id: i64) -> Result<Option<Project>> {
        let raw: Option<String> = self.read().query_row("SELECT payload FROM projects WHERE id=?", [id], |r| r.get(0)).optional()?;
        raw.map(|r| self.open_intelligence(&r)).transpose()
    }

    pub fn projects(&self) -> Result<Vec<Project>> {
        let db = self.read();
        let mut stmt = db.prepare("SELECT payload FROM projects ORDER BY id DESC LIMIT 100")?;
        let raw = stmt.query_map([], |r| r.get::<_, String>(0))?.collect::<rusqlite::Result<Vec<_>>>()?;
        raw.iter().map(|r| self.open_intelligence(r)).collect()
    }

    pub fn add_project_context(&self, project_id: i64, kind: ContextKind, content: &str, source_ref: Option<String>, provenance: Provenance) -> Result<ContextEntry> {
        validate_text(content, 8000, false)?;
        if let Some(reference) = &source_ref { validate_text(reference, 2000, true)?; }
        let mut entry = ContextEntry { id: 0, project_id, kind, content: content.into(), source_ref, provenance, created_at: now_ts() };
        let mut db = self.db();
        let tx = db.transaction()?;
        let raw: String = tx.query_row("SELECT payload FROM projects WHERE id=?", [project_id], |r| r.get(0))?;
        let project: Project = self.open_intelligence(&raw)?;
        if project.archived { bail!("project is archived"); }
        tx.execute("INSERT INTO project_context(project_id,payload) VALUES (?,?)", params![project_id, self.seal_intelligence(&entry)?])?;
        entry.id = tx.last_insert_rowid();
        tx.execute("UPDATE project_context SET payload=? WHERE id=?", params![self.seal_intelligence(&entry)?, entry.id])?;
        tx.commit()?;
        Ok(entry)
    }

    pub fn project_context(&self, project_id: i64) -> Result<Vec<ContextEntry>> {
        let db = self.read();
        let mut stmt = db.prepare("SELECT payload FROM project_context WHERE project_id=? ORDER BY id")?;
        let raw = stmt.query_map([project_id], |r| r.get::<_, String>(0))?.collect::<rusqlite::Result<Vec<_>>>()?;
        raw.iter().map(|r| self.open_intelligence(r)).collect()
    }
}

/// Where a run left an execution: the phase it finished in and the checks it recorded.
impl Store {
    /// Record how the owning run ended. Only the run that still owns a running execution may finish
    /// it: a cancelled, recovered or re-claimed execution is left as it is.
    pub(crate) fn finish_execution(&self, id: &str, owner: &str, phase: ExecutionPhase, checks: &[CheckResult]) -> Result<bool> {
        let mut db = self.db();
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        let (raw, current_owner, cancelled): (String, Option<String>, bool) = tx.query_row("SELECT payload,owner_proc,cancel_requested FROM executions WHERE id=?", [id], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))?;
        let mut execution: Execution = self.open_intelligence(&raw)?;
        if cancelled || current_owner.as_deref() != Some(owner) || execution.phase != ExecutionPhase::Running {
            return Ok(false);
        }
        execution.phase = phase;
        execution.updated_at = now_ts();
        tx.execute("UPDATE executions SET phase=?,owner_proc=NULL,payload=? WHERE id=?", params![phase_name(phase), self.seal_intelligence(&execution)?, id])?;
        tx.execute("DELETE FROM execution_checks WHERE execution_id=?", [id])?;
        for check in checks {
            tx.execute("INSERT INTO execution_checks(execution_id,criterion_id,payload) VALUES (?,?,?)", params![id, check.criterion_id, self.seal_intelligence(check)?])?;
        }
        tx.commit()?;
        Ok(true)
    }

    /// Replace the plan of an execution that has not started. Anything started is immutable.
    pub fn replace_draft_plan(&self, id: &str, workflow: crate::workflow::Workflow, inputs: serde_json::Value, criteria: Vec<Criterion>) -> Result<Option<Execution>> {
        let mut db = self.db();
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        let Some(raw): Option<String> = tx.query_row("SELECT payload FROM executions WHERE id=?", [id], |r| r.get(0)).optional()? else { return Ok(None) };
        let mut execution: Execution = self.open_intelligence(&raw)?;
        let started: bool = tx.query_row("SELECT checkpoint IS NOT NULL OR EXISTS(SELECT 1 FROM execution_steps WHERE execution_id=?1) FROM executions WHERE id=?1", [id], |r| r.get(0))?;
        if execution.phase != ExecutionPhase::Draft || started {
            bail!(Immutable);
        }
        execution.definition_hash = hash_fields(&[&serde_json::to_string(&workflow)?, &serde_json::to_string(&inputs)?, &serde_json::to_string(&criteria)?]);
        execution.workflow = workflow;
        execution.inputs = inputs;
        execution.criteria = criteria;
        execution.updated_at = now_ts();
        tx.execute("UPDATE executions SET payload=? WHERE id=?", params![self.seal_intelligence(&execution)?, id])?;
        tx.commit()?;
        Ok(Some(execution))
    }

    /// The owner confirms one owner-confirmation criterion of a run that has finished its steps.
    /// Machine predicates are never confirmed this way. All criteria satisfied makes it Verified.
    pub fn confirm_criterion(&self, id: &str, criterion_id: &str) -> Result<()> {
        let mut db = self.db();
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        let raw: String = tx.query_row("SELECT payload FROM executions WHERE id=?", [id], |r| r.get(0))?;
        let mut execution: Execution = self.open_intelligence(&raw)?;
        let criterion = execution.criteria.iter().find(|c| c.id == criterion_id).ok_or_else(|| anyhow!("no such criterion"))?;
        if criterion.check != crate::intelligence::Check::OwnerConfirmation {
            bail!(Immutable);
        }
        if !matches!(execution.phase, ExecutionPhase::NeedsAttention | ExecutionPhase::Verified) {
            bail!(Immutable);
        }
        let result = CheckResult { criterion_id: criterion_id.into(), outcome: crate::intelligence::CheckOutcome::OwnerConfirmed, observed: "Confirmed by the owner".into(), evidence_ref: None, checked_at: now_ts() };
        tx.execute("INSERT INTO execution_checks(execution_id,criterion_id,payload) VALUES (?,?,?) ON CONFLICT(execution_id,criterion_id) DO UPDATE SET payload=excluded.payload", params![id, criterion_id, self.seal_intelligence(&result)?])?;
        let raws = {
            let mut st = tx.prepare("SELECT payload FROM execution_checks WHERE execution_id=?")?;
            let rows = st.query_map([id], |r| r.get::<_, String>(0))?.collect::<rusqlite::Result<Vec<_>>>()?;
            rows
        };
        let checks = raws.iter().map(|r| self.open_intelligence::<CheckResult>(r)).collect::<Result<Vec<_>>>()?;
        if all_satisfied(&execution.criteria, &checks) {
            execution.phase = ExecutionPhase::Verified;
        }
        execution.updated_at = now_ts();
        tx.execute("UPDATE executions SET phase=?,payload=? WHERE id=?", params![phase_name(execution.phase), self.seal_intelligence(&execution)?, id])?;
        tx.commit()?;
        Ok(())
    }

    /// Settle the pending action of a stopped execution: `state` is its cursor after an observed
    /// result or an owner-accepted retry, and `step` the step's new record. No owner holds the
    /// execution; it becomes Interrupted, so the owner resumes it explicitly.
    pub(crate) fn reconcile_execution(&self, id: &str, definition_hash: &str, state: &serde_json::Value, step: &Checkpoint) -> Result<()> {
        if serde_json::to_vec(state)?.len() > 1024 * 1024 { bail!("execution checkpoint exceeds 1 MiB"); }
        let mut db = self.db();
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        let (raw, owner, cancelled): (String, Option<String>, bool) = tx.query_row("SELECT payload,owner_proc,cancel_requested FROM executions WHERE id=?", [id], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))?;
        let mut execution: Execution = self.open_intelligence(&raw)?;
        if cancelled || owner.is_some() || !matches!(execution.phase, ExecutionPhase::Interrupted | ExecutionPhase::Failed | ExecutionPhase::WaitingApproval | ExecutionPhase::NeedsAttention) {
            bail!(Immutable);
        }
        if execution.definition_hash != definition_hash { bail!("execution definition changed"); }
        execution.phase = ExecutionPhase::Interrupted;
        execution.updated_at = now_ts();
        tx.execute("UPDATE executions SET phase='interrupted',checkpoint=?,payload=? WHERE id=?", params![self.seal_intelligence(state)?, self.seal_intelligence(&execution)?, id])?;
        tx.execute("INSERT INTO execution_steps(execution_id,address,payload) VALUES (?,?,?) ON CONFLICT(execution_id,address) DO UPDATE SET payload=excluded.payload", params![id, step.address, self.seal_intelligence(step)?])?;
        tx.commit()?;
        Ok(())
    }

    /// Every trigger (enabled or not), for the Triggers list.
    pub fn all_triggers(&self) -> Result<Vec<super::Schedule>> {
        let db = self.read();
        let mut st = db.prepare(&format!("SELECT {SCHED_COLS} FROM schedules WHERE cron LIKE '@%' ORDER BY id"))?;
        let v = st.query_map([], row_to_schedule)?.collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }

    /// Admit one event for a trigger: the receipt, its execution and the trigger's cursor are written
    /// in one transaction. An event already received admits nothing (and still moves the cursor).
    #[allow(clippy::too_many_arguments)]
    pub(crate) fn admit_trigger_event(&self, trigger_id: i64, event_key: &str, cursor_key: &str, cursor: &str, task_id: i64, workflow: &crate::workflow::Workflow, inputs: serde_json::Value, criteria: &[Criterion]) -> Result<Option<Execution>> {
        let now = now_ts();
        let mut db = self.db();
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        tx.execute("INSERT INTO kv(k,v) VALUES (?,?) ON CONFLICT(k) DO UPDATE SET v=excluded.v", params![cursor_key, cursor])?;
        let seen: bool = tx.query_row("SELECT EXISTS(SELECT 1 FROM trigger_receipts WHERE trigger_id=? AND event_key=?)", params![trigger_id, event_key], |r| r.get(0))?;
        if seen {
            tx.commit()?;
            return Ok(None);
        }
        let id = uuid::Uuid::new_v4().to_string();
        let session_id = uuid::Uuid::new_v4().simple().to_string()[..12].to_string();
        let definition_hash = hash_fields(&[&serde_json::to_string(workflow)?, &serde_json::to_string(&inputs)?, &serde_json::to_string(criteria)?]);
        let execution = Execution { id, task_id, project_id: None, schedule_id: Some(trigger_id), session_id, phase: ExecutionPhase::Ready, workflow: workflow.clone(), inputs, criteria: criteria.to_vec(), definition_hash, created_at: now, updated_at: now };
        tx.execute("INSERT INTO sessions(id,title,created_at,updated_at,origin) VALUES (?,?,?,?,'automation')", params![execution.session_id, self.seal_private_in(&tx,"Triggered work")?, now, now])?;
        tx.execute("INSERT INTO kv(k,v) SELECT ?, v FROM kv WHERE k=?", params![format!("session_model_policy:{}", execution.session_id), format!("job_model_policy:{trigger_id}")])?;
        // What set the trigger off is outside content: the run's conversation starts tainted.
        tx.execute("INSERT INTO kv(k,v) VALUES (?,'1') ON CONFLICT(k) DO UPDATE SET v=excluded.v", [format!("tainted:{}", execution.session_id)])?;
        tx.execute("INSERT INTO executions(id,task_id,project_id,phase,payload) VALUES (?,?,NULL,'ready',?)", params![execution.id, task_id, self.seal_intelligence(&execution)?])?;
        tx.execute("INSERT INTO trigger_receipts(trigger_id,event_key,execution_id) VALUES (?,?,?)", params![trigger_id, event_key, execution.id])?;
        tx.commit()?;
        Ok(Some(execution))
    }

    /// Admitted executions of a trigger that have not been started yet (including after a restart).
    pub(crate) fn admitted_ready(&self, trigger_id: i64) -> Result<Vec<String>> {
        let db = self.read();
        let mut st = db.prepare("SELECT e.id FROM trigger_receipts r JOIN executions e ON e.id=r.execution_id WHERE r.trigger_id=? AND e.phase='ready' AND e.cancel_requested=0 ORDER BY e.rowid")?;
        let v = st.query_map([trigger_id], |r| r.get(0))?.collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }

    /// How many events a trigger has admitted, for evidence and tests.
    pub fn trigger_receipt_count(&self, trigger_id: i64) -> Result<i64> {
        Ok(self.read().query_row("SELECT COUNT(*) FROM trigger_receipts WHERE trigger_id=?", [trigger_id], |r| r.get(0))?)
    }

    /// Executions left running by a process that has exited.
    pub(crate) fn running_execution_ids(&self) -> Result<Vec<String>> {
        let db = self.read();
        let mut st = db.prepare("SELECT id FROM executions WHERE phase='running'")?;
        let v = st.query_map([], |r| r.get(0))?.collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }
}

/// A lifecycle transition that the execution's state does not allow (HTTP 409).
#[derive(Debug)]
pub struct Immutable;
impl std::fmt::Display for Immutable {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("this execution cannot change in its current state")
    }
}
impl std::error::Error for Immutable {}

/// A task cannot be deleted while work plans or triggers still depend on it (HTTP 409).
#[derive(Debug)]
pub struct TaskBusy(pub String);
impl std::fmt::Display for TaskBusy {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result { f.write_str(&self.0) }
}
impl std::error::Error for TaskBusy {}

pub(crate) fn phase_name(phase: ExecutionPhase) -> String {
    serde_json::to_value(phase).ok().and_then(|v| v.as_str().map(String::from)).unwrap_or_default()
}

/// Every criterion has a passing machine check or an owner confirmation (for owner criteria only).
pub fn all_satisfied(criteria: &[Criterion], checks: &[CheckResult]) -> bool {
    use crate::intelligence::{Check, CheckOutcome};
    criteria.iter().all(|c| {
        !c.check.is_blank() && checks.iter().any(|r| {
            r.criterion_id == c.id
                && match c.check {
                    Check::OwnerConfirmation => r.outcome == CheckOutcome::OwnerConfirmed,
                    _ => r.outcome == CheckOutcome::Passed,
                }
        })
    })
}

fn validate_text(text: &str, max: usize, empty: bool) -> Result<()> {
    if (!empty && text.trim().is_empty()) || text.chars().count() > max { bail!("text must contain {} to {max} characters", if empty { 0 } else { 1 }); }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    fn plan(store: &Store) -> Execution {
        let task = store.add_task("Proof", "", 1, None).unwrap();
        store.create_execution(task, None, crate::workflow::Workflow { steps: vec![] }, serde_json::json!({}), vec![]).unwrap()
    }

    #[test]
    fn checkpoint_recovery_preserves_full_context_and_blocks_uncertain_replay() {
        let home = tempfile::tempdir().unwrap();
        let store = Store::open(&home.path().join("heron.db")).unwrap();
        let execution = plan(&store);
        store.claim_execution(&execution.id,"dead-owner").unwrap();
        assert!(store.claim_execution(&execution.id,"other").is_err());
        let state = serde_json::json!({"outputs":{"first":"x".repeat(2000)},"budget":12,"frames":[{"loop":3}]});
        let step = Checkpoint { address:"loop/3/write".into(), step_id:"write".into(), phase:crate::intelligence::StepPhase::Running, output:"".into(), evidence_ref:None, updated_at:0 };
        store.save_execution_checkpoint(&execution.id,"dead-owner",&execution.definition_hash,&state,&step).unwrap();
        assert!(store.save_execution_checkpoint(&execution.id,"other",&execution.definition_hash,&state,&step).is_err());
        assert!(store.recover_execution(&execution.id,home.path()).unwrap());
        assert_eq!(store.execution_checkpoint(&execution.id).unwrap(),Some(state));
        assert_eq!(store.execution_detail(&execution.id).unwrap().unwrap().steps[0].phase,crate::intelligence::StepPhase::Uncertain);
        assert!(store.claim_execution(&execution.id,"new-owner").is_err());
    }

    #[test]
    fn cancellation_keeps_observed_completion_but_rejects_new_steps() {
        let store = Store::in_memory().unwrap();
        let execution = plan(&store);
        store.claim_execution(&execution.id,"owner").unwrap();
        let mut step = Checkpoint {address:"write".into(),step_id:"write".into(),phase:crate::intelligence::StepPhase::Running,output:"".into(),evidence_ref:None,updated_at:0};
        store.save_execution_checkpoint(&execution.id,"owner",&execution.definition_hash,&serde_json::json!({}),&step).unwrap();
        store.cancel_execution(&execution.id).unwrap();
        step.phase = crate::intelligence::StepPhase::Succeeded;
        step.output = "file written".into();
        store.save_execution_checkpoint(&execution.id,"owner",&execution.definition_hash,&serde_json::json!({"write":"file written"}),&step).unwrap();
        let detail = store.execution_detail(&execution.id).unwrap().unwrap();
        assert_eq!(detail.execution.phase,ExecutionPhase::Cancelled);
        assert_eq!(detail.steps[0].output,"file written");
        step.address = "next".into();
        step.phase = crate::intelligence::StepPhase::Running;
        assert!(store.save_execution_checkpoint(&execution.id,"owner",&execution.definition_hash,&serde_json::json!({}),&step).is_err());
    }

    #[test]
    fn live_lease_cannot_be_recovered_and_cancel_blocks_checkpoints() {
        let home = tempfile::tempdir().unwrap();
        let store = Store::open(&home.path().join("heron.db")).unwrap();
        crate::journal::Lease::acquire(home.path()).unwrap();
        let execution = plan(&store);
        let owner = crate::journal::proc_id();
        store.claim_execution(&execution.id,owner).unwrap();
        assert!(!store.recover_execution(&execution.id,home.path()).unwrap());
        store.cancel_execution(&execution.id).unwrap();
        assert!(store.execution_cancelled(&execution.id).unwrap());
        let step = Checkpoint { address:"a".into(),step_id:"a".into(),phase:crate::intelligence::StepPhase::Succeeded,output:"done".into(),evidence_ref:None,updated_at:0 };
        assert!(store.save_execution_checkpoint(&execution.id,owner,&execution.definition_hash,&serde_json::json!({}),&step).is_err());
    }

    #[test]
    fn project_context_is_isolated_and_reopens_encrypted() {
        let home = tempfile::tempdir().unwrap();
        let path = home.path().join("heron.db");
        let store = Store::open(&path).unwrap();
        let a = store.create_project("Private project alpha", "Confidential launch plan").unwrap();
        let b = store.create_project("Project beta", "").unwrap();
        store.add_project_context(a.id, ContextKind::Constraint, "Secret launch is Friday", None, Provenance::Owner).unwrap();
        assert!(store.project_context(b.id).unwrap().is_empty());
        let raw: String = store.db().query_row("SELECT payload FROM project_context", [], |r| r.get(0)).unwrap();
        assert!(crate::fieldcrypt::is_sealed(&raw));
        assert!(!raw.contains("Secret launch"));
        drop(store);
        let reopened = Store::open(&path).unwrap();
        assert_eq!(reopened.project_context(a.id).unwrap()[0].content, "Secret launch is Friday");
        assert_eq!(reopened.project(a.id).unwrap().unwrap(), a);
    }
    #[test]
    fn archive_and_populated_session_reject_new_binding() {
        let store = Store::in_memory().unwrap();
        let a = store.create_project("A", "").unwrap();
        let b = store.create_project("B", "").unwrap();
        let session = store.create_session("Conversation", "desk").unwrap();
        store.bind_session_project(&session, Some(a.id)).unwrap();
        store.db().execute("INSERT INTO messages(session_id,json,created_at) VALUES (?,'{}',0)", [&session]).unwrap();
        assert!(store.bind_session_project(&session, Some(b.id)).is_err());
        assert_eq!(store.session_project(&session).unwrap(), Some(a.id));
        store.update_project(b.id, "B", "", true).unwrap();
        let empty = store.create_session("New", "desk").unwrap();
        assert!(store.bind_session_project(&empty, Some(b.id)).is_err());
        assert!(store.add_project_context(b.id, ContextKind::Decision, "No new work", None, Provenance::Owner).is_err());
        assert!(store.project_context(b.id).unwrap().is_empty());
    }

    #[test]
    fn migration_preserves_v9_data_and_creates_upgrade_snapshot() {
        let home = tempfile::tempdir().unwrap();
        let path = home.path().join("heron.db");
        let mut db = Connection::open(&path).unwrap();
        super::super::migrate(&mut db, &STEPS[..9]).unwrap();
        db.execute("INSERT INTO sessions(id,title,created_at,updated_at) VALUES ('old','Kept',0,0)", []).unwrap();
        drop(db);
        let store = Store::open(&path).unwrap();
        assert_eq!(user_version(&store.db()).unwrap(), super::super::SCHEMA_VERSION);
        let title: String = store.db().query_row("SELECT title FROM sessions WHERE id='old'", [], |r| r.get(0)).unwrap();
        assert!(crate::fieldcrypt::is_sealed(&title));
        assert_eq!(store.try_open_text(&title).unwrap(), "Kept");
        assert_eq!(store.session_title("old"), "Kept");
        let backups: Vec<_> = std::fs::read_dir(home.path().join("backups")).unwrap().map(|p| p.unwrap().path()).collect();
        assert_eq!(backups.len(), 1);
        let old = Connection::open(&backups[0]).unwrap();
        assert_eq!(user_version(&old).unwrap(), 9);
        store.create_project("New context", "Backed up with the core").unwrap();
        let copied = home.path().join("copy.db");
        snapshot_to(&store.db(), &copied).unwrap();
        let copy = Store::open(&copied).unwrap();
        assert_eq!(copy.projects().unwrap()[0].name, "New context");
    }

    fn count(store: &Store, sql: &str) -> i64 {
        store.db().query_row(sql, [], |r| r.get(0)).unwrap()
    }

    #[test]
    fn deleting_a_conversation_started_in_a_project_leaves_no_binding() {
        let store = Store::in_memory().unwrap();
        let project = store.create_project("Proof", "").unwrap();
        let session = store.create_session("In a project", "user").unwrap();
        store.bind_session_project(&session, Some(project.id)).unwrap();
        store.delete_session(&session).unwrap();
        assert_eq!(count(&store, "SELECT COUNT(*) FROM session_projects"), 0);
        assert!(!store.list_sessions(100, true).unwrap().iter().any(|s| s.id == session));
    }

    #[test]
    fn deleting_a_task_that_had_a_plan_removes_the_plan_and_its_rows() {
        let store = Store::in_memory().unwrap();
        let execution = plan(&store);
        let keep = plan(&store);
        store.db().execute("INSERT INTO execution_steps(execution_id,address,payload) VALUES (?,'a','{}')", [&execution.id]).unwrap();
        store.db().execute("INSERT INTO execution_checks(execution_id,criterion_id,payload) VALUES (?,'c','{}')", [&execution.id]).unwrap();
        assert_eq!(store.delete_task(execution.task_id).unwrap(), Some(1));
        assert!(store.execution(&execution.id).unwrap().is_none());
        assert_eq!(count(&store, "SELECT COUNT(*) FROM execution_steps"), 0);
        assert_eq!(count(&store, "SELECT COUNT(*) FROM execution_checks"), 0);
        assert!(store.execution(&keep.id).unwrap().is_some());
    }

    #[test]
    fn removing_a_trigger_that_fired_removes_its_receipts() {
        let store = Store::in_memory().unwrap();
        let task = store.add_task("Proof", "", 1, None).unwrap();
        let trigger = store.add_schedule("watch", "@inbox", "automation", 0, "").unwrap();
        let workflow = crate::workflow::Workflow { steps: vec![] };
        store.admit_trigger_event(trigger, "event-1", "cursor", "1", task, &workflow, serde_json::json!({}), &[]).unwrap().unwrap();
        assert_eq!(store.trigger_receipt_count(trigger).unwrap(), 1);
        assert!(store.remove_schedule(trigger).unwrap());
        assert_eq!(store.trigger_receipt_count(trigger).unwrap(), 0);
    }

    fn set_phase(store: &Store, id: &str, phase: &str) {
        store.db().execute("UPDATE executions SET phase=? WHERE id=?", params![phase, id]).unwrap();
    }

    #[test]
    fn a_task_with_a_running_plan_cannot_be_deleted() {
        let store = Store::in_memory().unwrap();
        let execution = plan(&store);
        set_phase(&store, &execution.id, "running");
        let err = store.delete_task(execution.task_id).unwrap_err();
        assert!(err.chain().any(|c| c.downcast_ref::<TaskBusy>().is_some()), "{err:#}");
        assert!(store.execution(&execution.id).unwrap().is_some());
        assert_eq!(count(&store, "SELECT COUNT(*) FROM tasks"), 1);
    }

    #[test]
    fn a_task_with_a_ready_plan_cannot_be_deleted() {
        let store = Store::in_memory().unwrap();
        let execution = plan(&store);
        set_phase(&store, &execution.id, "ready");
        assert!(store.delete_task(execution.task_id).is_err());
        assert!(store.execution(&execution.id).unwrap().is_some());
    }

    #[test]
    fn deleting_a_task_keeps_a_triggers_deduplication() {
        let store = Store::in_memory().unwrap();
        let task = store.add_task("Proof", "", 1, None).unwrap();
        let trigger = store.add_schedule("watch", "@inbox", "automation", 0, "").unwrap();
        let workflow = crate::workflow::Workflow { steps: vec![] };
        let admitted = store.admit_trigger_event(trigger, "event-1", "cursor", "1", task, &workflow, serde_json::json!({}), &[]).unwrap().unwrap();
        set_phase(&store, &admitted.id, "completed");
        assert!(store.delete_task(task).is_err());
        assert_eq!(store.trigger_receipt_count(trigger).unwrap(), 1);
        assert!(store.admit_trigger_event(trigger, "event-1", "cursor", "1", task, &workflow, serde_json::json!({}), &[]).unwrap().is_none());
    }

    #[test]
    fn removing_a_trigger_closes_its_ready_executions() {
        let store = Store::in_memory().unwrap();
        let task = store.add_task("Proof", "", 1, None).unwrap();
        let trigger = store.add_schedule("watch", "@inbox", "automation", 0, "").unwrap();
        let workflow = crate::workflow::Workflow { steps: vec![] };
        let admitted = store.admit_trigger_event(trigger, "event-1", "cursor", "1", task, &workflow, serde_json::json!({}), &[]).unwrap().unwrap();
        assert!(store.remove_schedule(trigger).unwrap());
        assert_eq!(count(&store, "SELECT COUNT(*) FROM executions WHERE phase='ready'"), 0);
        assert_eq!(store.execution(&admitted.id).unwrap().unwrap().phase, ExecutionPhase::Cancelled);
        assert!(store.delete_task(task).is_ok());
    }

    #[test]
    fn deleting_a_task_removes_its_work_plan_conversations_unless_pinned() {
        let store = Store::in_memory().unwrap();
        let project = store.create_project("Proof", "").unwrap();
        let task = store.add_task("Proof", "", 1, None).unwrap();
        let wf = || crate::workflow::Workflow { steps: vec![] };
        let gone = store.create_execution(task, Some(project.id), wf(), serde_json::json!({}), vec![]).unwrap();
        let kept = store.create_execution(task, Some(project.id), wf(), serde_json::json!({}), vec![]).unwrap();
        store.set_session_flag(&kept.session_id, SessionFlag::Pinned, true).unwrap();
        assert_eq!(store.delete_task(task).unwrap(), Some(2));
        let sessions = store.list_sessions(100, true).unwrap();
        assert!(!sessions.iter().any(|s| s.id == gone.session_id));
        assert!(sessions.iter().any(|s| s.id == kept.session_id));
        assert_eq!(count(&store, "SELECT COUNT(*) FROM session_projects"), 1);
    }

    #[test]
    fn invalid_project_input_creates_nothing() {
        let store = Store::in_memory().unwrap();
        assert!(store.create_project(" ", "").is_err());
        assert!(store.create_project(&"a".repeat(121), "").is_err());
        assert!(store.projects().unwrap().is_empty());
    }
}

#[cfg(test)]
#[path = "../bug_props/store_intelligence.rs"]
mod bug_properties;

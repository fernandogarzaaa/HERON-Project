use super::*;
use memory_lifecycle::EXPIRED;
use rusqlite::TransactionBehavior::Immediate;
use serde::Deserialize;
use std::time::{SystemTime, UNIX_EPOCH};

const CLEARED: &str = "awareness:cleared_ns";
const SCAN: &str = "awareness:scan";
const CHANGED: &str = "awareness:changed_ns";
const REFLECTION_CHANGED: &str = "awareness:reflection_changed_ns";
const DISABLED: &str = "awareness:disabled_ns";
const PAUSED: &str = "awareness:paused_ns";
const EXCLUDED: &str = "awareness:excluded_ns";

pub(crate) struct ScanWindow {
    pub(crate) last: Option<i64>,
    cleared: u64,
    excluded: Vec<(u64, u64)>,
}

impl ScanWindow {
    pub(crate) fn accepts(&self, modified: SystemTime) -> bool {
        let Some(ns) = modified.duration_since(UNIX_EPOCH).ok().and_then(|v| u64::try_from(v.as_nanos()).ok()) else {
            return false;
        };
        let next = self.excluded.partition_point(|&(_, end)| end < ns);
        ns > self.cleared && self.excluded.get(next).is_none_or(|&(start, _)| ns < start)
    }
}

fn nanos(db: &Connection, key: &str) -> Result<u64> {
    Ok(value(db, key)?.map(|s| s.parse()).transpose()?.unwrap_or_default())
}

fn exclusions(db: &Connection) -> Result<Vec<(u64, u64)>> {
    Ok(value(db, EXCLUDED)?.map(|s| serde_json::from_str(&s)).transpose()?.unwrap_or_default())
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) struct AwarenessEpoch(u64);

impl AwarenessEpoch {
    fn read(db: &Connection) -> Result<Self> {
        Ok(Self(nanos(db, CLEARED)?.max(nanos(db, CHANGED)?)))
    }

    fn for_reflection(db: &Connection) -> Result<Self> {
        Ok(Self(Self::read(db)?.0.max(nanos(db, REFLECTION_CHANGED)?)))
    }

    fn next(db: &Connection) -> Result<u64> {
        let now = u64::try_from(SystemTime::now().duration_since(UNIX_EPOCH)?.as_nanos())?;
        Ok(now.max(Self::for_reflection(db)?.0.checked_add(1).context("Invalid Awareness cutoff")?))
    }

    pub(super) fn check(self, store: &Store, db: &Connection, reflection: bool) -> Result<()> {
        let current = if reflection { Self::for_reflection(db)? } else { Self::read(db)? };
        if self != current {
            bail!("Awareness activity changed.");
        }
        if !store.can_record_awareness(db, reflection)? {
            bail!("Awareness is inactive.");
        }
        Ok(())
    }
}

#[derive(Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub(crate) enum ScanResult {
    Never,
    Unknown,
    Success,
    Partial,
    Error,
}

#[derive(Serialize, Deserialize)]
struct Scan {
    attempted_at: Option<i64>,
    result: ScanResult,
    recorded: Option<usize>,
}

#[derive(Serialize)]
struct Retained {
    count: i64,
    last_at: Option<i64>,
}

#[derive(Serialize)]
pub(crate) struct Evidence {
    as_of: i64,
    paused: bool,
    background_owner: bool,
    background_eligible: bool,
    files: Retained,
    chats: Retained,
    scan: Scan,
    reflection_enabled: bool,
    reflection_attempted_at: Option<i64>,
    pending_memories: Retained,
    confirmed_memories: i64,
}

fn value(db: &Connection, key: &str) -> Result<Option<String>> {
    Ok(db.query_row("SELECT v FROM kv WHERE k=?", [key], |row| row.get(0)).optional()?)
}

fn timestamp(db: &Connection, key: &str) -> Result<Option<i64>> {
    Ok(value(db, key)?.map(|s| s.parse()).transpose()?)
}

/// How far a file trigger has read, as the number of the last change it saw. Changes can be noticed
/// late and many carry the same second, so their time does not say what is new.
pub(crate) fn file_trigger_key(trigger: i64) -> String {
    format!("trigger_cursor:{trigger}:file")
}

/// Changes made before this moment are not for the trigger, however late they are noticed.
pub(super) fn file_trigger_since(trigger: i64) -> String {
    format!("trigger_cursor:{trigger}:since")
}

/// The numbers of deleted rows are given out again, so a cursor past the last one left moves back to it.
pub(super) fn file_triggers_after_delete(db: &Connection) -> Result<()> {
    db.execute(
        "UPDATE kv SET v=(SELECT COALESCE(MAX(id),0) FROM observations)
         WHERE k GLOB 'trigger_cursor:*:file' AND CAST(v AS INTEGER)>(SELECT COALESCE(MAX(id),0) FROM observations)",
        [],
    )?;
    Ok(())
}

impl Store {
    fn change_awareness_interval(db: &Connection, key: &str, stop: bool) -> Result<()> {
        if stop && value(db, key)?.is_some() {
            return Ok(());
        }
        let now = AwarenessEpoch::next(db)?;
        Self::kv_set_in(db, CHANGED, &now.to_string())?;
        if stop {
            return Self::kv_set_in(db, key, &now.to_string());
        }
        let mut start = nanos(db, key)?;
        let mut skipped = exclusions(db)?;
        let oldest = now.saturating_sub(8 * 86_400 * 1_000_000_000);
        skipped.retain(|&(_, end)| end >= oldest);
        while let Some(&(earlier, end)) = skipped.last() {
            if end < start {
                break;
            }
            start = start.min(earlier);
            skipped.pop();
        }
        skipped.push((start, now));
        Self::kv_set_in(db, EXCLUDED, &serde_json::to_string(&skipped)?)?;
        db.execute("DELETE FROM kv WHERE k=?", [key])?;
        Ok(())
    }

    pub(crate) fn save_awareness_toggle(&self, enabled: bool, save: impl FnOnce() -> Result<()>) -> Result<()> {
        let mut db = self.db();
        let tx = db.transaction_with_behavior(Immediate)?;
        Self::change_awareness_interval(&tx, DISABLED, !enabled)?;
        save()?;
        tx.commit()?;
        Ok(())
    }

    pub(crate) fn save_reflection_toggle(&self, save: impl FnOnce() -> Result<()>) -> Result<()> {
        let mut db = self.db();
        let tx = db.transaction_with_behavior(Immediate)?;
        Self::kv_set_in(&tx, REFLECTION_CHANGED, &AwarenessEpoch::next(&tx)?.to_string())?;
        save()?;
        tx.commit()?;
        Ok(())
    }

    pub(crate) fn save_pause(&self, paused: bool) -> Result<()> {
        let mut db = self.db();
        let tx = db.transaction_with_behavior(Immediate)?;
        if (value(&tx, "paused")?.as_deref() == Some("1")) != paused {
            Self::change_awareness_interval(&tx, PAUSED, paused)?;
            Self::kv_set_in(&tx, "paused", if paused { "1" } else { "0" })?;
        }
        tx.commit()?;
        Ok(())
    }

    fn can_record_awareness(&self, db: &Connection, reflection: bool) -> Result<bool> {
        if value(db, "paused")?.as_deref() == Some("1") || value(db, DISABLED)?.is_some() {
            return Ok(false);
        }
        Ok(self.live_app().is_none_or(|app| {
            let cfg = app.cfg();
            cfg.agent.ambient_context && (!reflection || cfg.agent.reflect)
        }))
    }

    pub(crate) fn awareness_evidence(&self, enabled: bool, reflection_enabled: bool, background_owner: bool) -> Result<Evidence> {
        let db = self.read();
        let tx = db.unchecked_transaction()?;
        let paused = value(&tx, "paused")?.as_deref() == Some("1");
        let observations = |kind: &str| tx.query_row(
            "SELECT COUNT(*), MAX(ts) FROM observations WHERE kind=?", [kind],
            |row| Ok(Retained { count: row.get(0)?, last_at: row.get(1)? }),
        );
        let (pending_memories, confirmed_memories) = tx.query_row(
            &format!("SELECT COUNT(*) FILTER (WHERE confirmed=0), MAX(created_at) FILTER (WHERE confirmed=0),
                      COUNT(*) FILTER (WHERE confirmed=1) FROM memories
                      WHERE source='observed' AND invalid_at IS NULL AND id NOT IN ({EXPIRED})"),
            [], |row| Ok((Retained { count: row.get(0)?, last_at: row.get(1)? }, row.get(2)?)),
        )?;
        let scan = match value(&tx, SCAN)? {
            Some(s) => serde_json::from_str(&s)?,
            None => {
                let attempted_at = timestamp(&tx, "observer_last")?;
                let result = if attempted_at.is_some() { ScanResult::Unknown } else { ScanResult::Never };
                Scan { attempted_at, result, recorded: None }
            }
        };
        let evidence = Evidence {
            as_of: now_ts(), paused, background_owner,
            background_eligible: enabled && !paused && background_owner && value(&tx, DISABLED)?.is_none(),
            files: observations("file")?, chats: observations("chat")?, scan,
            reflection_enabled, reflection_attempted_at: timestamp(&tx, "reflect_last")?,
            pending_memories, confirmed_memories,
        };
        tx.commit()?;
        Ok(evidence)
    }

    pub(crate) fn file_observations_since(&self, since: i64, limit: usize) -> Result<Vec<(i64, String)>> {
        let db = self.read();
        let mut stmt = db.prepare("SELECT ts, subject FROM observations WHERE kind='file' AND ts>=? ORDER BY ts DESC, id DESC LIMIT ?")?;
        let rows = stmt.query_map(params![since, limit as i64], |r| Ok((r.get(0)?, r.get(1)?)))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// Start a file trigger: from now on (`None`), or from where a cursor in seconds, which earlier
    /// versions kept under `old_key`, had come to.
    pub(crate) fn start_file_trigger(&self, trigger: i64, old_key: &str) -> Result<Option<i64>> {
        let mut db = self.db();
        let tx = db.transaction_with_behavior(Immediate)?;
        let last: i64 = tx.query_row("SELECT COALESCE(MAX(id),0) FROM observations", [], |r| r.get(0))?;
        let old = timestamp(&tx, old_key)?;
        let from = match old {
            Some(seen) => tx.query_row("SELECT COALESCE(MIN(id)-1,?2) FROM observations WHERE kind='file' AND ts>?1", [seen, last], |r| r.get(0))?,
            None => last,
        };
        Self::kv_set_in(&tx, &file_trigger_since(trigger), &old.map_or_else(now_ts, |seen| seen + 1).to_string())?;
        Self::kv_set_in(&tx, &file_trigger_key(trigger), &from.to_string())?;
        tx.execute("DELETE FROM kv WHERE k=?", [old_key])?;
        tx.commit()?;
        Ok(old.map(|_| from))
    }

    /// The file changes noticed after `cursor`, in the order they were noticed: (position, time, path).
    /// A change from before the trigger was started keeps its place with an empty path.
    pub(crate) fn file_trigger_page(&self, trigger: i64, cursor: i64, limit: usize) -> Result<Vec<(i64, i64, String)>> {
        let db = self.read();
        let since = timestamp(&db, &file_trigger_since(trigger))?.unwrap_or(0);
        let mut stmt = db.prepare("SELECT id, ts, CASE WHEN ts>=?3 THEN subject ELSE '' END FROM observations WHERE kind='file' AND id>?1 ORDER BY id LIMIT ?2")?;
        let rows = stmt.query_map(params![cursor, limit as i64, since], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    pub(crate) fn begin_scan(&self, now: i64) -> Result<(AwarenessEpoch, ScanWindow)> {
        let mut db = self.db();
        let tx = db.transaction_with_behavior(Immediate)?;
        if !self.can_record_awareness(&tx, false)? {
            bail!("Awareness is inactive.");
        }
        let epoch = AwarenessEpoch::read(&tx)?;
        let window = ScanWindow { last: timestamp(&tx, "observer_last")?, cleared: nanos(&tx, CLEARED)?, excluded: exclusions(&tx)? };
        let scan = Scan { attempted_at: Some(now), result: ScanResult::Unknown, recorded: None };
        Self::kv_set_in(&tx, SCAN, &serde_json::to_string(&scan)?)?;
        tx.commit()?;
        Ok((epoch, window))
    }

    pub(crate) fn finish_scan(&self, epoch: AwarenessEpoch, now: i64, result: ScanResult, changes: &[(String, i64)]) -> Result<usize> {
        let mut db = self.db();
        let tx = db.transaction_with_behavior(Immediate)?;
        epoch.check(self, &tx, false)?;
        let mut recorded = 0;
        if result != ScanResult::Error {
            let mut insert = tx.prepare("INSERT OR IGNORE INTO observations(ts, kind, subject, bucket) VALUES (?1, 'file', ?2, ?1/1800)")?;
            for (path, modified_at) in changes {
                recorded += insert.execute(params![modified_at, path])?;
            }
            Self::kv_set_in(&tx, "observer_last", &now.to_string())?;
            tx.execute("DELETE FROM observations WHERE kind IN ('file','chat') AND ts<?", [now - 30 * 86_400])?;
            file_triggers_after_delete(&tx)?;
        }
        let scan = Scan { attempted_at: Some(now), result, recorded: (result != ScanResult::Error).then_some(recorded) };
        Self::kv_set_in(&tx, SCAN, &serde_json::to_string(&scan)?)?;
        tx.commit()?;
        Ok(recorded)
    }

    pub(crate) fn reflection_epoch(&self) -> Result<AwarenessEpoch> {
        let db = self.read();
        let tx = db.unchecked_transaction()?;
        let epoch = AwarenessEpoch::for_reflection(&tx)?;
        tx.commit()?;
        Ok(epoch)
    }

    pub(crate) fn awareness_epoch(&self) -> Result<AwarenessEpoch> {
        let db = self.read();
        let tx = db.unchecked_transaction()?;
        let epoch = AwarenessEpoch::read(&tx)?;
        tx.commit()?;
        Ok(epoch)
    }

    pub(crate) fn active_awareness_epoch(&self) -> Result<Option<AwarenessEpoch>> {
        let db = self.read();
        let tx = db.unchecked_transaction()?;
        let epoch = if self.can_record_awareness(&tx, false)? { Some(AwarenessEpoch::read(&tx)?) } else { None };
        tx.commit()?;
        Ok(epoch)
    }

    pub(crate) fn observe_chat(&self, epoch: AwarenessEpoch, session: &str) -> Result<()> {
        let mut db = self.db();
        let tx = db.transaction_with_behavior(Immediate)?;
        epoch.check(self, &tx, false)?;
        Self::observe_in(&tx, "chat", session, now_ts())?;
        tx.commit()?;
        Ok(())
    }

    pub(crate) fn begin_reflection(&self, epoch: AwarenessEpoch, now: i64) -> Result<bool> {
        let mut db = self.db();
        let tx = db.transaction_with_behavior(Immediate)?;
        if epoch != AwarenessEpoch::for_reflection(&tx)? || !self.can_record_awareness(&tx, true)? {
            return Ok(false);
        }
        Self::kv_set_in(&tx, "reflect_last", &now.to_string())?;
        tx.commit()?;
        Ok(true)
    }

    pub(crate) fn clear_awareness(&self) -> Result<(usize, usize)> {
        self.delete_source_with("observed", |tx| {
            Self::kv_set_in(tx, CLEARED, &AwarenessEpoch::next(tx)?.to_string())?;
            tx.execute("DELETE FROM kv WHERE k IN ('observer_last','reflect_last',?1,?2)", [SCAN, EXCLUDED])?;
            let deleted = tx.execute("DELETE FROM observations WHERE kind IN ('file','chat')", [])?;
            file_triggers_after_delete(tx)?;
            Ok(deleted)
        })
    }
}

use super::*;
use memory_lifecycle::EXPIRED;
use rusqlite::TransactionBehavior::Immediate;
use serde::Deserialize;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

const CLEARED: &str = "awareness:cleared_ns";
const SCAN: &str = "awareness:scan";

#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) struct AwarenessEpoch(u64);

impl AwarenessEpoch {
    fn read(db: &Connection) -> Result<Self> {
        Ok(Self(value(db, CLEARED)?.map(|s| s.parse()).transpose()?.unwrap_or_default()))
    }

    pub(crate) fn cutoff(self) -> SystemTime {
        UNIX_EPOCH + Duration::from_nanos(self.0)
    }

    pub(super) fn check(self, store: &Store, db: &Connection, reflection: bool) -> Result<()> {
        if self != Self::read(db)? {
            bail!("Awareness was cleared.");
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

impl Store {
    fn can_record_awareness(&self, db: &Connection, reflection: bool) -> Result<bool> {
        if value(db, "paused")?.as_deref() == Some("1") {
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
            as_of: now_ts(), paused, background_owner, background_eligible: enabled && !paused && background_owner,
            files: observations("file")?, chats: observations("chat")?, scan,
            reflection_enabled, reflection_attempted_at: timestamp(&tx, "reflect_last")?,
            pending_memories, confirmed_memories,
        };
        tx.commit()?;
        Ok(evidence)
    }

    pub(crate) fn begin_scan(&self, now: i64) -> Result<(AwarenessEpoch, Option<i64>)> {
        let mut db = self.db();
        let tx = db.transaction_with_behavior(Immediate)?;
        if !self.can_record_awareness(&tx, false)? {
            bail!("Awareness is inactive.");
        }
        let epoch = AwarenessEpoch::read(&tx)?;
        let last = timestamp(&tx, "observer_last")?;
        let scan = Scan { attempted_at: Some(now), result: ScanResult::Unknown, recorded: None };
        Self::kv_set_in(&tx, SCAN, &serde_json::to_string(&scan)?)?;
        tx.commit()?;
        Ok((epoch, last))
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
        }
        let scan = Scan { attempted_at: Some(now), result, recorded: (result != ScanResult::Error).then_some(recorded) };
        Self::kv_set_in(&tx, SCAN, &serde_json::to_string(&scan)?)?;
        tx.commit()?;
        Ok(recorded)
    }

    pub(crate) fn awareness_epoch(&self) -> Result<AwarenessEpoch> {
        AwarenessEpoch::read(&self.read())
    }

    pub(crate) fn active_awareness_epoch(&self) -> Result<Option<AwarenessEpoch>> {
        let db = self.read();
        if !self.can_record_awareness(&db, false)? {
            return Ok(None);
        }
        Ok(Some(AwarenessEpoch::read(&db)?))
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
        if epoch != AwarenessEpoch::read(&tx)? || !self.can_record_awareness(&tx, true)? {
            return Ok(false);
        }
        Self::kv_set_in(&tx, "reflect_last", &now.to_string())?;
        tx.commit()?;
        Ok(true)
    }

    pub(crate) fn clear_awareness(&self) -> Result<(usize, usize)> {
        self.delete_source_with("observed", |tx| {
            let now = u64::try_from(SystemTime::now().duration_since(UNIX_EPOCH)?.as_nanos())?;
            let epoch = now.max(AwarenessEpoch::read(tx)?.0.checked_add(1).context("Invalid Awareness cutoff")?);
            Self::kv_set_in(tx, CLEARED, &epoch.to_string())?;
            tx.execute("DELETE FROM kv WHERE k IN ('observer_last','reflect_last',?1)", [SCAN])?;
            Ok(tx.execute("DELETE FROM observations WHERE kind IN ('file','chat')", [])?)
        })
    }
}

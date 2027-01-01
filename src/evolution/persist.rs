//! SQLite rows for signals, candidates, references and progress. Research rows cannot be inserted
//! with the taint mark cleared: the table checks `research_tainted = 1`.

use super::{CandidateStatus, EvolutionCandidate, LimitationSignal, ProgressEvent, SignalKind, VerificationReceipt};
use crate::store::Store;
use anyhow::{anyhow, bail, Context, Result};
use rusqlite::{params, OptionalExtension};

pub fn record_signal(store: &Store, kind: SignalKind, location: &str, summary: &str, version: &str, commit: &str, origin_tainted: bool) -> Result<LimitationSignal> {
    let summary = crate::util::redact_secrets(summary);
    let summary: String = summary.chars().take(500).collect();
    let location = location.chars().take(240).collect::<String>();
    let context_hash = crate::util::sha256_hex(format!("{}\n{location}\n{summary}", kind.as_str()).as_bytes());
    let now = crate::util::now_ts();
    let tainted = origin_tainted as i64;
    let existing: Option<(String, i64, i64)> = store.with_conn(|conn| {
        let mut st = conn.prepare("SELECT id, count, first_seen FROM evolution_signals WHERE kind=? AND location=? AND context_hash=? AND version=? AND \"commit\"=? AND origin_tainted=?")?;
        let row = st.query_row(params![kind.as_str(), location, context_hash, version, commit, tainted], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?))).optional()?;
        Ok(row)
    })?;
    let signal = if let Some((id, count, first_seen)) = existing {
        let count = count + 1;
        store.with_conn(|conn| {
            conn.execute("UPDATE evolution_signals SET count=?, last_seen=?, summary=? WHERE id=?", params![count, now, summary, id])?;
            Ok(())
        })?;
        LimitationSignal { id, kind, location, summary, context_hash, count, first_seen, last_seen: now, version: version.to_string(), commit: commit.to_string(), origin_tainted }
    } else {
        let id = super::new_id();
        store.with_conn(|conn| {
            conn.execute(
                "INSERT INTO evolution_signals(id, kind, location, summary, context_hash, count, first_seen, last_seen, version, \"commit\", origin_tainted) VALUES (?,?,?,?,?,?,?,?,?,?,?)",
                params![id, kind.as_str(), location, summary, context_hash, 1, now, now, version, commit, tainted],
            )?;
            Ok(())
        })?;
        drop_old_signals(store, MAX_SIGNALS)?;
        LimitationSignal { id, kind, location, summary, context_hash, count: 1, first_seen: now, last_seen: now, version: version.to_string(), commit: commit.to_string(), origin_tainted }
    };
    let _ = write_memory(store, &signal);
    Ok(signal)
}

/// How many signals are kept. Every failure with a new text makes one.
const MAX_SIGNALS: usize = 500;

/// Forget the signals seen longest ago, with their memories.
fn drop_old_signals(store: &Store, keep: usize) -> Result<()> {
    let old: Vec<String> = store.with_conn(|conn| {
        let mut st = conn.prepare("SELECT id FROM evolution_signals ORDER BY last_seen DESC, rowid DESC LIMIT -1 OFFSET ?")?;
        let rows = st.query_map([keep as i64], |r| r.get(0))?.collect::<rusqlite::Result<Vec<_>>>()?;
        Ok(rows)
    })?;
    for id in old {
        let key = memory_key(&id);
        if let Some(memory) = store.kv_get(&key).and_then(|m| m.parse().ok()) {
            store.delete_memory(memory)?;
        }
        store.with_conn(|conn| {
            conn.execute("DELETE FROM kv WHERE k=?", [&key])?;
            conn.execute("DELETE FROM evolution_signals WHERE id=?", [&id])?;
            Ok(())
        })?;
    }
    Ok(())
}

/// Where the memory of a signal is noted.
fn memory_key(signal: &str) -> String {
    format!("evolution-memory:{signal}")
}

pub fn list_signals(store: &Store) -> Result<Vec<LimitationSignal>> {
    store.with_conn(|conn| {
        let mut st = conn.prepare("SELECT id, kind, location, summary, context_hash, count, first_seen, last_seen, version, \"commit\", origin_tainted FROM evolution_signals ORDER BY last_seen DESC, id")?;
        let rows = st.query_map([], map_signal)?.collect::<rusqlite::Result<Vec<_>>>()?;
        Ok(rows)
    })
}

fn map_signal(row: &rusqlite::Row<'_>) -> rusqlite::Result<LimitationSignal> {
    let kind: String = row.get(1)?;
    Ok(LimitationSignal {
        id: row.get(0)?,
        kind: SignalKind::parse(&kind).unwrap_or(SignalKind::Error),
        location: row.get(2)?,
        summary: row.get(3)?,
        context_hash: row.get(4)?,
        count: row.get(5)?,
        first_seen: row.get(6)?,
        last_seen: row.get(7)?,
        version: row.get(8)?,
        commit: row.get(9)?,
        origin_tainted: row.get::<_, i64>(10)? != 0,
    })
}

fn write_memory(store: &Store, signal: &LimitationSignal) -> Result<()> {
    let content = format!(
        "[heron-evolution-signal]\nid: {}\nkind: {}\nlocation: {}\nsummary: {}\ncontext_hash: {}\ncount: {}\nversion: {}\ncommit: {}\norigin_tainted: {}",
        signal.id,
        signal.kind.as_str(),
        signal.location,
        signal.summary,
        signal.context_hash,
        signal.count,
        signal.version,
        signal.commit,
        signal.origin_tainted
    );
    let source = if signal.origin_tainted { "outside" } else { "evolution" };
    let vector = crate::memory::local_embed(&content);
    let bytes: Vec<u8> = vector.iter().flat_map(|n| n.to_le_bytes()).collect();
    let key = memory_key(&signal.id);
    let tags = if signal.origin_tainted { "evolution,tainted" } else { "evolution" };
    let saved = store.kv_get(&key);
    if saved.as_deref() == Some("forgotten") {
        return Ok(());
    }
    if let Some(id) = saved.and_then(|s| s.parse::<i64>().ok()) {
        store.update_memory(id, &content, tags, 0.4, Some(&bytes), false, crate::embed::HASH_TAG)?;
        return Ok(());
    }
    let id = store.insert_memory("evolution_signal", &content, tags, 0.4, source, Some(&bytes), false, crate::embed::HASH_TAG)?;
    store.kv_set(&key, &id.to_string())?;
    Ok(())
}

pub fn save_candidate(store: &Store, candidate: &EvolutionCandidate) -> Result<()> {
    if candidate.references.iter().any(|r| !r.research_tainted) {
        bail!("a research reference cannot be stored as trusted");
    }
    let refs_force_taint = !candidate.references.is_empty();
    let research_tainted = candidate.research_tainted || refs_force_taint;
    let receipt = serde_json::to_string(&candidate.verification_receipt).unwrap_or_else(|_| "{}".into());
    let signals = serde_json::to_string(&candidate.signal_ids).unwrap_or_else(|_| "[]".into());
    let files = serde_json::to_string(&candidate.files_touched).unwrap_or_else(|_| "[]".into());
    store.with_conn(|conn| {
        conn.execute(
            "INSERT INTO evolution_candidates(id, signal_ids, title, diagnosis, proposed_plan, branch_name, diff_patch, files_touched, regression_test_summary, fence_verdict, status, approval_nonce, approval_diff_hash, approval_expires_at, created_at, origin_tainted, research_tainted, owner_requested, verification_receipt, rollback_reason, commit_sha)
             VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
             ON CONFLICT(id) DO UPDATE SET
               signal_ids=excluded.signal_ids, title=excluded.title, diagnosis=excluded.diagnosis, proposed_plan=excluded.proposed_plan,
               branch_name=excluded.branch_name, diff_patch=excluded.diff_patch, files_touched=excluded.files_touched,
               regression_test_summary=excluded.regression_test_summary, fence_verdict=excluded.fence_verdict, status=excluded.status,
               approval_nonce=excluded.approval_nonce, approval_diff_hash=excluded.approval_diff_hash, approval_expires_at=excluded.approval_expires_at,
               origin_tainted=excluded.origin_tainted, research_tainted=excluded.research_tainted, owner_requested=excluded.owner_requested,
               verification_receipt=excluded.verification_receipt, rollback_reason=excluded.rollback_reason, commit_sha=excluded.commit_sha",
            params![
                candidate.id,
                signals,
                candidate.title,
                candidate.diagnosis,
                candidate.proposed_plan,
                candidate.branch_name,
                candidate.diff_patch,
                files,
                candidate.regression_test_summary,
                candidate.fence_verdict,
                candidate.status.as_str(),
                candidate.approval_nonce,
                candidate.approval_diff_hash,
                candidate.approval_expires_at,
                candidate.created_at,
                candidate.origin_tainted as i64,
                research_tainted as i64,
                candidate.owner_requested as i64,
                receipt,
                candidate.rollback_reason,
                candidate.commit_sha,
            ],
        )?;
        conn.execute("DELETE FROM evolution_references WHERE candidate_id=?", [&candidate.id])?;
        for reference in &candidate.references {
            // The check constraint rejects a 0. The column is always written as 1.
            conn.execute(
                "INSERT INTO evolution_references(id, candidate_id, title, url, source_kind, summary, fetched_at, research_tainted) VALUES (?,?,?,?,?,?,?,1)",
                params![reference.id, candidate.id, reference.title, reference.url, reference.source_kind, reference.summary, reference.fetched_at],
            )?;
        }
        Ok(())
    })
}

pub fn set_status(store: &Store, id: &str, status: CandidateStatus, rollback_reason: &str, commit_sha: Option<&str>) -> Result<()> {
    let changed = store.with_conn(|conn| {
        let n = if let Some(sha) = commit_sha {
            conn.execute("UPDATE evolution_candidates SET status=?, rollback_reason=?, commit_sha=? WHERE id=?", params![status.as_str(), rollback_reason, sha, id])?
        } else {
            conn.execute("UPDATE evolution_candidates SET status=?, rollback_reason=? WHERE id=?", params![status.as_str(), rollback_reason, id])?
        };
        Ok(n)
    })?;
    if changed == 0 {
        bail!("no evolution candidate {id}");
    }
    Ok(())
}

pub fn list_candidates(store: &Store) -> Result<Vec<EvolutionCandidate>> {
    let rows = store.with_conn(|conn| {
        let mut st = conn.prepare("SELECT id, signal_ids, title, diagnosis, proposed_plan, branch_name, diff_patch, files_touched, regression_test_summary, fence_verdict, status, approval_nonce, approval_diff_hash, approval_expires_at, created_at, origin_tainted, research_tainted, owner_requested, verification_receipt, rollback_reason, commit_sha FROM evolution_candidates ORDER BY created_at DESC, id")?;
        let rows = st.query_map([], map_candidate)?.collect::<std::result::Result<Vec<_>, _>>().map_err(|e| anyhow!("{e}"))?;
        Ok(rows)
    })?;
    rows.into_iter().map(|c| attach_references(store, c)).collect()
}

pub fn get_candidate(store: &Store, id: &str) -> Result<Option<EvolutionCandidate>> {
    let row = store.with_conn(|conn| {
        let mut st = conn.prepare("SELECT id, signal_ids, title, diagnosis, proposed_plan, branch_name, diff_patch, files_touched, regression_test_summary, fence_verdict, status, approval_nonce, approval_diff_hash, approval_expires_at, created_at, origin_tainted, research_tainted, owner_requested, verification_receipt, rollback_reason, commit_sha FROM evolution_candidates WHERE id=?")?;
        let row = st.query_row([id], map_candidate).optional().map_err(|e| anyhow!("{e}"))?;
        Ok(row)
    })?;
    row.map(|c| attach_references(store, c)).transpose()
}

fn map_candidate(row: &rusqlite::Row<'_>) -> rusqlite::Result<EvolutionCandidate> {
    let status: String = row.get(10)?;
    let receipt: String = row.get(18)?;
    let signals: String = row.get(1)?;
    let files: String = row.get(7)?;
    Ok(EvolutionCandidate {
        id: row.get(0)?,
        signal_ids: serde_json::from_str(&signals).unwrap_or_default(),
        title: row.get(2)?,
        diagnosis: row.get(3)?,
        proposed_plan: row.get(4)?,
        branch_name: row.get(5)?,
        diff_patch: row.get(6)?,
        files_touched: serde_json::from_str(&files).unwrap_or_default(),
        regression_test_summary: row.get(8)?,
        fence_verdict: row.get(9)?,
        status: CandidateStatus::parse(&status).unwrap_or(CandidateStatus::Failed),
        approval_nonce: row.get(11)?,
        approval_diff_hash: row.get(12)?,
        approval_expires_at: row.get(13)?,
        created_at: row.get(14)?,
        origin_tainted: row.get::<_, i64>(15)? != 0,
        research_tainted: row.get::<_, i64>(16)? != 0,
        owner_requested: row.get::<_, i64>(17)? != 0,
        verification_receipt: serde_json::from_str(&receipt).unwrap_or(VerificationReceipt { commands: vec![], passed: false, executed: false, output_tail: String::new() }),
        rollback_reason: row.get(19)?,
        commit_sha: row.get(20)?,
        references: vec![],
    })
}

fn attach_references(store: &Store, mut candidate: EvolutionCandidate) -> Result<EvolutionCandidate> {
    candidate.references = store.with_conn(|conn| {
        let mut st = conn.prepare("SELECT id, title, url, source_kind, summary, fetched_at, research_tainted FROM evolution_references WHERE candidate_id=? ORDER BY fetched_at, id")?;
        let rows = st
            .query_map([&candidate.id], |row| {
                Ok(super::research::ResearchReference {
                    id: row.get(0)?,
                    title: row.get(1)?,
                    url: row.get(2)?,
                    source_kind: row.get(3)?,
                    summary: row.get(4)?,
                    fetched_at: row.get(5)?,
                    research_tainted: row.get::<_, i64>(6)? != 0,
                })
            })?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        Ok(rows)
    })?;
    if candidate.references.iter().any(|r| !r.research_tainted) {
        bail!("stored research lost its taint mark");
    }
    Ok(candidate)
}

/// The last change that started well and is still in the app: its id and commit.
pub fn last_applied(store: &Store) -> Result<Option<(String, String)>> {
    store.with_conn(|conn| {
        let mut st = conn.prepare("SELECT c.id, c.commit_sha FROM evolution_candidates c JOIN evolution_events e ON e.candidate_id=c.id AND e.kind='applied' WHERE c.status=? AND c.commit_sha<>'' ORDER BY e.id DESC LIMIT 1")?;
        Ok(st.query_row([CandidateStatus::Applied.as_str()], |r| Ok((r.get(0)?, r.get(1)?))).optional()?)
    })
}

pub fn add_event(store: &Store, event: &ProgressEvent) -> Result<()> {
    store.with_conn(|conn| {
        conn.execute("INSERT INTO evolution_events(candidate_id, ts, kind, message) VALUES (?,?,?,?)", params![event.candidate_id, event.ts, event.kind, event.message])?;
        Ok(())
    })?;
    super::publish_progress(event);
    Ok(())
}

pub fn list_events(store: &Store, candidate_id: &str) -> Result<Vec<ProgressEvent>> {
    store.with_conn(|conn| {
        let mut st = conn.prepare("SELECT candidate_id, ts, kind, message FROM evolution_events WHERE candidate_id=? ORDER BY id")?;
        let rows = st
            .query_map([candidate_id], |row| Ok(ProgressEvent { candidate_id: row.get(0)?, ts: row.get(1)?, kind: row.get(2)?, message: row.get(3)? }))?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        Ok(rows)
    })
}

pub fn list_all_events(store: &Store) -> Result<Vec<ProgressEvent>> {
    store.with_conn(|conn| {
        let mut st = conn.prepare("SELECT candidate_id, ts, kind, message FROM evolution_events ORDER BY id")?;
        let rows = st.query_map([], |row| Ok(ProgressEvent { candidate_id: row.get(0)?, ts: row.get(1)?, kind: row.get(2)?, message: row.get(3)? }))?.collect::<rusqlite::Result<Vec<_>>>()?;
        Ok(rows)
    })
}

/// Remember a rollback in the memory layer, tainted the same way the candidate was.
pub fn remember_rollback(store: &Store, candidate: &EvolutionCandidate, reason: &str) -> Result<()> {
    let summary = format!("Rolled back evolution {}: {reason}", candidate.title);
    record_signal(store, SignalKind::Error, "evolution/rollback", &summary, &super::build_version(), &candidate.commit_sha, true).context("rollback memory")?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_oldest_signals_go_with_their_memories() {
        let store = Store::in_memory().unwrap();
        for i in 0..4 {
            record_signal(&store, SignalKind::Error, "tools", &format!("failure {i}"), "1", "abc", false).unwrap();
        }
        drop_old_signals(&store, 2).unwrap();
        let mut left: Vec<String> = list_signals(&store).unwrap().into_iter().map(|s| s.summary).collect();
        left.sort();
        assert_eq!(left, ["failure 2", "failure 3"]);
        assert_eq!((store.list_memories(None, 20).unwrap().len(), store.kv_with_prefix("evolution-memory:").unwrap().len()), (2, 2));
    }
}

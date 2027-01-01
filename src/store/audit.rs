//! The activity log and the egress log.

use super::*;

pub(super) fn audit_hash(prev: &str, ts: i64, session: &str, tool: &str, args: &str, decision: &str, result: &str) -> String {
    hash_fields(&[prev, &ts.to_string(), session, tool, args, decision, result])
}

/// Hash version 2: the same fields, then which model acted (`provider`) and the CLI's version.
pub(super) fn audit_hash_v2(prev: &str, ts: i64, row: &AuditRow) -> String {
    hash_fields(&[prev, &ts.to_string(), row.session_id, row.tool, row.args, row.decision, row.result, row.provider, row.cli_version])
}

/// Hash version 3: the version 2 fields, then the `tainted` column ("1" when outside content, such
/// as a web page, an email or another app, was in the run; "0" when not). Every new entry uses it,
/// so clearing or setting the mark on a stored row no longer matches its hash.
pub(super) fn audit_hash_v3(prev: &str, ts: i64, row: &AuditRow) -> String {
    let tainted = if row.tainted { "1" } else { "0" };
    hash_fields(&[prev, &ts.to_string(), row.session_id, row.tool, row.args, row.decision, row.result, row.provider, row.cli_version, tainted])
}

/// The hash version new activity-log entries are written with.
pub(super) const AUDIT_HASH_VERSION: i64 = 3;

pub(super) fn hash_fields(fields: &[&str]) -> String {
    use sha2::{Digest, Sha256};
    let mut h = Sha256::new();
    // Length-prefix each field so that no two different entries can produce the same input.
    for field in fields {
        h.update((field.len() as u64).to_le_bytes());
        h.update(field.as_bytes());
    }
    // Lowercase hex, written straight into one string: this runs once per row of the chain check.
    const HEX: &[u8; 16] = b"0123456789abcdef";
    let digest = h.finalize();
    let mut out = String::with_capacity(digest.len() * 2);
    for b in digest {
        out.push(HEX[(b >> 4) as usize] as char);
        out.push(HEX[(b & 15) as usize] as char);
    }
    out
}

#[cfg(test)]
mod hash_tests {
    #[test]
    fn the_hash_is_lowercase_hex_of_the_length_prefixed_fields() {
        // SHA-256 of 8 zero bytes: one empty field is its length (0 as u64) and nothing else.
        assert_eq!(super::hash_fields(&[""]), "af5570f5a1810b7af78caf4bc70a660f0df51e42baf91d4de5b2328de0e83dfc");
        let h = super::hash_fields(&["a", "bc"]);
        assert_eq!(h.len(), 64);
        assert!(h.bytes().all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b)));
        assert_ne!(h, super::hash_fields(&["ab", "c"]), "field boundaries are part of the hash");
    }
}

/// One entry for the activity log, with the model that acted: `provider` is a CLI provider id,
/// `http:<host>`, `demo`, `mcp` or empty, and `cli_version` is the CLI's version when known.
#[derive(Debug, Clone, Copy, Default)]
pub struct AuditRow<'a> {
    pub session_id: &'a str,
    pub tool: &'a str,
    pub args: &'a str,
    pub decision: &'a str,
    pub result: &'a str,
    pub provider: &'a str,
    pub cli_version: &'a str,
    /// Outside content was in the run when this step was decided (the same mark an approval card
    /// carries, from the tool context's taint).
    pub tainted: bool,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
pub struct EgressEntry {
    pub id: i64,
    pub ts: i64,
    pub host: String,
    pub surface: String,
    pub agent: String,
    pub session_id: String,
    pub bytes: i64,
    /// `allowed` or `denied`.
    pub decision: String,
    pub approval_id: String,
}

#[derive(Debug, Clone, Serialize)]
pub struct AuditEntry {
    pub ts: i64,
    pub session_id: String,
    pub tool: String,
    pub args: String,
    pub decision: String,
    pub result: String,
    /// Which model acted (a CLI provider id, `http:<host>`, `demo`, `mcp`); empty for older entries
    /// and for entries no model made.
    pub provider: String,
    pub cli_version: String,
    /// Outside content was in the run when this step was decided. False for entries from before
    /// the mark was recorded.
    #[serde(default)]
    pub tainted: bool,
}

/// The head of the activity log after a chain check.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AuditChain {
    pub entries: usize,
    pub hash: String,
    /// The id of the first entry that does not match. None means the chain is intact.
    pub broken_at: Option<i64>,
}


impl Store {

    // ---------- audit ----------

    /// Append to the activity log. The log is append-only (the database refuses changes and deletions)
    /// and every entry carries a hash of itself and the entry before it, so tampering can be detected.
    pub fn audit(&self, session_id: &str, tool: &str, args: &str, decision: &str, result: &str) {
        self.audit_row(&AuditRow { session_id, tool, args, decision, result, provider: "", cli_version: "", tainted: false });
    }


    /// Append one entry that also says which model acted. New entries use hash version 2, which
    /// covers `provider` and `cli_version` too. The chain read and the append happen under one lock.
    pub fn audit_row(&self, row: &AuditRow) {
        let mut db = self.db();
        // A write can be refused as busy at once, without waiting on busy_timeout, while another
        // Heron process is committing (Windows does this). SQLite's own wait is also five seconds,
        // so one refused attempt can use up a five-second budget and drop the row. The activity log
        // waits longer than that one attempt, so two Herons writing together do not leave a hole.
        let appended = crate::channel::retry_while_busy(std::time::Duration::from_secs(30), std::time::Instant::now, std::thread::sleep, || append_audit(&mut db, row));
        if let Err(err) = appended {
            eprintln!("heron: an activity log entry for {} could not be written: {err:#}", row.tool);
        }
    }


    /// Check the activity log's hash chain. Returns how many entries were checked and the id of the
    /// first entry that does not match (None = intact). Entries written before chaining existed are
    /// skipped. Each entry is checked with the formula of its own hash version: entries from before
    /// format 3 have none and use the first formula.
    pub fn verify_audit(&self) -> Result<(usize, Option<i64>)> {
        let chain = self.audit_chain()?;
        Ok((chain.entries, chain.broken_at))
    }


    /// The head of the activity log: how many entries checked and the last hash.
    /// `broken_at` is set when the chain does not match, and then `hash` is the last intact entry.
    pub fn audit_chain(&self) -> Result<AuditChain> {
        Ok(self.audit_chain_at(0)?.0)
    }

    /// The same, and the hash the log had when it was `then` entries long. None when it was never that long.
    pub fn audit_chain_at(&self, then: usize) -> Result<(AuditChain, Option<String>)> {
        let db = self.read();
        let mut st = db.prepare("SELECT id, ts, session_id, tool, args, decision, result, provider, cli_version, hash_version, hash, tainted FROM audit ORDER BY id")?;
        type Row = (i64, i64, String, String, String, String, String, String, String, Option<i64>, Option<String>, i64);
        let rows = st.query_map([], |r| -> rusqlite::Result<Row> {
            Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?, r.get(5)?, r.get(6)?, r.get(7)?, r.get(8)?, r.get(9)?, r.get(10)?, r.get(11)?))
        })?;
        let (mut prev, mut checked) = (String::new(), 0usize);
        let mut at = (then == 0).then(String::new);
        for row in rows {
            let (id, ts, session, tool, args, decision, result, provider, cli_version, version, hash, tainted) = row?;
            let args = self.open_text(&args);
            let result = self.open_text(&result);
            let Some(hash) = hash else {
                // Entries from before the log had hashes come first. One after a hashed entry was put in later.
                if checked == 0 {
                    continue;
                }
                return Ok((AuditChain { entries: checked, hash: prev, broken_at: Some(id) }, at));
            };
            if tainted != 0 && version.unwrap_or(1) < AUDIT_HASH_VERSION {
                // Entries from before version 3 were never marked, so a mark on one was added later.
                return Ok((AuditChain { entries: checked, hash: prev, broken_at: Some(id) }, at));
            }
            let expected = match version {
                None => audit_hash(&prev, ts, &session, &tool, &args, &decision, &result),
                Some(v @ (2 | 3)) => {
                    let row = AuditRow { session_id: &session, tool: &tool, args: &args, decision: &decision, result: &result, provider: &provider, cli_version: &cli_version, tainted: tainted != 0 };
                    if v == 2 {
                        // Written before the mark was hashed: the formula ignores the column, as before.
                        audit_hash_v2(&prev, ts, &row)
                    } else {
                        audit_hash_v3(&prev, ts, &row)
                    }
                }
                Some(_) => return Ok((AuditChain { entries: checked, hash: prev, broken_at: Some(id) }, at)),
            };
            if hash != expected {
                return Ok((AuditChain { entries: checked, hash: prev, broken_at: Some(id) }, at));
            }
            prev = hash;
            checked += 1;
            if checked == then {
                at = Some(prev.clone());
            }
        }
        Ok((AuditChain { entries: checked, hash: prev, broken_at: None }, at))
    }


    /// Append one outbound destination. The table refuses updates and deletes.
    pub fn record_egress(&self, note: &crate::egress::Note<'_>) -> Result<i64> {
        let host = note.host.trim();
        if host.is_empty() || is_loopback_host(host) {
            return Ok(0);
        }
        let decision = if note.allowed { "allowed" } else { "denied" };
        let db = self.db();
        db.execute(
            "INSERT INTO egress_log(ts, host, surface, agent, session_id, bytes, decision, approval_id) VALUES (?,?,?,?,?,?,?,?)",
            params![now_ts(), host, note.surface, note.agent, note.session_id, note.bytes.max(0), decision, note.approval_id],
        )?;
        Ok(db.last_insert_rowid())
    }


    pub fn egress_log(&self, limit: usize) -> Result<Vec<EgressEntry>> {
        let db = self.read();
        let mut st = db.prepare("SELECT id, ts, host, surface, agent, session_id, bytes, decision, approval_id FROM egress_log ORDER BY id DESC LIMIT ?")?;
        let v = st
            .query_map([limit as i64], |r| {
                Ok(EgressEntry {
                    id: r.get(0)?,
                    ts: r.get(1)?,
                    host: r.get(2)?,
                    surface: r.get(3)?,
                    agent: r.get(4)?,
                    session_id: r.get(5)?,
                    bytes: r.get(6)?,
                    decision: r.get(7)?,
                    approval_id: r.get(8)?,
                })
            })?
            .collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }


    /// The newest entries first.
    pub fn audit_log(&self, limit: usize) -> Result<Vec<AuditEntry>> {
        self.audit_rows(i64::MIN, i64::MAX, limit)
    }


    /// The entries from `from` to `to`, both included, newest first.
    pub fn audit_rows(&self, from: i64, to: i64, limit: usize) -> Result<Vec<AuditEntry>> {
        let db = self.read();
        let mut st = db.prepare("SELECT ts, session_id, tool, args, decision, result, provider, cli_version, tainted FROM audit WHERE ts BETWEEN ? AND ? ORDER BY id DESC LIMIT ?")?;
        let v = st
            .query_map(params![from, to, limit as i64], |r| {
                Ok(AuditEntry { ts: r.get(0)?, session_id: r.get(1)?, tool: r.get(2)?, args: r.get(3)?, decision: r.get(4)?, result: r.get(5)?, provider: r.get(6)?, cli_version: r.get(7)?, tainted: r.get::<_, i64>(8)? != 0 })
            })?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        Ok(v.into_iter().map(|mut entry| {
            entry.args = self.open_text(&entry.args);
            entry.result = self.open_text(&entry.result);
            entry
        }).collect())
    }
}

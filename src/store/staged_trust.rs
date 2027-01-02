//! Durable records for staged trust: sealed classes, their counters, and the shadow log.
//!
//! Kept in the existing key-value table so a restart cannot reset a counter, and so this
//! change needs no new data format. Class records stay on this computer, like standing grants.

use super::*;

const CLASS: &str = "staged_trust:class:";
const SHADOW: &str = "staged_trust:shadow:";
const SEQ: &str = "staged_trust:shadow_seq";

impl Store {
    /// Every parked request, oldest first, including ones already answered.
    pub fn approval_history(&self) -> Result<Vec<ParkedApproval>> {
        self.approval_rows(
            "SELECT id, ts, session_id, tool, args, summary, detail, risk, tainted, origin, status, result FROM approvals ORDER BY id",
            &[],
        )
    }

    pub fn staged_trust_put_class(&self, id: &str, json: &str) -> Result<()> {
        let key = format!("{CLASS}{id}");
        let sealed = self.seal_text(json)?;
        self.kv_set(&key, &sealed)
    }

    pub fn staged_trust_class(&self, id: &str) -> Result<Option<String>> {
        let key = format!("{CLASS}{id}");
        Ok(self.kv_read(&key)?.map(|v| self.open_text(&v)))
    }

    pub fn staged_trust_classes(&self) -> Result<Vec<(String, String)>> {
        Ok(self
            .kv_with_prefix(CLASS)?
            .into_iter()
            .filter_map(|(k, v)| {
                k.strip_prefix(CLASS)
                    .map(|id| (id.to_string(), self.open_text(&v)))
            })
            .collect())
    }

    pub fn staged_trust_append_shadow(&self, json: &str) -> Result<()> {
        let n: i64 = self.kv_get(SEQ).and_then(|s| s.parse().ok()).unwrap_or(0) + 1;
        self.kv_set(SEQ, &n.to_string())?;
        let key = format!("{SHADOW}{n:020}");
        let sealed = self.seal_text(json)?;
        self.kv_set(&key, &sealed)
    }

    pub fn staged_trust_shadows(&self) -> Result<Vec<String>> {
        Ok(self
            .kv_with_prefix(SHADOW)?
            .into_iter()
            .map(|(_, v)| self.open_text(&v))
            .collect())
    }
}

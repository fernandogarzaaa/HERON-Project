//! What [`crate::stand_in`] reads and keeps: the questions the owner answered in the activity log and in
//! the list of waiting approvals, and one sealed record for each guess. A guess's key names the
//! conversation its question came from, so it is deleted with that conversation.

use super::*;

const PREFIX: &str = "stand_in_guess:";
/// Stands where the conversation's id would be, for a suggestion card.
const NO_CHAT: &str = "-";

/// Where every guess about one conversation starts.
pub(super) fn about(session: &str) -> String {
    format!("{PREFIX}{session}:")
}

/// The guess about a suggestion card, for when the card is deleted.
pub(super) fn of_card(id: i64) -> String {
    format!("{}card-{id}", about(NO_CHAT))
}

/// A step the owner was asked about while Heron worked, as the activity log has it.
#[derive(Debug, Clone)]
pub struct AskedStep {
    pub id: i64,
    pub ts: i64,
    pub session_id: String,
    pub tool: String,
    pub args: String,
    pub decision: String,
    pub result: String,
    pub provider: String,
    pub tainted: bool,
}

impl Store {
    /// Steps the owner was asked about, newest first. Steps of deleted conversations are left out.
    pub fn asked_steps(&self, limit: usize) -> Result<Vec<AskedStep>> {
        let db = self.read();
        let mut st = db.prepare(
            "SELECT id, ts, session_id, tool, args, decision, result, provider, tainted FROM audit
             WHERE decision IN ('approved','approved-always','denied-by-user') AND session_id IN (SELECT id FROM sessions) ORDER BY id DESC LIMIT ?1",
        )?;
        let rows = st
            .query_map([limit as i64], |r| {
                Ok(AskedStep { id: r.get(0)?, ts: r.get(1)?, session_id: r.get(2)?, tool: r.get(3)?, args: r.get(4)?, decision: r.get(5)?, result: r.get(6)?, provider: r.get(7)?, tainted: r.get::<_, i64>(8)? != 0 })
            })?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        drop(st);
        drop(db);
        Ok(rows.into_iter().map(|mut row| {
            row.args = self.open_text(&row.args);
            row.result = self.open_text(&row.result);
            row
        }).collect())
    }

    /// Approvals that waited in the list, answered or not, newest first.
    pub fn waited_approvals(&self, limit: usize) -> Result<Vec<ParkedApproval>> {
        self.approval_rows("SELECT id, ts, session_id, tool, args, summary, detail, risk, tainted, origin, status, result FROM approvals ORDER BY id DESC LIMIT ?", &[&(limit as i64)])
    }

    /// Save a guess. False once its conversation is gone, so nothing of that comes back.
    pub fn put_guess(&self, session: Option<&str>, id: &str, json: &str) -> Result<bool> {
        let sealed = self.seal_text(json)?;
        let key = format!("{}{id}", about(session.unwrap_or(NO_CHAT)));
        #[cfg(test)]
        crate::backup_file::tests::has_a_place(&key);
        let saved = self.db().execute(
            "INSERT INTO kv(k,v) SELECT ?1, ?2 WHERE ?3 IS NULL OR EXISTS (SELECT 1 FROM sessions WHERE id=?3)
             ON CONFLICT(k) DO UPDATE SET v=excluded.v",
            params![key, sealed, session],
        )?;
        Ok(saved > 0)
    }

    pub fn guesses(&self) -> Result<Vec<String>> {
        Ok(self.kv_with_prefix(PREFIX)?.into_iter().map(|(_, v)| self.open_text(&v)).collect())
    }

    /// Delete the guesses about questions that are not among `ids`.
    pub fn keep_guesses(&self, ids: &std::collections::HashSet<String>) -> Result<()> {
        for (key, _) in self.kv_with_prefix(PREFIX)? {
            if !key.rsplit(':').next().is_some_and(|id| ids.contains(id)) {
                self.kv_delete(&key)?;
            }
        }
        Ok(())
    }

    pub fn forget_guesses(&self) -> Result<()> {
        self.db().execute("DELETE FROM kv WHERE substr(k, 1, length(?1)) = ?1", [PREFIX])?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_guess_ends_with_the_conversation_or_the_card_it_is_about() {
        let store = Store::in_memory().unwrap();
        let chat = store.create_session("t", "user").unwrap();
        assert!(store.put_guess(Some(&chat), "step-1", "about the chat").unwrap());
        let card = NewCard { kind: "email_reply".into(), class: "run".into(), title: "t".into(), why: "w".into(), prompt: "p".into(), evidence: serde_json::json!([{"source": "email"}]), params: serde_json::json!({}), expires_at: None };
        let id = store.add_card(&card).unwrap();
        store.put_guess(None, &format!("card-{id}"), "about the card").unwrap();
        store.delete_session(&chat).unwrap();
        assert_eq!(store.guesses().unwrap(), ["about the card"]);
        assert!(!store.put_guess(Some(&chat), "step-1", "a late guess").unwrap(), "a pass that is still going brings nothing back");
        store.delete_cards_from(&["email"]).unwrap();
        assert!(store.guesses().unwrap().is_empty());
    }
}

//! Suggestions and suggestion cards.

use super::*;

const MAX_DELETED_ID: &str = "proactive_suggestions_max_deleted_id";
const NEXT_ID: &str = "1 + MAX((SELECT COALESCE(MAX(id), 0) FROM suggestions),
    (SELECT COALESCE(MAX(CAST(v AS INTEGER)), 0) FROM kv WHERE k IN (?, 'proactive_cards_announced')))";

/// The status of self-started work with a step that waits for the owner's approval.
pub(crate) const SUGGESTION_WAITING: &str = "waiting";

/// Work Heron proposed on its own initiative.
#[derive(Debug, Clone, Serialize)]
pub struct Suggestion {
    pub id: i64,
    pub ts: i64,
    pub title: String,
    pub why: String,
    pub prompt: String,
    /// new | prepared | waiting | done | failed | accepted | dismissed
    pub status: String,
    pub result: Option<String>,
    pub session_id: Option<String>,
}

/// A suggestion card: a `suggestions` row with a kind from the catalog. `prompt` is the run's fixed
/// template and is never sent to clients.
#[derive(Debug, Clone, Serialize)]
pub struct Card {
    pub id: i64,
    pub ts: i64,
    pub kind: String,
    /// direct | run
    pub class: String,
    pub title: String,
    pub why: String,
    /// new | approved | accepted | snoozed | dismissed | expired
    pub status: String,
    /// [{source, account, ref, label, key}]
    pub evidence: serde_json::Value,
    pub params: serde_json::Value,
    pub expires_at: Option<i64>,
    pub answered_at: Option<i64>,
    /// not_useful | done | never | ruled_out
    pub reason: Option<String>,
    pub session_id: Option<String>,
    #[serde(skip)]
    pub prompt: String,
}

/// A card to save.
#[derive(Debug, Clone, PartialEq)]
pub struct NewCard {
    pub kind: String,
    pub class: String,
    pub title: String,
    pub why: String,
    pub prompt: String,
    pub evidence: serde_json::Value,
    pub params: serde_json::Value,
    pub expires_at: Option<i64>,
}

/// "Don't suggest this again": `kind`, `source` and `key` are each a value or `*`. A rule with
/// `source` `*` and a `key` is a topic, matched against titles and subjects.
#[derive(Debug, Clone, Serialize, PartialEq)]
pub struct SuggestionRule {
    pub id: i64,
    pub kind: String,
    pub source: String,
    pub key: String,
    pub label: String,
    /// card | onboarding | settings
    pub origin: String,
    pub created_at: i64,
}


impl Store {

    // ---------- suggestions (proactive work) ----------

    pub fn add_suggestion(&self, title: &str, why: &str, prompt: &str) -> Result<i64> {
        let db = self.db();
        db.execute(&format!("INSERT INTO suggestions(id, ts, title, why, prompt) VALUES ({NEXT_ID},?,?,?,?)"), params![MAX_DELETED_ID, now_ts(), title, why, prompt])?;
        Ok(db.last_insert_rowid())
    }


    /// Newest first. `open_only` keeps what still deserves the user's attention.
    pub fn list_suggestions(&self, open_only: bool, limit: usize) -> Result<Vec<Suggestion>> {
        let db = self.read();
        let mut st = db.prepare(
            "SELECT id, ts, title, why, prompt, status, result, session_id FROM suggestions
             WHERE kind='legacy' AND (?1=0 OR status IN ('new','prepared','waiting','done','failed')) ORDER BY id DESC LIMIT ?2",
        )?;
        let v = st
            .query_map(params![open_only as i64, limit as i64], |r| {
                Ok(Suggestion { id: r.get(0)?, ts: r.get(1)?, title: r.get(2)?, why: r.get(3)?, prompt: r.get(4)?, status: r.get(5)?, result: r.get(6)?, session_id: r.get(7)? })
            })?
            .collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }


    pub fn update_suggestion(&self, id: i64, status: &str, result: Option<&str>, session_id: Option<&str>) -> Result<bool> {
        let n = self.db().execute(
            "UPDATE suggestions SET status=?2, result=COALESCE(?3,result), session_id=COALESCE(?4,session_id) WHERE id=?1",
            params![id, status, result, session_id],
        )?;
        Ok(n > 0)
    }


    /// Self-started work whose last waiting step was answered is done when every step was carried
    /// out. When one was declined or did not work, it says so.
    pub(super) fn settle_waiting_suggestions(db: &Connection) -> Result<()> {
        db.execute(
            "UPDATE suggestions SET
                 status=CASE WHEN EXISTS(SELECT 1 FROM approvals a WHERE a.session_id=suggestions.session_id)
                              AND NOT EXISTS(SELECT 1 FROM approvals a WHERE a.session_id=suggestions.session_id AND a.status<>'approved') THEN 'done' ELSE 'failed' END,
                 result=CASE WHEN EXISTS(SELECT 1 FROM approvals a WHERE a.session_id=suggestions.session_id)
                              AND NOT EXISTS(SELECT 1 FROM approvals a WHERE a.session_id=suggestions.session_id AND a.status<>'approved') THEN result
                             ELSE COALESCE(result || char(10) || char(10), '') || 'Not all of it was done: a step was declined or did not work.' END
             WHERE status=?1 AND kind='legacy' AND NOT EXISTS(SELECT 1 FROM approvals a WHERE a.session_id=suggestions.session_id AND a.status IN ('new','running'))",
            [SUGGESTION_WAITING],
        )?;
        Ok(())
    }


    pub fn get_suggestion(&self, id: i64) -> Option<Suggestion> {
        self.read()
            .query_row("SELECT id, ts, title, why, prompt, status, result, session_id FROM suggestions WHERE id=?", [id], |r| {
                Ok(Suggestion { id: r.get(0)?, ts: r.get(1)?, title: r.get(2)?, why: r.get(3)?, prompt: r.get(4)?, status: r.get(5)?, result: r.get(6)?, session_id: r.get(7)? })
            })
            .ok()
    }


    // ---------- suggestion cards (docs/designs/heron-proactive-onboarding.md) ----------

    /// Save a card the proposer made and validation kept. `prompt` is Heron's fixed template for the
    /// run, built by code from the evidence rows, never text the model wrote.
    pub fn add_card(&self, card: &NewCard) -> Result<i64> {
        let db = self.db();
        db.execute(
            &format!("INSERT INTO suggestions(id, ts, title, why, prompt, kind, class, evidence, params, expires_at, origin) VALUES ({NEXT_ID},?,?,?,?,?,?,?,?,?,'proactive')"),
            params![MAX_DELETED_ID, now_ts(), card.title, card.why, card.prompt, card.kind, card.class, card.evidence.to_string(), card.params.to_string(), card.expires_at],
        )?;
        Ok(db.last_insert_rowid())
    }


    /// Cards newest first. `open_only` keeps the ones still waiting for an answer.
    pub fn list_cards(&self, open_only: bool, limit: usize) -> Result<Vec<Card>> {
        self.card_rows(
            &format!("SELECT {} FROM suggestions WHERE kind!='legacy' AND (?1=0 OR status='new') ORDER BY id DESC LIMIT ?2", Self::CARD_COLUMNS),
            &[&(open_only as i64), &(limit as i64)],
        )
    }


    /// Cards made at or after `since`, newest first (for the daily cap and the 14-day card key check).
    pub fn cards_since(&self, since: i64) -> Result<Vec<Card>> {
        self.card_rows(&format!("SELECT {} FROM suggestions WHERE kind!='legacy' AND ts>=?1 ORDER BY id DESC", Self::CARD_COLUMNS), &[&since])
    }


    /// A card by id. None for a legacy suggestion, which keeps its old routes.
    pub fn get_card(&self, id: i64) -> Option<Card> {
        self.card_rows(&format!("SELECT {} FROM suggestions WHERE kind!='legacy' AND id=?1", Self::CARD_COLUMNS), &[&id]).ok()?.into_iter().next()
    }


    /// Marks an open card as started in this conversation.
    pub fn claim_card(&self, id: i64, session_id: &str) -> Result<bool> {
        self.answer_card(id, "approved", None, Some(session_id))
    }


    pub(crate) fn claim_session_card(&self, id: i64, session_id: &str, key: &str, record: &str) -> Result<bool> {
        let mut db = self.db();
        let tx = db.transaction()?;
        if !Self::answer_card_in(&tx, id, "approved", None, Some(session_id))? {
            return Ok(false);
        }
        Self::kv_set_in(&tx, key, record)?;
        tx.commit()?;
        Ok(true)
    }


    /// A card can be answered only once. Its source may retire it before the deadline.
    pub fn answer_card(&self, id: i64, status: &str, reason: Option<&str>, session_id: Option<&str>) -> Result<bool> {
        Self::answer_card_in(&self.db(), id, status, reason, session_id)
    }


    fn answer_card_in(db: &Connection, id: i64, status: &str, reason: Option<&str>, session_id: Option<&str>) -> Result<bool> {
        let n = db.execute(
            "UPDATE suggestions SET status=?2, reason=COALESCE(?3,reason), session_id=COALESCE(?4,session_id), answered_at=?5
             WHERE id=?1 AND kind!='legacy' AND status='new' AND (?2='expired' OR expires_at IS NULL OR expires_at>?5)",
            params![id, status, reason, session_id, now_ts()],
        )?;
        Ok(n > 0)
    }


    pub(crate) fn dismiss_card_with_rule(&self, id: i64, kind: &str, source: &str, key: &str, label: &str) -> Result<Option<i64>> {
        let mut db = self.db();
        let tx = db.transaction()?;
        if !Self::answer_card_in(&tx, id, "dismissed", Some("never"), None)? {
            return Ok(None);
        }
        let rule = Self::add_suggestion_rule_in(&tx, kind, source, key, label, "card")?;
        tx.commit()?;
        Ok(Some(rule))
    }


    /// Open cards whose time has passed become `expired`. Returns how many.
    pub fn expire_cards(&self, now: i64) -> Result<usize> {
        Ok(self.db().execute("UPDATE suggestions SET status='expired' WHERE kind!='legacy' AND status='new' AND expires_at IS NOT NULL AND expires_at<=?1", [now])?)
    }


    /// Delete every card made from one of these evidence sources, answered or not.
    pub fn delete_cards_from(&self, sources: &[&str]) -> Result<usize> {
        let mut db = self.db();
        let tx = db.transaction()?;
        let removed = Self::delete_suggestions_in(
            &tx,
            "kind!='legacy' AND EXISTS (
                SELECT 1 FROM json_each(CASE WHEN json_valid(evidence) THEN evidence END) item
                WHERE typeof(item.key)='integer'
                  AND CASE WHEN item.type='object' THEN json_extract(item.value, '$.source') END IN (SELECT value FROM json_each(?1))
            )",
            &serde_json::to_string(sources)?,
        )?;
        tx.commit()?;
        Ok(removed)
    }


    pub(super) fn delete_suggestions_in(tx: &rusqlite::Transaction, condition: &'static str, value: &str) -> Result<usize> {
        let mut st = tx.prepare(&format!("DELETE FROM suggestions WHERE {condition} RETURNING id"))?;
        let mut rows = st.query([value])?;
        let (mut removed, mut highest) = (0, 0i64);
        while let Some(row) = rows.next()? {
            let id = row.get(0)?;
            tx.execute("DELETE FROM kv WHERE k=?", [stand_in::of_card(id)])?;
            highest = highest.max(id);
            removed += 1;
        }
        if removed > 0 {
            #[cfg(test)]
            crate::backup_file::tests::has_a_place(MAX_DELETED_ID);
            tx.execute(
                "INSERT INTO kv(k,v) VALUES (?1,?2) ON CONFLICT(k) DO UPDATE SET v=?2 WHERE ?2>CAST(v AS INTEGER)",
                params![MAX_DELETED_ID, highest],
            )?;
        }
        Ok(removed)
    }


    /// The owner's latest answers to cards, newest first: (kind, approved). Only answers that say
    /// something about usefulness count: approved is yes; "not useful" and "don't suggest" are no.
    pub fn card_answers(&self, limit: usize) -> Result<Vec<(String, bool)>> {
        let db = self.read();
        let mut st = db.prepare(
            "SELECT kind, status FROM suggestions WHERE kind!='legacy' AND (status='approved' OR (status='dismissed' AND reason IN ('not_useful','never')))
             ORDER BY COALESCE(answered_at, ts) DESC, id DESC LIMIT ?1",
        )?;
        let v = st.query_map([limit as i64], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)? == "approved")))?.collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }


    /// The owner's "don't suggest this again" rules, oldest first.
    pub fn suggestion_rules(&self) -> Result<Vec<SuggestionRule>> {
        let db = self.read();
        let mut st = db.prepare("SELECT id, kind, source, key, label, origin, created_at FROM suggestion_rules ORDER BY id")?;
        let v = st
            .query_map([], |r| Ok(SuggestionRule { id: r.get(0)?, kind: r.get(1)?, source: r.get(2)?, key: r.get(3)?, label: r.get(4)?, origin: r.get(5)?, created_at: r.get(6)? }))?
            .collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }


    /// Add a rule, or return the id of the same rule already saved.
    pub fn add_suggestion_rule(&self, kind: &str, source: &str, key: &str, label: &str, origin: &str) -> Result<i64> {
        Self::add_suggestion_rule_in(&self.db(), kind, source, key, label, origin)
    }


    fn add_suggestion_rule_in(db: &Connection, kind: &str, source: &str, key: &str, label: &str, origin: &str) -> Result<i64> {
        db.execute(
            "INSERT OR IGNORE INTO suggestion_rules(kind, source, key, label, origin, created_at) VALUES (?,?,?,?,?,?)",
            params![kind, source, key, label, origin, now_ts()],
        )?;
        Ok(db.query_row("SELECT id FROM suggestion_rules WHERE kind=? AND source=? AND key=?", params![kind, source, key], |r| r.get(0))?)
    }


    pub fn delete_suggestion_rule(&self, id: i64) -> Result<bool> {
        Ok(self.db().execute("DELETE FROM suggestion_rules WHERE id=?", [id])? > 0)
    }
}

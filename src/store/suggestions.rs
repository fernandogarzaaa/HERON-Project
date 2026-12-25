//! Suggestions and suggestion cards.

use super::*;

/// Work Heron proposed on its own initiative.
#[derive(Debug, Clone, Serialize)]
pub struct Suggestion {
    pub id: i64,
    pub ts: i64,
    pub title: String,
    pub why: String,
    pub prompt: String,
    /// new | prepared | done | failed | accepted | dismissed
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
        db.execute("INSERT INTO suggestions(ts, title, why, prompt) VALUES (?,?,?,?)", params![now_ts(), title, why, prompt])?;
        Ok(db.last_insert_rowid())
    }


    /// Newest first. `open_only` keeps what still deserves the user's attention.
    pub fn list_suggestions(&self, open_only: bool, limit: usize) -> Result<Vec<Suggestion>> {
        let db = self.read();
        let mut st = db.prepare(
            "SELECT id, ts, title, why, prompt, status, result, session_id FROM suggestions
             WHERE kind='legacy' AND (?1=0 OR status IN ('new','prepared','done','failed')) ORDER BY id DESC LIMIT ?2",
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
            "INSERT INTO suggestions(ts, title, why, prompt, kind, class, evidence, params, expires_at, origin) VALUES (?,?,?,?,?,?,?,?,?,'proactive')",
            params![now_ts(), card.title, card.why, card.prompt, card.kind, card.class, card.evidence.to_string(), card.params.to_string(), card.expires_at],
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


    /// Marks an open card as started in this conversation. False when another request answered it first.
    pub fn claim_card(&self, id: i64, session_id: &str) -> Result<bool> {
        let n = self.db().execute(
            "UPDATE suggestions SET status='approved', session_id=?2, answered_at=?3 WHERE id=?1 AND kind!='legacy' AND status='new'",
            params![id, session_id, now_ts()],
        )?;
        Ok(n > 0)
    }


    /// Record the owner's answer. The session is kept once set.
    pub fn answer_card(&self, id: i64, status: &str, reason: Option<&str>, session_id: Option<&str>) -> Result<bool> {
        let n = self.db().execute(
            "UPDATE suggestions SET status=?2, reason=COALESCE(?3,reason), session_id=COALESCE(?4,session_id), answered_at=?5 WHERE id=?1 AND kind!='legacy'",
            params![id, status, reason, session_id, now_ts()],
        )?;
        Ok(n > 0)
    }


    /// Open cards whose time has passed become `expired`. Returns how many.
    pub fn expire_cards(&self, now: i64) -> Result<usize> {
        Ok(self.db().execute("UPDATE suggestions SET status='expired' WHERE kind!='legacy' AND status='new' AND expires_at IS NOT NULL AND expires_at<=?1", [now])?)
    }


    /// Delete every card made from one of these evidence sources, answered or not.
    pub fn delete_cards_from(&self, sources: &[&str]) -> Result<usize> {
        let ids: Vec<i64> = self.cards_since(0)?.iter().filter(|c| c.evidence.as_array().is_some_and(|a| a.iter().any(|e| e["source"].as_str().is_some_and(|s| sources.contains(&s))))).map(|c| c.id).collect();
        let db = self.db();
        for id in &ids {
            db.execute("DELETE FROM suggestions WHERE id=?1", [id])?;
        }
        Ok(ids.len())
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
        let db = self.db();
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

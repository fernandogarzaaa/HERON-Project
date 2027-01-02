use super::*;
use super::memory_lifecycle::EXPIRED;
use crate::util::sha256_hex;
use serde::Deserialize;
use std::collections::BTreeSet;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub(crate) struct Supplied {
    pub(crate) id: i64,
    revision: String,
}

impl From<&MemoryItem> for Supplied {
    fn from(item: &MemoryItem) -> Self {
        Self { id: item.id, revision: item.revision() }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub(crate) struct Answer {
    pub(crate) position: usize,
    #[serde(default)]
    retired: bool,
    pub(crate) facts: Vec<Supplied>,
    digest: String,
    question: Option<String>,
    pub(crate) destination: Option<String>,
}

impl Answer {
    pub(crate) fn matches(&self, message: &Message) -> bool {
        !self.retired && message.role == "assistant" && message.tool_calls.is_empty()
            && sha256_hex(message.text().as_bytes()) == self.digest
    }

    pub(crate) fn question<'a>(&self, messages: &'a [Message]) -> Option<&'a str> {
        let digest = self.question.as_deref()?;
        let last = messages.get(..self.position)?.iter().rev().find(|m| m.role == "user")?;
        (sha256_hex(last.text().as_bytes()) == digest).then_some(last.text())
    }
}

/// The words of a fact that expired.
struct Expired {
    text: String,
    /// An answer in this conversation rests on it.
    used_here: bool,
}

impl Expired {
    /// Whether `text`, in lower case, repeats the fact. In a conversation it was never used in, a word
    /// or two say nothing: "May" is also a month.
    fn stands_in(&self, text: &str) -> bool {
        // Scripts written without spaces.
        let dense = |c: char| c >= '\u{2e80}';
        let words = self.text.split_whitespace().count() + self.text.chars().filter(|c| dense(*c)).count();
        let joined = |a: Option<char>, b: Option<char>| matches!((a, b), (Some(a), Some(b)) if a.is_alphanumeric() && b.is_alphanumeric() && !dense(a) && !dense(b));
        (self.used_here || words >= 3)
            && text.match_indices(self.text.as_str()).any(|(at, found)| {
                !joined(text[..at].chars().next_back(), found.chars().next()) && !joined(found.chars().next_back(), text[at + found.len()..].chars().next())
            })
    }
}

#[derive(Default)]
pub(crate) struct Mask {
    withheld: BTreeSet<String>,
    clean_summary: Option<String>,
    expired: Vec<Expired>,
}

impl Mask {
    pub(crate) fn summary_visible(&self, summary: &str) -> bool {
        (self.withheld.is_empty() || self.clean_summary.as_ref().is_some_and(|v| *v == self.stamp(summary)))
            && !self.contains_expired(summary)
    }

    fn stamp(&self, summary: &str) -> String {
        let mut material = self.withheld.iter().map(String::as_str).collect::<String>();
        material.push_str(summary);
        sha256_hex(material.as_bytes())
    }

    fn contains_expired(&self, text: &str) -> bool {
        !self.expired.is_empty() && {
            let normalized = text.to_lowercase();
            self.expired.iter().any(|fact| fact.stands_in(&normalized))
        }
    }

    pub(crate) fn filter(&self, messages: &mut [Message]) {
        let last_user = messages.iter().rposition(|m| m.role == "user");
        self.filter_except(messages, last_user);
    }

    pub(crate) fn filter_history(&self, messages: &mut [Message]) {
        self.filter_except(messages, None);
    }

    fn filter_except(&self, messages: &mut [Message], keep: Option<usize>) {
        if self.withheld.is_empty() && self.expired.is_empty() {
            return;
        }
        let mut withheld_turn = false;
        for (i, message) in messages.iter_mut().enumerate().rev() {
            if message.role == "user" {
                withheld_turn = false;
            }
            if keep == Some(i) || message.role == "system" {
                continue;
            }
            if !self.withheld.is_empty() && message.role == "assistant"
                && self.withheld.contains(&sha256_hex(message.text().as_bytes())) {
                withheld_turn = true;
            }
            if withheld_turn || self.contains_expired(message.text())
                || message.thinking.iter().any(|part| self.contains_expired(&part.thinking)) {
                message.content = Some("[Earlier context withheld after a memory changed.]".into());
                message.thinking.clear();
                message.images.clear();
            }
            for call in &mut message.tool_calls {
                if withheld_turn || self.contains_expired(&call.function.arguments) {
                    call.function.arguments = "{}".into();
                }
            }
        }
    }
}

impl Store {
    pub(crate) fn record_answer(&self, session: &str, messages: &[Message], question: Option<(&str, String)>, facts: Vec<Supplied>) -> Result<()> {
        let Some(last) = messages.last().filter(|m| !m.text().is_empty() && !facts.is_empty()) else { return Ok(()) };
        let record = Answer {
            position: messages.len() - 1,
            retired: false,
            facts,
            digest: sha256_hex(last.text().as_bytes()),
            question: question.as_ref().map(|(text, _)| sha256_hex(text.as_bytes())),
            destination: question.map(|(_, destination)| destination),
        };
        self.db().execute(
            "INSERT INTO kv(k,v) SELECT 'answer_context:' || ?1, json_array(json(?2))
             WHERE EXISTS(SELECT 1 FROM sessions WHERE id=?1)
             ON CONFLICT(k) DO UPDATE SET v=json_insert(v,'$[#]',json(?2))",
            params![session, serde_json::to_string(&record)?],
        )?;
        Ok(())
    }

    pub(crate) fn answer_records(&self, session: &str) -> Result<Vec<Answer>> {
        records(&self.read(), session)
    }

    pub(crate) fn supplied_facts(&self, facts: &[Supplied]) -> Result<Vec<MemoryItem>> {
        let rows = current(&self.read(), facts.iter().map(|r| r.id))?;
        Ok(facts.iter().filter_map(|r| rows.get(&r.id).filter(|m| m.revision() == r.revision).cloned()).collect())
    }

    pub(crate) fn memory_mask(&self, session: &str) -> Result<Mask> {
        mask(&self.read(), session)
    }

    pub(crate) fn set_compacted_summary(&self, session: &str, summary: &str, mask: &Mask) -> Result<()> {
        let mut db = self.db();
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        self.check_private_overwrite(&tx, session, "summary")?;
        let stored = self.seal_private_in(&tx, summary)?;
        if tx.execute("UPDATE sessions SET summary=? WHERE id=?", params![stored, session])? > 0 {
            if mask.withheld.is_empty() {
                tx.execute("DELETE FROM kv WHERE k='memory_summary:' || ?1", [session])?;
            } else {
                tx.execute("INSERT OR REPLACE INTO kv(k,v) VALUES('memory_summary:' || ?1,?2)",
                    params![session, mask.stamp(summary)])?;
            }
        }
        tx.commit()?;
        Ok(())
    }
}

pub(super) fn rebase(db: &Connection, session: &str, messages: &[Message], removed: usize) -> Result<()> {
    db.execute("DELETE FROM kv WHERE k='answer_ticket:' || ?1", [session])?;
    let mut history = records(db, session)?;
    if history.is_empty() {
        return Ok(());
    }
    for row in history.iter_mut().filter(|r| !r.retired) {
        let Some(index) = row.position.checked_sub(removed) else {
            row.retired = true;
            continue;
        };
        row.position = index;
        if !messages.get(index).is_some_and(|m| row.matches(m))
            || (row.question.is_some() && row.question(messages).is_none()) {
            row.retired = true;
        }
    }
    db.execute("UPDATE kv SET v=?2 WHERE k='answer_context:' || ?1", params![session, serde_json::to_string(&history)?])?;
    Ok(())
}

fn records(db: &Connection, session: &str) -> Result<Vec<Answer>> {
    let value = db.query_row("SELECT v FROM kv WHERE k='answer_context:' || ?1", [session], |r| r.get::<_, String>(0)).optional()?;
    match value {
        Some(json) => Ok(serde_json::from_str(&json)?),
        None => Ok(Vec::new()),
    }
}

fn current(db: &Connection, ids: impl Iterator<Item = i64>) -> Result<HashMap<i64, MemoryItem>> {
    let mut ids: Vec<_> = ids.collect();
    ids.sort_unstable();
    ids.dedup();
    super::memory::live_memories(db, &ids, Some(true))
}

pub(super) fn mask(db: &Connection, session: &str) -> Result<Mask> {
    let history = records(db, session)?;
    let used: BTreeSet<i64> = history.iter().flat_map(|r| r.facts.iter().map(|f| f.id)).collect();
    let active = current(db, history.iter().flat_map(|r| r.facts.iter().map(|f| f.id)))?;
    let active: HashMap<_, _> = active.into_iter().map(|(id, m)| (id, m.revision())).collect();
    let withheld: BTreeSet<_> = history.into_iter()
        .filter(|r| r.facts.iter().any(|f| active.get(&f.id) != Some(&f.revision)))
        .map(|r| r.digest).collect();
    let expired = db.prepare(&format!("SELECT id, content FROM memories WHERE id IN ({EXPIRED}) AND confirmed=1 AND content<>''"))?
        .query_map([], |row| Ok(Expired { used_here: used.contains(&row.get(0)?), text: row.get::<_, String>(1)?.trim().to_lowercase() }))?.collect::<rusqlite::Result<_>>()?;
    let clean_summary = if withheld.is_empty() {
        None
    } else {
        db.query_row("SELECT v FROM kv WHERE k='memory_summary:' || ?1", [session], |r| r.get(0)).optional()?
    };
    Ok(Mask { withheld, expired, clean_summary })
}

//! Messages the owner sent while Heron was still working in a conversation, kept until it gets to them.

use super::*;

/// The most messages one conversation keeps waiting.
pub const MAX_WAITING: usize = 20;

/// When a waiting message is read.
#[derive(Clone, Copy, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum When {
    /// At the running reply's next step. One that arrives too late for that is answered next.
    Now,
    /// As the next message, once the running reply has ended.
    Next,
}

#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub struct Waiting {
    pub id: String,
    pub text: String,
    pub when: When,
    /// Set when the reply it waited for was stopped or failed, or Heron restarted. A held message is
    /// never sent on its own: the owner sends or removes it.
    #[serde(default)]
    pub held: bool,
    pub created_at: i64,
}

fn key(session_id: &str) -> String {
    format!("waiting:{session_id}")
}

impl Store {
    /// The messages waiting in one conversation, oldest first.
    pub fn waiting(&self, session_id: &str) -> Result<Vec<Waiting>> {
        Ok(match self.kv_read(&key(session_id))? {
            Some(raw) => serde_json::from_str(&self.open_text(&raw))?,
            None => vec![],
        })
    }

    /// Change one conversation's waiting messages in a single step, so two callers never lose or
    /// send the same message twice.
    fn change_waiting<T>(&self, session_id: &str, change: impl FnOnce(&mut Vec<Waiting>) -> Result<T>) -> Result<T> {
        let mut db = self.db();
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        let raw: Option<String> = tx.query_row("SELECT v FROM kv WHERE k=?", [key(session_id)], |r| r.get(0)).optional()?;
        let before: Vec<Waiting> = raw.map(|raw| serde_json::from_str(&self.open_text(&raw))).transpose()?.unwrap_or_default();
        let mut list = before.clone();
        let out = change(&mut list)?;
        if list.is_empty() {
            tx.execute("DELETE FROM kv WHERE k=?", [key(session_id)])?;
        } else if list != before {
            let sealed = self.seal_text(&serde_json::to_string(&list)?)?;
            tx.execute("INSERT INTO kv(k,v) VALUES (?,?) ON CONFLICT(k) DO UPDATE SET v=excluded.v", params![key(session_id), sealed])?;
        }
        tx.commit()?;
        Ok(out)
    }

    /// Keep a message for later. None when the conversation already has [`MAX_WAITING`].
    pub fn add_waiting(&self, session_id: &str, text: &str, when: When) -> Result<Option<Waiting>> {
        let item = Waiting { id: uuid::Uuid::new_v4().simple().to_string(), text: text.to_string(), when, held: false, created_at: now_ts() };
        self.change_waiting(session_id, |list| {
            if list.len() >= MAX_WAITING {
                return Ok(None);
            }
            list.push(item.clone());
            Ok(Some(item))
        })
    }

    /// Take the messages meant for the running reply out of the list.
    pub fn take_waiting_now(&self, session_id: &str) -> Result<Vec<Waiting>> {
        if self.kv_read(&key(session_id))?.is_none() {
            return Ok(vec![]); // the usual case, and this is asked at every step
        }
        self.change_waiting(session_id, |list| {
            let (now, rest) = std::mem::take(list).into_iter().partition(|w| w.when == When::Now && !w.held);
            *list = rest;
            Ok(now)
        })
    }

    /// Take the oldest message that is not held.
    pub fn take_waiting_next(&self, session_id: &str) -> Result<Option<Waiting>> {
        self.change_waiting(session_id, |list| Ok(list.iter().position(|w| !w.held).map(|at| list.remove(at))))
    }

    /// Take one message by its id, held or not. None when it is no longer waiting.
    pub fn take_waiting(&self, session_id: &str, id: &str) -> Result<Option<Waiting>> {
        self.change_waiting(session_id, |list| Ok(list.iter().position(|w| w.id == id).map(|at| list.remove(at))))
    }

    /// Say when one waiting message is read, and let it go if it was held. False when it is no longer waiting.
    pub fn release_waiting(&self, session_id: &str, id: &str, when: When) -> Result<bool> {
        self.change_waiting(session_id, |list| {
            let Some(item) = list.iter_mut().find(|w| w.id == id) else { return Ok(false) };
            item.when = when;
            item.held = false;
            Ok(true)
        })
    }

    /// Hold everything waiting in a conversation. True when that changed something.
    pub fn hold_waiting(&self, session_id: &str) -> Result<bool> {
        self.change_waiting(session_id, |list| {
            let changed = list.iter().any(|w| !w.held);
            list.iter_mut().for_each(|w| w.held = true);
            Ok(changed)
        })
    }

    /// Hold everything waiting anywhere. For a core that has just started: whatever these messages
    /// waited for is gone.
    pub fn hold_all_waiting(&self) -> Result<()> {
        for (k, _) in self.kv_with_prefix("waiting:")? {
            self.hold_waiting(k.trim_start_matches("waiting:"))?;
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_waiting_message_is_taken_once_in_order_and_never_while_held() {
        let store = Store::in_memory().unwrap();
        let next = store.add_waiting("s", "next", When::Next).unwrap().unwrap();
        store.add_waiting("s", "now", When::Now).unwrap();
        store.add_waiting("other", "elsewhere", When::Now).unwrap();
        assert_eq!(store.take_waiting_now("s").unwrap().iter().map(|w| w.text.as_str()).collect::<Vec<_>>(), ["now"]);
        assert!(store.take_waiting_now("s").unwrap().is_empty());
        store.hold_all_waiting().unwrap();
        assert!(store.take_waiting_next("s").unwrap().is_none());
        assert!(store.take_waiting_now("other").unwrap().is_empty());
        assert!(store.release_waiting("s", &next.id, When::Now).unwrap());
        assert_eq!(store.take_waiting_next("s").unwrap().unwrap().text, "next");
        assert!(store.take_waiting("s", &next.id).unwrap().is_none());
        for _ in 0..MAX_WAITING {
            assert!(store.add_waiting("s", "x", When::Next).unwrap().is_some());
        }
        assert!(store.add_waiting("s", "one too many", When::Next).unwrap().is_none());
    }

    #[test]
    fn waiting_messages_are_sealed_on_disk_and_go_with_the_conversation() {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(&dir.path().join("heron.db")).unwrap();
        let sid = store.create_session("", "user").unwrap();
        store.add_waiting(&sid, "the secret plan", When::Next).unwrap();
        assert!(!store.kv_get(&key(&sid)).unwrap().contains("secret"), "stored in the clear");
        assert_eq!(store.waiting(&sid).unwrap()[0].text, "the secret plan");
        store.delete_session(&sid).unwrap();
        assert!(store.kv_get(&key(&sid)).is_none());
    }
}

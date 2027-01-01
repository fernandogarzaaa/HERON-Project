//! Second opinions ([`crate::opinion`]) as stored: one sealed record each, like the messages they
//! quote. The key names the conversation it was asked about, so it is deleted with that conversation.

use super::*;

const PREFIX: &str = "opinion:";
/// Stands where the conversation's id would be, for a question asked on its own.
const NO_CHAT: &str = "-";

/// Where every record about one conversation starts.
pub(super) fn about(session: &str) -> String {
    format!("{PREFIX}{session}:")
}

impl Store {
    /// Save a record. An error once the conversation it is about is gone, so nothing of that comes back.
    pub fn put_opinion(&self, session: Option<&str>, id: &str, json: &str) -> Result<()> {
        let sealed = self.seal_text(json)?;
        let key = format!("{}{id}", about(session.unwrap_or(NO_CHAT)));
        let saved = self.db().execute(
            "INSERT INTO kv(k,v) SELECT ?1, ?2 WHERE ?3 IS NULL OR EXISTS (SELECT 1 FROM sessions WHERE id=?3)
             ON CONFLICT(k) DO UPDATE SET v=excluded.v",
            params![key, sealed, session],
        )?;
        if saved == 0 {
            bail!("The conversation this was about has been deleted.");
        }
        Ok(())
    }

    pub fn opinions(&self) -> Result<Vec<String>> {
        Ok(self.kv_with_prefix(PREFIX)?.into_iter().map(|(_, v)| self.open_text(&v)).collect())
    }

    pub fn opinion(&self, id: &str) -> Result<Option<String>> {
        Ok(self.opinion_row(id)?.map(|(_, v)| self.open_text(&v)))
    }

    pub fn delete_opinion(&self, id: &str) -> Result<bool> {
        let Some((key, _)) = self.opinion_row(id)? else { return Ok(false) };
        self.kv_delete(&key)?;
        Ok(true)
    }

    fn opinion_row(&self, id: &str) -> Result<Option<(String, String)>> {
        Ok(self.kv_with_prefix(PREFIX)?.into_iter().find(|(k, _)| k.rsplit(':').next() == Some(id)))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn an_opinion_ends_with_the_conversation_it_is_about() {
        let store = Store::in_memory().unwrap();
        let chat = store.create_session("t", "user").unwrap();
        store.put_opinion(Some(&chat), "one", "about the chat").unwrap();
        store.put_opinion(None, "two", "on its own").unwrap();
        assert_eq!(store.opinion("one").unwrap().as_deref(), Some("about the chat"));
        store.delete_session(&chat).unwrap();
        assert_eq!(store.opinions().unwrap(), ["on its own"]);
        assert!(store.put_opinion(Some(&chat), "one", "a late answer").is_err(), "a run that is still going brings nothing back");
        assert!(store.delete_opinion("two").unwrap() && !store.delete_opinion("two").unwrap());
        assert!(store.opinions().unwrap().is_empty());
    }
}

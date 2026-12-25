//! Practices ([`crate::practice`]): one sealed kv value each.

use super::*;
use crate::practice::{Practice, KEEP};

const PREFIX: &str = "practice:";

impl Store {
    fn read_practice(&self, saved: &str) -> Result<Practice> {
        serde_json::from_str(&self.open_text(saved)).context("this practice's record is damaged")
    }

    pub fn practice(&self, id: &str) -> Result<Option<Practice>> {
        self.kv_read(&format!("{PREFIX}{id}"))?.map(|saved| self.read_practice(&saved)).transpose()
    }

    /// The newest first. A damaged one is skipped so the rest still show.
    pub fn practices(&self) -> Result<Vec<Practice>> {
        let mut out: Vec<Practice> = self.kv_with_prefix(PREFIX)?.iter().filter_map(|(_, saved)| self.read_practice(saved).ok()).collect();
        out.sort_by(|a, b| (b.started_at, &b.id).cmp(&(a.started_at, &a.id)));
        Ok(out)
    }

    /// Keep a new practice, and let go of the oldest ones.
    pub fn add_practice(&self, practice: &Practice) -> Result<()> {
        self.kv_set(&format!("{PREFIX}{}", practice.id), &self.seal_text(&serde_json::to_string(practice)?)?)?;
        for old in self.practices()?.iter().skip(KEEP) {
            self.delete_practice(&old.id)?;
        }
        Ok(())
    }

    /// Change a practice, holding the write lock from the read to the write. None when it is gone; an
    /// error from `change` leaves it as it was.
    pub fn change_practice(&self, id: &str, change: impl FnOnce(&mut Practice) -> Result<()>) -> Result<Option<Practice>> {
        let key = format!("{PREFIX}{id}");
        let mut db = self.db();
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        let Some(saved) = tx.query_row("SELECT v FROM kv WHERE k=?", [&key], |r| r.get::<_, String>(0)).optional()? else { return Ok(None) };
        let mut practice = self.read_practice(&saved)?;
        change(&mut practice)?;
        tx.execute("UPDATE kv SET v=? WHERE k=?", params![self.seal_text(&serde_json::to_string(&practice)?)?, key])?;
        tx.commit()?;
        Ok(Some(practice))
    }

    pub fn delete_practice(&self, id: &str) -> Result<()> {
        self.kv_delete(&format!("{PREFIX}{id}"))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::practice::{set_up, Line};

    #[test]
    fn practices_are_sealed_on_disk_and_the_oldest_go_first() {
        let dir = tempfile::tempdir().unwrap();
        crate::config::Config { home: dir.path().to_path_buf(), ..Default::default() }.enroll_test_vault();
        let store = Store::open(&dir.path().join("heron.db")).unwrap();
        let mut first = set_up("pitch", "maple", "A secret plan", 10, 1).unwrap();
        first.lines.push(Line { you: true, text: "hello".into(), cut_in: false });
        store.add_practice(&first).unwrap();
        let raw = store.kv_get(&format!("{PREFIX}{}", first.id)).unwrap();
        assert!(crate::fieldcrypt::is_sealed(&raw), "{raw}");
        assert_eq!(store.practice(&first.id).unwrap(), Some(first.clone()));

        assert!(store.change_practice(&first.id, |p| { p.lines.clear(); anyhow::bail!("no") }).is_err());
        assert_eq!(store.practice(&first.id).unwrap().unwrap().lines.len(), 1, "a refused change changes nothing");
        let ended = store.change_practice(&first.id, |p| { p.ended_at = Some(9); Ok(()) }).unwrap().unwrap();
        assert_eq!(store.practice(&first.id).unwrap(), Some(ended));
        assert!(crate::fieldcrypt::is_sealed(&store.kv_get(&format!("{PREFIX}{}", first.id)).unwrap()));
        assert_eq!(store.change_practice("gone", |_| Ok(())).unwrap(), None);

        for at in 0..KEEP as i64 {
            store.add_practice(&set_up("pitch", "maple", "x", 10, 2 + at).unwrap()).unwrap();
        }
        assert_eq!(store.practices().unwrap().len(), KEEP);
        assert_eq!(store.practice(&first.id).unwrap(), None);
    }
}

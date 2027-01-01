//! Practices ([`crate::practice`]): one sealed kv value each.

use super::*;
use crate::practice::{Practice, KEEP};

const PREFIX: &str = "practice:";

impl Store {
    fn read_practice(&self, key: &str, saved: &str) -> Result<Practice> {
        let p: Practice = serde_json::from_str(&self.try_open_text(saved)?).context("this practice's record is damaged")?;
        anyhow::ensure!(key.strip_prefix(PREFIX) == Some(p.id.as_str()), "the practice has the wrong id");
        Ok(p)
    }

    pub fn practice(&self, id: &str) -> Result<Option<Practice>> {
        let key = format!("{PREFIX}{id}");
        self.kv_read(&key)?.map(|saved| self.read_practice(&key, &saved)).transpose()
    }

    fn practice_rows(&self, db: &Connection) -> Result<(Vec<Practice>, usize)> {
        // A stable sort keeps insertion order when the clock gave two starts the same second.
        let mut query = db.prepare("SELECT k,v FROM kv WHERE k GLOB 'practice:*' ORDER BY rowid DESC")?;
        let mut rows = query.query([])?;
        let mut practices = Vec::new();
        let mut unreadable = 0;
        while let Some(row) = rows.next()? {
            let key: String = row.get(0)?;
            let saved: String = row.get(1)?;
            match self.read_practice(&key, &saved) {
                Ok(p) => practices.push(p),
                Err(_) => unreadable += 1,
            }
        }
        practices.sort_by_key(|p| std::cmp::Reverse(p.started_at));
        Ok((practices, unreadable))
    }

    pub fn practices(&self) -> Result<(Vec<Practice>, usize)> {
        self.practice_rows(&self.read())
    }

    // A greeting is provisional. Opening and cancelling a practice must never evict a transcript.
    fn prune_practices(&self, db: &Connection, saved: &Practice) -> Result<()> {
        let count: i64 = db.query_row("SELECT COUNT(*) FROM kv WHERE k GLOB 'practice:*'", [], |row| row.get(0))?;
        if count > KEEP as i64 {
            let (practices, _) = self.practice_rows(db)?;
            // An older draft can be receiving its first reply while history is full.
            let spoken = saved.has_spoken();
            let others = practices.iter().filter(|p| p.id != saved.id && p.has_spoken() == spoken);
            for old in others.skip(KEEP - 1) {
                db.execute("DELETE FROM kv WHERE k=?", [format!("{PREFIX}{}", old.id)])?;
            }
        }
        Ok(())
    }

    pub fn add_practice(&self, practice: &Practice) -> Result<()> {
        let key = format!("{PREFIX}{}", practice.id);
        #[cfg(test)]
        crate::backup_file::tests::has_a_place(&key);
        let saved = self.seal_text(&serde_json::to_string(practice)?)?;
        let mut db = self.db();
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        tx.execute("INSERT INTO kv(k,v) VALUES (?,?)", params![key, saved])?;
        self.prune_practices(&tx, practice)?;
        tx.commit()?;
        Ok(())
    }

    /// Change a practice, holding the write lock from the read to the write. None when it is gone; an
    /// error from `change` leaves it as it was.
    pub fn change_practice(&self, id: &str, change: impl FnOnce(&mut Practice) -> Result<()>) -> Result<Option<Practice>> {
        let key = format!("{PREFIX}{id}");
        let mut db = self.db();
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        let Some(saved) = tx.query_row("SELECT v FROM kv WHERE k=?", [&key], |r| r.get::<_, String>(0)).optional()? else { return Ok(None) };
        let mut practice = self.read_practice(&key, &saved)?;
        let had_words = practice.has_spoken();
        change(&mut practice)?;
        tx.execute("UPDATE kv SET v=? WHERE k=?", params![self.seal_text(&serde_json::to_string(&practice)?)?, key])?;
        if !had_words && practice.has_spoken() {
            self.prune_practices(&tx, &practice)?;
        }
        tx.commit()?;
        Ok(Some(practice))
    }

    /// A cancelled call can race the first answer from another device.
    pub(crate) fn discard_empty_practice(&self, id: &str) -> Result<bool> {
        let key = format!("{PREFIX}{id}");
        let mut db = self.db();
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        let Some(saved) = tx.query_row("SELECT v FROM kv WHERE k=?", [&key], |row| row.get::<_, String>(0)).optional()? else {
            return Ok(true);
        };
        let p = self.read_practice(&key, &saved)?;
        if p.has_spoken() || p.feedback.is_some() || p.ended_at.is_some() {
            return Ok(false);
        }
        tx.execute("DELETE FROM kv WHERE k=?", [key])?;
        tx.commit()?;
        Ok(true)
    }

    pub fn delete_practice(&self, id: &str) -> Result<()> {
        self.kv_delete(&format!("{PREFIX}{id}"))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::practice::{set_up, Line};
    use serde_json::json;

    #[test]
    fn practices_are_sealed_on_disk_and_the_oldest_go_first() {
        let dir = tempfile::tempdir().unwrap();
        crate::config::Config { home: dir.path().to_path_buf(), ..Default::default() }.enroll_test_vault();
        let store = Store::open(&dir.path().join("heron.db")).unwrap();
        let mut first = set_up("pitch", "maple", "A secret plan", 10, 1).unwrap();
        first.lines.push(Line { you: true, text: "hello".into(), cut_in: false });
        store.add_practice(&first).unwrap();
        let raw = store.kv_get(&format!("{PREFIX}{}", first.id)).unwrap();
        assert!(crate::fieldcrypt::is_sealed(&raw));
        assert!(!raw.contains("A secret plan"));
        assert_eq!(store.practice(&first.id).unwrap(), Some(first.clone()));

        assert!(store.change_practice(&first.id, |p| { p.lines.clear(); anyhow::bail!("no") }).is_err());
        assert_eq!(store.practice(&first.id).unwrap().unwrap().lines.len(), 1, "a refused change changes nothing");
        let ended = store.change_practice(&first.id, |p| { p.ended_at = Some(9); Ok(()) }).unwrap().unwrap();
        assert_eq!(store.practice(&first.id).unwrap(), Some(ended));
        assert!(crate::fieldcrypt::is_sealed(&store.kv_get(&format!("{PREFIX}{}", first.id)).unwrap()));
        assert_eq!(store.change_practice("gone", |_| Ok(())).unwrap(), None);

        for at in 0..KEEP as i64 {
            let mut next = set_up("pitch", "maple", "x", 10, 2 + at).unwrap();
            next.lines.push(Line { you: true, text: "Another idea.".into(), cut_in: false });
            store.add_practice(&next).unwrap();
        }
        assert_eq!(store.practices().unwrap().0.len(), KEEP);
        assert_eq!(store.practice(&first.id).unwrap(), None);
    }
    #[test]
    fn newest_wins_even_when_all_practices_started_in_the_same_second() {
        let store = Store::in_memory().unwrap();
        let mut ids = Vec::new();
        for index in 0..=KEEP {
            let mut p = set_up("pitch", "iris", "A proposal", 3, 7).unwrap();
            p.id = format!("{:032x}", KEEP - index);
            ids.push(p.id.clone());
            store.add_practice(&p).unwrap();
        }
        let last = ids.last().unwrap();
        let kept = store.practices().unwrap().0;
        assert_eq!(kept.len(), KEEP);
        assert_eq!(&kept[0].id, last);
        assert!(store.practice(&ids[0]).unwrap().is_none());
        store.delete_practice(last).unwrap();
        assert!(store.change_practice(last, |_| Ok(())).unwrap().is_none());
        assert!(store.practice(last).unwrap().is_none());
    }

    #[test]
    fn opening_legacy_practices_and_deleting_one_preserves_the_rest() {
        let store = Store::in_memory().unwrap();
        let p = set_up("hard_talk", "quill", "A request", 5, 200).unwrap();
        let mut old = p.json();
        old["lines"] = json!([{"you":false,"text":"Hello"}]);
        store.kv_set(&format!("{PREFIX}{}", p.id), &old.to_string()).unwrap();
        let earlier = set_up("interview", "iris", "An interview", 5, 100).unwrap();
        store.add_practice(&earlier).unwrap();
        assert_eq!(store.practices().unwrap().0[0].id, p.id);
        assert_eq!(store.practice(&p.id).unwrap().unwrap().lines[0].text, "Hello");
        store.delete_practice(&p.id).unwrap();
        assert_eq!(store.practices().unwrap().0, vec![earlier]);
    }

    #[test]
    fn an_older_draft_keeps_its_first_answer_in_a_full_history() {
        let store = Store::in_memory().unwrap();
        let draft = set_up("pitch", "maple", "My proposal", 5, 1).unwrap();
        store.add_practice(&draft).unwrap();
        for at in 0..KEEP {
            let mut p = set_up("pitch", "maple", "Another proposal", 5, 2 + at as i64).unwrap();
            p.lines.push(Line { you: true, text: "We built it.".into(), cut_in: false });
            store.add_practice(&p).unwrap();
        }
        let saved = store.change_practice(&draft.id, |p| {
            p.lines.push(Line { you: true, text: "Here is my plan.".into(), cut_in: false });
            Ok(())
        }).unwrap().expect("the draft should still be there");
        assert_eq!(store.practice(&draft.id).unwrap(), Some(saved));
        assert_eq!(store.practices().unwrap().0.len(), KEEP);
    }

    #[test]
    fn an_empty_rehearsal_never_evicts_a_spoken_conversation() {
        let store = Store::in_memory().unwrap();
        let mut oldest = String::new();
        for at in 0..KEEP {
            let mut past = set_up("interview", "quill", "Designer", 5, at as i64).unwrap();
            past.lines.push(Line { you: true, text: "Our work.".into(), cut_in: false });
            if at == 0 { oldest = past.id.clone(); }
            store.add_practice(&past).unwrap();
        }
        let empty = set_up("interview", "quill", "New job", 5, KEEP as i64).unwrap();
        store.add_practice(&empty).unwrap();
        assert!(store.discard_empty_practice(&empty.id).unwrap());
        assert_eq!(store.practices().unwrap().0.len(), KEEP);
        assert!(store.practice(&oldest).unwrap().is_some());
        store.add_practice(&empty).unwrap();
        store.change_practice(&empty.id, |p| {
            p.lines.push(Line { you: true, text: "I had a question.".into(), cut_in: false });
            Ok(())
        }).unwrap();
        assert_eq!(store.practices().unwrap().0.len(), KEEP);
        assert!(store.practice(&oldest).unwrap().is_none());
    }

    #[test]
    fn damaged_history_is_reported_without_hiding_other_sessions() {
        let store = Store::in_memory().unwrap();
        let p = set_up("interview", "quill", "An interview", 5, 100).unwrap();
        store.add_practice(&p).unwrap();
        store.kv_set("practice:unavailable", "unreadable").unwrap();
        assert_eq!(store.practices().unwrap(), (vec![p], 1));
    }
}

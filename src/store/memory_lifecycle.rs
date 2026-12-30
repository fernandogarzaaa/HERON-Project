use super::*;
use crate::util::sha256_hex;
use serde_json::json;

pub(crate) const EXPIRED: &str = "WITH due(id) AS (
        SELECT CAST(substr(k,14) AS INTEGER) FROM kv
        WHERE k GLOB 'memory_until:*' AND CAST(v AS INTEGER)<=unixepoch())
    SELECT id FROM due UNION ALL
    SELECT w.id FROM kv link JOIN memories w ON w.id=CAST(substr(link.k,10) AS INTEGER)
    LEFT JOIN memories c ON c.id=CAST(link.v AS INTEGER)
        AND link.v=c.id || ':' || c.created_at || ':' || w.created_at
    WHERE link.k GLOB 'corrects:*' AND link.k='corrects:' || w.id
        AND w.confirmed=0
        AND (c.id IS NULL OR c.confirmed<>1 OR c.invalid_at IS NOT NULL OR c.id IN due)";

pub(super) const CHAIN: &str = "WITH RECURSIVE chain(id) AS (
    SELECT id FROM memories WHERE id=?1
    UNION SELECT m.id FROM memories m JOIN chain c ON m.superseded_by=c.id
)";

pub(super) fn rotate_revision(db: &Connection, id: i64) -> Result<()> {
    db.execute("INSERT OR REPLACE INTO kv(k,v) VALUES ('memory_revision:' || ?1, lower(hex(randomblob(16))))", [id])?;
    Ok(())
}

impl MemoryItem {
    pub(crate) fn revision(&self) -> String {
        let identity = self.nonce.split_once(':').map_or(self.nonce.as_str(), |(row, _)| row);
        sha256_hex(json!([self.id, identity, self.content, self.kind, self.source,
            self.confirmed, self.created_at]).to_string().as_bytes())
    }

    pub(crate) fn policy_revision(&self) -> String {
        sha256_hex(json!([self.revision(), self.nonce, self.valid_until, self.updated_at]).to_string().as_bytes())
    }
}

#[derive(Serialize)]
pub(crate) struct Reference {
    id: i64,
    source: String,
}

#[derive(Serialize)]
pub(crate) struct Proposal {
    id: String,
    kind: String,
    status: String,
    members: Vec<i64>,
}

#[derive(Serialize)]
pub(crate) struct Impact {
    pub(crate) id: i64,
    pub(crate) revision: String,
    content: String,
    source: String,
    pub(crate) confirmed: bool,
    pub(crate) valid_until: Option<i64>,
    expired: bool,
    history: Vec<Reference>,
    independent: Vec<Reference>,
    proposals: Vec<Proposal>,
    corrections: Vec<i64>,
    answer_references: i64,
    signal_references: i64,
}

pub(super) fn impact(db: &Connection, id: i64) -> Result<Option<Impact>> {
    let Some(item) = db.query_row(
        &format!("SELECT {} FROM memories WHERE id=? AND invalid_at IS NULL", memory_columns(Some(1))),
        [id], row_to_memory,
    ).optional()? else { return Ok(None) };
    let reference = |r: &rusqlite::Row<'_>| Ok(Reference { id: r.get(0)?, source: r.get(1)? });
    let mut linked = vec![answer_context::Supplied::from(&item)];
    let columns = memory_columns(None);
    let history = db.prepare(&format!("{CHAIN} SELECT {columns} FROM memories
        WHERE id IN chain AND id<>?1 ORDER BY id"))?
        .query_map([id], |row| {
            let prior = row_to_memory(row)?;
            linked.push(answer_context::Supplied::from(&prior));
            Ok(Reference { id: prior.id, source: prior.source })
        })?.collect::<rusqlite::Result<_>>()?;
    let mut independent: Vec<Reference> = db.prepare("SELECT id,source FROM memories
        WHERE id<>?1 AND content=?2 AND invalid_at IS NULL ORDER BY id")?
        .query_map(params![id, item.content], reference)?.collect::<rusqlite::Result<_>>()?;
    let affected = format!("{CHAIN}, linked(id) AS (
        SELECT w.id FROM memories w JOIN kv ON k='corrects:' || w.id
        JOIN memories c ON v=c.id || ':' || c.created_at || ':' || w.created_at
        WHERE c.id IN chain AND w.confirmed=0
    ), affected(id) AS (SELECT id FROM chain UNION ALL SELECT id FROM linked)");
    let corrections: Vec<i64> = db.prepare(&format!("{affected} SELECT id FROM memories
        WHERE id IN linked AND invalid_at IS NULL ORDER BY id"))?
        .query_map([id], |row| row.get(0))?.collect::<rusqlite::Result<_>>()?;
    independent.retain(|entry| !corrections.contains(&entry.id));
    let mut proposals = Vec::new();
    let mut statement = db.prepare(&format!("{affected} SELECT id,kind,status,memory_ids FROM memory_proposals
        WHERE EXISTS(SELECT 1 FROM json_each(detail,'$.members') WHERE json_extract(value,'$.id') IN affected)
        ORDER BY id"))?;
    let mut rows = statement.query([id])?;
    while let Some(row) = rows.next()? {
        proposals.push(Proposal {
            id: row.get(0)?, kind: row.get(1)?, status: row.get(2)?,
            members: serde_json::from_str(&row.get::<_, String>(3)?)?,
        });
    }
    let answer_references = db.query_row("SELECT COUNT(*) FROM kv,
        json_each(CASE WHEN k GLOB 'answer_context:*' THEN kv.v ELSE '[]' END) AS reply
        WHERE k GLOB 'answer_context:*' AND COALESCE(json_extract(reply.value,'$.retired'),0)=0
        AND EXISTS(SELECT 1 FROM json_each(reply.value,'$.facts') AS fact
            WHERE (json_extract(fact.value,'$.id'), json_extract(fact.value,'$.revision')) IN
            (SELECT json_extract(value,'$.id'), json_extract(value,'$.revision') FROM json_each(?1)))",
        [serde_json::to_string(&linked)?], |r| r.get(0))?;
    let signal_references = db.query_row(&format!("{affected} SELECT COUNT(*) FROM kv
        WHERE k GLOB 'evolution-memory:*' AND CAST(v AS INTEGER) IN affected"), [id], |r| r.get(0))?;
    let mut out = Impact {
        id, revision: item.policy_revision(), content: item.content, source: item.source,
        confirmed: item.confirmed, valid_until: item.valid_until,
        expired: item.valid_until.is_some_and(|at| at <= now_ts()),
        history, independent, proposals, corrections, answer_references, signal_references,
    };
    out.revision = sha256_hex(&serde_json::to_vec(&out)?);
    Ok(Some(out))
}

pub(super) fn inherit_deadline(db: &Connection, old: i64, new: i64) -> Result<()> {
    db.execute(
        "INSERT INTO kv(k,v) SELECT 'memory_until:' || ?2,v FROM kv WHERE k='memory_until:' || ?1
         ON CONFLICT(k) DO UPDATE SET v=min(CAST(v AS INTEGER), CAST(excluded.v AS INTEGER))",
        [old, new],
    )?;
    Ok(())
}

impl Store {
    pub(crate) fn memory_impact(&self, id: i64) -> Result<Option<Impact>> {
        let db = self.read();
        let tx = db.unchecked_transaction()?;
        let result = impact(&tx, id)?;
        tx.commit()?;
        Ok(result)
    }

    pub(crate) fn set_memory_deadline(&self, id: i64, revision: &str, until: Option<i64>) -> Result<bool> {
        self.transact_memories(|tx| {
            let Some(current) = impact(tx, id)? else { return Ok((false, vec![])) };
            if !current.confirmed || current.revision != revision || until.is_some_and(|at| at <= now_ts()) {
                return Ok((false, vec![]));
            }
            if let Some(at) = until {
                tx.execute("INSERT OR REPLACE INTO kv(k,v) VALUES('memory_until:' || ?1,?2)", [id, at])?;
            } else {
                tx.execute("DELETE FROM kv WHERE k='memory_until:' || ?1", [id])?;
            }
            tx.execute("INSERT INTO kv(k,v) VALUES('memory_revision:' || ?1, ':' || lower(hex(randomblob(16))))
                ON CONFLICT(k) DO UPDATE SET v=substr(v,1,instr(v || ':',':')-1) || excluded.v", [id])?;
            let mut affected = current.corrections;
            affected.push(id);
            Ok((true, affected))
        })
    }

    pub(crate) fn expired_memories(&self) -> Result<Vec<MemoryItem>> {
        let db = self.read();
        let columns = memory_columns(None);
        let mut st = db.prepare(&format!("SELECT {columns} FROM memories WHERE id IN ({EXPIRED})
            AND confirmed=1 AND invalid_at IS NULL ORDER BY 11, id"))?;
        let rows = st.query_map([], row_to_memory)?.collect::<rusqlite::Result<_>>()?;
        Ok(rows)
    }

    pub(super) fn without_expired(&self, rows: EmbeddingSnapshot) -> Option<EmbeddingSnapshot> {
        let db = self.read();
        let mut st = db.prepare(EXPIRED).ok()?;
        let expired = st.query_map([], |row| row.get(0)).ok()?.collect::<rusqlite::Result<HashSet<i64>>>().ok()?;
        if expired.is_empty() {
            return Some(rows);
        }
        (!rows.iter().any(|(id, _)| expired.contains(id))).then_some(rows)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{memory::Memory, self_evolution};

    #[tokio::test]
    async fn expiry_hides_ranked_cached_and_searchable_facts_until_review() -> Result<()> {
        let store = Store::in_memory()?;
        let memory = Memory::new(store.clone(), None);
        let saved = memory.save("Take the ferry to Belhaven", "profile", "", 0.9, "user").await?.id();
        let active = memory.save("Use the pedestrian bridge", "profile", "", 0.7, "user").await?.id();
        let before = store.memory_impact(saved)?.unwrap();
        assert!(store.set_memory_deadline(saved, &before.revision, Some(now_ts() + 3600))?);
        assert!(!store.set_memory_deadline(saved, &before.revision, None)?);
        assert_eq!(memory.search("Belhaven", 1).await?[0].id, saved);
        assert_eq!(memory.core(1)?[0].id, saved);
        store.kv_set(&format!("memory_until:{saved}"), &now_ts().to_string())?;
        assert_eq!(memory.core(1)?[0].id, active);
        assert!(store.get_memory(saved)?.is_none());
        assert_eq!(store.memory_count(), 1);
        assert_eq!(store.expired_memories()?[0].id, saved);
        assert!(store.fts_memories("Belhaven", 1)?.is_empty());
        assert!(store.memory_embeddings(crate::embed::HASH_TAG)?.iter().all(|(id, _)| *id != saved));
        assert!(store.memories_to_reindex("other", 40)?.iter().all(|(id, _)| *id != saved));
        assert!(memory.search("Belhaven", 10).await?.iter().all(|r| r.id != saved));
        assert!(!store.confirm_memory(saved)?);
        assert!(memory.save("Take the ferry to Belhaven", "profile", "", 0.9, "agent").await.is_err());
        let expired = store.memory_impact(saved)?.unwrap();
        assert!(expired.expired);
        assert!(store.set_memory_deadline(saved, &expired.revision, Some(now_ts() + 86400))?);
        assert!(!store.set_memory_deadline(saved, &expired.revision, None)?);
        assert_eq!(memory.search("Belhaven", 1).await?[0].id, saved);
        assert!(store.expired_memories()?.is_empty());
        Ok(())
    }

    #[tokio::test]
    async fn removal_checks_preview_and_never_resurrects_an_old_suggestion() -> Result<()> {
        let store = Store::in_memory()?;
        let memory = Memory::new(store.clone(), None);
        let same = "The user lives in Lisbon near the river";
        let first = memory.save(same, "fact", "", 0.5, "google_email").await?.id();
        let second = memory.save(same, "fact", "", 0.5, "microsoft_email").await?.id();
        assert_ne!(first, second);
        let old = store.memory_impact(second)?.unwrap();
        assert_eq!(old.independent[0].id, first);
        assert!(!store.set_memory_deadline(second, &old.revision, Some(now_ts() + 60))?);
        let proposal = self_evolution::consolidate::run(&store)?.remove(0);
        assert!(store.forget_memory_checked(second, Some(&old.revision))?.is_none());
        let preview = store.memory_impact(second)?.unwrap();
        assert_eq!(preview.proposals[0].id, proposal.id);
        let undo = store.forget_memory_checked(second, Some(&preview.revision))?.unwrap();
        assert!(store.get_memory(second)?.is_none());
        assert_eq!(store.get_memory(first)?.unwrap().source, "google_email");
        assert!(self_evolution::approve_memory(&store, &proposal.id, Some(first)).is_err());
        assert!(store.restore_memory(&undo)?);
        assert!(store.forget_memory_checked(second, Some(&preview.revision))?.is_none());
        assert!(self_evolution::approve_memory(&store, &proposal.id, Some(second)).is_err());
        Ok(())
    }

    #[test]
    fn forgetting_distinguishes_pending_corrections_from_expired_copies() -> Result<()> {
        let store = Store::in_memory()?;
        let save = |source, confirmed| store.insert_memory("fact", "In Porto", "", 0.5, source, None, confirmed, "");
        let selected = save("user", true)?;
        let other = save("profile", true)?;
        let correction = save("outside", false)?;
        store.set_correction(correction, selected)?;
        store.kv_set(&format!("memory_until:{other}"), "1")?;
        let impact = store.memory_impact(selected)?.unwrap();
        assert_eq!(impact.corrections, [correction]);
        assert_eq!(impact.independent.iter().map(|r| r.id).collect::<Vec<_>>(), [other]);
        assert!(store.forget_memory_checked(selected, Some(&impact.revision))?.is_some());
        assert!(!store.confirm_memory(correction)?);
        assert_eq!(store.expired_memories()?[0].id, other);
        Ok(())
    }

    #[test]
    fn changing_a_fact_retires_only_the_corrections_to_that_version() -> Result<()> {
        for change in ["replace", "supersede", "confirm another correction", "retire"] {
            let store = Store::in_memory()?;
            let add = |text: &str, confirmed| store.insert_memory("fact", text, "", 0.5, if confirmed { "user" } else { "email" }, None, confirmed, "");
            let original = add("Lives in Porto", true)?;
            let waiting = add("Lives near Porto", false)?;
            let other = add("Likes tea", true)?;
            let unrelated = add("Likes coffee", false)?;
            store.set_correction(waiting, original)?;
            store.set_correction(unrelated, other)?;
            let until = now_ts() + 3600;
            let impact = store.memory_impact(original)?.unwrap();
            assert!(store.set_memory_deadline(original, &impact.revision, Some(until))?);
            let current = match change {
                "replace" => Some(store.replace_memory(original, "fact", "Lives in Lisbon", "", 0.5, "user", None, true, "")?),
                "supersede" => {
                    let next = add("Lives in Lisbon", true)?;
                    store.supersede_memory(original, next)?;
                    Some(next)
                }
                "confirm another correction" => {
                    let next = add("Lives in Lisbon", false)?;
                    store.set_correction(next, original)?;
                    assert!(store.confirm_memory(next)?);
                    Some(next)
                }
                _ => {
                    store.retire_memory(original)?;
                    None
                }
            };
            assert!(store.get_memory(waiting)?.is_none(), "{change}");
            assert!(!store.confirm_memory(waiting)?, "{change}");
            assert!(store.replace_memory(waiting, "fact", "Near Porto", "", 0.5, "email", None, false, "").is_err());
            store.supersede_memory(other, waiting)?;
            assert_eq!(store.correction_of(unrelated)?.unwrap().id, other);
            assert!(!store.get_memory(unrelated)?.unwrap().confirmed);
            if let Some(id) = current {
                let item = store.get_memory(id)?.unwrap();
                assert!(item.confirmed);
                assert_eq!(item.content, "Lives in Lisbon");
                assert_eq!(item.valid_until, Some(until));
            }
        }
        Ok(())
    }

    #[test]
    fn undo_restores_a_reworded_correction_and_honors_its_targets_deadline() -> Result<()> {
        let store = Store::in_memory()?;
        let target = store.insert_memory("fact", "In Porto", "", 0.5, "user", None, true, "")?;
        let waiting = store.insert_memory("fact", "Near Porto", "", 0.5, "email", None, false, "")?;
        store.set_correction(waiting, target)?;
        store.kv_set(&format!("memory_until:{target}"), "1")?;
        assert!(!store.confirm_memory(waiting)?);
        assert!(store.replace_memory(waiting, "fact", "In Gaia", "", 0.5, "email", None, false, "").is_err());
        let expired = store.memory_impact(target)?.unwrap();
        let until = now_ts() + 3600;
        assert!(store.set_memory_deadline(target, &expired.revision, Some(until))?);
        let next = store.replace_memory(waiting, "fact", "In Gaia", "", 0.5, "email", None, false, "")?;
        assert_eq!(store.correction_of(next)?.unwrap().id, target);
        let impact = store.memory_impact(next)?.unwrap();
        let removed = store.forget_memory_checked(next, Some(&impact.revision))?.unwrap();
        assert!(store.get_memory(next)?.is_none());
        assert!(store.restore_memory(&removed)?);
        assert_eq!(store.correction_of(next)?.unwrap().id, target);
        assert_eq!(store.memory_impact(target)?.unwrap().corrections, [next]);
        assert!(store.confirm_memory(next)?);
        assert!(store.get_memory(target)?.is_none());
        assert_eq!(store.get_memory(next)?.unwrap().valid_until, Some(until));
        Ok(())
    }

    #[test]
    fn undo_cannot_detach_a_correction_or_attach_it_to_a_changed_target() -> Result<()> {
        for change in ["edited", "retired", "expired", "renewed", "missing", "reused"] {
            let store = Store::in_memory()?;
            let original = || store.insert_memory("fact", "In Porto", "", 0.5, "user", None, true, "");
            let target = original()?;
            let waiting = store.insert_memory("fact", "Near Porto", "", 0.5, "email", None, false, "")?;
            store.set_correction(waiting, target)?;
            let gone = store.forget_memory(waiting)?.unwrap();
            match change {
                "edited" => store.update_memory(target, "In Lisbon", "", 0.5, None, true, "")?,
                "retired" => store.retire_memory(target)?,
                "expired" => store.kv_set(&format!("memory_until:{target}"), "1")?,
                "renewed" => {
                    let old = store.memory_impact(target)?.unwrap();
                    assert!(store.set_memory_deadline(target, &old.revision, Some(now_ts() + 3600))?);
                    let scheduled = store.memory_impact(target)?.unwrap();
                    assert!(store.set_memory_deadline(target, &scheduled.revision, None)?);
                }
                "missing" => assert!(store.delete_memory(target)?),
                _ => {
                    assert!(store.delete_memory(target)?);
                    assert_eq!(original()?, target);
                }
            }
            assert!(!store.restore_memory(&gone)?, "{change}");
            assert!(store.get_memory(waiting)?.is_none(), "{change}");
            assert!(store.correction_of(waiting)?.is_none(), "{change}");
        }
        Ok(())
    }

    #[test]
    fn failed_retirement_does_not_partly_apply_a_correction() -> Result<()> {
        let store = Store::in_memory()?;
        let target = store.insert_memory("fact", "In Porto", "", 0.5, "user", None, true, "")?;
        let first = store.insert_memory("fact", "Near Porto", "", 0.5, "email", None, false, "")?;
        let second = store.insert_memory("fact", "In Lisbon", "", 0.5, "email", None, false, "")?;
        store.set_correction(first, target)?;
        store.set_correction(second, target)?;
        store.with_conn(|db| {
            db.execute_batch(&format!("CREATE TEMP TRIGGER stop_retirement BEFORE UPDATE OF invalid_at ON memories
                WHEN OLD.id={second} BEGIN SELECT RAISE(ABORT, 'blocked'); END;"))?;
            Ok(())
        })?;
        assert!(store.confirm_memory(first).is_err());
        assert!(store.get_memory(target)?.unwrap().confirmed);
        for id in [first, second] {
            assert!(!store.get_memory(id)?.unwrap().confirmed);
            assert_eq!(store.correction_of(id)?.unwrap().id, target);
        }
        Ok(())
    }

    #[test]
    fn deadlines_follow_revisions_and_undo_but_never_a_reused_id() -> Result<()> {
        let store = Store::in_memory()?;
        let first = store.insert_memory("fact", "In Porto", "", 0.5, "user", None, true, "")?;
        let expires = now_ts() + 3600;
        let before = store.memory_impact(first)?.unwrap();
        assert!(store.set_memory_deadline(first, &before.revision, Some(expires))?);
        let next = store.replace_memory(first, "fact", "In Lisbon", "", 0.6, "user", None, true, "")?;
        let current = store.memory_impact(next)?.unwrap();
        assert_eq!(current.valid_until, Some(expires));
        assert_eq!(current.history[0].id, first);
        let gone = store.forget_memory_checked(next, Some(&current.revision))?.unwrap();
        assert!(store.restore_memory(&gone)?);
        assert_eq!(store.get_memory(next)?.unwrap().valid_until, Some(expires));
        assert!(store.delete_memory(next)?);
        assert!(!store.restore_memory(&gone)?);
        let fresh = store.insert_memory("fact", "In Porto", "", 0.5, "user", None, true, "")?;
        assert_eq!(fresh, first);
        assert!(store.get_memory(fresh)?.unwrap().valid_until.is_none());
        assert!(store.forget_memory_checked(fresh, Some(&before.revision))?.is_none());
        Ok(())
    }

    #[test]
    fn a_waiting_suggestion_for_an_already_retired_version_stays_unavailable() -> Result<()> {
        let store = Store::in_memory()?;
        let original = store.insert_memory("fact", "Lives in Porto", "", 0.5, "user", None, true, "")?;
        let waiting = store.insert_memory("fact", "Lives near Porto", "", 0.5, "email", None, false, "")?;
        store.set_correction(waiting, original)?;
        store.with_conn(|db| {
            db.execute("UPDATE memories SET invalid_at=? WHERE id=?", [now_ts(), original])?;
            Ok(())
        })?;
        assert!(store.get_memory(waiting)?.is_none());
        assert!(store.list_memories(None, 10)?.is_empty());
        assert!(!store.confirm_memory(waiting)?);
        assert!(store.replace_memory(waiting, "fact", "Outside Porto", "", 0.5, "user", None, true, "").is_err());
        Ok(())
    }

    #[test]
    fn a_pending_correction_cannot_reinstate_a_forgotten_fact() -> Result<()> {
        let store = Store::in_memory()?;
        let id = store.insert_memory("fact", "In Porto", "", 0.5, "user", None, true, "")?;
        let waiting = store.insert_memory("fact", "Near Porto", "", 0.5, "outside", None, false, "")?;
        store.set_correction(waiting, id)?;
        store.kv_set(&format!("memory_until:{id}"), "1")?;
        assert!(store.get_memory(waiting)?.is_none());
        assert!(!store.confirm_memory(waiting)?);
        assert!(store.forget_memory(id)?.is_none());
        let expired = store.memory_impact(id)?.unwrap();
        assert!(store.set_memory_deadline(id, &expired.revision, None)?);
        assert!(store.get_memory(waiting)?.is_some());
        let impact = store.memory_impact(id)?.unwrap();
        assert_eq!(impact.corrections, [waiting]);
        assert!(store.forget_memory_checked(id, Some(&impact.revision))?.is_some());
        assert!(!store.confirm_memory(waiting)?);
        assert!(store.list_memories(None, 100)?.is_empty());
        Ok(())
    }
}

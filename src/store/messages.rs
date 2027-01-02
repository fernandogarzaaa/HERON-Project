//! Conversations and their messages.

use super::*;

/// A mark the user puts on a conversation in the sidebar.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SessionFlag {
    /// Listed first.
    Pinned,
    /// Left out of the list until unarchived.
    Archived,
}

impl SessionFlag {
    pub(super) fn key(self, id: &str) -> String {
        match self {
            SessionFlag::Pinned => format!("pinned:{id}"),
            SessionFlag::Archived => format!("archived:{id}"),
        }
    }
}

#[derive(Debug, Clone, Serialize)]
pub struct SessionInfo {
    pub id: String,
    pub title: String,
    pub created_at: i64,
    pub updated_at: i64,
    pub messages: i64,
    /// Where it came from (see [`Store::create_session`]); `talk` and `desk` are heard at the desk.
    pub origin: String,
}


/// The rows of a conversation after the part its summary stands for.
const IN_CONTEXT: &str = "SELECT id, json FROM messages WHERE session_id=?1 AND id > COALESCE((SELECT CAST(v AS INTEGER) FROM kv WHERE k='summarized:' || ?1), 0) ORDER BY id";

impl Store {

    // ---------- sessions ----------

    /// A new conversation. `origin` says where it came from: `user`, `telegram`, `schedule`,
    /// `automation`, `proactive`, or `talk` and `desk` for words heard at the desk.
    pub fn create_session(&self, title: &str, origin: &str) -> Result<String> {
        let db = self.db();
        // An empty title holds no personal text and needs no key, as when the key is locked and
        // the conversation must still open to report that its message could not be saved.
        let stored_title = if title.is_empty() { String::new() } else { self.seal_private_in(&db, title)? };
        Self::create_session_in(&db, &stored_title, origin)
    }

    pub(super) fn create_session_in(db: &Connection, title: &str, origin: &str) -> Result<String> {
        let id = uuid::Uuid::new_v4().simple().to_string()[..12].to_string();
        let now = now_ts();
        db.execute("INSERT INTO sessions(id, title, created_at, updated_at, origin) VALUES (?,?,?,?,?)", params![id, title, now, now, origin])?;
        Ok(id)
    }


    /// Where a conversation came from, or `None` for one that does not exist.
    pub fn session_origin(&self, id: &str) -> Option<String> {
        self.read_session_origin(id).ok().flatten()
    }

    /// [`Store::session_origin`], for a caller that must tell "no such conversation" from a failed read.
    pub fn read_session_origin(&self, id: &str) -> Result<Option<String>> {
        Ok(self.read().query_row("SELECT origin FROM sessions WHERE id=?", [id], |r| r.get(0)).optional()?)
    }


    pub fn session_exists(&self, id: &str) -> bool {
        self.read().query_row("SELECT 1 FROM sessions WHERE id=?", [id], |_| Ok(())).optional().ok().flatten().is_some()
    }


    /// Resolve a full id or unique prefix.
    pub fn resolve_session(&self, prefix: &str) -> Result<String> {
        let db = self.read();
        let mut st = db.prepare("SELECT id FROM sessions WHERE id LIKE ? || '%' ORDER BY updated_at DESC LIMIT 2")?;
        let ids: Vec<String> = st.query_map([prefix], |r| r.get(0))?.collect::<rusqlite::Result<_>>()?;
        match ids.len() {
            0 => Err(anyhow!("no session matching '{prefix}'")),
            1 => Ok(ids[0].clone()),
            _ => Err(anyhow!("session prefix '{prefix}' is ambiguous")),
        }
    }


    /// Mark a conversation active now, as a new message would.
    pub fn touch_session(&self, session_id: &str) -> Result<()> {
        self.db().execute("UPDATE sessions SET updated_at=? WHERE id=?", params![now_ts(), session_id])?;
        Ok(())
    }


    /// Keep a message for a conversation that can't take it yet (a reply is under way there).
    pub(crate) fn queue_message(&self, session_id: &str, msg: &Message) -> Result<()> {
        let key = format!("later_notes:{session_id}");
        let mut waiting = self.queued_messages(&key)?;
        waiting.push(msg.clone());
        self.kv_set(&key, &self.seal_text(&serde_json::to_string(&waiting)?)?)
    }

    fn queued_messages(&self, key: &str) -> Result<Vec<Message>> {
        match self.kv_read(key)? {
            Some(sealed) => Ok(serde_json::from_str(&self.try_open_text(&sealed)?)?),
            None => Ok(vec![]),
        }
    }

    /// What was kept for a conversation, once: the caller adds it there.
    pub(crate) fn take_queued_messages(&self, session_id: &str) -> Vec<Message> {
        let key = format!("later_notes:{session_id}");
        let waiting = self.queued_messages(&key).unwrap_or_default();
        if !waiting.is_empty() && self.kv_delete(&key).is_err() {
            return vec![];
        }
        waiting
    }

    pub(crate) fn has_session(&self, session_id: &str) -> bool {
        self.read().query_row("SELECT 1 FROM sessions WHERE id=?", [session_id], |_| Ok(())).is_ok()
    }

    pub fn append_message(&self, session_id: &str, msg: &Message) -> Result<()> {
        let now = now_ts();
        let db = self.db();
        db.execute("INSERT INTO messages(session_id, json, created_at) VALUES (?,?,?)", params![session_id, self.seal_text(&serde_json::to_string(msg)?)?, now])?;
        db.execute("UPDATE sessions SET updated_at=? WHERE id=?", params![now, session_id])?;
        Ok(())
    }


    /// The transcript of one conversation. A message that is encrypted and cannot be opened is an
    /// error, never a gap: a caller that took the gap for the truth would later write it back.
    pub(crate) fn save_text_answer(&self, id: &str, expected: &[Message], new_question: Option<&str>, answer: &Message) -> Result<()> {
        let mut db = self.db();
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        let mut last = None;
        {
            let mut query = tx.prepare(IN_CONTEXT)?;
            let mut rows = query.query([id])?;
            for message in expected {
                let row = rows.next()?.ok_or_else(|| anyhow!("The conversation changed."))?;
                let text = self.try_open_text(&row.get::<_, String>(1)?)?;
                anyhow::ensure!(&serde_json::from_str::<Message>(&text)? == message, "The conversation changed.");
                last = Some(row.get::<_, i64>(0)?);
            }
            anyhow::ensure!(rows.next()?.is_none(), "The conversation changed.");
        }
        let now = now_ts();
        let saved = self.seal_text(&serde_json::to_string(answer)?)?;
        if let Some(text) = new_question {
            let question = self.seal_text(&serde_json::to_string(&Message::user(text))?)?;
            tx.execute("INSERT INTO messages(session_id,json,created_at) VALUES (?1,?2,?3),(?1,?4,?3)",
                params![id, question, now, saved])?;
        } else {
            let earlier = expected.last().filter(|m| m.role == "assistant").ok_or_else(|| anyhow!("The original answer is missing."))?;
            anyhow::ensure!(answer.text().starts_with(earlier.text()) && answer.text().len() > earlier.text().len(),
                "The continued answer does not match.");
            anyhow::ensure!(tx.execute("UPDATE messages SET json=? WHERE session_id=? AND id=?", params![saved,id,last])? == 1,
                "The original answer is missing.");
        }
        anyhow::ensure!(tx.execute("UPDATE sessions SET updated_at=? WHERE id=?", params![now,id])? == 1, "The conversation is gone.");
        tx.commit()?;
        Ok(())
    }

    /// The messages the model works from: the whole conversation, or in a long one what came after
    /// the part its summary stands for ([`Store::earlier_messages`] has that part).
    pub fn load_messages(&self, session_id: &str) -> Result<Vec<Message>> {
        self.messages_of(IN_CONTEXT, session_id)
    }

    /// The oldest messages of a long conversation. The owner still reads them; the model works from the summary.
    pub fn earlier_messages(&self, session_id: &str) -> Result<Vec<Message>> {
        self.messages_of("SELECT id, json FROM messages WHERE session_id=?1 AND id <= (SELECT CAST(v AS INTEGER) FROM kv WHERE k='summarized:' || ?1) ORDER BY id", session_id)
    }

    fn messages_of(&self, query: &str, session_id: &str) -> Result<Vec<Message>> {
        let db = self.read();
        let mut st = db.prepare(query)?;
        let rows: Vec<String> = st.query_map([session_id], |r| r.get(1))?.collect::<rusqlite::Result<_>>()?;
        let mut messages = Vec::with_capacity(rows.len());
        for stored in &rows {
            let text = self.try_open_text(stored).context("this conversation could not be read, and nothing in it was changed")?;
            // A row this build cannot parse is left out here and kept by `replace_messages`.
            if let Ok(message) = serde_json::from_str(&text) {
                messages.push(message);
            }
        }
        Ok(messages)
    }


    /// The messages written between two moments, both included.
    pub fn messages_between(&self, session_id: &str, from: i64, to: i64) -> Result<Vec<Message>> {
        let db = self.read();
        let mut st = db.prepare("SELECT json FROM messages WHERE session_id=? AND created_at BETWEEN ? AND ? ORDER BY id")?;
        let rows: Vec<String> = st.query_map(params![session_id, from, to], |r| r.get(0))?.collect::<rusqlite::Result<_>>()?;
        Ok(rows.iter().filter_map(|j| serde_json::from_str(&self.open_text(j)).ok()).collect())
    }

    /// Replace what `load_messages` hands out. Only rows that it hands
    /// out are replaced: a row that cannot be opened stops the rewrite before anything is removed,
    /// and a row this build cannot parse stays where it is.
    pub fn replace_messages(&self, session_id: &str, msgs: &[Message]) -> Result<()> {
        self.replace_after_compaction(session_id, msgs, 0)
    }

    /// The number of a conversation's newest message.
    pub fn last_message_id(&self, session_id: &str) -> Result<Option<i64>> {
        Ok(self.read().query_row("SELECT MAX(id) FROM messages WHERE session_id=?", [session_id], |r| r.get(0))?)
    }

    /// After a long conversation was shortened for the model: its first `removed` messages stay, marked as
    /// the part the summary stands for, and `msgs` replace the rest.
    pub(crate) fn replace_after_compaction(&self, session_id: &str, msgs: &[Message], removed: usize) -> Result<()> {
        let sealed = msgs.iter().map(|m| self.seal_text(&serde_json::to_string(m)?)).collect::<Result<Vec<_>>>()?;
        let mut db = self.db();
        let tx = db.transaction()?;
        let stored: Vec<(i64, String)> = {
            let mut st = tx.prepare(IN_CONTEXT)?;
            let rows = st.query_map([session_id], |r| Ok((r.get(0)?, r.get(1)?)))?.collect::<rusqlite::Result<_>>()?;
            rows
        };
        let mut kept = 0usize;
        let mut summarized = 0usize;
        for (id, json) in &stored {
            let text = self.try_open_text(json).context("this conversation was not rewritten, because a stored message could not be read")?;
            if serde_json::from_str::<Message>(&text).is_ok() {
                if summarized < removed {
                    summarized += 1;
                    Self::kv_set_in(&tx, &format!("summarized:{session_id}"), &id.to_string())?;
                    continue;
                }
                tx.execute("DELETE FROM messages WHERE id=?", [id])?;
            } else {
                kept += 1;
            }
        }
        if kept > 0 {
            eprintln!("heron: kept {kept} stored message(s) of conversation {session_id} that this version cannot read");
        }
        answer_context::rebase(&tx, session_id, msgs, removed)?;
        for json in &sealed {
            tx.execute("INSERT INTO messages(session_id, json, created_at) VALUES (?,?,?)", params![session_id, json, now_ts()])?;
        }
        tx.commit()?;
        Ok(())
    }



    /// The most recently changed conversations. Without `include_runs`, the filter is in the query,
    /// so the window holds only conversations the owner or a card started: sessions that a schedule
    /// or an automation made cannot push them out. A team bot's own conversation is never listed:
    /// the team chat holds what it said.
    pub fn list_sessions(&self, limit: usize, include_runs: bool) -> Result<Vec<SessionInfo>> {
        let db = self.read();
        let mut st = db.prepare(
            "SELECT s.id, s.title, s.created_at, s.updated_at, (SELECT COUNT(*) FROM messages m WHERE m.session_id=s.id), s.origin
             FROM sessions s WHERE s.origin <> 'team' AND (?2 = 1 OR s.origin NOT IN ('schedule', 'automation', 'proactive', 'organism')) ORDER BY s.updated_at DESC LIMIT ?1",
        )?;
        let mut v: Vec<SessionInfo> = st
            .query_map(params![limit as i64, include_runs as i64], |r| Ok(SessionInfo { id: r.get(0)?, title: r.get(1)?, created_at: r.get(2)?, updated_at: r.get(3)?, messages: r.get(4)?, origin: r.get(5)? }))?
            .collect::<rusqlite::Result<_>>()?;
        for s in &mut v {
            s.title = self.try_open_text(&s.title)?;
        }
        Ok(v)
    }


    /// The chat list: conversations with messages, archived or not, each with whether it is pinned.
    /// Pinned ones come first, then the most recently changed. All of that is settled before the
    /// limit, so an old pin or an old archived chat is not pushed out by newer ones.
    pub fn chats(&self, limit: usize, include_runs: bool, archived: bool) -> Result<Vec<(SessionInfo, bool)>> {
        let db = self.read();
        let mut st = db.prepare(
            "SELECT id, title, created_at, updated_at, (SELECT COUNT(*) FROM messages m WHERE m.session_id=c.id), origin, pinned FROM (
                 SELECT s.id, s.title, s.created_at, s.updated_at, s.origin, EXISTS (SELECT 1 FROM kv WHERE k = ?4 || s.id) AS pinned
                 FROM sessions s
                 WHERE s.origin <> 'team' AND (?2 = 1 OR s.origin NOT IN ('schedule', 'automation', 'proactive', 'organism'))
                     AND EXISTS (SELECT 1 FROM kv WHERE k = ?5 || s.id) = ?3
                     AND EXISTS (SELECT 1 FROM messages m WHERE m.session_id=s.id)
                 ORDER BY pinned DESC, s.updated_at DESC LIMIT ?1
             ) c ORDER BY pinned DESC, updated_at DESC",
        )?;
        let mut v: Vec<(SessionInfo, bool)> = st
            .query_map(params![limit as i64, include_runs, archived, SessionFlag::Pinned.key(""), SessionFlag::Archived.key("")], |r| {
                Ok((SessionInfo { id: r.get(0)?, title: r.get(1)?, created_at: r.get(2)?, updated_at: r.get(3)?, messages: r.get(4)?, origin: r.get(5)? }, r.get(6)?))
            })?
            .collect::<rusqlite::Result<_>>()?;
        for (s, _) in &mut v {
            s.title = self.try_open_text(&s.title)?;
        }
        Ok(v)
    }


    /// Conversations that came from `origin`, most recently changed first, each with when it last
    /// changed.
    pub fn sessions_by_origin(&self, origin: &str) -> Result<Vec<(String, i64)>> {
        let db = self.read();
        let mut st = db.prepare("SELECT id, updated_at FROM sessions WHERE origin=? ORDER BY updated_at DESC, rowid DESC")?;
        let v = st.query_map([origin], |r| Ok((r.get(0)?, r.get(1)?)))?.collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }


    pub fn set_session_title(&self, id: &str, title: &str) -> Result<()> {
        let mut db = self.db();
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        self.check_private_overwrite(&tx, id, "title")?;
        let stored = self.seal_private_in(&tx, title)?;
        tx.execute("UPDATE sessions SET title=? WHERE id=?", params![stored, id])?;
        tx.commit()?;
        Ok(())
    }


    pub fn session_title(&self, id: &str) -> String {
        let raw: String = self.read().query_row("SELECT title FROM sessions WHERE id=?", [id], |r| r.get(0)).unwrap_or_default();
        self.try_open_text(&raw).unwrap_or_default()
    }


    pub fn set_session_summary(&self, id: &str, summary: &str) -> Result<()> {
        self.set_compacted_summary(id, summary, &answer_context::Mask::default())
    }


    pub fn session_summary(&self, id: &str) -> Option<String> {
        let db = self.read();
        let raw: String = db.query_row("SELECT summary FROM sessions WHERE id=?", [id], |r| r.get(0)).ok()?;
        let summary = self.try_open_text(&raw).ok()?;
        answer_context::mask(&db, id).ok()?.summary_visible(&summary).then_some(summary)
    }


    /// Sessions whose local summary contains `query`. `%` and `_` in the query are matched literally.
    /// The taint flag is the session's own mark.
    pub fn search_session_summaries(&self, query: &str, limit: usize) -> Result<Vec<(String, String, String, bool)>> {
        let needle = query.to_lowercase();
        let db = self.read();
        let mut st = db.prepare(
            "SELECT s.id, s.title, COALESCE(s.summary,''), CASE WHEN k.v='1' THEN 1 ELSE 0 END
             FROM sessions s LEFT JOIN kv k ON k.k = 'tainted:' || s.id
             WHERE COALESCE(s.summary,'') <> ''
             ORDER BY s.updated_at DESC",
        )?;
        let rows = st.query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?, r.get::<_, String>(2)?, r.get::<_, i64>(3)? != 0)))?;
        let mut out = Vec::new();
        for row in rows {
            if out.len() >= limit {
                break;
            }
            let (id, raw_title, raw_summary, tainted) = row?;
            let title = self.try_open_text(&raw_title)?;
            let summary = self.try_open_text(&raw_summary)?;
            if summary.is_empty() {
                continue;
            }
            if !needle.is_empty() && !summary.to_lowercase().contains(&needle) {
                continue;
            }
            if answer_context::mask(&db, &id)?.summary_visible(&summary) {
                out.push((id, title, summary, tainted));
            }
        }
        Ok(out)
    }


    pub fn delete_session(&self, id: &str) -> Result<()> {
        let home = self.directory().map(std::path::Path::to_path_buf);
        // A team's bots have conversations of their own, which end with the team chat.
        for bot in self.team_sessions(id)? {
            self.delete_session(&bot)?;
        }
        {
            let mut db = self.db();
            let tx = db.transaction()?;
            Self::delete_session_in(&tx, id)?;
            tx.commit()?;
        }
        // Tool-output files live beside the database and end with the conversation.
        if let Some(home) = home {
            crate::context_arch::remove_session_outputs(&home, id);
            crate::my_files::forget_session(&home, id);
        }
        Ok(())
    }


    fn team_sessions(&self, chat: &str) -> Result<Vec<String>> {
        let prefix = crate::team::MEMBER_KEY;
        let db = self.read();
        let mut st = db.prepare("SELECT substr(k, ?1 + 1) FROM kv WHERE substr(k, 1, ?1) = ?2 AND v = ?3")?;
        let ids = st.query_map(params![prefix.len() as i64, prefix, chat], |r| r.get(0))?.collect::<rusqlite::Result<_>>()?;
        Ok(ids)
    }


    /// Deletes conversations that last changed before `cutoff_unix` (seconds), except those in
    /// `keep`. Each goes through [`Store::delete_session`], so a deletion cleans up exactly as the
    /// user's own does. Archived ones are not exempt. The number deleted.
    pub fn expire_sessions(&self, cutoff_unix: i64, keep: &std::collections::HashSet<String>) -> Result<usize> {
        let old = self.sessions_older_than(cutoff_unix)?;
        let mut deleted = 0;
        for id in old.iter().filter(|id| !keep.contains(*id)) {
            self.delete_session(id)?;
            deleted += 1;
        }
        Ok(deleted)
    }


    /// Ids of conversations that last changed before `cutoff_unix` (seconds). A team bot's own
    /// conversation is left out: it goes when the team chat does.
    pub fn sessions_older_than(&self, cutoff_unix: i64) -> Result<Vec<String>> {
        let db = self.read();
        let mut st = db.prepare("SELECT id FROM sessions WHERE updated_at < ? AND origin <> 'team'")?;
        let ids = st.query_map([cutoff_unix], |r| r.get(0))?.collect::<rusqlite::Result<_>>()?;
        Ok(ids)
    }


    /// Conversations with a request waiting for an answer, or approved and being carried out.
    pub fn sessions_with_open_approvals(&self) -> Result<std::collections::HashSet<String>> {
        let db = self.read();
        let mut st = db.prepare("SELECT DISTINCT session_id FROM approvals WHERE status IN ('new', 'running')")?;
        let ids = st.query_map([], |r| r.get(0))?.collect::<rusqlite::Result<_>>()?;
        Ok(ids)
    }


    /// Turns a conversation's pin or archive mark on or off. Kept in `kv`, so it needs no new column.
    pub fn set_session_flag(&self, id: &str, flag: SessionFlag, on: bool) -> Result<()> {
        if on { self.kv_set(&flag.key(id), "1") } else { self.kv_delete(&flag.key(id)) }
    }


    /// Every conversation id that has `flag` on.
    pub fn sessions_with_flag(&self, flag: SessionFlag) -> Result<std::collections::HashSet<String>> {
        let prefix = flag.key("");
        let db = self.read();
        let mut st = db.prepare("SELECT k FROM kv WHERE substr(k, 1, ?) = ?")?;
        let keys = st.query_map(params![prefix.len() as i64, prefix], |r| r.get::<_, String>(0))?.collect::<rusqlite::Result<Vec<_>>>()?;
        Ok(keys.into_iter().map(|k| k[prefix.len()..].to_string()).collect())
    }


    /// The conversation the user last said something in (empty ones, opened and closed, do not count).
    pub fn last_conversation(&self) -> Option<String> {
        self.read().query_row("SELECT s.id FROM sessions s WHERE s.origin <> 'team' AND EXISTS (SELECT 1 FROM messages m WHERE m.session_id=s.id) ORDER BY s.updated_at DESC LIMIT 1", [], |r| r.get(0)).ok()
    }
}

//! Key-value settings, channel ceilings, usage, and conversation grants.

use super::*;


impl Store {

    // ---------- token usage ----------

    /// Add one model call to the record for that day and model.
    pub fn record_usage(&self, day: &str, model: &str, prompt: u64, completion: u64) -> Result<()> {
        self.db().execute(
            "INSERT INTO usage(day, model, prompt, completion, calls) VALUES (?1,?2,?3,?4,1)
             ON CONFLICT(day, model) DO UPDATE SET prompt=prompt+?3, completion=completion+?4, calls=calls+1",
            params![day, model, prompt as i64, completion as i64],
        )?;
        Ok(())
    }


    /// Total tokens per day from `since` (YYYY-MM-DD) on, oldest first.
    pub fn usage_per_day(&self, since: &str) -> Result<Vec<(String, u64)>> {
        let db = self.read();
        let mut st = db.prepare("SELECT day, SUM(prompt + completion) FROM usage WHERE day>=? GROUP BY day ORDER BY day")?;
        let v = st.query_map([since], |r| Ok((r.get::<_, String>(0)?, r.get::<_, i64>(1)? as u64)))?.collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }


    /// Per model from `since` on: (model, tokens in, tokens out, calls), heaviest first.
    pub fn usage_per_model(&self, since: &str) -> Result<Vec<(String, u64, u64, u64)>> {
        let db = self.read();
        let mut st = db.prepare("SELECT model, SUM(prompt), SUM(completion), SUM(calls) FROM usage WHERE day>=? GROUP BY model ORDER BY SUM(prompt + completion) DESC")?;
        let v = st.query_map([since], |r| Ok((r.get::<_, String>(0)?, r.get::<_, i64>(1)? as u64, r.get::<_, i64>(2)? as u64, r.get::<_, i64>(3)? as u64)))?.collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }


    // ---------- spending ----------

    /// Add one paid model call for that day and bot. None: its price is not known.
    pub fn record_spending(&self, day: &str, bot: &str, micros: Option<u64>) -> Result<()> {
        self.db().execute(
            "INSERT INTO spending(day, bot, micros, unpriced) VALUES (?1,?2,?3,?4)
             ON CONFLICT(day, bot) DO UPDATE SET micros=micros+?3, unpriced=unpriced+?4",
            params![day, bot, micros.unwrap_or(0) as i64, micros.is_none() as i64],
        )?;
        Ok(())
    }


    /// Dollars spent from `since` (YYYY-MM-DD) on, by one bot or by all.
    pub fn spent(&self, since: &str, bot: Option<&str>) -> Result<f64> {
        let micros: i64 = self.read().query_row("SELECT COALESCE(SUM(micros), 0) FROM spending WHERE day>=?1 AND (?2 IS NULL OR bot=?2)", params![since, bot], |r| r.get(0))?;
        Ok(micros as f64 / 1e6)
    }

    pub(crate) fn spending_total(&self, since: &str) -> Result<(f64, u64)> {
        let (micros, unpriced): (i64, i64) = self.read().query_row(
            "SELECT COALESCE(SUM(micros), 0), COALESCE(SUM(unpriced), 0) FROM spending WHERE day>=?1",
            [since],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )?;
        Ok((micros as f64 / 1e6, u64::try_from(unpriced)?))
    }


    /// Per bot from `since` on: (bot, dollars, calls without a price), most expensive first.
    pub fn spending_by_bot(&self, since: &str) -> Result<Vec<(String, f64, u64)>> {
        let db = self.read();
        let mut st = db.prepare("SELECT bot, SUM(micros), SUM(unpriced) FROM spending WHERE day>=? GROUP BY bot ORDER BY SUM(micros) DESC, bot")?;
        let v = st.query_map([since], |r| Ok((r.get::<_, String>(0)?, r.get::<_, i64>(1)? as f64 / 1e6, r.get::<_, i64>(2)? as u64)))?.collect::<rusqlite::Result<_>>()?;
        Ok(v)
    }


    // ---------- kv ----------

    pub fn kv_get(&self, k: &str) -> Option<String> {
        self.read().query_row("SELECT v FROM kv WHERE k=?", [k], |r| r.get(0)).ok()
    }


    /// [`Store::kv_get`], where a database that cannot be read is an error, not "no value".
    pub fn kv_read(&self, k: &str) -> Result<Option<String>> {
        Ok(self.read().query_row("SELECT v FROM kv WHERE k=?", [k], |r| r.get(0)).optional()?)
    }


    pub fn kv_set(&self, k: &str, v: &str) -> Result<()> {
        Self::kv_set_in(&self.db(), k, v)
    }


    pub(crate) fn kv_set_in(db: &Connection, k: &str, v: &str) -> Result<()> {
        #[cfg(test)]
        crate::backup_file::tests::has_a_place(k);
        db.execute("INSERT INTO kv(k,v) VALUES (?,?) ON CONFLICT(k) DO UPDATE SET v=excluded.v", params![k, v])?;
        Ok(())
    }


    /// The stored ceiling for `channel`, if one was saved. Missing means the caller uses ask.
    pub fn channel_ceiling(&self, channel: &str) -> Result<Option<String>> {
        Ok(self.read().query_row("SELECT ceiling FROM channel_settings WHERE channel=?", [channel], |r| r.get(0)).optional()?)
    }


    pub fn set_channel_ceiling(&self, channel: &str, ceiling: &str) -> Result<()> {
        self.db().execute(
            "INSERT INTO channel_settings(channel, ceiling) VALUES (?,?) ON CONFLICT(channel) DO UPDATE SET ceiling=excluded.ceiling",
            params![channel, ceiling],
        )?;
        Ok(())
    }


    /// Remove `k`, so it reads as no value at all.
    /// Every `(key, value)` whose key starts with `prefix`.
    pub fn kv_with_prefix(&self, prefix: &str) -> Result<Vec<(String, String)>> {
        let db = self.read();
        let mut st = db.prepare("SELECT k, v FROM kv WHERE substr(k, 1, length(?1)) = ?1 ORDER BY k")?;
        let rows = st.query_map([prefix], |r| Ok((r.get(0)?, r.get(1)?)))?.collect::<rusqlite::Result<Vec<_>>>()?;
        Ok(rows)
    }


    pub fn kv_delete(&self, k: &str) -> Result<()> {
        self.db().execute("DELETE FROM kv WHERE k=?", [k])?;
        Ok(())
    }


    /// Conversation grants, as `(session id, rule)`. A damaged entry is skipped so the rest still show.
    pub fn session_grants(&self) -> Result<Vec<(String, String)>> {
        let db = self.read();
        let mut st = db.prepare("SELECT k, v FROM kv WHERE substr(k, 1, 7) = 'grants:' ORDER BY k")?;
        let rows = st
            .query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)))?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        let mut out = Vec::new();
        for (key, value) in rows {
            let Some(session_id) = key.strip_prefix("grants:") else { continue };
            if !session_grant_id_ok(session_id) {
                continue;
            }
            let Ok(rules) = serde_json::from_str::<Vec<String>>(&value) else { continue };
            for rule in rules {
                if grant_rule_ok(&rule) {
                    out.push((session_id.to_string(), rule));
                }
            }
        }
        Ok(out)
    }


    /// Drop one conversation grant. False when that conversation does not have it.
    pub fn revoke_session_grant(&self, session_id: &str, rule: &str) -> Result<bool> {
        if !session_grant_id_ok(session_id) || !grant_rule_ok(rule) {
            anyhow::bail!("That conversation permission could not be read.");
        }
        let key = format!("grants:{session_id}");
        let Some(raw) = self.kv_read(&key)? else { return Ok(false) };
        let Ok(mut rules) = serde_json::from_str::<Vec<String>>(&raw) else { return Ok(false) };
        let before = rules.len();
        rules.retain(|existing| existing != rule);
        if rules.len() == before {
            return Ok(false);
        }
        if rules.is_empty() {
            self.kv_delete(&key)?;
        } else {
            self.kv_set(&key, &serde_json::to_string(&rules)?)?;
        }
        Ok(true)
    }


    /// Read a value and write what `change` makes of it, holding the database's write lock from the
    /// read to the write, so another program on the same database cannot write in between. Returns
    /// what was written.
    /// Set `k` to `new` only while it is still `old`. False when it was not.
    pub fn kv_replace(&self, k: &str, old: &str, new: &str) -> Result<bool> {
        Ok(self.db().execute("UPDATE kv SET v=? WHERE k=? AND v=?", params![new, k, old])? > 0)
    }


    pub fn kv_update(&self, k: &str, change: impl FnOnce(Option<String>) -> String) -> Result<String> {
        self.try_kv_update(k, |old| Ok(change(old)))
    }

    /// [`Store::kv_update`] together with a new value for `beside`: both are saved, or neither is.
    pub(crate) fn kv_update_beside(&self, k: &str, change: impl FnOnce(Option<String>) -> String, (beside, value): (&str, &str)) -> Result<()> {
        #[cfg(test)]
        crate::backup_file::tests::has_a_place(k);
        let mut db = self.db();
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        let old: Option<String> = tx.query_row("SELECT v FROM kv WHERE k=?", [k], |r| r.get(0)).optional()?;
        Self::kv_set_in(&tx, k, &change(old))?;
        Self::kv_set_in(&tx, beside, value)?;
        tx.commit()?;
        Ok(())
    }

    pub(crate) fn try_kv_update(&self, k: &str, change: impl FnOnce(Option<String>) -> Result<String>) -> Result<String> {
        self.try_kv_update_in(k, |_, old| change(old))
    }

    pub(crate) fn try_kv_update_in(&self, k: &str, change: impl FnOnce(&Connection, Option<String>) -> Result<String>) -> Result<String> {
        #[cfg(test)]
        crate::backup_file::tests::has_a_place(k);
        let mut db = self.db();
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        let old: Option<String> = tx.query_row("SELECT v FROM kv WHERE k=?", [k], |r| r.get(0)).optional()?;
        let new = change(&tx, old)?;
        tx.execute("INSERT INTO kv(k,v) VALUES (?,?) ON CONFLICT(k) DO UPDATE SET v=excluded.v", params![k, new])?;
        tx.commit()?;
        Ok(new)
    }


    /// [`Store::try_kv_update`] for values that change together. `change` gets the old values in the
    /// order of `keys` and answers with the new ones. It must not use the store: the write lock is held.
    pub(crate) fn try_kv_update_all<const N: usize>(&self, keys: [&str; N], change: impl FnOnce([Option<String>; N]) -> Result<[String; N]>) -> Result<()> {
        let mut db = self.db();
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        let mut old = [const { None }; N];
        for (value, key) in old.iter_mut().zip(keys) {
            *value = tx.query_row("SELECT v FROM kv WHERE k=?", [key], |r| r.get(0)).optional()?;
        }
        for (key, value) in keys.iter().zip(change(old)?) {
            Self::kv_set_in(&tx, key, &value)?;
        }
        tx.commit()?;
        Ok(())
    }


    /// Apply related state changes atomically so recovery cannot observe a
    /// partially updated ownership or revocation state.
    pub fn kv_set_many(&self, values: &[(&str, &str)]) -> Result<()> {
        let mut db = self.db();
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        for (key, value) in values {
            #[cfg(test)]
            crate::backup_file::tests::has_a_place(key);
            tx.execute(
                "INSERT INTO kv(k,v) VALUES (?,?) ON CONFLICT(k) DO UPDATE SET v=excluded.v",
                params![key, value],
            )?;
        }
        tx.commit()?;
        Ok(())
    }
}

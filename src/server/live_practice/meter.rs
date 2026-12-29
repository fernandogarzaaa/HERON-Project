use super::{Config, MODEL};
use crate::spending::{self, HERON};
use crate::store::Store;
use anyhow::{ensure, Result};
use chrono::Local;
use rusqlite::params;

pub(super) const RATE: i64 = 50_000;
pub(super) const HOLD: i64 = 30_000;
pub(super) const MAX_BILLABLE_MS: u64 = HOLD as u64 * 60_000 / RATE as u64;
const PROVIDER: &str = "api.openai.com";
const PENDING: &str = "WHERE id=?1 AND ts=?2 AND bot_id=?3 AND provider=?4 AND model=?5 AND status='unpriced'
    AND input_tokens=0 AND output_tokens=0 AND estimated_cost_usd=?6";

pub(super) struct Reservation {
    _active: tokio::sync::OwnedMutexGuard<()>,
    bot: String,
    day: String,
    id: i64,
    ts: i64,
}

fn today() -> String {
    crate::usage::day_key(Local::now().date_naive())
}

pub(super) fn billing_bot(cfg: &Config) -> String {
    if cfg.llm.account.is_empty() { HERON.into() } else { format!("account:{}", cfg.llm.account) }
}

fn known_costs(store: &Store, bot: &str, day: &str, reserved: u64) -> Result<bool> {
    if store.spending_total(day)?.1 != reserved {
        return Ok(false);
    }
    let limits = spending::limits(store)?;
    let month = format!("{}-01", &day[..7]);
    if limits.month.is_some() && store.spending_total(&month)?.1 != reserved {
        return Ok(false);
    }
    if limits.bots.contains_key(bot) {
        let totals = store.spending_by_bot(&month)?;
        let unpriced = totals.iter().find(|(id, _, _)| id == bot).map_or(0, |row| row.2);
        if unpriced != reserved {
            return Ok(false);
        }
    }
    Ok(true)
}

fn allowed(store: &Store, bot: &str, reserved: u64) -> Result<bool> {
    let extra = if reserved == 0 { dollars(HOLD) } else { 0.0 };
    if !known_costs(store, bot, &today(), reserved)?
        || spending::too_much(store, &[(bot.into(), extra)])?.is_some()
    {
        return Ok(false);
    }
    let report = crate::spend_guardrails::report(store)?;
    if report.utc.unpriced_calls != reserved {
        return Ok(false);
    }
    Ok(report.caps.iter().filter(|c| c.scope == "global" || (c.scope == "bot" && c.id == bot)).all(|c| {
        c.unpriced_calls <= reserved
            && c.usd_cap.is_none_or(|limit| c.usd + extra <= limit)
            && c.token_cap.is_none_or(|limit| c.tokens < limit)
    }))
}

fn dollars(micros: i64) -> f64 {
    micros as f64 / 1_000_000.0
}

pub(super) fn preflight(store: &Store, bot: &str) -> bool {
    allowed(store, bot, 0).unwrap_or(false)
}

impl Reservation {
    pub(super) fn reserve(store: &Store, bot: &str) -> Result<Self> {
        let active = store.unpriced_activity.clone().try_lock_owned()?;
        ensure!(allowed(store, bot, 0)?, "No room for the voice reservation");
        let day = today();
        let ts = crate::util::now_ts();
        let id = store.with_conn(|db| {
            let tx = db.transaction()?;
            tx.execute(
                "INSERT INTO spending(day,bot,micros,unpriced) VALUES (?1,?2,?3,1)
                 ON CONFLICT(day,bot) DO UPDATE SET micros=micros+?3,unpriced=unpriced+1",
                params![day, bot, HOLD],
            )?;
            tx.execute(
                "INSERT INTO spend_events(bot_id,provider,model,input_tokens,output_tokens,estimated_cost_usd,status,ts)
                 VALUES (?1,?2,?3,0,0,?4,'unpriced',?5)",
                params![bot, PROVIDER, MODEL, dollars(HOLD), ts],
            )?;
            let id = tx.last_insert_rowid();
            tx.commit()?;
            Ok(id)
        })?;
        let hold = Self { _active: active, bot: bot.into(), day, id, ts };
        if !hold.current(store) {
            hold.settle(store, None)?;
            anyhow::bail!("Spending changed before starting");
        }
        Ok(hold)
    }

    pub(super) fn current(&self, store: &Store) -> bool {
        if self.day != today() || !allowed(store, &self.bot, 1).unwrap_or(false) {
            return false;
        }
        store.with_conn(|db| {
            let sql = format!("SELECT EXISTS(SELECT 1 FROM spend_events {PENDING})
                AND EXISTS(SELECT 1 FROM spending WHERE bot=?3 AND day=?7 AND micros>=?8 AND unpriced=1)");
            let present: bool = db.query_row(&sql,
                params![self.id, self.ts, self.bot, PROVIDER, MODEL, dollars(HOLD), self.day, HOLD],
                |row| row.get(0))?;
            Ok(present)
        }).unwrap_or(false)
    }

    pub(super) fn settle(self, store: &Store, milliseconds: Option<u64>) -> Result<i64> {
        let micros = match milliseconds {
            Some(ms) => {
                ensure!(ms <= MAX_BILLABLE_MS, "Unexpected voice duration");
                (ms.max(15_000) * RATE as u64).div_ceil(60_000) as i64
            }
            None => 0,
        };
        store.with_conn(|db| {
            let tx = db.transaction()?;
            let changed = if let Some(ms) = milliseconds {
                tx.execute(
                    "INSERT INTO kv(k,v) VALUES ('live_practice_audio_ms',?1)
                     ON CONFLICT(k) DO UPDATE SET v=CAST(CAST(v AS INTEGER)+?1 AS TEXT)",
                    [ms.to_string()],
                )?;
                tx.execute(
                    &format!("UPDATE spend_events SET estimated_cost_usd=?7,status='ok' {PENDING}"),
                    params![self.id, self.ts, self.bot, PROVIDER, MODEL, dollars(HOLD), dollars(micros)],
                )?
            } else {
                tx.execute(
                    &format!("DELETE FROM spend_events {PENDING}"),
                    params![self.id, self.ts, self.bot, PROVIDER, MODEL, dollars(HOLD)],
                )?
            };
            ensure!(changed == 1, "Missing live audio reservation");
            let changed = tx.execute(
                "UPDATE spending SET micros=micros-?3+?4,unpriced=unpriced-1
                 WHERE day=?1 AND bot=?2 AND micros>=?3 AND unpriced>0",
                params![self.day, self.bot, HOLD, micros],
            )?;
            ensure!(changed == 1, "Missing live audio spending");
            tx.commit()?;
            Ok(micros)
        })
    }
}

#[test]
fn unresolved_costs_follow_the_active_month_and_account_caps() {
    let store = Store::in_memory().unwrap();
    store.record_spending("2026-03-01", "account:work", None).unwrap();
    let known = |bot| known_costs(&store, bot, "2026-03-02", 0).unwrap();
    assert!(known("account:work"));
    let mut caps = spending::Change::default();
    caps.bots.insert("account:work".into(), Some(1.0));
    spending::change(&store, caps).unwrap();
    assert!(!known("account:work"));
    assert!(known(HERON));
    spending::change(&store, spending::Change { month: Some(Some(1.0)), ..Default::default() }).unwrap();
    assert!(!known(HERON));
    assert!(known_costs(&store, "account:work", "2026-04-01", 0).unwrap());
}

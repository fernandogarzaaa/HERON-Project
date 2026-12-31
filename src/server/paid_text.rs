use crate::config::Config;
use crate::llm::Usage;
use crate::spend_guardrails::{self, GuardrailConfig, SoftCap, TokenPrice};
use crate::spending::{self, Price, HERON};
use crate::store::Store;
use anyhow::{ensure, Result};
use rusqlite::{params, OptionalExtension, Transaction};
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::time::Duration;

pub(super) async fn client(timeout: u64) -> Result<reqwest::Client> {
    let client = crate::http_client::LazyClient::new(move || reqwest::Client::builder()
        .http1_only().redirect(reqwest::redirect::Policy::none())
        .connect_timeout(Duration::from_secs(15)).timeout(Duration::from_secs(timeout)).build());
    Ok(client.get().await?.clone())
}

pub(super) fn record(store: &Store, request: &reqwest::Request, session_id: &str) {
    let bytes = request.body().and_then(reqwest::Body::as_bytes).map_or(0, |b| b.len() as i64);
    crate::egress::record(store, crate::egress::Note {
        host: request.url().host_str().unwrap_or_default(), surface: "model", agent: "", session_id,
        bytes, allowed: true, approval_id: "",
    });
}

fn same_model(provider: &str, model: &str, actual: &str) -> bool {
    if actual == model { return true; }
    if provider != "http:api.openai.com" { return false; }
    let Some(date) = actual.strip_prefix(model).and_then(|tail| tail.strip_prefix('-')) else { return false };
    date.len() == 10 && chrono::NaiveDate::parse_from_str(date, "%Y-%m-%d").is_ok()
}

pub(super) fn check_reply_model(store: &Store, provider: &str, model: &str, reported: Option<&str>) -> Result<()> {
    let actual = reported.unwrap_or_default();
    if same_model(provider, model, actual) {
        return Ok(());
    }
    spending::routes::observe(store, provider, model, actual)?;
    anyhow::bail!("The provider did not confirm the approved model. The estimate stays reserved. Check Usage and the provider bill.")
}

#[derive(Clone, PartialEq)]
struct Trial {
    bot: String,
    transport: String,
}

#[derive(Clone, Serialize, Deserialize, PartialEq)]
pub(super) struct Quote {
    model: String,
    provider: String,
    price: Price,
    percent: u64,
    reserved: Usage,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    daily: Option<TokenPrice>,
    #[serde(skip)]
    trial: Option<Trial>,
}

impl Quote {
    pub(super) fn new(store: &Store, cfg: &Config, provider: &str, percent: u64, reserved: Usage) -> Result<Self> {
        let model = cfg.llm.model.clone();
        let price = spending::price(store, &model)?.ok_or_else(|| anyhow::anyhow!("Enter this model’s price in Usage first."))?;
        ensure!(price.input > 0.0 && price.output > 0.0 && (1..=100).contains(&percent),
            "A current paid model rate is required.");
        let daily = spend_guardrails::daily_override(store, provider, &model)?;
        Ok(Self { model, provider: provider.into(), price, percent, reserved, daily, trial: None })
    }

    pub(super) fn comparison(store: &Store, cfg: &Config, bot: String, transport: String, reserved: Usage) -> Result<Self> {
        let model = cfg.llm.model.clone();
        let provider = spending::routes::provider(cfg);
        let price = spending::comparison_price(store, cfg)?;
        let daily = spend_guardrails::daily_override(store, &provider, &model)?;
        Ok(Self { model, provider, price, percent: 100, reserved, daily, trial: Some(Trial { bot, transport }) })
    }

    fn bot(&self) -> &str {
        self.trial.as_ref().map_or(HERON, |trial| trial.bot.as_str())
    }

    fn micros(&self, usage: &Usage) -> u64 {
        self.price.micros(usage).saturating_mul(self.percent).div_ceil(100)
    }

    pub(super) fn usd(&self, usage: &Usage) -> f64 {
        self.micros(usage) as f64 / 1e6
    }

    fn daily_usd(&self, usage: &Usage) -> f64 {
        if let Some(rate) = &self.daily {
            (usage.prompt_tokens as f64 * rate.input + usage.completion_tokens as f64 * rate.output) / 1e6
        } else {
            self.usd(usage)
        }
    }

    fn hold_micros(&self) -> u64 {
        let mut micros = self.micros(&self.reserved);
        if self.trial.is_some() {
            let input = self.reserved.prompt_tokens;
            for (read, write) in [(input, 0), (0, input)] {
                let usage = Usage {
                    prompt_tokens: input,
                    completion_tokens: self.reserved.completion_tokens,
                    cache_read_tokens: read,
                    cache_creation_tokens: write,
                };
                micros = micros.max(self.micros(&usage));
            }
        }
        if let Some(rate) = &self.daily {
            let daily = self.reserved.prompt_tokens as f64 * rate.input + self.reserved.completion_tokens as f64 * rate.output;
            return micros.max(daily.ceil() as u64);
        }
        micros
    }

    pub(super) fn hold_usd(&self) -> f64 {
        self.hold_micros() as f64 / 1e6
    }

    pub(super) fn check(&self, store: &Store, cfg: &Config) -> Result<()> {
        crate::risk_notice::check(store)?;
        let (destination, _) = spending::routes::describe(store, &self.provider, &self.model)?;
        ensure!(same_model(&self.provider, &self.model, &destination),
            "The provider last reported a different model. Check the selected model in Usage before sending.");
        ensure!(cfg.llm.account.is_empty() && cfg.llm.model == self.model && spending::routes::provider(cfg) == self.provider
            && spend_guardrails::daily_override(store, &self.provider, &self.model)? == self.daily
            && spending::price(store, &self.model)?.as_ref() == Some(&self.price),
            "The model or its price changed. Review it again.");
        spending::before(store, &self.model)?;
        check_budget(store, cfg, &[(self, 1)])
    }

    fn is_billable_trial(&self) -> bool {
        self.trial.is_some() && spend_guardrails::bills_dollars(&self.provider, &self.model)
    }

    fn pending_status(&self) -> &'static str {
        if self.is_billable_trial() { "unpriced" } else { "provider_pending" }
    }

    pub(super) fn reserve(&self, tx: &Transaction<'_>, cfg: &Config) -> Result<Hold> {
        crate::risk_notice::check_in(tx)?;
        let (reported, to) = spending::routes::quoted(tx, &self.provider, &self.model)?;
        let approved = match &self.trial {
            Some(trial) => to == trial.transport || (reported.is_none() && to == self.model),
            None => same_model(&self.provider, &self.model, &to),
        };
        ensure!(approved, "The provider reported a different model. Review the estimate again.");
        let (day, ts) = allowance(tx, cfg, &[(self, 1)])?;
        let reserved = &self.reserved;
        let input = i64::try_from(reserved.prompt_tokens)?;
        let output = i64::try_from(reserved.completion_tokens)?;
        tx.execute("INSERT INTO spending(day,bot,micros,unpriced) VALUES (?1,?2,?3,?4)
            ON CONFLICT(day,bot) DO UPDATE SET micros=micros+?3,unpriced=unpriced+?4",
            params![day, self.bot(), i64::try_from(self.hold_micros())?, self.is_billable_trial()])?;
        tx.execute("INSERT INTO usage(day,model,prompt,completion,calls) VALUES (?1,?2,?3,?4,1)
            ON CONFLICT(day,model) DO UPDATE SET prompt=prompt+?3, completion=completion+?4, calls=calls+1",
            params![day, self.model, input, output])?;
        tx.execute("INSERT INTO spend_events(bot_id,provider,model,input_tokens,output_tokens,estimated_cost_usd,status,ts)
            VALUES (?1,?2,?3,?4,?5,?6,?7,?8)",
            params![self.bot(), self.provider, self.model, input, output, self.hold_usd(), self.pending_status(), ts])?;
        Ok(Hold { event: tx.last_insert_rowid(), day, ts: Some(ts), quote: self.clone() })
    }
}

#[derive(Default)]
struct Need {
    micros: u64,
    tokens: u64,
    check_dollars: bool,
}

impl Need {
    fn add(&mut self, quote: &Quote, count: u64, check_dollars: bool) {
        self.check_dollars |= check_dollars;
        self.micros = self.micros.saturating_add(quote.hold_micros().saturating_mul(count));
        let tokens = quote.reserved.prompt_tokens.saturating_add(quote.reserved.completion_tokens);
        self.tokens = self.tokens.saturating_add(tokens.saturating_mul(count));
    }

    fn dollars(&self, tx: &Transaction<'_>, from: &str, bot: Option<&str>, limit: Option<f64>) -> Result<()> {
        if let Some(limit) = limit.filter(|_| self.check_dollars) {
            let (spent, unknown): (i64, i64) = tx.query_row(
                "SELECT COALESCE(SUM(micros),0), COALESCE(SUM(unpriced),0) FROM spending
                 WHERE day>=?1 AND (?2 IS NULL OR bot=?2)", params![from, bot], |row| Ok((row.get(0)?, row.get(1)?)))?;
            ensure!(unknown == 0 && spent >= 0 && (spent as f64) < limit * 1e6
                && spent as f64 + self.micros as f64 <= limit * 1e6,
                "Check your spending limit and any unpriced requests before continuing.");
        }
        Ok(())
    }

    fn daily(&self, tx: &Transaction<'_>, start: i64, bot: Option<&str>, cap: &SoftCap) -> Result<()> {
        let usd = cap.usd.filter(|_| self.check_dollars);
        if usd.is_none() && cap.tokens.is_none() {
            return Ok(());
        }
        let (spent, tokens, unknown): (f64, i64, i64) = tx.query_row(
            "SELECT COALESCE(SUM(estimated_cost_usd),0), COALESCE(SUM(input_tokens+output_tokens),0),
                    COUNT(CASE WHEN status='unpriced' THEN 1 END)
             FROM spend_events WHERE ts>=?1 AND ts<?2 AND (?3 IS NULL OR bot_id=?3)",
            params![start, start + 86_400, bot], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)))?;
        if let Some(limit) = usd {
            ensure!(unknown == 0 && spent >= 0.0 && spent < limit && spent + self.micros as f64 / 1e6 <= limit,
                "Check the daily spending cap and any unpriced requests.");
        }
        if let Some(limit) = cap.tokens {
            ensure!(limit.saturating_sub(u64::try_from(tokens)?) >= self.tokens, "There is no room under the daily token cap.");
        }
        Ok(())
    }
}

pub(super) fn check_budget(store: &Store, cfg: &Config, requests: &[(&Quote, u64)]) -> Result<()> {
    store.with_conn(|db| {
        allowance(&db.transaction()?, cfg, requests)?;
        Ok(())
    })
}

fn allowance(tx: &Transaction<'_>, cfg: &Config, requests: &[(&Quote, u64)]) -> Result<(String, i64)> {
    let now = chrono::Local::now();
    let day = crate::usage::day_key(now.date_naive());
    let month = format!("{}-01", &day[..7]);
    let utc = now.timestamp().div_euclid(86_400) * 86_400;
    let raw = |key: &str| tx.query_row("SELECT COALESCE((SELECT v FROM kv WHERE k=?1),'{}')", [key], |row| row.get::<_, String>(0));
    let limits: spending::Limits = serde_json::from_str(&raw("spending_limits")?)?;
    let daily: GuardrailConfig = serde_json::from_str(&raw(spend_guardrails::CONFIG)?)?;
    let mut total = Need::default();
    let mut bots = BTreeMap::<&str, Need>::new();
    for &(quote, count) in requests {
        if count > 0 {
            let check_dollars = quote.trial.is_none() || quote.is_billable_trial();
            if check_dollars {
                let model = quote.model.trim();
                let key = if quote.trial.is_some() { spending::routes::expected(&quote.provider, model) } else { model };
                let prices: BTreeMap<String, Price> = serde_json::from_str(&raw(spending::PRICES)?)?;
                let overrides: BTreeMap<String, TokenPrice> = serde_json::from_str(&raw(spend_guardrails::PRICES)?)?;
                let price = prices.get(key).cloned().or_else(|| spending::published_price(key));
                ensure!(price.as_ref() == Some(&quote.price) && overrides.get(model) == quote.daily.as_ref(),
                    "Prices changed. Preview a fresh estimate.");
            }
            total.add(quote, count, check_dollars);
            bots.entry(quote.bot()).or_default().add(quote, count, check_dollars);
        }
    }
    total.dollars(tx, &day, None, limits.day)?;
    total.dollars(tx, &month, None, limits.month)?;
    total.daily(tx, utc, None, &daily.global)?;
    for (bot, need) in bots {
        need.dollars(tx, &month, Some(bot), limits.bots.get(bot).copied())?;
        if let Some(cap) = daily.bots.get(bot) {
            need.daily(tx, utc, Some(bot), cap)?;
        }
    }
    for (from, limit) in [(&day, cfg.agent.daily_token_limit), (&month, cfg.agent.monthly_token_limit)] {
        if limit > 0 {
            let used: i64 = tx.query_row("SELECT COALESCE(SUM(prompt+completion),0) FROM usage WHERE day>=?1",
                [from], |row| row.get(0))?;
            ensure!(limit.saturating_sub(u64::try_from(used)?) >= total.tokens,
                "There is no longer enough room under your token limit.");
        }
    }
    Ok((day, now.timestamp()))
}

#[derive(Serialize, Deserialize)]
pub(super) struct Hold {
    event: i64,
    day: String,
    #[serde(default)]
    ts: Option<i64>,
    quote: Quote,
}

impl Hold {
    pub(super) fn settle(&self, tx: &Transaction<'_>, usage: &Usage) -> Result<f64> {
        let q = &self.quote;
        let input = i64::try_from(usage.prompt_tokens)?;
        let output = i64::try_from(usage.completion_tokens)?;
        let reserved = &q.reserved;
        let before_input = i64::try_from(reserved.prompt_tokens)?;
        let before_output = i64::try_from(reserved.completion_tokens)?;
        let updated = tx.execute("UPDATE spend_events SET input_tokens=?1,output_tokens=?2,estimated_cost_usd=?3,status='ok'
            WHERE id=?4 AND model=?5 AND provider=?6 AND bot_id=?7 AND status=?8 AND (?9 IS NULL OR ts=?9)
            AND input_tokens=?10 AND output_tokens=?11",
            params![input, output, q.daily_usd(usage), self.event, q.model, q.provider, q.bot(), q.pending_status(), self.ts,
                before_input, before_output])?;
        ensure!(updated == 1, "The spending reservation changed. Check Usage.");
        let spending = tx.execute("UPDATE spending SET micros=micros-?1+?2, unpriced=unpriced-?5
            WHERE day=?3 AND bot=?4 AND micros>=?1 AND unpriced>=?5",
            params![i64::try_from(q.hold_micros())?, i64::try_from(q.micros(usage))?, self.day, q.bot(), q.is_billable_trial()])?;
        let tokens = tx.execute("UPDATE usage SET prompt=prompt-?1+?2,completion=completion-?3+?4
            WHERE day=?5 AND model=?6 AND prompt>=?1 AND completion>=?3",
            params![before_input, input, before_output, output, self.day, q.model])?;
        ensure!(spending == 1 && tokens == 1, "Usage changed during processing. Check the provider bill.");
        Ok(q.usd(usage))
    }

    pub(super) fn event(&self) -> i64 {
        self.event
    }

    /// Give the estimate back, or keep it as the cost.
    pub(super) fn resolve(&self, tx: &Transaction<'_>, charged: bool) -> Result<()> {
        resolve(tx, self.event, self.ts, Some(&self.day), charged)
    }
}

/// End a reservation whose real cost nobody reported: keep the estimate as its cost, or give it back.
pub(super) fn resolve(tx: &Transaction<'_>, event: i64, at: Option<i64>, day: Option<&str>, charged: bool) -> Result<()> {
    let (bot, model, input, output, usd, status, ts) = tx.query_row(
        "SELECT bot_id,model,input_tokens,output_tokens,estimated_cost_usd,status,ts FROM spend_events
         WHERE id=?1 AND (?2 IS NULL OR ts=?2) AND (status='provider_pending' OR (status='unpriced' AND estimated_cost_usd>0))",
        params![event, at], |row| Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?, row.get::<_, i64>(2)?,
            row.get::<_, i64>(3)?, row.get::<_, f64>(4)?, row.get::<_, String>(5)?, row.get::<_, i64>(6)?)))
        .optional()?.ok_or_else(|| anyhow::anyhow!("This cost is no longer open. Check Usage."))?;
    // The day it was counted on. Without a note of it: the day here, or the one beside it when the time zone changed since.
    let here = chrono::DateTime::from_timestamp(ts, 0).map(|t| t.with_timezone(&chrono::Local).date_naive())
        .ok_or_else(|| anyhow::anyhow!("This cost has no date."))?;
    let days = match day {
        Some(day) => vec![day.to_string()],
        None => [Some(here), here.pred_opt(), here.succ_opt()].into_iter().flatten().map(crate::usage::day_key).collect(),
    };
    let unknown = i64::from(status == "unpriced");
    let back = if charged { 0 } else { (usd * 1e6).round() as i64 };
    let mut counted = None;
    for day in &days {
        let there = tx.query_row("SELECT micros>=?3 AND unpriced>=?4 FROM spending WHERE day=?1 AND bot=?2",
            params![day, bot, (usd * 1e6).round() as i64, unknown], |row| row.get::<_, bool>(0)).optional()?;
        if there == Some(true) {
            counted = Some(day);
            break;
        }
    }
    let day = counted.ok_or_else(|| anyhow::anyhow!("Usage changed. Check Usage and the provider bill."))?;
    let spending = tx.execute("UPDATE spending SET micros=micros-?1, unpriced=unpriced-?2
        WHERE day=?3 AND bot=?4 AND micros>=?1 AND unpriced>=?2", params![back, unknown, day, bot])?;
    ensure!(spending == 1, "Usage changed. Check Usage and the provider bill.");
    if charged {
        tx.execute("UPDATE spend_events SET status='ok' WHERE id=?1", [event])?;
        return Ok(());
    }
    tx.execute("DELETE FROM spend_events WHERE id=?1", [event])?;
    // A live rehearsal counts seconds and leaves no tokens here.
    if input + output > 0 {
        let usage = tx.execute("UPDATE usage SET prompt=prompt-?1,completion=completion-?2,calls=calls-1
            WHERE day=?3 AND model=?4 AND prompt>=?1 AND completion>=?2 AND calls>0", params![input, output, day, model])?;
        ensure!(usage == 1, "Usage changed. Check Usage and the provider bill.");
        tx.execute("DELETE FROM usage WHERE day=?1 AND model=?2 AND calls=0", params![day, model])?;
    }
    Ok(())
}

/// A request can take ten minutes, so a younger reservation may still be on its way.
pub(super) const STILL_OPEN: i64 = 900;

/// The reservations nobody reported a cost for and that nothing else will settle.
pub(super) fn unconfirmed(store: &Store, now: i64) -> Result<Vec<serde_json::Value>> {
    let reviews = super::document_reviews::held(store)?;
    store.with_conn(|db| {
        let mut query = db.prepare("SELECT id,provider,model,estimated_cost_usd,ts FROM spend_events
            WHERE (status='provider_pending' OR (status='unpriced' AND estimated_cost_usd>0)) AND ts<=?1 ORDER BY ts DESC, id DESC")?;
        let rows = query.query_map([now - STILL_OPEN], |row| Ok((row.get::<_, i64>(0)?, row.get::<_, String>(1)?,
            row.get::<_, String>(2)?, row.get::<_, f64>(3)?, row.get::<_, i64>(4)?)))?.collect::<rusqlite::Result<Vec<_>>>()?;
        Ok(rows.into_iter().filter(|(id, ..)| !reviews.contains(id)).map(|(id, provider, model, usd, at)| {
            serde_json::json!({"id":id,"provider":provider,"model":model,"estimate_usd":usd,"at":at})
        }).collect())
    })
}

#[test]
fn comparison_reserves_the_largest_possible_input_rate() {
    let mut quote = Quote {
        model: "fixture".into(),
        provider: "test".into(),
        price: serde_json::from_str(r#"{"input":2,"output":3,"read":1,"write":5}"#).unwrap(),
        percent: 100,
        reserved: Usage { prompt_tokens: 512, completion_tokens: 2048, ..Usage::default() },
        trial: Some(Trial { bot: "demo".into(), transport: "fixture".into() }),
        daily: None,
    };
    let ordinary = 512 * 2 + 2048 * 3;
    assert_eq!(quote.hold_micros(), 512 * 5 + 2048 * 3);
    assert_eq!(quote.micros(&quote.reserved), ordinary);
    quote.price = serde_json::from_str(r#"{"input":2,"output":3,"read":6,"write":1}"#).unwrap();
    assert_eq!(quote.hold_micros(), 512 * 6 + 2048 * 3);
    quote.daily = Some(TokenPrice { input: 7.0, output: 4.0 });
    assert_eq!(quote.hold_micros(), 512 * 7 + 2048 * 4);
    quote.daily = None;
    quote.trial = None;
    assert_eq!(quote.hold_micros(), ordinary);
}

#[cfg(test)]
pub(super) fn assert_no_dispatch(store: &Store) {
    assert!(store.egress_log(1).unwrap().is_empty());
    assert!(store.usage_per_model("").unwrap().is_empty());
    assert_eq!(store.spent("", None).unwrap(), 0.0);
    let events: i64 = store.with_conn(|db| {
        Ok(db.query_row("SELECT count(*) FROM spend_events", [], |r| r.get(0))?)
    }).unwrap();
    assert_eq!(events, 0);
}

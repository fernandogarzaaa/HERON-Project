//! Spending limits: how much money Heron's models may cost, for each bot and in total.
//!
//! Every model call billed by use passes [`before`] and [`after`] (see `SwappableLlm`). `after` adds
//! what the call cost, worked out from the provider's published prices (`prices.json`) or from the
//! price the owner entered. `before` refuses the next call once a limit is spent. A reply that is
//! already being written is not cut off, so spending can end slightly above a limit.
//!
//! A subscription's CLI and a model on this computer cost nothing per call, so no limit stops them.
//! The figures are estimates: the provider's bill is what counts.

pub(crate) mod routes;
pub use routes::ModelChange;

use crate::config::Config;
use crate::llm::Usage;
use crate::store::Store;
use anyhow::{bail, Result};
use chrono::{Datelike, NaiveDate};
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::sync::OnceLock;

/// The bot that is not a saved agent: Heron itself, and all it does in the background.
pub const HERON: &str = "heron";
const LIMITS: &str = "spending_limits";
pub(crate) const PRICES: &str = "spending_prices";
/// A warning is given when this share of a limit is spent.
const WARN_AT: f64 = 0.8;
const MOST: f64 = 1_000_000.0;

tokio::task_local! {
    static BOT: String;
}

/// Run `work` as one bot: its model calls count against that bot's limit.
pub async fn as_bot<T>(bot: String, work: impl std::future::Future<Output = T>) -> T {
    BOT.scope(bot, work).await
}

fn bot() -> String {
    BOT.try_with(String::clone).unwrap_or_else(|_| HERON.into())
}

/// The bot whose model calls are being counted now.
pub fn current_bot() -> String {
    bot()
}

/// Who a conversation's calls count for: its saved agent, a bot that is only a model account, or Heron.
pub fn bot_of(store: &Store, session_id: &str, cfg: &Config) -> String {
    match crate::agents::bound_agent(store, session_id) {
        Ok(Some(agent)) => agent.id,
        _ if !cfg.llm.account.is_empty() => format!("account:{}", cfg.llm.account),
        _ => HERON.into(),
    }
}

/// US dollars for a million tokens.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Price {
    pub input: f64,
    pub output: f64,
    /// Read from the provider's prompt cache. Missing: charged as input.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    read: Option<f64>,
    /// Written to the prompt cache. Missing: charged as input.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    write: Option<f64>,
    /// The price of a request with a longer prompt than `over`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    long: Option<Long>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
struct Long {
    over: u64,
    #[serde(flatten)]
    price: Box<Price>,
}

impl Price {
    /// What one call cost, in millionths of a dollar.
    pub(crate) fn micros(&self, u: &Usage) -> u64 {
        if let Some(long) = self.long.as_ref().filter(|l| u.prompt_tokens > l.over) {
            return long.price.micros(u);
        }
        let fresh = u.prompt_tokens.saturating_sub(u.cache_read_tokens).saturating_sub(u.cache_creation_tokens);
        let cost = fresh as f64 * self.input
            + u.cache_read_tokens as f64 * self.read.unwrap_or(self.input)
            + u.cache_creation_tokens as f64 * self.write.unwrap_or(self.input)
            + u.completion_tokens as f64 * self.output;
        cost.ceil() as u64
    }
}

#[derive(Deserialize)]
struct Published {
    read: String,
    models: BTreeMap<String, Price>,
}

fn published() -> &'static Published {
    static P: OnceLock<Published> = OnceLock::new();
    P.get_or_init(|| serde_json::from_str(include_str!("prices.json")).expect("a fixed file"))
}

/// The published price of a model. OpenRouter's names (`anthropic/claude-opus-5.6`) and dated names
/// (`claude-opus-5-6-20261101`) count as the same model. A newer version does not: it is unknown.
pub(crate) fn published_price(model: &str) -> Option<Price> {
    let name = model.trim().to_ascii_lowercase();
    if name.contains('/') && name.ends_with(":free") {
        return Some(Price { input: 0.0, output: 0.0, read: None, write: None, long: None });
    }
    let name = name.rsplit('/').next()?;
    let name = if name.starts_with("claude-") { name.replace('.', "-") } else { name.to_string() };
    let models = &published().models;
    if let Some(p) = models.get(&name) {
        return Some(p.clone());
    }
    static DATE: OnceLock<regex::Regex> = OnceLock::new();
    let dated = DATE.get_or_init(|| regex::Regex::new(r"^(.+?)-(?:latest|\d{8}|\d{4}-\d{2}-\d{2})$").expect("a fixed pattern"));
    models.get(&dated.captures(&name)?[1]).cloned()
}

/// A saved record. One that cannot be read is an error, never an empty one.
fn parsed<T: Default + serde::de::DeserializeOwned>(raw: Option<String>) -> Result<T> {
    Ok(raw.map(|raw| serde_json::from_str(&raw)).transpose()?.unwrap_or_default())
}

fn own_prices(store: &Store) -> Result<BTreeMap<String, Price>> {
    parsed(store.kv_read(PRICES)?)
}

/// The owner's own price wins over the published one.
pub(crate) fn price(store: &Store, model: &str) -> Result<Option<Price>> {
    Ok(own_prices(store)?.remove(model.trim()).or_else(|| published_price(model)))
}

/// In US dollars. None: no limit. Zero: nothing may be spent.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Limits {
    pub day: Option<f64>,
    pub month: Option<f64>,
    /// Per calendar month, by bot.
    pub bots: BTreeMap<String, f64>,
}

/// An unreadable record is an error: the owner's limit must not vanish.
pub fn limits(store: &Store) -> Result<Limits> {
    parsed(store.kv_read(LIMITS)?)
}

/// The limits that hold after a restore, from the records here now and in the copy: the lower one where both
/// have it. A record that can't be read wins, because it stops spending until the owner sets the limits again.
pub(crate) fn stricter(now: Option<String>, copy: Option<String>) -> Option<String> {
    let (Some(here), Some(there)) = (&now, &copy) else { return now.or(copy) };
    let Ok(a) = serde_json::from_str::<Limits>(here) else { return now };
    let Ok(b) = serde_json::from_str::<Limits>(there) else { return copy };
    let lower = |x: Option<f64>, y: Option<f64>| x.into_iter().chain(y).reduce(f64::min);
    let mut bots = a.bots;
    for (bot, limit) in b.bots {
        bots.entry(bot).and_modify(|l| *l = l.min(limit)).or_insert(limit);
    }
    serde_json::to_string(&Limits { day: lower(a.day, b.day), month: lower(a.month, b.month), bots }).ok()
}

/// Why a model call was not made. Never mistaken for a provider's own limit, which moves a bot to
/// another account.
#[derive(Debug)]
pub struct Stop(String);

impl std::fmt::Display for Stop {
    fn fmt(&self, f: &mut std::fmt::Formatter) -> std::fmt::Result {
        f.write_str(&self.0)
    }
}
impl std::error::Error for Stop {}

pub fn is_stop(e: &anyhow::Error) -> bool {
    e.downcast_ref::<Stop>().is_some()
}

pub(crate) fn check_failed_charge(store: &Store, charge: Result<Option<u64>>) -> Result<()> {
    match charge {
        Ok(Some(_)) => Ok(()),
        Ok(None) if limits(store).is_ok_and(|c| c.day.is_none() && c.month.is_none() && !c.bots.contains_key(&bot())) => Ok(()),
        Ok(None) => bail!(Stop("Stopped. The provider gave no usable answer and its cost is unknown. Check Usage before retrying with a spending limit.".into())),
        Err(_) => bail!(Stop("Stopped. The cost of the last attempt could not be saved. Check Usage before retrying.".into())),
    }
}

fn dollars(n: f64) -> String {
    format!("${n:.2}")
}

fn name_of(store: &Store, bot: &str) -> String {
    if bot == HERON {
        return crate::agents::main_agent_name(store);
    }
    let name = match bot.strip_prefix("account:") {
        Some(id) => crate::accounts::get(store, id).ok().map(|a| a.name),
        None => crate::agents::list(store).ok().and_then(|all| all.into_iter().find(|a| a.id == bot)).map(|a| a.name),
    };
    name.unwrap_or_else(|| "A removed bot".into())
}

/// One limit that holds for a bot now, and what has been spent of it.
struct Gauge {
    /// Names the limit and its period, so each warning is given once.
    key: String,
    whose: String,
    /// It holds for all bots together.
    total: bool,
    period: &'static str,
    spent: f64,
    limit: f64,
}

fn gauges(store: &Store, bot: &str, today: NaiveDate) -> Result<Vec<Gauge>> {
    let limits = limits(store)?;
    let day = crate::usage::day_key(today);
    let month = crate::usage::day_key(today.with_day(1).unwrap_or(today));
    let mut out = vec![];
    if let Some(&limit) = limits.bots.get(bot) {
        out.push(Gauge { key: format!("{bot}:{month}"), whose: format!("{}'s", name_of(store, bot)), total: false, period: "this month", spent: store.spent(&month, Some(bot))?, limit });
    }
    if let Some(limit) = limits.day {
        out.push(Gauge { key: format!("day:{day}"), whose: "your total".into(), total: true, period: "today", spent: store.spent(&day, None)?, limit });
    }
    if let Some(limit) = limits.month {
        out.push(Gauge { key: format!("month:{month}"), whose: "your total".into(), total: true, period: "this month", spent: store.spent(&month, None)?, limit });
    }
    Ok(out)
}

fn stop_on(store: &Store, bot: &str, model: Option<&str>, today: NaiveDate) -> Result<()> {
    let gauges = gauges(store, bot, today)?;
    if let Some(g) = gauges.iter().find(|g| g.spent >= g.limit) {
        bail!(Stop(format!("Stopped: {} spending limit of {} for {} is used up. Raise it in Usage to go on.", g.whose, dollars(g.limit), g.period)));
    }
    if let Some(model) = model.filter(|_| !gauges.is_empty()) {
        if price(store, model)?.is_none() {
            bail!(Stop(format!("Stopped: Heron doesn't know what {model} costs, so it can't keep to your spending limit. Enter its price in Usage to go on.")));
        }
    }
    Ok(())
}

fn today() -> NaiveDate {
    chrono::Local::now().date_naive()
}

/// Refuse a call to `model`, billed by use, when a limit that holds for this bot is spent.
pub fn before(store: &Store, model: &str) -> Result<()> {
    stop_on(store, &bot(), Some(model), today())
}

/// Record what the call cost. `asked` is the model it was sent to; the provider may name it differently.
pub fn after(store: &Store, asked: &str, answered: &str, usage: &Usage) -> Result<()> {
    let price = match routes::verified_price(store, asked, answered)? {
        Some(p) => Some(p),
        None => own_prices(store)?.remove(asked.trim()),
    };
    record_charge(store, price, usage).map(|_| ())
}

pub(crate) fn charge(store: &Store, asked: &str, answered: &str, usage: &Usage) -> Result<Option<u64>> {
    record_charge(store, routes::verified_price(store, asked, answered)?, usage)
}

fn record_charge(store: &Store, price: Option<Price>, usage: &Usage) -> Result<Option<u64>> {
    let cost = price.as_ref().map(|p| p.micros(usage));
    store.record_spending(&crate::usage::day_key(today()), &bot(), cost)?;
    Ok(cost)
}

/// What a call would cost, or did.
#[derive(Debug, PartialEq)]
pub enum Cost {
    /// A subscription, or a model on this computer.
    Nothing,
    /// The model's price is not known.
    Unknown(String),
    Dollars(f64),
}

/// The cost of `usage` with the model `cfg` names.
pub(crate) fn comparison_price(store: &Store, cfg: &Config) -> Result<Price> {
    let Some(model) = billed_model(cfg) else {
        return Ok(Price { input: 0.0, output: 0.0, read: None, write: None, long: None });
    };
    price(store, routes::for_config(cfg, model))?.ok_or_else(|| anyhow::anyhow!("Add the missing model price in Usage before comparing."))
}

pub fn cost(store: &Store, cfg: &Config, usage: &Usage) -> Result<Cost> {
    let Some(model) = billed_model(cfg) else { return Ok(Cost::Nothing) };
    let model = routes::for_config(cfg, model);
    Ok(price(store, model)?.map_or_else(|| Cost::Unknown(model.into()), |p| Cost::Dollars(p.micros(usage) as f64 / 1e6)))
}

/// Why this bot's next call with `cfg`'s model would be refused, if it would be.
pub fn refusal(store: &Store, bot: &str, cfg: &Config) -> Result<Option<String>> {
    let Some(model) = billed_model(cfg) else { return Ok(None) };
    match stop_on(store, bot, Some(routes::for_config(cfg, model)), today()) {
        Ok(()) => Ok(None),
        Err(e) if is_stop(&e) => Ok(Some(e.to_string())),
        Err(e) => Err(e),
    }
}

/// Which limit a planned piece of work would go over, given what each bot would spend on it. A
/// forecast only: [`before`] still decides at each call.
pub fn too_much(store: &Store, plan: &[(String, f64)]) -> Result<Option<String>> {
    let all: f64 = plan.iter().map(|(_, n)| n).sum();
    for (bot, own) in plan {
        for g in gauges(store, bot, today())? {
            let more = if g.total { all } else { *own };
            if g.spent + more > g.limit {
                return Ok(Some(format!("This needs about {} and {} spending limit for {} has {} left. Raise it in Usage to go on.", dollars(more), g.whose, g.period, dollars((g.limit - g.spent).max(0.0)))));
            }
        }
    }
    Ok(None)
}

/// What is left, in dollars, of the tightest limit that holds for this bot. None without a limit.
pub(crate) fn left(store: &Store) -> Result<Option<f64>> {
    Ok(gauges(store, &bot(), today())?.iter().map(|g| (g.limit - g.spent).max(0.0)).reduce(f64::min))
}

/// Work nobody asked for does not start when Heron's limit is spent.
pub fn allows_background(store: &Store) -> bool {
    stop_on(store, HERON, None, today()).is_ok()
}

/// Warnings not given yet for this bot: once for each limit and period, in the chat and in the inbox.
pub fn news(store: &Store) -> Vec<String> {
    news_on(store, &bot(), today())
}

fn news_on(store: &Store, bot: &str, today: NaiveDate) -> Vec<String> {
    let mut out = vec![];
    for g in gauges(store, bot, today).unwrap_or_default() {
        // Raising or lowering the limit makes it a new one to warn about.
        let key = format!("spending_warned:{}:{}", g.key, g.limit);
        if g.limit <= 0.0 || g.spent < g.limit * WARN_AT || store.kv_get(&key).is_some() {
            continue;
        }
        let (title, text) = if g.spent >= g.limit {
            ("Spending limit reached", format!("{} spent, which reaches {} spending limit of {} for {}. Raise the limit to go on.", dollars(g.spent), g.whose, dollars(g.limit), g.period))
        } else {
            ("Spending limit nearly used", format!("{} of {} spending limit of {} for {} is used. Heron stops when it is all used.", dollars(g.spent), g.whose, dollars(g.limit), g.period))
        };
        if store.kv_set(&key, "1").is_ok() {
            let _ = store.add_inbox(title, &text);
            out.push(text);
        }
    }
    out
}

/// What the owner changes. A missing field stays; null removes.
#[derive(Debug, Default, Deserialize)]
#[serde(default)]
pub struct Change {
    #[serde(deserialize_with = "given")]
    pub day: Option<Option<f64>>,
    #[serde(deserialize_with = "given")]
    pub month: Option<Option<f64>>,
    pub bots: BTreeMap<String, Option<f64>>,
    pub prices: BTreeMap<String, Option<OwnPrice>>,
}

/// A price the owner entered, in dollars for a million tokens.
#[derive(Debug, Deserialize)]
pub struct OwnPrice {
    input: f64,
    output: f64,
}

fn given<'de, D: serde::Deserializer<'de>>(d: D) -> std::result::Result<Option<Option<f64>>, D::Error> {
    Option::deserialize(d).map(Some)
}

fn amount(n: f64) -> Result<f64> {
    if !n.is_finite() || !(0.0..=MOST).contains(&n) {
        bail!("Enter an amount in dollars, from 0 to 1,000,000.");
    }
    Ok(n)
}

/// Limits and prices are read and written in one step, so a change made at the same time, by another
/// screen or another part of Heron, is never put back.
pub fn change(store: &Store, c: Change) -> Result<()> {
    store.try_kv_update_all([LIMITS, PRICES], |[limits, prices]| {
        let (limits, prices) = changed(c, parsed(limits)?, parsed(prices)?)?;
        Ok([serde_json::to_string(&limits)?, serde_json::to_string(&prices)?])
    })
}

fn changed(c: Change, mut limits: Limits, mut prices: BTreeMap<String, Price>) -> Result<(Limits, BTreeMap<String, Price>)> {
    if let Some(day) = c.day {
        limits.day = day.map(amount).transpose()?;
    }
    if let Some(month) = c.month {
        limits.month = month.map(amount).transpose()?;
    }
    for (bot, limit) in c.bots {
        match limit {
            Some(n) => limits.bots.insert(bot, amount(n)?),
            None => limits.bots.remove(&bot),
        };
    }
    for (model, p) in c.prices {
        let model = model.trim().to_string();
        match p {
            Some(_) if model.is_empty() || model.len() > 200 => bail!("Name the model this price is for."),
            Some(p) => prices.insert(model, Price { input: amount(p.input)?, output: amount(p.output)?, read: None, write: None, long: None }),
            None => prices.remove(&model),
        };
    }
    Ok((limits, prices))
}

/// The model `cfg` pays for by use, if it does.
fn billed_model(cfg: &Config) -> Option<&str> {
    let paid = !crate::cli_llm::is_cli_provider(cfg.llm.provider.trim()) && !crate::llm::is_demo(cfg) && !crate::llm::endpoint_is_local(&cfg.llm.base_url);
    Some(cfg.llm.model.trim()).filter(|m| paid && !m.is_empty())
}

#[derive(Debug, Serialize)]
pub struct Bot {
    pub id: String,
    pub name: String,
    pub month: f64,
    pub unpriced_calls: u64,
    pub limit: Option<f64>,
}

#[derive(Debug, Serialize)]
pub struct OwnPriceRow {
    pub model: String,
    pub input: f64,
    pub output: f64,
}

/// `spending` in `GET /api/usage`. Amounts are US dollars.
#[derive(Debug, Serialize)]
pub struct Report {
    pub today: f64,
    pub today_unpriced_calls: u64,
    pub month: f64,
    pub day_limit: Option<f64>,
    pub month_limit: Option<f64>,
    pub bots: Vec<Bot>,
    /// Models in use whose price Heron does not know.
    pub unpriced: Vec<String>,
    /// Calls this month that could not be priced, so the amounts leave them out.
    pub unpriced_calls: u64,
    pub own_prices: Vec<OwnPriceRow>,
    /// The day the published prices were read.
    pub prices_read: String,
    pub model_changes: Vec<ModelChange>,
}

pub fn report(store: &Store, cfg: &Config) -> Result<Report> {
    let (now, limits, own) = (today(), limits(store)?, own_prices(store)?);
    let month = crate::usage::day_key(now.with_day(1).unwrap_or(now));
    let spent = store.spending_by_bot(&month)?;
    let accounts = crate::accounts::list(store)?;
    let mut ids = vec![HERON.to_string()];
    ids.extend(crate::agents::list(store)?.into_iter().filter(|a| a.id != HERON).map(|a| a.id));
    ids.extend(accounts.iter().filter(|a| !a.is_cli()).map(|a| format!("account:{}", a.id)));
    for id in spent.iter().map(|(id, _, _)| id).chain(limits.bots.keys()) {
        if !ids.contains(id) {
            ids.push(id.clone());
        }
    }
    let bots = ids.into_iter().map(|id| {
        let (month, unpriced_calls) = spent.iter().find(|(bot, _, _)| bot == &id).map_or((0.0, 0), |(_, amount, count)| (*amount, *count));
        Bot { name: name_of(store, &id), month, unpriced_calls, limit: limits.bots.get(&id).copied(), id }
    }).collect();
    let mut unpriced: Vec<String> = vec![];
    let mut model_changes = Vec::new();
    let configs = std::iter::once(cfg.clone()).chain(accounts.iter().map(|a| crate::accounts::config_for(cfg, a, None)));
    let models = configs.flat_map(|c| {
        let routed = match billed_model(&c) {
            Some(_) if c.llm.account.is_empty() => crate::router::fallback_chain(&c, None),
            Some(model) => vec![model.to_owned()],
            None => Vec::new(),
        };
        let provider = routes::provider(&c);
        routed.into_iter().map(move |m| (provider.clone(), m)).chain(crate::provider_failover::billed_fallbacks(store, &c))
    });
    for (provider, requested) in models {
        let (model, change) = routes::describe(store, &provider, &requested)?;
        if routes::verified_price(store, &requested, &model)?.is_none() && !unpriced.contains(&model) {
            unpriced.push(model);
        }
        if let Some(change) = change.filter(|c| !model_changes.contains(c)) {
            model_changes.push(change);
        }
    }
    let (today, today_unpriced_calls) = store.spending_total(&crate::usage::day_key(now))?;
    let (month, unpriced_calls) = store.spending_total(&month)?;
    Ok(Report {
        today,
        today_unpriced_calls,
        month,
        day_limit: limits.day,
        month_limit: limits.month,
        bots,
        unpriced,
        unpriced_calls,
        own_prices: own.into_iter().map(|(model, p)| OwnPriceRow { model, input: p.input, output: p.output }).collect(),
        prices_read: published().read.clone(),
        model_changes,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn used(prompt: u64, completion: u64) -> Usage {
        Usage { prompt_tokens: prompt, completion_tokens: completion, ..Default::default() }
    }

    fn set(store: &Store, change_: serde_json::Value) {
        change(store, serde_json::from_value(change_).unwrap()).unwrap();
    }

    #[test]
    fn changes_made_at_the_same_time_all_stay() {
        let store = Store::in_memory().unwrap();
        set(&store, serde_json::json!({"day": 0.0}));
        let start = std::sync::Barrier::new(3);
        std::thread::scope(|all| {
            all.spawn(|| {
                start.wait();
                (0..200).for_each(|n| set(&store, serde_json::json!({"bots": {format!("a{n}"): 1.0}})));
            });
            all.spawn(|| {
                start.wait();
                (0..200).for_each(|n| set(&store, serde_json::json!({"prices": {format!("m{n}"): {"input": 1.0, "output": 2.0}}})));
            });
            all.spawn(|| {
                start.wait();
                (0..200).for_each(|n| set(&store, serde_json::json!({"month": n as f64})));
            });
        });
        let kept = limits(&store).unwrap();
        assert_eq!((kept.bots.len(), kept.month, kept.day), (200, Some(199.0), Some(0.0)));
        assert_eq!(own_prices(&store).unwrap().len(), 200);
        assert!(before(&store, "claude-opus-5-6").is_err_and(|e| is_stop(&e)), "a limit of zero still stops every call");
    }

    #[test]
    fn a_call_costs_what_the_provider_publishes() {
        let p = |m: &str| published_price(m);
        // 1,000 fresh, 100,000 read from the cache, 2,000 written to it, 500 written by the model.
        let u = Usage { prompt_tokens: 103_000, completion_tokens: 500, cache_creation_tokens: 2_000, cache_read_tokens: 100_000 };
        assert_eq!(p("claude-opus-5-6").unwrap().micros(&u), 4_000 + 20_000 + 10_000 + 10_000);
        // A long prompt has its own price for the whole request.
        assert_eq!(p("claude-haiku-5-5").unwrap().micros(&used(100_000, 0)), 10_000);
        assert_eq!(p("claude-haiku-5-5").unwrap().micros(&used(200_000, 1_000)), 100_000 + 2_500);
        for same in ["anthropic/claude-opus-5.6", "claude-opus-5-6-20261101", "claude-opus-5-6-latest", "Claude-Opus-5-6"] {
            assert_eq!(p(same), p("claude-opus-5-6"), "{same}");
        }
        assert_eq!(p("meta-llama/some-model:free").unwrap().micros(&used(1_000_000, 1_000_000)), 0);
        for unknown in ["claude-opus-5-9", "claude-opus-6", "gpt-6.3-astra-mini", "my-model", ""] {
            assert_eq!(p(unknown), None, "{unknown}");
        }
    }

    #[tokio::test]
    async fn a_bot_stops_at_its_own_limit_and_the_others_go_on() {
        let store = Store::in_memory().unwrap();
        set(&store, serde_json::json!({"bots": {"scout": 1.0}}));
        let call = |bot: &'static str, tokens: u64| {
            let store = store.clone();
            as_bot(bot.into(), async move {
                before(&store, "claude-opus-5-6")?;
                after(&store, "claude-opus-5-6", "claude-opus-5-6", &used(tokens, 0))?;
                anyhow::Ok(news(&store))
            })
        };
        assert!(call("scout", 100_000).await.unwrap().is_empty());
        let warned = call("scout", 100_000).await.unwrap();
        assert!(warned.len() == 1 && warned[0].starts_with("$0.80 of ") && warned[0].contains("$1.00"), "{warned:?}");
        assert!(call("scout", 49_000).await.unwrap().is_empty(), "each warning is given once");
        assert_eq!(store.inbox(true, 10).unwrap().len(), 1);
        call("scout", 1_000).await.unwrap();
        let stop = call("scout", 1).await.unwrap_err();
        assert!(is_stop(&stop) && stop.to_string().contains("$1.00"), "{stop}");
        assert_eq!(crate::accounts::limit_from_error(&stop.to_string(), chrono::Local::now()), None, "not the provider's limit");
        call("other", 1_000_000).await.unwrap();
        // More room, and it goes on.
        set(&store, serde_json::json!({"bots": {"scout": 2.0}}));
        call("scout", 1).await.unwrap();
    }

    #[tokio::test]
    async fn the_total_stops_every_bot_and_a_new_day_or_month_starts_again() {
        let store = Store::in_memory().unwrap();
        set(&store, serde_json::json!({"day": 1.0, "month": 3.0}));
        let on = |d: &str| NaiveDate::parse_from_str(d, "%Y-%m-%d").unwrap();
        let stopped = |bot: &str, d: &str| stop_on(&store, bot, Some("gpt-6-luna"), on(d)).is_err();
        store.record_spending("2026-11-10", "scout", Some(600_000)).unwrap();
        store.record_spending("2026-11-10", HERON, Some(400_000)).unwrap();
        assert!(stopped("scout", "2026-11-10") && stopped(HERON, "2026-11-10") && !stopped("scout", "2026-11-11"));
        store.record_spending("2026-11-12", "scout", Some(2_000_000)).unwrap();
        assert!(stopped(HERON, "2026-11-13") && !stopped(HERON, "2026-12-01"));
        // Zero means nothing may be spent. Null removes the limit, and a missing field keeps it.
        set(&store, serde_json::json!({"day": 0, "month": null}));
        assert!(stopped(HERON, "2026-12-01") && !allows_background(&store));
        set(&store, serde_json::json!({"day": null}));
        assert_eq!(limits(&store).unwrap(), Limits::default());
    }

    #[test]
    fn a_limit_already_passed_is_not_called_nearly_used() {
        let store = Store::in_memory().unwrap();
        set(&store, serde_json::json!({"month": 0.5}));
        store.record_spending("2026-11-10", HERON, Some(600_000)).unwrap();
        let said = news_on(&store, HERON, NaiveDate::from_ymd_opt(2026, 11, 10).unwrap());
        assert_eq!(said.len(), 1, "{said:?}");
        assert!(said[0].starts_with("$0.60 spent") && said[0].ends_with("Raise the limit to go on."), "{said:?}");
        assert_eq!(store.inbox(false, 10).unwrap()[0].title, "Spending limit reached");
    }

    #[test]
    fn a_limit_needs_a_price_and_the_owner_can_enter_one() {
        let store = Store::in_memory().unwrap();
        before(&store, "my-model").unwrap();
        after(&store, "my-model", "my-model", &used(10, 10)).unwrap();
        set(&store, serde_json::json!({"month": 5}));
        assert!(before(&store, "my-model").unwrap_err().to_string().contains("my-model"));
        set(&store, serde_json::json!({"prices": {"my-model": {"input": 1, "output": 2}}}));
        before(&store, "my-model").unwrap();
        after(&store, "my-model", "my-model-renamed-by-the-server", &used(1_000_000, 1_000_000)).unwrap();
        let mut cfg = Config::default();
        cfg.llm.base_url = "https://models.example/v1".into();
        cfg.llm.model = "other-model".into();
        let r = report(&store, &cfg).unwrap();
        assert_eq!((r.month, r.unpriced_calls, r.unpriced), (3.0, 1, vec!["other-model".to_string()]));
        assert_eq!((r.bots[0].name.as_str(), r.bots[0].month), ("Heron", 3.0));
        for bad in [serde_json::json!({"day": -1}), serde_json::json!({"prices": {" ": {"input": 1, "output": 1}}}), serde_json::json!({"month": 1e12})] {
            assert!(change(&store, serde_json::from_value(bad).unwrap()).is_err());
        }
        assert_eq!(limits(&store).unwrap().month, Some(5.0), "a refused change changes nothing");
    }

    #[test]
    fn saving_prices_and_limits_rolls_back_both_on_failure() {
        let store = Store::in_memory().unwrap();
        set(&store, serde_json::json!({ "day": 5, "prices": { "custom": { "input": 1, "output": 2 } } }));
        store.execute_batch_for_test(
            "CREATE TRIGGER reject_limit BEFORE INSERT ON kv
             WHEN NEW.k = 'spending_limits'
             BEGIN SELECT RAISE(ABORT, 'cannot save limit'); END;",
        );
        let body = serde_json::json!({ "day": 2, "prices": { "custom": null } });
        assert!(change(&store, serde_json::from_value(body).unwrap()).is_err());
        assert_eq!(limits(&store).unwrap().day, Some(5.0));
        assert!(before(&store, "custom").is_ok());
        after(&store, "custom", "custom", &used(1_000_000, 1_000_000)).unwrap();
        let report = report(&store, &Config::default()).unwrap();
        assert_eq!((report.today, report.unpriced_calls), (3.0, 0));
    }

    #[test]
    fn even_the_first_unpriced_request_is_stopped_by_an_applicable_daily_dollar_cap() {
        use crate::spend_guardrails::{self, GuardrailConfig, TokenPrice};
        let store = Store::in_memory().unwrap();
        let check = || routes::before(&store, "http:models.invalid", "new-alias");
        assert!(check().is_ok());
        let mut caps = GuardrailConfig::default();
        caps.global.tokens = Some(500);
        spend_guardrails::save_config(&store, caps.clone()).unwrap();
        assert!(check().is_ok());
        caps.global.usd = Some(1.0);
        spend_guardrails::save_config(&store, caps).unwrap();
        assert!(is_stop(&check().unwrap_err()));
        spend_guardrails::save_price(&store, "new-alias", Some(TokenPrice { input: 5.0, output: 7.0 })).unwrap();
        assert!(check().is_ok());
        set(&store, serde_json::json!({"month": 1}));
        assert!(is_stop(&check().unwrap_err()));
    }

    #[test]
    fn retired_model_prices_do_not_override_the_replacement_in_daily_usage() {
        use crate::spend_guardrails::{self, TokenPrice};
        let provider = "http:generativelanguage.googleapis.com";
        for response in ["gemini-4-argon", "gemini-4-carbon"] {
            let store = Store::in_memory().unwrap();
            spend_guardrails::save_price(&store, "gemini-4-argon", Some(TokenPrice { input: 1.0, output: 2.0 })).unwrap();
            let reply = crate::llm::ChatResponse {
                message: crate::llm::Message::assistant("ok"),
                model: response.into(),
                usage: used(1_000_000, 100_000),
            };
            spend_guardrails::note_reply(&store, provider, Some("gemini-4-argon"), &reply);
            assert_eq!(store.spending_total("").unwrap(), (6.0, 0));
            let daily = spend_guardrails::report(&store).unwrap().utc;
            assert_eq!((daily.usd, daily.calls, daily.unpriced_calls), (6.0, 1, 0));
        }
    }

    #[test]
    fn a_restore_keeps_the_lower_limit() {
        let held = |now: &str, copy: &str| -> Limits { serde_json::from_str(&stricter(Some(now.into()), Some(copy.into())).unwrap()).unwrap() };
        let both = held(r#"{"day":5.0,"bots":{"a":2.0}}"#, r#"{"day":9.0,"month":40.0,"bots":{"a":1.0,"b":3.0}}"#);
        assert_eq!(both, Limits { day: Some(5.0), month: Some(40.0), bots: BTreeMap::from([("a".into(), 1.0), ("b".into(), 3.0)]) });
        assert_eq!(held(r#"{"day":0.0}"#, "{}").day, Some(0.0));
        let one = Some(r#"{"day":5.0}"#.to_string());
        assert_eq!((stricter(one.clone(), None), stricter(None, one.clone()), stricter(None, None)), (one.clone(), one.clone(), None));
        assert_eq!(stricter(one, Some("damaged".into())).as_deref(), Some("damaged"));
    }
}

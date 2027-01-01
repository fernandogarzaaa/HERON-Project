//! Daily spend and token guardrails for the owner's own provider accounts.
//!
//! Each model call can be recorded as a [`UsageEvent`]: which bot and routine it belonged to,
//! which provider and model answered, the tokens, the estimated dollars, and when. Soft caps
//! (global, per bot, per routine) are evaluated as [`GuardrailState`] for the Mac and iPhone
//! screens. A reached soft cap is reported; it does not stop an owner-authorized call and it
//! does not skip an approval. Hard monthly and daily spending limits stay in [`crate::spending`].
//!
//! Local models (Ollama, MLX, and any loopback endpoint) cost nothing. Other models use the
//! published table in `prices.json`, then any override the owner saved.

use crate::store::Store;
use anyhow::{bail, Result};
use chrono::{Local, TimeZone, Utc};
use rusqlite::params;
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::sync::OnceLock;

pub(crate) const CONFIG: &str = "spend_guardrails";
pub(crate) const PRICES: &str = "spend_price_overrides";
const DEFAULT_WARN: f64 = 80.0;
const MOST_USD: f64 = 1_000_000.0;
const MOST_TOKENS: u64 = 1_000_000_000_000;

tokio::task_local! {
    static ROUTINE: String;
}

/// Run `work` as one routine so its model calls count against that routine's daily cap.
pub async fn as_routine<T>(routine: String, work: impl std::future::Future<Output = T>) -> T {
    ROUTINE.scope(routine, work).await
}

/// The routine this call belongs to, if the caller named one.
pub fn current_routine() -> Option<String> {
    ROUTINE.try_with(String::clone).ok().filter(|id| !id.is_empty())
}

/// One billed or local model call.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct UsageEvent {
    pub bot_id: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub routine_id: Option<String>,
    pub provider: String,
    pub model: String,
    pub input_tokens: u64,
    pub output_tokens: u64,
    pub estimated_cost_usd: f64,
    pub status: String,
    /// Unix seconds, UTC.
    pub ts: i64,
}

/// A daily ceiling. Missing fields mean that measure is not capped.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct SoftCap {
    pub usd: Option<f64>,
    pub tokens: Option<u64>,
}

impl SoftCap {
    fn is_empty(&self) -> bool {
        self.usd.is_none() && self.tokens.is_none()
    }
}

/// Soft caps and the warning line, as the owner set them.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct GuardrailConfig {
    pub global: SoftCap,
    pub bots: BTreeMap<String, SoftCap>,
    pub routines: BTreeMap<String, SoftCap>,
    /// Percent of a cap at which the state becomes [`GuardrailState::Warning`]. Default 80.
    pub warn_percent: f64,
}

impl Default for GuardrailConfig {
    fn default() -> Self {
        Self { global: SoftCap::default(), bots: BTreeMap::new(), routines: BTreeMap::new(), warn_percent: DEFAULT_WARN }
    }
}

/// How close today's spend is to a configured cap.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum GuardrailState {
    Ok,
    Warning,
    SoftCapReached,
}

/// Dollars and tokens for one UTC or local calendar day.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct DayRollup {
    pub day: String,
    pub usd: f64,
    pub tokens: u64,
    pub calls: u64,
    #[serde(default)]
    pub unpriced_calls: u64,
}

/// One cap, today's use of it, and the state that follows.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct CapStatus {
    pub scope: String,
    pub id: String,
    pub usd: f64,
    pub tokens: u64,
    #[serde(default)]
    pub unpriced_calls: u64,
    pub usd_cap: Option<f64>,
    pub token_cap: Option<u64>,
    pub state: GuardrailState,
}

/// What the Mac and iPhone screens read.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SpendReport {
    pub day_utc: String,
    pub day_local: String,
    pub utc: DayRollup,
    pub local: DayRollup,
    pub state: GuardrailState,
    pub warn_percent: f64,
    #[serde(default)]
    pub usd_cap_incomplete: bool,
    pub caps: Vec<CapStatus>,
    pub by_bot: Vec<DayRollupNamed>,
    pub by_routine: Vec<DayRollupNamed>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct DayRollupNamed {
    pub id: String,
    pub usd: f64,
    pub tokens: u64,
    pub calls: u64,
    #[serde(default)]
    pub unpriced_calls: u64,
}

/// US dollars for a million tokens.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct TokenPrice {
    pub input: f64,
    pub output: f64,
}

#[derive(Deserialize)]
struct Published {
    models: BTreeMap<String, TokenPrice>,
}

fn published() -> &'static Published {
    static P: OnceLock<Published> = OnceLock::new();
    P.get_or_init(|| serde_json::from_str(include_str!("prices.json")).expect("a fixed file"))
}



/// True when this provider or model runs on this computer and is not billed per token.
/// A hop identity such as `http:remote.example` is remote even when the hop was named ollama or mlx.
pub fn is_local_model(provider: &str, model: &str) -> bool {
    let p = provider.trim().to_ascii_lowercase();
    if p.contains("://") {
        return crate::llm::endpoint_is_local(&p);
    }
    if let Some(host) = p.strip_prefix("http:").or_else(|| p.strip_prefix("anthropic:")) {
        return crate::llm::host_is_loopback(host);
    }
    if crate::llm::host_is_loopback(&p) {
        return true;
    }
    let m = model.trim().to_ascii_lowercase();
    matches!(p.as_str(), "ollama" | "mlx" | "local") || m.starts_with("ollama/") || m.starts_with("mlx/")
}

pub(crate) fn bills_dollars(provider: &str, model: &str) -> bool {
    !is_local_model(provider, model) && !crate::cli_llm::is_cli_provider(provider.trim())
}

fn published_price(model: &str) -> Option<TokenPrice> {
    let name = model.trim().to_ascii_lowercase();
    if name.contains('/') && name.ends_with(":free") {
        return Some(TokenPrice { input: 0.0, output: 0.0 });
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

fn parsed_prices(raw: Option<String>) -> Result<BTreeMap<String, TokenPrice>> {
    Ok(raw.map(|raw| serde_json::from_str(&raw)).transpose()?.unwrap_or_default())
}

fn own_prices(store: &Store) -> Result<BTreeMap<String, TokenPrice>> {
    parsed_prices(store.kv_read(PRICES)?)
}

/// Estimated dollars for `input` and `output` tokens. Local models are zero. Unknown models are
/// also recorded as zero; the event status then says `unpriced`.
pub(crate) fn daily_override(store: &Store, provider: &str, model: &str) -> Result<Option<TokenPrice>> {
    if !bills_dollars(provider, model) {
        return Ok(None);
    }
    Ok(own_prices(store)?.remove(model.trim()))
}

pub fn estimate_cost(store: &Store, provider: &str, model: &str, input: u64, output: u64) -> Result<(f64, bool)> {
    estimate(store, provider, model, input, output, None)
}

struct Charge<'a> {
    billable: &'a str,
    micros: Option<u64>,
}

fn estimate(store: &Store, provider: &str, model: &str, input: u64, output: u64, charge: Option<Charge<'_>>) -> Result<(f64, bool)> {
    if !bills_dollars(provider, model) {
        return Ok((0.0, true));
    }
    let mut prices = own_prices(store)?;
    let price = match charge {
        Some(charge) => {
            let price = prices.remove(charge.billable.trim());
            if price.is_none() {
                return Ok((charge.micros.unwrap_or_default() as f64 / 1_000_000.0, charge.micros.is_some()));
            }
            price
        }
        None => prices.remove(model.trim()).or_else(|| published_price(model)),
    };
    Ok(match price {
        Some(p) => ((input as f64 * p.input + output as f64 * p.output) / 1_000_000.0, true),
        None => (0.0, false),
    })
}

fn amount_usd(n: f64) -> Result<f64> {
    if !n.is_finite() || !(0.0..=MOST_USD).contains(&n) {
        bail!("Enter an amount in dollars, from 0 to 1,000,000.");
    }
    Ok(n)
}

fn amount_tokens(n: u64) -> Result<u64> {
    if n > MOST_TOKENS {
        bail!("Enter a token cap of at most 1,000,000,000,000.");
    }
    Ok(n)
}

fn check_cap(cap: &SoftCap) -> Result<SoftCap> {
    Ok(SoftCap { usd: cap.usd.map(amount_usd).transpose()?, tokens: cap.tokens.map(amount_tokens).transpose()? })
}

fn check_id(id: &str) -> Result<String> {
    let id = id.trim();
    if id.is_empty() || id.len() > 120 || id.chars().any(char::is_control) {
        bail!("Name the bot or routine this cap is for.");
    }
    Ok(id.to_string())
}

/// The saved guardrail config, or the defaults.
pub fn config(store: &Store) -> Result<GuardrailConfig> {
    let mut cfg: GuardrailConfig = store.kv_read(CONFIG)?.map(|raw| serde_json::from_str(&raw)).transpose()?.unwrap_or_default();
    if !cfg.warn_percent.is_finite() || cfg.warn_percent <= 0.0 || cfg.warn_percent > 100.0 {
        cfg.warn_percent = DEFAULT_WARN;
    }
    Ok(cfg)
}

/// Replace the saved config after checking every amount.
pub fn save_config(store: &Store, mut cfg: GuardrailConfig) -> Result<GuardrailConfig> {
    if !cfg.warn_percent.is_finite() || cfg.warn_percent <= 0.0 || cfg.warn_percent > 100.0 {
        bail!("Enter a warning threshold from 1 to 100 percent.");
    }
    cfg.global = check_cap(&cfg.global)?;
    let mut bots = BTreeMap::new();
    for (id, cap) in cfg.bots {
        let cap = check_cap(&cap)?;
        if !cap.is_empty() {
            bots.insert(check_id(&id)?, cap);
        }
    }
    let mut routines = BTreeMap::new();
    for (id, cap) in cfg.routines {
        let cap = check_cap(&cap)?;
        if !cap.is_empty() {
            routines.insert(check_id(&id)?, cap);
        }
    }
    cfg.bots = bots;
    cfg.routines = routines;
    store.kv_set(CONFIG, &serde_json::to_string(&cfg)?)?;
    Ok(cfg)
}

/// Save or clear one price override. Local models stay at zero either way.
pub fn save_price(store: &Store, model: &str, price: Option<TokenPrice>) -> Result<()> {
    let model = model.trim();
    if model.is_empty() || model.len() > 200 {
        bail!("Name the model this price is for.");
    }
    let price = price.map(|p| anyhow::Ok(TokenPrice { input: amount_usd(p.input)?, output: amount_usd(p.output)? })).transpose()?;
    store.try_kv_update(PRICES, |saved| {
        let mut prices = parsed_prices(saved)?;
        match price {
            Some(p) => prices.insert(model.to_string(), p),
            None => prices.remove(model),
        };
        Ok(serde_json::to_string(&prices)?)
    })?;
    Ok(())
}

fn clean_token(value: &str, what: &str) -> Result<String> {
    let value = value.trim();
    if value.is_empty() || value.len() > 200 || value.chars().any(char::is_control) {
        bail!("Name the {what}.");
    }
    Ok(value.to_string())
}

/// Persist one usage event. Cost is filled in from the pricing table when the caller left it at 0
/// and the model is priced.
pub fn record(store: &Store, event: UsageEvent) -> Result<UsageEvent> {
    record_with_charge(store, event, None)
}

fn record_with_charge(store: &Store, mut event: UsageEvent, charge: Option<Charge<'_>>) -> Result<UsageEvent> {
    event.bot_id = clean_token(&event.bot_id, "bot")?;
    event.provider = clean_token(&event.provider, "provider")?;
    event.model = clean_token(&event.model, "model")?;
    if let Some(routine) = event.routine_id.as_mut() {
        *routine = clean_token(routine, "routine")?;
    }
    if event.ts <= 0 {
        event.ts = crate::util::now_ts();
    }
    if event.status.trim().is_empty() {
        event.status = "ok".into();
    }
    if event.estimated_cost_usd == 0.0 && event.status != "unpriced" {
        let (cost, priced) = estimate(store, &event.provider, &event.model, event.input_tokens, event.output_tokens, charge)?;
        event.estimated_cost_usd = cost;
        if !priced && event.status == "ok" {
            event.status = "unpriced".into();
        }
    }
    if !event.estimated_cost_usd.is_finite() || event.estimated_cost_usd < 0.0 {
        bail!("The estimated cost must be a dollar amount.");
    }
    store.with_conn(|conn| {
        conn.execute(
            "INSERT INTO spend_events(bot_id, routine_id, provider, model, input_tokens, output_tokens, estimated_cost_usd, status, ts)
             VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9)",
            params![
                event.bot_id,
                event.routine_id,
                event.provider,
                event.model,
                event.input_tokens as i64,
                event.output_tokens as i64,
                event.estimated_cost_usd,
                event.status,
                event.ts
            ],
        )?;
        Ok(())
    })?;
    Ok(event)
}

/// Record a finished model call from the live client. Failures here never fail the call.
pub fn note_call(store: &Store, provider: &str, model: &str, input: u64, output: u64, status: &str) {
    let _ = record(store, call_event(provider, model, input, output, status));
}

fn reply_charge<'a>(store: &Store, provider: &str, asked: &'a str, reply: &'a crate::llm::ChatResponse) -> Result<Charge<'a>> {
    let billable = crate::spending::routes::destination(provider, asked, &reply.model);
    let asked = crate::spending::routes::destination(provider, asked, asked);
    let micros = crate::spending::charge(store, asked, billable, &reply.usage)?;
    Ok(Charge { billable, micros })
}

pub(crate) fn note_reply(store: &Store, provider: &str, asked: Option<&str>, reply: &crate::llm::ChatResponse) {
    let usage = &reply.usage;
    let charge = asked.and_then(|model| reply_charge(store, provider, model, reply).ok());
    let event = call_event(provider, &reply.model, usage.prompt_tokens, usage.completion_tokens, "ok");
    let _ = record_with_charge(store, event, charge);
}

pub(crate) fn note_unanswered(
    store: &Store, provider: &str, asked: &str, reply: &crate::llm::ChatResponse, complete: bool,
) -> Result<Option<u64>> {
    let usage = &reply.usage;
    let day = crate::usage::day_key(Local::now().date_naive());
    let mut event = call_event(provider, &reply.model, usage.prompt_tokens, usage.completion_tokens, "ok");
    let charge = if complete {
        Some(reply_charge(store, provider, asked, reply)?)
    } else {
        event.status = "unpriced".into();
        store.record_spending(&day, &event.bot_id, None)?;
        None
    };
    let micros = charge.as_ref().and_then(|c| c.micros);
    record_with_charge(store, event, charge)?;
    store.record_usage(&day, &reply.model, usage.prompt_tokens, usage.completion_tokens)?;
    Ok(micros)
}

fn call_event(provider: &str, model: &str, input: u64, output: u64, status: &str) -> UsageEvent {
    UsageEvent {
        bot_id: crate::spending::current_bot(),
        routine_id: current_routine(),
        provider: provider.to_string(),
        model: model.to_string(),
        input_tokens: input,
        output_tokens: output,
        estimated_cost_usd: 0.0,
        status: status.to_string(),
        ts: crate::util::now_ts(),
    }
}

fn day_bounds_utc(day: &str) -> Result<(i64, i64)> {
    let date = chrono::NaiveDate::parse_from_str(day, "%Y-%m-%d")?;
    let start = Utc.from_utc_datetime(&date.and_hms_opt(0, 0, 0).unwrap()).timestamp();
    Ok((start, start + 86_400))
}

fn day_bounds_local(day: &str) -> Result<(i64, i64)> {
    let date = chrono::NaiveDate::parse_from_str(day, "%Y-%m-%d")?;
    let start_local = date.and_hms_opt(0, 0, 0).unwrap();
    let start = Local.from_local_datetime(&start_local).single().unwrap_or_else(|| Local.from_utc_datetime(&start_local)).timestamp();
    let end_local = (date + chrono::Duration::days(1)).and_hms_opt(0, 0, 0).unwrap();
    let end = Local.from_local_datetime(&end_local).single().unwrap_or_else(|| Local.from_utc_datetime(&end_local)).timestamp();
    Ok((start, end))
}

fn rollup_between(store: &Store, start: i64, end: i64, day: &str) -> Result<DayRollup> {
    store.with_conn(|conn| {
        conn.query_row(
            "SELECT COALESCE(SUM(estimated_cost_usd), 0), COALESCE(SUM(input_tokens + output_tokens), 0), COUNT(*),
                    COUNT(CASE WHEN status = 'unpriced' THEN 1 END)
             FROM spend_events WHERE ts>=?1 AND ts<?2",
            params![start, end],
            |r| {
                Ok(DayRollup {
                    day: day.to_string(),
                    usd: r.get(0)?,
                    tokens: r.get::<_, i64>(1)? as u64,
                    calls: r.get::<_, i64>(2)? as u64,
                    unpriced_calls: r.get::<_, i64>(3)? as u64,
                })
            },
        )
        .map_err(Into::into)
    })
}

fn named_between(store: &Store, start: i64, end: i64, column: &str) -> Result<Vec<DayRollupNamed>> {
    let sql = format!(
        "SELECT {column}, COALESCE(SUM(estimated_cost_usd), 0), COALESCE(SUM(input_tokens + output_tokens), 0), COUNT(*),
                COUNT(CASE WHEN status = 'unpriced' THEN 1 END)
         FROM spend_events WHERE ts>=?1 AND ts<?2 AND {column} IS NOT NULL AND {column} <> ''
         GROUP BY {column} ORDER BY SUM(estimated_cost_usd) DESC, {column}"
    );
    store.with_conn(|conn| {
        let mut st = conn.prepare(&sql)?;
        let rows = st.query_map(params![start, end], |r| {
            Ok(DayRollupNamed {
                id: r.get(0)?,
                usd: r.get(1)?,
                tokens: r.get::<_, i64>(2)? as u64,
                calls: r.get::<_, i64>(3)? as u64,
                unpriced_calls: r.get::<_, i64>(4)? as u64,
            })
        })?;
        rows.collect::<rusqlite::Result<Vec<_>>>().map_err(Into::into)
    })
}

/// Spend for one UTC day (`YYYY-MM-DD`).
pub fn rollup_utc(store: &Store, day: &str) -> Result<DayRollup> {
    let (start, end) = day_bounds_utc(day)?;
    rollup_between(store, start, end, day)
}

/// Spend for one local calendar day (`YYYY-MM-DD`).
pub fn rollup_local(store: &Store, day: &str) -> Result<DayRollup> {
    let (start, end) = day_bounds_local(day)?;
    rollup_between(store, start, end, day)
}

fn worse(a: GuardrailState, b: GuardrailState) -> GuardrailState {
    use GuardrailState::*;
    match (a, b) {
        (SoftCapReached, _) | (_, SoftCapReached) => SoftCapReached,
        (Warning, _) | (_, Warning) => Warning,
        (Ok, Ok) => Ok,
    }
}

/// Where `used` sits against `cap`, using `warn_percent` of the cap as the warning line.
pub fn state_for(usd: f64, tokens: u64, cap: &SoftCap, warn_percent: f64) -> GuardrailState {
    let warn = (warn_percent / 100.0).clamp(0.01, 1.0);
    let mut state = GuardrailState::Ok;
    if let Some(limit) = cap.usd {
        if limit <= 0.0 || usd >= limit {
            state = worse(state, GuardrailState::SoftCapReached);
        } else if usd >= limit * warn {
            state = worse(state, GuardrailState::Warning);
        }
    }
    if let Some(limit) = cap.tokens {
        if limit == 0 || tokens >= limit {
            state = worse(state, GuardrailState::SoftCapReached);
        } else if tokens as f64 >= limit as f64 * warn {
            state = worse(state, GuardrailState::Warning);
        }
    }
    state
}

fn cap_status(scope: &str, id: &str, usd: f64, tokens: u64, unpriced_calls: u64, cap: &SoftCap, warn_percent: f64) -> CapStatus {
    CapStatus {
        scope: scope.into(),
        id: id.into(),
        usd,
        tokens,
        unpriced_calls,
        usd_cap: cap.usd,
        token_cap: cap.tokens,
        state: state_for(usd, tokens, cap, warn_percent),
    }
}

/// Today's UTC and local rollups, every configured cap, and the worst state among them.
pub fn report(store: &Store) -> Result<SpendReport> {
    report_on(store, Utc::now().timestamp())
}

/// [`report`] as of `now` (Unix seconds, UTC).
pub fn report_on(store: &Store, now: i64) -> Result<SpendReport> {
    let cfg = config(store)?;
    let utc_day = Utc.timestamp_opt(now, 0).single().unwrap_or_else(Utc::now).format("%Y-%m-%d").to_string();
    let local_day = Local.timestamp_opt(now, 0).single().unwrap_or_else(Local::now).format("%Y-%m-%d").to_string();
    let utc = rollup_utc(store, &utc_day)?;
    let local = rollup_local(store, &local_day)?;
    let (utc_start, utc_end) = day_bounds_utc(&utc_day)?;
    let by_bot = named_between(store, utc_start, utc_end, "bot_id")?;
    let by_routine = named_between(store, utc_start, utc_end, "routine_id")?;
    let mut caps = Vec::new();
    if !cfg.global.is_empty() {
        caps.push(cap_status("global", "all", utc.usd, utc.tokens, utc.unpriced_calls, &cfg.global, cfg.warn_percent));
    }
    for (id, cap) in &cfg.bots {
        let row = by_bot.iter().find(|r| r.id == *id);
        caps.push(cap_status(
            "bot", id, row.map_or(0.0, |r| r.usd), row.map_or(0, |r| r.tokens), row.map_or(0, |r| r.unpriced_calls), cap, cfg.warn_percent,
        ));
    }
    for (id, cap) in &cfg.routines {
        let row = by_routine.iter().find(|r| r.id == *id);
        caps.push(cap_status(
            "routine", id, row.map_or(0.0, |r| r.usd), row.map_or(0, |r| r.tokens), row.map_or(0, |r| r.unpriced_calls), cap, cfg.warn_percent,
        ));
    }
    let (state, usd_cap_incomplete) = cap_summary(caps.iter());
    Ok(SpendReport { day_utc: utc_day, day_local: local_day, utc, local, state, warn_percent: cfg.warn_percent, usd_cap_incomplete, caps, by_bot, by_routine })
}

fn cap_summary<'a>(caps: impl Iterator<Item = &'a CapStatus>) -> (GuardrailState, bool) {
    caps.fold((GuardrailState::Ok, false), |(state, incomplete), cap| {
        (worse(state, cap.state), incomplete || (cap.usd_cap.is_some() && cap.unpriced_calls > 0))
    })
}

pub(crate) fn evaluate_with_coverage(store: &Store, bot_id: &str, routine_id: Option<&str>) -> Result<(GuardrailState, bool)> {
    let report = report(store)?;
    Ok(cap_summary(report.caps.iter().filter(|cap| {
        cap.scope == "global"
            || (cap.scope == "bot" && cap.id == bot_id)
            || (cap.scope == "routine" && Some(cap.id.as_str()) == routine_id)
    })))
}

/// Soft-cap state for one bot and optional routine. Owner-authorized work still proceeds.
pub fn evaluate(store: &Store, bot_id: &str, routine_id: Option<&str>) -> Result<GuardrailState> {
    Ok(evaluate_with_coverage(store, bot_id, routine_id)?.0)
}

/// Soft caps never refuse a call. The return is always true; the state is for the screens.
pub fn allows_owner_call(_state: GuardrailState) -> bool {
    true
}

#[cfg(test)]
mod tests {
    use super::*;

    fn store() -> Store {
        Store::in_memory().unwrap()
    }

    fn event(bot: &str, routine: Option<&str>, provider: &str, model: &str, input: u64, output: u64, ts: i64) -> UsageEvent {
        UsageEvent {
            bot_id: bot.into(),
            routine_id: routine.map(str::to_string),
            provider: provider.into(),
            model: model.into(),
            input_tokens: input,
            output_tokens: output,
            estimated_cost_usd: 0.0,
            status: "ok".into(),
            ts,
        }
    }

    #[test]
    fn local_models_cost_nothing_and_published_prices_apply() {
        let s = store();
        assert_eq!(estimate_cost(&s, "ollama", "llama3", 1_000_000, 1_000_000).unwrap(), (0.0, true));
        assert_eq!(estimate_cost(&s, "mlx", "qwen", 10, 10).unwrap().0, 0.0);
        assert!(is_local_model("http:127.0.0.1", "llama3"));
        assert!(is_local_model("http:localhost", "llama3"));
        assert!(is_local_model("http:[::1]", "llama3"));
        assert!(is_local_model("http:::1", "llama3"));
        assert!(!is_local_model("http:remote.example", "llama3"));
        assert!(!is_local_model("http:remote.example", "ollama/llama3"));
        let (remote, priced) = estimate_cost(&s, "http:remote.example", "gpt-4o-mini", 1_000_000, 1_000_000).unwrap();
        assert!(priced);
        assert!(remote > 0.0, "{remote}");
        let (cost, priced) = estimate_cost(&s, "openai", "gpt-4o-mini", 1_000_000, 1_000_000).unwrap();
        assert!(priced);
        assert!((cost - 0.75).abs() < 1e-9, "{cost}");
        save_price(&s, "my-model", Some(TokenPrice { input: 1.0, output: 2.0 })).unwrap();
        assert_eq!(estimate_cost(&s, "http", "my-model", 1_000_000, 1_000_000).unwrap().0, 3.0);
        assert!(!estimate_cost(&s, "http", "unknown-model", 10, 10).unwrap().1);
    }

    #[test]
    fn prices_saved_at_the_same_time_all_stay() {
        let s = store();
        let start = std::sync::Barrier::new(2);
        std::thread::scope(|all| {
            for who in ["a", "b"] {
                let (s, start) = (&s, &start);
                all.spawn(move || {
                    start.wait();
                    (0..200).for_each(|n| save_price(s, &format!("{who}{n}"), Some(TokenPrice { input: 1.0, output: 2.0 })).unwrap());
                });
            }
        });
        assert_eq!(own_prices(&s).unwrap().len(), 400);
    }

    #[test]
    fn per_bot_and_per_routine_events_roll_up_by_utc_day() {
        let s = store();
        let day = "2026-12-27";
        let (start, _) = day_bounds_utc(day).unwrap();
        record(&s, event("scout", Some("digest"), "openai", "gpt-4o-mini", 1_000_000, 0, start + 10)).unwrap();
        record(&s, event("scout", Some("digest"), "openai", "gpt-4o-mini", 0, 1_000_000, start + 20)).unwrap();
        record(&s, event("heron", None, "ollama", "llama3", 500, 500, start + 30)).unwrap();
        record(&s, event("other", Some("mail"), "openai", "gpt-4o-mini", 1_000_000, 0, start + 86_400 + 10)).unwrap();
        let roll = rollup_utc(&s, day).unwrap();
        assert_eq!(roll.calls, 3);
        assert_eq!(roll.tokens, 1_000_000 + 1_000_000 + 1_000);
        assert!((roll.usd - 0.75).abs() < 1e-9, "{}", roll.usd);
        let report = report_on(&s, start + 100).unwrap();
        assert_eq!(report.by_bot.iter().find(|b| b.id == "scout").unwrap().calls, 2);
        assert_eq!(report.by_routine.iter().find(|b| b.id == "digest").unwrap().tokens, 2_000_000);
        assert!(report.by_bot.iter().all(|b| b.id != "other"));
    }

    #[test]
    fn unpriced_calls_follow_their_day_bot_routine_and_cap() {
        let s = store();
        let (start, end) = day_bounds_utc("2026-12-27").unwrap();
        let now = start + 43_200;
        let usd = SoftCap { usd: Some(3.0), tokens: None };
        save_config(&s, GuardrailConfig {
            global: usd.clone(),
            bots: BTreeMap::from([("local".into(), usd.clone()), ("remote".into(), usd.clone())]),
            routines: BTreeMap::from([("digest".into(), usd)]),
            ..Default::default()
        }).unwrap();
        save_price(&s, "metered", Some(TokenPrice { input: 1.0, output: 2.0 })).unwrap();
        record(&s, event("remote", Some("digest"), "http:provider.example", "missing-rate", 20, 5, now)).unwrap();
        record(&s, event("remote", None, "http:provider.example", "missing-rate", 3, 2, now)).unwrap();
        record(&s, event("remote", Some("digest"), "openai", "metered", 1_000_000, 0, now)).unwrap();
        record(&s, event("local", None, "ollama", "missing-rate", 10, 0, now)).unwrap();
        record(&s, event("local", None, "openrouter", "example/model:free", 10, 0, now)).unwrap();
        record(&s, event("remote", Some("digest"), "openai", "missing-rate", 1, 0, end + 86_400)).unwrap();

        let r = serde_json::to_value(report_on(&s, now).unwrap()).unwrap();
        for day in ["utc", "local"] {
            assert_eq!(r[day]["calls"], 5);
            assert_eq!(r[day]["tokens"], 1_000_050);
            assert_eq!(r[day]["usd"], 1.0);
            assert_eq!(r[day]["unpriced_calls"], 2);
        }
        let find = |key: &str, id: &str| r[key].as_array().unwrap().iter().find(|row| row["id"] == id).unwrap();
        assert_eq!(find("by_bot", "remote")["unpriced_calls"], 2);
        assert_eq!(find("by_bot", "local")["unpriced_calls"], 0);
        assert_eq!(find("by_routine", "digest")["unpriced_calls"], 1);
        for (id, count) in [("all", 2), ("local", 0), ("remote", 2), ("digest", 1)] {
            assert_eq!(find("caps", id)["unpriced_calls"], count);
        }
        assert_eq!(r["usd_cap_incomplete"], true);
        assert_eq!(r["state"], "Ok");
    }

    #[test]
    fn soft_caps_move_from_ok_to_warning_to_reached_without_blocking() {
        let s = store();
        save_config(
            &s,
            GuardrailConfig {
                global: SoftCap { usd: Some(1.0), tokens: None },
                bots: BTreeMap::from([("scout".into(), SoftCap { usd: None, tokens: Some(1_000) })]),
                routines: BTreeMap::from([("digest".into(), SoftCap { usd: Some(1.0), tokens: None })]),
                warn_percent: 80.0,
            },
        )
        .unwrap();
        let now = crate::util::now_ts();
        assert_eq!(evaluate(&s, "scout", Some("digest")).unwrap(), GuardrailState::Ok);
        record(&s, UsageEvent { estimated_cost_usd: 0.80, input_tokens: 100, output_tokens: 0, ts: now, ..event("scout", Some("digest"), "openai", "gpt-4o-mini", 100, 0, now) }).unwrap();
        assert_eq!(evaluate(&s, "scout", Some("digest")).unwrap(), GuardrailState::Warning);
        record(&s, UsageEvent { estimated_cost_usd: 0.20, input_tokens: 900, output_tokens: 0, ts: now, ..event("scout", Some("digest"), "openai", "gpt-4o-mini", 900, 0, now) }).unwrap();
        let state = evaluate(&s, "scout", Some("digest")).unwrap();
        assert_eq!(state, GuardrailState::SoftCapReached);
        assert!(allows_owner_call(state), "a soft cap does not stop an owner-authorized call");
        let report = report(&s).unwrap();
        assert_eq!(report.state, GuardrailState::SoftCapReached);
        assert!(report.caps.iter().any(|c| c.scope == "bot" && c.id == "scout" && c.state == GuardrailState::SoftCapReached));
    }

    #[test]
    fn a_bad_cap_is_refused_and_the_saved_one_stays() {
        let s = store();
        save_config(&s, GuardrailConfig { global: SoftCap { usd: Some(2.0), tokens: None }, ..Default::default() }).unwrap();
        assert!(save_config(&s, GuardrailConfig { warn_percent: 0.0, ..Default::default() }).is_err());
        assert!(save_config(&s, GuardrailConfig { global: SoftCap { usd: Some(-1.0), tokens: None }, ..Default::default() }).is_err());
        assert_eq!(config(&s).unwrap().global.usd, Some(2.0));
    }
}

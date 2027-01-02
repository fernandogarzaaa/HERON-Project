//! Trades. Each is worked out first, shown with its coin, side, amount, fee and total, and placed only
//! after the owner's yes to exactly that one. Pretend money comes first.
//!
//! An order is sent once. It names the worst price it accepts and is filled at once or not at all, so
//! the total on the card is the most it can come to and nothing stays open. When the exchange's answer is
//! lost, Heron asks what became of the order and never sends it again.

use super::exchange::{self, Filled, Order, Platform, Rules};
use super::net::{dec, Failed, Net, Req};
use super::{coin, settings, show, Dec};
use crate::config::Config;
use crate::store::Store;
use crate::tools::ToolCtx;
use crate::util::now_ts;
use anyhow::{anyhow, bail, Result};
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

pub const PLACE: &str = "place_crypto_trade";
/// The account with pretend money.
pub const PRACTICE: &str = "practice";
const PREVIEWS: &str = "crypto:previews";
const PURSE: &str = "crypto:practice";
/// How long a worked-out trade can be placed.
const VALID: i64 = 10 * 60;
const KEEP: usize = 500;
const A_DAY: i64 = 24 * 60 * 60;
/// An order whose answer was lost is looked up for this long before "never arrived" is believed.
const SETTLED_AFTER: i64 = 60;

/// A trade worked out to the last digit, before anyone said yes.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Preview {
    pub id: String,
    pub account: String,
    pub account_name: String,
    /// Whose market it is.
    pub platform: Platform,
    pub buy: bool,
    pub coin: String,
    pub quote: String,
    pub pair: String,
    pub amount: Dec,
    /// The price at the moment.
    pub price: Dec,
    /// The worst price the order accepts.
    pub limit: Dec,
    /// At the worst price, in the quote's money.
    pub fee: Dec,
    /// Buying: the most it costs, fee included. Selling: the least that comes in, after the fee.
    pub total: Dec,
    /// The trade in US dollars, for the limits.
    pub usd: Dec,
    pub at: i64,
}

impl Preview {
    /// No real money moves.
    pub fn pretend(&self) -> bool {
        self.account == PRACTICE || self.platform.pretend()
    }

    /// What the owner says yes to.
    pub fn card(&self) -> String {
        let (q, side) = (&self.quote, if self.buy { "Buy" } else { "Sell" });
        let money = if self.pretend() { "Practice trade. No real money moves." } else { "Real money." };
        let total = if self.buy { format!("Total: at most {} {q}", show(self.total)) } else { format!("Total: you get at least {} {q}", show(self.total)) };
        format!(
            "{money}\n{side}: {} {}\nAccount: {}\nPrice now: {} {q}, {} {} {q}\nFee: about {} {q}\n{total} (about {})\nIt is filled at once or not at all. What is not filled is cancelled.",
            show(self.amount), self.coin, self.account_name, show(self.price), if self.buy { "never above" } else { "never below" }, show(self.limit), show(self.fee), super::dollars(self.usd)
        )
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum State {
    /// On its way. One that stays so was cut off, and is treated as [`State::Unsure`].
    Sending,
    Done,
    /// The price had moved away, so nothing was traded.
    Nothing,
    Refused,
    /// The exchange did not say what became of it.
    Unsure,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Trade {
    #[serde(flatten)]
    pub what: Preview,
    pub state: State,
    /// What was really traded, and the money for it without the fee.
    pub filled: Dec,
    pub money: Dec,
    /// When it was placed.
    pub placed: i64,
    pub note: String,
}

impl Trade {
    /// What it takes from the limits: all of it until it is known to be less.
    fn counts(&self) -> Dec {
        match self.state {
            State::Sending | State::Unsure => self.what.usd,
            State::Done if self.what.amount > Dec::ZERO => self.what.usd * (self.filled / self.what.amount).min(Dec::ONE),
            _ => Dec::ZERO,
        }
    }

    pub fn told(&self) -> String {
        let (w, q) = (&self.what, &self.what.quote);
        let kind = if w.pretend() { "Practice trade" } else { "Trade" };
        match self.state {
            State::Done => {
                let part = if self.filled < w.amount { format!(" of {}", show(w.amount)) } else { String::new() };
                format!("{kind} done: {} {}{part} {} for {} {q}, before the fee.", if w.buy { "bought" } else { "sold" }, show(self.filled), w.coin, show(self.money))
            }
            State::Nothing => format!("{kind} not filled: the price had moved away. Nothing was traded."),
            State::Refused => format!("{kind} refused. {}", self.note),
            State::Sending | State::Unsure => format!("{} did not say what became of this trade. Heron does not send it again and keeps asking. Look in your account there before you trade again.", w.account_name),
        }
    }
}

/// What is asked for: an amount of the coin, or of the money to spend or get.
#[derive(Debug, Clone, Deserialize)]
pub struct Ask {
    pub account: String,
    pub buy: bool,
    pub coin: String,
    #[serde(default)]
    pub quote: String,
    pub amount: Option<Dec>,
    pub money: Option<Dec>,
}

pub fn trades(store: &Store, cfg: &Config) -> Result<Vec<Trade>> {
    super::load(store, cfg, super::TRADES)
}

/// The pretend money, by coin.
pub fn purse(store: &Store) -> BTreeMap<String, Dec> {
    store.kv_get(PURSE).and_then(|t| serde_json::from_str(&t).ok()).unwrap_or_else(purse_start)
}

pub fn refill(store: &Store) -> Result<()> {
    store.kv_delete(PURSE)
}

/// What real trades of the last 24 hours came to, in US dollars.
pub fn spent(all: &[Trade], now: i64) -> Dec {
    all.iter().filter(|t| !t.what.pretend() && t.placed > now - A_DAY).map(Trade::counts).sum()
}

pub fn practised(all: &[Trade]) -> bool {
    all.iter().any(|t| t.what.pretend() && t.state == State::Done)
}

/// Whether this trade may be placed now. Asked when it is worked out, and again when it is placed.
fn allowed(store: &Store, cfg: &Config, p: &Preview, all: &[Trade], now: i64) -> Result<()> {
    let s = settings(store);
    if s.stopped {
        bail!("Trading is stopped. You can start it again under Crypto on the Bills page.");
    }
    if store.kv_read("paused")?.is_some_and(|v| v == "1") {
        bail!("Heron is paused, so it places no trades.");
    }
    if p.pretend() {
        return Ok(());
    }
    let account = super::account(store, cfg, &p.account)?;
    if !s.live.contains(&account.id) {
        bail!("Real trades are off for {}. You can switch them on under Crypto on the Bills page.", account.name);
    }
    if !account.key_trades || !p.platform.trades() {
        bail!("The key for {} can only look. Connect one that may also trade.", account.name);
    }
    if !practised(all) {
        bail!("Make one practice trade first.");
    }
    if p.usd > s.per_trade {
        bail!("This trade comes to {}, above your limit of {} for one trade.", super::dollars(p.usd), super::dollars(s.per_trade));
    }
    let so_far = spent(all, now);
    if so_far + p.usd > s.per_day {
        bail!("This trade would bring the last 24 hours to {}, above your limit of {} for a day.", super::dollars(so_far + p.usd), super::dollars(s.per_day));
    }
    Ok(())
}

/// The best prices to buy and to sell at right now.
async fn best(net: &Net, platform: Platform, pair: &str) -> Result<(Dec, Dec)> {
    let (base, path) = match platform {
        Platform::Coins => ("https://api.coins.xyz", "/openapi/quote/v1"),
        Platform::Binance => ("https://api.binance.com", "/api/v3"),
        Platform::BinanceTest => ("https://testnet.binance.vision", "/api/v3"),
        _ => bail!("Heron only looks at {}. It can't trade there.", platform.name()),
    };
    let v = net.ask(platform.name(), Req::get(format!("{base}{path}/ticker/bookTicker?symbol={pair}"))).await?;
    let row = v.as_array().and_then(|a| a.iter().find(|r| r["symbol"] == pair)).unwrap_or(&v);
    match (dec(&row["askPrice"]), dec(&row["bidPrice"])) {
        (Ok(ask), Ok(bid)) if bid > Dec::ZERO && ask >= bid => Ok((ask, bid)),
        _ => bail!("{} has no buyers or sellers for this right now.", platform.name()),
    }
}

/// Down or up to a whole number of steps.
fn stepped(n: Dec, step: Dec, up: bool) -> Option<Dec> {
    let steps = n.checked_div(step)?;
    (if up { steps.ceil() } else { steps.floor() }).checked_mul(step)
}

/// The order for these prices and rules, without an id, an account or a time.
fn work_out(ask: &Ask, rules: &Rules, now: Dec, fee: Dec, dollar: Dec) -> Option<(Dec, Dec, Dec, Dec, Dec)> {
    let bound = now.checked_mul(if ask.buy { Dec::new(1005, 3) } else { Dec::new(995, 3) })?;
    // Rounded to the owner's side, but never past the price there is.
    let limit = stepped(bound, rules.tick, !ask.buy)?;
    let limit = if ask.buy { limit.max(now) } else { limit.min(now) };
    let one = Dec::ONE;
    let amount = match (ask.amount, ask.money) {
        (Some(a), None) => a,
        // Buying, the money covers the fee and the worst price too.
        (None, Some(m)) if ask.buy => m.checked_div(limit.checked_mul(one + fee)?)?,
        (None, Some(m)) => m.checked_div(now.checked_mul(one - fee)?)?,
        _ => return None,
    };
    let amount = stepped(amount, rules.step, false)?;
    let worst = amount.checked_mul(limit)?;
    let fee = worst.checked_mul(fee)?;
    let total = if ask.buy { worst + fee } else { worst - fee };
    let usd = (if ask.buy { total } else { amount.checked_mul(now)? }).checked_mul(dollar)?;
    Some((amount, limit, fee, total, usd))
}

/// Work out a trade and keep it for a few minutes. Nothing is placed.
pub async fn prepare(net: &Net, store: &Store, cfg: &Config, ask: &Ask) -> Result<Preview> {
    let practice = ask.account == PRACTICE;
    let account = if practice { None } else { Some(super::account(store, cfg, &ask.account)?) };
    let platform = match &account {
        None => Platform::Coins,
        Some(a) => a.exchange().ok_or_else(|| anyhow!("This is a wallet. Heron can prepare a swap for it, which you sign in the wallet yourself."))?,
    };
    if !platform.trades() {
        bail!("Heron only looks at {}. It can't trade there.", platform.name());
    }
    let quotes: &[&str] = if platform == Platform::Coins { &["PHP", "USDT"] } else { &["USDT", "USDC"] };
    let wanted = coin(&ask.coin).ok_or_else(|| anyhow!("Which coin? Use its short name, such as BTC."))?;
    let quote = if ask.quote.trim().is_empty() { quotes[0].to_string() } else { coin(&ask.quote).filter(|q| quotes.contains(&q.as_str())).ok_or_else(|| anyhow!("At {} Heron trades against {}.", platform.name(), quotes.join(" or ")))? };
    if ask.amount.is_some() == ask.money.is_some() || ask.amount.or(ask.money).is_some_and(|n| n <= Dec::ZERO) {
        bail!("Say how much: either an amount of the coin, or an amount of {quote}.");
    }
    let rules = exchange::rules(net, platform, &wanted, &quote).await?;
    let (to_buy, to_sell) = best(net, platform, &rules.pair).await?;
    let now = if ask.buy { to_buy } else { to_sell };
    let fee = match &account {
        // A usual fee for pretend trades.
        None => Dec::new(25, 4),
        Some(a) => {
            let key = super::run::key(cfg, a)?.ok_or_else(|| anyhow!("unknown_account"))?;
            exchange::fee(net, platform, &key, &rules.pair).await?.ok_or_else(|| anyhow!("{} did not say what the fee is, so Heron can't show you the total.", platform.name()))?
        }
    };
    let dollar = match quote.as_str() {
        "USDT" | "USDC" => Dec::ONE,
        q => exchange::worth(q, &exchange::prices(net, platform).await?).ok_or_else(|| anyhow!("Heron found no dollar price for {q}, so it can't check your limits."))?,
    };
    let (amount, limit, fee, total, usd) = work_out(ask, &rules, now, fee, dollar).ok_or_else(|| anyhow!("That amount can't be worked out."))?;
    if amount < rules.least || amount <= Dec::ZERO || amount * limit < rules.least_value {
        let least = rules.least.max(stepped(rules.least_value / limit, rules.step, true).unwrap_or_default());
        bail!("That is too little for {}. The least is {} {wanted}, about {} {quote}.", platform.name(), show(least), show((least * limit).round_dp(2)));
    }
    if amount > rules.most {
        bail!("That is too much for one order at {}.", platform.name());
    }
    let p = Preview {
        id: super::new_id(), account: ask.account.clone(), account_name: account.map_or_else(|| "Practice money".into(), |a| a.name), platform, buy: ask.buy, coin: wanted, quote, pair: rules.pair,
        amount, price: now, limit, fee, total, usd, at: now_ts(),
    };
    allowed(store, cfg, &p, &trades(store, cfg)?, p.at)?;
    if practice {
        pay(&mut purse(store), &p, p.amount, p.amount * p.limit)?;
    }
    super::edit(store, cfg, PREVIEWS, |all: &mut Vec<Preview>| {
        all.retain(|x| p.at - x.at < VALID);
        all.push(p.clone());
        Ok(())
    })?;
    Ok(p)
}

/// A worked-out trade that can still be placed.
pub fn preview(store: &Store, cfg: &Config, id: &str) -> Result<Preview> {
    let now = now_ts();
    super::load::<Preview>(store, cfg, PREVIEWS)?.into_iter().find(|p| p.id == id && (0..VALID).contains(&(now - p.at))).ok_or_else(|| anyhow!("This trade was placed already or is too old. Prepare it again."))
}

/// Move pretend money for so much of the coin.
fn pay(purse: &mut BTreeMap<String, Dec>, p: &Preview, amount: Dec, money: Dec) -> Result<()> {
    let fee = if p.amount * p.limit > Dec::ZERO { money * p.fee / (p.amount * p.limit) } else { Dec::ZERO };
    let (from, take, to, give) = if p.buy { (&p.quote, money + fee, &p.coin, amount) } else { (&p.coin, amount, &p.quote, money - fee) };
    let there = purse.entry(from.clone()).or_default();
    if *there < take {
        bail!("Your practice money has {} {from}, and this needs {}.", show(*there), show(take));
    }
    *there -= take;
    *purse.entry(to.clone()).or_default() += give;
    purse.retain(|_, n| *n > Dec::ZERO);
    Ok(())
}

/// Place a worked-out trade the owner said yes to. Once: its preview is gone before anything is sent.
pub async fn place(net: &Net, store: &Store, cfg: &Config, id: &str) -> Result<Trade> {
    static ONE: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());
    let _one = ONE.lock().await;
    let p = preview(store, cfg, id)?;
    // Read before the order is on record, so that a missing key leaves no doubtful trade behind.
    let key = if p.account == PRACTICE { None } else { super::run::key(cfg, &super::account(store, cfg, &p.account)?)? };
    super::edit(store, cfg, PREVIEWS, |all: &mut Vec<Preview>| {
        let before = all.len();
        all.retain(|x| x.id != p.id);
        if all.len() == before {
            bail!("This trade was placed already or is too old. Prepare it again.");
        }
        Ok(())
    })?;
    let now = now_ts();
    let mut trade = Trade { what: p.clone(), state: State::Sending, filled: Dec::ZERO, money: Dec::ZERO, placed: now, note: String::new() };
    // `allowed` reads the store, which the change below holds. Only this function adds trades, and one at a time
    // in this Heron; the limits are counted again inside the change, against another Heron on the same data.
    allowed(store, cfg, &p, &trades(store, cfg)?, now)?;
    let per_day = settings(store).per_day;
    super::edit(store, cfg, super::TRADES, |all: &mut Vec<Trade>| {
        if !p.pretend() && spent(all, now) + p.usd > per_day {
            bail!("This trade would go above your limit for a day.");
        }
        all.push(trade.clone());
        let extra = all.len().saturating_sub(KEEP);
        let mut n = 0;
        all.retain(|t| {
            n += 1;
            n > extra || t.placed > now - A_DAY || matches!(t.state, State::Sending | State::Unsure)
        });
        Ok(())
    })?;
    match &key {
        None => {
            let mut short = None;
            store.try_kv_update(PURSE, |old| {
                let mut all = old.and_then(|t| serde_json::from_str(&t).ok()).unwrap_or_else(purse_start);
                short = pay(&mut all, &p, p.amount, p.amount * p.price).err().map(|e| e.to_string());
                Ok(serde_json::to_string(&all)?)
            })?;
            match short {
                Some(why) => (trade.state, trade.note) = (State::Refused, why),
                None => (trade.state, trade.filled, trade.money) = (State::Done, p.amount, p.amount * p.price),
            }
        }
        Some(key) => {
            let order = order(&p);
            match exchange::place(net, p.platform, key, &order).await {
                Ok(f) if f.done => settle(&mut trade, &f),
                Ok(_) | Err(Failed::Unclear) => ask_again(net, key, &order, &mut trade).await,
                // Busy or timed out on their side: their own papers say it may still have gone through.
                Err(Failed::Refused { status, code, .. }) if status == 408 || matches!(code.as_str(), "-1006" | "-1007") => ask_again(net, key, &order, &mut trade).await,
                Err(why) => (trade.state, trade.note) = (State::Refused, format!("{}: {why}.", p.platform.name())),
            }
        }
    }
    keep(store, cfg, &trade)?;
    store.audit("crypto", "crypto.trade", &format!("{} {} {} {}", if p.pretend() { "practice" } else { "real" }, if p.buy { "buy" } else { "sell" }, show(p.amount), p.pair), "user-local", &format!("{:?}", trade.state));
    if key.is_some() && trade.state == State::Done {
        // What the trade changed is no news to the owner.
        let _ = super::run::refresh(net, store, cfg, &p.account, false).await;
    }
    Ok(trade)
}

fn purse_start() -> BTreeMap<String, Dec> {
    BTreeMap::from([("PHP".into(), Dec::from(100_000)), ("USDT".into(), Dec::from(1_000))])
}

fn order(p: &Preview) -> Order {
    Order { id: format!("heron{}", p.id), pair: p.pair.clone(), buy: p.buy, amount: p.amount, price: p.limit }
}

fn settle(trade: &mut Trade, f: &Filled) {
    (trade.filled, trade.money) = (f.amount, f.money);
    trade.state = if f.amount > Dec::ZERO { State::Done } else { State::Nothing };
}

async fn ask_again(net: &Net, key: &exchange::Key, order: &Order, trade: &mut Trade) {
    trade.state = State::Unsure;
    for _ in 0..2 {
        net.pause(2).await;
        if let Ok(Some(f)) = exchange::find(net, trade.what.platform, key, order).await {
            if f.done {
                return settle(trade, &f);
            }
        }
    }
}

fn keep(store: &Store, cfg: &Config, trade: &Trade) -> Result<()> {
    super::edit(store, cfg, super::TRADES, |all: &mut Vec<Trade>| {
        if let Some(t) = all.iter_mut().find(|t| t.what.id == trade.what.id) {
            *t = trade.clone();
        }
        Ok(())
    })
}

/// Ask what became of orders without a clear answer. It sends none.
pub async fn settle_unsure(net: &Net, store: &Store, cfg: &Config) -> Result<()> {
    if store.kv_read(super::TRADES)?.is_none() {
        return Ok(());
    }
    let now = now_ts();
    for mut t in trades(store, cfg)?.into_iter().filter(|t| matches!(t.state, State::Sending | State::Unsure) && now - t.placed >= SETTLED_AFTER) {
        if t.what.account == PRACTICE {
            (t.state, t.note) = (State::Refused, "Heron was closed before it was done.".into());
            keep(store, cfg, &t)?;
            continue;
        }
        let Some(key) = super::account(store, cfg, &t.what.account).ok().and_then(|a| super::run::key(cfg, &a).ok().flatten()) else { continue };
        match exchange::find(net, t.what.platform, &key, &order(&t.what)).await {
            Ok(Some(f)) if f.done => settle(&mut t, &f),
            // The exchange takes an order only within seconds of its time stamp, so one it does not know by now never arrived.
            Ok(None) => (t.state, t.note) = (State::Refused, "It never arrived at the exchange.".into()),
            _ => continue,
        }
        keep(store, cfg, &t)?;
        store.add_inbox("A trade is cleared up", &format!("{}: {}", t.what.account_name, t.told()))?;
    }
    Ok(())
}

/// Stop every trade, or allow them again. Only the page may allow them again.
pub fn stop(store: &Store, on: bool) -> Result<()> {
    super::change_settings(store, |s| s.stopped = on)?;
    store.audit("crypto", "crypto.stop", if on { "on" } else { "off" }, "user-local", "");
    Ok(())
}

/// Why a conversation may not place a trade at all, before anyone is asked. Only one the owner types at this
/// computer, and that holds nobody else's words, may.
pub fn refused(tool: &str, ctx: &ToolCtx) -> Option<String> {
    if tool != PLACE {
        return None;
    }
    let outside = ctx.tainted.load(std::sync::atomic::Ordering::SeqCst) || !matches!(ctx.store.kv_read(&format!("words_outside:{}", ctx.session_id)), Ok(None)) || crate::show::borrowed(&ctx.store, &ctx.session_id);
    if outside {
        return Some("this conversation holds content from outside, such as a web page or mail, so it can't place trades. The user can place the prepared trade under Crypto on the Bills page, or start a new conversation".into());
    }
    if ctx.from_phone || ctx.handed.is_some() || crate::capability_gate::session_surface(ctx) != crate::capability_gate::DESKTOP {
        return Some("trades are placed only in a conversation the user types at this computer".into());
    }
    if settings(&ctx.store).stopped {
        return Some("the user stopped all trading. Only they can start it again, under Crypto on the Bills page".into());
    }
    None
}

//! Looking at the accounts, and what Heron tells the owner by itself: a price they asked about, and an
//! amount that changed.

use super::net::Net;
use super::{exchange, settings, show, trade, wallet, Account, Dec, Holding, Place, Platform};
use crate::alerts::Priority;
use crate::app::App;
use crate::brief::NoticeKind;
use crate::config::Config;
use crate::store::Store;
use crate::util::now_ts;
use anyhow::{anyhow, bail, Result};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, HashMap};

const ALERTS: &str = "crypto:alerts";
const ALERTS_AT: &str = "crypto:alerts_at";
const LOOKED_AT: &str = "crypto:looked_at";
const MAX_ALERTS: usize = 50;
const PRICES_EVERY: i64 = 5 * 60;
const LOOK_EVERY: i64 = 15 * 60;

/// Read what is in an account.
pub async fn look(net: &Net, account: &mut Account, key: Option<&exchange::Key>) -> Result<()> {
    let (holdings, unknown) = match &account.place {
        Place::Exchange(p) => (exchange::holdings(net, *p, key.ok_or_else(|| anyhow!("The key for {} is gone. Connect it again.", p.name()))?).await?, 0),
        Place::Wallet { chain, address } => wallet::holdings(net, *chain, address).await?,
    };
    (account.holdings, account.unknown_tokens, account.at, account.problem) = (holdings, unknown, now_ts(), String::new());
    Ok(())
}

pub(super) fn key(cfg: &Config, account: &Account) -> Result<Option<exchange::Key>> {
    let Some(platform) = account.exchange() else { return Ok(None) };
    let text = cfg.vault_only_secret_checked(&super::key_name(&account.id))?.ok_or_else(|| anyhow!("The key for {} is gone. Connect it again.", platform.name()))?;
    serde_json::from_str(&text).map(Some).map_err(|_| anyhow!("The key for {} could not be read. Connect it again.", platform.name()))
}

fn totals(held: &[Holding]) -> BTreeMap<&str, (Dec, Option<Dec>)> {
    let mut out = BTreeMap::new();
    for h in held {
        let t = out.entry(h.coin.as_str()).or_insert((Dec::ZERO, Some(Dec::ZERO)));
        t.0 += h.amount;
        t.1 = t.1.zip(h.usd).map(|(a, b)| a + b);
    }
    out
}

/// What changed between two looks, in words. Changes worth less than half a dollar, as from interest, are left out.
fn changes(was: &[Holding], now: &[Holding]) -> Vec<String> {
    let (was, now) = (totals(was), totals(now));
    let coins: std::collections::BTreeSet<&str> = was.keys().chain(now.keys()).copied().collect();
    coins.into_iter().filter_map(|coin| {
        let (a, b) = (was.get(coin), now.get(coin));
        let by = b.map_or(Dec::ZERO, |t| t.0) - a.map_or(Dec::ZERO, |t| t.0);
        let each = [b, a].into_iter().flatten().find_map(|(n, usd)| usd.filter(|u| *u > Dec::ZERO && *n > Dec::ZERO).map(|u| u / n));
        let small = each.is_some_and(|p| by.abs().checked_mul(p).is_some_and(|usd| usd < Dec::new(5, 1)));
        (!by.is_zero() && !small).then(|| format!("{}{} {coin}", if by > Dec::ZERO { "+" } else { "" }, show(by)))
    }).collect()
}

/// Look at one account again and keep what was found. With `tell`, a change also goes into the inbox.
pub async fn refresh(net: &Net, store: &Store, cfg: &Config, id: &str, tell: bool) -> Result<(Account, Option<(String, String)>)> {
    let mut seen = super::account(store, cfg, id)?;
    let found = match key(cfg, &seen) {
        Ok(key) => look(net, &mut seen, key.as_ref()).await,
        Err(e) => Err(e),
    };
    if let Err(e) = found {
        seen.problem = e.to_string();
    }
    let mut kept = None;
    let mut news = None;
    super::edit(store, cfg, super::ACCOUNTS, |all: &mut Vec<Account>| {
        let a = all.iter_mut().find(|a| a.id == id).ok_or_else(|| anyhow!("unknown_account"))?;
        if seen.problem.is_empty() {
            let lines = if tell && a.at > 0 { changes(&a.holdings, &seen.holdings) } else { vec![] };
            if !lines.is_empty() {
                let more = lines.len().saturating_sub(6);
                let tail = if more > 0 { format!(" and {more} more") } else { String::new() };
                news = Some((format!("{} changed", a.name), format!("{}{tail}", lines[..lines.len() - more].join(", "))));
            }
            *a = seen.clone();
        } else {
            a.problem.clone_from(&seen.problem);
        }
        kept = Some(a.clone());
        Ok(())
    })?;
    if let Some((title, body)) = &news {
        store.add_inbox(title, body)?;
    }
    Ok((kept.ok_or_else(|| anyhow!("unknown_account"))?, news))
}

/// Past trades at an exchange. A wallet's are on its chain's own pages.
pub async fn history(net: &Net, store: &Store, cfg: &Config, id: &str) -> Result<Vec<exchange::Past>> {
    let a = super::account(store, cfg, id)?;
    match (a.exchange(), key(cfg, &a)?) {
        (Some(p), Some(key)) => exchange::history(net, p, &key, &a.holdings).await,
        _ => Ok(vec![]),
    }
}

/// A price the owner wants to hear about, once.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Alert {
    pub id: String,
    pub coin: String,
    pub above: bool,
    /// In US dollars.
    pub price: Dec,
    pub made: i64,
}

fn read_alerts(text: Option<String>) -> Result<Vec<Alert>> {
    text.map_or_else(|| Ok(vec![]), |t| serde_json::from_str(&t).map_err(|_| anyhow!("The price alerts on this computer could not be read.")))
}

pub fn alerts(store: &Store) -> Result<Vec<Alert>> {
    read_alerts(store.kv_read(ALERTS)?)
}

/// Add an alert. It needs a price now, so that a coin nobody has a price for is refused at once.
pub async fn add_alert(net: &Net, store: &Store, coin: &str, above: bool, price: Dec) -> Result<Alert> {
    let coin = super::coin(coin).ok_or_else(|| anyhow!("Which coin? Use its short name, such as BTC."))?;
    if price <= Dec::ZERO {
        bail!("Choose a price above zero.");
    }
    let now = price_now(net, &coin).await?;
    if (now >= price) == above {
        bail!("{coin} is at ${} now, so that is so already.", show(now));
    }
    let alert = Alert { id: super::new_id(), coin, above, price, made: now_ts() };
    store.try_kv_update(ALERTS, |old| {
        let mut all = read_alerts(old)?;
        if all.len() >= MAX_ALERTS {
            bail!("Heron keeps up to {MAX_ALERTS} price alerts. Remove one first.");
        }
        all.push(alert.clone());
        Ok(serde_json::to_string(&all)?)
    })?;
    Ok(alert)
}

pub fn remove_alert(store: &Store, id: &str) -> Result<()> {
    store.try_kv_update(ALERTS, |old| {
        let mut all = read_alerts(old)?;
        all.retain(|a| a.id != id);
        Ok(serde_json::to_string(&all)?)
    })?;
    Ok(())
}

/// Prices at Coins.ph, and at Kraken for coins it does not have.
async fn two_lists(net: &Net, coins: &[&str]) -> [HashMap<String, Dec>; 2] {
    let first = exchange::prices(net, Platform::Coins).await.unwrap_or_default();
    let missing = coins.iter().any(|c| exchange::worth(c, &first).is_none());
    [first, if missing { exchange::prices(net, Platform::Kraken).await.unwrap_or_default() } else { HashMap::new() }]
}

fn in_either(lists: &[HashMap<String, Dec>; 2], coin: &str) -> Option<Dec> {
    lists.iter().find_map(|l| exchange::worth(coin, l))
}

pub async fn price_now(net: &Net, coin: &str) -> Result<Dec> {
    in_either(&two_lists(net, &[coin]).await, coin).ok_or_else(|| anyhow!("Heron found no price for {coin} at Coins.ph or Kraken."))
}

fn due(store: &Store, key: &str, every: i64, now: i64) -> Result<bool> {
    let last: i64 = store.kv_get(key).and_then(|v| v.parse().ok()).unwrap_or(0);
    // A clock that was set back must not hold it forever.
    if (0..every).contains(&(now - last)) {
        return Ok(false);
    }
    store.kv_set(key, &now.to_string())?;
    Ok(true)
}

impl App {
    /// One look at prices and accounts, when they are due.
    pub async fn crypto_tick(&self) -> Result<()> {
        let (store, cfg, now) = (&self.store, self.cfg(), now_ts());
        let net = Net::of(&cfg);
        // An order without a clear answer is cleared up also while Heron is paused: it places nothing.
        trade::settle_unsure(&net, store, &cfg).await?;
        if self.paused() {
            return Ok(());
        }
        let waiting = alerts(store)?;
        if !waiting.is_empty() && due(store, ALERTS_AT, PRICES_EVERY, now)? {
            let coins: Vec<&str> = waiting.iter().map(|a| a.coin.as_str()).collect();
            let lists = two_lists(&net, &coins).await;
            for a in &waiting {
                let Some(price) = in_either(&lists, &a.coin).filter(|p| if a.above { *p >= a.price } else { *p <= a.price }) else { continue };
                let told = store.kv_update_telling(ALERTS, |old| {
                    let mut all = read_alerts(old)?;
                    let before = all.len();
                    all.retain(|x| x.id != a.id);
                    // Gone: the owner removed it while the prices were read.
                    let there = all.len() < before;
                    Ok(there.then_some((serde_json::to_string(&all)?, format!("{} is {} ${}", a.coin, if a.above { "above" } else { "below" }, show(a.price)), format!("It was at ${} just now. This alert is done.", show(price)))))
                })?;
                if let Some((title, body)) = told {
                    self.notify(&cfg, &title, &body, NoticeKind::Other, Priority::Normal);
                }
            }
        }
        if settings(store).tell_changes && due(store, LOOKED_AT, LOOK_EVERY, now)? {
            for a in super::accounts(store, &cfg)? {
                if let (_, Some((title, body))) = refresh(&net, store, &cfg, &a.id, true).await? {
                    self.notify(&cfg, &title, &body, NoticeKind::Other, Priority::Normal);
                }
            }
        }
        Ok(())
    }
}

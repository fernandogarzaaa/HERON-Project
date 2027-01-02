//! Crypto accounts: what the owner has on exchanges and in wallets, alerts, and trades they approve.
//!
//! Exchanges are read through their official interface with a key the owner made there, and wallets by
//! their public address. Heron never asks for a seed phrase or a private key, refuses a key that may
//! withdraw, and sends no order without a yes to exactly that order. See docs/designs/crypto.md.

pub mod exchange;
pub mod market;
pub mod net;
pub mod run;
pub mod swap;
pub mod tool;
pub mod trade;
pub mod wallet;

use crate::config::Config;
use crate::store::Store;
use anyhow::{anyhow, bail, Result};
pub use exchange::Platform;
pub use rust_decimal::Decimal as Dec;
use serde::{de::DeserializeOwned, Deserialize, Serialize};
use wallet::Chain;

const ACCOUNTS: &str = "crypto:accounts";
const TRADES: &str = "crypto:trades";
const SETTINGS: &str = "crypto:settings";
const MAX_ACCOUNTS: usize = 20;

/// Where an account is.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Place {
    Exchange(Platform),
    Wallet { chain: Chain, address: String },
}

/// One coin in an account.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Holding {
    pub coin: String,
    pub amount: Dec,
    /// Worth in US dollars, when a price was found.
    pub usd: Option<Dec>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Account {
    pub id: String,
    pub name: String,
    pub place: Place,
    /// The key may place orders.
    #[serde(default)]
    pub key_trades: bool,
    #[serde(default)]
    pub holdings: Vec<Holding>,
    /// Tokens nobody has vouched for. They are counted and nothing else, because many are bait.
    #[serde(default)]
    pub unknown_tokens: usize,
    /// When the holdings were read. 0 for never.
    #[serde(default)]
    pub at: i64,
    /// Why the last look failed, or empty.
    #[serde(default)]
    pub problem: String,
}

impl Account {
    pub fn usd(&self) -> Dec {
        self.holdings.iter().filter_map(|h| h.usd).sum()
    }

    pub fn exchange(&self) -> Option<Platform> {
        match self.place {
            Place::Exchange(p) => Some(p),
            Place::Wallet { .. } => None,
        }
    }
}

/// What the owner allows. None of it can be changed from a conversation, except stopping.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct Settings {
    /// Conversations may look at the accounts.
    pub in_chat: bool,
    /// Tell the owner when an amount in an account changes.
    pub tell_changes: bool,
    /// No trade of any kind, pretend ones included.
    pub stopped: bool,
    /// Accounts where real orders may be placed, each after a yes.
    pub live: Vec<String>,
    /// The most one trade may come to, in US dollars.
    pub per_trade: Dec,
    /// The most all real trades of 24 hours may come to.
    pub per_day: Dec,
}

impl Default for Settings {
    fn default() -> Self {
        Settings { in_chat: false, tell_changes: false, stopped: false, live: vec![], per_trade: Dec::from(20), per_day: Dec::from(50) }
    }
}

/// Settings that can't be read stop trading: an unread limit is no limit.
pub fn settings(store: &Store) -> Settings {
    store.kv_read(SETTINGS).map(read_settings).unwrap_or_else(|_| Settings { stopped: true, ..Settings::default() })
}

fn read_settings(text: Option<String>) -> Settings {
    text.map_or_else(Settings::default, |t| serde_json::from_str(&t).unwrap_or_else(|_| Settings { stopped: true, ..Settings::default() }))
}

pub fn change_settings(store: &Store, how: impl FnOnce(&mut Settings)) -> Result<Settings> {
    let mut out = Settings::default();
    store.try_kv_update(SETTINGS, |old| {
        out = read_settings(old);
        how(&mut out);
        if out.per_trade < Dec::ONE || out.per_day > Dec::from(1_000_000) {
            bail!("Choose limits between $1 and $1,000,000.");
        }
        if out.per_trade > out.per_day {
            bail!("The limit for one trade can't be above the limit for a day.");
        }
        Ok(serde_json::to_string(&out)?)
    })?;
    Ok(out)
}

const SHUT: &str = "The crypto accounts on this computer could not be opened.";

fn open<T: DeserializeOwned>(key: &str, sealed: Option<String>) -> Result<Vec<T>> {
    let Some(sealed) = sealed else { return Ok(vec![]) };
    let text = crate::fieldcrypt::try_open(key, &sealed).ok();
    text.and_then(|t| serde_json::from_str(&t).ok()).ok_or_else(|| anyhow!(SHUT))
}

/// A list kept sealed with the database's key. One that can't be opened is an error and never "empty".
fn load<T: DeserializeOwned>(store: &Store, cfg: &Config, name: &str) -> Result<Vec<T>> {
    open(&Config::database_key(&cfg.home)?, store.kv_read(name)?)
}

/// Change such a list in one step, also against another Heron on the same data.
fn edit<T: Serialize + DeserializeOwned, R>(store: &Store, cfg: &Config, name: &str, how: impl FnOnce(&mut Vec<T>) -> Result<R>) -> Result<R> {
    let key = Config::database_key(&cfg.home)?;
    let mut out = None;
    store.try_kv_update(name, |old| {
        let mut all = open(&key, old)?;
        out = Some(how(&mut all)?);
        crate::fieldcrypt::seal(&key, &serde_json::to_string(&all)?).map_err(|()| anyhow!("The crypto accounts could not be saved."))
    })?;
    out.ok_or_else(|| anyhow!(SHUT))
}

pub fn accounts(store: &Store, cfg: &Config) -> Result<Vec<Account>> {
    load(store, cfg, ACCOUNTS)
}

pub fn account(store: &Store, cfg: &Config, id: &str) -> Result<Account> {
    accounts(store, cfg)?.into_iter().find(|a| a.id == id).ok_or_else(|| anyhow!("unknown_account"))
}

/// Where an account's key is kept: the system's password store, and nowhere else.
pub(crate) fn key_name(id: &str) -> String {
    format!("crypto_key_{id}")
}

pub(crate) fn new_id() -> String {
    uuid::Uuid::new_v4().simple().to_string()[..12].to_string()
}

/// Connect an exchange. The key is tried first, and kept only when it can do no more than it needs to.
pub async fn connect_exchange(net: &net::Net, store: &Store, cfg: &Config, platform: Platform, key: exchange::Key) -> Result<Account> {
    if !cfg.vault_available() {
        bail!("Heron keeps exchange keys only in the system's password store, and there is none here.");
    }
    let key = key.tidy(platform)?;
    let may = exchange::check_key(net, platform, &key).await?;
    let mut account = Account { id: new_id(), name: platform.name().into(), place: Place::Exchange(platform), key_trades: may.trade, holdings: vec![], unknown_tokens: 0, at: 0, problem: String::new() };
    run::look(net, &mut account, Some(&key)).await?;
    cfg.store_vault_only_secret(&key_name(&account.id), &serde_json::to_string(&key)?)?;
    let added = add(store, cfg, account.clone());
    if added.is_err() {
        let _ = cfg.delete_vault_only_secret(&key_name(&account.id));
    }
    added.map(|()| account)
}

/// Add a wallet by its public address.
pub async fn add_wallet(net: &net::Net, store: &Store, cfg: &Config, address: &str, chain: Option<Chain>, name: &str) -> Result<Account> {
    let (chain, address) = wallet::read_address(address, chain)?;
    let name = crate::hidden_text::strip(name).0.split_whitespace().collect::<Vec<_>>().join(" ");
    if wallet::looks_secret(&name) || name.chars().count() > 40 {
        bail!("Choose a short name for the wallet.");
    }
    let name = if name.is_empty() { format!("{} wallet", chain.name()) } else { name };
    let mut account = Account { id: new_id(), name, place: Place::Wallet { chain, address }, key_trades: false, holdings: vec![], unknown_tokens: 0, at: 0, problem: String::new() };
    run::look(net, &mut account, None).await?;
    add(store, cfg, account.clone())?;
    Ok(account)
}

fn add(store: &Store, cfg: &Config, account: Account) -> Result<()> {
    edit(store, cfg, ACCOUNTS, |all: &mut Vec<Account>| {
        if all.len() >= MAX_ACCOUNTS {
            bail!("Heron keeps up to {MAX_ACCOUNTS} accounts. Remove one first.");
        }
        if matches!(account.place, Place::Wallet { .. }) && all.iter().any(|a| a.place == account.place) {
            bail!("This wallet is there already.");
        }
        all.push(account);
        Ok(())
    })
}

/// Remove an account and its key. The key goes first: a key without an account would be forgotten.
pub fn remove(store: &Store, cfg: &Config, id: &str) -> Result<()> {
    if account(store, cfg, id)?.exchange().is_some() {
        cfg.delete_vault_only_secret(&key_name(id))?;
    }
    change_settings(store, |s| s.live.retain(|l| l != id))?;
    edit(store, cfg, ACCOUNTS, |all: &mut Vec<Account>| {
        all.retain(|a| a.id != id);
        Ok(())
    })
}

/// A coin's short name as anyone may have written it: capital letters and digits only, so that a token's
/// maker can't put words into it.
pub fn coin(raw: &str) -> Option<String> {
    let name = raw.trim().trim_start_matches('$').to_ascii_uppercase();
    ((1..=12).contains(&name.len()) && name.bytes().all(|b| b.is_ascii_alphanumeric())).then_some(name)
}

/// An amount without needless zeros.
pub fn show(amount: Dec) -> String {
    let rounded = if amount.abs() >= Dec::from(1000) { amount.round_dp(2) } else { amount.round_dp(8) };
    rounded.normalize().to_string()
}

/// "$1234.50", for text.
pub fn dollars(usd: Dec) -> String {
    format!("${:.2}", usd.round_dp(2))
}

#[cfg(test)]
pub(crate) mod tests;

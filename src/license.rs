//! Whether Heron has been bought: one purchase, made before the first job, that covers the Mac and iPhone apps.
//!
//! Heron is not sold until a shop is named in [`LIVE`]. Without one, nothing here blocks anything.
//!
//! The rules (docs/license.md):
//! - Only the start of new AI work waits for a purchase. Reading, searching, exporting, undoing,
//!   backing up and deleting never ask, and work that has started is never cut short.
//! - A bought Heron needs no connection. It asks the shop every two weeks whether the purchase still
//!   stands, and no answer changes nothing, however long it lasts.
//! - Only the shop saying "no such purchase", again at least a week after the first time, ends one.
//! - Anything that cannot be read counts as allowed: a damaged value must not lock anyone out.
//!
//! The key goes to the shop and nowhere else. The computer's name is not sent.

use crate::store::Store;
use anyhow::{bail, Context, Result};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

/// The name people see where Heron is sold, and what it costs. Both are written only here.
pub const PRODUCT: &str = "Heron Pro";
pub const PRICE: &str = "$50";

const DAY: i64 = 86_400;
/// How long a purchase is taken as standing before the shop is asked again.
const CHECK_EVERY: i64 = 14 * DAY;
/// How long after a first "no such purchase" a second one counts.
const DOUBT: i64 = 7 * DAY;

const EARLY: &str = "license_early";
const PURCHASE: &str = "license_purchase";
const TOLD: &str = "license_told_ended";

/// Where Heron is sold. Polar is the seller and keeps the keys (docs/license.md).
#[derive(Debug, Clone)]
pub struct Shop {
    pub api: String,
    pub organization: String,
    /// The license-key benefit, so a key for something else sold there does not open Heron.
    pub benefit: String,
    pub buy_url: String,
    /// Whoever used Heron before this moment keeps it free.
    pub early_before: i64,
    /// Purchases here are pretend.
    pub test: bool,
}

/// The real shop. None: Heron is not sold yet, and everything works. None of these values is secret.
const LIVE: Option<LiveShop> = None;

struct LiveShop {
    organization: &'static str,
    benefit: &'static str,
    buy_url: &'static str,
    early_before: i64,
}

/// The shop this Heron asks, if it is sold here. The Mac app is what is sold: a Heron on Linux or
/// Windows, such as one on a server, asks for nothing. Builds for development can name a test shop
/// in the environment; a release build never looks there, or a pretend purchase would open it.
fn shop(_store: &Store) -> Option<Shop> {
    #[cfg(test)]
    if let Some(api) = _store.kv_get("test_shop") {
        return Some(Shop { api, organization: "org".into(), benefit: "heron".into(), buy_url: "https://shop.example/heron".into(), early_before: _store.kv_get("test_early_before").map_or(1_000, |v| v.parse().unwrap()), test: true });
    }
    if cfg!(debug_assertions) {
        if let Ok(organization) = std::env::var("HERON_TEST_SHOP") {
            let var = |name: &str| std::env::var(name).unwrap_or_default();
            let api = var("HERON_TEST_SHOP_API");
            return Some(Shop {
                api: if api.is_empty() { "https://sandbox-api.polar.sh".into() } else { api },
                organization,
                benefit: var("HERON_TEST_SHOP_BENEFIT"),
                buy_url: var("HERON_TEST_SHOP_URL"),
                early_before: 0,
                test: true,
            });
        }
    }
    LIVE.filter(|_| cfg!(target_os = "macos")).map(|s| Shop { api: "https://api.polar.sh".into(), organization: s.organization.into(), benefit: s.benefit.into(), buy_url: s.buy_url.into(), early_before: s.early_before, test: false })
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Source {
    Website,
    Apple,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
struct Purchase {
    source: Source,
    /// The license key, or Apple's id of the purchase.
    key: String,
    /// This computer's place among those the key is used on. Empty for Apple.
    #[serde(default)]
    activation: String,
    /// When the shop last said it stands.
    checked: i64,
    /// When the shop first said it does not, if it has not taken that back.
    #[serde(default)]
    refused: Option<i64>,
    #[serde(default)]
    ended: bool,
}

#[derive(Debug, Clone, PartialEq)]
pub enum State {
    /// Heron is not sold here.
    NotSold,
    /// Used Heron before it was sold.
    Early,
    ToBuy,
    Bought { source: Source, refused: bool },
    /// Refunded or canceled.
    Ended,
}

impl State {
    pub fn works(&self) -> bool {
        !matches!(self, State::ToBuy | State::Ended)
    }

    fn id(&self) -> &'static str {
        match self {
            State::NotSold => "not_sold",
            State::Early => "early",
            State::ToBuy => "to_buy",
            State::Bought { .. } => "bought",
            State::Ended => "ended",
        }
    }

    pub fn message(&self) -> String {
        match self {
            State::NotSold => format!("{PRODUCT} is free to use."),
            State::Early => format!("You used Heron before it was sold, so {PRODUCT} stays free for you."),
            State::ToBuy => format!("{PRODUCT} costs {PRICE}, once, for Mac and iPhone, and you can get your money back for 30 days. Buy it to start your first job."),
            State::Bought { refused: true, .. } => "The shop says this purchase was refunded or canceled. If that's wrong, contact support within a week. Until then everything works.".into(),
            State::Bought { source: Source::Website, .. } => "Bought. It works without a connection too.".into(),
            State::Bought { source: Source::Apple, .. } => "Bought on your iPhone. It works without a connection too.".into(),
            State::Ended => "This purchase was refunded or canceled, so new work waits. Everything you have here stays open to you.".into(),
        }
    }
}

fn purchase(store: &Store) -> Result<Option<Purchase>> {
    store.kv_read(PURCHASE)?.filter(|v| !v.is_empty()).map(|raw| serde_json::from_str(&raw).context("the saved purchase could not be read")).transpose()
}

fn save(store: &Store, p: &Purchase) -> Result<()> {
    store.kv_set(PURCHASE, &serde_json::to_string(p)?)
}

/// Settled the first time it is asked and then kept, since old conversations can be deleted.
fn early(store: &Store, shop: &Shop) -> Result<bool> {
    if let Some(known) = store.kv_read(EARLY)? {
        return Ok(known == "1");
    }
    let early = store.first_conversation_at()?.is_some_and(|at| at < shop.early_before);
    store.kv_set(EARLY, if early { "1" } else { "0" })?;
    Ok(early)
}

fn read_state(store: &Store) -> Result<State> {
    let Some(shop) = shop(store) else { return Ok(State::NotSold) };
    let bought = purchase(store)?;
    if let Some(p) = bought.as_ref().filter(|p| !p.ended) {
        return Ok(State::Bought { source: p.source, refused: p.refused.is_some() });
    }
    if early(store, &shop)? {
        return Ok(State::Early);
    }
    Ok(if bought.is_some() { State::Ended } else { State::ToBuy })
}

pub fn state(store: &Store) -> State {
    read_state(store).unwrap_or_else(|e| {
        eprintln!("heron: the license could not be read, so nothing is held: {e:#}");
        State::NotSold
    })
}

/// New AI work waits for a purchase.
pub fn blocks(store: &Store) -> bool {
    !state(store).works()
}

/// New AI work was refused because Heron is not bought, or no longer is. A paired phone can read this,
/// and Apple allows no outside price or shop link there, so it names neither.
#[derive(Debug, Clone, PartialEq)]
pub struct LicenseNeeded;

impl std::fmt::Display for LicenseNeeded {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{PRODUCT} needs a license before it can start new work. To go on, open Settings › General in the Mac app, or run `heron license`.")
    }
}

impl std::error::Error for LicenseNeeded {}

/// Whether new AI work may start.
pub fn check(store: &Store) -> std::result::Result<(), LicenseNeeded> {
    if blocks(store) { Err(LicenseNeeded) } else { Ok(()) }
}

/// What a schedule shows while it waits, on a paired phone too.
pub const JOB_WAITING: &str = "Waiting for you: Heron needs a license to run this. See Settings › General on your computer.";

/// The inbox note for a purchase that ended, once.
pub fn note_when_ended(store: &Store) -> Option<(String, String)> {
    let state = state(store);
    if state != State::Ended || store.kv_read(TOLD).ok()?.is_some() {
        return None;
    }
    store.kv_set(TOLD, "1").ok()?;
    Some(("Your purchase ended".into(), format!("{} Scheduled jobs wait, and none is deleted. See Settings › General.", state.message())))
}

pub fn describe(store: &Store) -> Value {
    let state = state(store);
    let shop = shop(store);
    let bought = purchase(store).ok().flatten();
    json!({
        "state": state.id(), "works": state.works(), "message": state.message(),
        "name": PRODUCT, "price": PRICE,
        "buy_url": shop.as_ref().map(|s| s.buy_url.clone()).unwrap_or_default(), "test": shop.is_some_and(|s| s.test),
        "source": bought.as_ref().map(|p| p.source),
        "key_hint": bought.filter(|p| p.source == Source::Website).map(|p| hint(&p.key)),
    })
}

fn hint(key: &str) -> String {
    let tail: Vec<char> = key.chars().rev().take(4).collect();
    format!("…{}", tail.into_iter().rev().collect::<String>())
}

// ---------- the shop ----------

enum Answer {
    Yes(Value),
    /// The shop knows no such key, place or purchase.
    No,
    /// The key is known but may not be used here: every place is taken, or it was turned off.
    NotHere,
}

/// Errors are for everything that is not an answer: no connection, a proxy's page, a fault there.
async fn ask(store: &Store, shop: &Shop, action: &str, body: Value) -> Result<Answer> {
    let url = format!("{}/v1/customer-portal/license-keys/{action}", shop.api);
    let host = url::Url::parse(&url)?.host_str().unwrap_or_default().to_string();
    let bytes = body.to_string().len() as i64;
    crate::egress::record(store, crate::egress::Note { host: &host, surface: "license", agent: "", session_id: "", bytes, allowed: true, approval_id: "" });
    let client = reqwest::Client::builder().redirect(reqwest::redirect::Policy::none()).timeout(std::time::Duration::from_secs(20)).build()?;
    let reply = client.post(url).header("Polar-Version", "2026-10").json(&body).send().await.map_err(|e| e.without_url())?;
    let status = reply.status().as_u16();
    let answer: Value = reply.json().await.unwrap_or(Value::Null);
    let error = answer["error"].as_str().unwrap_or_default();
    match (status, error) {
        (200, _) if answer["id"].is_string() => Ok(Answer::Yes(answer)),
        (204, _) => Ok(Answer::Yes(Value::Null)),
        (404, "ResourceNotFound") => Ok(Answer::No),
        (403, "NotPermitted") => Ok(Answer::NotHere),
        _ => bail!("the shop answered {status}"),
    }
}

const UNREACHABLE: &str = "The shop can't be reached. Check your connection and try again.";
const BAD_KEY: &str = "That key was not found. Copy it again from your purchase email.";

/// Use a key bought on the website on this computer.
pub async fn activate(store: &Store, key: &str) -> Result<()> {
    let key = key.trim();
    let Some(shop) = shop(store) else { bail!("{PRODUCT} is free to use, so it needs no key.") };
    if key.is_empty() || key.len() > 200 || !key.chars().all(|c| c.is_ascii_graphic()) {
        bail!(BAD_KEY);
    }
    let before = purchase(store).ok().flatten().filter(|p| p.source == Source::Website);
    if let Some(p) = before.as_ref().filter(|p| p.key == key) {
        // Already has a place here, so it does not take another.
        if let Answer::Yes(_) = validate(store, &shop, p).await.context(UNREACHABLE)? {
            return stands(store, p.clone());
        }
    }
    let label = format!("Mac added {}", chrono::Local::now().format("%b %-d, %Y"));
    let got = match ask(store, &shop, "activate", json!({"key": key, "organization_id": shop.organization, "label": label})).await.context(UNREACHABLE)? {
        Answer::Yes(got) => got,
        Answer::No => bail!(BAD_KEY),
        Answer::NotHere => bail!("That key can't be used here. It was refunded, or it is already on as many computers as it allows. Remove it from one of them, then try again."),
    };
    let new = Purchase { source: Source::Website, key: key.into(), activation: got["id"].as_str().unwrap_or_default().into(), checked: 0, refused: None, ended: false };
    // The key is good. Whether it is a key for Heron is a second question.
    match validate(store, &shop, &new).await {
        Ok(Answer::Yes(_)) => {}
        answer => {
            let _ = release(store, &shop, &new).await;
            match answer {
                Ok(_) => bail!("That key is for something else, not {PRODUCT}."),
                Err(e) => return Err(e.context(UNREACHABLE)),
            }
        }
    }
    if let Err(e) = stands(store, new.clone()) {
        let _ = release(store, &shop, &new).await;
        return Err(e);
    }
    if let Some(old) = before.filter(|p| p.key != key) {
        let _ = release(store, &shop, &old).await;
    }
    Ok(())
}

async fn validate(store: &Store, shop: &Shop, p: &Purchase) -> Result<Answer> {
    let mut body = json!({"key": p.key, "organization_id": shop.organization, "activation_id": p.activation});
    if !shop.benefit.is_empty() {
        body["benefit_id"] = json!(shop.benefit);
    }
    ask(store, shop, "validate", body).await
}

async fn release(store: &Store, shop: &Shop, p: &Purchase) -> Result<Answer> {
    ask(store, shop, "deactivate", json!({"key": p.key, "organization_id": shop.organization, "activation_id": p.activation})).await
}

fn stands(store: &Store, p: Purchase) -> Result<()> {
    save(store, &Purchase { checked: crate::util::now_ts(), refused: None, ended: false, ..p })?;
    store.kv_delete(TOLD)
}

/// Take the key off this computer, so it can be used on another.
pub async fn remove(store: &Store) -> Result<()> {
    let Some(p) = purchase(store)? else { bail!("No key is used here.") };
    if p.source == Source::Apple {
        bail!("This was bought on your iPhone, so there is no key to move. Pair the iPhone with the other Mac instead.");
    }
    if let Some(shop) = shop(store) {
        // Without the shop's word the place would stay taken, and the key would be gone from here.
        if let Answer::NotHere = release(store, &shop, &p).await.context(UNREACHABLE)? {
            bail!("The shop did not take the key off this computer. Try again later.");
        }
    }
    store.kv_delete(PURCHASE)
}

/// Ask the shop whether the purchase still stands, when that is due. Called every few hours.
pub async fn refresh(store: &Store) {
    if let Err(e) = refresh_at(store, crate::util::now_ts()).await {
        eprintln!("heron: the purchase could not be checked, so it counts as standing: {e:#}");
    }
}

async fn refresh_at(store: &Store, now: i64) -> Result<()> {
    let (Some(shop), Some(p)) = (shop(store), purchase(store)?) else { return Ok(()) };
    // `checked` in the future: the clock was set back since.
    let due = p.refused.is_some() || !(0..CHECK_EVERY).contains(&(now - p.checked));
    if p.source != Source::Website || p.ended || !due {
        return Ok(());
    }
    let answer = validate(store, &shop, &p).await?;
    // The key may have been removed or replaced while the shop was thinking.
    if purchase(store)?.as_ref() != Some(&p) {
        return Ok(());
    }
    let next = match answer {
        Answer::Yes(_) => Purchase { checked: now, refused: None, ..p },
        Answer::No | Answer::NotHere => match p.refused {
            Some(first) if now - first >= DOUBT => Purchase { ended: true, ..p },
            Some(first) if first <= now => return Ok(()),
            _ => Purchase { refused: Some(now), ..p },
        },
    };
    save(store, &next)
}

/// What a paired iPhone says about the purchase made in its app. The phone has checked Apple's
/// signature; the Mac takes the word of a phone its owner paired.
#[derive(Debug, Clone, Deserialize)]
pub struct ApplePurchase {
    /// Apple's original transaction id.
    pub transaction: String,
    /// Refunded, or taken back by Apple.
    #[serde(default)]
    pub revoked: bool,
}

pub fn apple_purchase(store: &Store, said: &ApplePurchase) -> Result<()> {
    if said.transaction.is_empty() || said.transaction.len() > 64 || !said.transaction.chars().all(|c| c.is_ascii_alphanumeric()) {
        bail!("That is not a purchase.");
    }
    let have = purchase(store)?;
    if let Some(p) = have.as_ref().filter(|p| p.source == Source::Apple && p.key == said.transaction) {
        return if said.revoked { save(store, &Purchase { ended: true, ..p.clone() }) } else { stands(store, p.clone()) };
    }
    // A purchase that works is never replaced by another.
    if said.revoked || have.is_some_and(|p| !p.ended) {
        return Ok(());
    }
    stands(store, Purchase { source: Source::Apple, key: said.transaction.clone(), activation: String::new(), checked: 0, refused: None, ended: false })
}

#[cfg(test)]
mod tests;

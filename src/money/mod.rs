//! Bills and subscriptions: what renews, what got dearer and what is due, from the owner's mail.
//!
//! A model reads the mail and reports facts. Each one is checked in [`read`] before it is kept, and
//! everything the owner sees (the price, the next date, whether it went up) is worked out here from the
//! kept facts, never by the model. Heron pays, cancels and sends nothing. See docs/designs/bills.md.

pub mod read;
pub mod run;
pub mod statement;
pub mod tool;

use crate::followups::read::unattended;
use crate::store::Store;
use anyhow::{bail, Context, Result};
use chrono::{Datelike, Duration, Months, NaiveDate};
use serde::{Deserialize, Serialize};

const ITEMS: &str = "money:items";
const SETTINGS: &str = "money:settings";
/// Rows kept. The ones seen longest ago go first.
const KEEP: usize = 300;
/// Facts kept for one row, the newest.
const KEEP_FACTS: usize = 14;
const DAY: i64 = 86_400;
/// How far ahead "coming up" looks.
const AHEAD_DAYS: i64 = 30;
/// A yearly payment and the end of a trial are told at least this early.
const EARLY_DAYS: i64 = 7;
/// An expected charge that has not come by then is no longer expected.
const LATE_CHARGE_DAYS: i64 = 10;
/// A bill this long past its day is no longer brought up.
const OVERDUE_DAYS: i64 = 30;
/// A dearer charge counts as news for this long.
const NEWS_DAYS: i64 = 45;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Money {
    /// Hundredths, whatever the currency.
    pub cents: i64,
    /// Three letters, such as USD.
    pub currency: String,
}

impl Money {
    /// "USD 12.99", for text a model or a notice carries.
    pub fn text(&self) -> String {
        let (whole, rest) = (self.cents / 100, self.cents % 100);
        if rest == 0 { format!("{} {whole}", self.currency) } else { format!("{} {whole}.{rest:02}", self.currency) }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Every {
    Week,
    Month,
    Quarter,
    Year,
}

impl Every {
    fn after(self, day: NaiveDate) -> NaiveDate {
        match self {
            Every::Week => day + Duration::days(7),
            Every::Month => day + Months::new(1),
            Every::Quarter => day + Months::new(3),
            Every::Year => day + Months::new(12),
        }
    }

    fn a_month(self, cents: i64) -> i64 {
        match self {
            Every::Week => cents * 52 / 12,
            Every::Month => cents,
            Every::Quarter => cents / 3,
            Every::Year => cents / 12,
        }
    }

    /// What two charges this many days apart suggest.
    fn between(days: i64) -> Option<Every> {
        match days {
            6..=8 => Some(Every::Week),
            26..=35 => Some(Every::Month),
            85..=97 => Some(Every::Quarter),
            350..=380 => Some(Every::Year),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum What {
    /// Money was taken or paid.
    Charge,
    /// It renews on a day.
    Renews,
    /// A free trial ends on a day.
    Trial,
    /// The owner has to pay by a day.
    Due,
    /// The price changes.
    Price,
    /// The company confirmed that it is cancelled.
    Cancelled,
}

/// One thing one mail said.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Fact {
    pub what: What,
    pub amount: Option<Money>,
    /// The old price, when a mail about a new price names it.
    pub before: Option<Money>,
    pub every: Option<Every>,
    /// YYYY-MM-DD.
    pub day: Option<String>,
    /// When the mail came.
    pub at: i64,
    /// The words it came from, exactly.
    pub quote: String,
    pub subject: String,
    /// The mail source and message.
    pub origin: String,
    pub reference: String,
    /// The owner's mail server confirmed who sent it.
    #[serde(default)]
    pub checked: bool,
    /// The address it came from. Empty on facts kept before this was recorded.
    #[serde(default)]
    pub address: String,
}

/// A fact with what is needed to find its row.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Found {
    pub name: String,
    pub address: String,
    pub fact: Fact,
}

/// One subscription or bill.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Bill {
    pub id: String,
    /// The company or service, as its mail names it.
    pub name: String,
    /// The address its newest mail came from.
    pub address: String,
    pub facts: Vec<Fact>,
    /// The owner said that it is theirs.
    #[serde(default)]
    pub mine: bool,
    /// The owner said that it is not theirs. Kept, so it does not come back.
    #[serde(default)]
    pub hidden: bool,
    /// When the owner sent the cancellation.
    #[serde(default)]
    pub asked_to_cancel: Option<i64>,
    /// When it ended, as the owner or the company said.
    #[serde(default)]
    pub ended: Option<i64>,
    /// When the owner said that it ended. A mail that says so can go again with its account.
    #[serde(default)]
    pub ended_by_owner: Option<i64>,
    /// Events the owner has dealt with, by [`Event::key`].
    #[serde(default)]
    pub settled: Vec<String>,
    /// Events the owner was told about.
    #[serde(default)]
    pub told: Vec<String>,
    #[serde(default)]
    pub draft: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Happens {
    Renews,
    TrialEnds,
    Due,
    /// The price went up, or will.
    Dearer,
    /// Money was taken after it was cancelled.
    ChargedAfterEnd,
    /// A mail says it is cancelled, and nothing confirms who sent it.
    SaysCancelled,
}

/// Something that may need the owner.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Event {
    pub what: Happens,
    /// YYYY-MM-DD. For a price that went up already, the day it did.
    pub day: String,
    pub amount: Option<Money>,
    pub before: Option<Money>,
    /// Heron counted on from the last charge; no mail named the day.
    pub guessed: bool,
}

impl Event {
    pub fn key(&self) -> String {
        let what = serde_json::to_value(self.what).ok().and_then(|v| v.as_str().map(str::to_string)).unwrap_or_default();
        match (&self.what, &self.amount) {
            // The day of a guessed or announced price may move; the price is what the owner dealt with.
            (Happens::Dearer, Some(m)) => format!("{what} {}", m.text()),
            _ => format!("{what} {}", self.day),
        }
    }

    fn date(&self) -> Option<NaiveDate> {
        parse_day(&self.day)
    }
}

/// What the kept facts add up to, on one day.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct View {
    pub subscription: bool,
    pub amount: Option<Money>,
    pub every: Option<Every>,
    pub last_paid: Option<String>,
    /// What needs the owner now or within [`AHEAD_DAYS`], the soonest first. Settled ones are left out.
    pub events: Vec<Event>,
    /// The next renewal or bill, however far away.
    pub next: Option<Event>,
}

fn parse_day(day: &str) -> Option<NaiveDate> {
    NaiveDate::parse_from_str(day, "%Y-%m-%d").ok()
}

pub(crate) fn day_of(at: i64) -> NaiveDate {
    chrono::DateTime::from_timestamp(at, 0).unwrap_or_default().with_timezone(&chrono::Local).date_naive()
}

impl Bill {
    fn newest(&self, want: impl Fn(&Fact) -> bool) -> Option<&Fact> {
        self.facts.iter().filter(|f| want(f)).max_by_key(|f| f.at)
    }

    fn charges(&self) -> Vec<&Fact> {
        let mut all: Vec<&Fact> = self.facts.iter().filter(|f| f.what == What::Charge).collect();
        all.sort_by_key(|f| f.at);
        all
    }

    /// The day a charge was made: the one its mail names, else the day the mail came.
    fn charged_on(f: &Fact) -> NaiveDate {
        f.day.as_deref().and_then(parse_day).unwrap_or_else(|| day_of(f.at))
    }

    pub fn closed(&self) -> bool {
        self.hidden || self.ended.is_some()
    }

    /// Whether it is a subscription or a bill at all. One payment alone may be a purchase: it is kept,
    /// and counts once a second one shows that it comes back.
    pub fn counts(&self) -> bool {
        !self.hidden && (self.every().is_some() || self.facts.iter().any(|f| f.what != What::Charge))
    }

    /// The owner has not said they know it, and it has not proved itself: one mail only, or a name that is
    /// not the sender's own. Anyone can write "PayPal" from a domain of theirs.
    pub fn is_new(&self) -> bool {
        let (first, last) = (self.facts.iter().map(|f| f.at).min(), self.facts.iter().map(|f| f.at).max());
        // Two mails on the same day may be one trick.
        !self.mine && (first.zip(last).is_none_or(|(a, b)| b - a < EARLY_DAYS * DAY) || !read::name_fits(&self.name, &self.address))
    }

    /// Take in whether a new fact ends it or takes it up again. Mail is not read in order, so a newer mail
    /// may be here already.
    fn follow(&mut self, fact: &Fact) {
        let again = |f: &Fact| matches!(f.what, What::Renews | What::Trial);
        if fact.what == What::Cancelled && fact.checked && !self.facts.iter().any(|f| f.at > fact.at && again(f)) {
            self.ended = Some(self.ended.unwrap_or(fact.at).min(fact.at));
        } else if again(fact) && self.ended.is_some_and(|end| fact.at > end) {
            self.ended = None;
            self.ended_by_owner = None;
        }
    }

    /// Forget what one mail account said, and work out again from the rest whether it ended and whose
    /// address is the newest. What the owner said stays.
    fn leave(&mut self, origin: &str) {
        let (gone, left): (Vec<Fact>, Vec<Fact>) = std::mem::take(&mut self.facts).into_iter().partition(|f| f.origin == origin);
        // An end that no mail gave is the owner's, also on rows from before that was recorded.
        let by_mail = |at: i64| gone.iter().chain(&left).any(|f| f.what == What::Cancelled && f.at == at);
        let owners = self.ended_by_owner.or(self.ended.filter(|at| !by_mail(*at)));
        // One that is not ended now stays so: the owner may have said that it goes on.
        if self.ended.is_some() {
            self.ended = owners;
            for fact in &left {
                self.follow(fact);
                self.facts.push(fact.clone());
            }
            self.ended = owners.or(self.ended);
        }
        self.facts = left;
        if let Some(address) = self.facts.last().map(|f| f.address.clone()).filter(|a| !a.is_empty()) {
            self.address = address;
        }
    }

    /// Where a cancellation could go. Empty when nobody reads that address.
    pub fn write_to(&self) -> &str {
        if unattended(&self.address) { "" } else { &self.address }
    }

    fn every(&self) -> Option<Every> {
        let charges = self.charges();
        // Charges that came are better proof than a word in a mail.
        let seen = charges.windows(2).last().and_then(|w| {
            let cents = |f: &Fact| f.amount.as_ref().map_or(0, |m| m.cents);
            let (low, high) = (cents(w[0]).min(cents(w[1])), cents(w[0]).max(cents(w[1])));
            // Two very different sums are two purchases.
            Every::between((Self::charged_on(w[1]) - Self::charged_on(w[0])).num_days()).filter(|_| high <= low * 2)
        });
        seen.or_else(|| self.newest(|f| f.every.is_some()).and_then(|f| f.every))
    }

    pub fn view(&self, now: i64) -> View {
        let today = day_of(now);
        let every = self.every();
        let charges = self.charges();
        let last = charges.last().copied();
        let subscription = self.facts.iter().any(|f| matches!(f.what, What::Renews | What::Trial | What::Price | What::Cancelled)) || (every.is_some() && !self.facts.iter().any(|f| f.what == What::Due));
        let new_price = self.newest(|f| f.what == What::Price && f.amount.is_some());
        let in_force = |f: &Fact| f.day.as_deref().and_then(parse_day).is_none_or(|d| d <= today);
        let amount = self
            .newest(|f| f.amount.is_some() && (f.what != What::Price || in_force(f)) && f.what != What::Trial)
            .or_else(|| self.newest(|f| f.amount.is_some()))
            .and_then(|f| f.amount.clone());

        let mut events = vec![];
        let mut next = None;
        if self.ended.is_none() {
            if let Some(f) = self.newest(|f| f.what == What::Due && f.day.is_some()) {
                let day = f.day.clone().unwrap_or_default();
                let paid = last.is_some_and(|c| c.at > f.at);
                let paid = paid || self.settled.contains(&format!("due {day}"));
                if !paid && parse_day(&day).is_some_and(|d| (today - d).num_days() <= OVERDUE_DAYS) {
                    next = Some(Event { what: Happens::Due, day, amount: f.amount.clone(), before: None, guessed: false });
                }
            }
            let named = |what: What, happens: Happens| {
                let f = self.newest(|f| f.what == what && f.day.is_some())?;
                let day = f.day.as_deref().and_then(parse_day).filter(|d| *d >= today)?;
                Some(Event { what: happens, day: day.to_string(), amount: f.amount.clone().or_else(|| if what == What::Renews { amount.clone() } else { None }), before: None, guessed: false })
            };
            let renews = [named(What::Renews, Happens::Renews), named(What::Trial, Happens::TrialEnds)].into_iter().flatten().min_by_key(|e| e.day.clone());
            let guess = || {
                let (every, last) = (every.filter(|_| subscription)?, last?);
                let day = every.after(Self::charged_on(last));
                ((today - day).num_days() <= LATE_CHARGE_DAYS).then(|| Event { what: Happens::Renews, day: day.to_string(), amount: amount.clone(), before: None, guessed: true })
            };
            next = next.or(renews).or_else(guess);
            // A plain monthly payment comes round all the time. It is on its row, and no news.
            let routine = |e: &Event| e.what == Happens::Renews && matches!(every, Some(Every::Week | Every::Month));
            events.extend(next.clone().filter(|e| !routine(e)));
            events.extend(self.dearer(new_price, &charges, today).filter(|_| subscription));
            if let Some(f) = self.newest(|f| f.what == What::Cancelled && !f.checked).filter(|c| now - c.at <= NEWS_DAYS * DAY && !self.facts.iter().any(|f| f.at > c.at && matches!(f.what, What::Renews | What::Trial))) {
                events.push(Event { what: Happens::SaysCancelled, day: day_of(f.at).to_string(), amount: None, before: None, guessed: false });
            }
        } else if let (Some(ended), Some(last)) = (self.ended, last) {
            // The mail about a last charge may cross the one that ends it.
            if last.at > ended + DAY && Self::charged_on(last) > day_of(ended) {
                events.push(Event { what: Happens::ChargedAfterEnd, day: Self::charged_on(last).to_string(), amount: last.amount.clone(), before: None, guessed: false });
            }
        }
        events.retain(|e| !self.settled.contains(&e.key()) && e.date().is_some_and(|d| (d - today).num_days() <= AHEAD_DAYS || e.what == Happens::Dearer));
        events.sort_by_key(|e| e.day.clone());
        View { subscription, amount, every, last_paid: last.map(|f| Self::charged_on(f).to_string()), events, next }
    }

    /// A price that went up. The comparison is made here, between amounts that stand in the mails.
    fn dearer(&self, announced: Option<&Fact>, charges: &[&Fact], today: NaiveDate) -> Option<Event> {
        let up = |before: &Money, now: &Money| before.currency == now.currency && now.cents > before.cents;
        let event = |day: NaiveDate, before: &Money, now: &Money| Event { what: Happens::Dearer, day: day.to_string(), amount: Some(now.clone()), before: Some(before.clone()), guessed: false };
        if let Some(f) = announced {
            let day = f.day.as_deref().and_then(parse_day).unwrap_or_else(|| day_of(f.at));
            let paid = charges.iter().rev().find(|c| c.at < f.at).and_then(|c| c.amount.as_ref());
            if let (Some(now), Some(before)) = (&f.amount, f.before.as_ref().or(paid)) {
                if up(before, now) && (today - day).num_days() <= NEWS_DAYS {
                    return Some(event(day, before, now));
                }
            }
        }
        let [.., a, b] = charges else { return None };
        // A yearly charge after a monthly one is another plan, not a dearer one.
        let same_plan = a.every.is_none() || b.every.is_none() || a.every == b.every;
        let (before, now) = (a.amount.as_ref()?, b.amount.as_ref()?);
        let day = Self::charged_on(b);
        // Two charges close together are two purchases.
        let apart = (day - Self::charged_on(a)).num_days() >= 6;
        (same_plan && apart && up(before, now) && (today - day).num_days() <= NEWS_DAYS).then(|| event(day, before, now))
    }

    /// Whether it is time to tell the owner about it.
    fn time_to_tell(&self, e: &Event, view: &View, now: i64, days: u8) -> bool {
        let early = matches!(e.what, Happens::TrialEnds) || (e.what == Happens::Renews && view.every == Some(Every::Year));
        let lead = if early { EARLY_DAYS.max(days.into()) } else { days.into() };
        let close = matches!(e.what, Happens::Dearer | Happens::ChargedAfterEnd | Happens::SaysCancelled) || e.date().is_some_and(|d| (d - day_of(now)).num_days() <= lead);
        close && !self.hidden && !self.told.contains(&e.key())
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct Settings {
    /// Look for bills in the mail.
    pub on: bool,
    /// Days before a day the owner is told.
    pub days: u8,
    /// Conversations may look at the statements the owner added. What is found goes to the AI model.
    pub statements: bool,
    /// Look for statements that banks and wallets sent by mail.
    pub statements_mail: bool,
}

impl Default for Settings {
    fn default() -> Self {
        Settings { on: false, days: 3, statements: false, statements_mail: false }
    }
}

pub fn settings(store: &Store) -> Settings {
    store.kv_get(SETTINGS).and_then(|t| serde_json::from_str(&t).ok()).unwrap_or_default()
}

pub fn save_settings(store: &Store, s: &Settings) -> Result<()> {
    if !(1..=14).contains(&s.days) {
        bail!("Choose between 1 and 14 days.");
    }
    store.kv_set(SETTINGS, &serde_json::to_string(s)?)
}

pub fn list(store: &Store) -> Vec<Bill> {
    store.kv_get(ITEMS).and_then(|t| serde_json::from_str(&t).ok()).unwrap_or_default()
}

pub fn get(store: &Store, id: &str) -> Result<Bill> {
    list(store).into_iter().find(|b| b.id == id).context("unknown_bill")
}

/// Change the rows in one step, so a pass and the owner's click cannot undo each other.
fn edit<T>(store: &Store, how: impl FnOnce(&mut Vec<Bill>) -> T) -> Result<T> {
    let mut out = None;
    store.kv_update(ITEMS, |old| {
        let old = old.unwrap_or_default();
        let mut items: Vec<Bill> = match serde_json::from_str(&old) {
            Ok(items) => items,
            Err(_) if old.is_empty() => vec![],
            // Rows this version cannot read are left as they are.
            Err(_) => return old,
        };
        out = Some(how(&mut items));
        serde_json::to_string(&items).unwrap_or(old)
    })?;
    out.context("The bills on this computer could not be read.")
}

/// Change the rows and put the note `how` gives in the inbox, both or neither. With no note, nothing changes.
fn edit_telling(store: &Store, how: impl FnOnce(&mut Vec<Bill>) -> Option<(String, String)>) -> Result<Option<(String, String)>> {
    store.kv_update_telling(ITEMS, |old| {
        // Rows this version cannot read are left as they are.
        let Some(mut items) = old.and_then(|t| serde_json::from_str::<Vec<Bill>>(&t).ok()) else { return Ok(None) };
        let Some((title, body)) = how(&mut items) else { return Ok(None) };
        Ok(Some((serde_json::to_string(&items)?, title, body)))
    })
}

pub fn change(store: &Store, id: &str, how: impl FnOnce(&mut Bill)) -> Result<Bill> {
    edit(store, |items| {
        items.iter_mut().find(|b| b.id == id).map(|b| {
            how(b);
            b.clone()
        })
    })?
    .context("unknown_bill")
}

/// One name is the other with more words: "Netflix" and "Netflix Premium".
fn same_name(a: &str, b: &str) -> bool {
    let (a, b) = (crate::followups::plain(a), crate::followups::plain(b));
    let within = |short: &str, long: &str| !short.is_empty() && format!(" {long} ").contains(&format!(" {short} "));
    within(&a, &b) || within(&b, &a)
}

/// Put facts with their rows, and make the rows that are missing.
pub fn add(store: &Store, found: Vec<Found>) -> Result<()> {
    if found.is_empty() {
        return Ok(());
    }
    edit(store, |items| {
        for Found { name, address, fact } in found {
            let sender = read::sender_key(&address);
            let row = items.iter().position(|b| read::sender_key(&b.address) == sender && same_name(&b.name, &name));
            let row = match row {
                Some(i) => &mut items[i],
                None => {
                    items.push(Bill { id: uuid::Uuid::new_v4().simple().to_string()[..12].to_string(), name, address: address.clone(), facts: vec![], mine: false, hidden: false, asked_to_cancel: None, ended: None, ended_by_owner: None, settled: vec![], told: vec![], draft: String::new() });
                    items.last_mut().expect("just added")
                }
            };
            if row.facts.iter().any(|f| f.what == fact.what && f.origin == fact.origin && f.reference == fact.reference) {
                continue;
            }
            let fact = Fact { address: address.clone(), ..fact };
            if row.facts.iter().all(|f| f.at <= fact.at) {
                row.address = address;
            }
            row.follow(&fact);
            row.facts.push(fact);
            row.facts.sort_by_key(|f| f.at);
            let extra = row.facts.len().saturating_sub(KEEP_FACTS);
            row.facts.drain(..extra);
        }
        let seen = |b: &Bill| b.facts.iter().map(|f| f.at).max().unwrap_or(0);
        items.sort_by_key(|b| (!b.mine, std::cmp::Reverse(seen(b))));
        items.truncate(KEEP);
    })
}

/// Forget what came from a mail account that was disconnected.
pub fn forget_origin(store: &Store, origin: &str) -> Result<()> {
    edit(store, |items| {
        for b in items.iter_mut().filter(|b| b.facts.iter().any(|f| f.origin == origin)) {
            b.leave(origin);
        }
        items.retain(|b| !b.facts.is_empty());
    })?;
    run::start_over(store)
}

/// Remove every row and start over, as the owner asked.
pub fn forget_all(store: &Store) -> Result<()> {
    store.kv_delete(ITEMS)?;
    run::start_over(store)
}

/// What the subscriptions come to in a month, for each currency. Bills that vary are left out.
pub fn a_month(bills: &[Bill], now: i64) -> Vec<Money> {
    let mut sums: Vec<Money> = vec![];
    for b in bills.iter().filter(|b| b.counts() && !b.closed() && !b.is_new()) {
        let v = b.view(now);
        // Nothing expected any more: it seems to have stopped.
        let (true, Some(next), Some(m), Some(every)) = (v.subscription, &v.next, v.amount, v.every) else { continue };
        // A free trial costs nothing yet.
        if next.what == Happens::TrialEnds {
            continue;
        }
        let cents = every.a_month(m.cents);
        match sums.iter_mut().find(|s| s.currency == m.currency) {
            Some(s) => s.cents += cents,
            None => sums.push(Money { cents, currency: m.currency }),
        }
    }
    sums.sort_by_key(|m| std::cmp::Reverse(m.cents));
    sums
}

/// The owner has dealt with what a row shows now: paid it, or keeps it at the new price. With `active`,
/// they answered only the question whether it is cancelled.
pub fn settle(store: &Store, id: &str, active: bool, now: i64) -> Result<Bill> {
    change(store, id, |b| {
        let keys: Vec<String> = b.view(now).events.iter().filter(|e| (e.what == Happens::SaysCancelled) == active).map(Event::key).collect();
        b.settled.extend(keys);
        let extra = b.settled.len().saturating_sub(40);
        b.settled.drain(..extra);
        b.mine = true;
    })
}

/// "5 January 2027", for a notice and for the model that writes a draft.
pub(crate) fn day_text(day: &str) -> String {
    parse_day(day).map(|d| format!("{} {}", d.format("%-d %B"), d.year())).unwrap_or_default()
}

#[cfg(test)]
pub(crate) mod tests;

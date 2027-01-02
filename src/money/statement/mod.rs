//! Statements of banks and e-wallets that the owner chose, read on this computer.
//!
//! Philippine banks and wallets let no ordinary app in, and GCash and Maya forbid robots. What they do give
//! every customer is a statement. Heron reads one without a model, keeps its rows sealed with the
//! database's key, and keeps neither the file nor its password. See docs/designs/statements.md.

pub mod mail;
pub mod read;
pub mod tool;

use crate::config::Config;
use crate::my_files::extract::{self, Unread};
use crate::store::Store;
use anyhow::{anyhow, bail, Result};
use chrono::{Datelike, NaiveDate};
use serde::{Deserialize, Serialize};
use std::path::Path;
use std::sync::Mutex;

/// One entry for each account.
const ACCOUNTS: &str = "money:statement:";
pub const MAX_FILE: usize = 15_000_000;
const MAX_ACCOUNTS: usize = 30;
/// Rows kept for one account. The oldest go first.
const KEEP_ROWS: usize = 20_000;
const MAX_NAME: usize = 40;
const LOCKED: &str = "This file is locked. Type its password.";
const WRONG_PASSWORD: &str = "That password doesn't open this file.";
/// Two files added at once must not undo each other.
static ONE: Mutex<()> = Mutex::new(());

/// Banks and wallets by name, and how their statements call them.
pub const KNOWN: &[(&str, &[&str])] = &[
    ("GCash", &["gcash", "g xchange"]),
    ("Maya", &["maya", "paymaya", "maya bank"]),
    ("GrabPay", &["grabpay", "grab pay"]),
    ("ShopeePay", &["shopeepay", "shopee pay"]),
    ("BDO", &["bdo", "banco de oro"]),
    ("BPI", &["bpi", "bank of the philippine islands"]),
    ("Metrobank", &["metrobank", "metropolitan bank"]),
    ("UnionBank", &["unionbank", "union bank"]),
    ("Landbank", &["landbank", "land bank"]),
    ("GoTyme", &["gotyme"]),
    ("MariBank", &["maribank", "seabank"]),
    ("Security Bank", &["security bank", "securitybank"]),
    ("RCBC", &["rcbc", "rizal commercial banking"]),
    ("PNB", &["pnb", "philippine national bank"]),
    ("China Bank", &["china bank", "chinabank", "china banking"]),
    ("EastWest", &["eastwest", "east west"]),
    ("PSBank", &["psbank", "philippine savings bank"]),
    ("DBP", &["dbp", "development bank of the philippines"]),
    ("CIMB", &["cimb"]),
    ("Tonik", &["tonik"]),
    ("UNO", &["uno digital bank", "unobank"]),
];

/// One movement of money.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Row {
    pub day: NaiveDate,
    /// Hundredths: above zero came in, below zero went out.
    pub cents: i64,
    pub balance: Option<i64>,
    pub what: String,
    /// Which way it went is known. Otherwise it is shown, and counted nowhere.
    pub sure: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Account {
    pub id: String,
    pub name: String,
    pub currency: String,
    /// The oldest first.
    pub rows: Vec<Row>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize)]
pub struct Month {
    /// YYYY-MM.
    pub month: String,
    pub money_in: i64,
    pub money_out: i64,
    pub rows: usize,
}

impl Account {
    /// What came in and went out, the newest month first.
    pub fn months(&self) -> Vec<Month> {
        let mut out: Vec<Month> = vec![];
        for r in self.rows.iter().rev() {
            let month = format!("{}-{:02}", r.day.year(), r.day.month());
            if out.last().is_none_or(|m| m.month != month) {
                out.push(Month { month, ..Month::default() });
            }
            let m = out.last_mut().expect("just added");
            m.rows += 1;
            match r.cents {
                _ if !r.sure => {}
                c if c > 0 => m.money_in += c,
                c => m.money_out -= c,
            }
        }
        out
    }

    /// Put in the rows of another file. Files overlap, and two equal payments on one day are two payments,
    /// so a row counts as often as the file that has it most.
    fn take(&mut self, new: Vec<Row>) -> usize {
        let same = |a: &Row, b: &Row| a.day == b.day && a.cents.abs() == b.cents.abs() && (a.balance.is_none() || b.balance.is_none() || a.balance == b.balance);
        let mut taken = vec![false; self.rows.len()];
        let mut added = vec![];
        for row in new {
            let from = self.rows.partition_point(|r| r.day < row.day);
            let old = (from..self.rows.len()).take_while(|i| self.rows[*i].day == row.day).find(|i| !taken[*i] && same(&self.rows[*i], &row));
            match old {
                Some(i) => {
                    taken[i] = true;
                    // The first row of one file may be in the middle of the other, where its way is known.
                    if row.sure && !self.rows[i].sure {
                        self.rows[i] = row;
                    }
                }
                None => added.push(row),
            }
        }
        let count = added.len();
        self.rows.extend(added);
        self.rows.sort_by_key(|r| r.day);
        let extra = self.rows.len().saturating_sub(KEEP_ROWS);
        self.rows.drain(..extra);
        count
    }
}

/// What the owner gave.
pub struct File<'a> {
    pub bytes: Vec<u8>,
    /// The file's own name, for its kind and, when nothing else says it, its bank.
    pub name: &'a str,
    pub password: &'a str,
    /// Which account it is, when the owner said so.
    pub account: &'a str,
}

/// What came of it.
#[derive(Debug, PartialEq, Eq, Serialize)]
pub struct Added {
    pub id: String,
    pub account: String,
    pub added: usize,
    /// Rows that were there already.
    pub known: usize,
    pub skipped: usize,
    pub unsure: usize,
    pub adds_up: bool,
}

fn parse(file: &File) -> Result<read::Statement> {
    let extension = Path::new(file.name).extension().map(|e| e.to_string_lossy().to_lowercase()).unwrap_or_default();
    let read = if file.bytes.starts_with(b"%PDF") {
        let lines = extract::pdf_lines(file.bytes.clone(), file.password).map_err(|why| match why {
            Unread::Locked if file.password.is_empty() => anyhow!(LOCKED),
            Unread::Locked => anyhow!(WRONG_PASSWORD),
            Unread::NoText => anyhow!("This PDF holds only pictures, so Heron can't read it. Download the statement again instead of scanning it."),
            Unread::TooSlow => anyhow!("This file took too long to read. Choose a shorter period."),
            _ => anyhow!("Heron couldn't open this file."),
        })?;
        read::lines(&lines)
    } else if matches!(extension.as_str(), "csv" | "tsv" | "txt") {
        read::csv(&extract::text(&file.bytes).map_err(|_| anyhow!("Heron couldn't open this file."))?)
    } else {
        bail!("Choose a PDF or a CSV file.");
    };
    read.map_err(anyhow::Error::msg)
}

/// The account's name as the owner typed it, or as the file says it.
fn name_of(file: &File, read: &read::Statement) -> Result<String> {
    let typed = crate::hidden_text::strip(file.account).0.split_whitespace().collect::<Vec<_>>().join(" ");
    if typed.chars().count() > MAX_NAME {
        bail!("Choose a shorter name for the account.");
    }
    if typed.chars().filter(char::is_ascii_digit).count() > 6 {
        bail!("Use a name for the account, not its number.");
    }
    let name = if typed.is_empty() { read.issuer.or_else(|| read::issuer(file.name)).map(str::to_string) } else { Some(typed) };
    name.ok_or_else(|| anyhow!("Heron can't tell whose statement this is. Type the name of the account and add it again."))
}

/// Read a statement and keep its rows. The file and its password are not kept.
pub fn add(store: &Store, home: &Path, file: &File) -> Result<Added> {
    if file.bytes.len() > MAX_FILE {
        bail!("This file is too large. Choose a shorter period.");
    }
    let read = parse(file)?;
    let name = name_of(file, &read)?;
    let _one = ONE.lock().unwrap_or_else(|e| e.into_inner());
    let all = list(store, home)?;
    let known = all.iter().find(|a| a.name.eq_ignore_ascii_case(&name) && a.currency == read.currency).cloned();
    if known.is_none() && all.len() >= MAX_ACCOUNTS {
        bail!("Heron keeps up to {MAX_ACCOUNTS} accounts. Remove one first.");
    }
    let mut account = known.unwrap_or_else(|| Account { id: uuid::Uuid::new_v4().simple().to_string()[..12].to_string(), name, currency: read.currency.clone(), rows: vec![] });
    let (all, unsure) = (read.rows.len(), read.rows.iter().filter(|r| !r.sure).count());
    let added = account.take(read.rows);
    let sealed = crate::fieldcrypt::seal(&Config::database_key(home)?, &serde_json::to_string(&account)?).map_err(|()| anyhow!("The statement could not be saved."))?;
    store.kv_set(&format!("{ACCOUNTS}{}", account.id), &sealed)?;
    Ok(Added { id: account.id, account: account.name, added, known: all - added, skipped: read.skipped, unsure, adds_up: read.adds_up })
}

/// Every account, by name.
pub fn list(store: &Store, home: &Path) -> Result<Vec<Account>> {
    let rows = store.kv_with_prefix(ACCOUNTS)?;
    if rows.is_empty() {
        return Ok(vec![]);
    }
    let key = Config::database_key(home)?;
    let open = |v: &str| crate::fieldcrypt::try_open(&key, v).ok().and_then(|t| serde_json::from_str(&t).ok());
    let mut all = rows.iter().map(|(_, v)| open(v)).collect::<Option<Vec<Account>>>().ok_or_else(|| anyhow!("The statements on this computer could not be opened."))?;
    all.sort_by_key(|a| (a.name.to_lowercase(), a.currency.clone()));
    Ok(all)
}

pub fn remove(store: &Store, id: &str) -> Result<()> {
    let _one = ONE.lock().unwrap_or_else(|e| e.into_inner());
    let key = format!("{ACCOUNTS}{id}");
    if store.kv_get(&key).is_none() {
        bail!("unknown_account");
    }
    store.kv_delete(&key)
}

#[cfg(test)]
mod tests;

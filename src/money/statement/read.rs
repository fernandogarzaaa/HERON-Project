//! A statement the owner chose, made into rows. No model, no network, no store.
//!
//! Every bank lays its statement out its own way, so nothing here knows one bank's columns. What they
//! share is a running balance: a row is believed when the balance before it, plus or minus its amount, is
//! the balance after it. That also says whether the money came in or went out.

use super::{Row, KNOWN};
use chrono::{Datelike, NaiveDate};
use regex::Regex;
use std::sync::OnceLock;

/// The most of one row's words that is kept, in characters.
const MAX_WHAT: usize = 120;
/// The most a file may hold of anything that looks like a row.
const MAX_RECORDS: usize = 50_000;

pub const LAYOUT: &str = "Heron can't read this statement's layout yet. Nothing was added. If your bank also offers a CSV file, try that one.";
pub const NO_DIRECTION: &str = "This file doesn't say which money came in and which went out, so Heron added nothing. Try the PDF statement instead.";

/// What one file says.
#[derive(Debug, PartialEq, Eq)]
pub struct Statement {
    /// The bank or wallet it names, when it is one Heron knows.
    pub issuer: Option<&'static str>,
    pub currency: String,
    /// The oldest first.
    pub rows: Vec<Row>,
    /// It opens and closes with a balance, and every row between them adds up.
    pub adds_up: bool,
    /// Lines that look like a payment and could not be read. They are in no total.
    pub skipped: usize,
}

fn pattern(cell: &'static OnceLock<Regex>, text: &str) -> &'static Regex {
    cell.get_or_init(|| Regex::new(text).expect("valid pattern"))
}

/// An amount as a statement prints it: always with its two decimals.
fn amounts() -> &'static Regex {
    static R: OnceLock<Regex> = OnceLock::new();
    pattern(&R, r"(?i)[-(]?\s?(?:₱|\bPHP|\bUSD|\$|\bP)?\s?-?\b(?:\d{1,3}(?:,\d{3})+|\d+)\.\d{2}\b(?:\s?\)|-)?")
}

/// Hundredths, below zero when the amount carries a minus or stands in brackets.
fn cents(written: &str) -> Option<i64> {
    let written = written.trim();
    let number: String = written.chars().filter(|c| c.is_ascii_digit() || *c == '.').collect();
    let (whole, change) = number.split_once('.').unwrap_or((&number, ""));
    if whole.is_empty() || change.len() > 2 || change.contains('.') {
        return None;
    }
    let cents = whole.parse::<i64>().ok()?.checked_mul(100)?.checked_add(format!("{change:0<2}").parse().ok()?)?;
    let below = written.contains('-') || written.starts_with('(') || written.contains('−');
    (cents <= 100_000_000_000_000).then_some(if below { -cents } else { cents })
}

/// A day as written. Which of two numbers is the month is settled once for the whole file.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Written {
    Day(NaiveDate),
    Numbers(u32, u32, i32),
    NoYear(u32, u32),
}

fn month(word: &str) -> Option<u32> {
    const NAMES: [&str; 12] = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"];
    let word = word.to_lowercase();
    (word.len() >= 3).then(|| NAMES.iter().position(|n| n.starts_with(&word) || (word == "sept" && *n == "september"))).flatten().map(|i| i as u32 + 1)
}

/// The day a text begins with, and what follows it.
fn leading_day(text: &str) -> Option<(Written, &str)> {
    static ISO: OnceLock<Regex> = OnceLock::new();
    static NUMBERS: OnceLock<Regex> = OnceLock::new();
    static MONTH_FIRST: OnceLock<Regex> = OnceLock::new();
    static DAY_FIRST: OnceLock<Regex> = OnceLock::new();
    let text = text.trim_start();
    let year = |s: &str| s.parse::<i32>().ok().map(|y| if s.len() == 2 { 2000 + y } else { y }).filter(|y| (2000..2100).contains(y));
    let n = |c: &regex::Captures, i: usize| c.get(i).and_then(|m| m.as_str().parse::<u32>().ok());
    if let Some(c) = pattern(&ISO, r"^(\d{4})[-/](\d{1,2})[-/](\d{1,2})\b").captures(text) {
        let day = NaiveDate::from_ymd_opt(year(&c[1])?, n(&c, 2)?, n(&c, 3)?)?;
        return Some((Written::Day(day), &text[c[0].len()..]));
    }
    if let Some(c) = pattern(&NUMBERS, r"^(\d{1,2})[-/](\d{1,2})[-/](\d{4}|\d{2})\b").captures(text) {
        return Some((Written::Numbers(n(&c, 1)?, n(&c, 2)?, year(&c[3])?), &text[c[0].len()..]));
    }
    let named = |name: &str, day: u32, y: Option<&str>| {
        let m = month(name)?;
        match y {
            Some(y) => NaiveDate::from_ymd_opt(year(y)?, m, day).map(Written::Day),
            // 2024 has every day there is.
            None => NaiveDate::from_ymd_opt(2024, m, day).map(|_| Written::NoYear(m, day)),
        }
    };
    if let Some(c) = pattern(&MONTH_FIRST, r"^([A-Za-z]{3,9})\.?[ -](\d{1,2})\b(?:(?:,\s?|\s|-)(\d{4})\b)?").captures(text) {
        if let Some(day) = named(&c[1], n(&c, 2)?, c.get(3).map(|m| m.as_str())) {
            return Some((day, &text[c[0].len()..]));
        }
    }
    let c = pattern(&DAY_FIRST, r"^(\d{1,2})[ -]?([A-Za-z]{3,9})\b\.?(?:(?:,\s?|\s|-)(\d{4}|\d{2})\b)?").captures(text)?;
    let day = named(&c[2], n(&c, 1)?, c.get(3).map(|m| m.as_str()))?;
    Some((day, &text[c[0].len()..]))
}

/// Settles what the days of one file mean.
struct Calendar {
    day_first: bool,
    /// The last day the file names with its year, for days that come without one.
    last: Option<NaiveDate>,
}

impl Calendar {
    /// Philippine statements write the month first. One number above twelve in that place says otherwise.
    fn of(rows: &[Written], everywhere: &[Written]) -> Calendar {
        let day_first = rows.iter().any(|w| matches!(w, Written::Numbers(a, _, _) if *a > 12));
        let mut calendar = Calendar { day_first, last: None };
        calendar.last = everywhere.iter().filter_map(|w| calendar.day(*w)).max();
        calendar
    }

    fn day(&self, w: Written) -> Option<NaiveDate> {
        match w {
            Written::Day(d) => Some(d),
            Written::Numbers(a, b, y) => if self.day_first { NaiveDate::from_ymd_opt(y, b, a) } else { NaiveDate::from_ymd_opt(y, a, b) },
            Written::NoYear(m, d) => {
                let last = self.last?;
                [last.year(), last.year() - 1].into_iter().filter_map(|y| NaiveDate::from_ymd_opt(y, m, d)).find(|day| *day <= last)
            }
        }
    }
}

/// One line of a statement before it is believed.
struct Record {
    day: NaiveDate,
    what: String,
    /// The amounts on it, in order.
    money: Vec<i64>,
}

/// Believe the rows whose amounts lead from one balance to the next. Gives how many did.
fn follow(records: &[&Record], opening: Option<i64>) -> (Vec<Row>, usize, Option<i64>) {
    let (mut before, mut sure) = (opening, 0);
    let mut rows = vec![];
    for r in records {
        let pairs = (0..r.money.len()).flat_map(|i| (i + 1..r.money.len()).map(move |j| (i, j)));
        let fits = before.and_then(|b| {
            pairs.filter(|(i, _)| r.money[*i] != 0).find_map(|(i, j)| {
                let (amount, after) = (r.money[i].abs(), r.money[j]);
                [amount, -amount].into_iter().find(|a| b.checked_add(*a) == Some(after)).map(|a| (a, after))
            })
        });
        if let Some((cents, after)) = fits {
            rows.push(Row { day: r.day, cents, balance: Some(after), what: r.what.clone(), sure: true });
            (before, sure) = (Some(after), sure + 1);
        } else if let [.., amount, after] = r.money[..] {
            // Which way it went is not known. It is shown, and counts in no total.
            if amount != 0 {
                rows.push(Row { day: r.day, cents: amount.abs(), balance: Some(after), what: r.what.clone(), sure: false });
            }
            before = Some(after);
        }
    }
    (rows, sure, before)
}

/// Statements begin with the oldest row or with the newest. The one that adds up is right.
fn believe(records: &[Record], opening: Option<i64>, closing: Option<i64>) -> Option<(Vec<Row>, bool)> {
    let forward: Vec<&Record> = records.iter().collect();
    let backward: Vec<&Record> = records.iter().rev().collect();
    let (a, b) = (follow(&forward, opening), follow(&backward, opening));
    let (rows, sure, last) = if b.1 > a.1 { b } else { a };
    // A few rows that don't follow are left out of the sums. Many mean that this was no statement.
    if sure == 0 || sure * 10 < rows.len().saturating_sub(1) * 8 {
        return None;
    }
    let adds_up = opening.is_some() && closing.is_some() && last == closing && sure == rows.len();
    Some((rows, adds_up))
}

/// Words for the owner: no amounts, no hidden signs, and long numbers only by their end.
fn tidy(text: &str) -> String {
    static LONG: OnceLock<Regex> = OnceLock::new();
    static TIME: OnceLock<Regex> = OnceLock::new();
    let text = amounts().replace_all(text, " ");
    let text = pattern(&TIME, r"(?i)\b\d{1,2}:\d{2}(?::\d{2})?(?:\s?[ap]m)?\b").replace_all(&text, " ");
    let text = pattern(&LONG, r"\+?\d(?:-?\d){6,}|\+?\b\d{2,4}(?:[ -]\d{3,4})+\b").replace_all(&text, |c: &regex::Captures| {
        let digits: String = c[0].chars().filter(char::is_ascii_digit).collect();
        // Two numbers beside each other are two. A short one, such as a day and a year, stays.
        if digits.len() < 7 { c[0].to_string() } else { format!("••{}", &digits[digits.len() - 4..]) }
    });
    let text = crate::util::redact_secrets(&text);
    let text = crate::hidden_text::strip(&text).0.split_whitespace().collect::<Vec<_>>().join(" ");
    text.trim_matches([' ', '|', ',', ';']).chars().take(MAX_WHAT).collect()
}

/// The bank or wallet whose name comes first in this text.
pub fn issuer(text: &str) -> Option<&'static str> {
    let text = format!(" {} ", text.to_lowercase().split(|c: char| !c.is_alphanumeric()).filter(|w| !w.is_empty()).collect::<Vec<_>>().join(" "));
    KNOWN.iter().filter_map(|(name, words)| words.iter().filter_map(|w| text.find(&format!(" {w} "))).min().map(|at| (at, *name))).min().map(|(_, name)| name)
}

/// Peso, unless the top of the statement names only dollars.
fn currency(top: &str) -> String {
    static USD: OnceLock<Regex> = OnceLock::new();
    static PHP: OnceLock<Regex> = OnceLock::new();
    let dollars = pattern(&USD, r"(?i)\bUSD\b|\bUS dollars?\b").is_match(top) && !pattern(&PHP, r"(?i)\bPHP\b|₱|\bpesos?\b").is_match(top);
    if dollars { "USD" } else { "PHP" }.into()
}

/// The lines of a PDF, from top to bottom.
pub fn lines(lines: &[String]) -> Result<Statement, &'static str> {
    static OPENS: OnceLock<Regex> = OnceLock::new();
    static CLOSES: OnceLock<Regex> = OnceLock::new();
    static ENDS: OnceLock<Regex> = OnceLock::new();
    let opens = pattern(&OPENS, r"(?i)\b(starting|opening|beginning|previous) balance\b|\bbalance (brought |carried )?forward\b|\b(brought|carried) forward\b");
    let closes = pattern(&CLOSES, r"(?i)\b(ending|closing) balance\b");
    // What stands between two rows and belongs to neither: totals, and the head of the next page.
    let ends = pattern(&ENDS, r"(?i)^\s*(total\b|page \d|date\b|transaction history|.*\b(transaction history|statement of account)\b)");
    let (mut opening, mut closing) = (None, None);
    let (mut found, mut everywhere): (Vec<(Written, String)>, Vec<Written>) = (vec![], vec![]);
    let mut open = false;
    let mut top = String::new();
    for line in lines {
        let day = leading_day(line);
        everywhere.extend(days_in(line));
        let last_amount = || amounts().find_iter(line).last().and_then(|m| cents(m.as_str()));
        if opens.is_match(line) {
            opening = opening.or_else(last_amount);
            open = false;
        } else if closes.is_match(line) {
            closing = last_amount().or(closing);
            open = false;
        } else if let Some((day, rest)) = day {
            if found.len() >= MAX_RECORDS {
                return Err(LAYOUT);
            }
            // Many statements print the day it was made and the day it was booked.
            let rest = leading_day(rest).map_or(rest, |(_, rest)| rest);
            found.push((day, rest.to_string()));
            open = true;
        } else if ends.is_match(line) {
            open = false;
        } else if let Some((_, text)) = found.last_mut().filter(|_| open) {
            text.push(' ');
            text.push_str(line);
        }
        // Names in the rows are of other banks.
        if found.iter().all(|(_, text)| !amounts().is_match(text)) && top.len() < 4000 {
            top.push_str(line);
            top.push('\n');
        }
    }
    let calendar = Calendar::of(&found.iter().map(|(w, _)| *w).collect::<Vec<_>>(), &everywhere);
    let mut skipped = 0;
    let mut records = vec![];
    for (written, text) in &found {
        let money: Vec<i64> = amounts().find_iter(text).filter_map(|m| cents(m.as_str())).collect();
        match (calendar.day(*written), money.len()) {
            // A day in the head of a page, such as the period.
            (_, 0) => {}
            (Some(day), 2..) => records.push(Record { day, what: tidy(text), money }),
            _ => skipped += 1,
        }
    }
    let (rows, adds_up) = believe(&records, opening, closing).ok_or(LAYOUT)?;
    Ok(Statement { issuer: issuer(&top), currency: currency(&top), adds_up: adds_up && skipped == 0, rows: in_order(rows), skipped })
}

/// Every day a line names with its year.
fn days_in(line: &str) -> Vec<Written> {
    let starts = line.char_indices().filter(|(i, c)| c.is_ascii_alphanumeric() && !line[..*i].ends_with(|p: char| p.is_ascii_alphanumeric() || matches!(p, '/' | '-')));
    starts.take(60).filter_map(|(i, _)| leading_day(&line[i..])).map(|(w, _)| w).filter(|w| !matches!(w, Written::NoYear(..))).collect()
}

fn in_order(mut rows: Vec<Row>) -> Vec<Row> {
    // Rows of one day stay as they follow each other.
    rows.sort_by_key(|r| r.day);
    rows
}

/// Cells of a CSV file, with quotes as spreadsheets write them.
fn cells(text: &str, comma: char) -> Vec<Vec<String>> {
    let (mut rows, mut row, mut cell, mut quoted) = (vec![], vec![], String::new(), false);
    let mut chars = text.chars().peekable();
    while let Some(c) = chars.next() {
        match c {
            '"' if quoted && chars.peek() == Some(&'"') => {
                chars.next();
                cell.push('"');
            }
            '"' if quoted => quoted = false,
            '"' if cell.trim().is_empty() => {
                cell.clear();
                quoted = true;
            }
            '\n' if !quoted => {
                row.push(std::mem::take(&mut cell));
                rows.push(std::mem::take(&mut row));
                if rows.len() > MAX_RECORDS {
                    return rows;
                }
            }
            c if c == comma && !quoted => row.push(std::mem::take(&mut cell)),
            '\r' => {}
            c => cell.push(c),
        }
    }
    row.push(cell);
    rows.push(row);
    rows
}

/// Which column holds what.
#[derive(Default)]
struct Columns {
    day: Option<usize>,
    what: Vec<usize>,
    out: Option<usize>,
    into: Option<usize>,
    amount: Option<usize>,
    kind: Option<usize>,
    balance: Option<usize>,
    currency: Option<usize>,
}

impl Columns {
    fn of(head: &[String]) -> Columns {
        let mut c = Columns::default();
        for (i, name) in head.iter().enumerate() {
            let name = name.to_lowercase();
            let words: Vec<&str> = name.split(|c: char| !c.is_alphanumeric()).filter(|w| !w.is_empty()).collect();
            let has = |any: &[&str]| words.iter().any(|w| any.contains(w));
            let (out, into) = (has(&["debit", "debits", "withdrawal", "withdrawals", "out", "dr"]), has(&["credit", "credits", "deposit", "deposits", "in", "cr"]));
            let slot = if has(&["balance"]) {
                &mut c.balance
            } else if has(&["date"]) {
                &mut c.day
            } else if (out && into) || has(&["type", "indicator"]) {
                &mut c.kind
            } else if out {
                &mut c.out
            } else if into {
                &mut c.into
            } else if has(&["amount"]) {
                &mut c.amount
            } else if has(&["currency"]) {
                &mut c.currency
            } else {
                if has(&["description", "details", "particulars", "remarks", "merchant", "narrative", "memo", "payee", "transaction"]) {
                    c.what.push(i);
                }
                continue;
            };
            slot.get_or_insert(i);
        }
        c
    }

    fn work(&self) -> bool {
        self.day.is_some() && (self.amount.is_some() || (self.out.is_some() && self.into.is_some()))
    }
}

/// A table with a row of column names.
pub fn csv(text: &str) -> Result<Statement, &'static str> {
    let first = text.lines().take(30).collect::<Vec<_>>().join("\n");
    let comma = [',', ';', '\t'].into_iter().max_by_key(|c| first.matches(*c).count()).unwrap_or(',');
    let rows = cells(text, comma);
    let (at, columns) = rows.iter().take(30).enumerate().map(|(i, r)| (i, Columns::of(r))).find(|(_, c)| c.work()).ok_or(LAYOUT)?;
    let top = rows[..at].iter().map(|r| r.join(" ")).collect::<Vec<_>>().join("\n");
    let cell = |row: &[String], i: Option<usize>| i.and_then(|i| row.get(i)).map(|c| c.trim().to_string()).unwrap_or_default();
    let money = |row: &[String], i: Option<usize>| {
        let text = cell(row, i);
        if text.is_empty() || text == "-" { None } else { cents(&text) }
    };
    let body: Vec<&Vec<String>> = rows[at + 1..].iter().filter(|r| r.iter().any(|c| !c.trim().is_empty())).collect();
    let written: Vec<Option<Written>> = body.iter().map(|r| leading_day(&cell(r, columns.day)).map(|(w, _)| w)).collect();
    let known: Vec<Written> = written.iter().flatten().copied().collect();
    let calendar = Calendar::of(&known, &known);
    let signed = body.iter().any(|r| money(r, columns.amount).is_some_and(|m| m < 0));
    let (mut out, mut records, mut skipped) = (vec![], vec![], 0);
    for (row, written) in body.iter().zip(&written) {
        let what = tidy(&columns.what.iter().map(|i| cell(row, Some(*i))).collect::<Vec<_>>().join(" "));
        let balance = money(row, columns.balance);
        let kind = cell(row, columns.kind).to_lowercase();
        let says = |any: &[&str]| kind.split(|c: char| !c.is_alphanumeric()).any(|w| any.contains(&w));
        let amount = match (columns.amount, money(row, columns.into).filter(|m| *m != 0), money(row, columns.out).filter(|m| *m != 0)) {
            (_, Some(into), None) => Some((into.abs(), true)),
            (_, None, Some(out)) => Some((-out.abs(), true)),
            (Some(_), None, None) => money(row, columns.amount).map(|m| match () {
                () if says(&["debit", "dr", "out", "withdrawal"]) => (-m.abs(), true),
                () if says(&["credit", "cr", "in", "deposit"]) => (m.abs(), true),
                () => (m, signed),
            }),
            _ => None,
        };
        let day = written.and_then(|w| calendar.day(w));
        match (day, amount) {
            // A note under the table, an opening balance or a payment of nothing.
            (_, None | Some((0, _))) => {}
            (Some(day), Some((cents, sure))) => {
                records.extend(balance.map(|b| Record { day, what: what.clone(), money: vec![cents, b] }));
                out.push(Row { day, cents: if sure { cents } else { cents.abs() }, balance, what, sure });
            }
            (None, Some(_)) => skipped += 1,
        }
    }
    // Without a sign or a word, the balance has to say which way the money went.
    if out.iter().any(|r| !r.sure) {
        (out, _) = (records.len() == out.len()).then(|| believe(&records, None, None)).flatten().ok_or(NO_DIRECTION)?;
    }
    if out.is_empty() || skipped > out.len() {
        return Err(LAYOUT);
    }
    let named = body.iter().map(|r| cell(r, columns.currency).to_uppercase()).find(|c| c.len() == 3 && c.bytes().all(|b| b.is_ascii_uppercase()));
    Ok(Statement { issuer: issuer(&top), currency: named.unwrap_or_else(|| currency(&top)), rows: in_order(out), adds_up: false, skipped })
}

//! Comparing one look at a page with the last one.
//!
//! Pages flicker: a server answers with an old copy, a shop shows another price for one visit. So
//! nothing counts as having happened until a second look, a few minutes later, says the same.

use super::price::{self, Pick, Price};
use super::{Page, Watch, When};
use serde::{Deserialize, Serialize};

/// Seconds until the second look.
pub const SECOND_LOOK: i64 = 120;
const MAX_HISTORY: usize = 60;
const DAY: i64 = 86_400;
/// Runs of a watch's job in a day. The page's owner decides how often it changes, and each run can
/// cost the user money.
pub const RUNS_A_DAY: usize = 10;

/// Where a watch's [`State`] is kept (kv).
pub fn key(schedule: i64) -> String {
    format!("page_watch:{schedule}")
}

/// The part of a page a watch is about.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Reading {
    Price(Price),
    Says(bool),
    Lines(Vec<String>),
}

/// What Heron remembers about a watch between looks.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct State {
    /// The trigger this belongs to. Another one means the watch was replaced, and this is stale.
    pub trigger: String,
    pub title: String,
    pub checked_at: i64,
    pub next_at: i64,
    /// The reading two looks agreed on, or the first one.
    pub base: Option<Reading>,
    /// One look that differed, waiting for the second.
    pub pending: Option<Reading>,
    /// Which price is followed, kept from the first look on.
    pub pick: Option<Pick>,
    /// Where the address led on the first look.
    pub landed: String,
    pub fails: u32,
    /// Why the last look failed, or empty.
    pub problem: String,
    pub told_problem: bool,
    /// When it happened last.
    pub hit_at: Option<i64>,
    /// A watch for one time only that is done.
    pub finished: bool,
    /// The job it should have started, which waits for the owner to press "Check now".
    pub owed: Option<String>,
    pub history: Vec<(i64, f64)>,
    /// When its job ran in the last day.
    pub runs: Vec<i64>,
}

/// It happened.
#[derive(Debug, Clone, PartialEq)]
pub struct Hit {
    /// Heron's own sentence.
    pub what: String,
    /// Words from the page, for a change in its text.
    pub added: Vec<String>,
    pub removed: Vec<String>,
}

impl State {
    pub fn new(trigger: &str) -> State {
        State { trigger: trigger.to_string(), ..Default::default() }
    }

    /// Take the reading for `watch` from a page.
    pub fn reading(&mut self, watch: &Watch, page: &Page, landed: &str) -> Result<Reading, String> {
        if let Some(trouble) = page.trouble() {
            return Err(trouble.to_string());
        }
        if self.landed.is_empty() {
            self.landed = landed.to_string();
        } else if self.landed != landed {
            return Err("the address now leads to a different page".into());
        }
        if !page.title.is_empty() {
            self.title = page.title.clone();
        }
        match &watch.when {
            When::Changes { about } => {
                let about = about.as_ref().map(|a| a.to_lowercase());
                Ok(Reading::Lines(page.lines.iter().filter(|l| about.as_ref().is_none_or(|a| l.to_lowercase().contains(a))).cloned().collect()))
            }
            When::Says { text } | When::StopsSaying { text } => Ok(Reading::Says(page.says(text))),
            When::PriceAtMost { .. } | When::PriceDrops | When::PriceChanges => {
                let found = price::choose(&page.prices, watch.price.as_ref().or(self.pick.as_ref()))?;
                let wanted = if let When::PriceAtMost { currency, .. } = &watch.when { currency.as_str() } else { "" };
                let before = if let Some(Reading::Price(p)) = &self.base { p.currency.as_str() } else { "" };
                if !found.price.same_currency(wanted) || !found.price.same_currency(before) {
                    return Err(format!("the page now shows a price in another currency ({})", found.price.show()));
                }
                self.pick = Some(found.pick.clone());
                Ok(Reading::Price(found.price.clone()))
            }
        }
    }

    /// A look worked. Returns what happened, if the second look agrees that it did.
    pub fn looked(&mut self, watch: &Watch, reading: Reading, now: i64) -> Option<Hit> {
        self.checked_at = now;
        self.fails = 0;
        self.problem.clear();
        self.told_problem = false;
        let hit = self.compare(watch, reading, now);
        self.next_at = now + if self.pending.is_some() { SECOND_LOOK } else { i64::from(watch.every) * 60 };
        if hit.is_some() {
            self.hit_at = Some(now);
            self.finished = watch.once;
        }
        hit
    }

    fn compare(&mut self, watch: &Watch, reading: Reading, now: i64) -> Option<Hit> {
        if let Reading::Lines(lines) = reading {
            return self.compare_lines(watch, lines);
        }
        let verdict = |r: &Reading| verdict(&watch.when, self.base.as_ref(), r);
        let new = verdict(&reading);
        // For a condition that holds or does not, the first look counts as "it did not hold before",
        // so one that is true from the start is reported too.
        let same = match (&self.base, new) {
            (None, Verdict::Happened) => false,
            (None, _) => true,
            (Some(base), new) => new == verdict(base),
        };
        if !same && self.pending.as_ref().is_none_or(|p| verdict(p) != new) {
            self.pending = Some(reading);
            return None;
        }
        self.pending = None;
        let old = self.base.replace(reading.clone());
        if let Reading::Price(p) = &reading {
            if self.history.last().is_none_or(|(_, last)| *last != p.amount) {
                self.history.push((now, p.amount));
                let extra = self.history.len().saturating_sub(MAX_HISTORY);
                self.history.drain(..extra);
            }
        }
        if same || new != Verdict::Happened {
            return None;
        }
        let host = watch.host();
        let what = match (&watch.when, &reading, &old) {
            (When::StopsSaying { text }, ..) => format!("The page at {host} no longer says \"{text}\"."),
            (_, Reading::Price(now), Some(Reading::Price(was))) => format!("The price at {host} is now {}. It was {}.", now.show(), was.show()),
            (_, Reading::Price(now), _) => format!("The price at {host} is {}.", now.show()),
            (When::Says { text }, ..) => format!("The page at {host} says \"{text}\"."),
            _ => watch.describe(),
        };
        Some(Hit { what, added: vec![], removed: vec![] })
    }

    fn compare_lines(&mut self, watch: &Watch, lines: Vec<String>) -> Option<Hit> {
        use std::collections::HashSet;
        fn missing(from: &[String], other: &[String]) -> Vec<String> {
            let other: HashSet<&String> = other.iter().collect();
            let mut seen = HashSet::new();
            from.iter().filter(|l| !other.contains(l) && seen.insert(*l)).cloned().collect()
        }
        let Some(Reading::Lines(base)) = self.base.take() else {
            self.base = Some(Reading::Lines(lines));
            return None;
        };
        let (mut added, mut removed) = (missing(&lines, &base), missing(&base, &lines));
        if added.is_empty() && removed.is_empty() {
            self.pending = None;
            self.base = Some(Reading::Lines(base));
            return None;
        }
        let Some(Reading::Lines(first)) = self.pending.take() else {
            self.base = Some(Reading::Lines(base));
            self.pending = Some(Reading::Lines(lines));
            return None;
        };
        // Only what both looks saw counts. A line that differs on every visit (an advert, a counter)
        // is never in both.
        let earlier: HashSet<&String> = first.iter().collect();
        added.retain(|l| earlier.contains(l));
        removed.retain(|l| !earlier.contains(l));
        if added.is_empty() && removed.is_empty() {
            self.base = Some(Reading::Lines(base));
            return None;
        }
        let known: HashSet<&String> = base.iter().chain(&first).collect();
        self.base = Some(Reading::Lines(lines.iter().filter(|l| known.contains(l)).cloned().collect()));
        Some(Hit { what: format!("The page at {} changed.", watch.host()), added, removed })
    }

    /// A look failed. Returns true when the owner should hear about it: once, after the third in a row.
    pub fn failed(&mut self, watch: &Watch, why: String, retry_after: i64, now: i64) -> bool {
        self.checked_at = now;
        self.fails = self.fails.saturating_add(1);
        self.problem = why;
        let every = i64::from(watch.every) * 60;
        let wait = every.saturating_mul(1 << (self.fails - 1).min(4)).min(DAY.max(every));
        self.next_at = now + wait.max(retry_after.clamp(0, DAY));
        let tell = self.fails >= 3 && !self.told_problem;
        self.told_problem |= tell;
        tell
    }

    /// Whether the job may run once more today, and if so, count it.
    pub fn may_run(&mut self, now: i64) -> bool {
        self.runs.retain(|at| (now - DAY..=now).contains(at));
        let may = self.runs.len() < RUNS_A_DAY;
        if may {
            self.runs.push(now);
        }
        may
    }

    /// What the last agreed look showed, for the list.
    pub fn shows(&self) -> String {
        match &self.base {
            Some(Reading::Price(p)) => p.show(),
            _ => String::new(),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Verdict {
    /// Nothing the watch is about.
    Quiet,
    /// The other way: a price that went up, for a watch on drops.
    Other,
    Happened,
}

fn verdict(when: &When, base: Option<&Reading>, reading: &Reading) -> Verdict {
    let holds = |yes: bool| if yes { Verdict::Happened } else { Verdict::Quiet };
    match (when, reading) {
        (When::Says { .. }, Reading::Says(yes)) => holds(*yes),
        (When::StopsSaying { .. }, Reading::Says(yes)) => holds(!*yes),
        (When::PriceAtMost { amount, below, .. }, Reading::Price(p)) => holds(if *below { p.amount < *amount } else { p.amount <= *amount }),
        (When::PriceDrops | When::PriceChanges, Reading::Price(p)) => {
            let Some(Reading::Price(was)) = base else { return Verdict::Quiet };
            if p.amount == was.amount {
                Verdict::Quiet
            } else if p.amount < was.amount || *when == When::PriceChanges {
                Verdict::Happened
            } else {
                Verdict::Other
            }
        }
        _ => Verdict::Quiet,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn watch(phrase: &str) -> Watch {
        super::super::parse_phrase(phrase).unwrap()
    }

    fn price(amount: f64) -> Reading {
        Reading::Price(Price { amount, currency: "$".into() })
    }

    fn lines(l: &[&str]) -> Reading {
        Reading::Lines(l.iter().map(|s| s.to_string()).collect())
    }

    /// Whether each look in turn reports something.
    fn hits(w: &Watch, looks: Vec<Reading>) -> Vec<bool> {
        let mut s = State::new("t");
        looks.into_iter().enumerate().map(|(i, r)| s.looked(w, r, i as i64).is_some()).collect()
    }

    #[test]
    fn a_price_limit_needs_two_looks_and_reports_once() {
        let w = watch("when the price at https://a.example drops below $50, every hour");
        assert_eq!(hits(&w, vec![price(60.0), price(45.0), price(60.0), price(45.0), price(44.0), price(43.0)]), [false, false, false, false, true, false]);
        // True from the start: reported on the second look.
        assert_eq!(hits(&w, vec![price(45.0), price(45.0), price(45.0)]), [false, true, false]);
        assert_eq!(hits(&w, vec![price(50.0), price(50.0)]), [false, false], "below $50 is not $50");
        // Up and down again: it happened twice.
        assert_eq!(hits(&w, vec![price(45.0), price(45.0), price(70.0), price(70.0), price(45.0), price(45.0)]), [false, true, false, false, false, true]);
    }

    #[test]
    fn a_drop_is_measured_from_the_last_agreed_price() {
        let w = watch("when the price at https://a.example drops");
        assert_eq!(hits(&w, vec![price(60.0), price(55.0), price(54.0), price(54.0)]), [false, false, true, false]);
        // One wrong high answer is not followed by a "drop" back to normal.
        assert_eq!(hits(&w, vec![price(60.0), price(99.0), price(60.0), price(60.0)]), [false; 4]);
        // A real rise moves the mark.
        assert_eq!(hits(&w, vec![price(60.0), price(80.0), price(80.0), price(70.0), price(70.0)]), [false, false, false, false, true]);
        let mut s = State::new("t");
        for (i, p) in [60.0, 55.0, 55.0].into_iter().enumerate() {
            if let Some(hit) = s.looked(&w, price(p), i as i64) {
                assert_eq!(hit.what, "The price at a.example is now $55.00. It was $60.00.");
            }
        }
        assert_eq!(s.history, [(0, 60.0), (2, 55.0)]);
    }

    #[test]
    fn words_appearing_and_going() {
        let says = watch("when https://a.example says \"in stock\"");
        assert_eq!(hits(&says, [false, true, true, true].map(Reading::Says).to_vec()), [false, false, true, false]);
        let stops = watch("when https://a.example no longer says \"sold out\"");
        assert_eq!(hits(&stops, [true, false, true, false, false].map(Reading::Says).to_vec()), [false, false, false, false, true]);
    }

    #[test]
    fn only_a_change_both_looks_saw_counts() {
        let w = watch("when https://a.example changes");
        let mut s = State::new("t");
        assert_eq!(s.looked(&w, lines(&["Jobs", "Cook", "ad 1"]), 0), None);
        assert_eq!(s.next_at, 3600);
        assert_eq!(s.looked(&w, lines(&["Jobs", "Cook", "ad 2"]), 3600), None);
        assert_eq!(s.next_at, 3600 + SECOND_LOOK, "it looks again soon");
        // The advert that is new each time is seen through; "ad 1" really is gone.
        let hit = s.looked(&w, lines(&["Jobs", "Cook", "ad 3"]), 3720).unwrap();
        assert_eq!((hit.added.len(), hit.removed), (0, vec!["ad 1".to_string()]));
        for (i, ad) in ["ad 4", "ad 5", "ad 6", "ad 7"].into_iter().enumerate() {
            assert_eq!(s.looked(&w, lines(&["Jobs", "Cook", ad]), 8000 + i as i64), None, "{ad}");
        }
        assert_eq!(s.looked(&w, lines(&["Jobs", "Cook", "Driver", "ad 8"]), 9000), None);
        let hit = s.looked(&w, lines(&["Jobs", "Cook", "Driver", "ad 9"]), 9100).unwrap();
        assert_eq!((hit.added, hit.removed), (vec!["Driver".to_string()], vec![]));
        assert_eq!(s.looked(&w, lines(&["Jobs", "Cook", "Driver", "ad 10"]), 9200), None);
    }

    #[test]
    fn only_lines_about_the_words_are_compared() {
        let w = Watch { when: When::Changes { about: Some("Berlin".into()) }, ..watch("when https://a.example changes") };
        let page = Page { lines: ["Cook, Rome", "Driver, BERLIN", "a page with enough text on it"].map(String::from).to_vec(), ..Default::default() };
        assert_eq!(State::new("t").reading(&w, &page, "x"), Ok(lines(&["Driver, BERLIN"])));
    }

    #[test]
    fn a_page_that_moved_or_changed_currency_is_a_problem_not_news() {
        let w = watch("when https://a.example no longer says \"sold out\"");
        let page = |text: &str| super::super::read("text/html", format!("<p>{text}</p><p>and some more words here</p>").as_bytes()).unwrap();
        let mut s = State::new("t");
        assert_eq!(s.reading(&w, &page("Sold out"), "a.example/lamp"), Ok(Reading::Says(true)));
        assert!(s.reading(&w, &page("Welcome home"), "a.example/").unwrap_err().contains("different page"));
        let w = watch("when the price at https://a.example drops");
        let mut s = State::new("t");
        let first = s.reading(&w, &page("Price $60"), "x").unwrap();
        s.looked(&w, first, 0);
        assert!(s.reading(&w, &page("Price €50"), "x").unwrap_err().contains("another currency"));
        let w = watch("when the price at https://a.example drops below £50");
        assert!(State::new("t").reading(&w, &page("Price $40"), "x").is_err());
    }

    #[test]
    fn failures_wait_longer_and_are_told_once() {
        let w = watch("when https://a.example changes");
        let mut s = State::new("t");
        let mut told = vec![];
        let mut waits = vec![];
        for _ in 0..7 {
            told.push(s.failed(&w, "HTTP 500".into(), 0, 0));
            waits.push(s.next_at / 3600);
        }
        assert_eq!(told, [false, false, true, false, false, false, false]);
        assert_eq!(waits, [1, 2, 4, 8, 16, 16, 16]);
        s.failed(&w, "HTTP 429".into(), 999_999_999, 0);
        assert_eq!(s.next_at, DAY);
        s.looked(&w, lines(&["x"]), 5);
        assert_eq!((s.fails, s.problem.as_str(), s.told_problem), (0, "", false));
        let weekly = Watch { every: 10080, ..w };
        s.failed(&weekly, "HTTP 500".into(), 0, 0);
        assert_eq!(s.next_at, 7 * DAY);
    }
}

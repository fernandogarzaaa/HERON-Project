//! What AXIOM kept out of requests, per day. Estimates (about four characters a token), kept apart
//! from the usage record, which holds what the provider reported.

use crate::store::Store;
use serde::{Deserialize, Serialize};

/// Tokens not sent, by where they were saved. A step spent only on loading tools counts against
/// `tools`, so a day can be negative.
#[derive(Debug, Clone, Copy, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Saved {
    pub tools: i64,
    pub results: i64,
    pub history: i64,
}

impl Saved {
    pub fn total(&self) -> i64 {
        self.tools + self.results + self.history
    }
    fn add(&mut self, other: &Saved) {
        self.tools += other.tools;
        self.results += other.results;
        self.history += other.history;
    }
}

/// The Usage page's AXIOM figures.
#[derive(Debug, Clone, Serialize)]
pub struct Summary {
    pub enabled: bool,
    pub saved_today: i64,
    pub saved_month: i64,
    /// This month, by source.
    pub month: Saved,
}

fn key(day: &str) -> String {
    format!("axiom:saved:{day}")
}

fn parse(raw: Option<String>) -> Saved {
    raw.and_then(|v| serde_json::from_str(&v).ok()).unwrap_or_default()
}

pub fn record(store: &Store, day: &str, saved: &Saved) {
    if *saved == Saved::default() {
        return;
    }
    let _ = store.kv_update(&key(day), |old| {
        let mut now = parse(old);
        now.add(saved);
        serde_json::to_string(&now).unwrap_or_default()
    });
}

pub fn on(store: &Store, day: &str) -> Saved {
    parse(store.kv_get(&key(day)))
}

pub fn summary(store: &Store, enabled: bool, today: chrono::NaiveDate) -> Summary {
    use chrono::Datelike;
    let mut month = Saved::default();
    for d in 1..=today.day() {
        if let Some(date) = today.with_day(d) {
            month.add(&on(store, &crate::usage::day_key(date)));
        }
    }
    Summary { enabled, saved_today: on(store, &crate::usage::day_key(today)).total(), saved_month: month.total(), month }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn days_add_up_to_the_month_and_other_months_are_left_out() {
        let store = Store::in_memory().unwrap();
        record(&store, "2026-11-30", &Saved { tools: 999, ..Default::default() });
        record(&store, "2026-12-01", &Saved { tools: 100, results: 20, history: 3 });
        record(&store, "2026-12-02", &Saved { tools: 50, ..Default::default() });
        record(&store, "2026-12-02", &Saved { tools: -10, ..Default::default() });
        let s = summary(&store, true, chrono::NaiveDate::from_ymd_opt(2026, 12, 2).unwrap());
        assert_eq!((s.saved_today, s.saved_month), (40, 163));
        assert_eq!(s.month, Saved { tools: 140, results: 20, history: 3 });
        // The Mac app reads these names (`TokenSaverWire`).
        let wire = serde_json::to_value(&s).unwrap();
        assert_eq!((&wire["enabled"], &wire["saved_today"], &wire["saved_month"]), (&true.into(), &40.into(), &163.into()));
    }
}

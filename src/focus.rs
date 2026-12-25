//! Focus together: Heron fishes on the lake while the owner works, and a streak of days makes the lake grow.
//!
//! It is company and not a judge. What has grown stays, a weekend off does not end a streak, and
//! stopping early costs nothing. Only times and day counts are kept, never what the owner worked on.

use crate::brief::Clock;
use crate::store::Store;
use anyhow::Result;
use chrono::{Datelike, Duration, Local, NaiveDate, TimeZone, Weekday};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::ops::RangeInclusive;

const KEY: &str = "focus";
pub const LENGTH: RangeInclusive<i64> = 5..=180;

/// What grows, and after how many days in a row. The ids are pictures in `lake.json`.
const GROWS: [(u32, &str, &str); 5] = [
    (2, "lilies", "Water lilies"),
    (3, "lantern", "A lantern on the shore"),
    (5, "boat", "A little boat"),
    (10, "hut", "A hut on the island"),
    (20, "balloon", "A balloon in the sky"),
];

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
struct Running {
    until: i64,
    minutes: i64,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
struct Kept {
    now: Option<Running>,
    /// The last day with a finished focus, how many were finished on it, and the streak it stands at.
    day: Option<NaiveDate>,
    today: u32,
    streak: u32,
    best: u32,
}

/// Whether a streak that stood on `last` goes on at `day`: only weekend days lie between them.
fn goes_on(last: NaiveDate, day: NaiveDate) -> bool {
    last < day && (day - last).num_days() <= 3 && (1..(day - last).num_days()).all(|n| matches!((last + Duration::days(n)).weekday(), Weekday::Sat | Weekday::Sun))
}

impl Kept {
    fn finish(&mut self, day: NaiveDate) {
        match self.day {
            // A clock set back must not start over.
            Some(last) if last >= day => self.today += 1,
            last => {
                self.streak = if last.is_some_and(|last| goes_on(last, day)) { self.streak + 1 } else { 1 };
                (self.day, self.today) = (Some(day), 1);
            }
        }
        self.best = self.best.max(self.streak);
    }

    /// A focus whose time is over has been finished, also when nobody was looking.
    fn settle(&mut self, now: i64, day_of: impl Fn(i64) -> Option<NaiveDate>) {
        if let Some(run) = self.now.filter(|run| run.until <= now) {
            self.now = None;
            if let Some(day) = day_of(run.until) {
                self.finish(day);
            }
        }
    }
}

fn local_day(ts: i64) -> Option<NaiveDate> {
    Local.timestamp_opt(ts, 0).earliest().map(|t| t.date_naive())
}

fn change(store: &Store, now: i64, edit: impl FnOnce(&mut Kept)) -> Result<Kept> {
    let mut kept = Kept::default();
    store.kv_update(KEY, |old| {
        kept = old.and_then(|text| serde_json::from_str(&text).ok()).unwrap_or_default();
        kept.settle(now, local_day);
        edit(&mut kept);
        serde_json::to_string(&kept).unwrap_or_else(|_| "{}".into())
    })?;
    Ok(kept)
}

/// Start one. One that is going is replaced.
pub fn start(store: &Store, clock: &Clock, minutes: i64) -> Result<()> {
    change(store, clock.now, |kept| kept.now = Some(Running { until: clock.now + minutes * 60, minutes })).map(|_| ())
}

pub fn stop(store: &Store, clock: &Clock) -> Result<()> {
    change(store, clock.now, |kept| kept.now = None).map(|_| ())
}

/// `focus` in `GET /api/lake`.
pub fn now(store: &Store, clock: &Clock) -> Result<Value> {
    let kept: Kept = store.kv_get(KEY).and_then(|text| serde_json::from_str(&text).ok()).unwrap_or_default();
    let kept = if kept.now.is_some_and(|run| run.until <= clock.now) { change(store, clock.now, |_| {})? } else { kept };
    Ok(shown(&kept, NaiveDate::parse_from_str(&clock.day, "%Y-%m-%d").ok()))
}

fn shown(kept: &Kept, day: Option<NaiveDate>) -> Value {
    let (last, day) = (kept.day.unwrap_or_default(), day.unwrap_or_default());
    let streak = if last >= day || goes_on(last, day) { kept.streak } else { 0 };
    let grown: Vec<Value> = GROWS.iter().filter(|(days, ..)| *days <= kept.best).map(|(days, id, name)| json!({"id": id, "name": name, "why": format!("It grew when you focused {} days in a row. It stays.", crate::lake::count(*days as usize))})).collect();
    let next = GROWS.iter().find(|(days, ..)| *days > kept.best).map(|(days, _, name)| json!({"name": name, "days": days}));
    json!({"until": kept.now.map(|r| r.until), "minutes": kept.now.map(|r| r.minutes), "today": if kept.day == Some(day) { kept.today } else { 0 }, "streak": streak, "grown": grown, "next": next})
}

#[cfg(test)]
mod tests {
    use super::*;

    fn day(text: &str) -> NaiveDate {
        NaiveDate::parse_from_str(text, "%Y-%m-%d").unwrap()
    }

    #[test]
    fn a_streak_rests_at_the_weekend_and_what_grew_stays() {
        let mut kept = Kept::default();
        // Wednesday to Friday, then Monday.
        for d in ["2026-12-16", "2026-12-17", "2026-12-17", "2026-12-18", "2026-12-21"] {
            kept.finish(day(d));
        }
        assert_eq!((kept.streak, kept.best, kept.today), (4, 4, 1));
        let ids = |v: &Value| v["grown"].as_array().unwrap().iter().map(|g| g["id"].as_str().unwrap().to_string()).collect::<Vec<_>>();
        let tuesday = shown(&kept, Some(day("2026-12-22")));
        assert_eq!((tuesday["streak"].as_i64(), tuesday["today"].as_i64(), ids(&tuesday), tuesday["next"]["days"].as_i64()), (Some(4), Some(0), vec!["lilies".into(), "lantern".into()], Some(5)));
        // Wednesday without a Tuesday: the streak is over and the lake is as it was.
        let later = shown(&kept, Some(day("2026-12-23")));
        assert_eq!((later["streak"].as_i64(), ids(&later)), (Some(0), ids(&tuesday)));
        kept.finish(day("2026-12-23"));
        assert_eq!((kept.streak, kept.best), (1, 4));
    }

    #[test]
    fn a_focus_counts_when_its_time_is_over_and_not_before() {
        let store = Store::in_memory().unwrap();
        let clock = |now: i64| Clock { now, day: local_day(now).unwrap().to_string(), day_start: 0, day_end: 0, minutes: 0 };
        let t = 1_800_000_000;
        start(&store, &clock(t), 25).unwrap();
        assert_eq!((now(&store, &clock(t + 60)).unwrap()["until"].as_i64(), now(&store, &clock(t + 60)).unwrap()["today"].as_i64()), (Some(t + 1500), Some(0)));
        stop(&store, &clock(t + 100)).unwrap();
        assert_eq!(now(&store, &clock(t + 1600)).unwrap()["streak"], 0);
        start(&store, &clock(t + 1600), 25).unwrap();
        // Stopping after the end is not stopping early.
        stop(&store, &clock(t + 1600 + 1500)).unwrap();
        let done = now(&store, &clock(t + 1600 + 1500)).unwrap();
        assert_eq!((&done["until"], done["today"].as_i64(), done["streak"].as_i64()), (&Value::Null, Some(1), Some(1)));
    }
}

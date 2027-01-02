//! Focus together: Heron reads by the lake while the owner works, and every day with a focus makes the lake grow.
//!
//! It is company and not a judge. Days add up and are never lost, what has grown stays, and stopping
//! early costs nothing. Only times and day counts are kept, never what the owner worked on.

use crate::brief::Clock;
use crate::store::Store;
use anyhow::Result;
use chrono::{Local, NaiveDate, TimeZone};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::ops::RangeInclusive;

const KEY: &str = "focus";
pub const LENGTH: RangeInclusive<i64> = 5..=180;
/// The break after a focus, in seconds.
const REST: i64 = 5 * 60;

/// What grows, and after how many days with a focus. The ids are pictures in `lake.json`.
const GROWS: [(u32, &str, &str); 5] = [
    (2, "lilies", "Water lilies"),
    (3, "lantern", "A lantern on the shore"),
    (5, "boat", "A little boat"),
    (10, "hut", "A hut on the island"),
    (20, "balloon", "A balloon in the sky"),
];

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
struct Running {
    /// When the focus, or the break after it, is over.
    until: i64,
    minutes: i64,
    /// How long the break after it is, in seconds. 0: none.
    #[serde(default)]
    rest: i64,
    #[serde(default)]
    resting: bool,
    /// The seconds that were left when it was paused. None: it is going.
    #[serde(default)]
    left: Option<i64>,
}

/// The one focus timer, as the Mac app and the phone show it and send it after the owner changed it there.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Session {
    phase: Phase,
    #[serde(default)]
    until: Option<i64>,
    #[serde(default)]
    left: i64,
    #[serde(default)]
    minutes: i64,
    #[serde(default)]
    rest: i64,
    /// What a pause left.
    #[serde(default)]
    from: Option<Phase>,
    /// When the owner last changed it. The newest change wins.
    #[serde(default)]
    at: f64,
}

#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
enum Phase {
    Idle,
    Focusing,
    Paused,
    BreakTime,
    Finished,
}

impl Session {
    fn running(&self, now: i64) -> Result<Option<Running>, &'static str> {
        let resting = match (self.phase, self.from) {
            (Phase::Idle | Phase::Finished, _) => return Ok(None),
            (Phase::BreakTime, _) | (Phase::Paused, Some(Phase::BreakTime)) => true,
            _ => false,
        };
        if !(1..=*LENGTH.end()).contains(&self.minutes) || !(0..=30 * 60).contains(&self.rest) {
            return Err("Choose a focus of up to 180 minutes and a break of up to 30.");
        }
        let whole = if resting { self.rest } else { self.minutes * 60 };
        let left = (self.phase == Phase::Paused).then(|| self.left.clamp(0, whole));
        let until = match (left, self.until) {
            (Some(_), _) => 0,
            // One from a phone that was away may be over by now.
            (None, Some(until)) if (now - 24 * 3600..=now + whole + 60).contains(&until) => until,
            _ => return Err("That focus has no end that fits it."),
        };
        Ok(Some(Running { until, minutes: self.minutes, rest: self.rest, resting, left }))
    }
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
struct Kept {
    now: Option<Running>,
    /// The last day with a finished focus, how many were finished on it, and all days with one.
    day: Option<NaiveDate>,
    today: u32,
    days: u32,
    /// When the last one that was counted was over, so that hearing of it twice counts once.
    counted: i64,
    /// When the owner last changed the timer.
    changed: f64,
    /// The longest run of days in a row, from when those counted. Only read.
    #[serde(skip_serializing)]
    best: u32,
}

impl Kept {
    /// What was kept, or nothing yet. Heron once counted days in a row: the best run then is the least it was in total.
    fn read(text: Option<String>) -> Self {
        let mut kept: Kept = text.and_then(|text| serde_json::from_str(&text).ok()).unwrap_or_default();
        kept.days = kept.days.max(kept.best);
        kept
    }

    fn finish(&mut self, day: NaiveDate) {
        // A clock set back must not count a day twice.
        if self.day.is_some_and(|last| last >= day) {
            self.today += 1;
        } else {
            self.days += 1;
            (self.day, self.today) = (Some(day), 1);
        }
    }

    /// A focus whose time is over has been finished, also when nobody was looking.
    fn settle(&mut self, now: i64, day_of: impl Fn(i64) -> Option<NaiveDate>) {
        while let Some(run) = self.now.filter(|run| run.left.is_none() && run.until <= now) {
            self.now = (!run.resting && run.rest > 0).then_some(Running { until: run.until + run.rest, resting: true, ..run });
            if !run.resting {
                self.count(run.until, &day_of);
            }
        }
    }

    fn count(&mut self, until: i64, day_of: impl Fn(i64) -> Option<NaiveDate>) {
        if let Some(day) = day_of(until).filter(|_| until != self.counted) {
            self.counted = until;
            self.finish(day);
        }
    }

    /// What the owner changed on one of their devices. An older change than the last one only still counts what it finished.
    fn take(&mut self, run: Option<Running>, at: f64, now: i64) {
        if at < self.changed {
            if let Some(run) = run.filter(|run| !run.resting && run.left.is_none() && run.until <= now) {
                self.count(run.until, local_day);
            }
            return;
        }
        (self.now, self.changed) = (run, at);
    }

    fn session(&self, now: i64) -> Session {
        let Some(run) = self.now else {
            return Session { phase: Phase::Idle, until: None, left: 0, minutes: 0, rest: 0, from: None, at: self.changed };
        };
        let phase = if run.resting { Phase::BreakTime } else { Phase::Focusing };
        Session {
            phase: if run.left.is_some() { Phase::Paused } else { phase },
            until: run.left.is_none().then_some(run.until),
            left: run.left.unwrap_or(run.until - now).max(0),
            minutes: run.minutes,
            rest: run.rest,
            from: run.left.map(|_| phase),
            at: self.changed,
        }
    }
}

fn local_day(ts: i64) -> Option<NaiveDate> {
    Local.timestamp_opt(ts, 0).earliest().map(|t| t.date_naive())
}

fn change(store: &Store, now: i64, edit: impl FnOnce(&mut Kept)) -> Result<Kept> {
    let mut kept = Kept::default();
    store.kv_update(KEY, |old| {
        kept = Kept::read(old);
        kept.settle(now, local_day);
        edit(&mut kept);
        kept.settle(now, local_day);
        serde_json::to_string(&kept).unwrap_or_else(|_| "{}".into())
    })?;
    Ok(kept)
}

/// Start one. One that is going is replaced.
pub fn start(store: &Store, clock: &Clock, minutes: i64) -> Result<()> {
    change(store, clock.now, |kept| {
        let run = Running { until: clock.now + minutes * 60, minutes, rest: REST, resting: false, left: None };
        kept.take(Some(run), kept.changed.max(clock.now as f64), clock.now);
    })
    .map(|_| ())
}

/// Take over what the owner did with the timer on the Mac or the phone.
pub fn share(store: &Store, clock: &Clock, session: &Session) -> Result<Result<Value, &'static str>> {
    let run = match session.running(clock.now) {
        Ok(run) => run,
        Err(why) => return Ok(Err(why)),
    };
    // A device whose clock is ahead must not win over everything after it.
    let at = if session.at.is_finite() { session.at.min(clock.now as f64 + 1.0) } else { 0.0 };
    let kept = change(store, clock.now, |kept| kept.take(run, at, clock.now))?;
    Ok(Ok(json!(kept.session(clock.now))))
}

/// The timer as it is now.
pub fn session(store: &Store, clock: &Clock) -> Value {
    let mut kept = Kept::read(store.kv_get(KEY));
    kept.settle(clock.now, local_day);
    json!(kept.session(clock.now))
}

pub fn stop(store: &Store, clock: &Clock) -> Result<()> {
    change(store, clock.now, |kept| kept.take(None, kept.changed.max(clock.now as f64), clock.now)).map(|_| ())
}

/// `focus` in `GET /api/lake`.
pub fn now(store: &Store, clock: &Clock) -> Result<Value> {
    let kept = Kept::read(store.kv_get(KEY));
    let kept = if kept.now.is_some_and(|run| run.left.is_none() && run.until <= clock.now) { change(store, clock.now, |_| {})? } else { kept };
    let mut focus = shown(&kept, NaiveDate::parse_from_str(&clock.day, "%Y-%m-%d").ok());
    focus["session"] = json!(kept.session(clock.now));
    Ok(focus)
}

fn shown(kept: &Kept, day: Option<NaiveDate>) -> Value {
    let grown: Vec<Value> = GROWS.iter().filter(|(days, ..)| *days <= kept.days).map(|(days, id, name)| json!({"id": id, "name": name, "why": format!("It grew after {} days with a focus. It stays.", crate::lake::count(*days as usize))})).collect();
    let next = GROWS.iter().find(|(days, ..)| *days > kept.days).map(|(days, _, name)| json!({"name": name, "days": days}));
    let going = kept.now.filter(|run| !run.resting && run.left.is_none());
    json!({"until": going.map(|r| r.until), "minutes": going.map(|r| r.minutes), "today": if day.is_some() && kept.day == day { kept.today } else { 0 }, "days": kept.days, "grown": grown, "next": next})
}

#[cfg(test)]
mod tests {
    use super::*;

    fn day(text: &str) -> NaiveDate {
        NaiveDate::parse_from_str(text, "%Y-%m-%d").unwrap()
    }

    #[test]
    fn days_add_up_over_any_pause_and_what_grew_stays() {
        let mut kept = Kept::default();
        for d in ["2026-12-16", "2026-12-17", "2026-12-17", "2026-12-21"] {
            kept.finish(day(d));
        }
        assert_eq!((kept.days, kept.today), (3, 1));
        let ids = |v: &Value| v["grown"].as_array().unwrap().iter().map(|g| g["id"].as_str().unwrap().to_string()).collect::<Vec<_>>();
        // Weeks later nothing is lost, and the next day counts on.
        let later = shown(&kept, Some(day("2027-02-10")));
        assert_eq!((later["days"].as_i64(), later["today"].as_i64(), ids(&later), later["next"]["days"].as_i64()), (Some(3), Some(0), vec!["lilies".into(), "lantern".into()], Some(5)));
        kept.finish(day("2027-02-10"));
        kept.finish(day("2027-02-09"));
        assert_eq!((kept.days, kept.today), (4, 2), "a clock set back counts no day twice");
    }

    #[test]
    fn what_grew_from_days_in_a_row_is_kept() {
        let old = r#"{"now":null,"day":"2026-12-23","today":1,"streak":1,"best":10}"#;
        let mut kept = Kept::read(Some(old.into()));
        assert_eq!(shown(&kept, None)["grown"].as_array().unwrap().len(), 4);
        kept.finish(day("2026-12-24"));
        assert_eq!(Kept::read(Some(serde_json::to_string(&kept).unwrap())).days, 11);
    }

    #[test]
    fn the_mac_and_the_phone_share_one_timer() {
        let store = Store::in_memory().unwrap();
        let clock = |now: i64| Clock { now, day: local_day(now).unwrap().to_string(), day_start: 0, day_end: 0, minutes: 0 };
        let t = 1_800_000_000;
        let send = |now: i64, v: Value| share(&store, &clock(now), &serde_json::from_value(v).unwrap()).unwrap();
        let count = |at: i64| now(&store, &clock(at)).unwrap()["today"].as_i64().unwrap();
        start(&store, &clock(t), 25).unwrap();
        let paused = send(t + 60, json!({"phase": "paused", "left": 1440, "minutes": 25, "rest": 300, "from": "focusing", "at": t + 60})).unwrap();
        assert_eq!((&paused["phase"], &paused["left"], &paused["from"]), (&json!("paused"), &json!(1440), &json!("focusing")));
        assert_eq!((&now(&store, &clock(t + 9000)).unwrap()["until"], count(t + 9000)), (&Value::Null, 0), "a pause has no end");
        // Resumed on a phone that was away until all of it was over.
        let back = json!({"phase": "focusing", "until": t + 2000, "left": 1440, "minutes": 25, "rest": 300, "at": t + 560});
        assert_eq!(send(t + 2100, back.clone()).unwrap()["phase"], "breakTime");
        send(t + 2100, back).unwrap();
        assert_eq!(count(t + 2100), 1, "heard twice, counted once");
        assert_eq!(session(&store, &clock(t + 2300))["phase"], "idle");
        // A change from before the newest one is late. What it finished still counts.
        stop(&store, &clock(t + 4000)).unwrap();
        let late = json!({"phase": "focusing", "until": t + 3900, "minutes": 25, "rest": 300, "at": t + 2400});
        assert_eq!((&send(t + 4100, late).unwrap()["phase"], count(t + 4100)), (&json!("idle"), 2));
        for bad in [json!({"phase": "focusing", "minutes": 25}), json!({"phase": "focusing", "minutes": 999, "until": t + 4200}), json!({"phase": "focusing", "minutes": 5, "until": t + 99_999})] {
            assert!(send(t + 4100, bad).is_err());
        }
    }

    #[test]
    fn a_focus_counts_when_its_time_is_over_and_not_before() {
        let store = Store::in_memory().unwrap();
        let clock = |now: i64| Clock { now, day: local_day(now).unwrap().to_string(), day_start: 0, day_end: 0, minutes: 0 };
        let t = 1_800_000_000;
        start(&store, &clock(t), 25).unwrap();
        assert_eq!((now(&store, &clock(t + 60)).unwrap()["until"].as_i64(), now(&store, &clock(t + 60)).unwrap()["today"].as_i64()), (Some(t + 1500), Some(0)));
        stop(&store, &clock(t + 100)).unwrap();
        assert_eq!(now(&store, &clock(t + 1600)).unwrap()["days"], 0);
        start(&store, &clock(t + 1600), 25).unwrap();
        // Stopping after the end is not stopping early.
        stop(&store, &clock(t + 1600 + 1500)).unwrap();
        let done = now(&store, &clock(t + 1600 + 1500)).unwrap();
        assert_eq!((&done["until"], done["today"].as_i64(), done["days"].as_i64()), (&Value::Null, Some(1), Some(1)));
    }
}

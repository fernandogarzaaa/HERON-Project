//! Reading an iCalendar (ICS) feed into events.
//!
//! Times are read in the zone the feed gives them (`TZID=`, `Z` for UTC, or none for a time on the
//! owner's own clock). When a feed names a zone that nothing explains, the hour can't be known: the event is
//! listed for that day with the clock reading in its title, and nothing is timed by it. A repeating event becomes one event per occurrence for the coming weeks,
//! following its rule (`FREQ`, `INTERVAL`, `BYDAY`, `BYMONTHDAY`, `BYMONTH`, `BYSETPOS`, `WKST`,
//! `COUNT`, `UNTIL`), without the occurrences the feed cancelled (`EXDATE`, `STATUS:CANCELLED`) and with the
//! ones it moved (`RECURRENCE-ID`) at their new time.

use super::{organizer_email, Event, DAY};
use super::zones::{Zone, Zones};
use chrono::{Datelike, NaiveDate, NaiveDateTime, NaiveTime, Weekday};
use std::collections::HashSet;

/// How far ahead every occurrence of a repeating event is listed. Past that, up to the feed's
/// window, only the next one is.
const EVERY_OCCURRENCE_DAYS: i64 = 35;
/// How far ahead and back any event is kept.
const AHEAD_DAYS: i64 = 120;
pub(super) const BACK_DAYS: i64 = 7;
/// How far back one occurrence of a repeating event that is still going on is looked for.
const LONGEST: i64 = 60 * DAY;
/// The most events one feed gives.
pub(super) const MOST_EVENTS: usize = 5000;
/// The most days one rule is followed for. A rule older than this many days shows nothing new.
const MOST_DAYS: i64 = 366 * 60;
/// The most days all the rules of one feed are followed for together. A feed that needs more
/// gives the events found up to there.
const MOST_DAYS_A_FEED: i64 = 400_000;

/// What one feed holds around today.
#[derive(Debug)]
pub(crate) struct Feed {
    pub events: Vec<Event>,
    /// False when there may be more events than these: a limit was reached before the end.
    pub complete: bool,
}

struct Time {
    moment: i64,
    all_day: bool,
    /// The reading on the clock the event repeats by, and that clock.
    reading: NaiveDateTime,
    zone: Zone,
    /// The clock reading in a zone nobody knows. The event then counts as one for the whole day.
    unsure: Option<NaiveTime>,
}

/// One `DTSTART`-like value. `params` is the part of the property name after the first `;`.
fn time(params: &str, value: &str, zones: &Zones) -> Option<Time> {
    let v = value.trim();
    if v.len() == 8 {
        // A whole day is that day on the owner's clock, wherever the feed was made.
        let reading = NaiveDate::parse_from_str(v, "%Y%m%d").ok()?.and_time(NaiveTime::MIN);
        return Some(Time { moment: Zone::Own.moment(reading)?, all_day: true, reading, zone: Zone::Own, unsure: None });
    }
    let reading = NaiveDateTime::parse_from_str(v.trim_end_matches('Z'), "%Y%m%dT%H%M%S").ok()?;
    if v.ends_with('Z') {
        // It repeats by UTC too: when the owner's clocks change, its hour on them moves.
        return Some(Time { moment: reading.and_utc().timestamp(), all_day: false, reading, zone: Zone::Named(chrono_tz::Tz::UTC), unsure: None });
    }
    let Some(zone) = zones.named(params) else {
        let day = reading.date().and_time(NaiveTime::MIN);
        return Some(Time { moment: Zone::Own.moment(day)?, all_day: true, reading: day, zone: Zone::Own, unsure: Some(reading.time()) });
    };
    Some(Time { moment: zone.moment(reading)?, all_day: false, reading, zone, unsure: None })
}

fn text(v: &str) -> String {
    v.replace("\\n", " ").replace("\\N", " ").replace("\\,", ",").replace("\\;", ";").replace("\\\\", "\\").trim().to_string()
}

/// An `ATTENDEE` line's address and answer. A name in quotes can hold any sign, so it is left out first.
fn attendee(line: &str) -> (String, String) {
    let plain: String = line.split('"').step_by(2).collect();
    let (params, who) = plain.split_once(':').unwrap_or((&plain, ""));
    // No answer means the same as "needs action" (RFC 5545, 3.2.12).
    let answer = params.split(';').find_map(|p| p.strip_prefix("PARTSTAT=")).unwrap_or("NEEDS-ACTION");
    (organizer_email(who), answer.to_string())
}

#[derive(Default)]
struct Raw {
    uid: String,
    title: String,
    location: String,
    organizer: String,
    attendees: Vec<(String, String)>,
    start: Option<Time>,
    end: Option<i64>,
    rule: String,
    /// Occurrences the feed took out of the series.
    without: Vec<i64>,
    /// Set on an event that replaces one occurrence of a series: that occurrence's own time.
    replaces: Option<i64>,
    cancelled: bool,
}

struct Rule {
    freq: String,
    interval: i64,
    until: Option<i64>,
    count: Option<i64>,
    /// (position in the month or 0 for every one, weekday)
    days: Vec<(i32, Weekday)>,
    month_days: Vec<i32>,
    months: Vec<u32>,
    positions: Vec<i32>,
    week_start: Weekday,
}

pub(super) fn weekday(code: &str) -> Option<Weekday> {
    Some(match code {
        "MO" => Weekday::Mon,
        "TU" => Weekday::Tue,
        "WE" => Weekday::Wed,
        "TH" => Weekday::Thu,
        "FR" => Weekday::Fri,
        "SA" => Weekday::Sat,
        "SU" => Weekday::Sun,
        _ => return None,
    })
}

fn rule(raw: &str, zone: Zone) -> Option<Rule> {
    let get = |k: &str| raw.split(';').find_map(|p| p.trim().strip_prefix(k).and_then(|v| v.strip_prefix('=')));
    let list = |k: &str| get(k).map(|v| v.split(',').map(str::trim).filter(|p| !p.is_empty()).collect::<Vec<_>>()).unwrap_or_default();
    let freq = get("FREQ")?.to_uppercase();
    if !matches!(freq.as_str(), "DAILY" | "WEEKLY" | "MONTHLY" | "YEARLY") {
        return None;
    }
    // An end given as a day includes that whole day; one given as a time is in the series' zone unless it says UTC.
    let until = get("UNTIL").and_then(|v| {
        let v = v.trim();
        if v.len() == 8 {
            let day = NaiveDate::parse_from_str(v, "%Y%m%d").ok()?;
            return zone.moment(day.and_hms_opt(23, 59, 59)?);
        }
        let reading = NaiveDateTime::parse_from_str(v.trim_end_matches('Z'), "%Y%m%dT%H%M%S").ok()?;
        if v.ends_with('Z') { Some(reading.and_utc().timestamp()) } else { zone.moment(reading) }
    });
    let days = list("BYDAY")
        .iter()
        .filter_map(|d| {
            let split = d.len().checked_sub(2)?;
            let (position, code) = (d.get(..split)?, d.get(split..)?);
            Some((if position.is_empty() { 0 } else { position.parse().ok()? }, weekday(&code.to_uppercase())?))
        })
        .collect();
    Some(Rule {
        freq,
        interval: get("INTERVAL").and_then(|v| v.parse().ok()).unwrap_or(1).clamp(1, 1000),
        until,
        count: get("COUNT").and_then(|v| v.parse().ok()),
        days,
        month_days: list("BYMONTHDAY").iter().filter_map(|d| d.parse().ok()).filter(|d: &i32| (1..=31).contains(&d.unsigned_abs())).collect(),
        months: list("BYMONTH").iter().filter_map(|d| d.parse().ok()).filter(|m| (1..=12).contains(m)).collect(),
        positions: list("BYSETPOS").iter().filter_map(|d| d.parse().ok()).filter(|p: &i32| *p != 0).collect(),
        week_start: get("WKST").and_then(|d| weekday(&d.trim().to_uppercase())).unwrap_or(Weekday::Mon),
    })
}

fn days_in_month(year: i32, month: u32) -> u32 {
    let next = if month == 12 { NaiveDate::from_ymd_opt(year + 1, 1, 1) } else { NaiveDate::from_ymd_opt(year, month + 1, 1) };
    next.and_then(|n| n.pred_opt()).map(|d| d.day()).unwrap_or(28)
}

impl Rule {
    /// The days of `day`'s month the rule names, before `BYSETPOS` picks among them.
    fn month_matches(&self, year: i32, month: u32, first: NaiveDate) -> Vec<NaiveDate> {
        let last = days_in_month(year, month);
        let all = (1..=last).filter_map(|d| NaiveDate::from_ymd_opt(year, month, d));
        if !self.month_days.is_empty() || !self.days.is_empty() {
            return all
                .filter(|d| {
                    let nth = (d.day() as i32 - 1) / 7 + 1;
                    let from_end = -((last as i32 - d.day() as i32) / 7 + 1);
                    self.on_month_day(*d) && (self.days.is_empty() || self.days.iter().any(|(position, wd)| *wd == d.weekday() && (*position == 0 || *position == nth || *position == from_end)))
                })
                .collect();
        }
        // The day of the month the series started on; a month without it has no occurrence.
        NaiveDate::from_ymd_opt(year, month, first.day()).into_iter().collect()
    }

    fn on_month_day(&self, day: NaiveDate) -> bool {
        let last = days_in_month(day.year(), day.month()) as i32;
        self.month_days.is_empty() || self.month_days.iter().any(|d| if *d > 0 { *d } else { last + 1 + d } == day.day() as i32)
    }

    fn in_month(&self, day: NaiveDate) -> bool {
        self.months.is_empty() || self.months.contains(&day.month())
    }

    fn picked(&self, mut matches: Vec<NaiveDate>, day: NaiveDate) -> bool {
        if !self.positions.is_empty() {
            let n = matches.len() as i32;
            let keep: HashSet<i32> = self.positions.iter().map(|p| if *p > 0 { *p - 1 } else { n + *p }).collect();
            matches = matches.into_iter().enumerate().filter(|(i, _)| keep.contains(&(*i as i32))).map(|(_, d)| d).collect();
        }
        matches.contains(&day)
    }

    /// Whether the series started on `first` has an occurrence on `day`.
    fn falls_on(&self, first: NaiveDate, day: NaiveDate) -> bool {
        if day < first {
            return false;
        }
        let months_apart = (day.year() - first.year()) as i64 * 12 + day.month() as i64 - first.month() as i64;
        match self.freq.as_str() {
            "DAILY" => (day - first).num_days() % self.interval == 0 && (self.days.is_empty() || self.days.iter().any(|(_, wd)| *wd == day.weekday())) && self.on_month_day(day) && self.in_month(day),
            "WEEKLY" => {
                let week = |d: NaiveDate| d - chrono::Duration::days(d.weekday().days_since(self.week_start) as i64);
                let on_day = |d: &NaiveDate| self.in_month(*d) && if self.days.is_empty() { d.weekday() == first.weekday() } else { self.days.iter().any(|(_, wd)| *wd == d.weekday()) };
                ((week(day) - week(first)).num_days() / 7) % self.interval == 0 && self.picked(week(day).iter_days().take(7).filter(on_day).collect(), day)
            }
            "MONTHLY" => months_apart % self.interval == 0 && self.in_month(day) && self.picked(self.month_matches(day.year(), day.month(), first), day),
            "YEARLY" => {
                let years = (day.year() - first.year()) as i64;
                let in_month = if self.months.is_empty() { day.month() == first.month() } else { self.months.contains(&day.month()) };
                years % self.interval == 0 && in_month && self.picked(self.month_matches(day.year(), day.month(), first), day)
            }
            _ => false,
        }
    }
}

/// The moments a series happens at that fall in the window, oldest first.
fn occurrences(r: &Rule, start: &Time, without: &HashSet<i64>, from: i64, to: i64, every_until: i64, days_left: &mut i64) -> Vec<i64> {
    let first = start.reading.date();
    let clock = start.reading.time();
    let mut out = vec![];
    // A series that ends after a number of occurrences has to be counted from its start. Any
    // other can be picked up a day before the window.
    let begin = match (r.count, start.zone.reading(from - DAY)) {
        (None, Some(near)) if near.date() > first => near.date(),
        _ => first,
    };
    let mut seen = 0i64;
    let mut day = begin;
    for _ in 0..MOST_DAYS {
        if *days_left <= 0 {
            break;
        }
        *days_left -= 1;
        if r.falls_on(first, day) {
            if r.count.is_some_and(|c| seen >= c) {
                break;
            }
            seen += 1;
            if let Some(moment) = start.zone.moment(day.and_time(clock)) {
                if r.until.is_some_and(|u| moment > u) || moment > to {
                    break;
                }
                if moment >= from && !without.contains(&moment) {
                    out.push(moment);
                    if moment > every_until {
                        break; // past the weeks listed in full, the next one is enough
                    }
                }
            }
        }
        let Some(next) = day.succ_opt() else { break };
        day = next;
    }
    out
}

/// Parse an iCalendar feed into the events around `now`.
pub(super) fn parse(feed: &str, now: i64) -> Feed {
    let mut lines: Vec<String> = vec![];
    for raw in feed.lines() {
        let raw = raw.trim_end_matches('\r');
        if raw.starts_with([' ', '\t']) && !lines.is_empty() {
            lines.last_mut().unwrap().push_str(&raw[1..]);
        } else {
            lines.push(raw.to_string());
        }
    }
    let zones = Zones::of(&lines);
    let mut raws: Vec<Raw> = vec![];
    let mut cur: Option<Raw> = None;
    for line in lines {
        if line == "BEGIN:VEVENT" {
            cur = Some(Raw::default());
            continue;
        }
        if line == "END:VEVENT" {
            raws.extend(cur.take().filter(|e| {
                (e.start.is_some() && !e.title.is_empty() && !e.cancelled)
                    || (e.cancelled && !e.uid.is_empty() && e.replaces.is_some())
            }));
            continue;
        }
        let Some(e) = cur.as_mut() else { continue };
        let Some((name, value)) = line.split_once(':') else { continue };
        let (name, params) = name.split_once(';').unwrap_or((name, ""));
        match name {
            "SUMMARY" => e.title = text(value),
            "LOCATION" => e.location = text(value),
            "UID" => e.uid = value.trim().to_string(),
            "RRULE" => e.rule = value.trim().to_string(),
            "STATUS" => e.cancelled = value.trim().eq_ignore_ascii_case("CANCELLED"),
            "EXDATE" => e.without.extend(value.split(',').filter_map(|v| time(params, v, &zones)).map(|t| t.moment)),
            "RECURRENCE-ID" => e.replaces = time(params, value, &zones).map(|t| t.moment),
            "DTSTART" => e.start = time(params, value, &zones),
            "DTEND" => e.end = time(params, value, &zones).filter(|t| t.unsure.is_none()).map(|t| t.moment),
            "ORGANIZER" => e.organizer = organizer_email(value),
            "ATTENDEE" => e.attendees.push(attendee(&line)),
            _ => {}
        }
    }
    // Occurrences that another entry of the feed replaces or cancels, by series.
    let replaced: HashSet<(String, i64)> = raws.iter().filter_map(|e| e.replaces.map(|at| (e.uid.clone(), at))).collect();
    let (from, to) = (now - BACK_DAYS * DAY, now + AHEAD_DAYS * DAY);
    let mut events = vec![];
    let mut days_left = MOST_DAYS_A_FEED;
    let mut complete = true;
    for e in &raws {
        let Some(start) = &e.start else { continue };
        if e.cancelled {
            continue;
        }
        let length = e.end.map(|end| end - start.moment);
        let title = match start.unsure {
            Some(at) => format!("{} ({}, time zone unknown)", e.title, at.format("%H:%M")),
            None => e.title.clone(),
        };
        let one = |moment: i64, repeats: &str| Event { uid: e.uid.clone(), occurrence: e.replaces.or_else(|| (!repeats.is_empty()).then_some(moment)), title: title.clone(), start: moment, end: length.map(|l| moment + l), all_day: start.all_day, location: e.location.clone(), repeats: repeats.to_string(), organizer: e.organizer.clone(), attendees: e.attendees.clone() };
        match rule(&e.rule, start.zone).filter(|_| e.replaces.is_none()) {
            Some(r) => {
                let mut without: HashSet<i64> = e.without.iter().copied().collect();
                without.extend(replaced.iter().filter(|(uid, _)| *uid == e.uid).map(|(_, at)| *at));
                // An occurrence that has begun today still belongs to today's list.
                let found = occurrences(&r, start, &without, now - length.unwrap_or(0).clamp(DAY, LONGEST), to, now + EVERY_OCCURRENCE_DAYS * DAY, &mut days_left);
                let repeats = r.freq.to_lowercase();
                // Keep what is still to come, and the one that has begun if it is today's or still going.
                let today = Zone::Own.reading(now).map(|t| t.date());
                let still_on = |m: i64| m + length.unwrap_or(0).max(0) > now || Zone::Own.reading(m).map(|t| t.date()) == today;
                let begun = found.iter().copied().rfind(|m| *m < now && still_on(*m));
                events.extend(begun.into_iter().chain(found.iter().copied().filter(|m| *m >= now)).map(|m| one(m, &repeats)));
            }
            None if (from..=to).contains(&start.moment) || (start.moment < from && start.moment + length.unwrap_or(0) > now) => events.push(one(start.moment, "")),
            None => {}
        }
        if events.len() >= 2 * MOST_EVENTS {
            complete &= !keep_nearest(&mut events, now);
        }
    }
    events.retain(|e| (from..=to).contains(&e.start) || (e.start < from && e.end.is_some_and(|end| end > now)));
    complete &= !keep_nearest(&mut events, now);
    events.sort_by_key(|e| e.start);
    Feed { events, complete: complete && days_left > 0 }
}

/// Bring the events down to the limit. Returns whether any had to go.
fn keep_nearest(events: &mut Vec<Event>, now: i64) -> bool {
    let over = events.len() > MOST_EVENTS;
    if over {
        events.sort_by_key(|e| (e.end.unwrap_or(e.start) < now, e.start.abs_diff(now)));
        events.truncate(MOST_EVENTS);
    }
    over
}

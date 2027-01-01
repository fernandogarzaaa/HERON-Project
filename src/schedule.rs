//! Time expressions for reminders and recurring jobs: cron (5-field), "in 10m",
//! "every 2h", "daily 09:00", "tomorrow 8:30", or an absolute date-time.

use anyhow::{anyhow, bail, Result};
use chrono::{DateTime, Datelike, Duration, Local, NaiveDate, NaiveDateTime, NaiveTime, TimeZone, Timelike};

#[derive(Debug, Clone, PartialEq)]
pub struct Cron {
    minutes: Vec<bool>,
    hours: Vec<bool>,
    dom: Vec<bool>,
    months: Vec<bool>,
    dow: Vec<bool>,
    dom_any: bool,
    dow_any: bool,
}

fn parse_field(field: &str, min: u32, max: u32) -> Result<Vec<bool>> {
    let mut set = vec![false; (max + 1) as usize];
    for part in field.split(',') {
        let (range, step) = match part.split_once('/') {
            Some((r, s)) => (r, s.parse::<u32>().map_err(|_| anyhow!("bad step in '{part}'"))?),
            None => (part, 1),
        };
        if step == 0 {
            bail!("step cannot be 0 in '{part}'");
        }
        let (lo, hi) = if range == "*" {
            (min, max)
        } else if let Some((a, b)) = range.split_once('-') {
            (a.parse()?, b.parse()?)
        } else {
            let v: u32 = range.parse().map_err(|_| anyhow!("bad cron value '{range}'"))?;
            (v, if part.contains('/') { max } else { v })
        };
        if lo < min || hi > max || lo > hi {
            bail!("cron value out of range in '{part}' (allowed {min}-{max})");
        }
        let mut v = lo;
        while v <= hi {
            set[v as usize] = true;
            // A step larger than the range (even one near the largest number) just means "once".
            match v.checked_add(step) {
                Some(next) => v = next,
                None => break,
            }
        }
    }
    Ok(set)
}

impl Cron {
    pub fn parse(expr: &str) -> Result<Cron> {
        let f: Vec<&str> = expr.split_whitespace().collect();
        if f.len() != 5 {
            bail!("cron needs 5 fields (minute hour day-of-month month day-of-week), got {}", f.len());
        }
        let mut dow = parse_field(f[4], 0, 7)?;
        if dow[7] {
            dow[0] = true; // 7 and 0 both mean Sunday
        }
        Ok(Cron {
            minutes: parse_field(f[0], 0, 59)?,
            hours: parse_field(f[1], 0, 23)?,
            dom: parse_field(f[2], 1, 31)?,
            months: parse_field(f[3], 1, 12)?,
            dow,
            dom_any: f[2] == "*",
            dow_any: f[4] == "*",
        })
    }

    fn day_matches(&self, d: NaiveDate) -> bool {
        if !self.months[d.month() as usize] {
            return false;
        }
        let dom = self.dom[d.day() as usize];
        let dow = self.dow[d.weekday().num_days_from_sunday() as usize];
        // Standard cron: when both day fields are restricted, either may match.
        match (self.dom_any, self.dow_any) {
            (true, true) => true,
            (true, false) => dow,
            (false, true) => dom,
            (false, false) => dom || dow,
        }
    }

    /// First matching time strictly after `after`.
    pub fn next_after(&self, after: DateTime<Local>) -> Option<DateTime<Local>> {
        self.next_in(after)
    }

    fn next_in<Z: TimeZone>(&self, after: DateTime<Z>) -> Option<DateTime<Z>> {
        let zone = after.timezone();
        // The clock's own digits first: a moment in the hour that repeats when clocks go back can't have
        // its seconds set, because that time of day exists twice.
        let start = (after.clone() + Duration::minutes(1)).naive_local().with_second(0)?.with_nanosecond(0)?;
        // A job for every hour goes on through the repeated hour. One for a time of day runs once.
        let every_hour = self.hours.iter().all(|h| *h);
        let mut date = start.date();
        for day in 0..(366 * 5) {
            if self.day_matches(date) {
                for h in 0..24u32 {
                    if !self.hours[h as usize] {
                        continue;
                    }
                    let mut soonest: Option<DateTime<Z>> = None;
                    for m in 0..60u32 {
                        if !self.minutes[m as usize] {
                            continue;
                        }
                        let cand = NaiveDateTime::new(date, NaiveTime::from_hms_opt(h, m, 0)?);
                        if day == 0 && cand < start && !every_hour {
                            continue;
                        }
                        // A local time can exist twice (the hour repeated when clocks go back) or not at
                        // all (the hour skipped when they go forward). Take the first real moment that is
                        // truly later than `after`; otherwise a job in the repeated hour would be given a
                        // time already past and run again on every check.
                        let moment = match zone.from_local_datetime(&cand) {
                            chrono::LocalResult::Single(t) => Some(t).filter(|t| *t > after),
                            chrono::LocalResult::Ambiguous(first, second) => [first, second].into_iter().find(|t| *t > after),
                            // A daily 2:30 on the day that has none runs as soon as the clock goes on.
                            chrono::LocalResult::None if every_hour => None,
                            chrono::LocalResult::None => moment_in(&zone, cand).filter(|t| *t > after),
                        };
                        soonest = soonest.into_iter().chain(moment).min();
                    }
                    if soonest.is_some() {
                        return soonest;
                    }
                }
            }
            date = date.succ_opt()?;
        }
        None
    }
}

#[path = "schedule_words.rs"]
mod words;
pub use words::due_date;

#[derive(Debug, Clone, PartialEq)]
pub struct When {
    /// Cron expression if recurring, empty if one-shot.
    pub cron: String,
    pub next_run: i64,
}

fn parse_duration(s: &str) -> Option<Duration> {
    let s = s.trim().to_lowercase();
    let split = s.find(|c: char| !c.is_ascii_digit() && c != ' ')?;
    let n: i64 = s[..split].trim().parse().ok()?;
    if n <= 0 {
        return None;
    }
    match s[split..].trim() {
        "s" | "sec" | "secs" | "second" | "seconds" => Duration::try_seconds(n),
        "m" | "min" | "mins" | "minute" | "minutes" => Duration::try_minutes(n),
        "h" | "hr" | "hrs" | "hour" | "hours" => Duration::try_hours(n),
        "d" | "day" | "days" => Duration::try_days(n),
        "w" | "week" | "weeks" => Duration::try_weeks(n),
        _ => None,
    }
}

fn parse_time(s: &str) -> Option<NaiveTime> {
    let s = s.trim().to_lowercase().replace(' ', "");
    let (body, pm) = match (s.strip_suffix("am"), s.strip_suffix("pm")) {
        (Some(b), _) => (b, Some(false)),
        (_, Some(b)) => (b, Some(true)),
        _ => (s.as_str(), None),
    };
    let (h, m) = match body.split_once(':') {
        Some((h, m)) => (h.parse::<u32>().ok()?, m.parse::<u32>().ok()?),
        None => (body.parse::<u32>().ok()?, 0),
    };
    let h = match pm {
        Some(_) if !(1..=12).contains(&h) => return None,
        Some(true) => h % 12 + 12,
        Some(false) => h % 12,
        None => h,
    };
    NaiveTime::from_hms_opt(h, m, 0)
}

/// The words after "from", "about" or "named", without a trailing "arrives" or "is added".
fn event_needle(rest: &str) -> String {
    let raw = rest.split_once(" from ").or_else(|| rest.split_once(" about ")).or_else(|| rest.split_once(" named ")).map(|(_, n)| n.trim()).unwrap_or("");
    let raw = raw.trim_matches(['"', '\'', '.']);
    let raw = raw.strip_suffix(" arrives").or_else(|| raw.strip_suffix(" is added")).unwrap_or(raw).trim();
    raw.trim_matches(['"', '\'', '.']).to_lowercase()
}

fn local_ts(dt: NaiveDateTime) -> Result<i64> {
    moment_in(&Local, dt).map(|t| t.timestamp()).ok_or_else(|| anyhow!("That time is skipped when the clocks change. Choose another one."))
}

/// A time the clocks skip as they go forward is taken as the moment they go on.
fn moment_in<Z: TimeZone>(zone: &Z, dt: NaiveDateTime) -> Option<DateTime<Z>> {
    (0..=180).find_map(|later| zone.from_local_datetime(&(dt + Duration::minutes(later))).earliest())
}

/// Recognise "when something happens" expressions. Returns the stored trigger:
/// `@file:<glob>` (a file or folder changes in the working folder), `@email:<text>` (a new email),
/// `@calendar:<text>` (a calendar event is added) or `@message:<text>` (an incoming message).
/// A phrase that names a web address becomes a page watch, `@page:<json>` (see [`crate::page_watch`]).
/// Empty text means any of that kind. Otherwise the sender, title or subject must contain it.
pub fn parse_trigger(expr: &str) -> Option<String> {
    let e = expr.trim();
    // A web address may hold "mail" or end in ".md": it is never one of the phrases below.
    if crate::page_watch::names_a_page(e) {
        return crate::page_watch::parse_phrase(e)?.trigger().ok();
    }
    // ASCII lowercasing keeps every byte offset, so `lower`'s offsets index `e` too.
    let lower = e.to_ascii_lowercase();
    let rest = lower.strip_prefix("when ").or_else(|| lower.strip_prefix("whenever "))?;
    let rest = rest.trim();
    // A path may hold any of the words below.
    let changes = [" changes", " change", " is changed"].iter().any(|end| rest.ends_with(end)) || rest.contains(" changes in ");
    if let Some(target) = changed_file(&e[e.len() - rest.len()..]).filter(|t| changes && (t.contains(['/', '*', '?']) || has_extension(t))) {
        return Some(file_trigger(&target));
    }
    if rest.contains("email") || rest.contains("mail arrives") {
        return Some(format!("@email:{}", event_needle(rest)));
    }
    if rest.contains("calendar") {
        return Some(format!("@calendar:{}", event_needle(rest)));
    }
    if rest.contains("message") {
        return Some(format!("@message:{}", event_needle(rest)));
    }
    Some(file_trigger(&changed_file(&e[e.len() - rest.len()..])?))
}

/// The file or folder in "notes/*.md changes", "a file changes in notes" or "anything in drafts changes".
fn changed_file(original_rest: &str) -> Option<String> {
    let lower_rest = original_rest.to_ascii_lowercase();
    let subject = lower_rest.strip_suffix(" changes").or_else(|| lower_rest.strip_suffix(" change")).or_else(|| lower_rest.strip_suffix(" is changed"));
    let stem = subject.unwrap_or(&lower_rest);
    let target = match stem.split_once(" in ") {
        Some((prefix, _)) if subject.is_none() || generic_file_subject(prefix.trim()) => &original_rest[prefix.len() + 4..stem.len()],
        _ => &original_rest[..subject?.len()],
    };
    Some(target.trim().trim_matches(['"', '\'']).trim_start_matches("./").trim_end_matches('/').to_string())
}

fn has_extension(target: &str) -> bool {
    target.rsplit('/').next().is_some_and(|f| f.contains('.'))
}

fn generic_file_subject(subject: &str) -> bool {
    matches!(subject, "a file" | "any file" | "anything" | "something" | "files" | "my files" | "a folder" | "any folder" | "folders" | "my folder")
}

fn file_trigger(target: &str) -> String {
    if target.is_empty() || generic_file_subject(&target.to_ascii_lowercase()) {
        return "@file:**".into();
    }
    if target.contains(['*', '?']) || has_extension(target) { format!("@file:{target}") } else { format!("@file:{target}/**") }
}

/// What the Reminders form should say about a phrase before it is saved.
/// An event phrase is described as the trigger it becomes. A clock phrase
/// says whether it repeats. An empty phrase says nothing.
pub fn explain_phrase(text: &str, now: DateTime<Local>) -> String {
    let text = text.trim();
    if text.is_empty() {
        return String::new();
    }
    if let Some(trigger) = parse_trigger(text) {
        return describe_trigger(&trigger);
    }
    match parse_when(text, now) {
        Ok(when) if when.cron.is_empty() => format!("Once, at {}", fmt_local(when.next_run, &now)),
        Ok(when) => match next_run(&when.cron, now) {
            Some(ts) => format!("Repeats. Next: {}", fmt_local(ts, &now)),
            None => "Repeats.".into(),
        },
        Err(err) => err.to_string(),
    }
}

fn fmt_local(ts: i64, now: &DateTime<Local>) -> String {
    now.timezone()
        .timestamp_opt(ts, 0)
        .single()
        .map(|t| t.format("%b %d, %H:%M").to_string())
        .unwrap_or_else(|| "that time".into())
}

/// How often a stored cron expression comes round, without the hour: a phone may be in another time
/// zone, and shows the next time itself.
pub fn describe_repeat(cron: &str) -> String {
    let f: Vec<&str> = cron.split_whitespace().collect();
    let [minute, hour, dom, month, dow] = f[..] else { return "Repeats".into() };
    let number = |s: &str| s.parse::<u32>().ok();
    let every = |s: &str, one: &str, many: &str| match s.strip_prefix("*/").and_then(number) {
        Some(1) => Some(one.to_string()),
        Some(n) => Some(format!("Every {n} {many}")),
        None => None,
    };
    if month != "*" {
        return "Repeats".into();
    }
    let days = (dom, dow);
    if days == ("*", "*") {
        let often = if hour == "*" {
            if minute == "*" { Some("Every minute".into()) } else { every(minute, "Every minute", "minutes").or_else(|| number(minute).map(|_| "Every hour".into())) }
        } else {
            every(hour, "Every hour", "hours").filter(|_| number(minute).is_some())
        };
        if let Some(often) = often {
            return often;
        }
    }
    if number(minute).is_none() || number(hour).is_none() {
        return "Repeats".into();
    }
    match days {
        ("*", "*") => "Every day".into(),
        (day, "*") => number(day).map_or_else(|| "Repeats".into(), |d| format!("Every month on day {d}")),
        ("*", _) => {
            let Ok(set) = parse_field(dow, 0, 7) else { return "Repeats".into() };
            let on: Vec<usize> = (1..=7).filter(|d| set[*d] || (*d == 7 && set[0])).collect();
            match on[..] {
                [1, 2, 3, 4, 5, 6, 7] => "Every day".into(),
                [1, 2, 3, 4, 5] => "Every weekday".into(),
                [6, 7] => "Every weekend".into(),
                [day] => format!("Every {}", ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"][day - 1]),
                _ => on.iter().map(|d| ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"][d - 1]).collect::<Vec<_>>().join(", "),
            }
        }
        _ => "Repeats".into(),
    }
}

/// Plain description of a stored trigger, for display.
pub fn describe_trigger(trigger: &str) -> String {
    if let Some(watch) = crate::page_watch::Watch::of(trigger) {
        return watch.describe();
    }
    match trigger.split_once(':') {
        Some(("@file", "**")) => "When any file in your folder changes".into(),
        Some(("@file", glob)) => format!("When {glob} changes"),
        Some(("@email", "")) => "When a new email arrives".into(),
        Some(("@email", needle)) => format!("When an email arrives from or about \"{needle}\""),
        Some(("@calendar", "")) => "When a calendar event is added".into(),
        Some(("@calendar", needle)) => format!("When a calendar event about \"{needle}\" is added"),
        Some(("@message", "")) => "When a message arrives".into(),
        Some(("@message", needle)) => format!("When a message arrives from or about \"{needle}\""),
        _ => trigger.to_string(),
    }
}

/// Parse a human or cron time expression relative to `now`.
/// A phrase that names days of the week and (optionally) a time: which days, as a cron field, and when.
/// Without a time, 9:00 is meant.
fn days_phrase(phrase: &str) -> Option<(&'static str, NaiveTime)> {
    const DAYS: &[(&str, &str)] = &[
        ("weekdays", "1-5"), ("weekday", "1-5"), ("weekends", "0,6"), ("weekend", "0,6"),
        ("mondays", "1"), ("monday", "1"), ("tuesdays", "2"), ("tuesday", "2"), ("wednesdays", "3"), ("wednesday", "3"), ("thursdays", "4"), ("thursday", "4"),
        ("fridays", "5"), ("friday", "5"), ("saturdays", "6"), ("saturday", "6"), ("sundays", "0"), ("sunday", "0"),
    ];
    let (days, rest) = DAYS.iter().find_map(|(name, field)| phrase.strip_prefix(name).map(|rest| (*field, rest)))?;
    // The day name must be a whole word ("monday 9:00", not "mondayish").
    if !(rest.is_empty() || rest.starts_with(' ')) {
        return None;
    }
    let rest = rest.trim().trim_start_matches("at ").trim();
    let time = if rest.is_empty() { NaiveTime::from_hms_opt(9, 0, 0) } else { parse_time(rest) }?;
    Some((days, time))
}

pub fn parse_when(expr: &str, now: DateTime<Local>) -> Result<When> {
    // Everyday wording ("every morning", "at 5pm", "next monday") is put into a form read below.
    let reworded = words::plain(expr, now);
    let e = reworded.as_deref().unwrap_or(expr).trim();
    let lower = e.to_lowercase();

    if let Some(rest) = lower.strip_prefix("in ") {
        let d = parse_duration(rest).ok_or_else(|| anyhow!("could not parse duration '{rest}' (try 'in 10m', 'in 2 hours')"))?;
        let at = now.checked_add_signed(d).ok_or_else(|| anyhow!("'{rest}' is too far in the future"))?;
        return Ok(When { cron: String::new(), next_run: at.timestamp() });
    }
    // "weekdays at 9am", "every weekday 9:00", "weekends 10:00", "every monday at 8", "fridays 17:30"
    if let Some((days, time)) = days_phrase(lower.strip_prefix("every ").unwrap_or(&lower).trim()) {
        return cron_when(&format!("{} {} * * {days}", time.minute(), time.hour()), now);
    }
    if let Some(rest) = lower.strip_prefix("every ") {
        let rest = rest.trim();
        let cron = if let Some(t) = rest.strip_prefix("day at ").or_else(|| rest.strip_prefix("day ")).and_then(parse_time) {
            format!("{} {} * * *", t.minute(), t.hour())
        } else {
            let d = parse_duration(rest).or_else(|| parse_duration(&format!("1 {rest}"))).ok_or_else(|| anyhow!(words::every_help(rest)))?;
            let mins = d.num_minutes();
            match mins {
                // A clock schedule has whole minutes.
                _ if d.num_seconds() % 60 != 0 => bail!("interval '{rest}' does not divide evenly into a clock schedule; use whole minutes instead"),
                1..=59 if 60 % mins == 0 => format!("*/{mins} * * * *"),
                60..=1439 if mins % 60 == 0 && 24 % (mins / 60) == 0 => format!("0 */{} * * *", mins / 60),
                1440 => format!("{} {} * * *", now.minute(), now.hour()),
                10080 => format!("{} {} * * {}", now.minute(), now.hour(), now.weekday().num_days_from_sunday()),
                _ => bail!("interval '{rest}' does not divide evenly into a clock schedule; use a cron expression instead"),
            }
        };
        return cron_when(&cron, now);
    }
    if let Some(t) = lower.strip_prefix("daily at ").or_else(|| lower.strip_prefix("daily ")).and_then(parse_time) {
        return cron_when(&format!("{} {} * * *", t.minute(), t.hour()), now);
    }
    for (prefix, offset) in [("today", 0), ("tomorrow", 1)] {
        if let Some(rest) = lower.strip_prefix(prefix) {
            let rest = rest.trim().trim_start_matches("at ").trim();
            let t = if rest.is_empty() { NaiveTime::from_hms_opt(9, 0, 0) } else { parse_time(rest) }.ok_or_else(|| anyhow!("could not parse time '{rest}'"))?;
            let ts = local_ts(NaiveDateTime::new(now.date_naive() + Duration::days(offset), t))?;
            if ts <= now.timestamp() {
                bail!("that time is already in the past");
            }
            return Ok(When { cron: String::new(), next_run: ts });
        }
    }
    if let Ok(dt) = DateTime::parse_from_rfc3339(e) {
        return one_shot(dt.timestamp(), now);
    }
    for fmt in ["%Y-%m-%d %H:%M", "%Y-%m-%dT%H:%M", "%Y-%m-%d %H:%M:%S", "%Y-%m-%dT%H:%M:%S"] {
        if let Ok(dt) = NaiveDateTime::parse_from_str(e, fmt) {
            return one_shot(local_ts(dt)?, now);
        }
    }
    if let Ok(d) = NaiveDate::parse_from_str(e, "%Y-%m-%d") {
        return one_shot(local_ts(d.and_hms_opt(9, 0, 0).unwrap())?, now);
    }
    // Only report cron details when the input actually looks like a cron expression.
    let looks_like_cron = e.split_whitespace().count() == 5;
    cron_when(e, now).map_err(|err| {
        if looks_like_cron {
            anyhow!("That schedule is not valid: {err}.")
        } else {
            anyhow!("Could not understand \"{expr}\" as a time. Try \"in 30m\", \"tomorrow 9:00\", \"daily 08:00\", \"every 2h\" or \"2026-12-01 14:00\".")
        }
    })
}

fn one_shot(ts: i64, now: DateTime<Local>) -> Result<When> {
    if ts <= now.timestamp() {
        bail!("that time is already in the past");
    }
    Ok(When { cron: String::new(), next_run: ts })
}

fn cron_when(cron: &str, now: DateTime<Local>) -> Result<When> {
    let c = Cron::parse(cron)?;
    let next = c.next_after(now).ok_or_else(|| anyhow!("cron expression never fires"))?;
    Ok(When { cron: cron.to_string(), next_run: next.timestamp() })
}

/// Next run for a stored cron string, if it is recurring.
pub fn next_run(cron: &str, now: DateTime<Local>) -> Option<i64> {
    if cron.is_empty() {
        return None;
    }
    Cron::parse(cron).ok()?.next_after(now).map(|t| t.timestamp())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn at(s: &str) -> DateTime<Local> {
        Local.from_local_datetime(&NaiveDateTime::parse_from_str(s, "%Y-%m-%d %H:%M").unwrap()).unwrap()
    }
    #[test]
    fn huge_durations_are_refused_not_panicked_on() {
        let now = at("2026-11-22 10:00");
        assert!(parse_when("in 99999999999999 weeks", now).is_err());
        assert!(parse_when("every 99999999999999 weeks", now).is_err());
        assert!(parse_when("in 9223372036854775807 seconds", now).is_err());
    }

    #[test]
    fn a_trigger_with_letters_that_grow_when_lowercased_is_parsed() {
        assert_eq!(parse_trigger("When İİİ/*.md changes").as_deref(), Some("@file:İİİ/*.md"));
        assert_eq!(parse_trigger("WHENEVER anything in İzmir changes").as_deref(), Some("@file:İzmir/**"));
        assert_eq!(parse_trigger("when email from ÉMILE arrives").as_deref(), Some("@email:émile"));
    }

    fn next(cron: &str, from: &str) -> String {
        Cron::parse(cron).unwrap().next_after(at(from)).unwrap().format("%Y-%m-%d %H:%M").to_string()
    }

    #[test]
    fn cron_next() {
        // 2026-11-12 is a Thursday
        assert_eq!(next("0 9 * * *", "2026-11-12 08:00"), "2026-11-12 09:00");
        assert_eq!(next("0 9 * * *", "2026-11-12 09:00"), "2026-11-13 09:00");
        assert_eq!(next("*/15 * * * *", "2026-11-12 08:07"), "2026-11-12 08:15");
        assert_eq!(next("0 9 * * 1-5", "2026-11-13 10:00"), "2026-11-16 09:00");
        assert_eq!(next("30 18 * * 0", "2026-11-12 00:00"), "2026-11-15 18:30");
        assert_eq!(next("30 18 * * 7", "2026-11-12 00:00"), "2026-11-15 18:30");
        assert_eq!(next("0 0 1 1 *", "2026-11-12 00:00"), "2027-01-01 00:00");
        assert_eq!(next("0 12 29 2 *", "2026-11-12 00:00"), "2028-02-29 12:00");
        assert_eq!(next("0 8 1,15 * *", "2026-11-12 00:00"), "2026-11-15 08:00");
        // dom OR dow when both restricted
        assert_eq!(next("0 8 20 * 5", "2026-11-12 09:00"), "2026-11-13 08:00");
    }

    #[test]
    fn a_file_watch_keeps_the_word_in_inside_a_path() {
        for (phrase, trigger) in [
            ("when projects/check in notes.md changes", "@file:projects/check in notes.md"),
            ("when \"Reports in Progress/Calendar.ics\" is changed", "@file:Reports in Progress/Calendar.ics"),
            ("whenever 'Days in May.md' changes", "@file:Days in May.md"),
            ("when plans in progress/*.txt change", "@file:plans in progress/*.txt"),
            ("when a file changes in Drafts/Days in May", "@file:Drafts/Days in May/**"),
            ("WHENEVER anything in İzmir CHANGES", "@file:İzmir/**"),
        ] {
            assert_eq!(parse_trigger(phrase).as_deref(), Some(trigger), "{phrase}");
        }
    }

    #[test]
    fn trigger_expressions() {
        assert_eq!(parse_trigger("when notes/*.md changes").as_deref(), Some("@file:notes/*.md"));
        assert_eq!(parse_trigger("When a file changes in Drafts/Chapter 3").as_deref(), Some("@file:Drafts/Chapter 3/**"));
        assert_eq!(parse_trigger("when anything changes").as_deref(), Some("@file:**"));
        assert_eq!(parse_trigger("whenever budget.csv changes").as_deref(), Some("@file:budget.csv"));
        assert_eq!(parse_trigger("when an email arrives").as_deref(), Some("@email:"));
        assert_eq!(parse_trigger("when my calendar changes").as_deref(), Some("@calendar:"));
        assert_eq!(parse_trigger("when a calendar event about the dentist is added").as_deref(), Some("@calendar:the dentist"));
        assert_eq!(parse_trigger("when a message from Maria arrives").as_deref(), Some("@message:maria"));
        assert_eq!(describe_trigger("@calendar:the dentist"), "When a calendar event about \"the dentist\" is added");
        assert_eq!(parse_trigger("when a folder changes").as_deref(), Some("@file:**"));
        assert_eq!(parse_trigger("when I get an email from Maria").as_deref(), Some("@email:maria"));
        assert_eq!(parse_trigger("when a new email about invoices arrives").as_deref(), Some("@email:invoices"));
        // A web address is a page to watch, whatever words it holds, and never a file or an email.
        assert_eq!(parse_trigger("when https://mail.example/a.md changes").map(|t| describe_trigger(&t)).as_deref(), Some("When the page at mail.example changes"));
        assert_eq!(parse_trigger("when https://mail.example/a.md is nice"), None);
        // A path that holds one of those words is still a path.
        assert_eq!(parse_trigger("when notes/email-drafts.md changes").as_deref(), Some("@file:notes/email-drafts.md"));
        assert_eq!(parse_trigger("when Calendar.ics changes").as_deref(), Some("@file:Calendar.ics"));
        assert_eq!(parse_trigger("when a file changes in work/messages").as_deref(), Some("@file:work/messages/**"));
        assert_eq!(parse_trigger("when messages/*.txt is changed").as_deref(), Some("@file:messages/*.txt"));
        assert_eq!(parse_trigger("when an email about v2.0 arrives").as_deref(), Some("@email:v2.0"));
        assert_eq!(parse_trigger("when an email in my inbox from jo@example.com arrives").as_deref(), Some("@email:jo@example.com"));
        assert_eq!(parse_trigger("tomorrow 9:00"), None);
        assert_eq!(parse_trigger("when I feel like it"), None);
        assert_eq!(describe_trigger("@email:maria"), "When an email arrives from or about \"maria\"");
        assert_eq!(describe_trigger("@file:notes/**"), "When notes/** changes");
        let now = at("2026-11-12 10:00");
        assert_eq!(explain_phrase("  ", now), "");
        assert_eq!(explain_phrase("when notes/*.md changes", now), "When notes/*.md changes");
        assert_eq!(explain_phrase("when an email arrives", now), "When a new email arrives");
        assert!(explain_phrase("daily 08:00", now).starts_with("Repeats. Next: "));
        assert!(explain_phrase("not a time", now).contains("Could not understand"));
    }

    #[test]
    fn a_repeat_is_said_in_words() {
        for (cron, words) in [
            ("0 8 * * *", "Every day"),
            ("30 7 * * 1-5", "Every weekday"),
            ("0 9 * * 0,6", "Every weekend"),
            ("0 9 * * 7", "Every Sunday"),
            ("0 9 * * 1,3", "Mon, Wed"),
            ("*/30 * * * *", "Every 30 minutes"),
            ("0 */2 * * *", "Every 2 hours"),
            ("0 */1 * * *", "Every hour"),
            ("15 * * * *", "Every hour"),
            ("0 9 1 * *", "Every month on day 1"),
            ("0 9 1 1 *", "Repeats"),
            ("0 9,17 * * *", "Repeats"),
            ("0 9 1 * 1", "Repeats"),
            ("bad", "Repeats"),
        ] {
            assert_eq!(describe_repeat(cron), words, "{cron}");
        }
    }

    #[test]
    fn cron_rejects_garbage() {
        for bad in ["* * * *", "60 * * * *", "* 24 * * *", "*/0 * * * *", "a b c d e", "5-1 * * * *", "* * 0 * *"] {
            assert!(Cron::parse(bad).is_err(), "{bad}");
        }
    }

    #[test]
    fn human_expressions() {
        let now = at("2026-11-12 10:00");
        assert_eq!(parse_when("in 10m", now).unwrap(), When { cron: "".into(), next_run: now.timestamp() + 600 });
        assert_eq!(parse_when("in 2 hours", now).unwrap().next_run, now.timestamp() + 7200);
        assert_eq!(parse_when("in 30 seconds", now).unwrap().next_run, now.timestamp() + 30);
        assert_eq!(parse_when("in 2 days", now).unwrap().next_run, now.timestamp() + 2 * 86_400);
        assert_eq!(parse_when("in 1 week", now).unwrap().next_run, now.timestamp() + 7 * 86_400);
        assert_eq!(parse_when("every 30m", now).unwrap().cron, "*/30 * * * *");
        assert_eq!(parse_when("every 2h", now).unwrap().cron, "0 */2 * * *");
        assert_eq!(parse_when("every hour", now).unwrap().cron, "0 */1 * * *");
        assert_eq!(parse_when("every day at 7:30", now).unwrap().cron, "30 7 * * *");
        assert_eq!(parse_when("daily 9am", now).unwrap().cron, "0 9 * * *");
        assert_eq!(parse_when("tomorrow 8:30", now).unwrap().next_run, at("2026-11-13 08:30").timestamp());
        assert_eq!(parse_when("today at 5pm", now).unwrap().next_run, at("2026-11-12 17:00").timestamp());
        assert_eq!(parse_when("2026-12-01 14:00", now).unwrap().next_run, at("2026-12-01 14:00").timestamp());
        assert_eq!(parse_when("0 9 * * 1-5", now).unwrap().cron, "0 9 * * 1-5");
        assert!(parse_when("today 9:00", now).is_err());
        assert!(parse_when("2020-01-01 00:00", now).is_err());
        assert!(parse_when("every 7m", now).is_err());
        for not_whole in ["every 90 seconds", "every 119s", "every 61 secs", "every 3601s"] {
            assert!(parse_when(not_whole, now).is_err(), "{not_whole} is not rounded to something else");
        }
        assert_eq!(parse_when("every 120 seconds", now).unwrap().cron, "*/2 * * * *");
        assert_eq!(parse_when("in 90 seconds", now).unwrap().next_run, now.timestamp() + 90);
        assert!(parse_when("whenever", now).is_err());
    }

    #[test]
    fn odd_steps_and_the_next_time_is_always_later() {
        // A step far larger than the range is accepted as "once" instead of overflowing.
        let c = Cron::parse("1/4294967295 * * * *").unwrap();
        assert!(c.minutes[1] && c.minutes.iter().filter(|m| **m).count() == 1);
        // Whatever the local clock is doing, the next run is strictly after the moment asked about.
        let every = Cron::parse("*/15 * * * *").unwrap();
        let mut t = Local::now();
        for _ in 0..200 {
            let next = every.next_after(t).unwrap();
            assert!(next > t, "{next} is not after {t}");
            t = next;
        }
    }

    #[test]
    fn days_of_the_week_are_understood() {
        let now = Local.with_ymd_and_hms(2026, 11, 12, 10, 0, 0).unwrap(); // a Thursday
        for (said, cron) in [
            ("weekday 9:00", "0 9 * * 1-5"), ("weekdays at 9am", "0 9 * * 1-5"), ("every weekday at 9am", "0 9 * * 1-5"), ("Every Weekday 08:30", "30 8 * * 1-5"),
            ("weekends 10:00", "0 10 * * 0,6"), ("every monday at 8", "0 8 * * 1"), ("fridays 17:30", "30 17 * * 5"), ("every sunday", "0 9 * * 0"),
        ] {
            assert_eq!(parse_when(said, now).unwrap().cron, cron, "{said}");
        }
        // the next weekday 9:00 after Thursday 10:00 is Friday
        assert_eq!(parse_when("weekdays 9am", now).unwrap().next_run, Local.with_ymd_and_hms(2026, 11, 13, 9, 0, 0).unwrap().timestamp());
        // other "every ..." phrases still mean what they did
        assert_eq!(parse_when("every 2h", now).unwrap().cron, "0 */2 * * *");
        assert_eq!(parse_when("every day at 7am", now).unwrap().cron, "0 7 * * *");
    }

    #[test]
    fn a_one_time_job_in_the_skipped_hour_runs_when_the_clock_goes_on() {
        // 8 March 2026: New York goes from 02:00 straight to 03:00.
        let local = NaiveDate::from_ymd_opt(2026, 3, 8).unwrap().and_hms_opt(2, 30, 0).unwrap();
        let at = moment_in(&chrono_tz::America::New_York, local).unwrap();
        assert_eq!(at.format("%H:%M %Z").to_string(), "03:00 EDT");
    }

    #[test]
    fn jobs_go_on_when_the_clocks_change() {
        let zone = chrono_tz::America::New_York;
        // Every run between two UTC moments, as local times.
        let runs = |cron: &str, from: &str, to: &str| -> Vec<String> {
            let utc = |s: &str| NaiveDateTime::parse_from_str(s, "%Y-%m-%d %H:%M").unwrap().and_utc();
            let (cron, mut now, to) = (Cron::parse(cron).unwrap(), utc(from).with_timezone(&zone), utc(to));
            let mut out = vec![];
            loop {
                now = cron.next_in(now).expect("a repeating job always has a next time");
                if now > to {
                    return out;
                }
                out.push(now.format("%d %H:%M %Z").to_string());
            }
        };
        // 1 November 2026: 01:00 to 02:00 comes twice.
        let (from, to) = ("2026-11-01 04:30", "2026-11-01 08:00");
        assert_eq!(runs("0 * * * *", from, to), ["01 01:00 EDT", "01 01:00 EST", "01 02:00 EST", "01 03:00 EST"]);
        assert_eq!(runs("*/30 * * * *", from, "2026-11-01 07:00"), ["01 01:00 EDT", "01 01:30 EDT", "01 01:00 EST", "01 01:30 EST", "01 02:00 EST"]);
        assert_eq!(runs("30 1 * * *", from, "2026-11-02 08:00"), ["01 01:30 EDT", "02 01:30 EST"], "a nightly job runs once");
        // 14 March 2027: there is no 02:30.
        assert_eq!(runs("30 2 * * *", "2027-03-14 05:00", "2027-03-15 08:00"), ["14 03:00 EDT", "15 02:30 EDT"]);
    }
}

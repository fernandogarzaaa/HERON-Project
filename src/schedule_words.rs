//! Everyday ways of saying when, rewritten into the forms [`super::parse_when`] already reads.
//!
//! "every morning", "at 5pm", "tomorrow at noon", "in half an hour", "next monday 9am" and "monthly"
//! were all refused, each costing the model a step and the owner a confusing error on the Reminders
//! page. Nothing here changes what an already accepted phrase means: a phrase is rewritten only when
//! it uses a word the parser did not know, and anything else is passed through untouched.

use chrono::{DateTime, Datelike, Duration, Local, NaiveTime, TimeZone, Timelike};

/// Day names and the short forms people type, as cron's day number.
const DAYS: &[(&str, u32)] = &[
    ("sunday", 0), ("sundays", 0), ("sun", 0),
    ("monday", 1), ("mondays", 1), ("mon", 1),
    ("tuesday", 2), ("tuesdays", 2), ("tue", 2), ("tues", 2),
    ("wednesday", 3), ("wednesdays", 3), ("wed", 3),
    ("thursday", 4), ("thursdays", 4), ("thu", 4), ("thur", 4), ("thurs", 4),
    ("friday", 5), ("fridays", 5), ("fri", 5),
    ("saturday", 6), ("saturdays", 6), ("sat", 6),
];

fn day(word: &str) -> Option<u32> {
    DAYS.iter().find(|(name, _)| *name == word).map(|(_, n)| *n)
}

/// The usual hour for a part of the day, and whether a bare "at 8" in it means the evening.
fn part_of_day(word: &str) -> Option<(&'static str, bool)> {
    match word {
        "morning" | "mornings" => Some(("9:00", false)),
        "afternoon" | "afternoons" => Some(("15:00", true)),
        "evening" | "evenings" => Some(("18:00", true)),
        "night" | "nights" | "tonight" => Some(("21:00", true)),
        _ => None,
    }
}

/// A time as the parser writes it back.
fn clock(t: NaiveTime) -> String {
    format!("{}:{:02}", t.hour(), t.minute())
}

/// "8" said of an evening is 20:00. A time that already says am, pm or a 24-hour clock is kept.
fn later_half(time: &str) -> String {
    let bare = !time.ends_with("am") && !time.ends_with("pm");
    match super::parse_time(time) {
        Some(t) if bare && (1..=11).contains(&t.hour()) => clock(t + Duration::hours(12)),
        _ => time.to_string(),
    }
}

/// The hour someone means by a bare "at 2" of a night: 12 to 4 are after midnight.
fn after_midnight(time: &str) -> Option<String> {
    let bare = !time.ends_with("am") && !time.ends_with("pm");
    let t = super::parse_time(time)?;
    let hour = t.hour() % 12;
    (bare && t.hour() <= 12 && hour <= 4).then(|| format!("{hour}:{:02}", t.minute()))
}

/// Replace "morning", "this evening at 8", "tonight" and the like with a clock time.
fn parts_of_day(words: &[&str], now: DateTime<Local>) -> Option<Vec<String>> {
    let at = words.iter().position(|w| part_of_day(w).is_some())?;
    let (usual, late) = part_of_day(words[at])?;
    let mut out: Vec<String> = words[..at].iter().map(|w| w.to_string()).collect();
    // "in the morning", "this morning", "at night"
    while matches!(out.last().map(String::as_str), Some("in" | "the" | "this" | "at")) {
        out.pop();
    }
    if words[at] == "tonight" || (words[..at].contains(&"this") && !words[..at].iter().any(|w| day(w).is_some())) {
        out.push("today".into());
    }
    if out.last().map(String::as_str) == Some("every") {
        out.push("day".into());
    }
    let rest: Vec<&str> = words[at + 1..].iter().copied().filter(|w| *w != "at").collect();
    // The time can also come first: "at 8 in the evening".
    let time = if !rest.is_empty() {
        rest.join("")
    } else if let Some(time) = out.last().filter(|w| super::parse_time(w).is_some() && !out.iter().rev().nth(1).is_some_and(|before| matches!(before.as_str(), "on" | "the"))).cloned() {
        out.pop();
        time
    } else {
        out.push(usual.to_string());
        return Some(out);
    };
    let night = matches!(words[at], "night" | "nights" | "tonight");
    match after_midnight(&time).filter(|_| night) {
        // After midnight is the next date, so a night with a date of its own ("sunday night at 1") is not guessed at.
        // Said after midnight, a time still to come is this same night's.
        Some(time) if words[at] == "tonight" && now.hour() < 5 && super::parse_time(&time).is_some_and(|t| t > now.time()) => out.push(time),
        Some(time) if words[at] == "tonight" || out.first().map(String::as_str) == Some("today") => {
            out[0] = "tomorrow".into();
            out.push(time);
        }
        Some(time) if out == ["every", "day"] || out == ["every", "day", "at"] => out.push(time),
        Some(_) => return None,
        None if late => out.push(later_half(&time)),
        // Twelve in the morning is midnight.
        None if time == "12" => out.push("0:00".into()),
        None if time.starts_with("12:") && !time.ends_with('m') => out.push(time.replacen("12", "0", 1)),
        None => out.push(time),
    }
    Some(out)
}

/// The ordinal in "on the 1st", "on the 15th".
fn day_of_month(word: &str) -> Option<u32> {
    let digits = word.trim_end_matches(|c: char| c.is_ascii_alphabetic());
    let suffix = &word[digits.len()..];
    if !matches!(suffix, "" | "st" | "nd" | "rd" | "th") {
        return None;
    }
    digits.parse().ok().filter(|d| (1..=31).contains(d))
}

/// "monthly", "every month on the 1st at 8am": a cron line. Without a day, today's is used, and
/// never later than the 28th so that no month is skipped.
fn monthly(words: &[&str], now: DateTime<Local>) -> Option<String> {
    let rest = match words {
        ["monthly", rest @ ..] | ["every", "month", rest @ ..] => rest,
        _ => return None,
    };
    let mut date = now.day().min(28);
    let mut time = NaiveTime::from_hms_opt(9, 0, 0)?;
    let mut rest = rest;
    if let ["on", "the", d, more @ ..] | ["on", d, more @ ..] = rest {
        date = day_of_month(d)?;
        rest = more;
    }
    let said: Vec<&str> = rest.iter().copied().filter(|w| *w != "at").collect();
    if !said.is_empty() {
        time = super::parse_time(&said.join(""))?;
    }
    Some(format!("{} {} {date} * *", time.minute(), time.hour()))
}

/// "every monday and thursday at 9", "tue, thu 8am": a cron line for several named days.
fn several_days(words: &[&str]) -> Option<String> {
    let words = words.strip_prefix(&["every"]).unwrap_or(words);
    let mut days = vec![];
    let mut i = 0;
    while i < words.len() {
        let w = words[i].trim_end_matches(',');
        match day(w) {
            Some(d) => days.push(d),
            None if matches!(w, "and" | "&") && !days.is_empty() => {}
            None => break,
        }
        i += 1;
    }
    if days.len() < 2 {
        return None;
    }
    let rest: Vec<&str> = words[i..].iter().copied().filter(|w| *w != "at").collect();
    let time = if rest.is_empty() { NaiveTime::from_hms_opt(9, 0, 0)? } else { super::parse_time(&rest.join(""))? };
    days.sort_unstable();
    days.dedup();
    Some(format!("{} {} * * {}", time.minute(), time.hour(), days.iter().map(u32::to_string).collect::<Vec<_>>().join(",")))
}

/// "next monday 9am", "this friday at 5pm", "on tuesday": that one day, as a date. A day name with
/// nothing before it still means every week, as it always has.
fn one_named_day(words: &[&str], now: DateTime<Local>) -> Option<String> {
    let (lead, name, rest) = match words {
        [lead @ ("next" | "this" | "on"), name, rest @ ..] => (*lead, *name, rest),
        _ => return None,
    };
    let wanted = day(name)?;
    let said: Vec<&str> = rest.iter().copied().filter(|w| *w != "at").collect();
    let time = if said.is_empty() { NaiveTime::from_hms_opt(9, 0, 0)? } else { super::parse_time(&said.join(""))? };
    let today = now.weekday().num_days_from_sunday();
    let mut ahead = (wanted + 7 - today) % 7;
    // Today counts only for "this friday" or "on friday" said before that time on a Friday.
    if ahead == 0 && (lead == "next" || time <= now.time()) {
        ahead = 7;
    }
    Some(format!("{} {}", (now.date_naive() + Duration::days(ahead as i64)).format("%Y-%m-%d"), time.format("%H:%M")))
}

/// "in an hour", "in half an hour", "in an hour and a half", "in a couple of days".
fn spoken_duration(words: &[&str]) -> Option<String> {
    let rest = words.strip_prefix(&["in"])?;
    Some(match rest {
        ["half", "an", "hour"] | ["a", "half", "hour"] => "in 30 minutes".into(),
        ["an", "hour", "and", "a", "half"] => "in 90 minutes".into(),
        ["a", "quarter", "of", "an", "hour"] => "in 15 minutes".into(),
        ["a" | "an" | "one", unit] => format!("in 1 {unit}"),
        ["a", "couple", "of", unit] | ["two", unit] => format!("in 2 {unit}"),
        ["a", "few", unit] | ["three", unit] => format!("in 3 {unit}"),
        _ => return None,
    })
}

/// A time with nothing else ("5pm", "at 17:00"): the next time the clock shows it. A bare number is
/// not taken for a time.
fn bare_time(words: &[&str], now: DateTime<Local>) -> Option<String> {
    let said: Vec<&str> = words.iter().copied().filter(|w| *w != "at").collect();
    let joined = said.join("");
    if said.is_empty() || said.len() > 2 || !(joined.contains(':') || joined.ends_with("am") || joined.ends_with("pm")) {
        return None;
    }
    let time = super::parse_time(&joined)?;
    Some(format!("{} {}", if time > now.time() { "today" } else { "tomorrow" }, clock(time)))
}

/// The phrase in a form the parser reads, or `None` when it needs no help (or is beyond help).
pub(super) fn plain(expr: &str, now: DateTime<Local>) -> Option<String> {
    let lower = expr.trim().to_lowercase();
    // Events, cron lines and written dates are the parser's own.
    if lower.starts_with("when") || lower.starts_with(|c: char| c.is_ascii_digit() || c == '*') && lower.split_whitespace().count() == 5 {
        return None;
    }
    let mut words: Vec<String> = lower
        .split_whitespace()
        .map(|w| match w {
            "midnight" => "0:00".to_string(),
            "noon" | "midday" => "12:00".to_string(),
            w => w.to_string(),
        })
        .collect();
    if words.first().map(String::as_str) == Some("each") {
        words[0] = "every".into();
    }
    let view = |w: &Vec<String>| -> Vec<String> { w.clone() };
    let mut changed = words.join(" ") != expr.trim().to_lowercase();
    {
        let refs: Vec<&str> = words.iter().map(String::as_str).collect();
        if let Some(out) = parts_of_day(&refs, now) {
            words = out;
            changed = true;
        }
    }
    let words = view(&words);
    let refs: Vec<&str> = words.iter().map(String::as_str).collect();
    let whole = match refs.as_slice() {
        ["hourly"] => Some("every 1 hour".to_string()),
        ["daily"] => Some("daily 9:00".to_string()),
        ["weekly"] => Some("every 1 week".to_string()),
        _ => None,
    };
    if let Some(found) = whole.or_else(|| monthly(&refs, now)).or_else(|| several_days(&refs)).or_else(|| one_named_day(&refs, now)).or_else(|| spoken_duration(&refs)).or_else(|| bare_time(&refs, now)) {
        return Some(found);
    }
    // A short day name where a whole one is read: "mon 9:00", "every fri 17:30".
    let at = usize::from(refs.first() == Some(&"every"));
    if let Some(n) = refs.get(at).and_then(|w| day(w)).filter(|_| !["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"].iter().any(|full| refs[at].starts_with(full))) {
        let full = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"][n as usize];
        let mut out = words.clone();
        out[at] = full.to_string();
        return Some(out.join(" "));
    }
    changed.then(|| words.join(" "))
}

/// A task's due date as the to-do list keeps and sorts it: `YYYY-MM-DD`, or `YYYY-MM-DD HH:MM` when
/// a time was said. "tomorrow", "friday", "next monday 9am" and "in 3 days" are turned into that;
/// anything else is refused, because a due date kept as loose words is never due, or always overdue.
pub fn due_date(said: &str, now: DateTime<Local>) -> anyhow::Result<String> {
    let text = said.trim();
    let date_only = chrono::NaiveDate::parse_from_str(text, "%Y-%m-%d").is_ok();
    let with_time = ["%Y-%m-%d %H:%M", "%Y-%m-%dT%H:%M", "%Y-%m-%d %H:%M:%S", "%Y-%m-%dT%H:%M:%S"].iter().find_map(|f| chrono::NaiveDateTime::parse_from_str(text, f).ok());
    if date_only {
        return Ok(text.to_string());
    }
    if let Some(at) = with_time {
        return Ok(at.format("%Y-%m-%d %H:%M").to_string());
    }
    let lower = text.to_lowercase();
    // A day on its own is that day, not every week: "friday" is due this coming Friday.
    let first = lower.split_whitespace().next().unwrap_or("");
    let phrase = if day(first).is_some() { format!("on {lower}") } else if lower == "today" { "today 23:59".to_string() } else { lower.clone() };
    let refused = || anyhow::anyhow!("could not understand the due date \"{said}\". Give it as YYYY-MM-DD or YYYY-MM-DD HH:MM, or say it like \"tomorrow\", \"friday\", \"next monday 9am\" or \"in 3 days\"");
    let when = super::parse_when(&phrase, now).map_err(|_| refused())?;
    if !when.cron.is_empty() {
        return Err(refused());
    }
    let at = Local.timestamp_opt(when.next_run, 0).single().ok_or_else(refused)?;
    let unit = lower.strip_prefix("in ").map_or("", |rest| rest.trim_start_matches(|c: char| c.is_ascii_digit() || c == ' ').trim_end());
    let timed = matches!(unit, "s" | "sec" | "secs" | "m" | "min" | "mins" | "h" | "hr" | "hrs") || lower.contains(':') || lower.split_whitespace().any(|w| w.ends_with("am") || w.ends_with("pm") || part_of_day(w).is_some() || matches!(w, "noon" | "midday" | "midnight" | "minutes" | "minute" | "hour" | "hours" | "min" | "mins"));
    Ok(at.format(if timed { "%Y-%m-%d %H:%M" } else { "%Y-%m-%d" }).to_string())
}

/// What to say when a phrase after "every" is not understood.
pub(super) fn every_help(rest: &str) -> String {
    format!("could not understand 'every {rest}'. Try \"every day at 8:00\", \"every morning\", \"every monday at 9\", \"every 2 hours\", \"every month on the 1st\", or a cron line such as \"30 7 * * 1-5\"")
}

#[cfg(test)]
mod tests {
    use super::super::parse_when;
    use chrono::{Local, TimeZone, Timelike};

    /// Thursday 24 December 2026, 14:30.
    fn now() -> chrono::DateTime<Local> {
        Local.with_ymd_and_hms(2026, 12, 24, 14, 30, 0).unwrap()
    }

    fn cron(phrase: &str) -> String {
        let when = parse_when(phrase, now()).unwrap_or_else(|e| panic!("{phrase}: {e}"));
        assert!(!when.cron.is_empty(), "{phrase} should repeat");
        when.cron
    }

    fn once(phrase: &str) -> String {
        let when = parse_when(phrase, now()).unwrap_or_else(|e| panic!("{phrase}: {e}"));
        assert!(when.cron.is_empty(), "{phrase} should happen once, got {}", when.cron);
        Local.timestamp_opt(when.next_run, 0).unwrap().format("%Y-%m-%d %H:%M").to_string()
    }

    #[test]
    fn a_due_date_a_few_hours_away_keeps_its_time() {
        for (said, due) in [("in 2h", "2026-12-24 16:30"), ("in 90m", "2026-12-24 16:00"), ("in 45min", "2026-12-24 15:15"), ("in 3 hrs", "2026-12-24 17:30"), ("in 2 hours", "2026-12-24 16:30"), ("in 3d", "2026-12-27"), ("in 3 days", "2026-12-27"), ("in 2w", "2027-01-07")] {
            assert_eq!(super::due_date(said, now()).unwrap(), due, "{said}");
        }
    }

    #[test]
    fn parts_of_the_day_repeat_at_their_usual_hour() {
        assert_eq!(cron("every morning"), "0 9 * * *");
        assert_eq!(cron("Every Morning at 8"), "0 8 * * *");
        assert_eq!(cron("each morning at 7:30"), "30 7 * * *");
        assert_eq!(cron("every evening"), "0 18 * * *");
        assert_eq!(cron("every evening at 8"), "0 20 * * *");
        assert_eq!(cron("every night at 10pm"), "0 22 * * *");
        assert_eq!(cron("every weekday morning"), "0 9 * * 1-5");
        assert_eq!(cron("every monday morning at 8"), "0 8 * * 1");
        assert_eq!(cron("every day at noon"), "0 12 * * *");
        assert_eq!(cron("daily at midnight"), "0 0 * * *");
    }

    #[test]
    fn one_word_schedules_work() {
        assert_eq!(cron("daily"), "0 9 * * *");
        assert_eq!(cron("hourly"), "0 */1 * * *");
        assert_eq!(cron("weekly"), "30 14 * * 4");
        assert_eq!(cron("monthly"), "0 9 24 * *");
        assert_eq!(cron("every month on the 1st"), "0 9 1 * *");
        assert_eq!(cron("monthly on the 15th at 8am"), "0 8 15 * *");
        assert_eq!(cron("each day at 8"), "0 8 * * *");
    }

    #[test]
    fn several_days_and_short_day_names_are_read() {
        assert_eq!(cron("every monday and thursday at 9"), "0 9 * * 1,4");
        assert_eq!(cron("mondays, wednesdays and fridays 8am"), "0 8 * * 1,3,5");
        assert_eq!(cron("tue & thu 17:30"), "30 17 * * 2,4");
        assert_eq!(cron("mon 9:00"), "0 9 * * 1");
        assert_eq!(cron("every fri at 5pm"), "0 17 * * 5");
    }

    #[test]
    fn a_time_on_its_own_is_the_next_time_the_clock_shows_it() {
        assert_eq!(once("5pm"), "2026-12-24 17:00");
        assert_eq!(once("at 17:00"), "2026-12-24 17:00");
        assert_eq!(once("at 9am"), "2026-12-25 09:00");
        assert_eq!(once("noon"), "2026-12-25 12:00");
        assert_eq!(once("tonight"), "2026-12-24 21:00");
        assert_eq!(once("tonight at 8"), "2026-12-24 20:00");
        assert_eq!(once("this evening"), "2026-12-24 18:00");
        assert_eq!(once("tomorrow morning"), "2026-12-25 09:00");
        assert_eq!(once("tomorrow at noon"), "2026-12-25 12:00");
        assert_eq!(once("tomorrow evening at 7"), "2026-12-25 19:00");
        assert_eq!(once("tomorrow afternoon"), "2026-12-25 15:00");
    }

    #[test]
    fn a_named_day_with_next_or_this_happens_once() {
        assert_eq!(once("next monday 9am"), "2026-12-28 09:00");
        assert_eq!(once("this friday at 5pm"), "2026-12-25 17:00");
        assert_eq!(once("on tuesday"), "2026-12-29 09:00");
        // Today is Thursday: later today for "this", a week on for "next" or a time already past.
        assert_eq!(once("this thursday at 6pm"), "2026-12-24 18:00");
        assert_eq!(once("next thursday at 6pm"), "2026-12-31 18:00");
        assert_eq!(once("this thursday at 9am"), "2026-12-31 09:00");
        assert_eq!(once("next monday morning"), "2026-12-28 09:00");
    }

    #[test]
    fn spoken_lengths_of_time_are_read() {
        assert_eq!(once("in an hour"), "2026-12-24 15:30");
        assert_eq!(once("in half an hour"), "2026-12-24 15:00");
        assert_eq!(once("in an hour and a half"), "2026-12-24 16:00");
        assert_eq!(once("in a week"), "2026-12-31 14:30");
        assert_eq!(once("in a couple of days"), "2026-12-26 14:30");
    }

    #[test]
    fn what_was_already_understood_means_what_it_did() {
        assert_eq!(cron("friday 5pm"), "0 17 * * 5", "a day with nothing before it still repeats");
        assert_eq!(cron("every day at 8am"), "0 8 * * *");
        assert_eq!(cron("daily 08:00"), "0 8 * * *");
        assert_eq!(cron("every 2h"), "0 */2 * * *");
        assert_eq!(cron("weekdays at 9am"), "0 9 * * 1-5");
        assert_eq!(cron("30 7 * * 1-5"), "30 7 * * 1-5");
        assert_eq!(once("tomorrow 9"), "2026-12-25 09:00");
        assert_eq!(once("in 10m"), "2026-12-24 14:40");
        assert_eq!(once("2027-01-05 14:00"), "2027-01-05 14:00");
        assert_eq!(once("2027-01-05"), "2027-01-05 09:00");
        assert_eq!(once("today 23:00").len(), 16);
        assert_eq!(now().hour(), 14);
    }

    #[test]
    fn a_due_date_is_kept_as_a_date_the_list_can_sort() {
        let due = |said: &str| super::due_date(said, now()).unwrap_or_else(|e| panic!("{said}: {e}"));
        assert_eq!(due("2026-12-30"), "2026-12-30");
        assert_eq!(due("2026-12-30 14:00"), "2026-12-30 14:00");
        assert_eq!(due("2026-12-30T14:00:00"), "2026-12-30 14:00");
        assert_eq!(due("today"), "2026-12-24");
        assert_eq!(due("tomorrow"), "2026-12-25");
        assert_eq!(due("Tomorrow at 5pm"), "2026-12-25 17:00");
        assert_eq!(due("friday"), "2026-12-25");
        assert_eq!(due("next friday"), "2026-12-25");
        assert_eq!(due("monday 9am"), "2026-12-28 09:00");
        assert_eq!(due("in 3 days"), "2026-12-27");
        assert_eq!(due("in a week"), "2026-12-31");
        assert_eq!(due("in 2 hours"), "2026-12-24 16:30");
        assert_eq!(due("tonight"), "2026-12-24 21:00");
        for loose in ["soon", "every friday", "daily", "end of the month", "30 December", ""] {
            let err = super::due_date(loose, now()).expect_err(loose).to_string();
            assert!(err.contains("YYYY-MM-DD"), "{loose}: {err}");
        }
    }

    #[test]
    fn what_cannot_be_understood_is_refused_with_examples() {
        for phrase in ["every day at 25:00", "every other day", "every blue moon", "sometime", "5", "at", "next week maybe", "every monday and"] {
            let err = parse_when(phrase, now()).expect_err(phrase).to_string();
            assert!(err.contains("Try") || err.contains("cron") || err.contains("not valid"), "{phrase}: {err}");
        }
        let err = parse_when("every other day", now()).unwrap_err().to_string();
        assert!(err.starts_with("could not understand 'every other day'. Try \"every day at 8:00\""), "{err}");
        // A time already gone today is still refused, not moved.
        assert!(parse_when("this morning", now()).is_err());
    }

    #[test]
    fn a_time_said_before_or_after_the_part_of_the_day_is_kept() {
        for (said, want) in [
            ("every night at 12", "0 0 * * *"), ("every night at 2", "0 2 * * *"), ("every night at 9", "0 21 * * *"),
            ("every day at 1 in the morning", "0 1 * * *"), ("every day at 12 in the morning", "0 0 * * *"),
            ("every day at 12:30 in the morning", "30 0 * * *"), ("every month on the 15 in the evening", "0 18 15 * *"), ("every month on the 15th at 8 in the evening", "0 20 15 * *"),
            ("every day at 8 in the evening", "0 20 * * *"), ("every day at 3 in the afternoon", "0 15 * * *"),
        ] {
            assert_eq!(cron(said), want, "{said}");
        }
        for (said, want) in [
            ("tonight at 12", "2026-12-25 00:00"), ("tonight at 1:30", "2026-12-25 01:30"), ("tonight at 9", "2026-12-24 21:00"),
            ("tonight at midnight", "2026-12-25 00:00"),
            ("tomorrow at 1 in the morning", "2026-12-25 01:00"), ("tomorrow at 8 in the morning", "2026-12-25 08:00"), ("tomorrow at 8 in the evening", "2026-12-25 20:00"),
        ] {
            assert_eq!(once(said), want, "{said}");
        }
        let late = Local.with_ymd_and_hms(2026, 12, 25, 0, 20, 0).unwrap();
        for (said, want) in [("tonight at 1", "2026-12-25 01:00"), ("tonight at 12", "2026-12-26 00:00"), ("tonight at 9", "2026-12-25 21:00")] {
            assert_eq!(Local.timestamp_opt(parse_when(said, late).unwrap().next_run, 0).unwrap().format("%Y-%m-%d %H:%M").to_string(), want, "{said}, just after midnight");
        }
        for said in ["tomorrow night at 12", "every sunday night at 12", "every sunday night at 2"] {
            assert!(parse_when(said, now()).is_err(), "{said} could mean two dates");
        }
    }
}

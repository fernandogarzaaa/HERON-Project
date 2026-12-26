//! The time zones a calendar feed names: names of the time zone database, the names Windows and
//! Outlook use, and zones the feed describes itself in a `VTIMEZONE` block.

use chrono::{Datelike, Duration, Local, NaiveDate, NaiveDateTime, NaiveTime, TimeZone, Weekday};
use chrono_tz::Tz;
use std::collections::HashMap;

#[derive(Clone, Copy)]
pub(super) enum Zone {
    /// The owner's own clock.
    Own,
    Named(Tz),
    Described(Described),
}

/// A zone from a `VTIMEZONE` block, in seconds east of UTC.
#[derive(Clone, Copy)]
pub(super) struct Described {
    standard: i64,
    summer: Option<Summer>,
}

#[derive(Clone, Copy)]
struct Summer {
    offset: i64,
    begins: Change,
    ends: Change,
}

/// The day of each year the clocks change on: the nth of a weekday in a month, or its last (-1).
#[derive(Clone, Copy)]
struct Change {
    month: u32,
    nth: i32,
    day: Weekday,
    at: NaiveTime,
}

impl Change {
    fn on(self, year: i32) -> Option<NaiveDateTime> {
        let nth = |n: u8| NaiveDate::from_weekday_of_month_opt(year, self.month, self.day, n);
        let day = if self.nth == -1 { nth(5).or_else(|| nth(4)) } else { nth(self.nth.try_into().ok()?) };
        Some(day?.and_time(self.at))
    }
}

impl Described {
    /// Seconds east of UTC at a clock reading. One the clocks skipped is read by the standard clock,
    /// and one that comes twice is its first.
    fn offset(self, at: NaiveDateTime) -> i64 {
        let Some(Summer { offset, begins, ends }) = self.summer else { return self.standard };
        let (Some(begins), Some(ends)) = (begins.on(at.year()), ends.on(at.year())) else { return self.standard };
        let begins = begins + Duration::seconds((offset - self.standard).max(0));
        let in_summer = if begins < ends { at >= begins && at < ends } else { at >= begins || at < ends };
        if in_summer { offset } else { self.standard }
    }

    fn moment(self, at: NaiveDateTime) -> i64 {
        at.and_utc().timestamp() - self.offset(at)
    }

    fn reading(self, moment: i64) -> Option<NaiveDateTime> {
        let at = |offset: i64| chrono::DateTime::from_timestamp(moment + offset, 0).map(|t| t.naive_utc());
        let summer = self.summer.and_then(|s| at(s.offset)).filter(|r| self.moment(*r) == moment);
        summer.or_else(|| at(self.standard))
    }
}

impl Zone {
    /// The moment a clock reading in this zone means. A reading the clocks skipped that day
    /// (they went forward) happens an hour later.
    pub(super) fn moment(self, at: NaiveDateTime) -> Option<i64> {
        fn pick<T: TimeZone>(zone: &T, at: NaiveDateTime) -> Option<i64> {
            zone.from_local_datetime(&at).earliest().or_else(|| zone.from_local_datetime(&(at + Duration::hours(1))).earliest()).map(|t| t.timestamp())
        }
        match self {
            Zone::Own => pick(&Local, at),
            Zone::Named(tz) => pick(&tz, at),
            Zone::Described(zone) => Some(zone.moment(at)),
        }
    }

    pub(super) fn reading(self, moment: i64) -> Option<NaiveDateTime> {
        match self {
            Zone::Own => Local.timestamp_opt(moment, 0).single().map(|t| t.naive_local()),
            Zone::Named(tz) => tz.timestamp_opt(moment, 0).single().map(|t| t.naive_local()),
            Zone::Described(zone) => zone.reading(moment),
        }
    }
}

/// The zones one feed describes, by the name it gives them.
#[derive(Default)]
pub(super) struct Zones(HashMap<String, Zone>);

impl Zones {
    /// Read the `VTIMEZONE` blocks among a feed's unfolded lines.
    pub(super) fn of(lines: &[String]) -> Zones {
        let mut zones = HashMap::new();
        let mut rest = lines;
        while let Some(begin) = rest.iter().position(|l| l == "BEGIN:VTIMEZONE") {
            let block = &rest[begin + 1..];
            let end = block.iter().position(|l| l == "END:VTIMEZONE").unwrap_or(block.len());
            if let Some((id, zone)) = described(&block[..end]) {
                zones.insert(id, Zone::Described(zone));
            }
            rest = &block[end..];
        }
        Zones(zones)
    }

    /// The zone of a property with these parameters: the owner's own when it names none, and `None`
    /// when it names one that nothing explains.
    pub(super) fn named(&self, params: &str) -> Option<Zone> {
        let Some(id) = params.split(';').find_map(|p| p.strip_prefix("TZID=")).map(|z| z.trim_matches('"').trim()) else { return Some(Zone::Own) };
        // Some programs put their own name in front: `/example.org/20250101_1/Europe/Berlin`.
        let database = || id.match_indices('/').map(|(at, _)| &id[at + 1..]).chain([id]).find_map(|name| name.parse::<Tz>().ok());
        let windows = || WINDOWS.iter().find(|(name, _)| name.eq_ignore_ascii_case(id)).and_then(|(_, name)| name.parse::<Tz>().ok());
        id.parse::<Tz>().ok().or_else(windows).map(Zone::Named).or_else(|| self.0.get(id).copied()).or_else(|| database().map(Zone::Named))
    }
}

/// `+0200`, `-053000`.
fn seconds_east(value: &str) -> Option<i64> {
    let digits = value.trim_start_matches(['+', '-']);
    if !matches!(digits.len(), 4 | 6) || !digits.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    let part = |at: usize| digits.get(at..at + 2).and_then(|d| d.parse::<i64>().ok()).unwrap_or(0);
    let seconds = part(0) * 3600 + part(2) * 60 + part(4);
    Some(if value.starts_with('-') { -seconds } else { seconds })
}

fn described(block: &[String]) -> Option<(String, Described)> {
    #[derive(Default, Clone)]
    struct Part {
        offset: Option<i64>,
        from: String,
        rule: String,
    }
    let (mut id, mut now) = (String::new(), Part::default());
    // The newest of each kind: a feed may tell a zone's whole history.
    let (mut standard, mut summer): (Option<Part>, Option<Part>) = (None, None);
    for line in block {
        let Some((name, value)) = line.split_once(':') else { continue };
        let value = value.trim();
        match (name.split(';').next().unwrap_or(name), value) {
            ("BEGIN", _) => now = Part::default(),
            ("END", "STANDARD") if standard.as_ref().is_none_or(|s| s.from <= now.from) => standard = Some(now.clone()),
            ("END", "DAYLIGHT") if summer.as_ref().is_none_or(|s| s.from <= now.from) => summer = Some(now.clone()),
            ("TZID", _) => id = value.trim_matches('"').to_string(),
            ("TZOFFSETTO", _) => now.offset = seconds_east(value),
            ("DTSTART", _) => now.from = value.to_string(),
            ("RRULE", _) => now.rule = value.to_string(),
            _ => {}
        }
    }
    let change = |part: &Part| -> Option<Change> {
        let get = |key: &str| part.rule.split(';').find_map(|p| p.strip_prefix(key));
        // A change that stopped is not one of today's.
        if get("UNTIL=").is_some() {
            return None;
        }
        let days = get("BYDAY=")?;
        let (nth, day) = days.split_at_checked(days.len().checked_sub(2)?)?;
        let nth = nth.parse().ok().filter(|n| matches!(n, -1 | 1..=5))?;
        let at = NaiveDateTime::parse_from_str(&part.from, "%Y%m%dT%H%M%S").ok()?.time();
        Some(Change { month: get("BYMONTH=")?.parse().ok()?, nth, day: super::ics::weekday(day)?, at })
    };
    let offset = standard.as_ref().or(summer.as_ref())?.offset?;
    let summer = match (&standard, &summer) {
        (Some(s), Some(d)) if d.offset != s.offset && !(s.rule.is_empty() && s.from > d.from) => Some(Summer { offset: d.offset?, begins: change(d)?, ends: change(s)? }),
        _ => None,
    };
    Some((id, Described { standard: offset, summer })).filter(|(id, _)| !id.is_empty())
}

/// What Windows and Outlook call a zone, and its main place in the time zone database (Unicode CLDR).
const WINDOWS: &[(&str, &str)] = &[
    ("Dateline Standard Time", "Etc/GMT+12"), ("UTC-11", "Etc/GMT+11"), ("Aleutian Standard Time", "America/Adak"), ("Hawaiian Standard Time", "Pacific/Honolulu"),
    ("Marquesas Standard Time", "Pacific/Marquesas"), ("Alaskan Standard Time", "America/Anchorage"), ("UTC-09", "Etc/GMT+9"), ("Pacific Standard Time (Mexico)", "America/Tijuana"),
    ("UTC-08", "Etc/GMT+8"), ("Pacific Standard Time", "America/Los_Angeles"), ("US Mountain Standard Time", "America/Phoenix"), ("Mountain Standard Time (Mexico)", "America/Mazatlan"),
    ("Mountain Standard Time", "America/Denver"), ("Yukon Standard Time", "America/Whitehorse"), ("Central America Standard Time", "America/Guatemala"), ("Central Standard Time", "America/Chicago"),
    ("Easter Island Standard Time", "Pacific/Easter"), ("Central Standard Time (Mexico)", "America/Mexico_City"), ("Canada Central Standard Time", "America/Regina"), ("SA Pacific Standard Time", "America/Bogota"),
    ("Eastern Standard Time (Mexico)", "America/Cancun"), ("Eastern Standard Time", "America/New_York"), ("Haiti Standard Time", "America/Port-au-Prince"), ("Cuba Standard Time", "America/Havana"),
    ("US Eastern Standard Time", "America/Indiana/Indianapolis"), ("Turks And Caicos Standard Time", "America/Grand_Turk"), ("Paraguay Standard Time", "America/Asuncion"), ("Atlantic Standard Time", "America/Halifax"),
    ("Venezuela Standard Time", "America/Caracas"), ("Central Brazilian Standard Time", "America/Cuiaba"), ("SA Western Standard Time", "America/La_Paz"), ("Pacific SA Standard Time", "America/Santiago"),
    ("Newfoundland Standard Time", "America/St_Johns"), ("Tocantins Standard Time", "America/Araguaina"), ("E. South America Standard Time", "America/Sao_Paulo"), ("SA Eastern Standard Time", "America/Cayenne"),
    ("Argentina Standard Time", "America/Argentina/Buenos_Aires"), ("Greenland Standard Time", "America/Nuuk"), ("Montevideo Standard Time", "America/Montevideo"), ("Magallanes Standard Time", "America/Punta_Arenas"),
    ("Saint Pierre Standard Time", "America/Miquelon"), ("Bahia Standard Time", "America/Bahia"), ("UTC-02", "Etc/GMT+2"), ("Azores Standard Time", "Atlantic/Azores"),
    ("Cape Verde Standard Time", "Atlantic/Cape_Verde"), ("UTC", "Etc/UTC"), ("Coordinated Universal Time", "Etc/UTC"), ("GMT Standard Time", "Europe/London"), ("Greenwich Standard Time", "Atlantic/Reykjavik"),
    ("Sao Tome Standard Time", "Africa/Sao_Tome"), ("Morocco Standard Time", "Africa/Casablanca"), ("W. Europe Standard Time", "Europe/Berlin"), ("Central Europe Standard Time", "Europe/Budapest"),
    ("Romance Standard Time", "Europe/Paris"), ("Central European Standard Time", "Europe/Warsaw"), ("W. Central Africa Standard Time", "Africa/Lagos"), ("Jordan Standard Time", "Asia/Amman"),
    ("GTB Standard Time", "Europe/Bucharest"), ("Middle East Standard Time", "Asia/Beirut"), ("Egypt Standard Time", "Africa/Cairo"), ("E. Europe Standard Time", "Europe/Chisinau"),
    ("Syria Standard Time", "Asia/Damascus"), ("West Bank Standard Time", "Asia/Hebron"), ("South Africa Standard Time", "Africa/Johannesburg"), ("FLE Standard Time", "Europe/Kiev"),
    ("Israel Standard Time", "Asia/Jerusalem"), ("South Sudan Standard Time", "Africa/Juba"), ("Kaliningrad Standard Time", "Europe/Kaliningrad"), ("Sudan Standard Time", "Africa/Khartoum"),
    ("Libya Standard Time", "Africa/Tripoli"), ("Namibia Standard Time", "Africa/Windhoek"), ("Arabic Standard Time", "Asia/Baghdad"), ("Turkey Standard Time", "Europe/Istanbul"),
    ("Arab Standard Time", "Asia/Riyadh"), ("Belarus Standard Time", "Europe/Minsk"), ("Russian Standard Time", "Europe/Moscow"), ("E. Africa Standard Time", "Africa/Nairobi"),
    ("Volgograd Standard Time", "Europe/Volgograd"), ("Iran Standard Time", "Asia/Tehran"), ("Arabian Standard Time", "Asia/Dubai"), ("Astrakhan Standard Time", "Europe/Astrakhan"),
    ("Azerbaijan Standard Time", "Asia/Baku"), ("Russia Time Zone 3", "Europe/Samara"), ("Mauritius Standard Time", "Indian/Mauritius"), ("Saratov Standard Time", "Europe/Saratov"),
    ("Georgian Standard Time", "Asia/Tbilisi"), ("Caucasus Standard Time", "Asia/Yerevan"), ("Afghanistan Standard Time", "Asia/Kabul"), ("West Asia Standard Time", "Asia/Tashkent"),
    ("Ekaterinburg Standard Time", "Asia/Yekaterinburg"), ("Pakistan Standard Time", "Asia/Karachi"), ("Qyzylorda Standard Time", "Asia/Qyzylorda"), ("India Standard Time", "Asia/Kolkata"),
    ("Sri Lanka Standard Time", "Asia/Colombo"), ("Nepal Standard Time", "Asia/Kathmandu"), ("Central Asia Standard Time", "Asia/Bishkek"), ("Bangladesh Standard Time", "Asia/Dhaka"),
    ("Omsk Standard Time", "Asia/Omsk"), ("Myanmar Standard Time", "Asia/Yangon"), ("SE Asia Standard Time", "Asia/Bangkok"), ("Altai Standard Time", "Asia/Barnaul"),
    ("W. Mongolia Standard Time", "Asia/Hovd"), ("North Asia Standard Time", "Asia/Krasnoyarsk"), ("N. Central Asia Standard Time", "Asia/Novosibirsk"), ("Tomsk Standard Time", "Asia/Tomsk"),
    ("China Standard Time", "Asia/Shanghai"), ("North Asia East Standard Time", "Asia/Irkutsk"), ("Singapore Standard Time", "Asia/Singapore"), ("W. Australia Standard Time", "Australia/Perth"),
    ("Taipei Standard Time", "Asia/Taipei"), ("Ulaanbaatar Standard Time", "Asia/Ulaanbaatar"), ("Aus Central W. Standard Time", "Australia/Eucla"), ("Transbaikal Standard Time", "Asia/Chita"),
    ("Tokyo Standard Time", "Asia/Tokyo"), ("North Korea Standard Time", "Asia/Pyongyang"), ("Korea Standard Time", "Asia/Seoul"), ("Yakutsk Standard Time", "Asia/Yakutsk"),
    ("Cen. Australia Standard Time", "Australia/Adelaide"), ("AUS Central Standard Time", "Australia/Darwin"), ("E. Australia Standard Time", "Australia/Brisbane"), ("AUS Eastern Standard Time", "Australia/Sydney"),
    ("West Pacific Standard Time", "Pacific/Port_Moresby"), ("Tasmania Standard Time", "Australia/Hobart"), ("Vladivostok Standard Time", "Asia/Vladivostok"), ("Lord Howe Standard Time", "Australia/Lord_Howe"),
    ("Bougainville Standard Time", "Pacific/Bougainville"), ("Russia Time Zone 10", "Asia/Srednekolymsk"), ("Magadan Standard Time", "Asia/Magadan"), ("Norfolk Standard Time", "Pacific/Norfolk"),
    ("Sakhalin Standard Time", "Asia/Sakhalin"), ("Central Pacific Standard Time", "Pacific/Guadalcanal"), ("Russia Time Zone 11", "Asia/Kamchatka"), ("New Zealand Standard Time", "Pacific/Auckland"),
    ("UTC+12", "Etc/GMT-12"), ("Fiji Standard Time", "Pacific/Fiji"), ("Chatham Islands Standard Time", "Pacific/Chatham"), ("UTC+13", "Etc/GMT-13"),
    ("Tonga Standard Time", "Pacific/Tongatapu"), ("Samoa Standard Time", "Pacific/Apia"), ("Line Islands Standard Time", "Pacific/Kiritimati"),
];

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_windows_name_leads_to_a_zone() {
        for (name, place) in WINDOWS {
            assert!(place.parse::<Tz>().is_ok(), "{name}: {place}");
            assert!(matches!(Zones::default().named(&format!("TZID={name}")), Some(Zone::Named(_))));
        }
        assert!(matches!(Zones::default().named("TZID=/example.org/20250101_1/Europe/Berlin"), Some(Zone::Named(chrono_tz::Europe::Berlin))));
        assert!(matches!(Zones::default().named("VALUE=DATE-TIME"), Some(Zone::Own)));
        assert!(Zones::default().named("TZID=Nowhere").is_none());
    }

    /// A described zone gives the same times as the database, every hour of two years, north and south.
    #[test]
    fn a_described_zone_keeps_the_clock_it_describes() {
        let zone = |standard: &str, summer: &str| {
            let block = format!("BEGIN:VTIMEZONE\nTZID:Mine\nBEGIN:STANDARD\n{standard}\nEND:STANDARD\nBEGIN:DAYLIGHT\n{summer}\nEND:DAYLIGHT\nEND:VTIMEZONE");
            Zones::of(&block.lines().map(str::to_string).collect::<Vec<_>>()).named("TZID=Mine").unwrap()
        };
        let new_york = zone("DTSTART:16010101T020000\nTZOFFSETFROM:-0400\nTZOFFSETTO:-0500\nRRULE:FREQ=YEARLY;INTERVAL=1;BYDAY=1SU;BYMONTH=11", "DTSTART:16010101T020000\nTZOFFSETFROM:-0500\nTZOFFSETTO:-0400\nRRULE:FREQ=YEARLY;INTERVAL=1;BYDAY=2SU;BYMONTH=3");
        let sydney = zone("DTSTART:20080406T030000\nTZOFFSETTO:+1000\nRRULE:FREQ=YEARLY;BYMONTH=4;BYDAY=1SU", "DTSTART:20081005T020000\nTZOFFSETTO:+1100\nRRULE:FREQ=YEARLY;BYMONTH=10;BYDAY=1SU");
        let berlin = zone("DTSTART:19961027T030000\nTZOFFSETTO:+0100\nRRULE:FREQ=YEARLY;BYMONTH=10;BYDAY=-1SU", "DTSTART:19810329T020000\nTZOFFSETTO:+0200\nRRULE:FREQ=YEARLY;BYMONTH=3;BYDAY=-1SU");
        let start = NaiveDate::from_ymd_opt(2026, 1, 1).unwrap().and_hms_opt(0, 30, 0).unwrap();
        for (mine, real) in [(new_york, chrono_tz::America::New_York), (sydney, chrono_tz::Australia::Sydney), (berlin, chrono_tz::Europe::Berlin)] {
            for hour in 0..2 * 365 * 24 {
                let at = start + Duration::hours(hour);
                assert_eq!(mine.moment(at), Zone::Named(real).moment(at), "{real} {at}");
                let moment = at.and_utc().timestamp();
                assert_eq!(mine.reading(moment), Zone::Named(real).reading(moment), "{real} {at} UTC");
            }
        }
        let fixed = zone("DTSTART:16010101T000000\nTZOFFSETTO:+0530", "DTSTART:16010101T000000\nTZOFFSETTO:+0530");
        assert_eq!(fixed.moment(start), chrono_tz::Asia::Kolkata.from_local_datetime(&start).single().map(|t| t.timestamp()));
    }
}

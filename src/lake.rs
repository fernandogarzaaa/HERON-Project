//! The lake: what the picture on the Today page shows, and why.
//!
//! The same facts always give the same lake, and every part of it comes with its reason. Nothing is
//! guessed: a calendar that is set up and cannot be read shows as fog, not as good or bad weather. Only
//! counts leave this module, never a title, a name or a place. No model is called and nothing is stored,
//! apart from the owner's own choices ([`Choices`]).

use crate::brief::Clock;
use crate::config::Config;
use crate::store::Store;
use anyhow::Result;
use chrono::{Datelike, NaiveDate};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

const KEY: &str = "lake_choices";
/// Jobs that run between these hours run "tonight".
const NIGHT_FROM: i64 = 22 * 3600;
const NIGHT_TO: i64 = 7 * 3600;
const MAX_DUCKLINGS: usize = 8;

// ---------- the owner's choices ----------

/// Which seasons the lake has.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Place {
    North,
    South,
    /// Dry and rainy, with the rain from May to October.
    RainFromMay,
    /// Dry and rainy, with the rain from November to April.
    RainFromNovember,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct Choices {
    /// None: worked out from the computer's time zone.
    pub place: Option<Place>,
    /// No rain, snow, clouds or fog, however full the day is.
    pub cheerful: bool,
    /// Free agents in the office chat now and then.
    pub small_talk: bool,
}

impl Default for Choices {
    fn default() -> Self {
        Self { place: None, cheerful: false, small_talk: true }
    }
}

pub fn choices(store: &Store) -> Choices {
    store.kv_get(KEY).and_then(|text| serde_json::from_str(&text).ok()).unwrap_or_default()
}

pub fn set_choices(store: &Store, choices: &Choices) -> Result<()> {
    store.kv_set(KEY, &serde_json::to_string(choices)?)
}

// ---------- seasons ----------

const RAIN_FROM_MAY: &[&str] = &[
    "Asia/Manila", "Asia/Bangkok", "Asia/Ho_Chi_Minh", "Asia/Saigon", "Asia/Phnom_Penh", "Asia/Vientiane", "Asia/Yangon", "Asia/Rangoon", "Asia/Kolkata", "Asia/Calcutta",
    "Asia/Colombo", "Asia/Dhaka", "America/Mexico_City", "America/Cancun", "America/Merida", "America/Belize", "America/Guatemala", "America/El_Salvador", "America/Tegucigalpa",
    "America/Managua", "America/Costa_Rica", "America/Panama", "America/Havana", "America/Jamaica", "America/Santo_Domingo", "America/Port-au-Prince", "America/Puerto_Rico",
    "America/Caracas", "America/Bogota", "America/Barbados", "America/Port_of_Spain", "America/Martinique", "Africa/Lagos", "Africa/Accra", "Africa/Abidjan", "Africa/Dakar",
    "Africa/Bamako", "Africa/Conakry", "Africa/Freetown", "Africa/Monrovia", "Africa/Ouagadougou", "Africa/Niamey", "Africa/Ndjamena", "Africa/Khartoum", "Africa/Addis_Ababa",
    "Africa/Douala", "Africa/Nairobi", "Africa/Kampala", "Pacific/Guam", "Pacific/Saipan", "Pacific/Palau",
];
const RAIN_FROM_NOVEMBER: &[&str] = &[
    "Asia/Jakarta", "Asia/Pontianak", "Asia/Makassar", "Asia/Jayapura", "Asia/Singapore", "Asia/Kuala_Lumpur", "Asia/Kuching", "Asia/Brunei", "Asia/Dili", "Australia/Darwin",
    "Pacific/Honolulu", "Pacific/Fiji", "Pacific/Port_Moresby", "Pacific/Guadalcanal", "Pacific/Efate", "Pacific/Noumea", "Pacific/Apia", "Pacific/Tongatapu", "Pacific/Tahiti",
    "Africa/Dar_es_Salaam", "Africa/Lusaka", "Africa/Harare", "Africa/Maputo", "Africa/Lubumbashi", "Africa/Luanda", "Africa/Kinshasa", "Africa/Blantyre", "America/Lima",
    "America/La_Paz", "America/Guayaquil", "America/Manaus", "America/Cuiaba", "America/Porto_Velho", "America/Belem", "America/Fortaleza", "America/Recife", "America/Bahia",
    "Indian/Mauritius", "Indian/Reunion", "Indian/Antananarivo",
];
const SOUTH: &[&str] = &[
    "Pacific/Auckland", "Pacific/Chatham", "America/Sao_Paulo", "America/Campo_Grande", "America/Buenos_Aires", "America/Santiago", "America/Punta_Arenas", "America/Montevideo",
    "America/Asuncion", "Africa/Johannesburg", "Africa/Windhoek", "Africa/Gaborone", "Africa/Maseru", "Africa/Mbabane", "Atlantic/Stanley",
];

/// The computer's time zone tells the seasons well enough, so the owner's location is never asked for.
pub fn place_of(zone: &str) -> Place {
    if RAIN_FROM_MAY.contains(&zone) {
        Place::RainFromMay
    } else if RAIN_FROM_NOVEMBER.contains(&zone) {
        Place::RainFromNovember
    } else if SOUTH.contains(&zone) || ["Australia/", "America/Argentina/", "Antarctica/"].iter().any(|p| zone.starts_with(p)) {
        Place::South
    } else {
        Place::North
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Season {
    Spring,
    Summer,
    Autumn,
    Winter,
    Dry,
    Rainy,
}

impl Season {
    pub fn name(self) -> &'static str {
        match self {
            Season::Spring => "Spring",
            Season::Summer => "Summer",
            Season::Autumn => "Autumn",
            Season::Winter => "Winter",
            Season::Dry => "Dry season",
            Season::Rainy => "Rainy season",
        }
    }
}

pub fn season(place: Place, month: u32) -> Season {
    const FOUR: [Season; 4] = [Season::Winter, Season::Spring, Season::Summer, Season::Autumn];
    let quarter = (month % 12 / 3) as usize;
    let from_may = (5..=10).contains(&month);
    match place {
        Place::North => FOUR[quarter],
        Place::South => FOUR[(quarter + 2) % 4],
        Place::RainFromMay if from_may => Season::Rainy,
        Place::RainFromNovember if !from_may => Season::Rainy,
        Place::RainFromMay | Place::RainFromNovember => Season::Dry,
    }
}

// ---------- the day ----------

/// What Heron knows about the owner's calendar.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum Seen {
    #[default]
    Yes,
    /// None is connected, so only tasks count.
    NoCalendar,
    /// One is set up and nothing has come from it.
    Unreadable,
}

/// The day in numbers.
#[derive(Debug, Clone, PartialEq, Default)]
pub struct Facts {
    pub calendar: Seen,
    /// Meetings today, and how many of them are over. A whole-day event is not a meeting.
    pub meetings: usize,
    pub over: usize,
    /// Open tasks due today or earlier.
    pub due: usize,
    /// How many minutes the longest job in progress has been running.
    pub longest: i64,
    pub finished: usize,
    /// Jobs set to run tonight.
    pub tonight: usize,
    pub running: usize,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Weather {
    Clear,
    Clouds,
    Rain,
    Snow,
    Fog,
    Rainbow,
}

impl Weather {
    fn name(self) -> &'static str {
        match self {
            Weather::Clear => "Clear sky",
            Weather::Clouds => "Clouds",
            Weather::Rain => "Rain",
            Weather::Snow => "Snow",
            Weather::Fog => "Fog",
            Weather::Rainbow => "A rainbow",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Visitor {
    /// `ducks`, `deer`, `turtle`, `otter` or `owl`.
    pub id: &'static str,
    /// How many ducklings swim behind the duck. 1 for the others.
    pub count: usize,
    pub name: String,
    pub why: String,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Lake {
    pub season: Season,
    pub season_name: &'static str,
    pub weather: Weather,
    pub weather_name: &'static str,
    pub why: String,
    pub visitors: Vec<Visitor>,
    /// 0 to 1: more jobs at work, more wind.
    pub wind: f64,
}

/// A number in words, up to ten.
pub fn count(n: usize) -> String {
    const SMALL: [&str; 11] = ["no", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten"];
    SMALL.get(n).map_or_else(|| n.to_string(), |word| word.to_string())
}

fn many(n: usize, one: &str) -> String {
    format!("{} {one}{}", count(n), if n == 1 { "" } else { "s" })
}

pub fn capital(text: &str) -> String {
    let mut rest = text.chars();
    rest.next().map(|c| c.to_uppercase().chain(rest).collect()).unwrap_or_default()
}

/// The lake for these facts.
pub fn lake(facts: &Facts, season: Season, cheerful: bool) -> Lake {
    let left = facts.meetings.saturating_sub(facts.over);
    let load = left + facts.due;
    let busy = [(left, "meeting", "left"), (facts.due, "thing", "due")].iter().filter(|(n, ..)| *n > 0).map(|(n, what, how)| format!("{} {how}", many(*n, what))).collect::<Vec<_>>().join(" and ");
    let (mut weather, mut why) = if facts.calendar == Seen::Unreadable {
        (Weather::Fog, "Your calendar is unavailable right now. The lake can't show how busy your day is.".to_string())
    } else if load == 0 && facts.finished > 0 {
        (Weather::Rainbow, format!("Nothing is left for today, and {} got finished.", many(facts.finished, "job")))
    } else if load == 0 {
        let why = match (facts.calendar, facts.meetings) {
            (Seen::Yes, 0) => "Nothing is planned or due today.",
            (Seen::Yes, _) => "Nothing is left for today.",
            _ => "Nothing is due today.",
        };
        (Weather::Clear, why.to_string())
    } else if load == 1 {
        (Weather::Clear, format!("A light day: {busy}."))
    } else if load <= 4 {
        (Weather::Clouds, format!("{} today.", capital(&busy)))
    } else {
        (if season == Season::Winter { Weather::Snow } else { Weather::Rain }, format!("A full day: {busy}. It clears up as you get through it."))
    };
    if facts.calendar == Seen::NoCalendar {
        why.push_str(" No calendar is counted yet.");
    }
    if cheerful && !matches!(weather, Weather::Clear | Weather::Rainbow) {
        weather = Weather::Clear;
        why = format!("The lake is set to always cheerful. {why}").replace(" It clears up as you get through it.", "");
    }

    let mut visitors = vec![];
    let mut visit = |id, count, name: String, why: String| visitors.push(Visitor { id, count, name, why });
    if left > 0 {
        let n = left.min(MAX_DUCKLINGS);
        let home = if facts.over > 0 { format!("{} already swam home.", capital(&many(facts.over, "duckling"))) } else { "Each swims home when its meeting ends.".into() };
        let each = if left > n { format!("{} are left today. The lake shows {} at most.", capital(&many(left, "meeting")), many(n, "duckling")) } else { "One duckling for each meeting left today.".into() };
        visit("ducks", n, format!("A duck and {}", if n == 1 { "a duckling".into() } else { many(n, "duckling") }), format!("{each} {home}"));
    }
    if facts.calendar == Seen::Yes && facts.meetings == 0 && facts.due == 0 {
        visit("deer", 1, "A deer on the island".into(), "It only comes on a day with nothing planned.".into());
    }
    if facts.longest >= 60 {
        let long = if facts.longest >= 120 { format!("{} hours", count((facts.longest / 60) as usize)) } else { "over an hour".into() };
        visit("turtle", 1, "A turtle".into(), format!("A job has been running for {long}. Slow and steady."));
    }
    if facts.finished >= 5 {
        visit("otter", 1, "An otter on its back".into(), format!("{} finished today. The otter visits after the fifth.", capital(&many(facts.finished, "job"))));
    }
    if facts.tonight > 0 {
        visit("owl", 1, "An owl".into(), format!("{} will run tonight while you sleep.", capital(&many(facts.tonight, "job"))));
    }
    Lake { season, season_name: season.name(), weather, weather_name: weather.name(), why, visitors, wind: (facts.running as f64 / 4.0).min(1.0) }
}

/// Count the day. `going` holds when each run in progress started.
pub fn facts(store: &Store, cfg: &Config, clock: &Clock, going: &[i64]) -> Result<Facts> {
    let known = store.kv_get("calendar_local").is_some() || crate::sources::CALENDAR_BASES.iter().any(|base| store.knowledge_count_family(base) > 0);
    let calendar = match known {
        true => Seen::Yes,
        false if crate::sources::calendar_links(cfg).is_empty() => Seen::NoCalendar,
        false => Seen::Unreadable,
    };
    let meetings = crate::brief::meetings_of_day(store, clock);
    let since_midnight = clock.now - clock.day_start;
    // Before breakfast "tonight" is the night that is ending.
    let night = if since_midnight < NIGHT_TO { (clock.now, clock.day_start + NIGHT_TO) } else { (clock.now.max(clock.day_start + NIGHT_FROM), clock.day_end + NIGHT_TO) };
    Ok(Facts {
        calendar,
        meetings: meetings.len(),
        over: meetings.iter().filter(|(_, end)| *end <= clock.now).count(),
        due: store.list_tasks(Some("open"))?.iter().filter(|t| crate::brief::due_by(t.due.as_deref(), &clock.day)).count(),
        longest: going.iter().map(|started| (clock.now - started) / 60).max().unwrap_or(0).max(0),
        finished: store.finished_since(clock.day_start)?.values().sum::<i64>().max(0) as usize,
        tonight: store.list_schedules()?.iter().filter(|s| s.enabled && s.next_run.is_some_and(|at| (night.0..night.1).contains(&at))).count(),
        running: going.len(),
    })
}

/// The place in use, and the season there today.
pub fn season_now(choices: &Choices, day: &str) -> (Place, Season) {
    let place = choices.place.unwrap_or_else(|| place_of(&iana_time_zone::get_timezone().unwrap_or_default()));
    let month = NaiveDate::parse_from_str(day, "%Y-%m-%d").map_or(1, |d| d.month());
    (place, season(place, month))
}

/// The answer to `GET /api/lake`.
pub fn now(store: &Store, cfg: &Config, clock: &Clock, going: &[i64]) -> Result<Value> {
    let choices = choices(store);
    let (place, season) = season_now(&choices, &clock.day);
    let mut answer = serde_json::to_value(lake(&facts(store, cfg, clock, going)?, season, choices.cheerful))?;
    answer["place"] = json!(place);
    answer["choices"] = json!(choices);
    answer["focus"] = crate::focus::now(store, clock)?;
    Ok(answer)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn day(meetings: usize, over: usize, due: usize, finished: usize) -> Facts {
        Facts { meetings, over, due, finished, ..Default::default() }
    }

    fn sky(facts: &Facts) -> Weather {
        lake(facts, Season::Spring, false).weather
    }

    #[test]
    fn the_weather_is_how_full_the_day_is_and_it_clears_up() {
        assert_eq!(sky(&day(0, 0, 0, 0)), Weather::Clear);
        assert_eq!(sky(&day(1, 0, 0, 0)), Weather::Clear);
        assert_eq!(sky(&day(3, 0, 1, 0)), Weather::Clouds);
        assert_eq!(sky(&day(4, 0, 2, 0)), Weather::Rain);
        assert_eq!(sky(&day(4, 3, 2, 0)), Weather::Clouds);
        assert_eq!(sky(&day(4, 4, 0, 2)), Weather::Rainbow);
        assert_eq!(sky(&day(4, 4, 0, 0)), Weather::Clear);
        assert_eq!(lake(&day(6, 0, 0, 0), Season::Winter, false).weather, Weather::Snow);
        assert_eq!(lake(&day(4, 0, 2, 0), Season::Spring, false).why, "A full day: four meetings left and two things due. It clears up as you get through it.");
    }

    /// A day off is never punished: with nothing to do it is always bright, and the deer comes.
    #[test]
    fn a_day_off_is_bright() {
        let off = lake(&day(0, 0, 0, 0), Season::Summer, false);
        assert_eq!((off.weather, off.visitors[0].id, off.wind), (Weather::Clear, "deer", 0.0));
    }

    #[test]
    fn what_it_cannot_read_it_says_and_never_guesses() {
        let hidden = Facts { calendar: Seen::Unreadable, due: 9, ..Default::default() };
        let fog = lake(&hidden, Season::Spring, false);
        assert_eq!((fog.weather, fog.visitors.len()), (Weather::Fog, 0));
        assert_eq!(fog.why, "Your calendar is unavailable right now. The lake can't show how busy your day is.");
        let none = lake(&Facts { calendar: Seen::NoCalendar, ..Default::default() }, Season::Spring, false);
        assert_eq!((none.weather, none.why.as_str(), none.visitors.len()), (Weather::Clear, "Nothing is due today. No calendar is counted yet.", 0));
    }

    #[test]
    fn always_cheerful_keeps_the_reason_and_loses_the_rain() {
        for facts in [day(9, 0, 0, 0), day(3, 0, 0, 0), Facts { calendar: Seen::Unreadable, ..Default::default() }] {
            let bright = lake(&facts, Season::Winter, true);
            assert_eq!(bright.weather, Weather::Clear);
            assert!(bright.why.starts_with("The lake is set to always cheerful. ") && !bright.why.contains("clears up"), "{}", bright.why);
        }
        assert_eq!(lake(&day(1, 1, 0, 3), Season::Winter, true).weather, Weather::Rainbow);
    }

    #[test]
    fn every_visitor_has_its_reason() {
        let busy = Facts { meetings: 12, over: 2, finished: 5, longest: 130, tonight: 1, running: 9, ..Default::default() };
        let seen = lake(&busy, Season::Spring, false);
        assert_eq!(seen.visitors.iter().map(|v| (v.id, v.count)).collect::<Vec<_>>(), [("ducks", 8), ("turtle", 1), ("otter", 1), ("owl", 1)]);
        assert_eq!(seen.visitors[0].why, "Ten meetings are left today. The lake shows eight ducklings at most. Two ducklings already swam home.");
        let eight = lake(&Facts { meetings: 8, ..Default::default() }, Season::Spring, false);
        assert_eq!(eight.visitors[0].why, "One duckling for each meeting left today. Each swims home when its meeting ends.");
        assert_eq!(seen.visitors[1].why, "A job has been running for two hours. Slow and steady.");
        assert_eq!(seen.visitors[2].why, "Five jobs finished today. The otter visits after the fifth.");
        assert_eq!(seen.visitors[3].why, "One job will run tonight while you sleep.");
        assert_eq!(seen.wind, 1.0);
    }

    #[test]
    fn the_time_zone_tells_the_seasons() {
        let at = |zone: &str, month| season(place_of(zone), month);
        assert_eq!([1, 4, 7, 10, 12].map(|m| at("Europe/Paris", m)), [Season::Winter, Season::Spring, Season::Summer, Season::Autumn, Season::Winter]);
        assert_eq!([1, 7].map(|m| at("Australia/Sydney", m)), [Season::Summer, Season::Winter]);
        assert_eq!([1, 7].map(|m| at("America/Argentina/Cordoba", m)), [Season::Summer, Season::Winter]);
        assert_eq!([1, 5, 10, 11].map(|m| at("Asia/Manila", m)), [Season::Dry, Season::Rainy, Season::Rainy, Season::Dry]);
        assert_eq!([1, 7].map(|m| at("Australia/Darwin", m)), [Season::Rainy, Season::Dry]);
        assert_eq!(place_of(""), Place::North);
    }

    #[test]
    fn the_day_is_counted_from_the_records() {
        let store = Store::in_memory().unwrap();
        let home = tempfile::tempdir().unwrap();
        let cfg = Config { home: home.path().into(), ..Default::default() };
        let noon = 12 * 3600;
        let clock = |now: i64| Clock { now, day: "2026-04-10".into(), day_start: 0, day_end: 86_400, minutes: (now / 60) as u16 };
        assert_eq!(facts(&store, &cfg, &clock(noon), &[]).unwrap(), Facts { calendar: Seen::NoCalendar, ..Default::default() });
        // The same meeting from two calendars, one that is over, one with no end, and a birthday.
        for (source, id, title, when, at) in [
            ("calendar", "a", "Standup", "When: 2026-04-10 09:00 to 09:15", 9 * 3600),
            ("calendar", "b", "Review", "When: 2026-04-10 14:00 to 15:00", 14 * 3600),
            ("calendar_local", "b2", "Review", "When: 2026-04-10 14:00 to 15:00", 14 * 3600),
            ("calendar_local", "c", "Call", "When: 2026-04-10 11:30", 11 * 3600 + 1800),
            ("calendar_local", "d", "Birthday", "When: 2026-04-10 (all day)", 0),
            ("calendar_local", "e", "Tomorrow", "When: 2026-04-11 09:00", 86_400 + 9 * 3600),
        ] {
            store.upsert_knowledge(source, id, title, when, at).unwrap();
        }
        store.add_task("Pay rent", "", 2, Some("2026-04-09")).unwrap();
        store.add_task("Later", "", 2, Some("2026-05-01")).unwrap();
        for at in [15 * 3600, 23 * 3600, 86_400 + 6 * 3600, 86_400 + 8 * 3600] {
            store.add_schedule("Job", "0 1 * * *", "x", at, "").unwrap();
        }
        let seen = facts(&store, &cfg, &clock(noon), &[noon - 60, noon - 3 * 3600]).unwrap();
        assert_eq!(seen, Facts { meetings: 3, over: 1, due: 1, longest: 180, tonight: 2, running: 2, ..Default::default() });
    }

    #[test]
    fn choices_are_kept_and_a_damaged_one_is_the_usual_lake() {
        let store = Store::in_memory().unwrap();
        assert_eq!(choices(&store), Choices::default());
        let mine = Choices { place: Some(Place::South), cheerful: true, small_talk: false };
        set_choices(&store, &mine).unwrap();
        assert_eq!((choices(&store), season_now(&mine, "2026-07-01")), (mine, (Place::South, Season::Winter)));
        store.kv_set(KEY, "{").unwrap();
        assert_eq!(choices(&store), Choices::default());
    }
}

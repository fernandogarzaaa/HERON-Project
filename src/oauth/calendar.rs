use super::{mail_sync::Throttled, now_ts, preview, string, ChronoDuration, DateTime, NaiveDate, Provider, ReadSession, Record, Utc, Value, GOOGLE_EVENTS};
use crate::brief::{calendar_changes::{self, Cursor}, Clock};
use crate::util::sha256_hex;
use anyhow::{bail, Context, Result};
use chrono::{Local, NaiveDateTime, TimeZone};
use std::collections::{BTreeMap, HashSet};

const LIMIT: usize = 50;
const PAGE_LIMIT: usize = 8;
const GRAPH_VIEW: &str = "https://graph.microsoft.com/v1.0/me/calendarView";

pub(super) struct Snapshot {
    pub records: Vec<Record>,
    pub complete: bool,
    pub reset: bool,
    pub cursor: Option<Cursor>,
}

fn time(raw: &str, zone: Option<&str>, all_day: bool) -> Result<i64> {
    if all_day {
        let date = NaiveDate::parse_from_str(raw.split('T').next().unwrap_or_default(), "%Y-%m-%d")?;
        return Local.from_local_datetime(&date.and_hms_opt(0, 0, 0).context("Invalid calendar day")?)
            .earliest().map(|v| v.timestamp()).context("Local calendar day is unavailable");
    }
    if let Ok(timestamp) = DateTime::parse_from_rfc3339(raw) {
        return Ok(timestamp.timestamp());
    }
    let date = NaiveDateTime::parse_from_str(raw, "%Y-%m-%dT%H:%M:%S%.f")?;
    let zone = zone.and_then(|z| z.parse::<chrono_tz::Tz>().ok()).context("Calendar time zone unavailable")?;
    zone.from_local_datetime(&date).single().map(|v| v.timestamp()).context("Calendar time is ambiguous")
}

fn when(ts: i64, all_day: bool) -> Result<String> {
    let local = Local.timestamp_opt(ts, 0).single().context("Invalid calendar time")?;
    Ok(if all_day { local.format("%Y-%m-%d (all day)").to_string() } else { local.to_rfc3339() })
}

fn remote(item: &Value) -> Result<&str> {
    item["id"].as_str().filter(|id| !id.trim().is_empty() && id.len() <= 2048).context("Missing calendar event id")
}

fn occurrence(series: &str, original: i64) -> String {
    format!("occurrence:{}", sha256_hex(format!("{original}:{series}").as_bytes()))
}

fn google_time(value: &Value) -> Result<i64> {
    match value["date"].as_str() {
        Some(day) => time(day, None, true),
        None => time(value["dateTime"].as_str().unwrap_or_default(), value["timeZone"].as_str(), false),
    }
}

fn google_id(item: &Value) -> Result<String> {
    let id = remote(item)?;
    if let Some(series) = item["recurringEventId"].as_str() {
        Ok(occurrence(series, google_time(&item["originalStartTime"])?))
    } else {
        Ok(id.to_owned())
    }
}

pub(super) fn google_record(item: &Value) -> Result<Record> {
    let id = google_id(item)?;
    let timestamp = google_time(&item["start"])?;
    let all_day = item["start"]["date"].is_string();
    let mut start = when(timestamp, all_day)?;
    if all_day {
        start.push_str(&crate::sources::last_day(timestamp, google_time(&item["end"]).ok()));
    }
    let organizer = &item["organizer"];
    let marker = if organizer["self"].as_bool().unwrap_or(false) {
        "\nOrganizer: self".to_string()
    } else {
        crate::sources::organizer_marker(organizer["email"].as_str().unwrap_or(""), &[])
    };
    let me = item["attendees"].as_array().into_iter().flatten().find(|a| a["self"].as_bool() == Some(true));
    let reply = crate::sources::reply_marker(me.and_then(|a| a["responseStatus"].as_str()).unwrap_or(""));
    Ok(Record {
        id, timestamp, title: preview(&string(item, "summary"), 250),
        body: format!("When: {start}\nWhere: {}\nNotes: {}{marker}{reply}", preview(&string(item, "location"), 300), preview(&string(item, "description"), 1000)),
    })
}

pub(super) fn microsoft_record(item: &Value) -> Result<Record> {
    let id = match (item["seriesMasterId"].as_str(), item["originalStart"].as_str()) {
        (Some(series), Some(original)) => occurrence(series, time(original, Some("UTC"), false)?),
        _ => remote(item)?.to_owned(),
    };
    let all_day = item["isAllDay"].as_bool() == Some(true);
    let start = &item["start"];
    let timestamp = time(start["dateTime"].as_str().unwrap_or_default(), start["timeZone"].as_str().or(Some("UTC")), all_day)?;
    let mut local = when(timestamp, all_day)?;
    if all_day {
        let end = &item["end"];
        let end = time(end["dateTime"].as_str().unwrap_or_default(), end["timeZone"].as_str().or(Some("UTC")), true);
        local.push_str(&crate::sources::last_day(timestamp, end.ok()));
    }
    let marker = if item["isOrganizer"].as_bool().unwrap_or(false) {
        "\nOrganizer: self".to_string()
    } else {
        crate::sources::organizer_marker(item["organizer"]["emailAddress"]["address"].as_str().unwrap_or(""), &[])
    };
    let reply = crate::sources::reply_marker(item["responseStatus"]["response"].as_str().unwrap_or(""));
    Ok(Record {
        id, timestamp, title: preview(&string(item, "subject"), 250),
        body: format!("When: {local}\nWhere: {}{marker}{reply}", preview(item["location"]["displayName"].as_str().unwrap_or_default(), 300)),
    })
}

fn window(clock: &Clock) -> Result<(String, String)> {
    let start = DateTime::<Utc>::from_timestamp(clock.day_start, 0).context("Invalid date")?;
    Ok((start.to_rfc3339(), (start + ChronoDuration::days(30)).to_rfc3339()))
}

pub(super) async fn read(session: &ReadSession<'_>) -> Result<Snapshot> {
    let store = &session.app.store;
    let source = session.account.calendar_source();
    if calendar_changes::retry_at(store, &source)? > now_ts() {
        return Err(Throttled(None).into());
    }
    let result = fetch(session).await;
    if let Some(Throttled(seconds)) = result.as_ref().err().and_then(|e| e.downcast_ref::<Throttled>()) {
        let _guard = session.current()?;
        calendar_changes::wait(store, &source, now_ts().saturating_add(seconds.unwrap_or(60).max(1)))?;
    }
    result
}

async fn fetch(session: &ReadSession<'_>) -> Result<Snapshot> {
    let clock = Clock::local_now();
    let (from, until) = window(&clock)?;
    match session.account.provider {
        Provider::Google => {
            let source = session.account.calendar_source();
            let generation = session.generation();
            let saved = calendar_changes::cursor(&session.app.store, &source)?;
            let changed = saved.as_ref().is_some_and(|s| s.generation != generation);
            let saved = saved.filter(|s| s.day_start == clock.day_start && !changed);
            if let Some(cursor) = saved {
                if let Some(result) = google(session, &clock, &from, &until, Some(cursor)).await? {
                    return Ok(result);
                }
                let mut rebuilt = google(session, &clock, &from, &until, None).await?.context("Calendar refresh incomplete")?;
                rebuilt.reset = true;
                return Ok(rebuilt);
            }
            let mut snapshot = google(session, &clock, &from, &until, None).await?.context("Calendar refresh incomplete")?;
            snapshot.reset = changed;
            Ok(snapshot)
        }
        Provider::Microsoft => {
            let params = [
                ("startDateTime", from.as_str()), ("endDateTime", until.as_str()), ("$top", "50"),
                ("$orderby", "start/dateTime"),
                ("$select", "id,subject,start,end,location,isOrganizer,organizer,responseStatus,isAllDay,isCancelled,seriesMasterId,originalStart"),
            ];
            let page = session.page(GRAPH_VIEW, &params).await?;
            let items = page["value"].as_array().context("Missing Microsoft calendar page")?;
            let mut records = Vec::new();
            for item in items.iter().take(LIMIT) {
                if item["isCancelled"].as_bool() != Some(true) {
                    records.push(microsoft_record(item)?);
                }
            }
            let complete = (page["@odata.nextLink"].is_null() && items.len() <= LIMIT)
                || records.last().is_some_and(|r| r.timestamp >= clock.day_end);
            Ok(Snapshot { records, complete, reset: false, cursor: None })
        }
    }
}

async fn google(session: &ReadSession<'_>, clock: &Clock, from: &str, until: &str, cursor: Option<Cursor>) -> Result<Option<Snapshot>> {
    let mut by_id = BTreeMap::new();
    if cursor.is_some() {
        let stored = session.app.store.knowledge_of(&session.account.calendar_source(), false, LIMIT)?;
        for row in stored {
            by_id.insert(row.reference.clone(), Record { id: row.reference, title: row.title, body: row.body, timestamp: row.ts });
        }
    }
    let (sync, mut aliases) = match cursor {
        Some(c) => (Some(c.token), c.aliases),
        None => (None, BTreeMap::new()),
    };
    let mut seen = HashSet::new();
    let mut next = String::new();
    for _ in 0..PAGE_LIMIT {
        let mut params = vec![("singleEvents", "true"), ("maxResults", "50")];
        if let Some(token) = sync.as_deref() {
            params.push(("syncToken", token));
        } else {
            params.extend([("timeMin", from), ("timeMax", until), ("orderBy", "startTime")]);
        }
        if !next.is_empty() {
            params.push(("pageToken", &next));
        }
        let (status, page) = session.get(GOOGLE_EVENTS, &params).await?;
        if status == 410 && sync.is_some() {
            return Ok(None);
        }
        if status != 200 {
            bail!("Calendar refresh failed (HTTP {status}).");
        }
        for item in page["items"].as_array().context("Missing Google calendar page")? {
            let remote = sha256_hex(remote(item)?.as_bytes());
            if item["status"].as_str() == Some("cancelled") {
                let key = match aliases.remove(&remote) {
                    Some(id) => id,
                    None => google_id(item)?,
                };
                by_id.remove(&key);
            } else {
                let record = google_record(item)?;
                if item["recurringEventId"].is_string() {
                    aliases.retain(|_, value| *value != record.id);
                    aliases.insert(remote, record.id.clone());
                }
                by_id.insert(record.id.clone(), record);
            }
        }
        next = string(&page, "nextPageToken");
        if by_id.len() > LIMIT || (by_id.len() == LIMIT && !next.is_empty() && sync.is_none()) {
            if sync.is_some() {
                return Ok(None);
            }
            let mut records: Vec<_> = by_id.into_values().collect();
            records.sort_by_key(|r| r.timestamp);
            records.truncate(LIMIT);
            let complete = records.last().is_some_and(|r| r.timestamp >= clock.day_end);
            return Ok(Some(Snapshot { records, complete, reset: false, cursor: None }));
        }
        if next.is_empty() {
            let token = string(&page, "nextSyncToken");
            let cursor = (!token.is_empty() && token.len() <= 8192).then(|| Cursor {
                day_start: clock.day_start, generation: session.generation(), token, aliases,
            });
            let mut records: Vec<_> = by_id.into_values().collect();
            records.sort_by_key(|r| r.timestamp);
            return Ok(Some(Snapshot { records, complete: true, reset: false, cursor }));
        }
        if next.len() > 8192 || !seen.insert(next.clone()) {
            bail!("Google calendar returned an invalid page.");
        }
    }
    bail!("The calendar needs a smaller refresh window.")
}

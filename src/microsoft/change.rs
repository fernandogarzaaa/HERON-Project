//! Sending a Teams message, and adding an event, a task or a note. Each is checked and put into words
//! once, and the approval card and the request both come from that.

use super::graph::{Body, Graph};
use super::look::{graph_time, message_key, task_key, to_utc};
use super::{channel_key, Account, Part};
use crate::config::Config;
use crate::store::Store;
use crate::tools::opt_str;
use anyhow::{bail, Result};
use chrono::{Duration, NaiveDate};
use reqwest::Method;
use serde_json::{json, Value};

const MAX_TEXT: usize = 20_000;
const MAX_TITLE: usize = 250;
/// Where a note goes when nobody said. OneNote makes the section when it is not there.
const SECTION: &str = "Heron";

/// One checked change.
pub(super) struct Plan {
    pub part: Part,
    /// What the card says first, then its named lines.
    pub lead: &'static str,
    pub lines: Vec<(&'static str, String)>,
    method: Method,
    segments: Vec<String>,
    query: Vec<(&'static str, String)>,
    body: Body,
    pub done: &'static str,
}

/// The words as the owner sees them: nothing goes out that the card could not show.
fn words(args: &Value, key: &str, most: usize) -> Result<String> {
    let text = crate::hidden_text::strip(opt_str(args, key).unwrap_or_default()).0.trim().to_string();
    if text.chars().count() > most {
        bail!("Keep '{key}' under {most} characters.");
    }
    Ok(text)
}

fn needed(args: &Value, key: &str, most: usize) -> Result<String> {
    let text = words(args, key, most)?;
    if text.is_empty() {
        bail!("Say '{key}' too.");
    }
    Ok(text)
}

const UNKNOWN: &str = "Heron does not know that one yet, so the approval could not say where this goes. Look it up with microsoft_look first.";

fn name(store: &Store, account: &Account, key: &str) -> Result<String> {
    super::names(store, &account.id).remove(key).ok_or_else(|| anyhow::anyhow!(UNKNOWN))
}

pub(super) fn message(store: &Store, account: &Account, args: &Value) -> Result<Plan> {
    let text = needed(args, "text", MAX_TEXT)?;
    let body = Body::Json(json!({"body": {"contentType": "text", "content": text}}));
    let own = |parts: &[&str]| parts.iter().map(|s| s.to_string()).collect();
    match (opt_str(args, "chat"), opt_str(args, "team"), opt_str(args, "channel"), opt_str(args, "reply_to")) {
        (Some(chat), None, None, None) => Ok(Plan {
            part: Part::Chats, lead: "Send this message in Microsoft Teams, as you.",
            lines: vec![("chat with", name(store, account, chat)?), ("message", text)],
            method: Method::POST, segments: own(&["chats", chat, "messages"]), query: vec![], body, done: "Sent.",
        }),
        (None, Some(team), Some(channel), reply) => {
            let place = name(store, account, &channel_key(team, channel))?;
            let mut segments: Vec<String> = own(&["teams", team, "channels", channel, "messages"]);
            let mut lines = vec![("team", place)];
            if let Some(to) = reply {
                lines.push(("answers", name(store, account, &message_key(channel, to))?));
                segments.extend([to.to_string(), "replies".into()]);
            }
            lines.push(("message", text));
            Ok(Plan {
                part: Part::Channels,
                lead: if reply.is_some() { "Reply in this Microsoft Teams channel, as you. Everyone in it can read this." } else { "Post this in a Microsoft Teams channel, as you. Everyone in it can read this." },
                lines,
                method: Method::POST, segments, query: vec![], body, done: "Posted.",
            })
        }
        _ => bail!("Say either 'chat', or 'team' and 'channel'."),
    }
}

fn escaped(text: &str) -> String {
    text.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;").replace('"', "&quot;")
}

fn event(args: &Value) -> Result<Plan> {
    let (title, start, notes, place) = (needed(args, "title", MAX_TITLE)?, needed(args, "start", 20)?, words(args, "notes", MAX_TEXT)?, words(args, "place", MAX_TITLE)?);
    let day = NaiveDate::parse_from_str(&start, "%Y-%m-%d").ok();
    let end = opt_str(args, "end");
    let at = |t: &str| json!({"dateTime": t, "timeZone": "UTC"});
    // A whole day has no zone: Outlook keeps it as the day itself.
    let (from, until, told) = match day {
        Some(day) => {
            let last = end.map(|e| NaiveDate::parse_from_str(e, "%Y-%m-%d")).transpose().map_err(|_| anyhow::anyhow!("Give 'start' and 'end' both as days, or both with a time."))?.unwrap_or(day);
            if last < day {
                bail!("The event ends before it starts.");
            }
            (format!("{day}T00:00:00"), format!("{}T00:00:00", last + Duration::days(1)), if last == day { format!("{day}, all day") } else { format!("{day} to {last}, all day") })
        }
        None => {
            let from = to_utc(&start)?;
            if end.is_some_and(|e| e.len() <= 10) {
                bail!("Give 'start' and 'end' both as days, or both with a time.");
            }
            let until = end.map(to_utc).transpose()?.unwrap_or(from + Duration::hours(1));
            if until <= from {
                bail!("The event ends before it starts.");
            }
            (graph_time(from), graph_time(until), format!("{start} to {}", until.with_timezone(&chrono::Local).format("%Y-%m-%d %H:%M")))
        }
    };
    Ok(Plan {
        part: Part::Calendar, lead: "Add this event to your Outlook calendar. Nobody is invited.",
        lines: vec![("title", title.clone()), ("when", told), ("place", place.clone()), ("notes", notes.clone())],
        method: Method::POST, segments: vec!["me".into(), "events".into()], query: vec![],
        body: Body::Json(json!({"subject": title, "start": at(&from), "end": at(&until), "isAllDay": day.is_some(), "location": {"displayName": place}, "body": {"contentType": "text", "content": notes}})),
        done: "Added to the calendar.",
    })
}

pub(super) fn addition(store: &Store, account: &Account, args: &Value) -> Result<Plan> {
    let task_path = |list: &str| vec!["me".to_string(), "todo".into(), "lists".into(), list.to_string(), "tasks".into()];
    match opt_str(args, "kind").unwrap_or_default() {
        "event" => event(args),
        "task" => {
            let list = needed(args, "list", 1024)?;
            let (title, notes, due) = (needed(args, "title", MAX_TITLE)?, words(args, "notes", MAX_TEXT)?, words(args, "due", 10)?);
            let mut body = json!({"title": title, "body": {"contentType": "text", "content": notes}});
            if !due.is_empty() {
                let Ok(day) = NaiveDate::parse_from_str(&due, "%Y-%m-%d") else { bail!("Write 'due' as YYYY-MM-DD.") };
                body["dueDateTime"] = json!({"dateTime": format!("{day}T00:00:00"), "timeZone": "UTC"});
            }
            Ok(Plan {
                part: Part::Tasks, lead: "Add this task to Microsoft To Do.",
                lines: vec![("list", name(store, account, &list)?), ("title", title), ("due", due), ("notes", notes)],
                method: Method::POST, segments: task_path(&list), query: vec![], body: Body::Json(body), done: "Added to To Do.",
            })
        }
        "task_done" => {
            let (list, task) = (needed(args, "list", 1024)?, needed(args, "task", 1024)?);
            let title = name(store, account, &task_key(&list, &task))?;
            let mut segments = task_path(&list);
            segments.push(task);
            Ok(Plan {
                part: Part::Tasks, lead: "Tick off this task in Microsoft To Do.", lines: vec![("task", title)],
                method: Method::PATCH, segments, query: vec![], body: Body::Json(json!({"status": "completed"})), done: "Ticked off.",
            })
        }
        "note" => {
            let (title, notes) = (needed(args, "title", MAX_TITLE)?, needed(args, "notes", MAX_TEXT)?);
            let section = Some(words(args, "section", 50)?).filter(|s| !s.is_empty()).unwrap_or_else(|| SECTION.into());
            if section.contains(['?', '*', '\\', '/', ':', '<', '>', '|', '&', '#', '\'', '%', '~', '"', '\n']) {
                bail!("A section name can't have characters like ? * / : or #.");
            }
            let text: String = notes.lines().map(|l| format!("<p>{}</p>", escaped(l))).collect();
            Ok(Plan {
                part: Part::Notes, lead: "Add this page to your OneNote notebook.",
                lines: vec![("section", section.clone()), ("title", title.clone()), ("text", notes)],
                method: Method::POST, segments: vec!["me".into(), "onenote".into(), "pages".into()], query: vec![("sectionName", section)],
                body: Body::Html(format!("<!DOCTYPE html><html><head><title>{}</title></head><body>{text}</body></html>", escaped(&title))), done: "Added to OneNote.",
            })
        }
        _ => bail!("'kind' is event, task, task_done or note."),
    }
}

pub(super) async fn carry_out(cfg: &Config, store: &Store, account: &Account, plan: Plan) -> Result<&'static str> {
    let g = Graph { cfg, store, account, part: plan.part };
    let segments: Vec<&str> = plan.segments.iter().map(String::as_str).collect();
    let query: Vec<(&str, &str)> = plan.query.iter().map(|(k, v)| (*k, v.as_str())).collect();
    g.change(plan.method, &segments, &query, plan.body).await?;
    Ok(plan.done)
}

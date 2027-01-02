//! Reading, when the owner asks: chats, channels, files, events, tasks and notes.
//!
//! Nothing here runs on a timer. Microsoft lets an app look for changes in Teams by asking again and
//! again only once a day, so the daily notice ([`super::watch`]) is the only thing that does.

use super::graph::Graph;
use super::{channel_key, clean, remember_names, Account, Part};
use crate::my_files::extract;
use anyhow::{anyhow, bail, Result};
use chrono::{DateTime, Duration, Local, NaiveDate, NaiveDateTime, TimeZone, Utc};
use serde_json::{json, Value};

const MAX_MESSAGE: usize = 4_000;
const MAX_FILE: usize = 20_000;
/// Lists of To Do that are looked through.
const MAX_LISTS: usize = 15;

fn text(v: &Value) -> &str {
    v.as_str().unwrap_or_default()
}

fn rows(v: &Value) -> &[Value] {
    v["value"].as_array().map(Vec::as_slice).unwrap_or_default()
}

/// A time of Graph's, with or without its zone. Without one it is UTC, which every request asks for.
pub(super) fn when(v: &str) -> Option<DateTime<Utc>> {
    DateTime::parse_from_rfc3339(v).map(|t| t.with_timezone(&Utc)).ok()
        .or_else(|| NaiveDateTime::parse_from_str(v, "%Y-%m-%dT%H:%M:%S%.f").ok().map(|t| t.and_utc()))
}

fn shown(v: &Value) -> String {
    when(text(v)).map(|t| t.with_timezone(&Local).format("%Y-%m-%d %H:%M").to_string()).unwrap_or_default()
}

/// The owner's `YYYY-MM-DD HH:MM`, or a day, as UTC.
pub(super) fn to_utc(local: &str) -> Result<DateTime<Utc>> {
    let at = NaiveDateTime::parse_from_str(local, "%Y-%m-%d %H:%M").ok()
        .or_else(|| NaiveDate::parse_from_str(local, "%Y-%m-%d").ok().and_then(|d| d.and_hms_opt(0, 0, 0)))
        .ok_or_else(|| anyhow!("Write times as YYYY-MM-DD or YYYY-MM-DD HH:MM."))?;
    Local.from_local_datetime(&at).earliest().map(|t| t.with_timezone(&Utc)).ok_or_else(|| anyhow!("That time does not exist here, because the clocks change."))
}

pub(super) fn graph_time(t: DateTime<Utc>) -> String {
    t.format("%Y-%m-%dT%H:%M:%S").to_string()
}

fn sender(message: &Value, me: &str) -> String {
    let user = &message["from"]["user"];
    if !me.is_empty() && text(&user["id"]).eq_ignore_ascii_case(me) {
        return "You".into();
    }
    [&user["displayName"], &message["from"]["application"]["displayName"], &message["from"]["emailAddress"]["name"]].into_iter()
        .map(|n| clean(text(n), 80)).find(|n| !n.is_empty()).unwrap_or_else(|| "Someone".into())
}

fn body(message: &Value) -> String {
    if !message["deletedDateTime"].is_null() {
        return "(deleted)".into();
    }
    let content = text(&message["body"]["content"]);
    let plain = if text(&message["body"]["contentType"]).eq_ignore_ascii_case("html") { crate::tools::web::html_to_text(content.as_bytes()) } else { content.to_string() };
    let files = message["attachments"].as_array().into_iter().flatten().map(|a| clean(text(&a["name"]), 120)).filter(|n| !n.is_empty()).collect::<Vec<_>>();
    let mut out = crate::util::preview(plain.trim(), MAX_MESSAGE);
    if !files.is_empty() {
        out.push_str(&format!(" [files: {}]", files.join(", ")));
    }
    if out.is_empty() { "(no text, such as a picture)".into() } else { out }
}

fn message_line(m: &Value, me: &str) -> String {
    format!("- {} {}: {}", shown(&m["createdDateTime"]), sender(m, me), body(m))
}

/// What a chat is called: its topic, or who is in it.
pub(super) fn chat_name(chat: &Value, me: &str) -> String {
    let topic = clean(text(&chat["topic"]), 120);
    if !topic.is_empty() {
        return topic;
    }
    let others: Vec<String> = chat["members"].as_array().into_iter().flatten()
        .filter(|m| me.is_empty() || !text(&m["userId"]).eq_ignore_ascii_case(me))
        .map(|m| clean(text(&m["displayName"]), 60)).filter(|n| !n.is_empty()).collect();
    match others.len() {
        0 => "A chat without a name".into(),
        1..=4 => others.join(", "),
        n => format!("{} and {} others", others[..3].join(", "), n - 3),
    }
}

/// Something from somebody else that the owner has not read.
pub(super) fn unread_since(chat: &Value, me: &str) -> Option<DateTime<Utc>> {
    let last = &chat["lastMessagePreview"];
    let at = when(text(&last["createdDateTime"]))?;
    let mine = !me.is_empty() && text(&last["from"]["user"]["id"]).eq_ignore_ascii_case(me);
    let read = when(text(&chat["viewpoint"]["lastMessageReadDateTime"]));
    (!mine && read.is_none_or(|read| at > read)).then_some(at)
}

pub(super) async fn chat_list(g: &Graph<'_>) -> Result<Vec<Value>> {
    let all = g.get(&["me", "chats"], &[("$expand", "members,lastMessagePreview"), ("$orderby", "lastMessagePreview/createdDateTime desc"), ("$top", "50")]).await?;
    Ok(rows(&all).to_vec())
}

async fn chats(g: &Graph<'_>) -> Result<String> {
    let me = &g.account.me;
    let (mut lines, mut names) = (vec![], vec![]);
    for chat in chat_list(g).await? {
        let (id, name) = (text(&chat["id"]), chat_name(&chat, me));
        let unread = if unread_since(&chat, me).is_some() { ", unread" } else { "" };
        let last = &chat["lastMessagePreview"];
        let preview = if last.is_object() { format!(" Last, {} {}: {}", shown(&last["createdDateTime"]), sender(last, me), crate::util::preview(&body(last), 160)) } else { String::new() };
        lines.push(format!("- {name}{unread} (chat: {id}).{preview}"));
        names.push((id.to_string(), name));
    }
    remember_names(g.store, &g.account.id, names)?;
    Ok(if lines.is_empty() { "No chats.".into() } else { lines.join("\n") })
}

async fn messages(g: &Graph<'_>, chat: &str, before: Option<&str>) -> Result<String> {
    let mut query = vec![("$top", "40"), ("$orderby", "createdDateTime desc")];
    let filter = before.map(to_utc).transpose()?.map(|t| format!("createdDateTime lt {}Z", graph_time(t)));
    if let Some(filter) = &filter {
        query.push(("$filter", filter));
    }
    let all = g.get(&["chats", chat, "messages"], &query).await?;
    // Oldest first, as a person reads them. Joins and calls are not messages.
    let lines: Vec<String> = rows(&all).iter().rev().filter(|m| text(&m["messageType"]) == "message").map(|m| message_line(m, &g.account.me)).collect();
    Ok(if lines.is_empty() { "No messages.".into() } else { lines.join("\n") })
}

async fn hits(g: &Graph<'_>, kind: &str, query: &str) -> Result<Vec<Value>> {
    let found = g.search(json!({"requests": [{"entityTypes": [kind], "query": {"queryString": query}, "from": 0, "size": 25}]})).await?;
    Ok(rows(&found).iter().flat_map(|r| r["hitsContainers"].as_array().into_iter().flatten()).flat_map(|c| c["hits"].as_array().into_iter().flatten()).cloned().collect())
}

async fn find_messages(g: &Graph<'_>, query: &str) -> Result<String> {
    let lines: Vec<String> = hits(g, "chatMessage", query).await?.iter().map(|hit| {
        let m = &hit["resource"];
        // Microsoft marks the words it found.
        let found = text(&hit["summary"]).replace("<c0>", "").replace("</c0>", "").replace("<ddd/>", "…");
        let place = match (text(&m["channelIdentity"]["teamId"]), text(&m["channelIdentity"]["channelId"])) {
            ("", _) | (_, "") => format!("chat: {}", text(&m["chatId"])),
            (team, channel) => format!("team: {team}, channel: {channel}"),
        };
        format!("- {} {}: {} ({place})", shown(&m["createdDateTime"]), sender(m, &g.account.me), crate::util::preview(found.trim(), 600))
    }).collect();
    Ok(if lines.is_empty() { "No message matches.".into() } else { lines.join("\n") })
}

async fn teams(g: &Graph<'_>) -> Result<String> {
    let all = g.get(&["me", "joinedTeams"], &[]).await?;
    let named: Vec<(String, String)> = rows(&all).iter().map(|t| (text(&t["id"]).to_string(), clean(text(&t["displayName"]), 120))).collect();
    let lines: Vec<String> = named.iter().map(|(id, name)| format!("- {name} (team: {id})")).collect();
    remember_names(g.store, &g.account.id, named)?;
    Ok(if lines.is_empty() { "No teams.".into() } else { lines.join("\n") })
}

async fn channels(g: &Graph<'_>, team: &str) -> Result<String> {
    let of = match super::names(g.store, &g.account.id).get(team) {
        Some(name) => name.clone(),
        None => clean(text(&g.get(&["teams", team], &[("$select", "displayName")]).await?["displayName"]), 120),
    };
    let all = g.get(&["teams", team, "channels"], &[]).await?;
    let (mut lines, mut names) = (vec![], vec![]);
    for c in rows(&all) {
        let (id, name) = (text(&c["id"]), clean(text(&c["displayName"]), 120));
        lines.push(format!("- {name} (channel: {id})"));
        names.push((channel_key(team, id), format!("{of}, channel {name}")));
    }
    remember_names(g.store, &g.account.id, names)?;
    Ok(if lines.is_empty() { "No channels.".into() } else { lines.join("\n") })
}

/// How a channel's message is named in the account's names.
pub(super) fn message_key(channel: &str, message: &str) -> String {
    format!("message/{channel}/{message}")
}

async fn channel_messages(g: &Graph<'_>, team: &str, channel: &str) -> Result<String> {
    let all = g.get(&["teams", team, "channels", channel, "messages"], &[("$top", "20"), ("$expand", "replies")]).await?;
    let (mut lines, mut names) = (vec![], vec![]);
    for m in rows(&all).iter().rev().filter(|m| text(&m["messageType"]) == "message") {
        let subject = clean(text(&m["subject"]), 200);
        let about = if subject.is_empty() { String::new() } else { format!(" [{subject}]") };
        lines.push(format!("{}{about} (message: {})", message_line(m, &g.account.me), text(&m["id"])));
        names.push((message_key(channel, text(&m["id"])), clean(&format!("{}: {}", sender(m, &g.account.me), body(m)), 160)));
        let mut replies: Vec<&Value> = m["replies"].as_array().into_iter().flatten().filter(|r| text(&r["messageType"]) == "message").collect();
        replies.sort_by_key(|r| when(text(&r["createdDateTime"])));
        lines.extend(replies.iter().map(|r| format!("  {}", message_line(r, &g.account.me))));
    }
    remember_names(g.store, &g.account.id, names)?;
    Ok(if lines.is_empty() { "No messages.".into() } else { lines.join("\n") })
}

fn file_line(f: &Value) -> String {
    let kind = if f["folder"].is_object() { "folder, " } else { "" };
    format!("- {} ({kind}changed {}, drive: {}, item: {}, link: {})", clean(text(&f["name"]), 200), shown(&f["lastModifiedDateTime"]),
        text(&f["parentReference"]["driveId"]), text(&f["id"]), clean(text(&f["webUrl"]), 800))
}

async fn files(g: &Graph<'_>, query: Option<&str>) -> Result<String> {
    let all = match query {
        Some(q) => g.get(&["me", "drive", "root", &format!("search(q='{}')", q.replace('\'', "''"))], &[("$top", "30")]).await?,
        None => g.get(&["me", "drive", "root", "children"], &[("$top", "100")]).await?,
    };
    let lines: Vec<String> = rows(&all).iter().map(file_line).collect();
    Ok(if lines.is_empty() { "No file matches.".into() } else { lines.join("\n") })
}

async fn shared_files(g: &Graph<'_>, query: &str) -> Result<String> {
    let lines: Vec<String> = hits(g, "driveItem", query).await?.iter().map(|h| file_line(&h["resource"])).collect();
    Ok(if lines.is_empty() { "No file matches.".into() } else { lines.join("\n") })
}

/// Formats Heron can't read that Microsoft turns into a PDF.
const AS_PDF: [&str; 4] = ["doc", "ppt", "rtf", "odp"];

async fn file(g: &Graph<'_>, drive: &str, item: &str) -> Result<String> {
    let about = g.get(&["drives", drive, "items", item], &[("$select", "name,size,file,webUrl")]).await?;
    let name = clean(text(&about["name"]), 200);
    let mut ext = name.rsplit_once('.').map(|(_, e)| e.to_ascii_lowercase()).unwrap_or_default();
    let mut query = vec![];
    if AS_PDF.contains(&ext.as_str()) {
        query.push(("format", "pdf"));
        ext = "pdf".into();
    }
    let Some(kind) = extract::Kind::of(&ext).filter(|_| about["file"].is_object()) else {
        bail!("Heron can't read this kind of file. The user can open it: {}", clean(text(&about["webUrl"]), 800));
    };
    let bytes = g.bytes(&["drives", drive, "items", item, "content"], &query, kind.max_bytes() as usize).await?;
    let read = tokio::task::spawn_blocking(move || extract::read_apart(kind, &ext, bytes)).await?.map_err(|why| anyhow!("{}.", why.words()))?;
    let mut out = format!("{name}\n");
    let mut heading = String::new();
    for block in &read.blocks {
        if block.heading != heading {
            heading.clone_from(&block.heading);
            out.push_str(&format!("\n{heading}\n"));
        }
        out.push_str(&block.text);
        out.push('\n');
    }
    let whole = out.chars().count();
    if whole > MAX_FILE || read.cut {
        out = out.chars().take(MAX_FILE).collect();
        out.push_str("\n(The file goes on. This is its beginning.)");
    }
    Ok(out)
}

async fn events(g: &Graph<'_>, from: Option<&str>, to: Option<&str>) -> Result<String> {
    let day = |t: &str| NaiveDate::parse_from_str(t, "%Y-%m-%d").map_err(|_| anyhow!("Write 'from' and 'to' as YYYY-MM-DD."));
    let first = from.map(day).transpose()?.unwrap_or_else(|| Local::now().date_naive());
    let last = to.map(day).transpose()?.unwrap_or(first + Duration::days(7));
    if last < first || last - first > Duration::days(62) {
        bail!("Ask for at most 62 days, the first one before the last.");
    }
    let (start, end) = (graph_time(to_utc(&first.to_string())?) + "Z", graph_time(to_utc(&(last + Duration::days(1)).to_string())?) + "Z");
    let all = g.get(&["me", "calendarView"], &[("startDateTime", &start), ("endDateTime", &end), ("$orderby", "start/dateTime"), ("$top", "100"),
        ("$select", "subject,start,end,isAllDay,location,organizer,isCancelled,bodyPreview")]).await?;
    let lines: Vec<String> = rows(&all).iter().filter(|e| e["isCancelled"] != true).map(|e| {
        let at = if e["isAllDay"] == true { format!("{} all day", text(&e["start"]["dateTime"]).get(..10).unwrap_or_default()) } else { format!("{} to {}", shown(&e["start"]["dateTime"]), shown(&e["end"]["dateTime"])) };
        let extra: String = [("at", clean(text(&e["location"]["displayName"]), 160)), ("by", clean(text(&e["organizer"]["emailAddress"]["name"]), 80)), ("about:", clean(text(&e["bodyPreview"]), 200))]
            .into_iter().filter(|(_, v)| !v.is_empty()).map(|(k, v)| format!(", {k} {v}")).collect();
        format!("- {at}: {}{extra}", clean(text(&e["subject"]), 200))
    }).collect();
    Ok(if lines.is_empty() { "No events in these days.".into() } else { lines.join("\n") })
}

/// How a task is named in the account's names.
pub(super) fn task_key(list: &str, task: &str) -> String {
    format!("task/{list}/{task}")
}

async fn tasks(g: &Graph<'_>) -> Result<String> {
    let lists = g.get(&["me", "todo", "lists"], &[]).await?;
    let (mut lines, mut names) = (vec![], vec![]);
    for list in rows(&lists).iter().take(MAX_LISTS) {
        let (list_id, list_name) = (text(&list["id"]), clean(text(&list["displayName"]), 120));
        lines.push(format!("{list_name} (list: {list_id})"));
        names.push((list_id.to_string(), list_name.clone()));
        let open = g.get(&["me", "todo", "lists", list_id, "tasks"], &[("$filter", "status ne 'completed'"), ("$top", "50")]).await?;
        for t in rows(&open) {
            let (id, title) = (text(&t["id"]), clean(text(&t["title"]), 200));
            let due = text(&t["dueDateTime"]["dateTime"]).get(..10).map(|d| format!(", due {d}")).unwrap_or_default();
            lines.push(format!("- {title}{due} (task: {id})"));
            names.push((task_key(list_id, id), format!("{title}, in {list_name}")));
        }
    }
    remember_names(g.store, &g.account.id, names)?;
    if rows(&lists).len() > MAX_LISTS {
        lines.push(format!("There are more lists. These are the first {MAX_LISTS}."));
    }
    Ok(if lines.is_empty() { "No lists.".into() } else { lines.join("\n") })
}

async fn notes(g: &Graph<'_>, query: Option<&str>) -> Result<String> {
    let all = g.get(&["me", "onenote", "pages"], &[("$top", "100"), ("$orderby", "lastModifiedDateTime desc")]).await?;
    // Only titles can be searched here.
    let wanted = query.unwrap_or_default().to_lowercase();
    let lines: Vec<String> = rows(&all).iter().filter(|p| wanted.split_whitespace().all(|w| text(&p["title"]).to_lowercase().contains(w)))
        .map(|p| format!("- {} (section {}, changed {}, note: {})", clean(text(&p["title"]), 200), clean(text(&p["parentSection"]["displayName"]), 80), shown(&p["lastModifiedDateTime"]), text(&p["id"]))).collect();
    Ok(if lines.is_empty() { "No title among the 100 newest notes matches.".into() } else { lines.join("\n") })
}

async fn note(g: &Graph<'_>, id: &str) -> Result<String> {
    let page = g.bytes(&["me", "onenote", "pages", id, "content"], &[], 4 << 20).await?;
    let text = crate::tools::web::html_to_text(&page);
    Ok(if text.chars().count() > MAX_FILE { text.chars().take(MAX_FILE).collect::<String>() + "\n(The note goes on.)" } else { text })
}

/// The parts that can answer `what`. Any one of them is enough.
pub(super) fn parts_for(what: &str) -> Result<&'static [Part]> {
    Ok(match what {
        "chats" | "messages" => &[Part::Chats],
        "find_messages" => &[Part::Chats, Part::Channels],
        "teams" | "channels" | "channel_messages" => &[Part::Channels],
        "files" => &[Part::Files, Part::SharedFiles],
        "shared_files" => &[Part::SharedFiles],
        "file" => &[Part::Files, Part::SharedFiles],
        "events" => &[Part::Calendar],
        "tasks" => &[Part::Tasks],
        "notes" | "note" => &[Part::Notes],
        _ => bail!("'what' is not one of the things that can be looked at."),
    })
}

pub(super) async fn look(cfg: &crate::config::Config, store: &crate::store::Store, account: &Account, part: Part, args: &Value) -> Result<String> {
    let g = Graph { cfg, store, account, part };
    let opt = |key: &str| crate::tools::opt_str(args, key);
    let need = |key: &str| opt(key).ok_or_else(|| anyhow!("Say '{key}' too."));
    if opt("query").is_some_and(|q| q.chars().count() > 300) {
        bail!("Keep 'query' under 300 characters.");
    }
    match opt("what").unwrap_or_default() {
        "chats" => chats(&g).await,
        "messages" => messages(&g, need("chat")?, opt("before")).await,
        "find_messages" => find_messages(&g, need("query")?).await,
        "teams" => teams(&g).await,
        "channels" => channels(&g, need("team")?).await,
        "channel_messages" => channel_messages(&g, need("team")?, need("channel")?).await,
        "files" => files(&g, opt("query")).await,
        "shared_files" => shared_files(&g, need("query")?).await,
        "file" => file(&g, need("drive")?, need("item")?).await,
        "events" => events(&g, opt("from"), opt("to")).await,
        "tasks" => tasks(&g).await,
        "notes" => notes(&g, opt("query")).await,
        _ => note(&g, need("note")?).await,
    }
}

//! Mail about money, for `crate::money`: found by the words in its subject and read in full. Read-only,
//! with the access the account already gave for reading mail.

use super::sent::{header, token};
use super::*;
use crate::mail::{dmarc_pass, sender_address, About, Email};
use crate::money::read::{flat_html, LOOK_BACK_DAYS, SUBJECT_WORDS};

/// Results on one page of a search.
const FOUND: usize = 100;
/// Pages of one search that are looked through for mail that was not read before.
const PAGES: usize = 30;

/// Up to `room` mails that `known` has not seen, the newest first. `reading` is told each one before its
/// text is worked on.
pub(crate) async fn bills(app: &App, http: &ProviderHttp, account: &AccountRef, room: usize, known: impl Fn(&str) -> bool, reading: impl Fn(&str)) -> Result<About> {
    let token = token(app, http, account).await?;
    match account.provider {
        Provider::Google => google(http, &token, room, known, reading).await,
        Provider::Microsoft => microsoft(http, &token, room, known, reading).await,
    }
}

/// The first readable part of this kind that is no attached file, as text. HTML is taken flat: see [`flat_html`].
fn part_text(part: &Value, kind: &str, depth: usize) -> Option<String> {
    if part["filename"].as_str().is_some_and(|f| !f.is_empty()) {
        return None;
    }
    if part["mimeType"].as_str() == Some(kind) {
        let bytes = URL_SAFE_NO_PAD.decode(part["body"]["data"].as_str()?.trim_end_matches('=')).ok()?;
        let text = String::from_utf8_lossy(&bytes);
        let text = if kind == "text/html" { flat_html(&text) } else { text.into_owned() };
        return (!text.trim().is_empty()).then_some(text);
    }
    if depth == 0 {
        return None;
    }
    part["parts"].as_array().into_iter().flatten().find_map(|p| part_text(p, kind, depth - 1))
}

/// Mail of the look-back time with any of these terms that `known` has not seen, the newest first.
pub(super) async fn google_ids(http: &ProviderHttp, token: &str, terms: &str, room: usize, known: impl Fn(&str) -> bool) -> Result<Vec<String>> {
    // Braces mean "any of these". Gmail leaves out spam and trash by itself.
    let query = format!("newer_than:{LOOK_BACK_DAYS}d -in:sent -in:drafts {terms}");
    let (mut new, mut next): (Vec<String>, String) = (vec![], String::new());
    for _ in 0..PAGES {
        let count = FOUND.to_string();
        let mut params = vec![("maxResults", count.as_str()), ("q", &query)];
        if !next.is_empty() {
            params.push(("pageToken", &next));
        }
        let list = get_json(http, token, GMAIL_MESSAGES, &params).await?;
        new.extend(list["messages"].as_array().into_iter().flatten().map(|m| string(m, "id")).filter(|id| !id.is_empty() && id.bytes().all(|c| c.is_ascii_alphanumeric()) && !known(id)));
        let page = string(&list, "nextPageToken");
        if new.len() > room || page.is_empty() || page == next {
            break;
        }
        next = page;
    }
    Ok(new)
}

async fn google(http: &ProviderHttp, token: &str, room: usize, known: impl Fn(&str) -> bool, reading: impl Fn(&str)) -> Result<About> {
    let words = SUBJECT_WORDS.map(|w| format!("subject:{w}")).join(" ");
    let new = google_ids(http, token, &format!("{{{words}}}"), room, known).await?;
    let mut out = About { more: new.len() > room, mails: vec![] };
    for id in new.into_iter().take(room) {
        reading(&id);
        let message = get_json(http, token, &format!("{GMAIL_MESSAGES}/{id}"), &[("format", "full")]).await?;
        let Some(ts) = message["internalDate"].as_str().and_then(|v| v.parse::<i64>().ok()).map(|v| v / 1000) else { continue };
        let from = header(&message, "From");
        let mut mail = Email { id, sender: sender_address(&from).unwrap_or_default(), from, to: String::new(), subject: preview(&header(&message, "Subject"), 250), date: String::new(), ts, text: String::new(), auth_results: headers(&message["payload"]["headers"], "Authentication-Results") };
        // One that failed its sender check is given back without its text, so it is marked as read and left.
        if dmarc_pass(&mail.auth_results, &["mx.google.com"], &mail.sender) != Some(false) {
            mail.text = part_text(&message["payload"], "text/plain", 5).or_else(|| part_text(&message["payload"], "text/html", 5)).unwrap_or_else(|| string(&message, "snippet"));
        } else {
            mail.sender.clear();
        }
        out.mails.push(mail);
    }
    Ok(out)
}

pub(super) fn headers(all: &Value, name: &str) -> Vec<String> {
    all.as_array().into_iter().flatten().filter(|h| h["name"].as_str().is_some_and(|n| n.eq_ignore_ascii_case(name))).filter_map(|h| h["value"].as_str().map(str::to_string)).collect()
}

/// Microsoft writes its results without naming itself first, so only a clear failure is read from them.
fn microsoft_failed(message: &Value) -> bool {
    headers(&message["internetMessageHeaders"], "Authentication-Results").first().is_some_and(|h| h.to_lowercase().split([';', ' ']).any(|w| w.trim() == "dmarc=fail"))
}

/// The token goes along, so only a further page of the same folder is asked for.
fn is_next_page(link: &str, folder: &str) -> bool {
    let Ok(url) = Url::parse(link) else { return false };
    let path = url.path().to_ascii_lowercase();
    link.len() <= 16_384
        && url.scheme() == "https"
        && url.host_str() == Some("graph.microsoft.com")
        && url.port().is_none()
        && url.username().is_empty()
        && url.password().is_none()
        && (path == format!("/v1.0/me/mailfolders/{folder}/messages") || path.ends_with(&format!("/mailfolders('{folder}')/messages")))
        && url.query_pairs().any(|(k, _)| matches!(k.to_ascii_lowercase().as_str(), "$skiptoken" | "$skip"))
}

/// As [`google_ids`], with the day of each.
pub(super) async fn microsoft_ids(http: &ProviderHttp, token: &str, terms: &str, room: usize, known: impl Fn(&str) -> bool) -> Result<Vec<(i64, String)>> {
    let search = format!("\"{terms}\"");
    let mut new: Vec<(i64, String)> = vec![];
    // These two only: a search over everything also looks in junk and deleted mail.
    for folder in ["inbox", "archive"] {
        let url = format!("https://graph.microsoft.com/v1.0/me/mailFolders/{folder}/messages");
        let mut list = match get_json(http, token, &url, &[("$search", &search), ("$top", &FOUND.to_string()), ("$select", "id,receivedDateTime")]).await {
            Ok(list) => list,
            // Not every mailbox has an archive.
            Err(_) if folder == "archive" => continue,
            Err(e) => return Err(e),
        };
        let oldest = now_ts() - LOOK_BACK_DAYS * 86_400;
        let mut here = 0;
        for _ in 1..PAGES {
            let found = list["value"].as_array().into_iter().flatten().map(|m| (parse_time(&string(m, "receivedDateTime")), string(m, "id")));
            let before = new.len();
            new.extend(found.filter(|(ts, id)| *ts >= oldest && !id.is_empty() && !known(id)));
            here += new.len() - before;
            let next = string(&list, "@odata.nextLink");
            if here > room || next.is_empty() {
                break;
            }
            anyhow::ensure!(is_next_page(&next, folder), "Microsoft returned an invalid page of results.");
            list = get_json(http, token, &next, &[]).await?;
        }
    }
    new.sort_by_key(|(ts, _)| std::cmp::Reverse(*ts));
    Ok(new)
}

async fn microsoft(http: &ProviderHttp, token: &str, room: usize, known: impl Fn(&str) -> bool, reading: impl Fn(&str)) -> Result<About> {
    let words = SUBJECT_WORDS.map(|w| format!("subject:{w}")).join(" OR ");
    let new = microsoft_ids(http, token, &words, room, known).await?;
    let mut out = About { more: new.len() > room, mails: vec![] };
    for (ts, id) in new.into_iter().take(room) {
        reading(&id);
        // The id goes into the address, so it is encoded: it may hold `/`.
        let part: String = url::form_urlencoded::byte_serialize(id.as_bytes()).collect();
        let message = get_json(http, token, &format!("https://graph.microsoft.com/v1.0/me/messages/{part}"), &[("$select", "id,subject,from,body,bodyPreview,internetMessageHeaders")]).await?;
        let sender = message["from"]["emailAddress"]["address"].as_str().and_then(sender_address).filter(|_| !microsoft_failed(&message)).unwrap_or_default();
        let name = string(&message["from"]["emailAddress"], "name").replace(['<', '>', '"'], "");
        let whole = string(&message["body"], "content");
        let text = if message["body"]["contentType"].as_str() == Some("html") { flat_html(&whole) } else { whole };
        let text = if text.trim().is_empty() { string(&message, "bodyPreview") } else { text };
        out.mails.push(Email { id, from: format!("{name} <{sender}>"), sender, to: String::new(), subject: preview(&string(&message, "subject"), 250), date: String::new(), ts, text, auth_results: vec![] });
    }
    Ok(out)
}

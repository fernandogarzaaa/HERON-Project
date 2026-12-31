//! The mail the owner sent, and whether somebody has answered it (`crate::followups`). Read-only, with the
//! access the account already gave for reading mail.

use super::*;
use crate::followups::read::{automatic, before_quote, own_words};
use crate::mail::recipients;

const GMAIL_THREADS: &str = "https://gmail.googleapis.com/gmail/v1/users/me/threads";
const GRAPH_MESSAGES: &str = "https://graph.microsoft.com/v1.0/me/messages";
const GRAPH_SENT: &str = "https://graph.microsoft.com/v1.0/me/mailFolders/sentitems/messages";
const LIMIT: usize = 25;

/// One mail the owner sent.
#[derive(Debug, Clone, PartialEq)]
pub(crate) struct Sent {
    pub id: String,
    pub thread: String,
    /// (name, address), as it was sent.
    pub to: Vec<(String, String)>,
    pub subject: String,
    /// The owner's own words, without the mail they answer.
    pub text: String,
    pub at: i64,
}

/// The newest mail this account sent, without the ones `known` says were read before.
pub(crate) async fn sent(app: &App, http: &ProviderHttp, account: &AccountRef, known: impl Fn(&str) -> bool) -> Result<Vec<Sent>> {
    let token = token(app, http, account).await?;
    match account.provider {
        Provider::Google => google_sent(http, &token, known).await,
        Provider::Microsoft => microsoft_sent(http, &token, known).await,
    }
}

/// Which of `waiting` (thread, sent at) somebody else has written in since. Threads are given back.
pub(crate) async fn answered(app: &App, http: &ProviderHttp, account: &AccountRef, waiting: &[(String, i64)]) -> Result<Vec<String>> {
    let token = token(app, http, account).await?;
    let mut out = vec![];
    for (thread, at) in waiting {
        let yes = match account.provider {
            Provider::Google => google_answered(http, &token, thread, *at).await,
            Provider::Microsoft => microsoft_answered(http, &token, thread, *at).await,
        };
        match yes {
            Ok(true) => out.push(thread.clone()),
            Ok(false) => {}
            // One thread that cannot be read, such as a deleted one, does not stop the others.
            Err(e) => eprintln!("heron: a mail thread could not be checked for an answer: {e:#}"),
        }
    }
    Ok(out)
}

/// Under the account's lock, so two readers never renew the same sign-in at once.
pub(super) async fn token(app: &App, http: &ProviderHttp, account: &AccountRef) -> Result<String> {
    let lock = sync_lock(account);
    let _guard = lock.lock().await;
    Ok(access_token_with_generation(app, http, account).await?.0)
}

pub(super) fn header(message: &Value, name: &str) -> String {
    let headers = message["payload"]["headers"].as_array().into_iter().flatten();
    headers.filter(|h| h["name"].as_str().is_some_and(|n| n.eq_ignore_ascii_case(name))).find_map(|h| h["value"].as_str()).unwrap_or_default().to_string()
}

/// The first readable text part of a Gmail message that is no attached file.
fn gmail_text(part: &Value, kind: &str, depth: usize) -> Option<String> {
    if part["filename"].as_str().is_some_and(|f| !f.is_empty()) {
        return None;
    }
    if part["mimeType"].as_str() == Some(kind) {
        let raw = part["body"]["data"].as_str()?.trim_end_matches('=');
        let bytes = URL_SAFE_NO_PAD.decode(raw).ok()?;
        let text = if kind == "text/html" { crate::tools::web::html_to_text(before_quote(&String::from_utf8_lossy(&bytes)).as_bytes()) } else { String::from_utf8_lossy(&bytes).into_owned() };
        return (!text.trim().is_empty()).then_some(text);
    }
    // A mail attached to this one is somebody else's.
    if depth == 0 || part["mimeType"].as_str().is_some_and(|m| m.starts_with("message/")) {
        return None;
    }
    part["parts"].as_array().into_iter().flatten().find_map(|p| gmail_text(p, kind, depth - 1))
}

async fn google_sent(http: &ProviderHttp, token: &str, known: impl Fn(&str) -> bool) -> Result<Vec<Sent>> {
    let list = get_json(http, token, GMAIL_MESSAGES, &[("maxResults", "25"), ("labelIds", "SENT")]).await?;
    let mut out = vec![];
    for item in list["messages"].as_array().into_iter().flatten().take(LIMIT) {
        let id = string(item, "id");
        if id.is_empty() || !id.bytes().all(|c| c.is_ascii_alphanumeric()) || known(&id) {
            continue;
        }
        let message = get_json(http, token, &format!("{GMAIL_MESSAGES}/{id}"), &[("format", "full")]).await?;
        let Some(at) = message["internalDate"].as_str().and_then(|v| v.parse::<i64>().ok()).map(|v| v / 1000) else { continue };
        let text = gmail_text(&message["payload"], "text/plain", 5).or_else(|| gmail_text(&message["payload"], "text/html", 5)).unwrap_or_else(|| string(&message, "snippet"));
        out.push(Sent { id, thread: string(&message, "threadId"), to: recipients(&header(&message, "To")), subject: preview(&header(&message, "Subject"), 250), text: own_words(&text), at });
    }
    Ok(out)
}

async fn google_answered(http: &ProviderHttp, token: &str, thread: &str, at: i64) -> Result<bool> {
    if thread.is_empty() || !thread.bytes().all(|c| c.is_ascii_alphanumeric()) {
        return Ok(false);
    }
    let params = [("format", "metadata"), ("metadataHeaders", "From"), ("metadataHeaders", "Subject"), ("metadataHeaders", "Auto-Submitted")];
    let found = get_json(http, token, &format!("{GMAIL_THREADS}/{thread}"), &params).await?;
    Ok(found["messages"].as_array().into_iter().flatten().any(|m| {
        let later = m["internalDate"].as_str().and_then(|v| v.parse::<i64>().ok()).is_some_and(|ms| ms / 1000 > at);
        let own = m["labelIds"].as_array().into_iter().flatten().any(|l| matches!(l.as_str(), Some("SENT" | "DRAFT")));
        later && !own && !automatic(&header(m, "From"), &header(m, "Auto-Submitted"), &header(m, "Subject"))
    }))
}

async fn microsoft_sent(http: &ProviderHttp, token: &str, known: impl Fn(&str) -> bool) -> Result<Vec<Sent>> {
    let params = [("$top", "25"), ("$select", "id,conversationId,subject,toRecipients,sentDateTime,bodyPreview,uniqueBody"), ("$orderby", "sentDateTime desc")];
    let list = get_json(http, token, GRAPH_SENT, &params).await?;
    let mut out = vec![];
    for item in list["value"].as_array().into_iter().flatten().take(LIMIT) {
        let id = string(item, "id");
        if id.is_empty() || known(&id) {
            continue;
        }
        let to = item["toRecipients"].as_array().into_iter().flatten().filter_map(|r| {
            let address = crate::mail::sender_address(r["emailAddress"]["address"].as_str()?)?;
            let name = string(&r["emailAddress"], "name");
            Some((if name.is_empty() { address.clone() } else { name }, address))
        });
        // The part this mail added, without the mail it answers.
        let whole = string(&item["uniqueBody"], "content");
        let text = if item["uniqueBody"]["contentType"].as_str() == Some("html") { crate::tools::web::html_to_text(before_quote(&whole).as_bytes()) } else { whole };
        let text = if text.trim().is_empty() { string(item, "bodyPreview") } else { text };
        out.push(Sent { thread: string(item, "conversationId"), to: to.collect(), subject: preview(&string(item, "subject"), 250), text: own_words(&text), at: parse_time(&string(item, "sentDateTime")), id });
    }
    Ok(out)
}

async fn microsoft_answered(http: &ProviderHttp, token: &str, thread: &str, at: i64) -> Result<bool> {
    if thread.is_empty() || thread.contains(['\'', '\\']) || thread.contains(char::is_control) {
        return Ok(false);
    }
    let filter = format!("conversationId eq '{thread}'");
    let found = get_json(http, token, GRAPH_MESSAGES, &[("$filter", &filter), ("$top", "50"), ("$select", "id,subject,from,sender,receivedDateTime,isDraft,parentFolderId")]).await?;
    let sent_folder = get_json(http, token, "https://graph.microsoft.com/v1.0/me/mailFolders/sentitems", &[("$select", "id")]).await?;
    let sent_folder = string(&sent_folder, "id");
    Ok(found["value"].as_array().into_iter().flatten().any(|m| {
        let own = m["isDraft"].as_bool() == Some(true) || (!sent_folder.is_empty() && string(m, "parentFolderId") == sent_folder);
        parse_time(&string(m, "receivedDateTime")) > at && !own && !automatic(m["from"]["emailAddress"]["address"].as_str().unwrap_or_default(), "", &string(m, "subject"))
    }))
}

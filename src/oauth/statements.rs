//! Files attached to mail from banks and e-wallets, for `crate::money::statement::mail`. Read-only, with the
//! access the account already gave for reading mail. No AI model sees anything of it.

use super::bills::{google_ids, headers, microsoft_ids};
use super::sent::{header, token};
use super::*;
use crate::mail::{dmarc_pass, sender_address, Attached, WithFiles};

/// Parts inside parts that are looked into.
const DEPTH: usize = 6;

/// Mail with a file from one of these domains that `known` has not seen, the newest first.
pub(crate) async fn mail_with_files(app: &App, http: &ProviderHttp, account: &AccountRef, domains: &[&str], room: usize, known: impl Fn(&str) -> bool) -> Result<Vec<String>> {
    let token = token(app, http, account).await?;
    let from = |between: &str| domains.iter().map(|d| format!("from:{d}")).collect::<Vec<_>>().join(between);
    match account.provider {
        Provider::Google => google_ids(http, &token, &format!("has:attachment {{{}}}", from(" ")), room, known).await,
        Provider::Microsoft => Ok(microsoft_ids(http, &token, &format!("hasAttachments:true AND ({})", from(" OR ")), room, known).await?.into_iter().map(|(_, id)| id).collect()),
    }
}

/// One mail's sender, and its files when `wanted` says so: it is given the sender, and whether the owner's
/// mail server confirmed it.
pub(crate) async fn files(app: &App, http: &ProviderHttp, account: &AccountRef, id: &str, largest: usize, wanted: impl Fn(&str, Option<bool>) -> bool) -> Result<WithFiles> {
    let token = token(app, http, account).await?;
    match account.provider {
        Provider::Google => google(http, &token, id, largest, wanted).await,
        Provider::Microsoft => microsoft(http, &token, id, largest, wanted).await,
    }
}

fn named_parts<'a>(part: &'a Value, depth: usize, out: &mut Vec<&'a Value>) {
    if part["filename"].as_str().is_some_and(crate::mail::may_be_statement) {
        out.push(part);
    }
    if depth > 0 {
        for p in part["parts"].as_array().into_iter().flatten() {
            named_parts(p, depth - 1, out);
        }
    }
}

async fn google(http: &ProviderHttp, token: &str, id: &str, largest: usize, wanted: impl Fn(&str, Option<bool>) -> bool) -> Result<WithFiles> {
    let message = get_json(http, token, &format!("{GMAIL_MESSAGES}/{id}"), &[("format", "full")]).await?;
    let sender = sender_address(&header(&message, "From")).unwrap_or_default();
    let checked = dmarc_pass(&headers(&message["payload"]["headers"], "Authentication-Results"), &["mx.google.com"], &sender);
    let at = message["internalDate"].as_str().and_then(|v| v.parse::<i64>().ok()).unwrap_or(0) / 1000;
    let mut mail = WithFiles { files: vec![], at, checked, sender };
    if !wanted(&mail.sender, checked) {
        return Ok(mail);
    }
    let mut parts = vec![];
    named_parts(&message["payload"], DEPTH, &mut parts);
    for part in parts {
        let name = string(part, "filename");
        let attachment = string(&part["body"], "attachmentId");
        let too_large = part["body"]["size"].as_u64().is_some_and(|n| n > largest as u64);
        let data = match attachment.as_str() {
            _ if too_large => String::new(),
            "" => string(&part["body"], "data"),
            a if a.bytes().all(|c| c.is_ascii_alphanumeric() || matches!(c, b'-' | b'_' | b'=')) => string(&get_json(http, token, &format!("{GMAIL_MESSAGES}/{id}/attachments/{a}"), &[]).await?, "data"),
            _ => String::new(),
        };
        mail.files.push(Attached { name, bytes: URL_SAFE_NO_PAD.decode(data.trim_end_matches('=')).unwrap_or_default() });
    }
    Ok(mail)
}

/// Microsoft's own check of the sender stands first, without its name. Only a clear yes for this very domain
/// counts here, as what is read becomes the owner's figures.
fn microsoft_checked(all: &[String], sender: &str) -> Option<bool> {
    let first = all.first()?.to_lowercase();
    let words: Vec<&str> = first.split([';', ' ', '\t', '\r', '\n']).filter(|w| !w.is_empty()).collect();
    let (_, domain) = sender.rsplit_once('@')?;
    match words.iter().filter(|w| w.starts_with("dmarc=")).collect::<Vec<_>>().as_slice() {
        [one] if **one == "dmarc=pass" => {
            let from: Vec<&str> = words.iter().filter_map(|w| w.strip_prefix("header.from=")).collect();
            (!from.is_empty() && from.iter().all(|f| f.eq_ignore_ascii_case(domain))).then_some(true)
        }
        [one] if **one == "dmarc=fail" => Some(false),
        _ => None,
    }
}

async fn microsoft(http: &ProviderHttp, token: &str, id: &str, largest: usize, wanted: impl Fn(&str, Option<bool>) -> bool) -> Result<WithFiles> {
    // The ids go into the address, so they are encoded: they may hold `/`.
    let encoded = |id: &str| url::form_urlencoded::byte_serialize(id.as_bytes()).collect::<String>();
    let url = format!("https://graph.microsoft.com/v1.0/me/messages/{}", encoded(id));
    let message = get_json(http, token, &url, &[("$select", "id,from,receivedDateTime,internetMessageHeaders")]).await?;
    let sender = message["from"]["emailAddress"]["address"].as_str().and_then(sender_address).unwrap_or_default();
    let checked = microsoft_checked(&headers(&message["internetMessageHeaders"], "Authentication-Results"), &sender);
    let mut mail = WithFiles { files: vec![], at: parse_time(&string(&message, "receivedDateTime")), checked, sender };
    if !wanted(&mail.sender, checked) {
        return Ok(mail);
    }
    let all = get_json(http, token, &format!("{url}/attachments"), &[("$select", "id,name,size")]).await?;
    for a in all["value"].as_array().into_iter().flatten().filter(|a| a["name"].as_str().is_some_and(crate::mail::may_be_statement)) {
        let bytes = if a["size"].as_u64().is_some_and(|n| n > largest as u64) {
            vec![]
        } else {
            let whole = get_json(http, token, &format!("{url}/attachments/{}", encoded(&string(a, "id"))), &[]).await?;
            base64::engine::general_purpose::STANDARD.decode(string(&whole, "contentBytes")).unwrap_or_default()
        };
        mail.files.push(Attached { name: string(a, "name"), bytes });
    }
    Ok(mail)
}

#[cfg(test)]
mod checks {
    use super::microsoft_checked;

    #[test]
    fn only_microsofts_own_clear_yes_for_the_senders_domain_counts() {
        let of = |h: &str, sender: &str| microsoft_checked(&[h.to_string(), "dmarc=pass header.from=bank.test".into()], sender);
        let yes = "spf=pass smtp.mailfrom=bank.test; dkim=pass header.d=bank.test;dmarc=pass action=none header.from=bank.test;compauth=pass reason=100";
        assert_eq!(of(yes, "soa@bank.test"), Some(true));
        assert_eq!(of(yes, "soa@other.test"), None);
        assert_eq!(of("spf=fail; dmarc=fail action=quarantine header.from=bank.test", "soa@bank.test"), Some(false));
        assert_eq!(of("spf=pass smtp.mailfrom=x.test", "soa@bank.test"), None, "a header further down is the sender's own");
        assert_eq!(of("spf=pass smtp.mailfrom=dmarc=pass; dmarc=pass dmarc=fail header.from=bank.test", "soa@bank.test"), None);
    }
}

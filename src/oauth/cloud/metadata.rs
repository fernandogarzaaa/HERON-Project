use super::{visible, Failure, Grant, Provider, ProviderHttp, Url, Value};
use crate::oauth::oauth_http;

const GRAPH: &str = "https://graph.microsoft.com/v1.0/me/drive";
const DRIVE: &str = "https://www.googleapis.com/drive/v3/files";
const GRAPH_FIELDS: &str = "id,name,lastModifiedDateTime,folder,deleted,remoteItem";
const DRIVE_FIELDS: &str = "nextPageToken,incompleteSearch,files(id,name,modifiedTime,mimeType,trashed)";
const PAGE_SIZE: &str = "20";

#[derive(Clone)]
pub(crate) struct Cursor(Url);

pub(crate) enum Lookup {
    Search(String),
    More(Cursor),
    Open(String),
}

pub(crate) struct Item {
    pub id: String,
    pub name: String,
    pub folder: bool,
    pub modified: Option<i64>,
}

pub(crate) enum Reply {
    Page { items: Vec<Item>, next: Option<Cursor>, incomplete: bool },
    Original { url: Url, key_removed: bool },
}

fn search_url(provider: Provider, query: &str) -> Result<Url, Failure> {
    if !visible(query) || query.chars().count() > 160 {
        return Err(Failure::InvalidQuery);
    }
    let query = query.trim();
    let mut url = match provider {
        Provider::Microsoft => {
            let value = url::form_urlencoded::byte_serialize(query.replace('\'', "''").as_bytes())
                .collect::<String>().replace('+', "%20");
            Url::parse(&format!("{GRAPH}/root/search(q='{value}')"))
        }
        Provider::Google => Url::parse(DRIVE),
    }.map_err(|_| Failure::InvalidQuery)?;
    match provider {
        Provider::Microsoft => {
            url.query_pairs_mut().append_pair("$select", GRAPH_FIELDS).append_pair("$top", PAGE_SIZE);
        }
        Provider::Google => {
            let name = query.replace('\\', "\\\\").replace('\'', "\\'");
            url.query_pairs_mut()
                .append_pair("q", &format!("trashed = false and name contains '{name}'"))
                .append_pair("spaces", "drive")
                .append_pair("corpora", "allDrives")
                .append_pair("includeItemsFromAllDrives", "true")
                .append_pair("supportsAllDrives", "true")
                .append_pair("fields", DRIVE_FIELDS)
                .append_pair("pageSize", PAGE_SIZE);
        }
    }
    Ok(url)
}

fn next_url(provider: Provider, previous: &Url, next: &str) -> Option<Cursor> {
    if next.len() > 8192 || !visible(next) {
        return None;
    }
    let url = match provider {
        Provider::Google => {
            let mut url = previous.clone();
            url.query_pairs_mut().clear()
                .extend_pairs(previous.query_pairs().filter(|(k, _)| k != "pageToken"))
                .append_pair("pageToken", next);
            url
        }
        Provider::Microsoft => {
            let url = Url::parse(next).ok()?;
            if url.origin() != previous.origin() || url.path() != previous.path()
                || !url.username().is_empty() || url.password().is_some() || url.fragment().is_some()
            {
                return None;
            }
            let mut keys = std::collections::HashSet::new();
            for (key, value) in url.query_pairs() {
                let key = key.to_ascii_lowercase();
                if !keys.insert(key.clone()) {
                    return None;
                }
                match key.as_str() {
                    "$select" if value == GRAPH_FIELDS => {}
                    "$top" if value == PAGE_SIZE => {}
                    "$skiptoken" if visible(&value) => {}
                    _ => return None,
                }
            }
            if !keys.contains("$skiptoken") || !keys.contains("$select") {
                return None;
            }
            url
        }
    };
    (url != *previous).then_some(Cursor(url))
}

fn item(provider: Provider, data: &Value) -> Option<Item> {
    if !data["deleted"].is_null() || !data["remoteItem"].is_null()
        || data["trashed"].as_bool().unwrap_or(false)
    {
        return None;
    }
    let id = data["id"].as_str()?;
    let name = data["name"].as_str()?;
    if id.is_empty() || id.len() > 256 || !id.bytes().all(|b| b.is_ascii_alphanumeric() || b"-_!".contains(&b))
        || !visible(name) || name.len() > 2048
    {
        return None;
    }
    let (folder, modified) = match provider {
        Provider::Google => (data["mimeType"] == "application/vnd.google-apps.folder", "modifiedTime"),
        Provider::Microsoft => (data["folder"].is_object(), "lastModifiedDateTime"),
    };
    let modified = data[modified].as_str().and_then(|s| chrono::DateTime::parse_from_rfc3339(s).ok()).map(|d| d.timestamp());
    Some(Item { id: id.to_owned(), name: name.to_owned(), folder, modified })
}

fn page(provider: Provider, url: &Url, data: Value) -> Result<Reply, Failure> {
    let (rows, continuation) = match provider {
        Provider::Microsoft => ("value", "@odata.nextLink"),
        Provider::Google => ("files", "nextPageToken"),
    };
    let rows = data[rows].as_array().ok_or(Failure::Provider)?;
    let items: Vec<_> = rows.iter().take(100).filter_map(|entry| item(provider, entry)).collect();
    let next = data[continuation].as_str().and_then(|s| next_url(provider, url, s));
    let incomplete = data["incompleteSearch"] == true || items.len() < rows.len()
        || (!data[continuation].is_null() && next.is_none());
    Ok(Reply::Page { items, next, incomplete })
}

fn google_original(mut url: Url, id: &str) -> Result<Reply, Failure> {
    let host = url.host_str().ok_or(Failure::Unavailable)?;
    let parts: Vec<_> = url.path().trim_end_matches('/').split('/').collect();
    let needs_id = match (host, parts.as_slice()) {
        ("drive.google.com", ["", "file", "d", target, "view"])
        | ("drive.google.com", ["", "drive", "folders", target])
        | ("docs.google.com", ["", "document" | "spreadsheets" | "presentation" | "drawings" | "forms", "d", target, "edit" | "view"])
            if *target == id => false,
        ("drive.google.com", ["", "open"]) => true,
        _ => return Err(Failure::Unavailable),
    };
    let mut has_id = false;
    let mut sdk = false;
    let mut key_removed = false;
    for (key, value) in url.query_pairs() {
        match key.as_ref() {
            "id" if needs_id && !has_id && value == id => has_id = true,
            "usp" if !sdk && value == "drivesdk" => sdk = true,
            k if k.eq_ignore_ascii_case("resourcekey") && !key_removed && visible(&value) => key_removed = true,
            _ => return Err(Failure::Unavailable),
        }
    }
    if needs_id && !has_id {
        return Err(Failure::Unavailable);
    }
    url.set_query(None);
    if needs_id {
        url.query_pairs_mut().append_pair("id", id);
    }
    if sdk {
        url.query_pairs_mut().append_pair("usp", "drivesdk");
    }
    Ok(Reply::Original { url, key_removed })
}

fn original(provider: Provider, id: &str, data: &Value) -> Result<Reply, Failure> {
    if data["id"] != id || !data["deleted"].is_null() || !data["remoteItem"].is_null()
        || (provider == Provider::Google && data["trashed"] != false)
    {
        return Err(Failure::Unavailable);
    }
    let key = if provider == Provider::Microsoft { "webUrl" } else { "webViewLink" };
    let raw = data[key].as_str().filter(|s| s.len() <= 8192 && visible(s) && !s.contains('\\')).ok_or(Failure::Unavailable)?;
    let url = Url::parse(raw).map_err(|_| Failure::Unavailable)?;
    if url.scheme() != "https" || url.port().is_some() || !url.username().is_empty()
        || url.password().is_some() || url.fragment().is_some()
    {
        return Err(Failure::Unavailable);
    }
    if provider == Provider::Google {
        return google_original(url, id);
    }
    let host = url.host_str().ok_or(Failure::Unavailable)?;
    let path = url.path().trim_end_matches('/');
    let valid = if host == "onedrive.live.com" {
        let mut targets = url.query_pairs().filter(|(k, _)| k.eq_ignore_ascii_case("id") || k.eq_ignore_ascii_case("resid"));
        matches!(path, "" | "/view.aspx" | "/edit.aspx" | "/redir")
            && targets.next().is_some_and(|(_, v)| v.eq_ignore_ascii_case(id))
            && targets.next().is_none()
    } else {
        let path = path.to_ascii_lowercase();
        host.strip_suffix(".sharepoint.com").is_some_and(|tenant| !tenant.is_empty() && !tenant.contains('.'))
            && path.starts_with("/personal/")
            && (path.contains("/documents/") || path.ends_with("/_layouts/15/doc.aspx"))
    };
    let safe = valid && url.query_pairs().all(|(k, _)| matches!(k.to_ascii_lowercase().as_str(),
        "id" | "resid" | "cid" | "parent" | "parid" | "ithint" | "web" | "sourcedoc" | "file" | "action" | "mobileredirect" | "d"));
    safe.then_some(Reply::Original { url, key_removed: false }).ok_or(Failure::Unavailable)
}

async fn bounded_get(http: &ProviderHttp, token: &str, url: &Url) -> Result<(u16, Value), Failure> {
    #[cfg(test)]
    if let ProviderHttp::Fake(fake) = http {
        return fake.get(token, url.as_str(), &[]).await.map_err(|_| Failure::Provider);
    }
    let _ = http;
    let mut response = oauth_http().map_err(|_| Failure::Provider)?
        .get(url.clone()).bearer_auth(token).header("Cache-Control", "no-store")
        .send().await.map_err(|_| Failure::Provider)?;
    let status = response.status().as_u16();
    if !matches!(status, 200 | 403) {
        return Ok((status, Value::Null));
    }
    let mut body = Vec::new();
    while let Some(chunk) = response.chunk().await.map_err(|_| Failure::Provider)? {
        if body.len() + chunk.len() > 512 * 1024 {
            return Err(Failure::Provider);
        }
        body.extend_from_slice(&chunk);
    }
    match serde_json::from_slice(&body) {
        Ok(data) => Ok((status, data)),
        Err(_) if status == 403 => Ok((status, Value::Null)),
        Err(_) => Err(Failure::Provider),
    }
}

/// A 403 can mean that the permission is gone, that Heron asked too often, or only that this one item
/// is closed to the owner. Only the first ends the session. A search has no item, so there it is the first
/// unless the answer says otherwise.
fn refused(data: &Value, item: bool) -> Failure {
    let error = &data["error"];
    let reasons = [&error["errors"][0]["reason"], &error["details"][0]["reason"], &error["status"], &error["code"]];
    let says = |names: &[&str]| reasons.iter().any(|r| r.as_str().is_some_and(|r| names.iter().any(|n| r.eq_ignore_ascii_case(n))));
    if says(&["rateLimitExceeded", "userRateLimitExceeded", "dailyLimitExceeded", "sharingRateLimitExceeded", "RATE_LIMIT_EXCEEDED", "activityLimitReached"]) {
        Failure::Throttled
    } else if says(&["insufficientPermissions", "insufficientScopes", "ACCESS_TOKEN_SCOPE_INSUFFICIENT", "authError", "InvalidAuthenticationToken"]) || !item {
        Failure::Permission
    } else {
        Failure::Unavailable
    }
}

impl Grant {
    pub(crate) async fn lookup(&self, http: &ProviderHttp, request: Lookup) -> Result<Reply, Failure> {
        let url = match &request {
            Lookup::Search(query) => search_url(self.provider, query)?,
            Lookup::More(cursor) => cursor.0.clone(),
            Lookup::Open(id) => {
                let mut url = match self.provider {
                    Provider::Microsoft => Url::parse(&format!("{GRAPH}/items/{id}")),
                    Provider::Google => Url::parse(&format!("{DRIVE}/{id}")),
                }.map_err(|_| Failure::Unavailable)?;
                match self.provider {
                    Provider::Microsoft => { url.query_pairs_mut().append_pair("$select", "id,webUrl,deleted,remoteItem"); }
                    Provider::Google => {
                        url.query_pairs_mut().append_pair("fields", "id,webViewLink,trashed").append_pair("supportsAllDrives", "true");
                    }
                }
                url
            }
        };
        let (status, data) = bounded_get(http, &self.access, &url).await?;
        match status {
            200 => match request {
                Lookup::Open(id) => original(self.provider, &id, &data),
                _ => page(self.provider, &url, data),
            },
            401 => Err(Failure::Expired),
            403 => Err(refused(&data, matches!(request, Lookup::Open(_)))),
            429 => Err(Failure::Throttled),
            400 | 404 | 410 if matches!(request, Lookup::More(_)) => Err(Failure::RestartSearch),
            404 | 410 if matches!(request, Lookup::Open(_)) => Err(Failure::Unavailable),
            _ => Err(Failure::Provider),
        }
    }
}

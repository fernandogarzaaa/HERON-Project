use super::{now_ts, preview, read_record, source_writes, string, AccountRef, App, DateTime, Provider, ReadSession, Record, Url, Value, GMAIL_MESSAGES};
use crate::store::Store;
use crate::util::sha256_hex;
use anyhow::{bail, ensure, Context, Result};
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};

pub(crate) const GMAIL_PROFILE: &str = "https://gmail.googleapis.com/gmail/v1/users/me/profile";
pub(crate) const GMAIL_HISTORY: &str = "https://gmail.googleapis.com/gmail/v1/users/me/history";
pub(super) const GRAPH_INBOX: &str = "https://graph.microsoft.com/v1.0/me/mailFolders/inbox";
pub(super) const PAGE_BUDGET: usize = 8;
const KEEP: usize = 25;

#[derive(Serialize, Deserialize, Clone)]
enum Cursor {
    Google { history: String },
    Microsoft { folder: String, delta: String },
}

#[derive(Serialize, Deserialize, Clone)]
enum Step {
    Start,
    Google { history: String, page: Option<String>, last: u64 },
    Microsoft { folder: String, link: Option<String> },
    Snapshot(Cursor),
}

#[derive(Clone, Serialize, Deserialize)]
enum PartialInbox {
    Google { next: String, ids: Vec<String> },
    Microsoft { next: String, records: Vec<Record> },
}

#[derive(Clone, Serialize, Deserialize)]
struct PreviewProgress {
    inbox: PartialInbox,
    pages: HashSet<String>,
}

#[derive(Serialize, Deserialize, Clone)]
pub(super) struct State {
    generation: String,
    confirmed: Option<Cursor>,
    step: Option<Step>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    partial: Option<PreviewProgress>,
    pages: usize,
    changes: usize,
    completed_at: Option<i64>,
    stalled: bool,
    retry_at: i64,
    strikes: u8,
    /// The newest previews were saved while the first reading of the inbox still goes on.
    #[serde(default)]
    newest_saved: bool,
}

impl State {
    fn fresh(generation: String) -> Self {
        Self {
            generation, confirmed: None, step: Some(Step::Start), partial: None, pages: 0, changes: 0,
            completed_at: None, stalled: false, retry_at: 0, strikes: 0, newest_saved: false,
        }
    }

    fn resume(&mut self) -> Result<()> {
        ensure!(self.retry_at <= now_ts(), "The mail provider asked Heron to wait. Try again later.");
        self.stalled = false;
        let cursor = match (&self.step, &self.partial) {
            (None, _) => {
                self.changes = 0;
                self.confirmed.clone()
            }
            (Some(Step::Snapshot(cursor)), Some(_)) => Some(cursor.clone()),
            _ => return Ok(()),
        };
        self.pages = 0;
        self.step = Some(match cursor {
            Some(Cursor::Google { history }) => Step::Google { last: history_number(&history)?, history, page: None },
            Some(Cursor::Microsoft { folder, delta }) => Step::Microsoft { folder, link: Some(delta) },
            None => Step::Start,
        });
        Ok(())
    }

    fn save(&self, session: &ReadSession<'_>) -> Result<()> {
        let _guard = session.current()?;
        session.app.store.update_checkpoint(&session.account.mail_source(), None, |_| Some(self.clone()))
    }

    fn status(&self) -> (bool, String) {
        let pages = self.pages;
        let unit = if pages == 1 { "page" } else { "pages" };
        let seen = format!("{pages} {unit} checked");
        let more = match self.step.as_ref() {
            None => {
                let at = self.completed_at.unwrap_or_default();
                let stale = now_ts().saturating_sub(at) >= crate::sources::REFRESH_SECONDS;
                let when = crate::util::fmt_ts(at);
                return if stale {
                    (false, format!("Last mail check {when}. Refresh for a current summary."))
                } else {
                    let checked = if pages == 0 { String::new() } else {
                        let records = self.changes;
                        let kind = if records == 1 { "change record" } else { "change records" };
                        format!(" {records} {kind} across {pages} {unit}.")
                    };
                    (true, format!("Mail checked {when}.{checked} Heron keeps up to 25 recent inbox previews."))
                };
            }
            Some(Step::Snapshot(_)) => "finishing the latest inbox previews",
            Some(Step::Google { page: Some(_), .. } | Step::Microsoft { link: Some(_), .. }) if pages > 0 => "at least 1 more page remains",
            _ => "total pages unknown",
        };
        let action = if self.retry_at > now_ts() {
            format!("The provider asked Heron to wait until {}.", crate::util::fmt_ts(self.retry_at))
        } else if self.stalled {
            "Refresh to resume.".into()
        } else {
            "The summary will wait.".into()
        };
        let newest = if self.newest_saved { " Your newest mail is already here." } else { "" };
        (false, format!("Mail catch-up · {seen}, {more}.{newest} {action}"))
    }
}

pub(crate) fn progress(store: &Store, account: &AccountRef) -> Option<(bool, String)> {
    match store.checkpoint::<State>(&account.mail_source()) {
        Ok(state) => state.map(|s| s.status()),
        Err(_) => Some((false, "Mail progress is unavailable. Refresh before relying on the summary.".into())),
    }
}

pub(crate) fn pending(store: &Store) -> Vec<String> {
    let Ok(sources) = store.mail_progress_sources() else {
        return vec!["Mail progress is unavailable.".into()];
    };
    sources.into_iter().filter_map(|source| {
        let account = crate::sources::account_of_source(&source)?;
        if source != account.mail_source() {
            return None;
        }
        let (ready, text) = progress(store, &account).unwrap_or_else(|| {
            (false, "Refresh to check the saved mail previews before relying on this summary.".into())
        });
        (!ready).then(|| format!("{} · {text}", account.provider.label()))
    }).collect()
}

pub(super) fn begin(app: &App, account: &AccountRef) -> Result<State> {
    let _guard = source_writes();
    let cfg = app.cfg();
    let record = read_record(&cfg, account).and_then(|record| record.filter(|r| r.connected())
        .context("This account is signed out. Sign in again to refresh it."))
        .inspect_err(|_| app.search_access.revoke(account))?;
    let generation = sha256_hex(record.epoch.as_bytes());
    if super::is_listed(&cfg, account).unwrap_or(false) {
        app.search_access.confirm(account, generation.clone());
    } else {
        app.search_access.revoke(account);
    }
    let source = account.mail_source();
    let mut state = app.store.checkpoint::<State>(&source)?.filter(|s| s.generation == generation)
        .unwrap_or_else(|| State::fresh(generation));
    state.resume()?;
    app.store.update_checkpoint(&source, None, |_| Some(state.clone()))?;
    Ok(state)
}

#[derive(Debug)]
pub(super) struct Throttled(pub Option<i64>);

impl std::fmt::Display for Throttled {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("The provider asked Heron to wait before refreshing again.")
    }
}

impl std::error::Error for Throttled {}

pub(super) fn pause(app: &App, account: &AccountRef, state: &State, error: &anyhow::Error) {
    let _guard = source_writes();
    let Ok(Some(record)) = read_record(&app.cfg(), account) else { return };
    if sha256_hex(record.epoch.as_bytes()) != state.generation {
        return;
    }
    let _ = app.store.update_checkpoint(&account.mail_source(), None, |old: Option<State>| {
        let mut saved = old.filter(|s| s.generation == state.generation)?;
        if saved.step.is_none() && !error.is::<Throttled>() {
            return None;
        }
        saved.stalled = true;
        if let Some(Throttled(seconds)) = error.downcast_ref::<Throttled>() {
            let wait = seconds.unwrap_or(60_i64 << saved.strikes.min(6)).max(1);
            saved.retry_at = now_ts().saturating_add(wait);
            saved.strikes = saved.strikes.saturating_add(1);
        } else {
            saved.partial = None;
        }
        Some(saved)
    });
}

fn history_number(id: &str) -> Result<u64> {
    ensure!(!id.is_empty() && id.len() <= 20 && id.bytes().all(|b| b.is_ascii_digit()), "The Gmail history marker is invalid.");
    id.parse().context("The Gmail history marker is invalid.")
}

fn next_page(value: &Value) -> Result<Option<String>> {
    match value {
        Value::Null => Ok(None),
        Value::String(s) if !s.is_empty() && s.len() <= 8192 && !s.chars().any(char::is_control) => Ok(Some(s.clone())),
        _ => bail!("Gmail returned an invalid continuation."),
    }
}

async fn gmail_step(session: &ReadSession<'_>, state: &mut State, history: String, page: Option<String>, last: u64) -> Result<Step> {
    let mut params = vec![("startHistoryId", history.as_str()), ("maxResults", "100"), ("fields", "history(id),nextPageToken,historyId")];
    if let Some(page) = page.as_deref() {
        params.push(("pageToken", page));
    }
    let (status, value) = session.get(GMAIL_HISTORY, &params).await?;
    if status == 404 || (status == 400 && page.is_some()) {
        *state = State::fresh(state.generation.clone());
        return Ok(Step::Start);
    }
    ensure!(
        status == 200 && value.is_object(),
        super::PageError { status, message: "Gmail history could not be refreshed" }
    );
    let mut highest = last;
    if let Some(entries) = value.get("history") {
        for entry in entries.as_array().context("Gmail returned invalid history.")? {
            let id = history_number(&string(entry, "id"))?;
            if id > highest {
                state.changes = state.changes.saturating_add(1);
                highest = id;
            }
        }
    }
    state.pages = state.pages.saturating_add(1);
    if let Some(next) = next_page(&value["nextPageToken"])? {
        ensure!(page.as_ref() != Some(&next), "Gmail repeated a page. Refresh to retry.");
        return Ok(Step::Google { history, page: Some(next), last: highest });
    }
    let history = string(&value, "historyId");
    ensure!(history_number(&history)? >= highest, "Gmail returned an older history marker.");
    Ok(Step::Snapshot(Cursor::Google { history }))
}

fn folder_component(folder: &str) -> Result<String> {
    ensure!(!folder.is_empty() && folder.len() <= 2048
        && folder.bytes().all(|c| c.is_ascii_alphanumeric() || b"-_+/=".contains(&c)), "Invalid inbox folder.");
    Ok(url::form_urlencoded::byte_serialize(folder.as_bytes()).collect())
}

fn graph_link(link: &str, folder: &str, expected: &str) -> Result<()> {
    let invalid = "Microsoft returned an invalid inbox continuation.";
    ensure!(link.len() <= 16_384 && link.starts_with("https://graph.microsoft.com/") && !link.contains(['#', '\\'])
        && !link.chars().any(|c| c.is_control() || c.is_whitespace()), "{invalid}");
    let url = Url::parse(link).map_err(|_| anyhow::anyhow!(invalid))?;
    let raw = link.split_once('?').context(invalid)?.0;
    let encoded = folder_component(folder)?;
    let same_folder = [folder, encoded.as_str()].iter().any(|id| {
        ["mailFolders", "mailfolders"].iter().any(|base| {
            let root = format!("https://graph.microsoft.com/v1.0/me/{base}");
            raw == format!("{root}/{id}/messages/delta") || raw == format!("{root}('{id}')/messages/delta")
        })
    });
    let mut query = url.query_pairs();
    let valid = query.next().is_some_and(|(key, value)| key.eq_ignore_ascii_case(expected) && !value.is_empty() && !value.chars().any(char::is_control));
    ensure!(same_folder && valid && query.next().is_none(), "{invalid}");
    Ok(())
}

async fn graph_step(session: &ReadSession<'_>, state: &mut State, folder: String, link: Option<String>) -> Result<Step> {
    let mut params = Vec::new();
    let address = if let Some(url) = link.as_ref() {
        graph_link(url, &folder, if state.pages == 0 { "$deltatoken" } else { "$skiptoken" })?;
        url.clone()
    } else {
        params.push(("$select", "id"));
        format!("https://graph.microsoft.com/v1.0/me/mailFolders/{}/messages/delta", folder_component(&folder)?)
    };
    let (status, data) = session.get(&address, &params).await?;
    if link.is_some() && (status == 410 || (matches!(status, 400 | 404) && data["expired"] == true)) {
        *state = State::fresh(state.generation.clone());
        return Ok(Step::Start);
    }
    ensure!(
        status == 200,
        super::PageError { status, message: "Microsoft inbox history could not be refreshed" }
    );
    let entries = data["value"].as_array().context("Missing Microsoft inbox history page.")?;
    ensure!(entries.iter().all(|v| v["id"].as_str().is_some_and(|id| !id.is_empty())), "Invalid Microsoft inbox history page.");
    let step = match (data.get("@odata.nextLink"), data.get("@odata.deltaLink")) {
        (Some(Value::String(next)), None) => {
            graph_link(next, &folder, "$skiptoken")?;
            ensure!(next != &address, "Microsoft repeated a page. Refresh to retry.");
            Step::Microsoft { folder, link: Some(next.clone()) }
        }
        (None, Some(Value::String(delta))) => {
            graph_link(delta, &folder, "$deltatoken")?;
            Step::Snapshot(Cursor::Microsoft { folder, delta: delta.clone() })
        }
        _ => bail!("Microsoft did not confirm the inbox page."),
    };
    state.pages = state.pages.saturating_add(1);
    state.changes = state.changes.saturating_add(entries.len());
    Ok(step)
}

async fn start(session: &ReadSession<'_>) -> Result<Step> {
    match session.account.provider {
        Provider::Google => {
            let profile = session.page(GMAIL_PROFILE, &[("fields", "historyId")]).await?;
            let history = string(&profile, "historyId");
            history_number(&history)?;
            Ok(Step::Snapshot(Cursor::Google { history }))
        }
        Provider::Microsoft => {
            let inbox = session.page(GRAPH_INBOX, &[("$select", "id")]).await?;
            let folder = string(&inbox, "id");
            folder_component(&folder)?;
            Ok(Step::Microsoft { folder, link: None })
        }
    }
}

pub(super) async fn read(session: &ReadSession<'_>, state: &mut State) -> Result<Option<Vec<Record>>> {
    ensure!(session.generation() == state.generation, "The account changed before mail could refresh.");
    let mut pages = 0;
    let mut seen = HashSet::new();
    loop {
        let step = state.step.clone().context("Missing mail refresh step.")?;
        if pages == PAGE_BUDGET && !matches!(&step, Step::Snapshot(_)) {
            // The first reading of a large inbox takes many rounds. Its newest mail doesn't wait for that.
            if state.confirmed.is_none() && matches!(&step, Step::Microsoft { .. }) {
                let newest = microsoft_previews(session, state).await?;
                state.partial = None;
                state.newest_saved = newest.is_some();
                return Ok(newest);
            }
            return Ok(None);
        }
        let id = sha256_hex(&serde_json::to_vec(&step)?);
        ensure!(seen.insert(id), "The provider repeated a mail page.");
        let previous_changes = state.changes;
        let next = match step {
            Step::Start => start(session).await?,
            Step::Google { history, page, last } => {
                pages += 1;
                gmail_step(session, state, history, page, last).await?
            }
            Step::Microsoft { folder, link } => {
                pages += 1;
                graph_step(session, state, folder, link).await?
            }
            Step::Snapshot(cursor) => {
                let full = state.confirmed.is_none();
                let email = if !full && state.changes == 0 {
                    None
                } else {
                    let records = match session.account.provider {
                        Provider::Google => google_previews(session, state, full).await?,
                        Provider::Microsoft => microsoft_previews(session, state).await?,
                    };
                    if records.is_none() {
                        state.save(session)?;
                        return Ok(None);
                    }
                    records
                };
                state.confirmed = Some(cursor);
                state.completed_at = Some(now_ts());
                state.step = None;
                state.retry_at = 0;
                state.strikes = 0;
                state.newest_saved = false;
                return Ok(email);
            }
        };
        if state.changes != previous_changes {
            state.partial = None;
        }
        state.step = Some(next);
        state.save(session)?;
    }
}

pub(super) fn commit(session: &ReadSession<'_>, state: &State, rows: Option<&[(String, String, String, i64)]>) -> Result<()> {
    if state.step.is_none() || rows.is_some() {
        session.app.store.update_checkpoint(&session.account.mail_source(), rows, |_| Some(state.clone()))?;
    }
    Ok(())
}

fn follow_preview(pages: &mut HashSet<String>, next: &str) -> Result<()> {
    ensure!(pages.len() < 1024, "Too many inbox pages. Refresh to try again.");
    ensure!(pages.insert(sha256_hex(next.as_bytes())), "The provider repeated an inbox preview page.");
    Ok(())
}

async fn google_preview_ids(session: &ReadSession<'_>, state: &mut State) -> Result<Option<Vec<String>>> {
    let (mut page, mut ids, mut pages) = match state.partial.take() {
        Some(PreviewProgress { inbox: PartialInbox::Google { next, ids }, pages }) => {
            let page = next_page(&Value::String(next))?;
            (page, ids, pages)
        }
        None => (None, Vec::new(), HashSet::new()),
        _ => bail!("The saved inbox belongs to another provider."),
    };
    let mut seen: HashSet<_> = ids.iter().cloned().collect();
    for _ in 0..PAGE_BUDGET {
        let mut params = vec![("maxResults", "25"), ("labelIds", "INBOX"), ("fields", "messages(id),resultSizeEstimate,nextPageToken")];
        if let Some(token) = page.as_deref() {
            params.push(("pageToken", token));
        }
        let list = session.page(GMAIL_MESSAGES, &params).await?;
        if let Some(messages) = list["messages"].as_array() {
            for item in messages {
                let id = string(item, "id");
                ensure!(!id.is_empty() && id.len() <= 256 && id.bytes().all(|c| c.is_ascii_alphanumeric()), "Invalid Gmail message id.");
                if seen.insert(id.clone()) {
                    ids.push(id);
                    if ids.len() == KEEP {
                        return Ok(Some(ids));
                    }
                }
            }
        } else {
            ensure!(list.get("messages").is_none() && list["resultSizeEstimate"].as_u64() == Some(0), "Missing Gmail inbox page.");
        }
        let Some(next) = next_page(&list["nextPageToken"])? else { return Ok(Some(ids)) };
        follow_preview(&mut pages, &next)?;
        page = Some(next);
    }
    let next = page.context("Missing Gmail continuation.")?;
    state.partial = Some(PreviewProgress { inbox: PartialInbox::Google { next, ids }, pages });
    Ok(None)
}

async fn google_previews(session: &ReadSession<'_>, state: &mut State, full: bool) -> Result<Option<Vec<Record>>> {
    let Some(ids) = google_preview_ids(session, state).await? else { return Ok(None) };
    let mut cache = HashMap::new();
    if !full {
        for item in session.app.store.knowledge_of(&session.account.mail_source(), false, KEEP)? {
            cache.insert(item.reference.clone(), item);
        }
    }
    let mut records = Vec::new();
    for id in ids {
        if let Some(old) = cache.remove(&id) {
            records.push(Record { id, title: old.title, body: old.body, timestamp: old.ts });
            continue;
        }
        let params = [("format", "metadata"), ("metadataHeaders", "From"), ("metadataHeaders", "Subject")];
        let (status, msg) = session.get(&format!("{GMAIL_MESSAGES}/{id}"), &params).await?;
        if status == 404 {
            continue;
        }
        ensure!(
            status == 200 && msg["id"].as_str().is_none_or(|actual| actual == id),
            super::PageError { status, message: "Gmail preview could not be refreshed" }
        );
        let header = |name: &str| {
            msg["payload"]["headers"].as_array().into_iter().flatten()
                .find(|v| v["name"].as_str().is_some_and(|n| n.eq_ignore_ascii_case(name)))
                .and_then(|v| v["value"].as_str()).unwrap_or_default()
        };
        let timestamp = msg["internalDate"].as_str().and_then(|v| v.parse::<i64>().ok()).context("Missing Gmail message date.")? / 1000;
        records.push(Record {
            id, timestamp, title: preview(header("Subject"), 250),
            body: format!("From: {}\nPreview: {}", preview(header("From"), 300), preview(msg["snippet"].as_str().unwrap_or_default(), 700)),
        });
    }
    Ok(Some(records))
}

const GRAPH_PREVIEW_PARAMS: [(&str, &str); 3] = [
    ("$top", "25"), ("$select", "id,subject,from,receivedDateTime,bodyPreview"), ("$orderby", "receivedDateTime desc"),
];

fn graph_preview_link(link: &str) -> Result<()> {
    let invalid = "Microsoft returned an invalid inbox preview continuation.";
    ensure!(link.len() <= 16_384 && !link.contains(['#', '\\']) && !link.chars().any(|c| c.is_control() || c.is_whitespace()), "{invalid}");
    let path = link.split_once('?').context(invalid)?.0;
    ensure!(path.eq_ignore_ascii_case(&format!("{GRAPH_INBOX}/messages"))
        || path.eq_ignore_ascii_case("https://graph.microsoft.com/v1.0/me/mailfolders('inbox')/messages"), "{invalid}");
    let url = Url::parse(link).map_err(|_| anyhow::anyhow!(invalid))?;
    let mut keys = HashSet::new();
    for (key, value) in url.query_pairs() {
        let key = key.to_ascii_lowercase();
        let valid = match key.as_str() {
            "$skip" => !value.is_empty() && value.bytes().all(|c| c.is_ascii_digit()),
            "$skiptoken" => !value.is_empty() && !value.chars().any(char::is_control),
            _ => GRAPH_PREVIEW_PARAMS.iter().any(|&(k, v)| k == key.as_str() && v == value.as_ref()),
        };
        ensure!(valid && keys.insert(key), "{invalid}");
    }
    ensure!(GRAPH_PREVIEW_PARAMS.iter().all(|&(k, _)| keys.contains(k))
        && (keys.contains("$skip") != keys.contains("$skiptoken")), "{invalid}");
    Ok(())
}

async fn microsoft_previews(session: &ReadSession<'_>, state: &mut State) -> Result<Option<Vec<Record>>> {
    let (mut link, mut records, mut pages) = match state.partial.take() {
        Some(PreviewProgress { inbox: PartialInbox::Microsoft { next, records }, pages }) => {
            graph_preview_link(&next)?;
            (Some(next), records, pages)
        }
        None => (None, Vec::new(), HashSet::new()),
        _ => bail!("The saved inbox belongs to another provider."),
    };
    let mut seen: HashSet<_> = records.iter().map(|r| r.id.clone()).collect();
    for _ in 0..PAGE_BUDGET {
        let list = match link.as_deref() {
            Some(next) => session.page(next, &[]).await?,
            None => session.page(&format!("{GRAPH_INBOX}/messages"), &GRAPH_PREVIEW_PARAMS).await?,
        };
        for item in list["value"].as_array().context("Missing Microsoft inbox page.")? {
            let id = string(item, "id");
            ensure!(!id.is_empty() && id.len() <= 4096, "Invalid Microsoft message id.");
            if !seen.insert(id.clone()) {
                continue;
            }
            let timestamp = DateTime::parse_from_rfc3339(&string(item, "receivedDateTime")).context("Invalid Microsoft message date.")?.timestamp();
            records.push(Record {
                id, timestamp, title: preview(&string(item, "subject"), 250),
                body: format!("From: {}\nPreview: {}", preview(item["from"]["emailAddress"]["address"].as_str().unwrap_or_default(), 300), preview(&string(item, "bodyPreview"), 700)),
            });
            if records.len() == KEEP {
                return Ok(Some(records));
            }
        }
        if list["@odata.nextLink"].is_null() {
            return Ok(Some(records));
        }
        let next = list["@odata.nextLink"].as_str().context("Invalid Microsoft inbox preview page.")?;
        graph_preview_link(next)?;
        follow_preview(&mut pages, next)?;
        link = Some(next.to_owned());
    }
    let next = link.context("Missing Microsoft continuation.")?;
    state.partial = Some(PreviewProgress { inbox: PartialInbox::Microsoft { next, records }, pages });
    Ok(None)
}

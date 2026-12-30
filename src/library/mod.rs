pub(crate) mod evidence;
mod files;
mod index;
pub(crate) mod phrase;
mod search;
mod sources;

use crate::{
    app::App,
    config::Config,
    util::{now_ts, sha256_hex},
};
use anyhow::{ensure, Result};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::sync::Arc;

#[derive(Serialize, Deserialize, PartialEq, Clone, Copy)]
#[serde(rename_all = "snake_case")]
enum State {
    Off,
    Scanning,
    Complete,
    Stopped,
    Partial,
    Paused,
    Failed,
}

#[derive(Serialize, Deserialize)]
struct Progress {
    state: State,
    started_at: Option<i64>,
    finished_at: Option<i64>,
    files: usize,
    folders: usize,
    content: usize,
    unreadable: usize,
    omitted: usize,
    cloud_only: usize,
    roots: usize,
    message: Option<String>,
}

impl Progress {
    fn off() -> Self {
        Self {
            state: State::Off,
            started_at: None,
            finished_at: None,
            files: 0,
            folders: 0,
            content: 0,
            unreadable: 0,
            omitted: 0,
            cloud_only: 0,
            roots: 0,
            message: None,
        }
    }

    fn starting() -> Self {
        Self {
            state: State::Scanning,
            started_at: Some(now_ts()),
            ..Self::off()
        }
    }

    fn finish(&mut self, state: State) {
        self.state = state;
        self.finished_at = Some(now_ts());
        self.message = match state {
            State::Stopped => Some("You stopped the scan. You can search what it found so far."),
            State::Paused => Some("The scan can resume when you resume background work."),
            State::Failed => Some("The scan failed. Check available storage and try again."),
            State::Partial if self.roots == 0 => Some("No local Mac folders were available to scan."),
            State::Partial => Some("Some locations could not be read. Check file permissions or reconnect the drive and scan again."),
            _ => None,
        }
        .map(str::to_owned);
    }
}

#[derive(Deserialize)]
#[serde(tag = "action", rename_all = "snake_case", deny_unknown_fields)]
pub(crate) enum Action {
    Enable { consent: bool },
    Disable {},
    Refresh {},
    Stop {},
}

#[derive(Deserialize, Clone, Copy, Default, PartialEq)]
#[serde(rename_all = "snake_case")]
enum Source {
    #[default]
    All,
    Mac,
    Documents,
    Email,
    Calendar,
    History,
    Chats,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Query {
    query: String,
    #[serde(default)]
    source: Source,
    limit: Option<usize>,
    scope_revision: Option<String>,
}

impl Query {
    pub(crate) fn valid(&self) -> bool {
        (1..=40).contains(&self.limit.unwrap_or(20))
            && valid_text(self.query.trim())
            && self
                .scope_revision
                .as_deref()
                .is_none_or(|r| r.len() == 64 && r.bytes().all(|c| c.is_ascii_hexdigit()))
    }
}

fn valid_text(text: &str) -> bool {
    text.chars().any(char::is_alphanumeric) && text.chars().count() <= 256 && !text.chars().any(char::is_control)
}

#[derive(Serialize)]
struct Hit {
    #[serde(skip_serializing_if = "Option::is_none")]
    session_ref: Option<String>,
    kind: &'static str,
    title: String,
    location: String,
    excerpt: String,
    updated_at: Option<i64>,
}

#[derive(Default, Serialize)]
struct Page {
    matches: Vec<Hit>,
    limited: bool,
    mac_scan_in_progress: bool,
    issues: Vec<String>,
    #[serde(skip)]
    off: bool,
}

impl Page {
    fn off(reason: impl Into<String>) -> Self {
        Self {
            off: true,
            issues: vec![reason.into()],
            ..Self::default()
        }
    }
}

fn scope_revision(app: &App, cfg: &Config, scan: &index::Scan) -> Result<String> {
    let access = sources::access_identity(app, cfg)?;
    let identity = (
        &scan.generation,
        &cfg.sources.folders,
        cfg.inherit.enabled,
        cfg.inherit.days,
        access,
    );
    Ok(sha256_hex(&serde_json::to_vec(&identity)?))
}

pub(crate) fn status(app: &App) -> Result<Value> {
    let cfg = app.cfg();
    let grant = index::read(&cfg.home)?;
    let page = match grant {
        Some((db, scan)) => {
            let revision = scope_revision(app, &cfg, &scan)?;
            let mut page = json!(scan.progress);
            page["enabled"] = json!(true);
            page["sources"] = json!(sources::status(app, &cfg));
            ensure!(
                index::still_enabled(&db, &scan.generation)? && revision == scope_revision(app, &cfg, &scan)?,
                "Search access changed."
            );
            page["background_paused"] = json!(app.paused());
            page["scope_revision"] = json!(revision);
            page
        }
        None => {
            let mut page = json!(Progress::off());
            page["enabled"] = json!(false);
            page["sources"] = json!(sources::status(app, &cfg));
            page
        }
    };
    ensure!(Arc::ptr_eq(&app.cfg(), &cfg), "Settings changed.");
    Ok(page)
}

pub(crate) fn change(app: &Arc<App>, action: Action) -> Result<()> {
    let cfg = app.cfg();
    match action {
        Action::Enable { consent: false } => anyhow::bail!("Review the search scope before turning it on."),
        Action::Refresh {} if app.paused() && index::read(&cfg.home)?.is_some() => {}
        Action::Enable { consent: true } | Action::Refresh {} => {
            ensure!(
                cfg!(target_os = "macos") || crate::test_isolation::isolation_enabled(),
                "Search this Mac is available on macOS."
            );
            if let Some(scan) = index::begin(&cfg.home, matches!(action, Action::Enable { .. }), false)? {
                let app = app.clone();
                tokio::task::spawn_blocking(move || {
                    let _ = index::run(&app, scan);
                });
            }
        }
        Action::Stop {} => index::cancel(&cfg.home, false)?,
        Action::Disable {} => index::cancel(&cfg.home, true)?,
    }
    Ok(())
}

pub(crate) fn refresh_due(app: &Arc<App>) {
    let home = app.cfg().home.clone();
    if !home.join("mac-search.db").is_file() {
        return;
    }
    let app = app.clone();
    tokio::task::spawn_blocking(move || {
        if !matches!(index::read(&home),Ok(Some((_,s))) if s.progress.due()) || app.paused() || !app.holds_background_work() {
            return;
        }
        if let Ok(Some(scan)) = index::begin(&home, false, true) {
            let _ = index::run(&app, scan);
        }
    });
}

tokio::task_local! {
    static DESKTOP: Option<(String,Arc<App>)>;
    static SEARCH_OWNER: std::sync::Weak<()>;
}

pub(crate) fn cancelled() -> bool {
    SEARCH_OWNER.try_with(|owner| owner.strong_count() == 0).unwrap_or(false)
}

pub(crate) async fn lookup<T: Send + 'static>(work: impl FnOnce() -> Result<T> + Send + 'static) -> Result<T> {
    static SLOTS: tokio::sync::Semaphore = tokio::sync::Semaphore::const_new(2);
    let slot = SLOTS.acquire().await?;
    let request = Arc::new(());
    let owner = Arc::downgrade(&request);
    let result = tokio::task::spawn_blocking(move || {
        let _slot = slot;
        SEARCH_OWNER.sync_scope(owner, || {
            ensure!(!cancelled(), "Search cancelled.");
            work()
        })
    })
    .await?;
    drop(request);
    result
}

#[derive(PartialEq, Clone, Copy)]
enum Audience {
    Local,
    Chat,
    SavedAccounts,
}

impl Audience {
    fn permits(self, source: Source) -> bool {
        match self {
            Self::Local => true,
            Self::Chat => !matches!(source, Source::Documents | Source::Chats),
            Self::SavedAccounts => matches!(source, Source::Email | Source::Calendar),
        }
    }
}

fn authorized(app: &App, query: Query, audience: Audience) -> Result<Option<(Page, String)>> {
    let cfg = app.cfg();
    let Some((db, scan)) = index::read(&cfg.home)? else {
        return Ok(None);
    };
    let revision = scope_revision(app, &cfg, &scan)?;
    if query.scope_revision.as_ref().is_some_and(|expected| expected != &revision) {
        return Ok(None);
    }
    let page = search::across(app, &cfg, &db, &scan, query, audience)?;
    ensure!(
        !cancelled()
            && index::still_enabled(&db, &scan.generation)?
            && Arc::ptr_eq(&app.cfg(), &cfg)
            && revision == scope_revision(app, &cfg, &scan)?,
        "Search access changed."
    );
    Ok(Some((page, revision)))
}

pub(crate) fn find(app: &App, query: Query) -> Result<Option<Value>> {
    let Some((page, revision)) = authorized(app, query, Audience::Local)? else {
        return Ok(None);
    };
    let mut value = json!(page);
    value["scope_revision"] = json!(revision);
    Ok(Some(value))
}

pub(crate) async fn chat_turn<T>(desktop: Option<(String, Arc<App>)>, turn: impl std::future::Future<Output = T>) -> T {
    DESKTOP.scope(desktop, turn).await
}

fn desktop_chat(ctx: &crate::tools::ToolCtx) -> Option<(Arc<App>, Audience)> {
    if ctx.from_phone {
        return None;
    }
    let app = DESKTOP
        .try_with(|scope| scope.as_ref().filter(|(id, _)| id == &ctx.session_id).map(|(_, app)| app.clone()))
        .ok()??;
    if app.cfg().home != ctx.cfg.home || app.store.session_origin(&ctx.session_id).as_deref() != Some("user") {
        return None;
    }
    let audience = if ctx.tainted.load(std::sync::atomic::Ordering::SeqCst) {
        Audience::SavedAccounts
    } else {
        Audience::Chat
    };
    Some((app, audience))
}

pub(crate) async fn extra(ctx: &crate::tools::ToolCtx, text: &str, source: Option<&str>, limit: usize) -> Result<Option<String>> {
    let kind = match source {
        None => Source::All,
        Some("mac") => Source::Mac,
        Some("history") => Source::History,
        Some("email") => Source::Email,
        Some("calendar") => Source::Calendar,
        _ => return Ok(None),
    };
    let Some((app, audience)) = desktop_chat(ctx) else { return Ok(None) };
    if kind != Source::All && !audience.permits(kind) {
        return Ok(None);
    }
    let query = Query {
        query: text.to_owned(),
        source: kind,
        limit: Some(limit),
        scope_revision: None,
    };
    let found = lookup(move || {
        let Some((page, _)) = authorized(&app, query, audience)? else {
            return Ok(None);
        };
        Ok(Some(search::for_chat(page)))
    })
    .await
    .map_err(|_| anyhow::anyhow!("Mac search could not finish. Check access in Connections and try again."))?;
    ensure!(
        found.is_none() || desktop_chat(ctx).is_some_and(|(_, current)| current == audience),
        "This conversation can no longer use Mac search."
    );
    Ok(found)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn mac_library_losing_the_request_stops_followup_work_and_releases_the_slot() {
        let (started, start) = tokio::sync::oneshot::channel();
        let (unblock, wait) = std::sync::mpsc::channel();
        let (checked, check) = tokio::sync::oneshot::channel();
        let job = tokio::spawn(lookup(move || {
            started.send(cancelled()).unwrap();
            wait.recv_timeout(std::time::Duration::from_secs(10)).unwrap();
            checked.send(cancelled()).unwrap();
            Ok(())
        }));
        assert!(!start.await.unwrap());
        job.abort();
        assert!(job.await.unwrap_err().is_cancelled());
        unblock.send(()).unwrap();
        assert!(check.await.unwrap());
        assert!(!lookup(|| Ok(cancelled())).await.unwrap());
    }
}

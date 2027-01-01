#[cfg(test)]
mod tests;

use super::{evidence, Hit, Page, Source};
use crate::{
    app::App,
    config::Config,
    my_files::Index,
    sources::{self, base_of},
    util::clean_preview,
};
use anyhow::Result;
use serde::Serialize;
use std::collections::{BTreeMap, BTreeSet, HashSet};

const NO_FOLDERS: &str = "Choose folders in Connections under Your files to search them.";

fn check_active() -> Result<()> {
    anyhow::ensure!(!super::cancelled(), "Search cancelled.");
    Ok(())
}

#[derive(Serialize)]
pub(super) struct Status {
    id: String,
    name: String,
    status: &'static str,
    count: Option<usize>,
    updated_at: Option<i64>,
    detail: String,
}

impl Status {
    fn new(id: &str, name: &str, status: &'static str, count: Option<usize>, detail: impl Into<String>) -> Self {
        Self {
            id: id.into(),
            name: name.into(),
            status,
            count,
            updated_at: None,
            detail: detail.into(),
        }
    }
}

fn family(kind: Source) -> (&'static str, &'static str, &'static [&'static str]) {
    match kind {
        Source::Email => ("email", "Email", sources::EMAIL_BASES),
        Source::Calendar => ("calendar", "Calendars", sources::CALENDAR_BASES),
        _ => unreachable!(),
    }
}

struct SavedSources {
    grants: BTreeMap<String, evidence::Grant>,
    counts: Vec<(String, usize)>,
}

impl SavedSources {
    fn read(app: &App, cfg: &Config) -> Result<Self> {
        Ok(Self {
            grants: evidence::grants(app, cfg)?,
            counts: app.store.knowledge_sources()?,
        })
    }

    fn status(&self, app: &App, cfg: &Config, kind: Source) -> Result<Status> {
        let (id, title, bases) = family(kind);
        let belongs = |source: &str| bases.contains(&base_of(source));
        let enabled = self.grants.keys().any(|source| belongs(source));
        let configured = if kind == Source::Email {
            cfg.sources.email.is_some()
        } else {
            !cfg.sources.calendars.is_empty()
        };
        let mut excluded = configured && !self.grants.contains_key(id);
        let mut older = false;
        let mut count = 0;
        for (source, total) in &self.counts {
            check_active()?;
            if !belongs(source) {
                continue;
            }
            let Some(grant) = self.grants.get(source) else {
                excluded = true;
                continue;
            };
            let visible = match &grant.references {
                Some(references) => app.store.count_references(source, references)?,
                None => *total,
            };
            count += visible;
            older |= visible < *total;
        }
        let mut pending_mail = false;
        if kind == Source::Email {
            for source in self.grants.keys().filter(|source| belongs(source)) {
                let Some(account) = sources::account_of_source(source) else { continue };
                check_active()?;
                pending_mail = match crate::oauth::mail_sync::progress(&app.store, &account) {
                    Some((current, _)) => !current,
                    None => self.counts.iter().any(|(saved, _)| saved == source),
                };
                if pending_mail {
                    break;
                }
            }
        }
        let failed = crate::sources_health::problems(&app.store)
            .iter()
            .any(|(name, _, _)| *name == id || matches!(*name, "microsoft" | "google"));
        let (status, detail) = if excluded || failed || pending_mail || older {
            let detail = if excluded {
                "Some saved items are excluded until their connection is verified. Refresh in Connections."
            } else if failed {
                "Sync is incomplete. Check Connections for details."
            } else if pending_mail {
                "Saved inbox previews may be out of date. Refresh email in Connections."
            } else {
                "Only items in the latest verified sync are searchable. Older saved items are excluded."
            };
            (if enabled { "partial" } else { "unavailable" }, detail)
        } else if !enabled && kind == Source::Email {
            ("off", "Email is off. Connect a mail account in Connections.")
        } else if !enabled {
            ("off", "Calendars are off. Add a calendar in Connections.")
        } else if count == 0 {
            (
                "ready",
                "No items are saved here yet. Refresh in Connections to check for new items.",
            )
        } else if kind == Source::Email {
            (
                "indexed",
                "Only messages already synced to this Mac. Older mail and other folders may be missing.",
            )
        } else {
            (
                "indexed",
                "Only events already synced to this Mac. Dates outside the sync window may be missing.",
            )
        };
        Ok(Status::new(id, title, status, Some(count), detail))
    }
}

#[derive(Default)]
struct ApprovedLookups {
    pins: BTreeMap<String, String>,
    tools: BTreeSet<String>,
}

fn apps(owner: &App) -> Result<(Vec<Status>, ApprovedLookups)> {
    let mut result = Vec::new();
    let mut approved = ApprovedLookups::default();
    let Some(hub) = owner.tools.apps() else {
        return Ok((result, approved));
    };
    let mut seen = HashSet::new();
    for app in hub.list()? {
        anyhow::ensure!(seen.insert(app.id.clone()), "An app identity was listed twice.");
        let mut lookups = app
            .tools
            .iter()
            .filter(|tool| app.looks_only(tool) && owner.policy.tool_setting(&tool.full_name) != "never")
            .peekable();
        let (status, detail) = if !app.enabled {
            ("off", "This app is off.")
        } else if hub.is_signed_out(&app.id) {
            ("needs_sign_in", "Reconnect this app before looking anything up.")
        } else if hub.changed(&app.id).is_some() || app.pin.len() != 64 || !app.pin.bytes().all(|b| b.is_ascii_hexdigit()) {
            ("unavailable", "Review this app’s changes in Connections first.")
        } else if app.lookups && app.may_offer_lookups() && lookups.peek().is_some() {
            approved.pins.insert(app.id.clone(), app.pin.clone());
            approved.tools.extend(lookups.map(|tool| tool.full_name.clone()));
            (
                "on_request",
                "Local search sends nothing to this app. You can review a separate question in chat.",
            )
        } else {
            ("unavailable", "No approved read-only lookup here. Review this app in Connections.")
        };
        result.push(Status::new(
            &format!("app:{}", app.id),
            &clean_preview(&app.name, 80),
            status,
            None,
            detail,
        ));
    }
    Ok((result, approved))
}

pub(super) fn access_identity(app: &App, cfg: &Config) -> Result<serde_json::Value> {
    let accounts: BTreeMap<_, _> = evidence::grants(app, cfg)?
        .into_iter()
        .map(|(key, grant)| (key, grant.revision))
        .collect();
    let approved = apps(app).ok().map(|(_, access)| access);
    Ok(serde_json::json!({
        "accounts": accounts,
        "apps": approved.as_ref().map(|access| &access.pins),
        "lookup_tools": approved.as_ref().map(|access| &access.tools)
    }))
}

fn documents(cfg: &Config) -> Result<Status> {
    let id = "documents";
    let title = "Selected folders";
    if cfg.sources.folders.is_empty() {
        return Ok(Status::new(id, title, "off", None, NO_FOLDERS));
    }
    let Some(index) = Index::for_search(&cfg.home)? else {
        return Ok(Status::new(
            id,
            title,
            "unavailable",
            None,
            "The folder index is not available yet.",
        ));
    };
    let coverage = selected_coverage(&index, &cfg.sources.folders)?;
    Ok(Status::new(
        id,
        title,
        if coverage.issue.is_some() { "partial" } else { "indexed" },
        Some(coverage.files),
        coverage.issue.unwrap_or("Your existing folder choices stay separate from Search this Mac."),
    ))
}

struct SelectedCoverage {
    available: Vec<String>,
    files: usize,
    issue: Option<&'static str>,
}

fn selected_coverage(index: &Index, folders: &[String]) -> Result<SelectedCoverage> {
    let mut available = Vec::new();
    let mut files = 0;
    let mut incomplete = false;
    let mut omitted = false;
    for folder in folders {
        check_active()?;
        if !crate::my_files::sync::folder_found(Some(index), std::path::Path::new(folder))? {
            continue;
        }
        available.push(folder.clone());
        let counts = index.counts(folder)?;
        files += counts.files;
        incomplete |= counts.incomplete;
        omitted |= counts.left_out > 0;
    }
    let issue = if available.len() < folders.len() {
        Some("A selected folder is unavailable. Only accessible folders are counted and searched. Check Your files.")
    } else if incomplete {
        Some("A selected folder scan is incomplete. Check its progress in Your files.")
    } else if omitted {
        Some("Some selected files were left out. See Your files for details.")
    } else {
        None
    };
    Ok(SelectedCoverage {
        available,
        files: files.try_into()?,
        issue,
    })
}

pub(super) fn status(app: &App, cfg: &Config) -> Vec<Status> {
    let sources = SavedSources::read(app, cfg).ok();
    let saved = |kind| {
        sources
            .as_ref()
            .and_then(|data| data.status(app, cfg, kind).ok())
            .unwrap_or_else(|| {
                let (id, title, _) = family(kind);
                Status::new(id, title, "unavailable", None, "Could not read the local index.")
            })
    };
    let history = if cfg.inherit.enabled {
        Status::new(
            "history",
            "AI sessions",
            "ready",
            None,
            format!(
                "Search checks up to {} recent sessions per source from the last {} days. It looks at visible messages, titles, tools and project names. Internal summaries are excluded.",
                crate::inherit::MAX_FILES, cfg.inherit.days
            ),
        )
    } else {
        Status::new("history", "AI sessions", "off", None, "Review AI sessions before including them.")
    };
    let mut result = vec![
        saved(Source::Email),
        saved(Source::Calendar),
        documents(cfg).unwrap_or_else(|_| {
            Status::new(
                "documents",
                "Selected folders",
                "unavailable",
                None,
                "Could not check selected folders.",
            )
        }),
        history,
        Status::new(
            "chats",
            "Chats",
            "ready",
            None,
            "Searches visible saved conversation summaries. Some chats have no summary.",
        ),
    ];
    match apps(app) {
        Ok((connections, _)) => result.extend(connections),
        Err(_) => result.push(Status::new(
            "apps",
            "Connected apps",
            "unavailable",
            None,
            "Could not check apps on this Mac.",
        )),
    }
    result
}

fn synced(app: &App, cfg: &Config, kind: Source, expr: &str, limit: usize) -> Result<Page> {
    let (id, name, bases) = family(kind);
    let mut result = Page::default();
    let saved = SavedSources::read(app, cfg)?;
    let info = saved.status(app, cfg, kind)?;
    if info.status == "off" {
        return Ok(Page::off(info.detail));
    }
    if matches!(info.status, "partial" | "unavailable") {
        result.issues.push(format!("{name} may be incomplete. {}", info.detail));
        result.limited = true;
    }
    for (source, _) in &saved.counts {
        check_active()?;
        if !bases.contains(&base_of(source)) {
            continue;
        }
        let Some(grant) = saved.grants.get(source) else {
            continue;
        };
        let rows = app.store.search_excerpts(expr, source, grant.references.as_deref(), limit + 1)?;
        let base = base_of(source);
        let service = match base {
            "mail_local" => "Mac Mail",
            "calendar_local" => "Mac Calendar",
            "google_email" | "google_calendar" => "Google",
            "microsoft_email" | "microsoft_calendar" => "Microsoft",
            _ => name,
        };
        let accounts = saved.grants.keys().filter(|key| base_of(key) == base);
        let location = if accounts.clone().nth(1).is_some() {
            let number = accounts.take_while(|key| *key < source).count() + 1;
            format!("{service} · Account {number}")
        } else {
            service.to_owned()
        };
        for row in rows {
            check_active()?;
            result.matches.push(Hit {
                session_ref: None,
                kind: id,
                title: clean_preview(&row.title, 180),
                location: location.clone(),
                excerpt: clean_preview(&row.body, 400),
                updated_at: Some(row.ts),
            });
        }
    }
    result.matches.sort_by_key(|item| std::cmp::Reverse(item.updated_at));
    Ok(result)
}

pub(super) fn search(app: &App, cfg: &Config, kind: Source, text: &str, expr: &str, limit: usize) -> Result<Page> {
    check_active()?;
    let mut page = Page::default();
    match kind {
        Source::Email | Source::Calendar => return synced(app, cfg, kind, expr, limit),
        Source::Chats => {
            let rows = crate::session_search::search(&app.store, text, limit + 1)?;
            page.limited = rows.len() > limit;
            for row in rows.into_iter().take(limit) {
                page.matches.push(Hit {
                    session_ref: None,
                    kind: "chat",
                    title: clean_preview(&row.title, 180),
                    location: "Saved chat summary".into(),
                    excerpt: clean_preview(&row.summary, 400),
                    updated_at: None,
                });
            }
        }
        Source::Documents => {
            if !cfg.sources.folders.is_empty() {
                let Some(index) = Index::for_search(&cfg.home)? else {
                    page.issues.push("The selected folder index is not available yet.".into());
                    page.limited = true;
                    return Ok(page);
                };
                let coverage = selected_coverage(&index, &cfg.sources.folders)?;
                if let Some(issue) = coverage.issue {
                    page.issues.push(issue.into());
                    page.limited = true;
                }
                let mut paths = HashSet::new();
                let mut stale = false;
                let words = super::phrase::words(text);
                let required = words.iter().map(|word| super::phrase::literal(word)).collect::<Result<Vec<_>, _>>()?;
                let found = index.search_words_if(&words, Some(&coverage.available), limit + 1, |row| {
                    check_active()?;
                    if paths.contains(&row.path) || !required.iter().all(|word| {
                        word.is_match(&row.path) || word.is_match(&row.heading) || word.is_match(&row.text)
                    }) {
                        return Ok(false);
                    }
                    if !crate::my_files::sync::available(cfg, &index, row) {
                        stale = true;
                        return Ok(false);
                    }
                    Ok(paths.insert(row.path.clone()))
                })?;
                for row in found {
                    page.matches.push(Hit {
                        session_ref: None,
                        kind: "document",
                        title: clean_preview(&row.label(), 180),
                        location: row.path,
                        excerpt: clean_preview(&row.text, 400),
                        updated_at: None,
                    });
                }
                if stale {
                    page.limited = true;
                    page.issues.push("Some selected files changed or became unavailable. Refresh Your files to update them.".into());
                }
            } else {
                return Ok(Page::off(NO_FOLDERS));
            }
        }
        Source::History => return history(cfg, text, limit),
        _ => unreachable!(),
    }
    Ok(page)
}

pub(super) fn history(cfg: &Config, text: &str, limit: usize) -> Result<Page> {
    let mut page = Page::default();
    if !cfg.inherit.enabled {
        return Ok(Page::off("AI sessions are off. Review them before searching."));
    }
    let found = crate::inherit::search(cfg, text, limit + 1)?;
    page.limited = found.limited || found.total > limit;
    if found.limited {
        page.issues
            .push("Some AI sessions couldn’t be searched in full. Search skips internal summaries, unreadable content and material outside the search limits.".into());
    }
    for row in found.matches {
        let location = if row.folder.is_empty() {
            row.tool
        } else {
            format!("{} · {}", row.tool, row.folder)
        };
        page.matches.push(Hit {
            session_ref: Some(row.session_ref),
            kind: "history",
            title: row.title,
            location,
            excerpt: row.excerpt,
            updated_at: Some(row.last_activity),
        });
    }
    Ok(page)
}

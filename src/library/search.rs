use super::{
    files::{self, Entry, Mode},
    index::{self, Scan},
    sources, Hit, Page, Query, Source, State,
};
use crate::{app::App, config::Config, util::clean_preview};
use anyhow::Result;
use rusqlite::{params, Connection, OptionalExtension};
use std::collections::HashSet;

fn token_query(text: &str, min_prefix: usize) -> String {
    super::phrase::words(text)
        .into_iter()
        .map(|s| {
            let wildcard = if s.chars().count() >= min_prefix { "*" } else { "" };
            format!("\"{s}\"{wildcard}")
        })
        .collect::<Vec<_>>()
        .join(" AND ")
}

fn excerpt(body: &str, term: &regex::Regex) -> String {
    let Some(found) = term.find(body) else { return String::new() };
    let start = body[..found.start()].char_indices().rev().nth(100).map_or(0, |(n, _)| n);
    let slice = body[start..].chars().take(600).collect::<String>();
    let preview = clean_preview(&slice, 360);
    if start == 0 {
        preview
    } else {
        format!("…{preview}")
    }
}

fn preview(entry: &Entry, mode: i64, term: &regex::Regex, budget: &mut u64) -> Option<String> {
    if mode == Mode::NoText as i64 && entry.mode == Mode::Content {
        return Some("No searchable text. Search matched the file name or folder.".into());
    }
    if mode == Mode::Failed as i64 {
        return Some("Only the name and location could be read.".into());
    }
    if entry.mode as i64 != mode {
        return None;
    }
    match entry.mode {
        Mode::Cloud => Some("Cloud-only file. Search matched its name or folder.".into()),
        Mode::Content if entry.plain_text() && entry.bytes <= 512 * 1024 && entry.bytes <= *budget => {
            *budget -= entry.bytes;
            Some(excerpt(&entry.read().ok()?, term))
        }
        Mode::Content => Some("Text indexed. No preview for this result.".into()),
        _ => Some(String::new()),
    }
}

const BY_NAME: &str = "SELECT rowid FROM names WHERE names MATCH ?1 AND EXISTS(SELECT 1 FROM visible WHERE id=names.rowid) LIMIT ?2";
const BY_TERMS: &str = "SELECT rowid FROM terms WHERE terms MATCH ?1 AND EXISTS(SELECT 1 FROM visible WHERE id=terms.rowid) LIMIT ?2";
const DETAILS: &str = "SELECT e.root,e.path,e.stamp,e.mode FROM entries e JOIN visible v ON v.id=e.id WHERE e.id=?";

fn local(cfg: &Config, db: &Connection, scan: &Scan, text: &str, limit: usize) -> Result<Page> {
    let mut page = Page {
        mac_scan_in_progress: scan.progress.state == State::Scanning,
        ..Page::default()
    };
    if scan.progress.state != State::Complete {
        page.issues.push("Mac results cover only the locations indexed so far.".into());
    }
    if super::cancelled() || scan.progress.files == 0 && scan.progress.folders == 0 {
        return Ok(page);
    }
    let roots = files::roots(cfg);
    let limit = limit.min(40);
    let cap = (limit + 1) * 3;
    let key = index::name_key(text);
    let quote = |s: &str| format!("\"{}\"", s.replace('"', "\"\""));
    let terms = token_query(text, 3);
    let lookups = [
        (BY_NAME, quote(&key)),
        (BY_NAME, quote(key.trim_end_matches(index::EDGE))),
        (BY_NAME, quote(key.trim_matches(index::EDGE))),
        (BY_TERMS, terms),
    ];
    let words = super::phrase::words(text);
    let term = super::phrase::literal(words.first().map_or(text, String::as_str))?;
    let mut details = db.prepare(DETAILS)?;
    let mut budget = 4 * 1024 * 1024;
    let mut inspected = HashSet::new();
    let mut stale = false;
    'lookups: for (sql, query) in lookups {
        if super::cancelled() || !index::still_enabled(db, &scan.generation)? {
            return Ok(Page::default());
        }
        let mut statement = db.prepare(sql)?;
        let ids = statement
            .query_map(params![query, i64::try_from(cap + 1)?], |r| r.get::<_, i64>(0))?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        page.limited |= ids.len() > cap;
        for id in ids.into_iter().take(cap) {
            if !inspected.insert(id) {
                continue;
            }
            if inspected.len() > cap || page.matches.len() >= limit {
                page.limited = true;
                break 'lookups;
            }
            if super::cancelled() || !index::still_enabled(db, &scan.generation)? {
                return Ok(Page::default());
            }
            let saved = details
                .query_row([id], |r| {
                    Ok((
                        r.get::<_, String>(0)?,
                        r.get::<_, String>(1)?,
                        r.get::<_, String>(2)?,
                        r.get::<_, i64>(3)?,
                    ))
                })
                .optional()?;
            let Some((root, path, stamp, mode)) = saved else { continue };
            if !roots.allows(&root, &path) {
                stale = true;
                continue;
            }
            let Some(entry) = Entry::current(&root, &path, &stamp, cfg) else {
                stale = true;
                continue;
            };
            let Some(excerpt) = preview(&entry, mode, &term, &mut budget) else {
                stale = true;
                continue;
            };
            page.matches.push(Hit {
                session_ref: None,
                kind: if entry.mode == Mode::Folder { "folder" } else { "file" },
                title: entry.name,
                location: entry.path,
                excerpt,
                updated_at: Some(entry.modified),
            });
        }
    }
    if stale {
        page.issues
            .push("Some files changed or became unavailable. Refresh to update the index.".into());
    }
    Ok(page)
}

fn interleave(pages: Vec<Page>, limit: usize) -> Page {
    let mut combined = Page::default();
    let mut groups = Vec::new();
    for page in pages {
        combined.limited |= page.limited;
        combined.mac_scan_in_progress |= page.mac_scan_in_progress;
        for issue in page.issues {
            if !combined.issues.contains(&issue) {
                combined.issues.push(issue);
            }
        }
        groups.push(page.matches.into_iter());
    }
    let mut paths = HashSet::new();
    loop {
        let mut found = false;
        for group in &mut groups {
            let Some(hit) = group.find(|hit| !matches!(hit.kind, "file" | "document") || paths.insert(hit.location.clone())) else {
                continue;
            };
            if combined.matches.len() >= limit {
                combined.limited = true;
                return combined;
            }
            combined.matches.push(hit);
            found = true;
        }
        if !found {
            return combined;
        }
    }
}

pub(super) fn across(
    app: &App,
    cfg: &std::sync::Arc<Config>,
    db: &Connection,
    scan: &Scan,
    query: Query,
    audience: super::Audience,
) -> Result<Page> {
    anyhow::ensure!(query.valid(), "Enter a valid search query.");
    let text = query.query.trim();
    let limit = query.limit.unwrap_or(20);
    let expr = token_query(text, 1);
    let mut pages = Vec::new();
    for (source, label) in [
        (Source::Mac, "Mac files"),
        (Source::Email, "Email"),
        (Source::Calendar, "Calendar"),
        (Source::Documents, "Selected folders"),
        (Source::Chats, "Chats"),
        (Source::History, "AI sessions"),
    ] {
        if query.source != Source::All && query.source != source {
            continue;
        }
        if !audience.permits(source) {
            continue;
        }
        anyhow::ensure!(
            !super::cancelled() && std::sync::Arc::ptr_eq(cfg, &app.cfg()) && index::still_enabled(db, &scan.generation)?,
            "Search access changed."
        );
        let page = if source == Source::Mac {
            local(cfg, db, scan, text, limit)
        } else {
            sources::search(app, cfg, source, text, &expr, limit)
        };
        let page = page.unwrap_or_else(|_| Page {
            limited: true,
            issues: vec![format!("{label} could not be searched. Check Connections and try again.")],
            ..Page::default()
        });
        if !page.off || query.source != Source::All {
            pages.push(page);
        }
    }
    Ok(interleave(pages, limit))
}

pub(super) fn for_chat(page: Page) -> String {
    let mut rows = page
        .matches
        .into_iter()
        .map(|hit| {
            let activity = match (hit.kind, hit.updated_at) {
                ("history", Some(ts)) => format!("\nLast activity: {}", crate::util::fmt_ts(ts)),
                _ => String::new(),
            };
            let display = format!(
                "{} · {}\n{}{activity}\n{}",
                hit.kind,
                clean_preview(&hit.title, 160),
                clean_preview(&hit.location, 500),
                hit.excerpt
            );
            crate::my_files::cite::unmarked(&display).into_owned()
        })
        .collect::<Vec<_>>();
    rows.extend(page.issues);
    if page.limited {
        rows.push("Only part of the available material was searched or shown.".into());
    }
    if rows.is_empty() {
        crate::sources::NOTHING_FOUND.to_owned()
    } else {
        rows.join("\n---\n")
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use std::path::PathBuf;

    fn library() -> (tempfile::TempDir, Config, PathBuf) {
        let dir = tempfile::tempdir().unwrap();
        let cfg = Config {
            home: dir.path().join("home"),
            ..Config::default()
        };
        let root = dir.path().join("test-mac");
        fs::create_dir_all(&cfg.home).unwrap();
        fs::create_dir_all(&root).unwrap();
        (dir, cfg, root)
    }

    #[test]
    fn mac_library_marks_early_results_even_when_the_first_batch_is_empty() {
        let (_dir, cfg, _root) = library();
        let (db, mut scan) = index::scan_fixture(&cfg);
        for (state, early) in [(State::Scanning, true), (State::Complete, false), (State::Partial, false)] {
            scan.progress.state = state;
            let mac = local(&cfg, &db, &scan, "saffron", 20).unwrap();
            let page = interleave(vec![mac, Page::default()], 20);
            assert!(page.matches.is_empty());
            assert_eq!(serde_json::to_value(&page).unwrap()["mac_scan_in_progress"], early);
        }
    }

    #[test]
    fn mac_library_stopped_refresh_counts_only_visible_candidates_against_the_limit() {
        let (_dir, cfg, root) = library();
        for number in 0..12 {
            let folder = root.join(format!("group-{number}"));
            fs::create_dir(&folder).unwrap();
            fs::write(folder.join("Freight.txt"), "Saffron delivery").unwrap();
        }
        let (db, mut scan) = index::scan_fixture(&cfg);
        db.execute("DELETE FROM visible WHERE id != (SELECT max(id) FROM entries WHERE path LIKE '%Freight.txt')", [])
            .unwrap();
        scan.progress.finish(State::Stopped);
        scan.progress.files = 1;
        scan.progress.content = 1;
        scan.progress.folders = 0;
        for query in ["Freight.txt", "Freight", "eig", "saffron"] {
            let page = local(&cfg, &db, &scan, query, 1).unwrap();
            assert_eq!(page.matches.len(), 1, "{query}");
            assert_eq!(page.matches[0].title, "Freight.txt");
            assert!(!page.issues.is_empty());
        }
    }

    #[test]
    fn mac_library_keeps_empty_text_files_searchable_without_reporting_a_permission_error() {
        let (_dir, cfg, root) = library();
        fs::write(root.join("Empty.py"), "").unwrap();
        fs::write(root.join("Short.txt"), "ok").unwrap();
        fs::write(root.join("Ready.md"), "Saffron delivery").unwrap();
        let (db, scan) = index::scan_fixture(&cfg);
        assert!(scan.progress.state == State::Complete);
        assert_eq!((scan.progress.files, scan.progress.content, scan.progress.unreadable), (3, 1, 0));
        for query in ["Empty.py", "Short.txt", "saffron"] {
            let page = local(&cfg, &db, &scan, query, 1).unwrap();
            assert_eq!(page.matches.len(), 1, "{query}");
            assert!(page.issues.is_empty());
        }
    }

    #[test]
    fn mac_library_finishes_with_a_locked_or_damaged_document_and_finds_it_by_name() {
        let (_dir, cfg, root) = library();
        let locked = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/documents/locked.pdf");
        fs::copy(locked, root.join("Locked.pdf")).unwrap();
        fs::write(root.join("Broken.docx"), "not a document").unwrap();
        let (db, scan) = index::scan_fixture(&cfg);
        assert!(scan.progress.state == State::Complete && scan.progress.message.is_none());
        assert_eq!((scan.progress.files, scan.progress.content, scan.progress.unreadable), (2, 0, 0));
        for query in ["Locked", "Broken"] {
            let page = local(&cfg, &db, &scan, query, 1).unwrap();
            assert!(page.matches.len() == 1 && page.issues.is_empty(), "{query}");
        }
    }

    #[test]
    fn mac_library_matches_interior_accents_short_names_and_literal_punctuation() {
        let (_dir, cfg, root) = library();
        fs::write(root.join("Plum-Brûle\u{0301}e-Plan.jpg"), [0]).unwrap();
        let (db, scan) = index::scan_fixture(&cfg);
        for query in ["rul", "RÛL", "UL", "û", "um-bru", "le\u{0301}e-p", "lée-plan.jpg"] {
            let page = local(&cfg, &db, &scan, query, 2).unwrap();
            assert_eq!(page.matches.len(), 1, "{query}");
            assert!(page.matches[0].title.ends_with("-Plan.jpg"));
        }
        assert!(local(&cfg, &db, &scan, "not-here", 2).unwrap().matches.is_empty());
    }

    #[test]
    fn mac_library_combines_a_project_with_words_inside_a_compound_filename() {
        let (_dir, cfg, root) = library();
        for project in ["Orchard", "Harbor"] {
            let path = root.join(project);
            fs::create_dir(&path).unwrap();
            for name in ["FY26Ledger.jpg", "BudgetLedger.jpg", "Other.jpg"] {
                fs::write(path.join(name), [0]).unwrap();
            }
        }
        let (db, scan) = index::scan_fixture(&cfg);
        for query in ["orchard ledger", "LEDGER orchard", "Orchard Led"] {
            let page = local(&cfg, &db, &scan, query, 10).unwrap();
            assert_eq!(page.matches.len(), 2, "{query}");
            assert!(page.matches.iter().all(|item| item.location.contains("Orchard") && item.title.ends_with("Ledger.jpg")));
        }
    }

    #[test]
    fn mac_library_preserves_the_actual_spelling_in_file_excerpts() {
        let (_dir, cfg, root) = library();
        for (n, word) in ["PeñaVerde", "Pen\u{303}aVerde"].iter().enumerate() {
            fs::write(root.join(format!("News{n}.txt")), format!("{} {word} delivery", "Prior notes. ".repeat(42))).unwrap();
        }
        let (db, scan) = index::scan_fixture(&cfg);
        for query in ["penaverde", "PeñaVerde", "Pen\u{303}aVerde"] {
            let page = local(&cfg, &db, &scan, query, 5).unwrap();
            assert_eq!(page.matches.len(), 2, "{query}");
            for original in ["PeñaVerde delivery", "Pen\u{303}aVerde delivery"] {
                assert!(page.matches.iter().any(|item| item.excerpt.contains(original)), "{query} {original}");
            }
        }
    }

    #[test]
    fn mac_library_prioritizes_exact_and_prefix_names_over_common_fragments() {
        let (_dir, cfg, root) = library();
        for n in 0..30 {
            fs::write(root.join(format!("sample-mango-{n}.txt")), "ripe mangoes").unwrap();
        }
        fs::write(root.join("Mango"), [1]).unwrap();
        fs::write(root.join("Mango notes.md"), "ripe mangoes").unwrap();
        let (db, scan) = index::scan_fixture(&cfg);
        let page = local(&cfg, &db, &scan, "MANGO", 2).unwrap();
        let names: Vec<_> = page.matches.iter().map(|item| item.title.as_str()).collect();
        assert_eq!(names, ["Mango", "Mango notes.md"]);
        assert!(page.limited);
    }

    #[test]
    fn mac_library_still_finds_a_folder_by_its_name_when_something_in_it_changed() {
        let (_dir, cfg, root) = library();
        fs::create_dir_all(root.join("Tamarind/0/1")).unwrap();
        let (db, scan) = index::scan_fixture(&cfg);
        let titles = || {
            let page = local(&cfg, &db, &scan, "Tamarind", 20).unwrap();
            assert!(page.issues.is_empty(), "{:?}", page.issues);
            page.matches.into_iter().map(|hit| hit.title).collect::<Vec<_>>()
        };
        assert_eq!(titles(), ["Tamarind", "0", "1"], "the folder itself comes before what is in it");
        fs::write(root.join("Tamarind/new.txt"), "later").unwrap();
        fs::create_dir(root.join("Tamarind/later")).unwrap();
        assert_eq!(titles(), ["Tamarind", "0", "1"]);
    }

    #[test]
    fn mac_library_queries_indexed_candidates_then_reads_only_selected_ids() -> Result<()> {
        let (_dir, cfg, root) = library();
        fs::write(root.join("Ledger.txt"), "saffron receipt")?;
        let (db, _) = index::scan_fixture(&cfg);
        for (sql, term) in [
            (BY_NAME, format!("\"{}\"", index::name_key("Ledger.txt"))),
            (BY_TERMS, "saffron".into()),
        ] {
            let mut statement = db.prepare(&format!("EXPLAIN QUERY PLAN {sql}"))?;
            let rows = statement.query_map(params![term, 2], |r| r.get::<_, String>(3))?;
            let plan = rows.collect::<rusqlite::Result<Vec<_>>>()?.join("\n");
            assert!(plan.contains("VIRTUAL TABLE INDEX"), "{plan}");
            assert!(!plan.contains("SCAN entries") && !plan.contains("TEMP B-TREE"), "{plan}");
        }
        let mut statement = db.prepare(&format!("EXPLAIN QUERY PLAN {DETAILS}"))?;
        let rows = statement.query_map([1], |r| r.get::<_, String>(3))?;
        let plan = rows.collect::<rusqlite::Result<Vec<_>>>()?.join("\n");
        assert!(plan.contains("SEARCH") && !plan.contains("SCAN"), "{plan}");
        let stored: Option<String> = db.query_row("SELECT body FROM terms WHERE terms MATCH 'saffron'", [], |r| r.get(0))?;
        assert!(stored.is_none());
        Ok(())
    }

    #[test]
    fn mac_library_finds_large_and_complex_files_without_extracting_query_previews() {
        let (_dir, cfg, root) = library();
        fs::write(root.join("Small.md"), "A cardamom recipe").unwrap();
        fs::write(root.join("Page.html"), "<html><body>A cardamom recipe</body></html>").unwrap();
        fs::write(root.join("Big.txt"), format!("A cardamom recipe{}", " ".repeat(600_000))).unwrap();
        let (db, scan) = index::scan_fixture(&cfg);
        let page = local(&cfg, &db, &scan, "cardamom", 4).unwrap();
        assert_eq!(page.matches.len(), 3);
        for hit in page.matches {
            assert_eq!(hit.excerpt.contains("cardamom recipe"), hit.title == "Small.md");
        }
        assert!(!page.limited);
    }
}

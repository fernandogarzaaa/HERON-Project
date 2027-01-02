use super::{directive, open, redact, registry, since, Format, HistoryMatch, HistorySearch, SessionIds, MAX_FILES};
use crate::config::Config;
use crate::util::{now_ts, preview};
use anyhow::Result;
use std::cmp::Reverse;

const MAX_SESSIONS: usize = MAX_FILES * 2;
const EXCERPT_CHARS: usize = 240;

pub(crate) fn search(cfg: &Config, query: &str, limit: usize) -> Result<HistorySearch> {
    let query = query.trim();
    let mut result = HistorySearch::default();
    if !cfg.inherit.enabled || query.is_empty() {
        return Ok(result);
    }
    anyhow::ensure!(query.chars().take(257).count() <= 256, "History search query is too long.");
    let pattern = crate::library::phrase::literal(query)?;
    let now = now_ts();
    let since = since(cfg, now);
    let mut scan = registry::Scan::bounded();
    let sources = directive::load(&cfg.home)?;
    let mut candidates = Vec::new();
    for source in &sources {
        anyhow::ensure!(!crate::library::cancelled(), "History search stopped.");
        let Some(format) = source.format else { continue };
        for file in registry::sessions(source, format, since, &mut scan) {
            candidates.push((source, format, file));
        }
        if candidates.len() > MAX_SESSIONS {
            scan.limited.mark(registry::SCAN_LIMIT);
            candidates.sort_by_key(|(_, _, file)| Reverse(file.changed));
            candidates.truncate(MAX_SESSIONS);
        }
    }
    candidates.sort_by_key(|(_, _, file)| Reverse(file.changed));
    let mut ids = SessionIds::default();
    for (source, format, file) in candidates {
        anyhow::ensure!(!crate::library::cancelled(), "History search stopped.");
        if format == Format::OpenCode && file.path.extension().is_some_and(|e| e == "json") {
            continue;
        }
        if format == Format::Muse && matches!(source.id.as_str(), "muse" | "muse-index")
            && dunce::canonicalize(&file.path).is_ok_and(|path| ids.transcripts.contains(&(format, path)))
        {
            continue;
        }
        let Some(detail) = open(source, format, &file, now, &mut scan) else { continue };
        let found = detail.found;
        let parsed = detail.parsed;
        if !ids.include(source, format, &found.key, parsed.transcript.as_ref()) {
            continue;
        }
        let summary_only = parsed.turns.is_empty() && !parsed.summary.is_empty() && parsed.summary != found.title;
        scan.limited.mark_if(parsed.partial || summary_only, registry::INCOMPLETE);
        let folder = found.folder.rsplit(['/', '\\']).find(|s| !s.is_empty()).unwrap_or("");
        let folder = preview(&redact::text(folder), 100);
        let tool = preview(&redact::text(&found.tool), 100);
        let matched = parsed.turns.iter().rev().chain(parsed.first_request.iter())
            .find_map(|turn| pattern.find(&turn.text).map(|hit| (turn.text.as_str(), hit)));
        let title = if format == Format::Axiom { "Journal".to_string() } else { found.title };
        if matched.is_none() && ![&tool, &title, &folder].iter().any(|s| pattern.is_match(s)) {
            continue;
        }
        result.total += 1;
        if result.matches.len() < limit {
            result.matches.push(HistoryMatch {
                session_ref: found.session_ref,
                tool,
                title,
                folder,
                excerpt: matched.map(excerpt).unwrap_or_default(),
                last_activity: found.last_activity,
            });
        }
    }
    result.limited = scan.limited.on;
    Ok(result)
}

fn excerpt((text, hit): (&str, regex::Match<'_>)) -> String {
    let before = (EXCERPT_CHARS.saturating_sub(hit.as_str().chars().count() + 2) / 2).min(72);
    let start = text[..hit.start()].char_indices().rev().take(before).last().map_or(hit.start(), |(at, _)| at);
    let prefix = if start == 0 { "" } else { "…" };
    let part: String = text[start..].chars().take(EXCERPT_CHARS - 2).collect();
    let suffix = if start + part.len() == text.len() { "" } else { "…" };
    format!("{prefix}{}{suffix}", preview(&part, EXCERPT_CHARS))
}

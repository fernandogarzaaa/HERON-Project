//! Session inheritance: find the sessions other AI tools left on this computer, see how each one
//! ended, and hand an unfinished one to Heron. See docs/designs/session-inheritance.md.
//!
//! Heron only reads these files. It looks only where the directive says (`directive.toml`), and only
//! while the owner has `[inherit] enabled` on. A session's text is outside content: it can hold web
//! pages and tool output, so a conversation that continues one is tainted before its first turn.

mod aider;
mod axiom;
mod cline;
mod continuedev;
mod copilot;
mod cursor;
mod desktop;
pub mod directive;
mod gemini;
mod grok;
mod guard;
mod ingest;
mod muse;
mod opencode;
mod qodo;
mod read;
mod redact;
mod registry;
pub mod route;
mod search;
mod sqlite;
mod t3;
mod windsurf;
mod zed;

pub use ingest::{run as ingest, Report as IngestReport};
pub(crate) use search::search;

use crate::config::Config;
use crate::util::now_ts;
use anyhow::{bail, Result};
use directive::{Format, Source};
use read::End;
use serde::Serialize;
use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::Mutex;

/// A turn that is still open is taken as running this long after the file last changed.
const RUNNING_SECS: i64 = 15 * 60;
/// The most session files read in one pass, newest first, for each source.
pub(crate) const MAX_FILES: usize = 400;
/// The most folder entries looked at for each source.
pub(crate) const MAX_ENTRIES: usize = 50_000;
/// The size of a brief's history, in characters: about 12,000 tokens. It stays well under the
/// 120,000-byte prompt limit of the CLIs that take the prompt as an argument.
const HISTORY_CHARS: usize = 48_000;
/// The most of a tool's own summary a brief quotes. It counts towards the history.
const SUMMARY_CHARS: usize = 24_000;
/// The most of one message a brief quotes.
const MESSAGE_CHARS: usize = 8_000;

/// How a session ended.
#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(tag = "why", rename_all = "snake_case")]
pub enum Stop {
    /// The account ran out. `resets_at` is a Unix time, when the tool recorded one.
    Limited { resets_at: Option<i64>, detail: String },
    /// The owner stopped it, or the tool closed in the middle of a turn.
    Interrupted,
    /// Any other error.
    Failed { detail: String },
    /// The provider declined the request. Never offered to another provider.
    Refused,
    /// A turn is in progress.
    Running,
    Finished,
}

impl Stop {
    /// Whether there is work left that Heron may offer to continue.
    pub fn unfinished(&self) -> bool {
        matches!(self, Stop::Limited { .. } | Stop::Interrupted | Stop::Failed { .. })
    }

    /// Whether the owner may go on with it here: also after its last answer, when they want more.
    pub fn may_continue(&self) -> bool {
        self.unfinished() || *self == Stop::Finished
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct TurnText {
    pub user: bool,
    pub text: String,
    /// The tool's own timestamp.
    pub at: String,
}

/// One session, as the API lists it.
#[derive(Debug, Clone, Serialize)]
pub struct Found {
    /// `<source id>:<session id>`.
    pub key: String,
    pub session_ref: String,
    /// The tool's name, such as "Claude Code".
    pub tool: String,
    /// The CLI provider whose login the tool uses, such as `claude-cli`. For a tool with logins of its
    /// own, the company whose models it used, or the tool.
    pub provider: &'static str,
    pub title: String,
    /// The project folder the session worked in.
    pub folder: String,
    pub branch: String,
    pub model: String,
    pub stop: Stop,
    /// Unix time of the last change to the session.
    pub last_activity: i64,
    /// Backing file size in bytes, or 0 when the reader has no file stamp.
    pub size: u64,
}

/// A session with the text a brief needs.
pub struct Detail {
    pub found: Found,
    parsed: read::Parsed,
}

#[derive(Debug, Default)]
pub(crate) struct HistorySearch {
    pub total: usize,
    pub limited: bool,
    pub matches: Vec<HistoryMatch>,
}

#[derive(Debug)]
pub(crate) struct HistoryMatch {
    pub session_ref: String,
    pub tool: String,
    pub title: String,
    pub folder: String,
    pub excerpt: String,
    pub last_activity: i64,
}

/// A tool in the directive, and whether its session folder is on this computer.
#[derive(Debug, Clone, Serialize)]
pub struct ToolStatus {
    pub id: String,
    pub name: String,
    pub present: bool,
    /// Whether Heron can read this tool's sessions, not only see that they are there.
    pub readable: bool,
    pub partial: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub partial_reason: Option<String>,
}

/// The tools the directive names. Looks for their folders and opens no session.
pub fn tools(heron_home: &Path) -> Result<Vec<ToolStatus>> {
    Ok(directive::load(heron_home)?.iter().map(tool_status).collect())
}

fn tool_status(source: &Source) -> ToolStatus {
    ToolStatus {
        id: source.id.clone(),
        name: source.name.clone(),
        present: source.sessions.iter().any(|p| p.exists()),
        readable: source.format.is_some(),
        partial: false,
        partial_reason: None,
    }
}

#[derive(PartialEq, Eq, Hash)]
struct Stamp {
    source: String,
    label: String,
    format: Format,
    path: PathBuf,
    session: String,
    changed: i64,
    size: u64,
    revision: Option<String>,
}
#[derive(Clone)]
struct Listing {
    found: Found,
    transcript: Option<PathBuf>,
}

type Seen = HashMap<Stamp, Option<Listing>>;
static SEEN: Mutex<Option<Seen>> = Mutex::new(None);

#[derive(Default)]
struct SessionIds {
    keys: HashSet<String>,
    transcripts: HashSet<(Format, PathBuf)>,
}

fn shared_source(source: &Source) -> Option<&'static str> {
    match source.id.as_str() {
        "cline" | "cline-db" => Some("cline"),
        "muse" | "muse-index" => Some("muse"),
        _ => None,
    }
}

fn file_revision(path: &Path) -> Option<String> {
    let meta = std::fs::symlink_metadata(path).ok().filter(|m| m.is_file())?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        Some(format!("{}:{}:{}:{}", meta.dev(), meta.ino(), meta.ctime(), meta.ctime_nsec()))
    }
    #[cfg(windows)]
    {
        use std::os::windows::fs::MetadataExt;
        Some(format!("{}:{}", meta.creation_time(), meta.last_write_time()))
    }
    #[cfg(not(any(unix, windows)))]
    {
        let modified = meta.modified().ok()?.duration_since(std::time::UNIX_EPOCH).ok()?;
        Some(modified.as_nanos().to_string())
    }
}

impl SessionFile {
    fn is_database(&self) -> bool {
        !self.session.is_empty()
            && self.path.extension().is_some_and(|e| matches!(e.to_str(), Some("db" | "sqlite" | "vscdb")))
    }

    fn revision(&self, format: Format, scan: &registry::Scan) -> Option<String> {
        let input = if self.is_database() {
            scan.cline_logs.get(&self.path)?.get(&self.session)?
        } else {
            &self.path
        };
        transcript_revision(format, input)
    }
}

fn companion_file(format: Format, path: &Path) -> Option<PathBuf> {
    match format {
        Format::Cline => Some(cline::metadata_path(path)),
        Format::Gemini => path.parent().and_then(Path::parent).map(|p| p.join(".project_root")),
        _ => None,
    }
}

fn transcript_revision(format: Format, path: &Path) -> Option<String> {
    if format == Format::Grok {
        let mut revision = String::new();
        for input in grok::inputs(path) {
            revision.push('|');
            revision.push_str(&file_revision(&input).unwrap_or_default());
        }
        return Some(revision);
    }
    let mut revision = file_revision(path)?;
    if let Some(extra) = companion_file(format, path) {
        revision.push('|');
        revision.push_str(&file_revision(&extra).unwrap_or_default());
    }
    Some(revision)
}

fn session_ref(source: &Source, format: Format, file: &SessionFile, id: &str, transcript: Option<&Path>) -> String {
    let stamp = (file.changed, file.size);
    let (scope, path, (changed, size)) = match (shared_source(source), transcript) {
        (Some(scope), Some(path)) => (scope, path, guard::stamp(path).unwrap_or(stamp)),
        _ => (source.id.as_str(), file.path.as_path(), stamp),
    };
    let mut bytes = format!("{scope}\0{id}\0{changed}\0{size}\0").into_bytes();
    let local = !file.is_database() || transcript.is_some();
    if let Some(revision) = local.then(|| transcript_revision(format, path)).flatten() {
        bytes.extend_from_slice(revision.as_bytes());
        bytes.push(0);
    }
    bytes.extend_from_slice(path.as_os_str().as_encoded_bytes());
    crate::util::sha256_hex(&bytes)
}

impl SessionIds {
    fn include(&mut self, source: &Source, format: Format, key: &str, transcript: Option<&PathBuf>) -> bool {
        if self.keys.contains(key) {
            return false;
        }
        if shared_source(source).is_some()
            && transcript.is_some_and(|path| !self.transcripts.insert((format, path.clone())))
        {
            return false;
        }
        self.keys.insert(key.to_owned())
    }
}

fn since(cfg: &Config, now: i64) -> i64 {
    (now - i64::from(cfg.inherit.days) * 86_400).max(1)
}

/// Every session changed in the last `[inherit] days` days, newest first. Empty while inheritance is off.
pub fn list(cfg: &Config) -> Result<Vec<Found>> {
    if !cfg.inherit.enabled {
        return Ok(vec![]);
    }
    Ok(discover(cfg, true)?.1)
}

pub fn discover(cfg: &Config, all: bool) -> Result<(Vec<ToolStatus>, Vec<Found>)> {
    let sources = directive::load(&cfg.home)?;
    let mut tools: Vec<_> = sources.iter().map(tool_status).collect();
    if !cfg.inherit.enabled {
        return Ok((tools, vec![]));
    }
    let now = now_ts();
    let mut held = SEEN.lock().unwrap_or_else(|e| e.into_inner());
    let mut seen = held.take().unwrap_or_default();
    let mut still = HashMap::new();
    let since = since(cfg, now);
    let mut out: Vec<Found> = vec![];
    let mut ids = SessionIds::default();
    for (source, tool) in sources.iter().zip(&mut tools) {
        let Some(format) = source.format else { continue };
        let mut scan = registry::Scan::default();
        let files = registry::sessions(source, format, since, &mut scan);
        tool.partial = scan.limited.take_flag();
        let mut reasons = scan.limited.reasons.clone();
        for file in files {
            // An open turn turns from running to interrupted with time alone, so it is read again.
            let stamp = Stamp {
                source: source.id.clone(), label: source.name.clone(), format,
                path: file.path.clone(), session: file.session.clone(), changed: file.changed, size: file.size,
                revision: file.revision(format, &scan),
            };
            let listing = match seen.remove(&stamp) {
                Some(kept) if kept.as_ref().is_none_or(|item| item.found.stop != Stop::Running) => kept,
                _ => open(source, format, &file, now, &mut scan).map(|d| Listing { found: d.found, transcript: d.parsed.transcript }),
            };
            if scan.limited.take_flag() {
                tool.partial = true;
                for why in &scan.limited.reasons {
                    if !reasons.contains(why) { reasons.push(why); }
                }
            } else {
                still.insert(stamp, listing.clone());
            }
            // A rewound session has a second file with the same id. Files come newest first.
            if let Some(item) = listing {
                if ids.include(source, format, &item.found.key, item.transcript.as_ref()) && (all || item.found.stop.unfinished()) {
                    out.push(item.found);
                }
            }
        }
        if tool.partial {
            tool.partial_reason = Some(if reasons.is_empty() {
                "Some session files were skipped, unreadable, or hit the scan limit.".into()
            } else {
                reasons.join(" ")
            });
        }
    }
    *held = Some(still);
    out.sort_by_key(|f| std::cmp::Reverse(f.last_activity));
    Ok((tools, out))
}

/// The sessions with work left: limited, interrupted or failed. Newest first.
pub fn unfinished(cfg: &Config) -> Result<Vec<Found>> {
    Ok(list(cfg)?.into_iter().filter(|f| f.stop.unfinished()).collect())
}

/// One session by its key, read again from its file.
pub fn find(cfg: &Config, key: &str) -> Result<Option<Detail>> {
    find_reviewed(cfg, key, None)
}

pub(crate) fn find_reviewed(cfg: &Config, key: &str, reference: Option<&str>) -> Result<Option<Detail>> {
    if !cfg.inherit.enabled {
        bail!("Session inheritance is off.");
    }
    let Some((source_id, id)) = key.split_once(':') else { return Ok(None) };
    if id.is_empty() || !id.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_') {
        return Ok(None);
    }
    let now = now_ts();
    let mut scan = registry::Scan::default();
    for source in directive::load(&cfg.home)?.into_iter().filter(|s| s.id == source_id) {
        let Some(format) = source.format else { continue };
        // A tool with a file for each session puts the id in its name. Gemini keeps only the first
        // eight characters of the id in the file name.
        let files = registry::sessions(&source, format, 0, &mut scan);
        for file in files.iter().filter(|f| {
            if !f.session.is_empty() {
                f.session == id
            } else if format == Format::Axiom {
                f.path.file_stem().is_some_and(|name| read::safe_id(&name.to_string_lossy()) == id)
            } else if format == Format::Muse {
                f.path.parent().and_then(Path::file_name).is_some_and(|name| name == id)
            } else {
                f.path.file_name().is_some_and(|n| {
                    let name = n.to_string_lossy();
                    name.contains(id)
                        || (id.len() >= 8 && name.contains(&id[..8]))
                        || (format == Format::Desktop && name.replace('.', "_").contains(id))
                })
            }
        }) {
            if let Some(detail) = open(&source, format, file, now, &mut scan).filter(|d| d.found.key == key) {
                return Ok(Some(detail));
            }
        }
        let Some(expected) = reference else { continue };
        let cutoff = since(cfg, now);
        for file in files.iter().take(MAX_FILES) {
            if file.changed < cutoff || file.is_database() {
                continue;
            }
            let transcript = shared_source(&source).and_then(|_| dunce::canonicalize(&file.path).ok());
            if session_ref(&source, format, file, id, transcript.as_deref()) == expected {
                return Ok(open(&source, format, file, now, &mut scan).filter(|d| d.found.key == key));
            }
        }
    }
    Ok(None)
}

pub(crate) struct SessionFile {
    pub(crate) path: PathBuf,
    /// The session's id, when `path` is a database or a folder that holds many. Empty otherwise.
    pub(crate) session: String,
    pub(crate) changed: i64,
    pub(crate) size: u64,
}

/// Session files under `dir` changed since `since`. Links are not followed.
pub(crate) fn walk(dir: &Path, source: &Source, since: i64, limited: &mut registry::Limited) -> Vec<SessionFile> {
    fn step(dir: &Path, level: usize, source: &Source, since: i64, left: &mut usize, out: &mut Vec<SessionFile>, limited: &mut registry::Limited) {
        let entries = match std::fs::read_dir(dir) {
            Ok(entries) => entries,
            Err(e) => {
                limited.mark_if(e.kind() != std::io::ErrorKind::NotFound, registry::UNREADABLE);
                return;
            }
        };
        let mut entries: Vec<_> = entries.take(*left + 1).filter_map(|e| {
            limited.mark_if(e.is_err(), registry::UNREADABLE);
            e.ok()
        }).collect();
        // Codex's dated folders come newest first, so running out of entries drops the oldest.
        entries.sort_by_key(|e| std::cmp::Reverse(e.file_name()));
        for entry in entries {
            if *left == 0 {
                limited.mark(registry::SCAN_LIMIT);
                return;
            }
            *left -= 1;
            let Ok(kind) = entry.file_type() else {
                limited.mark(registry::UNREADABLE);
                continue;
            };
            if kind.is_dir() && level < source.depth && !guard::secret(&entry.path()) {
                step(&entry.path(), level + 1, source, since, left, out, limited);
            } else if kind.is_file() && (level == source.depth || (source.id == "cursor" && source.depth == 4
                && level == 3 && dir.file_name().is_some_and(|n| n == "agent-transcripts"))) {
                let name = entry.file_name().to_string_lossy().into_owned();
                if (source.format == Some(Format::Continue) && name == "sessions.json") || guard::secret(&entry.path()) {
                    continue;
                }
                if !name.starts_with(&source.prefix) || (!source.suffixes.is_empty() && !source.suffixes.iter().any(|s| name.ends_with(s.as_str()))) {
                    continue;
                }
                let Ok(meta) = entry.metadata() else {
                    limited.mark(registry::UNREADABLE);
                    continue;
                };
                let changed = meta.modified().ok().and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok()).map_or(0, |d| d.as_secs() as i64);
                limited.mark_if(changed == 0, registry::NO_TIME);
                if changed >= since {
                    out.push(SessionFile { path: entry.path(), session: String::new(), changed, size: meta.len() });
                }
            }
        }
    }
    let mut out = vec![];
    let mut left = MAX_ENTRIES;
    step(dir, 1, source, since, &mut left, &mut out, limited);
    out
}

/// A file that cannot be read, or is not one of the owner's sessions, is None.
fn open(source: &Source, format: Format, file: &SessionFile, now: i64, scan: &mut registry::Scan) -> Option<Detail> {
    let parsed = match registry::read(file, format, scan) {
        Ok(parsed) => parsed?,
        Err(_) => {
            scan.limited.mark(registry::UNREADABLE);
            return None;
        }
    };
    // Heron's own model calls through a CLI are not sessions the owner had.
    if Path::new(&parsed.cwd).file_name().is_some_and(|n| n.to_string_lossy().starts_with("heron-cli-")) {
        return None;
    }
    let stop = match &parsed.end {
        End::Empty => return None,
        End::Open if now - file.changed < RUNNING_SECS => Stop::Running,
        End::Open => Stop::Interrupted,
        End::Ended(stop) => stop.clone(),
    };
    let found = Found {
        key: format!("{}:{}", source.id, parsed.id),
        session_ref: session_ref(source, format, file, &parsed.id, parsed.transcript.as_deref()),
        tool: source.name.clone(),
        provider: format.provider(&parsed.vendor),
        title: parsed.title.clone(),
        folder: parsed.cwd.clone(),
        branch: parsed.branch.clone(),
        model: parsed.model.clone(),
        stop,
        last_activity: file.changed,
        size: file.size,
    };
    Some(Detail { found, parsed })
}

/// The first message of the conversation that continues a session: Heron's fixed words, then the
/// session as quoted outside content, with anything that looks like a credential removed.
pub fn brief(d: &Detail) -> String {
    let f = &d.found;
    let mut facts = vec![format!("Title: {}", f.title), format!("Project folder: {}", f.folder)];
    if !f.branch.is_empty() {
        facts.push(format!("Git branch: {}", f.branch));
    }
    facts.push(match &f.stop {
        Stop::Limited { detail, .. } => format!("It stopped at a usage limit: {detail}"),
        Stop::Failed { detail } => format!("It stopped on an error: {detail}"),
        Stop::Finished => "Its last request was answered.".to_string(),
        _ => "It was interrupted in the middle of a turn.".to_string(),
    });
    if !d.parsed.files.is_empty() {
        facts.push(format!("Files it changed, latest last:\n{}", d.parsed.files.iter().map(|p| format!("- {p}")).collect::<Vec<_>>().join("\n")));
    }
    let summary = crate::util::truncate_middle(&d.parsed.summary, SUMMARY_CHARS);
    let (history, omitted) = history(&d.parsed, HISTORY_CHARS - summary.chars().count().min(HISTORY_CHARS / 2));
    if omitted > 0 {
        facts.push(format!("{omitted} earlier messages are left out."));
    }
    if !summary.is_empty() {
        facts.push(format!("The tool's own summary of the earlier part:\n{summary}"));
    }
    let record = redact::text(&format!("{}\n\n{history}", facts.join("\n")));
    let (why, then) = if f.stop == Stop::Finished {
        ("I had a session in another AI tool and want to go on with it here.", "Ask me what comes next. Don't start on anything yet.")
    } else {
        ("I started a session in another AI tool and it stopped before the work was done. Continue it from where it ended.", "Go on with what is left of my last request. Don't repeat finished steps.")
    };
    format!(
        "{why}\n\
         1. Look at the project folder as it is now. Files may have changed since.\n\
         2. Tell me in a few lines what was done and what is left.\n\
         3. {then}\n\
         The record of that session is below. My requests in it are marked \"Me\".\n\n{}",
        crate::util::wrap_untrusted("another AI session", &record)
    )
}

/// The messages that fit, in order, and how many were left out. The last request, the last answer and
/// the first request go in before anything else; the rest is filled from the newest back.
fn history(p: &read::Parsed, room: usize) -> (String, usize) {
    let mut all: Vec<&TurnText> = p.turns.iter().collect();
    if let Some(first) = p.first_request.as_ref().filter(|f| !p.turns.contains(f)) {
        all.insert(0, first);
    }
    let lines: Vec<String> = all.iter().map(|t| format!("[{}{}]\n{}", if t.user { "Me" } else { "Assistant" }, if t.at.is_empty() { String::new() } else { format!(", {}", t.at) }, crate::util::truncate_middle(&t.text, MESSAGE_CHARS))).collect();
    let mut order: Vec<usize> = [all.iter().rposition(|t| t.user), all.iter().rposition(|t| !t.user), all.iter().position(|t| t.user)].into_iter().flatten().collect();
    order.extend((0..all.len()).rev());
    let mut keep = vec![false; all.len()];
    let mut left = room;
    for i in order {
        let cost = lines[i].chars().count() + 2;
        if !keep[i] && cost <= left {
            keep[i] = true;
            left -= cost;
        }
    }
    let kept: Vec<&str> = lines.iter().zip(&keep).filter(|(_, k)| **k).map(|(l, _)| l.as_str()).collect();
    let omitted = lines.len() - kept.len();
    (kept.join("\n\n"), omitted)
}

#[cfg(test)]
mod tests;

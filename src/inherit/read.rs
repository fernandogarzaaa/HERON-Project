//! What a session says, and the readers for tools that write one as JSON Lines: Codex and Claude Code.
//! Such a file is read once from start to end; the last turn's records say how the session ended.
//!
//! These formats belong to the tools and change without notice, so a record that does not parse, or
//! has an unknown type, is skipped.

use super::directive::Format;
use super::{Stop, TurnText};
use anyhow::Result;
use serde_json::Value;
use std::collections::VecDeque;
use std::io::{BufRead, BufReader, Read};
use std::path::Path;

/// The newest messages kept from one session, besides the first request.
const KEEP_TURNS: usize = 200;
/// The most changed files kept.
const KEEP_FILES: usize = 40;
/// A longer line is skipped: it is a pasted image or a tool's output, never a message.
const MAX_LINE: usize = 16 * 1024 * 1024;
/// The most read from one file, after decompression.
const MAX_FILE: u64 = 2 * 1024 * 1024 * 1024;

/// What one file says, before the time since its last change is taken into account.
#[derive(Debug, Default)]
pub struct Parsed {
    pub id: String,
    pub transcript: Option<std::path::PathBuf>,
    pub title: String,
    pub cwd: String,
    pub branch: String,
    pub model: String,
    /// Whose models it used, in the tool's own words, for a tool that works with several.
    pub vendor: String,
    pub first_request: Option<TurnText>,
    /// The tool's own summary of the work before `turns`, when the session grew too long. A session
    /// brought over from the cloud holds its older part only here.
    pub summary: String,
    pub turns: VecDeque<TurnText>,
    pub partial: bool,
    pub files: Vec<String>,
    pub end: End,
}

/// The state after the last record.
#[derive(Debug, Clone, Default, PartialEq)]
pub enum End {
    /// No turn was started.
    #[default]
    Empty,
    /// A turn was started and nothing says it ended.
    Open,
    Ended(Stop),
}

impl Parsed {
    pub fn push(&mut self, turn: TurnText) {
        if self.first_request.is_none() && turn.user {
            self.first_request = Some(turn.clone());
        }
        self.turns.push_back(turn);
        if self.turns.len() > KEEP_TURNS {
            self.partial = true;
            self.turns.pop_front();
        }
    }

    pub fn summarized(&mut self, text: String) {
        if text.is_empty() {
            return;
        }
        self.summary = text;
        // Nothing may follow it: the session was brought over right after.
        if self.end == End::Empty {
            self.end = End::Ended(Stop::Finished);
        }
    }

    pub fn file(&mut self, path: &str) {
        if path.is_empty() {
            return;
        }
        self.files.retain(|f| f != path);
        self.files.push(path.to_string());
        if self.files.len() > KEEP_FILES {
            self.files.remove(0);
        }
    }
}

/// Finish a parsed session: drop one with no request, fill a missing title, hide a secret in it.
pub fn finish(found: Option<Parsed>) -> Result<Option<Parsed>> {
    let Some(mut out) = found else { return Ok(None) };
    if out.id.is_empty() || (out.first_request.is_none() && out.summary.is_empty()) {
        return Ok(None);
    }
    redact_parsed(&mut out);
    if out.title.is_empty() {
        let first = out.first_request.as_ref().map(|t| t.text.as_str()).unwrap_or("");
        let cleaned = crate::util::clean_title(first, 100);
        out.title = if cleaned.is_empty() { "Summarized session".to_string() } else { cleaned };
    } else {
        let cleaned = crate::util::clean_title(&out.title, 100);
        if !cleaned.is_empty() {
            out.title = cleaned;
        }
    }
    out.title = crate::util::preview(&super::redact::text(&out.title), 100);
    Ok(Some(out))
}

fn redact_parsed(out: &mut Parsed) {
    out.title = super::redact::text(&out.title);
    out.summary = super::redact::text(&out.summary);
    out.cwd = super::redact::text(&out.cwd);
    out.branch = super::redact::text(&out.branch);
    out.model = super::redact::text(&out.model);
    if let End::Ended(Stop::Failed { detail } | Stop::Limited { detail, .. }) = &mut out.end {
        *detail = super::redact::text(detail);
    }
    if let Some(first) = out.first_request.as_mut() {
        first.text = super::redact::text(&first.text);
    }
    for turn in &mut out.turns {
        turn.text = super::redact::text(&turn.text);
    }
}

/// Read a Codex or Claude Code JSON Lines file.
pub fn jsonl(input: &mut Lines<impl BufRead>, format: Format) -> Result<Option<Parsed>> {
    match format {
        Format::Codex => finish(codex(input)?),
        Format::Claude => finish(Some(claude(input)?)),
        Format::Desktop | Format::OpenCode | Format::Cline | Format::Cursor | Format::Grok | Format::Muse | Format::Copilot | Format::T3 | Format::Qodo | Format::Axiom | Format::Gemini | Format::Aider | Format::Windsurf | Format::Continue | Format::Zed => {
            anyhow::bail!("not a JSON Lines reader")
        }
    }
}

pub fn lines(path: &Path) -> Result<Lines<impl BufRead>> {
    lines_with_limit(path, None)
}

pub fn lines_with_limit(path: &Path, limit: Option<u64>) -> Result<Lines<impl BufRead>> {
    super::guard::openable(path)?;
    let file = std::fs::File::open(path)?;
    let raw: Box<dyn Read> = if path.extension().is_some_and(|e| e == "zst") { Box::new(ruzstd::decoding::StreamingDecoder::new(BufReader::new(file))?) } else { Box::new(file) };
    let capacity = limit.unwrap_or(MAX_FILE).min(MAX_FILE) + 1;
    Ok(Lines { from: BufReader::with_capacity(256 * 1024, raw.take(capacity)).take(capacity), buf: vec![], capacity, partial: false })
}

/// One JSON value, read whole. A larger file is left out. Links are not followed.
pub fn json_file(path: &Path) -> Result<Value> {
    Ok(serde_json::from_slice(&super::guard::bytes(path)?)?)
}

/// Bytes of a file, with the same size cap as a JSON session.
pub fn bytes(path: &Path) -> Result<Vec<u8>> {
    super::guard::bytes(path)
}

/// Text of a regular session file, with the shared size cap. Links are not followed.
pub fn text_file(path: &Path) -> Result<String> {
    super::guard::text(path)
}

/// Text of Gemini-style content: a string, a `{text}` part, or a list of those.
pub fn parts(content: &Value) -> String {
    match content {
        Value::String(t) => t.trim().to_string(),
        Value::Object(_) if content["thought"] != true && matches!(s(content, "type"), "" | "text" | "input_text" | "output_text") => s(content, "text").trim().to_string(),
        Value::Array(blocks) => blocks.iter().map(parts).filter(|t| !t.is_empty()).collect::<Vec<_>>().join("\n"),
        _ => String::new(),
    }
}

/// An id that `find` will accept: letters, digits, `-` and `_`.
pub fn safe_id(raw: &str) -> String {
    let id: String = raw.chars().map(|c| if c.is_ascii_alphanumeric() || c == '-' || c == '_' { c } else { '_' }).collect();
    id.trim_matches('_').chars().take(80).collect()
}

pub struct Lines<R> {
    from: std::io::Take<R>,
    buf: Vec<u8>,
    capacity: u64,
    pub partial: bool,
}

impl<R: BufRead> Lines<R> {
    pub fn consumed(&self) -> u64 {
        self.capacity - self.from.limit()
    }

    /// The next record that parses. None at the end of the file.
    pub fn next(&mut self) -> Result<Option<Value>> {
        loop {
            self.buf.clear();
            let n = (&mut self.from).take(MAX_LINE as u64 + 1).read_until(b'\n', &mut self.buf)?;
            if self.from.limit() == 0 {
                self.partial = true;
                return Ok(None);
            }
            if n == 0 {
                return Ok(None);
            }
            if n > MAX_LINE && !self.buf.ends_with(b"\n") {
                self.partial = true;
                self.skip_line()?;
                continue;
            }
            // The last line may be half written: the tool is still running.
            if let Ok(v) = serde_json::from_slice(&self.buf) {
                return Ok(Some(v));
            }
            self.partial |= !self.buf.iter().all(u8::is_ascii_whitespace);
        }
    }

    fn skip_line(&mut self) -> Result<()> {
        loop {
            let chunk = self.from.fill_buf()?;
            if chunk.is_empty() {
                return Ok(());
            }
            let (used, done) = match chunk.iter().position(|b| *b == b'\n') {
                Some(at) => (at + 1, true),
                None => (chunk.len(), false),
            };
            self.from.consume(used);
            if done {
                return Ok(());
            }
        }
    }
}

pub fn s<'a>(v: &'a Value, key: &str) -> &'a str {
    v.get(key).and_then(Value::as_str).unwrap_or("")
}

pub fn speaker(role: &str) -> Option<bool> {
    match role {
        "user" | "human" | "owner" => Some(true),
        "assistant" | "agent" | "model" | "ai" => Some(false),
        _ => None,
    }
}

pub(super) const ACTIVITY_FIELDS: &[&str] = &[
    "lastUpdatedAt", "last_updated_at", "lastUpdatedAtMs", "last_updated_at_ms",
    "updatedAt", "updated_at", "updatedAtMs", "updated_at_ms",
    "lastMessageAt", "last_message_at", "lastMessageTimestamp", "last_message_timestamp",
    "lastActivityAt", "last_activity_at", "lastActivity", "last_activity", "timestamp",
    "createdAt", "created_at", "createdAtMs", "created_at_ms",
];

pub(super) fn timestamp(raw: &str) -> Option<i64> {
    let raw = raw.trim();
    if let Ok(n) = raw.parse::<i64>() {
        return match n {
            ..=0 => None,
            100_000_000_000_000_000.. => Some(n / 1_000_000_000),
            100_000_000_000_000.. => Some(n / 1_000_000),
            100_000_000_000.. => Some(n / 1000),
            _ => Some(n),
        };
    }
    chrono::DateTime::parse_from_rfc3339(raw).ok().map(|t| t.timestamp())
}

pub(super) fn activity(v: &Value) -> Option<i64> {
    ACTIVITY_FIELDS.iter().find_map(|name| match v.get(*name)? {
        Value::String(raw) => timestamp(raw),
        Value::Number(n) => timestamp(&n.to_string()),
        _ => None,
    })
}

/// The text of a message: a string, or the text blocks of a list.
pub fn text_of(content: &Value) -> String {
    match content {
        Value::String(t) => t.trim().to_string(),
        Value::Array(blocks) => blocks
            .iter()
            .filter(|b| b["thought"] != true && matches!(s(b, "type").to_ascii_lowercase().as_str(), "text" | "input_text" | "output_text"))
            .map(|b| s(b, "text").trim())
            .filter(|t| !t.is_empty())
            .collect::<Vec<_>>()
            .join("\n"),
        _ => String::new(),
    }
}

/// A tool's time in milliseconds, written the way the others write theirs.
pub fn time(ms: Option<i64>) -> String {
    ms.and_then(chrono::DateTime::from_timestamp_millis).map(|t| t.to_rfc3339_opts(chrono::SecondsFormat::Secs, true)).unwrap_or_default()
}

/// Whether an error says the account ran out, for a tool that passes on a provider's own words.
pub fn limited(text: &str, status: Option<u64>) -> bool {
    let lower = text.to_lowercase();
    matches!(status, Some(402 | 429)) || crate::accounts::limit_from_error(text, chrono::Local::now()).is_some() || ["insufficient credits", "insufficient balance", "credit balance is too low"].iter().any(|p| lower.contains(p))
}

/// Text a tool put in the owner's place: rules files, environment notes, reminders.
fn is_injected(text: &str) -> bool {
    const TAGS: &[&str] = &["<codex_internal_context", "<environment_context", "<user_instructions", "<recommended_plugins", "<system-reminder", "<local-command-", "<bash-stdout", "<bash-stderr", "<task-notification", "# AGENTS.md"];
    TAGS.iter().any(|t| text.starts_with(t))
}

// ---------------- Codex ----------------

fn codex(lines: &mut Lines<impl BufRead>) -> Result<Option<Parsed>> {
    let mut out = Parsed::default();
    let mut limits = Value::Null;
    // Newer versions record each message as a completed item as well as a response item. Once one
    // completed item is seen, only those are read.
    let mut items = false;
    while let Some(r) = lines.next()? {
        let p = &r["payload"];
        let ts = s(&r, "timestamp");
        match (s(&r, "type"), s(p, "type")) {
            ("session_meta", _) if out.id.is_empty() => {
                // A subagent's file, or a script's `codex exec` run (Heron's own model calls are these).
                if p["source"].is_object() || s(p, "thread_source") == "subagent" || s(p, "source") == "exec" {
                    return Ok(None);
                }
                out.id = if s(p, "id").is_empty() { s(p, "session_id") } else { s(p, "id") }.to_string();
                out.cwd = s(p, "cwd").to_string();
                out.branch = s(&p["git"], "branch").to_string();
            }
            ("turn_context", _) => {
                if !s(p, "model").is_empty() {
                    out.model = s(p, "model").to_string();
                }
                if !s(p, "cwd").is_empty() {
                    out.cwd = s(p, "cwd").to_string();
                }
            }
            ("compacted", _) => out.summarized(s(p, "message").trim().to_string()),
            ("event_msg", "task_started" | "turn_started") => {
                limits = Value::Null;
                out.end = End::Open;
            }
            ("event_msg", "token_count") if p["rate_limits"].is_object() => limits = p["rate_limits"].clone(),
            ("event_msg", "task_complete" | "turn_complete") => {
                out.end = End::Ended(match p.get("error").filter(|e| e.is_object()) {
                    Some(e) => codex_stop(e, &limits),
                    // An older version ends the turn normally after an `error` event.
                    None => match &out.end {
                        End::Ended(stop @ (Stop::Limited { .. } | Stop::Failed { .. } | Stop::Refused)) => stop.clone(),
                        _ => Stop::Finished,
                    },
                });
            }
            ("event_msg", "error") => out.end = End::Ended(codex_stop(p, &limits)),
            ("event_msg", "turn_aborted") => out.end = End::Ended(Stop::Interrupted),
            ("event_msg", "item_completed") => {
                let item = &p["item"];
                if matches!(s(item, "channel"), "analysis" | "tool") || s(item, "phase") == "analysis" {
                    continue;
                }
                let user = match s(item, "type") {
                    "UserMessage" => true,
                    "AgentMessage" => false,
                    "FileChange" => {
                        match &item["changes"] {
                            Value::Object(m) => m.keys().for_each(|k| out.file(k)),
                            Value::Array(a) => a.iter().for_each(|c| out.file(s(c, "path"))),
                            _ => {}
                        }
                        continue;
                    }
                    _ => continue,
                };
                let text = text_of(&item["content"]);
                if !items {
                    items = true;
                    // The same message may already be in from its response item.
                    out.turns.retain(|t| t.user != user || t.text != text);
                }
                if !text.is_empty() && !(user && is_injected(&text)) {
                    out.push(TurnText { user, text, at: ts.to_string() });
                }
            }
            ("response_item", "message") if !items => {
                if matches!(s(p, "channel"), "analysis" | "tool") || s(p, "phase") == "analysis" {
                    continue;
                }
                let user = match s(p, "role") {
                    "user" => true,
                    "assistant" => false,
                    _ => continue,
                };
                let text = text_of(&p["content"]);
                if !text.is_empty() && !(user && is_injected(&text)) {
                    out.push(TurnText { user, text, at: ts.to_string() });
                }
            }
            _ => {}
        }
    }
    Ok(Some(out))
}

fn codex_stop(error: &Value, limits: &Value) -> Stop {
    let info = &error["codex_error_info"];
    // Either a name, or an object with the name as its one key.
    let kind = info.as_str().or_else(|| info.as_object().and_then(|o| o.keys().next()).map(String::as_str)).unwrap_or("");
    let status = info.as_object().and_then(|o| o.values().next()).and_then(|v| v["http_status_code"].as_u64());
    let detail = crate::util::preview(s(error, "message"), 200);
    match kind {
        "usage_limit_exceeded" | "rate_limit_exceeded" => Stop::Limited { resets_at: codex_reset(limits), detail },
        "cyber_policy" => Stop::Refused,
        _ if status == Some(429) => Stop::Limited { resets_at: codex_reset(limits), detail },
        _ => Stop::Failed { detail },
    }
}

/// When the used-up window opens again: the latest reset among the full windows. None when no window
/// is full, as when a workspace is out of credits, because no reset time will end that limit.
fn codex_reset(limits: &Value) -> Option<i64> {
    ["primary", "secondary"].iter().map(|w| &limits[*w]).filter(|w| w["used_percent"].as_f64().is_some_and(|p| p >= 100.0)).filter_map(|w| w["resets_at"].as_i64()).max()
}

// ---------------- Claude Code ----------------

fn claude(lines: &mut Lines<impl BufRead>) -> Result<Parsed> {
    let mut out = Parsed::default();
    let mut named = false;
    while let Some(r) = lines.next()? {
        if r["isSidechain"] == true || r["isMeta"] == true {
            continue;
        }
        // The owner's own name for the session wins over the generated one.
        if let Some(t) = r["customTitle"].as_str().map(str::trim).filter(|t| !t.is_empty()) {
            out.title = t.to_string();
            named = true;
        } else if let Some(t) = r["aiTitle"].as_str().map(str::trim).filter(|t| !t.is_empty() && !named) {
            out.title = t.to_string();
        }
        let user = match s(&r, "type") {
            "user" => true,
            "assistant" => false,
            _ => continue,
        };
        for (field, key) in [(&mut out.id, "sessionId"), (&mut out.cwd, "cwd"), (&mut out.branch, "gitBranch")] {
            if !s(&r, key).is_empty() {
                *field = s(&r, key).to_string();
            }
        }
        let message = &r["message"];
        let text = text_of(&message["content"]);
        if r["isCompactSummary"] == true {
            out.summarized(text);
            continue;
        }
        let at = s(&r, "timestamp").to_string();
        if user {
            if text.starts_with("[Request interrupted by user") {
                out.end = End::Ended(Stop::Interrupted);
            } else if is_injected(&text) {
                // Neither a request nor progress.
            } else if text.starts_with("<command-name>") || text.starts_with("<command-message>") {
                // A slash command, such as /clear or /exit, asks the tool itself for something.
            } else {
                // A request, or a tool's result: the model has not answered yet.
                out.end = End::Open;
                if !text.is_empty() {
                    out.push(TurnText { user, text, at });
                }
            }
            continue;
        }
        // Claude Code writes its own errors as assistant messages from the model "<synthetic>".
        let own = r["isApiErrorMessage"] == true || r["error"].is_string() || s(message, "model") == "<synthetic>";
        if own {
            if let Some(stop) = claude_stop(&r, &text) {
                out.end = End::Ended(stop);
            }
            continue;
        }
        if !s(message, "model").is_empty() {
            out.model = s(message, "model").to_string();
        }
        for block in message["content"].as_array().into_iter().flatten().filter(|b| s(b, "type") == "tool_use") {
            if matches!(s(block, "name"), "Edit" | "Write" | "MultiEdit" | "NotebookEdit") {
                let input = &block["input"];
                out.file(if s(input, "file_path").is_empty() { s(input, "notebook_path") } else { s(input, "file_path") });
            }
        }
        out.end = match s(message, "stop_reason") {
            "end_turn" | "stop_sequence" => End::Ended(Stop::Finished),
            "refusal" => End::Ended(Stop::Refused),
            _ => End::Open,
        };
        if !text.is_empty() {
            out.push(TurnText { user, text, at });
        }
    }
    Ok(out)
}

fn claude_stop(r: &Value, text: &str) -> Option<Stop> {
    let lower = text.to_lowercase();
    let detail = crate::util::preview(text, 200);
    let info = &r["api_error_params"]["rate_limit_info"];
    // "Server is temporarily limiting requests (not your usage limit)" passes by itself.
    let passing = lower.contains("not your usage limit");
    let limited = s(r, "error") == "rate_limit" || s(info, "status") == "rejected" || lower.contains("you've hit your") || lower.contains("usage limit reached") || lower.contains("out of usage credits");
    if limited && !passing {
        // Some versions give the reset as a number after a bar, in place of the field.
        let (said, at) = detail.split_once("limit reached|").map_or((None, None), |(head, at)| (Some(format!("{head}limit reached")), at.trim().parse().ok()));
        let detail = match (said, at) {
            (Some(said), Some(_)) => said,
            _ => detail,
        };
        return Some(Stop::Limited { resets_at: info["resetsAt"].as_i64().or(at), detail });
    }
    if lower.contains("usage policy") || lower.contains("safeguards flagged") {
        return Some(Stop::Refused);
    }
    (r["isApiErrorMessage"] == true || r["error"].is_string()).then_some(Stop::Failed { detail })
}

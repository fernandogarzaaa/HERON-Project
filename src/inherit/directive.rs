//! The directive: which tools keep sessions where. Built in from `directive.toml`, changed by the
//! owner in `session_sources.toml` in Heron's home.

use anyhow::{bail, Context, Result};
use serde::Deserialize;
use std::path::{Path, PathBuf};

const BUILT_IN: &str = include_str!("directive.toml");
/// The owner's changes, in Heron's home.
pub const OVERRIDE_FILE: &str = "session_sources.toml";

/// How a session file is read.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Format {
    Codex,
    Claude,
    /// OpenCode's database, which Kilo Code writes too.
    OpenCode,
    Cline,
    Cursor,
    Grok,
    Muse,
    Copilot,
    T3,
    Qodo,
    Axiom,
    Desktop,
    Gemini,
    Aider,
    Windsurf,
    Continue,
    Zed,
}

impl Format {
    /// The CLI provider (`cli_llm`) that runs on the same login as the tool. Tools with logins of
    /// their own report whose models the session used, so that another company's account takes over
    /// first.
    pub fn provider(self, vendor: &str) -> &'static str {
        match (self, vendor) {
            (Format::Codex, _) => "codex-cli",
            (Format::Claude, _) => "claude-cli",
            (_, "anthropic" | "claude-code") => "anthropic",
            (_, v) if v.starts_with("openai") && v != "openai-compatible" => "openai",
            (_, "google" | "gemini") => "google",
            (Format::OpenCode, _) => "opencode",
            (Format::Cline, _) => "cline",
            (Format::Cursor, _) => "cursor",
            (Format::Grok, _) => "grok",
            (Format::Muse, _) => "muse",
            (Format::Copilot, _) => "copilot",
            (Format::T3, _) => "t3",
            (Format::Qodo, _) => "qodo",
            (Format::Axiom, _) => "axiom",
            (Format::Desktop, _) => "claude-cli",
            (Format::Gemini, _) => "google",
            (Format::Aider, _) => "aider",
            (Format::Windsurf, _) => "windsurf",
            (Format::Continue, _) => "continue",
            (Format::Zed, _) => "zed",
        }
    }

    pub fn parse(name: &str) -> Option<Self> {
        Some(match name {
            "codex" => Format::Codex,
            "claude" => Format::Claude,
            "opencode" => Format::OpenCode,
            "cline" => Format::Cline,
            "cursor" => Format::Cursor,
            "grok" => Format::Grok,
            "muse" => Format::Muse,
            "copilot" => Format::Copilot,
            "t3" => Format::T3,
            "qodo" => Format::Qodo,
            "axiom" => Format::Axiom,
            "desktop" => Format::Desktop,
            "gemini" => Format::Gemini,
            "aider" => Format::Aider,
            "windsurf" => Format::Windsurf,
            "continue" => Format::Continue,
            "zed" => Format::Zed,
            _ => return None,
        })
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct Source {
    pub id: String,
    pub name: String,
    /// The folders that hold sessions, with `~` and the tool's variable resolved.
    pub sessions: Vec<PathBuf>,
    pub depth: usize,
    pub prefix: String,
    pub suffixes: Vec<String>,
    /// None: the place is known, but there is no reader.
    pub format: Option<Format>,
}

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(deny_unknown_fields)]
struct Entry {
    id: String,
    name: Option<String>,
    env: Option<String>,
    roots: Option<Vec<String>>,
    sessions: Option<String>,
    depth: Option<usize>,
    prefix: Option<String>,
    suffixes: Option<Vec<String>>,
    format: Option<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct File {
    #[serde(default)]
    source: Vec<Entry>,
}

/// The directive for this computer, with the owner's changes from `heron_home` applied.
pub fn load(heron_home: &Path) -> Result<Vec<Source>> {
    let changes = match std::fs::read_to_string(heron_home.join(OVERRIDE_FILE)) {
        Ok(text) => Some(text),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => None,
        Err(e) => return Err(e).with_context(|| format!("reading {OVERRIDE_FILE}")),
    };
    // A new built-in reader must not make an isolated test discover the owner's sessions.
    if crate::test_isolation::isolation_enabled() {
        return resolve(changes.as_deref(), &heron_home.join("test-sources"), |_| None);
    }
    let user_home = dirs::home_dir().context("no home folder")?;
    resolve(changes.as_deref(), &user_home, |name| std::env::var(name).ok())
}

fn resolve(changes: Option<&str>, user_home: &Path, env: impl Fn(&str) -> Option<String>) -> Result<Vec<Source>> {
    let mut entries = toml::from_str::<File>(BUILT_IN).context("the built-in session directive")?.source;
    if let Some(text) = changes {
        for change in toml::from_str::<File>(text).with_context(|| format!("{OVERRIDE_FILE} is not valid"))?.source {
            match entries.iter_mut().find(|e| e.id == change.id) {
                Some(entry) => {
                    // A root the owner names replaces the default, so the tool's variable goes with it.
                    entry.env = change.env.or(if change.roots.is_some() { None } else { entry.env.take() });
                    entry.name = change.name.or(entry.name.take());
                    entry.roots = change.roots.or(entry.roots.take());
                    entry.sessions = change.sessions.or(entry.sessions.take());
                    entry.depth = change.depth.or(entry.depth);
                    entry.prefix = change.prefix.or(entry.prefix.take());
                    entry.suffixes = change.suffixes.or(entry.suffixes.take());
                    entry.format = change.format.or(entry.format.take());
                }
                None => entries.push(change),
            }
        }
    }
    entries.into_iter().map(|e| source(e, user_home, &env)).collect()
}

fn source(e: Entry, user_home: &Path, env: &impl Fn(&str) -> Option<String>) -> Result<Source> {
    if e.id.is_empty() || !e.id.bytes().all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-') {
        bail!("session source id {:?} may only use a-z, 0-9 and -", e.id);
    }
    let format = match e.format.as_deref() {
        None | Some("") => None,
        Some(name) => Some(Format::parse(name).ok_or_else(|| anyhow::anyhow!("session source {}: there is no reader called {name:?}", e.id))?),
    };
    let below = e.sessions.unwrap_or_default();
    let moved = e.env.as_deref().and_then(env).filter(|v| !v.trim().is_empty());
    let mut sessions: Vec<PathBuf> = vec![];
    for root in moved.into_iter().chain(e.roots.unwrap_or_default()) {
        let root = root.trim();
        let root = match root.strip_prefix("~/") {
            Some(rest) => user_home.join(rest),
            None => PathBuf::from(root),
        };
        if !root.is_absolute() {
            bail!("session source {}: {} is not a full path", e.id, root.display());
        }
        let folder = if below.is_empty() { root } else { root.join(&below) };
        if !sessions.contains(&folder) {
            sessions.push(folder);
        }
    }
    Ok(Source { name: e.name.unwrap_or_else(|| e.id.clone()), id: e.id, sessions, depth: e.depth.unwrap_or(1).clamp(1, 6), prefix: e.prefix.unwrap_or_default(), suffixes: e.suffixes.unwrap_or_default(), format })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn find<'a>(all: &'a [Source], id: &str) -> &'a Source {
        all.iter().find(|s| s.id == id).unwrap()
    }

    /// A full path on this system: Windows wants a drive.
    fn full(path: &str) -> PathBuf {
        PathBuf::from(format!("{}{path}", if cfg!(windows) { "C:" } else { "" }))
    }

    #[test]
    fn the_built_in_directive_resolves_home_and_the_tool_s_variable() {
        let all = resolve(None, &full("/u/me"), |n| (n == "CODEX_HOME").then(|| full("/data/codex").display().to_string())).unwrap();
        assert_eq!(find(&all, "codex").sessions, [full("/data/codex/sessions"), full("/u/me/.codex/sessions")]);
        assert_eq!(find(&all, "claude").sessions, [full("/u/me/.claude/projects")]);
        assert_eq!(find(&all, "opencode").format, Some(Format::OpenCode));
        assert_eq!(find(&all, "muse").format, Some(Format::Muse));
        assert_eq!(find(&all, "copilot").format, None, "known, with no reader yet");
        assert_eq!(find(&all, "cursor").format, Some(Format::Cursor));
        assert_eq!(find(&all, "gemini").format, Some(Format::Gemini));
        assert_eq!(find(&all, "t3").format, Some(Format::T3));
        assert_eq!(find(&all, "copilot-chat").format, Some(Format::Copilot));
    }

    #[test]
    fn the_owner_can_move_a_source_and_add_one() {
        let changes = format!("[[source]]\nid = \"codex\"\nroots = [{:?}]\n[[source]]\nid = \"claude-work\"\nroots = [\"~/.claude-work\"]\nsessions = \"projects\"\ndepth = 2\nsuffixes = [\".jsonl\"]\nformat = \"claude\"\n", full("/elsewhere"));
        let all = resolve(Some(&changes), &full("/u/me"), |_| Some(full("/from/env").display().to_string())).unwrap();
        assert_eq!(find(&all, "codex").sessions, [full("/elsewhere/sessions")], "the variable no longer applies");
        assert_eq!(find(&all, "codex").format, Some(Format::Codex), "fields the change leaves out stay");
        assert_eq!((find(&all, "claude-work").name.as_str(), find(&all, "claude-work").depth), ("claude-work", 2));
    }

    #[test]
    fn a_bad_change_is_refused_with_its_reason() {
        for (text, why) in [
            ("[[source]]\nid = \"a:b\"", "may only use"),
            ("[[source]]\nid = \"x\"\nformat = \"sqlite\"", "no reader"),
            ("[[source]]\nid = \"x\"\nroots = [\"relative\"]", "not a full path"),
            ("[[source]]\nid = \"x\"\nrootz = []", "not valid"),
        ] {
            let err = format!("{:#}", resolve(Some(text), &full("/u"), |_| None).unwrap_err());
            assert!(err.contains(why), "{text}: {err}");
        }
    }
}

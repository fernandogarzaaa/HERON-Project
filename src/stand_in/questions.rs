//! The questions Heron asked the owner, with the answer when there is one: suggestion cards, steps that
//! needed a yes, and steps that waited in the list. Only a clear yes or no of the owner's own counts.

use crate::model_policy::ModelPolicy;
use crate::permissions::Effect;
use crate::store::{AskedStep, Card, ParkedApproval, Store};
use crate::util::{clean_preview, redact_secrets};
use anyhow::Result;
use serde_json::Value;

/// Questions of each sort that are looked at, newest first.
const KEEP: usize = 600;
/// A request from a chat app or the phone bot is in the activity log as well, with its answer.
const ALSO_LOGGED: [&str; 5] = ["phone", "telegram", "slack", "discord", "teams"];
/// How a refusal by the owner reads in the log. Everything else was a time-out, a stop or a run without anyone.
const SAID_NO: [&str; 3] = ["the user declined this action", "the owner denied it", "denied at the Mac"];
const SAID_NO_BECAUSE: &str = "the user declined and said: ";

#[derive(Debug, Clone, PartialEq)]
pub struct Question {
    /// `card-<id>`, `step-<id>` or `wait-<id>`.
    pub id: String,
    /// The kind of task, in the words of the screen.
    pub kind: &'static str,
    pub session: Option<String>,
    pub asked: i64,
    /// When it was answered, or the closest time that is known.
    pub answered: i64,
    pub title: String,
    pub detail: String,
    /// Made from, or asked during, something from outside.
    pub outside: bool,
    /// None while it is open.
    pub yes: Option<bool>,
    /// It was asked while only a model on this computer was at work.
    pub(super) local: bool,
}

impl Question {
    /// Which models may read this question. One that was kept on this computer stays there.
    pub(crate) fn policy(&self, store: &Store) -> ModelPolicy {
        let session = self.session.as_deref().map_or(ModelPolicy::Configured, |s| ModelPolicy::session(store, s));
        if self.local { session.max(ModelPolicy::LocalOnly) } else { session }
    }
}

fn is_local(provider: &str) -> bool {
    matches!(provider.split_once(':'), Some(("http" | "anthropic", host)) if crate::llm::host_is_loopback(host))
}

fn line(text: &str, max: usize) -> String {
    clean_preview(&crate::hidden_text::strip(text).0, max)
}

fn kind_of(tool: &str) -> &'static str {
    match tool {
        "shell" => "Commands",
        "write_file" | "edit_file" | "create_document" | "create_slides" => "Files",
        "computer_act" => "Websites and apps",
        t if t.starts_with("browser_") || t.starts_with("web_") => "Websites and apps",
        t if t.starts_with("mcp__") => "Connected apps",
        _ => "Other steps",
    }
}

/// What a step was about, from its arguments: the one a person would look at, else all of them.
fn about(args: &str) -> String {
    let named = serde_json::from_str::<Value>(args).ok().and_then(|v| ["command", "path", "url", "query", "title", "subject", "name", "text"].iter().find_map(|k| v[*k].as_str().filter(|s| !s.trim().is_empty()).map(str::to_string)));
    line(named.as_deref().unwrap_or(args), 160)
}

fn step_title(tool: &str, about: &str) -> String {
    let doing = match tool {
        "shell" => "Run a command".to_string(),
        "write_file" => "Write a file".to_string(),
        "edit_file" => "Change a file".to_string(),
        t => {
            let words = t.strip_prefix("mcp__").unwrap_or(t).replace("__", ": ").replace('_', " ");
            words[..words.chars().next().map_or(0, char::len_utf8)].to_uppercase() + &words[words.chars().next().map_or(0, char::len_utf8)..]
        }
    };
    if about.is_empty() || about == "{}" { doing } else { format!("{doing}: {about}") }
}

fn from_card(c: Card) -> Option<Question> {
    let yes = match (c.status.as_str(), c.reason.as_deref()) {
        ("new", _) => None,
        ("approved" | "accepted", _) => Some(true),
        ("dismissed", Some("not_useful" | "never")) => Some(false),
        _ => return None,
    };
    let evidence = c.evidence.as_array().map(Vec::as_slice).unwrap_or_default();
    let labels: Vec<&str> = evidence.iter().filter_map(|e| e["label"].as_str()).take(4).collect();
    Some(Question {
        id: format!("card-{}", c.id),
        kind: "Suggestions",
        session: None,
        asked: c.ts,
        answered: c.answered_at.unwrap_or(c.ts),
        title: line(&c.title, 200),
        detail: line(&format!("Kind: {}. {} {}", c.kind.replace('_', " "), c.why, labels.join("; ")), 500),
        outside: evidence.iter().any(|e| e["source"].as_str().is_some_and(crate::memory::is_outside)),
        yes,
        local: false,
    })
}

fn from_step(s: AskedStep) -> Option<Question> {
    let yes = s.decision.starts_with("approved");
    if !yes && !SAID_NO.contains(&s.result.as_str()) && !s.result.starts_with(SAID_NO_BECAUSE) {
        return None;
    }
    let about = about(&s.args);
    Some(Question {
        id: format!("step-{}", s.id),
        kind: kind_of(&s.tool),
        session: Some(s.session_id),
        asked: s.ts,
        answered: s.ts,
        title: step_title(&s.tool, &about),
        detail: line(&format!("{} {}", s.tool, s.args), 500),
        outside: s.tainted,
        yes: Some(yes),
        local: is_local(&s.provider),
    })
}

fn from_waiting(p: ParkedApproval) -> Option<Question> {
    if ALSO_LOGGED.contains(&p.origin.as_str()) || [Effect::SensitiveRead.label(), Effect::SensitiveWrite.label()].contains(&p.risk.as_str()) {
        return None;
    }
    let yes = match (p.status.as_str(), &p.result) {
        ("new", _) => None,
        ("approved" | "failed", _) => Some(true),
        // With a note, Heron closed it by itself.
        ("dismissed", None) => Some(false),
        _ => return None,
    };
    let about = if p.summary.trim().is_empty() { about(&p.args) } else { line(&p.summary, 160) };
    Some(Question {
        id: format!("wait-{}", p.id),
        kind: kind_of(&p.tool),
        session: Some(p.session_id),
        asked: p.ts,
        answered: p.ts,
        title: step_title(&p.tool, &about),
        // The whole text is cleaned before it is cut, so no half of a secret is left.
        detail: line(&format!("{} {} {}", p.tool, redact_secrets(&p.args), p.detail), 500),
        outside: p.tainted,
        yes,
        local: false,
    })
}

/// Every question that can be guessed or learned from, newest first.
pub fn all(store: &Store) -> Result<Vec<Question>> {
    let mut out: Vec<Question> = store.list_cards(false, KEEP)?.into_iter().filter_map(from_card).collect();
    out.extend(store.asked_steps(KEEP)?.into_iter().filter_map(from_step));
    out.extend(store.waited_approvals(KEEP)?.into_iter().filter_map(from_waiting));
    out.sort_by(|a, b| b.asked.cmp(&a.asked).then_with(|| b.id.cmp(&a.id)));
    out.truncate(KEEP);
    Ok(out)
}

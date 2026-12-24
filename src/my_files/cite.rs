//! From the marks in a reply to its sources. The marks stay in the saved conversation, where the
//! model needs them for the next question. Everyone else gets numbers, and the passage behind each.

use super::Index;
use regex::Regex;
use serde::Serialize;
use std::path::Path;
use std::sync::OnceLock;

/// What stands above the sources in a reply that is only text.
pub const LIST_TITLE: &str = "\n\nFrom your files:\n";

/// One source of a reply.
#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Source {
    /// Its number in this reply, from 1.
    pub number: usize,
    /// Its mark in the conversation, to ask for it by.
    pub mark: i64,
    /// The file's path inside the chosen folder.
    pub name: String,
    /// Where it stands: "page 3". Empty when the format has no such place.
    pub place: String,
    pub heading: String,
    /// The passage. Empty once the owner removed its folder.
    pub quote: String,
    pub path: String,
}

impl Source {
    pub fn label(&self) -> String {
        match (self.place.as_str(), self.heading.as_str()) {
            ("", "") => self.name.clone(),
            // A Word file has no fixed pages. Its heading says where to look.
            ("", heading) => format!("{}, “{heading}”", self.name),
            (place, _) => format!("{}, {place}", self.name),
        }
    }
}

/// `[f3]`, and the ways a model writes two at once: `[f3, f4]`.
fn marks() -> &'static Regex {
    static MARKS: OnceLock<Regex> = OnceLock::new();
    MARKS.get_or_init(|| Regex::new(r"(?i)([ \t]*)\[(f\d{1,6}(?:\s*[,;]\s*f?\d{1,6})*)\]").unwrap())
}

/// `[1]` that the model wrote itself, perhaps from a document, would look like one of the numbers
/// Heron gives. It becomes `(1)`. The words of a link keep theirs.
fn plain_numbers(text: &str) -> std::borrow::Cow<'_, str> {
    static NUMBERS: OnceLock<Regex> = OnceLock::new();
    NUMBERS.get_or_init(|| Regex::new(r"\\?\[(\d{1,6})\\?\](\(?)").unwrap()).replace_all(text, |m: &regex::Captures| if m[2].is_empty() { format!("({})", &m[1]) } else { m[0].to_string() })
}

/// Whether all of a text is one mark, in its brackets or without them.
pub fn is_mark(text: &str) -> bool {
    text.trim().trim_matches(['[', ']']).strip_prefix(['f', 'F']).is_some_and(|n| !n.is_empty() && n.bytes().all(|b| b.is_ascii_digit()))
}

/// Text from a file, with anything that looks like a mark changed, so a document cannot pose as
/// another one.
pub fn unmarked(text: &str) -> std::borrow::Cow<'_, str> {
    marks().replace_all(text, "$1($2)")
}

/// A reply as it is shown: marks as numbers, and the sources they stand for. None when it has no
/// marks to turn. A mark this conversation was never given is taken out.
pub fn cited(home: &Path, session: &str, text: &str) -> Option<(String, Vec<Source>)> {
    if !marks().is_match(text) {
        return None;
    }
    let index = Index::existing(home).ok().flatten()?;
    // `[f1]` in a conversation that never saw a file is only text.
    if !index.was_shown_any(session).ok()? {
        return None;
    }
    let mut sources: Vec<Source> = vec![];
    let mut out = String::with_capacity(text.len());
    let mut fenced = false;
    for line in text.split_inclusive('\n') {
        let fence = line.trim_start().starts_with("```");
        fenced ^= fence;
        if fenced || fence {
            out.push_str(line);
            continue;
        }
        // Every other part of a line split at ` is code.
        for (i, part) in line.split('`').enumerate() {
            if i > 0 {
                out.push('`');
            }
            if i % 2 == 1 {
                out.push_str(part);
                continue;
            }
            out.push_str(&marks().replace_all(&plain_numbers(part), |m: &regex::Captures| {
                let numbers: Vec<usize> = m[2]
                    .split([',', ';'])
                    .filter_map(|n| n.trim().trim_start_matches(['f', 'F']).parse().ok())
                    .filter_map(|mark| number(&index, session, mark, &mut sources))
                    .collect();
                if numbers.is_empty() {
                    return String::new();
                }
                format!("{}{}", &m[1], numbers.iter().map(|n| format!("[{n}]")).collect::<String>())
            }));
        }
    }
    Some((out, sources))
}

fn number(index: &Index, session: &str, mark: i64, sources: &mut Vec<Source>) -> Option<usize> {
    if let Some(known) = sources.iter().find(|s| s.mark == mark) {
        return Some(known.number);
    }
    let hit = index.marked(session, mark).ok().flatten()?;
    let number = sources.len() + 1;
    sources.push(Source { number, mark, name: hit.name, place: hit.place, heading: hit.heading, quote: hit.text, path: hit.path });
    Some(number)
}

/// A reply for a place that shows only text (a phone chat, the terminal, a notice), with its sources
/// listed below it.
pub fn plain(home: &Path, session: &str, text: &str) -> String {
    match cited(home, session, text) {
        None => text.to_string(),
        Some((text, sources)) if sources.is_empty() => text,
        Some((text, sources)) => {
            let list: Vec<String> = sources.iter().map(|s| format!("[{}] {}", s.number, s.label())).collect();
            format!("{}{LIST_TITLE}{}", text.trim_end(), list.join("\n"))
        }
    }
}

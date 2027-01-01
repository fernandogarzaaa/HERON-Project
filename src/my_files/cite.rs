//! From the marks in a reply to its sources. The marks stay in the saved conversation, where the
//! model needs them for the next question. Everyone else gets numbers, and the passage behind each.

use super::Index;
use crate::llm::Message;
use regex::Regex;
use serde::Serialize;
use std::path::{Path, PathBuf};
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
    cited_after(home, session, text, 0)
}

/// The same, with numbers that follow the `before` sources that earlier parts of the reply have.
fn cited_after(home: &Path, session: &str, text: &str, before: usize) -> Option<(String, Vec<Source>)> {
    if !marks().is_match(text) {
        return None;
    }
    let index = Index::existing(home).ok().flatten()?;
    // `[f1]` in a conversation that never saw a file is only text.
    if !index.was_shown_any(session).ok()? {
        return None;
    }
    parse(&index, session, text, before)
}

pub fn saved(cfg: &crate::config::Config, session: &str, text: &str) -> Option<(String, Vec<Source>)> {
    if !marks().is_match(text) {
        return None;
    }
    let index = Index::existing(&cfg.home).ok().flatten()?;
    if !index.was_shown_any(session).ok()? {
        return None;
    }
    let (text, mut sources) = parse(&index, session, text, 0)?;
    for source in &mut sources {
        if !index.marked(session, source.mark).ok().flatten().is_some_and(|hit| super::sync::available(cfg, &index, &hit)) {
            source.quote.clear();
            source.heading.clear();
            source.path.clear();
        }
    }
    Some((text, sources))
}

pub fn was_cited(index: &Index, session: &str, mark: i64, messages: &[Message]) -> bool {
    messages.iter().rev().filter(|m| m.role == "assistant" && marks().is_match(m.text())).any(|m| {
        parse(index, session, m.text(), 0).is_some_and(|(_, sources)| sources.iter().any(|s| s.mark == mark))
    })
}

fn parse(index: &Index, session: &str, text: &str, before: usize) -> Option<(String, Vec<Source>)> {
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
                    .filter_map(|mark| number(index, session, mark, before, &mut sources))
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

fn number(index: &Index, session: &str, mark: i64, before: usize, sources: &mut Vec<Source>) -> Option<usize> {
    if let Some(known) = sources.iter().find(|s| s.mark == mark) {
        return Some(known.number);
    }
    let hit = index.marked(session, mark).ok().flatten()?;
    let number = before + sources.len() + 1;
    sources.push(Source { number, mark, name: hit.name, place: hit.place, heading: hit.heading, quote: hit.text, path: hit.path });
    Some(number)
}

/// The sources of what was written so far in this turn. A reply with steps in it is several messages,
/// and its numbers go on from one to the next.
fn so_far(home: &Path, session: &str, messages: &[Message]) -> Vec<Source> {
    let start = messages.iter().rposition(|m| m.role == "user").map_or(0, |i| i + 1);
    let mut all = vec![];
    for m in messages[start..].iter().filter(|m| m.role == "assistant") {
        all.extend(cited_after(home, session, m.text(), all.len()).map(|(_, own)| own).unwrap_or_default());
    }
    all
}

/// Whether this conversation was given any passage, and so may have marks.
pub fn has_marks(home: &Path, session: &str) -> bool {
    Index::existing(home).ok().flatten().is_some_and(|index| index.was_shown_any(session).unwrap_or(false))
}

/// The last message of a finished reply as it is shown, with the sources of the whole reply. None
/// when the reply has none.
pub fn reply(home: &Path, session: &str, messages: &[Message]) -> Option<(String, Vec<Source>)> {
    let last = messages.iter().rposition(|m| m.role == "assistant" && !m.text().is_empty())?;
    let mut sources = so_far(home, session, &messages[..last]);
    let text = match cited_after(home, session, messages[last].text(), sources.len()) {
        Some((text, own)) => {
            sources.extend(own);
            text
        }
        None if sources.is_empty() => return None,
        None => messages[last].text().to_string(),
    };
    Some((text, sources))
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

/// The text of a reply while it is written, with marks already turned into the numbers of the
/// finished reply. A part that may become a mark waits until it is clear.
pub struct Live {
    home: PathBuf,
    session: String,
    before: usize,
    raw: String,
    /// How much of `raw` was handed on, and what it was handed on as.
    done: usize,
    shown: String,
}

impl Live {
    /// None when this conversation has no marks, so nothing in it needs to wait.
    pub fn start(home: &Path, session: &str, messages: &[Message]) -> Option<Live> {
        has_marks(home, session).then(|| Live { home: home.into(), session: session.into(), before: so_far(home, session, messages).len(), raw: String::new(), done: 0, shown: String::new() })
    }

    /// The next part of the reply, as it is shown.
    pub fn add(&mut self, text: &str) -> String {
        static OPEN: OnceLock<Regex> = OnceLock::new();
        let open = OPEN.get_or_init(|| Regex::new(r"[ \t]*\\?\[[fF\d,; ]{0,200}\\?\]?$|[ \t]*\\?$").unwrap());
        self.raw.push_str(text);
        let part = &self.raw[self.done..];
        let ready = open.find(part).map_or(part.len(), |m| m.start());
        self.show(self.done + ready)
    }

    /// What still waited when the reply ended.
    pub fn end(&mut self) -> String {
        self.show(self.raw.len())
    }

    fn show(&mut self, to: usize) -> String {
        let part = &self.raw[self.done..to];
        let more = if !part.contains('[') {
            part.to_string()
        } else {
            match cited_after(&self.home, &self.session, &self.raw[..to], self.before) {
                None => part.to_string(),
                // The space before a mark that was taken out may have been shown already.
                Some((all, _)) => {
                    let more = match all.strip_prefix(&self.shown).or_else(|| all.strip_prefix(self.shown.trim_end())) {
                        Some(more) => more.to_string(),
                        None => all.get(self.shown.len()..).unwrap_or(part).to_string(),
                    };
                    (self.done, self.shown) = (to, all);
                    return more;
                }
            }
        };
        self.done = to;
        self.shown.push_str(&more);
        more
    }
}

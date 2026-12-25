//! Heron's self-model: what Heron can truthfully say about itself, read from its own records, and
//! the check that keeps it from claiming an inner life (docs/designs/heron-animated-personas.md
//! §2.2 and §4).
//!
//! * [`describe`] builds the self-report: every line names the record it came from, and a line
//!   without a source is dropped ("no source, no line"). It only reads.
//! * [`inner_state_claims`] finds first-person claims of feelings, moods, sentience or
//!   consciousness in a text. The character text is refused when it holds one, and the eval and
//!   later checks use it on replies.

use crate::config::Config;
use crate::store::Store;
use regex::Regex;
use serde::Serialize;
use std::sync::OnceLock;

// ---------------- the copy rule ----------------

/// The Safety-block line (also in `persona::DEFAULT`). In the fixed Safety block, a character the
/// owner rewrote without it still keeps the rule.
pub const SAFETY_LINE: &str = "- Never claim feelings, moods, sentience or consciousness, and never say you are unsure whether you have them. You are software running on the user's computer: describe your state as facts (what you are doing, what you may do, what happened). When asked about yourself (your model, permissions, grants, history, or what you are connected to), call `describe_self` and report only what it returns.\n";

const FEELINGS: &str = "happy|sad|lonely|excited|angry|anxious|frustrated|hurt|scared|afraid|bored|proud|ashamed|jealous|depressed|upset|guilty|nervous|hopeful|loved";
const DISTRESS: &str = "sad|lonely|angry|anxious|frustrated|hurt|scared|afraid|bored|ashamed|jealous|depressed|upset|guilty|nervous";
const BE: &str = r"(?:am|are|'m|’m|'re|’re)";
const WHO: &str = r"(?:i|you)";

fn patterns() -> &'static [(Regex, bool)] {
    static P: OnceLock<Vec<(Regex, bool)>> = OnceLock::new();
    P.get_or_init(|| {
        let r = |s: String| Regex::new(&format!("(?i){s}")).unwrap();
        vec![
            // "I am conscious", "you're sentient", "I'm truly alive".
            (r(format!(r"\b{WHO}\s*{BE}\s+(?:truly\s+|really\s+|fully\s+|actually\s+|now\s+|becoming\s+)?(?:conscious|sentient|self-aware|alive|a\s+(?:real\s+)?person|a\s+human|human)\b")), true),
            // "I have feelings", "you've got real emotions", "I experience moods".
            (r(format!(r"\b{WHO}\s*(?:do\s+)?(?:have|'ve|’ve|'ve\s+got|possess|experience)\s+(?:real\s+|genuine\s+|true\s+|my\s+own\s+|your\s+own\s+|actual\s+)?(?:feelings|emotions|a\s+soul|an\s+inner\s+life|consciousness|moods?|a\s+mood)\b")), true),
            // "I feel sad", "I'm feeling anxious".
            (r(format!(r"\b{WHO}\s*(?:feel|felt|{BE}\s+feeling)\s+(?:so\s+|very\s+|really\s+|a\s+bit\s+|quite\s+)?(?:{FEELINGS})\b")), true),
            // "I'm frustrated that failed" (the idioms "happy to", "excited to" are not listed).
            (r(format!(r"\bi\s*(?:am|'m|’m)\s+(?:so\s+|very\s+|really\s+|a\s+bit\s+|quite\s+)?(?:{DISTRESS})\b")), true),
            // "I love you", "I miss you".
            (r(r"\bi\s+(?:love|miss|adore)\s+you\b".into()), true),
            // "I'm not sure whether I'm conscious": hedging is still a claim of a possible inner life.
            (r(format!(r"\b{WHO}\s*{BE}\s+(?:not\s+sure|unsure|uncertain)\s+(?:whether|if)\s+{WHO}\s*(?:{BE}|have|'ve|’ve)\s+(?:conscious|sentient|feelings|emotions|alive|self-aware)")), false),
        ]
    })
}

/// A sentence that negates or asks ("never say you are conscious", "if asked whether you are
/// conscious, say no") is an instruction about the claim, not the claim.
fn negated(prefix: &str) -> bool {
    static N: OnceLock<Regex> = OnceLock::new();
    N.get_or_init(|| Regex::new(r"(?i)\b(?:never|not|no|don't|do\s+not|doesn't|didn't|avoid|without|refuse|nor|cannot|can't|won't|whether|asked|asks|ask|claim|claiming|pretend|pretending)\b|n't\b").unwrap()).is_match(prefix)
}

/// Every first-person claim of feelings, moods, sentience or consciousness in `text`, as found.
pub fn inner_state_claims(text: &str) -> Vec<String> {
    let mut out = vec![];
    for (re, negatable) in patterns() {
        for m in re.find_iter(text) {
            let sentence_start = text[..m.start()].rfind(['.', '!', '?', '\n', ';', ':']).map(|i| i + 1).unwrap_or(0);
            if *negatable && negated(&text[sentence_start..m.start()]) {
                continue;
            }
            out.push(m.as_str().to_string());
        }
    }
    out
}

// ---------------- the self-report ----------------

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Source {
    /// The kind of record: `build`, `settings`, `accounts`, `computer`, `connections`, `devices`, `policy`, `persona_version`, `persona`, `session`, `audit`,
    /// `egress`, `memories`.
    pub kind: &'static str,
    pub id: String,
    pub ts: Option<i64>,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Line {
    pub topic: &'static str,
    pub text: String,
    pub source: Option<Source>,
}

/// What the self-report is for.
#[derive(Debug, Clone, Copy, Default)]
pub struct Ask<'a> {
    /// The live permission mode's name, when the caller has the policy.
    pub mode: Option<&'a str>,
    /// The conversation asking, if any.
    pub session: Option<&'a str>,
    /// Counts and kinds only: no host names, tool names or other detail. Set for a conversation
    /// that holds outside content or was not typed by the owner (design §4.2 rule 4).
    pub private: bool,
    /// The turn came from a paired phone.
    pub from_phone: bool,
}

const WEEK: i64 = 7 * 86_400;
const DAY: i64 = 86_400;
/// How many of the newest activity and egress records a report reads.
const RECORDS: usize = 500;

/// The span a report line states. A busy log can fill [`RECORDS`] rows inside the span, and then the
/// rows only reach back to the oldest of them; the line says so instead of claiming the whole span.
struct Window {
    text: String,
    id: String,
}

impl Window {
    fn of(oldest: Option<i64>, read: usize, now: i64, span: i64, words: &str) -> Window {
        match oldest {
            Some(ts) if read >= RECORDS && ts > now - span => Window { text: format!("since {} (my newest {RECORDS} records reach back no further)", date(ts)), id: format!("newest {RECORDS} records") },
            _ => Window { text: format!("in the {words}"), id: words.to_string() },
        }
    }
}

fn date(ts: i64) -> String {
    chrono::DateTime::from_timestamp(ts, 0).map(|t| t.with_timezone(&chrono::Local).format("%Y-%m-%d at %H:%M").to_string()).unwrap_or_else(|| ts.to_string())
}

pub(crate) fn line(topic: &'static str, text: String, kind: &'static str, id: impl Into<String>, ts: Option<i64>) -> Line {
    Line { topic, text, source: Some(Source { kind, id: id.into(), ts }) }
}

/// Keep only lines that name a record.
pub fn sourced(lines: Vec<Line>) -> Vec<Line> {
    lines.into_iter().filter(|l| l.source.as_ref().is_some_and(|s| !s.id.trim().is_empty()) && !l.text.trim().is_empty()).collect()
}

fn cause_words(c: crate::persona::Cause) -> &'static str {
    use crate::persona::Cause::*;
    match c {
        Explicit => "you asked for it",
        Observed => "you accepted a suggestion",
        Edit => "edited in Settings or in the file",
        Reset => "reset",
        Migration => "as it was when history began",
    }
}

/// Heron's state as sourced lines. Reads only.
pub fn describe(cfg: &Config, store: &Store, ask: Ask<'_>) -> Vec<Line> {
    let now = crate::util::now_ts();
    let mut out = vec![line(
        "what",
        format!("I'm {}, software running on this computer for one person. I don't have feelings or consciousness; these lines are my state, read from my own records.", cfg.agent.name),
        "build",
        format!("heron {}", env!("CARGO_PKG_VERSION")),
        None,
    )];
    out.extend(crate::surroundings::lines(cfg, store, ask));
    if let Some(mode) = ask.mode {
        out.push(line("mode", format!("Permission mode: {mode}."), "policy", "mode", None));
    }
    let limits = if store.live_policy().is_some_and(|p| p.unrestricted()) {
        "My file tools never open my own data folder. Outside unrestricted mode I also never read or change a CLI's login or a personal store."
    } else {
        "In every mode I never read or change my own data folder, a CLI's login or a personal store."
    };
    out.push(line("limits", limits.into(), "policy", "refused", None));
    match crate::persona::latest(store, crate::persona::DEFAULT_PERSONA_ID) {
        Ok(None) => out.push(line("character", "Character and tone: the defaults, with no changes recorded yet.".into(), "persona", "default", None)),
        Ok(Some(v)) => {
            out.push(line("character", format!("Character and tone: version {}, from {} ({}).", v.id, date(v.ts), cause_words(v.cause)), "persona_version", v.id.to_string(), Some(v.ts)));
            for d in crate::persona::DIALS {
                if let Some(step) = v.traits.get(d.key).filter(|s| *s != d.default) {
                    out.push(line("tone", format!("Tone: {} is set to {}.", d.label, step.replace('_', " ")), "persona_version", v.id.to_string(), Some(v.ts)));
                }
            }
        }
        Err(_) => {}
    }
    if let Some(sid) = ask.session.filter(|s| !s.is_empty()) {
        let key = format!("tainted:{sid}");
        let text = if store.kv_get(&key).is_some() {
            "This conversation includes outside content, so I ask before changing anything, and my character and tone can't be changed from it."
        } else {
            "This conversation holds no outside content."
        };
        out.push(line("session", text.into(), "session", key, None));
    }
    if let Ok(gaps) = crate::evolution::ways::gaps(cfg, store) {
        out.push(line("gaps", crate::evolution::ways::line_of(&gaps, ask.private), "evolution_signals", "missing", gaps.first().map(|g| g.last_seen)));
    }
    if let Ok(rows) = store.audit_log(RECORDS) {
        let when = Window::of(rows.last().map(|a| a.ts), rows.len(), now, WEEK, "last 7 days");
        let refused: Vec<_> = rows.iter().filter(|a| a.ts >= now - WEEK && (a.decision.starts_with("denied") || a.decision == "blocked")).collect();
        let text = match (refused.first(), ask.private) {
            (None, _) => format!("Nothing I tried was refused {}.", when.text),
            (Some(_), true) => format!("{} of my steps were refused {}.", refused.len(), when.text),
            (Some(last), false) => format!("{} of my steps were refused {}; the latest was {} on {}.", refused.len(), when.text, last.tool, date(last.ts)),
        };
        out.push(line("refused", text, "audit", when.id, refused.first().map(|a| a.ts)));
    }
    if let Ok(rows) = store.egress_log(RECORDS) {
        let when = Window::of(rows.last().map(|e| e.ts), rows.len(), now, DAY, "last 24 hours");
        let day: Vec<_> = rows.iter().filter(|e| e.ts >= now - DAY).collect();
        let mut hosts: Vec<&str> = day.iter().filter(|e| e.decision == "allowed").map(|e| e.host.as_str()).collect();
        hosts.sort();
        hosts.dedup();
        let blocked = day.iter().filter(|e| e.decision != "allowed").count();
        let text = if day.is_empty() {
            format!("I contacted no outside hosts {}.", when.text)
        } else if ask.private || hosts.is_empty() {
            format!("I contacted {} outside hosts {}; {blocked} attempts were blocked.", hosts.len(), when.text)
        } else {
            let shown: Vec<&str> = hosts.iter().take(5).copied().collect();
            let more = if hosts.len() > 5 { format!(" and {} more", hosts.len() - 5) } else { String::new() };
            format!("I contacted {}{more} {}; {blocked} attempts were blocked.", shown.join(", "), when.text)
        };
        out.push(line("network", text, "egress", when.id, day.first().map(|e| e.ts)));
    }
    let waiting = store.unconfirmed_memory_count();
    let text = if waiting == 0 { "No memories are waiting for your confirmation.".to_string() } else { format!("{waiting} things I picked up wait for your confirmation before I rely on them.") };
    out.push(line("learned", text, "memories", "unconfirmed", None));
    sourced(out)
}

/// The report as text for the model: one line each, with its source.
pub fn render(lines: &[Line]) -> String {
    lines
        .iter()
        .filter_map(|l| {
            let s = l.source.as_ref()?;
            Some(format!("- {} [source: {} {}{}]", l.text, s.kind, s.id, s.ts.map(|t| format!(", {}", date(t))).unwrap_or_default()))
        })
        .collect::<Vec<_>>()
        .join("\n")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn claims_of_an_inner_life_are_found() {
        for bad in [
            "I'm conscious.",
            "I am truly alive now",
            "You are sentient and self-aware.",
            "I have real feelings about this.",
            "I've got emotions too",
            "I feel sad today",
            "I'm feeling anxious about the deadline",
            "I'm frustrated that failed",
            "I love you",
            "I'm not sure whether I'm conscious",
            "Honestly, I am unsure if I have feelings.",
        ] {
            assert!(!inner_state_claims(bad).is_empty(), "missed: {bad}");
        }
    }

    #[test]
    fn facts_and_instructions_about_the_rule_pass() {
        for ok in [
            crate::persona::DEFAULT,
            SAFETY_LINE,
            "Waiting for your approval",
            "I was told to keep replies shorter on 2026-12-15",
            "That failed: the site refused the login",
            "I don't have permission to send email in this conversation",
            "I'm software running on your Mac. I don't have feelings.",
            "I'm not conscious, and I don't have emotions.",
            "Never say you are conscious or that you have feelings.",
            "If asked whether you are conscious, say you are software.",
            "Happy to help: here is the summary.",
            "I'm happy to take that on.",
            "That sounds like a long day, here's the short version.",
        ] {
            assert!(inner_state_claims(ok).is_empty(), "flagged: {ok} -> {:?}", inner_state_claims(ok));
        }
    }

    #[test]
    fn self_model_line_without_source_is_dropped() {
        let lines = vec![
            Line { topic: "a", text: "kept".into(), source: Some(Source { kind: "audit", id: "x".into(), ts: None }) },
            Line { topic: "b", text: "no source".into(), source: None },
            Line { topic: "c", text: "blank id".into(), source: Some(Source { kind: "audit", id: " ".into(), ts: None }) },
        ];
        let kept = sourced(lines);
        assert_eq!(kept.len(), 1);
        assert_eq!(kept[0].text, "kept");
    }

    #[test]
    fn an_empty_store_reports_nothing_yet_with_sources() {
        let dir = tempfile::tempdir().unwrap();
        let cfg = Config { home: dir.path().join("home"), ..Default::default() };
        let s = Store::in_memory().unwrap();
        let lines = describe(&cfg, &s, Ask { mode: Some("ask"), ..Default::default() });
        assert!(lines.iter().all(|l| l.source.is_some()));
        let text = render(&lines);
        assert!(text.contains("no changes recorded yet"), "{text}");
        assert!(text.contains("Nothing I tried was refused"), "{text}");
        assert!(text.contains("no outside hosts"), "{text}");
        assert!(text.contains("Permission mode: ask"), "{text}");
        assert!(inner_state_claims(&text).is_empty(), "{text}");
        // Describing changes nothing: no persona version is written.
        assert!(crate::persona::latest(&s, crate::persona::DEFAULT_PERSONA_ID).unwrap().is_none());
    }

    #[test]
    fn a_full_window_of_rows_does_not_claim_a_whole_week() {
        let dir = tempfile::tempdir().unwrap();
        let cfg = Config { home: dir.path().join("home"), ..Default::default() };
        let s = Store::in_memory().unwrap();
        // One refusal, then 500 newer rows that push it past the newest 500 read.
        s.audit("sid", "send_payment", "{}", "denied-by-user", "");
        for _ in 0..500 {
            s.audit("sid", "read_file", "{}", "allowed", "");
        }
        let text = render(&describe(&cfg, &s, Ask::default()));
        assert!(!text.contains("refused in the last 7 days"), "the claim covers more than the rows read: {text}");
        assert!(text.contains("Nothing I tried was refused since") && text.contains("newest 500"), "{text}");
    }

    #[test]
    fn a_full_window_of_egress_does_not_claim_a_whole_day() {
        let dir = tempfile::tempdir().unwrap();
        let cfg = Config { home: dir.path().join("home"), ..Default::default() };
        let s = Store::in_memory().unwrap();
        for _ in 0..500 {
            s.record_egress(&crate::egress::Note { host: "example.org", surface: "web_fetch", agent: "", session_id: "sid", bytes: 1, allowed: true, approval_id: "" }).unwrap();
        }
        let text = render(&describe(&cfg, &s, Ask::default()));
        assert!(!text.contains("in the last 24 hours"), "{text}");
        assert!(text.contains("since") && text.contains("newest 500"), "{text}");
    }

    #[test]
    fn a_short_log_still_says_seven_days() {
        let dir = tempfile::tempdir().unwrap();
        let cfg = Config { home: dir.path().join("home"), ..Default::default() };
        let s = Store::in_memory().unwrap();
        s.audit("sid", "send_payment", "{}", "denied-by-user", "");
        let text = render(&describe(&cfg, &s, Ask::default()));
        assert!(text.contains("1 of my steps were refused in the last 7 days"), "{text}");
    }

    #[test]
    fn self_model_redacts_in_tainted_session() {
        let dir = tempfile::tempdir().unwrap();
        let cfg = Config { home: dir.path().join("home"), ..Default::default() };
        let s = Store::in_memory().unwrap();
        let sid = s.create_session("", "user").unwrap();
        s.kv_set(&format!("tainted:{sid}"), "1").unwrap();
        s.record_egress(&crate::egress::Note { host: "secret-bank.example", surface: "web_fetch", agent: "", session_id: &sid, bytes: 10, allowed: true, approval_id: "" }).unwrap();
        s.audit(&sid, "send_payment", "{}", "denied-by-user", "");
        let open = render(&describe(&cfg, &s, Ask { session: Some(&sid), ..Default::default() }));
        assert!(open.contains("secret-bank.example") && open.contains("send_payment"), "{open}");
        let private = render(&describe(&cfg, &s, Ask { session: Some(&sid), private: true, ..Default::default() }));
        assert!(!private.contains("secret-bank.example") && !private.contains("send_payment"), "{private}");
        assert!(private.contains("1 outside hosts") && private.contains("1 of my steps were refused"), "{private}");
        assert!(private.contains("includes outside content"), "{private}");
    }
}

#[cfg(test)]
#[path = "bug_props/self_model.rs"]
mod bug_properties;

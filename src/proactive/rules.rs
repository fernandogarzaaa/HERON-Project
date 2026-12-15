//! "Don't suggest this again", and how the bar for speaking up moves with the owner's answers.
//! Rules apply twice: to evidence before the proposer call, and to cards after it, so a rule never
//! depends on the model obeying it.

use super::catalog::Kind;
use super::evidence::Evidence;
use crate::store::SuggestionRule;

pub const MAX_TOPIC_CHARS: usize = 60;

/// Whether `rule` stops a card of `kind` built on `e`.
pub fn blocks(rule: &SuggestionRule, kind: Kind, e: &Evidence) -> bool {
    let kind_ok = rule.kind == "*" || rule.kind == kind.as_str();
    if !kind_ok {
        return false;
    }
    match (rule.source.as_str(), rule.key.as_str()) {
        ("*", "*") => true,
        // A topic: matched case-insensitively against the subject or title.
        ("*", topic) => e.title.to_lowercase().contains(topic),
        (source, "*") => source == e.source.as_str(),
        (source, key) => source == e.source.as_str() && key.eq_ignore_ascii_case(&e.key),
    }
}

/// Left out before the proposer: every kind this item could lead is ruled out for it.
pub fn excluded(rules: &[SuggestionRule], e: &Evidence) -> bool {
    e.source.leads().iter().all(|k| rules.iter().any(|r| blocks(r, *k, e)))
}

/// Whether any rule stops a card of `kind` over these items.
pub fn card_blocked(rules: &[SuggestionRule], kind: Kind, items: &[&Evidence]) -> bool {
    items.iter().any(|e| rules.iter().any(|r| blocks(r, kind, e)))
}

/// A topic as the owner typed it, trimmed, lower case, at most 60 characters. None when empty.
pub fn topic(text: &str) -> Option<String> {
    let t: String = text.chars().filter(|c| !c.is_control()).collect::<String>().trim().to_lowercase();
    let t: String = t.chars().take(MAX_TOPIC_CHARS).collect();
    (!t.trim().is_empty() && t != "*").then(|| t.trim().to_string())
}

/// How sure the model must be before a card of `kind` is shown, from the owner's latest answers
/// (kind, approved), newest first. The last 10 of that kind once there are 4; otherwise the last 10
/// of all kinds. Mostly declined: pickier. Mostly approved: speak up more.
pub fn bar(kind: Kind, answers: &[(String, bool)]) -> f64 {
    let own: Vec<bool> = answers.iter().filter(|(k, _)| k == kind.as_str()).take(10).map(|(_, a)| *a).collect();
    let pick: Vec<bool> = if own.len() >= 4 { own } else { answers.iter().take(10).map(|(_, a)| *a).collect() };
    let rate = pick.iter().filter(|a| **a).count() as f64 / pick.len().max(1) as f64;
    if pick.len() >= 4 && rate < 0.3 {
        0.8
    } else if pick.len() >= 4 && rate > 0.7 {
        0.5
    } else {
        0.6
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::proactive::evidence::tests::{mail, meeting};

    pub(crate) fn rule(kind: &str, source: &str, key: &str) -> SuggestionRule {
        SuggestionRule { id: 1, kind: kind.into(), source: source.into(), key: key.into(), label: String::new(), origin: "card".into(), created_at: 0 }
    }

    #[test]
    fn never_rule_blocks_same_sender() {
        let news = mail("E1", 1, "news@example.com", "Weekly digest");
        let ana = mail("E2", 2, "ana@example.com", "Q3");
        let r = rule("draft_reply", "mail", "News@Example.com");
        assert!(blocks(&r, Kind::DraftReply, &news));
        assert!(!blocks(&r, Kind::DraftReply, &ana));
        assert!(!blocks(&r, Kind::PrepMeeting, &news), "a rule for one kind leaves the others");
        assert!(excluded(std::slice::from_ref(&r), &news));
        assert!(!excluded(&[r], &ana));
    }

    #[test]
    fn kind_and_topic_rules() {
        let m = mail("E1", 1, "bank@example.com", "Your Banking statement");
        let c = meeting("E2", 2, "Dentist", 9);
        assert!(blocks(&rule("prep_meeting", "*", "*"), Kind::PrepMeeting, &c));
        assert!(!excluded(&[rule("prep_meeting", "*", "*")], &m));
        let t = rule("*", "*", &topic("  BANKING ").unwrap());
        assert!(excluded(std::slice::from_ref(&t), &m));
        assert!(!excluded(std::slice::from_ref(&t), &c));
        assert!(card_blocked(&[t], Kind::PrepMeeting, &[&c, &m]), "a ruled-out item stops a card that cites it");
        assert_eq!(topic("   "), None);
        assert_eq!(topic("*"), None);
        assert_eq!(topic(&"x".repeat(100)).unwrap().len(), MAX_TOPIC_CHARS);
    }

    #[test]
    fn kind_bar_falls_back_to_global() {
        let a = |k: &str, yes: bool| (k.to_string(), yes);
        assert_eq!(bar(Kind::DraftReply, &[]), 0.6);
        // Too few of its own kind: all kinds count, and the owner mostly declines.
        let mixed = vec![a("draft_reply", false), a("prep_meeting", false), a("prep_meeting", false), a("prep_meeting", false)];
        assert_eq!(bar(Kind::DraftReply, &mixed), 0.8);
        // Enough of its own kind: only those count.
        let own = vec![a("draft_reply", true), a("draft_reply", true), a("prep_meeting", false), a("draft_reply", true), a("draft_reply", true)];
        assert_eq!(bar(Kind::DraftReply, &own), 0.5);
        assert_eq!(bar(Kind::PrepMeeting, &own), 0.5, "under four of its own: all answers, mostly yes");
    }
}

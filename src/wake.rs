//! An opt-in wake word. It runs on this computer: the words are compared here
//! and are not sent anywhere. Hearing the phrase opens listening. It never
//! approves an action, including when the next words are "yes".
//!
//! The phrase is matched as a prefix of the utterance, word by word, after lowercasing and
//! stripping punctuation, so "Heron, what's next?" matches "heron" and the rest, "what's next?",
//! is what gets forwarded. Hands-free listening at the desk uses the same rule for the agent's
//! name ([`strip_prefix`]).

use anyhow::{bail, Result};

/// What the wake word did with one utterance.
/// There is no approval variant. A spoken yes is an utterance, and the
/// approval function below refuses it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum WakeEvent {
    /// The setting is off, or the phrase was not said, so nothing opens.
    Ignore,
    /// The phrase was said alone. Listening is open. The phrase itself is not a turn.
    Open,
    /// Words to treat as a turn, never as an approval: what follows the phrase, or anything said
    /// once listening was already open.
    Turn(String),
}

pub fn check_phrase(phrase: &str) -> Result<()> {
    let phrase = phrase.trim();
    let spoken = plain(phrase);
    if spoken.chars().count() < 2 || phrase.chars().count() > 32 {
        bail!("the wake phrase must be 2 to 32 characters");
    }
    if !phrase
        .chars()
        .all(|c| c.is_ascii_alphabetic() || c == ' ' || c == '\'')
    {
        bail!("the wake phrase can use letters, spaces, and apostrophes only");
    }
    if matches!(
        spoken.as_str(),
        "yes" | "ok" | "okay" | "approve" | "allow" | "accept"
    ) {
        bail!("the wake phrase cannot be an approval word");
    }
    Ok(())
}

pub fn normalize(raw: &str) -> String {
    raw.split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
        .to_lowercase()
}

/// The words of `text`, lowercased, each with where it ends as a byte offset into `text`. A word is
/// a run of letters and digits. Apostrophes inside it, straight or curly, belong to it but are
/// dropped from the word, so "What's" is "whats" and a recognizer's spelling meets a synthesizer's.
/// Everything else, punctuation included, separates words.
pub fn words(text: &str) -> Vec<(String, usize)> {
    let mut out: Vec<(String, usize)> = Vec::new();
    let mut open = false;
    for (i, c) in text.char_indices() {
        let end = i + c.len_utf8();
        if c.is_alphanumeric() {
            if !open {
                out.push((String::new(), end));
                open = true;
            }
            if let Some((word, at)) = out.last_mut() {
                word.extend(c.to_lowercase());
                *at = end;
            }
        } else if open && (c == '\'' || c == '\u{2019}') {
            if let Some((_, at)) = out.last_mut() {
                *at = end;
            }
        } else {
            open = false;
        }
    }
    out
}

/// `text` lowercased, without punctuation, one space between words.
pub fn plain(text: &str) -> String {
    words(text)
        .into_iter()
        .map(|(word, _)| word)
        .collect::<Vec<_>>()
        .join(" ")
}

/// If `text` starts with `phrase` (whole words; case and punctuation ignored), what is left after
/// it, without the punctuation that separated them ("Heron, what's next?" gives "what's next?").
/// `Some("")` when the phrase is all there is. `None` when the text does not start with it, or the
/// phrase has no words: "heronimus" does not start with "heron".
pub fn strip_prefix(phrase: &str, text: &str) -> Option<String> {
    let wanted = words(phrase);
    let heard = words(text);
    if wanted.is_empty() || heard.len() < wanted.len() {
        return None;
    }
    if wanted.iter().zip(&heard).any(|(w, h)| w.0 != h.0) {
        return None;
    }
    let rest = &text[heard[wanted.len() - 1].1..];
    Some(
        rest.trim_start_matches(|c: char| !c.is_alphanumeric())
            .trim_end()
            .to_string(),
    )
}

/// Decide what one utterance does. `enabled` is the owner's opt-in.
/// `session_open` is true only after the phrase has already been heard.
pub fn consider(enabled: bool, phrase: &str, session_open: bool, words: &str) -> WakeEvent {
    if !enabled {
        return WakeEvent::Ignore;
    }
    let words = words.trim();
    if words.is_empty() {
        return WakeEvent::Ignore;
    }
    if session_open {
        return WakeEvent::Turn(words.to_string());
    }
    match strip_prefix(phrase, words) {
        None => WakeEvent::Ignore,
        Some(rest) if rest.is_empty() => WakeEvent::Open,
        Some(rest) => WakeEvent::Turn(rest),
    }
}

/// A wake word cannot approve. This is the only answer the wake path has.
pub fn approve_from_wake(words: &str) -> Result<()> {
    let _ = words;
    bail!("a wake word cannot approve an action");
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_phrase_that_no_words_can_match_is_refused() {
        for phrase in ["''", "' '", "a'", "'yes'", "o'k"] {
            assert!(check_phrase(phrase).is_err(), "{phrase}");
        }
        assert!(check_phrase("o'heron").is_ok());
    }

    #[test]
    fn wake_prefix_returns_remainder() {
        assert_eq!(
            strip_prefix("heron", "Heron, what's on my calendar?").as_deref(),
            Some("what's on my calendar?")
        );
        assert_eq!(
            strip_prefix("heron", "heron what's next").as_deref(),
            Some("what's next")
        );
        assert_eq!(
            strip_prefix("hey heron", "Hey Heron: call Dana").as_deref(),
            Some("call Dana"),
            "a phrase of two words"
        );
        // Only the start counts, and only whole words.
        assert_eq!(strip_prefix("heron", "tell heron to wait"), None);
        assert_eq!(strip_prefix("heron", "heronimus is a name"), None);
        assert_eq!(strip_prefix("heron", "heron's calendar"), None);
        assert_eq!(
            strip_prefix("hey heron", "heron"),
            None,
            "half a phrase is not the phrase"
        );
        assert_eq!(strip_prefix("", "heron, hi"), None, "no phrase matches nothing");
        assert_eq!(strip_prefix("heron", "what's next"), None);
        // The remainder keeps its own wording and punctuation.
        assert_eq!(
            strip_prefix("heron", "Heron - 3 o'clock, please.").as_deref(),
            Some("3 o'clock, please.")
        );
    }

    #[test]
    fn wake_prefix_strips_punctuation() {
        for heard in [
            "Heron, hi",
            "HERON! hi",
            "  heron...  hi",
            "\"Heron\" hi",
            "heron\u{2014}hi",
            "Heron;hi",
        ] {
            assert_eq!(strip_prefix("heron", heard).as_deref(), Some("hi"), "{heard:?}");
        }
        // An apostrophe is part of the word, in either form, so the spellings meet.
        assert_eq!(plain("What\u{2019}s  NEXT?!"), "whats next");
        assert_eq!(plain("what's next"), plain("What\u{2019}s next"));
        assert_eq!(
            strip_prefix("o'brien", "O\u{2019}Brien, hello").as_deref(),
            Some("hello")
        );
        assert_eq!(plain("..."), "", "nothing but punctuation has no words");
        assert_eq!(words("a'b").len(), 1);
        assert_eq!(
            words("'quoted'").len(),
            1,
            "a leading apostrophe separates, a trailing one belongs to the word"
        );
        // The offset cuts the original text, not a lowercased copy of it.
        assert_eq!(strip_prefix("ärger", "Ärger, hi").as_deref(), Some("hi"));
    }

    #[test]
    fn wake_phrase_alone_opens() {
        assert_eq!(strip_prefix("heron", "Heron.").as_deref(), Some(""));
        assert_eq!(consider(true, "heron", false, "Heron"), WakeEvent::Open);
        assert_eq!(consider(true, "heron", false, " heron, "), WakeEvent::Open);
        assert_eq!(
            consider(true, "hey heron", false, "Hey, Heron!"),
            WakeEvent::Open
        );
        // With words after it, the phrase is not a turn of its own: the rest is.
        assert_eq!(
            consider(true, "heron", false, "Heron, what's next?"),
            WakeEvent::Turn("what's next?".into())
        );
        assert_eq!(
            consider(true, "heron", false, "what's next"),
            WakeEvent::Ignore
        );
        assert_eq!(
            consider(false, "heron", false, "heron"),
            WakeEvent::Ignore,
            "the opt-in switch is respected"
        );
        assert_eq!(consider(true, "heron", false, "   "), WakeEvent::Ignore);
    }

    #[test]
    fn wake_prefix_cannot_approve() {
        assert!(check_phrase("heron").is_ok());
        assert!(check_phrase("yes").is_err());
        assert!(check_phrase("Okay").is_err());
        assert_eq!(consider(false, "heron", false, "heron"), WakeEvent::Ignore);
        assert_eq!(
            consider(true, "heron", false, "approve the payment"),
            WakeEvent::Ignore
        );
        assert_eq!(
            consider(true, "heron", true, "yes"),
            WakeEvent::Turn("yes".into())
        );
        // An approval word after the phrase is words for a turn, never an approval.
        assert_eq!(
            consider(true, "heron", false, "Heron, yes, approve it"),
            WakeEvent::Turn("yes, approve it".into())
        );
        for words in ["yes", "heron", "Heron, yes", "approve"] {
            let err = approve_from_wake(words).unwrap_err();
            assert!(err.to_string().contains("cannot approve"), "{words:?}");
        }
    }
}

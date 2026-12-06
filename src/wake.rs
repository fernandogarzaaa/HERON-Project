//! An opt-in wake word. It runs on this computer: the words are compared here
//! and are not sent anywhere. Hearing the phrase opens listening. It never
//! approves an action, including when the next words are "yes".

use anyhow::{bail, Result};

/// What the wake word did with one utterance.
/// There is no approval variant. A spoken yes is an utterance, and the
/// approval function below refuses it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum WakeEvent {
    /// The setting is off, or the phrase was not said, so nothing opens.
    Ignore,
    /// The phrase was said. Listening is open. The phrase itself is not a turn.
    Open,
    /// Listening was already open. These words are a turn, not an approval.
    Turn(String),
}

pub fn check_phrase(phrase: &str) -> Result<()> {
    let phrase = phrase.trim();
    let len = phrase.chars().count();
    if !(2..=32).contains(&len) {
        bail!("the wake phrase must be 2 to 32 characters");
    }
    if !phrase
        .chars()
        .all(|c| c.is_ascii_alphabetic() || c == ' ' || c == '\'')
    {
        bail!("the wake phrase can use letters, spaces, and apostrophes only");
    }
    if matches!(
        normalize(phrase).as_str(),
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
    if !session_open {
        return if normalize(words) == normalize(phrase) {
            WakeEvent::Open
        } else {
            WakeEvent::Ignore
        };
    }
    WakeEvent::Turn(words.to_string())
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
    fn the_phrase_opens_listening_and_cannot_approve() {
        assert!(check_phrase("heron").is_ok());
        assert!(check_phrase("yes").is_err());
        assert_eq!(consider(false, "heron", false, "heron"), WakeEvent::Ignore);
        assert_eq!(
            consider(true, "heron", false, "approve the payment"),
            WakeEvent::Ignore
        );
        assert_eq!(consider(true, "heron", false, "Heron"), WakeEvent::Open);
        assert_eq!(
            consider(true, "heron", true, "yes"),
            WakeEvent::Turn("yes".into())
        );
        let err = approve_from_wake("yes").unwrap_err();
        assert!(err.to_string().contains("cannot approve"));
        let err = approve_from_wake("heron").unwrap_err();
        assert!(err.to_string().contains("cannot approve"));
    }
}

//! What Heron said out loud, kept so it can tell its own voice from the owner's. After each
//! sentence, whatever engine spoke it, the Mac app reports it to `POST /api/voice/played`. The core
//! keeps the last [`KEEP`] sentences, in memory only: nothing here reaches `heron.db`, a log or the
//! audit trail. The echo drop for hands-free transcripts reads them (a transcript that matches one
//! of them is Heron's own speech coming back through the microphone).

use std::collections::VecDeque;
use std::sync::Mutex;

/// How many spoken sentences are kept.
pub const KEEP: usize = 3;

/// The longest sentence the played route takes; the speak route takes no more text than this.
pub const MAX_PLAYED_CHARS: usize = 2_000;

/// One sentence Heron said, and when, on the host clock ([`super::clock`]).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Played {
    pub text: String,
    pub start_ms: i64,
    pub end_ms: i64,
}

/// The last [`KEEP`] sentences Heron said, oldest first.
#[derive(Debug, Default)]
pub struct PlayedStore {
    sentences: Mutex<VecDeque<Played>>,
}

impl PlayedStore {
    /// Check and read a `POST /api/voice/played` body. The error is the message for a 400.
    pub fn parse(body: &serde_json::Value) -> std::result::Result<Played, String> {
        #[derive(serde::Deserialize)]
        #[serde(deny_unknown_fields)]
        struct Wire {
            text: String,
            start_ms: i64,
            end_ms: i64,
        }
        let wire: Wire = serde_json::from_value(body.clone()).map_err(|e| format!("malformed played report: {e}"))?;
        let text = wire.text.trim().to_string();
        if text.is_empty() {
            return Err("text is empty".into());
        }
        if text.chars().count() > MAX_PLAYED_CHARS {
            return Err(format!("text is over {MAX_PLAYED_CHARS} characters"));
        }
        if wire.end_ms < wire.start_ms {
            return Err("the sentence ends before it starts".into());
        }
        Ok(Played { text, start_ms: wire.start_ms, end_ms: wire.end_ms })
    }

    /// Keep `played`, dropping the oldest once there are more than [`KEEP`].
    pub fn record(&self, played: Played) {
        let mut sentences = self.sentences.lock().unwrap_or_else(|p| p.into_inner());
        sentences.push_back(played);
        while sentences.len() > KEEP {
            sentences.pop_front();
        }
    }

    /// The kept sentences, oldest first.
    pub fn last(&self) -> Vec<Played> {
        self.sentences.lock().unwrap_or_else(|p| p.into_inner()).iter().cloned().collect()
    }

    /// When Heron last went quiet, on the host clock. `None` before it has said anything.
    pub fn last_end_ms(&self) -> Option<i64> {
        self.sentences.lock().unwrap_or_else(|p| p.into_inner()).iter().map(|p| p.end_ms).max()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn said(n: i64) -> Played {
        Played { text: format!("sentence {n}"), start_ms: n * 1_000, end_ms: n * 1_000 + 800 }
    }

    #[test]
    fn the_store_keeps_only_the_last_three_sentences() {
        let store = PlayedStore::default();
        assert!(store.last().is_empty());
        assert_eq!(store.last_end_ms(), None);
        for n in 1..=2 {
            store.record(said(n));
        }
        assert_eq!(store.last(), [said(1), said(2)]);
        for n in 3..=5 {
            store.record(said(n));
        }
        assert_eq!(store.last(), [said(3), said(4), said(5)], "oldest first, oldest dropped");
        assert_eq!(store.last_end_ms(), Some(5_800));
    }

    #[test]
    fn a_played_report_is_checked() {
        let ok = json!({"text": "  Good morning.  ", "start_ms": 10, "end_ms": 900});
        assert_eq!(PlayedStore::parse(&ok).unwrap(), Played { text: "Good morning.".into(), start_ms: 10, end_ms: 900 });
        // An instant sentence is fine; a backwards one is not.
        assert!(PlayedStore::parse(&json!({"text": "x", "start_ms": 5, "end_ms": 5})).is_ok());
        for (bad, why) in [
            (json!({"text": "x", "start_ms": 9, "end_ms": 8}), "backwards"),
            (json!({"text": "   ", "start_ms": 1, "end_ms": 2}), "blank"),
            (json!({"text": "x".repeat(MAX_PLAYED_CHARS + 1), "start_ms": 1, "end_ms": 2}), "too long"),
            (json!({"start_ms": 1, "end_ms": 2}), "no text"),
            (json!({"text": "x", "end_ms": 2}), "no start"),
            (json!({"text": "x", "start_ms": "1", "end_ms": 2}), "start is not a number"),
            (json!({"text": "x", "start_ms": 1, "end_ms": 2, "extra": true}), "unknown field"),
            (json!("hello"), "not an object"),
        ] {
            assert!(PlayedStore::parse(&bad).is_err(), "{why}");
        }
        assert!(PlayedStore::parse(&json!({"text": "x".repeat(MAX_PLAYED_CHARS), "start_ms": 1, "end_ms": 2})).is_ok());
    }
}

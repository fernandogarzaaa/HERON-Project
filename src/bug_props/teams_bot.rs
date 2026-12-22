//! Property tests for audit C6 and the Teams review fixes.

use super::*;
use crate::prop_gen::Rng;

/// A logged error never prints a URL's query or a token, wherever it sits in the text.
#[test]
fn prop_a_logged_error_never_prints_a_url_query_or_token() {
    let words = ["the", "socket", "failed:", "wss://smba.example/ws?ticket=SECRET1&x=2", "https://h.example/p?a=SECRET2", "(wss://h/p?t=SECRET3)", "token=SECRET4", "url=wss://h/p?token=SECRET5", "plain", "caused", "by:", "wss://h/p", "tungstenite::Error"];
    for seed in 0..2000u64 {
        let mut r = Rng::new(seed);
        let text = (0..1 + r.below(10)).map(|_| *r.pick(&words)).collect::<Vec<_>>().join(" ");
        let shown = redact_urls(&text);
        assert!(!shown.contains("SECRET"), "seed {seed}: {text:?} -> {shown:?}");
        if !text.contains('?') && !text.contains("token=") {
            assert_eq!(shown, text, "seed {seed}: text with no secret was altered");
        }
    }
}

/// A socket that keeps dying at once is retried with a wait that never shrinks, never reaches zero
/// and has a ceiling, for any number of failures.
#[test]
fn prop_the_wait_between_failed_sockets_grows_and_is_bounded() {
    let mut r = Rng::new(7);
    let mut attempts: Vec<u32> = (0..64).collect();
    attempts.extend((0..200).map(|_| r.next() as u32));
    attempts.push(u32::MAX);
    for &a in &attempts {
        let w = backoff(a);
        assert!((1..=15).contains(&w), "attempt {a}: {w}");
        assert!(backoff(a.saturating_add(1)) >= w, "attempt {a}: the wait shrank");
    }
    assert!(backoff(0) < backoff(1) && backoff(1) < backoff(2), "the first retries do not grow");
}

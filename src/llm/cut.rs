//! A reply that stopped because it reached the length limit, not because the model was done.
//!
//! The provider says so (`finish_reason: "length"`, `stop_reason: "max_tokens"`), and until now that
//! was dropped: half an answer looked like a whole one, and a tool call cut in the middle of its
//! arguments came back to the model as "not valid JSON", so it sent the same oversized call again.
//!
//! The transports call [`mark`]; a caller that wants to know wraps its request in [`watch`]. Nothing
//! is added to `ChatResponse`, and a caller that does not watch sees no difference.

use std::cell::Cell;
use std::future::Future;

tokio::task_local! {
    static CUT: Cell<bool>;
}

/// The reply being read ended at the length limit.
pub fn mark() {
    let _ = CUT.try_with(|c| c.set(true));
}

/// A new attempt starts: what an earlier attempt reported no longer applies.
pub fn clear() {
    let _ = CUT.try_with(|c| c.set(false));
}

/// Run one model call and say whether its reply was cut short by the length limit.
pub async fn watch<F: Future>(call: F) -> (F::Output, bool) {
    CUT.scope(Cell::new(false), async {
        let out = call.await;
        (out, CUT.with(Cell::get))
    })
    .await
}

/// Shown to the owner under an answer that stops early.
pub const NOTICE: &str = "This reply reached the model's length limit and stops early. Say \"continue\" for the rest. For longer replies, raise max_tokens in Settings.";

/// What the model is told when its tool call arrived without the end of its arguments.
pub fn incomplete_call(tool: &str) -> String {
    format!("Error: your reply reached the length limit, so the arguments for '{tool}' arrived incomplete and nothing was run. Sending the same call again will be cut off the same way. Send less in one call: write a long file in parts (create it with the first part, then add to it), or shorten what you send.")
}

/// Whether `result` is the refusal for arguments that could not be read.
pub fn is_unreadable_arguments(result: &str) -> bool {
    result.starts_with("Error: arguments for '") && result.contains("were not a valid JSON object")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn a_watched_call_reports_a_cut_reply_and_an_unwatched_one_is_unchanged() {
        mark(); // nobody is watching: nothing happens
        assert_eq!(watch(async { 7 }).await, (7, false));
        assert_eq!(watch(async { mark(); 7 }).await, (7, true));
        // An attempt that was cut and then failed does not mark the attempt that follows it.
        assert_eq!(watch(async { mark(); clear(); 7 }).await, (7, false));
    }

    #[tokio::test]
    async fn one_call_does_not_mark_another() {
        let (a, b) = tokio::join!(watch(async { tokio::task::yield_now().await; mark(); }), watch(async { tokio::task::yield_now().await; }));
        assert!(a.1 && !b.1);
    }

    #[test]
    fn the_model_is_told_not_to_send_the_same_call_again() {
        let said = incomplete_call("write_file");
        assert!(said.starts_with("Error:") && said.contains("'write_file'") && said.contains("in parts"), "{said}");
        assert!(is_unreadable_arguments("Error: arguments for 'x' were not a valid JSON object. Call the tool again with valid JSON."));
        assert!(!is_unreadable_arguments(&said));
    }
}

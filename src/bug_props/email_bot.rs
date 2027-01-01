//! Property test for B-series SMTP fix (4f1fdebc): a reply's Message-ID is fixed by its content.

use super::*;
use crate::prop_gen::Rng;

fn message_id(message: &str) -> String {
    message.lines().find_map(|l| l.strip_prefix("Message-ID: ")).unwrap_or_default().to_string()
}

/// A retried reply is the same mail to the server (same Message-ID, whatever the clock says) and
/// a different recipient, parent mail or text is a different mail.
#[test]
fn prop_a_reply_has_one_message_id_per_content_and_a_new_one_for_new_content() {
    let words = ["Friday.", "Monday", "ok", "see you", "é", "\n", "line two", "."];
    let addrs = ["sam@example.org", "ana@example.org", "sam@example.com"];
    let ids = ["<a@x>", "<b@x>", ""];
    let mut seen: std::collections::HashMap<String, (String, String, String)> = Default::default();
    for seed in 0..1500u64 {
        let mut r = Rng::new(seed);
        let (to, parent, text) = (r.pick(&addrs).to_string(), r.pick(&ids).to_string(), r.string(&words, 6));
        let reply = ReplyTo { message_id: parent.clone(), references: String::new(), subject: r.string(&words, 3), ..Default::default() };
        let first = message_id(&compose("heron@example.org", &to, &reply, &text));
        let again = message_id(&compose("heron@example.org", &to, &ReplyTo { subject: "another subject".into(), ..reply }, &text));
        assert!(!first.is_empty() && first.starts_with('<') && first.ends_with("@example.org>"), "seed {seed}: {first}");
        assert_eq!(first, again, "seed {seed}: a retry of one reply carries another Message-ID");
        if let Some(prev) = seen.insert(first.clone(), (to.clone(), parent.clone(), text.clone())) {
            assert_eq!(prev, (to, parent, text), "seed {seed}: two different replies share {first}");
        }
    }
}

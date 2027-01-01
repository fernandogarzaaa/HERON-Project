//! Suggestion cards: Heron offers work from mail, meetings, open tasks, unfinished code and unfinished AI sessions (`session`), its bots offer
//! work of their own (`offer`), and the owner approves it.
//! See docs/designs/heron-proactive-onboarding.md.
//!
//! This module is pure: it gathers evidence from the store, builds the proposer's prompt and
//! validates the model's reply, with no network and no model access. `App` makes the one
//! tool-less model call between `prompt` and `validate`, and the server's `approve` starts the
//! card's run in a new, tainted conversation.
//!
//! Safety, by construction:
//! - the proposer call has no tools, and every item it reads is wrapped as untrusted;
//! - the model only picks a kind from the fixed catalog and cites evidence IDs Heron gave it; the
//!   run's brief is Heron's own template, built by code from the evidence rows (a bot's offer is the one
//!   exception, and its card shows the brief in full);
//! - titles and reasons carrying a link, an address, a phone number or a path are dropped;
//! - there is no send kind: a reply card drafts, it never sends;
//! - nothing runs until the owner approves, and every card's run starts tainted, so any write or
//!   send inside it asks first.

pub mod catalog;
pub mod code;
pub mod evidence;
pub mod offer;
pub mod parse;
pub mod rules;
pub mod session;

pub use catalog::Kind;
pub use evidence::Evidence;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Scope {
    Off,
    LegacyWork,
    Cards,
}

impl Scope {
    pub(crate) fn of(agent: &crate::config::AgentConfig) -> Self {
        if !matches!(agent.proactive.as_str(), "suggest" | "prepare" | "takeover") {
            Self::Off
        } else if agent.proactive_sources.is_empty() {
            Self::LegacyWork
        } else if agent.proactive_sources.iter().any(|s| evidence::Source::SETTINGS.contains(&s.as_str())) {
            Self::Cards
        } else {
            Self::Off
        }
    }
}

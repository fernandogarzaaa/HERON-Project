//! Suggestion cards: Heron offers work from new mail and upcoming meetings, and the owner approves it.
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
//!   run's brief is Heron's own template, built by code from the evidence rows;
//! - titles and reasons carrying a link, an address, a phone number or a path are dropped;
//! - there is no send kind: a reply card drafts, it never sends;
//! - nothing runs until the owner approves, and every card's run starts tainted, so any write or
//!   send inside it asks first.

pub mod catalog;
pub mod evidence;
pub mod parse;
pub mod rules;

pub use catalog::Kind;
pub use evidence::Evidence;

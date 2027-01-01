//! AXIOM: the token saver built into Heron, for every model provider.
//!
//! This is Heron's own version of AXIOM-AETHER (github.com/fernandogarzaaa/AXIOM-AETHER, MIT). The
//! original is a proxy in front of one client. Here the same ideas run inside the agent loop, on
//! Heron's own [`Message`](crate::llm::Message) list, before a request reaches a transport. The HTTP,
//! Anthropic and command-line providers therefore all get it, and none of them knows about it.
//!
//! - [`tools`]: rarely used tools are named, not described, until the conversation needs them.
//! - [`results`]: terminal noise is dropped, a repeated result is sent once, and the preview of a
//!   stored result says where the useful lines are.
//! - History: when a new request starts, long tool results from older requests move to Heron's
//!   sealed store (`Agent::axiom_trim_history`). The model can read them back.
//!
//! Two rules hold throughout. Nothing here calls a model, and nothing is lost: what leaves the
//! request is still in the conversation or in the store, under a handle. Within one request the
//! message list only grows, so a provider's prompt cache keeps working.
//!
//! Permissions, approvals, taint and the activity log are not involved: a tool that is only named is
//! still the same tool behind the same gate.

pub mod ledger;
pub mod results;
pub mod tools;

use serde::{Deserialize, Serialize};

/// `[axiom]` in `config.toml`. On by default.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct AxiomConfig {
    /// The master switch. `false` sends requests exactly as Heron did without AXIOM.
    pub enabled: bool,
    /// Name rarely used tools instead of describing them on every call.
    pub tools: bool,
    /// Clean terminal output, send a repeated result once, and outline stored results.
    pub results: bool,
    /// Store long tool results of older requests when a new request starts.
    pub history: bool,
}

impl Default for AxiomConfig {
    fn default() -> Self {
        AxiomConfig { enabled: true, tools: true, results: true, history: true }
    }
}

impl AxiomConfig {
    pub fn is_default(&self) -> bool {
        *self == Self::default()
    }
    pub fn tools_on(&self) -> bool {
        self.enabled && self.tools
    }
    pub fn results_on(&self) -> bool {
        self.enabled && self.results
    }
    pub fn history_on(&self) -> bool {
        self.enabled && self.history
    }
}

tokio::task_local! {
    /// Set while an automation calls a tool directly. It handles the output as data, so the text is
    /// left exactly as the tool wrote it.
    static VERBATIM: ();
}

/// Run `work` with tool output left as the tool wrote it.
pub async fn verbatim<F: std::future::Future>(work: F) -> F::Output {
    VERBATIM.scope((), work).await
}

pub fn is_verbatim() -> bool {
    VERBATIM.try_with(|_| ()).is_ok()
}

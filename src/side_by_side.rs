//! Helpers that work at the same time.
//!
//! `delegate` with `look_only` sends out a helper that reads and researches and changes nothing. Several
//! of those in one reply work side by side, and the agent that sent them gets every report at once.
//!
//! What stays as it is for one helper after another:
//! - Each call passes the same permission check, under the limits of whoever does the work.
//! - One question at a time in a conversation. A phone, Telegram and the office each show one, and a yes
//!   must never land on another helper's question.
//! - What one helper read from outside counts for all of them, since they share the conversation's mark.
//! - A spending limit is not passed by more than one call's cost.
//!
//! They run inside the turn that sent them, never in a task of their own. Stopping the turn stops them,
//! and who pays, which run it is and who stands in hold for each.

use crate::agent::DELEGATE;
use crate::config::Config;
use crate::llm::{ChatRequest, ToolCall, Usage};
use crate::permissions::Effect;
use crate::spending::Cost;
use crate::store::Store;
use futures_util::future::BoxFuture;
use futures_util::StreamExt;
use serde_json::Value;
use std::sync::{Arc, Mutex};

/// The argument of `delegate` that asks for such a helper.
pub(crate) const LOOK_ONLY: &str = "look_only";

/// The argument that sends such a helper off, so that the conversation stays free (`pieces.rs`).
pub(crate) const IN_BACKGROUND: &str = "in_background";

/// How many work at once. The others wait for a free place.
const AT_ONCE: usize = 4;

/// All a helper may use. A list of what is known to be safe together, so a new tool is not on it until
/// someone has looked: browsers, the screen and a virtual machine are shared by the whole conversation,
/// and a connected app's own word on what it changes is not proof enough.
const TOOLS: [&str; 21] = [
    "read_file", "list_dir", "find_files", "search_files", "web_search", "web_fetch", "recall", "recall_unconfirmed", "recent_activity", "session_search",
    "search_knowledge", "read_my_file", "upcoming_events", "task_list", "schedule_list", "list_artifacts", "read_artifact", "read_meeting",
    "list_bills", "work_status", "read_tool_output",
];

/// What a helper is told about its work.
pub(crate) const PROMPT: &str = "This is look-only work: you can read, search and research, and nothing else. Other helpers may be working at the same time on other parts. If something has to be changed, say so in your report.\n\n";

/// What a helper is told when it tries something else.
pub(crate) const REFUSED: &str = "this work is look-only. Do not try another way. Say in your report what has to be done, and whoever sent you decides";

pub(crate) fn may_use(tool: &str) -> bool {
    TOOLS.contains(&tool)
}

/// The tool may be on the list and this call still do more than look.
pub(crate) fn may_do(effect: Effect) -> bool {
    matches!(effect, Effect::LocalRead | Effect::OutsideRead | Effect::NetworkRead | Effect::NetworkEgress)
}

pub(crate) fn asked_for(args: &Value) -> bool {
    args.get(LOOK_ONLY).and_then(Value::as_bool).unwrap_or(false)
}

pub(crate) fn in_background(args: &Value) -> bool {
    args.get(IN_BACKGROUND).and_then(Value::as_bool).unwrap_or(false)
}

/// Is this call a helper that may work beside others?
pub(crate) fn is_helper(call: &ToolCall) -> bool {
    call.function.name == DELEGATE && serde_json::from_str(&call.function.arguments).is_ok_and(|args| asked_for(&args))
}

/// What the helpers sent out together share.
#[derive(Default)]
pub struct Group {
    asking: tokio::sync::Mutex<()>,
    /// What each model call under way may cost at most, in dollars. None: not known.
    under_way: Mutex<Vec<(u64, Option<f64>)>>,
    settled: tokio::sync::Notify,
}

tokio::task_local! {
    static GROUP: Arc<Group>;
}

/// The group the helper now being sent out belongs to. One sent out alone has its own.
pub(crate) fn group() -> Arc<Group> {
    GROUP.try_with(Arc::clone).unwrap_or_default()
}

/// Do the work of several helpers side by side, and give their reports in the order they were asked for.
pub(crate) async fn all(work: Vec<BoxFuture<'_, String>>) -> Vec<String> {
    GROUP.scope(Arc::default(), futures_util::stream::iter(work).buffered(AT_ONCE).collect()).await
}

/// A model call's place. The money it may cost is free again when this is dropped, and by then what it
/// did cost has been recorded.
pub(crate) struct Place<'a>(&'a Group, u64);

impl Drop for Place<'_> {
    fn drop(&mut self) {
        self.0.under_way.lock().unwrap_or_else(|e| e.into_inner()).retain(|(id, _)| *id != self.1);
        self.0.settled.notify_waiters();
    }
}

impl Group {
    /// Wait for this helper's turn to ask the owner something.
    pub(crate) async fn turn_to_ask(&self) -> tokio::sync::MutexGuard<'_, ()> {
        self.asking.lock().await
    }

    /// Wait until a model call fits in what is left of the owner's spending limits beside the calls
    /// already under way. When it doesn't fit, it goes alone, as it would for a single agent.
    pub(crate) async fn place(&self, store: &Store, cfg: &Config, request: &ChatRequest) -> Place<'_> {
        static NEXT: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
        let most = at_most(store, cfg, request);
        loop {
            // Made before looking, so that a call that ends in between is not missed.
            let settled = self.settled.notified();
            // Read each time: what the others cost is recorded by now.
            let left = crate::spending::left(store);
            {
                let mut under_way = self.under_way.lock().unwrap_or_else(|e| e.into_inner());
                let fits = match left {
                    Ok(None) => true,
                    Ok(Some(left)) => under_way.iter().map(|(_, cost)| *cost).chain([most]).sum::<Option<f64>>().is_some_and(|all| all <= left),
                    Err(_) => false,
                };
                if under_way.is_empty() || fits {
                    let id = NEXT.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
                    under_way.push((id, most));
                    return Place(self, id);
                }
            }
            settled.await;
        }
    }
}

/// The most a model call may cost, in dollars. None when its price is not known.
fn at_most(store: &Store, cfg: &Config, request: &ChatRequest) -> Option<f64> {
    let mut cfg = cfg.clone();
    if let Some(model) = request.model.clone().filter(|m| !m.trim().is_empty()) {
        cfg.llm.model = model;
    }
    // The count of what is sent is an estimate, so it is doubled. The answer has a fixed end.
    let usage = Usage { prompt_tokens: 2 * request.estimated_prompt_tokens() as u64, completion_tokens: request.max_tokens.unwrap_or(cfg.llm.max_tokens).into(), ..Default::default() };
    match crate::spending::cost(store, &cfg, &usage) {
        Ok(Cost::Nothing) => Some(0.0),
        Ok(Cost::Dollars(cost)) => Some(cost),
        Ok(Cost::Unknown(_)) | Err(_) => None,
    }
}

#[cfg(test)]
mod tests;

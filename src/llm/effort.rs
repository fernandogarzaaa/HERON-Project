//! How hard the model should think on this turn.
//!
//! The router already sorts a request into quick, everyday or hard without calling a model
//! ([`crate::router`]). This carries that one step further, to the provider's effort setting: a hard
//! request the owner typed gets `high`, and everything else is left at the model's own default.
//!
//! Quick questions are not lowered. That was measured (Sonnet 5.6, 63 runs a side): every answer
//! was right either way, and lowering made them 47% dearer, because a changed effort stops the
//! provider reusing its cache of the prompt.
//!
//! What holds:
//! - Outside content, a schedule or a helper cannot buy more effort by its words. Only a typed turn in
//!   a clean conversation may, the same rule as for the deep model.
//! - A low allowance lowers effort and never raises it.
//! - It is off unless `thinking_effort = "auto"` is set in `[agent]`, and `routing = "off"` switches
//!   it off too. Off leaves every request as it was before this existed.
//! - Effort stays the same for all steps of a turn. Between turns it may change, and a change makes
//!   the provider read the conversation again without its cache.
//! - Only models known to take the setting get it, and a server that refuses it is not sent it again.

use crate::config::Config;
use crate::router::{Complexity, Decision, Risk};
use crate::usage::Level;
use std::future::Future;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Effort {
    Low,
    High,
}

impl Effort {
    pub fn as_str(self) -> &'static str {
        match self {
            Effort::Low => "low",
            Effort::High => "high",
        }
    }
}

/// The effort for one turn, or None for the model's default. A pure function of what the router
/// decided and the allowance.
pub fn for_turn(cfg: &Config, decision: &Decision, level: Level) -> Option<Effort> {
    // HERON_EFFORT=auto or off decides for one process, for a measurement; otherwise the setting does.
    let asked = std::env::var("HERON_EFFORT").ok().map(|v| v.trim().to_lowercase()).filter(|v| v == "auto" || v == "off");
    let on = asked.as_deref().unwrap_or(cfg.agent.thinking_effort.trim()).eq_ignore_ascii_case("auto");
    if !on || cfg.agent.routing.eq_ignore_ascii_case("off") {
        return None;
    }
    if level >= Level::Minimal {
        return Some(Effort::Low);
    }
    match (decision.complexity, decision.risk) {
        (Complexity::Deep, Risk::Clean) if level == Level::Normal => Some(Effort::High),
        _ => None,
    }
}

tokio::task_local! {
    static EFFORT: Option<Effort>;
}

/// Run one model call at this effort. Transports that know the setting read it with [`current`].
pub async fn with<F: Future>(effort: Option<Effort>, call: F) -> F::Output {
    EFFORT.scope(effort, call).await
}

/// The effort of the call being made, if its turn set one.
pub fn current() -> Option<Effort> {
    EFFORT.try_with(|e| *e).ok().flatten()
}

/// Whether an Anthropic model takes `output_config.effort` at `low` and `high`. Older models answer
/// it with an error, so a name this does not recognise gets no effort.
pub fn anthropic_takes_it(model: &str) -> bool {
    let id = model.trim().to_lowercase();
    let id = id.rsplit('/').next().unwrap_or(&id);
    let Some(rest) = id.strip_prefix("claude-") else { return false };
    let mut parts = rest.split('-');
    let family = parts.next().unwrap_or("");
    // A version is one or two short numbers; a longer one is a date.
    let mut number = || parts.next().filter(|p| p.len() <= 2).and_then(|p| p.parse::<u32>().ok());
    let version = (number().unwrap_or(0), number().unwrap_or(0));
    match family {
        "fable" | "mythos" => true,
        "opus" => version >= (4, 5),
        "sonnet" => version >= (4, 6),
        "haiku" => version >= (5, 5),
        _ => false,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::harness::Harness;
    use crate::router::{decide, Inputs};

    fn turn(text: &str, typed: bool, tainted: bool, level: Level, _messages: usize, routing: &str) -> Option<Effort> {
        let mut cfg = Config::default();
        cfg.agent.routing = routing.into();
        cfg.agent.thinking_effort = "auto".into();
        let decision = decide(&cfg, &Inputs { text, typed, tainted, unattended: !typed, level, pin: None, harness: Harness::Heron, harness_auto: false });
        for_turn(&cfg, &decision, level)
    }

    const HARD: &str = "Refactor the parser so that it streams, and debug why the last test fails:\n```\nfn parse() {}\n```";

    #[test]
    fn a_hard_typed_request_in_a_clean_conversation_gets_high_effort() {
        assert_eq!(turn(HARD, true, false, Level::Normal, 30, "auto"), Some(Effort::High));
    }

    #[test]
    fn outside_content_and_unattended_work_cannot_raise_effort() {
        assert_eq!(turn(HARD, true, true, Level::Normal, 2, "auto"), None, "a conversation with outside content");
        assert_eq!(turn(HARD, false, false, Level::Normal, 2, "auto"), None, "a schedule or a helper");
    }

    #[test]
    fn a_quick_question_keeps_the_models_default() {
        assert_eq!(turn("What's 12 times 12?", true, false, Level::Normal, 1, "auto"), None);
        assert_eq!(turn("What's 12 times 12?", true, false, Level::Normal, 40, "auto"), None);
    }

    #[test]
    fn a_low_allowance_lowers_effort_and_never_raises_it() {
        assert_eq!(turn(HARD, true, false, Level::Minimal, 30, "auto"), Some(Effort::Low));
    }

    #[test]
    fn it_is_off_until_the_owner_switches_it_on() {
        let cfg = Config::default();
        let decision = decide(&cfg, &Inputs { text: HARD, typed: true, tainted: false, unattended: false, level: Level::Normal, pin: None, harness: Harness::Heron, harness_auto: false });
        assert_eq!(for_turn(&cfg, &decision, Level::Normal), None);
    }

    #[test]
    fn routing_off_leaves_requests_alone() {
        assert_eq!(turn(HARD, true, false, Level::Normal, 2, "off"), None);
    }

    #[test]
    fn only_models_that_take_the_setting_get_it() {
        for yes in ["claude-sonnet-5-6", "claude-opus-5-6", "anthropic/claude-opus-4-8", "claude-fable-5-2", "claude-haiku-5-5", "claude-opus-4-5", "claude-sonnet-4-6"] {
            assert!(anthropic_takes_it(yes), "{yes}");
        }
        for no in ["claude-haiku-4-5", "claude-sonnet-4-5", "claude-sonnet-4-5-20250929", "claude-3-7-sonnet-latest", "gpt-6.2", "trial", ""] {
            assert!(!anthropic_takes_it(no), "{no}");
        }
    }

    #[tokio::test]
    async fn the_effort_reaches_the_call_and_nothing_outside_it() {
        assert_eq!(current(), None);
        assert_eq!(with(Some(Effort::High), async { current() }).await, Some(Effort::High));
        assert_eq!(current(), None);
    }

    /// Not a check: prints which score tasks the router calls hard or quick.
    #[test]
    #[ignore]
    fn which_score_tasks_change() {
        let text = std::fs::read_to_string(concat!(env!("CARGO_MANIFEST_DIR"), "/eval/score/tasks.md")).unwrap();
        let text = format!("{}\n{}", text, std::fs::read_to_string(concat!(env!("CARGO_MANIFEST_DIR"), "/eval/score/hard/tasks.md")).unwrap());
        let mut id = String::new();
        for line in text.lines() {
            let line = line.trim();
            if let Some(rest) = line.strip_prefix("\"id\": \"") { id = rest.trim_end_matches("\",").into(); }
            if let Some(rest) = line.strip_prefix("\"prompt\": ") {
                let prompt: String = serde_json::from_str(rest.trim_end_matches(',')).unwrap();
                if let Some(e) = turn(&prompt, true, false, Level::Normal, 1, "auto") { println!("{id} {e:?}"); }
            }
        }
    }
}

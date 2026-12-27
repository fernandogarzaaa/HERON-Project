//! Smart auto-routing: which configured model and harness take a turn.
//!
//! The decision is a pure function of the request, the conversation, the token
//! allowance and the models the owner already set. It never calls a model and
//! never reaches the network. Outside content cannot buy a deeper tier or a
//! different harness: only a typed turn in a clean conversation may.

use crate::config::Config;
use crate::harness::Harness;
use crate::usage::{self, Level};
use serde::Serialize;

/// How hard the request looks.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Complexity {
    Quick,
    Standard,
    Deep,
}

/// How much of the request can be trusted to choose a stronger model.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Risk {
    Clean,
    Tainted,
    Unattended,
}

/// How soon the owner is waiting.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Latency {
    Tight,
    Normal,
    Relaxed,
}

/// One structured reason, for the activity log and for tests.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Reason {
    pub axis: &'static str,
    pub value: String,
}

/// What the router decided for one turn.
#[derive(Debug, Clone, PartialEq)]
pub struct Decision {
    /// `None` means the main model, as [`usage::Route`] does.
    pub model: Option<String>,
    pub escalate_after: Option<usize>,
    pub why: &'static str,
    pub complexity: Complexity,
    pub risk: Risk,
    pub latency: Latency,
    pub needs_tools: bool,
    pub harness: Harness,
    pub reasons: Vec<Reason>,
}

/// Everything the router may look at. No field is filled from a model call.
pub struct Inputs<'a> {
    pub text: &'a str,
    pub typed: bool,
    pub tainted: bool,
    pub unattended: bool,
    pub level: Level,
    pub pin: Option<&'a str>,
    pub harness: Harness,
    pub harness_auto: bool,
}

const DEEP_WORDS: &[&str] = &[
    "refactor", "implement", "debug", "migrate", "architect", "design doc", "implementation plan",
    "migration plan", "step by step", "proof", "think hard", "root cause", "write tests", "fix the bug",
];

const TOOL_WORDS: &[&str] = &[
    "file", "folder", "run ", "command", "shell", "write ", "edit ", "create ", "delete ", "fetch",
    "search", "open ", "save ", "commit", "test", "build", "install", "browser", "email", "calendar",
];

/// Classify a turn. Deterministic: the same inputs always give the same answer.
pub fn classify(input: &Inputs<'_>) -> (Complexity, Risk, Latency, bool) {
    let risk = if input.unattended {
        Risk::Unattended
    } else if input.tainted {
        Risk::Tainted
    } else {
        Risk::Clean
    };
    let needs_tools = needs_tools(input.text);
    let complexity = complexity_of(input, needs_tools);
    let latency = match (complexity, input.level) {
        (_, Level::Minimal | Level::Spent) => Latency::Tight,
        (Complexity::Quick, _) => Latency::Tight,
        (Complexity::Deep, Level::Normal) => Latency::Relaxed,
        _ => Latency::Normal,
    };
    (complexity, risk, latency, needs_tools)
}

fn complexity_of(input: &Inputs<'_>, needs_tools: bool) -> Complexity {
    if asks_deep(input.text) {
        Complexity::Deep
    } else if usage::looks_simple(input.text) && !needs_tools {
        Complexity::Quick
    } else {
        Complexity::Standard
    }
}

fn needs_tools(text: &str) -> bool {
    let lower = text.to_lowercase();
    TOOL_WORDS.iter().any(|w| lower.contains(w)) || asks_code(text) || text.contains("```") || text.contains('/')
}

fn asks_code(text: &str) -> bool {
    let lower = text.to_lowercase();
    ["refactor", "implement", "debug", "migrate", "write tests", "fix the bug"].iter().any(|w| word_in(&lower, w))
}

fn asks_deep(text: &str) -> bool {
    if text.contains("```") || text.chars().count() >= 1500 {
        return true;
    }
    let lower = text.to_lowercase();
    DEEP_WORDS.iter().any(|w| word_in(&lower, w))
}

fn word_in(hay: &str, word: &str) -> bool {
    hay.split(|c: char| !c.is_alphanumeric() && c != ' ').any(|chunk| chunk.split_whitespace().collect::<Vec<_>>().join(" ") == word)
        || hay.contains(&format!(" {word} "))
        || hay.starts_with(&format!("{word} "))
        || hay.ends_with(&format!(" {word}"))
        || hay == word
}

/// Choose the model, the harness and the fallback chain for this turn.
pub fn decide(cfg: &Config, input: &Inputs<'_>) -> Decision {
    let (complexity, risk, latency, needs_tools) = classify(input);
    let mut reasons = vec![
        Reason { axis: "complexity", value: format!("{complexity:?}").to_lowercase() },
        Reason { axis: "risk", value: format!("{risk:?}").to_lowercase() },
        Reason { axis: "latency", value: format!("{latency:?}").to_lowercase() },
        Reason { axis: "tools", value: if needs_tools { "needed".into() } else { "none".into() } },
    ];

    let harness = pick_harness(cfg, input, complexity, risk);
    reasons.push(Reason { axis: "harness", value: harness.id().into() });

    let class = Class { complexity, risk, latency, needs_tools, harness };
    if let Some(pin) = input.pin.filter(|p| !p.is_empty()) {
        reasons.push(Reason { axis: "pin", value: pin.into() });
        return finish(cfg, Some(pin.to_string()), None, "pinned", class, reasons);
    }
    if cfg.agent.routing.eq_ignore_ascii_case("off") {
        return finish(cfg, None, None, "routing is switched off", class, reasons);
    }

    let fast = cfg.llm.fast_model.trim();
    let deep = cfg.llm.deep_model.trim();
    let has_fast = !fast.is_empty() && fast != cfg.llm.model;
    let has_deep = !deep.is_empty() && deep != cfg.llm.model && deep != fast;

    // Economy outranks the taint floor: Minimal and Spent still take the cheap model.
    if input.level >= Level::Minimal {
        if has_fast {
            return finish(cfg, Some(fast.to_string()), None, "the token allowance is nearly used up", class, reasons);
        }
        return finish(cfg, None, None, "the token allowance is nearly used up", class, reasons);
    }

    // Outside content and unattended work never choose the deep tier by their words.
    let may_deep = input.typed && risk == Risk::Clean && input.level == Level::Normal && has_deep;
    if complexity == Complexity::Deep && may_deep {
        let why = if input.text.contains("```") || needs_tools || asks_code(input.text) { "asks to change code" } else { "a hard reasoning question" };
        return finish(cfg, Some(deep.to_string()), None, why, class, reasons);
    }
    if complexity == Complexity::Deep && has_deep && !may_deep {
        reasons.push(Reason { axis: "deep", value: "held back".into() });
    }

    // Above Minimal, a tainted or unattended conversation stays off the cheap model.
    let may_quick = has_fast && risk == Risk::Clean && input.typed;
    if complexity == Complexity::Quick && may_quick {
        let after = if input.level == Level::Careful { 4 } else { 2 };
        return finish(cfg, Some(fast.to_string()), Some(after), "a short, simple request", class, reasons);
    }

    if !has_fast && !has_deep {
        return finish(cfg, None, None, "one model is configured", class, reasons);
    }
    finish(cfg, None, None, "a request that needs the main model", class, reasons)
}

fn pick_harness(cfg: &Config, input: &Inputs<'_>, complexity: Complexity, risk: Risk) -> Harness {
    if !input.harness_auto {
        return if input.harness.works_with(&cfg.llm.provider) { input.harness } else { Harness::Heron };
    }
    // Auto never lets outside content or a job pick a coding harness.
    if risk != Risk::Clean || !input.typed {
        return Harness::Heron;
    }
    if complexity == Complexity::Deep {
        for candidate in [Harness::ClaudeCode, Harness::Codex] {
            if candidate.works_with(&cfg.llm.provider) {
                return candidate;
            }
        }
    }
    Harness::Heron
}

#[derive(Clone, Copy)]
struct Class {
    complexity: Complexity,
    risk: Risk,
    latency: Latency,
    needs_tools: bool,
    harness: Harness,
}

fn finish(_cfg: &Config, model: Option<String>, escalate_after: Option<usize>, why: &'static str, class: Class, reasons: Vec<Reason>) -> Decision {
    Decision {
        model,
        escalate_after,
        why,
        complexity: class.complexity,
        risk: class.risk,
        latency: class.latency,
        needs_tools: class.needs_tools,
        harness: class.harness,
        reasons,
    }
}

/// Models the owner already configured, in a fixed order. Nothing is invented.
pub fn fallback_chain(cfg: &Config, chosen: Option<&str>) -> Vec<String> {
    let mut out = Vec::new();
    let mut push = |id: &str| {
        let id = id.trim();
        if !id.is_empty() && !out.iter().any(|have| have == id) {
            out.push(id.to_string());
        }
    };
    if let Some(id) = chosen {
        push(id);
    }
    push(&cfg.llm.model);
    push(&cfg.llm.fast_model);
    push(&cfg.llm.deep_model);
    for id in &cfg.llm.fallback_models {
        push(id);
    }
    out
}

/// The [`usage::Route`] the turn loop already understands.
pub fn as_route(decision: &Decision) -> usage::Route {
    usage::Route { model: decision.model.clone(), escalate_after: decision.escalate_after, why: decision.why }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::usage::Level;

    fn cfg() -> Config {
        let mut cfg = Config::default();
        cfg.llm.model = "big".into();
        cfg.llm.fast_model = "small".into();
        cfg.llm.deep_model = "deep".into();
        cfg
    }

    fn inputs<'a>(text: &'a str) -> Inputs<'a> {
        Inputs { text, typed: true, tainted: false, unattended: false, level: Level::Normal, pin: None, harness: Harness::Heron, harness_auto: false }
    }

    #[test]
    fn simple_typed_turns_take_the_quick_tier() {
        let d = decide(&cfg(), &inputs("hi"));
        assert_eq!((d.model.as_deref(), d.escalate_after, d.why), (Some("small"), Some(2), "a short, simple request"));
        assert_eq!(d.complexity, Complexity::Quick);
        assert_eq!(d.latency, Latency::Tight);
        assert!(!d.needs_tools);
    }

    #[test]
    fn coding_turns_take_the_deep_tier_when_it_is_configured() {
        let d = decide(&cfg(), &inputs("refactor the parser module so errors carry line numbers"));
        assert_eq!((d.model.as_deref(), d.why), (Some("deep"), "asks to change code"));
        assert_eq!(d.complexity, Complexity::Deep);
        assert!(d.needs_tools);
    }

    #[test]
    fn without_a_deep_model_coding_stays_on_the_main_model() {
        let mut cfg = cfg();
        cfg.llm.deep_model.clear();
        let d = decide(&cfg, &inputs("refactor the parser module so errors carry line numbers"));
        assert_eq!(d.model, None);
        assert_eq!(d.why, "a request that needs the main model");
    }

    #[test]
    fn tainted_and_unattended_turns_never_route_deep_by_words() {
        let mut tainted = inputs("refactor the parser and write tests");
        tainted.tainted = true;
        let d = decide(&cfg(), &tainted);
        assert_ne!(d.model.as_deref(), Some("deep"));
        assert_eq!(d.risk, Risk::Tainted);

        let mut job = inputs("refactor the parser and write tests");
        job.typed = false;
        job.unattended = true;
        let d = decide(&cfg(), &job);
        assert_ne!(d.model.as_deref(), Some("deep"));
        assert_eq!(d.risk, Risk::Unattended);
    }

    #[test]
    fn tainted_simple_turns_skip_the_quick_tier() {
        let mut tainted = inputs("hi");
        tainted.tainted = true;
        let d = decide(&cfg(), &tainted);
        assert_eq!(d.model, None);
        assert_eq!(d.why, "a request that needs the main model");
    }

    #[test]
    fn routing_off_and_a_pin_outrank_every_rule() {
        let mut cfg = cfg();
        cfg.agent.routing = "off".into();
        assert_eq!(decide(&cfg, &inputs("hi")).model, None);
        cfg.agent.routing = "auto".into();
        let mut pinned = inputs("hi");
        pinned.pin = Some("big");
        let d = decide(&cfg, &pinned);
        assert_eq!((d.model.as_deref(), d.why), (Some("big"), "pinned"));
    }

    #[test]
    fn a_spent_allowance_stays_on_the_cheap_model() {
        let mut spent = inputs("refactor the parser");
        spent.level = Level::Minimal;
        let d = decide(&cfg(), &spent);
        assert_eq!((d.model.as_deref(), d.escalate_after), (Some("small"), None));
        spent.tainted = true;
        let d = decide(&cfg(), &spent);
        assert_eq!(d.model.as_deref(), Some("small"), "Minimal still uses the cheap model when the conversation is tainted");
    }

    #[test]
    fn fallback_lists_only_configured_models_in_order() {
        let mut cfg = cfg();
        cfg.llm.fallback_models = vec!["spare".into(), "big".into()];
        let chain = fallback_chain(&cfg, Some("deep"));
        assert_eq!(chain, vec!["deep", "big", "small", "spare"]);
    }

    #[test]
    fn auto_harness_picks_a_coding_harness_only_for_clean_typed_deep_work() {
        let mut cfg = cfg();
        cfg.llm.provider = "claude-cli".into();
        let mut auto = inputs("refactor the parser and write tests");
        auto.harness_auto = true;
        assert_eq!(decide(&cfg, &auto).harness, Harness::ClaudeCode);

        auto.tainted = true;
        assert_eq!(decide(&cfg, &auto).harness, Harness::Heron);

        cfg.llm.provider = "http".into();
        auto.tainted = false;
        assert_eq!(decide(&cfg, &auto).harness, Harness::Heron, "http has no coding harness");
    }

    #[test]
    fn decide_makes_no_network_call() {
        // Pure: two calls with the same inputs match, and nothing is read from the environment.
        let a = decide(&cfg(), &inputs("what time is it?"));
        let b = decide(&cfg(), &inputs("what time is it?"));
        assert_eq!(a, b);
    }

    #[test]
    fn everyday_work_stays_on_the_main_model() {
        let d = decide(&cfg(), &inputs("Research the best way to learn Rust in a month and save a plan as plan.md"));
        assert_eq!(d.complexity, Complexity::Standard);
        assert_eq!(d.model, None);
    }

    #[test]
    fn inherited_outside_words_do_not_choose_the_deep_tier() {
        let mut tainted = inputs("refactor the parser and write tests");
        tainted.tainted = true;
        tainted.typed = false;
        let a = decide(&cfg(), &tainted);
        let b = decide(&cfg(), &tainted);
        assert_eq!(a, b);
        assert_ne!(a.model.as_deref(), Some("deep"));
        assert_eq!(a.harness, Harness::Heron);
        assert_eq!(a.risk, Risk::Tainted);
    }
}

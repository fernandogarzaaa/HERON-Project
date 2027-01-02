//! Work a bot offers from inside a conversation (the `offer_work` tool). The offer becomes a card like
//! any other: nothing runs until the owner approves it.
//!
//! Here the brief is the bot's own words, unlike every other card. So the card carries the whole brief
//! for the owner to read (`params.brief`), the run gets it wrapped as untrusted, and the run is
//! tainted like every card's.

use super::evidence::{Evidence, Source};
use super::{parse, rules, Kind};
use crate::config::Config;
use crate::store::{NewCard, Store};
use anyhow::{bail, Result};

pub const MAX_BRIEF_CHARS: usize = 2_000;

/// How many more cards the open and daily caps allow now.
pub fn room(store: &Store, cfg: &Config, now: i64) -> Result<usize> {
    store.expire_cards(now)?;
    let open = store.list_cards(true, 100)?.len();
    let today = store.cards_since(now - 86_400)?.len();
    Ok((cfg.agent.proactive_open_cap as usize).saturating_sub(open).min((cfg.agent.proactive_daily_cap as usize).saturating_sub(today)))
}

const OWN_CODE_RULES: &str = "[The working folder is your own copy of Heron's source code. The Heron that is running does not change: the owner reads what you changed and decides whether to bring it into the project.]\n\n\
    Read AGENTS.md or CONTRIBUTING.md first if there is one, and follow how the code is written. Make the smallest change that does it, \
    with a test that fails without it, and run the tests it touches. Never loosen what asks the owner, what is refused, the sandbox, \
    or how outside content is marked: if the change would need that, stop and say so. Do not push.\n\n";

/// Marks a card whose work is a change to Heron's own code. The conversation it starts gets its own
/// copy of that code, and nothing leaves the copy until the owner brings it over.
pub const OWN_CODE: &str = "own_code";

pub fn is_own_code(card: &crate::store::Card) -> bool {
    card.kind == Kind::BotOffer.as_str() && card.params[OWN_CODE] == true
}

/// Offer a change to Heron's own code. The owner asked for what it adds in this conversation, so it
/// does not wait for suggestions to be on, or for room among them.
pub fn save_own_code(store: &Store, by: (&str, &str), title: &str, why: &str, brief: &str, now: i64) -> Result<i64> {
    let title = if parse::text_ok(title, "") { title } else { "Teach Heron something new" };
    let why = if parse::text_ok(title, why) { why } else { "You asked for something Heron can't do yet." };
    add(store, by, title, why, brief, now, true)
}

/// Save an offer, `by` being the conversation and the agent that made it. An error is worded for the bot that made it.
pub fn save(store: &Store, cfg: &Config, by: (&str, &str), title: &str, why: &str, brief: &str, now: i64) -> Result<i64> {
    if cfg.agent.proactive == "off" {
        bail!("the owner has suggestions turned off; mention the idea in your reply instead");
    }
    if room(store, cfg, now)? == 0 {
        bail!("enough suggestions are already waiting for the owner; mention the idea in your reply instead");
    }
    add(store, by, title, why, brief, now, false)
}

/// The open offers of an agent that was removed: nobody is left to do them.
pub fn take_down(store: &Store, agent: &str) -> Result<()> {
    for card in store.list_cards(true, 200)? {
        if card.kind == Kind::BotOffer.as_str() && card.evidence[0]["key"] == agent {
            store.answer_card(card.id, "dismissed", Some("ruled_out"), None)?;
        }
    }
    Ok(())
}

fn add(store: &Store, (session_id, agent): (&str, &str), title: &str, why: &str, brief: &str, now: i64, own_code: bool) -> Result<i64> {
    let (title, why, brief) = (title.trim(), why.trim(), brief.trim());
    if !parse::text_ok(title, why) {
        bail!("write a plain title of 4 to 80 characters and a reason of at most 200, with no link, address, phone number or path in either");
    }
    if brief.chars().count() < 10 || brief.chars().count() > MAX_BRIEF_CHARS || brief.contains(['\u{0}', '\u{1b}']) {
        bail!("the brief must say what to do, in 10 to {MAX_BRIEF_CHARS} characters");
    }
    let recent = store.cards_since(now - parse::REPEAT_WINDOW_SECS)?;
    if recent.iter().any(|c| c.title.eq_ignore_ascii_case(title)) {
        bail!("this was already offered; do not offer it again");
    }
    let name = crate::agents::agent_label(store, agent);
    let item = Evidence {
        id: "E1".into(),
        source: Source::Bot,
        origin: "bot".into(),
        reference: format!("session:{session_id}#{}", &crate::util::sha256_hex(title.to_lowercase().as_bytes())[..12]),
        label: format!("Offered by {name}, {}", crate::util::fmt_ts(now)),
        key: agent.into(),
        title: title.to_string(),
        excerpt: brief.to_string(),
        ts: now,
    };
    if rules::card_blocked(&store.suggestion_rules()?, Kind::BotOffer, &[&item]) {
        bail!("the owner asked not to be offered this");
    }
    store.add_card(&NewCard {
        kind: Kind::BotOffer.as_str().into(),
        class: Kind::BotOffer.class().into(),
        title: title.into(),
        why: why.into(),
        prompt: if own_code { format!("{OWN_CODE_RULES}{}", Kind::BotOffer.run_prompt(&[&item])) } else { Kind::BotOffer.run_prompt(&[&item]) },
        evidence: serde_json::json!([item.stored()]),
        params: if own_code { serde_json::json!({"brief": brief, OWN_CODE: true}) } else { serde_json::json!({"brief": brief}) },
        expires_at: Some(Kind::BotOffer.expires_at(&[&item], now)),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn on() -> Config {
        let mut c = Config::default();
        c.agent.proactive = "suggest".into();
        c
    }

    fn offer(store: &Store, cfg: &Config, title: &str) -> Result<i64> {
        save(store, cfg, ("s1", "heron"), title, "The tests are red.", "Run the tests, find why they fail, and fix it.", 1_000_000)
    }

    #[test]
    fn an_offer_shows_its_whole_brief_and_runs_it_as_outside_content() {
        let store = Store::in_memory().unwrap();
        let card = store.get_card(offer(&store, &on(), "Fix the failing tests").unwrap()).unwrap();
        assert_eq!((card.kind.as_str(), card.class.as_str(), card.status.as_str()), ("bot_offer", "run", "new"));
        assert_eq!(card.params["brief"], "Run the tests, find why they fail, and fix it.");
        assert!(!crate::util::without_untrusted(&card.prompt).contains("find why they fail"));
        assert!(card.evidence[0]["label"].as_str().unwrap().starts_with("Offered by Heron"));
    }

    #[test]
    fn offers_respect_the_switch_the_caps_the_rules_and_repeats() {
        let store = Store::in_memory().unwrap();
        assert!(offer(&store, &Config::default(), "Fix the failing tests").is_err(), "off by default");
        assert!(offer(&store, &on(), "Pay at pay-now.example").is_err());
        offer(&store, &on(), "Fix the failing tests").unwrap();
        assert!(offer(&store, &on(), "fix the FAILING tests").unwrap_err().to_string().contains("already offered"));
        let mut full = on();
        full.agent.proactive_open_cap = 1;
        assert!(offer(&store, &full, "Tidy the changelog").unwrap_err().to_string().contains("already waiting"));
        store.add_suggestion_rule("bot_offer", "bot", "heron", "", "card").unwrap();
        assert!(offer(&store, &on(), "Tidy the changelog").unwrap_err().to_string().contains("asked not"));
    }
}

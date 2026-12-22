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

/// Save an offer made in `session_id`. An error is worded for the bot that made it.
pub fn save(store: &Store, cfg: &Config, session_id: &str, title: &str, why: &str, brief: &str, now: i64) -> Result<i64> {
    if cfg.agent.proactive == "off" {
        bail!("the owner has suggestions turned off; mention the idea in your reply instead");
    }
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
    let agent = crate::agents::session_agent(store, session_id);
    let name = crate::agents::agent_label(store, &agent);
    let item = Evidence {
        id: "E1".into(),
        source: Source::Bot,
        origin: "bot".into(),
        reference: format!("session:{session_id}#{}", &crate::util::sha256_hex(title.to_lowercase().as_bytes())[..12]),
        label: format!("Offered by {name}, {}", crate::util::fmt_ts(now)),
        key: agent,
        title: title.to_string(),
        excerpt: brief.to_string(),
        ts: now,
    };
    if rules::card_blocked(&store.suggestion_rules()?, Kind::BotOffer, &[&item]) {
        bail!("the owner asked not to be offered this");
    }
    if room(store, cfg, now)? == 0 {
        bail!("enough suggestions are already waiting for the owner; mention the idea in your reply instead");
    }
    store.add_card(&NewCard {
        kind: Kind::BotOffer.as_str().into(),
        class: Kind::BotOffer.class().into(),
        title: title.into(),
        why: why.into(),
        prompt: Kind::BotOffer.run_prompt(&[&item]),
        evidence: serde_json::json!([item.stored()]),
        params: serde_json::json!({"brief": brief}),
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
        save(store, cfg, "s1", title, "The tests are red.", "Run the tests, find why they fail, and fix it.", 1_000_000)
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

//! Unfinished sessions of other AI tools (`crate::inherit`), offered as cards.
//!
//! Heron builds this card itself, with no model call: what it says is known, and the moment a usage
//! limit stops the owner's work may be the moment no model answers. Approving it goes through
//! `server::inherit::continue_session`, which writes the brief from the session as it is then.

use super::evidence::{Evidence, Source};
use super::{parse, rules, Kind};
use crate::config::{Config, OnLimit};
use crate::inherit::route::{self, Out};
use crate::inherit::{Found, Stop};
use crate::store::{Card, NewCard, Store};
use anyhow::Result;

/// Older than this, the owner has moved on.
const STALE_SECS: i64 = 3 * 86_400;
/// A session that was interrupted or failed may still be in the owner's hands for this long.
const IDLE_SECS: i64 = 2 * 3600;
/// While Heron picks up a limited session by itself, it gets this long before the owner is asked.
const AUTO_SECS: i64 = 5 * 60;
/// A session the owner went back to may be offered again after this long.
const AGAIN_SECS: i64 = 86_400;
/// The most of these cards open at once, so old sessions don't fill the list.
const MAX_OPEN: usize = 2;
const TITLE_CHARS: usize = 48;

/// Where a session's own conversation in Heron is recorded, once one continues it.
pub fn record_key(key: &str) -> String {
    format!("inherit:{key}")
}

/// The session a card offers to continue.
pub fn key_of(card: &Card) -> Option<&str> {
    card.params["session"].as_str().filter(|_| card.kind == Kind::ContinueSession.as_str())
}

/// Take down open cards for sessions that no longer need the owner: finished or picked up again in
/// their own tool, already continued by Heron, or no longer readable. `found` is every unfinished one.
pub fn retire(store: &Store, found: &[Found]) -> Result<()> {
    for card in store.list_cards(true, 200)? {
        let Some(key) = key_of(&card) else { continue };
        if !found.iter().any(|f| f.key == key) || store.kv_read(&record_key(key))?.is_some() {
            store.answer_card(card.id, "expired", None, None)?;
        }
    }
    Ok(())
}

/// The next session worth offering, if there is one. `found` is newest first.
pub fn next(store: &Store, cfg: &Config, found: &[Found], now: i64) -> Result<Option<NewCard>> {
    if store.list_cards(true, 200)?.iter().filter(|c| key_of(c).is_some()).count() >= MAX_OPEN {
        return Ok(None);
    }
    let (recent, ruleset) = (store.cards_since(now - parse::REPEAT_WINDOW_SECS)?, store.suggestion_rules()?);
    for f in found {
        let idle = now - f.last_activity;
        let limited = matches!(f.stop, Stop::Limited { .. });
        let wait = match (limited, cfg.inherit.on_limit) {
            (true, OnLimit::Auto) => AUTO_SECS,
            (true, OnLimit::Ask) => 0,
            (false, _) => IDLE_SECS,
        };
        if !f.stop.unfinished() || idle < wait || idle > STALE_SECS || store.kv_read(&record_key(&f.key))?.is_some() {
            continue;
        }
        let offered = |c: &Card| key_of(c) == Some(f.key.as_str()) && (c.status == "new" || c.status == "dismissed" || c.ts > now - AGAIN_SECS || f.last_activity <= c.ts);
        if recent.iter().any(offered) {
            continue;
        }
        let item = item(f);
        if rules::card_blocked(&ruleset, Kind::ContinueSession, &[&item]) {
            continue;
        }
        // Looked at last: it may open the keychain. Without an account to go on with, approving would fail.
        if limited && route::next(cfg, store, &Out::tool(f.provider), true)?.is_none() || !limited && crate::llm::is_demo(cfg) {
            continue;
        }
        let (title, why) = words(f);
        return Ok(Some(NewCard {
            kind: Kind::ContinueSession.as_str().into(),
            class: Kind::ContinueSession.class().into(),
            title,
            why,
            prompt: Kind::ContinueSession.run_prompt(&[&item]),
            evidence: serde_json::json!([item.stored()]),
            params: serde_json::json!({"session": f.key}),
            expires_at: Some(Kind::ContinueSession.expires_at(&[&item], now)),
        }));
    }
    Ok(None)
}

fn folder_name(f: &Found) -> &str {
    f.folder.trim_end_matches(['/', '\\']).rsplit(['/', '\\']).next().unwrap_or_default()
}

fn item(f: &Found) -> Evidence {
    let place = folder_name(f);
    Evidence {
        id: "E1".into(),
        source: Source::Session,
        origin: "session".into(),
        reference: format!("inherit:{}", f.key),
        label: format!("{} session{}", f.tool, if place.is_empty() { String::new() } else { format!(" in {place}") }),
        // "Don't suggest this again" leaves out the project, not only this one session.
        key: if f.folder.is_empty() { f.key.clone() } else { f.folder.clone() },
        title: f.title.clone(),
        excerpt: String::new(),
        ts: f.last_activity,
    }
}

/// The session's title is outside content: one that carries a link, an address or a path stays off the card.
fn words(f: &Found) -> (String, String) {
    let why = match f.stop {
        Stop::Limited { .. } => format!("{} reached its usage limit. Another of your model accounts goes on with it.", f.tool),
        Stop::Failed { .. } => format!("{} stopped on an error. Your model in Settings goes on with it.", f.tool),
        _ => format!("{} was interrupted before it was done. Your model in Settings goes on with it.", f.tool),
    };
    let short: String = f.title.split_whitespace().collect::<Vec<_>>().join(" ");
    let short = if short.chars().count() > TITLE_CHARS { format!("{}…", short.chars().take(TITLE_CHARS).collect::<String>().trim_end()) } else { short };
    let title = format!("Continue \"{short}\"");
    // The whole title is checked too: cutting it must not hide what a link or an address looks like.
    if short.is_empty() || !parse::text_ok(&title, &why) || parse::carries_target(&f.title) {
        return (format!("Continue your {} session", f.tool), why);
    }
    (title, why)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Saved cards carry the real time.
    static NOW: std::sync::LazyLock<i64> = std::sync::LazyLock::new(crate::util::now_ts);

    fn found(key: &str, stop: Stop, idle: i64) -> Found {
        Found { key: key.into(), session_ref: String::new(), tool: "Codex".into(), provider: "codex-cli", title: "Add a cart page".into(), folder: "/work/shop".into(), branch: String::new(), model: String::new(), stop, last_activity: *NOW - idle, size: 0 }
    }

    fn cfg() -> Config {
        let mut c = Config::default();
        // A local model: ready without a key.
        c.llm.provider = "http".into();
        c.llm.base_url = "http://127.0.0.1:9/v1".into();
        c.llm.model = "local".into();
        c
    }

    fn limited() -> Stop {
        Stop::Limited { resets_at: None, detail: "Limit".into() }
    }

    #[test]
    fn a_limited_session_becomes_one_card() {
        let (store, cfg) = (Store::in_memory().unwrap(), cfg());
        let f = [found("codex:a", limited(), 600)];
        let card = next(&store, &cfg, &f, *NOW).unwrap().expect("a card");
        assert_eq!((card.kind.as_str(), card.title.as_str()), ("continue_session", "Continue \"Add a cart page\""));
        assert!(card.why.contains("usage limit") && card.why.contains("Another of your model accounts"));
        assert_eq!((card.params["session"].as_str(), card.evidence[0]["key"].as_str()), (Some("codex:a"), Some("/work/shop")));
        store.add_card(&card).unwrap();
        assert_eq!(next(&store, &cfg, &f, *NOW).unwrap(), None, "offered once");
    }

    #[test]
    fn what_is_too_new_too_old_settled_or_ruled_out_is_not_offered() {
        let (store, cfg) = (Store::in_memory().unwrap(), cfg());
        let offered = |f: Found| next(&store, &cfg, &[f], *NOW).unwrap().is_some();
        assert!(!offered(found("codex:a", limited(), 60)), "Heron may still pick it up by itself");
        assert!(!offered(found("codex:a", Stop::Interrupted, 3600)), "the owner may be back in a moment");
        assert!(offered(found("codex:a", Stop::Interrupted, 3 * 3600)));
        assert!(!offered(found("codex:a", limited(), 4 * 86_400)));
        for stop in [Stop::Refused, Stop::Running, Stop::Finished] {
            assert!(!offered(found("codex:a", stop, 3 * 3600)));
        }
        store.kv_set(&record_key("codex:b"), "1 s").unwrap();
        assert!(!offered(found("codex:b", limited(), 600)), "Heron already continued it");
        store.add_suggestion_rule("continue_session", "sessions", "/work/shop", "", "card").unwrap();
        assert!(!offered(found("codex:a", limited(), 600)), "the owner ruled this project out");
        let mut ask = cfg.clone();
        ask.inherit.on_limit = OnLimit::Ask;
        assert!(next(&Store::in_memory().unwrap(), &ask, &[found("codex:a", limited(), 60)], *NOW).unwrap().is_some(), "nothing else would pick it up");
    }

    #[test]
    fn a_session_no_other_login_can_take_over_is_not_offered() {
        let (store, mut cfg) = (Store::in_memory().unwrap(), cfg());
        cfg.llm.provider = "codex-cli".into();
        assert_eq!(next(&store, &cfg, &[found("codex:a", limited(), 600)], *NOW).unwrap(), None);
    }

    #[test]
    fn a_title_with_a_link_stays_off_the_card() {
        let mut f = found("codex:a", limited(), 600);
        f.title = format!("{} see https://pay-now.example/x", "word ".repeat(12));
        assert_eq!(words(&f).0, "Continue your Codex session");
        f.title = "word ".repeat(40);
        assert!(words(&f).0.ends_with("…\""), "{}", words(&f).0);
    }

    #[test]
    fn a_card_goes_when_its_session_no_longer_needs_the_owner() {
        let (store, cfg) = (Store::in_memory().unwrap(), cfg());
        let all = [found("codex:a", limited(), 600), found("codex:b", limited(), 700), found("codex:c", limited(), 800)];
        for _ in 0..2 {
            store.add_card(&next(&store, &cfg, &all, *NOW).unwrap().unwrap()).unwrap();
        }
        assert_eq!(next(&store, &cfg, &all, *NOW).unwrap(), None, "two at a time");
        retire(&store, &all).unwrap();
        assert_eq!(store.list_cards(true, 10).unwrap().len(), 2);
        store.kv_set(&record_key("codex:a"), "1 s").unwrap();
        retire(&store, &all[..1]).unwrap();
        assert!(store.list_cards(true, 10).unwrap().is_empty(), "one was continued and the other is gone");
    }
}

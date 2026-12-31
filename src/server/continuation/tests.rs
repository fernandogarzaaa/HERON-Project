use super::*;

fn setup() -> (Store, Config, String, Offer) {
    paused("fixture", "never-persist")
}

fn paused(key: &str, token: &str) -> (Store, Config, String, Offer) {
    let store = Store::in_memory().unwrap();
    crate::risk_notice::accept_current(&store).unwrap();
    let mut cfg = Config::default();
    cfg.llm.provider = "anthropic".into();
    cfg.llm.base_url = "https://api.anthropic.com/v1".into();
    cfg.llm.model = "claude-opus-5-6".into();
    cfg.llm.max_tokens = 2048;
    cfg.agent.daily_token_limit = 0;
    cfg.agent.monthly_token_limit = 0;
    let id = store.create_session("Synthetic", "user").unwrap();
    let user = Message::user("Write a story");
    let request = Resumption::new(&cfg, &ChatRequest { messages: vec![user.clone()], ..Default::default() }, key).unwrap();
    let (reply, next) = request.finish(&json!({
        "type":"message","model":cfg.llm.model,"role":"assistant","stop_reason":"max_tokens",
        "stop_details":{"type":"max_tokens","resumption":{"type":"available","token":token}},
        "usage":{"input_tokens":8,"output_tokens":4},"content":[{"type":"text","text":"One."}]
    })).unwrap();
    store.append_message(&id, &user).unwrap();
    store.append_message(&id, &reply.message).unwrap();
    let messages = history(&store, Some(&id)).unwrap();
    let offer = Offer::new(&store, &cfg, Some(id.clone()), &messages, None, next.unwrap()).unwrap();
    (store, cfg, id, offer)
}

#[test]
fn ticket_is_bound_to_answer_account_model_and_clock_and_exposes_no_provider_state() {
    let (store, cfg, id, mut offer) = setup();
    assert!(offer.validate(&store, &cfg, "fixture", now_ts()).is_ok());
    let shown = offer.public("local-check").to_string();
    assert!(!shown.contains("never-persist") && !shown.contains("fixture") && !shown.contains("One."));
    assert!(!serde_json::to_string(&store.load_messages(&id).unwrap()).unwrap().contains("never-persist"));
    assert!(offer.validate(&store, &cfg, "different", now_ts()).is_err());
    assert!(offer.validate(&store, &cfg, "fixture", offer.request.expires).is_err());
    let mut other = cfg.clone();
    other.llm.model = "claude-sonnet-5-6".into();
    assert!(offer.validate(&store, &other, "fixture", now_ts()).is_err());
    let copy = store.create_session("Synthetic copy", "user").unwrap();
    for item in store.load_messages(&id).unwrap() {
        store.append_message(&copy, &item).unwrap();
    }
    offer.session = Some(copy);
    assert!(offer.validate(&store, &cfg, "fixture", now_ts()).is_err());
    offer.session = Some(id.clone());
    store.append_message(&id, &Message::assistant("Changed")).unwrap();
    assert!(offer.validate(&store, &cfg, "fixture", now_ts()).is_err());
}

#[test]
fn answer_replaces_the_old_tail_once_and_refuses_a_concurrent_edit() {
    let (store, cfg, id, offer) = setup();
    let before = offer.validate(&store, &cfg, "fixture", now_ts()).unwrap();
    let next = Message::assistant("One.\nTwo.");
    assert!(store.save_text_answer(&id, &before, None, &Message::assistant("Different")).is_err());
    store.save_text_answer(&id, &before, None, &next).unwrap();
    assert!(store.save_text_answer(&id, &before, None, &next).is_err());
    assert_eq!(store.load_messages(&id).unwrap(), vec![Message::user("Write a story"), next]);
    store.append_message(&id, &Message::tool("id", "outside")).unwrap();
    assert!(history(&store, Some(&id)).is_err());
}

#[test]
fn cap_and_taint_are_rechecked_before_any_continuation() {
    let (store, mut cfg, id, offer) = setup();
    cfg.agent.daily_token_limit = 1;
    assert!(offer.quote.check(&store, &cfg).is_err());
    cfg.agent.daily_token_limit = 0;
    store.kv_set("spending_limits", r#"{"day":0.000001}"#).unwrap();
    assert!(offer.validate(&store, &cfg, "fixture", now_ts()).is_err());
    store.kv_set("spending_limits", "{}").unwrap();
    assert!(offer.validate(&store, &cfg, "fixture", now_ts()).is_ok());
    store.kv_set(&format!("tainted:{id}"), "1").unwrap();
    assert!(offer.validate(&store, &cfg, "fixture", now_ts()).is_err());
}

#[tokio::test]
async fn an_answer_whose_fact_expired_is_not_sent_again() {
    for turned in ["expired", "changed"] {
        let (store, cfg, id, offer) = setup();
        let client = paid_text::client(610).await.unwrap();
        let fact = store.insert_memory("fact", "The owner lives at 5 Example Road", "", 0.9, "user", None, true, "hash-v1").unwrap();
        let item = store.get_memory(fact).unwrap().unwrap();
        store.record_answer(&id, &store.load_messages(&id).unwrap(), None, vec![(&item).into()]).unwrap();
        assert!(offer.validate(&store, &cfg, "fixture", now_ts()).is_ok());
        if turned == "expired" {
            store.kv_set(&format!("memory_until:{fact}"), "1").unwrap();
        } else {
            store.delete_memory(fact).unwrap();
        }
        assert!(history(&store, Some(&id)).is_err(), "{turned}: no new quote");
        assert!(offer.reserve(&store, &cfg, "fixture", &id, &client).is_err(), "{turned}: nor the one shown before");
        assert_eq!(store.load_messages(&id).unwrap().len(), 2, "the transcript stays");
        paid_text::assert_no_dispatch(&store);
    }
}

#[tokio::test]
async fn invalid_continuation_headers_leave_the_answer_and_budget_untouched() {
    let key = "fixture\ninvalid-header";
    let (store, cfg, id, offer) = paused(key, "private");
    let client = paid_text::client(610).await.unwrap();
    let before = offer.validate(&store, &cfg, key, now_ts()).unwrap();
    let err = offer.reserve(&store, &cfg, key, &id, &client).err().unwrap();
    assert!(err.to_string().contains("No request was sent"));
    assert!(!format!("{err:#}").contains("invalid-header"));
    assert_eq!(history(&store, Some(&id)).unwrap(), before);
    paid_text::assert_no_dispatch(&store);
}

#[tokio::test]
async fn oversized_continuations_stop_before_the_charge() {
    let (store, cfg, id, offer) = paused("fixture", &"x".repeat(8 * 1024 * 1024));
    let client = paid_text::client(610).await.unwrap();
    let err = offer.reserve(&store, &cfg, "fixture", &id, &client).err().unwrap();
    assert!(err.to_string().contains("too large"));
    paid_text::assert_no_dispatch(&store);
}

#[tokio::test]
async fn charge_is_reserved_once_and_adjusted_to_reported_usage_once() {
    let (store, cfg, id, offer) = setup();
    let client = paid_text::client(610).await.unwrap();
    let (_, request, hold) = offer.reserve(&store, &cfg, "fixture", &id, &client).unwrap();
    assert_eq!(request.url().as_str(), "https://api.anthropic.com/v1/messages");
    assert_eq!(store.spent("", None).unwrap(), offer.quote.hold_usd());
    let actual = Usage { prompt_tokens: 42, completion_tokens: 7, ..Default::default() };
    let settle = || store.with_conn(|db| {
        let tx = db.transaction()?;
        hold.settle(&tx, &actual)?;
        Ok(tx.commit()?)
    });
    settle().unwrap();
    assert!(settle().is_err());
    assert_eq!(store.spent("", None).unwrap(), offer.quote.usd(&actual));
    assert_eq!(store.usage_per_model("").unwrap(), vec![(cfg.llm.model, 42, 7, 1)]);
}

#[tokio::test]
async fn changed_conversation_privacy_revokes_an_offer_before_reserving_or_sending() {
    use crate::model_policy::{Blocked, ModelPolicy};

    let (store, cfg, id, offer) = setup();
    let client = paid_text::client(610).await.unwrap();
    assert!(history(&store, Some(&id)).is_ok());
    for policy in [ModelPolicy::LocalOnly, ModelPolicy::ZeroRetention] {
        policy.attach(&store, &id).unwrap();
        assert!(history(&store, Some(&id)).unwrap_err().is::<Blocked>());
        let err = offer.reserve(&store, &cfg, "fixture", &id, &client).err().unwrap();
        assert!(err.is::<Blocked>());
    }
    store.kv_set(&format!("session_model_policy:{id}"), "invalid").unwrap();
    assert!(offer.validate(&store, &cfg, "fixture", now_ts()).unwrap_err().is::<Blocked>());
    paid_text::assert_no_dispatch(&store);
}

#[tokio::test]
async fn a_changed_provider_model_invalidates_an_approved_text_request() {
    let (store, cfg, id, offer) = setup();
    let client = paid_text::client(610).await.unwrap();
    store.kv_set("spending_limits", r#"{"day":10}"#).unwrap();
    for reported in ["unknown-replacement", "claude-sonnet-5-6"] {
        crate::spending::routes::observe(&store, "anthropic:api.anthropic.com", &cfg.llm.model, reported).unwrap();
        assert!(offer.reserve(&store, &cfg, "fixture", &id, &client).is_err());
    }
    paid_text::assert_no_dispatch(&store);
}

#[tokio::test]
async fn a_changed_daily_rate_revokes_the_offer_and_new_quotes_respect_that_cap() {
    use crate::spend_guardrails::{self, GuardrailConfig, TokenPrice};
    let (store, cfg, id, offer) = setup();
    let client = paid_text::client(610).await.unwrap();
    spend_guardrails::save_price(&store, &cfg.llm.model, Some(TokenPrice { input: 100.0, output: 100.0 })).unwrap();
    assert!(offer.reserve(&store, &cfg, "fixture", &id, &client).is_err());
    let mut caps = GuardrailConfig::default();
    caps.global.usd = Some(0.1);
    spend_guardrails::save_config(&store, caps).unwrap();
    let messages = history(&store, Some(&id)).unwrap();
    assert!(Offer::new(&store, &cfg, Some(id), &messages, None, offer.request).is_err());
    paid_text::assert_no_dispatch(&store);
}

#[tokio::test]
async fn an_estimate_that_was_given_back_leaves_no_trace() {
    let (store, cfg, id, offer) = setup();
    let client = paid_text::client(610).await.unwrap();
    let release = |hold: Hold| store.with_conn(|db| {
        let tx = db.transaction()?;
        hold.resolve(&tx, false)?;
        Ok(tx.commit()?)
    });
    let (_, _, hold) = offer.reserve(&store, &cfg, "fixture", &id, &client).unwrap();
    let (_, _, other) = offer.reserve(&store, &cfg, "fixture", &id, &client).unwrap();
    release(hold).unwrap();
    assert_eq!(store.spent("", None).unwrap(), offer.quote.hold_usd());
    assert_eq!(store.usage_per_model("").unwrap()[0].3, 1);
    release(other).unwrap();
    let events: i64 = store.with_conn(|db| Ok(db.query_row("SELECT count(*) FROM spend_events", [], |r| r.get(0))?)).unwrap();
    assert_eq!((store.spent("", None).unwrap(), events), (0.0, 0));
    assert!(store.usage_per_model("").unwrap().is_empty());
}

fn finished(offer: &Offer, text: &str) -> Value {
    json!({"type":"message","model":offer.request.model,"role":"assistant","stop_reason":"end_turn",
        "usage":{"input_tokens":20,"output_tokens":5},"content":[{"type":"text","text":text}]})
}

#[tokio::test]
async fn a_paid_answer_is_saved_unless_the_conversation_changed() {
    for changed in [false, true] {
        let (store, cfg, id, offer) = setup();
        let client = paid_text::client(610).await.unwrap();
        let (messages, _, hold) = offer.reserve(&store, &cfg, "fixture", &id, &client).unwrap();
        // The limits and the account may change while the answer is on its way.
        store.kv_set("spending_limits", r#"{"day":0.000001}"#).unwrap();
        if changed {
            store.append_message(&id, &Message::user("Something else")).unwrap();
        }
        let raw = finished(&offer, " Two.");
        let cost = offer.quote.usd(&resumption::usage(&raw).unwrap());
        let saved = record(&store, &id, messages, offer, &hold, &raw);
        assert_eq!(store.spent("", None).unwrap(), cost);
        let now = store.load_messages(&id).unwrap();
        if changed {
            assert!(saved.err().unwrap().to_string().contains("paid for"));
            assert_eq!(now.last().unwrap().text(), "Something else");
        } else {
            assert_eq!(now.last().unwrap().text(), "One. Two.");
        }
    }
}

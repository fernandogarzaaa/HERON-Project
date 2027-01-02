use super::*;
use crate::store::NewCard;

fn card(h: &Harness, title: &str, asked: i64) -> i64 {
    let card = NewCard { kind: "email_reply".into(), class: "run".into(), title: title.into(), why: "why".into(), prompt: "p".into(), evidence: json!([{"source": "email", "label": "Re: lunch"}]), params: json!({}), expires_at: None };
    let id = h.app.store.add_card(&card).unwrap();
    h.app.store.with_conn(|c| Ok(c.execute("UPDATE suggestions SET ts=?1 WHERE id=?2", [asked, id])?)).unwrap();
    id
}

fn replies(texts: &[Value]) -> Arc<ScriptedLlm> {
    Arc::new(ScriptedLlm::new(texts.iter().map(|t| Message::assistant(t.to_string())).collect()))
}

fn asked(llm: &ScriptedLlm) -> Vec<String> {
    llm.requests.lock().unwrap().iter().map(|r| r.messages[0].text().to_string()).collect()
}

#[tokio::test]
async fn heron_guesses_without_the_answer_and_shows_its_score() {
    let llm = replies(&[json!([{"q": "Q1", "answer": "yes", "sure": 80, "why": "You answer your sister."}, {"q": "Q2", "answer": "yes", "sure": 60, "why": "Most are a yes."}])]);
    let h = harness(llm.clone(), true, |_| {}).await;
    let store = &h.app.store;
    let now = crate::util::now_ts();
    let (no, open) = (card(&h, "Write to the newsletter", now - 50), card(&h, "Write to your sister", now - 40));
    h.json("POST", &format!("/suggestions/{no}"), json!({"action": "dismiss", "reason": "not_useful"})).await;
    store.insert_memory("preference", "No newsletters, ever", "", 0.9, "user", None, true, "").unwrap();
    let older = store.insert_memory("preference", "Answers family first", "", 0.9, "user", None, true, "").unwrap();
    store.with_conn(|c| Ok(c.execute("UPDATE memories SET created_at=?1, updated_at=?1 WHERE id=?2", [now - 900, older])?)).unwrap();

    let before = h.json("GET", "/stand-in", Value::Null).await;
    assert_eq!((&before["on"], &before["answered"], &before["to_guess"], &before["calls"]), (&json!(false), &json!(1), &json!(2), &json!(1)));
    let held = h.json("POST", "/stand-in/guess", json!({})).await;
    assert!(held["note"].as_str().unwrap().contains("Turn this on") && llm.requests.lock().unwrap().is_empty(), "off until the owner turns it on");

    h.json("POST", "/stand-in", json!({"on": true})).await;
    let after = h.json("POST", "/stand-in/guess", json!({})).await;
    let prompt = asked(&llm).remove(0);
    assert!(prompt.contains("Q1. [Suggestions] Write to your sister") && prompt.contains("Q2. [Suggestions] Write to the newsletter"), "the open one first: {prompt}");
    assert!(prompt.contains("Answers family first"));
    assert!(!prompt.contains("Answer: ") && !prompt.contains("No newsletters"), "neither the answer nor what was saved after the question");
    assert!(llm.requests.lock().unwrap()[0].tools.is_empty());
    assert_eq!((&after["waiting"], &after["before"], &after["to_guess"], &after["left_today"]), (&json!(1), &json!(0), &json!(0), &json!(98)));
    assert_eq!(after["guesses"].as_array().unwrap().len(), 1);
    assert!(!after.to_string().contains("sister"), "a guess about an open question is not shown: {after}");
    assert_eq!((&after["guesses"][0]["guess"], &after["guesses"][0]["answer"], &after["guesses"][0]["before"]), (&json!(true), &json!(false), &json!(false)));
    assert_eq!((&after["score"]["total"], &after["score"]["right"], &after["score"]["verdict"]), (&json!(1), &json!(0), &json!("early")));

    assert_eq!(store.get_card(open).unwrap().status, "new", "a guess answers nothing");
    store.answer_card(open, "approved", None, None).unwrap();
    let answered = h.json("GET", "/stand-in", Value::Null).await;
    assert_eq!((&answered["waiting"], &answered["before"], &answered["score"]["right"]), (&json!(0), &json!(1), &json!(1)));
    assert_eq!(answered["guesses"][0]["why"], "You answer your sister.");

    assert_eq!(h.send("POST", "/stand-in", json!({"forget": true})).await.status, 400, "it is still on");
    let gone = h.json("POST", "/stand-in", json!({"on": false, "forget": true})).await;
    assert_eq!((&gone["has_guesses"], &gone["score"]["total"], &gone["on"]), (&json!(false), &json!(0), &json!(false)));
}

#[tokio::test]
async fn guessing_keeps_to_the_daily_limit_the_pause_and_the_spending_limit() {
    let yes = |n: usize| Value::Array((1..=n).map(|i| json!({"q": format!("Q{i}"), "answer": "yes", "sure": 70, "why": "."})).collect());
    let llm = replies(&[yes(2), json!("no list"), yes(3)]);
    let h = harness(llm.clone(), true, |_| {}).await;
    let now = crate::util::now_ts();
    for n in 0..8 {
        card(&h, &format!("Card {n}"), now - 100 + n);
    }
    assert_eq!(h.send("POST", "/stand-in", json!({"daily": 0})).await.status, 400);
    h.json("POST", "/stand-in", json!({"on": true, "daily": 2})).await;
    h.app.stand_in_tick().await.unwrap();
    h.app.stand_in_tick().await.unwrap();
    assert_eq!(asked(&llm).len(), 1, "one call in half an hour");
    let full = h.json("POST", "/stand-in/guess", json!({})).await;
    assert!(full["note"].as_str().unwrap().contains("limit of 2") && asked(&llm).len() == 1, "{full}");
    assert_eq!((&full["waiting"], &full["left_today"]), (&json!(2), &json!(0)));

    h.json("POST", "/stand-in", json!({"daily": 5})).await;
    h.app.set_paused(true);
    assert!(h.json("POST", "/stand-in/guess", json!({})).await["note"].as_str().unwrap().contains("paused"));
    h.app.set_paused(false);
    let unread = h.json("POST", "/stand-in/guess", json!({})).await;
    assert!(unread["note"].as_str().unwrap().contains("did not answer") && unread["waiting"] == 2, "a reply without a list is no guess");
    assert_eq!(unread["left_today"], 0, "a call that came to nothing counts as well");
    assert_eq!(h.app.background_budget().0, 30, "both calls come off the daily allowance for background work");

    let llm = replies(&[yes(1)]);
    let spent = harness(llm.clone(), true, |c| c.agent.background_tokens_per_day = 1).await;
    for n in 0..11 {
        card(&spent, &format!("Card {n}"), now - 100 + n);
    }
    spent.json("POST", "/stand-in", json!({"on": true})).await;
    assert_eq!(spent.json("POST", "/stand-in/guess", json!({})).await["waiting"], 1);
    let held = spent.json("POST", "/stand-in/guess", json!({})).await;
    assert!(held["note"].as_str().unwrap().contains("allowance") && asked(&llm).len() == 1);
}

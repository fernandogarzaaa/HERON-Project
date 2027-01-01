use super::*;

const QUESTION: &str = "What should I do this weekend?";
const ORIGINAL: &str = "Take the greenway near Millfield.";
const PRIVATE: &str = "Lives in Millfield";
const KEPT: &str = "Prefers cycling";

async fn example(reply: Message) -> (Harness, Arc<ScriptedLlm>, String, i64, i64) {
    let model = Arc::new(ScriptedLlm::new(vec![Message::assistant(ORIGINAL), reply]));
    let h = harness(model.clone(), true, |cfg| cfg.agent.neural_memory = false).await;
    let add = |text, confirmed| h.app.store.insert_memory("profile", text, "", 0.9,
        if confirmed { "user" } else { "email" }, None, confirmed, "").unwrap();
    let omit = add(PRIVATE, true);
    let keep = add(KEPT, true);
    add("Unconfirmed address", false);
    let long = "Beyond prompt budget ".repeat(400);
    add(&long, true);
    let events = h.chat(json!({"message": QUESTION})).await.all().await;
    let chat = find(&events, "session")["id"].as_str().unwrap().to_string();
    idle(&h, &chat).await;
    (h, model, chat, omit, keep)
}

fn inspect_body() -> Value {
    json!({"action":"inspect","position":1,"answer":ORIGINAL})
}

#[tokio::test]
async fn a_fresh_answer_contains_only_the_other_supplied_facts_and_never_replays_a_tool() {
    let (h, model, chat, omit, keep) = example(Message::assistant("Try a cycling trail.")).await;
    let route = format!("/sessions/{chat}/answer-context");
    let original = h.app.store.load_messages(&chat).unwrap();
    let view = h.json("POST", &route, inspect_body()).await;
    let facts = view["supplied"].as_array().unwrap();
    assert_eq!(facts.len(), 2, "{view}");
    for (id, text) in [(omit, PRIVATE), (keep, KEPT)] {
        assert!(facts.iter().any(|x| x["id"] == id && x["snippet"] == text));
    }
    let again = json!({"action":"omit","ticket":view["ticket"],"memory_id":omit});
    assert!(view["ticket"].is_string());
    let result = h.json("POST", &route, again.clone()).await;
    assert_eq!(result["answer"], "Try a cycling trail.");
    assert_eq!(h.send("POST", &route, again).await.status, 409);
    assert_eq!(h.app.store.load_messages(&chat).unwrap(), original);
    assert_eq!(h.app.store.get_memory(omit).unwrap().unwrap().content, PRIVATE);
    let requests = model.requests.lock().unwrap();
    assert_eq!(requests.len(), 2);
    let first = requests[0].messages[0].text();
    assert!(first.contains(PRIVATE) && first.contains(KEPT));
    assert!(!first.contains("Unconfirmed address") && !first.contains("Beyond prompt budget"));
    let second = &requests[1];
    assert!(second.tools.is_empty());
    assert_eq!(second.messages.len(), 2);
    assert_eq!(second.messages[1].text(), QUESTION);
    assert!(second.messages[0].text().contains(KEPT));
    assert!(!second.messages[0].text().contains("Millfield"));
    assert!(!second.messages[0].text().contains(&format!("\"id\":{omit}")));
}

#[tokio::test]
async fn hidden_borrowed_and_changed_memory_cannot_authorize_a_model_call() {
    let (h, model, chat, omit, keep) = example(Message::assistant("never")).await;
    let route = format!("/sessions/{chat}/answer-context");
    let view = h.json("POST", &route, inspect_body()).await;
    let wrong = json!({"action":"omit","ticket":view["ticket"],"memory_id":100000});
    assert_eq!(h.send("POST", &route, wrong).await.status, 409);
    assert!(h.app.store.delete_memory(omit).unwrap());
    let stale = json!({"action":"omit","ticket":view["ticket"],"memory_id":keep});
    assert_eq!(h.send("POST", &route, stale).await.status, 409);
    let changed = h.json("POST", &route, inspect_body()).await;
    assert!(changed["ticket"].is_null());
    assert!(!changed.to_string().contains(PRIVATE));
    assert!(changed.to_string().contains(KEPT));
    crate::show::mark_borrowed(&h.app.store, &chat).unwrap();
    assert_eq!(h.send("POST", &route, inspect_body()).await.status, 404);
    assert_eq!(model.requests.lock().unwrap().len(), 1);
}

#[tokio::test]
async fn changing_a_future_deadline_retains_attribution_and_revokes_the_old_ticket() {
    let (h, model, chat, omit, _) = example(Message::assistant("A new idea.")).await;
    let store = &h.app.store;
    let route = format!("/sessions/{chat}/answer-context");
    let view = h.json("POST", &route, inspect_body()).await;
    let before = store.memory_impact(omit).unwrap().unwrap();
    let until = crate::util::now_ts() + 3600;
    assert!(store.set_memory_deadline(omit, &before.revision, Some(until)).unwrap());
    let stale = json!({"action":"omit","ticket":view["ticket"],"memory_id":omit});
    assert_eq!(h.send("POST", &route, stale).await.status, 409);
    assert_eq!(model.requests.lock().unwrap().len(), 1);
    let changed = h.json("POST", &route, inspect_body()).await;
    assert!(changed["supplied"].as_array().unwrap().iter()
        .any(|x| x["id"] == omit && x["valid_until"] == until && x["snippet"] == PRIVATE));
    assert!(changed["ticket"].is_string());
    assert_ne!(view["ticket"], changed["ticket"]);
    assert!(!store.set_memory_deadline(omit, &before.revision, None).unwrap());
}

#[tokio::test]
async fn a_provider_cannot_request_an_action_on_the_text_only_path() {
    let (h, model, chat, omit, _) = example(ScriptedLlm::tool_call("forget", json!({"id":1}))).await;
    let route = format!("/sessions/{chat}/answer-context");
    let view = h.json("POST", &route, inspect_body()).await;
    let again = json!({"action":"omit","ticket":view["ticket"],"memory_id":omit});
    assert_eq!(h.send("POST", &route, again.clone()).await.status, 400);
    assert_eq!(h.send("POST", &route, again).await.status, 409);
    assert_eq!(h.app.store.get_memory(omit).unwrap().unwrap().content, PRIVATE);
    assert_eq!(model.requests.lock().unwrap().len(), 2);
}

#[tokio::test]
async fn expiry_withholds_the_cached_answer_and_its_summary_but_keeps_the_transcript() {
    let (h, model, chat, omit, _) = example(Message::assistant("A bike ride.")).await;
    let store = &h.app.store;
    store.set_session_summary(&chat, "Earlier recommendation for the greenway.").unwrap();
    assert!(store.session_summary(&chat).is_some());
    assert_eq!(store.search_session_summaries("greenway", 1).unwrap().len(), 1);
    store.kv_set(&format!("memory_until:{omit}"), "1").unwrap();
    assert!(store.session_summary(&chat).is_none());
    assert!(store.search_session_summaries("greenway", 1).unwrap().is_empty());
    let route = format!("/sessions/{chat}/answer-context");
    let view = h.json("POST", &route, inspect_body()).await;
    assert!(!view.to_string().contains("Millfield"));
    assert!(view["ticket"].is_null());
    h.chat(json!({"session_id":chat, "message":"What else?"})).await.all().await;
    idle(&h, &chat).await;
    assert_eq!(store.load_messages(&chat).unwrap()[1].text(), ORIGINAL);
    let requests = model.requests.lock().unwrap();
    let messages = &requests.last().unwrap().messages;
    assert!(messages.iter().all(|m| !m.text().contains("Millfield") && !m.text().contains("greenway")));
    assert!(messages[0].text().contains(KEPT));
}

#[tokio::test]
async fn a_short_fact_that_expired_hides_nothing_in_other_conversations() {
    let store = Store::in_memory().unwrap();
    let expire = |text: &str| {
        let id = store.insert_memory("fact", text, "", 0.9, "user", None, true, "").unwrap();
        store.kv_set(&format!("memory_until:{id}"), "1").unwrap();
    };
    expire("May");
    let other = store.create_session("Permit", "user").unwrap();
    store.set_session_summary(&other, "The task may be approved in July.").unwrap();
    assert!(store.session_summary(&other).is_some());
    assert_eq!(store.search_session_summaries("July", 5).unwrap().len(), 1);
    // A whole sentence is the fact itself, wherever it stands.
    expire("Moves to Porto in July");
    store.set_session_summary(&other, "The owner moves to Porto in July.").unwrap();
    assert!(store.session_summary(&other).is_none());
}

#[tokio::test]
async fn compaction_moves_retained_attribution_and_does_not_revive_the_removed_reply() {
    let (h, _, chat, _, _) = example(Message::assistant("Try the canal path.")).await;
    let store = &h.app.store;
    let route = format!("/sessions/{chat}/answer-context");
    h.chat(json!({"session_id":chat, "message":"What else?"})).await.all().await;
    idle(&h, &chat).await;
    let transcript = store.load_messages(&chat).unwrap();
    let answer = transcript.last().unwrap().text();
    let fresh = json!({"action":"inspect","position":3,"answer":answer});
    let view = h.json("POST", &route, fresh).await;
    assert!(view["ticket"].is_string());
    store.replace_after_compaction(&chat, &transcript[2..], 2).unwrap();
    assert_eq!(h.send("POST", &route, inspect_body()).await.status, 409);
    // The client still shows the whole conversation, so the answer keeps its place in it.
    let session = h.json("GET", &format!("/sessions/{chat}"), Value::Null).await;
    assert_eq!(session["messages"].as_array().unwrap().len(), transcript.len());
    let retained = h.json("POST", &route, json!({"action":"inspect","position":3,"answer":answer})).await;
    assert_eq!(retained["supplied"], view["supplied"]);
    assert_ne!(retained["ticket"], view["ticket"]);
}

#[tokio::test]
async fn forgetting_includes_earlier_wording_and_only_answers_still_in_chat() {
    let (h, _, chat, omit, _) = example(Message::assistant("never")).await;
    let store = &h.app.store;
    let current = store.replace_memory(omit, "profile", "Lives in Porto", "", 0.9, "user", None, true, "").unwrap();
    let route = format!("/memories/{current}/impact");
    let before = h.json("GET", &route, Value::Null).await;
    assert_eq!(before["history"][0]["id"], omit);
    assert_eq!(before["answer_references"], 1);
    store.replace_after_compaction(&chat, &[], 2).unwrap();
    let after = h.json("GET", &route, Value::Null).await;
    assert_eq!(after["answer_references"], 0);
    let stale = json!({"action":"forget","revision":before["revision"]});
    assert_eq!(h.send("POST", &route, stale).await.status, 409);
    assert!(store.get_memory(current).unwrap().is_some());
}

#[tokio::test]
async fn a_waiting_correction_shows_the_same_expiry_in_the_list_and_impact() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let store = &h.app.store;
    let saved = store.insert_memory("fact", "Lives in Porto", "", 0.5, "user", None, true, "").unwrap();
    let pending = store.insert_memory("fact", "Lives near Porto", "", 0.5, "email", None, false, "").unwrap();
    store.set_correction(pending, saved).unwrap();
    let until = chrono::Utc::now().timestamp() + 3600;
    let revision = store.memory_impact(saved).unwrap().unwrap().revision;
    assert!(store.set_memory_deadline(saved, &revision, Some(until)).unwrap());
    let list = h.json("GET", "/memories", Value::Null).await;
    let row = list.as_array().unwrap().iter().find(|r| r["id"] == pending).unwrap();
    assert_eq!(row["corrects"], "Lives in Porto");
    assert_eq!(row["valid_until"], until);
    assert_eq!(store.memory_impact(pending).unwrap().unwrap().valid_until, Some(until));
    store.kv_set(&format!("memory_until:{saved}"), "1").unwrap();
    assert_eq!(h.json("GET", "/memories", Value::Null).await, json!([]));
    assert_eq!(h.json("POST", &format!("/memories/{pending}/confirm"), json!({})).await["confirmed"], false);
}

#[tokio::test]
async fn a_waiting_memory_reworded_after_it_was_shown_needs_its_own_confirmation() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let store = &h.app.store;
    let shown = "Invoices over 1,500 dollars need a second approver";
    let changed = "Invoices over 15,000 dollars need a second approver";
    let id = store.insert_memory("fact", shown, "", 0.5, "agent", None, false, "").unwrap();
    store.update_memory(id, changed, "", 0.5, None, false, "").unwrap();
    let path = format!("/memories/{id}/confirm");
    assert_eq!(h.json("POST", &path, json!({"content": shown})).await["confirmed"], false);
    assert!(!store.get_memory(id).unwrap().unwrap().confirmed);
    assert_eq!(h.json("POST", &path, json!({"content": changed})).await["confirmed"], true);
}

#[tokio::test]
async fn only_a_desktop_owner_can_preview_expire_and_renew_a_fact() {
    let (h, _, chat, omit, _) = example(Message::assistant("never")).await;
    let route = format!("/memories/{omit}/impact");
    let preview = h.json("GET", &route, Value::Null).await;
    let change = json!({"action":"valid_through", "date":chrono::Local::now().date_naive().to_string(), "revision":preview["revision"]});
    for (path, body) in [
        (format!("/api{route}"), change.clone()),
        (format!("/api/sessions/{chat}/answer-context"), inspect_body()),
    ] {
        let page = h.request("POST", &path, body, "x-heron-token: test-token\r\nsec-fetch-site: same-origin\r\n").await;
        assert_eq!(page.status, 403);
    }
    assert!(h.json("POST", &route, change.clone()).await["valid_until"].is_i64());
    assert_eq!(h.send("POST", &route, change).await.status, 409);
    h.app.store.kv_set(&format!("memory_until:{omit}"), "1").unwrap();
    let expired = h.json("GET", "/memories/expired", Value::Null).await;
    assert_eq!(expired[0]["id"], omit);
    assert!(!h.json("GET", "/memories", Value::Null).await.to_string().contains(PRIVATE));
    let detail = h.json("GET", &route, Value::Null).await;
    assert_eq!(detail["expired"], true);
    let renew = json!({"action":"no_end_date","revision":detail["revision"]});
    h.json("POST", &route, renew.clone()).await;
    assert_eq!(h.send("POST", &route, renew).await.status, 409);
    assert_eq!(h.json("GET", "/memories/expired", Value::Null).await, json!([]));
    assert_eq!(h.app.store.get_memory(omit).unwrap().unwrap().content, PRIVATE);
}

#[test]
fn a_fact_without_words_can_be_left_out_like_any_other() {
    let store = Store::in_memory().unwrap();
    let id = store.insert_memory("profile", ".", "", 0.9, "user", None, true, "").unwrap();
    let facts = [store.get_memory(id).unwrap().unwrap()];
    assert!(crate::server::answer_context::omit(&facts, id, QUESTION).is_ok());
}

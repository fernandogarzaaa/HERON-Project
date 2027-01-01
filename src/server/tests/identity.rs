use super::*;

#[tokio::test]
async fn a_team_plan_follows_the_main_name_without_renaming_the_settings_account() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    for (name, label) in [("Reed", "Reed's model"), ("Finch", "Finch's model")] {
        h.json("POST", "/persona", json!({"name": name})).await;
        let plan = h.json("POST", "/teams/plan", json!({"members": [{"account": "settings"}]})).await;
        let member = &plan["members"][0];
        assert_eq!(member["name"], label);
        assert_eq!(member["account_name"], label);
        assert_eq!(member["account"], crate::accounts::SETTINGS);
    }
}

#[tokio::test]
async fn a_bad_main_name_leaves_the_persona_and_settings_untouched() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let name = "e\u{301}".repeat(20);
    let saved = h.json("POST", "/persona", json!({"name": format!(" {name} "), "text": "Give short answers in plain language."})).await;
    assert_eq!(saved["name"], name);
    for bad in [json!("  "), json!(null), json!(7), json!("e\u{301}".repeat(21)), json!("Ae\nBee"), json!("Ae\u{200B}Bee"), json!("Ae\u{202E}Bee")] {
        let reply = h.send("POST", "/persona", json!({"name": bad, "text": "Always begin with a detailed summary."})).await;
        assert_eq!(reply.status, 400, "{bad}");
        assert!(reply.json().await["error"].is_string());
        assert_eq!(h.send("POST", "/settings", json!({"name": bad, "auto_memory": true})).await.status, 400, "{bad}");
        assert_eq!(h.json("GET", "/persona", Value::Null).await, saved);
        assert!(!h.app.cfg().agent.auto_memory);
    }
    assert_eq!(h.send("POST", "/persona", json!({"text": 1, "name": "Pip"})).await.status, 400);
    assert_eq!(h.json("POST", "/persona", json!({"text": "Give one concrete example every time."})).await["name"], name);
}

#[tokio::test]
async fn the_main_bot_and_named_bots_share_one_set_of_names_and_aliases() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let before = h.json("POST", "/persona", json!({"name": "Élan", "text": "Give short answers in plain language."})).await;
    h.json("POST", "/agents", json!({"name": "Eli", "call_names": ["Straße", "Pip"]})).await;
    h.json("POST", "/agents", json!({"name": "River"})).await;
    let roster = h.json("GET", "/agents", Value::Null).await;
    for name in [" ELI ", "straße", "pIP"] {
        assert_eq!(h.send("POST", "/persona", json!({"name": name, "text": "Start every answer with a question."})).await.status, 409);
        assert_eq!(h.send("POST", "/settings", json!({"name": name, "auto_memory": true})).await.status, 409);
    }
    assert_eq!(h.json("GET", "/persona", Value::Null).await, before);
    assert!(!h.app.cfg().agent.auto_memory);
    for bad in [
        json!({"name": " éLAN "}),
        json!({"name": "Élan", "voice_engine": "system", "voice_id": "system"}),
        json!({"name": "Blue", "call_names": [" ÉLAN "]}),
        json!({"name": "Blue", "call_names": [" straße "]}),
    ] {
        assert_eq!(h.send("POST", "/agents", bad.clone()).await.status, 409);
        assert_eq!(h.send("POST", "/agents/river", bad).await.status, 409);
        assert_eq!(h.json("GET", "/agents", Value::Null).await, roster);
    }
    assert_eq!(h.json("POST", "/settings", json!({"name": " New Name "})).await["name"], "New Name");
    assert_eq!(h.json("POST", "/agents", json!({"name": "Élan"})).await["name"], "Élan");
}

#[tokio::test]
async fn an_agent_edit_saves_the_voice_and_name_together() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    h.json("POST", "/agents", json!({"name": "Élan"})).await;
    let mut river = crate::agents::create(&h.app.store, "River", "Keep notes.", "ask", vec!["Brook".into()]).unwrap();
    river.voice = crate::voices::AgentVoice { engine: "kokoro".into(), voice_id: "af_bella".into() };
    crate::agents::save(&h.app.store, &river).unwrap();
    let roster = h.json("GET", "/agents", Value::Null).await;
    for (bad, status) in [
        (json!({"name": "Élan", "voice_engine": "system", "voice_id": "system"}), 409),
        (json!({"name": "Dawn", "voice_engine": "system", "voice_id": "unknown", "call_names": []}), 400),
        (json!({"name": "Dawn", "voice_engine": "system"}), 400),
        (json!({"name": "Dawn", "voice_id": "system"}), 400),
        (json!({"name": "Dawn", "voice_engine": "system", "voice_id": "system", "mode_ceiling": "invalid"}), 400),
    ] {
        assert_eq!(h.send("POST", "/agents/river", bad).await.status, status);
        assert_eq!(h.json("GET", "/agents", Value::Null).await, roster);
    }
    let saved = h.json("POST", "/agents/river", json!({"name": "Dawn", "voice_engine": "system", "voice_id": "system",
        "mode_ceiling": "readonly", "instructions": "Review notes.", "identity": {"title": "Reviewer"}, "look": {"body": "cat"}})).await;
    assert_eq!(saved["name"], "Dawn");
    assert_eq!(saved["voice"], json!({"engine": "system", "voice_id": "system"}));
    assert_eq!(saved["mode_ceiling"], "readonly");
    assert_eq!(saved["instructions"], "Review notes.");
    assert_eq!(saved["identity"]["title"], "Reviewer");
    assert_eq!(saved["look"]["body"], "cat");
    assert_eq!(saved["call_names"], json!(["Brook"]));
    assert_eq!(h.json("GET", "/agents", Value::Null).await[2], saved);
}

#[tokio::test]
async fn omitting_call_names_keeps_them_and_an_empty_list_releases_them() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    h.json("POST", "/agents", json!({"name": "River", "call_names": ["Brook"]})).await;
    let saved = h.json("POST", "/agents/river", json!({"name": "Dawn"})).await;
    assert_eq!(saved["call_names"], json!(["Brook"]));
    assert_eq!(h.send("POST", "/agents", json!({"name": "Brook"})).await.status, 409);
    for bad in [json!(null), json!("Brook"), json!([42]), json!(["Lake", false])] {
        assert_eq!(h.send("POST", "/agents/river", json!({"call_names": bad})).await.status, 400);
        assert_eq!(h.json("GET", "/agents", Value::Null).await[1], saved);
    }
    assert_eq!(h.json("POST", "/agents/river", json!({"call_names": []})).await["call_names"], json!([]));
    assert_eq!(h.json("POST", "/agents", json!({"name": "Brook"})).await["name"], "Brook");
}

#[tokio::test]
async fn chat_routes_the_custom_main_name_without_losing_a_longer_match_or_outside_content() {
    use crate::agent::Origin;
    use crate::agents::route_chat;
    let h = harness(scripted(vec![]), true, |_| {}).await;
    h.json("POST", "/persona", json!({"name": "Élan"})).await;
    h.json("POST", "/agents", json!({"name": "Élan Two"})).await;
    let store = &h.app.store;
    let from = route_chat(store, None, "@élan Two, take this", None, Origin::User).unwrap();
    assert_ne!(from.agent_id, "heron");
    assert_eq!(from.text, "take this");
    store.kv_set(&format!("tainted:{}", from.session_id), "1").unwrap();
    for message in ["@Élan, continue", "@élan continue", "@Heron continue"] {
        let to = route_chat(store, Some(&from.session_id), message, None, Origin::Phone).unwrap();
        assert_eq!((to.agent_id.as_str(), to.text.as_str()), ("heron", "continue"));
        assert_eq!(to.from_session.as_deref(), Some(from.session_id.as_str()));
        assert_eq!(store.kv_read(&format!("tainted:{}", to.session_id)).unwrap().as_deref(), Some("1"));
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn simultaneous_rename_and_create_cannot_both_claim_a_name() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let (main, other) = tokio::join!(
        h.send("POST", "/persona", json!({"name": "Pip", "text": "Open with the answer and one example."})),
        h.send("POST", "/agents", json!({"name": "PIP"}))
    );
    assert!(matches!((main.status, other.status), (200, 409) | (409, 200)));
    let agents = h.json("GET", "/agents", Value::Null).await;
    assert_eq!(agents.as_array().unwrap().iter().filter(|a| a["name"].as_str().unwrap().eq_ignore_ascii_case("Pip")).count(), 1);
    assert_eq!(h.json("GET", "/persona", Value::Null).await["is_default"], main.status == 409);
}

#[tokio::test]
async fn desktop_starters_use_server_rules_and_keep_stricter_choices() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    for bad in [json!("unknown"), json!(""), json!(null), json!(false)] {
        assert_eq!(h.send("POST", "/agents", json!({"starter": bad, "name": "Scout"})).await.status, 400, "{bad}");
    }
    assert_eq!(h.json("GET", "/agents", Value::Null).await.as_array().unwrap().len(), 1);

    let made = h.json("POST", "/agents", json!({"starter": "builder", "name": "Chip", "mode_ceiling": "readonly",
        "identity": {"title": "Desk reviewer"}, "look": {"body": "cat"}, "instructions": "Only review changes in this folder.",
        "rules": [{"pattern": "*", "verdict": "allow"}], "harness": "codex"})).await;
    assert_eq!(made["mode_ceiling"], "readonly");
    assert_eq!(made["look"]["body"], "cat");
    assert_eq!(made["identity"]["title"], "Desk reviewer");
    assert_eq!(made["instructions"], "Only review changes in this folder.");
    let reviewer = h.json("POST", "/agents", json!({"starter": "reviewer", "mode_ceiling": "yolo"})).await;
    assert_eq!(reviewer["name"], "Sage");
    assert_eq!(reviewer["mode_ceiling"], "readonly");
    assert_eq!(reviewer["look"]["body"], "rabbit");
    let buddy = h.json("POST", "/agents", json!({"starter": "buddy", "mode_ceiling": "auto"})).await;
    assert_eq!(buddy["mode_ceiling"], "ask");
    h.json("POST", "/agents", json!({"name": "Custom", "mode_ceiling": "auto"})).await;
    let saved = crate::agents::list(&h.app.store).unwrap();
    let chip = saved.iter().find(|a| a.name == "Chip").unwrap();
    assert_eq!(chip.harness.as_deref(), Some("claude-code"));
    assert_eq!(chip.rules.len(), 4);
    assert!(chip.rules.iter().all(|rule| rule.verdict == "ask"));
    let pip = saved.iter().find(|a| a.name == "Pip").unwrap();
    assert!(pip.rules.iter().any(|rule| rule.pattern == "mcp__*" && rule.verdict == "never"));
    let custom = saved.iter().find(|a| a.name == "Custom").unwrap();
    assert_eq!(custom.mode_ceiling, "auto");
    assert!(custom.rules.is_empty() && custom.harness.is_none());
}

#[tokio::test]
async fn phone_name_changes_check_aliases_before_changing_personality() {
    let mac = crate::server::phones::tests::mac(vec![], |_| {}).await;
    let phone = mac.pair().await;
    crate::agents::create(&mac.st.app.store, "Pip", "", "ask", vec!["Élan".into()]).unwrap();
    let saved = phone.json("POST", "/computer-settings", json!({"name": " Mica ", "personality": "Give short answers in plain language."})).await;
    assert_eq!(saved["persona"]["name"], "Mica");
    for (name, status) in [("pIP", 409), (" élan ", 409), ("Mi\u{200B}ca", 400), ("Mi\nca", 400)] {
        let refused = phone.send("POST", "/computer-settings", json!({"name": name, "reset_personality": true, "auto_memory": true})).await;
        assert_eq!(refused.status(), status, "{name:?}");
        let now = phone.json("GET", "/computer-settings", Value::Null).await;
        assert_eq!(now["persona"], saved["persona"]);
        assert_eq!(now["general"], saved["general"]);
    }
    assert_eq!(phone.send("POST", "/team/bots", json!({"name": "mica", "look": {"body": "cat"}})).await.status(), 409);
    assert_eq!(phone.send("POST", "/team/bots", json!({"name": "Kit", "look": {"body": "cat"}, "starter": 2})).await.status(), 400);
    assert_eq!(crate::agents::list(&mac.st.app.store).unwrap().len(), 1);
}

#[tokio::test]
async fn phone_suggestions_skip_the_main_name_and_taken_call_names() {
    let answer = Message::assistant(r#"{"name":"Pip","look":{"body":"cat"}}"#);
    let mac = crate::server::phones::tests::mac(vec![answer], |c| c.agent.name = "Pip".into()).await;
    let phone = mac.pair().await;
    crate::agents::create(&mac.st.app.store, "Blue", "", "ask", vec!["PIP 2".into()]).unwrap();
    let draft = phone.json("POST", "/team/bots/describe", json!({"words": "A cat called Pip"})).await;
    assert_eq!(draft["draft"]["name"], "Pip 3");
    assert_eq!(phone.json("POST", "/team/bots", draft["draft"].clone()).await["name"], "Pip 3");
}

#[tokio::test]
async fn description_failures_give_the_mac_and_phone_the_same_retry_advice() {
    let provider = Arc::new(FailingLlm("private provider diagnostic for account sample"));
    let (mac, router) = crate::server::phones::tests::mac_and_router(provider, "test-token", |cfg| {
        cfg.agent.name = "Kestrel".into();
        cfg.server.phone_relay = Some(String::new());
    }).await;
    let desk = serve_router(tempfile::tempdir().unwrap(), mac.st.app.clone(), router);
    let phone = mac.pair().await;
    let body = json!({"words": "A pirate"});
    let expected = json!({"error": "The model couldn't make a preview. Try again or rephrase your description. If that fails, check the model settings on your computer."});
    let reply = desk.send("POST", "/looks/heron/describe", body.clone()).await;
    assert_eq!(reply.status, 502);
    assert_eq!(reply.json().await, expected);
    for path in ["/looks/heron/describe", "/place/describe", "/team/bots/describe"] {
        let reply = phone.send("POST", path, body.clone()).await;
        assert_eq!(reply.status(), 502, "{path}");
        assert_eq!(reply.json::<Value>().await.unwrap(), expected, "{path}");
    }
}

#[tokio::test]
async fn description_previews_explain_unsupported_choices_without_saving_them() {
    let replies = vec![
        Message::assistant(r#"{"look":{"body":"fox","hat":"helmet"}}"#),
        Message::assistant(r#"{"place":{"scene":"beach","things":["palm","shark"]},"note":"  "}"#),
        Message::assistant(r#"{"name":"Pip","look":{"body":"cat","hat":"helmet"}}"#),
        Message::assistant(r#"{"look":{"hat":"helmet"},"note":"Only a cap fits."}"#),
    ];
    let mac = crate::server::phones::tests::mac(replies, |cfg| {
        cfg.agent.name = "Kestrel".into();
        cfg.server.phone_relay = Some(String::new());
    }).await;
    let phone = mac.pair().await;
    let before = phone.json("GET", "/looks", Value::Null).await;
    assert_eq!(before["looks"][0]["name"], "Kestrel");
    let look = phone.json("POST", "/looks/heron/describe", json!({"words": "A fox in a helmet"})).await;
    assert_eq!(look["look"]["body"], "fox");
    assert_eq!(look["note"], "Some options were unavailable (hat). Try describing them another way.");
    let place = phone.json("POST", "/place/describe", json!({"words": "A beach with a palm and a shark"})).await;
    assert_eq!(place["place"]["things"], json!(["palm"]));
    assert_eq!(place["note"], "Some options were unavailable (things). Try describing them another way.");
    let bot = phone.json("POST", "/team/bots/describe", json!({"words": "A cat in a helmet"})).await;
    assert_eq!(bot["draft"]["look"]["body"], "cat");
    assert_eq!(bot["note"], look["note"]);
    let edit = phone.json("POST", "/team/bots/describe", json!({"words": "Another helmet", "draft": bot["draft"]})).await;
    assert_eq!(edit["note"], "Only a cap fits.");
    assert_eq!(phone.json("GET", "/looks", Value::Null).await, before);
    assert_eq!(phone.json("GET", "/place", Value::Null).await["place"]["scene"], "lake");
}

#[tokio::test]
async fn an_agent_is_filled_in_from_words_and_saved_only_by_its_owner() {
    let replies = vec![
        Message::assistant(r#"{"name":"Penny","title":"Money watcher","personality":"Grumpy but fair.","expertise":["bills"],"look":{"body":"cat"},"mode_ceiling":"yolo"}"#),
        Message::assistant("no"),
        Message::assistant("no"),
        Message::assistant(r#"{"name":"Max","how_it_works":"Only read.","may_do":"readonly"}"#),
        Message::assistant(r#"{"may_do":"yolo"}"#),
    ];
    let h = harness(Arc::new(ScriptedLlm::new(replies)), true, |_| {}).await;
    let count = |h: &Harness| crate::agents::list(&h.app.store).unwrap().len();
    let draft = h.json("POST", "/agent-drafts", json!({"words": "a grumpy cat who checks my bills"})).await;
    assert_eq!((&draft["name"], &draft["starter"], &draft["mode_ceiling"], &draft["look"]["body"]), (&json!("Penny"), &json!("finance"), &json!("ask"), &json!("cat")));
    assert!(draft["instructions"].as_str().unwrap().ends_with("What the user wants from you: a grumpy cat who checks my bills"));
    assert_eq!(count(&h), 0, "a draft saves nothing");
    let made = h.json("POST", "/agents", draft.clone()).await;
    assert_eq!((&made["name"], &made["mode_ceiling"], &made["identity"]["title"]), (&json!("Penny"), &json!("ask"), &json!("Money watcher")));
    assert!(!crate::agents::list(&h.app.store).unwrap()[0].rules.is_empty(), "the helper's own rules hold");

    // Without a model a ready-made helper still fits. With neither, Heron says so.
    let plain = h.json("POST", "/agent-drafts", json!({"words": "someone to fix bugs in my app"})).await;
    assert_eq!((&plain["name"], &plain["starter"]), (&json!("Bolt"), &json!("builder")));
    assert!(!plain["note"].as_str().unwrap().is_empty());
    assert_eq!(h.send("POST", "/agent-drafts", json!({"words": "a pirate"})).await.status, 502);
    assert_eq!(h.send("POST", "/agent-drafts", json!({"words": " "})).await.status, 400);

    let change = h.json("POST", "/agents/penny/suggest", json!({"words": "call it Max and only let it read"})).await;
    assert_eq!(change["change"], json!({"name": "Max", "instructions": "Only read.", "mode_ceiling": "readonly"}));
    assert_eq!(h.json("GET", "/agents", Value::Null).await[1]["name"], "Penny", "a suggestion saves nothing");
    let saved = h.json("POST", "/agents/penny", change["change"].clone()).await;
    assert_eq!((&saved["name"], &saved["call_names"], &saved["mode_ceiling"]), (&json!("Max"), &json!(["Max"]), &json!("readonly")));
    let wider = h.json("POST", "/agents/penny/suggest", json!({"words": "let it do everything"})).await;
    assert_eq!(wider["change"], json!({}));
    assert!(!wider["note"].as_str().unwrap().is_empty());
    assert_eq!(h.send("POST", "/agents/nobody/suggest", json!({"words": "x"})).await.status, 404);
}

#[tokio::test]
async fn heron_says_who_would_do_the_work_and_an_archived_agent_comes_back() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    for starter in ["reviewer", "builder"] {
        h.json("POST", "/agents", json!({"starter": starter})).await;
    }
    let pick = h.json("POST", "/agent-picks", json!({"goal": "Build a small site and check it"})).await;
    assert_eq!((&pick["kind"], &pick["names"]), (&json!("team"), &json!(["Bolt", "Sage"])));
    assert_eq!((&pick["roles"]["builder"], &pick["roles"]["reviewer"]), (&json!(0), &json!(1)), "each does what it is for");
    let same = h.json("POST", "/teams/plan", json!({"members": pick["members"]})).await;
    assert_eq!(same["roles"], pick["roles"]);
    assert_eq!(h.json("POST", "/agent-picks", json!({"goal": "Fix a bug"})).await["line"], "Bolt does it.");
    assert_eq!(h.json("POST", "/agent-picks", json!({"goal": "Hello"})).await["kind"], "main");

    assert_eq!(h.send("DELETE", "/agents/heron", Value::Null).await.status, 409);
    assert_eq!(h.json("DELETE", "/agents/bolt", Value::Null).await, json!({"archived": true}));
    assert_eq!(h.json("POST", "/agent-picks", json!({"goal": "Fix a bug"})).await["kind"], "main");
    assert_eq!(h.json("GET", "/archived-agents", Value::Null).await["agents"][0]["name"], "Bolt");
    assert_eq!(h.json("POST", "/archived-agents/bolt/restore", Value::Null).await["mode_ceiling"], "ask");
    assert_eq!(h.send("POST", "/archived-agents/bolt/restore", Value::Null).await.status, 404);
    h.json("DELETE", "/agents/bolt", Value::Null).await;
    assert_eq!(h.json("DELETE", "/archived-agents/bolt", Value::Null).await, json!({"deleted": true}));
    assert_eq!(h.json("GET", "/archived-agents", Value::Null).await["agents"], json!([]));
}

#[tokio::test]
async fn the_main_agent_answers_with_a_connected_account_and_its_old_key_stays() {
    let h = harness(scripted(vec![]), true, |c| {
        c.llm.provider = "http".into();
        c.llm.base_url = "https://api.openai.com/v1".into();
        c.llm.model = "gpt-6-luna".into();
    }).await;
    h.json("POST", "/settings", json!({"api_key": "sk-old-key"})).await;
    let groq = h.json("POST", "/accounts", json!({"name": "Groq", "provider": "http", "base_url": "https://api.groq.com/openai/v1", "model": "fast-1", "key": "gsk-new-key"})).await;
    let claude = h.json("POST", "/accounts", json!({"name": "Claude", "provider": "claude-cli"})).await;
    let apart = h.json("POST", "/accounts", json!({"name": "Work Claude", "provider": "claude-cli", "separate_login": true})).await;
    assert_eq!(h.json("GET", "/accounts", Value::Null).await["main"]["account"], Value::Null);

    let now = h.json("POST", "/accounts/main", json!({"account": groq["id"], "model": "big-1"})).await;
    assert_eq!((&now["account"], &now["model"]), (&groq["id"], &json!("big-1")));
    assert_eq!(h.app.cfg().api_key().as_deref(), Some("gsk-new-key"));
    let all = h.json("GET", "/accounts", Value::Null).await;
    assert!(!all.to_string().contains("-key\""), "no key is shown");
    let old = all["accounts"].as_array().unwrap().iter().find(|a| a["base_url"] == "https://api.openai.com/v1").expect("the old key became an account").clone();

    assert_eq!(h.json("POST", "/accounts/main", json!({"model": "small-1"})).await["model"], "small-1");
    assert_eq!(h.send("POST", "/accounts/main", json!({})).await.status, 400);
    assert_eq!(h.json("POST", "/accounts/main", json!({"account": claude["id"], "model": "opus"})).await["account"], claude["id"]);
    assert_eq!((h.app.cfg().llm.provider.as_str(), h.app.cfg().llm.cli_model.as_str()), ("claude-cli", "opus"));
    assert_eq!(h.send("POST", "/accounts/main", json!({"account": apart["id"]})).await.status, 409);
    assert_eq!(h.send("POST", "/accounts/main", json!({"account": "gone"})).await.status, 404);

    h.json("POST", "/accounts/main", json!({"account": old["id"]})).await;
    assert_eq!((h.app.cfg().api_key().as_deref(), h.app.cfg().llm.model.as_str()), (Some("sk-old-key"), "gpt-6-luna"));
    assert_eq!(h.json("GET", "/accounts", Value::Null).await["accounts"].as_array().unwrap().len(), 4, "a key Heron has already is not kept twice");
}

#[tokio::test]
async fn an_agents_profile_lists_only_its_own_latest_work() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let mango = h.json("POST", "/agents", json!({"name": "Mango"})).await["id"].as_str().unwrap().to_string();
    let chat = |title: &str, agent: Option<&str>| {
        let id = h.app.store.create_session(title, "user").unwrap();
        h.app.store.append_message(&id, &Message::user(title)).unwrap();
        if let Some(a) = agent {
            h.app.store.kv_set(&format!("session_agent:{id}"), a).unwrap();
        }
        id
    };
    let (own, heron) = (chat("Sort the bills", Some(&mango)), chat("Hello", None));
    let of = |list: Value| list["sessions"].as_array().unwrap().iter().map(|s| s["id"].as_str().unwrap().to_string()).collect::<Vec<_>>();
    assert_eq!(of(h.json("GET", &format!("/agents/{mango}/recent"), Value::Null).await), [own]);
    assert_eq!(of(h.json("GET", "/agents/heron/recent", Value::Null).await), [heron]);
    assert_eq!(h.send("GET", "/agents/nobody/recent", Value::Null).await.status, 404);
}

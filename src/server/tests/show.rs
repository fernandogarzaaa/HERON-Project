//! Showing Heron a task over the API: check, steps, practice, save, repeat and forget.

use super::*;
use crate::permissions::Mode;

const STEPS: &str = r#"{"steps":[{"text":"Write [[amount]] to costs.txt","how":"files"}],"inputs":[{"name":"amount","value":"84.20","changes":true}]}"#;

fn actions() -> Value {
    json!([
        {"did": "click", "app": "Mail", "bundle": "com.apple.mail", "window": "Inbox", "target": "Your December bill"},
        {"did": "type", "app": "Shop", "bundle": "com.test.shop", "window": "Sign in", "target": "Password", "value": "hunter2"},
        {"did": "type", "app": "Numbers", "bundle": "com.apple.Numbers", "window": "Costs", "target": "Amount", "value": "84.20"},
    ])
}

#[tokio::test]
async fn a_choice_made_for_one_recording_is_never_used_for_another() {
    let model = Arc::new(ScriptedLlm::new(vec![Message::assistant(STEPS)]));
    let h = harness(model.clone(), true, |_| {}).await;
    let shown = |name: &'static str| json!({"name": name, "actions": actions()});
    let first = h.json("POST", "/show", shown("File the bill")).await["recording"]["revision"].clone();
    let second = h.json("POST", "/show", shown("Something else")).await["recording"].clone();
    let refused = h.send("POST", "/show/steps", json!({"keep": [1], "revision": first})).await;
    assert_eq!(refused.status, 409);
    assert_eq!(h.send("DELETE", &format!("/show?revision={}", first.as_str().unwrap_or("x")), Value::Null).await.status, 409);
    assert!(model.requests.lock().unwrap().is_empty(), "nothing was sent");
    assert_eq!(h.json("GET", "/show", Value::Null).await["recording"], second, "and nothing was changed");

    let written = h.json("POST", "/show/steps", json!({"keep": [3], "revision": second["revision"]})).await["recording"].clone();
    assert_ne!(written["revision"], second["revision"], "the lines and steps are part of what was checked");
    let mut plan = written["plan"].clone();
    plan["revision"] = second["revision"].clone();
    assert_eq!(h.send("POST", "/show/practice", plan.clone()).await.status, 409);
    assert_eq!(h.send("POST", "/show/save", json!({"revision": second["revision"]})).await.status, 409);
    plan["revision"] = written["revision"].clone();
    let run = h.json("POST", "/show/practice", plan).await;
    assert_eq!(run["revision"], h.json("GET", "/show", Value::Null).await["recording"]["revision"]);
}

async fn live(h: &Harness) -> Value {
    for _ in 0..500 {
        let live = h.json("GET", "/approvals/live", Value::Null).await;
        if live != json!([]) {
            return live[0].clone();
        }
        tokio::time::sleep(Duration::from_millis(10)).await;
    }
    panic!("nothing asked");
}

#[tokio::test]
async fn a_shown_task_is_checked_practised_saved_repeated_and_forgotten() {
    let model = Arc::new(ScriptedLlm::new(vec![
        Message::assistant(STEPS),
        ScriptedLlm::tool_call("write_file", json!({"path": "costs.txt", "content": "90"})),
        Message::assistant("Step 1 is done."),
        ScriptedLlm::tool_call("shell", json!({"command": "touch paid"})),
        ScriptedLlm::tool_call("schedule_add", json!({"when": "daily 09:00", "prompt": "Pay the bill"})),
        Message::assistant("Stopped."),
        ScriptedLlm::tool_call("use_skill", json!({"name": "file-the-power-bill"})),
        ScriptedLlm::tool_call("shell", json!({"command": "touch paid"})),
        Message::assistant("Stopped."),
    ]));
    let h = harness(model.clone(), true, |_| {}).await;
    // Even when the owner lets Heron do everything, a practice run asks.
    h.app.policy.set_mode(Mode::Yolo);
    h.app.policy.add_allow("shell:*").unwrap();

    let seen = h.json("POST", "/show", json!({"name": "File the power bill", "actions": actions()})).await;
    let lines = seen["recording"]["lines"].as_array().unwrap();
    assert_eq!((lines.len(), &lines[1]["private"]), (3, &json!(true)));
    assert!(!seen.to_string().contains("hunter2"), "{seen}");
    assert!(model.requests.lock().unwrap().is_empty(), "nothing is sent before the owner has checked it");
    assert_eq!(h.send("POST", "/show/practice", json!({"steps": [{"text": "x", "how": "files"}]})).await.status, 409);
    assert_eq!(h.send("POST", "/show/save", Value::Null).await.status, 409);

    let written = h.json("POST", "/show/steps", json!({"keep": [3]})).await;
    assert_eq!(written["recording"]["lines"].as_array().unwrap().len(), 1);
    let asked = model.requests.lock().unwrap()[0].messages[0].text().to_string();
    assert!(asked.contains("84.20") && !asked.contains("December bill"), "{asked}");
    assert!(model.requests.lock().unwrap()[0].tools.is_empty());

    let plan = written["recording"]["plan"].clone();
    let run = h.json("POST", "/show/practice", plan.clone()).await;
    let sid = run["session_id"].as_str().unwrap();
    let ask = live(&h).await;
    assert_eq!((ask["session_id"].as_str(), ask["tool"].as_str()), (Some(sid), Some("write_file")));
    assert_eq!(h.json("GET", "/show", Value::Null).await["recording"]["practice"], "running");
    assert_eq!(h.send("POST", "/show/save", Value::Null).await.status, 409);
    assert_eq!(h.send("POST", "/show/practice", plan).await.status, 409);
    h.json("POST", "/approve", json!({"id": ask["id"], "decision": "once"})).await;
    idle(&h, sid).await;
    assert_eq!(h.json("GET", "/show", Value::Null).await["recording"]["practice"], "done");

    let saved = h.json("POST", "/show/save", Value::Null).await;
    assert_eq!((&saved["recording"], &saved["learned"][0]["changes"]), (&Value::Null, &json!(["amount"])));
    let skill = saved["learned"][0]["skill"].as_str().unwrap();
    let again = h.json("POST", &format!("/show/learned/{skill}/run"), json!({"values": {"amount": "91.10"}})).await;
    let sid = again["session_id"].as_str().unwrap();
    // Neither the mode nor a standing rule lets a repeat run a command unasked.
    let ask = live(&h).await;
    assert_eq!((ask["session_id"].as_str(), ask["tool"].as_str()), (Some(sid), Some("shell")));
    h.json("POST", "/approve", json!({"id": ask["id"], "decision": "deny"})).await;
    // Work set up for later asks too. Only a yes for good, given on such a card, ends that.
    let ask = live(&h).await;
    assert_eq!((ask["session_id"].as_str(), ask["tool"].as_str()), (Some(sid), Some("schedule_add")), "{ask}");
    assert_eq!((&ask["always_serious"], &ask["can_session"]), (&json!(true), &json!(false)), "{ask}");
    h.json("POST", "/approve", json!({"id": ask["id"], "decision": "deny"})).await;
    idle(&h, sid).await;
    assert!(said(&h, sid)[0].contains("- amount: 91.10"));
    // The same when the task is asked for by name in another conversation.
    let mut chat = h.chat(json!({"message": "File the power bill"})).await;
    let ask = chat.until("approval").await.pop().unwrap();
    assert_eq!(ask["tool"], "shell");
    h.json("POST", "/approve", json!({"id": ask["id"], "decision": "deny"})).await;
    chat.all().await;

    assert_eq!(h.json("DELETE", &format!("/show/learned/{skill}"), Value::Null).await["learned"], json!([]));
    assert_eq!(h.send("POST", &format!("/show/learned/{skill}/run"), json!({})).await.status, 404);
}

#[tokio::test]
async fn a_recording_can_be_discarded_and_bad_ones_are_refused() {
    let h = harness(scripted(vec![Message::assistant("I can't")]), true, |_| {}).await;
    for bad in [json!({"name": "x"}), json!({"name": "x", "actions": []}), json!({"name": " ", "actions": actions()}), json!({"name": "x", "actions": [{"did": "film"}]})] {
        assert_eq!(h.send("POST", "/show", bad.clone()).await.status, 400, "{bad}");
    }
    h.json("POST", "/show", json!({"name": "x", "actions": actions()})).await;
    assert_eq!(h.send("POST", "/show/steps", json!({"keep": []})).await.status, 400);
    assert_eq!(h.json("GET", "/show", Value::Null).await["recording"]["lines"].as_array().unwrap().len(), 3, "a refused check deletes nothing");
    // The model gave no steps: the recording stays for another try.
    assert_eq!(h.send("POST", "/show/steps", json!({"keep": [1, 3]})).await.status, 502);
    assert_eq!(h.json("GET", "/show", Value::Null).await["recording"]["lines"].as_array().unwrap().len(), 2);
    assert_eq!(h.json("DELETE", "/show", Value::Null).await["recording"], Value::Null);
    assert_eq!(h.send("POST", "/show/steps", json!({"keep": [1]})).await.status, 404);
}

#[tokio::test]
async fn a_repeat_still_asks_after_it_moves_to_another_agent() {
    let h = harness(scripted(vec![ScriptedLlm::tool_call("shell", json!({"command": "touch paid"})), Message::assistant("Stopped.")]), true, |_| {}).await;
    h.app.policy.set_mode(Mode::Yolo);
    h.json("POST", "/agents", json!({"name": "Mango"})).await;
    let first = Session::create(&h.app.store, "").unwrap().id;
    crate::show::ask_first(&h.app.store, &first).unwrap();
    let mut chat = h.chat(json!({"session_id": first, "message": "carry on", "agent": "mango"})).await;
    let ask = chat.until("approval").await.pop().unwrap();
    assert_eq!(ask["tool"], "shell");
    let now = live(&h).await["session_id"].as_str().unwrap().to_string();
    assert_ne!(now, first);
    h.json("POST", "/approve", json!({"id": ask["id"], "decision": "deny"})).await;
    chat.all().await;
}

#[tokio::test]
async fn a_repeat_by_one_bot_asks_for_the_whole_team() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    h.app.policy.set_mode(Mode::Yolo);
    let gemini = Arc::new(ScriptedLlm::new(vec![
        Message::assistant("```team\n{\"ask\": \"Which bill?\"}\n```"),
        ScriptedLlm::tool_call("shell", json!({"command": "touch paid"})),
        Message::assistant("Stopped.\n```team\n{\"finish\": true}\n```"),
    ]));
    let [a, b] = team_accounts(&h, scripted(vec![]), gemini).await;
    let made = h.json("POST", "/teams", json!({"goal": "Pay", "members": [{"account": a}, {"account": b}], "roles": {"lead": 1, "builder": 0, "reviewer": 1, "researcher": 1}})).await;
    let chat = made["session_id"].as_str().unwrap();
    assert_eq!(team_run(&h, chat).await["status"], "waiting");
    // The other bot repeats a learned task.
    let team = crate::team::load(&h.app.store, chat).unwrap().unwrap();
    crate::show::ask_first(&h.app.store, &team.members[0].session).unwrap();
    let mut run = h.chat(json!({"session_id": chat, "message": "Power"})).await;
    let ask = run.until("approval").await.pop().unwrap();
    assert_eq!(ask["tool"], "shell");
    assert!([chat, &team.members[1].session].iter().all(|s| crate::show::asks_first(&h.app.store, s)));
    h.json("POST", "/approve", json!({"id": ask["id"], "decision": "deny"})).await;
    run.all().await;
}

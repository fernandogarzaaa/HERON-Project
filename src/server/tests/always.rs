//! "Always allow" over the API: a yes for good holds for the next request like it, in a job too, and
//! can be taken back.

use super::*;

async fn job(h: &Harness, name: &str) {
    let now = crate::util::now_ts();
    h.app.store.add_schedule(name, "", "Tidy up", now - 60, "").unwrap();
    assert_eq!(h.app.run_due_schedules().await, 1, "{name}");
}

fn call(command: &str) -> Message {
    ScriptedLlm::tool_call("shell", json!({"command": command}))
}

#[tokio::test]
async fn a_step_a_job_left_waiting_can_be_allowed_for_good() {
    // On Windows a joined command is only ever allowed as it stands.
    let (first, second) = if cfg!(windows) { ("touch one", "touch two") } else { ("cd . && touch one", "touch two; ls | wc -l") };
    let model = scripted(vec![call(first), Message::assistant("Skipped."), call(second), Message::assistant("Done."), call("curl https://a.example"), Message::assistant("Skipped.")]);
    let h = harness(model, true, |_| {}).await;
    job(&h, "First").await;
    assert!(!h.app.workspace.join("one").exists());
    let waiting = h.json("GET", "/approvals", Value::Null).await[0].clone();
    assert!(waiting["always_text"].as_str().unwrap().starts_with("Heron stops asking before running commands that start with touch"), "{waiting}");

    h.json("POST", &format!("/approvals/{}", waiting["id"]), json!({"action": "always", "card": waiting["card"]})).await;
    assert!(h.app.workspace.join("one").exists(), "it is done now as well");
    let grants = h.json("GET", "/grants", Value::Null).await;
    assert_eq!((grants.as_array().unwrap().len(), &grants[0]["rule"], &grants[0]["text"]), (1, &json!("always=exec:shell:touch *"), &waiting["always_text"]), "{grants}");

    job(&h, "Second").await;
    assert!(h.app.workspace.join("two").exists(), "the next job does not wait for the same thing");
    job(&h, "Third").await;
    let waiting = h.json("GET", "/approvals", Value::Null).await;
    assert_eq!((waiting.as_array().unwrap().len(), &waiting[0]["summary"]), (1, &json!("curl https://a.example")), "another program still waits");
}

#[tokio::test]
async fn an_always_answer_in_a_conversation_holds_for_a_job_and_ends_when_taken_back() {
    let steps = ["touch a", "touch b", "touch c"].map(|c| [call(c), Message::assistant("ok")]).concat();
    let h = harness(scripted(steps), true, |_| {}).await;
    let mut chat = h.chat(json!({"message": "Make a"})).await;
    let ask = chat.until("approval").await.pop().unwrap();
    assert_eq!((&ask["always_rule"], &ask["always_serious"]), (&json!("shell:touch *"), &json!(false)), "{ask}");
    h.json("POST", "/approve", json!({"id": ask["id"], "decision": "always"})).await;
    chat.all().await;

    job(&h, "Makes b").await;
    assert!(h.app.workspace.join("b").exists());
    h.json("DELETE", "/grants", json!({"rule": "shell:touch *"})).await;
    job(&h, "Makes c").await;
    assert!(!h.app.workspace.join("c").exists(), "taken back, it waits again");
}

#[tokio::test]
async fn a_serious_action_asks_once_more_only_after_the_rule_is_taken_back() {
    let steps = ["rm -r one", "rm -r two", "rm -r three"].map(|c| [call(c), Message::assistant("ok")]).concat();
    let h = harness(scripted(steps), true, |_| {}).await;
    for dir in ["one", "two", "three"] {
        std::fs::create_dir(h.app.workspace.join(dir)).unwrap();
    }
    let mut chat = h.chat(json!({"message": "Delete one"})).await;
    let ask = chat.until("approval").await.pop().unwrap();
    assert_eq!((&ask["risk"], &ask["can_always"], &ask["always_serious"]), (&json!("DANGEROUS"), &json!(true), &json!(true)), "{ask}");
    h.json("POST", "/approve", json!({"id": ask["id"], "decision": "always"})).await;
    chat.all().await;

    let events = h.chat(json!({"message": "Delete two"})).await.all().await;
    assert!(events.iter().all(|e| e["type"] != "approval") && !h.app.workspace.join("two").exists());
    assert_eq!(h.app.store.audit_log(1).unwrap()[0].decision, "allowed-always");

    h.json("DELETE", "/grants", json!({"rule": ask["always_rule"]})).await;
    let mut chat = h.chat(json!({"message": "Delete three"})).await;
    let ask = chat.until("approval").await.pop().unwrap();
    h.json("POST", "/approve", json!({"id": ask["id"], "decision": "deny"})).await;
    chat.all().await;
    assert!(h.app.workspace.join("three").exists());
}

#[tokio::test]
async fn only_this_computer_allows_a_waiting_step_for_good() {
    let h = harness(scripted(vec![]), true, |c| c.server.bind = "0.0.0.0".into()).await;
    let sid = h.app.store.create_session("job", "phone").unwrap();
    let args = json!({"path": "later.txt", "content": "x"}).to_string();
    let id = h.app.store.park_approval(&sid, "write_file", &args, "later.txt", "", crate::permissions::Effect::WorkspaceWrite.label(), false, "Phone").unwrap();
    let mut yes = h.yes(id);
    yes["action"] = json!("always");
    assert_eq!(h.send("POST", &format!("/approvals/{id}"), yes).await.status, 403);
    assert!(h.app.policy.allow_rules().is_empty() && !h.app.workspace.join("later.txt").exists());
}

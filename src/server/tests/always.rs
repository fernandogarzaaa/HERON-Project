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

/// Signing in on `site`. No login is saved, so it fails right after the yes, without a browser.
fn sign_in(site: &str) -> Message {
    ScriptedLlm::tool_call("browser_sign_in", json!({"login": "mine", "site": site}))
}

#[tokio::test]
async fn a_login_allowed_on_one_site_still_asks_on_another_and_is_told_each_time() {
    let steps = ["https://a.example", "https://a.example/login", "https://b.example"].map(|s| [sign_in(s), Message::assistant("ok")]).concat();
    let h = harness(scripted(steps), true, |_| {}).await;
    let mut chat = h.chat(json!({"message": "Sign in"})).await;
    let ask = chat.until("approval").await.pop().unwrap();
    assert_eq!((&ask["always_rule"], &ask["always_site"]), (&json!("always=sensitive-write+secret:browser_sign_in:*"), &json!("a.example")), "{ask}");
    assert!(ask["always_site_text"].as_str().unwrap().contains("using your saved logins on a.example, ") && ask["always_text"].as_str().unwrap().contains("any site"), "{ask}");
    h.json("POST", "/approve", json!({"id": ask["id"], "decision": "always_site"})).await;
    let events = chat.all().await;
    assert!(events.iter().all(|e| e["type"] != "notice"), "the owner just said yes, so there is nothing to tell: {events:?}");
    let grants = h.json("GET", "/grants", Value::Null).await;
    assert_eq!((grants.as_array().unwrap().len(), &grants[0]["rule"], &grants[0]["text"]), (1, &json!("always=sensitive-write+secret:browser_sign_in@a.example"), &ask["always_site_text"]), "{grants}");
    let given = chrono::DateTime::parse_from_rfc3339(grants[0]["given"].as_str().unwrap()).unwrap().timestamp();
    assert!((crate::util::now_ts() - given).abs() < 60 && grants[0]["last_used"].is_null(), "{grants}");

    let events = h.chat(json!({"message": "Sign in again"})).await.all().await;
    assert!(events.iter().all(|e| e["type"] != "approval"), "{events:?}");
    let told = events.iter().find(|e| e["type"] == "notice").unwrap_or_else(|| panic!("nothing told: {events:?}"));
    assert!(told["text"].as_str().unwrap().contains("a.example without asking"), "{told}");
    assert!(h.json("GET", "/grants", Value::Null).await[0]["last_used"].is_string(), "it has answered for one now");
    let notes = h.app.store.inbox(true, 10).unwrap();
    assert_eq!(notes.len(), 1);
    assert!(notes[0].title.contains("a.example") && notes[0].body.contains("take it back in Settings"), "{} {}", notes[0].title, notes[0].body);

    let mut chat = h.chat(json!({"message": "Sign in elsewhere"})).await;
    let ask = chat.until("approval").await.pop().unwrap();
    assert_eq!(ask["always_site"], "b.example", "another site asks: {ask}");
    h.json("POST", "/approve", json!({"id": ask["id"], "decision": "always"})).await;
    chat.all().await;
    assert!(h.app.policy.allow_rules().contains(&"always=sensitive-write+secret:browser_sign_in:*".to_string()), "any site can still be chosen");

    h.json("DELETE", "/grants", json!({"rule": "always=sensitive-write+secret:browser_sign_in@a.example"})).await;
    assert_eq!(h.app.rules_since().len(), 1, "a rule taken back takes its date along");
}

#[tokio::test]
async fn a_waiting_login_can_be_allowed_on_its_site_alone() {
    let steps = ["https://a.example", "https://b.example"].map(|s| [sign_in(s), Message::assistant("Skipped.")]).concat();
    let h = harness(scripted(steps), true, |_| {}).await;
    job(&h, "First").await;
    let waiting = h.json("GET", "/approvals", Value::Null).await[0].clone();
    assert_eq!(waiting["always_site"], "a.example", "{waiting}");
    // There is no such login, so the step itself fails. The answer is kept all the same.
    h.send("POST", &format!("/approvals/{}", waiting["id"]), json!({"action": "always_site", "card": waiting["card"]})).await;
    assert_eq!(h.app.policy.allow_rules(), ["always=sensitive-write+secret:browser_sign_in@a.example"]);
    job(&h, "Second").await;
    assert_eq!(h.json("GET", "/approvals", Value::Null).await[0]["always_site"], "b.example");
}

#[tokio::test]
async fn a_site_answer_where_none_was_offered_counts_once() {
    let h = harness(scripted(vec![call("touch a"), Message::assistant("ok")]), true, |_| {}).await;
    let mut chat = h.chat(json!({"message": "Make a"})).await;
    let ask = chat.until("approval").await.pop().unwrap();
    assert_eq!((&ask["always_site"], &ask["always_site_text"]), (&Value::Null, &Value::Null));
    h.json("POST", "/approve", json!({"id": ask["id"], "decision": "always_site"})).await;
    let events = chat.all().await;
    assert!(h.app.workspace.join("a").exists() && h.app.policy.allow_rules().is_empty());
    assert!(events.iter().any(|e| e["text"] == crate::always::NOT_KEPT), "{events:?}");
}

#[tokio::test]
async fn an_answer_that_cannot_be_saved_says_so() {
    let steps = ["touch a", "touch b"].map(|c| [call(c), Message::assistant("ok")]).concat();
    let h = harness(scripted(steps), true, |_| {}).await;
    h.app.store.with_conn(|c| Ok(c.execute_batch("CREATE TRIGGER full BEFORE INSERT ON kv WHEN NEW.k = 'allow_rules' BEGIN SELECT RAISE(ABORT, 'the disk is full'); END;")?)).unwrap();
    let mut chat = h.chat(json!({"message": "Make a"})).await;
    let ask = chat.until("approval").await.pop().unwrap();
    h.json("POST", "/approve", json!({"id": ask["id"], "decision": "always"})).await;
    let events = chat.all().await;
    assert!(events.iter().any(|e| e["text"] == crate::always::NOT_SAVED), "{events:?}");
    assert!(h.app.workspace.join("a").exists());
    // Room again: the next turn saves it.
    h.app.store.with_conn(|c| Ok(c.execute_batch("DROP TRIGGER full;")?)).unwrap();
    let events = h.chat(json!({"message": "Make b"})).await.all().await;
    assert!(events.iter().all(|e| e["type"] != "approval" && e["type"] != "notice"), "{events:?}");
    assert!(h.app.store.kv_get("allow_rules").unwrap().contains("touch"));
}

#[tokio::test]
async fn a_waiting_step_whose_answer_cannot_be_saved_says_so_beside_its_result() {
    let steps = [vec![call("touch a")], vec![Message::assistant("Skipped.")], vec![sign_in("https://a.example")], vec![Message::assistant("Skipped.")]].concat();
    let h = harness(scripted(steps), true, |_| {}).await;
    job(&h, "First").await;
    job(&h, "Second").await;
    h.app.store.with_conn(|c| Ok(c.execute_batch("CREATE TRIGGER full BEFORE INSERT ON kv WHEN NEW.k = 'allow_rules' BEGIN SELECT RAISE(ABORT, 'the disk is full'); END;")?)).unwrap();
    let waiting = h.json("GET", "/approvals", Value::Null).await;
    let of = |tool: &str| waiting.as_array().unwrap().iter().find(|w| w["tool"] == tool).unwrap().clone();
    let (touch, login) = (of("shell"), of("browser_sign_in"));
    let done = h.json("POST", &format!("/approvals/{}", touch["id"]), json!({"action": "always", "card": touch["card"]})).await;
    assert_eq!(done["notice"], crate::always::NOT_SAVED, "{done}");
    assert!(!done["result"].as_str().unwrap().contains(crate::always::NOT_SAVED) && h.app.workspace.join("a").exists(), "{done}");
    // The step fails as well (there is no such login), and both are said.
    let failed = h.send("POST", &format!("/approvals/{}", login["id"]), json!({"action": "always", "card": login["card"]})).await;
    let said = failed.text().await;
    assert!(said.contains("It did not work") && said.contains(crate::always::NOT_SAVED), "{said}");
}

#[tokio::test]
async fn a_yes_for_good_covers_only_what_its_waiting_card_said() {
    let h = harness(scripted(vec![call("touch a"), Message::assistant("Skipped.")]), true, |_| {}).await;
    job(&h, "First").await;
    let list = || async { h.json("GET", "/approvals", Value::Null).await[0].clone() };
    let old = list().await;
    assert!(!old["always_text"].as_str().unwrap().contains("password"), "{old}");
    // The conversation reads a password while the card is on the screen.
    let sid = old["session_id"].as_str().unwrap();
    crate::egress::gate::note_secret(&h.app.agent(Arc::new(crate::permissions::DenyAll)).tool_ctx(sid));
    let path = format!("/approvals/{}", old["id"]);
    assert_eq!(h.send("POST", &path, json!({"action": "always", "card": old["card"]})).await.status, 409);
    assert!(h.app.policy.allow_rules().is_empty() && !h.app.workspace.join("a").exists(), "nothing was allowed or done");
    let new = list().await;
    assert!(new["id"] == old["id"] && new["card"] != old["card"] && new["always_text"].as_str().unwrap().contains("password"), "{new}");
    h.json("POST", &path, json!({"action": "always", "card": new["card"]})).await;
    assert_eq!(h.app.policy.allow_rules(), ["always=exec+secret:shell:touch *"]);
    assert!(h.app.workspace.join("a").exists());
}

#[tokio::test]
async fn a_yes_once_still_counts_when_only_the_standing_offer_changed() {
    let h = harness(scripted(vec![call("touch a"), Message::assistant("Skipped.")]), true, |_| {}).await;
    job(&h, "First").await;
    let waiting = h.json("GET", "/approvals", Value::Null).await[0].clone();
    crate::egress::gate::note_secret(&h.app.agent(Arc::new(crate::permissions::DenyAll)).tool_ctx(waiting["session_id"].as_str().unwrap()));
    h.json("POST", &format!("/approvals/{}", waiting["id"]), json!({"action": "approve", "card": waiting["card"]})).await;
    assert!(h.app.workspace.join("a").exists() && h.app.policy.allow_rules().is_empty());
}

/// Asks for one command, then breaks off in the middle of the reply.
struct Breaks(std::sync::atomic::AtomicBool);

#[async_trait]
impl Llm for Breaks {
    async fn chat(&self, _req: ChatRequest, _on_delta: DeltaFn<'_>) -> Result<ChatResponse> {
        assert!(!self.0.swap(true, std::sync::atomic::Ordering::SeqCst), "odd model output");
        Ok(ChatResponse { message: call("touch a"), usage: Default::default(), model: "t".into() })
    }
}

#[tokio::test]
async fn a_yes_for_good_is_saved_when_the_reply_breaks_or_is_stopped() {
    for stopped in [false, true] {
        let h = harness(if stopped { scripted(vec![call("touch a"), call("curl https://a.example")]) } else { Arc::new(Breaks(Default::default())) }, true, |_| {}).await;
        // It can't be saved either, and the conversation hears of it before its run ends.
        h.app.store.with_conn(|c| Ok(c.execute_batch("CREATE TRIGGER full BEFORE INSERT ON kv WHEN NEW.k = 'allow_rules' BEGIN SELECT RAISE(ABORT, 'the disk is full'); END;")?)).unwrap();
        let mut chat = h.chat(json!({"message": "Make a"})).await;
        let ask = chat.until("approval").await.pop().unwrap();
        h.json("POST", "/approve", json!({"id": ask["id"], "decision": "always"})).await;
        if stopped {
            chat.until("approval").await;
            h.json("POST", "/cancel", json!({"session_id": ask["session_id"]})).await;
        }
        let rest = chat.all().await;
        assert!(rest.iter().any(|e| e["text"] == crate::always::NOT_SAVED), "stopped: {stopped} {rest:?}");
        assert_eq!(rest.last().unwrap()["type"], "run_end");
    }
}

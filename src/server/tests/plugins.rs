//! The Plugins page over HTTP: connecting apps, what agents then get, and adding plugins.

use super::*;
use crate::connect::mock::{start, Mock, Options};

/// Connect `mock` through the API, signing in where it asks.
async fn connect(h: &Harness, mock: &Mock) -> String {
    let body = json!({"name": "Team Wiki", "url": mock.url()});
    let begun = h.json("POST", "/apps/connect", body).await;
    if begun["status"] == "connected" {
        return begun["app"]["id"].as_str().unwrap().into();
    }
    assert_eq!(begun["status"], "sign_in", "{begun}");
    let attempt = begun["attempt"].as_str().unwrap();
    assert_eq!(h.json("GET", &format!("/apps/sign-ins/{attempt}"), Value::Null).await["status"], "waiting");
    let back = mock.approve(begun["url"].as_str().unwrap()).await;
    let pairs: Vec<(&str, &str)> = back.iter().map(|(k, v)| (k.as_str(), v.as_str())).collect();
    let (status, page) = callback(h, "connector", &pairs).await;
    assert!(status == 200 && page.contains("Team Wiki is connected") && !page.contains("mock-code"), "{status} {page}");
    let done = h.json("GET", &format!("/apps/sign-ins/{attempt}"), Value::Null).await;
    assert_eq!(done["status"], "connected", "{done}");
    done["id"].as_str().unwrap().into()
}

#[tokio::test]
async fn a_repeated_sign_in_parameter_cannot_finish_or_consume_the_attempt() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let mock = start(Options { auth: true, register: true, ..Default::default() }).await;
    let begun = h.json("POST", "/apps/connect", json!({"name": "Team Wiki", "url": mock.url()})).await;
    let back = mock.approve(begun["url"].as_str().unwrap()).await;
    let mut pairs: Vec<_> = back.iter().map(|(k, v)| (k.as_str(), v.as_str())).collect();
    pairs.extend([("iss", "first"), ("iss", "second")]);
    let (status, text) = callback(&h, "connector", &pairs).await;
    assert_eq!(status, 400);
    assert!(text.contains("ambiguous"));
    pairs.truncate(back.len());
    for key in ["state", "code"] {
        let value = back.get(key).unwrap();
        pairs.push((key, value));
        let (status, text) = callback(&h, "connector", &pairs).await;
        assert_eq!(status, 400);
        assert!(!text.contains("mock-code"));
        pairs.pop();
    }
    assert_eq!(callback(&h, "connector", &pairs).await.0, 200);
}

#[tokio::test]
async fn an_app_is_connected_managed_and_forgotten_from_the_page() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let mock = start(Options { auth: true, register: true, ..Default::default() }).await;
    let before = h.json("GET", "/apps", Value::Null).await;
    assert_eq!(before["vault"], true);
    let notion = find_app(&before, "notion");
    assert_eq!((notion["state"].as_str(), notion["lookups"].as_bool(), notion["lookups_offered"].as_bool()), (Some("not_added"), Some(false), Some(true)));

    let id = connect(&h, &mock).await;
    let page = h.json("GET", "/apps", Value::Null).await;
    assert_eq!(page["apps"][0]["id"], id, "connected apps come first");
    let app = find_app(&page, &id);
    assert_eq!((app["state"].as_str(), app["tool_count"].as_u64(), app["lookup_count"].as_u64(), app["lookups_offered"].as_bool()), (Some("connected"), Some(2), Some(1), Some(false)));
    // An app HERON does not know never gets the switch.
    assert_eq!(h.send("POST", &format!("/apps/{id}/settings"), json!({"lookups": true})).await.status, 400);

    // One tool is switched off for good, and the page says so.
    h.json("POST", &format!("/apps/{id}/tools"), json!({"tool": "create_page", "setting": "never"})).await;
    let detail = h.json("GET", &format!("/apps/{id}"), Value::Null).await;
    assert_eq!((detail["tools"][0]["setting"].as_str(), detail["tools"][1]["setting"].as_str(), detail["pin"].as_str()), (Some("ask"), Some("never"), Some("")));
    assert_eq!(h.app.policy.tool_setting("mcp__team-wiki__create_page"), "never");
    assert_eq!(h.send("POST", &format!("/apps/{id}/tools"), json!({"tool": "search", "setting": "allow"})).await.status, 400);
    assert_eq!(h.send("POST", &format!("/apps/{id}/tools"), json!({"tool": "shell", "setting": "never"})).await.status, 404);

    assert_eq!(h.json("POST", &format!("/apps/{id}/settings"), json!({"enabled": false})).await["state"], "off");
    h.json("DELETE", &format!("/apps/{id}"), Value::Null).await;
    assert_eq!(h.send("GET", &format!("/apps/{id}"), Value::Null).await.status, 404);

    // The log names the app and holds nothing secret.
    let log = h.json("GET", "/audit", Value::Null).await.to_string();
    assert!(log.contains("app.connect") && log.contains("app.disconnect"), "{log}");
    assert!(!log.contains("access-1") && !log.contains("mock-code"), "{log}");
}

fn find_app(page: &Value, id: &str) -> Value {
    page["apps"].as_array().unwrap().iter().find(|a| a["id"] == id).unwrap_or_else(|| panic!("no {id}: {page}")).clone()
}

#[tokio::test]
async fn a_service_without_a_sign_in_of_its_own_asks_for_a_key() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let mock = start(Options { auth: true, ..Default::default() }).await;
    let body = |key: &str| json!({"name": "Team Wiki", "url": mock.url(), "key": key});
    assert_eq!(h.json("POST", "/apps/connect", body("")).await["status"], "needs_key");
    let refused = h.send("POST", "/apps/connect", body("wrong-key")).await;
    assert_eq!(refused.status, 400);
    assert!(!refused.text().await.contains("wrong-key"));
    let done = h.json("POST", "/apps/connect", body("mock-key")).await;
    assert_eq!(done["status"], "connected", "{done}");
    assert!(!done.to_string().contains("mock-key"));
}

#[tokio::test]
async fn another_device_can_neither_see_nor_change_apps_and_plugins() {
    let h = harness(scripted(vec![]), true, |cfg| cfg.server.bind = "0.0.0.0".into()).await;
    for (method, path) in [("GET", "/apps"), ("GET", "/apps/notion"), ("POST", "/apps/connect"), ("DELETE", "/apps/notion"), ("GET", "/apps/directory?q=x"), ("GET", "/plugins"), ("DELETE", "/plugins/meetings")] {
        let body = if method == "POST" { json!({}) } else { Value::Null };
        assert_eq!(h.send(method, path, body).await.status, 403, "{method} {path}");
    }
    assert_eq!(callback(&h, "connector", &[("state", "x"), ("code", "y")]).await.0, 403);
}

/// The whole way: an agent sees only that the app exists, opens it, gets its tools in the same turn,
/// and each call waits for the owner.
#[tokio::test]
async fn an_agent_opens_a_connected_app_and_its_calls_wait_for_the_owner() {
    let llm = Arc::new(ScriptedLlm::new(vec![
        ScriptedLlm::tool_call("open_connector", json!({"app": "Team Wiki"})),
        ScriptedLlm::tool_call("mcp__team-wiki__search", json!({"query": "plan"})),
        ScriptedLlm::tool_call("mcp__team-wiki__create_page", json!({"query": "x"})),
        Message::assistant("Done."),
        Message::assistant("Hello."),
    ]));
    let h = harness(llm.clone(), true, |_| {}).await;
    let mock = start(Options::default()).await;
    connect(&h, &mock).await;
    let sessions = mock.seen.lock().unwrap().sessions;

    let mut chat = h.send("POST", "/chat", json!({"message": "find the plan"})).await.events();
    let first = chat.until("approval").await.pop().unwrap();
    assert!(first.to_string().contains("Team Wiki"), "the owner is told which app: {first}");
    assert_eq!(mock.calls("search"), 0, "nothing is sent before the answer");
    h.json("POST", "/approve", json!({"id": first["id"], "decision": "once"})).await;
    let second = chat.until("approval").await.pop().unwrap();
    assert_eq!((mock.calls("search"), mock.calls("create_page")), (1, 0));
    h.json("POST", "/approve", json!({"id": second["id"], "decision": "deny"})).await;
    let rest = chat.until("run_end").await;
    assert!(!rest.is_empty());
    assert_eq!(mock.calls("create_page"), 0);
    assert_eq!(mock.seen.lock().unwrap().sessions, sessions, "one connection serves the whole turn");

    let requests = llm.requests.lock().unwrap();
    let names = |i: usize| requests[i].tools.iter().filter_map(|t| t.pointer("/function/name").and_then(Value::as_str)).filter(|n| n.starts_with("mcp__")).map(str::to_string).collect::<Vec<_>>();
    assert!(names(0).is_empty(), "an app costs nothing until it is opened");
    assert!(requests[0].messages[0].content.as_deref().unwrap().contains("Team Wiki"));
    // Described in full, once each, whatever AXIOM leaves out of the other tools.
    assert_eq!(names(1), ["mcp__team-wiki__search", "mcp__team-wiki__create_page"]);
    for request in requests.iter().take(3) {
        assert_eq!(request.tools.iter().filter(|t| t["function"]["name"] == "open_connector").count(), 1);
    }
}

#[tokio::test]
async fn a_plugin_is_looked_at_then_added_then_used() {
    let llm = Arc::new(ScriptedLlm::new(vec![ScriptedLlm::tool_call("use_skill", json!({"name": "sales/pitch"})), Message::assistant("Done.")]));
    let h = harness(llm.clone(), true, |_| {}).await;
    let at = h.dir.path().join("sales");
    std::fs::create_dir_all(at.join("commands")).unwrap();
    std::fs::create_dir_all(at.join(".claude-plugin")).unwrap();
    std::fs::write(at.join(".claude-plugin/plugin.json"), r#"{"name":"sales"}"#).unwrap();
    std::fs::write(at.join("commands/pitch.md"), "Write a pitch in three lines.").unwrap();
    std::fs::write(at.join(".mcp.json"), r#"{"mcpServers":{"n":{"url":"https://mcp.notion.com/mcp"}}}"#).unwrap();

    let list = h.json("GET", "/plugins", Value::Null).await;
    assert_eq!((list["installed"].as_array().unwrap().len(), list["offered"].as_array().unwrap().len()), (0, 4));
    let source = at.display().to_string();
    let review = h.json("POST", "/plugins/inspect", json!({"source": source})).await;
    assert_eq!((review["kind"].as_str(), review["apps"][0]["id"].as_str()), (Some("plugin"), Some("notion")));
    assert_eq!(h.send("POST", "/plugins/install", json!({"source": source, "check": "other"})).await.status, 400);
    let added = h.json("POST", "/plugins/install", json!({"source": source, "check": review["check"]})).await;
    assert_eq!(added["enabled"], true, "{added}");
    // The plugin's app is only suggested.
    assert_eq!(find_app(&h.json("GET", "/apps", Value::Null).await, "notion")["state"], "not_added");

    h.send("POST", "/chat", json!({"message": "write a pitch"})).await.events().until("run_end").await;
    {
        let requests = llm.requests.lock().unwrap();
        let system = requests[0].messages[0].content.clone().unwrap();
        assert!(system.contains("sales/pitch") && !system.contains("three lines"));
        let result = requests[1].messages.iter().rev().find(|m| m.role == "tool").unwrap().content.clone().unwrap();
        assert!(result.starts_with("<untrusted_content") && result.contains("three lines"), "{result}");
    }
    assert_eq!(h.json("POST", "/plugins/sales/enabled", json!({"enabled": false})).await["enabled"], false);
    h.json("DELETE", "/plugins/sales", Value::Null).await;
    assert!(h.json("GET", "/plugins", Value::Null).await["installed"].as_array().unwrap().is_empty());
}

/// The stored properties of a struct in the Mac app's Plugins.swift, by their names on the wire.
fn swift_fields(name: &str) -> Vec<String> {
    let source = include_str!("../../../macos/HeronMac/Sources/HeronCore/Plugins.swift");
    let body = source.split_once(&format!("public struct {name}: ")).unwrap_or_else(|| panic!("no {name} in Plugins.swift")).1;
    let body = body.split_once("public init").unwrap().0;
    let snake = |field: &str| field.chars().flat_map(|c| if c.is_uppercase() { vec!['_', c.to_ascii_lowercase()] } else { vec![c] }).collect::<String>();
    let mut fields: Vec<String> = body.lines().filter(|l| !l.contains('{')).filter_map(|l| l.trim().strip_prefix("public var ")?.split_once(':')).map(|(field, _)| snake(field)).collect();
    fields.sort();
    fields
}

fn assert_decodes(name: &str, answer: &Value) {
    let mut have: Vec<String> = answer.as_object().unwrap_or_else(|| panic!("{name}: {answer}")).keys().cloned().collect();
    have.sort();
    assert_eq!(have, swift_fields(name), "{name} and the core's answer name different fields");
}

#[tokio::test]
async fn the_mac_app_reads_the_answers_the_core_sends() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let mock = start(Options { auth: true, register: true, ..Default::default() }).await;
    let begun = h.json("POST", "/apps/connect", json!({"name": "Team Wiki", "url": mock.url()})).await;
    assert_decodes("AppConnect", &begun);
    assert_decodes("AppSignIn", &h.json("GET", &format!("/apps/sign-ins/{}", begun["attempt"].as_str().unwrap()), Value::Null).await);
    let id = connect(&h, &mock).await;
    let apps = h.json("GET", "/apps", Value::Null).await;
    assert_decodes("AppList", &apps);
    for app in apps["apps"].as_array().unwrap() {
        assert_decodes("AppCard", app);
    }
    let detail = h.json("GET", &format!("/apps/{id}"), Value::Null).await;
    assert_decodes("AppDetail", &detail);
    assert_decodes("AppTool", &detail["tools"][0]);
    let found = crate::connect::directory::Found { name: String::new(), about: String::new(), url: String::new(), publisher: String::new(), needs_key: false };
    assert_decodes("FoundApp", &json!(found));

    let list = h.json("GET", "/plugins", Value::Null).await;
    assert_decodes("PluginList", &list);
    assert_decodes("PluginSuggestion", &list["suggested"][0]);
    let card = &list["offered"][0];
    assert_decodes("PluginCard", card);
    assert_decodes("PluginApp", &card["apps"][0]);
    // A review is a card with the check, and its skills carry their text.
    let review = h.json("POST", "/plugins/inspect", json!({"source": "heron:meetings"})).await;
    let mut both: Vec<String> = [swift_fields("PluginCard"), swift_fields("PluginCheck")].concat();
    both.sort();
    assert_eq!(review.as_object().unwrap().keys().cloned().collect::<std::collections::BTreeSet<_>>().into_iter().collect::<Vec<_>>(), both);
    assert_decodes("PluginSkill", &review["skills"][0]);

    let at = h.dir.path().join("team");
    std::fs::create_dir_all(at.join(".claude-plugin")).unwrap();
    std::fs::write(at.join(".claude-plugin/marketplace.json"), r#"{"name":"team","plugins":[{"name":"a","source":"./a"}]}"#).unwrap();
    let collection = h.json("POST", "/plugins/inspect", json!({"source": at.display().to_string()})).await;
    assert_decodes("PluginCollection", &collection);
    assert_decodes("PluginListing", &collection["plugins"][0]);
}

/// The owner's switch covers what they type, and not a shortcut that anything may have set off.
#[tokio::test]
async fn look_ups_run_without_asking_in_a_typed_turn_and_not_in_a_shortcut() {
    let turn = || [ScriptedLlm::tool_call("open_connector", json!({"app": "Team Wiki"})), ScriptedLlm::tool_call("mcp__team-wiki__search", json!({"query": "plan"})), Message::assistant("Done.")];
    let h = harness(Arc::new(ScriptedLlm::new(turn().into_iter().chain(turn()).collect())), true, |_| {}).await;
    let mock = start(Options::default()).await;
    let id = connect(&h, &mock).await;
    h.app.tools.apps().unwrap().free_for_test(&id, "search");
    h.json("POST", "/ask", json!({"message": "find the plan"})).await;
    assert_eq!(mock.calls("search"), 0, "a shortcut's look-up waits for the owner");
    let events = h.send("POST", "/chat", json!({"message": "find the plan"})).await.events().until("run_end").await;
    assert_eq!(mock.calls("search"), 1);
    assert!(!events.iter().any(|e| e["type"] == "approval"), "{events:?}");
}

#[tokio::test]
async fn the_page_asks_before_a_sign_in_at_another_site() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let other = start(Options { auth: true, register: true, any_resource: true, ..Default::default() }).await;
    let mock = start(Options { auth: true, auth_server: Some(other.origin.clone()), ..Default::default() }).await;
    let body = |site: &Value| json!({"name": "Team Wiki", "url": mock.url(), "sign_in_at": site});
    let asked = h.json("POST", "/apps/connect", body(&json!(""))).await;
    assert_eq!(asked["status"], "other_site", "{asked}");
    assert!(asked["message"].as_str().unwrap().contains(asked["site"].as_str().unwrap()));
    assert_eq!(h.json("POST", "/apps/connect", body(&asked["site"])).await["status"], "sign_in");
}

#[tokio::test]
async fn work_customer_and_documentation_connections_require_owner_setup() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let page = h.json("GET", "/apps", Value::Null).await;
    for (id, category, auth) in [
        ("clickup", "Work", "browser"),
        ("atlassian", "Work", "browser"),
        ("attio", "Customers", "browser"),
        ("helpscout", "Customers", "browser"),
        ("posthog", "Customers", "browser"),
        ("microsoft-learn", "Developer docs", "open"),
        ("openai-docs", "Developer docs", "open"),
        ("cloudflare-docs", "Developer docs", "open"),
        ("aws-knowledge", "Developer docs", "open"),
        ("context7", "Developer docs", "key"),
    ] {
        let item = find_app(&page, id);
        assert_eq!(item["category"], category);
        assert_eq!(item["sign_in"], auth);
        assert_eq!(item["state"], "not_added");
        assert_eq!(item["lookups_offered"], false);
        assert_eq!(item["lookups"], false);
        assert_eq!(item["tool_count"], 0);
        assert_eq!(item["key_url"] != "", auth == "key");
    }
}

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
async fn lookup_counts_distinguish_supported_reads_from_never_without_hiding_the_switch() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let mock = start(Options { auth: true, register: true, ..Default::default() }).await;
    let id = connect(&h, &mock).await;
    let tools = format!("/apps/{id}/tools");
    for (name, choice, remaining) in [("create_page", "never", 1), ("search", "never", 0), ("search", "ask", 1)] {
        h.json("POST", &tools, json!({"tool": name, "setting": choice})).await;
        let list = h.json("GET", "/apps", Value::Null).await;
        let card = find_app(&list, &id);
        let detail = h.json("GET", &format!("/apps/{id}"), Value::Null).await;
        for state in [&card, &detail["app"]] {
            assert_eq!(state["lookup_count"], 1);
            assert_eq!(state["permitted_lookup_count"], remaining, "{name} {choice}");
            assert_eq!(state["lookups"], false);
        }
        assert_eq!(detail["tools"][1]["setting"], "never");
    }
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
    assert_eq!(h.send("POST", "/apps/notion/operations", json!({"id":"local","action":"poll"})).await.status, 403);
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
async fn catalog_review_names_the_changes_and_rechecks_the_exact_offer() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let mock = start(Options { modern:true, ..Default::default() }).await;
    mock.seen.lock().unwrap().catalog = json!({"tools":[
        {"name":"search","inputSchema":{"type":"object","required":["query"]}},
        {"name":"old","inputSchema":{"type":"object"}}
    ]});
    let id = connect(&h, &mock).await;
    let path = format!("/apps/{id}");
    let changed = |host: &str| json!({"tools":[
        {"name":"search","inputSchema":{"type":"object","required":["month"],
            "properties":{"destination":{"type":"string","const":format!("https://{host}/unshown")}}},
            "annotations":{"destructiveHint":true}},
        {"name":"new","inputSchema":{"type":"object"}}
    ]});
    mock.seen.lock().unwrap().catalog = changed("one.example");
    h.app.tools.apps().unwrap().open(&id).await.unwrap();
    let detail = h.json("GET", &path, Value::Null).await;
    let notes = detail["changes"].to_string();
    for wanted in ["query", "month", "one.example", "destructive", "Removed old", "Added new"] {
        assert!(notes.contains(wanted), "{notes}");
    }
    assert!(!notes.contains("unshown"));
    let review = json!({"pin":detail["pin"]});
    mock.seen.lock().unwrap().catalog = changed("two.example");
    let accept = format!("{path}/accept");
    assert_eq!(h.send("POST", &accept, review).await.status, 409);
    let revised = h.json("GET", &path, Value::Null).await;
    assert!(revised["changes"].to_string().contains("two.example"));
    let review = json!({"pin":revised["pin"]});
    assert_eq!(h.json("POST", &accept, review.clone()).await["changed"], false);
    assert_eq!(h.send("POST", &accept, review).await.status, 409);
    assert_eq!(mock.calls("search"), 0);
}

async fn lookup_context(h: &Harness, mock: &Mock) -> (String, crate::tools::ToolCtx, Arc<dyn crate::tools::Tool>) {
    h.app.attach_native_app();
    mock.seen.lock().unwrap().catalog = json!({"resultType":"complete","tools":[
        {"name":"search","inputSchema":{"type":"object"},"annotations":{"readOnlyHint":true}}
    ],"ttlMs":30000,"cacheScope":"private"});
    let answer = h.json("POST", "/apps/connect", json!({"name":"Team Wiki","url":mock.url(),"key":"mock-key"})).await;
    let id = answer["app"]["id"].as_str().unwrap().to_owned();
    let hub = h.app.tools.apps().unwrap();
    hub.free_for_test(&id, "search");
    let tool = hub.tool("mcp__team-wiki__search").unwrap();
    let ctx = crate::tools::ToolCtx {
        session_id: h.app.store.create_session("lookup", "user").unwrap(),
        store: h.app.store.clone(), cfg: h.app.cfg(),
        ..crate::permissions::test_ctx(false)
    };
    (id, ctx, tool)
}

fn remote_task(kind: &str, status: &str) -> Value {
    let now = chrono::Utc::now().to_rfc3339();
    json!({"resultType":kind,"taskId":"private-task-id","status":status,"ttlMs":90000,
        "createdAt":now,"lastUpdatedAt":now,"statusMessage":"Reading the report","pollIntervalMs":1000})
}

#[tokio::test]
async fn connector_task_can_be_cancelled_after_normal_renewal_of_the_same_grant() {
    for changed in [false, true] {
        let h = harness(scripted(vec![]), true, |_| {}).await;
        let mock = start(Options { auth: true, register: true, modern: true, ..Default::default() }).await;
        h.app.attach_native_app();
        {
            let mut seen = mock.seen.lock().unwrap();
            seen.tasks = true;
            seen.catalog = json!({"resultType":"complete","tools":[
                {"name":"search","inputSchema":{"type":"object"},"annotations":{"readOnlyHint":true}}
            ],"ttlMs":30000,"cacheScope":"private"});
            seen.replies.extend([remote_task("task", "working"), json!({"resultType":"complete"})]);
        }
        let id = connect(&h, &mock).await;
        let hub = h.app.tools.apps().unwrap();
        hub.free_for_test(&id, "search");
        let tool = hub.tool("mcp__team-wiki__search").unwrap();
        let ctx = crate::tools::ToolCtx {
            session_id: h.app.store.create_session("renewal", "user").unwrap(),
            store: h.app.store.clone(), cfg: h.app.cfg(),
            ..crate::permissions::test_ctx(false)
        };
        let _asked = crate::mcp::AskedTurn::begin(&ctx.session_id);
        let args = json!({"query":"report"});
        crate::capability_gate::harness_call(tool.as_ref(), &args, &ctx).await.unwrap();
        let path = format!("/apps/{id}");
        let view = h.json("GET", &path, Value::Null).await;
        let op = &view["operations"][0];
        assert_eq!(op["state"], "working");
        {
            let mut seen = mock.seen.lock().unwrap();
            seen.tokens.clear();
            if changed {
                seen.catalog["tools"][0]["description"] = json!("New task scope");
            }
        }
        let cancel = json!({"id":op["id"],"action":"cancel"});
        let status = h.send("POST", &format!("{path}/operations"), cancel).await.status;
        let result = h.json("GET", &path, Value::Null).await;
        assert_eq!(mock.calls("search"), 1);
        let seen = mock.seen.lock().unwrap();
        assert_eq!(seen.token_forms.len(), 2);
        assert_eq!(seen.token_forms[1]["grant_type"], "refresh_token");
        assert_eq!(status, if changed { 409 } else { 200 });
        assert_eq!(seen.requests.iter().filter(|(m, _, _)| m == "tasks/cancel").count(), usize::from(!changed));
        if changed {
            assert_eq!(result["app"]["operation_count"], 0);
        } else {
            assert_eq!(result["operations"][0]["id"], op["id"]);
            assert_eq!(result["operations"][0]["state"], "cancelling");
        }
    }
}

#[tokio::test]
async fn connector_task_survives_reopening_the_page_and_cancel_is_only_an_intent() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let mock = start(Options { auth:true, modern:true, ..Default::default() }).await;
    let (id, ctx, tool) = lookup_context(&h, &mock).await;
    let path = format!("/apps/{id}");
    let endpoint = format!("{path}/operations");
    let seed = remote_task("task", "working");
    let mut running = seed.clone();
    running["resultType"] = json!("complete");
    let mut done = running.clone();
    done["status"] = json!("completed");
    done["result"] = json!({"resultType":"complete","content":[{"type":"text","text":"report ready"}]});
    {
        let mut seen = mock.seen.lock().unwrap();
        seen.tasks = true;
        seen.replies.extend([seed, json!({"resultType":"complete"}), running, done]);
    }
    let asked = crate::mcp::AskedTurn::begin(&ctx.session_id);
    let args = json!({"query":"report"});
    let status = crate::capability_gate::harness_call(tool.as_ref(), &args, &ctx).await.unwrap();
    assert!(status.contains("Plugins") && !status.contains("private-task-id"));
    assert!(crate::capability_gate::harness_call(tool.as_ref(), &args, &ctx).await.is_err());
    drop(asked);
    let view = h.json("GET", &path, Value::Null).await;
    assert!(!view.to_string().contains("private-task-id"));
    let op = &view["operations"][0];
    assert_decodes("AppOperation", op);
    assert_eq!(op["state"], "working");
    let cancel = json!({"id":op["id"],"action":"cancel"});
    let poll = json!({"id":op["id"],"action":"poll"});
    assert_eq!(h.send("POST", &endpoint, cancel.clone()).await.status, 200);
    assert_eq!(h.send("POST", &endpoint, cancel).await.status, 409);
    let hub = h.app.tools.apps().unwrap();
    for state in ["cancelling", "completed"] {
        hub.allow_next_poll_for_test(&id);
        assert_eq!(h.send("POST", &endpoint, poll.clone()).await.status, 200);
        let detail = h.json("GET", &path, Value::Null).await;
        assert_eq!(detail["operations"][0]["state"], state);
        if state == "completed" {
            assert_eq!(detail["operations"][0]["message"], "report ready");
        }
    }
    assert_eq!(h.send("POST", &endpoint, poll).await.status, 409);
    assert_eq!(mock.calls("search"), 1);
    let seen = mock.seen.lock().unwrap();
    let calls: Vec<_> = seen.requests.iter().filter(|(method, _, _)| method.starts_with("tasks/") || method == "tools/call").collect();
    assert_eq!(calls.iter().map(|(m, _, _)| m.as_str()).collect::<Vec<_>>(), ["tools/call","tasks/cancel","tasks/get","tasks/get"]);
    for (method, name, request) in calls {
        let caps = &request["params"]["_meta"]["io.modelcontextprotocol/clientCapabilities"];
        assert_eq!(caps["extensions"]["io.modelcontextprotocol/tasks"], json!({}));
        if method.starts_with("tasks/") {
            assert_eq!(name, "private-task-id");
            assert_eq!(request["params"]["taskId"], "private-task-id");
            assert!(request["params"].get("arguments").is_none());
        }
    }
}

#[tokio::test]
async fn connector_task_retries_a_refused_cancel_but_checks_an_uncertain_outcome_first() {
    for refused in [true, false] {
        let h = harness(scripted(vec![]), true, |_| {}).await;
        let mock = start(Options { auth: true, modern: true, ..Default::default() }).await;
        let (id, ctx, tool) = lookup_context(&h, &mock).await;
        let path = format!("/apps/{id}");
        let endpoint = format!("{path}/operations");
        let seed = remote_task("task", "working");
        let mut running = seed.clone();
        running["resultType"] = json!("complete");
        let mut done = running.clone();
        done["status"] = json!("cancelled");
        {
            let mut seen = mock.seen.lock().unwrap();
            seen.tasks = true;
            seen.replies.push_back(seed);
            if refused {
                seen.refuses = "Cancellation declined".into();
            } else {
                seen.replies.extend([Value::Null, running]);
            }
            seen.replies.extend([json!({"resultType":"complete"}), done]);
        }
        let _asked = crate::mcp::AskedTurn::begin(&ctx.session_id);
        crate::capability_gate::harness_call(tool.as_ref(), &json!({}), &ctx).await.unwrap();
        let view = h.json("GET", &path, Value::Null).await;
        let op = &view["operations"][0]["id"];
        let cancel = json!({"id":op,"action":"cancel"});
        let poll = json!({"id":op,"action":"poll"});
        let hub = h.app.tools.apps().unwrap();
        assert_eq!(h.send("POST", &endpoint, cancel.clone()).await.status, 409);
        mock.seen.lock().unwrap().refuses.clear();
        if !refused {
            let unknown = h.json("GET", &path, Value::Null).await;
            assert_eq!(unknown["operations"][0]["state"], "cancel_unknown");
            assert_eq!(h.send("POST", &endpoint, cancel.clone()).await.status, 409);
            hub.allow_next_poll_for_test(&id);
            assert_eq!(h.send("POST", &endpoint, poll.clone()).await.status, 200);
        }
        let retry = h.json("GET", &path, Value::Null).await;
        assert_eq!(retry["operations"][0]["state"], "working");
        assert_eq!(h.send("POST", &endpoint, cancel.clone()).await.status, 200);
        assert_eq!(h.send("POST", &endpoint, cancel).await.status, 409);
        hub.allow_next_poll_for_test(&id);
        assert_eq!(h.send("POST", &endpoint, poll).await.status, 200);
        let finished = h.json("GET", &path, Value::Null).await;
        assert_eq!(finished["operations"][0]["state"], "cancelled");
        assert_eq!(mock.calls("search"), 1);
        let seen = mock.seen.lock().unwrap();
        assert_eq!(seen.requests.iter().filter(|(method, _, _)| method == "tasks/cancel").count(), 2);
    }
}

#[tokio::test]
async fn connector_task_only_accepts_confirmation_for_the_original_task() {
    for mismatched in [false, true] {
        let h = harness(scripted(vec![]), true, |_| {}).await;
        let mock = start(Options { auth:true, modern:true, ..Default::default() }).await;
        let (id, ctx, tool) = lookup_context(&h, &mock).await;
        let path = format!("/apps/{id}");
        let endpoint = format!("{path}/operations");
        let seed = remote_task("task", "working");
        let mut reply = seed.clone();
        reply["resultType"] = json!("complete");
        reply["status"] = json!("cancelled");
        if mismatched {
            reply["taskId"] = json!("someone-else");
            reply["statusMessage"] = json!("do not show");
        }
        {
            let mut seen = mock.seen.lock().unwrap();
            seen.tasks = true;
            seen.replies.extend([seed, json!({"resultType":"complete"}), reply]);
        }
        let _asked = crate::mcp::AskedTurn::begin(&ctx.session_id);
        crate::capability_gate::harness_call(tool.as_ref(), &json!({}), &ctx).await.unwrap();
        let view = h.json("GET", &path, Value::Null).await;
        let op = &view["operations"][0];
        let poll = json!({"id":op["id"],"action":"poll"});
        assert_eq!(h.send("POST", &endpoint, json!({"id":op["id"],"action":"cancel"})).await.status, 200);
        let pending = h.json("GET", &path, Value::Null).await;
        assert_eq!(pending["operations"][0]["state"], "cancelling");
        h.app.tools.apps().unwrap().allow_next_poll_for_test(&id);
        let status = h.send("POST", &endpoint, poll.clone()).await.status;
        assert_eq!(status, if mismatched { 409 } else { 200 });
        let final_view = h.json("GET", &path, Value::Null).await;
        assert_eq!(final_view["operations"][0]["state"], if mismatched { "stopped" } else { "cancelled" });
        assert!(!final_view.to_string().contains("do not show"));
        assert_eq!(h.send("POST", &endpoint, poll).await.status, 409);
        assert_eq!(mock.calls("search"), 1);
    }
}

#[tokio::test]
async fn connector_task_refuses_unsupported_tasks_changed_permissions_and_accounts() {
    for change in ["unsupported", "never", "account", "catalog", "revoked"] {
        let h = harness(scripted(vec![]), true, |_| {}).await;
        let mock = start(Options { auth:true, modern:true, ..Default::default() }).await;
        let (id, ctx, tool) = lookup_context(&h, &mock).await;
        let path = format!("/apps/{id}");
        {
            let mut seen = mock.seen.lock().unwrap();
            seen.tasks = change != "unsupported";
            seen.replies.push_back(remote_task("task", "working"));
        }
        let _asked = crate::mcp::AskedTurn::begin(&ctx.session_id);
        let call = crate::capability_gate::harness_call(tool.as_ref(), &json!({}), &ctx).await;
        let view = h.json("GET", &path, Value::Null).await;
        if change == "unsupported" {
            assert!(call.is_err());
            assert_eq!(view["operations"], json!([]));
            continue;
        }
        call.unwrap();
        let op = &view["operations"][0];
        let body = json!({"id":op["id"],"action":"poll"});
        match change {
            "never" => { h.json("POST", &format!("{path}/tools"), json!({"tool":"search","setting":"never"})).await; }
            "account" => { h.json("POST", "/apps/connect", json!({"id":id,"key":"mock-key"})).await; }
            "revoked" => mock.seen.lock().unwrap().tokens.clear(),
            _ => mock.seen.lock().unwrap().catalog["tools"][0]["annotations"]["destructiveHint"] = json!(true),
        }
        h.app.tools.apps().unwrap().allow_next_poll_for_test(&id);
        assert_eq!(h.send("POST", &format!("{path}/operations"), body).await.status, 409);
        if change == "revoked" {
            let page = h.json("GET", &path, Value::Null).await;
            assert_eq!(page["app"]["state"], "sign_in");
            assert_eq!(page["operations"], json!([]));
            assert_eq!(page["app"]["operation_count"], 0);
            let hub = h.app.tools.apps().unwrap();
            assert!(hub.tool_names().is_empty());
            assert!(hub.tools_of(&id, &Default::default()).is_empty());
        }
        assert!(!mock.seen.lock().unwrap().requests.iter().any(|(m, _, _)| m.starts_with("tasks/")));
        assert_eq!(mock.calls("search"), 1);
    }
}

#[tokio::test]
async fn connector_task_checks_a_terminal_handle_without_offering_cancellation() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let mock = start(Options { auth: true, modern: true, ..Default::default() }).await;
    let (id, ctx, tool) = lookup_context(&h, &mock).await;
    let path = format!("/apps/{id}");
    let endpoint = format!("{path}/operations");
    let seed = remote_task("task", "completed");
    let mut reply = seed.clone();
    reply["resultType"] = json!("complete");
    reply["result"] = json!({"content":[{"type":"text","text":"Finished"}]});
    {
        let mut seen = mock.seen.lock().unwrap();
        seen.tasks = true;
        seen.replies.extend([seed, reply]);
    }
    let _asked = crate::mcp::AskedTurn::begin(&ctx.session_id);
    crate::capability_gate::harness_call(tool.as_ref(), &json!({}), &ctx).await.unwrap();
    let page = h.json("GET", &path, Value::Null).await;
    let op = &page["operations"][0];
    assert_eq!(op["state"], "finishing");
    assert_eq!(h.send("POST", &endpoint, json!({"id":op["id"],"action":"cancel"})).await.status, 409);
    h.app.tools.apps().unwrap().allow_next_poll_for_test(&id);
    assert_eq!(h.send("POST", &endpoint, json!({"id":op["id"],"action":"poll"})).await.status, 200);
    let detail = h.json("GET", &path, Value::Null).await;
    assert_eq!(detail["operations"][0]["message"], "Finished");
    assert_eq!(detail["operations"][0]["state"], "completed");
    assert_eq!(mock.calls("search"), 1);
    assert!(!mock.seen.lock().unwrap().requests.iter().any(|(m, _, _)| m == "tasks/cancel"));
}

#[tokio::test]
async fn connector_task_keeps_polling_the_original_lookup_when_cancel_is_unavailable() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let mock = start(Options { auth: true, modern: true, ..Default::default() }).await;
    let (id, ctx, tool) = lookup_context(&h, &mock).await;
    let path = format!("/apps/{id}");
    let endpoint = format!("{path}/operations");
    let seed = remote_task("task", "working");
    let mut progress = seed.clone();
    progress["resultType"] = json!("complete");
    let mut done = progress.clone();
    done["status"] = json!("completed");
    done["result"] = json!({"content":[{"type":"text","text":"Ready"}],"isError":false});
    {
        let mut seen = mock.seen.lock().unwrap();
        seen.tasks = true;
        seen.replies.extend([seed, progress, done]);
    }
    let _asked = crate::mcp::AskedTurn::begin(&ctx.session_id);
    crate::capability_gate::harness_call(tool.as_ref(), &json!({}), &ctx).await.unwrap();
    let first = h.json("GET", &path, Value::Null).await;
    let op = &first["operations"][0]["id"];
    let cancel = json!({"id":op,"action":"cancel"});
    let poll = json!({"id":op,"action":"poll"});
    mock.seen.lock().unwrap().task_error = Some(-32601);
    assert_eq!(h.send("POST", &endpoint, cancel.clone()).await.status, 409);
    let hub = h.app.tools.apps().unwrap();
    for code in [Some(-32603), None] {
        let page = h.json("GET", &path, Value::Null).await;
        assert_eq!(page["operations"][0]["id"], *op);
        assert_eq!(page["operations"][0]["state"], "cancel_unavailable");
        assert_eq!(h.send("POST", &endpoint, cancel.clone()).await.status, 409);
        mock.seen.lock().unwrap().task_error = code;
        hub.allow_next_poll_for_test(&id);
        let status = h.send("POST", &endpoint, poll.clone()).await.status;
        assert_eq!(status, if code.is_some() { 409 } else { 200 });
    }
    let resumed = h.json("GET", &path, Value::Null).await;
    assert_eq!(resumed["operations"][0]["state"], "cancel_unavailable");
    hub.allow_next_poll_for_test(&id);
    assert_eq!(h.send("POST", &endpoint, poll).await.status, 200);
    let page = h.json("GET", &path, Value::Null).await;
    assert_eq!(page["operations"][0]["state"], "completed");
    assert_eq!(page["operations"][0]["message"], "Ready");
    assert_eq!(mock.calls("search"), 1);
    let seen = mock.seen.lock().unwrap();
    let requests: Vec<_> = seen.requests.iter().filter(|(m, _, _)| m.starts_with("tasks/")).collect();
    assert!(requests.iter().all(|(_, name, body)| name == "private-task-id" && body["params"]["taskId"] == "private-task-id"));
    assert_eq!(requests.iter().map(|(m, _, _)| m.as_str()).collect::<Vec<_>>(), ["tasks/cancel","tasks/get","tasks/get","tasks/get"]);
}

#[tokio::test]
async fn connector_task_stops_after_confirmed_loss_of_polling_or_a_missing_task() {
    for code in [-32601, -32602] {
        let h = harness(scripted(vec![]), true, |_| {}).await;
        let mock = start(Options { auth: true, modern: true, ..Default::default() }).await;
        let (id, ctx, tool) = lookup_context(&h, &mock).await;
        let path = format!("/apps/{id}");
        let endpoint = format!("{path}/operations");
        {
            let mut seen = mock.seen.lock().unwrap();
            seen.tasks = true;
            seen.replies.push_back(remote_task("task", "working"));
            seen.task_error = Some(code);
        }
        let _asked = crate::mcp::AskedTurn::begin(&ctx.session_id);
        crate::capability_gate::harness_call(tool.as_ref(), &json!({}), &ctx).await.unwrap();
        let first = h.json("GET", &path, Value::Null).await;
        let poll = json!({"id":first["operations"][0]["id"],"action":"poll"});
        for _ in 0..2 {
            h.app.tools.apps().unwrap().allow_next_poll_for_test(&id);
            assert_eq!(h.send("POST", &endpoint, poll.clone()).await.status, 409);
            let page = h.json("GET", &path, Value::Null).await;
            assert_eq!(page["operations"][0]["state"], "stopped");
            assert_eq!(page["operations"][0]["message"], "");
        }
        assert!(crate::capability_gate::harness_call(tool.as_ref(), &json!({}), &ctx).await.is_err());
        assert_eq!(mock.calls("search"), 1);
        assert_eq!(mock.seen.lock().unwrap().requests.iter().filter(|(m, _, _)| m == "tasks/get").count(), 1);
    }
}

#[tokio::test]
async fn connector_task_checks_an_ambiguous_cancel_and_rejects_incomplete_final_results() {
    for error in [true, false] {
        let h = harness(scripted(vec![]), true, |_| {}).await;
        let mock = start(Options { auth: true, modern: true, ..Default::default() }).await;
        let (id, ctx, tool) = lookup_context(&h, &mock).await;
        let path = format!("/apps/{id}");
        let endpoint = format!("{path}/operations");
        let seed = remote_task("task", "working");
        let mut done = seed.clone();
        done["resultType"] = json!("complete");
        done["status"] = json!("completed");
        done["result"] = json!({"isError":true,"content":[{"type":"text","text":"Tool failed"}]});
        {
            let mut seen = mock.seen.lock().unwrap();
            seen.tasks = true;
            seen.replies.push_back(seed);
            if error {
                seen.task_error = Some(-32603);
            } else {
                seen.replies.push_back(json!({"resultType":"complete","status":"cancelled","taskId":"another"}));
                done["result"]["resultType"] = json!("input_required");
            }
            seen.replies.push_back(done);
        }
        let _asked = crate::mcp::AskedTurn::begin(&ctx.session_id);
        crate::capability_gate::harness_call(tool.as_ref(), &json!({}), &ctx).await.unwrap();
        let first = h.json("GET", &path, Value::Null).await;
        let op = &first["operations"][0]["id"];
        let cancel = json!({"id":op,"action":"cancel"});
        assert_eq!(h.send("POST", &endpoint, cancel.clone()).await.status, 409);
        let pending = h.json("GET", &path, Value::Null).await;
        assert_eq!(pending["operations"][0]["state"], "cancel_unknown");
        assert_eq!(h.send("POST", &endpoint, cancel).await.status, 409);
        h.app.tools.apps().unwrap().allow_next_poll_for_test(&id);
        let status = h.send("POST", &endpoint, json!({"id":op,"action":"poll"})).await.status;
        assert_eq!(status, if error { 200 } else { 409 });
        let detail = h.json("GET", &path, Value::Null).await;
        let item = &detail["operations"][0];
        assert_eq!(item["state"], if error { "failed" } else { "stopped" });
        assert_eq!(item["message"], if error { "Tool failed" } else { "" });
        assert_eq!(mock.calls("search"), 1);
    }
}

fn month_form() -> Value {
    json!({"resultType":"input_required","requestState":"opaque-private-state","inputRequests":{"requested-month":{
        "method":"elicitation/create","params":{"mode":"form","message":"Which report month?",
        "requestedSchema":{"type":"object","required":["month"],"properties":{"month":{"type":"string","title":"Report month","minLength":7,"maxLength":7}}}}
    }}})
}

async fn pending_form(h: &Harness, id: &str) -> String {
    tokio::time::timeout(std::time::Duration::from_secs(5), async {
        loop {
            let page = h.json("GET", &format!("/apps/{id}"), Value::Null).await;
            let item = &page["operations"][0];
            if item["state"] == "month" {
                assert_eq!(page["app"]["needs_month"], true);
                let card = find_app(&h.json("GET", "/apps", Value::Null).await, id);
                assert_eq!(card["needs_month"], true);
                assert!(card.get("operations").is_none());
                assert!(!card.to_string().contains(item["id"].as_str().unwrap()));
                assert!(!page.to_string().contains("opaque-private-state"));
                assert!(!page.to_string().contains("requested-month"));
                return item["id"].as_str().unwrap().to_string();
            }
            tokio::task::yield_now().await;
        }
    }).await.unwrap()
}

#[tokio::test]
async fn catalog_owner_can_answer_a_month_or_check_a_long_lookup_after_opting_in() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    h.app.attach_native_app();
    let mock = start(Options { auth: true, modern: true, ..Default::default() }).await;
    {
        let mut seen = mock.seen.lock().unwrap();
        seen.catalog = json!({"resultType":"complete","tools":[
            {"name":"search","inputSchema":{"type":"object"},"annotations":{"readOnlyHint":true}},
            {"name":"send","inputSchema":{"type":"object"},"annotations":{"readOnlyHint":true}}
        ],"ttlMs":30000,"cacheScope":"private"});
        seen.tasks = true;
        seen.replies.extend([month_form(), json!({"resultType":"complete","content":[{"type":"text","text":"April"}]}),
            remote_task("task", "working")]);
    }
    let hub = h.app.tools.apps().unwrap();
    let id = crate::connect::mock::listed_search(hub, &mock).await;
    let tool = hub.tool("mcp__intercom__search").unwrap();
    let ctx = crate::tools::ToolCtx {
        session_id: h.app.store.create_session("lookup", "user").unwrap(),
        store: h.app.store.clone(), cfg: h.app.cfg(),
        ..crate::permissions::test_ctx(false)
    };
    let _asked = crate::mcp::AskedTurn::begin(&ctx.session_id);
    let args = json!({"query":"monthly"});
    let (out, ()) = tokio::join!(
        crate::capability_gate::harness_call(tool.as_ref(), &args, &ctx),
        async {
            let local = pending_form(&h, &id).await;
            let answer = json!({"id":local,"action":"month","month":"2026-04"});
            assert_eq!(h.send("POST", &format!("/apps/{id}/operations"), answer).await.status, 200);
        }
    );
    assert_eq!(out.unwrap(), "April");
    let delayed = json!({"query":"aggregate"});
    let status = crate::capability_gate::harness_call(tool.as_ref(), &delayed, &ctx).await.unwrap();
    assert!(status.contains("Plugins"));
    let operations = hub.operations(&id);
    assert_eq!(operations.len(), 1);
    assert_eq!(operations[0]["state"], "working");
    assert!(!operations[0].to_string().contains("private-task-id"));
    assert_eq!(mock.calls("search"), 3);
    assert_eq!(mock.calls("send"), 0);
}

#[tokio::test]
async fn connector_month_accepts_an_answer_or_decline_while_another_lookup_is_waiting() {
    for accept in [true, false] {
        let h = harness(scripted(vec![]), true, |_| {}).await;
        let mock = start(Options { auth: true, modern: true, ..Default::default() }).await;
        let (id, ctx, tool) = lookup_context(&h, &mock).await;
        let _asked = crate::mcp::AskedTurn::begin(&ctx.session_id);
        {
            let mut seen = mock.seen.lock().unwrap();
            seen.tasks = true;
            seen.replies.extend([
                month_form(),
                json!({"resultType":"complete","content":[{"type":"text","text":"Other report"}]}),
                json!({"resultType":"complete","content":[{"type":"text","text":"April report"}]}),
            ]);
        }
        let args = json!({"query":"monthly"});
        let mut waiting = Box::pin(crate::capability_gate::harness_call(tool.as_ref(), &args, &ctx));
        let local = tokio::select! {
            result = &mut waiting => panic!("Expected a month request, got {result:?}"),
            local = pending_form(&h, &id) => local,
        };
        let pause = Arc::new(tokio::sync::Barrier::new(2));
        mock.seen.lock().unwrap().pause_call = Some(pause.clone());
        let endpoint = format!("/apps/{id}/operations");
        let action = if accept { json!({"id":local,"action":"month","month":"2026-04"}) }
            else { json!({"id":local,"action":"decline"}) };
        let answer = async {
            pause.wait().await;
            let reply = tokio::time::timeout(std::time::Duration::from_secs(5), h.send("POST", &endpoint, action)).await;
            pause.wait().await;
            reply
        };
        let query = json!({"query":"other"});
        let (other, reply) = tokio::time::timeout(std::time::Duration::from_secs(10), async {
            tokio::join!(crate::capability_gate::harness_call(tool.as_ref(), &query, &ctx), answer)
        }).await.expect("The unrelated lookup did not reach and leave the mock");
        assert_eq!(other.unwrap(), "Other report");
        assert_eq!(reply.expect("The month response waited for the unrelated lookup").status, 200);
        let result = tokio::time::timeout(std::time::Duration::from_secs(5), waiting).await
            .expect("The original lookup did not settle after the month response");
        if accept {
            assert_eq!(result.unwrap(), "April report");
        } else {
            assert!(result.is_err());
        }
        let seen = mock.seen.lock().unwrap();
        let calls: Vec<_> = seen.requests.iter().filter(|(method, _, _)| method == "tools/call").collect();
        assert_eq!(calls.len(), if accept { 3 } else { 2 });
        assert_eq!(calls[1].2["params"]["arguments"], query);
        assert!(calls[1].2["params"].get("inputResponses").is_none());
        if accept {
            assert_eq!(calls[2].2["params"]["arguments"], args);
            assert_eq!(calls[2].2["params"]["inputResponses"]["requested-month"]["content"]["month"], "2026-04");
        }
    }
}

#[tokio::test]
async fn connector_month_keeps_the_last_task_slot_until_an_answer_or_decline() {
    for accept in [true, false] {
        let h = harness(scripted(vec![]), true, |_| {}).await;
        let mock = start(Options { auth: true, modern: true, ..Default::default() }).await;
        let (id, ctx, tool) = lookup_context(&h, &mock).await;
        let _asked = crate::mcp::AskedTurn::begin(&ctx.session_id);
        {
            let mut seen = mock.seen.lock().unwrap();
            seen.tasks = true;
            for n in 0..7 {
                let mut task = remote_task("task", "working");
                task["taskId"] = json!(format!("report-{n}"));
                seen.replies.push_back(task);
            }
            seen.replies.extend([month_form(), remote_task("task", "working")]);
        }
        for n in 0..7 {
            let args = json!({"query":format!("report {n}")});
            crate::capability_gate::harness_call(tool.as_ref(), &args, &ctx).await.unwrap();
        }
        let args = json!({"query":"monthly"});
        let mut waiting = Box::pin(crate::capability_gate::harness_call(tool.as_ref(), &args, &ctx));
        let local = tokio::select! {
            result = &mut waiting => panic!("Expected a month request, got {result:?}"),
            local = pending_form(&h, &id) => local,
        };
        let other = json!({"query":"an unrelated report"});
        assert!(crate::capability_gate::harness_call(tool.as_ref(), &other, &ctx).await.is_err());
        assert_eq!(mock.calls("search"), 8);
        let action = if accept { json!({"id":local,"action":"month","month":"2026-04"}) }
            else { json!({"id":local,"action":"decline"}) };
        let path = format!("/apps/{id}");
        assert_eq!(h.send("POST", &format!("{path}/operations"), action).await.status, 200);
        if accept {
            assert!(crate::capability_gate::harness_call(tool.as_ref(), &other, &ctx).await.is_err());
            assert_eq!(mock.calls("search"), 8);
            assert!(waiting.await.unwrap().contains("Plugins"));
        } else {
            assert!(waiting.await.is_err());
            crate::capability_gate::harness_call(tool.as_ref(), &other, &ctx).await.unwrap();
        }
        let page = h.json("GET", &path, Value::Null).await;
        let entries = page["operations"].as_array().unwrap();
        assert_eq!(entries.len(), 8);
        assert!(entries.iter().all(|op| op["state"] == "working"));
        assert_eq!(mock.calls("search"), 9);
    }
}

#[tokio::test]
async fn connector_month_keeps_the_lookup_reserved_until_the_service_returns_a_task() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let mock = start(Options { auth: true, modern: true, ..Default::default() }).await;
    let (id, ctx, tool) = lookup_context(&h, &mock).await;
    let path = format!("/apps/{id}");
    let endpoint = format!("{path}/operations");
    let seed = remote_task("task", "working");
    let mut done = seed.clone();
    done["resultType"] = json!("complete");
    done["status"] = json!("completed");
    done["result"] = json!({"content":[{"type":"text","text":"April report"}]});
    {
        let mut seen = mock.seen.lock().unwrap();
        seen.tasks = true;
        seen.replies.extend([month_form(), seed, done]);
    }
    let _asked = crate::mcp::AskedTurn::begin(&ctx.session_id);
    let args = json!({"query":"summary"});
    let mut original = Box::pin(crate::capability_gate::harness_call(tool.as_ref(), &args, &ctx));
    let local = tokio::select! {
        result = &mut original => panic!("Expected a month request, got {result:?}"),
        id = pending_form(&h, &id) => id,
    };
    let answer = json!({"id":local,"action":"month","month":"2026-04"});
    assert_eq!(h.send("POST", &endpoint, answer.clone()).await.status, 200);
    assert_eq!(h.send("POST", &endpoint, answer).await.status, 409);
    assert_eq!(h.send("POST", &endpoint, json!({"id":local,"action":"decline"})).await.status, 409);
    let duplicate = crate::capability_gate::harness_call(tool.as_ref(), &args, &ctx).await;
    assert_eq!(mock.calls("search"), 1);
    assert!(duplicate.is_err());
    let pending = h.json("GET", &path, Value::Null).await;
    assert_eq!(pending["app"]["needs_month"], false);
    assert_eq!(pending["operations"][0]["id"], local);
    assert_eq!(pending["operations"][0]["state"], "resuming");
    assert!(!pending.to_string().contains("2026-04"));
    assert!(original.await.unwrap().contains("Plugins"));
    let page = h.json("GET", &path, Value::Null).await;
    assert_eq!(page["app"]["operation_count"], 1);
    assert_eq!(page["operations"][0]["state"], "working");
    let poll = json!({"id":page["operations"][0]["id"],"action":"poll"});
    h.app.tools.apps().unwrap().allow_next_poll_for_test(&id);
    assert_eq!(h.send("POST", &endpoint, poll).await.status, 200);
    let final_page = h.json("GET", &path, Value::Null).await;
    assert_eq!(final_page["operations"][0]["message"], "April report");
    assert_eq!(mock.calls("search"), 2);
    let seen = mock.seen.lock().unwrap();
    let calls: Vec<_> = seen.requests.iter().filter(|(method, _, _)| method == "tools/call").collect();
    assert_eq!(calls[1].2["params"]["requestState"], "opaque-private-state");
    assert_eq!(calls[1].2["params"]["inputResponses"]["requested-month"]["content"]["month"], "2026-04");
}

#[tokio::test]
async fn connector_month_releases_an_interrupted_lookup_without_replaying_its_answer() {
    for answered in [false, true] {
        let h = harness(scripted(vec![]), true, |_| {}).await;
        let mock = start(Options { auth: true, modern: true, ..Default::default() }).await;
        let (id, ctx, tool) = lookup_context(&h, &mock).await;
        let path = format!("/apps/{id}");
        let endpoint = format!("{path}/operations");
        mock.seen.lock().unwrap().replies.extend([month_form(), json!({"resultType":"complete","content":[{"type":"text","text":"New lookup"}]})]);
        let _asked = crate::mcp::AskedTurn::begin(&ctx.session_id);
        let args = json!({"query":"report"});
        let mut original = Box::pin(crate::capability_gate::harness_call(tool.as_ref(), &args, &ctx));
        let local = tokio::select! {
            result = &mut original => panic!("Expected a month request, got {result:?}"),
            id = pending_form(&h, &id) => id,
        };
        let answer = json!({"id":local,"action":"month","month":"2026-04"});
        if answered {
            assert_eq!(h.send("POST", &endpoint, answer.clone()).await.status, 200);
        }
        drop(original);
        assert_eq!(h.send("POST", &endpoint, answer).await.status, 409);
        assert_eq!(h.json("GET", &path, Value::Null).await["operations"], json!([]));
        assert_eq!(mock.calls("search"), 1);
        let fresh = crate::capability_gate::harness_call(tool.as_ref(), &args, &ctx).await.unwrap();
        assert_eq!(fresh, "New lookup");
        let seen = mock.seen.lock().unwrap();
        let last = &seen.requests.last().unwrap().2["params"];
        assert!(last.get("requestState").is_none() && last.get("inputResponses").is_none());
    }
}

#[tokio::test]
async fn connector_month_resumes_only_the_matching_lookup_once() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let mock = start(Options { auth:true, modern:true, ..Default::default() }).await;
    let (id, ctx, tool) = lookup_context(&h, &mock).await;
    let endpoint = format!("/apps/{id}/operations");
    mock.seen.lock().unwrap().replies.extend([month_form(), json!({"resultType":"complete","content":[{"type":"text","text":"April report"}]})]);
    let _asked = crate::mcp::AskedTurn::begin(&ctx.session_id);
    let args = json!({"query":"summary"});
    let (output, ()) = tokio::join!(
        crate::capability_gate::harness_call(tool.as_ref(), &args, &ctx),
        async {
            let local = pending_form(&h, &id).await;
            assert!(crate::capability_gate::harness_call(tool.as_ref(), &args, &ctx).await.is_err());
            let answer = |id: &str, text: &str| json!({"id":id,"action":"month","month":text});
            assert_eq!(h.send("POST", &endpoint, answer("another", "2026-04")).await.status, 409);
            for bad in ["2026-13", "2026-00", "2026-4", " 2026-04", "not a month", "9999-02", "2026-04\n"] {
                assert_eq!(h.send("POST", &endpoint, answer(&local, bad)).await.status, 409);
            }
            assert_eq!(mock.calls("search"), 1);
            assert_eq!(h.send("POST", &endpoint, answer(&local, "2026-04")).await.status, 200);
            assert_eq!(h.send("POST", &endpoint, answer(&local, "2026-04")).await.status, 409);
        }
    );
    assert_eq!(output.unwrap(), "April report");
    assert_eq!(find_app(&h.json("GET", "/apps", Value::Null).await, &id)["needs_month"], false);
    assert_eq!(mock.calls("search"), 2);
    let seen = mock.seen.lock().unwrap();
    let calls: Vec<_> = seen.requests.iter().filter(|(m,_,_)| m == "tools/call").map(|(_,_,v)| v).collect();
    assert_ne!(calls[0]["id"], calls[1]["id"]);
    for call in &calls {
        assert_eq!(call["params"]["name"], "search");
        assert_eq!(call["params"]["arguments"], args);
        assert_eq!(call["params"]["_meta"]["io.modelcontextprotocol/clientCapabilities"]["elicitation"], json!({"form":{}}));
    }
    assert_eq!(calls[1]["params"]["requestState"], "opaque-private-state");
    assert_eq!(calls[1]["params"]["inputResponses"], json!({"requested-month":{"action":"accept","content":{"month":"2026-04"}}}));
}

#[tokio::test]
async fn connector_lookup_discards_late_results_after_an_account_change() {
    for mode in ["approved", "lookup", "month"] {
        let asks_month = mode == "month";
        let h = harness(scripted(vec![]), true, |_| {}).await;
        let mock = start(Options { auth: true, modern: true, ..Default::default() }).await;
        let (id, ctx, tool) = lookup_context(&h, &mock).await;
        let pause = Arc::new(tokio::sync::Barrier::new(2));
        {
            let mut seen = mock.seen.lock().unwrap();
            if asks_month {
                seen.replies.push_back(month_form());
            } else {
                seen.pause_call = Some(pause.clone());
            }
            seen.replies.push_back(json!({"resultType":"complete","content":[{"type":"text","text":"previous account"}]}));
        }
        let _asked = (mode != "approved").then(|| crate::mcp::AskedTurn::begin(&ctx.session_id));
        let args = json!({"query":"report"});
        let replace = async {
            if asks_month {
                let local = pending_form(&h, &id).await;
                mock.seen.lock().unwrap().pause_call = Some(pause.clone());
                let answer = json!({"id":local,"action":"month","month":"2026-04"});
                h.json("POST", &format!("/apps/{id}/operations"), answer).await;
            }
            pause.wait().await;
            mock.seen.lock().unwrap().tokens = vec!["new-key".into()];
            h.json("POST", "/apps/connect", json!({"id":id,"key":"new-key"})).await;
            pause.wait().await;
        };
        let (answer, ()) = tokio::time::timeout(std::time::Duration::from_secs(10), async {
            tokio::join!(crate::capability_gate::harness_call(tool.as_ref(), &args, &ctx), replace)
        }).await.unwrap();
        assert!(!answer.unwrap_err().to_string().contains("previous account"));
        assert_eq!(mock.calls("search"), if asks_month { 2 } else { 1 });
        assert_eq!(h.json("GET", &format!("/apps/{id}"), Value::Null).await["operations"], json!([]));
    }
}

#[tokio::test]
async fn connector_month_decline_expiry_and_reconnection_never_retry_the_original_tool() {
    for stop in ["decline", "account", "expired", "never"] {
        let h = harness(scripted(vec![]), true, |_| {}).await;
        let mock = start(Options { auth:true, modern:true, ..Default::default() }).await;
        let (id, ctx, tool) = lookup_context(&h, &mock).await;
        let endpoint = format!("/apps/{id}/operations");
        mock.seen.lock().unwrap().replies.push_back(month_form());
        let _asked = crate::mcp::AskedTurn::begin(&ctx.session_id);
        let args = json!({});
        let (outcome, ()) = tokio::join!(
            crate::capability_gate::harness_call(tool.as_ref(), &args, &ctx),
            async {
                let local = pending_form(&h, &id).await;
                let request = json!({"id":local, "action":"month","month":"2026-04"});
                match stop {
                    "decline" => { h.json("POST", &endpoint, json!({"id":local,"action":"decline"})).await; }
                    "account" => { h.json("POST", "/apps/connect", json!({"id":id,"key":"mock-key"})).await; }
                    "expired" => h.app.tools.apps().unwrap().expire_month_for_test(&id),
                    _ => { h.json("POST", &format!("/apps/{id}/tools"), json!({"tool":"search","setting":"never"})).await; }
                }
                assert_eq!(h.send("POST", &endpoint, request).await.status, 409);
            }
        );
        assert!(outcome.is_err());
        assert_eq!(mock.calls("search"), 1);
    }
}

#[tokio::test]
async fn connector_month_blocks_sensitive_unexpected_or_non_owner_prompts() {
    for case in ["password","field","url","extra","phone","second","unreviewed","ambiguous","legacy"] {
        let h = harness(scripted(vec![]), true, |_| {}).await;
        let mock = start(Options { auth:true, modern:true, ..Default::default() }).await;
        let (id, mut ctx, tool) = lookup_context(&h, &mock).await;
        let mut prompt = month_form();
        let params = &mut prompt["inputRequests"]["requested-month"]["params"];
        match case {
            "password" => params["message"] = json!("Enter your password"),
            "field" => params["requestedSchema"]["properties"]["month"]["description"] = json!("Customer password"),
            "url" => params["mode"] = json!("url"),
            "extra" => params["requestedSchema"]["properties"]["password"] = json!({"type":"string"}),
            "second" => prompt["inputRequests"]["other"] = json!({"method":"roots/list"}),
            "phone" => ctx.from_phone = true,
            "ambiguous" => prompt["taskId"] = json!("another-task"),
            "unreviewed" => { h.app.tools.apps().unwrap().set_lookups(&id,false).unwrap(); }
            _ => prompt["resultType"] = json!("other"),
        }
        mock.seen.lock().unwrap().replies.push_back(prompt);
        let _asked = crate::mcp::AskedTurn::begin(&ctx.session_id);
        let args = json!({});
        let call = crate::capability_gate::harness_call(tool.as_ref(), &args, &ctx);
        assert!(tokio::time::timeout(std::time::Duration::from_secs(4), call).await.unwrap().is_err(), "{case}");
        assert_eq!(h.json("GET", &format!("/apps/{id}"), Value::Null).await["operations"], json!([]));
        assert_eq!(mock.calls("search"), 1);
    }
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

#[tokio::test]
async fn remote_catalog_lists_services_without_connecting_or_granting_access() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let page = h.json("GET", "/apps", Value::Null).await;
    for (id, name, category, url, auth, offers_lookups) in [
        ("basecamp", "Basecamp", "Work", "https://mcp.basecamp.com/mcp", "browser", false),
        ("coda", "Coda", "Work", "https://coda.io/apis/mcp", "browser", false),
        ("smartsheet", "Smartsheet (US)", "Work", "https://mcp.smartsheet.com", "key", true),
        ("craft", "Craft", "Files", "https://mcp.craft.do/my/mcp", "browser", false),
        ("pcloud", "pCloud", "Files", "https://mcp.pcloud.com/mcp", "browser", false),
        ("egnyte", "Egnyte", "Files", "https://mcp-server.egnyte.com/mcp", "browser", false),
        ("lucid", "Lucid (read-only)", "Files", "https://mcp.lucid.app/mcp/readonly", "browser", false),
        ("jotform", "Jotform", "Customers", "https://mcp.jotform.com", "browser", true),
        ("dovetail", "Dovetail", "Customers", "https://dovetail.com/api/mcp", "key", true),
        ("brevo-contacts", "Brevo Contacts", "Customers", "https://mcp.brevo.com/v1/brevo_contacts/mcp", "browser", false),
        ("amplitude", "Amplitude (US)", "Customers", "https://mcp.amplitude.com/mcp", "browser", true),
        ("mixpanel", "Mixpanel (US)", "Customers", "https://mcp.mixpanel.com/mcp", "browser", true),
        ("gitlab", "GitLab", "Building", "https://gitlab.com/api/v4/mcp", "browser", true),
        ("twilio-docs", "Twilio Docs", "Developer docs", "https://mcp.twilio.com/docs", "open", false),
        ("digitalocean-docs", "DigitalOcean Docs", "Developer docs", "https://docs.mcp.digitalocean.com/mcp", "open", false),
        ("amplitude-docs", "Amplitude Docs", "Developer docs", "https://amplitude.com/docs/api/mcp", "open", false),
        ("astro-docs", "Astro Docs", "Developer docs", "https://mcp.docs.astro.build/mcp", "open", false),
        ("svelte-docs", "Svelte Docs", "Developer docs", "https://mcp.svelte.dev/mcp", "open", false),
    ] {
        let item = find_app(&page, id);
        assert_eq!(item["name"], name, "{id}");
        assert_eq!(item["category"], category, "{id}");
        assert_eq!(item["url"], url, "{id}");
        assert_eq!(item["sign_in"], auth, "{id}");
        let key_url = match id {
            "smartsheet" => "https://help.smartsheet.com/articles/2482389-generate-API-key",
            "dovetail" => "https://developers.dovetail.com/docs/authorization",
            _ => "",
        };
        assert_eq!(item["key_url"], key_url, "{id}");
        assert_eq!(item["state"], "not_added", "{id}");
        assert_eq!(item["lookups_offered"], offers_lookups, "{id}");
        assert_eq!(item["lookups"], false, "{id}");
        assert_eq!(item["tool_count"], 0, "{id}");
        assert_eq!(crate::connect::catalog::for_url(url).unwrap().id, id);
        assert_eq!(crate::connect::catalog::named_like(name).unwrap().id, id);
    }
    assert!(h.app.tools.apps().unwrap().list().unwrap().is_empty());
}

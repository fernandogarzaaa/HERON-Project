use super::*;
use crate::bot_channel::tests::pair_owner;
use axum::{extract::Query, routing::{get, post}, Json, Router};
use std::collections::HashMap;
use std::sync::{Arc, Mutex};

const REPLY: &str = "https://demo.slack.com/archives/C1/p1721111111222333?thread_ts=1721111000.111222&cid=C1";

#[test]
fn slack_task_links_cannot_change_the_destination_or_use_the_parent_as_the_reply() {
    let selected = Selection::parse(REPLY).unwrap();
    assert_eq!(selected.message_ts, "1721111111.222333");
    assert_eq!(selected.thread.as_deref(), Some("1721111000.111222"));
    assert_eq!(selected.url(), REPLY);
    for invalid in [
        REPLY.replace("https:", "http:"),
        REPLY.replace("demo.slack.com", "demo.slack.com.evil.test"),
        REPLY.replace("demo.", "user@demo."),
        REPLY.replace("demo.", "a.b."),
        REPLY.replace("com/", "com:8443/"),
        REPLY.replace("cid=C1", "cid=C2"),
        REPLY.replace("/C1/", "/%2e%2e/C1/"),
        REPLY.replace("p172", "p17"),
        format!("{REPLY}&thread_ts=1721111000.111222"),
        format!("{REPLY}#fragment"),
        format!("{REPLY}&redirect=other"),
    ] {
        assert!(Selection::parse(&invalid).is_none(), "{invalid}");
    }
}

#[tokio::test]
async fn slack_task_resolves_the_selected_reply_on_demand_and_rechecks_access() {
    let store = Store::in_memory().unwrap();
    bot_channel::turn_on(&store, Some(Surface::Slack)).unwrap();
    pair_owner(&store, Surface::Slack, "U1");
    let access = Access::current(&store).unwrap();
    let selected = Selection::parse(REPLY).unwrap();
    let queries = Arc::new(Mutex::new(Vec::new()));
    let requests = queries.clone();
    let responses = Arc::new(Mutex::new(json!({"ok":true, "channel":"C1", "permalink":REPLY})));
    let replies = responses.clone();
    let router = Router::new()
        .route("/auth.test", post(|| async { Json(json!({"ok":true, "url":"https://demo.slack.com/", "team_id":"T1", "user_id":"U2", "bot_id":"B1"})) }))
        .route("/chat.getPermalink", get(move |Query(q): Query<HashMap<String, String>>| {
            requests.lock().unwrap().push(q);
            let answer = replies.lock().unwrap().clone();
            async move { Json(answer) }
        }));
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let base = format!("http://{}", listener.local_addr().unwrap());
    let server = tokio::spawn(async move { axum::serve(listener, router).await.unwrap() });
    let slack = Slack { client: reqwest::Client::builder().no_proxy().build().unwrap(), base, bot_token: String::from("fixture") };

    let foreign = Selection::parse(&REPLY.replace("demo.", "another.")).unwrap();
    assert!(access.lookup(&store, &slack, &foreign, None).await.is_err());
    assert!(queries.lock().unwrap().is_empty());
    let link = access.lookup(&store, &slack, &selected, None).await.unwrap();
    let id = store.add_slack_task("Review proposal", &serde_json::to_string(&link).unwrap()).unwrap();
    let listed = store.list_tasks(None).unwrap();
    assert_eq!(listed.len(), 1);
    assert!(listed[0].slack_source && listed[0].outside);
    assert!(listed[0].notes.is_empty());
    let sent = serde_json::to_string(&listed).unwrap();
    assert!(!sent.contains("slack.com") && !sent.contains("172111") && !sent.contains("C1"));
    let saved: Link = serde_json::from_str(&store.slack_task_source(id).unwrap().unwrap()).unwrap();
    let reopened = access.lookup(&store, &slack, &selected, Some(&saved)).await.unwrap();
    assert_eq!(reopened.permalink, REPLY);
    let expected = HashMap::from([("channel".to_string(), "C1".to_string()), ("message_ts".to_string(), "1721111111.222333".to_string())]);
    assert_eq!(*queries.lock().unwrap(), [expected.clone(), expected]);
    for response in [
        json!({"ok":false, "error":"message_not_found"}),
        json!({"ok":false, "error":"token_revoked"}),
        json!({"ok":true, "channel":"C1", "permalink":REPLY.replace("demo.", "elsewhere.")}),
        json!({"ok":true, "channel":"C1", "permalink":REPLY.replace("1721111111222333", "1721111000111222")}),
        json!({"ok":true, "channel":"C1", "permalink":REPLY.replace("111222&", "000000&")}),
    ] {
        *responses.lock().unwrap() = response;
        assert!(access.lookup(&store, &slack, &selected, Some(&saved)).await.is_err());
    }
    *responses.lock().unwrap() = json!({"ok":true, "channel":"C1", "permalink":REPLY});
    let count = queries.lock().unwrap().len();
    bot_channel::bump_generation(&store, Surface::Slack).unwrap();
    assert!(access.lookup(&store, &slack, &selected, Some(&saved)).await.is_err());
    let access = Access::current(&store).unwrap();
    bot_channel::turn_off(&store, Some(Surface::Slack)).unwrap();
    assert!(access.lookup(&store, &slack, &selected, Some(&saved)).await.is_err());
    assert_eq!(queries.lock().unwrap().len(), count);
    assert!(Access::current(&store).is_err());
    store.delete_task(id).unwrap();
    assert!(store.slack_task_source(id).unwrap().is_none());
    server.abort();
}

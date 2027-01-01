use super::*;

#[tokio::test]
async fn slack_task_routes_require_an_existing_connection_and_the_native_owner() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    let create = json!({"title": "Private task", "permalink": "https://demo.slack.com/archives/C1/p1721111111222333"});
    let refused = h.send("POST", "/tasks/slack", create.clone()).await;
    assert_eq!(refused.status, 400);
    let message = refused.text().await;
    assert!(message.contains("unavailable"));
    assert!(!message.contains("Private") && !message.contains("slack.com"));
    assert!(h.app.store.list_tasks(None).unwrap().is_empty());
    let plain = h.app.store.add_task("No link", "", 2, None).unwrap();
    let path = format!("/tasks/{plain}/slack");
    assert_eq!(h.send("POST", &path, json!({})).await.status, 404);
    for (route, data) in [("/tasks/slack", create), (path.as_str(), json!({}))] {
        assert_eq!(h.send_with_token("POST", route, data.clone(), None).await.status, 401);
        let denied = h.request("POST", &format!("/api{route}"), data, "x-heron-token: test-token\r\nSec-Fetch-Site: same-origin\r\n").await;
        assert_eq!(denied.status, 403);
        assert!(!super::super::auth::another_device_may_call(&axum::http::Method::POST, route));
    }
    assert_eq!(h.app.store.list_tasks(None).unwrap().len(), 1);
}

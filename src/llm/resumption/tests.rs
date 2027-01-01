use super::*;

fn first() -> Request {
    let mut cfg = Config::default();
    cfg.llm.base_url = "https://api.anthropic.com".into();
    cfg.llm.provider = "anthropic".into();
    cfg.llm.model = "claude-opus-5-6".into();
    cfg.llm.max_tokens = 2048;
    Request::new(&cfg, &ChatRequest { messages: vec![Message::user("Write a story")], ..Default::default() }, "fixture").unwrap()
}

fn response(blocks: Value, partial: &str, token: &str) -> Value {
    let reason = if token.is_empty() { "end_turn" } else { "max_tokens" };
    let mut result = json!({
        "type":"message", "role":"assistant", "model":"claude-opus-5-6", "content":blocks,
        "stop_reason":reason,"usage":{"input_tokens":42,"output_tokens":13,"cache_creation_input_tokens":2,"cache_read_input_tokens":5}
    });
    if !token.is_empty() {
        result["stop_details"] = json!({"type":reason,"resumption":{"type":"available","token":token}});
    }
    if !partial.is_empty() {
        result["incomplete_content"] = json!([{"type":"incomplete_text","text":partial}]);
    }
    result
}

#[test]
fn resume_sends_only_completed_blocks_and_replaces_replayed_text_once() {
    let blocks = json!([{"type":"thinking","signature":"opaque","thinking":""},{"type":"text","text":"First.\n\n"}]);
    let req = first();
    assert_eq!(req.body["resumption"], json!({"type":"enabled"}));
    assert!(req.body.get("tools").is_none());
    let (reply, paused) = req.finish(&response(blocks.clone(), "Second", "hidden")).unwrap();
    assert_eq!(reply.message.text(), "First.\n\nSecond");
    assert_eq!(reply.usage.prompt_tokens, 49);
    assert!(!serde_json::to_string(&reply.message).unwrap().contains("hidden"));
    let paused = paused.unwrap();
    assert_eq!(paused.body["messages"].as_array().unwrap().len(), 2);
    assert_eq!(paused.body["messages"][1], json!({"role":"assistant","content":blocks}));
    assert_eq!(paused.body["resumption"], json!({"type":"enabled","token":"hidden"}));
    let (reply, next) = paused.finish(&response(json!([{"type":"text","text":"Second.\n\n"}]), "Thi", "other")).unwrap();
    assert_eq!(reply.message.text(), "First.\n\nSecond.\n\nThi");
    let next = next.unwrap();
    assert_eq!(next.body["messages"].as_array().unwrap().len(), 2);
    assert_eq!(next.body["messages"][1]["content"].as_array().unwrap().len(), 3);
    assert_eq!(next.body["resumption"]["token"], "other");
    let (reply, next) = next.finish(&response(json!([{"type":"text","text":"Third."}]), "", "")).unwrap();
    assert_eq!(reply.message.text(), "First.\n\nSecond.\n\nThird.");
    assert!(next.is_none());
}

#[test]
fn no_complete_blocks_means_no_assistant_prefill_and_no_replay_guessing() {
    let (_, next) = first().finish(&response(json!([]), "Once", "private")).unwrap();
    let next = next.unwrap();
    assert_eq!(next.body["messages"].as_array().unwrap().len(), 1);
    assert!(next.finish(&response(json!([{"type":"text","text":"Instead"}]), "", "")).is_err());
}

#[test]
fn tools_refusals_different_models_and_unavailable_tokens_cannot_resume() {
    let mut normal = response(json!([{"type":"text","text":"Partial"}]), "", "unused");
    let mut wrong = normal.clone();
    wrong["model"] = json!("other");
    let mut refused = normal.clone();
    refused["stop_reason"] = json!("refusal");
    let mut tool = normal.clone();
    tool["content"] = json!([{"type":"tool_use","name":"write_file"}]);
    let mut unfinished_tool = normal.clone();
    unfinished_tool["incomplete_content"] = json!([{"type":"incomplete_tool_use"}]);
    for invalid in [wrong, refused, tool, unfinished_tool] {
        assert!(first().finish(&invalid).is_err());
    }
    normal["stop_details"]["resumption"]["type"] = json!("unavailable");
    assert!(first().finish(&normal).unwrap().1.is_none());
}

#[test]
fn a_paid_text_response_needs_input_and_output_counts() {
    let mut raw = response(json!([{"type":"text","text":"Answer"}]), "", "");
    for invalid in [
        json!({"input_tokens":0,"output_tokens":5}),
        json!({"input_tokens":10,"output_tokens":0}),
    ] {
        raw["usage"] = invalid;
        assert!(usage(&raw).is_err());
    }
    raw["usage"] = json!({"input_tokens":0,"cache_read_input_tokens":16,"output_tokens":5});
    assert_eq!(usage(&raw).unwrap().prompt_tokens, 16);
}

#[tokio::test]
async fn only_a_request_that_surely_cost_nothing_says_so() {
    use axum::http::StatusCode;
    let client = reqwest::Client::builder().no_proxy().timeout(Duration::from_secs(1)).build().unwrap();
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let at = format!("http://{}", listener.local_addr().unwrap());
    let router = axum::Router::new()
        .route("/slow", axum::routing::post(|| async { tokio::time::sleep(Duration::from_secs(5)).await }))
        .route("/{code}", axum::routing::post(|axum::extract::Path(code): axum::extract::Path<u16>| async move {
            (StatusCode::from_u16(code).unwrap(), "no json")
        }));
    let server = tokio::spawn(async move { axum::serve(listener, router).await });
    let free = |path: &str| {
        let request = client.post(format!("{at}/{path}")).build().unwrap();
        let client = &client;
        async move { send(client, request).await.unwrap_err().is::<NotCharged>() }
    };
    for code in ["400", "401", "403", "404", "429"] {
        assert!(free(code).await, "{code}");
    }
    for unknown in ["200", "302", "408", "409", "500", "529", "slow"] {
        assert!(!free(unknown).await, "{unknown}");
    }
    server.abort();
    let _ = server.await;
    // Windows takes two seconds to say that nobody listens.
    let client = reqwest::Client::builder().no_proxy().timeout(Duration::from_secs(30)).build().unwrap();
    let request = client.post(format!("{at}/200")).build().unwrap();
    assert!(send(&client, request).await.unwrap_err().is::<NotCharged>(), "no connection");
}

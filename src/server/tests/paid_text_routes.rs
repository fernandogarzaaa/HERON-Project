use super::*;

#[tokio::test]
async fn owner_only_text_routes_fail_closed_without_a_prior_review() {
    let h = harness(Arc::new(ScriptedLlm::new(vec![])), true, |cfg| {
        cfg.llm.provider = "http".into();
        cfg.llm.base_url = "demo".into();
    }).await;
    let doc = json!({"text":"Synthetic report","reviewed":true,"nonurgent":true,"strict_retention":false});
    let submit = json!({"document":doc,"check":"unknown","window":"8h","storage_ok":true});
    for (method, path, body) in [
        ("GET","/chat/text",Value::Null),
        ("POST","/chat/text",json!({"check":"unknown"})),
        ("POST","/chat/text/quote",json!({"model":"fixture","message":"Draft"})),
        ("GET","/document-reviews",Value::Null),
        ("POST","/document-reviews",submit.clone()),
        ("POST","/document-reviews/quote",doc.clone()),
        ("POST","/document-reviews/unknown/refresh",Value::Null),
    ] {
        let reply = h.request(method,&format!("/api{path}"),body,
            "x-heron-token: test-token\r\nOrigin: http://127.0.0.1:8080\r\n").await;
        assert_eq!(reply.status,403,"{method} {path}");
    }
    assert_eq!(h.json("GET","/chat/text",Value::Null).await,json!({"model":null,"offer":null}));
    assert_eq!(h.json("GET","/document-reviews",Value::Null).await,json!({"reviews":[]}));
    let prices = h.json("POST","/document-reviews/quote",doc).await;
    assert_eq!(prices["choices"],json!([]));
    assert!(prices["reason"].is_string());
    assert_eq!(h.send("POST","/chat/text",json!({"check":"unknown"})).await.status,400);
    assert_eq!(h.send("POST","/document-reviews",submit).await.status,400);
    assert_eq!(h.app.store.spent("",None).unwrap(),0.0);
    assert!(h.app.store.kv_with_prefix("document_review:").unwrap().is_empty());
}

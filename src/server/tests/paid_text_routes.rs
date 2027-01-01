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
        ("POST","/document-reviews/unknown/discard",json!({"charged":false})),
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

#[tokio::test]
async fn the_owner_ends_a_rehearsal_cost_that_was_never_confirmed() {
    let h = harness(Arc::new(ScriptedLlm::new(vec![])), true, |_| {}).await;
    let store = &h.app.store;
    let hold = |ago: i64| {
        let (now, at) = (chrono::Local::now(), crate::util::now_ts() - ago);
        let day = crate::usage::day_key((now - chrono::Duration::seconds(ago)).date_naive());
        store.with_conn(|db| {
            db.execute("INSERT INTO spending(day,bot,micros,unpriced) VALUES (?1,'heron',30000,1)
                ON CONFLICT(day,bot) DO UPDATE SET micros=micros+30000,unpriced=unpriced+1", [&day])?;
            db.execute("INSERT INTO spend_events(bot_id,provider,model,input_tokens,output_tokens,estimated_cost_usd,status,ts)
                VALUES ('heron','api.openai.com','voice',0,0,0.03,'unpriced',?1)", [at])?;
            Ok(())
        }).unwrap();
        at
    };
    hold(0);
    assert_eq!(h.json("GET", "/spend/unconfirmed", Value::Null).await, json!({"requests":[]}), "it may still be running");
    for (ago, charged, left) in [(1000, false, (0.03, 1)), (2000, true, (0.06, 1))] {
        let at = hold(ago);
        let open = h.json("GET", "/spend/unconfirmed", Value::Null).await;
        let row = &open["requests"][0];
        assert_eq!((row["at"].as_i64(), row["estimate_usd"].as_f64(), open["requests"].as_array().unwrap().len()), (Some(at), Some(0.03), 1));
        let path = format!("/spend/unconfirmed/{}", row["id"]);
        let answer = json!({"at":at,"charged":charged});
        assert_eq!(h.request("POST", &format!("/api{path}"), answer.clone(), "x-heron-token: test-token\r\nOrigin: http://127.0.0.1:8080\r\n").await.status, 403);
        assert_eq!(h.send("POST", &path, json!({"at":at + 1,"charged":charged})).await.status, 400);
        assert_eq!(h.send("POST", &path, answer.clone()).await.status, 200);
        assert_eq!(h.send("POST", &path, answer).await.status, 400);
        assert_eq!(store.spending_total("").unwrap(), left);
    }
}

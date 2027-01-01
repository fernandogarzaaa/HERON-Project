use super::*;

fn summary<'a>(status: &'a Value, id: &str) -> &'a Value {
    status["sources"]
        .as_array()
        .unwrap()
        .iter()
        .find(|source| source["id"] == id)
        .unwrap()
}

#[tokio::test]
async fn mac_library_requires_confirmed_account_evidence_even_when_remote_rows_exist() {
    let (h, fake) = oauth_harness().await;
    mac(&h);
    let personal = add_google_account(&h, "personal", "read-a", None);
    let work = add_google_account(&h, "work", "read-b", None);
    let old = add_account(&h, Provider::Microsoft, "app", "retired", "read-c", None);
    sign_out(&h, &old);
    for (account, label) in [(&personal, "Personal"), (&work, "Work"), (&old, "Expired")] {
        for source in [account.mail_source(), account.calendar_source()] {
            h.app.store.upsert_knowledge(&source, "one", label, "Hazelnut", 25).unwrap();
        }
    }

    let cold = finish(&h, "enable").await;
    for id in ["email", "calendar"] {
        assert_eq!(summary(&cold, id)["status"], "unavailable");
        assert_eq!(summary(&cold, id)["count"], 0);
        assert!(find(&h, "Hazelnut", id).await.is_empty());
    }

    h.json("GET", "/sources", Value::Null).await;
    let warm = status(&h).await;
    for id in ["email", "calendar"] {
        assert_eq!(summary(&warm, id)["status"], "partial");
        assert_eq!(summary(&warm, id)["count"], 2);
        let mut titles = find(&h, "Hazelnut", id)
            .await
            .into_iter()
            .map(|item| item["title"].as_str().unwrap().to_owned())
            .collect::<Vec<_>>();
        titles.sort();
        assert_eq!(titles, ["Personal", "Work"]);
    }
    assert_eq!(fake.token_request_count(), 0);
    assert!(!warm.to_string().contains(&work.id));

    sign_out(&h, &work);
    h.json("GET", "/oauth", Value::Null).await;
    for id in ["email", "calendar"] {
        let visible = find(&h, "Hazelnut", id).await;
        assert_eq!(visible.len(), 1);
        assert_eq!(visible[0]["title"], "Personal");
    }
    h.json("DELETE", &format!("/oauth/google/accounts/{}", personal.id), Value::Null)
        .await;
    h.app
        .store
        .upsert_knowledge(&personal.mail_source(), "stale", "Old cache", "Hazelnut", 45)
        .unwrap();
    assert!(find(&h, "Hazelnut", "email").await.is_empty());
    assert_eq!(summary(&status(&h).await, "email")["count"], 0);
}

#[tokio::test]
async fn mac_library_manual_refresh_publishes_only_the_verified_account() {
    let (h, fake) = oauth_harness().await;
    mac(&h);
    let account = add_google_account(&h, "studio", "read-a", None);
    let other = add_google_account(&h, "different", "read-b", None);
    h.app
        .store
        .upsert_knowledge(&other.mail_source(), "unconfirmed", "Other", "Hazelnut", 1)
        .unwrap();
    finish(&h, "enable").await;
    fake.token("read-a", 200, json!({"access_token":"access-a"}));
    fake.api("access-a", crate::oauth::mail_sync::GMAIL_PROFILE, json!({"historyId":"100"}));
    fake.api("access-a", crate::oauth::GMAIL_MESSAGES, json!({"messages":[{"id":"m1"}]}));
    fake.api(
        "access-a",
        &format!("{}/m1", crate::oauth::GMAIL_MESSAGES),
        json!({"payload":{"headers":[{"name":"Subject","value":"Hazelnut invoice"}]}, "snippet":"Test","internalDate":"1000000"}),
    );
    fake.api(
        "access-a",
        crate::oauth::GOOGLE_EVENTS,
        json!({"items":[
            {"id":"event","summary":"Hazelnut review","start":{"dateTime":"2030-01-01T10:00:00Z"}}
        ]}),
    );
    h.json("POST", &format!("/oauth/google/accounts/{}/sync", account.id), json!({}))
        .await;
    let mail = find(&h, "Hazelnut", "email").await;
    assert_eq!(mail.len(), 1);
    assert_eq!(mail[0]["title"], "Hazelnut invoice");
    assert_eq!(find(&h, "Hazelnut", "calendar").await[0]["title"], "Hazelnut review");
    assert_eq!(fake.token_request_count(), 1);
}

#[tokio::test]
async fn mac_library_stops_showing_both_sources_as_soon_as_a_grant_expires() {
    let (h, fake) = oauth_harness().await;
    mac(&h);
    let account = add_google_account(&h, "studio", "expired", None);
    for source in [account.mail_source(), account.calendar_source()] {
        h.app.store.upsert_knowledge(&source, "one", "Verified", "Hazelnut", 25).unwrap();
    }
    h.json("GET", "/oauth", Value::Null).await;
    finish(&h, "enable").await;
    assert_eq!(find(&h, "Hazelnut", "all").await.len(), 2);
    fake.token("expired", 400, json!({"error": "invalid_grant"}));
    assert_ne!(
        h.send("POST", &format!("/oauth/google/accounts/{}/sync", account.id), json!({}))
            .await
            .status,
        200
    );
    assert_eq!(fake.token_request_count(), 1);
    assert!(find(&h, "Hazelnut", "all").await.is_empty());
    let expired = status(&h).await;
    for id in ["email", "calendar"] {
        assert_eq!(summary(&expired, id)["status"], "unavailable");
        assert_eq!(summary(&expired, id)["count"], 0);
    }
}

#[tokio::test]
async fn mac_library_withholds_old_evidence_if_the_authorized_account_check_fails() {
    let (h, _) = oauth_harness().await;
    mac(&h);
    let account = add_google_account(&h, "studio", "read-a", None);
    h.json("GET", "/oauth", Value::Null).await;
    let ready = finish(&h, "enable").await;
    assert_eq!(summary(&ready, "email")["status"], "ready");
    assert_eq!(summary(&ready, "email")["count"], 0);
    h.app
        .store
        .upsert_knowledge(&account.mail_source(), "record", "Verified", "Walnut", 35)
        .unwrap();
    assert_eq!(find(&h, "Walnut", "email").await.len(), 1);
    h.app.cfg().fail_next_on(crate::config::VaultOp::Read, &account.record_key());
    assert_eq!(h.send("GET", "/oauth", Value::Null).await.status, 503);
    assert!(find(&h, "Walnut", "email").await.is_empty());
    h.json("GET", "/oauth", Value::Null).await;
    assert_eq!(find(&h, "Walnut", "email").await.len(), 1);
}

#[tokio::test]
async fn mac_library_treats_unverified_link_and_imap_rows_as_unavailable() {
    let h = harness(scripted(vec![]), true, |cfg| {
        cfg.sources.calendars.push("https://calendar.example/studio.ics".into());
        cfg.sources.email = Some(crate::config::EmailConfig {
            host: "inbox.example".into(),
            username: "studio".into(),
            ..Default::default()
        });
    })
    .await;
    mac(&h);
    for source in ["email", "calendar"] {
        h.app.store.upsert_knowledge(source, "stale", "Old account", "Orchard", 4).unwrap();
    }
    let pending = finish(&h, "enable").await;
    for id in ["email", "calendar"] {
        assert_eq!(summary(&pending, id)["count"], 0);
        assert_eq!(summary(&pending, id)["status"], "unavailable");
        assert!(find(&h, "Orchard", id).await.is_empty());
    }
    assert!(!pending.to_string().contains("inbox.example"));
    assert!(!pending.to_string().contains("calendar.example"));
}

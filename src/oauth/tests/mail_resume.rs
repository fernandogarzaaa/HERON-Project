use super::*;
use crate::oauth::mail_sync::{pending, GMAIL_HISTORY, GMAIL_PROFILE, GRAPH_INBOX};

fn google_setup() -> (Arc<FakeProvider>, ProviderHttp) {
    let fake = FakeProvider::new();
    script(&fake, "refresh", "access", None, "Initial");
    let http = ProviderHttp::Fake(fake.clone());
    (fake, http)
}

#[tokio::test]
async fn mail_resume_gmail_paginates_before_one_bounded_snapshot_then_skips_the_unchanged_inbox() {
    let t = test_app().await;
    let a = sign_in(&t.app, SUB_A, "refresh", None, None).unwrap().account;
    let (fake, http) = google_setup();
    let sync = || sync_with(&t.app, &http, &a);
    assert_eq!(sync().await.unwrap(), (1, 1));
    fake.pages("access", GMAIL_HISTORY, vec![
        (200, json!({"history": [{"id":"101"}], "nextPageToken":"continue", "historyId":"120"})),
        (200, json!({"history": [{"id":"104"}, {"id":"120"}], "historyId":"120"})),
        (200, json!({"historyId":"120"})),
    ]);
    let mut messages = Vec::new();
    for n in 0..31 {
        let id = format!("m{n}");
        messages.push(json!({"id": id}));
        fake.api("access", &format!("{GMAIL_MESSAGES}/{id}"), json!({"id":id, "internalDate":"1200000", "payload":{"headers":[{"name":"Subject","value":format!("Letter {n}")}]}}));
    }
    fake.api("access", GMAIL_MESSAGES, json!({"messages":messages}));
    assert_eq!(sync().await.unwrap(), (25, 1));
    let source = a.mail_source();
    let (_, progress) = mail_sync::progress(&t.app.store, &a).unwrap();
    assert!(progress.contains("3 change records across 2 pages"));
    assert!(progress.contains("25 recent inbox previews"));
    let items = t.app.store.knowledge_of(&source, true, 100).unwrap();
    assert_eq!(items.len(), 25);
    assert_eq!(fake.requests_for(&format!("{GMAIL_MESSAGES}/m0")).len(), 1);
    assert!(fake.requests_for(&format!("{GMAIL_MESSAGES}/m25")).is_empty());
    t.app.store.mark_digested(&items.iter().map(|item| item.id).collect::<Vec<_>>());
    assert_eq!(sync().await.unwrap(), (25, 1));
    assert!(t.app.store.knowledge_of(&source, true, 100).unwrap().is_empty());
    assert_eq!(fake.requests_for(GMAIL_MESSAGES).len(), 2);
    let calls = fake.requests_for(GMAIL_HISTORY);
    assert_eq!(calls[0]["startHistoryId"], "100");
    assert_eq!(calls[1]["startHistoryId"], "100");
    assert_eq!(calls[1]["pageToken"], "continue");
    assert_eq!(calls[2]["startHistoryId"], "120");
    assert!(pending(&t.app.store).is_empty());
}

#[tokio::test]
async fn mail_resume_busy_sparse_inbox_withholds_partial_mail_until_the_latest_pages_agree() {
    let t = test_app().await;
    let a = sign_in(&t.app, SUB_A, "refresh", None, None).unwrap().account;
    let (fake, http) = google_setup();
    let sync = || sync_with(&t.app, &http, &a);
    assert_eq!(sync().await.unwrap(), (1, 1));
    for generation in 101..=103 {
        let marker = generation.to_string();
        fake.api("access", GMAIL_HISTORY, json!({"history":[{"id":marker}],"historyId":marker}));
        let pages = (1..=mail_sync::PAGE_BUDGET).map(|n| {
            let ids = if n == 1 { json!([{"id":format!("m{generation}")}]) } else { json!([]) };
            (200, json!({"messages":ids,"nextPageToken":format!("r{generation}p{n}")}))
        }).collect();
        fake.pages("access", GMAIL_MESSAGES, pages);
        let before = fake.requests_for(GMAIL_MESSAGES).len();
        assert_eq!(sync().await.unwrap(), (1, 1));
        let requests = fake.requests_for(GMAIL_MESSAGES);
        assert_eq!(requests.len() - before, mail_sync::PAGE_BUDGET);
        assert!(!requests[before].contains_key("pageToken"));
        assert_eq!(titles(&t.app, &a.mail_source()), ["Initial"]);
        assert_eq!(pending(&t.app.store).len(), 1);
    }
    fake.api("access", GMAIL_HISTORY, json!({"historyId":"103"}));
    fake.api("access", GMAIL_MESSAGES, json!({"messages":[]}));
    fake.api("access", &format!("{GMAIL_MESSAGES}/m103"), json!({
        "id":"m103","internalDate":"1200000","payload":{"headers":[{"name":"Subject","value":"Current"}]}
    }));
    assert_eq!(sync().await.unwrap(), (1, 1));
    assert_eq!(titles(&t.app, &a.mail_source()), ["Current"]);
    assert!(pending(&t.app.store).is_empty());
    assert!(fake.requests_for(&format!("{GMAIL_MESSAGES}/m101")).is_empty());
    assert!(fake.requests_for(&format!("{GMAIL_MESSAGES}/m102")).is_empty());
    assert_eq!(fake.requests_for(GMAIL_MESSAGES).last().unwrap()["pageToken"], format!("r103p{}", mail_sync::PAGE_BUDGET));
}

#[tokio::test]
async fn mail_resume_sparse_google_drops_an_archived_preview_before_marking_mail_current() {
    let t = test_app().await;
    let a = sign_in(&t.app, SUB_A, "refresh", None, None).unwrap().account;
    let (fake, http) = google_setup();
    let sync = || sync_with(&t.app, &http, &a);
    assert_eq!(sync().await.unwrap(), (1, 1));
    fake.api("access", GMAIL_HISTORY, json!({"history":[{"id":"101"}],"historyId":"101"}));
    let mut pages = Vec::new();
    for n in 1..=mail_sync::PAGE_BUDGET {
        let messages = if n == 1 { json!([{"id":"mInitial"}]) } else { json!([]) };
        pages.push((200, json!({"messages":messages,"nextPageToken":format!("old{n}")})));
    }
    fake.pages("access", GMAIL_MESSAGES, pages);
    assert_eq!(sync().await.unwrap(), (1, 1));
    assert_eq!(pending(&t.app.store).len(), 1);
    fake.api("access", GMAIL_HISTORY, json!({"history":[{"id":"102"}],"historyId":"102"}));
    fake.api("access", GMAIL_MESSAGES, json!({"messages":[]}));
    assert_eq!(sync().await.unwrap(), (0, 1));
    assert!(titles(&t.app, &a.mail_source()).is_empty());
    assert!(pending(&t.app.store).is_empty());
    assert!(!fake.requests_for(GMAIL_MESSAGES).last().unwrap().contains_key("pageToken"));
    assert_eq!(fake.requests_for(GMAIL_HISTORY).last().unwrap()["startHistoryId"], "101");
}

#[tokio::test]
async fn mail_resume_sparse_graph_drops_a_removed_preview_before_marking_mail_current() {
    let t = test_app().await;
    let a = install(&t.app.cfg(), M, "cid", &ms_token("ms-refresh", "user8"), None).unwrap().account;
    let (fake, http) = graph_setup();
    let sync = || sync_with(&t.app, &http, &a);
    let inbox = format!("{GRAPH_INBOX}/messages");
    let first = format!("{GRAPH_DELTA}?$deltatoken=first");
    let second = format!("{GRAPH_DELTA}?$deltatoken=second");
    fake.api("ms-access", GRAPH_DELTA, json!({"value":[],"@odata.deltaLink":first}));
    assert_eq!(sync().await.unwrap(), (1, 0));
    fake.api("ms-access", &first, json!({"value":[{"id":"two"}],"@odata.deltaLink":second}));
    let page = |n| format!("{inbox}?$top=25&$select=id,subject,from,receivedDateTime,bodyPreview&$orderby=receivedDateTime%20desc&$skip={n}");
    for n in 0..mail_sync::PAGE_BUDGET {
        let url = if n == 0 { inbox.clone() } else { page(n) };
        let items = if n == 0 {
            json!([{"id":"two","subject":"Deleted before resume","receivedDateTime":"2026-01-01T03:00:00Z"}])
        } else { json!([]) };
        fake.api("ms-access", &url, json!({"value":items,"@odata.nextLink":page(n + 1)}));
    }
    assert_eq!(sync().await.unwrap(), (1, 0));
    assert_eq!(titles(&t.app, &a.mail_source()), ["Only once"]);
    assert_eq!(pending(&t.app.store).len(), 1);
    let last = page(mail_sync::PAGE_BUDGET);
    fake.api("ms-access", &last, json!({"value":[]}));
    fake.api("ms-access", &second, json!({
        "value":[{"id":"two","@removed":{"reason":"deleted"}}],
        "@odata.deltaLink":format!("{GRAPH_DELTA}?$deltatoken=third")
    }));
    fake.api("ms-access", &inbox, json!({"value":[]}));
    assert_eq!(sync().await.unwrap(), (0, 0));
    assert!(titles(&t.app, &a.mail_source()).is_empty());
    assert!(pending(&t.app.store).is_empty());
    assert!(fake.requests_for(&last).is_empty());
    assert_eq!(fake.requests_for(&second).len(), 1);
}

#[tokio::test]
async fn mail_resume_sparse_google_inbox_waits_for_page_nine_before_showing_new_mail() {
    let t = test_app().await;
    let a = sign_in(&t.app, SUB_A, "refresh", None, None).unwrap().account;
    let (fake, http) = google_setup();
    let sync = || sync_with(&t.app, &http, &a);
    sync().await.unwrap();
    fake.api("access", GMAIL_HISTORY, json!({"history":[{"id":"101"}],"historyId":"101"}));
    let detail = format!("{GMAIL_MESSAGES}/new");
    fake.api("access", &detail, json!({
        "id":"new","internalDate":"1200000","payload":{"headers":[{"name":"Subject","value":"New"}]}
    }));
    let mut pages = Vec::new();
    for n in 1..=mail_sync::PAGE_BUDGET {
        let messages = if n == 1 { json!([{"id":"new"}]) } else { json!([]) };
        pages.push((200, json!({"messages":messages,"nextPageToken":format!("resume{n}")})));
    }
    pages.push((200, json!({"messages":[{"id":"mInitial"}]})));
    fake.pages("access", GMAIL_MESSAGES, pages);
    assert_eq!(sync().await.unwrap(), (1, 1));
    assert_eq!(titles(&t.app, &a.mail_source()), ["Initial"]);
    assert!(fake.requests_for(&detail).is_empty());
    assert_eq!(pending(&t.app.store).len(), 1);
    assert_eq!(fake.requests_for(GMAIL_MESSAGES).len(), 1 + mail_sync::PAGE_BUDGET);
    assert_eq!(fake.requests_for(GMAIL_HISTORY).len(), 1);
    fake.api("access", GMAIL_HISTORY, json!({"historyId":"101"}));
    assert_eq!(sync().await.unwrap(), (2, 1));
    assert!(pending(&t.app.store).is_empty());
    assert_eq!(titles(&t.app, &a.mail_source()), ["Initial", "New"]);
    let lists = fake.requests_for(GMAIL_MESSAGES);
    assert_eq!(lists.len(), 2 + mail_sync::PAGE_BUDGET);
    assert_eq!(lists.last().unwrap()["pageToken"], format!("resume{}", mail_sync::PAGE_BUDGET));
    let history = fake.requests_for(GMAIL_HISTORY);
    assert_eq!(history.len(), 2);
    assert_eq!(history[0]["startHistoryId"], "100");
    assert_eq!(history[1]["startHistoryId"], "101");
    assert_eq!(fake.requests_for(&detail).len(), 1);
}

#[tokio::test]
async fn mail_resume_sparse_graph_inbox_reuses_the_saved_link_and_only_publishes_complete_previews() {
    let t = test_app().await;
    let a = install(&t.app.cfg(), M, "cid", &ms_token("ms-refresh", "user8"), None).unwrap().account;
    let (fake, http) = graph_setup();
    let sync = || sync_with(&t.app, &http, &a);
    let inbox = format!("{GRAPH_INBOX}/messages");
    let end = format!("{GRAPH_DELTA}?$deltatoken=first");
    fake.api("ms-access", GRAPH_DELTA, json!({"value":[],"@odata.deltaLink":end}));
    sync().await.unwrap();
    fake.api("ms-access", &end, json!({"value":[{"id":"two"}],"@odata.deltaLink":format!("{GRAPH_DELTA}?$deltatoken=second")}));
    let page = |n| format!("{inbox}?$top=25&$select=id,subject,from,receivedDateTime,bodyPreview&$orderby=receivedDateTime%20desc&$skip={n}");
    for n in 0..mail_sync::PAGE_BUDGET {
        let url = if n == 0 { inbox.clone() } else { page(n) };
        let items = if n == 0 {
            json!([{"id":"two","subject":"New","receivedDateTime":"2026-01-01T03:00:00Z"}])
        } else { json!([]) };
        fake.api("ms-access", &url, json!({"value":items,"@odata.nextLink":page(n + 1)}));
    }
    let last = page(mail_sync::PAGE_BUDGET);
    fake.api("ms-access", &last, json!({"value":[{"id":"one","subject":"Only once","receivedDateTime":"2026-01-01T02:00:00Z"}]}));
    assert_eq!(sync().await.unwrap(), (1, 0));
    assert_eq!(titles(&t.app, &a.mail_source()), ["Only once"]);
    assert_eq!(pending(&t.app.store).len(), 1);
    assert!(fake.requests_for(&last).is_empty());
    let second = format!("{GRAPH_DELTA}?$deltatoken=second");
    let check = format!("{GRAPH_DELTA}?$skiptoken=recheck");
    fake.api("ms-access", &second, json!({"value":[],"@odata.nextLink":check}));
    fake.api("ms-access", &check, json!({"value":[],"@odata.deltaLink":format!("{GRAPH_DELTA}?$deltatoken=third")}));
    assert_eq!(sync().await.unwrap(), (2, 0));
    assert_eq!(fake.requests_for(&second).len(), 1);
    assert_eq!(fake.requests_for(&check).len(), 1);
    assert!(pending(&t.app.store).is_empty());
    assert_eq!(titles(&t.app, &a.mail_source()), ["New", "Only once"]);
    assert_eq!(fake.requests_for(&last).len(), 1);
    assert_eq!(fake.requests_for(&inbox).len(), 2);
    assert_eq!(fake.requests_for(&end).len(), 1);
}

#[tokio::test]
async fn mail_resume_calendar_cancellation_reaches_reminders_when_mail_history_fails() {
    use crate::brief::{due_notices, spoken_meetings, Clock, NoticeKind};
    use crate::config::AgentConfig;

    let t = test_app().await;
    let a = sign_in(&t.app, SUB_A, "refresh", None, None).unwrap().account;
    let (fake, http) = google_setup();
    let sync = || sync_with(&t.app, &http, &a);
    let clock = Clock::local_now();
    let cfg = AgentConfig { watch_next_meeting: true, ..AgentConfig::default() };
    let start = DateTime::<Utc>::from_timestamp(clock.now + 180, 0).unwrap().to_rfc3339();
    let event = |id: &str, title: &str| json!({"id":id, "summary":title, "start":{"dateTime":start}});
    fake.pages("access", GOOGLE_EVENTS, vec![
        (200, json!({"items":[event("old", "Budget review")], "nextSyncToken":"before"})),
        (200, json!({"items":[{"id":"old","status":"cancelled"}, event("new", "Project update")], "nextSyncToken":"after"})),
    ]);
    assert_eq!(sync().await.unwrap(), (1, 1));
    let spoken = || spoken_meetings(&t.app.store, &cfg, &clock);
    assert!(spoken()[0].details.contains("Budget review"));

    fake.pages("access", GMAIL_HISTORY, vec![(502, Value::Null)]);
    assert!(sync().await.is_err());
    assert_eq!(titles(&t.app, &a.mail_source()), ["Initial"]);
    assert_eq!(pending(&t.app.store).len(), 1);
    let notices = due_notices(&t.app.store, &cfg, &clock, false).into_iter()
        .filter(|n| n.kind == NoticeKind::Meeting).collect::<Vec<_>>();
    assert_eq!(notices.len(), 1);
    assert!(!notices[0].body.contains("Budget review"), "cancelled meeting still announced: {}", notices[0].body);
    assert!(notices[0].body.contains("Project update"));
    let alerts = spoken();
    assert_eq!(alerts.len(), 1);
    assert!(alerts[0].details.contains("Project update"));
    assert_eq!(titles(&t.app, &a.calendar_source()), ["Project update"]);
}

#[tokio::test]
async fn mail_resume_a_provider_retry_after_keeps_the_calendar_on_hold() {
    let t = test_app().await;
    let a = sign_in(&t.app, SUB_A, "refresh", None, None).unwrap().account;
    let (fake, http) = google_setup();
    let sync = || sync_with(&t.app, &http, &a);
    assert_eq!(sync().await.unwrap(), (1, 1));

    fake.pages("access", GMAIL_HISTORY, vec![(503, json!({"retry_seconds":300}))]);
    assert!(sync().await.is_err());
    let tokens = fake.token_request_count();
    assert!(sync().await.is_err());
    assert_eq!(fake.token_request_count(), tokens);
    assert_eq!(fake.requests_for(GMAIL_HISTORY).len(), 1);
    assert_eq!(fake.requests_for(GOOGLE_EVENTS).len(), 1);
    assert_eq!(pending(&t.app.store).len(), 1);
}

#[tokio::test]
async fn mail_resume_rejected_credentials_keep_calendar_on_hold() {
    let t = test_app().await;
    let a = sign_in(&t.app, SUB_A, "refresh", None, None).unwrap().account;
    let (fake, http) = google_setup();
    let sync = || sync_with(&t.app, &http, &a);
    assert_eq!(sync().await.unwrap(), (1, 1));
    fake.pages("access", GMAIL_HISTORY, vec![(401, Value::Null), (403, Value::Null)]);
    for status in [401, 403] {
        let error = sync().await.unwrap_err();
        assert_eq!(error.to_string(), format!("Gmail history could not be refreshed (HTTP {status})."));
        assert_eq!(fake.requests_for(GOOGLE_EVENTS).len(), 1);
    }
}

#[tokio::test]
async fn mail_resume_server_error_with_retry_after_stops_further_requests() {
    let t = test_app().await;
    let a = sign_in(&t.app, SUB_A, "refresh", None, None).unwrap().account;
    let (fake, http) = google_setup();
    let sync = || sync_with(&t.app, &http, &a);
    assert_eq!(sync().await.unwrap(), (1, 1));
    fake.pages("access", GMAIL_HISTORY, vec![(502, json!({"retry_seconds":300}))]);
    assert!(sync().await.is_err());
    let tokens = fake.token_request_count();
    assert!(sync().await.is_err());
    assert_eq!(fake.token_request_count(), tokens);
    assert_eq!(fake.requests_for(GMAIL_HISTORY).len(), 1);
    assert_eq!(fake.requests_for(GOOGLE_EVENTS).len(), 1);
}

#[tokio::test]
async fn mail_resume_calendar_backoff_during_mail_failure_still_allows_mail_recovery() {
    let t = test_app().await;
    let a = sign_in(&t.app, SUB_A, "refresh", None, None).unwrap().account;
    let (fake, http) = google_setup();
    let sync = || sync_with(&t.app, &http, &a);
    assert_eq!(sync().await.unwrap(), (1, 1));
    let tokens = fake.token_request_count();
    fake.pages("access", GMAIL_HISTORY, vec![(502, Value::Null)]);
    fake.pages("access", GOOGLE_EVENTS, vec![(429, json!({"retry_seconds":300}))]);
    let error = sync().await.unwrap_err().to_string();
    assert!(error.contains("Gmail history could not be refreshed (HTTP 502)."), "{error}");
    assert!(error.contains("provider asked Heron to wait"), "{error}");
    assert_eq!(fake.token_request_count(), tokens + 1);
    assert_eq!(pending(&t.app.store).len(), 1);
    assert_eq!(fake.requests_for(GOOGLE_EVENTS).len(), 2);
    assert!(sync().await.is_err());
    assert_eq!(fake.requests_for(GMAIL_HISTORY).len(), 2);
    assert_eq!(fake.requests_for(GOOGLE_EVENTS).len(), 2);
    assert!(pending(&t.app.store).is_empty());
}

#[tokio::test]
async fn mail_resume_a_throttled_calendar_waits_on_its_own_without_holding_back_mail() {
    let t = test_app().await;
    let a = sign_in(&t.app, SUB_A, "refresh", None, None).unwrap().account;
    let (fake, http) = google_setup();
    let sync = || sync_with(&t.app, &http, &a);
    sync().await.unwrap();
    fake.pages("access", GOOGLE_EVENTS, vec![(429, json!({"retry_seconds":300}))]);
    assert!(sync().await.is_err());
    let (mail, events) = (fake.requests_for(GMAIL_HISTORY).len(), fake.requests_for(GOOGLE_EVENTS).len());
    let error = sync().await.expect_err("the calendar is still waiting");
    assert!(!error.to_string().contains("mail"), "{error}");
    assert_eq!(fake.requests_for(GMAIL_HISTORY).len(), mail + 1);
    assert_eq!(fake.requests_for(GOOGLE_EVENTS).len(), events);
    assert!(pending(&t.app.store).is_empty());
}

#[tokio::test]
async fn mail_resume_a_failed_calendar_keeps_the_saved_inbox_page() {
    let t = test_app().await;
    let a = sign_in(&t.app, SUB_A, "refresh", None, None).unwrap().account;
    let (fake, http) = google_setup();
    let sync = || sync_with(&t.app, &http, &a);
    sync().await.unwrap();
    fake.api("access", GMAIL_HISTORY, json!({"history":[{"id":"101"}],"historyId":"101"}));
    let mut pages = Vec::new();
    for n in 1..=mail_sync::PAGE_BUDGET {
        pages.push((200, json!({"messages":[],"nextPageToken":format!("page{n}")})));
    }
    pages.push((200, json!({"messages":[]})));
    fake.pages("access", GMAIL_MESSAGES, pages);
    fake.pages("access", GOOGLE_EVENTS, vec![(502, Value::Null)]);
    assert!(sync().await.is_err());
    assert_eq!(pending(&t.app.store).len(), 1);
    assert_eq!(sync().await.unwrap(), (0, 1));
    assert!(pending(&t.app.store).is_empty());
    let lists = fake.requests_for(GMAIL_MESSAGES);
    assert_eq!(lists.len(), 2 + mail_sync::PAGE_BUDGET);
    assert_eq!(lists.last().unwrap()["pageToken"], format!("page{}", mail_sync::PAGE_BUDGET));
}

#[tokio::test]
async fn mail_resume_sparse_inbox_recovers_after_a_repeated_saved_page() {
    let t = test_app().await;
    let a = sign_in(&t.app, SUB_A, "refresh", None, None).unwrap().account;
    let (fake, http) = google_setup();
    let sync = || sync_with(&t.app, &http, &a);
    sync().await.unwrap();
    fake.api("access", GMAIL_HISTORY, json!({"history":[{"id":"101"}],"historyId":"101"}));
    let mut pages = Vec::new();
    for n in 1..=mail_sync::PAGE_BUDGET {
        pages.push((200, json!({"messages":[],"nextPageToken":format!("page{n}")})));
    }
    pages.push((200, json!({"messages":[],"nextPageToken":"page2"})));
    pages.push((200, json!({"messages":[]})));
    fake.pages("access", GMAIL_MESSAGES, pages);

    assert_eq!(sync().await.unwrap(), (1, 1));
    assert!(sync().await.is_err());
    assert_eq!(titles(&t.app, &a.mail_source()), ["Initial"]);
    assert_eq!(pending(&t.app.store).len(), 1);
    assert_eq!(sync().await.unwrap(), (0, 1));
    assert!(pending(&t.app.store).is_empty());
    let lists = fake.requests_for(GMAIL_MESSAGES);
    assert_eq!(lists.len(), 3 + mail_sync::PAGE_BUDGET);
    assert!(!lists.last().unwrap().contains_key("pageToken"));
}

#[tokio::test]
async fn mail_resume_gmail_repeated_preview_page_leaves_the_completed_inbox_intact() {
    let t = test_app().await;
    let a = sign_in(&t.app, SUB_A, "refresh", None, None).unwrap().account;
    let (fake, http) = google_setup();
    let sync = || sync_with(&t.app, &http, &a);
    sync().await.unwrap();
    fake.api("access", GMAIL_HISTORY, json!({"history":[{"id":"101"}],"historyId":"101"}));
    let repeated = json!({"messages":[{"id":"mInitial"}],"nextPageToken":"loop"});
    fake.pages("access", GMAIL_MESSAGES, vec![(200, repeated.clone()), (200, repeated)]);

    assert!(sync().await.is_err());
    assert_eq!(fake.requests_for(GMAIL_MESSAGES).len(), 3);
    assert_eq!(titles(&t.app, &a.mail_source()), ["Initial"]);
    assert_eq!(pending(&t.app.store).len(), 1);
    assert!(sync().await.is_ok());
    assert!(pending(&t.app.store).is_empty());
}

#[tokio::test]
async fn mail_resume_gmail_keeps_the_last_inbox_until_overlapping_preview_pages_finish() {
    let t = test_app().await;
    let a = sign_in(&t.app, SUB_A, "refresh", None, None).unwrap().account;
    let (fake, http) = google_setup();
    let sync = || sync_with(&t.app, &http, &a);
    sync().await.unwrap();
    fake.api("access", GMAIL_HISTORY, json!({"history":[{"id":"101"}],"historyId":"101"}));
    fake.api("access", &format!("{GMAIL_MESSAGES}/new"), json!({
        "id":"new","internalDate":"1200000","payload":{"headers":[{"name":"Subject","value":"New"}]}
    }));
    let first = json!({"messages":[{"id":"new"}],"nextPageToken":"older"});
    fake.pages("access", GMAIL_MESSAGES, vec![
        (200, first.clone()), (502, Value::Null), (200, first),
        (200, json!({"messages":[{"id":"new"},{"id":"mInitial"}]})),
    ]);
    assert!(sync().await.is_err());
    assert_eq!(titles(&t.app, &a.mail_source()), ["Initial"]);
    assert_eq!(pending(&t.app.store).len(), 1);
    assert_eq!(sync().await.unwrap(), (2, 1));
    assert_eq!(titles(&t.app, &a.mail_source()), ["Initial", "New"]);
    assert!(pending(&t.app.store).is_empty());
    let lists = fake.requests_for(GMAIL_MESSAGES);
    assert!(lists[1]["fields"].contains("nextPageToken"));
    assert_eq!(lists[2]["pageToken"], "older");
    assert_eq!(lists[4]["pageToken"], "older");
    assert_eq!(fake.requests_for(&format!("{GMAIL_MESSAGES}/new")).len(), 1);
    assert_eq!(fake.requests_for(&format!("{GMAIL_MESSAGES}/mInitial")).len(), 1);
}

#[tokio::test]
async fn mail_resume_expired_gmail_refreshes_without_reusing_another_account_or_processing_same_mail_twice() {
    let t = test_app().await;
    let a = sign_in(&t.app, SUB_A, "refresh", None, None).unwrap().account;
    let b = sign_in(&t.app, SUB_B, "other", None, None).unwrap().account;
    let (fake, http) = google_setup();
    script(&fake, "other", "otherAccess", None, "Other");
    fake.api("otherAccess", GMAIL_PROFILE, json!({"historyId":"909"}));
    sync_with(&t.app, &http, &a).await.unwrap();
    sync_with(&t.app, &http, &b).await.unwrap();
    fake.pages("access", GMAIL_HISTORY, vec![(404, Value::Null), (200, json!({"historyId":"800"}))]);
    fake.api("access", GMAIL_PROFILE, json!({"historyId":"800"}));
    fake.api("access", GMAIL_MESSAGES, json!({"resultSizeEstimate":0}));
    fake.api("otherAccess", GMAIL_HISTORY, json!({"historyId":"909"}));
    sync_with(&t.app, &http, &a).await.unwrap();
    sync_with(&t.app, &http, &b).await.unwrap();
    sync_with(&t.app, &http, &a).await.unwrap();
    assert!(titles(&t.app, &a.mail_source()).is_empty());
    assert_eq!(titles(&t.app, &b.mail_source()), ["Other"]);
    let starts = fake.requests_for(GMAIL_HISTORY).into_iter().map(|p| p["startHistoryId"].clone()).collect::<Vec<_>>();
    assert_eq!(starts, ["100", "909", "800"]);
    disconnect(&t.app, &a).unwrap();
    assert!(t.app.store.kv_get(&format!("source-sync:{}", a.mail_source())).is_none());
    assert!(t.app.store.kv_get(&format!("source-sync:{}", b.mail_source())).is_some());
    sign_in(&t.app, SUB_B, "other", None, None).unwrap();
    sync_with(&t.app, &http, &b).await.unwrap();
    assert_eq!(fake.requests_for(GMAIL_HISTORY).len(), 3);
}

#[tokio::test]
async fn mail_resume_withholds_stale_alerts_until_the_right_inbox_recovers_once() {
    use crate::brief::{due_notices, mail_to_triage, Clock, NoticeKind};
    use crate::config::AgentConfig;

    let t = test_app().await;
    let a = sign_in(&t.app, SUB_A, "refresh", None, None).unwrap().account;
    let b = sign_in(&t.app, SUB_B, "other", None, None).unwrap().account;
    let (fake, http) = google_setup();
    script(&fake, "other", "otherAccess", None, "Other");
    let clock = Clock::local_now();
    for (access, id, subject) in [("access", "mInitial", "Urgent: waiting"), ("otherAccess", "mOther", "Urgent: current")] {
        fake.api(access, &format!("{GMAIL_MESSAGES}/{id}"), json!({
            "id": id, "internalDate": (clock.now * 1000).to_string(),
            "payload": {"headers": [{"name": "Subject", "value": subject}]}
        }));
    }
    let sync = || sync_with(&t.app, &http, &a);
    sync().await.unwrap();
    sync_with(&t.app, &http, &b).await.unwrap();
    let cfg = AgentConfig { watch_urgent_mail: true, ..AgentConfig::default() };
    let urgent = || due_notices(&t.app.store, &cfg, &clock, false).into_iter()
        .filter(|n| n.kind == NoticeKind::Urgent).map(|n| n.body).collect::<Vec<_>>();
    let candidates = || mail_to_triage(&t.app.store, &cfg, &clock);
    fake.pages("access", GMAIL_HISTORY, vec![(502, Value::Null), (404, Value::Null), (404, Value::Null)]);
    assert!(sync().await.is_err());
    assert_eq!(titles(&t.app, &a.mail_source()), ["Urgent: waiting"]);
    let live = candidates();
    assert_eq!(live.len(), 1);
    assert_eq!(live[0].source, b.mail_source());
    let first = urgent();
    assert_eq!(first.len(), 1);
    assert!(first[0].contains("Urgent: current"));
    sync().await.unwrap();
    assert_eq!(candidates().len(), 2);
    let resumed = urgent();
    assert_eq!(resumed.len(), 1);
    assert!(resumed[0].contains("Urgent: waiting"));
    sync().await.unwrap();
    assert!(urgent().is_empty());
    fake.token("refresh", 400, json!({"error":"invalid_grant"}));
    assert!(sync().await.is_err());
    assert_eq!(candidates().len(), 1);
    assert_eq!(candidates()[0].source, b.mail_source());
}

#[tokio::test]
async fn mail_resume_preserves_confirmed_data_when_a_page_fails_and_obeys_retry_after() {
    let t = test_app().await;
    let a = sign_in(&t.app, SUB_A, "refresh", None, None).unwrap().account;
    let (fake, http) = google_setup();
    let sync = || sync_with(&t.app, &http, &a);
    sync().await.unwrap();
    fake.pages("access", GMAIL_HISTORY, vec![
        (200, json!({"history":[{"id":"102"}],"nextPageToken":"next-page-private","historyId":"104"})),
        (502, Value::Null),
        (429, json!({"retry_seconds":300})),
    ]);
    assert!(sync().await.is_err());
    assert_eq!(titles(&t.app, &a.mail_source()), ["Initial"]);
    let progress = pending(&t.app.store).join(" ");
    assert!(progress.contains("1 page") && progress.contains("at least 1 more") && !progress.contains("private"), "{progress}");
    assert!(sync().await.is_err());
    let requests = fake.requests_for(GMAIL_HISTORY);
    assert_eq!(requests[2]["pageToken"], "next-page-private");
    let tokens = fake.token_request_count();
    assert!(sync().await.is_err());
    assert_eq!(fake.token_request_count(), tokens);
    assert_eq!(fake.requests_for(GMAIL_HISTORY).len(), 3);
    disconnect(&t.app, &a).unwrap();
    assert!(pending(&t.app.store).is_empty());
}

const GRAPH_DELTA: &str = "https://graph.microsoft.com/v1.0/me/mailFolders/F1/messages/delta";

fn graph_setup() -> (Arc<FakeProvider>, ProviderHttp) {
    let fake = FakeProvider::new();
    fake.token("ms-refresh", 200, json!({"access_token":"ms-access"}));
    fake.api("ms-access", GRAPH_INBOX, json!({"id":"F1"}));
    fake.api("ms-access", "https://graph.microsoft.com/v1.0/me/calendarView", json!({"value":[]}));
    fake.api("ms-access", &format!("{GRAPH_INBOX}/messages"), json!({"value":[{"id":"one","subject":"Only once","receivedDateTime":"2026-01-01T02:00:00Z"}]}));
    let http = ProviderHttp::Fake(fake.clone());
    (fake, http)
}

#[tokio::test]
async fn mail_resume_graph_refreshes_the_calendar_after_an_inbox_server_error() {
    let t = test_app().await;
    let a = install(&t.app.cfg(), M, "cid", &ms_token("ms-refresh", "user8"), None).unwrap().account;
    let (fake, http) = graph_setup();
    let sync = || sync_with(&t.app, &http, &a);
    let end = format!("{GRAPH_DELTA}?$deltatoken=last");
    fake.api("ms-access", GRAPH_DELTA, json!({"value":[], "@odata.deltaLink": end}));
    assert_eq!(sync().await.unwrap(), (1, 0));

    let view = "https://graph.microsoft.com/v1.0/me/calendarView";
    let start = (Utc::now() + chrono::Duration::minutes(10)).to_rfc3339();
    fake.api("ms-access", view, json!({"value":[{"id":"lunch","subject":"Lunch","start":{"dateTime":start}}]}));
    fake.pages("ms-access", &end, vec![(500, Value::Null)]);
    let error = sync().await.unwrap_err().to_string();
    assert_eq!(error, "Microsoft inbox history could not be refreshed (HTTP 500).");
    assert_eq!(titles(&t.app, &a.mail_source()), ["Only once"]);
    assert_eq!(titles(&t.app, &a.calendar_source()), ["Lunch"]);
    assert_eq!(fake.requests_for(view).len(), 2);
    assert_eq!(pending(&t.app.store).len(), 1);
}

#[tokio::test]
async fn mail_resume_graph_follows_empty_pages_refuses_a_host_or_folder_switch_and_recovers_410() {
    let t = test_app().await;
    let a = install(&t.app.cfg(), M, "cid", &ms_token("ms-refresh", "user8"), None).unwrap().account;
    let (fake, http) = graph_setup();
    let sync = || sync_with(&t.app, &http, &a);
    let next = "https://graph.microsoft.com/v1.0/me/mailfolders('F1')/messages/delta?$skiptoken=opaque%2Btoken";
    let end = format!("{GRAPH_DELTA}?$deltatoken=last");
    fake.api("ms-access", GRAPH_DELTA, json!({"value":[],"@odata.nextLink": next}));
    fake.api("ms-access", next, json!({"value":[{"id":"one"},{"id":"one"}],"@odata.deltaLink": end}));
    assert_eq!(sync().await.unwrap(), (1, 0));
    assert_eq!(fake.requests_for(next).len(), 1);
    assert_eq!(fake.requests_for(GRAPH_DELTA)[0]["$select"], "id");
    for bad in [
        "https://graph.microsoft.com.evil.invalid/v1.0/me/mailFolders/F1/messages/delta?$skiptoken=bad",
        "https://graph.microsoft.com/v1.0/me/mailFolders/F2/messages/delta?$skiptoken=bad",
        "https://graph.microsoft.com/v1.0/me/mailFolders/F1/messages/delta?$skiptoken=bad&$expand=body",
        "https://someone@graph.microsoft.com/v1.0/me/mailFolders/F1/messages/delta?$skiptoken=bad",
        "https://graph.microsoft.com/v1.0/me/mailFolders/F1/messages/delta?$deltatoken=bad",
    ] {
        fake.api("ms-access", &end, json!({"value":[],"@odata.nextLink":bad}));
        let error = sync().await.unwrap_err().to_string();
        assert!(!error.contains("token"));
        assert!(fake.requests_for(bad).is_empty());
        assert_eq!(titles(&t.app, &a.mail_source()), ["Only once"]);
    }
    fake.pages("ms-access", &end, vec![(410, Value::Null)]);
    fake.api("ms-access", GRAPH_DELTA, json!({"value":[],"@odata.deltaLink":format!("{GRAPH_DELTA}?$deltatoken=clean")}));
    fake.api("ms-access", &format!("{GRAPH_INBOX}/messages"), json!({"value":[]}));
    assert_eq!(sync().await.unwrap(), (0, 0));
    assert!(pending(&t.app.store).is_empty());
    assert_eq!(fake.requests_for(GRAPH_INBOX).len(), 2);
}

#[tokio::test]
async fn mail_resume_graph_completes_overlapping_preview_pages_only_in_the_same_inbox() {
    let t = test_app().await;
    let a = install(&t.app.cfg(), M, "cid", &ms_token("ms-refresh", "user8"), None).unwrap().account;
    let (fake, http) = graph_setup();
    let sync = || sync_with(&t.app, &http, &a);
    let inbox = format!("{GRAPH_INBOX}/messages");
    let end = format!("{GRAPH_DELTA}?$deltatoken=first");
    fake.api("ms-access", GRAPH_DELTA, json!({"value":[],"@odata.deltaLink":end}));
    sync().await.unwrap();
    fake.api("ms-access", &end, json!({"value":[{"id":"two"}],"@odata.deltaLink":format!("{GRAPH_DELTA}?$deltatoken=second")}));
    let newest = json!({"id":"two","subject":"New","receivedDateTime":"2026-01-01T03:00:00Z"});
    let older = json!({"id":"one","subject":"Only once","receivedDateTime":"2026-01-01T02:00:00Z"});
    let next = format!("{inbox}?$top=25&$select=id,subject,from,receivedDateTime,bodyPreview&$orderby=receivedDateTime%20desc&$skip=1");
    for bad in [next.replace("inbox", "sentitems"), next.replace("graph.microsoft.com", "example.invalid"), format!("{next}&$expand=attachments")] {
        fake.api("ms-access", &inbox, json!({"value":[newest],"@odata.nextLink":bad}));
        assert!(sync().await.is_err());
        assert!(fake.requests_for(&bad).is_empty());
        assert_eq!(titles(&t.app, &a.mail_source()), ["Only once"]);
        assert_eq!(pending(&t.app.store).len(), 1);
    }
    fake.api("ms-access", &inbox, json!({"value":[newest],"@odata.nextLink":next}));
    fake.api("ms-access", &next, json!({"value":[],"@odata.nextLink":next}));
    assert!(sync().await.is_err());
    assert_eq!(titles(&t.app, &a.mail_source()), ["Only once"]);
    assert_eq!(fake.requests_for(&next).len(), 1);
    fake.api("ms-access", &next, json!({"value":[newest, older]}));
    assert_eq!(sync().await.unwrap(), (2, 0));
    assert_eq!(titles(&t.app, &a.mail_source()), ["New", "Only once"]);
    assert_eq!(fake.requests_for(&next).len(), 2);
    assert!(pending(&t.app.store).is_empty());
}

#[tokio::test]
async fn mail_resume_graph_disconnect_mid_round_forgets_the_page_without_repopulating_any_records() {
    let t = test_app().await;
    let a = install(&t.app.cfg(), M, "cid", &ms_token("ms-refresh", "user8"), None).unwrap().account;
    let (fake, http) = graph_setup();
    let next = format!("{GRAPH_DELTA}?$skiptoken=second");
    fake.api("ms-access", GRAPH_DELTA, json!({"value":[{"id":"one"}],"@odata.nextLink": next}));
    fake.api("ms-access", &next, json!({"value":[],"@odata.deltaLink":format!("{GRAPH_DELTA}?$deltatoken=done")}));
    let hold = fake.hold(&next);
    let (app, account) = (t.app.clone(), a.clone());
    let job = tokio::spawn(async move { sync_with(&app, &http, &account).await });
    tokio::time::timeout(Duration::from_secs(5), hold.reached.notified()).await.unwrap();
    assert_eq!(pending(&t.app.store).len(), 1);
    disconnect(&t.app, &a).unwrap();
    hold.release.notify_one();
    assert!(job.await.unwrap().is_err());
    assert!(pending(&t.app.store).is_empty());
    assert!(fake.requests_for(&format!("{GRAPH_INBOX}/messages")).is_empty());
    assert!(titles(&t.app, &a.mail_source()).is_empty());
    assert!(t.app.store.checkpoint_sources().unwrap().is_empty());
}

#[tokio::test]
async fn mail_resume_graph_shows_the_newest_mail_while_the_first_reading_goes_on() {
    let t = test_app().await;
    let a = install(&t.app.cfg(), M, "cid", &ms_token("ms-refresh", "user8"), None).unwrap().account;
    let (fake, http) = graph_setup();
    let page = |n| format!("{GRAPH_DELTA}?$skiptoken={n}");
    for n in 0..mail_sync::PAGE_BUDGET {
        let url = if n == 0 { GRAPH_DELTA.to_owned() } else { page(n) };
        fake.api("ms-access", &url, json!({"value":[{"id":n.to_string()}],"@odata.nextLink":page(n+1)}));
    }
    fake.api("ms-access", &page(mail_sync::PAGE_BUDGET), json!({"value":[],"@odata.deltaLink":format!("{GRAPH_DELTA}?$deltatoken=final")}));
    let sync = || sync_with(&t.app, &http, &a);
    sync().await.unwrap();
    let waiting = pending(&t.app.store);
    assert!(waiting.len() == 1 && waiting[0].contains("Your newest mail is already here."), "{waiting:?}");
    assert_eq!(titles(&t.app, &a.mail_source()), ["Only once"]);
    assert_eq!(sync().await.unwrap(), (1, 0));
    assert!(pending(&t.app.store).is_empty());
    assert_eq!(fake.requests_for(GRAPH_DELTA).len(), 1);
    assert_eq!(fake.requests_for(&format!("{GRAPH_INBOX}/messages")).len(), 2);
}

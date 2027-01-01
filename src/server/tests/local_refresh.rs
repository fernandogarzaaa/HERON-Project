use super::*;

const SOURCES: [&str; 2] = ["mail_local", "calendar_local"];

fn snapshot(source: &str, id: &str) -> Value {
    let now = crate::util::now_ts();
    match source {
        "mail_local" => json!({"messages": [{"id": id, "from": "Sender", "subject": id, "date": now, "account": "Work", "body": "Notes"}]}),
        "calendar_local" => json!({"events": [{"uid": id, "title": id, "start": now + 3600, "end": now + 5400, "all_day": false, "location": ""}]}),
        _ => unreachable!(),
    }
}

async fn pending_refresh(h: &Harness, source: &str) -> Value {
    let sources = h.json("GET", "/sources", Value::Null).await;
    let mut payload = snapshot(source, "old");
    payload["refresh_revision"] = sources[source]["refresh_revision"].clone();
    payload
}

#[tokio::test]
async fn late_local_refresh_cannot_restore_a_disconnected_source() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    for source in SOURCES {
        let path = format!("/sources/{source}");
        h.json("POST", &path, snapshot(source, "first")).await;
        let queued = pending_refresh(&h, source).await;
        h.json("DELETE", &path, Value::Null).await;
        let reply = h.send("POST", &path, queued).await;
        let status = h.json("GET", "/sources", Value::Null).await;
        assert_eq!(status[source]["connected"], false, "{source}");
        assert_eq!(status[source]["indexed"], 0);
        assert!(status[source]["refresh_revision"].is_null());
        assert_eq!(reply.status, 409);
    }
}

#[tokio::test]
async fn late_local_refresh_cannot_write_into_a_reconnected_source() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    for source in SOURCES {
        let path = format!("/sources/{source}");
        h.json("POST", &path, snapshot(source, "first")).await;
        let queued = pending_refresh(&h, source).await;
        h.json("DELETE", &path, Value::Null).await;
        h.json("POST", &path, snapshot(source, "new")).await;
        let reply = h.send("POST", &path, queued).await;
        let kept = h.app.store.knowledge_of(source, false, 10).unwrap();
        assert_eq!(kept.len(), 1);
        assert_eq!(kept[0].reference, "new", "{source}");
        assert_eq!(reply.status, 409);
    }
}

#[tokio::test]
async fn local_refresh_rejects_the_previous_daemons_revision() {
    let first = harness(scripted(vec![]), true, |_| {}).await;
    let next = harness(scripted(vec![]), true, |_| {}).await;
    for source in SOURCES {
        first.app.store.kv_set(source, "1").unwrap();
        next.app.store.kv_set(source, "1").unwrap();
        let queued = pending_refresh(&first, source).await;
        let path = format!("/sources/{source}");
        assert_eq!(next.send("POST", &path, queued).await.status, 409);
        assert_eq!(next.app.store.knowledge_count(source), 0);
        let fresh = pending_refresh(&next, source).await;
        assert_eq!(next.json("POST", &path, fresh).await["indexed"], 1);
    }
}

#[tokio::test]
async fn local_refresh_is_scoped_to_one_source() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    for source in SOURCES {
        h.json("POST", &format!("/sources/{source}"), snapshot(source, "first")).await;
    }
    let calendar = pending_refresh(&h, "calendar_local").await;
    let mut mail = pending_refresh(&h, "mail_local").await;
    mail["refresh_revision"] = calendar["refresh_revision"].clone();
    assert_eq!(h.send("POST", "/sources/mail_local", mail).await.status, 409);
    h.json("DELETE", "/sources/mail_local", Value::Null).await;
    assert_eq!(h.json("POST", "/sources/calendar_local", calendar).await["indexed"], 1);
    assert_eq!(h.app.store.knowledge_of("calendar_local", false, 10).unwrap()[0].reference, "old");
}

#[tokio::test]
async fn malformed_refresh_revision_is_never_an_explicit_connect() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    for source in SOURCES {
        let path = format!("/sources/{source}");
        for invalid in [Value::Null, json!(""), json!(42), json!("wrong")] {
            let mut data = snapshot(source, "ignored");
            data["refresh_revision"] = invalid;
            assert_eq!(h.send("POST", &path, data).await.status, 409);
        }
        assert_eq!(h.app.store.knowledge_count(source), 0);
    }
}

#[tokio::test]
async fn local_refresh_still_accepts_manual_connect_and_current_updates() {
    let h = harness(scripted(vec![]), true, |_| {}).await;
    for source in SOURCES {
        let path = format!("/sources/{source}");
        assert_eq!(h.json("POST", &path, snapshot(source, "first")).await["indexed"], 1);
        let queued = pending_refresh(&h, source).await;
        assert_eq!(h.json("POST", &path, queued).await["indexed"], 1);
        let saved = h.app.store.knowledge_of(source, false, 10).unwrap();
        assert!(saved.iter().any(|entry| entry.reference == "old"));
    }
}

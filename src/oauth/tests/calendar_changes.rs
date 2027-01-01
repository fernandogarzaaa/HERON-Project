use super::*;
use crate::brief::{calendar_changes::lines, due_notices, Clock};
use crate::config::AgentConfig;

fn tuesday(id: &str, start: i64, original: i64) -> Value {
    let utc = |ts| DateTime::<Utc>::from_timestamp(ts, 0).unwrap().to_rfc3339();
    json!({"id": id, "summary":"Tuesday", "recurringEventId":"series", "start":{"dateTime":utc(start)}, "originalStartTime":{"dateTime":utc(original)}})
}

#[tokio::test]
async fn calendar_changes_google_pages_apply_once_and_410_resets_the_brief() {
    let t = test_app().await;
    let a = sign_in(&t.app, SUB_A, "refresh", None, None).unwrap().account;
    let fake = FakeProvider::new();
    script(&fake, "refresh", "access", None, "M");
    let http = ProviderHttp::Fake(fake.clone());
    let mut clock = Clock::local_now();
    clock.minutes = 600;
    let at = clock.day_start + 14 * 3600;
    let second = at + 7 * 86_400;
    fake.pages("access", GOOGLE_EVENTS, vec![
        (200, json!({"items":[tuesday("first",at,at)], "nextPageToken":"more"})),
        (200, json!({"items":[tuesday("second",second,second)], "nextSyncToken":"old"})),
        (200, json!({"items":[tuesday("exception",at+3600,at)], "nextSyncToken":"new"})),
        (200, json!({"items":[{"id":"exception", "status":"cancelled"}], "nextSyncToken":"later"})),
        (410, Value::Null),
        (200, json!({"items":[tuesday("first",at,at),tuesday("second",second,second)], "nextSyncToken":"fresh"})),
        (200, json!({"items":[], "nextSyncToken":"same"})),
    ]);
    let sync = || sync_with(&t.app, &http, &a);
    assert_eq!(sync().await.unwrap(), (1, 2));
    let cfg = AgentConfig { morning_brief: true, morning_brief_at:"08:00".into(), quiet_hours:String::new(), ..AgentConfig::default() };
    due_notices(&t.app.store, &cfg, &clock, false);
    assert_eq!(sync().await.unwrap(), (1, 2));
    let changes = lines(&t.app.store, &clock);
    assert_eq!(changes.len(), 1);
    assert!(changes[0].contains("Moved"));
    assert_eq!(due_notices(&t.app.store, &cfg, &clock, false).len(), 1);
    assert_eq!(sync().await.unwrap(), (1, 1));
    assert_eq!(t.app.store.knowledge_of(&a.calendar_source(), false, 2).unwrap()[0].ts, second);
    assert!(lines(&t.app.store, &clock)[0].contains("Canceled"));
    assert_eq!(sync().await.unwrap(), (1, 2));
    assert_eq!(sync().await.unwrap(), (1, 2));
    assert!(lines(&t.app.store, &clock).is_empty());
    assert!(due_notices(&t.app.store, &cfg, &clock, false).is_empty());
    let requests = fake.requests_for(GOOGLE_EVENTS);
    assert_eq!(requests[1]["pageToken"], "more");
    assert_eq!(requests[2]["syncToken"], "old");
    assert_eq!(requests[3]["syncToken"], "new");
    assert_eq!(requests[4]["syncToken"], "later");
    for key in ["orderBy", "timeMin", "timeMax"] {
        assert!(!requests[2].contains_key(key));
        assert!(requests[5].contains_key(key));
    }
    assert_eq!(requests[6]["syncToken"], "fresh");
}

#[test]
fn calendar_changes_original_zone_and_utc_offsets_are_the_same_occurrence() {
    let first = json!({"id":"a", "recurringEventId":"R", "originalStartTime":{"dateTime":"2026-03-10T09:00:00-04:00"}, "start":{"dateTime":"2026-03-10T09:00:00", "timeZone":"America/New_York"}});
    let moved = json!({"id":"b", "recurringEventId":"R", "originalStartTime":{"dateTime":"2026-03-10T13:00:00Z"}, "start":{"dateTime":"2026-03-10T14:00:00Z"}});
    let a = calendar::google_record(&first).unwrap();
    let b = calendar::google_record(&moved).unwrap();
    assert_eq!(a.id, b.id);
    assert_eq!(b.timestamp - a.timestamp, 3600);
    let ms = |id: &str, date: &str| json!({"id": id, "seriesMasterId":"master", "originalStart":"2026-03-10T13:00:00Z", "start":{"dateTime":date, "timeZone":"UTC"}});
    let m1 = calendar::microsoft_record(&ms("one","2026-03-10T13:00:00.0000000")).unwrap();
    let m2 = calendar::microsoft_record(&ms("two","2026-03-10T14:00:00.0000000")).unwrap();
    assert_eq!(m1.id, m2.id);
    assert_eq!((m1.timestamp, m2.timestamp), (a.timestamp, b.timestamp));
    assert!(calendar::google_record(&json!({"id":"invalid","start":{"dateTime":"bad"}})).is_err());
}

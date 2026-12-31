use super::*;
use crate::sources::{upcoming, Event, Feed, TEST_CALENDARS};

const WORK: &str = "https://work.example.test/events.ics";
const HOME: &str = "https://home.example.test/events.ics";

async fn state() -> (tempfile::TempDir, Arc<ServerState>) {
    let dir = tempfile::tempdir().unwrap();
    let cfg = Config { home: dir.path().join("home"), ..Default::default() };
    cfg.ensure_home().unwrap();
    cfg.enroll_test_vault();
    let app = App::assemble(cfg, dir.path().join("ws"), Store::in_memory().unwrap(), scripted(vec![])).await.unwrap();
    (dir, ServerState::new(Arc::new(app), "test".into(), true, crate::oauth::ProviderHttp::Live))
}

fn meeting(name: &str) -> Vec<Event> {
    vec![Event {
        uid: "1".into(),
        occurrence: None,
        title: name.into(),
        start: crate::util::now_ts() + 900,
        end: None,
        all_day: false,
        location: String::new(),
        repeats: String::new(),
        organizer: String::new(),
        attendees: vec![],
    }]
}

async fn feeds<T>(operation: impl std::future::Future<Output = T>, answer: impl Fn(&str) -> Result<Vec<Event>>) -> T {
    let (send, mut receive) = tokio::sync::mpsc::unbounded_channel();
    let request = TEST_CALENDARS.scope(send, operation);
    tokio::pin!(request);
    loop {
        tokio::select! {
            done = &mut request => return done,
            Some((url, reply)) = receive.recv() => reply.send(answer(&url).map(|events| Feed { events, complete: true })).unwrap(),
        }
    }
}

async fn add(st: &Arc<ServerState>, url: &str) -> ApiResult {
    oauth::connect_source(State(st.clone()), Path("calendar".into()), Json(json!({"url":url}))).await
}

async fn status(st: &Arc<ServerState>) -> Value {
    let Json(status) = oauth::get_sources(State(st.clone())).await.ok().expect("read sources");
    status["calendar"].clone()
}

async fn with_work() -> (tempfile::TempDir, Arc<ServerState>) {
    let (dir, st) = state().await;
    let Json(saved) = feeds(add(&st, WORK), |url| {
        assert_eq!(url, WORK);
        Ok(meeting("Planning"))
    }).await.ok().expect("first calendar connected");
    assert_eq!(saved["indexed"], 1);
    (dir, st)
}

async fn only_work(st: &Arc<ServerState>) {
    let source = status(st).await;
    assert_eq!(source["hosts"], json!(["work.example.test"]));
    assert_eq!(source["ics_indexed"], 1);
    let shown = upcoming(&st.app.store, 2, 5);
    assert_eq!(shown.len(), 1);
    assert!(shown[0].contains("Planning"));
}

#[tokio::test]
async fn a_calendar_can_be_added_while_an_older_one_does_not_answer() {
    let (_dir, st) = with_work().await;
    let result = feeds(add(&st, HOME), |url| match url {
        WORK => anyhow::bail!("calendar offline"),
        HOME => Ok(meeting("Dentist")),
        _ => panic!("unexpected calendar"),
    }).await;
    assert_eq!(result.ok().expect("added").0["indexed"], 1);
    assert_eq!(status(&st).await["hosts"], json!(["work.example.test", "home.example.test"]));
    let shown = upcoming(&st.app.store, 2, 5);
    assert!(shown.len() == 2 && shown.iter().any(|line| line.contains("Planning")) && shown.iter().any(|line| line.contains("Dentist")), "{shown:?}");
}

#[tokio::test]
async fn rejected_add_does_not_replace_existing_events_with_a_partial_refresh() {
    let (_dir, st) = with_work().await;
    let result = feeds(add(&st, HOME), |url| match url {
        WORK => Ok(meeting("Rescheduled")),
        HOME => anyhow::bail!("calendar offline"),
        _ => panic!("unexpected calendar"),
    }).await;
    assert!(result.is_err());
    only_work(&st).await;
}

#[tokio::test]
async fn accepted_add_refreshes_successful_feeds_and_keeps_unreachable_ones() {
    let (_dir, st) = with_work().await;
    let Json(saved) = feeds(add(&st, HOME), |url| match url {
        WORK => Ok(meeting("Planning")),
        HOME => Ok(meeting("Dentist")),
        _ => panic!("unexpected calendar"),
    }).await.ok().expect("added calendar");
    assert_eq!(saved["indexed"], 2);
    let (count, failed) = feeds(crate::sources::sync_calendar_links(&st.app), |url| match url {
        WORK => anyhow::bail!("calendar offline"),
        HOME => Ok(meeting("Lunch")),
        _ => panic!("unexpected calendar"),
    }).await.unwrap();
    assert_eq!((count, failed.len()), (1, 1));
    let source = status(&st).await;
    assert_eq!(source["hosts"], json!(["work.example.test", "home.example.test"]));
    assert_eq!(source["ics_indexed"], 2);
    let shown = upcoming(&st.app.store, 2, 5);
    assert_eq!(shown.len(), 2);
    assert!(shown.iter().any(|line| line.contains("Planning")));
    assert!(shown.iter().any(|line| line.contains("Lunch")));
}

#[tokio::test]
async fn failed_link_index_write_leaves_the_previous_calendar_intact() {
    let (_dir, st) = with_work().await;
    st.app.store.execute_batch_for_test(
        "CREATE TEMP TRIGGER fail_link BEFORE INSERT ON kv WHEN NEW.k GLOB 'calendar_link:*'
         BEGIN SELECT RAISE(ABORT, 'disk busy'); END;"
    );
    let result = feeds(add(&st, HOME), |url| match url {
        WORK => Ok(meeting("Rescheduled")),
        HOME => Ok(meeting("Dentist")),
        _ => panic!("unexpected calendar"),
    }).await;
    assert!(result.is_err());
    only_work(&st).await;
}

#[tokio::test]
async fn disconnect_while_adding_a_calendar_cannot_reconnect_the_old_one() {
    let (_dir, st) = with_work().await;
    let (send, mut receive) = tokio::sync::mpsc::unbounded_channel();
    let request = TEST_CALENDARS.scope(send, add(&st, HOME));
    let disconnect = async {
        while let Some((url, reply)) = receive.recv().await {
            if url == HOME {
                assert!(oauth::disconnect_source(State(st.clone()), Path("calendar".into())).await.is_ok());
            }
            reply.send(Ok(Feed { events: meeting("Late"), complete: true })).unwrap();
            if url == HOME {
                return;
            }
        }
    };
    let (result, ()) = tokio::join!(request, disconnect);
    assert!(result.is_err());
    let source = status(&st).await;
    assert_eq!(source["hosts"], json!([]));
    assert_eq!(source["ics_indexed"], 0);
    assert!(upcoming(&st.app.store, 2, 5).is_empty());
}

#[tokio::test]
async fn unavailable_link_list_cannot_be_treated_as_an_empty_calendar() {
    let (_dir, st) = with_work().await;
    st.app.cfg().fail_next_on(crate::config::VaultOp::Read, "calendar_links");
    let result = feeds(add(&st, HOME), |_| Ok(meeting("Dentist"))).await;
    assert!(result.is_err());
    only_work(&st).await;
}

#[tokio::test]
async fn unchanged_link_list_cannot_acknowledge_another_calendar() {
    let (_dir, st) = with_work().await;
    st.app.cfg().fail_next_on(crate::config::VaultOp::Write, "calendar_links");
    let result = feeds(add(&st, HOME), |_| Ok(meeting("Dentist"))).await;
    assert!(result.is_err());
    only_work(&st).await;
}

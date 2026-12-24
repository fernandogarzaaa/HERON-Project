use super::*;
use std::sync::{Arc, Mutex};

/// A shop that answers what it is told to, and keeps what it was asked.
#[derive(Clone, Default)]
struct Fake {
    answers: Arc<Mutex<std::collections::HashMap<&'static str, (u16, Value)>>>,
    asked: Arc<Mutex<Vec<(String, Value)>>>,
}

impl Fake {
    fn says(&self, action: &'static str, status: u16, body: Value) {
        self.answers.lock().unwrap().insert(action, (status, body));
    }

    fn asked(&self) -> Vec<(String, Value)> {
        std::mem::take(&mut self.asked.lock().unwrap())
    }
}

/// A store that is sold to, with a shop that takes every key.
async fn sold() -> (Store, Fake) {
    use axum::{extract::Path, http::StatusCode, response::IntoResponse, routing::post, Json, Router};
    let fake = Fake::default();
    fake.says("activate", 200, json!({"id": "place-1"}));
    fake.says("validate", 200, json!({"id": "key-1", "status": "granted"}));
    fake.says("deactivate", 204, Value::Null);
    let f = fake.clone();
    let shop = Router::new().route(
        "/v1/customer-portal/license-keys/{action}",
        post(move |Path(action): Path<String>, Json(body): Json<Value>| async move {
            let (status, answer) = f.answers.lock().unwrap()[action.as_str()].clone();
            f.asked.lock().unwrap().push((action, body));
            let status = StatusCode::from_u16(status).unwrap();
            if answer.is_null() { status.into_response() } else { (status, Json(answer)).into_response() }
        }),
    );
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let store = Store::in_memory().unwrap();
    store.kv_set("test_shop", &format!("http://{}", listener.local_addr().unwrap())).unwrap();
    tokio::spawn(async move { axum::serve(listener, shop).await.unwrap() });
    (store, fake)
}

fn now() -> i64 {
    crate::util::now_ts()
}

fn unknown() -> Value {
    json!({"error": "ResourceNotFound", "detail": "Not found"})
}

#[test]
fn nothing_is_held_while_heron_is_not_sold() {
    assert!(LIVE.is_none(), "the shop is switched on: check docs/license.md first");
    let store = Store::in_memory().unwrap();
    assert_eq!(state(&store), State::NotSold);
    assert!(check(&store).is_ok() && !blocks(&store) && note_when_ended(&store).is_none());
}

#[tokio::test]
async fn new_work_waits_until_heron_is_bought() {
    let (store, _) = sold().await;
    assert_eq!(state(&store), State::ToBuy);
    let said = check(&store).unwrap_err().to_string();
    assert!(!said.contains(PRICE) && !JOB_WAITING.contains(PRICE), "a phone can read these: {said}");
    assert!(blocks(&store));
    assert!(note_when_ended(&store).is_none(), "someone who never bought is not told that a purchase ended");
}

#[tokio::test]
async fn whoever_used_heron_before_keeps_it_free() {
    let (store, _) = sold().await;
    let old = store.create_session("Hello", "user").unwrap();
    store.kv_set("test_early_before", &(now() + 60).to_string()).unwrap();
    assert_eq!(state(&store), State::Early);
    store.delete_session(&old).unwrap();
    assert_eq!(state(&store), State::Early, "deleting old conversations loses nothing");
}

#[tokio::test]
async fn a_damaged_record_locks_nobody_out() {
    let (store, _) = sold().await;
    store.kv_set(PURCHASE, "{").unwrap();
    assert!(!blocks(&store));
    store.kv_delete(PURCHASE).unwrap();
    assert!(blocks(&store));
}

#[tokio::test]
async fn a_key_opens_heron_and_can_be_moved() {
    let (store, shop) = sold().await;
    activate(&store, "  HERON-1234-ABCD \n").await.unwrap();
    assert_eq!(state(&store), State::Bought { source: Source::Website, refused: false });
    let asked = shop.asked();
    assert_eq!(asked.iter().map(|a| a.0.as_str()).collect::<Vec<_>>(), ["activate", "validate"]);
    assert_eq!(asked[0].1["key"], "HERON-1234-ABCD");
    assert_eq!(asked[1].1["activation_id"], "place-1");
    assert_eq!(asked[1].1["benefit_id"], "heron");
    let shown = describe(&store);
    assert_eq!(shown["key_hint"], "…ABCD");
    assert!(!shown.to_string().contains("1234"), "the key is never shown whole: {shown}");

    // Adding it again takes no second place.
    activate(&store, "HERON-1234-ABCD").await.unwrap();
    assert_eq!(shop.asked().len(), 1);
    remove(&store).await.unwrap();
    assert_eq!(shop.asked()[0].0, "deactivate");
    assert_eq!(state(&store), State::ToBuy);
}

#[tokio::test]
async fn a_key_that_does_not_fit_says_why_and_changes_nothing() {
    let (store, shop) = sold().await;
    shop.says("activate", 404, unknown());
    assert_eq!(activate(&store, "WRONG").await.unwrap_err().to_string(), BAD_KEY);
    shop.says("activate", 403, json!({"error": "NotPermitted", "detail": "limit"}));
    assert!(activate(&store, "FULL").await.unwrap_err().to_string().contains("as many computers"));
    shop.says("activate", 502, json!({"error": "Bad gateway"}));
    assert_eq!(activate(&store, "GOOD").await.unwrap_err().to_string(), UNREACHABLE);
    shop.asked();
    // Something else sold in the same shop: the place it took is given back.
    shop.says("activate", 200, json!({"id": "place-2"}));
    shop.says("validate", 404, unknown());
    assert!(activate(&store, "OTHER").await.unwrap_err().to_string().contains("something else"));
    assert_eq!(shop.asked().last().unwrap().0, "deactivate");
    assert!(purchase(&store).unwrap().is_none());
}

#[tokio::test]
async fn a_bought_heron_works_without_a_connection_for_years() {
    let (store, shop) = sold().await;
    activate(&store, "GOOD").await.unwrap();
    shop.asked();
    refresh_at(&store, now() + DAY).await.unwrap();
    assert!(shop.asked().is_empty(), "not asked again before two weeks");
    let later = now() + 3 * 365 * DAY;
    // A fault there, a wifi sign-in page, and no shop at all.
    shop.says("validate", 500, json!({"error": "Internal"}));
    assert!(refresh_at(&store, later).await.is_err());
    shop.says("validate", 404, json!({"message": "no such page"}));
    assert!(refresh_at(&store, later).await.is_err());
    shop.says("validate", 200, Value::Null);
    assert!(refresh_at(&store, later).await.is_err());
    store.kv_set("test_shop", "http://127.0.0.1:1").unwrap();
    assert!(refresh_at(&store, later).await.is_err());
    assert_eq!(state(&store), State::Bought { source: Source::Website, refused: false });
}

#[tokio::test]
async fn a_refund_ends_it_only_when_said_twice_a_week_apart() {
    let (store, shop) = sold().await;
    activate(&store, "GOOD").await.unwrap();
    let day = |n: i64| now() + n * DAY;
    shop.says("validate", 404, unknown());
    refresh_at(&store, day(20)).await.unwrap();
    assert_eq!(state(&store), State::Bought { source: Source::Website, refused: true });
    refresh_at(&store, day(26)).await.unwrap();
    assert!(state(&store).works());
    // Taken back in between: the count starts over.
    shop.says("validate", 200, json!({"id": "key-1"}));
    refresh_at(&store, day(26)).await.unwrap();
    shop.says("validate", 404, unknown());
    refresh_at(&store, day(50)).await.unwrap();
    assert!(state(&store).works());
    refresh_at(&store, day(58)).await.unwrap();
    assert_eq!(state(&store), State::Ended);
    assert!(note_when_ended(&store).is_some());
    assert!(note_when_ended(&store).is_none(), "told once");
    // Buying again opens it.
    shop.says("validate", 200, json!({"id": "key-2"}));
    activate(&store, "NEW").await.unwrap();
    assert!(state(&store).works());
}

#[tokio::test]
async fn a_purchase_on_the_iphone_opens_the_mac() {
    let (store, _) = sold().await;
    let said = |transaction: &str, revoked| ApplePurchase { transaction: transaction.into(), revoked };
    assert!(apple_purchase(&store, &said("no spaces", false)).is_err());
    apple_purchase(&store, &said("2000001", true)).unwrap();
    assert!(blocks(&store));
    apple_purchase(&store, &said("2000001", false)).unwrap();
    assert_eq!(state(&store), State::Bought { source: Source::Apple, refused: false });
    assert!(remove(&store).await.is_err());
    apple_purchase(&store, &said("2000002", true)).unwrap();
    assert!(!blocks(&store), "another purchase's refund does not end this one");
    apple_purchase(&store, &said("2000001", true)).unwrap();
    assert_eq!(state(&store), State::Ended);
}

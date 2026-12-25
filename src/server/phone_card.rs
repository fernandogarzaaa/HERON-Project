//! The card a phone keeps on its Lock Screen while something runs: how many work, and how many questions wait.
//!
//! The phone starts the card and gives it an address and a key of its own. Heron sends it news through the same relay
//! as notifications, sealed the same way, and ends it when nothing runs any more. Names and titles go in only when
//! the owner allowed that on the phone; what is asked, commands and file names never do.

use super::phone_push::{post, relay, seal_json, Sent};
use super::*;
use crate::phones::{self, PushTo};
use base64::Engine;
use std::time::Instant;

const AAD: &[u8] = b"heron-card-v1";
/// Several things often change at once, and they go out as one.
const SETTLE: Duration = Duration::from_millis(if cfg!(test) { 100 } else { 1500 });
/// One agent often takes over from another, so the card waits this long before it ends.
const QUIET: Duration = Duration::from_secs(if cfg!(test) { 1 } else { 12 });
/// Without news the phone says that the card is old, so the same is said again before that.
const AGAIN: Duration = Duration::from_secs(25 * 60);
/// A question put off can be answered in ways that publish nothing, so while one waits Heron looks this often.
const LOOK: Duration = Duration::from_secs(if cfg!(test) { 1 } else { 30 });
const STALE_SECS: i64 = 60 * 60;
/// Apple ends a card after eight hours.
const LASTS: Duration = Duration::from_secs(8 * 60 * 60);
/// How long an ended card stays to be seen.
const SEEN_SECS: i64 = 10 * 60;

/// What the card shows. The phone makes the same from what it knows itself while the app is open.
#[derive(Clone, Debug, Default, PartialEq, serde::Serialize)]
pub(super) struct Card {
    working: usize,
    waiting: usize,
    /// Nothing runs any more.
    over: bool,
    /// Who waits, or works, and on what. Only when the owner allowed names on the Lock Screen.
    #[serde(skip_serializing_if = "Option::is_none")]
    who: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    title: Option<String>,
}

/// A phone's card.
struct Followed {
    to: PushTo,
    names: bool,
    since: Instant,
    said: Option<(Card, Instant)>,
    /// Apple shows the update with the latest time, so two in one second need different ones.
    stamp: i64,
    quiet: Option<Instant>,
}

/// The cards that follow this computer, by phone. They are not saved: a card without news says so itself, and the
/// phone sends its address again when the app opens.
#[derive(Default)]
pub(super) struct Cards {
    all: Mutex<HashMap<String, Followed>>,
    changed: Arc<tokio::sync::Notify>,
}

impl Cards {
    fn lock(&self) -> std::sync::MutexGuard<'_, HashMap<String, Followed>> {
        self.all.lock().unwrap_or_else(|e| e.into_inner())
    }
}

#[derive(Deserialize)]
pub(super) struct Follow {
    #[serde(flatten)]
    to: PushTo,
    #[serde(default)]
    names: bool,
}

pub(super) async fn follow(State(st): super::S, axum::Extension(phone): axum::Extension<phones::Phone>, Json(b): Json<Follow>) -> super::ApiResult {
    super::phone_push::check(&b.to)?;
    st.phones.follows.lock().insert(phone.id, Followed { to: b.to, names: b.names, since: Instant::now(), said: None, stamp: 0, quiet: None });
    st.phones.follows.changed.notify_one();
    Ok(Json(json!({"ok": true})))
}

pub(super) async fn unfollow(State(st): super::S, axum::Extension(phone): axum::Extension<phones::Phone>) -> super::ApiResult {
    st.phones.follows.lock().remove(&phone.id);
    Ok(Json(json!({"ok": true})))
}

/// The card as it is now, with names.
fn card(st: &super::ServerState) -> Result<Card> {
    let (office, (working, waiting)) = super::office::counted(st, None)?;
    let agents = office["agents"].as_array().cloned().unwrap_or_default();
    let first = |states: &[&str]| agents.iter().find(|a| a["state"].as_str().is_some_and(|s| states.contains(&s)));
    let one = if waiting > 0 { first(&["waiting"]) } else { first(super::office::WORKS) };
    let title = one.and_then(|a| a["session_id"].as_str()).map(|sid| st.app.store.session_title(sid)).filter(|t| !t.trim().is_empty());
    Ok(Card { working, waiting, over: working == 0 && waiting == 0, who: one.and_then(|a| a["name"].as_str()).map(String::from), title: title.map(|t| crate::util::preview(&t, 80)) })
}

/// One thing to send, and to which card.
struct Push {
    phone: String,
    address: String,
    body: Value,
    over: bool,
}

/// What each card has to be told now, and when to look again at the latest.
fn news(st: &super::ServerState, now: Instant) -> Result<(Vec<Push>, Duration)> {
    let mut out = vec![];
    let mut next = AGAIN;
    if st.phones.follows.lock().is_empty() {
        return Ok((out, next));
    }
    let full = card(st)?;
    let here = phones::list(&st.app.store)?;
    if full.waiting > 0 {
        next = LOOK;
    }
    let mut all = st.phones.follows.lock();
    all.retain(|id, f| here.iter().any(|p| p.id == *id) && now.duration_since(f.since) < LASTS);
    for (id, f) in all.iter_mut() {
        let card = if f.names { full.clone() } else { Card { who: None, title: None, ..full.clone() } };
        if card.over {
            let since = *f.quiet.get_or_insert(now);
            let left = QUIET.saturating_sub(now.duration_since(since));
            if !left.is_zero() {
                next = next.min(left);
                continue;
            }
        } else {
            f.quiet = None;
        }
        if let Some((said, at)) = &f.said {
            let left = AGAIN.saturating_sub(now.duration_since(*at));
            if *said == card && !left.is_zero() {
                next = next.min(left);
                continue;
            }
        }
        let key = base64::engine::general_purpose::STANDARD.decode(&f.to.key)?;
        let at = crate::util::now_ts();
        f.stamp = at.max(f.stamp + 1);
        let mut plain = serde_json::to_value(&card)?;
        plain["computer"] = json!(id);
        plain["at"] = json!(at);
        let asks = card.waiting > f.said.as_ref().map_or(0, |(c, _)| c.waiting);
        let mut body = json!({"address": f.to.address, "box": seal_json(&plain, &key, AAD)?, "timestamp": f.stamp, "event": if card.over { "end" } else { "update" },
            "urgent": asks || card.over, "expires": at + STALE_SECS});
        if card.over {
            body["dismiss"] = json!(at + SEEN_SECS);
        } else {
            body["stale"] = json!(at + STALE_SECS);
        }
        out.push(Push { phone: id.clone(), address: f.to.address.clone(), body, over: card.over });
        f.said = Some((card, now));
    }
    Ok((out, next))
}

async fn send(st: Arc<super::ServerState>, web: reqwest::Client, relay: url::Url, push: Push) {
    let sent = post(&web, &relay, &push.body).await;
    let bytes = push.body["box"].as_str().map_or(0, str::len) as i64;
    crate::egress::record(&st.app.store, crate::egress::Note { host: relay.host_str().unwrap_or_default(), surface: "phone", agent: "heron", session_id: "", bytes, allowed: true, approval_id: "" });
    let mut all = st.phones.follows.lock();
    // The phone may have started another card meanwhile.
    let Some(card) = all.get_mut(&push.phone).filter(|f| f.to.address == push.address) else { return };
    match sent {
        Sent::Yes if !push.over => {}
        Sent::Yes | Sent::Gone | Sent::Refused(_) => _ = all.remove(&push.phone),
        // Said again with the next change, or after a while.
        Sent::Later(_) => {
            card.said = None;
            let changed = st.phones.follows.changed.clone();
            tokio::spawn(async move {
                tokio::time::sleep(Duration::from_secs(60)).await;
                changed.notify_one();
            });
        }
    }
}

/// Something that may change a card.
pub(super) fn note(st: &super::ServerState, kind: &str) {
    if matches!(kind, "session" | "run_end" | "done" | "error" | "cancelled" | "approval" | "approval_resolved" | "approval_parked" | "team_turn") {
        st.phones.follows.changed.notify_one();
    }
}

/// Keep the cards up to date for as long as Heron runs.
pub(super) fn start(st: &Arc<super::ServerState>, web: reqwest::Client) {
    let (watched, changed) = (Arc::downgrade(st), st.phones.follows.changed.clone());
    tokio::spawn(async move {
        let mut wait = AGAIN;
        loop {
            _ = tokio::time::timeout(wait, changed.notified()).await;
            tokio::time::sleep(SETTLE).await;
            let Some(st) = watched.upgrade() else { return };
            let Some(relay) = relay(&st.app.cfg()) else {
                st.phones.follows.lock().clear();
                wait = AGAIN;
                continue;
            };
            let (pushes, next) = news(&st, Instant::now()).unwrap_or_else(|e| {
                eprintln!("heron: the phone's card could not be made: {e:#}");
                (vec![], AGAIN)
            });
            wait = next;
            for push in pushes {
                // One after another, so an older one can't arrive last.
                send(st.clone(), web.clone(), relay.clone(), push).await;
            }
        }
    });
}

#[cfg(test)]
mod tests {
    use super::super::phones::tests::{mac, wait_for, write};
    use super::*;
    use crate::llm::Message;

    const KEY: [u8; 32] = [9; 32];

    fn to(names: bool) -> Value {
        json!({"address": "card-at-relay", "key": base64::engine::general_purpose::STANDARD.encode(KEY), "names": names})
    }

    /// What the relay got, each with its box opened.
    fn read(got: &Arc<Mutex<Vec<Value>>>) -> Vec<(Value, Value)> {
        let got = got.lock().unwrap().clone();
        got.into_iter().map(|b| (super::super::phone_push::tests::open_as(b["box"].as_str().unwrap(), &KEY, AAD).unwrap(), b)).collect()
    }

    /// A question waits, is answered, and the job ends.
    async fn told(names: bool) -> Vec<(Value, Value)> {
        let (url, got) = super::super::phones::tests::relay(200).await;
        let mac = mac(vec![write("secret-plan.txt"), Message::assistant("Secret words.")], |c| c.server.push_relay = Some(url)).await;
        let phone = mac.pair().await;
        super::super::phone_push::start(&mac.st).unwrap();
        assert_eq!(phone.send("POST", "/phone/card", json!({"address": "a", "key": "short"})).await.status(), 400);
        let _open = phone.send("POST", "/chat", json!({"message": "write the secret plan"})).await;
        wait_for("it asks", || !mac.st.approvals.lock().unwrap().is_empty()).await;
        phone.json("POST", "/phone/card", to(names)).await;
        wait_for("the card says that a question waits", || read(&got).iter().any(|(c, _)| c["waiting"] == 1)).await;
        let id = phone.json("GET", "/approvals/live", Value::Null).await[0]["id"].clone();
        assert_eq!(phone.send("POST", "/approve", json!({"id": id, "decision": "once"})).await.status(), 200);
        wait_for("the card ends", || read(&got).last().is_some_and(|(c, _)| c["over"] == true)).await;
        wait_for("it is let go", || mac.st.phones.follows.lock().is_empty()).await;
        let sent = read(&got);
        let whole = json!(sent.iter().map(|(_, b)| b).collect::<Vec<_>>()).to_string().to_lowercase();
        assert!(!whole.contains("secret") && !whole.contains("heron"), "only sealed: {whole}");
        assert!(sent.windows(2).all(|w| w[0].1["timestamp"].as_i64() < w[1].1["timestamp"].as_i64()), "each later than the one before");
        sent
    }

    #[tokio::test]
    async fn a_card_says_what_waits_and_ends_with_the_work_and_names_nothing() {
        let sent = told(false).await;
        let (first, push) = &sent[0];
        assert_eq!((push["event"].as_str(), push["urgent"].as_bool()), (Some("update"), Some(true)));
        assert!(push["stale"].is_i64() && push.get("dismiss").is_none());
        assert!(first.get("who").is_none() && first.get("title").is_none(), "{first}");
        let (last, push) = sent.last().unwrap();
        assert_eq!((last["working"].as_u64(), last["waiting"].as_u64(), push["event"].as_str()), (Some(0), Some(0), Some("end")));
        assert!(push["dismiss"].is_i64() && push.get("stale").is_none());
    }

    #[tokio::test]
    async fn names_go_on_the_card_only_when_allowed_and_never_what_is_asked() {
        let sent = told(true).await;
        assert_eq!(sent[0].0["who"], "Heron");
        assert!(sent[0].0["title"].is_string());
        assert!(!sent.iter().any(|(c, _)| c.to_string().contains("secret-plan.txt")), "{sent:?}");
    }

    #[tokio::test]
    async fn a_phone_that_takes_its_card_back_or_is_removed_is_left_alone() {
        let (url, got) = super::super::phones::tests::relay(200).await;
        let mac = mac(vec![write("a.txt")], |c| c.server.push_relay = Some(url)).await;
        let (one, two) = (mac.pair().await, mac.pair().await);
        one.json("POST", "/phone/card", to(false)).await;
        two.json("POST", "/phone/card", to(false)).await;
        one.json("DELETE", "/phone/card", Value::Null).await;
        assert!(phones::remove(&mac.st.app.store, &two.id).unwrap());
        assert!(news(&mac.st, Instant::now()).unwrap().0.is_empty() && mac.st.phones.follows.lock().is_empty());
        assert!(got.lock().unwrap().is_empty());
    }
}

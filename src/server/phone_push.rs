//! Notifications to paired phones.
//!
//! Apple takes them only from the holder of the app's push key, so they go through a relay
//! (`packaging/relay`, `[server] push_relay`). Heron seals each one with a key that only the
//! phone has, so neither the relay nor Apple can read what it says.

use super::*;
use crate::alerts::Priority;
use crate::http_client::LazyClient;
use crate::phones::{self, Phone, PushTo};
use base64::Engine;

/// The relay takes boxes of at most this many characters.
const MAX_BOX: usize = 2800;
/// How long an answer given at the computer may come first, so the phone is not told for nothing.
const GRACE: Duration = Duration::from_secs(if cfg!(test) { 1 } else { 15 });
/// The waits before trying again when the relay or Apple can't be reached.
const RETRIES: [Duration; 2] = [Duration::from_secs(5), Duration::from_secs(60)];
const DAY_SECS: i64 = 24 * 60 * 60;

/// What a phone is told. The words are the owner's own, so they leave this computer only sealed.
#[derive(Clone, Debug, Default, PartialEq, serde::Serialize)]
struct Note {
    /// `needs` (Heron waits for an answer), `done` (a job given from a phone ended), `notice`, `call`
    /// (Heron calls: the phone rings), or `missed_call` or `call_over`, which take the ringing one's place.
    kind: &'static str,
    title: String,
    body: String,
    #[serde(skip_serializing_if = "String::is_empty")]
    session: String,
    /// The iPhone's interruption level: `passive`, `active` or `time-sensitive`.
    level: &'static str,
    /// The call it is about.
    #[serde(skip_serializing_if = "String::is_empty")]
    ring: String,
    /// The question it is about, by the name the phone knows it by.
    #[serde(skip_serializing_if = "String::is_empty")]
    need: String,
    /// When it is no longer worth showing, in seconds. 0: after a day.
    #[serde(skip)]
    until: i64,
    /// How many agents work and how many questions wait, for the phone's widgets. Left out when they could not be counted.
    #[serde(skip_serializing_if = "Option::is_none")]
    working: Option<usize>,
    #[serde(skip_serializing_if = "Option::is_none")]
    waiting: Option<usize>,
}

impl Note {
    fn new(kind: &'static str, title: String, body: String, session: &str, level: &'static str) -> Note {
        Note { kind, title, body, session: session.into(), level, ..Note::default() }
    }
}

/// How a note may interrupt: during quiet hours only an urgent one lights the phone up.
fn level(priority: Priority, quiet: bool) -> &'static str {
    match priority {
        Priority::High => "time-sensitive",
        Priority::Low => "passive",
        Priority::Normal if quiet => "passive",
        Priority::Normal => "active",
    }
}


/// Nonce, ciphertext and tag in base64. `aad` keeps one kind of message from passing for another.
pub(super) fn seal_json(plain: &Value, key: &[u8], aad: &[u8]) -> Result<String> {
    use aes_gcm::aead::{Aead, KeyInit, Payload};
    let cipher = aes_gcm::Aes256Gcm::new_from_slice(key).map_err(|_| anyhow::anyhow!("the phone's key has the wrong length"))?;
    let nonce = uuid::Uuid::new_v4().into_bytes();
    let nonce = &nonce[..12];
    let sealed = cipher
        .encrypt(aes_gcm::Nonce::from_slice(nonce), Payload { msg: plain.to_string().as_bytes(), aad })
        .map_err(|_| anyhow::anyhow!("the message could not be sealed"))?;
    Ok(base64::engine::general_purpose::STANDARD.encode([nonce, &sealed].concat()))
}

/// The address and the key a phone sent are usable.
pub(super) fn check(to: &PushTo) -> std::result::Result<(), super::ApiError> {
    let key = base64::engine::general_purpose::STANDARD.decode(&to.key).map(|k| k.len());
    if key != Ok(32) || to.address.is_empty() || to.address.len() > 4096 {
        return Err(super::bad("That is not an address and a 32-byte key."));
    }
    Ok(())
}

/// The note as one box. The body is cut until it fits.
fn seal(note: &Note, computer: &str, key: &[u8]) -> Result<String> {
    let mut note = note.clone();
    note.title = crate::util::preview(&note.title, 120);
    for chars in [900, 450, 200, 60, 0] {
        note.body = crate::util::preview(&note.body, chars);
        let mut plain = serde_json::to_value(&note)?;
        plain["computer"] = json!(computer);
        plain["at"] = json!(crate::util::now_ts());
        let text = seal_json(&plain, key, b"heron-push-v1")?;
        if text.len() <= MAX_BOX {
            return Ok(text);
        }
    }
    anyhow::bail!("the notification is too long")
}

/// Later news about the same thing replaces the earlier. Apple sees this value, so it says nothing.
fn collapse(note: &Note, key: &str) -> Option<String> {
    use sha2::Digest;
    let about = if note.ring.is_empty() { &note.session } else { &note.ring };
    let digest = sha2::Sha256::digest(format!("{key}:{about}"));
    (!about.is_empty()).then(|| digest[..16].iter().map(|b| format!("{b:02x}")).collect())
}

pub(super) enum Sent {
    Yes,
    /// The phone no longer takes notifications at this address.
    Gone,
    /// Trying again would not help.
    Refused(String),
    Later(String),
}

pub(super) type PushClient = Arc<LazyClient>;

fn push_client() -> PushClient {
    Arc::new(LazyClient::new(|| {
        reqwest::Client::builder().redirect(reqwest::redirect::Policy::none()).timeout(Duration::from_secs(20)).build()
    }))
}

pub(super) async fn post(web: &PushClient, relay: &url::Url, body: &Value) -> Sent {
    let Ok(url) = relay.join("/v1/push") else { return Sent::Refused("push_relay is not a web address".into()) };
    let web = match web.get().await {
        Ok(web) => web,
        Err(e) => return Sent::Later(e.to_string()),
    };
    match web.post(url).json(body).send().await.map(|r| r.status()) {
        Ok(s) if s.is_success() => Sent::Yes,
        Ok(StatusCode::GONE) => Sent::Gone,
        Ok(s) if s == StatusCode::TOO_MANY_REQUESTS || s.is_server_error() => Sent::Later(format!("the relay answered {s}")),
        Ok(s) => Sent::Refused(format!("the relay answered {s}")),
        Err(e) => Sent::Later(e.without_url().to_string()),
    }
}

/// Where notifications go. HTTPS only, except to this computer itself. An empty `push_relay` turns them off.
pub(super) fn relay(cfg: &Config) -> Option<url::Url> {
    let url = url::Url::parse(cfg.server.push_relay.as_deref().unwrap_or(crate::phone_relay::OWN).trim()).ok()?;
    let here = matches!(url.host_str(), Some("127.0.0.1" | "localhost"));
    (url.scheme() == "https" || (here && url.scheme() == "http")).then_some(url)
}

async fn send(st: Arc<super::ServerState>, web: PushClient, relay: url::Url, phone: Phone, to: PushTo, note: Note) {
    let sealed = base64::engine::general_purpose::STANDARD.decode(&to.key).map_err(anyhow::Error::from).and_then(|key| seal(&note, &phone.id, &key));
    let sealed = match sealed {
        Ok(sealed) => sealed,
        Err(e) => return eprintln!("heron: a notification for {} was not sent: {e:#}", phone.name),
    };
    let mut body = json!({"address": to.address, "box": sealed, "urgent": note.level != "passive", "expires": if note.until > 0 { note.until } else { crate::util::now_ts() + DAY_SECS }});
    if let Some(c) = collapse(&note, &to.key) {
        body["collapse"] = json!(c);
    }
    let calls = st.phones.calls.lock().unwrap_or_else(|e| e.into_inner()).entry(phone.id.clone()).or_default().clone();
    let mut waits = RETRIES.iter();
    let mut tried = false;
    let sent = loop {
        let turn = if note.ring.is_empty() { None } else { Some(calls.lock().await) };
        if note.kind == "call" && st.app.ringing()["id"] != note.ring.as_str() {
            if tried {
                break Sent::Yes;
            }
            return;
        }
        tried = true;
        let answer = post(&web, &relay, &body).await;
        drop(turn);
        match (answer, waits.next()) {
            (Sent::Later(_), Some(wait)) if note.until == 0 || crate::util::now_ts() + (wait.as_secs() as i64) < note.until => tokio::time::sleep(*wait).await,
            (sent, _) => break sent,
        }
    };
    let host = relay.host_str().unwrap_or_default();
    crate::egress::record(&st.app.store, crate::egress::Note { host, surface: "phone", agent: "heron", session_id: &note.session, bytes: sealed.len() as i64, allowed: true, approval_id: "" });
    match sent {
        Sent::Yes => {}
        Sent::Gone => {
            if let Err(e) = phones::forget_push(&st.app.store, &phone.id, &to.address) {
                eprintln!("heron: could not forget where {} took notifications: {e:#}", phone.name);
            }
        }
        Sent::Refused(why) | Sent::Later(why) => eprintln!("heron: a notification for {} was not sent: {why}", phone.name),
    }
}

/// Tell every phone that takes notifications, but not the one named `but`.
fn tell(st: &Arc<super::ServerState>, web: &PushClient, mut note: Note, but: &str) {
    let Some(relay) = relay(&st.app.cfg()) else { return };
    let all = phones::list(&st.app.store).unwrap_or_default();
    if all.iter().any(|p| p.push.is_some()) {
        (note.working, note.waiting) = super::office::counts(st, (note.kind == "done").then_some(note.session.as_str())).ok().unzip();
    }
    for phone in all.clone().into_iter().filter(|p| p.id != but) {
        // Two phones of one name can't be told apart here, so then both hear it.
        if super::signed::is_its_own(&phone, &note.title, &note.body) && all.iter().filter(|p| p.name == phone.name).count() == 1 {
            continue;
        }
        if let Some(to) = phone.push.clone() {
            tokio::spawn(send(st.clone(), web.clone(), relay.clone(), phone, to, note.clone()));
        }
    }
}

fn text(event: &Value, field: &str) -> String {
    event[field].as_str().unwrap_or_default().to_string()
}

/// "Willow", "Your team", or "Heron" for a conversation with no agent of its own.
pub(super) fn who(st: &super::ServerState, sid: &str) -> String {
    if crate::team::is_team(&st.app.store, sid) {
        return "Your team".into();
    }
    crate::agents::agent_label(&st.app.store, &crate::agents::session_agent(&st.app.store, sid))
}

fn needs(st: &super::ServerState, sid: &str, event: &Value) -> Note {
    let who = event["bot"].as_str().map_or_else(|| who(st, sid), String::from);
    // A reply that is stopped at its question goes on without the step after some minutes, so it is heard in quiet
    // hours too. A step that was put aside can wait until the morning.
    let (need, level) = match event["parked_id"].as_i64() {
        Some(id) => (format!("parked-{id}"), if st.app.cfg().quiet_now() { "passive" } else { level(Priority::High, false) }),
        None => (text(event, "id"), level(Priority::High, false)),
    };
    Note { need, ..Note::new("needs", format!("{who} needs your answer"), text(event, "summary"), sid, level) }
}

/// What an event is worth telling a phone about, right away.
fn note_for(st: &super::ServerState, e: &crate::events::BusEvent) -> Option<Note> {
    let quiet = st.app.cfg().quiet_now();
    match e.kind() {
        // A live one that nobody answered in time was told about when it was asked.
        "approval_parked" if !st.phones.was_told(e.json["id"].as_str().unwrap_or_default()) => Some(needs(st, &e.session_id, &e.json)),
        // A team that asked something, or reached a limit, has ended its run too.
        "done" if st.phones.asked_from_phone(&e.run_id) && crate::team::load(&st.app.store, &e.session_id).ok().flatten().is_some_and(|t| t.status == crate::team::Status::Waiting) => {
            Some(Note { kind: "done", title: "Your team is waiting for you".into(), body: text(&e.json, "text"), session: e.session_id.clone(), level: level(Priority::High, quiet), ..Note::default() })
        }
        "error" if st.phones.asked_from_phone(&e.run_id) && crate::team::is_team(&st.app.store, &e.session_id) => {
            Some(Note { kind: "done", title: "Your team could not finish".into(), body: super::phones::TEAM_FAILED.into(), session: e.session_id.clone(), level: level(Priority::Normal, quiet), ..Note::default() })
        }
        "done" | "error" if st.phones.asked_from_phone(&e.run_id) => {
            let (title, body) = if e.kind() == "done" { (format!("{} is done", who(st, &e.session_id)), "text") } else { (format!("{} could not finish", who(st, &e.session_id)), "message") };
            Some(Note::new("done", title, text(&e.json, body), &e.session_id, level(Priority::Normal, quiet)))
        }
        // The request it is about was pushed a moment ago.
        "notification" if e.json["phones_told"].as_bool() == Some(true) => None,
        "notification" => {
            let priority = match e.json["priority"].as_str() {
                Some("high") => Priority::High,
                Some("low") => Priority::Low,
                _ => Priority::Normal,
            };
            Some(Note::new("notice", text(&e.json, "title"), text(&e.json, "body"), "", level(priority, quiet)))
        }
        "ring" => {
            let until = crate::util::now_ts() + e.json["secs"].as_i64().unwrap_or(crate::owner_call::RING_SECS);
            Some(Note { ring: text(&e.json, "id"), until, ..Note::new("call", format!("{} is calling", text(&e.json, "name")), text(&e.json, "why"), "", "time-sensitive") })
        }
        // It takes the place of the ringing one, without a sound.
        "ring_end" => {
            let (kind, body) = match e.json["how"].as_str() {
                Some("missed") => ("missed_call", "Missed call. Tap to call back."),
                Some("answered") => ("call_over", "Answered on another device."),
                Some("later") => ("call_over", "Calling again in 10 minutes."),
                _ => ("call_over", "Declined on another device."),
            };
            Some(Note { ring: text(&e.json, "id"), ..Note::new(kind, format!("{} called", text(&e.json, "name")), body.into(), "", "passive") })
        }
        _ => None,
    }
}

/// Watch what happens and tell the phones, for as long as Heron runs.
pub(super) fn start(st: &Arc<super::ServerState>) -> Result<()> {
    let web = push_client();
    super::phone_card::start(st, web.clone());
    let mut events = st.app.events.subscribe(None);
    let watched = Arc::downgrade(st);
    tokio::spawn(async move {
        loop {
            let item = events.next().await;
            let Some(st) = watched.upgrade() else { return };
            let Some(Item::Event(e)) = item else {
                // Too much happened at once. What is still waiting shows in the app.
                events = st.app.events.subscribe(None);
                continue;
            };
            super::phone_card::note(&st, e.kind());
            if e.kind() == "approval" {
                let (later, web) = (Arc::downgrade(&st), web.clone());
                tokio::spawn(async move {
                    tokio::time::sleep(GRACE).await;
                    let (Some(st), Some(id)) = (later.upgrade(), e.json["id"].as_str()) else { return };
                    if st.approvals.lock().unwrap().contains_key(id) {
                        st.phones.told(id);
                        tell(&st, &web, needs(&st, &e.session_id, &e.json), "");
                    }
                });
            } else if let Some(note) = note_for(&st, &e) {
                tell(&st, &web, note, e.json["by"].as_str().unwrap_or_default());
            }
        }
    });
    Ok(())
}

#[cfg(test)]
pub(super) mod tests {
    use super::*;

    const KEY: [u8; 32] = [7; 32];

    #[tokio::test]
    async fn deferred_client_ignores_an_unusable_relay_and_retries_setup_errors() {
        let web = push_client();
        let invalid = url::Url::parse("mailto:nobody").unwrap();
        assert!(matches!(post(&web, &invalid, &Value::Null).await, Sent::Refused(_)));
        assert!(!web.initialized());

        let failing = Arc::new(LazyClient::new(|| {
            reqwest::Client::builder().no_proxy().tls_built_in_root_certs(false).user_agent("invalid\nheader").build()
        }));
        let relay = url::Url::parse("https://relay.example.com").unwrap();
        assert!(matches!(post(&failing, &relay, &Value::Null).await, Sent::Later(_)));
        assert!(!failing.initialized());
    }

    fn note(body: &str) -> Note {
        Note { working: Some(3), waiting: Some(12), ..Note::new("done", "Heron is done".into(), body.into(), "s1", "active") }
    }

    pub(in crate::server) fn open(sealed: &str, key: &[u8]) -> Option<Value> {
        open_as(sealed, key, b"heron-push-v1")
    }

    pub(in crate::server) fn open_as(sealed: &str, key: &[u8], aad: &[u8]) -> Option<Value> {
        use aes_gcm::aead::{Aead, KeyInit, Payload};
        let bytes = base64::engine::general_purpose::STANDARD.decode(sealed).unwrap();
        let cipher = aes_gcm::Aes256Gcm::new_from_slice(key).unwrap();
        let plain = cipher.decrypt(aes_gcm::Nonce::from_slice(&bytes[..12]), Payload { msg: &bytes[12..], aad }).ok()?;
        serde_json::from_slice(&plain).ok()
    }

    #[test]
    fn a_note_opens_only_with_the_phones_key_and_always_fits() {
        let sealed = seal(&note("The invoice is written."), "phone-1", &KEY).unwrap();
        let read = open(&sealed, &KEY).unwrap();
        assert_eq!((read["body"].as_str(), read["session"].as_str(), read["computer"].as_str()), (Some("The invoice is written."), Some("s1"), Some("phone-1")));
        assert_eq!((read["working"].as_u64(), read["waiting"].as_u64()), (Some(3), Some(12)));
        let uncounted = open(&seal(&Note { working: None, waiting: None, ..note("x") }, "phone-1", &KEY).unwrap(), &KEY).unwrap();
        assert!(uncounted.get("working").is_none() && uncounted.get("waiting").is_none(), "not counted is not none");
        assert!(open(&sealed, &[8; 32]).is_none());
        assert_ne!(sealed, seal(&note("The invoice is written."), "phone-1", &KEY).unwrap());
        for long in ["\u{1F426}".repeat(5000), "\"\\".repeat(5000), "word ".repeat(5000)] {
            let sealed = seal(&note(&long), "phone-1", &KEY).unwrap();
            assert!(sealed.len() <= MAX_BOX && !open(&sealed, &KEY).unwrap()["body"].as_str().unwrap().is_empty());
        }
        assert!(seal(&note("x"), "phone-1", &[1; 5]).is_err());
    }

    #[test]
    fn quiet_hours_keep_ordinary_news_quiet_and_let_questions_through() {
        assert_eq!((level(Priority::Normal, true), level(Priority::Normal, false), level(Priority::High, true)), ("passive", "active", "time-sensitive"));
    }

    /// The quiet note must land on the ringing one, and Apple may not learn which call it was.
    #[test]
    fn the_end_of_a_call_replaces_the_ringing() {
        let about = |kind, ring: &str| Note { ring: ring.into(), ..Note::new(kind, "Heron is calling".into(), String::new(), "", "passive") };
        let (rings, over) = (collapse(&about("call", "r1"), "k").unwrap(), collapse(&about("call_over", "r1"), "k").unwrap());
        assert_eq!(rings, over);
        assert_ne!(Some(rings), collapse(&about("call", "r2"), "k"));
        let read = open(&seal(&about("call", "r1"), "phone-1", &KEY).unwrap(), &KEY).unwrap();
        assert_eq!((read["kind"].as_str(), read["ring"].as_str(), read.get("until")), (Some("call"), Some("r1"), None));
    }

    #[test]
    fn a_relay_must_be_https() {
        let with = |r: &str| {
            let mut c = Config::default();
            c.server.push_relay = Some(r.into());
            relay(&c).is_some()
        };
        assert_eq!(relay(&Config::default()).unwrap().host_str(), Some("heron-relay.heronpro.workers.dev"));
        assert_eq!([with("https://push.example.com"), with("http://127.0.0.1:9"), with("http://push.example.com"), with("push.example.com")], [true, true, false, false]);
    }
}

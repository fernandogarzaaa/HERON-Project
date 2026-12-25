//! The computer's side of Heron's relay (`packaging/relay/connect.js`): a way in for the owner's phone
//! when it is not on the same network, with no port open and no other app to install.
//!
//! The computer keeps one WebSocket open to its room at the relay. When a phone knocks there, the
//! computer opens a second one for it and joins that to its own door for phones. Only bytes go
//! through: the phone's HTTPS ends at the door, with the certificate the phone pinned when it was
//! paired, and the door asks for the phone's key as always. The relay can hold a connection up or
//! cut it. It cannot read it, change it, or answer in this computer's place.

use anyhow::{bail, Context, Result};
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use base64::Engine;
use futures_util::{SinkExt, StreamExt};
use hmac::{Hmac, Mac};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::net::SocketAddr;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::Arc;
use std::time::{Duration, SystemTime};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::sync::{mpsc, watch, Semaphore};
use tokio_tungstenite::tungstenite::Message;

/// The relay Heron's makers run (`packaging/relay`), used when the owner names no other. The iPhone app
/// knows it by the same name (`PairLink.ownRelay`).
pub const OWN: &str = "https://heron-relay.heronpro.workers.dev";

/// The most bytes in one message.
const CHUNK: usize = 32 * 1024;
/// The most bytes on their way that the other side has not taken yet, so the relay never holds much.
const WINDOW: usize = 1024 * 1024;
/// How many bytes are taken before the other side hears of it.
const TELL_AFTER: usize = 128 * 1024;
/// Phones' connections carried at once.
const MAX_JOINED: usize = 64;
/// A phone that takes nothing for this long is gone.
const STUCK: Duration = Duration::from_secs(60);
const PING_EVERY: Duration = Duration::from_secs(30);
const LOOK_EVERY: Duration = Duration::from_secs(5);
const DIAL: Duration = Duration::from_secs(20);
/// The longest wait before trying again, in seconds.
const LONGEST_WAIT: u64 = 60;
/// The same after the relay itself said no. It may have used up its share for the day, and every try
/// counts against the next one.
const LONGEST_WAIT_REFUSED: u64 = 15 * 60;

/// This computer's room at a relay.
#[derive(Clone, PartialEq)]
pub struct Room {
    base: url::Url,
    secret: [u8; 32],
}

impl Room {
    /// `relay` is its address, `https://...`. Plain `http` is for a relay on this computer.
    pub fn new(relay: &str, secret: [u8; 32]) -> Result<Room> {
        let mut base = url::Url::parse(relay.trim()).context("the relay's address can't be read")?;
        let scheme = match (base.scheme(), base.host_str()) {
            ("https", Some(_)) => "wss",
            ("http", Some("127.0.0.1" | "localhost")) => "ws",
            _ => bail!("the relay's address must begin with https://"),
        };
        base.set_scheme(scheme).map_err(|_| anyhow::anyhow!("the relay's address can't be used"))?;
        base.set_path("");
        base.set_query(None);
        Ok(Room { base, secret })
    }

    /// The relay's address, as a phone is told it.
    pub fn url(&self) -> String {
        let scheme = if self.base.scheme() == "wss" { "https" } else { "http" };
        format!("{scheme}{}", self.base.as_str()[self.base.scheme().len()..].trim_end_matches('/'))
    }

    /// The host name alone, for a pairing code. None for an address that needs more than that.
    pub fn plain_host(&self) -> Option<&str> {
        (self.base.scheme() == "wss" && self.base.port().is_none()).then(|| self.host())
    }

    pub fn host(&self) -> &str {
        self.base.host_str().unwrap_or_default()
    }

    /// The room's name. It gives nothing away about the secret that opens it.
    pub fn name(&self) -> String {
        URL_SAFE_NO_PAD.encode(Sha256::new().chain_update(b"heron-relay-room-v1").chain_update(self.secret).finalize())
    }

    /// The key a phone knocks with. It is worked out from the phone's id, so it never has to be saved,
    /// and it only opens the way to the door: the door still asks for the phone's own key.
    pub fn key(&self, phone: &str) -> String {
        let mut mac = Hmac::<Sha256>::new_from_slice(&self.secret).expect("HMAC takes a key of any length");
        mac.update(b"heron-relay-phone-v1:");
        mac.update(phone.as_bytes());
        URL_SAFE_NO_PAD.encode(mac.finalize().into_bytes())
    }

    /// What the relay knows a phone's key by.
    fn key_hash(&self, phone: &str) -> String {
        let key = URL_SAFE_NO_PAD.decode(self.key(phone)).expect("a key made above");
        crate::util::sha256_hex(&key)
    }

    async fn dial(&self, path: &str) -> Result<crate::bot_channel::Socket> {
        let url = self.base.join(&format!("/v1/host/{}{path}", self.name()))?;
        let bearer = format!("Bearer {}", URL_SAFE_NO_PAD.encode(self.secret));
        tokio::time::timeout(DIAL, crate::bot_channel::open_socket_as(url.as_str(), Some(&bearer))).await.context("the relay does not answer")?
    }
}

#[derive(Clone, Debug, PartialEq)]
pub enum Status {
    Connecting,
    Connected,
    /// Nothing more is carried before this moment, when the relay's next day begins.
    Full(i64),
    /// Not connected, and why. It is tried again by itself.
    Away(String),
}

/// The relay's day is Cloudflare's, which begins at midnight UTC.
fn full_until(now: i64) -> i64 {
    const DAY: i64 = 24 * 60 * 60;
    (now.div_euclid(DAY) + 1) * DAY
}

/// Keep `room` open and carry phones to `door` until this is dropped. `phones` are the ids that may
/// knock now; a change takes effect at once, also for a phone that is connected.
pub async fn run(room: Room, door: SocketAddr, mut phones: watch::Receiver<Vec<String>>, status: watch::Sender<Status>) {
    let joined = Arc::new(Semaphore::new(MAX_JOINED));
    let mut wait = 1;
    loop {
        let since = std::time::Instant::now();
        let ended = attend(&room, door, &mut phones, &status, &joined).await;
        let Err(why) = ended else { return };
        let refused = why.downcast_ref::<crate::bot_channel::SocketRefused>();
        status.send_replace(if refused.is_some_and(|r| r.full) { Status::Full(full_until(crate::util::now_ts())) } else { Status::Away(format!("{why:#}")) });
        wait = if since.elapsed() > Duration::from_secs(60) { 1 } else { (wait * 2).min(longest_wait(&why)) };
        // Not all computers at the same moment after the relay restarts.
        let spread = u64::from(uuid::Uuid::new_v4().as_bytes()[0]) * 4;
        phones.borrow_and_update();
        tokio::select! {
            () = tokio::time::sleep(Duration::from_millis(wait * 1000 + spread)) => {}
            // Someone is pairing, or a phone was removed.
            changed = phones.changed() => if changed.is_err() { return },
        }
    }
}

fn longest_wait(why: &anyhow::Error) -> u64 {
    if why.is::<crate::bot_channel::SocketRefused>() { LONGEST_WAIT_REFUSED } else { LONGEST_WAIT }
}

/// One stay in the room. Ok when nobody wants it any more.
async fn attend(room: &Room, door: SocketAddr, phones: &mut watch::Receiver<Vec<String>>, status: &watch::Sender<Status>, joined: &Arc<Semaphore>) -> Result<()> {
    let mut socket = room.dial("").await?;
    let list = |ids: &[String]| Message::text(json!({"type": "phones", "keys": ids.iter().map(|id| room.key_hash(id)).collect::<Vec<_>>()}).to_string());
    let first = list(&phones.borrow_and_update());
    socket.send(first).await?;
    status.send_replace(Status::Connected);
    let mut look = tokio::time::interval(LOOK_EVERY);
    look.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
    // Heard from, asked, and looked at last. By the calendar, which goes on while the computer sleeps.
    let (mut heard, mut asked, mut looked) = (SystemTime::now(), SystemTime::now(), SystemTime::now());
    let past = |t: SystemTime| t.elapsed().unwrap_or_default();
    loop {
        tokio::select! {
            changed = phones.changed() => {
                if changed.is_err() {
                    return Ok(());
                }
                let now = list(&phones.borrow_and_update());
                socket.send(now).await?;
            }
            _ = look.tick() => {
                if past(looked) > LOOK_EVERY * 4 {
                    bail!("this computer slept");
                }
                looked = SystemTime::now();
                status.send_if_modified(|now| {
                    let over = matches!(now, Status::Full(until) if crate::util::now_ts() >= *until);
                    if over {
                        *now = Status::Connected;
                    }
                    over
                });
                if past(heard) > PING_EVERY * 5 / 2 {
                    bail!("the relay went quiet");
                }
                if past(asked) >= PING_EVERY {
                    asked = SystemTime::now();
                    // Cloudflare answers this without waking the room, and does not bill it.
                    socket.send(Message::Ping(Default::default())).await?;
                }
            }
            said = socket.next() => {
                heard = SystemTime::now();
                match said.context("the relay closed the connection")?? {
                    Message::Text(text) => {
                        if is_full(&text) {
                            status.send_replace(Status::Full(full_until(crate::util::now_ts())));
                        } else if let Some(id) = opened(&text) {
                            let (room, joined) = (room.clone(), joined.clone());
                            tokio::spawn(async move {
                                // With too many already, the phone is left to give up by itself.
                                let Ok(_place) = joined.try_acquire_owned() else { return };
                                if let Err(e) = join(&room, &id, door).await {
                                    eprintln!("heron: a phone's connection through the relay ended: {e:#}");
                                }
                            });
                        }
                    }
                    Message::Close(why) => bail!("the relay closed the connection{}", why.map(|w| format!(": {}", w.reason)).unwrap_or_default()),
                    _ => {}
                }
            }
        }
    }
}

/// `{"type": "full"}`: this computer used its share of the relay's day.
fn is_full(text: &str) -> bool {
    serde_json::from_str::<Value>(text).is_ok_and(|said| said["type"] == "full")
}

/// The id in `{"type": "open", "id": ...}`. It goes into an address, so it is only taken in its one form.
fn opened(text: &str) -> Option<String> {
    let said: Value = serde_json::from_str(text).ok()?;
    let id = said["id"].as_str().filter(|_| said["type"] == "open")?;
    (id.len() == 32 && id.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))).then(|| id.to_string())
}

async fn join(room: &Room, id: &str, door: SocketAddr) -> Result<()> {
    let tcp = tokio::net::TcpStream::connect(door).await.context("the door for phones is closed")?;
    let _ = tcp.set_nodelay(true);
    carry(room.dial(&format!("/{id}")).await?, tcp).await
}

/// Pass bytes between a WebSocket and a TCP connection until either ends.
pub async fn carry(socket: crate::bot_channel::Socket, tcp: tokio::net::TcpStream) -> Result<()> {
    let (mut to_relay, mut from_relay) = socket.split();
    let (mut from_door, mut to_door) = tcp.into_split();
    let (out, mut outbox) = mpsc::channel::<Message>(4);
    let room = Semaphore::new(WINDOW);
    let on_the_way = AtomicUsize::new(0);

    let send = async {
        while let Some(message) = outbox.recv().await {
            let last = matches!(message, Message::Close(_));
            tokio::time::timeout(STUCK, to_relay.send(message)).await.context("the relay takes nothing more")??;
            if last {
                break;
            }
        }
        anyhow::Ok(())
    };
    let up = async {
        let mut buf = vec![0u8; CHUNK];
        loop {
            let n = from_door.read(&mut buf).await?;
            if n == 0 {
                let _ = out.send(Message::Close(None)).await;
                // `send` ends it all once this has gone out, after everything before it.
                return std::future::pending::<Result<()>>().await;
            }
            tokio::time::timeout(STUCK, room.acquire_many(n as u32)).await.context("the phone takes nothing more")??.forget();
            on_the_way.fetch_add(n, Ordering::SeqCst);
            out.send(Message::binary(buf[..n].to_vec())).await?;
        }
    };
    let down = async {
        let mut taken = 0;
        while let Some(message) = from_relay.next().await {
            match message? {
                Message::Binary(bytes) => {
                    to_door.write_all(&bytes).await?;
                    taken += bytes.len();
                    if taken >= TELL_AFTER {
                        out.send(Message::text(json!({"type": "got", "bytes": taken}).to_string())).await?;
                        taken = 0;
                    }
                }
                Message::Text(text) => {
                    let said: Value = serde_json::from_str(&text).unwrap_or_default();
                    let got = said["bytes"].as_u64().filter(|_| said["type"] == "got").context("the phone said something else")? as usize;
                    if on_the_way.try_update(Ordering::SeqCst, Ordering::SeqCst, |n| n.checked_sub(got)).is_err() {
                        bail!("the phone counted wrong");
                    }
                    room.add_permits(got);
                }
                Message::Close(_) => break,
                _ => {}
            }
        }
        Ok(())
    };
    let ended = tokio::select! {
        r = send => r,
        r = up => r,
        r = down => r,
    };
    // A phone that goes away in the middle is an ordinary end, not a fault.
    match ended {
        Err(e) if e.downcast_ref::<std::io::Error>().is_some() || e.downcast_ref::<tokio_tungstenite::tungstenite::Error>().is_some() => Ok(()),
        other => other,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::net::{TcpListener, TcpStream};

    /// Both ends of a TCP connection on this computer.
    async fn tcp_pair() -> (TcpStream, TcpStream) {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let (a, b) = tokio::join!(TcpStream::connect(listener.local_addr().unwrap()), listener.accept());
        (a.unwrap(), b.unwrap().0)
    }

    /// A door that sends back what it hears.
    async fn echo() -> SocketAddr {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let at = listener.local_addr().unwrap();
        tokio::spawn(async move {
            while let Ok((stream, _)) = listener.accept().await {
                tokio::spawn(async move {
                    let (mut r, mut w) = stream.into_split();
                    let _ = tokio::io::copy(&mut r, &mut w).await;
                });
            }
        });
        at
    }

    fn some_bytes(n: usize) -> Vec<u8> {
        (0..n).map(|i| (i * 31 + i / 251) as u8).collect()
    }

    /// Write `bytes` and read as many back.
    async fn there_and_back(stream: TcpStream, bytes: &[u8]) -> Vec<u8> {
        let (mut r, mut w) = stream.into_split();
        let mut back = vec![0; bytes.len()];
        let (sent, got) = tokio::join!(w.write_all(bytes), r.read_exact(&mut back));
        sent.unwrap();
        got.unwrap();
        back
    }

    #[test]
    fn the_room_and_its_keys_say_nothing_about_the_secret() {
        let room = Room::new("https://relay.example/", [7; 32]).unwrap();
        assert_eq!(room.base.as_str(), "wss://relay.example/");
        // What the relay works out from the same secret (packaging/relay/connect.js).
        let expected = Sha256::digest([b"heron-relay-room-v1".as_slice(), &[7; 32]].concat());
        assert_eq!(room.name(), URL_SAFE_NO_PAD.encode(expected));
        assert_eq!((room.name().len(), room.key("a").len(), room.key_hash("a").len()), (43, 43, 64));
        assert!(room.key("a") == room.key("a") && room.key("a") != room.key("b"));
        assert_ne!(room.key("a"), Room::new("https://relay.example", [8; 32]).unwrap().key("a"));
        for bad in ["http://relay.example", "relay.example", "ftp://x", ""] {
            assert!(Room::new(bad, [7; 32]).is_err(), "{bad}");
        }
    }

    /// A relay that has used up its day answers every knock with an error.
    #[tokio::test]
    async fn a_relay_that_says_no_is_asked_less_often_than_one_that_is_out_of_reach() {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let at = format!("http://{}", listener.local_addr().unwrap());
        tokio::spawn(async move {
            let (mut stream, _) = listener.accept().await.unwrap();
            let _ = stream.read(&mut [0; 2048]).await;
            stream.write_all(b"HTTP/1.1 429 Too Many Requests\r\ncontent-length: 0\r\n\r\n").await.unwrap();
        });
        let room = Room::new(&at, [7; 32]).unwrap();
        let no = room.dial("").await.err().unwrap();
        assert_eq!((no.to_string().as_str(), longest_wait(&no)), ("the socket was refused (429)", LONGEST_WAIT_REFUSED));
        let away = room.dial("").await.err().unwrap();
        assert_eq!(longest_wait(&away), LONGEST_WAIT, "{away:#}");
    }

    #[test]
    fn a_full_relay_is_back_when_its_next_day_begins() {
        assert_eq!((full_until(1_798_156_800), full_until(1_798_243_199)), (1_798_243_200, 1_798_243_200));
    }

    /// Says no with each of these headers, then takes the computer in and says that its share is used up.
    #[tokio::test]
    async fn the_owner_hears_that_the_relay_is_full_and_not_when_it_is_only_busy() {
        for (answer, full) in [
            ("503 Service Unavailable\r\nx-heron-relay: full", true),
            ("429 Too Many Requests", true),
            ("429 Too Many Requests\r\nretry-after: 60", false),
            ("503 Service Unavailable", false),
        ] {
            let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
            let room = Room::new(&format!("http://{}", listener.local_addr().unwrap()), [7; 32]).unwrap();
            tokio::spawn(async move {
                let (mut stream, _) = listener.accept().await.unwrap();
                let _ = stream.read(&mut [0; 2048]).await;
                stream.write_all(format!("HTTP/1.1 {answer}\r\ncontent-length: 0\r\n\r\n").as_bytes()).await.unwrap();
            });
            assert_eq!(said_by(room).await, full, "{answer}");
        }
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let room = Room::new(&format!("http://{}", listener.local_addr().unwrap()), [7; 32]).unwrap();
        tokio::spawn(async move {
            let mut socket = tokio_tungstenite::accept_async(listener.accept().await.unwrap().0).await.unwrap();
            socket.send(Message::text(r#"{"type":"full"}"#)).await.unwrap();
            while socket.next().await.is_some() {}
        });
        assert!(said_by(room).await);
    }

    /// Whether the relay turns out to be full, once it is clear.
    async fn said_by(room: Room) -> bool {
        let (_phones, allowed) = watch::channel(vec![]);
        let (said, mut status) = watch::channel(Status::Connecting);
        let task = tokio::spawn(run(room, "127.0.0.1:9".parse().unwrap(), allowed, said));
        let end = status.wait_for(|s| matches!(s, Status::Full(_) | Status::Away(_)));
        let full = matches!(*tokio::time::timeout(DIAL, end).await.unwrap().unwrap(), Status::Full(_));
        task.abort();
        full
    }

    #[test]
    fn only_a_plain_id_is_dialled() {
        let id = "0123456789abcdef0123456789abcdef";
        assert_eq!(opened(&json!({"type": "open", "id": id}).to_string()).as_deref(), Some(id));
        for bad in ["../../v1/push", "0123456789ABCDEF0123456789ABCDEF", ""] {
            assert_eq!(opened(&json!({"type": "open", "id": bad}).to_string()), None);
        }
        assert_eq!(opened("pong"), None);
    }

    #[tokio::test]
    async fn bytes_arrive_whole_and_in_order_both_ways_and_the_end_is_passed_on() {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("ws://{}/", listener.local_addr().unwrap());
        let (one, two) = tokio::join!(crate::bot_channel::open_socket(&url), async {
            let io: Box<dyn crate::bot_channel::Io> = Box::new(listener.accept().await.unwrap().0);
            tokio_tungstenite::accept_async(io).await.unwrap()
        });
        let (phone, near) = tcp_pair().await;
        let door = TcpStream::connect(echo().await).await.unwrap();
        let carried = tokio::spawn(async move { tokio::join!(carry(one.unwrap(), near), carry(two, door)) });
        // Several windows' worth.
        let bytes = some_bytes(5 * WINDOW + 17);
        assert!(there_and_back(phone, &bytes).await == bytes);
        let (a, b) = tokio::time::timeout(Duration::from_secs(10), carried).await.expect("both ends stop").unwrap();
        a.unwrap();
        b.unwrap();
    }

    /// Against the real relay code: `node packaging/relay/local.mjs`, with its address in HERON_TEST_RELAY.
    #[tokio::test]
    async fn a_phone_reaches_the_door_through_the_relay_until_it_is_removed() {
        let Ok(relay) = std::env::var("HERON_TEST_RELAY") else {
            eprintln!("skipped: HERON_TEST_RELAY is not set");
            return;
        };
        let secret: [u8; 32] = Sha256::digest(uuid::Uuid::new_v4().as_bytes()).into();
        let room = Room::new(&relay, secret).unwrap();
        let (phones, allowed) = watch::channel(vec!["one".to_string(), "two".to_string()]);
        let (status, mut now) = watch::channel(Status::Connecting);
        let running = tokio::spawn(run(room.clone(), echo().await, allowed, status));
        tokio::time::timeout(Duration::from_secs(10), now.wait_for(|s| *s == Status::Connected)).await.unwrap().unwrap();

        // What the phone app does for each connection.
        let knock = |phone: &str| {
            let url = room.base.join(&format!("/v1/phone/{}", room.name())).unwrap();
            let bearer = format!("Bearer {}", room.key(phone));
            async move {
                for _ in 0..50 {
                    match crate::bot_channel::open_socket_as(url.as_str(), Some(&bearer)).await {
                        Ok(mut socket) => {
                            assert_eq!(socket.next().await.unwrap().unwrap(), Message::text(r#"{"type":"ready"}"#));
                            return Ok(socket);
                        }
                        // The list of phones may still be on its way.
                        Err(e) if e.to_string().contains("404") => tokio::time::sleep(Duration::from_millis(50)).await,
                        Err(e) => return Err(e),
                    }
                }
                bail!("the computer never came")
            }
        };
        let (phone, near) = tcp_pair().await;
        let carried = tokio::spawn(carry(knock("one").await.unwrap(), near));
        let bytes = some_bytes(3 * WINDOW + 5);
        assert!(there_and_back(phone, &bytes).await == bytes);
        carried.await.unwrap().unwrap();

        let (_phone, near) = tcp_pair().await;
        let cut = tokio::spawn(carry(knock("one").await.unwrap(), near));
        assert!(knock("three").await.err().unwrap().to_string().contains("401"));
        phones.send_replace(vec!["two".into()]);
        tokio::time::timeout(Duration::from_secs(10), cut).await.expect("a removed phone is cut off").unwrap().unwrap();
        assert!(knock("one").await.err().unwrap().to_string().contains("401"));
        knock("two").await.unwrap();
        drop(phones);
        tokio::time::timeout(Duration::from_secs(10), running).await.expect("it ends when nobody needs it").unwrap();
    }
}
